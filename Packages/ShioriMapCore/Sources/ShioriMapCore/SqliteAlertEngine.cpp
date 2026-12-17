#include "ShioriMapCore/SqliteAlertEngine.hpp"
#include "ShioriMapCore/SnetRoadGraph.hpp"
#include <sqlite3.h>
#include <algorithm>
#include <bit>
#include <cmath>
#include <cstring>
#include <queue>
#include <unordered_set>

namespace shiori {

namespace {

inline int64_t gridKey(int32_t gx, int32_t gy) noexcept {
    return (static_cast<int64_t>(gx) << 32) | static_cast<uint32_t>(gy);
}

inline double angleDiffDeg(double a, double b) noexcept {
    return std::abs(std::fmod(a - b + 540.0, 360.0) - 180.0);
}

std::string colStr(sqlite3_stmt* st, int idx) {
    const unsigned char* p = sqlite3_column_text(st, idx);
    const int n = sqlite3_column_bytes(st, idx);
    return (p && n > 0) ? std::string(reinterpret_cast<const char*>(p), static_cast<size_t>(n)) : std::string{};
}

std::vector<Twd97Coord> decodeLineWkbToTwd97(const uint8_t* blob, size_t len) {
    std::vector<Twd97Coord> pts;
    if (!blob || len < 9) return pts;
    size_t pos = 0;
    if (len >= 8 && blob[0] == 'G' && blob[1] == 'P') {
        const uint8_t env = (blob[3] >> 1) & 0x07u;
        pos = 8 + (env == 1 ? 32 : (env == 2 || env == 3 ? 48 : (env == 4 ? 64 : 0)));
    }
    if (pos + 9 > len) return pts;
    uint32_t wtype = 0, npts = 0;
    std::memcpy(&wtype, blob + pos + 1, 4);
    std::memcpy(&npts, blob + pos + 5, 4);
    if (wtype != 2u || pos + 9 + static_cast<size_t>(npts) * 16u > len) return pts;
    pts.reserve(npts);
    for (uint32_t i = 0; i < npts; ++i) {
        double lon = 0, lat = 0;
        std::memcpy(&lon, blob + pos + 9 + static_cast<size_t>(i) * 16u, 8);
        std::memcpy(&lat, blob + pos + 9 + static_cast<size_t>(i) * 16u + 8u, 8);
        pts.push_back(GeoProjection::wgs84ToTwd97(lon, lat));
    }
    return pts;
}

ApproachingCameraAlert makeAlert(const SpeedCameraRecord& rec, double dist_m, double speed_kmh) {
    ApproachingCameraAlert al{};
    al.camera = rec;
    al.distance_m = dist_m;
    if (rec.speed_limit_kmh > 0 && speed_kmh > static_cast<double>(rec.speed_limit_kmh)) {
        al.is_overspeed = true;
        al.overspeed_kmh = speed_kmh - static_cast<double>(rec.speed_limit_kmh);
    }
    return al;
}

} // namespace

CameraType parseCameraType(std::string_view key) noexcept {
    if (key == "mobile_speed") return CameraType::MobileSpeed;
    if (key == "red_light") return CameraType::RedLight;
    if (key == "red_light_speed") return CameraType::RedLightSpeed;
    if (key == "section_start") return CameraType::SectionStart;
    if (key == "section_end") return CameraType::SectionEnd;
    if (key == "ai_enforcement") return CameraType::AiEnforcement;
    return CameraType::FixedSpeed;
}

std::string_view cameraTypeKey(CameraType t) noexcept {
    switch (t) {
        case CameraType::FixedSpeed: return "fixed_speed";
        case CameraType::MobileSpeed: return "mobile_speed";
        case CameraType::RedLight: return "red_light";
        case CameraType::RedLightSpeed: return "red_light_speed";
        case CameraType::SectionStart: return "section_start";
        case CameraType::SectionEnd: return "section_end";
        case CameraType::AiEnforcement: return "ai_enforcement";
    }
    return "fixed_speed";
}

uint32_t parseEnforcementTags(std::string_view csv) noexcept {
    static constexpr std::pair<std::string_view, uint32_t> kTags[] = {
        {"red_light", kTagRedLight}, {"sign_violation", kTagSignViolation}, {"pedestrian_yield", kTagPedestrianYield},
        {"double_white_line", kTagDoubleWhiteLine}, {"improper_turn", kTagImproperTurn},
        {"scooter_two_stage", kTagScooterTwoStage}, {"scooter_box", kTagScooterBox}, {"box_junction", kTagBoxJunction},
        {"illegal_uturn", kTagIllegalUturn}, {"noise", kTagNoise}, {"double_yellow_line", kTagDoubleYellowLine},
        {"channelization", kTagChannelization},
    };
    uint32_t bits = 0;
    size_t pos = 0;
    while (pos < csv.size()) {
        size_t end = csv.find(',', pos);
        if (end == std::string_view::npos) end = csv.size();
        const std::string_view tok = csv.substr(pos, end - pos);
        for (const auto& [k, b] : kTags) {
            if (tok == k) bits |= b;
        }
        pos = end + 1;
    }
    return bits;
}

bool SqliteAlertEngine::open(const std::filesystem::path& alerts_sqlite_path, const SnetRoadGraph* road_graph) {
    close();
    sqlite3* db = nullptr;
    if (sqlite3_open_v2(alerts_sqlite_path.string().c_str(), &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nullptr) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        return false;
    }

    std::string graph_epoch;
    if (road_graph && road_graph->isOpen()) {
        graph_epoch = road_graph->networkEpoch();
    }

    // Read alerts metadata
    sqlite3_stmt* st = nullptr;
    if (sqlite3_prepare_v2(db, "SELECT key, value FROM meta;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const std::string k = colStr(st, 0);
            if (k == "network_epoch") alerts_epoch_ = colStr(st, 1);
        }
        sqlite3_finalize(st);
    }
    const bool same_epoch = (!graph_epoch.empty() && !alerts_epoch_.empty() && graph_epoch == alerts_epoch_);

    // Load cameras
    if (sqlite3_prepare_v2(
            db,
            "SELECT camera_id, link_id, direction, offset_m, camera_type, speed_limit_kmh,"
            "section_length_m, paired_camera_id, heading_deg, road_name, enforcement_tags,"
            "enforcement_label, lon, lat FROM enforcement_cameras;",
            -1, &st, nullptr) == SQLITE_OK) {
        cameras_.reserve(16384);
        while (sqlite3_step(st) == SQLITE_ROW) {
            SpeedCameraRecord c{};
            c.camera_id = sqlite3_column_int(st, 0);
            c.global_link_id = static_cast<uint32_t>(sqlite3_column_int64(st, 1));
            c.forward_se = colStr(st, 2) != "backward";
            c.dist_along_link_m = static_cast<uint16_t>(sqlite3_column_int(st, 3));
            c.camera_type = parseCameraType(colStr(st, 4));
            c.speed_limit_kmh = static_cast<uint8_t>(sqlite3_column_int(st, 5));
            c.section_length_m = static_cast<uint16_t>(sqlite3_column_int(st, 6));
            c.paired_camera_id = sqlite3_column_int(st, 7);
            c.heading_deg = sqlite3_column_double(st, 8);
            c.road_name = colStr(st, 9);
            c.enforcement_tags = parseEnforcementTags(colStr(st, 10));
            c.enforcement_tag_count = static_cast<uint8_t>(std::popcount(c.enforcement_tags));
            c.enforcement_label = colStr(st, 11);
            c.wgs84 = {sqlite3_column_double(st, 12), sqlite3_column_double(st, 13)};
            const Twd97Coord pt = GeoProjection::wgs84ToTwd97(c.wgs84.lon, c.wgs84.lat);
            c.x = pt.x;
            c.y = pt.y;

            // Cross-version auto-binding when alerts.sqlite is updated independently from routing.snet!
            if (road_graph && road_graph->isOpen() &&
                (!same_epoch || c.global_link_id == 0 || c.global_link_id >= road_graph->linkCount())) {
                auto snap = road_graph->snapToRoad(
                    pt.x, pt.y, VehicleType::Car, RoadLayerFilter::Auto, 45.0,
                    std::optional<double>(c.heading_deg), false, std::nullopt, nullptr);
                if (snap.has_value()) {
                    c.global_link_id = snap->global_link_id;
                    c.forward_se = snap->snapped_forward_se;
                    const double dist_from_start = snap->snapped_forward_se
                        ? (snap->fraction_along_link * snap->link_length_m)
                        : ((1.0 - snap->fraction_along_link) * snap->link_length_m);
                    c.dist_along_link_m = static_cast<uint16_t>(std::clamp(std::llround(dist_from_start), 0LL, 65535LL));
                    if (c.road_name.empty()) c.road_name = snap->road_name;
                }
            }

            const uint32_t idx = static_cast<uint32_t>(cameras_.size());
            id_to_idx_[c.camera_id] = idx;
            const uint32_t dstate = (c.global_link_id << 1) | (c.forward_se ? 0u : 1u);
            cameras_by_state_[dstate].push_back(idx);
            const int32_t gx = static_cast<int32_t>(std::floor(c.x / 1000.0));
            const int32_t gy = static_cast<int32_t>(std::floor(c.y / 1000.0));
            camera_grid_[gridKey(gx, gy)].push_back(idx);
            cameras_.push_back(std::move(c));
        }
        sqlite3_finalize(st);
    }

    // Load section speed corridors
    if (sqlite3_prepare_v2(db, "SELECT start_camera_id, speed_limit_kmh, length_m, wkb FROM section_corridors;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const auto* blob = static_cast<const uint8_t*>(sqlite3_column_blob(st, 3));
            const int nbytes = sqlite3_column_bytes(st, 3);
            auto poly = decodeLineWkbToTwd97(blob, static_cast<size_t>(std::max(0, nbytes)));
            if (poly.size() < 2) continue;
            SectionSpeedCorridor sc{};
            sc.start_camera_id = sqlite3_column_int(st, 0);
            sc.speed_limit_kmh = static_cast<uint8_t>(sqlite3_column_int(st, 1));
            sc.length_m = static_cast<uint16_t>(sqlite3_column_int(st, 2));
            sc.min_x = INT32_MAX; sc.max_x = INT32_MIN;
            sc.min_y = INT32_MAX; sc.max_y = INT32_MIN;
            for (const auto& p : poly) {
                sc.min_x = std::min<int32_t>(sc.min_x, static_cast<int32_t>(std::floor(p.x)));
                sc.max_x = std::max<int32_t>(sc.max_x, static_cast<int32_t>(std::ceil(p.x)));
                sc.min_y = std::min<int32_t>(sc.min_y, static_cast<int32_t>(std::floor(p.y)));
                sc.max_y = std::max<int32_t>(sc.max_y, static_cast<int32_t>(std::ceil(p.y)));
            }
            sc.polyline = std::move(poly);
            section_corridors_.push_back(std::move(sc));
        }
        sqlite3_finalize(st);
    }

    // Load CCTV stations
    if (sqlite3_prepare_v2(db, "SELECT name, stream_id, mileage_m, is_exit, lon, lat FROM cctv_stations;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            CctvStation cs{};
            cs.name = colStr(st, 0);
            cs.stream_id = colStr(st, 1);
            cs.mileage_m = sqlite3_column_int(st, 2);
            cs.is_exit = sqlite3_column_int(st, 3) != 0;
            cs.wgs84 = {sqlite3_column_double(st, 4), sqlite3_column_double(st, 5)};
            cs.twd97 = GeoProjection::wgs84ToTwd97(cs.wgs84.lon, cs.wgs84.lat);
            cctv_stations_.push_back(std::move(cs));
        }
        sqlite3_finalize(st);
    }

    sqlite3_close(db);
    loaded_ = true;
    return true;
}

void SqliteAlertEngine::close() noexcept {
    loaded_ = false;
    cameras_.clear();
    id_to_idx_.clear();
    cameras_by_state_.clear();
    camera_grid_.clear();
    section_corridors_.clear();
    cctv_stations_.clear();
    alerts_epoch_.clear();
}

std::optional<SpeedCameraRecord> SqliteAlertEngine::findCameraById(int32_t camera_id) const noexcept {
    auto it = id_to_idx_.find(camera_id);
    if (it == id_to_idx_.end()) return std::nullopt;
    return cameras_[it->second];
}

std::vector<SpeedCameraRecord> SqliteAlertEngine::collectCamerasInTwd97Box(const Twd97Box& box) const {
    std::vector<SpeedCameraRecord> out;
    if (!loaded_) return out;
    const int32_t gx0 = static_cast<int32_t>(std::floor(box.min_x / 1000.0));
    const int32_t gx1 = static_cast<int32_t>(std::floor(box.max_x / 1000.0));
    const int32_t gy0 = static_cast<int32_t>(std::floor(box.min_y / 1000.0));
    const int32_t gy1 = static_cast<int32_t>(std::floor(box.max_y / 1000.0));
    for (int32_t gx = gx0; gx <= gx1; ++gx) {
        for (int32_t gy = gy0; gy <= gy1; ++gy) {
            auto it = camera_grid_.find(gridKey(gx, gy));
            if (it == camera_grid_.end()) continue;
            for (uint32_t idx : it->second) {
                const auto& c = cameras_[idx];
                if (c.x >= box.min_x && c.x <= box.max_x && c.y >= box.min_y && c.y <= box.max_y) {
                    out.push_back(c);
                }
            }
        }
    }
    return out;
}

std::vector<ApproachingCameraAlert> SqliteAlertEngine::findApproaching(
    Wgs84Coord pos, double heading_deg, double current_speed_kmh, double lookahead_m) const {
    std::vector<ApproachingCameraAlert> out;
    if (!loaded_) return out;
    const Twd97Coord p = GeoProjection::wgs84ToTwd97(pos.lon, pos.lat);
    const Twd97Box box{p.x - lookahead_m, p.y - lookahead_m, p.x + lookahead_m, p.y + lookahead_m};
    const auto cands = collectCamerasInTwd97Box(box);
    for (const auto& c : cands) {
        const double dist = GeoProjection::planarDistance(p.x, p.y, c.x, c.y);
        if (dist > lookahead_m) continue;
        const double brg_to_cam = GeoProjection::planarBearingDeg(p.x, p.y, c.x, c.y);
        if (dist > 25.0 && angleDiffDeg(heading_deg, brg_to_cam) > 42.0) continue;
        if (angleDiffDeg(heading_deg, c.heading_deg) > 48.0) continue;
        auto al = makeAlert(c, dist, current_speed_kmh);
        al.bearing_to_camera_deg = brg_to_cam;
        out.push_back(std::move(al));
    }
    std::sort(out.begin(), out.end(), [](const auto& a, const auto& b) { return a.distance_m < b.distance_m; });
    return out;
}

std::vector<ApproachingCameraAlert> SqliteAlertEngine::findCamerasAlongRoute(
    const SnetRoadGraph& graph,
    uint32_t current_link_id,
    bool current_forward_se,
    double fraction_along_link,
    const std::vector<uint32_t>& route_links,
    size_t start_route_idx,
    double speed_kmh,
    double lookahead_m) const {
    std::vector<ApproachingCameraAlert> out;
    if (!loaded_ || !graph.isOpen() || route_links.empty() || start_route_idx >= route_links.size()) return out;

    std::unordered_set<int32_t> seen_ids;
    double acc_dist = 0.0;

    for (size_t i = start_route_idx; i < route_links.size() && acc_dist <= lookahead_m; ++i) {
        const uint32_t gl = route_links[i];
        if (gl >= graph.linkCount()) break;
        const auto& lnk = graph.link(gl);
        bool fwd = current_forward_se;
        if (i > start_route_idx) {
            const uint32_t prev_gl = route_links[i - 1];
            const auto& pl = graph.link(prev_gl);
            if (lnk.u_node == pl.u_node || lnk.u_node == pl.v_node) fwd = true;
            else if (lnk.v_node == pl.u_node || lnk.v_node == pl.v_node) fwd = false;
        } else if (i + 1 < route_links.size()) {
            const auto& nl = graph.link(route_links[i + 1]);
            if (lnk.v_node == nl.u_node || lnk.v_node == nl.v_node) fwd = true;
            else if (lnk.u_node == nl.u_node || lnk.u_node == nl.v_node) fwd = false;
        }

        const double len = static_cast<double>(lnk.length_m);
        const double traveled_on_link = (i == start_route_idx && gl == current_link_id)
            ? (fwd ? fraction_along_link * len : (1.0 - fraction_along_link) * len)
            : 0.0;

        const uint32_t dstate = (gl << 1) | (fwd ? 0u : 1u);
        if (auto it = cameras_by_state_.find(dstate); it != cameras_by_state_.end()) {
            for (uint32_t idx : it->second) {
                const auto& c = cameras_[idx];
                const double c_pos = std::clamp<double>(c.dist_along_link_m, 0.0, len);
                const double d_ahead = acc_dist + (c_pos - traveled_on_link);
                if (d_ahead >= -15.0 && d_ahead <= lookahead_m && seen_ids.insert(c.camera_id).second) {
                    out.push_back(makeAlert(c, std::max(0.0, d_ahead), speed_kmh));
                }
            }
        }
        acc_dist += std::max(0.0, len - traveled_on_link);
    }

    std::sort(out.begin(), out.end(), [](const auto& a, const auto& b) { return a.distance_m < b.distance_m; });
    return out;
}

std::vector<ApproachingCameraAlert> SqliteAlertEngine::findCamerasAlongRoadCorridor(
    const SnetRoadGraph& graph,
    uint32_t start_link_id,
    bool start_forward_se,
    double fraction_along_link,
    double speed_kmh,
    double lookahead_m) const {
    std::vector<ApproachingCameraAlert> out;
    if (!loaded_ || !graph.isOpen() || start_link_id >= graph.linkCount()) return out;

    const auto& start_lnk = graph.link(start_link_id);
    const bool start_elev = start_lnk.isElevated();
    const bool start_fast = start_lnk.isFastLane();
    const bool start_slow = start_lnk.isSlowLane();

    struct Step {
        uint32_t link_id;
        bool fwd;
        double dist_before;
    };
    std::queue<Step> q;
    std::unordered_set<uint32_t> visited;
    std::unordered_set<int32_t> seen_ids;

    const double start_len = static_cast<double>(start_lnk.length_m);
    const double traveled0 = start_forward_se ? fraction_along_link * start_len : (1.0 - fraction_along_link) * start_len;
    q.push({start_link_id, start_forward_se, -traveled0});
    visited.insert((start_link_id << 1) | (start_forward_se ? 0u : 1u));

    while (!q.empty()) {
        const auto cur = q.front();
        q.pop();
        const auto& lnk = graph.link(cur.link_id);
        const double len = static_cast<double>(lnk.length_m);
        const uint32_t dstate = (cur.link_id << 1) | (cur.fwd ? 0u : 1u);

        if (auto it = cameras_by_state_.find(dstate); it != cameras_by_state_.end()) {
            for (uint32_t idx : it->second) {
                const auto& c = cameras_[idx];
                const double c_pos = std::clamp<double>(c.dist_along_link_m, 0.0, len);
                const double d_ahead = cur.dist_before + c_pos;
                if (d_ahead >= -15.0 && d_ahead <= lookahead_m && seen_ids.insert(c.camera_id).second) {
                    out.push_back(makeAlert(c, std::max(0.0, d_ahead), speed_kmh));
                }
            }
        }

        const double next_dist = cur.dist_before + len;
        if (next_dist > lookahead_m) continue;

        const uint32_t exit_node = cur.fwd ? lnk.v_node : lnk.u_node;
        const auto cur_poly = graph.linkPolyline(cur.link_id);
        double cur_brg = -1.0;
        if (cur_poly.size() >= 2) {
            const auto& p0 = cur.fwd ? cur_poly[cur_poly.size() - 2] : cur_poly[1];
            const auto& p1 = cur.fwd ? cur_poly.back() : cur_poly.front();
            cur_brg = GeoProjection::planarBearingDeg(p0.x, p0.y, p1.x, p1.y);
        }

        const auto& nd = graph.node(exit_node);
        const auto edges = graph.adjEdges();
        uint32_t best_gl = UINT32_MAX;
        bool best_fwd = true;
        double best_score = 1e9;
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const auto& e = edges[ei];
            if (e.link_id == cur.link_id) continue;
            const auto& nl = graph.link(e.link_id);
            if (nl.isElevated() != start_elev && !nl.isRamp()) continue;
            if (start_fast && nl.isSlowLane()) continue;
            if (start_slow && nl.isFastLane()) continue;
            const auto np = graph.linkPolyline(e.link_id);
            double n_brg = cur_brg;
            if (np.size() >= 2) {
                const auto& p0 = e.forward_se ? np.front() : np.back();
                const auto& p1 = e.forward_se ? np[1] : np[np.size() - 2];
                n_brg = GeoProjection::planarBearingDeg(p0.x, p0.y, p1.x, p1.y);
            }
            const double ang = (cur_brg >= 0.0) ? angleDiffDeg(cur_brg, n_brg) : 0.0;
            if (ang > 45.0) continue;
            double score = ang;
            if (nl.name_str_off != 0 && nl.name_str_off == lnk.name_str_off) score -= 18.0;
            if (nl.frc == lnk.frc) score -= 6.0;
            if (score < best_score) {
                best_score = score;
                best_gl = e.link_id;
                best_fwd = (e.forward_se != 0);
            }
        }
        if (best_gl != UINT32_MAX) {
            const uint32_t nstate = (best_gl << 1) | (best_fwd ? 0u : 1u);
            if (visited.insert(nstate).second) {
                q.push({best_gl, best_fwd, next_dist});
            }
        }
    }

