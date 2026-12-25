#pragma once
#include "ShioriMapCore/GeoProjection.hpp"
#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace shiori {

class SnetRoadGraph;

// Shiori enforcement camera types (alerts.sqlite `camera_type`)
enum class CameraType : uint8_t {
    FixedSpeed = 1, MobileSpeed = 2, RedLight = 3, RedLightSpeed = 4,
    SectionStart = 5, SectionEnd = 6, AiEnforcement = 7
};

// Shiori AI enforcement tag bits (alerts.sqlite `enforcement_tags`)
enum EnforcementTag : uint32_t {
    kTagRedLight = 1u << 0, kTagSignViolation = 1u << 1, kTagPedestrianYield = 1u << 2,
    kTagDoubleWhiteLine = 1u << 3, kTagImproperTurn = 1u << 4, kTagScooterTwoStage = 1u << 5,
    kTagScooterBox = 1u << 6, kTagBoxJunction = 1u << 7, kTagIllegalUturn = 1u << 8,
    kTagNoise = 1u << 9, kTagDoubleYellowLine = 1u << 10, kTagChannelization = 1u << 11
};

CameraType parseCameraType(std::string_view key) noexcept;
std::string_view cameraTypeKey(CameraType t) noexcept;
uint32_t parseEnforcementTags(std::string_view csv) noexcept;

struct SpeedCameraRecord {
    int32_t camera_id = 0;
    double x = 0.0;
    double y = 0.0;
    Wgs84Coord wgs84{};
    Wgs84Coord display_wgs84{};
    double heading_deg = 0.0;
    uint8_t speed_limit_kmh = 0;
    uint16_t section_length_m = 0;
    CameraType camera_type = CameraType::FixedSpeed;
    uint32_t global_link_id = 0;
    bool forward_se = true;
    uint16_t dist_along_link_m = 0;
    int32_t paired_camera_id = 0;
    std::string road_name;
    uint32_t enforcement_tags = 0;
    uint8_t enforcement_tag_count = 0;
    std::string enforcement_label;

    bool isSection() const noexcept { return camera_type == CameraType::SectionStart || camera_type == CameraType::SectionEnd; }
};

struct ApproachingCameraAlert {
    SpeedCameraRecord camera;
    double distance_m = 0.0;
    double bearing_to_camera_deg = 0.0;
    bool is_overspeed = false;
    double overspeed_kmh = 0.0;
};

struct VirtualGatePassEvent {
    int32_t camera_id = 0;
    Wgs84Coord camera_location{};
    Wgs84Coord crossing_point{};
    double timestamp_sec = 0.0;
    double pass_speed_kmh = 0.0;
    uint8_t speed_limit_kmh = 0;
    double speed_delta_kmh = 0.0;
    double lateral_offset_m = 0.0;
    CameraType camera_type = CameraType::FixedSpeed;
    uint16_t section_length_m = 0;
};

struct SectionSpeedCorridor {
    int32_t start_camera_id = 0;
    uint8_t speed_limit_kmh = 0;
    uint16_t length_m = 0;
    int32_t min_x = 0, min_y = 0, max_x = 0, max_y = 0;
    std::vector<Twd97Coord> polyline;
};

// Projection of the vehicle onto an active section-speed zone corridor polyline (start gate -> end gate).
struct SectionCorridorFix {
    bool found = false;
    double lateral_m = 0.0;            // perpendicular distance from the corridor centreline
    double along_m = 0.0;              // distance travelled along the corridor from the start gate
    double remaining_m = 0.0;          // distance left along the corridor to the end gate
    double corridor_heading_deg = 0.0; // corridor travel direction at the projected point
};

struct CctvStation {
    std::string name;
    Wgs84Coord wgs84{};
    Twd97Coord twd97{};
    std::string stream_id;
    int32_t mileage_m = 0;
    bool is_exit = false;
};

// Standalone hot-updatable alert & enforcement engine backed by alerts.sqlite (< 2 MB).
// Supports independent updates from routing.snet: if network_epoch differs, automatically
// re-binds camera coordinates + headings onto the active road graph on mount!
class SqliteAlertEngine {
public:
    bool open(const std::filesystem::path& alerts_sqlite_path, const SnetRoadGraph* road_graph = nullptr);
    void close() noexcept;

