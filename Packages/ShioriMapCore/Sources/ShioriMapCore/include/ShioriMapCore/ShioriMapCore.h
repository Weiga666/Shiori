#pragma once
// Unified umbrella header for ShioriMapCore v2 (C++20 / Swift 6 C++ Interoperability)
#include "ShioriMapCore/GeoProjection.hpp"
#include "ShioriMapCore/LiveTileEncoder.hpp"
#include "ShioriMapCore/MappedFile.hpp"
#include "ShioriMapCore/PMTilesReader.hpp"
#include "ShioriMapCore/ShioriRouter.hpp"
#include "ShioriMapCore/SnetFormat.hpp"
#include "ShioriMapCore/SnetRoadGraph.hpp"
#include "ShioriMapCore/SpackAssetReader.hpp"
#include "ShioriMapCore/SqliteAlertEngine.hpp"
#include "ShioriMapCore/SqliteSearchEngine.hpp"

#include <atomic>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace shiori {

using ByteVector = std::vector<uint8_t>;
using LinkIdVector = std::vector<uint32_t>;

inline void copyBytesOut(const ByteVector& src, uint8_t* dst, size_t count) noexcept {
    if (dst != nullptr && count > 0 && count <= src.size()) {
        std::memcpy(dst, src.data(), count);
    }
}

// Explicit paths for an immutable RCU map snapshot (supports multi-version, tile-level delta overlays & module overrides!)
struct MapBundlePaths {
    std::string basemap_pmtiles;
    std::vector<std::string> basemap_delta_pmtiles; // Newest-first or oldest-first; checked newest-first in ShioriMapContext!
    std::string routing_snet;
    std::string search_sqlite;
    std::string alerts_sqlite;
    std::string junctions_spack; // Optional; empty if not installed yet

    void addBasemapDelta(const std::string& path) {
        if (!path.empty()) basemap_delta_pmtiles.push_back(path);
    }
};

struct SectionCorridorWgs84 {
    int32_t start_camera_id = 0;
    uint8_t speed_limit_kmh = 0;
    uint16_t length_m = 0;
    std::vector<Wgs84Coord> polyline;
};

struct TrafficLightNodeWgs84 {
    uint32_t id = 0;
    Wgs84Coord wgs84{};
};

// Swift 6 C++ Interop facade backed by lock-free RCU immutable snapshot swapping (`std::shared_ptr<const Snapshot>`)
// and zero-copy 4Hz active-route tracking handles (`uint64_t route_token`).
class ShioriMapContext {
public:
    ShioriMapContext();
    ~ShioriMapContext();

    ShioriMapContext(const ShioriMapContext&) noexcept = default;
    ShioriMapContext& operator=(const ShioriMapContext&) noexcept = default;
    ShioriMapContext(ShioriMapContext&&) noexcept = default;
    ShioriMapContext& operator=(ShioriMapContext&&) noexcept = default;

    // Atomically mount a complete release or mixed module override bundle (zero-downtime RCU swap)
    bool openBundle(const MapBundlePaths& paths);
    // Convenience: open standard 5-file release folder directly
    bool openReleaseDirectory(const std::string& release_dir_utf8);
    void close();
    bool isOpen() const noexcept;

    // Diagnostics
    size_t roadLinkCount() const noexcept;
    size_t roadNodeCount() const noexcept;
    uint32_t doorplateCount() const noexcept;
    uint32_t poiCount() const noexcept;
    size_t speedCameraCount() const noexcept;
    size_t junctionAssetCount() const noexcept;
    size_t trafficCorridorCount() const noexcept;
    std::string networkEpoch() const;

    // Zero-copy 4Hz Active Route Tracking Handle (eliminates copying activeRouteLinkIDs every 250ms!)
    uint64_t registerActiveRouteLinks(const LinkIdVector& route_links);
    void clearActiveRouteHandle(uint64_t route_token);

    // 3-Vehicle Taiwan Routing (ALT Bidirectional A*)
    RouteResult calculateRoute(Wgs84Coord origin, Wgs84Coord destination, const RouteOptions& options) const;

    // Map-Matching & Smart Parallel Road Detection
    RoadSnapResult snapLocation(Wgs84Coord pos,
                                VehicleType vehicle,
                                RoadLayerFilter layer_filter,
                                bool has_heading = false,
                                double heading_deg = 0.0,
                                bool unlock_bigbike_freeway = false) const;