    std::sort(out.begin(), out.end(), [](const auto& a, const auto& b) { return a.distance_m < b.distance_m; });
    return out;
}

std::vector<VirtualGatePassEvent> SqliteAlertEngine::detectVirtualGateCrossings(
    Wgs84Coord prev_pos, double prev_time_sec, double prev_speed_kmh,
    Wgs84Coord curr_pos, double curr_time_sec, double curr_speed_kmh,
    double gate_half_width_m) const {
    std::vector<VirtualGatePassEvent> events;
    if (!loaded_) return events;
    const Twd97Coord p0 = GeoProjection::wgs84ToTwd97(prev_pos.lon, prev_pos.lat);
    const Twd97Coord p1 = GeoProjection::wgs84ToTwd97(curr_pos.lon, curr_pos.lat);
    const double seg_len = GeoProjection::planarDistance(p0.x, p0.y, p1.x, p1.y);
    if (seg_len < 0.5 || seg_len > 500.0) return events;

    const double move_hdg = GeoProjection::planarBearingDeg(p0.x, p0.y, p1.x, p1.y);
    const double pad = gate_half_width_m + 40.0;
    const Twd97Box box{
        std::min(p0.x, p1.x) - pad, std::min(p0.y, p1.y) - pad,
        std::max(p0.x, p1.x) + pad, std::max(p0.y, p1.y) + pad
    };

    for (const auto& c : collectCamerasInTwd97Box(box)) {
        if (angleDiffDeg(move_hdg, c.heading_deg) > 45.0) continue;
        const double rad = c.heading_deg * 3.14159265358979323846 / 180.0;
        const double fx = std::sin(rad), fy = std::cos(rad);
        const double rx = fy, ry = -fx;

        const double s0 = (p0.x - c.x) * fx + (p0.y - c.y) * fy;
        const double s1 = (p1.x - c.x) * fx + (p1.y - c.y) * fy;
        if (s0 > 0.0 || s1 < 0.0 || std::abs(s1 - s0) < 1e-6) continue;

        const double t = std::clamp(-s0 / (s1 - s0), 0.0, 1.0);
        const double cx = p0.x + t * (p1.x - p0.x);
        const double cy = p0.y + t * (p1.y - p0.y);
        const double lat_off = std::abs((cx - c.x) * rx + (cy - c.y) * ry);
        if (lat_off > gate_half_width_m) continue;

        VirtualGatePassEvent ev{};
        ev.camera_id = c.camera_id;
        ev.camera_location = c.wgs84;
        ev.crossing_point = GeoProjection::twd97ToWgs84(cx, cy);
        ev.timestamp_sec = prev_time_sec + t * (curr_time_sec - prev_time_sec);
        ev.pass_speed_kmh = prev_speed_kmh + t * (curr_speed_kmh - prev_speed_kmh);
        ev.speed_limit_kmh = c.speed_limit_kmh;
        ev.speed_delta_kmh = (c.speed_limit_kmh > 0) ? (ev.pass_speed_kmh - c.speed_limit_kmh) : 0.0;
        ev.lateral_offset_m = lat_off;
        ev.camera_type = c.camera_type;
        ev.section_length_m = c.section_length_m;
        events.push_back(ev);
    }
    return events;
}

std::vector<CctvStation> SqliteAlertEngine::findNearbyCctv(Wgs84Coord center, double radius_m) const {
    std::vector<CctvStation> out;
    if (!loaded_) return out;
    const Twd97Coord c = GeoProjection::wgs84ToTwd97(center.lon, center.lat);
    for (const auto& st : cctv_stations_) {
        if (GeoProjection::planarDistance(c.x, c.y, st.twd97.x, st.twd97.y) <= radius_m) {
            out.push_back(st);
        }
    }
    std::sort(out.begin(), out.end(), [&](const auto& a, const auto& b) {
        return GeoProjection::planarDistance(c.x, c.y, a.twd97.x, a.twd97.y) <
               GeoProjection::planarDistance(c.x, c.y, b.twd97.x, b.twd97.y);
    });
    return out;
}

} // namespace shiori

