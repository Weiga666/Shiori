#include "ShioriMapCore/ShioriMapCore.h"
#include <algorithm>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <mutex>
#include <shared_mutex>
#include <unordered_map>
#include <unordered_set>

namespace shiori {

namespace {

std::string formatCleanDoorplate(const std::string& road_name, const std::string& raw_dp) {
    if (raw_dp.empty()) return {};
    std::string s = raw_dp;
    auto trim = [](std::string& str) {
        size_t b = 0;
        while (b < str.size() && (str[b] == ' ' || str[b] == '\t' || str[b] == '\r' || str[b] == '\n')) ++b;
        size_t e = str.size();
        while (e > b && (str[e - 1] == ' ' || str[e - 1] == '\t' || str[e - 1] == '\r' || str[e - 1] == '\n')) --e;
        str = str.substr(b, e - b);
    };
    trim(s);
    const std::string near_prefix = "\xE9\x84\xB0\xE8\xBF\x91"; // 鄰近
    if (s.rfind(near_prefix, 0) == 0) {
        s.erase(0, near_prefix.size());
        trim(s);
    }
    if (!road_name.empty()) {
        std::string rclean = road_name;
        for (const char* suf : {"(\xE5\xBF\xAB\xE8\xBB\x8A\xE9\x81\x93)", "(\xE6\x85\xA2\xE8\xBB\x8A\xE9\x81\x93)",
                                "\xE5\xBF\xAB\xE8\xBB\x8A\xE9\x81\x93", "\xE6\x85\xA2\xE8\xBB\x8A\xE9\x81\x93"}) {
            const size_t pos = rclean.find(suf);
            if (pos != std::string::npos) rclean.erase(pos, std::strlen(suf));
        }
        trim(rclean);
        if (!rclean.empty() && s.rfind(rclean, 0) == 0 && s.size() > rclean.size()) {
            s.erase(0, rclean.size());
        } else {
            const char* sec_suf = "\xE6\xAE\xB5"; // 段
            if (rclean.size() > 6 && s.rfind(rclean.substr(0, rclean.size() - 6), 0) == 0) {
                const size_t sec_pos = s.find(sec_suf);
                if (sec_pos != std::string::npos && sec_pos < 24) s.erase(0, sec_pos + std::strlen(sec_suf));
            }
            for (const char* unit : {"\xE5\xB7\xB7", "\xE5\xBC\x84"}) { // 巷, 弄
                const size_t ulen = std::strlen(unit);
                const size_t p = s.find(unit);
                if (p != std::string::npos && p > 0) {
                    const std::string sub = s.substr(0, p + ulen);
                    if (rclean.find(sub) != std::string::npos && s.size() > sub.size()) s.erase(0, sub.size());
                }
            }
        }
    }
    trim(s);
    return s;
}

std::filesystem::path toFsPath(const std::string& utf8) {
    const std::u8string u8(reinterpret_cast<const char8_t*>(utf8.data()), utf8.size());
    return std::filesystem::path(u8);
}

// Immutable RCU map snapshot: once published, readers access it lock-free without ever blocking on hot-swap!
struct MapSnapshot {
    PMTilesReader basemap;
    std::vector<std::unique_ptr<PMTilesReader>> basemap_deltas; // Ordered newest-first for tile-level delta overrides!
    SnetRoadGraph graph;
    SqliteSearchEngine search;
    SqliteAlertEngine alerts;
    SpackAssetReader junctions;
    bool valid = false;
};

struct ActiveRouteRecord {
    std::vector<uint32_t> links;
    std::unordered_set<uint32_t> link_set;
};

} // namespace

struct ShioriMapContext::Impl {
    mutable std::shared_mutex snap_mtx;
    std::shared_ptr<const MapSnapshot> active_snapshot;

    mutable std::mutex route_mtx;
    std::atomic<uint64_t> next_token{1};
    std::unordered_map<uint64_t, std::shared_ptr<const ActiveRouteRecord>> active_routes;

    std::shared_ptr<const MapSnapshot> loadSnapshot() const noexcept {
        std::shared_lock<std::shared_mutex> lk(snap_mtx);
        return active_snapshot;
    }

