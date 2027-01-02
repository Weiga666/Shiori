#include "ShioriMapCore/SnetRoadGraph.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <queue>
#include <unordered_map>

namespace shiori {

namespace {

inline double angleDiffDeg(double a, double b) noexcept {
    return std::abs(std::fmod(a - b + 540.0, 360.0) - 180.0);
}

inline std::pair<const SnetKeyIndexPair*, const SnetKeyIndexPair*>
equalRangeKey32(std::span<const SnetKeyIndexPair> arr, uint32_t key) noexcept {
    const auto* beg = arr.data();
    const auto* end = arr.data() + arr.size();
    const auto* lo = std::lower_bound(beg, end, key,
        [](const SnetKeyIndexPair& e, uint32_t k) { return e.key < k; });
    const auto* hi = lo;
    while (hi < end && hi->key == key) ++hi;
    return {lo, hi};
}

inline std::pair<const SnetKey64IndexPair*, const SnetKey64IndexPair*>
equalRangeKey64(std::span<const SnetKey64IndexPair> arr, uint64_t key) noexcept {
    const auto* beg = arr.data();
    const auto* end = arr.data() + arr.size();
    const auto* lo = std::lower_bound(beg, end, key,
        [](const SnetKey64IndexPair& e, uint64_t k) { return e.key < k; });
    const auto* hi = lo;
    while (hi < end && hi->key == key) ++hi;
    return {lo, hi};
}

} // namespace

template <typename T>
std::span<const T> SnetRoadGraph::mapSection(SnetSectionId sid) const noexcept {
    const auto& desc = header_.sections[sid];
    if (desc.count == 0 || desc.byte_size == 0) return {};
    if (desc.offset + desc.byte_size > file_.size()) return {};
    if (desc.count * sizeof(T) > desc.byte_size) return {};
    return {reinterpret_cast<const T*>(file_.data() + desc.offset), static_cast<size_t>(desc.count)};
}

bool SnetRoadGraph::open(const std::filesystem::path& snet_path) {
    close();
    if (!file_.open(snet_path) || file_.size() < sizeof(SnetHeader)) {
        close();
        return false;
    }
    std::memcpy(&header_, file_.data(), sizeof(SnetHeader));
    if (std::memcmp(header_.magic, kSnetMagic, 8) != 0 || header_.version != kSnetVersion) {
        close();
        return false;
    }

    nodes_ = mapSection<SnetNode>(SNET_SEC_NODES);
    links_ = mapSection<SnetLink>(SNET_SEC_LINKS);
    adj_edges_ = mapSection<SnetAdjEdge>(SNET_SEC_ADJ_EDGES);
    shape_pts_ = mapSection<SnetPoint97>(SNET_SEC_SHAPE_PTS);
    grid_offsets_ = mapSection<uint32_t>(SNET_SEC_GRID_OFFSETS);
    grid_links_ = mapSection<uint32_t>(SNET_SEC_GRID_LINKS);
    lm_fwd_ = mapSection<uint16_t>(SNET_SEC_LANDMARK_FWD);
    lm_bwd_ = mapSection<uint16_t>(SNET_SEC_LANDMARK_BWD);
    static_prohibited_ = mapSection<uint64_t>(SNET_SEC_STATIC_PROHIBITED);
    time_domains_ = mapSection<SnetTimeDomain>(SNET_SEC_TIME_DOMAINS);
    multi_noturn_ = mapSection<SnetMultiNoTurn>(SNET_SEC_MULTI_NOTURN);
    noturn_by_exit_ = mapSection<SnetKeyIndexPair>(SNET_SEC_NOTURN_BY_EXIT);
    noturn_by_entry_ = mapSection<SnetKeyIndexPair>(SNET_SEC_NOTURN_BY_ENTRY);
    hook_turns_ = mapSection<uint32_t>(SNET_SEC_HOOK_TURNS);
    lane_conns_ = mapSection<SnetLaneConn>(SNET_SEC_LANE_CONNS);
    lane_targets_ = mapSection<uint32_t>(SNET_SEC_LANE_TARGETS);
    lane_templates_ = mapSection<SnetLaneTemplate>(SNET_SEC_LANE_TEMPLATES);
    signposts_ = mapSection<SnetSignpost>(SNET_SEC_SIGNPOSTS);
    signpost_states_ = mapSection<uint32_t>(SNET_SEC_SIGNPOST_STATES);
    signpost_by_first_ = mapSection<SnetKeyIndexPair>(SNET_SEC_SIGNPOST_BY_FIRST);
    junction_views_ = mapSection<SnetJunctionView>(SNET_SEC_JUNCTION_VIEWS);
    jv_links_ = mapSection<uint32_t>(SNET_SEC_JV_LINKS);
    jv_by_start_ = mapSection<SnetKeyIndexPair>(SNET_SEC_JV_BY_START);
    jv_by_final_ = mapSection<SnetKey64IndexPair>(SNET_SEC_JV_BY_FINAL);
    mileages_ = mapSection<SnetMileage>(SNET_SEC_MILEAGES);
    traffic_td_ = mapSection<SnetTrafficTd>(SNET_SEC_TRAFFIC_TD);
    open_shoulders_ = mapSection<SnetOpenShoulderZone>(SNET_SEC_OPEN_SHOULDERS);
    open_shoulder_scheds_ = mapSection<SnetOpenShoulderSched>(SNET_SEC_OPEN_SHOULDER_SCHEDS);
    open_shoulder_states_ = mapSection<SnetKeyIndexPair>(SNET_SEC_OPEN_SHOULDER_STATES);
    roadkill_ = mapSection<SnetRoadkill>(SNET_SEC_ROADKILL);
    highway_facilities_ = mapSection<SnetHighwayFacility>(SNET_SEC_HIGHWAY_FACILITIES);
    string_pool_ = mapSection<char>(SNET_SEC_STRING_POOL);

    if (nodes_.empty() || links_.empty()) {
        close();
        return false;
    }
    return true;
}

void SnetRoadGraph::close() noexcept {
    nodes_ = {}; links_ = {}; adj_edges_ = {}; shape_pts_ = {};
    grid_offsets_ = {}; grid_links_ = {}; lm_fwd_ = {}; lm_bwd_ = {};
    static_prohibited_ = {}; time_domains_ = {}; multi_noturn_ = {};
    noturn_by_exit_ = {}; noturn_by_entry_ = {}; hook_turns_ = {};
    lane_conns_ = {}; lane_targets_ = {}; lane_templates_ = {};
    signposts_ = {}; signpost_states_ = {}; signpost_by_first_ = {};
    junction_views_ = {}; jv_links_ = {}; jv_by_start_ = {}; jv_by_final_ = {};
    mileages_ = {}; traffic_td_ = {}; open_shoulders_ = {};
    open_shoulder_scheds_ = {}; open_shoulder_states_ = {};
    roadkill_ = {}; highway_facilities_ = {}; string_pool_ = {};
    header_ = SnetHeader{};
    file_.close();
}

std::string SnetRoadGraph::networkEpoch() const {
    if (!isOpen()) return {};
    size_t n = 0;
    while (n < sizeof(header_.network_epoch) && header_.network_epoch[n] != '\0') ++n;
    return std::string(header_.network_epoch, n);
}

bool SnetRoadGraph::isVehicleAllowed(const SnetLink& lnk, VehicleType vt, bool unlock_bigbike_freeway) noexcept {
    switch (vt) {
        case VehicleType::Car:
            return (lnk.allow_mask & kAccessCar) != 0;
        case VehicleType::BigBike:
            if ((lnk.allow_mask & kAccessBigBike) != 0) return true;
            if (unlock_bigbike_freeway && lnk.isFreewayOrFreewayRamp() && (lnk.allow_mask & kAccessCar) != 0) return true;
            return false;
        case VehicleType::Scooter:
            return (lnk.allow_mask & kAccessScooter) != 0;
    }
    return false;
}

std::string_view SnetRoadGraph::stringAt(uint32_t offset) const noexcept {
    if (offset == 0 || offset >= string_pool_.size()) return {};
    const char* s = string_pool_.data() + offset;
    const size_t max_len = string_pool_.size() - offset;
    size_t len = 0;
    while (len < max_len && s[len] != '\0') ++len;
    return {s, len};
}

std::string SnetRoadGraph::roadName(uint32_t name_str_off) const {
    return std::string(stringAt(name_str_off));
}

std::string SnetRoadGraph::routeNumberBadge(uint32_t link_id) const {
    if (link_id >= links_.size()) return {};
    return std::string(stringAt(links_[link_id].rno_str_off));
}

std::span<const SnetPoint97> SnetRoadGraph::linkPointsRaw(uint32_t link_id) const noexcept {
    if (link_id >= links_.size()) return {};
    const auto& lnk = links_[link_id];
    if (lnk.geom_pt_count == 0 ||
        static_cast<size_t>(lnk.geom_pt_begin) + lnk.geom_pt_count > shape_pts_.size()) {
        return {};
    }
    return shape_pts_.subspan(lnk.geom_pt_begin, lnk.geom_pt_count);
}

uint8_t SnetRoadGraph::encodeHeadingU8(double deg) noexcept {
    if (!std::isfinite(deg) || deg < 0.0) return 0u;
    double d = std::fmod(deg, 360.0);
    if (d < 0.0) d += 360.0;
    const int bin = static_cast<int>(std::floor(d * (255.0 / 360.0) + 0.5)) % 255;
    return static_cast<uint8_t>(bin + 1);
}

double SnetRoadGraph::decodeHeadingU8(uint8_t code) noexcept {
    if (code == 0u) return -1.0;
    return static_cast<double>(code - 1u) * (360.0 / 255.0);
}

double SnetRoadGraph::linkTangentBearingFromRaw(uint32_t link_id, bool forward_se, bool at_start, double look_m) const noexcept {
    if (link_id >= links_.size()) return 0.0;
    const auto& lnk = links_[link_id];
    const auto raw = linkPointsRaw(link_id);
    if (raw.size() >= 2) {
        const bool near_u = (forward_se == at_start);
        if (near_u) {
            const double p0x = static_cast<double>(raw.front().x);
            const double p0y = static_cast<double>(raw.front().y);
            double acc = 0.0;
            for (size_t i = 0; i + 1 < raw.size(); ++i) {
                const double ax = static_cast<double>(raw[i].x), ay = static_cast<double>(raw[i].y);
                const double bx = static_cast<double>(raw[i + 1].x), by = static_cast<double>(raw[i + 1].y);
                const double seg = std::hypot(bx - ax, by - ay);
                if (acc + seg >= look_m && seg > 1e-6) {
                    const double f = (look_m - acc) / seg;
                    const double qx = ax + f * (bx - ax);
                    const double qy = ay + f * (by - ay);
                    if (std::hypot(qx - p0x, qy - p0y) >= 0.25) {
                        const double b = GeoProjection::planarBearingDeg(p0x, p0y, qx, qy);
                        return forward_se ? b : (b >= 180.0 ? b - 180.0 : b + 180.0);
                    }
                    break;
                }
                acc += seg;
            }
            const double ex = static_cast<double>(raw.back().x), ey = static_cast<double>(raw.back().y);
            if (std::hypot(ex - p0x, ey - p0y) >= 0.25) {
                const double b = GeoProjection::planarBearingDeg(p0x, p0y, ex, ey);
                return forward_se ? b : (b >= 180.0 ? b - 180.0 : b + 180.0);
            }
        } else {
            const double p1x = static_cast<double>(raw.back().x);
            const double p1y = static_cast<double>(raw.back().y);
            double acc = 0.0;
            for (size_t i = raw.size() - 1; i > 0; --i) {
                const double ax = static_cast<double>(raw[i].x), ay = static_cast<double>(raw[i].y);
                const double bx = static_cast<double>(raw[i - 1].x), by = static_cast<double>(raw[i - 1].y);
                const double seg = std::hypot(bx - ax, by - ay);
                if (acc + seg >= look_m && seg > 1e-6) {
                    const double f = (look_m - acc) / seg;
                    const double qx = ax + f * (bx - ax);
                    const double qy = ay + f * (by - ay);
                    if (std::hypot(p1x - qx, p1y - qy) >= 0.25) {
                        const double b = GeoProjection::planarBearingDeg(qx, qy, p1x, p1y);
                        return forward_se ? b : (b >= 180.0 ? b - 180.0 : b + 180.0);
                    }
                    break;
                }
                acc += seg;
            }
            const double sx = static_cast<double>(raw.front().x), sy = static_cast<double>(raw.front().y);
            if (std::hypot(p1x - sx, p1y - sy) >= 0.25) {
                const double b = GeoProjection::planarBearingDeg(sx, sy, p1x, p1y);
                return forward_se ? b : (b >= 180.0 ? b - 180.0 : b + 180.0);
            }
        }
    }
    const auto& n0 = nodes_[forward_se ? lnk.u_node : lnk.v_node];
    const auto& n1 = nodes_[forward_se ? lnk.v_node : lnk.u_node];
    if (std::hypot(static_cast<double>(n1.x - n0.x), static_cast<double>(n1.y - n0.y)) < 1e-4) {
        return 0.0;
    }
    return GeoProjection::planarBearingDeg(n0.x, n0.y, n1.x, n1.y);
}

double SnetRoadGraph::linkTangentBearingDeg(uint32_t link_id, bool forward_se, bool at_start, double look_m) const noexcept {
    if (link_id >= links_.size()) return 0.0;
    const auto& lnk = links_[link_id];
    const bool near_u = (forward_se == at_start);
    const uint8_t code = near_u ? lnk.departTangentCodeU() : lnk.arriveTangentCodeV();
    if (code != 0u) {
        const double b = decodeHeadingU8(code);
        return forward_se ? b : (b >= 180.0 ? b - 180.0 : b + 180.0);
    }
    return linkTangentBearingFromRaw(link_id, forward_se, at_start, look_m);
}

std::vector<Twd97Coord> SnetRoadGraph::linkPolyline(uint32_t link_id) const {
    std::vector<Twd97Coord> out;
    if (link_id >= links_.size()) return out;
    const auto raw = linkPointsRaw(link_id);
    if (raw.size() >= 2) {
        out.reserve(raw.size());
        for (const auto& pt : raw) {
            out.push_back({static_cast<double>(pt.x), static_cast<double>(pt.y)});
        }
        return out;
    }
    const auto& lnk = links_[link_id];
    if (lnk.u_node < nodes_.size() && lnk.v_node < nodes_.size()) {
        out.push_back({static_cast<double>(nodes_[lnk.u_node].x), static_cast<double>(nodes_[lnk.u_node].y)});
        out.push_back({static_cast<double>(nodes_[lnk.v_node].x), static_cast<double>(nodes_[lnk.v_node].y)});
    }
    return out;
}

float SnetRoadGraph::altLowerBoundSec(uint32_t u_node, uint32_t v_node) const noexcept {
    const uint32_t L = header_.landmark_count;
    if (L == 0 || u_node >= nodes_.size() || v_node >= nodes_.size()) return 0.0f;
    const size_t base_u = static_cast<size_t>(u_node) * L;
    const size_t base_v = static_cast<size_t>(v_node) * L;
    if (base_u + L > lm_fwd_.size() || base_v + L > lm_fwd_.size() ||
        base_u + L > lm_bwd_.size() || base_v + L > lm_bwd_.size()) {
        return 0.0f;
    }
    int32_t best = 0;
    for (uint32_t k = 0; k < L; ++k) {
        const uint16_t fu = lm_fwd_[base_u + k];
        const uint16_t fv = lm_fwd_[base_v + k];
        if (fu != 0xFFFFu && fv != 0xFFFFu && fv > fu) {
            const int32_t diff = static_cast<int32_t>(fv) - static_cast<int32_t>(fu);
            if (diff > best) best = diff;
        }
        const uint16_t bu = lm_bwd_[base_u + k];
        const uint16_t bv = lm_bwd_[base_v + k];
        if (bu != 0xFFFFu && bv != 0xFFFFu && bu > bv) {
            const int32_t diff = static_cast<int32_t>(bu) - static_cast<int32_t>(bv);
            if (diff > best) best = diff;
        }
    }
    return static_cast<float>(best);
}

void SnetRoadGraph::collectLinksInTwd97Box(const Twd97Box& box, std::vector<uint32_t>& out_links) const {
    out_links.clear();
    if (!isOpen() || grid_offsets_.empty() || header_.grid_nx <= 0 || header_.grid_ny <= 0) return;

    const double cell = static_cast<double>(header_.grid_cell_m);
    const int32_t gx0 = std::clamp<int32_t>(static_cast<int32_t>(std::floor((box.min_x - header_.grid_min_x) / cell)), 0, header_.grid_nx - 1);
    const int32_t gx1 = std::clamp<int32_t>(static_cast<int32_t>(std::floor((box.max_x - header_.grid_min_x) / cell)), 0, header_.grid_nx - 1);
    const int32_t gy0 = std::clamp<int32_t>(static_cast<int32_t>(std::floor((box.min_y - header_.grid_min_y) / cell)), 0, header_.grid_ny - 1);
    const int32_t gy1 = std::clamp<int32_t>(static_cast<int32_t>(std::floor((box.max_y - header_.grid_min_y) / cell)), 0, header_.grid_ny - 1);

    std::unordered_set<uint32_t> seen;
    seen.reserve(256);
    for (int32_t gy = gy0; gy <= gy1; ++gy) {
        for (int32_t gx = gx0; gx <= gx1; ++gx) {
            const size_t cid = static_cast<size_t>(gy) * static_cast<size_t>(header_.grid_nx) + static_cast<size_t>(gx);
            if (cid + 1 >= grid_offsets_.size()) continue;
            const uint32_t b = grid_offsets_[cid];
            const uint32_t e = grid_offsets_[cid + 1];
            for (uint32_t idx = b; idx < e && idx < grid_links_.size(); ++idx) {
                const uint32_t gl = grid_links_[idx];
                if (seen.insert(gl).second) {
                    out_links.push_back(gl);
                }
            }
        }
    }
}

std::vector<uint32_t> SnetRoadGraph::collectTrafficLinksInTwd97Box(const Twd97Box& box, int zoom) const {
    std::vector<uint32_t> cands;
    collectLinksInTwd97Box(box, cands);
    const uint8_t max_frc = (zoom >= 13) ? 4u : 1u;
    std::vector<uint32_t> out;
    out.reserve(cands.size() / 4);
    for (uint32_t gl : cands) {
        const auto& cl = links_[gl];
        if ((cl.traffic_meta & 0x03u) == 0u || cl.frc > max_frc) continue;
        const auto& nu = nodes_[cl.u_node];
        const auto& nv = nodes_[cl.v_node];
        if (std::max(nu.x, nv.x) < box.min_x || std::min(nu.x, nv.x) > box.max_x ||
            std::max(nu.y, nv.y) < box.min_y || std::min(nu.y, nv.y) > box.max_y) {
            continue;
        }
        out.push_back(gl);
    }
    return out;
}

std::vector<uint32_t> SnetRoadGraph::findParallelSameNameLinks(
    uint32_t link_id, double x_m, double y_m, double radius_m) const {
    std::vector<uint32_t> out;
    if (!isOpen() || link_id >= links_.size()) return out;
    const auto& ref = links_[link_id];
    if (ref.name_str_off == 0) return out;
    const std::string_view ref_name = stringAt(ref.name_str_off);
    if (ref_name.empty()) return out;

    std::vector<uint32_t> nearby;
    collectLinksInTwd97Box({x_m - radius_m, y_m - radius_m, x_m + radius_m, y_m + radius_m}, nearby);
    std::vector<std::pair<double, uint32_t>> scored;
    for (uint32_t gl : nearby) {
        if (gl == link_id) continue;
        const auto& cl = links_[gl];
        if (cl.isElevated() != ref.isElevated()) continue;
        if (cl.name_str_off != ref.name_str_off && stringAt(cl.name_str_off) != ref_name) continue;
        const auto& nu = nodes_[cl.u_node];
        const auto& nv = nodes_[cl.v_node];
        const double mx = 0.5 * (nu.x + nv.x), my = 0.5 * (nu.y + nv.y);
        const double d = GeoProjection::planarDistance(x_m, y_m, mx, my);
        if (d <= radius_m + cl.length_m * 0.6) {
            scored.push_back({d, gl});
        }
    }
    std::sort(scored.begin(), scored.end());
    for (const auto& [d, gl] : scored) out.push_back(gl);
    return out;
}

JunctionLocalGeometry SnetRoadGraph::extractJunctionLocalGeometry(
    Wgs84Coord center,
    double approach_heading_deg,
    double radius_m,
    const std::vector<uint32_t>& active_route_links,
    size_t center_route_idx) const {
    JunctionLocalGeometry out{};
    out.radius_m = radius_m;
    out.approach_heading_deg = approach_heading_deg;
    out.center_lon = center.lon;
    out.center_lat = center.lat;
    if (!isOpen()) return out;

    const Twd97Coord c = GeoProjection::wgs84ToTwd97(center.lon, center.lat);
    const double rad = approach_heading_deg * 3.14159265358979323846 / 180.0;
    const double sinH = std::sin(rad);
    const double cosH = std::cos(rad);
    auto toLocal = [&](double x97, double y97) -> std::pair<float, float> {
        const double dx = x97 - c.x;
        const double dy = y97 - c.y;
        return {
            static_cast<float>(dx * cosH - dy * sinH),
            static_cast<float>(dx * sinH + dy * cosH)
        };
    };
    auto verticalTier = [](const SnetLink& cl) noexcept -> int8_t {
        if (cl.isTunnel() || cl.isUnderpass() || cl.isTrueTunnel()) return -1;
        if (cl.isElevated()) return 1;
        return 0;
    };

    // v3.5.0 3D Topological Elevation & Smooth Ramp Reconstruction (zero .snet format changes):
    // 1. Intrinsic link elevation by SnetRoadForm / flags
    auto intrinsicZ = [](const SnetLink& cl) noexcept -> float {
        const SnetRoadForm rf = cl.form();
        if (rf == SnetRoadForm::Tunnel || rf == SnetRoadForm::Underpass ||
            cl.isTunnel() || cl.isUnderpass() || cl.isTrueTunnel()) {
            return -5.0f;
        }
        if (rf == SnetRoadForm::SmallBridge) {
            return 2.0f;
        }
        if (rf == SnetRoadForm::ArterialViaduct || rf == SnetRoadForm::FreewayViaduct ||
            rf == SnetRoadForm::ExpresswayViaduct || rf == SnetRoadForm::Overpass ||
            rf == SnetRoadForm::Bridge || cl.isElevated()) {
            return 6.5f;
        }
        return 0.0f;
    };

    auto smoothstep01 = [](float t) noexcept -> float {
        const float u = std::clamp(t, 0.0f, 1.0f);
        return u * u * (3.0f - 2.0f * u);
    };

    // 2. Mainline-priority direct node anchor:
    //    Non-ramp links dominate ramp links at ramp-mainline joints (zero cliff step).
    //    When a non-ramp surface road meets a non-ramp bridge/overpass/tunnel abutment,
    //    lock the joint to 0.0f so approaches climb smoothly and single-link bridges arch cleanly.
    auto tryDirectNodeAnchor = [&](uint32_t node_id, float& out_z) -> bool {
        if (node_id >= nodes_.size()) return false;
        const auto& nd = nodes_[node_id];
        bool has_surf = false;
        bool has_elev = false;
        bool has_small_bridge = false;
        bool has_tun = false;
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const uint32_t lid = adj_edges_[ei].link_id;
            if (lid >= links_.size()) continue;
            const auto& lnk = links_[lid];
            if (lnk.isRamp()) continue;
            const float iz = intrinsicZ(lnk);
            if (iz <= -4.0f) has_tun = true;
            else if (iz >= 5.0f) has_elev = true;
            else if (iz >= 1.5f) has_small_bridge = true;
            else has_surf = true;
        }
        if (!has_surf && !has_elev && !has_small_bridge && !has_tun) return false;
        if (has_surf) {
            out_z = 0.0f;
            return true;
        }
        if (has_elev && has_tun) {
            out_z = 0.0f;
            return true;
        }
        if (has_elev) {
            out_z = 6.5f;
            return true;
        }
        if (has_tun) {
            out_z = -5.0f;
            return true;
        }
        out_z = 2.0f;
        return true;
    };

