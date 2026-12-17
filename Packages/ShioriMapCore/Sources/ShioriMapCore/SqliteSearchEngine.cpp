#include "ShioriMapCore/SqliteSearchEngine.hpp"
#include <sqlite3.h>
#include <algorithm>
#include <cmath>
#include <cstring>

namespace shiori {

namespace {

void replaceAllUtf8(std::string& s, std::string_view from, std::string_view to) {
    if (from.empty()) return;
    size_t pos = 0;
    while ((pos = s.find(from, pos)) != std::string::npos) {
        s.replace(pos, from.size(), to);
        pos += to.size();
    }
}

std::string colText(sqlite3_stmt* st, int idx) {
    const unsigned char* p = sqlite3_column_text(st, idx);
    const int n = sqlite3_column_bytes(st, idx);
    return (p && n > 0) ? std::string(reinterpret_cast<const char*>(p), static_cast<size_t>(n)) : std::string{};
}

// Point-in-polygon over compact WKB Polygon (or MultiPolygon) stored in admin_polygons
bool pointInWkbGeometry(const uint8_t* blob, size_t len, double lon, double lat) noexcept {
    if (!blob || len < 9) return false;
    size_t pos = 0;
    // Skip optional GPB header if present ('G','P')
    if (len >= 8 && blob[0] == 'G' && blob[1] == 'P') {
        const uint8_t flags = blob[3];
        const uint8_t env = (flags >> 1) & 0x07u;
        size_t hdr = 8;
        if (env == 1) hdr += 32;
        else if (env == 2 || env == 3) hdr += 48;
        else if (env == 4) hdr += 64;
        if (hdr + 5 > len) return false;
        pos = hdr;
    }

    auto testPolygon = [&](size_t& p) -> bool {
        if (p + 9 > len) return false;
        p += 1; // byte order
        uint32_t wtype = 0, nrings = 0;
        std::memcpy(&wtype, blob + p, 4); p += 4;
        if (wtype != 3u) return false;
        std::memcpy(&nrings, blob + p, 4); p += 4;
        bool inside = false;
        for (uint32_t r = 0; r < nrings; ++r) {
            if (p + 4 > len) return false;
            uint32_t npts = 0;
            std::memcpy(&npts, blob + p, 4); p += 4;
            if (p + static_cast<size_t>(npts) * 16u > len) return false;
            if (npts >= 3) {
                bool ring_in = false;
                double xj = 0, yj = 0;
                std::memcpy(&xj, blob + p + static_cast<size_t>(npts - 1) * 16u, 8);
                std::memcpy(&yj, blob + p + static_cast<size_t>(npts - 1) * 16u + 8u, 8);
                for (uint32_t k = 0; k < npts; ++k) {
                    double xi = 0, yi = 0;
                    std::memcpy(&xi, blob + p + static_cast<size_t>(k) * 16u, 8);
                    std::memcpy(&yi, blob + p + static_cast<size_t>(k) * 16u + 8u, 8);
                    if (((yi > lat) != (yj > lat)) &&
                        (lon < (xj - xi) * (lat - yi) / ((yj - yi) + 1e-15) + xi)) {
                        ring_in = !ring_in;
                    }
                    xj = xi;
                    yj = yi;
                }
                if (ring_in) inside = !inside;
            }
            p += static_cast<size_t>(npts) * 16u;
        }
        return inside;
    };

    if (pos + 5 > len) return false;
    uint32_t root_type = 0;
    std::memcpy(&root_type, blob + pos + 1, 4);
    if (root_type == 3u) {
        return testPolygon(pos);
    }
    if (root_type == 6u && pos + 9 <= len) {
        pos += 5;
        uint32_t npolys = 0;
        std::memcpy(&npolys, blob + pos, 4); pos += 4;
        for (uint32_t i = 0; i < npolys; ++i) {
            if (testPolygon(pos)) return true;
        }
    }
    return false;
}

sqlite3* openReadOnlyDb(const std::filesystem::path& path) {
    sqlite3* db = nullptr;
    const std::string utf8 = path.string();
    const int flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX;
    if (sqlite3_open_v2(utf8.c_str(), &db, flags, nullptr) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        return nullptr;
    }
    sqlite3_exec(db, "PRAGMA query_only = ON; PRAGMA mmap_size = 134217728; PRAGMA cache_size = -16384;",
                 nullptr, nullptr, nullptr);
    return db;
}

} // namespace

std::string SqliteSearchEngine::normalizeTaiwanQuery(std::string_view input) {
    std::string out;
    out.reserve(input.size());

    for (size_t i = 0; i < input.size();) {
        const uint8_t b0 = static_cast<uint8_t>(input[i]);
        if (b0 == ' ' || b0 == '\t' || b0 == '\r' || b0 == '\n') {
            ++i;
            continue;
        }
        // UTF-8 "臺" -> "台"
        if (i + 2 < input.size() && b0 == 0xE8 &&
            static_cast<uint8_t>(input[i + 1]) == 0x87 &&
            static_cast<uint8_t>(input[i + 2]) == 0xBA) {
            out.append("\xE5\x8F\xB0");
            i += 3;
            continue;
        }
        // Fullwidth ASCII -> Halfwidth ASCII
        if (i + 2 < input.size() && b0 == 0xEF) {
            const uint8_t b1 = static_cast<uint8_t>(input[i + 1]);
            const uint8_t b2 = static_cast<uint8_t>(input[i + 2]);
            if (b1 == 0xBC && b2 >= 0x81 && b2 <= 0xBF) {
                out.push_back(static_cast<char>(b2 - 0x60));
                i += 3;
                continue;
            }
            if (b1 == 0xBD && b2 >= 0x80 && b2 <= 0x9E) {
                out.push_back(static_cast<char>(b2 - 0x20));
                i += 3;
                continue;
            }
        }
        out.push_back(static_cast<char>(b0));
        ++i;
    }

    static constexpr const char* kArabicSec[9] = {
        "1\xE6\xAE\xB5", "2\xE6\xAE\xB5", "3\xE6\xAE\xB5",
        "4\xE6\xAE\xB5", "5\xE6\xAE\xB5", "6\xE6\xAE\xB5",
        "7\xE6\xAE\xB5", "8\xE6\xAE\xB5", "9\xE6\xAE\xB5"
    };
    static constexpr const char* kChineseSec[9] = {
        "\xE4\xB8\x80\xE6\xAE\xB5", "\xE4\xBA\x8C\xE6\xAE\xB5", "\xE4\xB8\x89\xE6\xAE\xB5",
        "\xE5\x9B\x9B\xE6\xAE\xB5", "\xE4\xBA\x94\xE6\xAE\xB5", "\xE5\x85\xAD\xE6\xAE\xB5",
        "\xE4\xB8\x83\xE6\xAE\xB5", "\xE5\x85\xAB\xE6\xAE\xB5", "\xE4\xB9\x9D\xE6\xAE\xB5"
    };
    for (int k = 0; k < 9; ++k) {
        replaceAllUtf8(out, kArabicSec[k], kChineseSec[k]);
    }
    for (size_t pos = 1; pos + 4 < out.size(); ++pos) {
        if (out[pos] == '-' &&
            out[pos - 1] >= '0' && out[pos - 1] <= '9' &&
            out[pos + 1] >= '0' && out[pos + 1] <= '9') {
            out.replace(pos, 1, "\xE4\xB9\x8B"); // "之"
        }
    }

    static constexpr std::string_view kHao = "\xE8\x99\x9F";
    static constexpr std::string_view kHaoZhi = "\xE8\x99\x9F\xE4\xB9\x8B";
    const size_t hz_pos = out.find(kHaoZhi);
    if (hz_pos != std::string::npos) {
        size_t d_end = hz_pos + kHaoZhi.size();
        while (d_end < out.size() && out[d_end] >= '0' && out[d_end] <= '9') ++d_end;
        if (d_end > hz_pos + kHaoZhi.size()) {
            const std::string sub = out.substr(hz_pos + kHaoZhi.size(), d_end - (hz_pos + kHaoZhi.size()));
            out.replace(hz_pos, d_end - hz_pos, std::string("\xE4\xB9\x8B") + sub + std::string(kHao));
        }
    }
    const size_t hao_pos = out.find(kHao);
    if (hao_pos != std::string::npos && hao_pos + kHao.size() < out.size()) {
        const std::string tail = out.substr(hao_pos + kHao.size());
        if (tail.find("\xE6\xA8\x93") != std::string::npos ||
            tail.find("\xE5\xAE\xA4") != std::string::npos ||
            tail.find('F') != std::string::npos ||
            tail.find('f') != std::string::npos ||
            tail.find('B') != std::string::npos) {
            out.erase(hao_pos + kHao.size());
        }
    }
    return out;
}

bool SqliteSearchEngine::open(const std::filesystem::path& search_sqlite_path) {
    close();
    search_db_ = openReadOnlyDb(search_sqlite_path);
    track_db_ = openReadOnlyDb(search_sqlite_path);
    if (!search_db_ || !track_db_) {
        close();
        return false;
    }

    // Load cached counts and small admin region hierarchy (~400 rows)
    sqlite3_stmt* st = nullptr;
    if (sqlite3_prepare_v2(search_db_, "SELECT key, value FROM meta_stats;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const std::string k = colText(st, 0);
            const uint32_t v = static_cast<uint32_t>(sqlite3_column_int64(st, 1));
            if (k == "doorplates") doorplate_count_ = v;
            else if (k == "pois") poi_count_ = v;
        }
        sqlite3_finalize(st);
    }

    if (sqlite3_prepare_v2(search_db_, "SELECT admin_id, parent_id, level, name FROM admin_regions ORDER BY admin_id;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            AdminItem it;
            it.id = static_cast<uint16_t>(sqlite3_column_int(st, 0));
            it.parent_id = static_cast<int16_t>(sqlite3_column_int(st, 1));
            it.level = static_cast<uint8_t>(sqlite3_column_int(st, 2));
            it.name = colText(st, 3);
            admins_.push_back(std::move(it));
        }
        sqlite3_finalize(st);
    }

    // Pre-prepare hot 4Hz statements on dedicated track_db_ handle
    sqlite3_prepare_v2(
        track_db_,
        "SELECT d.doorplate, ld.dist_along_link_m FROM link_doorplates ld "
        "JOIN doorplates d ON d.addr_id = ld.addr_id "
        "WHERE ld.link_id = ? "
        "ORDER BY ABS(ld.dist_along_link_m - ?) LIMIT 1;",
        -1, &stmt_link_dp_, nullptr);

    sqlite3_prepare_v2(
        track_db_,
        "SELECT p.district_name, p.wkb FROM admin_poly_rtree r "
        "JOIN admin_polygons p ON p.poly_id = r.id "
        "WHERE r.min_x <= ? AND r.max_x >= ? AND r.min_y <= ? AND r.max_y >= ? "
        "AND (r.max_x - r.min_x) < 1.5 AND (r.max_y - r.min_y) < 1.5 "
        "ORDER BY ((r.max_x - r.min_x) * (r.max_y - r.min_y)) ASC;",
        -1, &stmt_admin_rtree_, nullptr);

    return true;
}

void SqliteSearchEngine::close() noexcept {
    {
        std::lock_guard<std::mutex> lk(track_mutex_);
        if (stmt_link_dp_) { sqlite3_finalize(stmt_link_dp_); stmt_link_dp_ = nullptr; }
        if (stmt_admin_rtree_) { sqlite3_finalize(stmt_admin_rtree_); stmt_admin_rtree_ = nullptr; }
        if (track_db_) { sqlite3_close(track_db_); track_db_ = nullptr; }
    }
    {
        std::lock_guard<std::mutex> lk(search_mutex_);
        if (search_db_) { sqlite3_close(search_db_); search_db_ = nullptr; }
    }
    admins_.clear();
    doorplate_count_ = 0;
    poi_count_ = 0;
}

std::string SqliteSearchEngine::findNearestDoorplateForLink(uint32_t link_id, double dist_along_link_m) const {
    if (!track_db_ || !stmt_link_dp_) return {};
    std::lock_guard<std::mutex> lk(track_mutex_);
    sqlite3_reset(stmt_link_dp_);
    sqlite3_clear_bindings(stmt_link_dp_);
    sqlite3_bind_int64(stmt_link_dp_, 1, static_cast<sqlite3_int64>(link_id));
    sqlite3_bind_int(stmt_link_dp_, 2, static_cast<int>(std::llround(dist_along_link_m)));
    std::string out;
    if (sqlite3_step(stmt_link_dp_) == SQLITE_ROW) {
        out = colText(stmt_link_dp_, 0);
    }
    sqlite3_reset(stmt_link_dp_);
    return out;
}

std::string SqliteSearchEngine::lookupAdminDistrict(double twd97_x, double twd97_y) const {
    if (!track_db_ || !stmt_admin_rtree_) return {};
    const Wgs84Coord ll = GeoProjection::twd97ToWgs84(twd97_x, twd97_y);
    std::lock_guard<std::mutex> lk(track_mutex_);
    sqlite3_reset(stmt_admin_rtree_);
    sqlite3_clear_bindings(stmt_admin_rtree_);
    sqlite3_bind_double(stmt_admin_rtree_, 1, ll.lon);
    sqlite3_bind_double(stmt_admin_rtree_, 2, ll.lon);
    sqlite3_bind_double(stmt_admin_rtree_, 3, ll.lat);
    sqlite3_bind_double(stmt_admin_rtree_, 4, ll.lat);

    std::string hit;
    while (sqlite3_step(stmt_admin_rtree_) == SQLITE_ROW) {
        const auto* blob = static_cast<const uint8_t*>(sqlite3_column_blob(stmt_admin_rtree_, 1));
        const int nbytes = sqlite3_column_bytes(stmt_admin_rtree_, 1);
        if (blob && nbytes > 0 && pointInWkbGeometry(blob, static_cast<size_t>(nbytes), ll.lon, ll.lat)) {
            hit = colText(stmt_admin_rtree_, 0);
            break;
        }
    }
    sqlite3_reset(stmt_admin_rtree_);
    return hit;
}

std::vector<AddressResult> SqliteSearchEngine::searchAddress(std::string_view query, size_t max_results) const {
    std::vector<AddressResult> results;
    if (!search_db_ || query.empty() || max_results == 0) return results;

    std::string rem = normalizeTaiwanQuery(query);
    if (rem.empty()) return results;

    std::string county_filter;
    std::string town_filter;
    int matched_county_id = -1;

    for (const auto& ad : admins_) {
        if (ad.level == 1 && !ad.name.empty() && rem.rfind(ad.name, 0) == 0) {
            county_filter = ad.name;
            matched_county_id = ad.id;
            rem.erase(0, ad.name.size());
            break;
        }
    }
    for (const auto& ad : admins_) {
        if (ad.level != 2 || ad.name.empty()) continue;
        if (matched_county_id >= 0 && ad.parent_id != matched_county_id) continue;
        if (rem.rfind(ad.name, 0) == 0) {
            town_filter = ad.name;
            if (county_filter.empty() && ad.parent_id >= 0) {
                for (const auto& c : admins_) {
                    if (c.id == ad.parent_id) { county_filter = c.name; break; }
                }
            }
            rem.erase(0, ad.name.size());
            break;
        }
    }

    // Split road prefix vs trailing doorplate digits (e.g. "信義路五段7號" or "信義路五段7")
    std::string road_part = rem;
    std::string dp_part;
    // Locate first ASCII digit that isn't part of a numbered highway/alley prefix
    for (size_t i = 0; i < rem.size(); ++i) {
        if (rem[i] >= '0' && rem[i] <= '9') {
            // Check if preceded by road suffix (路/街/道/段/村/里)
            if (i >= 3) {
                road_part = rem.substr(0, i);
                dp_part = rem.substr(i);
                break;
            }
        }
    }
    if (!dp_part.empty() && dp_part.back() >= '0' && dp_part.back() <= '9') {
        dp_part.append("\xE8\x99\x9F"); // "號"
    }

    std::lock_guard<std::mutex> lk(search_mutex_);

    // Pass 1: Fast indexed lookup on (road_name, doorplate) or road_catalog
    if (!road_part.empty() && !dp_part.empty()) {
        const char* sql =
            "SELECT county, town, road_name, doorplate, full_address, lon, lat "
            "FROM doorplates "
            "WHERE road_name = ? AND doorplate >= ? AND doorplate < ? "
            "AND (? = '' OR county = ?) AND (? = '' OR town = ?) "
            "ORDER BY (doorplate = ?) DESC, LENGTH(doorplate) ASC LIMIT ?;";
        sqlite3_stmt* st = nullptr;
        if (sqlite3_prepare_v2(search_db_, sql, -1, &st, nullptr) == SQLITE_OK) {
            const std::string dp_hi = dp_part + "\xFF";
            sqlite3_bind_text(st, 1, road_part.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 2, dp_part.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 3, dp_hi.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 4, county_filter.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 5, county_filter.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 6, town_filter.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 7, town_filter.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 8, dp_part.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_int(st, 9, static_cast<int>(max_results));
            while (sqlite3_step(st) == SQLITE_ROW) {
                AddressResult ar;
                ar.county = colText(st, 0);
                ar.town = colText(st, 1);
                ar.road = colText(st, 2);
                ar.doorplate = colText(st, 3);
                ar.full_address = colText(st, 4);
                ar.wgs84 = {sqlite3_column_double(st, 5), sqlite3_column_double(st, 6)};
                ar.twd97 = GeoProjection::wgs84ToTwd97(ar.wgs84.lon, ar.wgs84.lat);
                results.push_back(std::move(ar));
            }
            sqlite3_finalize(st);
        }
    }

    // Pass 2: Road-level match via lightweight road_catalog (70k roads, < 1ms)
    if (results.size() < max_results && !road_part.empty()) {
        const char* sql =
            "SELECT county, town, road_name, lon, lat FROM road_catalog "
            "WHERE road_name LIKE ? AND (? = '' OR county = ?) AND (? = '' OR town = ?) "
            "ORDER BY (road_name = ?) DESC, LENGTH(road_name) ASC LIMIT ?;";
        sqlite3_stmt* st = nullptr;
        if (sqlite3_prepare_v2(search_db_, sql, -1, &st, nullptr) == SQLITE_OK) {
            const std::string pat = "%" + road_part + "%";
            sqlite3_bind_text(st, 1, pat.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 2, county_filter.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 3, county_filter.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 4, town_filter.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 5, town_filter.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 6, road_part.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_int(st, 7, static_cast<int>(max_results - results.size()));
            while (sqlite3_step(st) == SQLITE_ROW) {
                AddressResult ar;
                ar.county = colText(st, 0);
                ar.town = colText(st, 1);
                ar.road = colText(st, 2);
                ar.full_address = ar.county + ar.town + ar.road;
                ar.wgs84 = {sqlite3_column_double(st, 3), sqlite3_column_double(st, 4)};
                ar.twd97 = GeoProjection::wgs84ToTwd97(ar.wgs84.lon, ar.wgs84.lat);
                results.push_back(std::move(ar));
            }
            sqlite3_finalize(st);
        }
    }

    // Pass 3: Full-address prefix fallback for complex lane/alley queries
    if (results.empty()) {
        const std::string full_norm = normalizeTaiwanQuery(query);
        const char* sql =
            "SELECT county, town, road_name, doorplate, full_address, lon, lat "
            "FROM doorplates WHERE full_address >= ? AND full_address < ? LIMIT ?;";
        sqlite3_stmt* st = nullptr;
        if (sqlite3_prepare_v2(search_db_, sql, -1, &st, nullptr) == SQLITE_OK) {
            const std::string hi = full_norm + "\xFF";
            sqlite3_bind_text(st, 1, full_norm.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 2, hi.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_int(st, 3, static_cast<int>(max_results));
            while (sqlite3_step(st) == SQLITE_ROW) {
                AddressResult ar;
                ar.county = colText(st, 0);
                ar.town = colText(st, 1);
                ar.road = colText(st, 2);
                ar.doorplate = colText(st, 3);
                ar.full_address = colText(st, 4);
                ar.wgs84 = {sqlite3_column_double(st, 5), sqlite3_column_double(st, 6)};
                ar.twd97 = GeoProjection::wgs84ToTwd97(ar.wgs84.lon, ar.wgs84.lat);
                results.push_back(std::move(ar));
            }
            sqlite3_finalize(st);
        }
    }

    return results;
}

std::vector<PoiResult> SqliteSearchEngine::searchPoi(
    std::string_view keyword, Wgs84Coord center, double max_radius_m, size_t max_results) const {
    std::vector<PoiResult> out;
    if (!search_db_ || max_radius_m <= 0.0 || max_results == 0) return out;

    const std::string kw = normalizeTaiwanQuery(keyword);
    const Twd97Coord c97 = GeoProjection::wgs84ToTwd97(center.lon, center.lat);
    const double dlat = max_radius_m / 111000.0;
    const double dlon = max_radius_m / (111000.0 * std::max(0.2, std::cos(center.lat * 3.14159265358979323846 / 180.0)));

    std::lock_guard<std::mutex> lk(search_mutex_);

    sqlite3_stmt* st = nullptr;
    if (!kw.empty() && kw.size() >= 3) {
        // Use FTS5 trigram match when keyword is >= 3 UTF-8 bytes (1+ CJK char or 3+ ASCII chars)
        // combined with R-Tree bounding filter for blazing speed!
        const bool use_fts = (kw.size() >= 6); // >= 2 CJK chars for trigram/bigram FTS5
        const char* sql_fts =
            "SELECT p.poi_id, p.name, p.alias, p.full_address, p.phone, p.kind_code, p.lon, p.lat "
            "FROM pois_fts f JOIN pois p ON p.poi_id = f.rowid "
            "WHERE pois_fts MATCH ? AND p.lon BETWEEN ? AND ? AND p.lat BETWEEN ? AND ? "
            "LIMIT 500;";
        const char* sql_rtree =
            "SELECT p.poi_id, p.name, p.alias, p.full_address, p.phone, p.kind_code, p.lon, p.lat "
            "FROM poi_rtree r JOIN pois p ON p.poi_id = r.id "
            "WHERE r.min_x >= ? AND r.max_x <= ? AND r.min_y >= ? AND r.max_y <= ? "
            "AND (p.name_norm LIKE ? OR p.alias LIKE ?) LIMIT 500;";

        if (use_fts && sqlite3_prepare_v2(search_db_, sql_fts, -1, &st, nullptr) == SQLITE_OK) {
            const std::string fts_q = "\"" + kw + "\"";
            sqlite3_bind_text(st, 1, fts_q.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_double(st, 2, center.lon - dlon);
            sqlite3_bind_double(st, 3, center.lon + dlon);
            sqlite3_bind_double(st, 4, center.lat - dlat);
            sqlite3_bind_double(st, 5, center.lat + dlat);
        } else if (sqlite3_prepare_v2(search_db_, sql_rtree, -1, &st, nullptr) == SQLITE_OK) {
            const std::string pat = "%" + kw + "%";
            sqlite3_bind_double(st, 1, center.lon - dlon);
            sqlite3_bind_double(st, 2, center.lon + dlon);
            sqlite3_bind_double(st, 3, center.lat - dlat);
            sqlite3_bind_double(st, 4, center.lat + dlat);
            sqlite3_bind_text(st, 5, pat.c_str(), -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 6, pat.c_str(), -1, SQLITE_TRANSIENT);
        }
    } else {
        const char* sql_near =
            "SELECT p.poi_id, p.name, p.alias, p.full_address, p.phone, p.kind_code, p.lon, p.lat "
            "FROM poi_rtree r JOIN pois p ON p.poi_id = r.id "
            "WHERE r.min_x >= ? AND r.max_x <= ? AND r.min_y >= ? AND r.max_y <= ? LIMIT 400;";
        if (sqlite3_prepare_v2(search_db_, sql_near, -1, &st, nullptr) == SQLITE_OK) {
            sqlite3_bind_double(st, 1, center.lon - dlon);
            sqlite3_bind_double(st, 2, center.lon + dlon);
            sqlite3_bind_double(st, 3, center.lat - dlat);
            sqlite3_bind_double(st, 4, center.lat + dlat);
        }
    }

    if (st) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const double lon = sqlite3_column_double(st, 6);
            const double lat = sqlite3_column_double(st, 7);
            const Twd97Coord p97 = GeoProjection::wgs84ToTwd97(lon, lat);
            const double dist = GeoProjection::planarDistance(c97.x, c97.y, p97.x, p97.y);
            if (dist > max_radius_m) continue;
            PoiResult pr;
            pr.poi_id = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
            pr.name = colText(st, 1);
            pr.branch_or_alias = colText(st, 2);
            pr.full_address = colText(st, 3);
            pr.phone = colText(st, 4);
            pr.kind_code = static_cast<uint32_t>(sqlite3_column_int64(st, 5));
            pr.distance_m = dist;
            pr.twd97 = p97;
            pr.wgs84 = {lon, lat};
            out.push_back(std::move(pr));
        }
        sqlite3_finalize(st);
    }

    std::sort(out.begin(), out.end(), [&kw](const PoiResult& a, const PoiResult& b) {
        if (!kw.empty()) {
            const std::string na = normalizeTaiwanQuery(a.name);
            const std::string nb = normalizeTaiwanQuery(b.name);
            const int ra = (na == kw) ? 0 : ((na.find(kw) != std::string::npos) ? 1 : 2);
            const int rb = (nb == kw) ? 0 : ((nb.find(kw) != std::string::npos) ? 1 : 2);
            if (ra != rb) return ra < rb;
        }
        return a.distance_m < b.distance_m;
    });
    if (out.size() > max_results) out.resize(max_results);
    return out;
}

std::vector<IntersectionResult> SqliteSearchEngine::searchIntersection(
    std::string_view road_a, std::string_view road_b,
    std::string_view area_hint, size_t max_results) const {
    std::vector<IntersectionResult> out;
    if (!search_db_ || road_a.empty() || road_b.empty() || max_results == 0) return out;

    const std::string na = "%" + normalizeTaiwanQuery(road_a) + "%";
    const std::string nb = "%" + normalizeTaiwanQuery(road_b) + "%";
    const std::string nh = normalizeTaiwanQuery(area_hint);
    const std::string nh_pat = nh.empty() ? std::string{} : ("%" + nh + "%");

    std::lock_guard<std::mutex> lk(search_mutex_);
    const char* sql =
        "SELECT county, town, road_a, road_b, description, lon, lat FROM intersections "
        "WHERE ((road_a LIKE ? AND road_b LIKE ?) OR (road_a LIKE ? AND road_b LIKE ?)) "
        "AND (? = '' OR (county || town) LIKE ?) LIMIT ?;";
    sqlite3_stmt* st = nullptr;
    if (sqlite3_prepare_v2(search_db_, sql, -1, &st, nullptr) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, na.c_str(), -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(st, 2, nb.c_str(), -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(st, 3, nb.c_str(), -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(st, 4, na.c_str(), -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(st, 5, nh.c_str(), -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(st, 6, nh_pat.c_str(), -1, SQLITE_TRANSIENT);
        sqlite3_bind_int(st, 7, static_cast<int>(max_results));
        while (sqlite3_step(st) == SQLITE_ROW) {
            IntersectionResult ir;
            ir.county = colText(st, 0);
            ir.town = colText(st, 1);
            ir.road_a = colText(st, 2);
            ir.road_b = colText(st, 3);
            ir.description = colText(st, 4);
            ir.wgs84 = {sqlite3_column_double(st, 5), sqlite3_column_double(st, 6)};
            ir.twd97 = GeoProjection::wgs84ToTwd97(ir.wgs84.lon, ir.wgs84.lat);
            out.push_back(std::move(ir));
        }
        sqlite3_finalize(st);
    }
    return out;
}

} // namespace shiori