    std::shared_ptr<const ActiveRouteRecord> findRoute(uint64_t token) const {
        if (token == 0) return nullptr;
        std::lock_guard<std::mutex> lk(route_mtx);
        auto it = active_routes.find(token);
        return (it != active_routes.end()) ? it->second : nullptr;
    }
};

ShioriMapContext::ShioriMapContext() : impl_(std::make_shared<Impl>()) {}
ShioriMapContext::~ShioriMapContext() = default;

bool ShioriMapContext::openBundle(const MapBundlePaths& paths) {
    auto next = std::make_shared<MapSnapshot>();
    if (paths.routing_snet.empty() || !next->graph.open(toFsPath(paths.routing_snet))) {
        return false;
    }
    if (!paths.basemap_pmtiles.empty()) {
        next->basemap.open(toFsPath(paths.basemap_pmtiles));
    }
    // Mount stacked tile-level delta PMTiles overlays (stored oldest->newest in paths; stored newest->oldest in snapshot)
    for (auto it = paths.basemap_delta_pmtiles.rbegin(); it != paths.basemap_delta_pmtiles.rend(); ++it) {
        if (it->empty()) continue;
        auto reader = std::make_unique<PMTilesReader>();
        if (reader->open(toFsPath(*it))) {
            next->basemap_deltas.push_back(std::move(reader));
        }
    }
    if (!paths.search_sqlite.empty()) {
        next->search.open(toFsPath(paths.search_sqlite));
    }
    if (!paths.alerts_sqlite.empty()) {
        next->alerts.open(toFsPath(paths.alerts_sqlite), &next->graph);
    }
    if (!paths.junctions_spack.empty()) {
        next->junctions.open(toFsPath(paths.junctions_spack));
    }
    next->valid = true;

    // Atomic RCU swap: in-flight queries finish cleanly on the previous shared_ptr, new queries immediately see next!
    {
        std::unique_lock<std::shared_mutex> lk(impl_->snap_mtx);
        impl_->active_snapshot = std::move(next);
    }
    return true;
}

bool ShioriMapContext::openReleaseDirectory(const std::string& release_dir_utf8) {
    const auto dir = toFsPath(release_dir_utf8);
    MapBundlePaths paths{};
    paths.basemap_pmtiles = (dir / "basemap.pmtiles").string();
    paths.routing_snet = (dir / "routing.snet").string();
    paths.search_sqlite = (dir / "search.sqlite").string();
    paths.alerts_sqlite = (dir / "alerts.sqlite").string();
    const auto spack = dir / "junctions.spack";
    if (std::filesystem::exists(spack)) {
        paths.junctions_spack = spack.string();
    }
    return openBundle(paths);
}

void ShioriMapContext::close() {
    if (!impl_) return;
    {
        std::unique_lock<std::shared_mutex> lk(impl_->snap_mtx);
        impl_->active_snapshot.reset();
    }
    {
        std::lock_guard<std::mutex> lk(impl_->route_mtx);
        impl_->active_routes.clear();
    }
}

bool ShioriMapContext::isOpen() const noexcept {
    if (!impl_) return false;
    auto snap = impl_->loadSnapshot();
    return snap && snap->valid;
}

size_t ShioriMapContext::roadLinkCount() const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->graph.linkCount() : 0;
}

size_t ShioriMapContext::roadNodeCount() const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->graph.nodeCount() : 0;
}

uint32_t ShioriMapContext::doorplateCount() const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->search.doorplateCount() : 0;
}

uint32_t ShioriMapContext::poiCount() const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->search.poiCount() : 0;
}

size_t ShioriMapContext::speedCameraCount() const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->alerts.cameraCount() : 0;
}

size_t ShioriMapContext::junctionAssetCount() const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->junctions.count() : 0;
}

size_t ShioriMapContext::trafficCorridorCount() const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->graph.trafficCorridorCount() : 0;
}

std::string ShioriMapContext::networkEpoch() const {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->graph.networkEpoch() : std::string{};
}

uint64_t ShioriMapContext::registerActiveRouteLinks(const LinkIdVector& route_links) {
    if (!impl_ || route_links.empty()) return 0;
    auto rec = std::make_shared<ActiveRouteRecord>();
    rec->links = route_links;
    rec->link_set.reserve(route_links.size());
    for (uint32_t lid : route_links) rec->link_set.insert(lid);
    const uint64_t tok = impl_->next_token.fetch_add(1, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lk(impl_->route_mtx);
    if (impl_->active_routes.size() > 8) impl_->active_routes.clear();
    impl_->active_routes.emplace(tok, std::move(rec));
    return tok;
}

void ShioriMapContext::clearActiveRouteHandle(uint64_t route_token) {
    if (!impl_ || route_token == 0) return;
    std::lock_guard<std::mutex> lk(impl_->route_mtx);
    impl_->active_routes.erase(route_token);
}

RouteResult ShioriMapContext::calculateRoute(Wgs84Coord origin, Wgs84Coord destination, const RouteOptions& options) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid) return {};
    ShioriRouter router(snap->graph);
    return router.computeRoute(origin, destination, options);
}

