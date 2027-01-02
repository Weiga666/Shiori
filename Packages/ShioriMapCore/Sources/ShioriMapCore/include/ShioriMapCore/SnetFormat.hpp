#pragma once
#include <cstdint>

namespace shiori {

// ============================================================================
// Shiori SNET v1 — Zero-Copy Memory-Mapped Binary Road Network Format
// All records are fixed-size, little-endian, and 8-byte aligned so iOS mmap()
// serves nodes, links, polylines, spatial grids, ALT landmarks, lanes,
// signposts, and restrictions with zero heap parsing and < 2ms cold start.
// ============================================================================

inline constexpr char kSnetMagic[8] = {'S', 'N', 'E', 'T', '0', '0', '0', '2'};
inline constexpr uint32_t kSnetVersion = 2u;

// Shiori road classes (ordinal = importance; smaller is more important).
enum class SnetRoadClass : uint8_t {
    Freeway = 0, Expressway = 1, Highway = 2, Arterial = 3, MajorRoad = 4, MinorRoad = 5,
    Collector = 6, Local = 7, Alley = 8, Lane = 9, Track = 10
};

// Shiori physical road forms (compiled from ShioriMaster.gpkg `road_links.road_form`).
enum class SnetRoadForm : uint8_t {
    Normal = 0, Roundabout = 1, JunctionConnector = 2, FastLane = 3, SlowLane = 4, LaneConnector = 5,
    FrontageRoad = 6, TurnBay = 7, DividedRoad = 8, UnderViaduct = 9, ArterialViaduct = 10,
    FreewayViaduct = 11, ExpresswayViaduct = 12, Overpass = 13, Bridge = 14, SmallBridge = 15,
    Tunnel = 16, Underpass = 17, UnderpassSurface = 18, FreewayRamp = 19, SystemInterchangeRamp = 20,
    InterchangeRamp = 21, ServiceArea = 22, MountainRoad = 23, RuralTrack = 24, RestrictedLane = 25,
    MixedRoad = 26, PortIndustrialRoad = 27
};

// Lane arrow bits stored in SnetLaneConn::arrows
inline constexpr uint8_t kLaneArrowLeft = 0x01u;
inline constexpr uint8_t kLaneArrowStraight = 0x02u;
inline constexpr uint8_t kLaneArrowRight = 0x04u;
inline constexpr uint8_t kLaneArrowUTurn = 0x08u;

// Lane arrow masks exposed to the app (RouteStep::lane_arrow_masks)
inline constexpr uint16_t kLaneMaskStraight = 0x02u;
inline constexpr uint16_t kLaneMaskRight = 0x08u;
inline constexpr uint16_t kLaneMaskLeft = 0x20u;
inline constexpr uint16_t kLaneMaskUTurn = 0x80u;

// Vehicle access bits stored in SnetLink::allow_mask / SnetMultiNoTurn::vehicle_mask
inline constexpr uint16_t kAccessCar = 0x001u;
inline constexpr uint16_t kAccessBigBike = 0x002u;
inline constexpr uint16_t kAccessScooter = 0x004u;

// Signpost board styles
inline constexpr uint8_t kBoardFreewayGreen = 1u;
inline constexpr uint8_t kBoardExpresswayBlue = 2u;
inline constexpr uint8_t kBoardArterialBlue = 3u;

enum SnetSectionId : uint32_t {
    SNET_SEC_NODES = 0,
    SNET_SEC_LINKS = 1,
    SNET_SEC_ADJ_EDGES = 2,
    SNET_SEC_SHAPE_PTS = 3,
    SNET_SEC_GRID_OFFSETS = 4,
    SNET_SEC_GRID_LINKS = 5,
    SNET_SEC_LANDMARK_FWD = 6,
    SNET_SEC_LANDMARK_BWD = 7,
    SNET_SEC_STATIC_PROHIBITED = 8,
    SNET_SEC_TIME_DOMAINS = 9,
    SNET_SEC_MULTI_NOTURN = 10,
    SNET_SEC_NOTURN_BY_EXIT = 11,
    SNET_SEC_NOTURN_BY_ENTRY = 12,
    SNET_SEC_HOOK_TURNS = 13,
    SNET_SEC_LANE_CONNS = 14,
    SNET_SEC_LANE_TARGETS = 15,
    SNET_SEC_LANE_TEMPLATES = 16,
    SNET_SEC_SIGNPOSTS = 17,
    SNET_SEC_SIGNPOST_STATES = 18,
    SNET_SEC_SIGNPOST_BY_FIRST = 19,
    SNET_SEC_JUNCTION_VIEWS = 20,
    SNET_SEC_JV_LINKS = 21,
    SNET_SEC_JV_BY_START = 22,
    SNET_SEC_JV_BY_FINAL = 23,
    SNET_SEC_MILEAGES = 24,
    SNET_SEC_TRAFFIC_TD = 25,
    SNET_SEC_OPEN_SHOULDERS = 26,
    SNET_SEC_OPEN_SHOULDER_SCHEDS = 27,
    SNET_SEC_OPEN_SHOULDER_STATES = 28,
    SNET_SEC_ROADKILL = 29,
    SNET_SEC_HIGHWAY_FACILITIES = 30,
    SNET_SEC_STRING_POOL = 31,
    SNET_SEC_COUNT = 32
};

struct SnetSectionDesc {
    uint64_t offset = 0;
    uint64_t count = 0;
    uint64_t byte_size = 0;
};
static_assert(sizeof(SnetSectionDesc) == 24);

struct SnetRoutingParams {
    float turn_cost_sec = 10.0f;
    float uturn_cost_sec = 60.0f;
    float reroute_uturn_cost_dist_m = 100.0f;
    float reroute_uturn_cost_add_sec = 115.0f;
    float add_cost_freeway_exit_sec = 120.0f;
    float add_cost_enter_service_area_sec = 300.0f;
    float heuristic_speed_kmh = 200.0f;
    float heuristic_speed_scooter_kmh = 120.0f;
    float no_highway_mode_speed_kmh = 10.0f;
    float reserved = 0.0f;
};
static_assert(sizeof(SnetRoutingParams) == 40);

struct SnetHeader {
    char magic[8]{};
    uint32_t version = kSnetVersion;
    uint32_t flags = 0;
    uint64_t build_timestamp_utc = 0;
    char network_epoch[32]{};
    int32_t grid_min_x = 0;
    int32_t grid_min_y = 0;
    int32_t grid_cell_m = 500;
    int32_t grid_nx = 0;
    int32_t grid_ny = 0;
    uint32_t landmark_count = 0;
    uint32_t traffic_corridor_count = 0;
    uint32_t traffic_monitored_links = 0;
    SnetRoutingParams routing_params{};
    SnetSectionDesc sections[SNET_SEC_COUNT]{};
};
static_assert(sizeof(SnetHeader) % 8 == 0);

struct SnetNode {
    int32_t x = 0;
    int32_t y = 0;
    uint32_t adj_begin = 0;
    uint32_t adj_end = 0;
};
static_assert(sizeof(SnetNode) == 16);

struct SnetLink {
    uint32_t u_node = 0;
    uint32_t v_node = 0;
    uint32_t name_str_off = 0;
    uint32_t rno_str_off = 0;
    uint32_t geom_pt_begin = 0;
    uint16_t geom_pt_count = 0;
    uint16_t length_m = 0;
    uint16_t allow_mask = 0;      // kAccessCar | kAccessBigBike | kAccessScooter
    uint16_t reserved0 = 0;       // Packed 18.0m tangent headings: low byte = u->v depart @u (1..255), high byte = u->v arrive @v (1..255); 0 = unset (fallback to linkPointsRaw)
    uint16_t height_limit_cm = 0; // Overhead clearance in cm (0 = unlimited)
    uint16_t weight_limit_dt = 0; // Weight limit in 0.1 tons (0 = unlimited)
    uint8_t speed_se = 0;
    uint8_t speed_es = 0;
    uint8_t frc = 0;
    uint8_t flags = 0;            // b0=forward open, b1=backward open, b2=elevated, b3=tunnel, b4=ramp, b5=junction internal, b6=signal fwd, b7=signal bwd
    uint8_t width_dm = 0;         // width level (gpkg `width_level`)
    uint8_t road_form = 0;        // SnetRoadForm
    uint8_t link_flags = 0;       // b0=freeway connected
    uint8_t traffic_meta = 0;     // b0=fwd tracked, b1=bwd tracked, b2..3=region tier, b4..7=profile slot

