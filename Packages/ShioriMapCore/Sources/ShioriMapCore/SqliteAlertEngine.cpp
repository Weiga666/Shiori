#include "ShioriMapCore/SqliteAlertEngine.hpp"
#include "ShioriMapCore/SnetRoadGraph.hpp"
#include <sqlite3.h>
#include <algorithm>
#include <bit>
#include <cmath>
#include <cstring>
#include <numeric>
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

std::string buildEnforcementTagsLabel(uint32_t tags) {
    struct TagText { uint32_t bit; const char* zh; };
    static constexpr TagText kOrder[] = {
        {kTagRedLight, "\xE9\x97\x96\xE7\xB4\x85\xE7\x87\x88"},                                     // 闖紅燈
        {kTagPedestrianYield, "\xE6\x9C\xAA\xE7\xA6\xAE\xE8\xAE\x93\xE8\xA1\x8C\xE4\xBA\xBA"},       // 未禮讓行人
        {kTagSignViolation, "\xE6\x9C\xAA\xE4\xBE\x9D\xE6\xA8\x99\xE8\xAA\x8C\xE6\xA8\x99\xE7\xB7\x9A"}, // 未依標誌標線
        {kTagDoubleWhiteLine, "\xE8\xB7\xA8\xE8\xB6\x8A\xE9\x9B\x99\xE7\x99\xBD\xE7\xB7\x9A"},       // 跨越雙白線
        {kTagImproperTurn, "\xE9\x81\x95\xE8\xA6\x8F\xE8\xBD\x89\xE5\xBD\x8E"},                      // 違規轉彎
        {kTagScooterTwoStage, "\xE6\x9C\xAA\xE5\x85\xA9\xE6\xAE\xB5\xE5\xBC\x8F\xE5\xB7\xA6\xE8\xBD\x89"}, // 未兩段式左轉
        {kTagScooterBox, "\xE4\xBD\x94\xE7\x94\xA8\xE6\xA9\x9F\xE8\xBB\x8A\xE5\x81\x9C\xE7\xAD\x89\xE5\x8D\x80"}, // 佔用機車停等區
        {kTagBoxJunction, "\xE6\x9C\xAA\xE4\xBF\x9D\xE6\x8C\x81\xE8\xB7\xAF\xE5\x8F\xA3\xE6\xB7\xA8\xE7\xA9\xBA"}, // 未保持路口淨空
        {kTagIllegalUturn, "\xE9\x81\x95\xE8\xA6\x8F\xE8\xBF\xB4\xE8\xBD\x89"},                      // 違規迴轉
        {kTagNoise, "\xE5\x99\xAA\xE9\x9F\xB3\xE5\x8F\x96\xE7\xB7\xA0"},                             // 噪音取締
        {kTagDoubleYellowLine, "\xE8\xB7\xA8\xE8\xB6\x8A\xE9\x9B\x99\xE9\xBB\x83\xE7\xB7\x9A"},      // 跨越雙黃線
        {kTagChannelization, "\xE8\xB7\xA8\xE8\xB6\x8A\xE6\xA7\xBD\xE5\x8C\x96\xE7\xB7\x9A"},        // 跨越槽化線
    };
    std::string out;
    for (const auto& t : kOrder) {
        if ((tags & t.bit) != 0u) {
            if (!out.empty()) out += "\xE3\x80\x81"; // 、
            out += t.zh;
        }
    }
    return out;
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
            c.display_wgs84 = c.wgs84;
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
            cameras_by_state_[dstate].push_back({idx, c.dist_along_link_m});
            const int32_t gx = static_cast<int32_t>(std::floor(c.x / 1000.0));
            const int32_t gy = static_cast<int32_t>(std::floor(c.y / 1000.0));
            camera_grid_[gridKey(gx, gy)].push_back(idx);
            cameras_.push_back(std::move(c));
        }
        sqlite3_finalize(st);
    }

    // Shared-deck / gore sibling binding for point cameras (FixedSpeed, MobileSpeed, RedLight, RedLightSpeed, AI):
    // On wide elevated viaducts/bridges/highways where a mainline and off-ramp/on-ramp split from (or merge into)
    // the exact same node on the same vertical deck (<= 9.5m laterally, same elevation/tunnel, same direction <= 25 deg,
    // compatible fast/slow lane class), bind the camera onto the parallel sibling link as well so both mainline and
    // off-ramp traffic reliably receive the alert (e.g. 新港社大道 northbound viaduct split L#99356 <-> L#431593).
    // Section speed gates (`SectionStart`/`SectionEnd`) are intentionally excluded to avoid false zone entry on off-ramps.
    if (road_graph && road_graph->isOpen() && !cameras_.empty()) {
        const auto adj = road_graph->adjEdges();
        auto projectOntoPolyline = [](double px, double py, const std::vector<Twd97Coord>& poly,
                                      double& out_dist, double& out_off_u, double& out_total, double& out_seg_brg) -> bool {
            if (poly.size() < 2) return false;
            out_dist = 1e9;
            out_off_u = 0.0;
            out_seg_brg = 0.0;
            double cum = 0.0;
            for (size_t i = 0; i + 1 < poly.size(); ++i) {
                const double x1 = poly[i].x, y1 = poly[i].y;
                const double x2 = poly[i + 1].x, y2 = poly[i + 1].y;
                const double dx = x2 - x1, dy = y2 - y1;
                const double l2 = dx * dx + dy * dy;
                const double seg_len = std::sqrt(l2);
                const double t = (l2 < 1e-12) ? 0.0 : std::clamp(((px - x1) * dx + (py - y1) * dy) / l2, 0.0, 1.0);
                const double qx = x1 + t * dx, qy = y1 + t * dy;
                const double d = std::hypot(px - qx, py - qy);
                if (d < out_dist) {
                    out_dist = d;
                    out_off_u = cum + t * seg_len;
                    out_seg_brg = GeoProjection::planarBearingDeg(x1, y1, x2, y2);
                }
                cum += seg_len;
            }
            out_total = cum;
            return out_total > 0.5;
        };

        auto tryBindSiblingsAtNode = [&](uint32_t cam_idx, const SpeedCameraRecord& c, const SnetLink& lnk,
                                         uint32_t nd_id, bool is_split_entry) {
            if (nd_id >= road_graph->nodeCount()) return;
            const auto& nd = road_graph->node(nd_id);
            for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                const auto& e = adj[ei];
                if (e.link_id == c.global_link_id || e.link_id >= road_graph->linkCount()) continue;
                const bool sib_fwd = is_split_entry ? (e.forward_se != 0) : (e.forward_se == 0);
                const auto& sib_lnk = road_graph->link(e.link_id);
                if (!(sib_fwd ? sib_lnk.allowSE() : sib_lnk.allowES())) continue;
                if (sib_lnk.isElevated() != lnk.isElevated() || sib_lnk.isTunnel() != lnk.isTunnel()) continue;
                if ((lnk.isFastLane() && sib_lnk.isSlowLane()) || (lnk.isSlowLane() && sib_lnk.isFastLane())) continue;

                const uint32_t sib_dstate = (e.link_id << 1) | (sib_fwd ? 0u : 1u);
                auto& bucket = cameras_by_state_[sib_dstate];
                bool already_bound = false;
                for (const auto& b : bucket) {
                    if (b.cam_idx == cam_idx) { already_bound = true; break; }
                }
                if (already_bound) continue;

                const auto sib_poly = road_graph->linkPolyline(e.link_id);
                double best_d = 1e9, off_u = 0.0, total_len = 0.0, seg_brg = 0.0;
                if (!projectOntoPolyline(c.x, c.y, sib_poly, best_d, off_u, total_len, seg_brg)) continue;

                // Tiered shared-deck / gore sibling lateral threshold:
                // - Standard same-deck splits/merges (surface or non-ramp): <= 9.5m laterally, <= 25 deg heading.
                // - Elevated viaduct/bridge/freeway/expressway ramp<->mainline gores (e.g. 新港社大道 cam 6932 at
                //   13.25m on elevated on-ramp 431598, 台74 大里一/南屯二, 市民大道建國匝道, 國3南州, 國10仁武):
                //   wide elevated merge/split decks physically span 10-15.5m between centerlines while running
                //   nearly parallel on the same elevated structure (strict <= 15.5m & <= 18 deg heading guard).
                const bool is_elevated_ramp_gore =
                    lnk.isElevated() && sib_lnk.isElevated() && (lnk.isRamp() != sib_lnk.isRamp());
                const double max_lat_m = is_elevated_ramp_gore ? 15.5 : 9.5;
                const double max_ang_deg = is_elevated_ramp_gore ? 18.0 : 25.0;
                if (best_d > max_lat_m) continue;

                double sib_brg = sib_fwd ? seg_brg : std::fmod(seg_brg + 180.0, 360.0);
                if (angleDiffDeg(c.heading_deg, sib_brg) > max_ang_deg) continue;

                const double sib_dist_along = sib_fwd ? off_u : (total_len - off_u);
                if (is_split_entry && total_len > 15.0 && sib_dist_along >= total_len - 0.5) continue;
                if (!is_split_entry && total_len > 15.0 && sib_dist_along <= 0.5) continue;

                const uint16_t clamped_off = static_cast<uint16_t>(
                    std::clamp(std::llround(sib_dist_along), 0LL, static_cast<long long>(sib_lnk.length_m)));
                bucket.push_back({cam_idx, clamped_off});
            }
        };

        for (uint32_t idx = 0; idx < static_cast<uint32_t>(cameras_.size()); ++idx) {
            const auto& c = cameras_[idx];
            if (c.isSection() || c.global_link_id >= road_graph->linkCount()) continue;
            const auto& lnk = road_graph->link(c.global_link_id);
            const uint32_t entry_node = c.forward_se ? lnk.u_node : lnk.v_node;
            const uint32_t exit_node = c.forward_se ? lnk.v_node : lnk.u_node;
            tryBindSiblingsAtNode(idx, c, lnk, entry_node, true);
            tryBindSiblingsAtNode(idx, c, lnk, exit_node, false);
        }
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

    // Build merged map-display camera index:
    // - Section speed gates (`SectionStart`/`SectionEnd`) ALWAYS keep exact 1:1 records.
    // - Same-type, same-speed point cameras (`FixedSpeed`, `MobileSpeed`, `RedLight`, `RedLightSpeed`)
    //   on parallel fast/slow lanes in the same direction (same link+dir within 35m OR <= 22m & heading diff <= 25 deg)
    //   are merged into a SINGLE centroid map marker while keeping opposite directions, different types, and
    //   different speed limits strictly separate.
    // - Multi-direction AI enforcement cameras at the same intersection are merged into a SINGLE
    //   centroid marker for map display & tap inspection, while directional `cameras_` stays 100% intact
    //   for exact approach detection and voice announcements!
    {
        display_cameras_.reserve(cameras_.size());
        std::vector<uint32_t> ai_cam_indices;
        ai_cam_indices.reserve(3072);
        std::vector<uint32_t> point_cam_indices;
        point_cam_indices.reserve(cameras_.size());

        for (uint32_t idx = 0; idx < static_cast<uint32_t>(cameras_.size()); ++idx) {
            const auto& c = cameras_[idx];
            if (c.camera_type == CameraType::AiEnforcement) {
                ai_cam_indices.push_back(idx);
            } else if (c.isSection()) {
                const uint32_t didx = static_cast<uint32_t>(display_cameras_.size());
                display_cameras_.push_back(c);
                camera_id_to_display_idx_[c.camera_id] = didx;
                const int32_t gx = static_cast<int32_t>(std::floor(c.x / 1000.0));
                const int32_t gy = static_cast<int32_t>(std::floor(c.y / 1000.0));
                display_camera_grid_[gridKey(gx, gy)].push_back(didx);
            } else {
                point_cam_indices.push_back(idx);
            }
        }

        // Merge same-type, same-speed-limit, same-direction parallel fast/slow lane point cameras
        const size_t n_pt = point_cam_indices.size();
        if (n_pt > 0) {
            std::vector<size_t> p_uf(n_pt);
            std::iota(p_uf.begin(), p_uf.end(), 0);
            std::vector<std::vector<size_t>> p_members(n_pt);
            for (size_t i = 0; i < n_pt; ++i) p_members[i].push_back(i);

            auto findPtRoot = [&](size_t x) {
                while (p_uf[x] != x) { p_uf[x] = p_uf[p_uf[x]]; x = p_uf[x]; }
                return x;
            };
            auto tryUnitePt = [&](size_t a, size_t b) {
                a = findPtRoot(a);
                b = findPtRoot(b);
                if (a == b) return;
                // Diameter-bounded (<= 45m) & heading-consistent (<= 30 deg) union to prevent chain drift
                constexpr double kMaxDiam2 = 45.0 * 45.0;
                for (size_t ia : p_members[a]) {
                    const auto& ca = cameras_[point_cam_indices[ia]];
                    for (size_t ib : p_members[b]) {
                        const auto& cb = cameras_[point_cam_indices[ib]];
                        if (ca.camera_type != cb.camera_type || ca.speed_limit_kmh != cb.speed_limit_kmh) return;
                        const double dx = ca.x - cb.x, dy = ca.y - cb.y;
                        if (dx * dx + dy * dy > kMaxDiam2) return;
                        const bool same_link_dir = (ca.global_link_id != 0u && ca.global_link_id == cb.global_link_id &&
                                                    ca.forward_se == cb.forward_se);
                        if (!same_link_dir && angleDiffDeg(ca.heading_deg, cb.heading_deg) > 30.0) return;
                    }
                }
                if (p_members[a].size() < p_members[b].size()) std::swap(a, b);
                p_uf[b] = a;
                p_members[a].insert(p_members[a].end(), p_members[b].begin(), p_members[b].end());
                p_members[b].clear();
            };

            // Pass A: Same global_link_id + same forward_se within <= 35m offset or planar distance
            std::unordered_map<uint32_t, std::vector<size_t>> by_dstate;
            by_dstate.reserve(n_pt);
            for (size_t i = 0; i < n_pt; ++i) {
                const auto& c = cameras_[point_cam_indices[i]];
                if (c.global_link_id != 0u) {
                    const uint32_t dstate = (c.global_link_id << 1) | (c.forward_se ? 0u : 1u);
                    by_dstate[dstate].push_back(i);
                }
            }
            for (const auto& [ds, vec] : by_dstate) {
                for (size_t ii = 0; ii < vec.size(); ++ii) {
                    const auto& ci = cameras_[point_cam_indices[vec[ii]]];
                    for (size_t jj = ii + 1; jj < vec.size(); ++jj) {
                        const auto& cj = cameras_[point_cam_indices[vec[jj]]];
                        if (ci.camera_type != cj.camera_type || ci.speed_limit_kmh != cj.speed_limit_kmh) continue;
                        const int off_diff = std::abs(static_cast<int>(ci.dist_along_link_m) - static_cast<int>(cj.dist_along_link_m));
                        const double d2 = (ci.x - cj.x) * (ci.x - cj.x) + (ci.y - cj.y) * (ci.y - cj.y);
                        if (off_diff <= 35 || d2 <= 35.0 * 35.0) {
                            tryUnitePt(vec[ii], vec[jj]);
                        }
                    }
                }
            }

            // Pass B: Local 50m spatial hash for parallel lanes (<= 22m & heading diff <= 25 deg)
            std::unordered_map<int64_t, std::vector<size_t>> pt_small_grid;
            pt_small_grid.reserve(n_pt);
            for (size_t i = 0; i < n_pt; ++i) {
                const auto& c = cameras_[point_cam_indices[i]];
                const int32_t cx = static_cast<int32_t>(std::floor(c.x / 50.0));
                const int32_t cy = static_cast<int32_t>(std::floor(c.y / 50.0));
                pt_small_grid[gridKey(cx, cy)].push_back(i);
            }
            for (size_t i = 0; i < n_pt; ++i) {
                const auto& ci = cameras_[point_cam_indices[i]];
                const int32_t cx = static_cast<int32_t>(std::floor(ci.x / 50.0));
                const int32_t cy = static_cast<int32_t>(std::floor(ci.y / 50.0));
                for (int32_t ox = -1; ox <= 1; ++ox) {
                    for (int32_t oy = -1; oy <= 1; ++oy) {
                        auto it = pt_small_grid.find(gridKey(cx + ox, cy + oy));
                        if (it == pt_small_grid.end()) continue;
                        for (size_t j : it->second) {
                            if (j <= i) continue;
                            const auto& cj = cameras_[point_cam_indices[j]];
                            if (ci.camera_type != cj.camera_type || ci.speed_limit_kmh != cj.speed_limit_kmh) continue;
                            const double dx = ci.x - cj.x, dy = ci.y - cj.y;
                            if (dx * dx + dy * dy <= 22.0 * 22.0 && angleDiffDeg(ci.heading_deg, cj.heading_deg) <= 25.0) {
                                tryUnitePt(i, j);
                            }
                        }
                    }
                }
            }

            // Materialize 1 merged display marker per point-camera cluster
            for (size_t r = 0; r < n_pt; ++r) {
                if (findPtRoot(r) != r || p_members[r].empty()) continue;
                const auto& grp = p_members[r];
                if (grp.size() == 1) {
                    const auto& c = cameras_[point_cam_indices[grp[0]]];
                    const uint32_t didx = static_cast<uint32_t>(display_cameras_.size());
                    display_cameras_.push_back(c);
                    camera_id_to_display_idx_[c.camera_id] = didx;
                    const int32_t gx = static_cast<int32_t>(std::floor(c.x / 1000.0));
                    const int32_t gy = static_cast<int32_t>(std::floor(c.y / 1000.0));
                    display_camera_grid_[gridKey(gx, gy)].push_back(didx);
                    continue;
                }

                double sum_x = 0.0, sum_y = 0.0;
                uint32_t union_tags = 0;
                int32_t rep_id = INT32_MAX;
                size_t rep_cam_idx = point_cam_indices[grp[0]];
                std::string best_label;
                std::string best_road;

                for (size_t li : grp) {
                    const auto& c = cameras_[point_cam_indices[li]];
                    sum_x += c.x;
                    sum_y += c.y;
                    union_tags |= c.enforcement_tags;
                    if (c.camera_id < rep_id) {
                        rep_id = c.camera_id;
                        rep_cam_idx = point_cam_indices[li];
                    }
                    if (c.enforcement_label.size() > best_label.size()) best_label = c.enforcement_label;
                    if (best_road.empty() && !c.road_name.empty()) best_road = c.road_name;
                }

                SpeedCameraRecord merged = cameras_[rep_cam_idx];
                merged.x = sum_x / static_cast<double>(grp.size());
                merged.y = sum_y / static_cast<double>(grp.size());
                merged.wgs84 = GeoProjection::twd97ToWgs84(merged.x, merged.y);
                merged.display_wgs84 = merged.wgs84;
                merged.enforcement_tags = union_tags;
                merged.enforcement_tag_count = static_cast<uint8_t>(std::popcount(union_tags));
                std::string rebuilt_lbl = buildEnforcementTagsLabel(union_tags);
                if (rebuilt_lbl.size() >= best_label.size() && !rebuilt_lbl.empty()) {
                    merged.enforcement_label = std::move(rebuilt_lbl);
                } else if (!best_label.empty()) {
                    merged.enforcement_label = std::move(best_label);
                }
                if (merged.road_name.empty() && !best_road.empty()) {
                    merged.road_name = std::move(best_road);
                }

                const uint32_t didx = static_cast<uint32_t>(display_cameras_.size());
                for (size_t li : grp) {
                    auto& orig_cam = cameras_[point_cam_indices[li]];
                    orig_cam.display_wgs84 = merged.wgs84;
                    camera_id_to_display_idx_[orig_cam.camera_id] = didx;
                }
                const int32_t gx = static_cast<int32_t>(std::floor(merged.x / 1000.0));
                const int32_t gy = static_cast<int32_t>(std::floor(merged.y / 1000.0));
                display_camera_grid_[gridKey(gx, gy)].push_back(didx);
                display_cameras_.push_back(std::move(merged));
            }
        }

        const size_t n_ai = ai_cam_indices.size();
        if (n_ai > 0) {
            std::vector<size_t> uf(n_ai);
            std::iota(uf.begin(), uf.end(), 0);
            std::vector<std::vector<size_t>> members(n_ai);
            for (size_t i = 0; i < n_ai; ++i) members[i].push_back(i);

            auto findRoot = [&](size_t x) {
                while (uf[x] != x) { uf[x] = uf[uf[x]]; x = uf[x]; }
                return x;
            };
            // Diameter-bounded union (<= 70m) so transitive chains can NEVER merge adjacent distinct intersections!
            auto tryUnite = [&](size_t a, size_t b, double max_diam_m = 70.0) {
                a = findRoot(a);
                b = findRoot(b);
                if (a == b) return;
                const double max_d2 = max_diam_m * max_diam_m;
                for (size_t ia : members[a]) {
                    const auto& ca = cameras_[ai_cam_indices[ia]];
                    for (size_t ib : members[b]) {
                        const auto& cb = cameras_[ai_cam_indices[ib]];
                        const double dx = ca.x - cb.x;
                        const double dy = ca.y - cb.y;
                        if (dx * dx + dy * dy > max_d2) return;
                    }
                }
                if (members[a].size() < members[b].size()) std::swap(a, b);
                uf[b] = a;
                members[a].insert(members[a].end(), members[b].begin(), members[b].end());
                members[b].clear();
            };

            // Pass 1: Topology-based grouping via road_graph intersection exit nodes
            if (road_graph && road_graph->isOpen()) {
                std::unordered_map<uint32_t, std::vector<size_t>> by_exit_node;
                by_exit_node.reserve(n_ai);
                std::vector<uint32_t> exit_nodes(n_ai, UINT32_MAX);
                for (size_t i = 0; i < n_ai; ++i) {
                    const auto& c = cameras_[ai_cam_indices[i]];
                    if (c.global_link_id < road_graph->linkCount()) {
                        const auto& cl = road_graph->link(c.global_link_id);
                        const uint32_t en = c.forward_se ? cl.v_node : cl.u_node;
                        exit_nodes[i] = en;
                        by_exit_node[en].push_back(i);
                    }
                }
                // 1a. Exact same intersection exit node
                for (const auto& [nd_id, vec] : by_exit_node) {
                    for (size_t k = 1; k < vec.size(); ++k) tryUnite(vec[0], vec[k], 70.0);
                }
                // 1b. Exit nodes directly connected by 1 intersection-box link (junction_connector <= 45m or link <= 28m)
                const auto adj = road_graph->adjEdges();
                for (size_t i = 0; i < n_ai; ++i) {
                    const uint32_t en = exit_nodes[i];
                    if (en >= road_graph->nodeCount()) continue;
                    const auto& nd = road_graph->node(en);
                    for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                        const auto& e = adj[ei];
                        if (e.link_id >= road_graph->linkCount()) continue;
                        const auto& l = road_graph->link(e.link_id);
                        if (!((l.isJunctionConnector() && l.length_m <= 45u) || l.length_m <= 28u)) continue;
                        auto it = by_exit_node.find(e.to_node);
                        if (it == by_exit_node.end()) continue;
                        const auto& ci = cameras_[ai_cam_indices[i]];
                        for (size_t j : it->second) {
                            const auto& cj = cameras_[ai_cam_indices[j]];
                            const double dx = ci.x - cj.x, dy = ci.y - cj.y;
                            if (dx * dx + dy * dy <= 55.0 * 55.0) {
                                tryUnite(i, j, 70.0);
                            }
                        }
                    }
                }
            }

            // Pass 2: Local 50m spatial hash for tight same-intersection parallel lanes / opposing approaches (<= 25m)
            std::unordered_map<int64_t, std::vector<size_t>> ai_small_grid;
            ai_small_grid.reserve(n_ai);
            for (size_t i = 0; i < n_ai; ++i) {
                const auto& c = cameras_[ai_cam_indices[i]];
                const int32_t cx = static_cast<int32_t>(std::floor(c.x / 50.0));
                const int32_t cy = static_cast<int32_t>(std::floor(c.y / 50.0));
                ai_small_grid[gridKey(cx, cy)].push_back(i);
            }
            for (size_t i = 0; i < n_ai; ++i) {
                const auto& ci = cameras_[ai_cam_indices[i]];
                const int32_t cx = static_cast<int32_t>(std::floor(ci.x / 50.0));
                const int32_t cy = static_cast<int32_t>(std::floor(ci.y / 50.0));
                for (int32_t ox = -1; ox <= 1; ++ox) {
                    for (int32_t oy = -1; oy <= 1; ++oy) {
                        auto it = ai_small_grid.find(gridKey(cx + ox, cy + oy));
                        if (it == ai_small_grid.end()) continue;
                        for (size_t j : it->second) {
                            if (j <= i) continue;
                            const auto& cj = cameras_[ai_cam_indices[j]];
                            const double dx = ci.x - cj.x, dy = ci.y - cj.y;
                            if (dx * dx + dy * dy <= 25.0 * 25.0) {
                                tryUnite(i, j, 70.0);
                            }
                        }
                    }
                }
            }

            // Materialize 1 merged display marker per cluster & stamp centroid onto each member's display_wgs84
            for (size_t r = 0; r < n_ai; ++r) {
                if (findRoot(r) != r || members[r].empty()) continue;
                const auto& grp = members[r];
                double sum_x = 0.0, sum_y = 0.0;
                uint32_t union_tags = 0;
                uint8_t max_spd = 0;
                int32_t rep_id = INT32_MAX;
                size_t rep_cam_idx = ai_cam_indices[grp[0]];
                std::string road_a, road_b;
                std::string fallback_label;

                for (size_t li : grp) {
                    const auto& c = cameras_[ai_cam_indices[li]];
                    sum_x += c.x;
                    sum_y += c.y;
                    union_tags |= c.enforcement_tags;
                    max_spd = std::max(max_spd, c.speed_limit_kmh);
                    if (c.camera_id < rep_id) {
                        rep_id = c.camera_id;
                        rep_cam_idx = ai_cam_indices[li];
                    }
                    if (!c.road_name.empty()) {
                        if (road_a.empty()) road_a = c.road_name;
                        else if (road_b.empty() && c.road_name != road_a) road_b = c.road_name;
                    }
                    if (fallback_label.empty() && !c.enforcement_label.empty()) {
                        fallback_label = c.enforcement_label;
                    }
                }

                SpeedCameraRecord merged = cameras_[rep_cam_idx];
                merged.x = sum_x / static_cast<double>(grp.size());
                merged.y = sum_y / static_cast<double>(grp.size());
                merged.wgs84 = GeoProjection::twd97ToWgs84(merged.x, merged.y);
                merged.display_wgs84 = merged.wgs84;
                merged.speed_limit_kmh = max_spd;
                merged.enforcement_tags = union_tags;
                merged.enforcement_tag_count = static_cast<uint8_t>(std::popcount(union_tags));
                std::string rebuilt_lbl = buildEnforcementTagsLabel(union_tags);
                merged.enforcement_label = !rebuilt_lbl.empty() ? std::move(rebuilt_lbl) : fallback_label;
                if (!road_a.empty() && !road_b.empty()) {
                    merged.road_name = road_a + " \xC3\x97 " + road_b; // ×
                } else if (!road_a.empty()) {
                    merged.road_name = road_a;
                }

                const uint32_t didx = static_cast<uint32_t>(display_cameras_.size());
                for (size_t li : grp) {
                    auto& orig_cam = cameras_[ai_cam_indices[li]];
                    orig_cam.display_wgs84 = merged.wgs84;
                    camera_id_to_display_idx_[orig_cam.camera_id] = didx;
                }
                const int32_t gx = static_cast<int32_t>(std::floor(merged.x / 1000.0));
                const int32_t gy = static_cast<int32_t>(std::floor(merged.y / 1000.0));
                display_camera_grid_[gridKey(gx, gy)].push_back(didx);
                display_cameras_.push_back(std::move(merged));
            }
        }
    }

    loaded_ = true;
    return true;
}