RoadSnapResult ShioriMapContext::snapLocation(
    Wgs84Coord pos, VehicleType vehicle, RoadLayerFilter layer_filter,
    bool has_heading, double heading_deg, bool unlock_bigbike_freeway) const {
    return snapLocationWithToken(pos, vehicle, layer_filter, has_heading, heading_deg,
                                 unlock_bigbike_freeway, false, 0u, 0u);
}

RoadSnapResult ShioriMapContext::snapLocationWithToken(
    Wgs84Coord pos, VehicleType vehicle, RoadLayerFilter layer_filter,
    bool has_heading, double heading_deg, bool unlock_bigbike_freeway,
    bool has_prev_link, uint32_t prev_link_id, uint64_t active_route_token,
    int8_t vertical_layer_hint, double gps_accuracy_m) const {
    RoadSnapResult empty{};
    empty.distance_m = -1.0;
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid) return empty;

    const Twd97Coord pt = GeoProjection::wgs84ToTwd97(pos.lon, pos.lat);
    const auto hdg_opt = has_heading ? std::optional<double>(heading_deg) : std::nullopt;
    const auto prev_opt = has_prev_link ? std::optional<uint32_t>(prev_link_id) : std::nullopt;
    const auto route_rec = impl_->findRoute(active_route_token);
    const std::unordered_set<uint32_t>* route_set = route_rec ? &route_rec->link_set : nullptr;

    auto hit = snap->graph.snapToRoad(pt.x, pt.y, vehicle, layer_filter, 250.0, hdg_opt,
                                      unlock_bigbike_freeway, prev_opt, route_set,
                                      vertical_layer_hint, gps_accuracy_m);
    if (!hit.has_value()) return empty;

    RoadSnapResult res = *hit;
    res.snapped_wgs84 = GeoProjection::twd97ToWgs84(res.projected_pt.x, res.projected_pt.y);
    if (res.global_link_id < snap->graph.linkCount()) {
        const auto& lnk = snap->graph.link(res.global_link_id);
        res.road_name = snap->graph.roadName(lnk.name_str_off);
        const uint8_t dir_spd = res.snapped_forward_se ? lnk.speed_se : lnk.speed_es;
        const uint8_t max_spd = std::max(lnk.speed_se, lnk.speed_es);
        res.speed_limit_kmh = dir_spd > 0 ? dir_spd : max_spd;
        res.is_elevated = lnk.isElevated();
        res.is_ramp = lnk.isRamp();
        res.is_tunnel = lnk.isTunnel() || lnk.isUnderpass() || lnk.isTrueTunnel();

        if (lnk.isFastLane()) res.lane_label = "快車道";
        else if (lnk.isSlowLane()) res.lane_label = "慢車道";
        else if (lnk.isTrueTunnel()) res.lane_label = "隧道";
        else if (lnk.isUnderpass()) res.lane_label = "地下道";
        else if (lnk.frc == 1) res.lane_label = "快速道路";
        else if (lnk.frc >= 2 && lnk.isElevated()) res.lane_label = "高架道路";
        else if (lnk.isUnderViaduct()) res.lane_label = "橋下平面";

        const double dist_u = res.fraction_along_link * static_cast<double>(lnk.length_m);
        std::string raw_dp = snap->search.findNearestDoorplateForLink(res.global_link_id, dist_u);
        if (raw_dp.empty() && lnk.name_str_off != 0 && !lnk.isElevated()) {
            const auto parallels = snap->graph.findParallelSameNameLinks(
                res.global_link_id, res.projected_pt.x, res.projected_pt.y, 55.0);
            for (uint32_t pgl : parallels) {
                const auto& plnk = snap->graph.link(pgl);
                const auto& nu = snap->graph.node(plnk.u_node);
                const auto& nv = snap->graph.node(plnk.v_node);
                const double vx = nv.x - nu.x, vy = nv.y - nu.y, l2 = vx * vx + vy * vy;
                const double frac = (l2 > 1e-3) ? std::clamp(((res.projected_pt.x - nu.x) * vx + (res.projected_pt.y - nu.y) * vy) / l2, 0.0, 1.0) : 0.5;
                std::string cand_dp = snap->search.findNearestDoorplateForLink(pgl, frac * static_cast<double>(plnk.length_m));
                if (!cand_dp.empty()) { raw_dp = std::move(cand_dp); break; }
            }
        }
        res.nearby_doorplate = formatCleanDoorplate(res.road_name, raw_dp);

        snap->graph.deriveRouteNumberAndDirection(res.global_link_id, res.road_heading_deg,
                                                  res.route_number, res.route_direction);
        if (!res.route_number.empty()) {
            res.route_mileage_km = snap->graph.lookupMileageKm(res.global_link_id, res.fraction_along_link);
        }

        res.admin_district = snap->search.lookupAdminDistrict(res.projected_pt.x, res.projected_pt.y);
        res.height_limit_m = snap->graph.linkHeightLimitMeters(res.global_link_id);

        const std::time_t now_t = std::time(nullptr);
        std::tm ltm{};
#ifdef _WIN32
        localtime_s(&ltm, &now_t);
#else
        localtime_r(&now_t, &ltm);
#endif
        const uint16_t cur_mmdd = static_cast<uint16_t>((ltm.tm_mon + 1) * 100 + ltm.tm_mday);
        const uint16_t cur_hhmm = static_cast<uint16_t>(ltm.tm_hour * 100 + ltm.tm_min);
        const uint8_t cur_wday = static_cast<uint8_t>(1u << (ltm.tm_wday % 7));
        if (const auto hsr = snap->graph.queryOpenShoulder(res.global_link_id, res.snapped_forward_se, cur_mmdd, cur_hhmm, cur_wday)) {
            res.open_shoulder_active = hsr->is_open_now;
            res.open_shoulder_speed_kmh = hsr->speed_limit_kmh;
            res.open_shoulder_hours = hsr->hours_label;
        }
        if (const auto rk = snap->graph.findRoadkillAhead(res.global_link_id, res.snapped_forward_se, res.fraction_along_link, 350.0)) {
            res.roadkill_hazard_ahead = true;
            res.roadkill_distance_m = rk->distance_m;
        }
        if (lnk.frc <= 1) {
            if (const auto hf = snap->graph.findUpcomingHighwayFacility(res.global_link_id, res.snapped_forward_se, res.fraction_along_link, 3500.0)) {
                res.next_highway_facility_name = hf->name;
                res.next_highway_facility_dist_m = hf->distance_m;
            }
        }
        res.upcoming_lane_arrows = snap->graph.queryUpcomingLaneArrows(
            res.global_link_id, res.snapped_forward_se, res.fraction_along_link, 350.0);
    }
    return res;
}