    // Memoized node elevation resolver with bounded ramp-chain BFS (<= 6 hops, <= 350m)
    std::unordered_map<uint32_t, float> node_z_cache;
    auto resolveNodeZ = [&](uint32_t node_id) -> float {
        auto it = node_z_cache.find(node_id);
        if (it != node_z_cache.end()) return it->second;

        float direct_z = 0.0f;
        if (tryDirectNodeAnchor(node_id, direct_z)) {
            node_z_cache.emplace(node_id, direct_z);
            return direct_z;
        }
        if (node_id >= nodes_.size()) {
            node_z_cache.emplace(node_id, 0.0f);
            return 0.0f;
        }

        // Ramp-only node: search outward along each incident ramp branch (bounded <= 6 hops / <= 350m)
        constexpr int kMaxRampHops = 6;
        constexpr float kMaxRampDistM = 350.0f;
        const auto& root_nd = nodes_[node_id];

        struct BranchAnchor {
            float z;
            float dist_m;
        };
        std::vector<BranchAnchor> branch_hits;
        float fallback_z_sum = 0.0f;
        int fallback_z_cnt = 0;

        for (uint32_t rei = root_nd.adj_begin; rei < root_nd.adj_end; ++rei) {
            const auto& red = adj_edges_[rei];
            if (red.link_id >= links_.size()) continue;
            const auto& rlnk = links_[red.link_id];
            fallback_z_sum += intrinsicZ(rlnk);
            ++fallback_z_cnt;
            if (!rlnk.isRamp()) continue;

            const float step0 = std::max(1.0f, static_cast<float>(rlnk.length_m));
            if (step0 > kMaxRampDistM || red.to_node >= nodes_.size()) continue;

            // Dijkstra-like shortest-distance BFS through this specific incident ramp branch
            struct State {
                float dist_m;
                uint32_t node;
                int hops;
                bool operator>(const State& o) const noexcept { return dist_m > o.dist_m; }
            };
            std::priority_queue<State, std::vector<State>, std::greater<State>> pq;
            std::unordered_map<uint32_t, float> best_dist;
            best_dist.emplace(node_id, 0.0f);
            best_dist.emplace(red.to_node, step0);
            pq.push({step0, red.to_node, 1});

            bool found_anchor = false;
            float anchor_z = 0.0f;
            float anchor_d = kMaxRampDistM;

            while (!pq.empty()) {
                const State st = pq.top();
                pq.pop();
                auto bd_it = best_dist.find(st.node);
                if (bd_it != best_dist.end() && st.dist_m > bd_it->second + 1e-3f) continue;

                float az = 0.0f;
                if (tryDirectNodeAnchor(st.node, az)) {
                    found_anchor = true;
                    anchor_z = az;
                    anchor_d = st.dist_m;
                    break;
                }
                if (st.hops >= kMaxRampHops) continue;

                const auto& cur_nd = nodes_[st.node];
                for (uint32_t ei = cur_nd.adj_begin; ei < cur_nd.adj_end; ++ei) {
                    const auto& ed = adj_edges_[ei];
                    if (ed.link_id >= links_.size() || ed.to_node >= nodes_.size()) continue;
                    const auto& nxt_lnk = links_[ed.link_id];
                    if (!nxt_lnk.isRamp()) continue;
                    const float ndist = st.dist_m + std::max(1.0f, static_cast<float>(nxt_lnk.length_m));
                    if (ndist > kMaxRampDistM) continue;
                    auto nit = best_dist.find(ed.to_node);
                    if (nit == best_dist.end() || ndist < nit->second) {
                        best_dist[ed.to_node] = ndist;
                        pq.push({ndist, ed.to_node, st.hops + 1});
                    }
                }
            }
            if (found_anchor) {
                branch_hits.push_back({anchor_z, anchor_d});
            }
        }

        const float self_z = (fallback_z_cnt > 0) ? (fallback_z_sum / static_cast<float>(fallback_z_cnt)) : 0.0f;
        float resolved = self_z;
        if (branch_hits.size() >= 2) {
            // Find min-elevation and max-elevation reached anchors (choosing closest distance for each)
            float z_min = branch_hits[0].z;
            float z_max = branch_hits[0].z;
            for (const auto& bh : branch_hits) {
                if (bh.z < z_min) z_min = bh.z;
                if (bh.z > z_max) z_max = bh.z;
            }
            if (std::abs(z_max - z_min) < 1e-3f) {
                resolved = z_min;
            } else {
                float d_min = kMaxRampDistM;
                float d_max = kMaxRampDistM;
                for (const auto& bh : branch_hits) {
                    if (std::abs(bh.z - z_min) < 1e-3f && bh.dist_m < d_min) d_min = bh.dist_m;
                    if (std::abs(bh.z - z_max) < 1e-3f && bh.dist_m < d_max) d_max = bh.dist_m;
                }
                const float denom = d_min + d_max;
                const float t = (denom > 1e-3f) ? (d_min / denom) : 0.5f;
                resolved = z_min + smoothstep01(t) * (z_max - z_min);
            }
        } else if (branch_hits.size() == 1) {
            const auto& bh = branch_hits[0];
            if (std::abs(self_z - bh.z) < 1e-3f) {
                resolved = bh.z;
            } else {
                const float d_other = std::max(40.0f, kMaxRampDistM - bh.dist_m);
                const float t = bh.dist_m / (bh.dist_m + d_other);
                resolved = bh.z + smoothstep01(t) * (self_z - bh.z);
            }
        }
        if (!std::isfinite(resolved)) resolved = 0.0f;
        node_z_cache.emplace(node_id, resolved);
        return resolved;
    };

    // Strict max-grade clamp (|dz/ds| <= 0.14) and NaN/Inf sanitizer
    constexpr float kMaxGrade = 0.14f;
    constexpr float kSafeGrade = 0.138f;
    auto clampSlopeAndSanitize = [&](std::vector<float>& xy, std::vector<float>& zs) {
        const size_t n = std::min(xy.size() / 2, zs.size());
        xy.resize(n * 2);
        zs.resize(n);
        for (size_t k = 0; k < n; ++k) {
            if (!std::isfinite(xy[k * 2])) xy[k * 2] = 0.0f;
            if (!std::isfinite(xy[k * 2 + 1])) xy[k * 2 + 1] = 0.0f;
            if (!std::isfinite(zs[k])) zs[k] = 0.0f;
        }
        for (size_t k = 1; k < n; ++k) {
            const float dx = xy[k * 2] - xy[(k - 1) * 2];
            const float dy = xy[k * 2 + 1] - xy[(k - 1) * 2 + 1];
            const float ds = std::hypot(dx, dy);
            if (ds < 1e-4f) {
                zs[k] = zs[k - 1];
            } else {
                const float max_dz = (kMaxGrade - 0.001f) * ds;
                const float dz = zs[k] - zs[k - 1];
                if (dz > max_dz) zs[k] = zs[k - 1] + max_dz;
                else if (dz < -max_dz) zs[k] = zs[k - 1] - max_dz;
            }
        }
    };

