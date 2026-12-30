#pragma once
#include "ShioriMapCore/GeoProjection.hpp"
#include <cstdint>
#include <filesystem>
#include <mutex>
#include <string>
#include <string_view>
#include <vector>

struct sqlite3;
struct sqlite3_stmt;

namespace shiori {

struct AddressResult {
    std::string county;
    std::string town;
    std::string road;
    std::string doorplate;
    std::string full_address;
    Twd97Coord twd97{};
    Wgs84Coord wgs84{};
    uint32_t target_link_id = UINT32_MAX;
    bool has_target_link = false;
    std::string alley_token;
    uint8_t bind_quality = 255;
};

struct PoiResult {
    uint32_t poi_id = 0;
    std::string name;
    std::string branch_or_alias;
    std::string full_address;
    std::string phone;
    uint32_t kind_code = 0;
    double distance_m = 0.0;
    Twd97Coord twd97{};
    Wgs84Coord wgs84{};
    std::string addr_road_name;
    std::string addr_alley_token;
    uint32_t target_link_id = UINT32_MAX;
    bool has_target_link = false;
};

struct IntersectionResult {
    std::string county;
    std::string town;
    std::string road_a;
    std::string road_b;
    std::string description;
    Twd97Coord twd97{};
    Wgs84Coord wgs84{};
};

// Native SQLite 3 (FTS5 + R-Tree) offline search engine over read-only search.sqlite.
// Zero cold-start indexing overhead; dual read-only handles isolate 4Hz GPS lookups from interactive UI search.
class SqliteSearchEngine {
public:
    SqliteSearchEngine() = default;
    ~SqliteSearchEngine() { close(); }

    SqliteSearchEngine(const SqliteSearchEngine&) = delete;
    SqliteSearchEngine& operator=(const SqliteSearchEngine&) = delete;

    bool open(const std::filesystem::path& search_sqlite_path);
    void close() noexcept;

    bool isOpen() const noexcept { return search_db_ != nullptr; }
    uint32_t doorplateCount() const noexcept { return doorplate_count_; }
    uint32_t poiCount() const noexcept { return poi_count_; }

    static std::string normalizeTaiwanQuery(std::string_view input);

    // Interactive offline search
    std::vector<AddressResult> searchAddress(std::string_view query, size_t max_results = 20) const;
    std::vector<PoiResult> searchPoi(std::string_view keyword,
                                     Wgs84Coord center,
                                     double max_radius_m = 5000.0,
                                     size_t max_results = 30) const;
    std::vector<IntersectionResult> searchIntersection(std::string_view road_a,
                                                       std::string_view road_b,
                                                       std::string_view area_hint = "",
                                                       size_t max_results = 20) const;

    // Ultra-fast 4Hz live road-footer lookups (dedicated read-only handle)
    std::string findNearestDoorplateForLink(uint32_t link_id, double dist_along_link_m) const;
    std::string lookupAdminDistrict(double twd97_x, double twd97_y) const;

private:
    struct AdminItem {
        uint16_t id = 0;
        int16_t parent_id = -1;
        uint8_t level = 1;
        std::string name;
    };

    sqlite3* search_db_ = nullptr;
    sqlite3* track_db_ = nullptr;
    mutable std::mutex search_mutex_;
    mutable std::mutex track_mutex_;

    sqlite3_stmt* stmt_link_dp_ = nullptr;
    sqlite3_stmt* stmt_admin_rtree_ = nullptr;

    std::vector<AdminItem> admins_;
    uint32_t doorplate_count_ = 0;
    uint32_t poi_count_ = 0;
    bool dp_has_target_link_ = false;
    bool dp_has_bind_quality_ = false;
    bool poi_has_target_link_ = false;
};

} // namespace shiori
