#pragma once
#include "ShioriMapCore/GeoProjection.hpp"
#include "ShioriMapCore/SnetFormat.hpp"
#include <sqlite3.h>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <string>
#include <vector>

namespace shiori_builder {

struct BuildStats {
    uint64_t nodes = 0;
    uint64_t links = 0;
    uint64_t doorplates = 0;
    uint64_t pois = 0;
    uint64_t cameras = 0;
    uint64_t cctv = 0;
    uint64_t tiles = 0;
    uint64_t traffic_corridors = 0;
    std::string network_epoch = "20261217-base";
};

inline std::string colText(sqlite3_stmt* st, int idx) {
    const unsigned char* p = sqlite3_column_text(st, idx);
    const int n = sqlite3_column_bytes(st, idx);
    return (p && n > 0) ? std::string(reinterpret_cast<const char*>(p), static_cast<size_t>(n)) : std::string{};
}

// Skip GeoPackage GPB header and return offset to standard WKB byte-order byte
inline size_t skipGpkgHeader(const uint8_t* blob, size_t len) noexcept {
    if (!blob || len < 8) return 0;
    if (blob[0] == 'G' && blob[1] == 'P') {
        const uint8_t env = (blob[3] >> 1) & 0x07u;
        size_t hdr = 8;
        if (env == 1) hdr += 32;
        else if (env == 2 || env == 3) hdr += 48;
        else if (env == 4) hdr += 64;
        return (hdr <= len) ? hdr : len;
    }
    return 0;
}

inline bool decodeGpkgPoint(const uint8_t* blob, size_t len, double& out_lon, double& out_lat) noexcept {
    const size_t pos = skipGpkgHeader(blob, len);
    if (pos + 21 > len) return false;
    uint32_t wtype = 0;
    std::memcpy(&wtype, blob + pos + 1, 4);
    if (wtype != 1u) return false;
    std::memcpy(&out_lon, blob + pos + 5, 8);
    std::memcpy(&out_lat, blob + pos + 13, 8);
    return true;
}

inline bool decodeGpkgLineString(const uint8_t* blob, size_t len, std::vector<shiori::Wgs84Coord>& out) {
    out.clear();
    const size_t pos = skipGpkgHeader(blob, len);
    if (pos + 9 > len) return false;
    uint32_t wtype = 0, npts = 0;
    std::memcpy(&wtype, blob + pos + 1, 4);
    std::memcpy(&npts, blob + pos + 5, 4);
    if (wtype != 2u || pos + 9 + static_cast<size_t>(npts) * 16u > len) return false;
    out.reserve(npts);
    for (uint32_t i = 0; i < npts; ++i) {
        double lon = 0, lat = 0;
        std::memcpy(&lon, blob + pos + 9 + static_cast<size_t>(i) * 16u, 8);
        std::memcpy(&lat, blob + pos + 9 + static_cast<size_t>(i) * 16u + 8u, 8);
        out.push_back({lon, lat});
    }
    return !out.empty();
}

// Decode Polygon or MultiPolygon GPB/WKB into list of polygons (each polygon = list of rings, ring[0]=outer)
inline bool decodeGpkgPolygons(const uint8_t* blob, size_t len,
                               std::vector<std::vector<std::vector<shiori::Wgs84Coord>>>& out) {
    out.clear();
    size_t pos = skipGpkgHeader(blob, len);
    if (pos + 5 > len) return false;

    auto readPoly = [&](size_t& p) -> bool {
        if (p + 9 > len) return false;
        p += 1; // byte order
        uint32_t wt = 0, nr = 0;
        std::memcpy(&wt, blob + p, 4); p += 4;
        if (wt != 3u) return false;
        std::memcpy(&nr, blob + p, 4); p += 4;
        std::vector<std::vector<shiori::Wgs84Coord>> poly;
        poly.reserve(nr);
        for (uint32_t r = 0; r < nr; ++r) {
            if (p + 4 > len) return false;
            uint32_t np = 0;
            std::memcpy(&np, blob + p, 4); p += 4;
            if (p + static_cast<size_t>(np) * 16u > len) return false;
            std::vector<shiori::Wgs84Coord> ring;
            ring.reserve(np);
            for (uint32_t k = 0; k < np; ++k) {
                double lon = 0, lat = 0;
                std::memcpy(&lon, blob + p + static_cast<size_t>(k) * 16u, 8);
                std::memcpy(&lat, blob + p + static_cast<size_t>(k) * 16u + 8u, 8);
                ring.push_back({lon, lat});
            }
            p += static_cast<size_t>(np) * 16u;
            if (ring.size() >= 3) poly.push_back(std::move(ring));
        }
        if (!poly.empty()) out.push_back(std::move(poly));
        return true;
    };

    uint32_t root_t = 0;
    std::memcpy(&root_t, blob + pos + 1, 4);
    if (root_t == 3u) return readPoly(pos);
    if (root_t == 6u && pos + 9 <= len) {
        pos += 5;
        uint32_t np = 0;
        std::memcpy(&np, blob + pos, 4); pos += 4;
        out.reserve(np);
        for (uint32_t i = 0; i < np; ++i) {
            if (!readPoly(pos)) break;
        }
        return !out.empty();
    }
    return false;
}

// ============================================================================
// ShioriMaster.gpkg (schema v2) readable vocabulary -> compact SNET values
// ============================================================================
inline uint8_t roadClassFromText(const std::string& s) noexcept {
    static const std::pair<const char*, uint8_t> kMap[] = {
        {"freeway", 0}, {"expressway", 1}, {"highway", 2}, {"arterial", 3}, {"major_road", 4}, {"minor_road", 5},
        {"collector", 6}, {"local", 7}, {"alley", 8}, {"lane", 9}, {"track", 10},
    };
    for (const auto& [k, v] : kMap) if (s == k) return v;
    return 7;
}

inline uint8_t roadFormFromText(const std::string& s) noexcept {
    using F = shiori::SnetRoadForm;
    static const std::pair<const char*, F> kMap[] = {
        {"normal", F::Normal}, {"roundabout", F::Roundabout}, {"junction_connector", F::JunctionConnector},
        {"fast_lane", F::FastLane}, {"slow_lane", F::SlowLane}, {"lane_connector", F::LaneConnector},
        {"frontage_road", F::FrontageRoad}, {"turn_bay", F::TurnBay}, {"divided_road", F::DividedRoad},
        {"under_viaduct", F::UnderViaduct}, {"arterial_viaduct", F::ArterialViaduct}, {"freeway_viaduct", F::FreewayViaduct},
        {"expressway_viaduct", F::ExpresswayViaduct}, {"overpass", F::Overpass}, {"bridge", F::Bridge},
        {"small_bridge", F::SmallBridge}, {"tunnel", F::Tunnel}, {"underpass", F::Underpass},
        {"underpass_surface", F::UnderpassSurface}, {"freeway_ramp", F::FreewayRamp},
        {"system_interchange_ramp", F::SystemInterchangeRamp}, {"interchange_ramp", F::InterchangeRamp},
        {"service_area", F::ServiceArea}, {"mountain_road", F::MountainRoad}, {"rural_track", F::RuralTrack},
        {"restricted_lane", F::RestrictedLane}, {"mixed_road", F::MixedRoad}, {"port_industrial_road", F::PortIndustrialRoad},
    };
    for (const auto& [k, v] : kMap) if (s == k) return static_cast<uint8_t>(v);
    return static_cast<uint8_t>(F::Normal);
}

// "+12,-34" -> states ((id << 1) | (backward ? 1 : 0)); unsigned entries are treated as forward
inline std::vector<uint32_t> parseLinkPath(const std::string& s) {
    std::vector<uint32_t> out;
    size_t pos = 0;
    while (pos < s.size()) {
        size_t end = s.find(',', pos);
        if (end == std::string::npos) end = s.size();
        std::string tok = s.substr(pos, end - pos);
        bool backward = false;
        if (!tok.empty() && (tok[0] == '+' || tok[0] == '-')) {
            backward = (tok[0] == '-');
            tok.erase(0, 1);
        }
        if (!tok.empty()) {
            const uint32_t id = static_cast<uint32_t>(std::strtoul(tok.c_str(), nullptr, 10));
            out.push_back((id << 1) | (backward ? 1u : 0u));
        }
        pos = end + 1;
    }
    return out;
}

// "all" | "sun,mon,..." -> bit0=Sun..bit6=Sat
inline uint8_t daysMaskFromText(const std::string& s) noexcept {
    if (s.empty() || s == "all") return 0x7Fu;
    static const char* kDays[7] = {"sun", "mon", "tue", "wed", "thu", "fri", "sat"};
    uint8_t m = 0;
    for (int i = 0; i < 7; ++i) {
        if (s.find(kDays[i]) != std::string::npos) m |= static_cast<uint8_t>(1u << i);
    }
    return m ? m : 0x7Fu;
}

// "MM-DD" -> MMDD, "HH:MM" -> HHMM
inline uint16_t mmddFromText(const std::string& s) noexcept {
    unsigned a = 0, b = 0;
    if (std::sscanf(s.c_str(), "%u-%u", &a, &b) == 2) return static_cast<uint16_t>(a * 100u + b);
    return 101u;
}
inline uint16_t hhmmFromText(const std::string& s) noexcept {
    unsigned a = 0, b = 0;
    if (std::sscanf(s.c_str(), "%u:%u", &a, &b) == 2) return static_cast<uint16_t>(a * 100u + b);
    return 0u;
}

// "L|SR|S" -> per-lane kLaneArrow* bits
inline std::vector<uint8_t> laneArrowsFromText(const std::string& s) {
    std::vector<uint8_t> out;
    uint8_t cur = 0;
    for (char ch : s) {
        switch (ch) {
            case 'L': cur |= shiori::kLaneArrowLeft; break;
            case 'S': cur |= shiori::kLaneArrowStraight; break;
            case 'R': cur |= shiori::kLaneArrowRight; break;
            case 'U': cur |= shiori::kLaneArrowUTurn; break;
            case '|': out.push_back(cur); cur = 0; break;
            default: break;
        }
    }
    if (!s.empty()) out.push_back(cur);
    return out;
}

bool buildRoutingSnet(sqlite3* master_db, const std::filesystem::path& out_snet, BuildStats& stats);
bool buildSearchAndAlertsSqlite(sqlite3* master_db,
                                const std::filesystem::path& out_search,
                                const std::filesystem::path& out_alerts,
                                bool do_search,
                                bool do_alerts,
                                BuildStats& stats);
bool buildBasemapPMTiles(sqlite3* master_db, const std::filesystem::path& out_pmtiles, BuildStats& stats);

} // namespace shiori_builder