    // Shared local XY + Z builder used by BOTH active_route and segments so their elevations match 1:1 (0.00m mismatch)
    struct LocalPoly3D {
        std::vector<float> xy;
        std::vector<float> z;
    };
    auto buildLocalPolyAndZ = [&](uint32_t gl, bool fwd_se, bool lift_unconnected_fw) -> LocalPoly3D {
        LocalPoly3D res{};
        if (gl >= links_.size()) return res;
        const auto& cl = links_[gl];
        auto poly = linkPolyline(gl);
        if (poly.size() < 2) return res;

        uint32_t start_nd = cl.u_node;
        uint32_t end_nd = cl.v_node;
        if (!fwd_se) {
            std::reverse(poly.begin(), poly.end());
            std::swap(start_nd, end_nd);
        }

        // Convert to heading-up local XY
        std::vector<float> raw_xy;
        raw_xy.reserve(poly.size() * 2);
        std::vector<float> cum_s;
        cum_s.reserve(poly.size());
        float total_s = 0.0f;
        for (size_t k = 0; k < poly.size(); ++k) {
            const auto [lx, ly] = toLocal(poly[k].x, poly[k].y);
            const float fx = std::isfinite(lx) ? lx : 0.0f;
            const float fy = std::isfinite(ly) ? ly : 0.0f;
            if (k > 0) {
                total_s += std::hypot(fx - raw_xy[(k - 1) * 2], fy - raw_xy[(k - 1) * 2 + 1]);
            }
            raw_xy.push_back(fx);
            raw_xy.push_back(fy);
            cum_s.push_back(total_s);
        }

        // Unconnected National Freeway embankment vertical isolation (+5.5m)
        if (lift_unconnected_fw) {
            res.xy = std::move(raw_xy);
            res.z.assign(poly.size(), 5.5f);
            clampSlopeAndSanitize(res.xy, res.z);
            return res;
        }

        const float z0 = resolveNodeZ(start_nd);
        const float z1 = resolveNodeZ(end_nd);
        const float iz = intrinsicZ(cl);

        // Single-link overpass/bridge/underpass arch protection:
        // If a single elevated (>= +2.0m) or underground (<= -2.0m) link has BOTH endpoints anchored at 0m surface,
        // do NOT flatten it to 0m! Subdivide if < 5 pts and shape a smooth ramp-up -> plateau -> ramp-down arch.
        const bool is_single_arch = (std::abs(iz) >= 1.5f) &&
                                    (std::abs(z0) < 0.25f) && (std::abs(z1) < 0.25f) &&
                                    (total_s >= 4.0f);
        if (is_single_arch) {
            // Ramp zone fraction r: default 20% ramp-up / 60% plateau / 20% ramp-down;
            // widen up to 45% on medium-length bridges so peak height stays high while honoring <= 14% max slope.
            const float r = std::clamp(std::abs(iz) / std::max(kSafeGrade * total_s, 1e-3f), 0.20f, 0.45f);
            const float peak_mag = std::min(std::abs(iz), kSafeGrade * r * total_s);
            const float peak_z = std::copysign(peak_mag, iz);

            // Preserve original vertices AND ensure canonical arch control points {r, 0.5, 1-r} exist when < 5 pts
            std::vector<float> fracs;
            fracs.reserve(poly.size() + 3);
            for (size_t k = 0; k < cum_s.size(); ++k) {
                fracs.push_back(std::clamp(cum_s[k] / total_s, 0.0f, 1.0f));
            }
            if (fracs.size() < 5) {
                const float targets[3] = {r, 0.5f, 1.0f - r};
                for (float tf : targets) {
                    bool exists = false;
                    for (float ef : fracs) {
                        if (std::abs(ef - tf) < 0.015f) {
                            exists = true;
                            break;
                        }
                    }
                    if (!exists) fracs.push_back(tf);
                }
                std::sort(fracs.begin(), fracs.end());
            }

            // Sample XY along arc length for every fraction
            auto sampleXYAtFrac = [&](float frac) -> std::pair<float, float> {
                const float target_s = std::clamp(frac, 0.0f, 1.0f) * total_s;
                size_t seg_idx = 0;
                while (seg_idx + 1 < cum_s.size() && cum_s[seg_idx + 1] < target_s) {
                    ++seg_idx;
                }
                if (seg_idx + 1 >= cum_s.size()) {
                    return {raw_xy[(cum_s.size() - 1) * 2], raw_xy[(cum_s.size() - 1) * 2 + 1]};
                }
                const float s_lo = cum_s[seg_idx];
                const float s_hi = cum_s[seg_idx + 1];
                const float span = s_hi - s_lo;
                const float u = (span > 1e-5f) ? std::clamp((target_s - s_lo) / span, 0.0f, 1.0f) : 0.0f;
                const float x = raw_xy[seg_idx * 2] + u * (raw_xy[(seg_idx + 1) * 2] - raw_xy[seg_idx * 2]);
                const float y = raw_xy[seg_idx * 2 + 1] + u * (raw_xy[(seg_idx + 1) * 2 + 1] - raw_xy[seg_idx * 2 + 1]);
                return {x, y};
            };

            // Blend smoothstep and linear ramp-up so max derivative never exceeds kSafeGrade
            const float ramp_len = r * total_s;
            const float smooth_alpha = (peak_mag > 1e-4f)
                ? std::clamp(((kSafeGrade * ramp_len) / peak_mag - 1.0f) / 0.5f, 0.0f, 1.0f)
                : 1.0f;
            auto rampProfile = [&](float u) -> float {
                const float uc = std::clamp(u, 0.0f, 1.0f);
                return (1.0f - smooth_alpha) * uc + smooth_alpha * smoothstep01(uc);
            };

            res.xy.reserve(fracs.size() * 2);
            res.z.reserve(fracs.size());
            for (float f : fracs) {
                const auto [sx, sy] = sampleXYAtFrac(f);
                res.xy.push_back(sx);
                res.xy.push_back(sy);
                float h = 1.0f;
                if (f < r) {
                    h = rampProfile(f / r);
                } else if (f > 1.0f - r) {
                    h = rampProfile((1.0f - f) / r);
                }
                const float base_line = z0 + f * (z1 - z0);
                res.z.push_back(base_line + h * peak_z);
            }
            clampSlopeAndSanitize(res.xy, res.z);
            return res;
        }

        // Standard / ramp link elevation interpolation from z0 -> z1
        res.xy = std::move(raw_xy);
        res.z.resize(poly.size(), z0);
        const float dz_abs = std::abs(z1 - z0);
        if (dz_abs < 1e-4f || total_s < 1e-4f) {
            const float z_const = 0.5f * (z0 + z1);
            std::fill(res.z.begin(), res.z.end(), z_const);
        } else if (dz_abs <= kSafeGrade * total_s) {
            // Exact endpoint continuity (0.00m seam error) + smoothstep blended to respect <= 14% max grade
            const float smooth_alpha = std::clamp(((kSafeGrade * total_s) / dz_abs - 1.0f) / 0.5f, 0.0f, 1.0f);
            for (size_t k = 0; k < poly.size(); ++k) {
                const float t = std::clamp(cum_s[k] / total_s, 0.0f, 1.0f);
                const float w = (1.0f - smooth_alpha) * t + smooth_alpha * smoothstep01(t);
                res.z[k] = z0 + w * (z1 - z0);
            }
        } else {
            // Short anomalous link where physical distance cannot span |z1 - z0| at <= 14%:
            // clamp symmetrically around midpoint so |dz/ds| <= 0.14 holds strictly without vertical spikes.
            const float z_mid = 0.5f * (z0 + z1);
            const float half_span = 0.5f * kSafeGrade * total_s;
            const float zs_clamped = z_mid - std::copysign(half_span, z1 - z0);
            const float ze_clamped = z_mid + std::copysign(half_span, z1 - z0);
            for (size_t k = 0; k < poly.size(); ++k) {
                const float t = std::clamp(cum_s[k] / total_s, 0.0f, 1.0f);
                res.z[k] = zs_clamped + t * (ze_clamped - zs_clamped);
            }
        }
        clampSlopeAndSanitize(res.xy, res.z);
        return res;
    };

    std::unordered_set<uint32_t> active_set;
    std::unordered_set<uint32_t> active_nodes;
    // Competing fork link_id -> true if its outward departure from the fork node is u->v (SE), false if v->u (ES)
    std::unordered_map<uint32_t, bool> competing_fork_out_se;
    // Local coordinates of active route vertices + their vertical tier (for per-location overlapping-layer check)
    struct RouteSample {
        float x;
        float y;
        int8_t tier;
    };
    std::vector<RouteSample> route_samples;
    bool route_has_elev = false;
    bool route_has_surf = false;
    bool route_has_tun = false;
    bool route_has_freeway_main = false;
    bool route_has_surface_non_fw = false;

    if (!active_route_links.empty()) {
        // Self-center around the junction coordinate `c` even when `center_route_idx` is still
        // the driver's current link 150-260m upstream of the fork!
        size_t resolved_center_idx = std::min(center_route_idx, active_route_links.size() - 1);
        {
            const size_t scan_lo = (resolved_center_idx > 10) ? (resolved_center_idx - 10) : 0;
            const size_t scan_hi = std::min(active_route_links.size(), resolved_center_idx + 80);
            double best_d2 = 1e18;
            for (size_t i = scan_lo; i < scan_hi; ++i) {
                const uint32_t gl = active_route_links[i];
                if (gl >= links_.size()) continue;
                const auto& cl = links_[gl];
                const auto& nu = nodes_[cl.u_node];
                const auto& nv = nodes_[cl.v_node];
                const double mx = 0.5 * (static_cast<double>(nu.x) + static_cast<double>(nv.x));
                const double my = 0.5 * (static_cast<double>(nu.y) + static_cast<double>(nv.y));
                const double d2 = (mx - c.x) * (mx - c.x) + (my - c.y) * (my - c.y);
                if (d2 < best_d2) {
                    best_d2 = d2;
                    resolved_center_idx = i;
                }
            }
        }
        const size_t lo = (resolved_center_idx > 16) ? (resolved_center_idx - 16) : 0;
        const size_t hi = std::min(active_route_links.size(), resolved_center_idx + 20);
        for (size_t i = lo; i < hi; ++i) {
            const uint32_t gl = active_route_links[i];
            if (gl >= links_.size()) continue;
            active_set.insert(gl);
            const auto& cl = links_[gl];
            active_nodes.insert(cl.u_node);
            active_nodes.insert(cl.v_node);
        }

        // Assemble ordered active route polyline across the junction window + detect diverging fork branches
        std::unordered_set<uint32_t> seen_fork_nodes;
        for (size_t i = lo; i < hi; ++i) {
            const uint32_t gl = active_route_links[i];
            if (gl >= links_.size()) continue;
            const auto& cur = links_[gl];
            auto poly = linkPolyline(gl);
            if (poly.size() < 2) continue;
            bool fwd = true;
            if (i + 1 < active_route_links.size() && active_route_links[i + 1] < links_.size()) {
                const auto& nxt = links_[active_route_links[i + 1]];
                if (cur.u_node == nxt.u_node || cur.u_node == nxt.v_node) fwd = false;
            } else if (i > 0 && active_route_links[i - 1] < links_.size()) {
                const auto& prv = links_[active_route_links[i - 1]];
                if (cur.v_node == prv.u_node || cur.v_node == prv.v_node) fwd = false;
            }
            if (!fwd) std::reverse(poly.begin(), poly.end());

            const auto p3d = buildLocalPolyAndZ(gl, fwd, false);
            if (p3d.z.size() < 2) continue;
            const int8_t rtier = verticalTier(cur);
            bool link_near_center = false;
            const size_t npts = p3d.z.size();
            for (size_t k = (out.active_route_xy.empty() ? 0 : 1); k < npts; ++k) {
                const float lx = p3d.xy[k * 2];
                const float ly = p3d.xy[k * 2 + 1];
                const float lz = p3d.z[k];
                out.active_route_xy.push_back(lx);
                out.active_route_xy.push_back(ly);
                out.active_route_z.push_back(lz);
                if (std::abs(lx) <= radius_m * 1.15 && std::abs(ly) <= radius_m * 1.15) {
                    route_samples.push_back({lx, ly, rtier});
                    if (std::hypot(lx, ly) <= radius_m * 0.72) link_near_center = true;
                }
            }
            if (link_near_center) {
                if (rtier > 0) route_has_elev = true;
                else if (rtier < 0) route_has_tun = true;
                else route_has_surf = true;
                if (cur.frc == 0 && !cur.isRamp()) route_has_freeway_main = true;
                if (cur.frc >= 2 && rtier == 0) route_has_surface_non_fw = true;
            }

            // Inspect exit node of this active-route link for diverging competing branches near the actual junction
            const uint32_t exit_nd_id = fwd ? cur.v_node : cur.u_node;
            if (exit_nd_id < nodes_.size() && i + 1 < hi && seen_fork_nodes.insert(exit_nd_id).second) {
                const auto& end_nd = nodes_[exit_nd_id];
                const auto [fx, fy] = toLocal(end_nd.x, end_nd.y);
                if (std::hypot(fx, fy) <= radius_m * 0.62) {
                    const uint32_t next_gl = active_route_links[i + 1];
                    const int8_t next_tier = (next_gl < links_.size()) ? verticalTier(links_[next_gl]) : rtier;
                    const double in_brg = GeoProjection::planarBearingDeg(
                        poly[poly.size() - 2].x, poly[poly.size() - 2].y,
                        poly.back().x, poly.back().y);
                    bool found_competing = false;
                    for (uint32_t ei = end_nd.adj_begin; ei < end_nd.adj_end; ++ei) {
                        const auto& ed = adj_edges_[ei];
                        if (ed.link_id == gl || ed.link_id == next_gl || active_set.count(ed.link_id) > 0) continue;
                        const auto& alt = links_[ed.link_id];
                        const bool alt_fwd_se = (ed.forward_se != 0);
                        if (!(alt_fwd_se ? alt.allowSE() : alt.allowES())) continue;
                        // Ignore opposite-layer links, tiny service alleys off main roads, or sharp U-turns (>125 deg)
                        const int8_t atier = verticalTier(alt);
                        if (atier != rtier && atier != next_tier && !alt.isRamp() && !cur.isRamp()) continue;
                        if (alt.frc >= 7 && cur.frc <= 4 && !alt.isRamp()) continue;
                        auto apoly = linkPolyline(ed.link_id);
                        if (apoly.size() < 2) continue;
                        if (!alt_fwd_se) std::reverse(apoly.begin(), apoly.end());
                        const double alt_brg = GeoProjection::planarBearingDeg(apoly[0].x, apoly[0].y, apoly[1].x, apoly[1].y);
                        if (angleDiffDeg(in_brg, alt_brg) <= 125.0) {
                            competing_fork_out_se[ed.link_id] = alt_fwd_se;
                            found_competing = true;
                            // If immediate competing link is short (<55m), extend 1 straight hop so branch arrow/label is crystal clear
                            if (alt.length_m < 55u) {
                                const uint32_t alt_head = alt_fwd_se ? alt.v_node : alt.u_node;
                                if (alt_head < nodes_.size()) {
                                    const double alt_end_brg = GeoProjection::planarBearingDeg(
                                        apoly[apoly.size() - 2].x, apoly[apoly.size() - 2].y,
                                        apoly.back().x, apoly.back().y);
                                    const auto& ah_nd = nodes_[alt_head];
                                    uint32_t best_cont = UINT32_MAX;
                                    bool best_cont_se = true;
                                    double best_ang = 38.0;
                                    for (uint32_t ej = ah_nd.adj_begin; ej < ah_nd.adj_end; ++ej) {
                                        const auto& e2 = adj_edges_[ej];
                                        if (e2.link_id == ed.link_id || active_set.count(e2.link_id) > 0) continue;
                                        const auto& a2 = links_[e2.link_id];
                                        const bool a2_se = (e2.forward_se != 0);
                                        if (!(a2_se ? a2.allowSE() : a2.allowES())) continue;
                                        if (verticalTier(a2) != atier && !a2.isRamp()) continue;
                                        auto p2 = linkPolyline(e2.link_id);
                                        if (p2.size() < 2) continue;
                                        if (!a2_se) std::reverse(p2.begin(), p2.end());
                                        const double ang = angleDiffDeg(alt_end_brg, GeoProjection::planarBearingDeg(p2[0].x, p2[0].y, p2[1].x, p2[1].y));
                                        if (ang < best_ang) {
                                            best_ang = ang;
                                            best_cont = e2.link_id;
                                            best_cont_se = a2_se;
                                        }
                                    }
                                    if (best_cont != UINT32_MAX) {
                                        competing_fork_out_se.emplace(best_cont, best_cont_se);
                                    }
                                }
                            }
                        }
                    }
                    if (found_competing) {
                        out.fork_xy.push_back(fx);
                        out.fork_xy.push_back(fy);
                    }
                }
            }
        }
        if (!out.active_route_z.empty()) {
            clampSlopeAndSanitize(out.active_route_xy, out.active_route_z);
        }
    }

    const bool pure_elev_route = route_has_elev && !route_has_surf && !route_has_tun;
    const bool pure_surf_route = route_has_surf && !route_has_elev && !route_has_tun;
    const bool pure_tun_route = route_has_tun && !route_has_surf && !route_has_elev;

    const double qrad = radius_m * 1.25;
    std::vector<uint32_t> nearby;
    collectLinksInTwd97Box({c.x - qrad, c.y - qrad, c.x + qrad, c.y + qrad}, nearby);
    out.segments.reserve(nearby.size());

    for (uint32_t gl : nearby) {
        const auto& cl = links_[gl];
        const bool on_route = (active_set.count(gl) > 0);
        auto fit = competing_fork_out_se.find(gl);
        const bool is_fork_branch = (fit != competing_fork_out_se.end());
        uint8_t ow_flags = static_cast<uint8_t>((cl.allowSE() ? 1u : 0u) | (cl.allowES() ? 2u : 0u));

        // Orient competing fork branches so local_xy & local_z ALWAYS run outward away from the fork apex!
        bool fwd_se = true;
        if (is_fork_branch && !fit->second) {
            fwd_se = false;
            ow_flags = static_cast<uint8_t>(((ow_flags & 1u) << 1) | ((ow_flags & 2u) >> 1));
        }

        auto p3d = buildLocalPolyAndZ(gl, fwd_se, false);
        if (p3d.z.size() < 2) continue;

        bool inside_any = false;
        const size_t seg_npts = p3d.z.size();
        for (size_t k = 0; k < seg_npts; ++k) {
            const float lx = p3d.xy[k * 2];
            const float ly = p3d.xy[k * 2 + 1];
            if (std::abs(lx) <= radius_m * 1.25 && std::abs(ly) <= radius_m * 1.25) {
                inside_any = true;
                break;
            }
        }
        if (!inside_any) continue;

        // Vertical-layer & grade-separation isolation:
        // Any non-route link on a DIFFERENT vertical layer (or an unconnected National Freeway crossing over/under
        // a surface street, including non-bridge embankment spans) is marked `is_other_vertical_layer` so the HUD
        // fades it cleanly into the background!
        bool other_layer = false;
        bool lift_unconnected_fw_embankment = false;
        const int8_t stier = verticalTier(cl);
        const bool touches_route_node = (active_nodes.count(cl.u_node) > 0 || active_nodes.count(cl.v_node) > 0);
        if (!on_route && !is_fork_branch) {
            if (!touches_route_node && !route_has_freeway_main && route_has_surface_non_fw &&
                cl.frc == 0 && !cl.isRamp()) {
                // Unconnected National Freeway passing over/under a surface street is always grade-separated!
                other_layer = true;
                if (!cl.isElevated() && !cl.isTunnel()) {
                    lift_unconnected_fw_embankment = true;
                }
            } else if (!touches_route_node && route_has_freeway_main && !route_has_surface_non_fw &&
                       cl.frc >= 2 && !cl.isRamp()) {
                // Unconnected surface street passing under/over a National Freeway is always grade-separated!
                other_layer = true;
            } else if (pure_elev_route && stier <= 0) {
                other_layer = true;
            } else if (pure_surf_route && stier != 0) {
                other_layer = true;
            } else if (pure_tun_route && stier >= 0) {
                other_layer = true;
            } else if (!touches_route_node && !route_samples.empty()) {
                // Transitioning junction (e.g. surface -> ramp -> elevated): find closest point pair between
                // this link's {start, mid, end} vertices and the active route samples for accurate overlap isolation.
                const size_t sample_idxs[3] = {0, seg_npts / 2, seg_npts > 0 ? seg_npts - 1 : 0};
                float best_d2 = 1e18f;
                int8_t nearest_tier = 0;
                for (size_t s_i : sample_idxs) {
                    const float sx = p3d.xy[s_i * 2];
                    const float sy = p3d.xy[s_i * 2 + 1];
                    for (const auto& rs : route_samples) {
                        const float d2 = (sx - rs.x) * (sx - rs.x) + (sy - rs.y) * (sy - rs.y);
                        if (d2 < best_d2) {
                            best_d2 = d2;
                            nearest_tier = rs.tier;
                        }
                    }
                }
                if (stier != nearest_tier) {
                    other_layer = true;
                }
            }
            // Declutter: drop tiny unconnected back alleys (`frc >= 7`) that don't touch the route at all
            if (!other_layer && !touches_route_node && cl.frc >= 7 && !cl.isRamp()) {
                continue;
            }
        }

        if (lift_unconnected_fw_embankment) {
            std::fill(p3d.z.begin(), p3d.z.end(), 5.5f);
        }

        JunctionLocalSegment seg{};
        seg.link_id = gl;
        seg.frc = cl.frc;
        seg.width_dm = cl.width_dm;
        seg.oneway_flags = ow_flags;
        seg.is_elevated = cl.isElevated();
        seg.is_ramp = cl.isRamp();
        seg.is_tunnel = cl.isTunnel();
        seg.is_on_active_route = on_route;
        seg.is_competing_fork = is_fork_branch;
        seg.is_other_vertical_layer = other_layer;
        seg.road_name = roadName(cl.name_str_off);
        seg.local_xy = std::move(p3d.xy);
        seg.local_z = std::move(p3d.z);
        seg.road_form = cl.road_form;
        seg.base_tier = stier;
        if (on_route || is_fork_branch || !(cl.allowSE() && cl.allowES())) {
            bool q_fwd = fwd_se;
            if (!on_route && !is_fork_branch && cl.allowES() && !cl.allowSE()) {
                q_fwd = false;
            }
            seg.lane_count = queryDirectionalLaneCount(gl, q_fwd);
        } else {
            seg.lane_count = std::max(queryDirectionalLaneCount(gl, true),
                                      queryDirectionalLaneCount(gl, false));
        }
        out.segments.push_back(std::move(seg));
    }
    return out;
}

