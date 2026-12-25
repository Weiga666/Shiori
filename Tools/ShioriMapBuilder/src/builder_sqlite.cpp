#include "builder_common.hpp"
#include <algorithm>
#include <chrono>
#include <cstring>
#include <iomanip>
#include <iostream>
#include <unordered_map>

namespace shiori_builder {

namespace {

void execOrDie(sqlite3* db, const char* sql) {
    char* err = nullptr;
    if (sqlite3_exec(db, sql, nullptr, nullptr, &err) != SQLITE_OK) {
        std::cerr << "[SQLITE BUILD ERROR] " << (err ? err : sqlite3_errmsg(db)) << "\nSQL: " << sql << "\n";
        if (err) sqlite3_free(err);
        std::exit(1);
    }
}

sqlite3_stmt* prepOrDie(sqlite3* db, const char* sql) {
    sqlite3_stmt* st = nullptr;
    if (sqlite3_prepare_v2(db, sql, -1, &st, nullptr) != SQLITE_OK) {
        std::cerr << "[SQLITE PREP ERROR] " << sqlite3_errmsg(db) << "\nSQL: " << sql << "\n";
        std::exit(1);
    }
    return st;
}

void stepReset(sqlite3* db, sqlite3_stmt* st) {
    if (sqlite3_step(st) != SQLITE_DONE) {
        std::cerr << "[SQLITE STEP ERROR] " << sqlite3_errmsg(db) << "\n";
        std::exit(1);
    }
    sqlite3_reset(st);
    sqlite3_clear_bindings(st);
}

std::string normalizeTaiwanSimple(const std::string& input) {
    std::string out;
    out.reserve(input.size());
    for (size_t i = 0; i < input.size();) {
        const uint8_t b0 = static_cast<uint8_t>(input[i]);
        if (b0 == ' ' || b0 == '\t') { ++i; continue; }
        if (i + 2 < input.size() && b0 == 0xE8 && static_cast<uint8_t>(input[i + 1]) == 0x87 && static_cast<uint8_t>(input[i + 2]) == 0xBA) {
            out.append("\xE5\x8F\xB0"); i += 3; continue;
        }
        out.push_back(static_cast<char>(b0));
        ++i;
    }
    return out;
}

} // namespace

bool buildSearchAndAlertsSqlite(
    sqlite3* master_db,
    const std::filesystem::path& out_search,
    const std::filesystem::path& out_alerts,
    bool do_search,
    bool do_alerts,
    BuildStats& stats) {

    const auto t0 = std::chrono::steady_clock::now();
    auto sec = [&]() { return std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(); };

    // Read network_epoch from master meta if not yet populated
    if (stats.network_epoch.empty()) {
        sqlite3_stmt* st = nullptr;
        if (sqlite3_prepare_v2(master_db, "SELECT value FROM meta WHERE key='network_epoch';", -1, &st, nullptr) == SQLITE_OK) {
            if (sqlite3_step(st) == SQLITE_ROW) stats.network_epoch = colText(st, 0);
            sqlite3_finalize(st);
        }
    }

    // =========================================================================
    // 1. Build alerts.sqlite (< 2 MB standalone hot-updatable enforcement DB)
    // =========================================================================
    if (do_alerts) {
        std::cout << "[ALERTS] Building alerts.sqlite...\n";
        if (std::filesystem::exists(out_alerts)) std::filesystem::remove(out_alerts);
        sqlite3* adb = nullptr;
        if (sqlite3_open(out_alerts.string().c_str(), &adb) != SQLITE_OK) return false;
        execOrDie(adb, R"SQL(
            PRAGMA page_size = 4096;
            PRAGMA journal_mode = OFF;
            PRAGMA synchronous = OFF;
            CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE enforcement_cameras (
                camera_id INTEGER PRIMARY KEY,
                camera_type TEXT NOT NULL,
                link_id INTEGER NOT NULL,
                direction TEXT NOT NULL,
                offset_m INTEGER NOT NULL,
                speed_limit_kmh INTEGER NOT NULL,
                section_length_m INTEGER NOT NULL,
                paired_camera_id INTEGER NOT NULL,
                heading_deg REAL NOT NULL,
                road_name TEXT NOT NULL,
                enforcement_tags TEXT NOT NULL,
                enforcement_label TEXT NOT NULL,
                lon REAL NOT NULL,
                lat REAL NOT NULL
            );
            CREATE TABLE section_corridors (
                start_camera_id INTEGER PRIMARY KEY,
                speed_limit_kmh INTEGER NOT NULL,
                length_m INTEGER NOT NULL,
                wkb BLOB NOT NULL
            );
            CREATE TABLE cctv_stations (
                cctv_id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                stream_id TEXT NOT NULL,
                mileage_m INTEGER NOT NULL,
                is_exit INTEGER NOT NULL,
                lon REAL NOT NULL,
                lat REAL NOT NULL
            );
            BEGIN TRANSACTION;
        )SQL");

        {
            auto* ins = prepOrDie(adb, "INSERT INTO meta(key, value) VALUES (?,?);");
            sqlite3_bind_text(ins, 1, "network_epoch", -1, SQLITE_STATIC);
            sqlite3_bind_text(ins, 2, stats.network_epoch.c_str(), -1, SQLITE_TRANSIENT);
            stepReset(adb, ins);
            sqlite3_finalize(ins);
        }

        uint64_t cam_cnt = 0;
        {
            auto* sel = prepOrDie(master_db,
                "SELECT camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, section_length_m,"
                "paired_camera_id, heading_deg, road_name, enforcement_tags, enforcement_label, geom FROM enforcement_cameras;");
            auto* ins = prepOrDie(adb,
                "INSERT OR REPLACE INTO enforcement_cameras VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?);");
            while (sqlite3_step(sel) == SQLITE_ROW) {
                double lon = 0, lat = 0;
                const auto* gb = static_cast<const uint8_t*>(sqlite3_column_blob(sel, 12));
                if (!decodeGpkgPoint(gb, static_cast<size_t>(std::max(0, sqlite3_column_bytes(sel, 12))), lon, lat)) continue;
                sqlite3_bind_int(ins, 1, sqlite3_column_int(sel, 0));
                sqlite3_bind_text(ins, 2, colText(sel, 1).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_int64(ins, 3, sqlite3_column_int64(sel, 2));
                sqlite3_bind_text(ins, 4, colText(sel, 3).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_int(ins, 5, sqlite3_column_int(sel, 4));
                sqlite3_bind_int(ins, 6, sqlite3_column_int(sel, 5));
                sqlite3_bind_int(ins, 7, sqlite3_column_int(sel, 6));
                sqlite3_bind_int(ins, 8, sqlite3_column_int(sel, 7));
                sqlite3_bind_double(ins, 9, sqlite3_column_double(sel, 8));
                sqlite3_bind_text(ins, 10, colText(sel, 9).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 11, colText(sel, 10).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 12, colText(sel, 11).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_double(ins, 13, lon);
                sqlite3_bind_double(ins, 14, lat);
                stepReset(adb, ins);
                cam_cnt++;
            }
            sqlite3_finalize(sel);
            sqlite3_finalize(ins);
        }

        {
            auto* sel = prepOrDie(master_db, "SELECT start_camera_id, speed_limit_kmh, length_m, geom FROM section_corridors;");
            auto* ins = prepOrDie(adb, "INSERT OR REPLACE INTO section_corridors VALUES (?,?,?,?);");
            while (sqlite3_step(sel) == SQLITE_ROW) {
                const auto* gb = static_cast<const uint8_t*>(sqlite3_column_blob(sel, 3));
                const int gl = sqlite3_column_bytes(sel, 3);
                sqlite3_bind_int(ins, 1, sqlite3_column_int(sel, 0));
                sqlite3_bind_int(ins, 2, sqlite3_column_int(sel, 1));
                sqlite3_bind_int(ins, 3, sqlite3_column_int(sel, 2));
                sqlite3_bind_blob(ins, 4, gb, gl, SQLITE_TRANSIENT);
                stepReset(adb, ins);
            }
            sqlite3_finalize(sel);
            sqlite3_finalize(ins);
        }

        uint64_t cctv_cnt = 0;
        {
            auto* sel = prepOrDie(master_db, "SELECT name, stream_id, mileage_m, is_exit, geom FROM cctv_stations;");
            auto* ins = prepOrDie(adb, "INSERT INTO cctv_stations(name, stream_id, mileage_m, is_exit, lon, lat) VALUES (?,?,?,?,?,?);");
            while (sqlite3_step(sel) == SQLITE_ROW) {
                double lon = 0, lat = 0;
                const auto* gb = static_cast<const uint8_t*>(sqlite3_column_blob(sel, 4));
                if (!decodeGpkgPoint(gb, static_cast<size_t>(std::max(0, sqlite3_column_bytes(sel, 4))), lon, lat)) continue;
                sqlite3_bind_text(ins, 1, colText(sel, 0).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 2, colText(sel, 1).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_int(ins, 3, sqlite3_column_int(sel, 2));
                sqlite3_bind_int(ins, 4, sqlite3_column_int(sel, 3));
                sqlite3_bind_double(ins, 5, lon);
                sqlite3_bind_double(ins, 6, lat);
                stepReset(adb, ins);
                cctv_cnt++;
            }
            sqlite3_finalize(sel);
            sqlite3_finalize(ins);
        }

        execOrDie(adb, "COMMIT; VACUUM;");
        sqlite3_close(adb);
        stats.cameras = cam_cnt;
        stats.cctv = cctv_cnt;
        const double mb = static_cast<double>(std::filesystem::file_size(out_alerts)) / (1024.0 * 1024.0);
        std::cout << "[ALERTS] Done: " << out_alerts.string() << " (" << std::fixed << std::setprecision(2) << mb
                  << " MB, cameras=" << cam_cnt << ", cctv=" << cctv_cnt << ") in " << sec() << "s\n";
    }

    // =========================================================================
    // 2. Build search.sqlite (FTS5 + R-Tree read-only Taiwan search DB)
    // =========================================================================
    if (do_search) {
        std::cout << "[SEARCH] Building search.sqlite (FTS5 + R-Tree)...\n";
        if (std::filesystem::exists(out_search)) std::filesystem::remove(out_search);
        sqlite3* sdb = nullptr;
        if (sqlite3_open(out_search.string().c_str(), &sdb) != SQLITE_OK) return false;
        execOrDie(sdb, R"SQL(
            PRAGMA page_size = 4096;
            PRAGMA journal_mode = OFF;
            PRAGMA synchronous = OFF;
            PRAGMA temp_store = MEMORY;
            PRAGMA cache_size = -131072;

            CREATE TABLE meta_stats (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
            CREATE TABLE admin_regions (
                region_id INTEGER PRIMARY KEY,
                parent_id INTEGER,
                level TEXT NOT NULL,
                name TEXT NOT NULL
            );
            CREATE TABLE admin_polygons (
                poly_id INTEGER PRIMARY KEY AUTOINCREMENT,
                district_name TEXT NOT NULL,
                wkb BLOB NOT NULL
            );
            CREATE VIRTUAL TABLE admin_poly_rtree USING rtree(id, min_x, max_x, min_y, max_y);

            CREATE TABLE doorplates (
                address_id INTEGER PRIMARY KEY,
                county TEXT NOT NULL,
                town TEXT NOT NULL,
                road_name TEXT NOT NULL,
                doorplate TEXT NOT NULL,
                full_address TEXT NOT NULL,
                lon REAL NOT NULL,
                lat REAL NOT NULL
            );
            CREATE TABLE road_catalog (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                county TEXT NOT NULL,
                town TEXT NOT NULL,
                road_name TEXT NOT NULL,
                lon REAL NOT NULL,
                lat REAL NOT NULL
            );
            CREATE TABLE link_addresses (
                link_id INTEGER NOT NULL,
                offset_m INTEGER NOT NULL,
                address_id INTEGER NOT NULL
            );
            CREATE TABLE pois (
                poi_id INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                name_norm TEXT NOT NULL,
                branch_name TEXT NOT NULL,
                full_address TEXT NOT NULL,
                phone TEXT NOT NULL,
                lon REAL NOT NULL,
                lat REAL NOT NULL
            );
            CREATE VIRTUAL TABLE poi_rtree USING rtree(id, min_x, max_x, min_y, max_y);
            CREATE VIRTUAL TABLE pois_fts USING fts5(name_norm, branch_name, content='pois', content_rowid='poi_id', tokenize='trigram');

            CREATE TABLE intersections (
                inters_id INTEGER PRIMARY KEY AUTOINCREMENT,
                county TEXT NOT NULL,
                town TEXT NOT NULL,
                road_a TEXT NOT NULL,
                road_b TEXT NOT NULL,
                description TEXT NOT NULL,
                lon REAL NOT NULL,
                lat REAL NOT NULL
            );

            CREATE TABLE parking_lots (
                parking_id INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                name_norm TEXT NOT NULL,
                operator TEXT NOT NULL,
                county TEXT NOT NULL,
                town TEXT NOT NULL,
                address TEXT NOT NULL,
                phone TEXT NOT NULL,
                lon REAL NOT NULL,
                lat REAL NOT NULL,
                entry_lon REAL,
                entry_lat REAL,
                exit_lon REAL,
                exit_lat REAL,
                vehicle_mask INTEGER NOT NULL,
                car_spaces INTEGER NOT NULL,
                scooter_spaces INTEGER NOT NULL,
                heavy_moto_spaces INTEGER NOT NULL,
                ev_spaces INTEGER NOT NULL,
                heavy_moto_tier INTEGER NOT NULL,
                structure_type TEXT NOT NULL,
                is_mechanical INTEGER NOT NULL,
                is_free INTEGER NOT NULL,
                fee_summary TEXT NOT NULL,
                opening_hours TEXT NOT NULL,
                max_height_m REAL NOT NULL,
                live_provider TEXT NOT NULL,
                live_station_id TEXT NOT NULL,
                source_mask INTEGER NOT NULL
            );
            CREATE VIRTUAL TABLE parking_rtree USING rtree(id, min_x, max_x, min_y, max_y);
            CREATE VIRTUAL TABLE parking_fts USING fts5(
                name_norm, address, town, operator,
                content='parking_lots', content_rowid='parking_id',
                tokenize='trigram'
            );
            BEGIN TRANSACTION;
        )SQL");

        // admin_regions
        {
            auto* sel = prepOrDie(master_db, "SELECT region_id, parent_id, level, name FROM admin_regions;");
            auto* ins = prepOrDie(sdb, "INSERT INTO admin_regions VALUES (?,?,?,?);");
            while (sqlite3_step(sel) == SQLITE_ROW) {
                sqlite3_bind_int(ins, 1, sqlite3_column_int(sel, 0));
                if (sqlite3_column_type(sel, 1) == SQLITE_NULL) sqlite3_bind_null(ins, 2);
                else sqlite3_bind_int(ins, 2, sqlite3_column_int(sel, 1));
                sqlite3_bind_text(ins, 3, colText(sel, 2).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 4, colText(sel, 3).c_str(), -1, SQLITE_TRANSIENT);
                stepReset(sdb, ins);
            }
            sqlite3_finalize(sel);
            sqlite3_finalize(ins);
        }

        // admin_polygons + R-Tree
        {
            auto* sel = prepOrDie(master_db, "SELECT district_name, geom FROM admin_polygons;");
            auto* ins_p = prepOrDie(sdb, "INSERT INTO admin_polygons(district_name, wkb) VALUES (?,?);");
            auto* ins_r = prepOrDie(sdb, "INSERT INTO admin_poly_rtree(id, min_x, max_x, min_y, max_y) VALUES (?,?,?,?,?);");
            std::vector<std::vector<std::vector<shiori::Wgs84Coord>>> polys;
            while (sqlite3_step(sel) == SQLITE_ROW) {
                const auto* gb = static_cast<const uint8_t*>(sqlite3_column_blob(sel, 1));
                const int gl = sqlite3_column_bytes(sel, 1);
                if (!gb || gl < 40) continue;
                // Extract envelope directly from GPB header (bytes 8..39)
                double minx = 0, maxx = 0, miny = 0, maxy = 0;
                if (gb[0] == 'G' && gb[1] == 'P' && ((gb[3] >> 1) & 7u) == 1u) {
                    std::memcpy(&minx, gb + 8, 8);
                    std::memcpy(&maxx, gb + 16, 8);
                    std::memcpy(&miny, gb + 24, 8);
                    std::memcpy(&maxy, gb + 32, 8);
                } else if (decodeGpkgPolygons(gb, static_cast<size_t>(gl), polys)) {
                    minx = miny = 1e18; maxx = maxy = -1e18;
                    for (const auto& poly : polys)
                        for (const auto& ring : poly)
                            for (const auto& pt : ring) {
                                minx = std::min(minx, pt.lon); maxx = std::max(maxx, pt.lon);
                                miny = std::min(miny, pt.lat); maxy = std::max(maxy, pt.lat);
                            }
                } else continue;

                // Skip degenerate/corrupted admin polygons spanning > 1.5 deg (~165 km)
                if ((maxx - minx) > 1.5 || (maxy - miny) > 1.5) continue;
                const std::string dname = colText(sel, 0);
                if (dname.empty()) continue;

                sqlite3_bind_text(ins_p, 1, dname.c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_blob(ins_p, 2, gb, gl, SQLITE_TRANSIENT);
                stepReset(sdb, ins_p);
                const sqlite3_int64 pid = sqlite3_last_insert_rowid(sdb);
                sqlite3_bind_int64(ins_r, 1, pid);
                sqlite3_bind_double(ins_r, 2, minx);
                sqlite3_bind_double(ins_r, 3, maxx);
                sqlite3_bind_double(ins_r, 4, miny);
                sqlite3_bind_double(ins_r, 5, maxy);
                stepReset(sdb, ins_r);
            }
            sqlite3_finalize(sel);
            sqlite3_finalize(ins_p);
            sqlite3_finalize(ins_r);
        }

        // doorplates + road_catalog deduplication
        uint64_t dp_cnt = 0;
        {
            struct RoadCenter { std::string c, t, r; double lon, lat; };
            std::unordered_map<std::string, RoadCenter> roads_seen;
            roads_seen.reserve(80000);

            auto* sel = prepOrDie(master_db, "SELECT address_id, county, town, road_name, doorplate, full_address, geom FROM doorplates;");
            auto* ins = prepOrDie(sdb, "INSERT INTO doorplates VALUES (?,?,?,?,?,?,?,?);");
            while (sqlite3_step(sel) == SQLITE_ROW) {
                double lon = 0, lat = 0;
                const auto* gb = static_cast<const uint8_t*>(sqlite3_column_blob(sel, 6));
                if (!decodeGpkgPoint(gb, static_cast<size_t>(std::max(0, sqlite3_column_bytes(sel, 6))), lon, lat)) continue;
                const std::string c = colText(sel, 1), t = colText(sel, 2), r = colText(sel, 3);
                sqlite3_bind_int64(ins, 1, sqlite3_column_int64(sel, 0));
                sqlite3_bind_text(ins, 2, c.c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 3, t.c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 4, r.c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 5, colText(sel, 4).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 6, colText(sel, 5).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_double(ins, 7, lon);
                sqlite3_bind_double(ins, 8, lat);
                stepReset(sdb, ins);
                dp_cnt++;
                const std::string rk = c + "|" + t + "|" + r;
                if (roads_seen.find(rk) == roads_seen.end()) {
                    roads_seen.emplace(rk, RoadCenter{c, t, r, lon, lat});
                }
            }
            sqlite3_finalize(sel);
            sqlite3_finalize(ins);

            auto* ins_rc = prepOrDie(sdb, "INSERT INTO road_catalog(county, town, road_name, lon, lat) VALUES (?,?,?,?,?);");
            for (const auto& [k, rc] : roads_seen) {
                sqlite3_bind_text(ins_rc, 1, rc.c.c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins_rc, 2, rc.t.c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins_rc, 3, rc.r.c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_double(ins_rc, 4, rc.lon);
                sqlite3_bind_double(ins_rc, 5, rc.lat);
                stepReset(sdb, ins_rc);
            }
            sqlite3_finalize(ins_rc);
        }
        std::cout << "  doorplates=" << dp_cnt << " [" << sec() << "s]\n";

        // link_addresses
        {
            auto* sel = prepOrDie(master_db, "SELECT link_id, offset_m, address_id FROM link_addresses;");
            auto* ins = prepOrDie(sdb, "INSERT INTO link_addresses VALUES (?,?,?);");
            while (sqlite3_step(sel) == SQLITE_ROW) {
                sqlite3_bind_int64(ins, 1, sqlite3_column_int64(sel, 0));
                sqlite3_bind_int(ins, 2, sqlite3_column_int(sel, 1));
                sqlite3_bind_int64(ins, 3, sqlite3_column_int64(sel, 2));
                stepReset(sdb, ins);
            }
            sqlite3_finalize(sel);
            sqlite3_finalize(ins);
        }

        // pois + poi_rtree
        uint64_t poi_cnt = 0;
        {
            auto* sel = prepOrDie(master_db, "SELECT poi_id, name, branch_name, full_address, phone, geom FROM pois;");
            auto* ins = prepOrDie(sdb, "INSERT INTO pois VALUES (?,?,?,?,?,?,?,?);");
            auto* ins_r = prepOrDie(sdb, "INSERT INTO poi_rtree(id, min_x, max_x, min_y, max_y) VALUES (?,?,?,?,?);");
            while (sqlite3_step(sel) == SQLITE_ROW) {
                double lon = 0, lat = 0;
                const auto* gb = static_cast<const uint8_t*>(sqlite3_column_blob(sel, 5));
                if (!decodeGpkgPoint(gb, static_cast<size_t>(std::max(0, sqlite3_column_bytes(sel, 5))), lon, lat)) continue;
                const sqlite3_int64 pid = sqlite3_column_int64(sel, 0);
                const std::string nm = colText(sel, 1);
                const std::string nm_norm = normalizeTaiwanSimple(nm);
                sqlite3_bind_int64(ins, 1, pid);
                sqlite3_bind_text(ins, 2, nm.c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 3, nm_norm.c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 4, colText(sel, 2).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 5, colText(sel, 3).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 6, colText(sel, 4).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_double(ins, 7, lon);
                sqlite3_bind_double(ins, 8, lat);
                stepReset(sdb, ins);

                sqlite3_bind_int64(ins_r, 1, pid);
                sqlite3_bind_double(ins_r, 2, lon);
                sqlite3_bind_double(ins_r, 3, lon);
                sqlite3_bind_double(ins_r, 4, lat);
                sqlite3_bind_double(ins_r, 5, lat);
                stepReset(sdb, ins_r);
                poi_cnt++;
            }
            sqlite3_finalize(sel);
            sqlite3_finalize(ins);
            sqlite3_finalize(ins_r);
        }

        // intersections
        {
            auto* sel = prepOrDie(master_db, "SELECT county, town, road_a, road_b, description, geom FROM intersections;");
            auto* ins = prepOrDie(sdb, "INSERT INTO intersections(county, town, road_a, road_b, description, lon, lat) VALUES (?,?,?,?,?,?,?);");
            while (sqlite3_step(sel) == SQLITE_ROW) {
                double lon = 0, lat = 0;
                const auto* gb = static_cast<const uint8_t*>(sqlite3_column_blob(sel, 5));
                if (!decodeGpkgPoint(gb, static_cast<size_t>(std::max(0, sqlite3_column_bytes(sel, 5))), lon, lat)) continue;
                sqlite3_bind_text(ins, 1, colText(sel, 0).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 2, colText(sel, 1).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 3, colText(sel, 2).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 4, colText(sel, 3).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_text(ins, 5, colText(sel, 4).c_str(), -1, SQLITE_TRANSIENT);
                sqlite3_bind_double(ins, 6, lon);
                sqlite3_bind_double(ins, 7, lat);
                stepReset(sdb, ins);
            }
            sqlite3_finalize(sel);
            sqlite3_finalize(ins);
        }

        // parking_lots + parking_rtree (optional in legacy master_db, populated in v31+)
        uint64_t parking_cnt = 0;
        {
            bool has_parking = false;
            sqlite3_stmt* chk = nullptr;
            if (sqlite3_prepare_v2(master_db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='parking_lots' LIMIT 1;", -1, &chk, nullptr) == SQLITE_OK) {
                has_parking = (sqlite3_step(chk) == SQLITE_ROW);
                sqlite3_finalize(chk);
            }
            if (has_parking) {
                auto* sel = prepOrDie(master_db,
                    "SELECT parking_id, name, name_norm, operator, county, town, address, phone, "
                    "lon, lat, entry_lon, entry_lat, exit_lon, exit_lat, "
                    "vehicle_mask, car_spaces, scooter_spaces, heavy_moto_spaces, ev_spaces, "
                    "heavy_moto_tier, structure_type, is_mechanical, is_free, "
                    "fee_summary, opening_hours, max_height_m, live_provider, live_station_id, source_mask "
                    "FROM parking_lots;");
                auto* ins = prepOrDie(sdb,
                    "INSERT INTO parking_lots VALUES ("
                    "?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?);");
                auto* ins_r = prepOrDie(sdb,
                    "INSERT INTO parking_rtree(id, min_x, max_x, min_y, max_y) VALUES (?,?,?,?,?);");
                while (sqlite3_step(sel) == SQLITE_ROW) {
                    const sqlite3_int64 pid = sqlite3_column_int64(sel, 0);
                    const double lon = sqlite3_column_double(sel, 8);
                    const double lat = sqlite3_column_double(sel, 9);
                    sqlite3_bind_int64(ins, 1, pid);
                    for (int c = 1; c <= 7; ++c) {
                        const std::string v = colText(sel, c);
                        sqlite3_bind_text(ins, c + 1, v.c_str(), -1, SQLITE_TRANSIENT);
                    }
                    sqlite3_bind_double(ins, 9, lon);
                    sqlite3_bind_double(ins, 10, lat);
                    for (int c = 10; c <= 13; ++c) {
                        if (sqlite3_column_type(sel, c) == SQLITE_NULL) sqlite3_bind_null(ins, c + 1);
                        else sqlite3_bind_double(ins, c + 1, sqlite3_column_double(sel, c));
                    }
                    for (int c = 14; c <= 19; ++c) {
                        sqlite3_bind_int(ins, c + 1, sqlite3_column_int(sel, c));
                    }
                    {
                        const std::string stype = colText(sel, 20);
                        sqlite3_bind_text(ins, 21, stype.c_str(), -1, SQLITE_TRANSIENT);
                    }
                    sqlite3_bind_int(ins, 22, sqlite3_column_int(sel, 21));
                    sqlite3_bind_int(ins, 23, sqlite3_column_int(sel, 22));
                    {
                        const std::string fee = colText(sel, 23);
                        const std::string hrs = colText(sel, 24);
                        sqlite3_bind_text(ins, 24, fee.c_str(), -1, SQLITE_TRANSIENT);
                        sqlite3_bind_text(ins, 25, hrs.c_str(), -1, SQLITE_TRANSIENT);
                    }
                    sqlite3_bind_double(ins, 26, sqlite3_column_double(sel, 25));
                    {
                        const std::string lp = colText(sel, 26);
                        const std::string lsid = colText(sel, 27);
                        sqlite3_bind_text(ins, 27, lp.c_str(), -1, SQLITE_TRANSIENT);
                        sqlite3_bind_text(ins, 28, lsid.c_str(), -1, SQLITE_TRANSIENT);
                    }
                    sqlite3_bind_int(ins, 29, sqlite3_column_int(sel, 28));
                    stepReset(sdb, ins);

                    sqlite3_bind_int64(ins_r, 1, pid);
                    sqlite3_bind_double(ins_r, 2, lon);
                    sqlite3_bind_double(ins_r, 3, lon);
                    sqlite3_bind_double(ins_r, 4, lat);
                    sqlite3_bind_double(ins_r, 5, lat);
                    stepReset(sdb, ins_r);
                    parking_cnt++;
                }
                sqlite3_finalize(sel);
                sqlite3_finalize(ins);
                sqlite3_finalize(ins_r);
                std::cout << "  parking_lots=" << parking_cnt << " [" << sec() << "s]\n";
            }
        }

        {
            auto* ins = prepOrDie(sdb, "INSERT INTO meta_stats(key, value) VALUES (?,?);");
            sqlite3_bind_text(ins, 1, "doorplates", -1, SQLITE_STATIC);
            sqlite3_bind_int64(ins, 2, static_cast<sqlite3_int64>(dp_cnt));
            stepReset(sdb, ins);
            sqlite3_bind_text(ins, 1, "pois", -1, SQLITE_STATIC);
            sqlite3_bind_int64(ins, 2, static_cast<sqlite3_int64>(poi_cnt));
            stepReset(sdb, ins);
            sqlite3_bind_text(ins, 1, "parking_lots", -1, SQLITE_STATIC);
            sqlite3_bind_int64(ins, 2, static_cast<sqlite3_int64>(parking_cnt));
            stepReset(sdb, ins);
            sqlite3_finalize(ins);
        }

        std::cout << "  Building FTS5 & B-Tree indexes on search.sqlite [" << sec() << "s]...\n";
        execOrDie(sdb, R"SQL(
            INSERT INTO pois_fts(pois_fts) VALUES('rebuild');
            INSERT INTO pois_fts(pois_fts) VALUES('optimize');
            INSERT INTO parking_fts(parking_fts) VALUES('rebuild');
            INSERT INTO parking_fts(parking_fts) VALUES('optimize');
            CREATE INDEX idx_dp_road ON doorplates(road_name, doorplate);
            CREATE INDEX idx_dp_full ON doorplates(full_address);
            CREATE INDEX idx_rc_road ON road_catalog(road_name);
            CREATE INDEX idx_la_link ON link_addresses(link_id, offset_m);
            CREATE INDEX idx_inters_a ON intersections(road_a);
            CREATE INDEX idx_inters_b ON intersections(road_b);
            CREATE INDEX idx_parking_live ON parking_lots(live_provider, live_station_id);
            CREATE INDEX idx_parking_county_town ON parking_lots(county, town);
            CREATE INDEX idx_parking_vmask ON parking_lots(vehicle_mask, heavy_moto_tier);
            COMMIT;
        )SQL");
        sqlite3_close(sdb);
        stats.doorplates = dp_cnt;
        stats.pois = poi_cnt;
        const double mb = static_cast<double>(std::filesystem::file_size(out_search)) / (1024.0 * 1024.0);
        std::cout << "[SEARCH] Done: " << out_search.string() << " (" << std::fixed << std::setprecision(2) << mb
                  << " MB) in " << sec() << "s\n";
    }

    return true;
}

} // namespace shiori_builder
