#pragma once
#include "ShioriMapCore/GeoProjection.hpp"
#include "ShioriMapCore/MappedFile.hpp"
#include "ShioriMapCore/SnetFormat.hpp"
#include <array>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <unordered_set>
#include <vector>

namespace shiori {

enum class VehicleType : uint8_t {
    Car = 0,
    BigBike = 1,
    Scooter = 2
};

enum class RoadLayerFilter : uint8_t {
    Auto = 0,
    ElevatedOnly = 1,
    SurfaceOnly = 2,
    FastLaneOnly = 3,
    SlowLaneOnly = 4
};

struct ParallelRoadOption {
    RoadLayerFilter target_filter = RoadLayerFilter::Auto;
    uint32_t global_link_id = 0;
    std::string label;
    std::string road_name;
    double distance_m = 0.0;
    bool is_current = false;
};

struct RouteJunctionMatch {
    std::string image_name;
    size_t start_link_idx = 0;
    size_t end_link_idx = 0;
};

struct LaneGuidanceResult {
    uint8_t lane_count = 0;
    uint8_t recommended_mask = 0;
    std::array<uint16_t, 8> lane_arrows{};
    bool rightmost_lane_only_same_through = false;
};

struct SignpostMatch {
    std::string exit_label;
    std::string destination_text;
    std::string combined_text;
    uint8_t board_style = 0; // 1=freeway_green, 2=expressway_red_blue, 3=arterial_blue
};

struct RealImageMatch {
    std::string day_name;
    std::string overlay_name;
    std::string night_name;
};

struct OpenShoulderInfo {
    bool is_open_now = false;
    uint16_t speed_limit_kmh = 60;
    float length_m = 0.0f;
    std::string hours_label;
};

struct RoadkillMatch {
    uint32_t id = 0;
    double distance_m = 0.0;
};

struct HighwayFacilityMatch {
    std::string name;
    std::string code;
    double distance_m = 0.0;
};

struct TrafficLinkStatus {
    uint8_t speed_kmh = 0;
    uint8_t freeflow_kmh = 0;
    uint8_t los = 0;
    bool is_monitored = false;
};

struct RoadSnapResult {
    uint32_t global_link_id = 0;
    uint16_t link_length_m = 0;
    Twd97Coord projected_pt{};
    Wgs84Coord snapped_wgs84{};
    double distance_m = 0.0;
    double match_score = 0.0;
    double fraction_along_link = 0.0;
    bool snapped_forward_se = true;
    double road_heading_deg = 0.0;
    std::string road_name;
    std::string lane_label;
    std::string nearby_doorplate;
    uint8_t speed_limit_kmh = 0;
    uint8_t road_frc = 5;
    bool is_elevated = false;
    bool is_ramp = false;
    bool is_tunnel = false;
    bool has_parallel_elevated_or_surface = false;
    bool is_wrong_way = false;
    std::string route_number;
    std::string route_direction;
    double route_mileage_km = -1.0;
    std::string admin_district;
    float height_limit_m = 0.0f;
    bool open_shoulder_active = false;
    uint16_t open_shoulder_speed_kmh = 0;
    std::string open_shoulder_hours;
    bool roadkill_hazard_ahead = false;
    double roadkill_distance_m = 0.0;
    std::string next_highway_facility_name;
    double next_highway_facility_dist_m = 0.0;
    std::vector<uint16_t> upcoming_lane_arrows;
};

// Local heading-up junction road geometry for Top-Down Tactical Junction View
struct JunctionLocalSegment {
    uint32_t link_id = 0;
    uint8_t frc = 6;
    uint8_t width_dm = 0;
    uint8_t oneway_flags = 3; // bit0=allowSE (along local_xy), bit1=allowES (reverse local_xy)
    bool is_elevated = false;
    bool is_ramp = false;
    bool is_tunnel = false;
    bool is_on_active_route = false;
    bool is_competing_fork = false;
    bool is_other_vertical_layer = false;
    std::string road_name;
    // Heading-up local meter coordinates relative to junction center (+X right, +Y ahead)
    std::vector<float> local_xy; // Interleaved [x0, y0, x1, y1, ...]
    std::vector<float> local_z;  // Elevation in meters, 1:1 with local_xy vertex count (local_z.size() == local_xy.size() / 2)
    uint8_t road_form = 0;       // SnetRoadForm raw value
    int8_t base_tier = 0;        // -1 underground, 0 surface, +1 elevated
    uint8_t lane_count = 0;      // Directional physical lane count from lane_conns_ (0 = unknown)
};

struct JunctionLocalGeometry {
    double radius_m = 165.0;
    double approach_heading_deg = 0.0;
    double center_lon = 0.0;
    double center_lat = 0.0;
    std::vector<JunctionLocalSegment> segments;
    std::vector<float> active_route_xy; // Interleaved heading-up route polyline across the junction
    std::vector<float> fork_xy;         // Interleaved [fx0, fy0, ...] of diverging fork gore points on active route
    std::vector<float> active_route_z;  // Elevation in meters, 1:1 with active_route_xy vertex count
};

// Zero-copy mmap road graph over routing.snet ("SNET0002")
class SnetRoadGraph {
public:
    bool open(const std::filesystem::path& snet_path);
    void close() noexcept;