uint8_t SnetRoadGraph::queryDirectionalLaneCount(uint32_t link_id, bool forward_se) const noexcept {
    if (link_id >= links_.size() || lane_conns_.empty()) return 0u;

    auto directLaneCount = [this](uint32_t lid, bool fwd) noexcept -> uint8_t {
        const auto& l = links_[lid];
        const uint32_t exit_node = fwd ? l.v_node : l.u_node;
        auto it = std::lower_bound(lane_conns_.begin(), lane_conns_.end(), lid,
                                   [](const SnetLaneConn& a, uint32_t k) { return a.in_link_id < k; });
        uint8_t max_lanes = 0u;
        for (; it != lane_conns_.end() && it->in_link_id == lid; ++it) {
            if (it->lane_count == 0u || static_cast<uint32_t>(it->start_lane) + static_cast<uint32_t>(it->lane_count) > 8u) {
                continue;
            }
            if (it->target_count > 0u && it->target_begin < lane_targets_.size()) {
                const uint32_t tgt_lid = lane_targets_[it->target_begin];
                if (tgt_lid < links_.size()) {
                    const auto& tl = links_[tgt_lid];
                    if (tl.u_node != exit_node && tl.v_node != exit_node) {
                        continue;
                    }
                }
            }
            const uint8_t end_lane = static_cast<uint8_t>(it->start_lane + it->lane_count);
            if (end_lane > max_lanes) max_lanes = end_lane;
        }
        return max_lanes;
    };

    const uint8_t direct = directLaneCount(link_id, forward_se);
    if (direct >= 2u) return direct;

    // For short internal intersection stubs, walk back 1 hop (<= 28m, same elevation, same travel direction, < 28 deg)
    const auto& cl = links_[link_id];
    if (!(cl.isJunctionInternal() || cl.length_m <= 24u)) return direct;

    const uint32_t entry_node = forward_se ? cl.u_node : cl.v_node;
    if (entry_node >= nodes_.size()) return direct;

    const auto cur_raw = linkPointsRaw(link_id);
    if (cur_raw.size() < 2) return direct;
    const auto& cp0 = forward_se ? cur_raw.front() : cur_raw.back();
    const auto& cp1 = forward_se ? cur_raw[1] : cur_raw[cur_raw.size() - 2];
    double cdx = static_cast<double>(cp1.x) - static_cast<double>(cp0.x);
    double cdy = static_cast<double>(cp1.y) - static_cast<double>(cp0.y);
    const double clen = std::hypot(cdx, cdy);
    if (clen < 1e-3) return direct;
    cdx /= clen;
    cdy /= clen;

    const double min_cos = 0.882947592858927; // cos(28 deg)
    const auto& nd = nodes_[entry_node];
    uint8_t best_up = direct;
    double best_cos = min_cos;
    for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
        const auto& e = adj_edges_[ei];
        if (e.link_id == link_id || e.link_id >= links_.size()) continue;
        const auto& ul = links_[e.link_id];
        if (ul.isElevated() != cl.isElevated() || ul.isTunnel() != cl.isTunnel()) continue;
        // Upstream link arrives at entry_node in direction up_fwd
        const bool up_fwd = (ul.v_node == entry_node);
        if (up_fwd ? !ul.allowSE() : !ul.allowES()) continue;
        const auto uraw = linkPointsRaw(e.link_id);
        if (uraw.size() < 2) continue;
        const auto& up_prev = up_fwd ? uraw[uraw.size() - 2] : uraw[1];
        const auto& up_end = up_fwd ? uraw.back() : uraw.front();
        double udx = static_cast<double>(up_end.x) - static_cast<double>(up_prev.x);
        double udy = static_cast<double>(up_end.y) - static_cast<double>(up_prev.y);
        const double ulen = std::hypot(udx, udy);
        if (ulen < 1e-3) continue;
        const double cos_ang = (udx * cdx + udy * cdy) / ulen;
        if (cos_ang >= best_cos) {
            const uint8_t up_lanes = directLaneCount(e.link_id, up_fwd);
            if (up_lanes >= 2u) {
                best_cos = cos_ang;
                best_up = up_lanes;
            }
        }
    }
    return best_up;
}

bool SnetRoadGraph::hasHookTurn(uint32_t link_id, bool forward_se) const noexcept {
    if (hook_turns_.empty()) return false;
    const uint32_t state = (link_id << 1) | (forward_se ? 0u : 1u);
    return std::binary_search(hook_turns_.begin(), hook_turns_.end(), state);
}

bool SnetRoadGraph::isTurnProhibited(uint32_t in_link, uint32_t out_link) const noexcept {
    if (static_prohibited_.empty()) return false;
    const uint64_t key = (static_cast<uint64_t>(in_link) << 32) | out_link;
    return std::binary_search(static_prohibited_.begin(), static_prohibited_.end(), key);
}

bool SnetRoadGraph::isTimeDomainActive(uint16_t td_id, uint16_t mmdd, uint16_t hhmm) const noexcept {
    if (td_id >= time_domains_.size()) return true;
    const auto& td = time_domains_[td_id];
    const bool date_ok = (td.start_mmdd <= td.end_mmdd)
                             ? (mmdd >= td.start_mmdd && mmdd <= td.end_mmdd)
                             : (mmdd >= td.start_mmdd || mmdd <= td.end_mmdd);
    if (!date_ok) return false;
    // Standard half-open [start, end) so e.g. 07:00-09:00 expires cleanly at 09:00; keep 24:00 inclusive.
    if (td.start_hhmm <= td.end_hhmm) {
        if (td.end_hhmm >= 2400u) return hhmm >= td.start_hhmm && hhmm <= td.end_hhmm;
        return hhmm >= td.start_hhmm && hhmm < td.end_hhmm;
    }
    return hhmm >= td.start_hhmm || hhmm < td.end_hhmm;
}