void SqliteAlertEngine::close() noexcept {
    loaded_ = false;
    cameras_.clear();
    id_to_idx_.clear();
    cameras_by_state_.clear();
    camera_grid_.clear();
    display_cameras_.clear();
    display_camera_grid_.clear();
    camera_id_to_display_idx_.clear();
    section_corridors_.clear();
    cctv_stations_.clear();
    alerts_epoch_.clear();
}

std::optional<SpeedCameraRecord> SqliteAlertEngine::findCameraById(int32_t camera_id) const noexcept {
    auto it = id_to_idx_.find(camera_id);
    if (it == id_to_idx_.end()) return std::nullopt;
    return cameras_[it->second];
}

std::optional<SpeedCameraRecord> SqliteAlertEngine::findDisplayCameraById(int32_t camera_id) const noexcept {
    auto it = camera_id_to_display_idx_.find(camera_id);
    if (it != camera_id_to_display_idx_.end() && it->second < display_cameras_.size()) {
        return display_cameras_[it->second];
    }
    return findCameraById(camera_id);
}

std::vector<SpeedCameraRecord> SqliteAlertEngine::collectDisplayCamerasInTwd97Box(const Twd97Box& box) const {
    std::vector<SpeedCameraRecord> out;
    if (!loaded_) return out;
    const int32_t gx0 = static_cast<int32_t>(std::floor(box.min_x / 1000.0));
    const int32_t gx1 = static_cast<int32_t>(std::floor(box.max_x / 1000.0));
    const int32_t gy0 = static_cast<int32_t>(std::floor(box.min_y / 1000.0));
    const int32_t gy1 = static_cast<int32_t>(std::floor(box.max_y / 1000.0));
    for (int32_t gx = gx0; gx <= gx1; ++gx) {
        for (int32_t gy = gy0; gy <= gy1; ++gy) {
            auto it = display_camera_grid_.find(gridKey(gx, gy));
            if (it == display_camera_grid_.end()) continue;
            for (uint32_t idx : it->second) {
                const auto& c = display_cameras_[idx];
                if (c.x >= box.min_x && c.x <= box.max_x && c.y >= box.min_y && c.y <= box.max_y) {
                    out.push_back(c);
                }
            }
        }
    }
    return out;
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

void SqliteAlertEngine::deduplicateApproachingAlerts(std::vector<ApproachingCameraAlert>& out) const {
    if (out.size() < 2) return;
    std::vector<ApproachingCameraAlert> kept;
    kept.reserve(out.size());
    constexpr double kMaxPhysDist2 = 45.0 * 45.0;

    for (auto& cand : out) {
        if (cand.camera.isSection()) {
            kept.push_back(std::move(cand));
            continue;
        }
        bool merged = false;
        for (auto& k : kept) {
            if (k.camera.isSection()) continue;
            if (k.camera.camera_type != cand.camera.camera_type) continue;
            if (k.camera.speed_limit_kmh != cand.camera.speed_limit_kmh) continue;
            if (std::abs(k.distance_m - cand.distance_m) > 35.0) continue;
            const double dx = k.camera.x - cand.camera.x;
            const double dy = k.camera.y - cand.camera.y;
            if (dx * dx + dy * dy > kMaxPhysDist2) continue;
            const bool same_link = (k.camera.global_link_id != 0u && k.camera.global_link_id == cand.camera.global_link_id);
            if (!same_link && angleDiffDeg(k.camera.heading_deg, cand.camera.heading_deg) > 30.0) continue;

            // Merge enforcement tags & keep richer label on the closer alert `k`
            const uint32_t union_tags = k.camera.enforcement_tags | cand.camera.enforcement_tags;
            if (union_tags != k.camera.enforcement_tags) {
                k.camera.enforcement_tags = union_tags;
                k.camera.enforcement_tag_count = static_cast<uint8_t>(std::popcount(union_tags));
                std::string rebuilt = buildEnforcementTagsLabel(union_tags);
                if (!rebuilt.empty()) k.camera.enforcement_label = std::move(rebuilt);
            }
            if (cand.camera.enforcement_label.size() > k.camera.enforcement_label.size()) {
                k.camera.enforcement_label = cand.camera.enforcement_label;
            }
            if (k.camera.road_name.empty() && !cand.camera.road_name.empty()) {
                k.camera.road_name = cand.camera.road_name;
            }
            merged = true;
            break;
        }
        if (!merged) {
            kept.push_back(std::move(cand));
        }
    }
    out = std::move(kept);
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
    deduplicateApproachingAlerts(out);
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
            for (const auto& binding : it->second) {
                const auto& c = cameras_[binding.cam_idx];
                const double c_pos = std::clamp<double>(binding.dist_along_link_m, 0.0, len);
                const double d_ahead = acc_dist + (c_pos - traveled_on_link);
                if (d_ahead >= -15.0 && d_ahead <= lookahead_m && seen_ids.insert(c.camera_id).second) {
                    out.push_back(makeAlert(c, std::max(0.0, d_ahead), speed_kmh));
                }
            }
        }
        acc_dist += std::max(0.0, len - traveled_on_link);
    }

    std::sort(out.begin(), out.end(), [](const auto& a, const auto& b) { return a.distance_m < b.distance_m; });
    deduplicateApproachingAlerts(out);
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
            for (const auto& binding : it->second) {
                const auto& c = cameras_[binding.cam_idx];
                const double c_pos = std::clamp<double>(binding.dist_along_link_m, 0.0, len);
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
        // Count legal forward-drivable outgoing alternatives (excluding current link) to detect unique continuations
        // across bridges, viaduct abutments, tunnels, and sharp mountain/ramp curves!
        int legal_out_count = 0;
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const auto& e = edges[ei];
            if (e.link_id == cur.link_id) continue;
            const auto& nl = graph.link(e.link_id);
            if (e.forward_se ? nl.allowSE() : nl.allowES()) ++legal_out_count;
        }
        uint32_t best_gl = UINT32_MAX;
        bool best_fwd = true;
        double best_score = 1e9;
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const auto& e = edges[ei];
            if (e.link_id == cur.link_id) continue;
            const auto& nl = graph.link(e.link_id);
            if (!(e.forward_se ? nl.allowSE() : nl.allowES())) continue;
            const bool same_road_name = (nl.name_str_off != 0 && nl.name_str_off == lnk.name_str_off);
            const bool continuous_highway = (start_lnk.frc <= 1 && nl.frc <= 1 && !nl.isRamp());
            // In free-drive Cruise mode (no active route), a car on a non-ramp surface road must NEVER climb
            // onto an elevated on-ramp to fire elevated expressway cameras/section speed zones ahead!
            if (!start_lnk.isRamp() && nl.isRamp() && nl.isElevated() != start_elev) continue;
            const bool bridge_or_abutment_continuation =
                continuous_highway || same_road_name || (legal_out_count == 1) || start_lnk.isRamp();
            if (!bridge_or_abutment_continuation && nl.isElevated() != start_elev) continue;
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
            const double max_ang = (legal_out_count == 1 || same_road_name) ? 75.0 : 48.0;
            if (ang > max_ang) continue;
            double score = ang;
            if (!start_lnk.isRamp() && nl.isRamp()) score += 35.0;
            if (same_road_name) score -= 18.0;
            if (nl.frc == lnk.frc) score -= 8.0;
            if (nl.isElevated() == lnk.isElevated()) score -= 6.0;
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
    deduplicateApproachingAlerts(out);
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