bool ShioriMapContext::areLinksConnected(uint32_t link_a, uint32_t link_b) const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap && snap->graph.areLinksTopologicallyConnected(link_a, link_b);
}

bool ShioriMapContext::areLinksForwardConnected(uint32_t prev_link_id, bool prev_forward_se,
                                                uint32_t next_link_id, bool next_forward_se) const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap && snap->graph.areLinksForwardConnected(prev_link_id, prev_forward_se, next_link_id, next_forward_se);
}

std::vector<ParallelRoadOption> ShioriMapContext::collectParallelRoadOptions(
    Wgs84Coord pos, VehicleType vehicle, bool has_heading, double heading_deg,
    bool unlock_bigbike_freeway, bool has_current_link, uint32_t current_link_id) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid) return {};
    const Twd97Coord pt = GeoProjection::wgs84ToTwd97(pos.lon, pos.lat);
    return snap->graph.collectParallelRoadOptions(
        pt.x, pt.y, vehicle,
        has_heading ? std::optional<double>(heading_deg) : std::nullopt,
        unlock_bigbike_freeway,
        has_current_link ? std::optional<uint32_t>(current_link_id) : std::nullopt,
        40.0);
}

ByteVector ShioriMapContext::getBaseVectorTileMvt(int z, int tile_x, int tile_y) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid) return {};
    for (const auto& delta : snap->basemap_deltas) {
        if (delta && delta->isOpen()) {
            auto patched = delta->getTile(z, tile_x, tile_y);
            if (!patched.empty()) return patched;
        }
    }
    return snap->basemap.getTile(z, tile_x, tile_y);
}