bool SnetRoadGraph::isRuleActiveForVehicleAndTime(
    const SnetMultiNoTurn& rule, VehicleType vt,
    uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept {
    uint16_t vbit = kAccessCar;
    if (vt == VehicleType::BigBike) vbit = kAccessBigBike;
    else if (vt == VehicleType::Scooter) vbit = kAccessScooter;
    if ((rule.vehicle_mask & vbit) == 0) return false;
    if (rule.days_mask != 0 && rule.days_mask != 0x7Fu && (rule.days_mask & weekday_bit) == 0) return false;
    bool has_any_td = false;
    for (int k = 0; k < 4; ++k) {
        if (rule.td_ids[k] != 0) {
            has_any_td = true;
            if (isTimeDomainActive(rule.td_ids[k], mmdd, hhmm)) return true;
        }
    }
    return !has_any_td;
}

bool SnetRoadGraph::isForwardSequenceProhibited(
    uint32_t next_state, const uint32_t* rev_prev_states, size_t prev_count,
    VehicleType vt, uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept {
    const auto [lo, hi] = equalRangeKey32(noturn_by_exit_, next_state);
    for (const auto* it = lo; it < hi; ++it) {
        const auto& r = multi_noturn_[it->index];
        const size_t need_prev = static_cast<size_t>(r.length) - 1u;
        if (need_prev > prev_count) continue;
        bool match = true;
        for (size_t k = 0; k < need_prev; ++k) {
            if (rev_prev_states[k] != r.states[need_prev - 1u - k]) { match = false; break; }
        }
        if (match && isRuleActiveForVehicleAndTime(r, vt, mmdd, hhmm, weekday_bit)) return true;
    }
    return false;
}

bool SnetRoadGraph::isBackwardSequenceProhibited(
    uint32_t prev_state, const uint32_t* fwd_next_states, size_t next_count,
    VehicleType vt, uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept {
    const auto [lo, hi] = equalRangeKey32(noturn_by_entry_, prev_state);
    for (const auto* it = lo; it < hi; ++it) {
        const auto& r = multi_noturn_[it->index];
        const size_t need_next = static_cast<size_t>(r.length) - 1u;
        if (need_next > next_count) continue;
        bool match = true;
        for (size_t k = 0; k < need_next; ++k) {
            if (fwd_next_states[k] != r.states[k + 1u]) { match = false; break; }
        }
        if (match && isRuleActiveForVehicleAndTime(r, vt, mmdd, hhmm, weekday_bit)) return true;
    }
    return false;
}

bool SnetRoadGraph::hasProhibitedSubsequence(
    const uint32_t* states, size_t count,
    VehicleType vt, uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept {
    if (count < 2) return false;
    for (size_t end_i = 1; end_i < count; ++end_i) {
        const auto [lo, hi] = equalRangeKey32(noturn_by_exit_, states[end_i]);
        for (const auto* it = lo; it < hi; ++it) {
            const auto& r = multi_noturn_[it->index];
            if (r.length > end_i + 1) continue;
            const size_t start_i = end_i + 1 - r.length;
            bool match = true;
            for (uint8_t k = 0; k < r.length; ++k) {
                if (states[start_i + k] != r.states[k]) { match = false; break; }
            }
            if (match && isRuleActiveForVehicleAndTime(r, vt, mmdd, hhmm, weekday_bit)) return true;
        }
    }
    return false;
}

LaneGuidanceResult SnetRoadGraph::queryLaneGuidance(
    uint32_t in_link_id, const uint32_t* next_links, size_t next_count,
    int8_t in_forward_se_hint, size_t min_match_len) const {
    LaneGuidanceResult out{};
    const size_t req_len = std::max<size_t>(1u, min_match_len);
    if (lane_conns_.empty() || next_links == nullptr || next_count < req_len || in_link_id >= links_.size()) return out;

    const auto& cl = links_[in_link_id];
    uint32_t exit_node = UINT32_MAX;
    if (in_forward_se_hint == 1) exit_node = cl.v_node;
    else if (in_forward_se_hint == 0) exit_node = cl.u_node;
    else if (next_links[0] < links_.size()) {
        const auto& n0 = links_[next_links[0]];
        if (n0.u_node == cl.v_node || n0.v_node == cl.v_node) exit_node = cl.v_node;
        else if (n0.u_node == cl.u_node || n0.v_node == cl.u_node) exit_node = cl.u_node;
    }

    const auto* beg = lane_conns_.data();
    const auto* end = lane_conns_.data() + lane_conns_.size();
    const auto* lo = std::lower_bound(beg, end, in_link_id,
        [](const SnetLaneConn& lc, uint32_t k) { return lc.in_link_id < k; });
    if (lo == end || lo->in_link_id != in_link_id) return out;

    uint8_t max_lanes = 0;
    size_t best_match_len = 0;
    uint8_t best_mask = 0;
    std::array<uint16_t, 8> lane_arrows{};
    std::array<uint8_t, 8> lane_entry_cnt{};
    std::array<bool, 8> lane_has_non_straight{};
    std::array<bool, 8> lane_shares_straight_with_left{};

    for (const auto* it = lo; it < end && it->in_link_id == in_link_id; ++it) {
        if (it->lane_count == 0 || it->start_lane + it->lane_count > 8u) continue;
        if (exit_node != UINT32_MAX && it->target_count > 0 && it->target_begin < lane_targets_.size()) {
            const uint32_t p0_gl = lane_targets_[it->target_begin];
            if (p0_gl < links_.size()) {
                const auto& ncl = links_[p0_gl];
                if (ncl.u_node != exit_node && ncl.v_node != exit_node) continue;
            }
        }
        max_lanes = std::max<uint8_t>(max_lanes, static_cast<uint8_t>(it->start_lane + it->lane_count));
        for (uint8_t i = 0; i < it->lane_count; ++i) {
            const uint8_t lidx = static_cast<uint8_t>(it->start_lane + i);
            const uint8_t mb = it->arrows[i];
            uint16_t arrow = 0;
            if (mb & kLaneArrowLeft) arrow |= kLaneMaskLeft;
            if (mb & kLaneArrowStraight) arrow |= kLaneMaskStraight;
            if (mb & kLaneArrowRight) arrow |= kLaneMaskRight;
            if (mb & kLaneArrowUTurn) arrow |= kLaneMaskUTurn;
            lane_arrows[lidx] |= arrow;
            ++lane_entry_cnt[lidx];
            const uint8_t turn_bits = static_cast<uint8_t>(kLaneArrowLeft | kLaneArrowRight | kLaneArrowUTurn);
            if ((mb & turn_bits) != 0u) lane_has_non_straight[lidx] = true;
            if (i >= 1u && (mb & static_cast<uint8_t>(turn_bits | kLaneArrowStraight)) == kLaneArrowStraight) lane_shares_straight_with_left[lidx] = true;
        }

        if (it->target_count >= req_len &&
            static_cast<size_t>(it->target_begin) + it->target_count <= lane_targets_.size()) {
            const size_t cmp_len = std::min<size_t>(it->target_count, next_count);
            bool matched = (cmp_len >= req_len);
            for (size_t k = 0; k < cmp_len; ++k) {
                if (lane_targets_[it->target_begin + k] != next_links[k]) { matched = false; break; }
            }
            if (matched) {
                uint8_t mask = 0;
                for (uint8_t i = 0; i < it->lane_count; ++i) mask |= static_cast<uint8_t>(1u << (it->start_lane + i));
                if (cmp_len > best_match_len) {
                    best_match_len = cmp_len;
                    best_mask = mask;
                } else if (cmp_len == best_match_len) {
                    best_mask |= mask;
                }
            }
        }
    }

    if (max_lanes >= 2u && best_mask != 0u) {
        out.lane_count = max_lanes;
        out.recommended_mask = best_mask;
        out.lane_arrows = lane_arrows;
        const uint8_t r_idx = static_cast<uint8_t>(max_lanes - 1u);
        out.rightmost_lane_only_same_through =
            (lane_entry_cnt[r_idx] == 1u && !lane_has_non_straight[r_idx] && lane_shares_straight_with_left[r_idx]);
    }
    return out;
}

uint16_t SnetRoadGraph::queryTransitionArrowMask(
    uint32_t in_link_id, uint32_t out_link_id, int8_t in_forward_se_hint) const {
    if (lane_conns_.empty() || in_link_id >= links_.size() || out_link_id >= links_.size()) return 0u;
    const auto& cl = links_[in_link_id];
    uint32_t exit_node = UINT32_MAX;
    if (in_forward_se_hint == 1) exit_node = cl.v_node;
    else if (in_forward_se_hint == 0) exit_node = cl.u_node;

    const auto* beg = lane_conns_.data();
    const auto* end = lane_conns_.data() + lane_conns_.size();
    const auto* lo = std::lower_bound(beg, end, in_link_id,
        [](const SnetLaneConn& lc, uint32_t k) { return lc.in_link_id < k; });
    if (lo == end || lo->in_link_id != in_link_id) return 0u;

    uint16_t mask = 0u;
    for (const auto* it = lo; it < end && it->in_link_id == in_link_id; ++it) {
        if (it->lane_count == 0 || it->target_count == 0 || it->target_begin >= lane_targets_.size()) continue;
        const uint32_t p0_gl = lane_targets_[it->target_begin];
        if (p0_gl != out_link_id) continue;
        if (exit_node != UINT32_MAX) {
            const auto& ncl = links_[p0_gl];
            if (ncl.u_node != exit_node && ncl.v_node != exit_node) continue;
        }
        for (uint8_t i = 0; i < it->lane_count && i < 8u; ++i) {
            const uint8_t mb = it->arrows[i];
            if (mb & kLaneArrowLeft) mask |= kLaneMaskLeft;
            if (mb & kLaneArrowStraight) mask |= kLaneMaskStraight;
            if (mb & kLaneArrowRight) mask |= kLaneMaskRight;
            if (mb & kLaneArrowUTurn) mask |= kLaneMaskUTurn;
        }
    }
    return mask;
}

std::vector<uint16_t> SnetRoadGraph::queryUpcomingLaneArrows(
    uint32_t link_id, bool forward_se, double fraction_along_link, double lookahead_m,
    VehicleType vt, bool unlock_bigbike_freeway) const {
    if (lane_conns_.empty() || link_id >= links_.size()) return {};

    auto extractArrowsFor = [&](uint32_t gl, bool fwd) -> std::vector<uint16_t> {
        const auto& cl = links_[gl];
        const uint32_t exit_node = fwd ? cl.v_node : cl.u_node;
        const auto* beg = lane_conns_.data();
        const auto* end = lane_conns_.data() + lane_conns_.size();
        const auto* lo = std::lower_bound(beg, end, gl,
            [](const SnetLaneConn& lc, uint32_t k) { return lc.in_link_id < k; });
        if (lo == end || lo->in_link_id != gl) return {};

        uint8_t max_lanes = 0;
        std::array<uint16_t, 8> arrows{};
        for (const auto* it = lo; it < end && it->in_link_id == gl; ++it) {
            if (it->lane_count == 0 || it->start_lane + it->lane_count > 8u) continue;
            if (it->target_count > 0 && it->target_begin < lane_targets_.size()) {
                const uint32_t p0_gl = lane_targets_[it->target_begin];
                if (p0_gl < links_.size()) {
                    const auto& ncl = links_[p0_gl];
                    if (ncl.u_node != exit_node && ncl.v_node != exit_node) continue;
                }
            }
            max_lanes = std::max<uint8_t>(max_lanes, static_cast<uint8_t>(it->start_lane + it->lane_count));
            for (uint8_t i = 0; i < it->lane_count; ++i) {
                const uint8_t lidx = static_cast<uint8_t>(it->start_lane + i);
                const uint8_t mb = it->arrows[i];
                uint16_t arrow = 0;
                if (mb & kLaneArrowLeft) arrow |= kLaneMaskLeft;
                if (mb & kLaneArrowStraight) arrow |= kLaneMaskStraight;
                if (mb & kLaneArrowRight) arrow |= kLaneMaskRight;
                if (mb & kLaneArrowUTurn) arrow |= kLaneMaskUTurn;
                arrows[lidx] |= arrow;
            }
        }
        if (max_lanes < 2u) return {};
        // Reject incomplete/gapped approaches (any lane with zero arrow bits) or inverted lateral order
        // (pure-right lane strictly left of pure-left lane) instead of letting UI fabricate fake arrows.
        int min_right_only = 99;
        int max_left_only = -1;
        std::vector<uint16_t> out(max_lanes, 0u);
        for (uint8_t i = 0; i < max_lanes; ++i) {
            const uint16_t a = arrows[i];
            if (a == 0u) return {};
            out[i] = a;
            if ((a & kLaneMaskRight) != 0u && (a & kLaneMaskLeft) == 0u) {
                min_right_only = std::min<int>(min_right_only, i);
            }
            if ((a & kLaneMaskLeft) != 0u && (a & kLaneMaskRight) == 0u) {
                max_left_only = std::max<int>(max_left_only, i);
            }
        }
        if (min_right_only < max_left_only) return {};
        return out;
    };

    auto hasNonStraightTurn = [](const std::vector<uint16_t>& arr) -> bool {
        constexpr uint16_t kTurnBits = kLaneMaskLeft | kLaneMaskRight | kLaneMaskUTurn;
        for (uint16_t a : arr) {
            if ((a & kTurnBits) != 0u) return true;
        }
        return false;
    };

    auto normalizeCorridorName = [](std::string_view raw) -> std::string_view {
        auto stripSuffix = [&](std::string_view sfx) {
            if (raw.size() > sfx.size() && raw.substr(raw.size() - sfx.size()) == sfx) {
                raw.remove_suffix(sfx.size());
            }
        };
        stripSuffix("(\xE5\xBF\xAB\xE8\xBB\x8A\xE9\x81\x93)"); // (快車道)
        stripSuffix("(\xE6\x85\xA2\xE8\xBB\x8A\xE9\x81\x93)"); // (慢車道)
        stripSuffix("\xE5\xBF\xAB\xE8\xBB\x8A\xE9\x81\x93");   // 快車道
        stripSuffix("\xE6\x85\xA2\xE8\xBB\x8A\xE9\x81\x93");   // 慢車道
        static constexpr std::string_view kSecSuffixes[] = {
            "\xE4\xB8\x80\xE6\xAE\xB5", "\xE4\xBA\x8C\xE6\xAE\xB5", "\xE4\xB8\x89\xE6\xAE\xB5",
            "\xE5\x9B\x9B\xE6\xAE\xB5", "\xE4\xBA\x94\xE6\xAE\xB5", "\xE5\x85\xAD\xE6\xAE\xB5",
            "\xE4\xB8\x83\xE6\xAE\xB5", "\xE5\x85\xAB\xE6\xAE\xB5", "\xE4\xB9\x9D\xE6\xAE\xB5",
            "\xE5\x8D\x81\xE6\xAE\xB5",
        };
        for (std::string_view sfx : kSecSuffixes) {
            if (raw.size() > sfx.size() && raw.substr(raw.size() - sfx.size()) == sfx) {
                raw.remove_suffix(sfx.size());
                break;
            }
        }
        return raw;
    };

    const auto& start_cl = links_[link_id];
    const uint32_t orig_name_off = start_cl.name_str_off;
    const std::string orig_name_str = (orig_name_off != 0u) ? roadName(orig_name_off) : std::string{};
    const std::string_view orig_base_name = normalizeCorridorName(orig_name_str);

    uint32_t cur_gl = link_id;
    bool cur_fwd = forward_se;
    const double max_dist = (start_cl.frc <= 1) ? std::max(lookahead_m, 700.0) : lookahead_m;
    // Flip fraction_along_link when traversing ES (v -> u) so remaining distance to exit_node is always accurate.
    const double frac_clamped = std::clamp(fraction_along_link, 0.0, 1.0);
    const double vfrac = cur_fwd ? frac_clamped : (1.0 - frac_clamped);
    double dist_acc = std::max(0.0, (1.0 - vfrac) * static_cast<double>(start_cl.length_m));

    std::vector<uint16_t> fallback_straight;
    const double turn_peek_max_dist = (start_cl.frc <= 1) ? max_dist : std::min(max_dist, 220.0);

    for (int hop = 0; hop < 6; ++hop) {
        const auto& cl = links_[cur_gl];
        const bool ends_at_signal = !cl.isJunctionInternal() &&
                                    (cur_fwd ? cl.hasTrafficLightSE() : cl.hasTrafficLightES());

        if (dist_acc <= max_dist) {
            auto found = extractArrowsFor(cur_gl, cur_fwd);
            if (!found.empty()) {
                // Immediately return genuine turn / dedicated lane arrows, or an all-straight approach
                // that already terminates at a signalized intersection (do not skip past a red-light crossroad).
                if (hasNonStraightTurn(found) || ends_at_signal) {
                    return found;
                }
                if (fallback_straight.empty()) {
                    fallback_straight = std::move(found);
                }
            }
        }
        if (dist_acc >= max_dist) break;
        // If we already captured a valid straight lane fallback, only peek within turn_peek_max_dist for an upcoming turn lane.
        if (!fallback_straight.empty() && dist_acc >= turn_peek_max_dist) break;
        // Do not walk past a signalized intersection from a local/alley road onto another block.
        if (ends_at_signal && start_cl.frc >= 6u) break;

        const uint32_t exit_node = cur_fwd ? cl.v_node : cl.u_node;
        if (exit_node >= nodes_.size()) break;

        const auto cur_raw = linkPointsRaw(cur_gl);
        if (cur_raw.size() < 2) break;
        const auto& p_prev = cur_fwd ? cur_raw[cur_raw.size() - 2] : cur_raw[1];
        const auto& p_end = cur_fwd ? cur_raw.back() : cur_raw.front();
        double in_dx = static_cast<double>(p_end.x) - static_cast<double>(p_prev.x);
        double in_dy = static_cast<double>(p_end.y) - static_cast<double>(p_prev.y);
        const double in_len = std::hypot(in_dx, in_dy);
        if (in_len < 1e-3) break;
        in_dx /= in_len; in_dy /= in_len;

        const auto& nd = nodes_[exit_node];
        uint32_t best_next = UINT32_MAX;
        bool best_fwd = true;
        double best_score = 0.70;
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const auto& e = adj_edges_[ei];
            if (e.link_id == cur_gl || e.link_id >= links_.size()) continue;
            const auto& ncl = links_[e.link_id];
            const bool nfwd = (e.forward_se != 0);
            if (nfwd ? !ncl.allowSE() : !ncl.allowES()) continue;
            if (!isVehicleAllowed(ncl, vt, unlock_bigbike_freeway)) continue;

            // Keep corridor continuity: never leak across elevation/tunnel/ramp tiers or from alleys onto major arterials.
            if (ncl.isElevated() != start_cl.isElevated() || ncl.isTunnel() != start_cl.isTunnel()) continue;
            if (ncl.isRamp() != start_cl.isRamp()) continue;
            if (start_cl.frc >= 6u && ncl.frc <= 4u) continue;

            // Never leak across a different named road (allow same corridor across section boundaries e.g. 三段 -> 四段).
            bool same_corridor = false;
            if (orig_name_off != 0u && ncl.name_str_off == orig_name_off) {
                same_corridor = true;
            } else if (!orig_base_name.empty() && ncl.name_str_off != 0u) {
                const std::string next_name_str = roadName(ncl.name_str_off);
                if (normalizeCorridorName(next_name_str) == orig_base_name) {
                    same_corridor = true;
                } else {
                    continue;
                }
            }

            const auto nraw = linkPointsRaw(e.link_id);
            if (nraw.size() < 2) continue;
            const auto& np0 = nfwd ? nraw.front() : nraw.back();
            const auto& np1 = nfwd ? nraw[1] : nraw[nraw.size() - 2];
            double dx = static_cast<double>(np1.x) - static_cast<double>(np0.x);
            double dy = static_cast<double>(np1.y) - static_cast<double>(np0.y);
            const double len = std::hypot(dx, dy);
            if (len < 1e-3) continue;
            const double cos_ang = (dx * in_dx + dy * in_dy) / len;
            if (cos_ang < 0.70) continue;
            double score = cos_ang + (same_corridor ? 0.20 : 0.0);
            if (score > best_score) {
                best_score = score;
                best_next = e.link_id;
                best_fwd = nfwd;
            }
        }
        if (best_next == UINT32_MAX) break;
        cur_gl = best_next;
        cur_fwd = best_fwd;
        dist_acc += static_cast<double>(links_[cur_gl].length_m);
    }
    return fallback_straight;
}

std::optional<SignpostMatch> SnetRoadGraph::findSignpostForRouteStep(
    const std::vector<uint32_t>& state_seq, size_t step_idx) const {
    if (signpost_by_first_.empty() || step_idx == 0 || step_idx >= state_seq.size()) return std::nullopt;
    const size_t min_p = (step_idx >= 3u) ? (step_idx - 3u) : 0u;
    const SnetSignpost* best = nullptr;
    size_t best_len = 0;

    for (size_t p_idx = min_p; p_idx <= step_idx; ++p_idx) {
        const auto [lo, hi] = equalRangeKey32(signpost_by_first_, state_seq[p_idx]);
        for (const auto* it = lo; it < hi; ++it) {
            const auto& sp = signposts_[it->index];
            if (sp.state_count < 2 || p_idx + sp.state_count > state_seq.size() || p_idx + sp.state_count <= step_idx) continue;
            if (static_cast<size_t>(sp.state_begin) + sp.state_count > signpost_states_.size()) continue;
            bool match = true;
            for (size_t k = 1; k < sp.state_count; ++k) {
                if ((state_seq[p_idx + k] >> 1) != (signpost_states_[sp.state_begin + k] >> 1)) {
                    match = false;
                    break;
                }
            }
            if (match && sp.state_count > best_len) {
                best = &sp;
                best_len = sp.state_count;
            }
        }
    }
    if (!best) return std::nullopt;

    SignpostMatch out{};
    out.exit_label = std::string(stringAt(best->exit_str_off));
    out.destination_text = std::string(stringAt(best->dest_str_off));
    if (!out.exit_label.empty() && !out.destination_text.empty()) {
        out.combined_text = out.exit_label + "\xEF\xBD\x9C" + out.destination_text;
    } else {
        out.combined_text = !out.destination_text.empty() ? out.destination_text : out.exit_label;
    }
    const uint32_t style = best->board_style;
    const auto& cl = links_[state_seq[step_idx] >> 1];
    const auto& prev_cl = links_[state_seq[step_idx - 1] >> 1];
    if (cl.frc == 0 || prev_cl.frc == 0 || style == kBoardFreewayGreen) out.board_style = kBoardFreewayGreen;
    else if (cl.frc == 1 || prev_cl.frc == 1 || style == kBoardExpresswayBlue) out.board_style = kBoardExpresswayBlue;
    else out.board_style = kBoardArterialBlue;
    return out;
}

std::vector<RouteJunctionMatch> SnetRoadGraph::findAllJunctionMatchesForRoute(
    const std::vector<uint32_t>& route_links) const {
    std::vector<RouteJunctionMatch> out;
    if (jv_by_start_.empty() || route_links.size() < 2) return out;
    for (size_t i = 0; i + 1 < route_links.size(); ++i) {
        const auto [lo, hi] = equalRangeKey32(jv_by_start_, route_links[i]);
        size_t best_len = 0;
        std::string best_img;
        for (const auto* it = lo; it < hi; ++it) {
            const auto& jv = junction_views_[it->index];
            if (jv.kind != 0 || jv.link_count < 2 || i + jv.link_count > route_links.size()) continue;
            if (static_cast<size_t>(jv.link_begin) + jv.link_count > jv_links_.size()) continue;
            bool ok = true;
            for (uint32_t k = 1; k < jv.link_count; ++k) {
                if (route_links[i + k] != jv_links_[jv.link_begin + k]) { ok = false; break; }
            }
            if (ok && jv.link_count > best_len) {
                best_len = jv.link_count;
                best_img = std::string(stringAt(jv.day_str_off));
            }
        }
        if (best_len >= 2 && !best_img.empty()) {
            out.push_back({std::move(best_img), i, i + best_len - 1});
        }
    }
    return out;
}

std::optional<RealImageMatch> SnetRoadGraph::findRealImage(uint32_t in_link, uint32_t out_link) const {
    if (jv_by_final_.empty()) return std::nullopt;
    const uint64_t key = (static_cast<uint64_t>(in_link) << 32) | out_link;
    const auto [lo, hi] = equalRangeKey64(jv_by_final_, key);
    for (const auto* it = lo; it < hi; ++it) {
        const auto& jv = junction_views_[it->index];
        if (jv.kind == 1) {
            RealImageMatch m{};
            m.day_name = std::string(stringAt(jv.day_str_off));
            m.overlay_name = std::string(stringAt(jv.overlay_str_off));
            m.night_name = std::string(stringAt(jv.night_str_off));
            if (!m.day_name.empty() || !m.night_name.empty()) return m;
        }
    }
    return std::nullopt;
}

double SnetRoadGraph::lookupMileageKm(uint32_t link_id, double fraction_along_link) const noexcept {
    if (mileages_.empty() || link_id >= links_.size()) return -1.0;
    const auto& cur_cl = links_[link_id];
    const double cur_off_m = std::clamp(fraction_along_link, 0.0, 1.0) * static_cast<double>(cur_cl.length_m);

    auto findMarks = [&](uint32_t gl) -> std::pair<const SnetMileage*, const SnetMileage*> {
        const auto* beg = mileages_.data();
        const auto* end = mileages_.data() + mileages_.size();
        const auto* lo = std::lower_bound(beg, end, gl, [](const SnetMileage& m, uint32_t k) { return m.link_id < k; });
        const auto* hi = lo;
        while (hi < end && hi->link_id == gl) ++hi;
        return {lo, hi};
    };

    const auto [mlo, mhi] = findMarks(link_id);
    const size_t mcnt = static_cast<size_t>(mhi - mlo);
    if (mcnt >= 2) {
        size_t idx = 0;
        while (idx + 2 < mcnt && cur_off_m > mlo[idx + 1].offset_from_u_m) ++idx;
        const double d_span = static_cast<double>(mlo[idx + 1].offset_from_u_m - mlo[idx].offset_from_u_m);
        if (std::abs(d_span) > 1.0) {
            const double t = (cur_off_m - mlo[idx].offset_from_u_m) / d_span;
            const double km = static_cast<double>(mlo[idx].km_mark) +
                              t * static_cast<double>(static_cast<int32_t>(mlo[idx + 1].km_mark) - static_cast<int32_t>(mlo[idx].km_mark));
            if (km >= 0.0 && km < 1000.0) return km;
        }
    }
    if (mcnt >= 1) return static_cast<double>(mlo[0].km_mark);
    if (cur_cl.frc > 2 || cur_cl.isRamp()) return -1.0;

    auto findNearestPostAlong = [&](bool fwd_se) -> std::optional<std::pair<double, uint16_t>> {
        uint32_t g = link_id;
        bool se = fwd_se;
        double acc = fwd_se ? (static_cast<double>(links_[g].length_m) - cur_off_m) : cur_off_m;
        std::unordered_set<uint32_t> vis;
        for (int hop = 0; hop < 6 && acc <= 2500.0; ++hop) {
            vis.insert(g);
            const auto& l = links_[g];
            const uint32_t head = se ? l.v_node : l.u_node;
            const double brg = linkTangentBearingDeg(g, se, /*at_start=*/false);
            const auto& nd = nodes_[head];
            uint32_t next_g = UINT32_MAX;
            bool next_se = true;
            double best_d = 50.0;
            for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                const auto& ed = adj_edges_[ei];
                if (ed.link_id == g || vis.count(ed.link_id) > 0) continue;
                const auto& ncl = links_[ed.link_id];
                if (ncl.isRamp() || ncl.frc > 2) continue;
                const double ad = angleDiffDeg(brg, linkTangentBearingDeg(ed.link_id, ed.forward_se != 0, /*at_start=*/true));
                if (ad < best_d) { best_d = ad; next_g = ed.link_id; next_se = (ed.forward_se != 0); }
            }
            if (next_g == UINT32_MAX) break;
            const auto& nl = links_[next_g];
            const auto [nlo, nhi] = findMarks(next_g);
            if (nlo < nhi) {
                const auto& nm = next_se ? *nlo : *(nhi - 1);
                const double d_post = acc + (next_se ? nm.offset_from_u_m : (static_cast<double>(nl.length_m) - nm.offset_from_u_m));
                return std::make_pair(d_post, nm.km_mark);
            }
            acc += static_cast<double>(nl.length_m);
            g = next_g; se = next_se;
        }
        return std::nullopt;
    };

    const auto fp = findNearestPostAlong(true);
    const auto bp = findNearestPostAlong(false);
    if (fp && bp) {
        const double td = bp->first + fp->first;
        if (td > 10.0 && std::abs(static_cast<int32_t>(fp->second) - static_cast<int32_t>(bp->second)) <= 5) {
            return std::max(0.0, static_cast<double>(bp->second) + (bp->first / td) * (static_cast<int32_t>(fp->second) - static_cast<int32_t>(bp->second)));
        }
    }
    return -1.0;
}

void SnetRoadGraph::deriveRouteNumberAndDirection(
    uint32_t link_id, double travel_heading_deg,
    std::string& out_route_number, std::string& out_direction) const {
    out_route_number.clear();
    out_direction.clear();
    if (!isOpen() || link_id >= links_.size()) return;

    auto extractNumberedRoute = [](const std::string& raw, int& out_num) -> std::string {
        if (raw.empty()) return {};
        std::string s = raw;
        const std::string tai_trad = "\xE8\x87\xBA", tai_simp = "\xE5\x8F\xB0";
        for (size_t pos = 0; (pos = s.find(tai_trad, pos)) != std::string::npos;) {
            s.replace(pos, tai_trad.size(), tai_simp); pos += tai_simp.size();
        }
        auto matchPrefix = [&](const char* prefix, const char* default_tail, bool is_fwy) -> std::string {
            const size_t plen = std::strlen(prefix);
            const size_t pos = s.find(prefix);
            if (pos == std::string::npos) return {};
            size_t dpos = pos + plen, dlen = 0;
            while (dpos + dlen < s.size() && s[dpos + dlen] >= '0' && s[dpos + dlen] <= '9') ++dlen;
            if (dlen == 0) return {};
            out_num = std::atoi(s.substr(dpos, dlen).c_str());
            size_t tail_pos = dpos + dlen;
            std::string badge = std::string(prefix) + s.substr(dpos, dlen);
            static constexpr const char* kBranches[] = {"\xE7\x94\xB2", "\xE4\xB9\x99", "\xE4\xB8\x99", "\xE4\xB8\x81"};
            for (const char* b : kBranches) {
                const size_t bl = std::strlen(b);
                if (tail_pos + bl <= s.size() && s.compare(tail_pos, bl, b) == 0) {
                    badge += b;
                    if (!is_fwy) badge += "\xE7\xB7\x9A";
                    return badge;
                }
            }
            const char* hao = "\xE8\x99\x9F";
            const char* xian = "\xE7\xB7\x9A";
            if (is_fwy || s.compare(tail_pos, std::strlen(hao), hao) == 0) badge += hao;
            else if (s.compare(tail_pos, std::strlen(xian), xian) == 0) badge += xian;
            else badge += default_tail;
            return badge;
        };
        if (auto r = matchPrefix("\xE5\x9C\x8B\xE9\x81\x93", "\xE8\x99\x9F", true); !r.empty()) return r;
        if (auto r = matchPrefix("\xE5\x8F\xB0", "\xE7\xB7\x9A", false); !r.empty()) return r;
        if (auto r = matchPrefix("\xE5\xB8\x82\xE9\x81\x93", "\xE7\xB7\x9A", false); !r.empty()) return r;
        if (auto r = matchPrefix("\xE7\xB8\xA3\xE9\x81\x93", "\xE7\xB7\x9A", false); !r.empty()) return r;

        struct NamedHwy { const char* substr; const char* code; int num; };
        static constexpr NamedHwy kNamedHwys[] = {
            {"\xE4\xB8\xAD\xE5\xB1\xB1\xE9\xAB\x98\xE9\x80\x9F", "\xE5\x9C\x8B\xE9\x81\x93" "1\xE8\x99\x9F", 1},
            {"\xE6\xB1\x90\xE6\xAD\xA2\xE4\xBA\x94\xE8\x82\xA1\xE9\xAB\x98\xE6\x9E\xB6", "\xE5\x9C\x8B\xE9\x81\x93" "1\xE8\x99\x9F", 1},
            {"\xE4\xBA\x94\xE8\x82\xA1\xE6\xA5\x8A\xE6\xA2\x85\xE9\xAB\x98\xE6\x9E\xB6", "\xE5\x9C\x8B\xE9\x81\x93" "1\xE8\x99\x9F", 1},
            {"\xE7\xA6\x8F\xE7\x88\xBE\xE6\x91\xA9\xE6\xB2\x99\xE9\xAB\x98\xE9\x80\x9F", "\xE5\x9C\x8B\xE9\x81\x93" "3\xE8\x99\x9F", 3},
            {"\xE8\x94\xA3\xE6\xB8\xAD\xE6\xB0\xB4\xE9\xAB\x98\xE9\x80\x9F", "\xE5\x9C\x8B\xE9\x81\x93" "5\xE8\x99\x9F", 5},
            {"\xE6\xB0\xB4\xE6\xB2\x99\xE9\x80\xA3\xE9\xAB\x98\xE9\x80\x9F", "\xE5\x9C\x8B\xE9\x81\x93" "6\xE8\x99\x9F", 6},
            {"\xE8\xA5\xBF\xE9\x83\xA8\xE6\xBF\xB1\xE6\xB5\xB7\xE5\xBF\xAB\xE9\x80\x9F", "\xE5\x8F\xB0" "61\xE7\xB7\x9A", 61},
            {"\xE5\x85\xAB\xE9\x87\x8C\xE6\x96\xB0\xE5\xBA\x97", "\xE5\x8F\xB0" "64\xE7\xB7\x9A", 64},
            {"\xE4\xBA\x94\xE8\x82\xA1\xE5\x9C\x9F\xE5\x9F\x8E", "\xE5\x8F\xB0" "65\xE7\xB7\x9A", 65},
            {"\xE5\xBF\xAB\xE5\xAE\x98\xE9\x9C\xA7\xE5\xB3\xB0", "\xE5\x8F\xB0" "74\xE7\xB7\x9A", 74}
        };
        for (const auto& nh : kNamedHwys) {
            if (s.find(nh.substr) != std::string::npos) { out_num = nh.num; return nh.code; }
        }
        return {};
    };

    int route_num = -1;
    std::string found = extractNumberedRoute(roadName(links_[link_id].name_str_off), route_num);
    if (found.empty()) {
        std::string badge = routeNumberBadge(link_id);
        if (!badge.empty()) {
            found = extractNumberedRoute(badge, route_num);
            if (found.empty()) found = std::move(badge);
        }
    }
    if (found.empty()) return;
    out_route_number = std::move(found);
    if (route_num >= 0) {
        double hdg = std::fmod(travel_heading_deg, 360.0);
        if (hdg < 0.0) hdg += 360.0;
        const bool is_fwy = (out_route_number.find("\xE5\x9C\x8B\xE9\x81\x93") != std::string::npos);
        const bool is_branch =
            (out_route_number.find("\xE7\x94\xB2") != std::string::npos) ||
            (out_route_number.find("\xE4\xB9\x99") != std::string::npos) ||
            (out_route_number.find("\xE4\xB8\x99") != std::string::npos) ||
            (out_route_number.find("\xE4\xB8\x81") != std::string::npos);
        const bool is_prov_expwy =
            (!is_fwy && !is_branch &&
             out_route_number.find("\xE5\x8F\xB0") != std::string::npos &&
             route_num >= 61 && route_num <= 88);
        if (is_fwy || is_prov_expwy) {
            // National freeways & main numbered expressways follow official odd=N/S, even=E/W axis
            if ((route_num % 2) == 1) {
                out_direction = (hdg < 90.0 || hdg >= 270.0) ? "\xE5\x8C\x97\xE4\xB8\x8A" : "\xE5\x8D\x97\xE4\xB8\x8B";
            } else {
                out_direction = (hdg < 180.0) ? "\xE6\x9D\xB1\xE5\x90\x91" : "\xE8\xA5\xBF\xE5\x90\x91";
            }
        } else {
            // Ordinary provincial routes, branch highways (e.g. 台17乙線), and county/city routes
            // follow actual geometric travel axis so east-west branches never mislabel West as 北上!
            if (hdg >= 45.0 && hdg < 135.0) {
                out_direction = "\xE6\x9D\xB1\xE5\x90\x91";
            } else if (hdg >= 225.0 && hdg < 315.0) {
                out_direction = "\xE8\xA5\xBF\xE5\x90\x91";
            } else if (hdg < 45.0 || hdg >= 315.0) {
                out_direction = "\xE5\x8C\x97\xE4\xB8\x8A";
            } else {
                out_direction = "\xE5\x8D\x97\xE4\xB8\x8B";
            }
        }
    }
}

float SnetRoadGraph::linkHeightLimitMeters(uint32_t link_id) const noexcept {
    if (link_id >= links_.size()) return 0.0f;
    return static_cast<float>(links_[link_id].height_limit_cm) * 0.01f;
}

std::optional<OpenShoulderInfo> SnetRoadGraph::queryOpenShoulder(
    uint32_t link_id, bool forward_se, uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const {
    if (open_shoulder_states_.empty() || link_id >= links_.size()) return std::nullopt;
    const uint32_t st = (link_id << 1) | (forward_se ? 0u : 1u);
    const auto [lo, hi] = equalRangeKey32(open_shoulder_states_, st);
    if (lo == hi || lo->index >= open_shoulders_.size()) return std::nullopt;

    const auto& z = open_shoulders_[lo->index];
    OpenShoulderInfo out{};
    out.speed_limit_kmh = z.speed_limit_kmh;
    out.length_m = z.length_m;
    auto fmtHHMM = [](uint16_t v) -> std::string {
        char buf[8]{};
        std::snprintf(buf, sizeof(buf), "%02u:%02u", static_cast<unsigned>(v / 100u), static_cast<unsigned>(v % 100u));
        return std::string(buf);
    };
    for (uint32_t k = 0; k < z.sched_count && (z.sched_begin + k) < open_shoulder_scheds_.size(); ++k) {
        const auto& sc = open_shoulder_scheds_[z.sched_begin + k];
        const bool d_ok = (sc.start_mmdd <= sc.end_mmdd) ? (mmdd >= sc.start_mmdd && mmdd <= sc.end_mmdd)
                                                         : (mmdd >= sc.start_mmdd || mmdd <= sc.end_mmdd);
        const bool t_ok = (sc.start_hhmm <= sc.end_hhmm) ? (hhmm >= sc.start_hhmm && hhmm <= sc.end_hhmm)
                                                         : (hhmm >= sc.start_hhmm || hhmm <= sc.end_hhmm);
        const bool w_ok = (sc.weekday_flags == 0u) || ((sc.weekday_flags & weekday_bit) != 0u) || ((sc.weekday_flags & 0x7Fu) == 0u);
        if (out.hours_label.empty() && sc.end_hhmm > 0) out.hours_label = fmtHHMM(sc.start_hhmm) + "-" + fmtHHMM(sc.end_hhmm);
        if (d_ok && t_ok && w_ok) {
            out.is_open_now = true;
            out.hours_label = fmtHHMM(sc.start_hhmm) + "-" + fmtHHMM(sc.end_hhmm);
            break;
        }
    }
    return out;
}

std::optional<RoadkillMatch> SnetRoadGraph::findRoadkillAhead(
    uint32_t start_link_id, bool forward_se, double fraction_along_link, double lookahead_m) const {
    if (roadkill_.empty() || start_link_id >= links_.size()) return std::nullopt;
    uint32_t cur_gl = start_link_id;
    bool cur_se = forward_se;
    double accum_m = 0.0;
    std::unordered_set<uint32_t> vis;

    for (int hop = 0; hop < 10 && accum_m <= lookahead_m; ++hop) {
        const uint32_t st = (cur_gl << 1) | (cur_se ? 0u : 1u);
        if (!vis.insert(st).second) break;
        const auto& cl = links_[cur_gl];
        const double vfrac = (hop == 0) ? (cur_se ? std::clamp(fraction_along_link, 0.0, 1.0)
                                                  : std::clamp(1.0 - fraction_along_link, 0.0, 1.0)) : 0.0;
        const double vdist = vfrac * static_cast<double>(cl.length_m);

        auto lo = std::lower_bound(roadkill_.begin(), roadkill_.end(), st,
            [](const SnetRoadkill& r, uint32_t k) { return r.state < k; });
        double best_d = 1e9;
        uint32_t best_id = 0;
        for (auto it = lo; it != roadkill_.end() && it->state == st; ++it) {
            const double d_on = static_cast<double>(it->offset_m) - vdist;
            if (hop == 0 && d_on < -10.0) continue;
            const double td = std::max(1.0, accum_m + std::max(0.0, d_on));
            if (td <= lookahead_m && td < best_d) { best_d = td; best_id = it->id; }
        }
        if (best_id != 0) return RoadkillMatch{best_id, best_d};

        accum_m += (1.0 - vfrac) * static_cast<double>(cl.length_m);
        if (accum_m > lookahead_m) break;
        const uint32_t head = cur_se ? cl.v_node : cl.u_node;
        const double brg = linkTangentBearingDeg(cur_gl, cur_se, /*at_start=*/false);
        const auto& nd = nodes_[head];
        uint32_t best_next = UINT32_MAX; bool best_se = true; double best_ang = 45.0;
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const auto& ed = adj_edges_[ei];
            if (ed.link_id == cur_gl) continue;
            const auto& ncl = links_[ed.link_id];
            if (!(ed.forward_se ? ncl.allowSE() : ncl.allowES())) continue;
            const double ad = angleDiffDeg(brg, linkTangentBearingDeg(ed.link_id, ed.forward_se != 0, /*at_start=*/true));
            if (ad < best_ang) { best_ang = ad; best_next = ed.link_id; best_se = (ed.forward_se != 0); }
        }
        if (best_next == UINT32_MAX) break;
        cur_gl = best_next; cur_se = best_se;
    }
    return std::nullopt;
}

std::optional<HighwayFacilityMatch> SnetRoadGraph::findUpcomingHighwayFacility(
    uint32_t start_link_id, bool forward_se, double fraction_along_link, double lookahead_m) const {
    if (highway_facilities_.empty() || start_link_id >= links_.size()) return std::nullopt;
    uint32_t cur_gl = start_link_id;
    bool cur_se = forward_se;
    double accum_m = 0.0;
    std::unordered_set<uint32_t> vis;

    for (int hop = 0; hop < 25 && accum_m <= lookahead_m; ++hop) {
        const uint32_t st = (cur_gl << 1) | (cur_se ? 0u : 1u);
        if (!vis.insert(st).second) break;
        const auto& cl = links_[cur_gl];
        const double vfrac = (hop == 0) ? (cur_se ? std::clamp(fraction_along_link, 0.0, 1.0)
                                                  : std::clamp(1.0 - fraction_along_link, 0.0, 1.0)) : 0.0;
        const uint32_t head = cur_se ? cl.v_node : cl.u_node;
        const auto& hnd = nodes_[head];
        const double dist_to_head = accum_m + (1.0 - vfrac) * static_cast<double>(cl.length_m);

        if (dist_to_head >= 80.0 && dist_to_head <= lookahead_m) {
            for (const auto& f : highway_facilities_) {
                if (std::abs(f.x - hnd.x) > 120 || std::abs(f.y - hnd.y) > 120) continue;
                const std::string_view fname = stringAt(f.name_str_off);
                if (fname.empty() || fname.find("\xE5\x85\xA5\xE5\x8F\xA3") != std::string_view::npos) continue;
                if (std::hypot(static_cast<double>(f.x - hnd.x), static_cast<double>(f.y - hnd.y)) <= 120.0) {
                    return HighwayFacilityMatch{std::string(fname), std::string(stringAt(f.code_str_off)), dist_to_head};
                }
            }
        }
        accum_m = dist_to_head;
        if (accum_m > lookahead_m) break;
        const double brg = linkTangentBearingDeg(cur_gl, cur_se, /*at_start=*/false);
        uint32_t best_next = UINT32_MAX; bool best_se = true; double best_ang = 40.0;
        for (uint32_t ei = hnd.adj_begin; ei < hnd.adj_end; ++ei) {
            const auto& ed = adj_edges_[ei];
            if (ed.link_id == cur_gl) continue;
            const auto& ncl = links_[ed.link_id];
            if (!(ed.forward_se ? ncl.allowSE() : ncl.allowES()) || ncl.frc > 1 || ncl.isRamp()) continue;
            const double ad = angleDiffDeg(brg, linkTangentBearingDeg(ed.link_id, ed.forward_se != 0, /*at_start=*/true));
            if (ad < best_ang) { best_ang = ad; best_next = ed.link_id; best_se = (ed.forward_se != 0); }
        }
        if (best_next == UINT32_MAX) break;
        cur_gl = best_next; cur_se = best_se;
    }
    return std::nullopt;
}

uint8_t SnetRoadGraph::classifyTrafficLOS(uint8_t speed_kmh, uint8_t max_speed_kmh, uint8_t frc) noexcept {
    if (speed_kmh < 1u) return 0u;
    const int spd = static_cast<int>(speed_kmh);
    const int mx = std::max<int>(20, static_cast<int>(max_speed_kmh));
    if (frc <= 1u) {
        if (spd >= (mx * 80) / 100) return 1u;
        if (spd >= (mx * 60) / 100) return 3u;
        if (spd >= (mx * 30) / 100) return 4u;
        return 5u;
    }
    if (frc == 2u) {
        if (spd >= 40) return 1u;
        if (spd >= 30) return 3u;
        if (spd >= 20) return 4u;
        return 5u;
    }
    if (spd >= (mx * 60) / 100) return 1u;
    if (spd >= (mx * 40) / 100) return 3u;
    if (spd >= (mx * 20) / 100) return 4u;
    return 5u;
}

TrafficLinkStatus SnetRoadGraph::queryOfflineTraffic(
    uint32_t link_id, bool forward_se, uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept {
    TrafficLinkStatus out{};
    if (link_id >= links_.size()) return out;
    const auto& cl = links_[link_id];
    uint8_t posted = forward_se ? cl.speed_se : cl.speed_es;
    if (posted == 0u) posted = std::max<uint8_t>(cl.speed_se, cl.speed_es);
    if (posted < 20u) posted = (cl.frc == 0u) ? 100u : (cl.frc == 1u ? 70u : 50u);
    out.freeflow_kmh = posted;

    if (!traffic_td_.empty()) {
        auto it = std::lower_bound(traffic_td_.begin(), traffic_td_.end(), link_id,
            [](const SnetTrafficTd& ov, uint32_t k) { return ov.link_id < k; });
        for (; it != traffic_td_.end() && it->link_id == link_id; ++it) {
            if ((it->forward_se != 0) != forward_se) continue;
            if ((it->weekday_mask & weekday_bit) == 0u) continue;
            const bool d_ok = (it->start_mmdd <= it->end_mmdd) ? (mmdd >= it->start_mmdd && mmdd <= it->end_mmdd)
                                                               : (mmdd >= it->start_mmdd || mmdd <= it->end_mmdd);
            const bool t_ok = (it->start_hhmm <= it->end_hhmm) ? (hhmm >= it->start_hhmm && hhmm < it->end_hhmm)
                                                               : (hhmm >= it->start_hhmm || hhmm < it->end_hhmm);
            if (d_ok && t_ok && it->speed_kmh > 0u) {
                out.is_monitored = true;
                out.speed_kmh = it->speed_kmh;
                out.los = classifyTrafficLOS(out.speed_kmh, posted, cl.frc);
                return out;
            }
        }
    }

    const uint8_t meta = cl.traffic_meta;
    const uint8_t dir_bit = forward_se ? 0x01u : 0x02u;
    if ((meta & dir_bit) == 0u) return out;

    out.is_monitored = true;
    const uint8_t metro_tier = static_cast<uint8_t>((meta >> 2) & 0x03u);
    const uint8_t bucket = static_cast<uint8_t>((meta >> 4) & 0x0Fu);
    const double tod = static_cast<double>(hhmm / 100u) + static_cast<double>(hhmm % 100u) / 60.0;
    const bool is_weekend = ((weekday_bit & 0x41u) != 0u);
    auto bell = [](double x, double center, double hw) noexcept {
        const double z = (x - center) / hw;
        return std::exp(-0.5 * z * z);
    };
    const double demand = !is_weekend
        ? std::max({0.92 * bell(tod, 8.35, 0.80), 0.36 * bell(tod, 12.30, 1.00), 1.00 * bell(tod, 18.25, 0.95)})
        : std::max(0.52 * bell(tod, 11.15, 1.25), 0.68 * bell(tod, 16.50, 1.65));

    if (tod >= 22.5 || tod <= 6.0 || demand < 0.14) {
        out.speed_kmh = posted; out.los = 1u; return out;
    }
    double tw = (metro_tier == 3u) ? 1.00 : (metro_tier == 2u ? 0.72 : (metro_tier == 1u ? 0.36 : 0.12));
    const double sens = 0.45 + (static_cast<double>((bucket + (forward_se ? 3u : 9u)) & 0x0Fu) / 15.0) * 0.75;
    double bonus = (cl.isRamp() ? 0.14 : 0.0) + ((forward_se ? cl.hasTrafficLightSE() : cl.hasTrafficLightES()) ? 0.08 : 0.0) + (cl.frc == 1u ? 0.07 : 0.0);
    const double cong = std::clamp(demand * tw * sens + bonus * demand, 0.0, 0.92);
    const double ratio = (cong > 0.28) ? std::clamp(1.0 - (cong - 0.12) * 0.96, 0.18, 0.95) : 1.0;
    out.speed_kmh = static_cast<uint8_t>(std::clamp<int>(static_cast<int>(std::lround(posted * ratio)), 8, posted));
    out.los = classifyTrafficLOS(out.speed_kmh, posted, cl.frc);
    return out;
}

bool SnetRoadGraph::areLinksTopologicallyConnected(uint32_t link_a, uint32_t link_b) const noexcept {
    if (!isOpen() || link_a >= links_.size() || link_b >= links_.size()) return false;
    if (link_a == link_b) return true;
    const auto& la = links_[link_a];
    const auto& lb = links_[link_b];
    if (la.u_node == lb.u_node || la.u_node == lb.v_node || la.v_node == lb.u_node || la.v_node == lb.v_node) return true;
    const uint32_t ends_a[2] = {la.u_node, la.v_node};
    for (uint32_t na : ends_a) {
        if (na >= nodes_.size()) continue;
        const auto& nd = nodes_[na];
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const auto& e = adj_edges_[ei];
            if (e.link_id == link_b) return true;
            if (links_[e.link_id].length_m <= 45 && (e.to_node == lb.u_node || e.to_node == lb.v_node)) return true;
        }
    }
    return false;
}

bool SnetRoadGraph::areLinksForwardConnected(
    uint32_t prev_link_id, bool prev_forward_se, uint32_t next_link_id, bool next_forward_se) const noexcept {
    if (!isOpen() || prev_link_id >= links_.size() || next_link_id >= links_.size()) return false;
    if (prev_link_id == next_link_id) return true;
    const auto& lp = links_[prev_link_id];
    const auto& ln = links_[next_link_id];
    const uint32_t prev_head = prev_forward_se ? lp.v_node : lp.u_node;
    const uint32_t next_tail = next_forward_se ? ln.u_node : ln.v_node;
    if (prev_head == next_tail) return true;
    if (prev_head < nodes_.size()) {
        const auto& nd = nodes_[prev_head];
        const uint32_t next_head = next_forward_se ? ln.v_node : ln.u_node;
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const auto& e = adj_edges_[ei];
            if (e.link_id == prev_link_id) continue;
            if (e.link_id == next_link_id && e.to_node == next_head) return true;
            if (links_[e.link_id].length_m <= 45 && e.to_node == next_tail) return true;
        }
    }
    return false;
}

std::optional<RoadSnapResult> SnetRoadGraph::snapToRoad(
    double x_m, double y_m, VehicleType vt, RoadLayerFilter layer_filter,
    double max_search_radius_m, std::optional<double> heading_deg, bool unlock_bigbike_freeway,
    std::optional<uint32_t> previous_link_id,
    const std::unordered_set<uint32_t>* active_route_links,
    int8_t vertical_layer_hint,
    double gps_accuracy_m) const {
    if (!isOpen()) return std::nullopt;

    auto verticalTier = [](const SnetLink& l) noexcept -> int8_t {
        if (l.isElevated()) return 1;
        if (l.isTunnel() || l.isUnderpass() || l.isTrueTunnel()) return -1;
        return 0;
    };
    // Adaptive GPS sigma scaling (Newson & Krumm / Kalman innovation):
    // When GNSS accuracy degrades (>10m near underpass portals / urban canyons), down-weight noisy
    // 2D distance so topological connectivity, gyro-stabilized heading, and barometer elevation dominate.
    const double clamped_acc = std::clamp(gps_accuracy_m > 0.0 ? gps_accuracy_m : 10.0, 8.0, 35.0);
    const double gps_sigma_scale = 10.0 / clamped_acc;

    bool prev_fwd_se = true;
    bool prev_dir_known = false;
    if (previous_link_id.has_value() && *previous_link_id < links_.size()) {
        const auto& prev_cl = links_[*previous_link_id];
        if (prev_cl.allowSE() && !prev_cl.allowES()) { prev_fwd_se = true; prev_dir_known = true; }
        else if (prev_cl.allowES() && !prev_cl.allowSE()) { prev_fwd_se = false; prev_dir_known = true; }
        else if (heading_deg.has_value()) {
            const double brg_se = linkTangentBearingDeg(*previous_link_id, /*forward_se=*/true, /*at_start=*/false);
            prev_fwd_se = (angleDiffDeg(*heading_deg, brg_se) <= angleDiffDeg(*heading_deg, std::fmod(brg_se + 180.0, 360.0)));
            prev_dir_known = true;
        }
    }

    std::vector<uint32_t> nearby;
    collectLinksInTwd97Box({x_m - max_search_radius_m, y_m - max_search_radius_m,
                            x_m + max_search_radius_m, y_m + max_search_radius_m}, nearby);
    // Defense-in-depth for curved mountain roads / loop ramps / long tunnels: always include the
    // previous link and its direct endpoint-adjacent links in `nearby` so a moving vehicle can NEVER
    // lose its current road even if an older `.snet` omitted a curved link from an intermediate grid cell!
    if (previous_link_id.has_value() && *previous_link_id < links_.size()) {
        auto addIfMissing = [&](uint32_t lid) {
            if (lid >= links_.size()) return;
            if (std::find(nearby.begin(), nearby.end(), lid) == nearby.end()) {
                nearby.push_back(lid);
            }
        };
        const uint32_t pgl = *previous_link_id;
        addIfMissing(pgl);
        const auto& pcl = links_[pgl];
        const uint32_t ends[2] = {pcl.u_node, pcl.v_node};
        for (uint32_t nid : ends) {
            if (nid >= nodes_.size()) continue;
            const auto& nd = nodes_[nid];
            for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                addIfMissing(adj_edges_[ei].link_id);
            }
        }
    }

    auto runPass = [&](RoadLayerFilter active_filter) -> std::optional<RoadSnapResult> {
        double best_fwd_score = max_search_radius_m + 200.0;
        RoadSnapResult best_fwd{}; bool found_fwd = false;
        double best_fwd_non_exp_score = max_search_radius_m + 200.0;
        RoadSnapResult best_fwd_non_exp{}; bool found_fwd_non_exp = false;
        bool has_near_ordinary_surface = false;
        double best_any_score = max_search_radius_m + 400.0;
        RoadSnapResult best_any{}; bool found_any = false;
        bool seen_elevated_near = false, seen_surface_near = false;

        for (uint32_t gl_id : nearby) {
            const auto& cl = links_[gl_id];
            if (!cl.allowSE() && !cl.allowES()) continue;
            if (!isVehicleAllowed(cl, vt, unlock_bigbike_freeway)) continue;

            const auto poly = linkPolyline(gl_id);
            if (poly.size() < 2) continue;

            double total_len = 0.0;
            for (size_t k = 0; k + 1 < poly.size(); ++k)
                total_len += GeoProjection::planarDistance(poly[k].x, poly[k].y, poly[k + 1].x, poly[k + 1].y);

            double min_d2 = 1e18, best_arc = 0.0, best_brg_se = 0.0, accum = 0.0;
            Twd97Coord best_pt{};
            for (size_t k = 0; k + 1 < poly.size(); ++k) {
                const double ax = poly[k].x, ay = poly[k].y, bx = poly[k + 1].x, by = poly[k + 1].y;
                const double vx = bx - ax, vy = by - ay;
                const double len2 = vx * vx + vy * vy;
                const double slen = std::sqrt(len2);
                const double t = (len2 > 1e-6) ? std::clamp(((x_m - ax) * vx + (y_m - ay) * vy) / len2, 0.0, 1.0) : 0.0;
                const double px = ax + t * vx, py = ay + t * vy;
                const double d2 = (x_m - px) * (x_m - px) + (y_m - py) * (y_m - py);
                if (d2 < min_d2) {
                    min_d2 = d2; best_pt = {px, py}; best_arc = accum + t * slen;
                    best_brg_se = (slen > 1e-3) ? GeoProjection::planarBearingDeg(ax, ay, bx, by) : 0.0;
                }
                accum += slen;
            }
            const double dist = std::sqrt(min_d2);
            if (dist > max_search_radius_m) continue;

            if (dist <= 30.0) {
                bool h_ok = true;
                if (heading_deg.has_value()) {
                    const double e_se = cl.allowSE() ? angleDiffDeg(*heading_deg, best_brg_se) : 999.0;
                    const double e_es = cl.allowES() ? angleDiffDeg(*heading_deg, std::fmod(best_brg_se + 180.0, 360.0)) : 999.0;
                    h_ok = (std::min(e_se, e_es) <= 45.0);
                }
                if (h_ok) {
                    if (cl.isElevated()) seen_elevated_near = true;
                    else if (!cl.isRamp()) seen_surface_near = true;
                }
            }

            if (active_filter == RoadLayerFilter::ElevatedOnly && !cl.isElevated()) continue;
            if (active_filter == RoadLayerFilter::SurfaceOnly && (cl.isElevated() || cl.isTunnel())) continue;
            if (active_filter == RoadLayerFilter::FastLaneOnly && !cl.isFastLane()) continue;
            if (active_filter == RoadLayerFilter::SlowLaneOnly && !cl.isSlowLane()) continue;

            bool chosen_se = cl.allowSE();
            double chosen_hdg = chosen_se ? best_brg_se : std::fmod(best_brg_se + 180.0, 360.0);
            double heading_pen = 0.0, heading_err = 0.0;
            bool is_wrong = false;
            if (heading_deg.has_value()) {
                const double brg_es = std::fmod(best_brg_se + 180.0, 360.0);
                const double e_se = cl.allowSE() ? angleDiffDeg(*heading_deg, best_brg_se) : 999.0;
                const double e_es = cl.allowES() ? angleDiffDeg(*heading_deg, brg_es) : 999.0;
                if (e_es < e_se) { chosen_se = false; chosen_hdg = brg_es; }
                else { chosen_se = true; chosen_hdg = best_brg_se; }
                heading_err = std::min(e_se, e_es);
                if (heading_err > 100.0) { is_wrong = true; heading_pen = 160.0; }
                else heading_pen = (heading_err / 90.0) * 18.0;
            }

            const double raw_score = dist * gps_sigma_scale + heading_pen;
            double eff_score = raw_score;
            const bool is_unnamed_svc =
                (cl.frc >= 9u && cl.name_str_off == 0u && !cl.isRamp() && cl.form() != SnetRoadForm::ServiceArea);
            const bool is_restricted_lane = cl.isRestrictedLane();
            const double minor_lane_base_pen =
                (is_restricted_lane && is_unnamed_svc) ? 10.0 :
                (is_unnamed_svc ? 8.0 : (is_restricted_lane ? 6.0 : 0.0));
            if (is_wrong && minor_lane_base_pen > 0.0) {
                eff_score += minor_lane_base_pen;
            }
            if (!is_wrong) {
                const int8_t cand_tier = verticalTier(cl);
                // 3D Barometric / IMU vertical emission weights (-1 = underpass/tunnel, +1 = elevated)
                if (vertical_layer_hint < 0) {
                    if (cand_tier < 0) {
                        eff_score -= 12.0;
                    } else if (cl.form() == SnetRoadForm::UnderpassSurface) {
                        eff_score += 14.0;
                    } else if (cand_tier > 0) {
                        eff_score += 24.0;
                    }
                } else if (vertical_layer_hint > 0) {
                    if (cand_tier > 0 || cl.isRamp()) {
                        eff_score -= 10.0;
                    } else if (cand_tier < 0) {
                        eff_score += 24.0;
                    }
                }

                bool fwd_conn = false, disc_grade = false, div_sib = false;
                const bool cand_on_route = (active_route_links != nullptr && active_route_links->count(gl_id) > 0);
                const bool prev_on_route = (active_route_links != nullptr && previous_link_id.has_value() &&
                                            active_route_links->count(*previous_link_id) > 0);
                const bool off_route_prev_bias = (active_route_links != nullptr && !prev_on_route);
                if (previous_link_id.has_value() && *previous_link_id < links_.size()) {
                    const auto& pcl = links_[*previous_link_id];
                    const int8_t prev_tier = verticalTier(pcl);
                    if (gl_id == *previous_link_id) {
                        fwd_conn = true;
                        if (prev_tier < 0) {
                            const double stay_bonus = off_route_prev_bias ? 5.5 : 11.5;
                            if (dist <= 38.0 && heading_err <= 60.0)
                                eff_score -= (dist <= 18.0) ? stay_bonus : (stay_bonus * (38.0 - dist) / 20.0);
                        } else if (dist <= 24.0 && heading_err <= 55.0) {
                            const double stay_bonus = off_route_prev_bias ? 2.5 : 6.5;
                            eff_score -= (dist <= 12.0) ? stay_bonus : (stay_bonus * (24.0 - dist) / 12.0);
                        }
                    } else {
                        const bool fc = prev_dir_known
                            ? areLinksForwardConnected(*previous_link_id, prev_fwd_se, gl_id, chosen_se)
                            : areLinksTopologicallyConnected(*previous_link_id, gl_id);
                        if (fc) {
                            fwd_conn = true;
                            if (prev_tier < 0) {
                                if (dist <= 35.0 && heading_err <= 60.0) eff_score -= off_route_prev_bias ? 4.5 : 9.5;
                            } else if (dist <= 24.0 && heading_err <= 55.0) {
                                eff_score -= (off_route_prev_bias && !cand_on_route) ? 2.0 : 5.0;
                                // Gentle same-road non-ramp continuity tie-breaker: prevents lateral GPS jitter
                                // from jumping onto an adjacent diverging expressway on-ramp while cruising straight.
                                if (!pcl.isRamp() && !cl.isRamp() &&
                                    pcl.name_str_off != 0 && cl.name_str_off == pcl.name_str_off &&
                                    dist <= 20.0 && heading_err <= 35.0) {
                                    eff_score -= 2.5;
                                }
                                // Physical gore-split hysteresis: when cruising on a surface arterial past a
                                // diverging expressway/freeway on-ramp that is NOT on the active route,
                                // require clear lateral divergence before entering the ramp so ±5m GPS jitter
                                // doesn't falsely jump onto the ramp and trigger elevated speed alerts.
                                if (!cand_on_route && !pcl.isRamp() && !pcl.isElevated() && pcl.frc >= 2 &&
                                    cl.isRamp() && cl.frc <= 1 && vertical_layer_hint <= 0) {
                                    eff_score += 4.5;
                                }
                            }
                        } else {
                            if (prev_dir_known) {
                                const uint32_t pt = prev_fwd_se ? pcl.u_node : pcl.v_node;
                                const uint32_t ct = chosen_se ? cl.u_node : cl.v_node;
                                if (pt == ct) div_sib = true;
                            }
                            if (prev_tier < 0 && cand_tier >= 0) {
                                // Concrete-wall / solid-rock barrier: protect genuine underground travel from
                                // jumping onto unconnected mountain/city roads directly above the tunnel, while
                                // preserving the escape valve when falsely trapped in an underpass off-route!
                                disc_grade = true;
                                if (cand_tier == 0 && cand_on_route && off_route_prev_bias && vertical_layer_hint >= 0) {
                                    eff_score += 8.0;
                                } else {
                                    eff_score += (vertical_layer_hint < 0) ? 38.0 : 34.0;
                                }
                            } else if (prev_tier >= 0 && cand_tier < 0) {
                                // Solid-rock barrier: never plunge from a surface mountain/city road straight down
                                // into an unconnected underground tunnel (genuine portal entries satisfy `fc == true`).
                                disc_grade = true;
                                eff_score += (vertical_layer_hint < 0) ? 12.0 : 36.0;
                            } else if (prev_tier == 0 && cand_tier > 0) {
                                // Viaduct-deck barrier: never levitate vertically from a surface road onto a non-connected elevated deck!
                                disc_grade = true;
                                eff_score += (vertical_layer_hint > 0) ? 12.0 : 34.0;
                            } else if (prev_tier > 0 && cand_tier == 0) {
                                // Elevated-to-surface barrier: stay on the viaduct unless descending via a connected ramp or clear barometer drop.
                                disc_grade = true;
                                eff_score += (vertical_layer_hint < 0) ? 12.0 : 26.0;
                            } else if (!pcl.isElevated() && !pcl.isRamp() && pcl.frc >= 2 && (cl.isRamp() || cl.frc <= 1)) {
                                // Jersey-barrier separation: never drift sideways from a surface arterial onto an
                                // unconnected at-grade expressway/freeway ramp or mainline (connected ramp entry has `fc == true`).
                                disc_grade = true;
                                eff_score += 28.0;
                            } else if ((pcl.isElevated() || pcl.isRamp()) != (cl.isElevated() || cl.isRamp())) {
                                disc_grade = true;
                                eff_score += 18.0;
                            } else if (prev_on_route && !cand_on_route &&
                                       pcl.name_str_off != 0 && pcl.name_str_off == cl.name_str_off &&
                                       ((pcl.isFastLane() && cl.isSlowLane()) || (pcl.isSlowLane() && cl.isFastLane()))) {
                                // Median-island separation: when actively driving along a planned fast/slow lane
                                // carriageway, prevent ±8-10m GPS drift from jumping sideways across the physical island
                                // onto an unconnected parallel lane (genuine cutout transitions satisfy `fc == true`!).
                                eff_score += 10.0;
                            } else if (div_sib) {
                                eff_score += 7.5;
                            }
                        }
                    }
                }
                // Gate 1 Condition #4: Non-stacking main-road snap preference over RestrictedLane / unnamed frc>=9
                // (capped at +10.0m max, NEVER +18.0m), with full exemption (+0.0m) when the candidate is on the
                // active route, already the previous link, or actively entered via aligned forward connectivity!
                if (minor_lane_base_pen > 0.0) {
                    const bool already_same_link = (previous_link_id.has_value() && *previous_link_id == gl_id);
                    const bool prev_is_minor =
                        (previous_link_id.has_value() && *previous_link_id < links_.size() &&
                         (links_[*previous_link_id].isRestrictedLane() || links_[*previous_link_id].frc >= 9u));
                    const bool actively_entering_minor = (fwd_conn && heading_err <= 45.0);
                    if (!cand_on_route && !already_same_link && !(fwd_conn && prev_is_minor) && !actively_entering_minor) {
                        eff_score += minor_lane_base_pen;
                    }
                }
                if (!disc_grade && !div_sib && cand_on_route && heading_err <= 55.0) {
                    const double route_win = std::clamp(clamped_acc * 1.35, 22.0, 34.0);
                    if (dist <= route_win) {
                        const double base_bonus = (fwd_conn || off_route_prev_bias) ? 7.5 : 4.5;
                        const double decay = (dist <= 16.0) ? 1.0 : std::max(0.0, (route_win - dist) / (route_win - 16.0));
                        eff_score -= base_bonus * decay;
                    }
                }
            }

            RoadSnapResult cand{};
            cand.global_link_id = gl_id;
            cand.link_length_m = cl.length_m;
            cand.projected_pt = best_pt;
            cand.distance_m = dist;
            cand.match_score = raw_score;
            cand.fraction_along_link = (total_len > 1e-3) ? std::clamp(best_arc / total_len, 0.0, 1.0) : 0.0;
            cand.snapped_forward_se = chosen_se;
            cand.road_heading_deg = chosen_hdg;
            cand.road_frc = cl.frc;
            cand.is_elevated = cl.isElevated();
            cand.is_ramp = cl.isRamp();
            cand.is_tunnel = cl.isTunnel() || cl.isUnderpass() || cl.isTrueTunnel();
            cand.is_wrong_way = is_wrong;
            if (!is_wrong) {
                if (active_filter == RoadLayerFilter::SurfaceOnly &&
                    cl.frc >= 2 && !cl.isElevated() && !cl.isTunnel() && dist <= 14.0) {
                    has_near_ordinary_surface = true;
                }
                const bool is_at_grade_expwy =
                    (active_filter == RoadLayerFilter::SurfaceOnly && cl.frc <= 1 && !cl.isElevated());
                if (!is_at_grade_expwy && eff_score < best_fwd_non_exp_score) {
                    best_fwd_non_exp_score = eff_score;
                    best_fwd_non_exp = cand;
                    found_fwd_non_exp = true;
                }
                if (eff_score < best_fwd_score) { best_fwd_score = eff_score; best_fwd = cand; found_fwd = true; }
            }
            if (eff_score < best_any_score) { best_any_score = eff_score; best_any = std::move(cand); found_any = true; }
        }

        // SurfaceOnly at-grade expressway guard: when an explicit SurfaceOnly snap has a same-direction
        // ordinary surface road (frc >= 2) within <= 14m, apply +14.0 score penalty to at-grade
        // expressway/freeway links (frc <= 1, !isElevated) so parallel surface roads are not hijacked
        // by an adjacent at-grade expressway (e.g. 環河南路三段 vs 環河快速道路).
        if (active_filter == RoadLayerFilter::SurfaceOnly && has_near_ordinary_surface && found_fwd) {
            const auto& best_cl = links_[best_fwd.global_link_id];
            if (best_cl.frc <= 1 && !best_cl.isElevated() &&
                found_fwd_non_exp && best_fwd_non_exp_score < best_fwd_score + 14.0) {
                best_fwd = best_fwd_non_exp;
                best_fwd_score = best_fwd_non_exp_score;
            }
        }

        if (found_fwd && (!found_any || best_fwd.distance_m <= 115.0 || best_fwd.distance_m <= best_any.distance_m + 35.0)) {
            best_fwd.has_parallel_elevated_or_surface = (seen_elevated_near && seen_surface_near);
            return best_fwd;
        }
        if (found_any) {
            best_any.has_parallel_elevated_or_surface = (seen_elevated_near && seen_surface_near);
            return best_any;
        }
        return std::nullopt;
    };

    auto res = runPass(layer_filter);
    if ((!res.has_value() || res->distance_m > 45.0) &&
        (layer_filter == RoadLayerFilter::FastLaneOnly || layer_filter == RoadLayerFilter::SlowLaneOnly)) {
        if (auto fb = runPass(RoadLayerFilter::SurfaceOnly)) return fb;
    }
    if ((!res.has_value() || res->distance_m > 45.0) && layer_filter == RoadLayerFilter::SurfaceOnly) {
        if (auto fb = runPass(RoadLayerFilter::Auto)) return fb;
    }
    return res;
}

