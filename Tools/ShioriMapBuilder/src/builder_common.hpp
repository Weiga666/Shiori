#pragma once
#include "ShioriMapCore/GeoProjection.hpp"
#include "ShioriMapCore/SnetFormat.hpp"
#include <sqlite3.h>
#include <cstdint>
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

bool buildRoutingSnet(sqlite3* master_db, const std::filesystem::path& out_snet, BuildStats& stats);
bool buildSearchAndAlertsSqlite(sqlite3* master_db,
                                const std::filesystem::path& out_search,
                                const std::filesystem::path& out_alerts,
                                bool do_search,
                                bool do_alerts,
                                BuildStats& stats);
bool buildBasemapPMTiles(sqlite3* master_db, const std::filesystem::path& out_pmtiles, BuildStats& stats);

} // namespace shiori_builder