ByteVector ShioriMapContext::getLiveVectorTileMvt(int z, int tile_x, int tile_y, bool include_traffic) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid) return {};
    return LiveTileEncoder::encodeLiveTile(z, tile_x, tile_y, &snap->graph, &snap->alerts, include_traffic);
}

std::vector<AddressResult> ShioriMapContext::searchAddress(const std::string& query, size_t max_results) const {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->search.searchAddress(query, max_results) : std::vector<AddressResult>{};
}

std::vector<PoiResult> ShioriMapContext::searchPoi(const std::string& keyword, Wgs84Coord center,
                                                   double radius_m, size_t max_results) const {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->search.searchPoi(keyword, center, radius_m, max_results) : std::vector<PoiResult>{};
}

std::vector<IntersectionResult> ShioriMapContext::searchIntersection(
    const std::string& road_a, const std::string& road_b, const std::string& area_hint) const {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->search.searchIntersection(road_a, road_b, area_hint) : std::vector<IntersectionResult>{};
}

std::vector<ApproachingCameraAlert> ShioriMapContext::getApproachingCameras(
    Wgs84Coord pos, double heading_deg, double speed_kmh, double lookahead_m) const {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->alerts.findApproaching(pos, heading_deg, speed_kmh, lookahead_m) : std::vector<ApproachingCameraAlert>{};
}

std::vector<ApproachingCameraAlert> ShioriMapContext::getApproachingCamerasOnRoad(
    uint32_t snapped_link_id, bool snapped_forward_se, double fraction_along_link,
    double speed_kmh, double lookahead_m) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid) return {};
    return snap->alerts.findCamerasAlongRoadCorridor(
        snap->graph, snapped_link_id, snapped_forward_se, fraction_along_link, speed_kmh, lookahead_m);
}

std::vector<ApproachingCameraAlert> ShioriMapContext::getApproachingCamerasAlongRoute(
    uint32_t snapped_link_id, bool snapped_forward_se, double fraction_along_link,
    uint64_t active_route_token, size_t start_route_idx, double speed_kmh, double lookahead_m) const {
    auto snap = impl_->loadSnapshot();
    const auto route_rec = impl_->findRoute(active_route_token);
    if (!snap || !snap->valid || !route_rec) return {};
    return snap->alerts.findCamerasAlongRoute(
        snap->graph, snapped_link_id, snapped_forward_se, fraction_along_link,
        route_rec->links, start_route_idx, speed_kmh, lookahead_m);
}

SpeedCameraRecord ShioriMapContext::getCameraById(int32_t camera_id) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || camera_id <= 0) return {};
    if (auto c = snap->alerts.findCameraById(camera_id)) return *c;
    return {};
}

SpeedCameraRecord ShioriMapContext::getDisplayCameraById(int32_t camera_id) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || camera_id <= 0) return {};
    if (auto c = snap->alerts.findDisplayCameraById(camera_id)) return *c;
    return {};
}

std::vector<SpeedCameraRecord> ShioriMapContext::getDisplayCamerasInBounds(
    double min_lat, double min_lon, double max_lat, double max_lon, size_t max_results) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid || max_results == 0) return {};
    if (min_lat > max_lat) std::swap(min_lat, max_lat);
    if (min_lon > max_lon) std::swap(min_lon, max_lon);

    const Twd97Coord c0 = GeoProjection::wgs84ToTwd97(min_lon, min_lat);
    const Twd97Coord c1 = GeoProjection::wgs84ToTwd97(max_lon, min_lat);
    const Twd97Coord c2 = GeoProjection::wgs84ToTwd97(min_lon, max_lat);
    const Twd97Coord c3 = GeoProjection::wgs84ToTwd97(max_lon, max_lat);
    Twd97Box box{};
    box.min_x = std::min({c0.x, c1.x, c2.x, c3.x});
    box.max_x = std::max({c0.x, c1.x, c2.x, c3.x});
    box.min_y = std::min({c0.y, c1.y, c2.y, c3.y});
    box.max_y = std::max({c0.y, c1.y, c2.y, c3.y});

    auto raw = snap->alerts.collectDisplayCamerasInTwd97Box(box);
    std::vector<SpeedCameraRecord> out;
    out.reserve(std::min(raw.size(), max_results));
    for (auto& cam : raw) {
        const Wgs84Coord anchor = (cam.display_wgs84.lat != 0.0 || cam.display_wgs84.lon != 0.0)
            ? cam.display_wgs84
            : cam.wgs84;
        if (anchor.lat >= min_lat && anchor.lat <= max_lat &&
            anchor.lon >= min_lon && anchor.lon <= max_lon) {
            out.push_back(std::move(cam));
            if (out.size() >= max_results) break;
        }
    }
    return out;
}