std::vector<ParallelRoadOption> SnetRoadGraph::collectParallelRoadOptions(
    double x_m, double y_m, VehicleType vt, std::optional<double> heading_deg,
    bool unlock_bigbike_freeway, std::optional<uint32_t> current_link_id,
    double search_radius_m) const {
    std::vector<ParallelRoadOption> out;
    if (!isOpen()) return out;
    std::vector<uint32_t> nearby;
    collectLinksInTwd97Box({x_m - search_radius_m, y_m - search_radius_m, x_m + search_radius_m, y_m + search_radius_m}, nearby);
    std::unordered_map<uint8_t, ParallelRoadOption> buckets;

    for (uint32_t gl_id : nearby) {
        const auto& cl = links_[gl_id];
        if ((!cl.allowSE() && !cl.allowES()) || !isVehicleAllowed(cl, vt, unlock_bigbike_freeway)) continue;
        const auto poly = linkPolyline(gl_id);
        if (poly.size() < 2) continue;
        double min_d2 = 1e18, best_brg_se = 0.0;
        for (size_t k = 0; k + 1 < poly.size(); ++k) {
            const double ax = poly[k].x, ay = poly[k].y, bx = poly[k + 1].x, by = poly[k + 1].y;
            const double vx = bx - ax, vy = by - ay, l2 = vx * vx + vy * vy;
            const double t = (l2 > 1e-6) ? std::clamp(((x_m - ax) * vx + (y_m - ay) * vy) / l2, 0.0, 1.0) : 0.0;
            const double px = ax + t * vx, py = ay + t * vy;
            const double d2 = (x_m - px) * (x_m - px) + (y_m - py) * (y_m - py);
            if (d2 < min_d2) { min_d2 = d2; best_brg_se = (l2 > 1e-6) ? GeoProjection::planarBearingDeg(ax, ay, bx, by) : 0.0; }
        }
        const double dist = std::sqrt(min_d2);
        if (dist > search_radius_m) continue;
        if (heading_deg.has_value()) {
            const double e_se = cl.allowSE() ? angleDiffDeg(*heading_deg, best_brg_se) : 999.0;
            const double e_es = cl.allowES() ? angleDiffDeg(*heading_deg, std::fmod(best_brg_se + 180.0, 360.0)) : 999.0;
            if (std::min(e_se, e_es) > 55.0) continue;
        }
        RoadLayerFilter target = RoadLayerFilter::SurfaceOnly;
        std::string lbl = "平面道路";
        if (cl.isElevated()) { target = RoadLayerFilter::ElevatedOnly; lbl = "高架道路"; }
        else if (cl.isTunnel()) { continue; }
        else if (cl.isFastLane()) { target = RoadLayerFilter::FastLaneOnly; lbl = "快車道"; }
        else if (cl.isSlowLane()) { target = RoadLayerFilter::SlowLaneOnly; lbl = "慢車道"; }
        else if (cl.isRamp()) continue;

        const uint8_t key = static_cast<uint8_t>(target);
        const bool is_cur = (current_link_id.has_value() && *current_link_id == gl_id);
        auto bit = buckets.find(key);
        if (bit == buckets.end() || is_cur || (!bit->second.is_current && dist < bit->second.distance_m)) {
            buckets[key] = {target, gl_id, std::move(lbl), roadName(cl.name_str_off), dist, is_cur};
        }
    }
    for (auto f : {RoadLayerFilter::ElevatedOnly, RoadLayerFilter::FastLaneOnly, RoadLayerFilter::SlowLaneOnly, RoadLayerFilter::SurfaceOnly}) {
        if (auto bit = buckets.find(static_cast<uint8_t>(f)); bit != buckets.end()) out.push_back(std::move(bit->second));
    }
    return out;
}