    bool isOpen() const noexcept { return file_.isOpen() && !links_.empty(); }
    std::string networkEpoch() const;
    size_t nodeCount() const noexcept { return nodes_.size(); }
    size_t linkCount() const noexcept { return links_.size(); }
    size_t trafficCorridorCount() const noexcept { return header_.traffic_corridor_count; }
    uint32_t landmarkCount() const noexcept { return header_.landmark_count; }
    const SnetRoutingParams& routingParams() const noexcept { return header_.routing_params; }

    const SnetNode& node(uint32_t node_id) const noexcept { return nodes_[node_id]; }
    const SnetLink& link(uint32_t link_id) const noexcept { return links_[link_id]; }
    std::span<const SnetAdjEdge> adjEdges() const noexcept { return adj_edges_; }

    static bool isVehicleAllowed(const SnetLink& lnk, VehicleType vt, bool unlock_bigbike_freeway = false) noexcept;

    std::string_view stringAt(uint32_t offset) const noexcept;
    std::string roadName(uint32_t name_str_off) const;
    std::string routeNumberBadge(uint32_t link_id) const;
    std::vector<Twd97Coord> linkPolyline(uint32_t link_id) const;
    std::span<const SnetPoint97> linkPointsRaw(uint32_t link_id) const noexcept;

    // 18.0m tangent heading encoding/decoding (SnetLink::reserved0: 1..255 => 0..360 deg, 0 => unset)
    static uint8_t encodeHeadingU8(double deg) noexcept;
    static double decodeHeadingU8(uint8_t code) noexcept;
    // O(1) 18.0m tangent bearing via packed reserved0 with automatic linkPointsRaw() fallback when 0.
    // `at_start == true`: departure tangent leaving entry node; `at_start == false`: arrival tangent entering exit node.
    double linkTangentBearingDeg(uint32_t link_id, bool forward_se, bool at_start, double look_m = 18.0) const noexcept;
    double linkTangentBearingFromRaw(uint32_t link_id, bool forward_se, bool at_start, double look_m = 18.0) const noexcept;

    // ALT Landmark triangle-inequality lower bound in seconds (O(L), ~20ns)
    float altLowerBoundSec(uint32_t u_node, uint32_t v_node) const noexcept;

    // Spatial grid queries
    void collectLinksInTwd97Box(const Twd97Box& box, std::vector<uint32_t>& out_links) const;
    std::vector<uint32_t> collectTrafficLinksInTwd97Box(const Twd97Box& box, int zoom) const;
    std::vector<uint32_t> findParallelSameNameLinks(uint32_t link_id, double x_m, double y_m, double radius_m = 55.0) const;