std::vector<SectionCorridorWgs84> ShioriMapContext::getSectionCorridorsInBounds(
    double min_lat, double min_lon, double max_lat, double max_lon) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid) return {};
    if (min_lat > max_lat) std::swap(min_lat, max_lat);
    if (min_lon > max_lon) std::swap(min_lon, max_lon);

    const Twd97Coord c0 = GeoProjection::wgs84ToTwd97(min_lon, min_lat);
    const Twd97Coord c1 = GeoProjection::wgs84ToTwd97(max_lon, min_lat);
    const Twd97Coord c2 = GeoProjection::wgs84ToTwd97(min_lon, max_lat);
    const Twd97Coord c3 = GeoProjection::wgs84ToTwd97(max_lon, max_lat);
    const double min_x = std::min({c0.x, c1.x, c2.x, c3.x});
    const double max_x = std::max({c0.x, c1.x, c2.x, c3.x});
    const double min_y = std::min({c0.y, c1.y, c2.y, c3.y});
    const double max_y = std::max({c0.y, c1.y, c2.y, c3.y});

    std::vector<SectionCorridorWgs84> out;
    for (const auto& cor : snap->alerts.sectionCorridors()) {
        if (cor.polyline.size() < 2) continue;
        if (static_cast<double>(cor.max_x) < min_x || static_cast<double>(cor.min_x) > max_x ||
            static_cast<double>(cor.max_y) < min_y || static_cast<double>(cor.min_y) > max_y) {
            continue;
        }
        SectionCorridorWgs84 w{};
        w.start_camera_id = cor.start_camera_id;
        w.speed_limit_kmh = cor.speed_limit_kmh;
        w.length_m = cor.length_m;
        w.polyline.reserve(cor.polyline.size());
        for (const auto& pt : cor.polyline) {
            w.polyline.push_back(GeoProjection::twd97ToWgs84(pt.x, pt.y));
        }
        out.push_back(std::move(w));
    }
    return out;
}