    bool isOpen() const noexcept { return loaded_; }
    size_t cameraCount() const noexcept { return cameras_.size(); }
    size_t displayCameraCount() const noexcept { return display_cameras_.size(); }
    size_t sectionCorridorCount() const noexcept { return section_corridors_.size(); }
    size_t cctvCount() const noexcept { return cctv_stations_.size(); }
    const std::string& alertsEpoch() const noexcept { return alerts_epoch_; }

    const std::vector<SpeedCameraRecord>& allCameras() const noexcept { return cameras_; }
    const std::vector<SpeedCameraRecord>& allDisplayCameras() const noexcept { return display_cameras_; }
    const std::vector<SectionSpeedCorridor>& sectionCorridors() const noexcept { return section_corridors_; }

    std::optional<SpeedCameraRecord> findCameraById(int32_t camera_id) const noexcept;
    std::optional<SpeedCameraRecord> findDisplayCameraById(int32_t camera_id) const noexcept;
    std::vector<SpeedCameraRecord> collectCamerasInTwd97Box(const Twd97Box& box) const;
    std::vector<SpeedCameraRecord> collectDisplayCamerasInTwd97Box(const Twd97Box& box) const;

    // Free-drive directional cone fallback
    std::vector<ApproachingCameraAlert> findApproaching(Wgs84Coord pos,
                                                        double heading_deg,
                                                        double current_speed_kmh,
                                                        double lookahead_m = 850.0) const;

    // Strictly road-link & direction-bound approaching cameras along an active route
    std::vector<ApproachingCameraAlert> findCamerasAlongRoute(
        const SnetRoadGraph& graph,
        uint32_t current_link_id,
        bool current_forward_se,
        double fraction_along_link,
        const std::vector<uint32_t>& route_links,
        size_t start_route_idx,
        double speed_kmh,
        double lookahead_m = 850.0) const;

    // Strictly road-link, lane-class & direction-bound cameras along the current corridor in Cruise mode
    std::vector<ApproachingCameraAlert> findCamerasAlongRoadCorridor(
        const SnetRoadGraph& graph,
        uint32_t start_link_id,
        bool start_forward_se,
        double fraction_along_link,
        double speed_kmh,
        double lookahead_m = 850.0) const;

    // Exact TripBlackBox Virtual Gate crossing detection
    std::vector<VirtualGatePassEvent> detectVirtualGateCrossings(
        Wgs84Coord prev_pos, double prev_time_sec, double prev_speed_kmh,
        Wgs84Coord curr_pos, double curr_time_sec, double curr_speed_kmh,
        double gate_half_width_m = 35.0) const;

    std::vector<CctvStation> findNearbyCctv(Wgs84Coord center, double radius_m = 2000.0) const;

    // Projects `pos` onto the section-speed corridor that starts at `start_camera_id` (found=false if no corridor).
    SectionCorridorFix locateOnSectionCorridor(int32_t start_camera_id, Wgs84Coord pos) const;

private:
    struct StateCameraBinding {
        uint32_t cam_idx = 0;
        uint16_t dist_along_link_m = 0;
    };

    void deduplicateApproachingAlerts(std::vector<ApproachingCameraAlert>& out) const;

    std::vector<SpeedCameraRecord> cameras_;
    std::unordered_map<int32_t, size_t> id_to_idx_;
    std::unordered_map<uint32_t, std::vector<StateCameraBinding>> cameras_by_state_;
    std::unordered_map<int64_t, std::vector<uint32_t>> camera_grid_;
    // Map-display camera list where multi-direction AI enforcement cameras at the same
    // intersection are merged into a single centroid icon (directional `cameras_` stays untouched).
    std::vector<SpeedCameraRecord> display_cameras_;
    std::unordered_map<int64_t, std::vector<uint32_t>> display_camera_grid_;
    std::unordered_map<int32_t, size_t> camera_id_to_display_idx_;
    std::vector<SectionSpeedCorridor> section_corridors_;
    std::vector<CctvStation> cctv_stations_;
    std::string alerts_epoch_;
    bool loaded_ = false;
};

} // namespace shiori