    // Extract heading-up local geometry around an upcoming junction for Top-Down Tactical Fallback HUD
    JunctionLocalGeometry extractJunctionLocalGeometry(
        Wgs84Coord center,
        double approach_heading_deg,
        double radius_m,
        const std::vector<uint32_t>& active_route_links,
        size_t center_route_idx) const;

    // Restrictions & Taiwan-specific rules
    bool hasHookTurn(uint32_t link_id, bool forward_se) const noexcept;
    bool isTurnProhibited(uint32_t in_link, uint32_t out_link) const noexcept;
    bool isTimeDomainActive(uint16_t td_id, uint16_t mmdd, uint16_t hhmm) const noexcept;
    bool isRuleActiveForVehicleAndTime(const SnetMultiNoTurn& rule, VehicleType vt,
                                       uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept;
    bool isForwardSequenceProhibited(uint32_t next_state,
                                     const uint32_t* rev_prev_states, size_t prev_count,
                                     VehicleType vt, uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept;
    bool isBackwardSequenceProhibited(uint32_t prev_state,
                                      const uint32_t* fwd_next_states, size_t next_count,
                                      VehicleType vt, uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept;
    bool hasProhibitedSubsequence(const uint32_t* states, size_t count,
                                  VehicleType vt, uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept;

    // Lane guidance, signposts & junction views
    uint8_t queryDirectionalLaneCount(uint32_t link_id, bool forward_se) const noexcept;
    LaneGuidanceResult queryLaneGuidance(uint32_t in_link_id,
                                         const uint32_t* next_links,
                                         size_t next_count,
                                         int8_t in_forward_se_hint = -1,
                                         size_t min_match_len = 1) const;
    // Returns union of kLaneMask* arrow bits for a specific in_link -> out_link transition (including 1-lane approaches).
    uint16_t queryTransitionArrowMask(uint32_t in_link_id,
                                      uint32_t out_link_id,
                                      int8_t in_forward_se_hint = -1) const;
    std::vector<uint16_t> queryUpcomingLaneArrows(uint32_t link_id,
                                                  bool forward_se,
                                                  double fraction_along_link,
                                                  double lookahead_m = 350.0,
                                                  VehicleType vt = VehicleType::Car,
                                                  bool unlock_bigbike_freeway = false) const;
    std::optional<SignpostMatch> findSignpostForRouteStep(const std::vector<uint32_t>& state_seq, size_t step_idx) const;
    std::vector<RouteJunctionMatch> findAllJunctionMatchesForRoute(const std::vector<uint32_t>& route_links) const;
    std::optional<RealImageMatch> findRealImage(uint32_t in_link, uint32_t out_link) const;

    // Highway metadata, mileages, open shoulders, roadkill, facilities, offline traffic
    double lookupMileageKm(uint32_t link_id, double fraction_along_link) const noexcept;
    void deriveRouteNumberAndDirection(uint32_t link_id, double travel_heading_deg,
                                       std::string& out_route_number, std::string& out_direction) const;
    float linkHeightLimitMeters(uint32_t link_id) const noexcept;
    std::optional<OpenShoulderInfo> queryOpenShoulder(uint32_t link_id, bool forward_se,
                                                      uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const;
    std::optional<RoadkillMatch> findRoadkillAhead(uint32_t start_link_id, bool forward_se,
                                                   double fraction_along_link, double lookahead_m = 350.0) const;
    std::optional<HighwayFacilityMatch> findUpcomingHighwayFacility(uint32_t start_link_id, bool forward_se,
                                                                    double fraction_along_link,
                                                                    double lookahead_m = 3500.0) const;
    static uint8_t classifyTrafficLOS(uint8_t speed_kmh, uint8_t max_speed_kmh, uint8_t frc) noexcept;
    TrafficLinkStatus queryOfflineTraffic(uint32_t link_id, bool forward_se,
                                          uint16_t mmdd, uint16_t hhmm, uint8_t weekday_bit) const noexcept;

    // Connectivity & Map Matching
    bool areLinksTopologicallyConnected(uint32_t link_a, uint32_t link_b) const noexcept;
    bool areLinksForwardConnected(uint32_t prev_link_id, bool prev_forward_se,
                                  uint32_t next_link_id, bool next_forward_se) const noexcept;

    std::optional<RoadSnapResult> snapToRoad(double x_m, double y_m,
                                             VehicleType vt,
                                             RoadLayerFilter layer_filter = RoadLayerFilter::Auto,
                                             double max_search_radius_m = 250.0,
                                             std::optional<double> heading_deg = std::nullopt,
                                             bool unlock_bigbike_freeway = false,
                                             std::optional<uint32_t> previous_link_id = std::nullopt,
                                             const std::unordered_set<uint32_t>* active_route_links = nullptr,
                                             int8_t vertical_layer_hint = 0,
                                             double gps_accuracy_m = 10.0) const;

    std::vector<ParallelRoadOption> collectParallelRoadOptions(double x_m, double y_m,
                                                               VehicleType vt,
                                                               std::optional<double> heading_deg = std::nullopt,
                                                               bool unlock_bigbike_freeway = false,
                                                               std::optional<uint32_t> current_link_id = std::nullopt,
                                                               double search_radius_m = 40.0) const;

    std::vector<RoadSnapResult> collectCandidateSnaps(double x_m, double y_m,
                                                      VehicleType vt,
                                                      RoadLayerFilter layer_filter = RoadLayerFilter::Auto,
                                                      double max_search_radius_m = 160.0,
                                                      bool unlock_bigbike_freeway = false,
                                                      size_t max_candidates = 8) const;

private:
    template <typename T>
    std::span<const T> mapSection(SnetSectionId sid) const noexcept;

    MappedFile file_;
    SnetHeader header_{};

    std::span<const SnetNode> nodes_;
    std::span<const SnetLink> links_;
    std::span<const SnetAdjEdge> adj_edges_;
    std::span<const SnetPoint97> shape_pts_;
    std::span<const uint32_t> grid_offsets_;
    std::span<const uint32_t> grid_links_;
    std::span<const uint16_t> lm_fwd_;
    std::span<const uint16_t> lm_bwd_;
    std::span<const uint64_t> static_prohibited_;
    std::span<const SnetTimeDomain> time_domains_;
    std::span<const SnetMultiNoTurn> multi_noturn_;
    std::span<const SnetKeyIndexPair> noturn_by_exit_;
    std::span<const SnetKeyIndexPair> noturn_by_entry_;
    std::span<const uint32_t> hook_turns_;
    std::span<const SnetLaneConn> lane_conns_;
    std::span<const uint32_t> lane_targets_;
    std::span<const SnetLaneTemplate> lane_templates_;
    std::span<const SnetSignpost> signposts_;
    std::span<const uint32_t> signpost_states_;
    std::span<const SnetKeyIndexPair> signpost_by_first_;
    std::span<const SnetJunctionView> junction_views_;
    std::span<const uint32_t> jv_links_;
    std::span<const SnetKeyIndexPair> jv_by_start_;
    std::span<const SnetKey64IndexPair> jv_by_final_;
    std::span<const SnetMileage> mileages_;
    std::span<const SnetTrafficTd> traffic_td_;
    std::span<const SnetOpenShoulderZone> open_shoulders_;
    std::span<const SnetOpenShoulderSched> open_shoulder_scheds_;
    std::span<const SnetKeyIndexPair> open_shoulder_states_;
    std::span<const SnetRoadkill> roadkill_;
    std::span<const SnetHighwayFacility> highway_facilities_;
    std::span<const char> string_pool_;
};

} // namespace shiori