std::vector<RoadSnapResult> SnetRoadGraph::collectCandidateSnaps(
    double x_m, double y_m, VehicleType vt, RoadLayerFilter layer_filter,
    double max_search_radius_m, bool unlock_bigbike_freeway, size_t max_candidates) const {
    std::vector<RoadSnapResult> cands;
    if (!isOpen() || max_candidates == 0) return cands;
    std::vector<uint32_t> nearby;
    collectLinksInTwd97Box({x_m - max_search_radius_m, y_m - max_search_radius_m,
                            x_m + max_search_radius_m, y_m + max_search_radius_m}, nearby);
    for (uint32_t gl_id : nearby) {
        const auto& cl = links_[gl_id];
        if ((!cl.allowSE() && !cl.allowES()) || !isVehicleAllowed(cl, vt, unlock_bigbike_freeway)) continue;
        if (layer_filter == RoadLayerFilter::ElevatedOnly && !cl.isElevated()) continue;
        if (layer_filter == RoadLayerFilter::SurfaceOnly && cl.isElevated()) continue;
        const auto poly = linkPolyline(gl_id);
        if (poly.size() < 2) continue;
        double total_len = 0.0;
        double min_d2 = 1e18;
        double best_arc = 0.0;
        double best_brg_se = 0.0;
        Twd97Coord best_pt{};
        for (size_t k = 0; k + 1 < poly.size(); ++k) {
            const double ax = poly[k].x, ay = poly[k].y;
            const double bx = poly[k + 1].x, by = poly[k + 1].y;
            const double vx = bx - ax, vy = by - ay;
            const double l2 = vx * vx + vy * vy;
            const double slen = std::sqrt(l2);
            const double t = (l2 > 1e-6) ? std::clamp(((x_m - ax) * vx + (y_m - ay) * vy) / l2, 0.0, 1.0) : 0.0;
            const double px = ax + t * vx;
            const double py = ay + t * vy;
            const double d2 = (x_m - px) * (x_m - px) + (y_m - py) * (y_m - py);
            if (d2 < min_d2) {
                min_d2 = d2;
                best_pt = {px, py};
                best_arc = total_len + t * slen;
                best_brg_se = (slen > 1e-3) ? GeoProjection::planarBearingDeg(ax, ay, bx, by) : 0.0;
            }
            total_len += slen;
        }
        const double dist = std::sqrt(min_d2);
        if (dist > max_search_radius_m) continue;
        const bool fwd_se = cl.allowSE();
        RoadSnapResult sr{};
        sr.global_link_id = gl_id;
        sr.link_length_m = cl.length_m;
        sr.projected_pt = best_pt;
        sr.snapped_wgs84 = GeoProjection::twd97ToWgs84(best_pt.x, best_pt.y);
        sr.distance_m = dist;
        sr.match_score = dist;
        sr.fraction_along_link = (total_len > 1e-3) ? std::clamp(best_arc / total_len, 0.0, 1.0) : 0.0;
        sr.snapped_forward_se = fwd_se;
        sr.road_heading_deg = fwd_se ? best_brg_se : std::fmod(best_brg_se + 180.0, 360.0);
        sr.road_name = roadName(cl.name_str_off);
        sr.road_frc = cl.frc;
        sr.is_elevated = cl.isElevated();
        sr.is_ramp = cl.isRamp();
        sr.is_tunnel = cl.isTunnel() || cl.isUnderpass() || cl.isTrueTunnel();
        cands.push_back(std::move(sr));
    }
    std::sort(cands.begin(), cands.end(), [](const auto& a, const auto& b) { return a.distance_m < b.distance_m; });
    if (cands.size() > max_candidates) cands.resize(max_candidates);
    return cands;
}

} // namespace shiori
