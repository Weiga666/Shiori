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