    RoadSnapResult snapLocationWithToken(Wgs84Coord pos,
                                         VehicleType vehicle,
                                         RoadLayerFilter layer_filter,
                                         bool has_heading,
                                         double heading_deg,
                                         bool unlock_bigbike_freeway,
                                         bool has_prev_link,
                                         uint32_t prev_link_id,
                                         uint64_t active_route_token,
                                         int8_t vertical_layer_hint = 0,
                                         double gps_accuracy_m = 10.0) const;

    bool areLinksConnected(uint32_t link_a, uint32_t link_b) const noexcept;
    bool areLinksForwardConnected(uint32_t prev_link_id, bool prev_forward_se,
                                  uint32_t next_link_id, bool next_forward_se) const noexcept;

    std::vector<ParallelRoadOption> collectParallelRoadOptions(Wgs84Coord pos,
                                                               VehicleType vehicle,
                                                               bool has_heading,
                                                               double heading_deg,
                                                               bool unlock_bigbike_freeway,
                                                               bool has_current_link,
                                                               uint32_t current_link_id) const;

    // Dual Vector Source Tiles:
    //   1) Base tile: zero-CPU pre-compiled PMTiles v3 (`shiori-base`)
    //   2) Live tile: ultra-lightweight dynamic traffic / section_zones / cameras (`shiori-live`)
    ByteVector getBaseVectorTileMvt(int z, int tile_x, int tile_y) const;
    ByteVector getLiveVectorTileMvt(int z, int tile_x, int tile_y, bool include_traffic) const;

    // Offline Taiwan Doorplate / POI / Intersection Search (native SQLite FTS5 + R-Tree)
    std::vector<AddressResult> searchAddress(const std::string& query, size_t max_results = 20) const;
    std::vector<PoiResult> searchPoi(const std::string& keyword, Wgs84Coord center,
                                     double radius_m = 5000.0, size_t max_results = 30) const;
    std::vector<IntersectionResult> searchIntersection(const std::string& road_a,
                                                       const std::string& road_b,
                                                       const std::string& area_hint = "") const;

    // Enforcement & Speed Cameras + Virtual Gate Telemetry (from independent hot-updatable alerts.sqlite)
    std::vector<ApproachingCameraAlert> getApproachingCameras(Wgs84Coord pos, double heading_deg,
                                                              double speed_kmh, double lookahead_m = 800.0) const;
    std::vector<ApproachingCameraAlert> getApproachingCamerasOnRoad(uint32_t snapped_link_id,
                                                                    bool snapped_forward_se,
                                                                    double fraction_along_link,
                                                                    double speed_kmh,
                                                                    double lookahead_m = 850.0) const;
    std::vector<ApproachingCameraAlert> getApproachingCamerasAlongRoute(uint32_t snapped_link_id,
                                                                        bool snapped_forward_se,
                                                                        double fraction_along_link,
                                                                        uint64_t active_route_token,
                                                                        size_t start_route_idx,
                                                                        double speed_kmh,
                                                                        double lookahead_m = 850.0) const;
    SpeedCameraRecord getCameraById(int32_t camera_id) const;
    SpeedCameraRecord getDisplayCameraById(int32_t camera_id) const;
    std::vector<SpeedCameraRecord> getDisplayCamerasInBounds(
        double min_lat, double min_lon, double max_lat, double max_lon, size_t max_results = 240) const;
    std::vector<SectionCorridorWgs84> getSectionCorridorsInBounds(
        double min_lat, double min_lon, double max_lat, double max_lon) const;
    std::vector<TrafficLightNodeWgs84> getTrafficLightsInBounds(
        double min_lat, double min_lon, double max_lat, double max_lon, size_t max_results = 140) const;
    std::vector<VirtualGatePassEvent> evaluateVirtualGate(
        Wgs84Coord prev_pos, double prev_time_sec, double prev_speed_kmh,
        Wgs84Coord curr_pos, double curr_time_sec, double curr_speed_kmh) const;

    // Junction Assets (.spack WebP/PNG) + Top-Down Tactical Junction Geometry Fallback + Live CCTV
    ByteVector copyJunctionAsset(const std::string& asset_key) const;
    bool hasJunctionAsset(const std::string& asset_key) const noexcept;
    JunctionLocalGeometry getJunctionLocalGeometry(Wgs84Coord center,
                                                   double approach_heading_deg,
                                                   double radius_m,
                                                   uint64_t active_route_token,
                                                   size_t center_route_idx) const;
    std::vector<CctvStation> findNearbyCctv(Wgs84Coord center, double radius_m = 2000.0) const;

private:
    struct Impl;
    std::shared_ptr<Impl> impl_;
};

} // namespace shiori
