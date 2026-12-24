#pragma once
#include <string_view>

namespace shiori::voice {

// Semantic voice slot keys emitted by the router (RouteStep::voice_key).
// Keep in sync with SHVoiceSlotCatalog in ShioriMapCoreSwift.
inline constexpr std::string_view kRoundaboutEnter = "roundabout_enter";
inline constexpr std::string_view kRoundaboutExit = "roundabout_exit";
inline constexpr std::string_view kKeepRight = "keep_right";
inline constexpr std::string_view kKeepLeft = "keep_left";
inline constexpr std::string_view kTurnU = "turn_u";
inline constexpr std::string_view kEnterUnderpass = "enter_underpass";
inline constexpr std::string_view kEnterTunnel = "enter_tunnel";
inline constexpr std::string_view kExitFreeway = "exit_freeway";
inline constexpr std::string_view kEnterFreeway = "enter_freeway";
inline constexpr std::string_view kEnterExpressway = "enter_expressway";
inline constexpr std::string_view kEnterFastLane = "enter_fast_lane";
inline constexpr std::string_view kEnterSlowLane = "enter_slow_lane";
inline constexpr std::string_view kRampKeepRight = "ramp_keep_right";
inline constexpr std::string_view kExitFreewayLeft = "exit_freeway_left";
inline constexpr std::string_view kExitFreewayRight = "exit_freeway_right";
inline constexpr std::string_view kRampKeepLeft = "ramp_keep_left";
inline constexpr std::string_view kRampTurnLeft = "ramp_turn_left";
inline constexpr std::string_view kRampTurnRight = "ramp_turn_right";
inline constexpr std::string_view kRampExitRight = "ramp_exit_right";
inline constexpr std::string_view kRampExitLeft = "ramp_exit_left";
inline constexpr std::string_view kEnterExpresswayLeft = "enter_expressway_left";
inline constexpr std::string_view kEnterExpresswayRight = "enter_expressway_right";
inline constexpr std::string_view kEnterFreewayLeft = "enter_freeway_left";
inline constexpr std::string_view kEnterFreewayRight = "enter_freeway_right";
inline constexpr std::string_view kExitExpressway = "exit_expressway";
inline constexpr std::string_view kExitExpresswayLeft = "exit_expressway_left";
inline constexpr std::string_view kExitExpresswayRight = "exit_expressway_right";
inline constexpr std::string_view kTurnRight = "turn_right";
inline constexpr std::string_view kTurnLeft = "turn_left";
inline constexpr std::string_view kGoStraight = "go_straight";
inline constexpr std::string_view kTurnSlightRight = "turn_slight_right";
inline constexpr std::string_view kTurnSharpRight = "turn_sharp_right";
inline constexpr std::string_view kTurnSlightLeft = "turn_slight_left";
inline constexpr std::string_view kTurnSharpLeft = "turn_sharp_left";
inline constexpr std::string_view kArrived = "arrived";
inline constexpr std::string_view kTurnTwoStageLeft = "turn_two_stage_left";

} // namespace shiori::voice