    bool allowSE() const noexcept { return (flags & 0x01u) != 0; }
    bool allowES() const noexcept { return (flags & 0x02u) != 0; }
    bool isElevated() const noexcept { return (flags & 0x04u) != 0; }
    bool isTunnel() const noexcept { return (flags & 0x08u) != 0; }
    bool isRamp() const noexcept { return (flags & 0x10u) != 0; }
    bool hasTrafficLightSE() const noexcept { return (flags & 0x40u) != 0; }
    bool hasTrafficLightES() const noexcept { return (flags & 0x80u) != 0; }
    SnetRoadForm form() const noexcept { return static_cast<SnetRoadForm>(road_form); }
    bool isFastLane() const noexcept { return form() == SnetRoadForm::FastLane; }
    bool isSlowLane() const noexcept { return form() == SnetRoadForm::SlowLane; }
    bool isLaneConnector() const noexcept { return form() == SnetRoadForm::LaneConnector; }
    bool isRoundabout() const noexcept { return form() == SnetRoadForm::Roundabout; }
    bool isUnderpass() const noexcept { return form() == SnetRoadForm::Underpass; }
    bool isTrueTunnel() const noexcept { return form() == SnetRoadForm::Tunnel; }
    bool isJunctionConnector() const noexcept { return form() == SnetRoadForm::JunctionConnector; }
    bool isJunctionInternal() const noexcept { return (flags & 0x20u) != 0 || isJunctionConnector(); }
    bool isRestrictedLane() const noexcept { return form() == SnetRoadForm::RestrictedLane; }
    bool isUnderViaduct() const noexcept { return form() == SnetRoadForm::UnderViaduct; }
    bool isFreewayConnected() const noexcept { return (link_flags & 0x01u) != 0; }
    bool isFreewayOrFreewayRamp() const noexcept { return frc == 0 || isFreewayConnected(); }
    uint8_t departTangentCodeU() const noexcept { return static_cast<uint8_t>(reserved0 & 0xFFu); }
    uint8_t arriveTangentCodeV() const noexcept { return static_cast<uint8_t>((reserved0 >> 8) & 0xFFu); }
    static constexpr uint16_t packTangentCodes(uint8_t depart_u, uint8_t arrive_v) noexcept {
        return static_cast<uint16_t>(depart_u) | static_cast<uint16_t>(static_cast<uint16_t>(arrive_v) << 8);
    }
};
static_assert(sizeof(SnetLink) == 40);

struct SnetAdjEdge {
    uint32_t link_id = 0;
    uint32_t to_node = 0;
    uint8_t forward_se = 1;
    uint8_t pad[3]{};
};
static_assert(sizeof(SnetAdjEdge) == 12);

struct SnetPoint97 {
    int32_t x = 0;
    int32_t y = 0;
};
static_assert(sizeof(SnetPoint97) == 8);

struct SnetTimeDomain {
    uint16_t start_mmdd = 101;
    uint16_t end_mmdd = 1231;
    uint16_t start_hhmm = 0;
    uint16_t end_hhmm = 2400;
};
static_assert(sizeof(SnetTimeDomain) == 8);

struct SnetMultiNoTurn {
    uint32_t states[8]{};
    uint16_t td_ids[4]{};
    uint8_t length = 0;
    uint8_t days_mask = 0x7Fu;     // bit0=Sun ... bit6=Sat
    uint16_t vehicle_mask = 0;     // kAccessCar | kAccessBigBike | kAccessScooter
};
static_assert(sizeof(SnetMultiNoTurn) == 44);

struct SnetKeyIndexPair {
    uint32_t key = 0;
    uint32_t index = 0;
};
static_assert(sizeof(SnetKeyIndexPair) == 8);

struct SnetKey64IndexPair {
    uint64_t key = 0;
    uint32_t index = 0;
    uint32_t pad = 0;
};
static_assert(sizeof(SnetKey64IndexPair) == 16);

struct SnetLaneConn {
    uint32_t in_link_id = 0;
    uint32_t target_begin = 0;
    uint8_t target_count = 0;
    uint8_t start_lane = 0;
    uint8_t lane_count = 0;
    uint8_t pad = 0;
    uint8_t arrows[8]{};           // kLaneArrow* bits per lane
};
static_assert(sizeof(SnetLaneConn) == 20);

struct SnetLaneTemplate {
    uint8_t lane_count = 0;
    uint8_t pad = 0;
    uint16_t arrows[8]{};
};
static_assert(sizeof(SnetLaneTemplate) == 18);

struct SnetSignpost {
    uint32_t state_begin = 0;
    uint32_t state_count = 0;
    uint32_t exit_str_off = 0;
    uint32_t dest_str_off = 0;
    uint32_t board_style = 0;      // kBoard*
    uint32_t is_secondary = 0;
};
static_assert(sizeof(SnetSignpost) == 24);

struct SnetJunctionView {
    uint32_t link_begin = 0;
    uint32_t link_count = 0;
    uint32_t day_str_off = 0;      // image key
    uint32_t overlay_str_off = 0;
    uint32_t night_str_off = 0;    // night image key
    uint8_t kind = 0; // 0 = approach multi-link sequence, 1 = real-photo day/night pair
    uint8_t pad[3]{};
};
static_assert(sizeof(SnetJunctionView) == 24);

struct SnetMileage {
    uint32_t link_id = 0;
    float offset_from_u_m = 0.0f;
    uint16_t km_mark = 0;
    uint16_t pad = 0;
};
static_assert(sizeof(SnetMileage) == 12);

struct SnetTrafficTd {
    uint32_t link_id = 0;
    uint8_t forward_se = 1;
    uint8_t speed_kmh = 0;
    uint16_t start_mmdd = 101;
    uint16_t end_mmdd = 1231;
    uint16_t start_hhmm = 0;
    uint16_t end_hhmm = 2400;
    uint16_t weekday_mask = 0x7Fu;
};
static_assert(sizeof(SnetTrafficTd) == 16);

struct SnetOpenShoulderZone {
    uint32_t id = 0;
    uint32_t sched_begin = 0;
    uint32_t sched_count = 0;
    float length_m = 0.0f;
    uint16_t speed_limit_kmh = 60;
    uint16_t pad = 0;
};
static_assert(sizeof(SnetOpenShoulderZone) == 20);

struct SnetOpenShoulderSched {
    uint16_t start_mmdd = 101;
    uint16_t end_mmdd = 1231;
    uint16_t start_hhmm = 0;
    uint16_t end_hhmm = 2400;
    uint32_t weekday_flags = 0;
};
static_assert(sizeof(SnetOpenShoulderSched) == 12);

struct SnetRoadkill {
    uint32_t state = 0; // (link_id << 1) | (forward_se ? 0 : 1)
    uint32_t id = 0;
    float x = 0.0f;
    float y = 0.0f;
    float offset_m = 0.0f;
    uint32_t pad = 0;
};
static_assert(sizeof(SnetRoadkill) == 24);

struct SnetHighwayFacility {
    uint32_t state = 0; // (link_id << 1) | (forward_se ? 0 : 1)
    int32_t x = 0;
    int32_t y = 0;
    uint32_t name_str_off = 0;
    uint32_t code_str_off = 0;
    uint32_t pad = 0;
};
static_assert(sizeof(SnetHighwayFacility) == 24);

} // namespace shiori
