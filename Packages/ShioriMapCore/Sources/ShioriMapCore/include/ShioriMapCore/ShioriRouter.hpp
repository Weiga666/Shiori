#pragma once
#include "ShioriMapCore/SnetRoadGraph.hpp"
#include <cstdint>
#include <string>
#include <vector>

namespace shiori {

struct RouteOptions {
    VehicleType vehicle = VehicleType::Car;
    bool avoid_tolls = false;
    bool fewer_traffic_lights = false;
    bool avoid_narrow_alleys = false;
    bool unlock_bigbike_freeway = false;
    RoadLayerFilter start_layer = RoadLayerFilter::Auto;
    bool has_origin_heading = false;
    double origin_heading_deg = 0.0;
    bool is_reroute = false;
    double reroute_buffer_m = 0.0;
    bool has_eval_time = false;
    uint16_t eval_mmdd = 101;
    uint16_t eval_hhmm = 1200;
    uint8_t eval_weekday_bit = 0x7Fu;
    bool use_offline_traffic = true;
    bool has_pinned_origin_link = false;
    uint32_t pinned_origin_link_id = 0;
    bool has_pinned_dest_link = false;
    uint32_t pinned_dest_link_id = 0;
    std::string dest_road_name;
    std::string dest_alley_token;
    bool prefer_right_side_arrival = true;
    // B-08: opt-in strict mode for pinned_dest_link_id (verification / harness callers).
    // Default false keeps iOS App address/POI search soft preference + safe degradation.
    bool strict_pinned_dest = false;
};

enum class ArrivalSide : uint8_t { Ahead = 0, Left = 1, Right = 2, Unknown = 3 };

// B-08 (T-20270101-17): explicit reason when RouteResult::success == false.
enum class RouteFailureReason : uint8_t {
    None = 0,                   // success (or not evaluated)
    NetworkNotOpen = 1,         // routing.snet not loaded
    OriginSnapFailed = 2,       // no drivable link near the origin for this vehicle
    DestinationSnapFailed = 3,  // no drivable destination candidate near the destination
    NoRouteExhausted = 4,       // search frontier exhausted: destination unreachable under current rules
    NoRouteWithinCostBound = 5, // no route cheaper than adaptive lower-bound cost cap
    SearchBudgetExceeded = 6,   // hard safety cap (distance-scaled pops / wall clock) reached without a route
    PinnedDestinationUnreachable = 7 // pinned destination link is a valid candidate but cannot be reached
                                     // (previously a degenerate 1-link "route" on the origin link was returned)
};

enum class ManeuverType : uint8_t {
    Depart = 0,
    Continue = 1,
    SlightRight = 2,
    TurnRight = 3,
    SharpRight = 4,
    SlightLeft = 5,
    TurnLeft = 6,
    SharpLeft = 7,
    UTurn = 8,
    TwoStageLeftTurn = 9,
    EnterRamp = 10,
    EnterTunnel = 11,
    Arrive = 12,
    EnterRampLeft = 13,
    EnterRoundabout = 14
};

enum class JunctionEventTriggerKind : uint8_t {
    FreewayExitOrSplit = 0, // Freeway / expressway exit, system interchange, highway Y-fork
    ComplexRampOrMerge = 1, // Ramp-to-ramp split, viaduct/expressway entrance/exit cut-in
    Roundabout = 2,         // Roundabout entry/ring navigation
    ComplexSurface = 3      // Multi-lane surface fork, official junction view, or major urban turn
};

struct RouteJunctionEvent {
    uint32_t event_id = 0;
    JunctionEventTriggerKind kind = JunctionEventTriggerKind::ComplexSurface;
    uint32_t anchor_link_idx = 0;
    uint32_t anchor_vertex_idx = 0;
    uint32_t exit_vertex_idx = 0;
    double anchor_route_m = 0.0;
    double exit_route_m = 0.0;
    Wgs84Coord anchor_location{};
    double approach_heading_deg = 0.0;
    ManeuverType maneuver = ManeuverType::Continue;
    uint8_t road_frc = 5;
    uint8_t lane_count = 0;
    uint8_t physical_lane_count = 0;
    uint8_t recommended_lane_mask = 0;
    std::vector<uint16_t> lane_arrow_masks;
    std::string road_name;
    std::string signpost_text;
    uint8_t signpost_board_style = 0;
    std::string static_image_key;
    std::string real_image_day;
    std::string real_image_night;
    bool has_pre_merge_cut_in = false;
    Wgs84Coord pre_merge_cut_in_location{};
    uint8_t priority = 0;
};

struct RouteStep {
    ManeuverType maneuver = ManeuverType::Continue;
    std::string road_name;
    std::string junction_image_name;
    double distance_m = 0.0;
    double duration_sec = 0.0;
    Wgs84Coord location{};
    uint32_t polyline_vertex_index = 0;
    std::string voice_key;
    bool is_elevated = false;
    bool is_tunnel = false;
    uint32_t junction_end_vertex_index = 0;
    bool has_traffic_light = false;
    uint8_t road_frc = 5;
    uint8_t lane_count = 0;
    uint8_t recommended_lane_mask = 0;
    bool enters_fast_lane = false;
    bool enters_slow_lane = false;
    bool is_first_intersection_after_signal = false;
    uint8_t roundabout_exit_number = 0;
    bool is_roundabout_exit = false;
    std::string signpost_text;
    uint8_t signpost_board_style = 0;
    std::string real_image_day;
    std::string real_image_night;
    std::vector<uint16_t> lane_arrow_masks;
    uint8_t physical_lane_count = 0;
};

struct RouteResult {
    bool success = false;
    VehicleType vehicle = VehicleType::Car;
    double total_distance_m = 0.0;
    double total_duration_sec = 0.0;
    uint32_t traffic_light_count = 0;
    uint32_t hook_turn_count = 0;
    std::vector<uint32_t> link_ids;
    std::vector<Wgs84Coord> geometry;
    std::vector<RouteStep> steps;
    double compute_time_ms = 0.0;
    std::vector<uint32_t> traffic_light_vertex_indices;
    std::vector<uint32_t> unsignalized_left_turn_vertex_indices;
    std::vector<uint32_t> unsignalized_right_turn_vertex_indices;
    double traffic_delay_sec = 0.0;
    double traffic_moderate_m = 0.0;
    double traffic_congested_m = 0.0;
    bool used_offline_traffic = false;
    std::vector<RouteJunctionEvent> junction_events;
    Wgs84Coord raw_destination{};
    Wgs84Coord snapped_destination{};
    uint32_t destination_link_id = UINT32_MAX;
    double destination_approach_heading_deg = -1.0;
    double destination_lateral_offset_m = 0.0;
    ArrivalSide arrival_side = ArrivalSide::Unknown;
    bool destination_road_matched = false;
    RouteFailureReason failure_reason = RouteFailureReason::None;
    uint32_t search_pops = 0; // priority-queue pops spent by the bidirectional search (diagnostics)
};

class ShioriRouter {
public:
    explicit ShioriRouter(const SnetRoadGraph& graph) noexcept : net_(graph) {}

    RouteResult computeRoute(Wgs84Coord origin, Wgs84Coord destination, const RouteOptions& opts) const;

private:
    double edgeCostSeconds(uint32_t link_id, const SnetLink& cl, bool forward_se,
                           const RouteOptions& opts,
                           uint16_t eval_mmdd, uint16_t eval_hhmm, uint8_t eval_wday_bit) const noexcept;

    const SnetRoadGraph& net_;
};

} // namespace shiori