SectionCorridorFix SqliteAlertEngine::locateOnSectionCorridor(int32_t start_camera_id, Wgs84Coord pos) const {
    SectionCorridorFix fix{};
    if (!loaded_ || start_camera_id <= 0) return fix;
    const SectionSpeedCorridor* corr = nullptr;
    for (const auto& sc : section_corridors_) {
        if (sc.start_camera_id == start_camera_id && sc.polyline.size() >= 2) {
            corr = &sc;
            break;
        }
    }
    if (!corr) return fix;

    const Twd97Coord p = GeoProjection::wgs84ToTwd97(pos.lon, pos.lat);
    double total = 0.0;
    for (size_t i = 0; i + 1 < corr->polyline.size(); ++i) {
        total += GeoProjection::planarDistance(corr->polyline[i].x, corr->polyline[i].y,
                                               corr->polyline[i + 1].x, corr->polyline[i + 1].y);
    }
    if (total < 1.0) return fix;

    double best_d = 1e18, best_along = 0.0, best_brg = 0.0, cum = 0.0;
    for (size_t i = 0; i + 1 < corr->polyline.size(); ++i) {
        const auto& a = corr->polyline[i];
        const auto& b = corr->polyline[i + 1];
        const double dx = b.x - a.x, dy = b.y - a.y;
        const double l2 = dx * dx + dy * dy;
        const double seg = std::sqrt(l2);
        const double t = (l2 < 1e-9) ? 0.0 : std::clamp(((p.x - a.x) * dx + (p.y - a.y) * dy) / l2, 0.0, 1.0);
        const double qx = a.x + t * dx, qy = a.y + t * dy;
        const double d = std::hypot(p.x - qx, p.y - qy);
        if (d < best_d) {
            best_d = d;
            best_along = cum + t * seg;
            best_brg = GeoProjection::planarBearingDeg(a.x, a.y, b.x, b.y);
        }
        cum += seg;
    }
    fix.found = true;
    fix.lateral_m = best_d;
    fix.along_m = best_along;
    fix.remaining_m = std::max(0.0, total - best_along);
    fix.corridor_heading_deg = best_brg;
    return fix;
}

} // namespace shiori