std::vector<TrafficLightNodeWgs84> ShioriMapContext::getTrafficLightsInBounds(
    double min_lat, double min_lon, double max_lat, double max_lon, size_t max_results) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid || max_results == 0) return {};
    if (min_lat > max_lat) std::swap(min_lat, max_lat);
    if (min_lon > max_lon) std::swap(min_lon, max_lon);

    const Twd97Coord c0 = GeoProjection::wgs84ToTwd97(min_lon, min_lat);
    const Twd97Coord c1 = GeoProjection::wgs84ToTwd97(max_lon, min_lat);
    const Twd97Coord c2 = GeoProjection::wgs84ToTwd97(min_lon, max_lat);
    const Twd97Coord c3 = GeoProjection::wgs84ToTwd97(max_lon, max_lat);
    Twd97Box box{};
    box.min_x = std::min({c0.x, c1.x, c2.x, c3.x});
    box.max_x = std::max({c0.x, c1.x, c2.x, c3.x});
    box.min_y = std::min({c0.y, c1.y, c2.y, c3.y});
    box.max_y = std::max({c0.y, c1.y, c2.y, c3.y});

    std::vector<uint32_t> link_ids;
    snap->graph.collectLinksInTwd97Box(box, link_ids);
    if (link_ids.empty()) return {};

    std::unordered_set<uint32_t> raw_nodes;
    raw_nodes.reserve(256);
    const size_t n_nodes = snap->graph.nodeCount();
    const size_t n_links = snap->graph.linkCount();
    for (uint32_t lid : link_ids) {
        if (lid >= n_links) continue;
        const auto& lnk = snap->graph.link(lid);
        if (lnk.hasTrafficLightSE() && lnk.v_node < n_nodes) {
            const auto& nd = snap->graph.node(lnk.v_node);
            if (nd.x >= box.min_x && nd.x <= box.max_x && nd.y >= box.min_y && nd.y <= box.max_y) {
                raw_nodes.insert(lnk.v_node);
            }
        }
        if (lnk.hasTrafficLightES() && lnk.u_node < n_nodes) {
            const auto& nd = snap->graph.node(lnk.u_node);
            if (nd.x >= box.min_x && nd.x <= box.max_x && nd.y >= box.min_y && nd.y <= box.max_y) {
                raw_nodes.insert(lnk.u_node);
            }
        }
    }
    if (raw_nodes.empty()) return {};

    // Sort node IDs for deterministic clustering across frames/pans
    std::vector<uint32_t> sorted_nodes(raw_nodes.begin(), raw_nodes.end());
    std::sort(sorted_nodes.begin(), sorted_nodes.end());

    struct Cluster {
        uint32_t rep_id = 0;
        double sum_x = 0.0;
        double sum_y = 0.0;
        int count = 0;
    };
    constexpr double kMergeDistSq = 26.0 * 26.0;
    std::vector<Cluster> clusters;
    clusters.reserve(std::min(sorted_nodes.size(), max_results * 2));

    for (uint32_t nid : sorted_nodes) {
        const auto& nd = snap->graph.node(nid);
        const double nx = static_cast<double>(nd.x);
        const double ny = static_cast<double>(nd.y);
        bool merged = false;
        for (auto& cl : clusters) {
            const double cx = cl.sum_x / cl.count;
            const double cy = cl.sum_y / cl.count;
            const double dx = nx - cx;
            const double dy = ny - cy;
            if (dx * dx + dy * dy <= kMergeDistSq) {
                cl.sum_x += nx;
                cl.sum_y += ny;
                cl.count += 1;
                merged = true;
                break;
            }
        }
        if (!merged) {
            clusters.push_back(Cluster{nid, nx, ny, 1});
        }
    }

    std::vector<TrafficLightNodeWgs84> out;
    out.reserve(std::min(clusters.size(), max_results));
    for (const auto& cl : clusters) {
        const Wgs84Coord w = GeoProjection::twd97ToWgs84(cl.sum_x / cl.count, cl.sum_y / cl.count);
        if (w.lat >= min_lat && w.lat <= max_lat && w.lon >= min_lon && w.lon <= max_lon) {
            out.push_back(TrafficLightNodeWgs84{cl.rep_id, w});
            if (out.size() >= max_results) break;
        }
    }
    return out;
}

std::vector<VirtualGatePassEvent> ShioriMapContext::evaluateVirtualGate(
    Wgs84Coord prev_pos, double prev_time_sec, double prev_speed_kmh,
    Wgs84Coord curr_pos, double curr_time_sec, double curr_speed_kmh) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid) return {};
    return snap->alerts.detectVirtualGateCrossings(
        prev_pos, prev_time_sec, prev_speed_kmh, curr_pos, curr_time_sec, curr_speed_kmh);
}

ByteVector ShioriMapContext::copyJunctionAsset(const std::string& asset_key) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->junctions.isOpen()) return {};
    const auto sp = snap->junctions.getAsset(asset_key);
    return sp.empty() ? ByteVector{} : ByteVector(sp.begin(), sp.end());
}

bool ShioriMapContext::hasJunctionAsset(const std::string& asset_key) const noexcept {
    auto snap = impl_->loadSnapshot();
    return snap && snap->junctions.hasAsset(asset_key);
}

JunctionLocalGeometry ShioriMapContext::getJunctionLocalGeometry(
    Wgs84Coord center, double approach_heading_deg, double radius_m,
    uint64_t active_route_token, size_t center_route_idx) const {
    auto snap = impl_->loadSnapshot();
    if (!snap || !snap->valid) return {};
    const auto route_rec = impl_->findRoute(active_route_token);
    static const std::vector<uint32_t> kEmpty;
    return snap->graph.extractJunctionLocalGeometry(
        center, approach_heading_deg, radius_m,
        route_rec ? route_rec->links : kEmpty, center_route_idx);
}

std::vector<CctvStation> ShioriMapContext::findNearbyCctv(Wgs84Coord center, double radius_m) const {
    auto snap = impl_->loadSnapshot();
    return snap ? snap->alerts.findNearbyCctv(center, radius_m) : std::vector<CctvStation>{};
}

} // namespace shiori
