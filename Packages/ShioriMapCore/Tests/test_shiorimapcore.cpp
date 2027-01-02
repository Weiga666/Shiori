#include "ShioriMapCore/ShioriMapCore.h"
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <thread>
#include <vector>

#define ASSERT_TRUE(cond, msg)                                                           \
    do {                                                                                 \
        if (!(cond)) {                                                                   \
            std::fprintf(stderr, "[FAIL] %s (line %d)\n", msg, __LINE__);                \
            return 1;                                                                    \
        }                                                                                \
    } while (0)

int main(int argc, char** argv) {
    if (argc < 2) {
        std::fprintf(stderr, "Usage: test_shiorimapcore <release_pack_dir> [optional_spack_path]\n");
        return 1;
    }
    const std::filesystem::path pack_dir = argv[1];
    const std::string spack_path = (argc >= 3) ? argv[2] : "";

    std::printf("=== ShioriMapCore v2 Verification Suite ===\n");
    std::printf("Pack directory: %s\n", pack_dir.string().c_str());

    // 1. Cold open performance test via RCU MapBundlePaths
    shiori::MapBundlePaths paths{};
    paths.basemap_pmtiles = (pack_dir / "basemap.pmtiles").string();
    paths.routing_snet = (pack_dir / "routing.snet").string();
    paths.search_sqlite = (pack_dir / "search.sqlite").string();
    paths.alerts_sqlite = (pack_dir / "alerts.sqlite").string();
    if (!spack_path.empty()) {
        paths.junctions_spack = spack_path;
    } else if (std::filesystem::exists(pack_dir / "junctions.spack")) {
        paths.junctions_spack = (pack_dir / "junctions.spack").string();
    }

    shiori::ShioriMapContext ctx;
    const auto t_open0 = std::chrono::steady_clock::now();
    const bool opened = ctx.openBundle(paths);
    const double open_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t_open0).count();
    ASSERT_TRUE(opened && ctx.isOpen(), "ShioriMapContext::openBundle failed");
    std::printf("[PASS] Cold open in %.2f ms (links=%zu, nodes=%zu, doorplates=%u, pois=%u, cams=%zu, traffic=%zu, epoch='%s')\n",
                open_ms, ctx.roadLinkCount(), ctx.roadNodeCount(), ctx.doorplateCount(),
                ctx.poiCount(), ctx.speedCameraCount(), ctx.trafficCorridorCount(), ctx.networkEpoch().c_str());
    ASSERT_TRUE(ctx.roadLinkCount() > 1'000'000, "Expected > 1M road links");
    ASSERT_TRUE(ctx.doorplateCount() > 5'000'000, "Expected > 5M doorplates");
    ASSERT_TRUE(ctx.speedCameraCount() > 5'000, "Expected > 5K cameras");

    // 2. Snap to road near Taipei 101
    {
        const auto snap = ctx.snapLocation({121.564468, 25.033964}, shiori::VehicleType::Car,
                                           shiori::RoadLayerFilter::Auto, false, 0.0, false);
        ASSERT_TRUE(snap.global_link_id != UINT32_MAX, "Snap near Taipei 101 failed");
        std::printf("[PASS] Taipei 101 Snap: link=%u road='%s' limit=%u dist=%.1fm district='%s'\n",
                    snap.global_link_id, snap.road_name.c_str(), snap.speed_limit_kmh,
                    snap.distance_m, snap.admin_district.c_str());
    }

    // 3. Cross-Island Car Route: Taipei 101 -> Kaohsiung Main Station (ALT Bidirectional A*)
    {
        shiori::RouteOptions opts{};
        opts.vehicle = shiori::VehicleType::Car;
        opts.use_offline_traffic = false;
        const auto t0 = std::chrono::steady_clock::now();
        const auto route = ctx.calculateRoute({121.564468, 25.033964}, {120.302558, 22.639762}, opts);
        const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        ASSERT_TRUE(route.success, "Taipei -> Kaohsiung Car route failed");
        std::printf("[PASS] Taipei -> Kaohsiung (Car): %.1f km, %.0f min, %zu steps, %zu pts in %.2f ms\n",
                    route.total_distance_m / 1000.0, route.total_duration_sec / 60.0,
                    route.steps.size(), route.geometry.size(), ms);
        ASSERT_TRUE(route.total_distance_m > 310000.0 && route.total_distance_m < 420000.0,
                    "Taipei -> Kaohsiung distance out of expected range");
        ASSERT_TRUE(route.steps.size() >= 5, "Taipei -> Kaohsiung too few maneuver steps");

        // Zero-copy 4Hz active route handle + snap + Tactical Junction Fallback Geometry
        const uint64_t token = ctx.registerActiveRouteLinks(route.link_ids);
        ASSERT_TRUE(token != 0, "registerActiveRouteLinks returned 0");
        const auto tsnap = ctx.snapLocationWithToken({121.564468, 25.033964}, shiori::VehicleType::Car,
                                                     shiori::RoadLayerFilter::Auto, false, 0.0, false, false, 0, token);
        ASSERT_TRUE(tsnap.global_link_id != UINT32_MAX, "snapLocationWithToken failed");

        if (route.steps.size() > 1 && !route.geometry.empty()) {
            const auto& st = route.steps[1];
            const size_t vi = std::min<size_t>(st.polyline_vertex_index, route.geometry.size() - 1);
            const auto jg = ctx.getJunctionLocalGeometry(route.geometry[vi], 0.0, 165.0, token, 0);
            ASSERT_TRUE(!jg.segments.empty(), "Top-Down Tactical Junction Fallback Geometry empty");
            std::printf("[PASS] Tactical Junction Fallback Geometry: %zu segments, %zu route xy pts\n",
                        jg.segments.size(), jg.active_route_xy.size() / 2);
        }

        // Approaching cameras along route
        const auto rcams = ctx.getApproachingCamerasAlongRoute(
            route.link_ids.front(), true, 0.0, token, 0, 80.0, 5000.0);
        std::printf("[PASS] Route-corridor camera scan (5km ahead): %zu cameras\n", rcams.size());

        ctx.clearActiveRouteHandle(token);
    }

    // 4. Scooter Routing: Taipei 101 -> Taichung Station (must avoid National Freeways!)
    {
        shiori::RouteOptions opts{};
        opts.vehicle = shiori::VehicleType::Scooter;
        opts.use_offline_traffic = false;
        const auto t0 = std::chrono::steady_clock::now();
        const auto route = ctx.calculateRoute({121.564468, 25.033964}, {120.684961, 24.137396}, opts);
        const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        ASSERT_TRUE(route.success, "Taipei -> Taichung Scooter route failed");
        std::printf("[PASS] Taipei -> Taichung (Scooter): %.1f km, %.0f min, %zu steps, %u hook turns in %.2f ms\n",
                    route.total_distance_m / 1000.0, route.total_duration_sec / 60.0,
                    route.steps.size(), route.hook_turn_count, ms);
        ASSERT_TRUE(route.total_distance_m > 130000.0 && route.total_distance_m < 240000.0,
                    "Scooter distance out of expected range");
    }

    // 5. Renai Roundabout Exit #3 Regression (Renai Rd Sec 4 West -> Dunhua S Rd South)
    {
        shiori::RouteOptions opts{};
        opts.vehicle = shiori::VehicleType::Car;
        const auto route = ctx.calculateRoute({121.5528, 25.0377}, {121.5491, 25.0332}, opts);
        ASSERT_TRUE(route.success, "Renai Roundabout route failed");
        uint8_t rb_exit = 0;
        for (const auto& s : route.steps) {
            if (s.roundabout_exit_number > 0) rb_exit = s.roundabout_exit_number;
        }
        std::printf("[PASS] Renai Roundabout route: %.0fm, %zu steps, roundabout_exit=%u\n",
                    route.total_distance_m, route.steps.size(), rb_exit);
        ASSERT_TRUE(rb_exit > 0, "Expected roundabout exit number on Renai Circle");
    }

    // 6. Offline FTS5 + R-Tree Search (search.sqlite)
    {
        const auto addrs = ctx.searchAddress("\xE4\xBB\x81\xE6\x84\x9B\xE8\xB7\xAF\xE5\x9B\x9B\xE6\xAE\xB5 131", 10);
        ASSERT_TRUE(!addrs.empty(), "Address search for 仁愛路四段 131 returned 0");
        std::printf("[PASS] Address FTS5 ('仁愛路四段 131'): %zu hits (top: '%s')\n",
                    addrs.size(), addrs[0].full_address.c_str());

        const auto pois = ctx.searchPoi("\xE5\x8F\xB0\xE5\x8C\x97" "101", {121.564468, 25.033964}, 10000.0, 10);
        ASSERT_TRUE(!pois.empty(), "POI search for 台北101 returned 0");
        std::printf("[PASS] POI FTS5 ('台北101'): %zu hits (top: '%s', %.0fm)\n",
                    pois.size(), pois[0].name.c_str(), pois[0].distance_m);

        const auto inters = ctx.searchIntersection("\xE4\xBB\x81\xE6\x84\x9B\xE8\xB7\xAF", "\xE6\x95\xA6\xE5\x8C\x96\xE5\x8D\x97\xE8\xB7\xAF");
        std::printf("[PASS] Intersection search ('仁愛路 x 敦化南路'): %zu hits\n", inters.size());
    }

    // 7. Enforcement Cameras & CCTV (alerts.sqlite) + Merged AI Display Markers
    {
        const auto cams = ctx.getApproachingCameras({121.564468, 25.033964}, 270.0, 60.0, 2000.0);
        std::printf("[PASS] Approaching cameras near Taipei 101: %zu\n", cams.size());
        const auto cctvs = ctx.findNearbyCctv({121.564468, 25.033964}, 5000.0);
        ASSERT_TRUE(!cctvs.empty(), "Nearby CCTV query returned 0");
        std::printf("[PASS] Nearby CCTV within 5km of Taipei 101: %zu (first: '%s')\n",
                    cctvs.size(), cctvs[0].name.c_str());

        shiori::SnetRoadGraph rg;
        ASSERT_TRUE(rg.open(paths.routing_snet), "Direct SnetRoadGraph open failed");
        shiori::SqliteAlertEngine ae;
        ASSERT_TRUE(ae.open(paths.alerts_sqlite, &rg), "Direct SqliteAlertEngine open failed");
        ASSERT_TRUE(ae.displayCameraCount() < ae.cameraCount(),
                    "Expected merged AI enforcement display count < raw directional camera count");
        std::printf("[PASS] AI Enforcement Merge: raw=%zu directional cams -> display=%zu map markers\n",
                    ae.cameraCount(), ae.displayCameraCount());
    }

    // 7b. Dunhua S Rd Sec 2 Fast Lane -> Keelung Viaduct Ramp Regression
    {
        shiori::RouteOptions opts{};
        opts.vehicle = shiori::VehicleType::Car;
        opts.use_offline_traffic = false;
        const auto route = ctx.calculateRoute({121.5487, 25.0245}, {121.5382, 25.0121}, opts);
        ASSERT_TRUE(route.success, "Dunhua S -> Keelung Viaduct route failed");
        const bool is_osm_pack = (ctx.networkEpoch().find("osm") != std::string::npos);
        if (is_osm_pack) {
            bool found_ramp_entry = false;
            for (const auto& s : route.steps) {
                if (s.voice_key == "ramp_keep_right" || s.voice_key == "ramp_turn_right" || s.voice_key == "ramp_keep_left") {
                    found_ramp_entry = true;
                    break;
                }
            }
            ASSERT_TRUE(found_ramp_entry, "Expected ramp entry step on Dunhua S -> Keelung Viaduct route");
            std::printf("[PASS] Dunhua S -> Keelung Viaduct ramp (OSM): %.0fm, %zu steps\n",
                        route.total_distance_m, route.steps.size());
        } else {
            int keep_left_idx = -1, ramp_right_idx = -1;
            for (size_t i = 0; i < route.steps.size(); ++i) {
                if (route.steps[i].voice_key == "keep_left" && keep_left_idx < 0) keep_left_idx = static_cast<int>(i);
                if (route.steps[i].voice_key == "ramp_turn_right" && ramp_right_idx < 0) ramp_right_idx = static_cast<int>(i);
            }
            ASSERT_TRUE(keep_left_idx >= 0 && ramp_right_idx == keep_left_idx + 1,
                        "Expected sequential keep_left -> ramp_turn_right on Dunhua S fast lane to Keelung Viaduct ramp");
            std::printf("[PASS] Dunhua S -> Keelung Viaduct ramp: step[%d]=keep_left -> step[%d]=ramp_turn_right\n",
                        keep_left_idx, ramp_right_idx);
        }
    }

    // 7d. Kinmen County (negative TWD97 Easting) Snap & Car/Scooter Routing Regression
    {
        const auto ksnap = ctx.snapLocation({118.3186, 24.4332}, shiori::VehicleType::Car,
                                            shiori::RoadLayerFilter::Auto, false, 0.0, false);
        ASSERT_TRUE(ksnap.global_link_id != UINT32_MAX, "Kinmen snap failed (check SNET grid_min_x <= -33500)");
        shiori::RouteOptions opts{};
        opts.vehicle = shiori::VehicleType::Car;
        opts.use_offline_traffic = false;
        const auto kroute_car = ctx.calculateRoute({118.3186, 24.4332}, {118.4143, 24.4418}, opts);
        ASSERT_TRUE(kroute_car.success && kroute_car.total_distance_m > 5000.0,
                    "Kinmen Jincheng -> Jinhu Car route failed");
        opts.vehicle = shiori::VehicleType::Scooter;
        const auto kroute_scooter = ctx.calculateRoute({118.3186, 24.4332}, {118.3347, 24.4567}, opts);
        ASSERT_TRUE(kroute_scooter.success && kroute_scooter.total_distance_m > 1000.0,
                    "Kinmen Jincheng -> Jinning Scooter route failed");
        std::printf("[PASS] Kinmen County Routing: Car %.1f km, Scooter %.1f km\n",
                    kroute_car.total_distance_m / 1000.0, kroute_scooter.total_distance_m / 1000.0);
    }

    // 7e. Tiered Elevated Gore-Sibling Camera Alert (Cam 6932 on 13.25m Elevated On-Ramp 431598) & Guanyin Tunnel Section Speed
    {
        shiori::SnetRoadGraph rg;
        ASSERT_TRUE(rg.open(paths.routing_snet), "SnetRoadGraph open for 7e failed");
        shiori::SqliteAlertEngine ae;
        ASSERT_TRUE(ae.open(paths.alerts_sqlite, &rg), "SqliteAlertEngine open for 7e failed");
        if (const auto c6932 = ae.findCameraById(6932); c6932.has_value() && 431598u < rg.linkCount()) {
            const std::vector<uint32_t> ramp_route = {431598u, 16563u};
            const auto alerts = ae.findCamerasAlongRoute(rg, 431598u, true, 0.0, ramp_route, 0, 60.0, 600.0);
            bool fired_6932 = false;
            for (const auto& al : alerts) {
                if (al.camera.camera_id == 6932) { fired_6932 = true; break; }
            }
            ASSERT_TRUE(fired_6932, "Expected camera 6932 to fire via tiered elevated ramp gore binding on link 431598");
            std::printf("[PASS] Elevated Gore Sibling Alert: cam 6932 fired on elevated on-ramp 431598 (13.25m lateral)\n");
        }
        // Verify Guanyin Tunnel northbound section speed cameras (3889, 3890, 3911) are legally bound forward
        for (int32_t cid : {3889, 3890, 3911}) {
            if (const auto c = ae.findCameraById(cid); c.has_value() && c->global_link_id < rg.linkCount()) {
                const auto& lnk = rg.link(c->global_link_id);
                const bool dir_legal = c->forward_se ? lnk.allowSE() : lnk.allowES();
                ASSERT_TRUE(dir_legal, "Guanyin Tunnel section camera bound to illegal one-way direction");
            }
        }
        std::printf("[PASS] Guanyin Tunnel section camera bindings verified legal\n");
    }

    // 7c. Slow-Lane LaneConnector Entry Regression (Siyuan Rd UnderpassSurface -> LaneConnector -> SlowLane)
    {
        shiori::RouteOptions opts{};
        opts.vehicle = shiori::VehicleType::Car;
        opts.use_offline_traffic = false;
        // Siyuan Rd (link 1117717 -> 1118336 -> 1118334)
        const auto route = ctx.calculateRoute({121.4601, 25.0522}, {121.4606, 25.0545}, opts);
        if (route.success && route.total_distance_m < 500.0) {
            for (const auto& st : route.steps) {
                ASSERT_TRUE(!(st.voice_key == "turn_right" && st.road_name == "\xE6\x80\x9D\xE6\xBA\x90\xE8\xB7\xAF"),
                            "Same-road slow lane entry must not emit spurious turn_right");
            }
        }
        // Small alley arrival step must carry road_frc >= 7 for direction-independent alley arrival
        const auto alley_route = ctx.calculateRoute({121.5491, 25.0320}, {121.5465, 25.0290}, opts);
        ASSERT_TRUE(alley_route.success && !alley_route.steps.empty(), "Alley destination route failed");
        ASSERT_TRUE(alley_route.steps.back().road_frc >= 7, "Small alley arrival step must preserve road_frc >= 7");
        std::printf("[PASS] Small alley arrival step FRC=%u\n", alley_route.steps.back().road_frc);
    }

    // 8. Dual Vector Tiles: PMTiles Basemap + Dynamic Live MVT
    {
        constexpr double kPi = 3.14159265358979323846;
        const int z15_x = static_cast<int>(std::floor((121.564468 + 180.0) / 360.0 * (1 << 15)));
        const double lat_rad = 25.033964 * kPi / 180.0;
        const int z15_y = static_cast<int>(std::floor((1.0 - std::log(std::tan(lat_rad) + 1.0 / std::cos(lat_rad)) / kPi) * 0.5 * (1 << 15)));

        const auto t0 = std::chrono::steady_clock::now();
        const auto base_z15 = ctx.getBaseVectorTileMvt(15, z15_x, z15_y);
        const double base_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        ASSERT_TRUE(base_z15.size() > 500, "PMTiles z15 Taipei 101 tile empty");
        const std::string base15_bytes(reinterpret_cast<const char*>(base_z15.data()), base_z15.size());
        ASSERT_TRUE(base15_bytes.find("oneway") != std::string::npos,
                    "PMTiles z15 Taipei basemap tile must emit 'oneway' property for one-way streets");
        std::printf("[PASS] PMTiles z15 (%d,%d): %zu MVT bytes in %.3f ms (oneway=yes)\n", z15_x, z15_y, base_z15.size(), base_ms);

        const auto base_z10 = ctx.getBaseVectorTileMvt(10, z15_x >> 5, z15_y >> 5);
        ASSERT_TRUE(base_z10.size() > 100, "PMTiles z10 Taipei tile empty");
        std::printf("[PASS] PMTiles z10 (%d,%d): %zu MVT bytes\n", z15_x >> 5, z15_y >> 5, base_z10.size());

        const auto t1 = std::chrono::steady_clock::now();
        const auto live_z15 = ctx.getLiveVectorTileMvt(15, z15_x, z15_y, true);
        const double live_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t1).count();
        std::printf("[PASS] LiveTile z15 (%d,%d): %zu MVT bytes in %.3f ms\n", z15_x, z15_y, live_z15.size(), live_ms);

        // Verify z14 Taipei downtown live tile (emits traffic ribbons / section corridors)
        const auto live_z14 = ctx.getLiveVectorTileMvt(14, z15_x >> 1, z15_y >> 1, true);
        const std::string live14_bytes(reinterpret_cast<const char*>(live_z14.data()), live_z14.size());
        if (live14_bytes.find("traffic") != std::string::npos) {
            ASSERT_TRUE(live14_bytes.find("los_x10") != std::string::npos && live14_bytes.find("alpha") != std::string::npos,
                        "Traffic live tile must emit los_x10 and alpha keys for gradients & endpoint fades");
        }
        std::printf("[PASS] LiveTile z14 (%d,%d): %zu MVT bytes (has_traffic=%d)\n",
                    z15_x >> 1, z15_y >> 1, live_z14.size(),
                    live14_bytes.find("traffic") != std::string::npos ? 1 : 0);

        // Free-drive upcoming lane arrows check (Zhongxiao E Rd / Dunhua S Rd westbound)
        const auto lane_snap = ctx.snapLocation({121.5512, 25.0415}, shiori::VehicleType::Car,
                                                shiori::RoadLayerFilter::Auto, true, 270.0, false);
        ASSERT_TRUE(!lane_snap.upcoming_lane_arrows.empty(), "Expected upcoming free-drive lane arrows on Zhongxiao E Rd");
        std::printf("[PASS] Free-drive lane snap ('%s'): %zu upcoming lane arrows\n",
                    lane_snap.road_name.c_str(), lane_snap.upcoming_lane_arrows.size());
    }

    // 9. Junction Asset (.spack) round-trip + missing-key fallback check
    {
        const auto missing = ctx.copyJunctionAsset("definitely_missing_junction_key");
        ASSERT_TRUE(missing.empty(), "Missing junction key must return empty bytes for tactical fallback");
        if (!spack_path.empty()) {
            const auto hit = ctx.copyJunctionAsset("j_exw_0130");
            ASSERT_TRUE(hit.size() > 100, "Expected j_exw_0130 WebP asset in test .spack");
            std::printf("[PASS] SpackAssetReader lookup 'j_exw_0130': %zu bytes\n", hit.size());
        }
    }

    // 10. v3.3.1 Regression Suite: Contract C (Origin Pinning + road_frc) + SurfaceOnly Guard + Anti-Ping-Pong
    {
        shiori::SnetRoadGraph rg;
        ASSERT_TRUE(rg.open(paths.routing_snet), "SnetRoadGraph open for v3.3.1 tests failed");

        // Test C: RoadSnapResult.road_frc verification on L603104 (環河快速道路, frc=1) vs L27136 (環河南路三段, frc>=4)
        ASSERT_TRUE(603104u < rg.linkCount() && 27136u < rg.linkCount(),
                    "Expected links 603104 and 27136 in OSM routing.snet");
        const auto& lnk_expwy = rg.link(603104u);
        const auto& lnk_surf = rg.link(27136u);
        std::printf("[INFO] L603104 name='%s' frc=%u elev=%d | L27136 name='%s' frc=%u elev=%d\n",
                    rg.roadName(lnk_expwy.name_str_off).c_str(), lnk_expwy.frc, lnk_expwy.isElevated() ? 1 : 0,
                    rg.roadName(lnk_surf.name_str_off).c_str(), lnk_surf.frc, lnk_surf.isElevated() ? 1 : 0);

        auto midpointAndHeading = [&](uint32_t gl_id, shiori::Wgs84Coord& out_wgs, double& out_hdg) {
            const auto poly = rg.linkPolyline(gl_id);
            const size_t mid = poly.size() / 2;
            const auto& p0 = poly[mid > 0 ? mid - 1 : 0];
            const auto& p1 = poly[mid > 0 ? mid : (poly.size() > 1 ? 1 : 0)];
            const double mx = 0.5 * (p0.x + p1.x);
            const double my = 0.5 * (p0.y + p1.y);
            out_wgs = shiori::GeoProjection::twd97ToWgs84(mx, my);
            const double brg_se = shiori::GeoProjection::planarBearingDeg(p0.x, p0.y, p1.x, p1.y);
            const auto& cl = rg.link(gl_id);
            out_hdg = cl.allowSE() ? brg_se : std::fmod(brg_se + 180.0, 360.0);
        };

        {
            shiori::Wgs84Coord w_exp{}; double h_exp = 0.0;
            shiori::Wgs84Coord w_srf{}; double h_srf = 0.0;
            midpointAndHeading(603104u, w_exp, h_exp);
            midpointAndHeading(27136u, w_srf, h_srf);

            const auto snap_exp = ctx.snapLocation(w_exp, shiori::VehicleType::BigBike,
                                                   shiori::RoadLayerFilter::Auto, true, h_exp, false);
            const auto snap_srf = ctx.snapLocation(w_srf, shiori::VehicleType::BigBike,
                                                   shiori::RoadLayerFilter::Auto, true, h_srf, false);
            std::printf("[PASS] Test C road_frc: expwy link=%u ('%s', frc=%u, dist=%.1fm) | surf link=%u ('%s', frc=%u, dist=%.1fm)\n",
                        snap_exp.global_link_id, snap_exp.road_name.c_str(), snap_exp.road_frc, snap_exp.distance_m,
                        snap_srf.global_link_id, snap_srf.road_name.c_str(), snap_srf.road_frc, snap_srf.distance_m);
            ASSERT_TRUE(snap_exp.global_link_id == 603104u && snap_exp.road_frc == 1u,
                        "Expected snap on L603104 to report global_link_id=603104 and road_frc=1");
            ASSERT_TRUE(snap_srf.global_link_id == 27136u && snap_srf.road_frc >= 4u,
                        "Expected snap on L27136 to report global_link_id=27136 and road_frc>=4");
        }

        // Test A: Origin Link Pinning (環河南路三段 L27135/L27136) + SurfaceOnly Surface Expressway Guard
        {
            const shiori::Wgs84Coord orig_huanhe{121.492069, 25.022013};
            const shiori::Wgs84Coord orig_between_603104_27136{121.491250, 25.023350};
            const shiori::Wgs84Coord dest_banqiao{121.463700, 25.014300};

            // A1a: Pinned origin on L27135 at (25.022013, 121.492069) heading northbound (~338 deg)
            shiori::RouteOptions pin_opts{};
            pin_opts.vehicle = shiori::VehicleType::BigBike;
            pin_opts.has_pinned_origin_link = true;
            pin_opts.pinned_origin_link_id = 27135u;
            pin_opts.has_origin_heading = true;
            pin_opts.origin_heading_deg = 338.0;
            pin_opts.use_offline_traffic = true;
            pin_opts.has_eval_time = true;
            pin_opts.eval_mmdd = 1225;
            pin_opts.eval_hhmm = 1800;
            pin_opts.eval_weekday_bit = static_cast<uint8_t>(1u << 5); // Friday 18:00 peak

            const auto pinned_27135 = ctx.calculateRoute(orig_huanhe, dest_banqiao, pin_opts);
            ASSERT_TRUE(pinned_27135.success && !pinned_27135.link_ids.empty(),
                        "Test A1a pinned origin route (L27135) to Banqiao failed");
            ASSERT_TRUE(pinned_27135.link_ids.front() == 27135u,
                        "Test A1a pinned origin route must start directly on L27135");
            for (uint32_t lid : pinned_27135.link_ids) {
                ASSERT_TRUE(lid != 603104u, "Test A1a pinned route on L27135 must NOT jump onto L603104");
                ASSERT_TRUE(lid != 445401u, "Test A1a pinned route on L27135 must NOT zigzag through L445401");
            }

            // A1b: Even when GPS sits closer to L603104 than L27136, pinning L27136 MUST start on L27136!
            shiori::RouteOptions pin_27136_opts = pin_opts;
            pin_27136_opts.pinned_origin_link_id = 27136u;
            const auto pinned_27136 = ctx.calculateRoute(orig_between_603104_27136, dest_banqiao, pin_27136_opts);
            ASSERT_TRUE(pinned_27136.success && !pinned_27136.link_ids.empty(),
                        "Test A1b pinned origin route (L27136) to Banqiao failed");
            ASSERT_TRUE(pinned_27136.link_ids.front() == 27136u,
                        "Test A1b pinned origin route must start directly on L27136");
            for (uint32_t lid : pinned_27136.link_ids) {
                ASSERT_TRUE(lid != 603104u, "Test A1b pinned route on L27136 must NOT snap back to L603104");
                ASSERT_TRUE(lid != 445401u, "Test A1b pinned route on L27136 must NOT zigzag through L445401");
            }

            // A2: SurfaceOnly snap between L603104 (frc=1, elev=0) and L27136 (frc=5, elev=0)
            // Auto snaps to closer L603104, whereas SurfaceOnly must prefer L27136 (road_frc >= 2)!
            const auto auto_snap = ctx.snapLocation(orig_between_603104_27136, shiori::VehicleType::BigBike,
                                                    shiori::RoadLayerFilter::Auto, true, 338.0, false);
            const auto surf_snap = ctx.snapLocation(orig_between_603104_27136, shiori::VehicleType::BigBike,
                                                    shiori::RoadLayerFilter::SurfaceOnly, true, 338.0, false);
            ASSERT_TRUE(surf_snap.distance_m >= 0.0 && surf_snap.road_frc >= 2u && surf_snap.global_link_id != 603104u,
                        "Test A2 SurfaceOnly snap near L27136/L603104 must NOT hijack onto at-grade expressway L603104");

            // A3: Far (>55m) pinned link must cleanly fall back to normal snapToRoad
            shiori::RouteOptions far_pin_opts = pin_opts;
            far_pin_opts.pinned_origin_link_id = 27136u; // 99.8m away from orig_huanhe
            const auto fb_route = ctx.calculateRoute(orig_huanhe, dest_banqiao, far_pin_opts);
            ASSERT_TRUE(fb_route.success && !fb_route.link_ids.empty() && fb_route.link_ids.front() != 27136u,
                        "Test A3 far pinned origin link (>55m) must fall back cleanly to snapToRoad");

            std::printf("[PASS] Test A Origin Pinning & SurfaceOnly: L27135->Banqiao (%.1fkm, %zu steps) | L27136->Banqiao (%.1fkm, %zu steps) | Auto=%u(frc=%u,%.1fm) vs SurfaceOnly=%u('%s',frc=%u,%.1fm)\n",
                        pinned_27135.total_distance_m / 1000.0, pinned_27135.steps.size(),
                        pinned_27136.total_distance_m / 1000.0, pinned_27136.steps.size(),
                        auto_snap.global_link_id, auto_snap.road_frc, auto_snap.distance_m,
                        surf_snap.global_link_id, surf_snap.road_name.c_str(), surf_snap.road_frc, surf_snap.distance_m);
        }

        // Test B: Anti-Ping-Pong Expressway/Freeway Routing under Weekday 18:00 Peak Offline Traffic
        {
            auto countSameCorridorPingPongs = [&](const std::vector<uint32_t>& links) -> int {
                int ping_pongs = 0;
                std::string last_corridor;
                bool currently_on_high = false;
                bool exited_to_surface_or_ramp = false;
                for (uint32_t lid : links) {
                    const auto& cl = rg.link(lid);
                    const bool is_high_main = (cl.frc <= 1u && !cl.isRamp());
                    const bool is_exit_surface_or_ramp = (cl.isRamp() || (!cl.isElevated() && cl.frc >= 2u));
                    if (is_high_main) {
                        const std::string cname = rg.roadName(cl.name_str_off);
                        if (!currently_on_high && exited_to_surface_or_ramp && !cname.empty() && cname == last_corridor) {
                            ++ping_pongs;
                        }
                        if (!cname.empty()) {
                            last_corridor = cname;
                        }
                        currently_on_high = true;
                        exited_to_surface_or_ramp = false;
                    } else if (is_exit_surface_or_ramp) {
                        if (currently_on_high) {
                            currently_on_high = false;
                            exited_to_surface_or_ramp = true;
                        }
                    }
                }
                return ping_pongs;
            };

            struct CorridorCase {
                const char* label;
                shiori::Wgs84Coord orig;
                shiori::Wgs84Coord dest;
                shiori::VehicleType vehicle;
                double heading_deg;
                bool has_heading;
            };
            const CorridorCase cases[] = {
                {"Huanhe Expwy (Car)",    {121.5015, 25.0485}, {121.4820, 25.0160}, shiori::VehicleType::Car,     195.0, true},
                {"Huanhe Expwy (BigBike)",{121.4960, 25.0330}, {121.4637, 25.0143}, shiori::VehicleType::BigBike, 200.0, true},
                {"TW64 Wugu->ZH (Car)",   {121.4545, 25.0955}, {121.4980, 24.9960}, shiori::VehicleType::Car,     150.0, true},
                {"TW64 Wugu->ZH (BigBike)",{121.4545, 25.0955},{121.4980, 24.9960}, shiori::VehicleType::BigBike, 150.0, true},
                {"TW64 Wugu->XD (BigBike)",{121.4385, 25.0840},{121.5175, 24.9915}, shiori::VehicleType::BigBike, 145.0, true},
                {"Civic Viaduct (Car)",   {121.5170, 25.0475}, {121.5820, 25.0485}, shiori::VehicleType::Car,      90.0, true},
                {"Jianguo Viaduct (Car)", {121.5370, 25.0685}, {121.5372, 25.0215}, shiori::VehicleType::Car,     180.0, true},
                {"Freeway N1 (Car)",      {121.5680, 25.0720}, {121.2400, 24.9600}, shiori::VehicleType::Car,     250.0, true},
            };

            for (const auto& tc : cases) {
                shiori::RouteOptions opts{};
                opts.vehicle = tc.vehicle;
                opts.has_origin_heading = tc.has_heading;
                opts.origin_heading_deg = tc.heading_deg;
                opts.use_offline_traffic = true;
                opts.has_eval_time = true;
                opts.eval_mmdd = 1225;
                opts.eval_hhmm = 1800;
                opts.eval_weekday_bit = static_cast<uint8_t>(1u << 5); // Friday 18:00 peak

                const auto route = ctx.calculateRoute(tc.orig, tc.dest, opts);
                ASSERT_TRUE(route.success && !route.link_ids.empty(), "Test B corridor route failed");
                const int pp = countSameCorridorPingPongs(route.link_ids);
                std::printf("[PASS] Test B %-24s: %.1f km, %.1f min (delay %.1fs), %zu steps, ping_pong=%d\n",
                            tc.label, route.total_distance_m / 1000.0, route.total_duration_sec / 60.0,
                            route.traffic_delay_sec, route.steps.size(), pp);
                if (pp > 0) {
                    std::string prev_n;
                    uint8_t prev_frc = 255;
                    bool prev_r = false;
                    for (size_t i = 0; i < route.link_ids.size(); ++i) {
                        const uint32_t lid = route.link_ids[i];
                        const auto& cl = rg.link(lid);
                        const std::string nm = rg.roadName(cl.name_str_off);
                        if (nm != prev_n || cl.frc != prev_frc || cl.isRamp() != prev_r) {
                            std::printf("   idx=%zu L%u '%s' frc=%u ramp=%d elev=%d len=%um\n",
                                        i, lid, nm.c_str(), cl.frc, cl.isRamp() ? 1 : 0, cl.isElevated() ? 1 : 0, cl.length_m);
                            prev_n = nm; prev_frc = cl.frc; prev_r = cl.isRamp();
                        }
                    }
                }
                ASSERT_TRUE(pp == 0, "Test B detected expressway/freeway exit-and-reenter ping-pong under peak traffic");
            }
        }
    }

    // 11. v3.4.1 Regression Suite: Fast/Slow Lane Camera Dedup + Display Merge + Forward Start Heading & Origin Continuity
    {
        shiori::SnetRoadGraph rg;
        ASSERT_TRUE(rg.open(paths.routing_snet), "SnetRoadGraph open for v3.4.1 tests failed");
        shiori::SqliteAlertEngine ae;
        ASSERT_TRUE(ae.open(paths.alerts_sqlite, &rg), "SqliteAlertEngine open for v3.4.1 tests failed");

        // 11a. Zhonghe Zhongzheng Rd #301 (24.993733, 121.493244, heading ~93 deg eastbound):
        //      cams 1819 & 1823 (mobile_speed 50 eastbound) must dedup to 1 approaching alert and 1 display marker;
        //      cams 1813 & 1814 (mobile_speed 50 westbound) must merge to 1 separate westbound display marker!
        {
            const shiori::Wgs84Coord zhongzheng_pos{121.493244, 24.993733};
            const auto approaching = ae.findApproaching(zhongzheng_pos, 93.0, 55.0, 400.0);
            int approach_mob50_eb = 0;
            for (const auto& al : approaching) {
                if (al.camera.camera_type == shiori::CameraType::MobileSpeed && al.camera.speed_limit_kmh == 50u) {
                    ++approach_mob50_eb;
                }
            }
            ASSERT_TRUE(approach_mob50_eb == 1,
                        "Test 11a findApproaching at Zhongzheng Rd 301 must deduplicate cams 1819 & 1823 into 1 mobile_speed 50 alert");

            const auto zz_twd = shiori::GeoProjection::wgs84ToTwd97(zhongzheng_pos.lon, zhongzheng_pos.lat);
            const auto snap_eb = rg.snapToRoad(zz_twd.x, zz_twd.y, shiori::VehicleType::Car,
                                               shiori::RoadLayerFilter::SurfaceOnly, 80.0, 93.0, false);
            ASSERT_TRUE(snap_eb.has_value(), "Test 11a snap at Zhongzheng Rd 301 failed");
            std::printf("[INFO] Test 11a snap_eb: link=%u ('%s') elev=%d fwd=%d frac=%.3f\n",
                        snap_eb->global_link_id, rg.roadName(rg.link(snap_eb->global_link_id).name_str_off).c_str(),
                        snap_eb->is_elevated ? 1 : 0, snap_eb->snapped_forward_se ? 1 : 0, snap_eb->fraction_along_link);
            const auto corr_alerts = ae.findCamerasAlongRoadCorridor(
                rg, snap_eb->global_link_id, snap_eb->snapped_forward_se, snap_eb->fraction_along_link, 55.0, 500.0);
            int corr_mob50_eb = 0;
            for (const auto& al : corr_alerts) {
                std::printf("[INFO]   corridor alert: cam=%d type=%u spd=%u dist=%.1fm link=%u\n",
                            al.camera.camera_id, static_cast<unsigned>(al.camera.camera_type),
                            al.camera.speed_limit_kmh, al.distance_m, al.camera.global_link_id);
                if (al.camera.camera_type == shiori::CameraType::MobileSpeed && al.camera.speed_limit_kmh == 50u) {
                    ++corr_mob50_eb;
                }
            }
            ASSERT_TRUE(corr_mob50_eb == 1,
                        "Test 11a findCamerasAlongRoadCorridor at Zhongzheng Rd 301 must deduplicate cams 1819 & 1823 into 1 alert");

            const shiori::Twd97Box box{zz_twd.x - 350.0, zz_twd.y - 350.0, zz_twd.x + 350.0, zz_twd.y + 350.0};
            const auto disp_cams = ae.collectDisplayCamerasInTwd97Box(box);
            int disp_mob50_eb = 0, disp_mob50_wb = 0;
            for (const auto& c : disp_cams) {
                if (c.camera_type == shiori::CameraType::MobileSpeed && c.speed_limit_kmh == 50u) {
                    if (c.heading_deg >= 45.0 && c.heading_deg <= 135.0) ++disp_mob50_eb;
                    else if (c.heading_deg >= 225.0 && c.heading_deg <= 315.0) ++disp_mob50_wb;
                }
            }
            ASSERT_TRUE(disp_mob50_eb == 1 && disp_mob50_wb == 1,
                        "Test 11a collectDisplayCamerasInTwd97Box must yield 1 eastbound and 1 westbound red-50 marker");

            const auto d1819 = ae.findDisplayCameraById(1819);
            const auto d1823 = ae.findDisplayCameraById(1823);
            const auto d1813 = ae.findDisplayCameraById(1813);
            const auto d1814 = ae.findDisplayCameraById(1814);
            ASSERT_TRUE(d1819.has_value() && d1823.has_value() && d1819->camera_id == d1823->camera_id,
                        "Test 11a cams 1819 & 1823 must map to the same merged display marker");
            ASSERT_TRUE(d1813.has_value() && d1814.has_value() && d1813->camera_id == d1814->camera_id &&
                        d1813->camera_id != d1819->camera_id,
                        "Test 11a westbound cams 1813 & 1814 must merge together and stay separate from eastbound 1819/1823");
            std::printf("[PASS] Test 11a Zhongzheng Rd 301 Dedup: approach_eb=%d, corridor_eb=%d, display_eb=%d, display_wb=%d (total raw=%zu -> display=%zu)\n",
                        approach_mob50_eb, corr_mob50_eb, disp_mob50_eb, disp_mob50_wb,
                        ae.cameraCount(), ae.displayCameraCount());
        }

        // 11b. Non-merge guard: SectionStart/SectionEnd and different-type/different-speed cameras must NEVER be merged
        {
            const auto d1815 = ae.findDisplayCameraById(1815);
            const auto d1816 = ae.findDisplayCameraById(1816);
            const auto d1817 = ae.findDisplayCameraById(1817);
            ASSERT_TRUE(d1815.has_value() && d1815->camera_id == 1815 &&
                        d1816.has_value() && d1816->camera_id == 1816 &&
                        d1817.has_value() && d1817->camera_id == 1817,
                        "Test 11b section gates 1815/1817 and fixed_speed 1816 must never merge");
            size_t section_checked = 0;
            for (const auto& c : ae.allCameras()) {
                if (c.isSection()) {
                    const auto dc = ae.findDisplayCameraById(c.camera_id);
                    ASSERT_TRUE(dc.has_value() && dc->camera_id == c.camera_id,
                                "Test 11b every SectionStart/SectionEnd camera must stay 1:1 unmerged");
                    ++section_checked;
                }
            }
            std::printf("[PASS] Test 11b Non-Merge Guard: verified %zu section gates 1:1 unmerged & distinct types/limits preserved\n",
                        section_checked);
        }

        // 11c. Forward-heading start preference (is_reroute=false) & stop-line origin geometry continuity
        {
            // Find a genuine two-way urban grid arterial link near Heping E Rd Sec 2 (25.0265, 121.5435)
            const auto grid_twd = shiori::GeoProjection::wgs84ToTwd97(121.5435, 25.0265);
            const auto grid_snap = rg.snapToRoad(grid_twd.x, grid_twd.y, shiori::VehicleType::Car,
                                                 shiori::RoadLayerFilter::Auto, 120.0, std::nullopt, false);
            ASSERT_TRUE(grid_snap.has_value(), "Test 11c snap on urban grid failed");
            uint32_t bidir_gl = grid_snap->global_link_id;
            if (!(rg.link(bidir_gl).allowSE() && rg.link(bidir_gl).allowES() && rg.link(bidir_gl).length_m >= 40u)) {
                std::vector<uint32_t> nearby;
                rg.collectLinksInTwd97Box({grid_twd.x - 250.0, grid_twd.y - 250.0, grid_twd.x + 250.0, grid_twd.y + 250.0}, nearby);
                for (uint32_t gl : nearby) {
                    const auto& l = rg.link(gl);
                    if (l.allowSE() && l.allowES() && l.length_m >= 40u && l.frc >= 3u && l.frc <= 6u) {
                        bidir_gl = gl;
                        break;
                    }
                }
            }
            const auto& blnk = rg.link(bidir_gl);
            ASSERT_TRUE(blnk.allowSE() && blnk.allowES(), "Test 11c expected two-way arterial link");
            const auto bpoly = rg.linkPolyline(bidir_gl);
            ASSERT_TRUE(bpoly.size() >= 2, "Test 11c expected polyline >= 2 pts");
            const shiori::Twd97Coord mid_pt{0.5 * (bpoly.front().x + bpoly.back().x), 0.5 * (bpoly.front().y + bpoly.back().y)};
            const double brg_se = shiori::GeoProjection::planarBearingDeg(bpoly.front().x, bpoly.front().y, bpoly.back().x, bpoly.back().y);
            const double rad_se = brg_se * 3.14159265358979323846 / 180.0;
            // Place destination ~260m directly BEHIND the SE-facing car so without strong heading bias it would U-turn immediately
            const shiori::Wgs84Coord orig_mid = shiori::GeoProjection::twd97ToWgs84(mid_pt.x, mid_pt.y);
            const shiori::Wgs84Coord dest_behind = shiori::GeoProjection::twd97ToWgs84(
                mid_pt.x - std::sin(rad_se) * 260.0, mid_pt.y - std::cos(rad_se) * 260.0);

            shiori::RouteOptions fwd_opts{};
            fwd_opts.vehicle = shiori::VehicleType::Car;
            fwd_opts.is_reroute = false;
            fwd_opts.has_origin_heading = true;
            fwd_opts.origin_heading_deg = brg_se;
            fwd_opts.has_pinned_origin_link = true;
            fwd_opts.pinned_origin_link_id = bidir_gl;
            fwd_opts.use_offline_traffic = false;

            const auto fwd_route = ctx.calculateRoute(orig_mid, dest_behind, fwd_opts);
            ASSERT_TRUE(fwd_route.success && fwd_route.geometry.size() >= 2, "Test 11c forward-heading start route failed");
            const auto g0 = shiori::GeoProjection::wgs84ToTwd97(fwd_route.geometry[0].lon, fwd_route.geometry[0].lat);
            const auto g1 = shiori::GeoProjection::wgs84ToTwd97(fwd_route.geometry[1].lon, fwd_route.geometry[1].lat);
            const double depart_brg = shiori::GeoProjection::planarBearingDeg(g0.x, g0.y, g1.x, g1.y);
            const double depart_err = std::abs(std::fmod(depart_brg - brg_se + 540.0, 360.0) - 180.0);
            std::printf("[INFO] Test 11c bidir_gl=%u ('%s', len=%um, frc=%u) brg_se=%.1f depart_brg=%.1f err=%.1f dist=%.0fm dur=%.1fs links=%zu\n",
                        bidir_gl, rg.roadName(blnk.name_str_off).c_str(), blnk.length_m, blnk.frc,
                        brg_se, depart_brg, depart_err, fwd_route.total_distance_m, fwd_route.total_duration_sec, fwd_route.link_ids.size());
            ASSERT_TRUE(depart_err <= 45.0,
                        "Test 11c start navigation (is_reroute=false) with origin_heading_deg must depart forward, not reverse immediately");

            // Stop-line continuity check: start ~1.5m before the exit vertex of `bidir_gl` (start_f ~= 0.98)
            const double total_b = shiori::GeoProjection::planarDistance(bpoly.front().x, bpoly.front().y, bpoly.back().x, bpoly.back().y);
            const double near_end_f = std::clamp(1.0 - 1.5 / std::max(total_b, 5.0), 0.90, 0.99);
            const shiori::Twd97Coord stop_twd{
                bpoly.front().x + near_end_f * (bpoly.back().x - bpoly.front().x),
                bpoly.front().y + near_end_f * (bpoly.back().y - bpoly.front().y)
            };
            const shiori::Wgs84Coord stop_wgs = shiori::GeoProjection::twd97ToWgs84(stop_twd.x, stop_twd.y);
            const shiori::Wgs84Coord dest_ahead = shiori::GeoProjection::twd97ToWgs84(
                bpoly.back().x + std::sin(rad_se) * 350.0, bpoly.back().y + std::cos(rad_se) * 350.0);

            const auto stop_route = ctx.calculateRoute(stop_wgs, dest_ahead, fwd_opts);
            ASSERT_TRUE(stop_route.success && stop_route.geometry.size() >= 2, "Test 11c stop-line route failed");
            const auto sg0 = shiori::GeoProjection::wgs84ToTwd97(stop_route.geometry[0].lon, stop_route.geometry[0].lat);
            const auto sg1 = shiori::GeoProjection::wgs84ToTwd97(stop_route.geometry[1].lon, stop_route.geometry[1].lat);
            // Project stop_twd onto bpoly to get exact expected projected point
            double exp_d = 1e9;
            shiori::Twd97Coord exp_proj = bpoly.back();
            for (size_t k = 0; k + 1 < bpoly.size(); ++k) {
                const double vx = bpoly[k + 1].x - bpoly[k].x, vy = bpoly[k + 1].y - bpoly[k].y, l2 = vx * vx + vy * vy;
                const double t = (l2 > 1e-6) ? std::clamp(((stop_twd.x - bpoly[k].x) * vx + (stop_twd.y - bpoly[k].y) * vy) / l2, 0.0, 1.0) : 0.0;
                const double px = bpoly[k].x + t * vx, py = bpoly[k].y + t * vy;
                const double d = std::hypot(stop_twd.x - px, stop_twd.y - py);
                if (d < exp_d) { exp_d = d; exp_proj = {px, py}; }
            }
            const double front_err_m = shiori::GeoProjection::planarDistance(sg0.x, sg0.y, exp_proj.x, exp_proj.y);
            const double first_seg_m = shiori::GeoProjection::planarDistance(sg0.x, sg0.y, sg1.x, sg1.y);
            ASSERT_TRUE(front_err_m < 0.5, "Test 11c res.geometry.front() must align accurately with s_snap->projected_pt");
            ASSERT_TRUE(first_seg_m >= 0.05, "Test 11c opening geometry segment must not emit zero-length duplicate vertex");
            std::printf("[PASS] Test 11c Forward Start & Stop-Line Continuity: link=%u depart_err=%.1fdeg, front_err=%.3fm, first_seg=%.2fm\n",
                        bidir_gl, depart_err, front_err_m, first_seg_m);
        }
    }

    // Test 12: v3.5.0 3D Junction Elevation & Smooth Ramp Reconstruction
    {
        shiori::SnetRoadGraph rg;
        ASSERT_TRUE(rg.open(pack_dir / "routing.snet"), "Test 12 SnetRoadGraph open failed");
        shiori::RouteOptions car_opts{};
        car_opts.vehicle = shiori::VehicleType::Car;
        car_opts.use_offline_traffic = false;
        const auto r_car = ctx.calculateRoute({121.564468, 25.033964}, {120.302558, 22.639762}, car_opts);
        ASSERT_TRUE(r_car.success && r_car.link_ids.size() > 10, "Test 12 Taipei->Kaohsiung Car route failed");

        auto verifyGeomInvariants = [](const shiori::JunctionLocalGeometry& geom, const char* tag) -> int {
            ASSERT_TRUE(!geom.segments.empty(), "Test 12 expected non-empty junction segments");
            ASSERT_TRUE(geom.active_route_z.size() * 2 == geom.active_route_xy.size(),
                        "Test 12 active_route_z must be 1:1 with active_route_xy");
            double max_route_slope = 0.0;
            for (size_t k = 0; k < geom.active_route_z.size(); ++k) {
                ASSERT_TRUE(std::isfinite(geom.active_route_xy[k * 2]) &&
                            std::isfinite(geom.active_route_xy[k * 2 + 1]) &&
                            std::isfinite(geom.active_route_z[k]),
                            "Test 12 active_route has NaN/Inf");
                if (k > 0) {
                    const double ds = std::hypot(
                        static_cast<double>(geom.active_route_xy[k * 2] - geom.active_route_xy[(k - 1) * 2]),
                        static_cast<double>(geom.active_route_xy[k * 2 + 1] - geom.active_route_xy[(k - 1) * 2 + 1]));
                    if (ds >= 0.05) {
                        const double slope = std::abs(static_cast<double>(geom.active_route_z[k] - geom.active_route_z[k - 1])) / ds;
                        max_route_slope = std::max(max_route_slope, slope);
                        ASSERT_TRUE(slope <= 0.16, "Test 12 active_route slope exceeded 0.16");
                    }
                }
            }
            double max_seg_slope = 0.0;
            for (const auto& seg : geom.segments) {
                ASSERT_TRUE(seg.local_z.size() * 2 == seg.local_xy.size(),
                            "Test 12 seg.local_z must be 1:1 with seg.local_xy");
                ASSERT_TRUE(seg.base_tier >= -1 && seg.base_tier <= 1,
                            "Test 12 seg.base_tier must be in [-1, +1]");
                for (size_t k = 0; k < seg.local_z.size(); ++k) {
                    ASSERT_TRUE(std::isfinite(seg.local_xy[k * 2]) &&
                                std::isfinite(seg.local_xy[k * 2 + 1]) &&
                                std::isfinite(seg.local_z[k]),
                                "Test 12 segment vertex has NaN/Inf");
                    if (k > 0) {
                        const double ds = std::hypot(
                            static_cast<double>(seg.local_xy[k * 2] - seg.local_xy[(k - 1) * 2]),
                            static_cast<double>(seg.local_xy[k * 2 + 1] - seg.local_xy[(k - 1) * 2 + 1]));
                        if (ds >= 0.05) {
                            const double slope = std::abs(static_cast<double>(seg.local_z[k] - seg.local_z[k - 1])) / ds;
                            max_seg_slope = std::max(max_seg_slope, slope);
                            ASSERT_TRUE(slope <= 0.16, "Test 12 segment slope exceeded 0.16");
                        }
                    }
                }
            }
            std::printf("[INFO] Test 12 (%s): segs=%zu route_pts=%zu max_seg_slope=%.4f max_route_slope=%.4f\n",
                        tag, geom.segments.size(), geom.active_route_z.size(), max_seg_slope, max_route_slope);
            return 0;
        };

        // 12a: Real ramp-to-elevated junction along Taipei -> Kaohsiung car route
        size_t ramp_joint_idx = SIZE_MAX;
        for (size_t i = 0; i + 1 < r_car.link_ids.size(); ++i) {
            const auto& l0 = rg.link(r_car.link_ids[i]);
            const auto& l1 = rg.link(r_car.link_ids[i + 1]);
            if ((l0.isRamp() && !l1.isRamp() && l1.isElevated()) ||
                (!l0.isRamp() && l0.isElevated() && l1.isRamp())) {
                ramp_joint_idx = i;
                break;
            }
        }
        ASSERT_TRUE(ramp_joint_idx != SIZE_MAX, "Test 12a expected a ramp-to-elevated joint on Taipei->Kaohsiung route");
        const uint32_t rj_l0 = r_car.link_ids[ramp_joint_idx];
        const uint32_t rj_l1 = r_car.link_ids[ramp_joint_idx + 1];
        const auto& lnk0 = rg.link(rj_l0);
        const auto& lnk1 = rg.link(rj_l1);
        const uint32_t shared_nd = (lnk0.v_node == lnk1.u_node || lnk0.v_node == lnk1.v_node) ? lnk0.v_node : lnk0.u_node;
        const auto& snd = rg.node(shared_nd);
        const shiori::Wgs84Coord joint_wgs = shiori::GeoProjection::twd97ToWgs84(snd.x, snd.y);
        const auto jpoly0 = rg.linkPolyline(rj_l0);
        const double joint_hdg = (jpoly0.size() >= 2)
            ? shiori::GeoProjection::planarBearingDeg(jpoly0.front().x, jpoly0.front().y, jpoly0.back().x, jpoly0.back().y)
            : 0.0;

        const auto geom_ramp = rg.extractJunctionLocalGeometry(joint_wgs, joint_hdg, 180.0, r_car.link_ids, ramp_joint_idx);
        if (verifyGeomInvariants(geom_ramp, "ramp_to_elevated") != 0) return 1;

        // Verify ramp and adjacent elevated mainline share exact elevation at the shared junction node (zero discontinuity)
        const shiori::JunctionLocalSegment* seg0 = nullptr;
        const shiori::JunctionLocalSegment* seg1 = nullptr;
        for (const auto& s : geom_ramp.segments) {
            if (s.link_id == rj_l0) seg0 = &s;
            if (s.link_id == rj_l1) seg1 = &s;
        }
        ASSERT_TRUE(seg0 != nullptr && seg1 != nullptr, "Test 12a expected both joint links in extracted segments");
        ASSERT_TRUE(seg0->road_form == lnk0.road_form && seg1->road_form == lnk1.road_form,
                    "Test 12a seg.road_form must mirror SnetLink::road_form");
        const float z0_at_joint = (lnk0.v_node == shared_nd) ? seg0->local_z.back() : seg0->local_z.front();
        const float z1_at_joint = (lnk1.u_node == shared_nd) ? seg1->local_z.front() : seg1->local_z.back();
        const float joint_gap = std::abs(z0_at_joint - z1_at_joint);
        std::printf("[PASS] Test 12a Ramp-Mainline Continuity: l0=%u(ramp=%d,z=%.2f) <-> l1=%u(elev=%d,z=%.2f) gap=%.4fm\n",
                    rj_l0, lnk0.isRamp() ? 1 : 0, z0_at_joint, rj_l1, lnk1.isElevated() ? 1 : 0, z1_at_joint, joint_gap);
        ASSERT_TRUE(joint_gap <= 0.05f, "Test 12a ramp-to-mainline junction must have zero vertical cliff step");
        ASSERT_TRUE(z0_at_joint >= 5.5f && z1_at_joint >= 5.5f,
                    "Test 12a elevated mainline + ramp joint must anchor near +6.5m");

        // Verify active_route_z matches corresponding on-route segment vertices (0.00m mismatch)
        float max_route_seg_diff = 0.0f;
        for (size_t k = 0; k < seg0->local_z.size(); ++k) {
            const float sx = seg0->local_xy[k * 2];
            const float sy = seg0->local_xy[k * 2 + 1];
            float best_d2 = 1e18f;
            float best_dz = 0.0f;
            for (size_t rk = 0; rk < geom_ramp.active_route_z.size(); ++rk) {
                const float dx = geom_ramp.active_route_xy[rk * 2] - sx;
                const float dy = geom_ramp.active_route_xy[rk * 2 + 1] - sy;
                const float d2 = dx * dx + dy * dy;
                if (d2 < best_d2) {
                    best_d2 = d2;
                    best_dz = std::abs(geom_ramp.active_route_z[rk] - seg0->local_z[k]);
                }
            }
            if (best_d2 < 0.01f) {
                max_route_seg_diff = std::max(max_route_seg_diff, best_dz);
            }
        }
        ASSERT_TRUE(max_route_seg_diff <= 0.05f, "Test 12a active_route_z must match on-route seg.local_z");

        // 12b: Single-link Bridge/Overpass arch protection (both endpoints anchored on 0m surface)
        uint32_t single_bridge_gl = UINT32_MAX;
        const auto adj_edges = rg.adjEdges();
        auto nodeTouchesSurfaceNonRamp = [&](uint32_t nid) -> bool {
            const auto& nd = rg.node(nid);
            for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                const auto& ed = adj_edges[ei];
                const auto& l = rg.link(ed.link_id);
                if (!l.isRamp() && !l.isElevated() && !l.isTunnel() &&
                    !l.isUnderpass() && !l.isTrueTunnel() &&
                    l.form() != shiori::SnetRoadForm::SmallBridge &&
                    l.form() != shiori::SnetRoadForm::Bridge &&
                    l.form() != shiori::SnetRoadForm::Overpass) {
                    return true;
                }
            }
            return false;
        };
        for (uint32_t gl = 0; gl < rg.linkCount(); ++gl) {
            const auto& l = rg.link(gl);
            const auto rf = l.form();
            if ((rf == shiori::SnetRoadForm::Bridge || rf == shiori::SnetRoadForm::Overpass) &&
                !l.isRamp() && l.length_m >= 60u && l.length_m <= 240u &&
                nodeTouchesSurfaceNonRamp(l.u_node) && nodeTouchesSurfaceNonRamp(l.v_node)) {
                single_bridge_gl = gl;
                break;
            }
        }
        ASSERT_TRUE(single_bridge_gl != UINT32_MAX, "Test 12b expected a real single-link Bridge/Overpass with 0m surface ends");
        const auto& br_lnk = rg.link(single_bridge_gl);
        const auto br_poly = rg.linkPolyline(single_bridge_gl);
        const double br_mx = 0.5 * (br_poly.front().x + br_poly.back().x);
        const double br_my = 0.5 * (br_poly.front().y + br_poly.back().y);
        const double br_hdg = shiori::GeoProjection::planarBearingDeg(br_poly.front().x, br_poly.front().y, br_poly.back().x, br_poly.back().y);
        const shiori::Wgs84Coord br_center = shiori::GeoProjection::twd97ToWgs84(br_mx, br_my);
        const std::vector<uint32_t> br_route = {single_bridge_gl};
        const auto geom_bridge = rg.extractJunctionLocalGeometry(br_center, br_hdg, 200.0, br_route, 0);
        if (verifyGeomInvariants(geom_bridge, "single_link_bridge_arch") != 0) return 1;

        const shiori::JunctionLocalSegment* br_seg = nullptr;
        for (const auto& s : geom_bridge.segments) {
            if (s.link_id == single_bridge_gl) {
                br_seg = &s;
                break;
            }
        }
        ASSERT_TRUE(br_seg != nullptr, "Test 12b expected bridge link in extracted segments");
        ASSERT_TRUE(br_seg->local_z.size() >= 5, "Test 12b single-link bridge must have >= 5 vertices for arch shaping");
        ASSERT_TRUE(std::abs(br_seg->local_z.front()) <= 0.1f && std::abs(br_seg->local_z.back()) <= 0.1f,
                    "Test 12b single-link bridge ends must anchor smoothly at 0m surface");
        const float br_max_z = *std::max_element(br_seg->local_z.begin(), br_seg->local_z.end());
        const float route_max_z = *std::max_element(geom_bridge.active_route_z.begin(), geom_bridge.active_route_z.end());
        std::printf("[PASS] Test 12b Single-Link Bridge Arch: gl=%u len=%um form=%u pts=%zu ends=(%.2f,%.2f) peak_z=%.2fm route_peak_z=%.2fm\n",
                    single_bridge_gl, br_lnk.length_m, br_lnk.road_form, br_seg->local_z.size(),
                    br_seg->local_z.front(), br_seg->local_z.back(), br_max_z, route_max_z);
        ASSERT_TRUE(br_max_z > 2.5f, "Test 12b single-link bridge mid-span must arch > 2.5m (must NOT be flattened to 0m!)");
        ASSERT_TRUE(std::abs(br_max_z - route_max_z) <= 0.05f,
                    "Test 12b active_route_z must match single-link bridge arch peak");

        // 12c: Multi-segment ramp transition (surface 0m -> ramp -> elevated +6.5m) on Taipei -> Kaohsiung route
        {
            size_t ramp_surf_to_elev_idx = SIZE_MAX;
            for (size_t i = 0; i < r_car.link_ids.size(); ++i) {
                if (!rg.link(r_car.link_ids[i]).isRamp()) continue;
                bool has_surf_nearby = false;
                bool has_elev_nearby = false;
                const size_t lo = (i > 6) ? (i - 6) : 0;
                const size_t hi = std::min(r_car.link_ids.size(), i + 7);
                for (size_t j = lo; j < hi; ++j) {
                    const auto& l = rg.link(r_car.link_ids[j]);
                    if (!l.isRamp() && !l.isElevated() && !l.isTunnel()) has_surf_nearby = true;
                    if (!l.isRamp() && l.isElevated()) has_elev_nearby = true;
                }
                if (has_surf_nearby && has_elev_nearby) {
                    ramp_surf_to_elev_idx = i;
                    break;
                }
            }
            ASSERT_TRUE(ramp_surf_to_elev_idx != SIZE_MAX,
                        "Test 12c expected a surface->ramp->elevated transition on Taipei->Kaohsiung route");
            const auto rp = rg.linkPolyline(r_car.link_ids[ramp_surf_to_elev_idx]);
            const shiori::Wgs84Coord r_ctr = shiori::GeoProjection::twd97ToWgs84(
                0.5 * (rp.front().x + rp.back().x), 0.5 * (rp.front().y + rp.back().y));
            const double r_hdg = shiori::GeoProjection::planarBearingDeg(rp.front().x, rp.front().y, rp.back().x, rp.back().y);
            const auto geom_k = rg.extractJunctionLocalGeometry(r_ctr, r_hdg, 240.0, r_car.link_ids, ramp_surf_to_elev_idx);
            if (verifyGeomInvariants(geom_k, "surface_ramp_elevated_chain") != 0) return 1;
            const float r_min_z = *std::min_element(geom_k.active_route_z.begin(), geom_k.active_route_z.end());
            const float r_max_z = *std::max_element(geom_k.active_route_z.begin(), geom_k.active_route_z.end());
            std::printf("[PASS] Test 12c Surface-Ramp-Elevated Transition: link=%u route_z_range=[%.2f, %.2f]m across %zu pts\n",
                        r_car.link_ids[ramp_surf_to_elev_idx], r_min_z, r_max_z, geom_k.active_route_z.size());
            ASSERT_TRUE(r_min_z <= 0.5f && r_max_z >= 5.5f,
                        "Test 12c ramp transition must smoothly span surface (0m) to elevated (+6.5m)");
        }
    }

    // 13. v3.5.7 Regression Suite: NTUST / NTU Campus Anti-Rat-Running, Legitimate Campus Access & Snap Guard
    if (ctx.networkEpoch().find("osm") != std::string::npos) {
        shiori::SnetRoadGraph rg;
        ASSERT_TRUE(rg.open(paths.routing_snet), "SnetRoadGraph open for Test 13 failed");

        const std::unordered_set<uint32_t> ntust_interior = {
            368975u, 368976u, 661139u, 661141u, 661142u, 661143u, 661144u, 661145u,
            828088u, 828089u, 828090u, 828091u, 828092u, 828093u, 828095u, 828096u,
            838064u, 838065u, 838066u, 838067u
        };
        const std::unordered_set<uint32_t> ntu_luan = {761055u, 761056u, 761057u};
        auto countHits = [](const std::vector<uint32_t>& lids, const std::unordered_set<uint32_t>& target) -> int {
            int c = 0;
            for (uint32_t lid : lids) {
                if (target.count(lid) > 0) ++c;
            }
            return c;
        };

        // 13a. Through-traffic on Keelung Rd Sec 4 -> Shuiyuan Exp / Nat3 Xindian (off-peak & 18:00 rush hour)
        // MUST NEVER cut through NTUST campus or NTU Golden Rain Ave!
        {
            shiori::RouteOptions opts{};
            opts.vehicle = shiori::VehicleType::Car;
            opts.has_origin_heading = true;
            opts.origin_heading_deg = 48.0;
            opts.use_offline_traffic = true;
            opts.has_eval_time = true;
            opts.eval_mmdd = 1225;
            opts.eval_hhmm = 1200;
            opts.eval_weekday_bit = static_cast<uint8_t>(1u << 5);

            const auto r_shuiyuan = ctx.calculateRoute({121.5398, 25.0132}, {121.5370, 24.9960}, opts);
            ASSERT_TRUE(r_shuiyuan.success, "Test 13a Keelung Rd Sec 4 -> Shuiyuan Exp route failed");
            ASSERT_TRUE(countHits(r_shuiyuan.link_ids, ntust_interior) == 0,
                        "Test 13a Keelung Rd Sec 4 -> Shuiyuan Exp (12:00) MUST NOT cut through NTUST campus!");

            shiori::RouteOptions opts_tl = opts;
            opts_tl.fewer_traffic_lights = true;
            const auto r_shuiyuan_tl = ctx.calculateRoute({121.5398, 25.0132}, {121.5370, 24.9960}, opts_tl);
            ASSERT_TRUE(r_shuiyuan_tl.success && countHits(r_shuiyuan_tl.link_ids, ntust_interior) == 0,
                        "Test 13a Keelung Rd Sec 4 -> Shuiyuan Exp (fewer_traffic_lights) MUST NOT cut through NTUST!");

            shiori::RouteOptions opts_rush = opts;
            opts_rush.eval_hhmm = 1800;
            const auto r_xindian_rush = ctx.calculateRoute({121.5398, 25.0132}, {121.5465, 24.9740}, opts_rush);
            ASSERT_TRUE(r_xindian_rush.success, "Test 13a Keelung Rd Sec 4 -> Xindian (18:00) failed");
            ASSERT_TRUE(countHits(r_xindian_rush.link_ids, ntust_interior) == 0 &&
                        countHits(r_xindian_rush.link_ids, ntu_luan) == 0,
                        "Test 13a 18:00 peak route MUST NOT cut through NTUST campus or NTU Luan-Shu Ave!");

            shiori::RouteOptions opts_sw = opts;
            opts_sw.origin_heading_deg = 228.0;
            const auto r_lane73 = ctx.calculateRoute({121.5410, 25.0145}, {121.5425, 25.0110}, opts_sw);
            ASSERT_TRUE(r_lane73.success && countHits(r_lane73.link_ids, ntust_interior) == 0,
                        "Test 13a Keelung Rd Sec 4 SW -> Lane 73 MUST NOT cut through NTUST campus!");

            std::printf("[PASS] Test 13a NTUST/NTU Anti-Rat-Running: 12:00 Shuiyuan=%.0fm (0 campus), 18:00 Xindian=%.0fm (0 campus/NTU), SW->Lane73=%.0fm (0 campus)\n",
                        r_shuiyuan.total_distance_m, r_xindian_rush.total_distance_m, r_lane73.total_distance_m);
        }

        // 13b. Legitimate destination & origin INSIDE NTUST campus MUST still route cleanly with realistic ETA!
        {
            shiori::RouteOptions opts{};
            opts.vehicle = shiori::VehicleType::Car;
            opts.has_origin_heading = true;
            opts.origin_heading_deg = 155.0;
            opts.use_offline_traffic = true;
            opts.has_eval_time = true;
            opts.eval_mmdd = 1225;
            opts.eval_hhmm = 1200;
            opts.eval_weekday_bit = static_cast<uint8_t>(1u << 5);

            const auto r_into = ctx.calculateRoute({121.5345, 25.0145}, {121.5418, 25.0132}, opts);
            ASSERT_TRUE(r_into.success && countHits(r_into.link_ids, ntust_interior) > 0,
                        "Test 13b destination genuinely inside NTUST campus must enter campus cleanly");
            ASSERT_TRUE(r_into.total_distance_m < 1800.0 && r_into.total_duration_sec < 360.0,
                        "Test 13b destination inside NTUST must NOT inflate distance or ETA");

            opts.has_origin_heading = false;
            const auto r_out = ctx.calculateRoute({121.5418, 25.0132}, {121.5645, 25.0335}, opts);
            ASSERT_TRUE(r_out.success && r_out.total_distance_m < 5500.0,
                        "Test 13b origin genuinely inside NTUST campus -> Taipei 101 must exit cleanly");
            std::printf("[PASS] Test 13b Legitimate NTUST Access: Into=%.0fm/%.0fs, Out->101=%.0fm/%.0fs\n",
                        r_into.total_distance_m, r_into.total_duration_sec,
                        r_out.total_distance_m, r_out.total_duration_sec);
        }

        // 13c. snapToRoad Main-Road Anti-Drift & Active Entry Exemption (Gate 1 Condition #4)
        {
            // Slightly drifted ~8m SE of Keelung Rd Sec 4 (2699) while cruising NE (48 deg): must stay on Keelung Rd!
            const auto p_drift = shiori::GeoProjection::wgs84ToTwd97(121.54052, 25.01376);
            const auto snap_cruise = rg.snapToRoad(
                p_drift.x, p_drift.y, shiori::VehicleType::Car, shiori::RoadLayerFilter::Auto,
                120.0, 48.0, false, 2699u, nullptr, 0, 12.0);
            ASSERT_TRUE(snap_cruise.has_value() && rg.link(snap_cruise->global_link_id).frc <= 4u,
                        "Test 13c cruising NE on Keelung Rd Sec 4 with lateral drift must stay snapped on arterial");

            // Actively turning SE (135 deg) into NTUST gate (661139) while on active route: must snap immediately!
            const std::unordered_set<uint32_t> active_into_ntust = {2699u, 661139u, 661143u};
            const auto p_gate = shiori::GeoProjection::wgs84ToTwd97(121.54056, 25.01374);
            const auto snap_enter = rg.snapToRoad(
                p_gate.x, p_gate.y, shiori::VehicleType::Car, shiori::RoadLayerFilter::Auto,
                120.0, 135.0, false, 2699u, &active_into_ntust, 0, 10.0);
            ASSERT_TRUE(snap_enter.has_value() && snap_enter->global_link_id == 661139u,
                        "Test 13c active turn onto on-route campus gate 661139 must snap immediately without +10m stall");
            std::printf("[PASS] Test 13c Snap Guard: cruise_drift=link %u (frc=%u) | active_enter=link %u (dist=%.1fm)\n",
                        snap_cruise->global_link_id, rg.link(snap_cruise->global_link_id).frc,
                        snap_enter->global_link_id, snap_enter->distance_m);
        }

        // 14. Surface Slip Lane Alignment & Grade-Separated Ramp Friction Regression (v34 / Gate 1)
        {
            auto midWgs = [&](uint32_t lid) -> shiori::Wgs84Coord {
                const auto poly = rg.linkPolyline(lid);
                if (poly.empty()) return {0.0, 0.0};
                const auto& pt = poly[poly.size() / 2];
                return shiori::GeoProjection::twd97ToWgs84(pt.x, pt.y);
            };
            auto hasLinkId = [](const std::vector<uint32_t>& lids, uint32_t target) -> bool {
                for (uint32_t x : lids) if (x == target) return true;
                return false;
            };

            // Positive 1 (Tainan aligned single mainline on v34, when L861643 is removed from graph):
            // L60323 -> L60324 -> L383133 -> L383134 + 4-lane directional LC (L/S|S/R) + CAM 7259 present!
            if (861643u < rg.linkCount() && rg.link(861643u).length_m == 0u) {
                shiori::RouteOptions opts{};
                opts.vehicle = shiori::VehicleType::Car;
                opts.has_pinned_origin_link = true;
                opts.pinned_origin_link_id = 60323u;
                opts.use_offline_traffic = true;
                opts.has_eval_time = true;
                opts.eval_mmdd = 1228;
                opts.eval_hhmm = 1200;
                opts.eval_weekday_bit = static_cast<uint8_t>(1u << 1);

                const auto r_tn = ctx.calculateRoute(midWgs(60323u), midWgs(383135u), opts);
                ASSERT_TRUE(r_tn.success, "Test 14-Pos1 Tainan Yonghua -> Zhonghua W route failed");
                ASSERT_TRUE(hasLinkId(r_tn.link_ids, 60324u) && hasLinkId(r_tn.link_ids, 383133u) &&
                            !hasLinkId(r_tn.link_ids, 861643u),
                            "Test 14-Pos1 Tainan aligned route must use single mainline L60324 -> L383133 (no L861643)");

                const uint32_t next_r[2] = {383133u, 383134u};
                const uint32_t next_s[2] = {295065u, 383150u};
                const uint32_t next_l[2] = {295065u, 383132u};
                const uint32_t next_u[3] = {295065u, 383132u, 299777u};
                const auto lg_r = rg.queryLaneGuidance(60324u, next_r, 2, 1, 1);
                const auto lg_s = rg.queryLaneGuidance(60324u, next_s, 2, 1, 1);
                const auto lg_l = rg.queryLaneGuidance(60324u, next_l, 2, 1, 1);
                const auto lg_u = rg.queryLaneGuidance(60324u, next_u, 3, 1, 1);
                ASSERT_TRUE(lg_r.lane_count == 4u && lg_r.recommended_mask == 0x08u,
                            "Test 14-Pos1 L60324 right turn must highlight lane 4 (0b1000)");
                ASSERT_TRUE(lg_s.lane_count == 4u && lg_s.recommended_mask == 0x06u,
                            "Test 14-Pos1 L60324 straight must highlight lanes 2-3 (0b0110)");
                ASSERT_TRUE(lg_l.lane_count == 4u && lg_l.recommended_mask == 0x01u,
                            "Test 14-Pos1 L60324 left turn must highlight lane 1 (0b0001)");
                ASSERT_TRUE(lg_u.lane_count == 4u && lg_u.recommended_mask == 0x01u,
                            "Test 14-Pos1 L60324 U-turn must highlight lane 1 (0b0001)");
                ASSERT_TRUE(lg_r.lane_arrows[0] == shiori::kLaneMaskLeft &&
                            lg_r.lane_arrows[1] == shiori::kLaneMaskStraight &&
                            lg_r.lane_arrows[2] == shiori::kLaneMaskStraight &&
                            lg_r.lane_arrows[3] == shiori::kLaneMaskRight,
                            "Test 14-Pos1 L60324 lane arrows must be [L, S, S, R]");

                shiori::SqliteAlertEngine ae_tn;
                ASSERT_TRUE(ae_tn.open(paths.alerts_sqlite, &rg), "Test 14-Pos1 alert engine open failed");
                const auto cam7259 = ae_tn.findCameraById(7259u);
                ASSERT_TRUE(cam7259.has_value() && cam7259->global_link_id == 60324u,
                            "Test 14-Pos1 CAM 7259 must remain bound to L60324");
                std::printf("[PASS] Test 14-Pos1 Tainan Aligned Mainline: L60324->L383133 (%.0fm), LC R=0x%x S=0x%x L=0x%x U=0x%x, CAM 7259 OK\n",
                            r_tn.total_distance_m, lg_r.recommended_mask, lg_s.recommended_mask,
                            lg_l.recommended_mask, lg_u.recommended_mask);
            }

            // Positive 2 (Physical channelizing island slip lane): Yongkang Fuxing Rd -> Gaosu 2nd St MUST use L1058628!
            {
                shiori::RouteOptions opts{};
                opts.vehicle = shiori::VehicleType::Car;
                opts.has_pinned_origin_link = true;
                opts.pinned_origin_link_id = 1263232u;
                opts.use_offline_traffic = true;
                opts.has_eval_time = true;
                opts.eval_mmdd = 1228;
                opts.eval_hhmm = 1200;
                opts.eval_weekday_bit = static_cast<uint8_t>(1u << 1);
                const auto r_yk = ctx.calculateRoute(midWgs(1263232u), midWgs(1102332u), opts);
                ASSERT_TRUE(r_yk.success && hasLinkId(r_yk.link_ids, 1058628u) && !hasLinkId(r_yk.link_ids, 1102334u),
                            "Test 14-Pos2 physical channelizing slip L1058628 must be chosen over mainline L1102334");
                std::printf("[PASS] Test 14-Pos2 Physical Slip Lane L1058628: %.0fm/%.0fs\n",
                            r_yk.total_distance_m, r_yk.total_duration_sec);
            }

            // Negative 1 (Surface bridge zero false +20s penalty): Zhongxiao Bridge (L53060, elev=1, ramp=0, frc=2)
            {
                shiori::RouteOptions opts{};
                opts.vehicle = shiori::VehicleType::Car;
                opts.use_offline_traffic = false;
                // Taipei Zhongxiao W Rd -> Sanchong Chongxin Rd via Zhongxiao Bridge (L53060)
                const auto r_br = ctx.calculateRoute({121.5090, 25.0480}, {121.4910, 25.0585}, opts);
                ASSERT_TRUE(r_br.success && hasLinkId(r_br.link_ids, 53060u),
                            "Test 14-Neg1 Zhongxiao Bridge (elev=1, ramp=0) must NOT incur false +20s penalty or detour");
                std::printf("[PASS] Test 14-Neg1 Surface Bridge Zero Penalty (Zhongxiao Bridge L53060): %.0fm/%.0fs\n",
                            r_br.total_distance_m, r_br.total_duration_sec);
            }

            // Negative 2 (Surface expressway approach anti-ping-pong): Jiuzong Rd Sec 2 (L20428) -> Tiding/Huandong
            {
                shiori::RouteOptions opts{};
                opts.vehicle = shiori::VehicleType::Car;
                opts.use_offline_traffic = true;
                opts.has_eval_time = true;
                opts.eval_mmdd = 1228;
                opts.eval_hhmm = 1800;
                opts.eval_weekday_bit = static_cast<uint8_t>(1u << 1);
                // Tiding Blvd expressway corridor near Jiuzong Rd Sec 2 (L20428/L20429): zero expressway ping-pong!
                const auto r_jz = ctx.calculateRoute({121.5680, 25.0805}, {121.5820, 25.0595}, opts);
                ASSERT_TRUE(r_jz.success, "Test 14-Neg2 Jiuzong/Tiding route failed");
                int fwy_exits = 0, fwy_reentries = 0;
                bool on_hi = false, ever_hi = false;
                for (uint32_t lid : r_jz.link_ids) {
                    const bool hi = (rg.link(lid).frc <= 1u);
                    if (hi && !on_hi && ever_hi) ++fwy_reentries;
                    if (!hi && on_hi) ++fwy_exits;
                    if (hi) ever_hi = true;
                    on_hi = hi;
                }
                ASSERT_TRUE(fwy_reentries == 0,
                            "Test 14-Neg2 Jiuzong/Tiding corridor must have 0 expressway exit->re-entry ping-pong");
                std::printf("[PASS] Test 14-Neg2 Surface Expressway Approach Anti-Ping-Pong (Jiuzong/Tiding): %.0fm, reentries=%d\n",
                            r_jz.total_distance_m, fwy_reentries);
            }

            // Negative 3 (Through-traffic never dives into side slip lane): Ruifang L402843 -> L402848 stays on L182058!
            {
                shiori::RouteOptions opts{};
                opts.vehicle = shiori::VehicleType::Car;
                opts.has_pinned_origin_link = true;
                opts.pinned_origin_link_id = 402843u;
                opts.use_offline_traffic = true;
                const auto r_rf = ctx.calculateRoute(midWgs(402843u), midWgs(402848u), opts);
                ASSERT_TRUE(r_rf.success && hasLinkId(r_rf.link_ids, 182058u) && !hasLinkId(r_rf.link_ids, 402842u),
                            "Test 14-Neg3 straight traffic on Ruishuang Hwy must stay on mainline L182058 (not L402842)");
                std::printf("[PASS] Test 14-Neg3 Straight Traffic Stays on Mainline (Ruifang L182058, no L402842): %.0fm\n",
                            r_rf.total_distance_m);
            }
        }
    }

    // 15. PMTilesReader::getTile() multithreaded leaf_cache_ eviction stress test (> 260 leaf dirs, 8 threads)
    {
        auto appendVarint = [](std::vector<uint8_t>& out, uint64_t v) {
            while (v >= 0x80ULL) {
                out.push_back(static_cast<uint8_t>((v & 0x7FULL) | 0x80ULL));
                v >>= 7;
            }
            out.push_back(static_cast<uint8_t>(v));
        };
        auto encodeDir = [&](const std::vector<shiori::PMTilesDirEntry>& entries) {
            std::vector<uint8_t> buf;
            appendVarint(buf, entries.size());
            uint64_t last_id = 0;
            for (const auto& e : entries) {
                appendVarint(buf, e.tile_id - last_id);
                last_id = e.tile_id;
            }
            for (const auto& e : entries) appendVarint(buf, e.run_length);
            for (const auto& e : entries) appendVarint(buf, e.length);
            for (const auto& e : entries) appendVarint(buf, e.offset + 1ULL);
            return buf;
        };
        auto writeLE64 = [](uint8_t* p, uint64_t v) { std::memcpy(p, &v, 8); };

        constexpr int kZoom = 10;
        constexpr uint32_t kNumLeaves = 280; // > 256 to continuously force leaf_cache_.clear() under concurrency
        struct TileSpec {
            uint32_t x;
            uint32_t y;
            uint64_t tid;
            std::vector<uint8_t> payload;
        };
        std::vector<TileSpec> specs;
        specs.reserve(kNumLeaves);
        for (uint32_t i = 0; i < kNumLeaves; ++i) {
            TileSpec s{};
            s.x = i;
            s.y = (i * 3u) & 0x3FFu;
            s.tid = shiori::PMTilesReader::zxyToTileId(kZoom, s.x, s.y);
            s.payload.resize(16);
            std::memcpy(s.payload.data(), &s.tid, 8);
            const uint64_t tag = 0x5348494F52490000ULL | static_cast<uint64_t>(i);
            std::memcpy(s.payload.data() + 8, &tag, 8);
            specs.push_back(std::move(s));
        }
        std::sort(specs.begin(), specs.end(), [](const TileSpec& a, const TileSpec& b) {
            return a.tid < b.tid;
        });

        std::vector<uint8_t> tile_data;
        std::vector<uint8_t> leaf_dirs;
        std::vector<shiori::PMTilesDirEntry> root_entries;
        root_entries.reserve(kNumLeaves);
        for (const auto& s : specs) {
            shiori::PMTilesDirEntry tile_ent{};
            tile_ent.tile_id = s.tid;
            tile_ent.offset = tile_data.size();
            tile_ent.length = static_cast<uint32_t>(s.payload.size());
            tile_ent.run_length = 1;
            tile_data.insert(tile_data.end(), s.payload.begin(), s.payload.end());

            const auto leaf_bytes = encodeDir({tile_ent});
            shiori::PMTilesDirEntry leaf_ptr{};
            leaf_ptr.tile_id = s.tid;
            leaf_ptr.offset = leaf_dirs.size();
            leaf_ptr.length = static_cast<uint32_t>(leaf_bytes.size());
            leaf_ptr.run_length = 0;
            leaf_dirs.insert(leaf_dirs.end(), leaf_bytes.begin(), leaf_bytes.end());
            root_entries.push_back(leaf_ptr);
        }
        const auto root_bytes = encodeDir(root_entries);

        uint8_t hdr[127]{};
        std::memcpy(hdr, "PMTiles", 7);
        hdr[7] = 3;
        const uint64_t root_off = 127ULL;
        const uint64_t leaf_off = root_off + root_bytes.size();
        const uint64_t data_off = leaf_off + leaf_dirs.size();
        writeLE64(hdr + 8, root_off);
        writeLE64(hdr + 16, root_bytes.size());
        writeLE64(hdr + 24, 0);
        writeLE64(hdr + 32, 0);
        writeLE64(hdr + 40, leaf_off);
        writeLE64(hdr + 48, leaf_dirs.size());
        writeLE64(hdr + 56, data_off);
        writeLE64(hdr + 64, tile_data.size());
        writeLE64(hdr + 72, kNumLeaves);
        writeLE64(hdr + 80, kNumLeaves);
        writeLE64(hdr + 88, kNumLeaves);
        hdr[96] = 1; // clustered
        hdr[97] = 1; // internal_compression = none
        hdr[98] = 1; // tile_compression = none
        hdr[99] = 1; // MVT
        hdr[100] = static_cast<uint8_t>(kZoom);
        hdr[101] = static_cast<uint8_t>(kZoom);

        const auto tmp_pm = std::filesystem::temp_directory_path() / "shiori_pmtiles_mt_stress_test.pmtiles";
        {
            std::ofstream ofs(tmp_pm, std::ios::binary | std::ios::trunc);
            ASSERT_TRUE(ofs.good(), "Test 15 failed to create temp PMTiles file");
            ofs.write(reinterpret_cast<const char*>(hdr), sizeof(hdr));
            ofs.write(reinterpret_cast<const char*>(root_bytes.data()), static_cast<std::streamsize>(root_bytes.size()));
            ofs.write(reinterpret_cast<const char*>(leaf_dirs.data()), static_cast<std::streamsize>(leaf_dirs.size()));
            ofs.write(reinterpret_cast<const char*>(tile_data.data()), static_cast<std::streamsize>(tile_data.size()));
        }

        shiori::PMTilesReader reader;
        ASSERT_TRUE(reader.open(tmp_pm), "Test 15 PMTilesReader::open failed on synthetic >260-leaf file");

        constexpr int kThreads = 8;
        constexpr int kItersPerThread = 4000;
        std::atomic<int> mismatches{0};
        std::vector<std::thread> workers;
        workers.reserve(kThreads);
        for (int t = 0; t < kThreads; ++t) {
            workers.emplace_back([&, t]() {
                for (int iter = 0; iter < kItersPerThread; ++iter) {
                    const size_t idx = static_cast<size_t>((iter * 37 + t * 41) % kNumLeaves);
                    const auto& s = specs[idx];
                    const auto got = reader.getTile(kZoom, static_cast<int>(s.x), static_cast<int>(s.y));
                    if (got != s.payload) {
                        mismatches.fetch_add(1, std::memory_order_relaxed);
                    }
                }
            });
        }
        for (auto& w : workers) w.join();
        reader.close();
        std::error_code ec;
        std::filesystem::remove(tmp_pm, ec);

        ASSERT_TRUE(mismatches.load() == 0, "Test 15 PMTilesReader concurrent getTile payload mismatch");
        std::printf("[PASS] Test 15 PMTilesReader MT Stress: %u leaf dirs, %d threads x %d reads = %d concurrent reads (0 crash, 0 mismatch)\n",
                    kNumLeaves, kThreads, kItersPerThread, kThreads * kItersPerThread);
    }

    // 16. 3D Junction Physical Lane Count end-to-end verification (queryDirectionalLaneCount + RouteStep.physical_lane_count + JunctionLocalSegment.lane_count)
    {
        shiori::RouteOptions opts{};
        opts.vehicle = shiori::VehicleType::Car;
        opts.use_offline_traffic = false;
        const auto route = ctx.calculateRoute({121.564468, 25.033964}, {120.302558, 22.639762}, opts);
        ASSERT_TRUE(route.success && !route.steps.empty(), "Test 16 Taipei->Kaohsiung route failed");

        int steps_with_phys_only = 0;
        int steps_with_both = 0;
        for (const auto& st : route.steps) {
            if (st.lane_count > 0) {
                ASSERT_TRUE(st.physical_lane_count >= st.lane_count,
                            "Test 16 physical_lane_count must always be >= lane_count");
                ++steps_with_both;
            } else if (st.physical_lane_count >= 2) {
                ++steps_with_phys_only;
            }
        }
        ASSERT_TRUE(steps_with_phys_only > 0 || steps_with_both > 0,
                    "Test 16 expected multi-lane steps to populate physical_lane_count");

        const uint64_t tok = ctx.registerActiveRouteLinks(route.link_ids);
        size_t segs_with_lanes = 0;
        uint8_t max_seg_lanes = 0;
        for (size_t si = 1; si < std::min<size_t>(route.steps.size(), 15); ++si) {
            const auto& st = route.steps[si];
            const size_t vi = std::min<size_t>(st.polyline_vertex_index, route.geometry.size() - 1);
            const auto jg = ctx.getJunctionLocalGeometry(route.geometry[vi], 0.0, 165.0, tok, 0);
            for (const auto& seg : jg.segments) {
                ASSERT_TRUE(seg.lane_count <= 8u, "Test 16 JunctionLocalSegment.lane_count must stay in directional <=8 scale (never doubled)");
                if (seg.lane_count >= 2u) {
                    ++segs_with_lanes;
                    if (seg.lane_count > max_seg_lanes) max_seg_lanes = seg.lane_count;
                }
            }
        }
        ctx.clearActiveRouteHandle(tok);
        ASSERT_TRUE(segs_with_lanes > 0, "Test 16 expected JunctionLocalSegment.lane_count >= 2 on major arterial/highway junctions");
        std::printf("[PASS] Test 16 3D Physical Lane Count: phys_only_steps=%d, guided_steps=%d, jg_segs_with_lanes=%zu (max=%u)\n",
                    steps_with_phys_only, steps_with_both, segs_with_lanes, max_seg_lanes);
    }

    // 17. Cruise Free-Drive Upcoming Lane Arrows Regression Suite:
    //     - Two-way ES (forward_se=false) remaining distance flip
    //     - Mid-block all-straight S|S does not mask immediate upcoming turn/trap lanes
    //     - No cross-road / cross-tier / alley->arterial / ramp->surface leaking
    //     - Reject gapped zero-arrow holes and inverted R-left-of-L rows
    {
        shiori::SnetRoadGraph rg;
        ASSERT_TRUE(rg.open(paths.routing_snet), "Test 17 SnetRoadGraph open failed");

        // 17a. Two-way ES inverted fraction_along_link fix: L#25372 (成美橋, 398m, two-way)
        if (25372u < rg.linkCount()) {
            const auto near_u = rg.queryUpcomingLaneArrows(25372u, false, 0.10, 350.0, shiori::VehicleType::Car, false);
            ASSERT_TRUE(near_u.size() >= 2u, "Test 17a: ES near u_node (frac=0.10, ~40m left) must return lane arrows");
            const auto far_from_u = rg.queryUpcomingLaneArrows(25372u, false, 0.95, 350.0, shiori::VehicleType::Car, false);
            ASSERT_TRUE(far_from_u.empty(), "Test 17a: ES far from u_node (frac=0.95, ~378m > 350m) must stay empty");
        }

        // 17b. Mid-block non-signalized all-straight S|S|S must peek ahead to immediate turn/trap lane on same corridor:
        //      - L#1492 (重慶南路三段 26m sig=0 S|S|S -> L#1493 32m LS|S|RS)
        //      - L#206  (承德路一段 53m sig=0 S|S|S -> L#207 51m S|S|RS)
        //      While signalized straight-only crossroad L#2812 (館前路 39m sig=1 S|S|S|S) must NOT skip past its red light!
        if (1492u < rg.linkCount()) {
            const auto cq = rg.queryUpcomingLaneArrows(1492u, true, 0.5, 350.0, shiori::VehicleType::Car, false);
            ASSERT_TRUE(cq.size() == 3u && (cq[0] & shiori::kLaneMaskLeft) != 0u && (cq[2] & shiori::kLaneMaskRight) != 0u,
                        "Test 17b: Chongqing S Rd mid-block S|S|S must preview upcoming LS|S|RS");
        }
        if (206u < rg.linkCount()) {
            const auto cd = rg.queryUpcomingLaneArrows(206u, true, 0.5, 350.0, shiori::VehicleType::Car, false);
            ASSERT_TRUE(cd.size() == 3u && (cd[2] & shiori::kLaneMaskRight) != 0u,
                        "Test 17b: Chengde Rd mid-block S|S|S must preview upcoming S|S|RS");
        }
        if (2812u < rg.linkCount()) {
            const auto gq = rg.queryUpcomingLaneArrows(2812u, true, 0.5, 350.0, shiori::VehicleType::Car, false);
            ASSERT_TRUE(gq.size() == 4u && (gq[0] & shiori::kLaneMaskLeft) == 0u,
                        "Test 17b: Signalized straight-only crossroad L#2812 must not skip past red light to next block");
        }

        // 17c. Alleys / ramps / elevated expressways must NEVER leak lane arrows from a different road or tier
        if (7903u < rg.linkCount()) {
            const auto alley1 = rg.queryUpcomingLaneArrows(7903u, true, 0.5, 350.0, shiori::VehicleType::Car, false);
            const auto alley1_b = rg.queryUpcomingLaneArrows(7903u, false, 0.5, 350.0, shiori::VehicleType::Car, false);
            ASSERT_TRUE(alley1.empty() && alley1_b.empty(), "Test 17c: Alley L#7903 must not leak arterial lanes");
        }
        if (9830u < rg.linkCount()) {
            // Backward (11262 -> 11261) faces 瑞光路 (different road name) -> must NOT leak 瑞光路 lanes!
            const auto alley2_b = rg.queryUpcomingLaneArrows(9830u, false, 0.5, 350.0, shiori::VehicleType::Car, false);
            ASSERT_TRUE(alley2_b.empty(), "Test 17c: L#9830 backward must not leak Ruiguang Rd lanes");
        }
        if (11275u < rg.linkCount()) {
            // Expressway L#11275 (2-lane S|S) must NOT leak surface Huanhe W Rd's 3-lane LS|S|S lanes
            const auto exp_f = rg.queryUpcomingLaneArrows(11275u, true, 0.5, 350.0, shiori::VehicleType::Car, false);
            const bool no_surface_leak = exp_f.empty() ||
                (exp_f.size() == 2u && exp_f[0] == shiori::kLaneMaskStraight && exp_f[1] == shiori::kLaneMaskStraight);
            ASSERT_TRUE(no_surface_leak, "Test 17c: Elevated expressway L#11275 must not leak surface Huanhe W Rd lanes");
        }
        if (5468u < rg.linkCount()) {
            const auto ramp_l = rg.queryUpcomingLaneArrows(5468u, true, 0.5, 350.0, shiori::VehicleType::Car, false);
            ASSERT_TRUE(ramp_l.empty(), "Test 17c: Exit ramp L#5468 must not leak surface arterial lanes");
        }

        // 17d. Gapped hole (L#1274247: L|_|R) & inverted R-left-of-L (L#30487: S|RS|LS|RS) must never emit malformed arrows
        if (1274247u < rg.linkCount()) {
            const auto gapped = rg.queryUpcomingLaneArrows(1274247u, true, 0.5, 350.0, shiori::VehicleType::Car, false);
            for (uint16_t a : gapped) {
                ASSERT_TRUE(a != 0u, "Test 17d: queryUpcomingLaneArrows must never return a zero-mask lane hole");
            }
        }
        if (30487u < rg.linkCount()) {
            // Forward direction has valid S|SR (2 lanes), while backward direction has inverted S|SR|LS|SR and MUST be rejected!
            const auto valid_f0 = rg.queryUpcomingLaneArrows(30487u, true, 1.0, 1.0, shiori::VehicleType::Car, false);
            const auto inv_b0 = rg.queryUpcomingLaneArrows(30487u, false, 0.0, 1.0, shiori::VehicleType::Car, false);
            ASSERT_TRUE(valid_f0.size() == 2u && inv_b0.empty(), "Test 17d: Valid fwd L#30487 preserved & inverted bwd rejected");
            // Even with full 350m lookahead, any returned arrow vector must never have zero holes or R strictly left of L
            for (const auto& arr : {
                rg.queryUpcomingLaneArrows(30487u, true, 0.5, 350.0, shiori::VehicleType::Car, false),
                rg.queryUpcomingLaneArrows(30487u, false, 0.5, 350.0, shiori::VehicleType::Car, false)
            }) {
                int min_r = 99, max_l = -1;
                for (int i = 0; i < static_cast<int>(arr.size()); ++i) {
                    ASSERT_TRUE(arr[i] != 0u, "Test 17d: zero arrow hole forbidden");
                    if ((arr[i] & shiori::kLaneMaskRight) && !(arr[i] & shiori::kLaneMaskLeft)) min_r = std::min(min_r, i);
                    if ((arr[i] & shiori::kLaneMaskLeft) && !(arr[i] & shiori::kLaneMaskRight)) max_l = std::max(max_l, i);
                }
                ASSERT_TRUE(min_r >= max_l, "Test 17d: returned arrows must never have R strictly left of L");
            }
        }
        std::printf("[PASS] Test 17 Cruise Free-Drive Upcoming Lane Arrows (ES flip, mid-block turn peek, anti-leak, sanity guards)\n");
    }

    // 18. Regression: OSM-split straight non-fork junction_views chain (Xi-Wu Viaduct -> Wugu Exit 33)
    //     Must anchor j_fwy_0130 directly on the real EnterRamp step (N#93951) with zero phantom Continue step at N#735046.
    {
        shiori::RouteOptions wugu_opts{};
        wugu_opts.vehicle = shiori::VehicleType::Car;
        wugu_opts.has_pinned_origin_link = true;
        wugu_opts.pinned_origin_link_id = 650749u; // Pin strictly onto Xi-Wu Viaduct Southbound
        wugu_opts.has_pinned_dest_link = true;
        wugu_opts.pinned_dest_link_id = 867236u;   // Pin strictly onto Wugu Exit ramp (not adjacent untagged mainline)
        // Start on L#650749 (Xi-Wu Viaduct Southbound, past N#32413) -> End on L#867236 (Wugu Exit)
        const auto wr = ctx.calculateRoute({121.4520, 25.0731}, {121.4398, 25.0698}, wugu_opts);
        ASSERT_TRUE(wr.success && !wr.steps.empty(), "Test 18: Wugu exit route must succeed");
        bool saw_phantom_straight_0130 = false;
        bool saw_real_ramp_0130 = false;
        for (const auto& s : wr.steps) {
            if (s.junction_image_name == "j_fwy_0130") {
                if (s.maneuver == shiori::ManeuverType::Continue) saw_phantom_straight_0130 = true;
                if (s.maneuver == shiori::ManeuverType::EnterRamp && s.lane_count == 3u && s.recommended_lane_mask == 0x4u) {
                    saw_real_ramp_0130 = true;
                }
            }
        }
        ASSERT_TRUE(!saw_phantom_straight_0130, "Test 18: j_fwy_0130 must NOT emit phantom Continue step on straight OSM-split node");
        ASSERT_TRUE(saw_real_ramp_0130, "Test 18: j_fwy_0130 must attach to real Wugu EnterRamp step with rightmost lane 0x4");
        std::printf("[PASS] Test 18 Wugu Exit j_fwy_0130 Real-Fork Anchoring (0 phantom straight steps, rightmost lane 0x4)\n");

        // 19. Independent Junction Real-View Event Track (`route.junction_events`)
        ASSERT_TRUE(!wr.junction_events.empty(), "Test 19: Wugu route must populate independent junction_events");
        bool saw_wugu_event = false;
        double prev_ev_m = -1.0;
        for (const auto& ev : wr.junction_events) {
            ASSERT_TRUE(ev.anchor_route_m >= prev_ev_m, "Test 19: junction_events must be monotonically ordered by anchor_route_m");
            ASSERT_TRUE(ev.exit_route_m >= ev.anchor_route_m, "Test 19: exit_route_m must be >= anchor_route_m");
            ASSERT_TRUE(ev.approach_heading_deg >= 0.0 && ev.approach_heading_deg < 360.0, "Test 19: approach_heading_deg in [0, 360)");
            prev_ev_m = ev.anchor_route_m;
            if (ev.static_image_key == "j_fwy_0130") {
                ASSERT_TRUE(ev.kind == shiori::JunctionEventTriggerKind::FreewayExitOrSplit, "Test 19: Wugu exit must be FreewayExitOrSplit");
                ASSERT_TRUE(ev.maneuver == shiori::ManeuverType::EnterRamp, "Test 19: Wugu exit event maneuver must be EnterRamp");
                ASSERT_TRUE(ev.lane_count == 3u && ev.recommended_lane_mask == 0x4u, "Test 19: Wugu exit event must carry rightmost lane 0x4");
                ASSERT_TRUE(ev.approach_heading_deg >= 235.0 && ev.approach_heading_deg <= 265.0, "Test 19: Wugu exit heading ~251 deg");
                saw_wugu_event = true;
            }
        }
        ASSERT_TRUE(saw_wugu_event, "Test 19: Must find independent j_fwy_0130 FreewayExitOrSplit event");
        shiori::RouteOptions long_opts{};
        long_opts.vehicle = shiori::VehicleType::Car;
        const auto long_r = ctx.calculateRoute({121.5645, 25.0339}, {120.3014, 22.6273}, long_opts);
        ASSERT_TRUE(long_r.success && long_r.junction_events.size() >= 10u, "Test 19: Taipei->Kaohsiung must produce >= 10 junction_events");
        double prev_long_m = -1.0;
        for (const auto& ev : long_r.junction_events) {
            ASSERT_TRUE(ev.anchor_route_m >= prev_long_m && ev.exit_route_m >= ev.anchor_route_m, "Test 19: Long route junction_events monotonic");
            prev_long_m = ev.anchor_route_m;
        }
        std::printf("[PASS] Test 19 Independent Junction Event Track (Wugu=%zu events, Taipei->Kaohsiung=%zu events, monotonic)\n",
                    wr.junction_events.size(), long_r.junction_events.size());
    }

    // 20. Destination Side & Anti-Back-Alley Regression Suite (9 required tests)
    if (ctx.networkEpoch().find("osm") != std::string::npos) {
        shiori::SnetRoadGraph rg;
        ASSERT_TRUE(rg.open(paths.routing_snet), "Test 20 SnetRoadGraph open failed");

        auto trimErrorM = [](const shiori::RouteResult& r) -> double {
            if (r.geometry.empty()) return 1e9;
            const auto gb = shiori::GeoProjection::wgs84ToTwd97(r.geometry.back().lon, r.geometry.back().lat);
            const auto sn = shiori::GeoProjection::wgs84ToTwd97(r.snapped_destination.lon, r.snapped_destination.lat);
            return shiori::GeoProjection::planarDistance(gb.x, gb.y, sn.x, sn.y);
        };
        auto rawDestErrM = [](const shiori::RouteResult& r, shiori::Wgs84Coord expected) -> double {
            const auto a = shiori::GeoProjection::wgs84ToTwd97(r.raw_destination.lon, r.raw_destination.lat);
            const auto b = shiori::GeoProjection::wgs84ToTwd97(expected.lon, expected.lat);
            return shiori::GeoProjection::planarDistance(a.x, a.y, b.x, b.y);
        };
        auto angleDiff = [](double a, double b) -> double {
            return std::abs(std::fmod(a - b + 540.0, 360.0) - 180.0);
        };
        auto hasAlley = [](const std::string& name) -> bool {
            return name.find("\xE5\xB7\xB7") != std::string::npos || // 巷
                   name.find("\xE5\xBC\x84") != std::string::npos;   // 弄
        };
        auto projectPolyExact = [](const std::vector<shiori::Twd97Coord>& poly,
                                   shiori::Twd97Coord pt,
                                   shiori::Twd97Coord& out_proj,
                                   double& out_dist) -> bool {
            if (poly.size() < 2) return false;
            double best_d2 = 1e18;
            for (size_t k = 0; k + 1 < poly.size(); ++k) {
                const double vx = poly[k + 1].x - poly[k].x, vy = poly[k + 1].y - poly[k].y;
                const double l2 = vx * vx + vy * vy;
                const double t = (l2 > 1e-6) ? std::clamp(((pt.x - poly[k].x) * vx + (pt.y - poly[k].y) * vy) / l2, 0.0, 1.0) : 0.0;
                const double px = poly[k].x + t * vx, py = poly[k].y + t * vy;
                const double d2 = (pt.x - px) * (pt.x - px) + (pt.y - py) * (pt.y - py);
                if (d2 < best_d2) { best_d2 = d2; out_proj = {px, py}; }
            }
            out_dist = std::sqrt(best_d2);
            return true;
        };

        // 20.0 SqliteSearchEngine Taiwan address road & alley parser verification
        {
            const auto a101 = ctx.searchAddress("\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE4\xBF\xA1\xE7\xBE\xA9\xE5\x8D\x80\xE4\xBF\xA1\xE7\xBE\xA9\xE8\xB7\xAF\xE4\xBA\x94\xE6\xAE\xB5" "7\xE8\x99\x9F", 5);
            ASSERT_TRUE(!a101.empty(), "Test 20.0 searchAddress 信義路五段7號 empty");
            ASSERT_TRUE(a101[0].road == "\xE4\xBF\xA1\xE7\xBE\xA9\xE8\xB7\xAF\xE4\xBA\x94\xE6\xAE\xB5" && a101[0].alley_token.empty(),
                        "Test 20.0 信義路五段7號 must parse road='信義路五段', alley_token=''");
            const auto awh = ctx.searchAddress("\xE6\x96\xB0\xE5\x8C\x97\xE5\xB8\x82\xE6\x9D\xBF\xE6\xA9\x8B\xE5\x8D\x80\xE6\x96\x87\xE5\x8C\x96\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5" "188\xE5\xB7\xB7" "4\xE5\xBC\x84", 5);
            if (!awh.empty()) {
                ASSERT_TRUE(awh[0].alley_token.find("188\xE5\xB7\xB7") != std::string::npos,
                            "Test 20.0 文化路一段188巷4弄 must populate alley_token containing 188巷");
            }
            const auto awh2 = ctx.searchAddress("\xE6\x96\xB0\xE5\x8C\x97\xE5\xB8\x82\xE6\x9D\xBF\xE6\xA9\x8B\xE5\x8D\x80\xE6\x96\x87\xE5\x8C\x96\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5" "188\xE5\xB7\xB7" "11\xE5\xBC\x84" "14\xE8\x99\x9F", 5);
            ASSERT_TRUE(!awh2.empty() && awh2[0].alley_token == "188\xE5\xB7\xB7" "11\xE5\xBC\x84",
                        "Test 20.0 文化路一段188巷11弄14號 must parse alley_token='188巷11弄'");
            std::printf("[PASS] Test 20.0 Search Address Parser: 信義路五段7號(alley='%s'), 文化路一段188巷11弄14號(alley='%s')\n",
                        a101[0].alley_token.c_str(), awh2[0].alley_token.c_str());
        }

        // 20.1 Back-alley sandwich regression (6 landmark doorplates)
        {
            struct DpCase {
                const char* label;
                shiori::Wgs84Coord orig;
                shiori::Wgs84Coord dest;
                const char* road;
            };
            const DpCase cases[] = {
                {"文化路一段188號",   {121.4620, 25.0180}, {121.4660902, 25.0196323}, "\xE6\x96\x87\xE5\x8C\x96\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5"},
                {"北新路二段108號",   {121.5425, 24.9700}, {121.5432436, 24.9741576}, "\xE5\x8C\x97\xE6\x96\xB0\xE8\xB7\xAF\xE4\xBA\x8C\xE6\xAE\xB5"},
                {"敦化南路二段105號", {121.5490, 25.0340}, {121.5492096, 25.0284398}, "\xE6\x95\xA6\xE5\x8C\x96\xE5\x8D\x97\xE8\xB7\xAF\xE4\xBA\x8C\xE6\xAE\xB5"},
                {"仁愛路四段110號",   {121.5550, 25.0372}, {121.5494661, 25.0370697}, "\xE4\xBB\x81\xE6\x84\x9B\xE8\xB7\xAF\xE5\x9B\x9B\xE6\xAE\xB5"},
                {"忠孝東路四段45號",  {121.5400, 25.0418}, {121.5449299, 25.0420970}, "\xE5\xBF\xA0\xE5\xAD\x9D\xE6\x9D\xB1\xE8\xB7\xAF\xE5\x9B\x9B\xE6\xAE\xB5"},
                {"信義路五段7號",     {121.5600, 25.0335}, {121.5648006, 25.0337170}, "\xE4\xBF\xA1\xE7\xBE\xA9\xE8\xB7\xAF\xE4\xBA\x94\xE6\xAE\xB5"},
            };
            for (const auto& tc : cases) {
                shiori::RouteOptions opts{};
                opts.vehicle = shiori::VehicleType::Car;
                opts.dest_road_name = tc.road;
                opts.use_offline_traffic = false;
                const auto r = ctx.calculateRoute(tc.orig, tc.dest, opts);
                ASSERT_TRUE(r.success && r.destination_link_id < rg.linkCount(), "Test 20.1 route failed");
                const auto& lnk = rg.link(r.destination_link_id);
                const std::string nm = rg.roadName(lnk.name_str_off);
                ASSERT_TRUE(r.destination_road_matched, "Test 20.1 destination_road_matched must be true");
                ASSERT_TRUE(!hasAlley(nm) && !lnk.isRestrictedLane() && !lnk.isElevated() && !lnk.isRamp() && !lnk.isTunnel(),
                            "Test 20.1 must NOT snap onto back alley, restricted_lane, or grade-separated link");
                ASSERT_TRUE(nm.find(tc.road) != std::string::npos, "Test 20.1 destination link name mismatch");
                ASSERT_TRUE(trimErrorM(r) < 1.0 && rawDestErrM(r, tc.dest) < 0.1, "Test 20.1 trim/raw mismatch");
                std::printf("[PASS] Test 20.1 %-20s -> L%u '%s' side=%d lat=%.2fm matched=%d dur=%.1fs trim=%.3fm\n",
                            tc.label, r.destination_link_id, nm.c_str(), static_cast<int>(r.arrival_side),
                            r.destination_lateral_offset_m, r.destination_road_matched ? 1 : 0, r.total_duration_sec, trimErrorM(r));
            }
            // Verify Dunhua 105 specifically avoids the opposite-side fast lane and stops on the right-side slow lane
            {
                shiori::RouteOptions dh_opts{};
                dh_opts.vehicle = shiori::VehicleType::Car;
                dh_opts.dest_road_name = "\xE6\x95\xA6\xE5\x8C\x96\xE5\x8D\x97\xE8\xB7\xAF\xE4\xBA\x8C\xE6\xAE\xB5";
                dh_opts.use_offline_traffic = false;
                const auto r_dh = ctx.calculateRoute({121.5490, 25.0340}, {121.5492096, 25.0284398}, dh_opts);
                ASSERT_TRUE(r_dh.success && r_dh.arrival_side == shiori::ArrivalSide::Right,
                            "Test 20.1 Dunhua105 must arrive on right-side carriageway");
            }
        }

        // 20.2 POI address regression (via searchPoi -> addr_road_name / addr_alley_token)
        {
            struct PoiCase {
                const char* keyword;
                shiori::Wgs84Coord center;
                shiori::Wgs84Coord orig;
                const char* expect_road;
            };
            const PoiCase cases[] = {
                {"\xE4\xBD\xB3\xE9\xA6\xA8\xE7\xBE\x8E\xE9\xA3\x9F\xE5\xB0\x8F\xE8\x88\x96",
                 {121.5284284, 25.1156809}, {121.5260, 25.1130}, "\xE4\xB8\xAD\xE5\xB1\xB1\xE5\x8C\x97\xE8\xB7\xAF\xE5\x85\xAD\xE6\xAE\xB5"},
                {"\xE4\xB8\xAD\xE5\x92\x8C\xE5\x8D\x80\xE5\xBE\xA9\xE8\x88\x88\xE5\xA4\xA7\xE6\xA8\x93\xE5\x9C\xB0\xE4\xB8\x8B\xE5\x81\x9C\xE8\xBB\x8A\xE5\xA0\xB4",
                 {121.5064722, 24.9896893}, {121.5040, 24.9880}, "\xE5\x8D\x97\xE5\xB1\xB1\xE8\xB7\xAF"},
                {"\xE9\xA6\x99\xE6\xA6\xAD\xE5\xB1\x8B\xE4\xBA\x8C\xE6\x89\x8B\xE5\x90\x8D\xE5\x93\x81",
                 {121.5650251, 25.0416247}, {121.5620, 25.0414}, "\xE5\xBF\xA0\xE5\xAD\x9D\xE6\x9D\xB1\xE8\xB7\xAF\xE4\xBA\x94\xE6\xAE\xB5"},
            };
            for (const auto& tc : cases) {
                const auto pois = ctx.searchPoi(tc.keyword, tc.center, 500.0, 5);
                ASSERT_TRUE(!pois.empty(), "Test 20.2 searchPoi returned empty");
                const auto& p = pois[0];
                ASSERT_TRUE(p.addr_road_name == tc.expect_road && p.addr_alley_token.empty(),
                            "Test 20.2 POI addr_road_name / addr_alley_token parse mismatch");
                shiori::RouteOptions opts{};
                opts.vehicle = shiori::VehicleType::Car;
                opts.dest_road_name = p.addr_road_name;
                opts.dest_alley_token = p.addr_alley_token;
                opts.use_offline_traffic = false;
                const auto r = ctx.calculateRoute(tc.orig, p.wgs84, opts);
                ASSERT_TRUE(r.success && r.destination_road_matched, "Test 20.2 POI route failed or unmatched");
                const auto& lnk = rg.link(r.destination_link_id);
                const std::string nm = rg.roadName(lnk.name_str_off);
                ASSERT_TRUE(!hasAlley(nm) && !lnk.isRestrictedLane() && nm.find(tc.expect_road) != std::string::npos,
                            "Test 20.2 POI route snapped to alley/wrong road");
                ASSERT_TRUE(trimErrorM(r) < 1.0, "Test 20.2 POI trim error >= 1.0m");
                std::printf("[PASS] Test 20.2 POI '%s' (addr_road='%s') -> L%u '%s' side=%d lat=%.2fm\n",
                            p.name.c_str(), p.addr_road_name.c_str(), r.destination_link_id, nm.c_str(),
                            static_cast<int>(r.arrival_side), r.destination_lateral_offset_m);
            }
        }

        // 20.3 Divided opposite-carriageway right-side arrival regression
        {
            struct DivCase {
                const char* label;
                shiori::Wgs84Coord orig;
                shiori::Wgs84Coord dest;
                const char* road;
            };
            const DivCase cases[] = {
                {"板橋重慶路247之3號", {121.4610, 24.9980}, {121.4633730, 25.0005191}, "\xE9\x87\x8D\xE6\x85\xB6\xE8\xB7\xAF"},
                {"新店中央二街27號",   {121.5260, 24.9720}, {121.5284344, 24.9737053}, "\xE4\xB8\xAD\xE5\xA4\xAE\xE4\xBA\x8C\xE8\xA1\x97"},
                {"萬華艋舺大道224號", {121.4960, 25.0315}, {121.4991564, 25.0324804}, "\xE8\x89\x8B\xE8\x88\xBA\xE5\xA4\xA7\xE9\x81\x93"},
            };
            for (const auto& tc : cases) {
                shiori::RouteOptions opts{};
                opts.vehicle = shiori::VehicleType::Car;
                opts.dest_road_name = tc.road;
                opts.prefer_right_side_arrival = true;
                opts.use_offline_traffic = false;
                const auto r = ctx.calculateRoute(tc.orig, tc.dest, opts);
                ASSERT_TRUE(r.success && r.destination_road_matched, "Test 20.3 route failed or unmatched");
                ASSERT_TRUE(r.arrival_side == shiori::ArrivalSide::Right && r.destination_lateral_offset_m <= -2.0,
                            "Test 20.3 divided carriageway must arrive on RIGHT side");
                std::printf("[PASS] Test 20.3 %-20s -> L%u '%s' side=Right lat=%.2fm dist=%.0fm dur=%.1fs\n",
                            tc.label, r.destination_link_id,
                            rg.roadName(rg.link(r.destination_link_id).name_str_off).c_str(),
                            r.destination_lateral_offset_m, r.total_distance_m, r.total_duration_sec);
            }
        }

        // 20.4 One-way street both sides legal regression (信義路四段101號 odd/north side)
        {
            shiori::RouteOptions opts{};
            opts.vehicle = shiori::VehicleType::Car;
            opts.dest_road_name = "\xE4\xBF\xA1\xE7\xBE\xA9\xE8\xB7\xAF\xE5\x9B\x9B\xE6\xAE\xB5";
            opts.prefer_right_side_arrival = true;
            opts.use_offline_traffic = false;
            const auto r = ctx.calculateRoute({121.5420, 25.0335}, {121.5473197, 25.0335025}, opts);
            ASSERT_TRUE(r.success && r.destination_road_matched, "Test 20.4 Xinyi 4-101 route failed");
            ASSERT_TRUE(r.arrival_side == shiori::ArrivalSide::Left && r.destination_lateral_offset_m >= 2.0,
                        "Test 20.4 one-way Xinyi Rd Sec 4 #101 must stop on Left side directly");
            ASSERT_TRUE(r.total_distance_m < 1200.0, "Test 20.4 one-way street must NOT force pointless detour");
            std::printf("[PASS] Test 20.4 Xinyi4 #101 (one-way Left OK): L%u side=Left lat=%.2fm dist=%.0fm dur=%.1fs\n",
                        r.destination_link_id, r.destination_lateral_offset_m, r.total_distance_m, r.total_duration_sec);
        }

        // 20.5 Two-way single road right-side approach & zero ETA penalty leak regression
        {
            const auto ctr = shiori::GeoProjection::wgs84ToTwd97(121.5440, 25.0300);
            std::vector<uint32_t> nearby;
            rg.collectLinksInTwd97Box({ctr.x - 400.0, ctr.y - 400.0, ctr.x + 400.0, ctr.y + 400.0}, nearby);
            uint32_t tw_gl = UINT32_MAX;
            for (uint32_t gl : nearby) {
                const auto& l = rg.link(gl);
                if (l.allowSE() && l.allowES() && !l.isElevated() && !l.isRamp() && !l.isRestrictedLane() &&
                    l.frc >= 4u && l.frc <= 6u && l.length_m >= 80u && l.name_str_off != 0) {
                    tw_gl = gl;
                    break;
                }
            }
            ASSERT_TRUE(tw_gl != UINT32_MAX, "Test 20.5 failed to locate a real two-way urban road link");
            const auto poly = rg.linkPolyline(tw_gl);
            const auto& lnk = rg.link(tw_gl);
            const std::string nm = rg.roadName(lnk.name_str_off);
            const double brg_se = shiori::GeoProjection::planarBearingDeg(poly.front().x, poly.front().y, poly.back().x, poly.back().y);
            const double rad = brg_se * 3.14159265358979323846 / 180.0;
            // Origin at 15% along link, destination at 70% along link and 8m LEFT of SE heading (-cos, +sin)
            const double ox = poly.front().x + 0.15 * (poly.back().x - poly.front().x);
            const double oy = poly.front().y + 0.15 * (poly.back().y - poly.front().y);
            const double dx = poly.front().x + 0.70 * (poly.back().x - poly.front().x) - std::cos(rad) * 8.0;
            const double dy = poly.front().y + 0.70 * (poly.back().y - poly.front().y) + std::sin(rad) * 8.0;
            const auto orig_wgs = shiori::GeoProjection::twd97ToWgs84(ox, oy);
            const auto dest_wgs = shiori::GeoProjection::twd97ToWgs84(dx, dy);

            shiori::RouteOptions o_false{};
            o_false.vehicle = shiori::VehicleType::Car;
            o_false.has_pinned_origin_link = true;
            o_false.pinned_origin_link_id = tw_gl;
            o_false.dest_road_name = nm;
            o_false.prefer_right_side_arrival = false;
            o_false.use_offline_traffic = false;
            const auto r_f = ctx.calculateRoute(orig_wgs, dest_wgs, o_false);

            shiori::RouteOptions o_true = o_false;
            o_true.prefer_right_side_arrival = true;
            const auto r_t = ctx.calculateRoute(orig_wgs, dest_wgs, o_true);

            ASSERT_TRUE(r_f.success && r_t.success, "Test 20.5 two-way route failed");
            ASSERT_TRUE(r_f.arrival_side == shiori::ArrivalSide::Left, "Test 20.5 prefer_right=false should arrive Left directly");
            ASSERT_TRUE(r_t.arrival_side == shiori::ArrivalSide::Right && r_t.destination_link_id == tw_gl,
                        "Test 20.5 prefer_right=true must loop around the block and arrive Right on the target link (no short-stopping)");
            // Verify ETA reflects real driving time without leaking dest_state_penalty_sec (+180..240s)
            ASSERT_TRUE(r_t.total_duration_sec < 180.0,
                        "Test 20.5 dest_state_penalty_sec MUST NOT leak into ETA!");
            ASSERT_TRUE(trimErrorM(r_t) < 1.0 && trimErrorM(r_f) < 1.0, "Test 20.5 trim error >= 1.0m");
            std::printf("[PASS] Test 20.5 Two-Way Road L%u '%s': pref_false=(side=%d,%.0fm,%.1fs) vs pref_true=(side=%d,%.0fm,%.1fs)\n",
                        tw_gl, nm.c_str(),
                        static_cast<int>(r_f.arrival_side), r_f.total_distance_m, r_f.total_duration_sec,
                        static_cast<int>(r_t.arrival_side), r_t.total_distance_m, r_t.total_duration_sec);
        }

        // 20.6 Short-hop (< 800m) ElevatedOnly origin must NOT leak onto surface destination
        {
            const shiori::Wgs84Coord jianguo_elev_orig{121.5371, 25.0445}; // Jianguo Viaduct elevated
            const auto orig_t = shiori::GeoProjection::wgs84ToTwd97(jianguo_elev_orig.lon, jianguo_elev_orig.lat);
            const auto esnap = rg.snapToRoad(orig_t.x, orig_t.y, shiori::VehicleType::Car, shiori::RoadLayerFilter::ElevatedOnly, 80.0);
            ASSERT_TRUE(esnap.has_value() && rg.link(esnap->global_link_id).isElevated(), "Test 20.6 expected elevated origin snap");
            const auto s_cands = rg.collectCandidateSnaps(orig_t.x, orig_t.y + 180.0, shiori::VehicleType::Car, shiori::RoadLayerFilter::SurfaceOnly, 80.0, false, 16);
            uint32_t surf_gl = UINT32_MAX;
            for (const auto& sc : s_cands) {
                const auto& l = rg.link(sc.global_link_id);
                if (!l.isElevated() && !l.isRamp() && !l.isTunnel() && l.frc >= 2u && !sc.road_name.empty()) {
                    surf_gl = sc.global_link_id;
                    break;
                }
            }
            ASSERT_TRUE(surf_gl != UINT32_MAX, "Test 20.6 expected nearby surface road under viaduct");
            const auto spoly = rg.linkPolyline(surf_gl);
            const shiori::Wgs84Coord surf_dest = shiori::GeoProjection::twd97ToWgs84(
                0.5 * (spoly.front().x + spoly.back().x), 0.5 * (spoly.front().y + spoly.back().y));
            const std::string surf_name = rg.roadName(rg.link(surf_gl).name_str_off);

            shiori::RouteOptions eopts{};
            eopts.vehicle = shiori::VehicleType::Car;
            eopts.start_layer = shiori::RoadLayerFilter::ElevatedOnly;
            eopts.dest_road_name = surf_name;
            eopts.use_offline_traffic = false;
            const auto r_named = ctx.calculateRoute(jianguo_elev_orig, surf_dest, eopts);
            ASSERT_TRUE(r_named.success && !rg.link(r_named.destination_link_id).isElevated(),
                        "Test 20.6 short-hop ElevatedOnly leaked onto elevated destination (named surface)");

            eopts.dest_road_name.clear();
            const auto r_unnamed = ctx.calculateRoute(jianguo_elev_orig, surf_dest, eopts);
            ASSERT_TRUE(r_unnamed.success && !rg.link(r_unnamed.destination_link_id).isElevated(),
                        "Test 20.6 short-hop ElevatedOnly leaked onto elevated destination (unnamed surface)");
            std::printf("[PASS] Test 20.6 Short-Hop Elevated Non-Leak: named->L%u('%s',elev=%d) unnamed->L%u(elev=%d)\n",
                        r_named.destination_link_id, rg.roadName(rg.link(r_named.destination_link_id).name_str_off).c_str(),
                        rg.link(r_named.destination_link_id).isElevated() ? 1 : 0,
                        r_unnamed.destination_link_id, rg.link(r_unnamed.destination_link_id).isElevated() ? 1 : 0);
        }

        // 20.7 Corner doorplate (< 5m from corner) local tangent must NOT bend backward across turn
        {
            const auto ctr = shiori::GeoProjection::wgs84ToTwd97(121.5450, 25.0350);
            std::vector<uint32_t> nearby;
            rg.collectLinksInTwd97Box({ctr.x - 450.0, ctr.y - 450.0, ctr.x + 450.0, ctr.y + 450.0}, nearby);
            uint32_t p_gl = UINT32_MAX, l_gl = UINT32_MAX;
            bool p_se = true, l_se = true;
            double l_tan = 0.0;
            shiori::Twd97Coord corner_pt{};
            const auto adj = rg.adjEdges();
            for (uint32_t gl : nearby) {
                const auto& pl = rg.link(gl);
                if ((!pl.allowSE() && !pl.allowES()) || pl.length_m < 40u || pl.isElevated() || pl.isRamp() || pl.isRestrictedLane() || pl.frc > 7u) continue;
                const bool pse = pl.allowSE();
                const uint32_t mid_nd = pse ? pl.v_node : pl.u_node;
                const auto& nd = rg.node(mid_nd);
                auto ppoly = rg.linkPolyline(gl);
                if (!pse) std::reverse(ppoly.begin(), ppoly.end());
                if (ppoly.size() < 2) continue;
                const double pb = shiori::GeoProjection::planarBearingDeg(
                    ppoly[ppoly.size() - 2].x, ppoly[ppoly.size() - 2].y, ppoly.back().x, ppoly.back().y);
                for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                    const auto& ed = adj[ei];
                    if (ed.link_id == gl) continue;
                    const auto& ll = rg.link(ed.link_id);
                    if (!(ed.forward_se ? ll.allowSE() : ll.allowES()) || ll.length_m < 40u || ll.isElevated() || ll.isRamp() || ll.isRestrictedLane() || ll.frc > 7u) continue;
                    if (rg.isTurnProhibited(gl, ed.link_id)) continue;
                    auto lpoly = rg.linkPolyline(ed.link_id);
                    if (!ed.forward_se) std::reverse(lpoly.begin(), lpoly.end());
                    if (lpoly.size() < 2) continue;
                    const double lb = shiori::GeoProjection::planarBearingDeg(lpoly[0].x, lpoly[0].y, lpoly[1].x, lpoly[1].y);
                    const double turn = angleDiff(pb, lb);
                    if (turn >= 70.0 && turn <= 110.0) {
                        p_gl = gl; p_se = pse;
                        l_gl = ed.link_id; l_se = ed.forward_se;
                        l_tan = lb;
                        corner_pt = lpoly.front();
                        break;
                    }
                }
                if (l_gl != UINT32_MAX) break;
            }
            ASSERT_TRUE(p_gl != UINT32_MAX && l_gl != UINT32_MAX, "Test 20.7 failed to find orthogonal corner P->L");
            auto ppoly = rg.linkPolyline(p_gl);
            if (!p_se) std::reverse(ppoly.begin(), ppoly.end());
            const auto orig_wgs = shiori::GeoProjection::twd97ToWgs84(
                0.5 * (ppoly.front().x + ppoly.back().x), 0.5 * (ppoly.front().y + ppoly.back().y));
            const double rad = l_tan * 3.14159265358979323846 / 180.0;
            // 3.0m past corner along L, 6.0m to the RIGHT (+cos, -sin)
            const double dest_x = corner_pt.x + std::sin(rad) * 3.0 + std::cos(rad) * 6.0;
            const double dest_y = corner_pt.y + std::cos(rad) * 3.0 - std::sin(rad) * 6.0;
            const auto dest_wgs = shiori::GeoProjection::twd97ToWgs84(dest_x, dest_y);

            shiori::RouteOptions copts{};
            copts.vehicle = shiori::VehicleType::Car;
            copts.has_pinned_origin_link = true;
            copts.pinned_origin_link_id = p_gl;
            copts.has_pinned_dest_link = true;
            copts.pinned_dest_link_id = l_gl;
            copts.dest_road_name = rg.roadName(rg.link(l_gl).name_str_off);
            copts.use_offline_traffic = false;
            const auto r_corner = ctx.calculateRoute(orig_wgs, dest_wgs, copts);
            ASSERT_TRUE(r_corner.success && r_corner.destination_link_id == l_gl,
                        "Test 20.7 corner route must end on pinned link L");
            ASSERT_TRUE(angleDiff(r_corner.destination_approach_heading_deg, l_tan) <= 15.0,
                        "Test 20.7 corner approach heading must match L's tangent (no backward corner bleed!)");
            ASSERT_TRUE(r_corner.arrival_side == shiori::ArrivalSide::Right && r_corner.destination_lateral_offset_m <= -2.0,
                        "Test 20.7 corner doorplate 6m right of L must report ArrivalSide::Right");
            std::printf("[PASS] Test 20.7 Corner Tangent (3m past turn): L%u hdg=%.1f (exp=%.1f, err=%.1fdeg) side=Right lat=%.2fm\n",
                        l_gl, r_corner.destination_approach_heading_deg, l_tan,
                        angleDiff(r_corner.destination_approach_heading_deg, l_tan), r_corner.destination_lateral_offset_m);
            (void)l_se;
        }

        // 20.8 Fallback & single-link polyline trimming regression (geometry.back() vs snapped_destination < 1.0m)
        {
            const auto c101 = shiori::GeoProjection::wgs84ToTwd97(121.5648, 25.0337);
            const auto sn1 = rg.snapToRoad(c101.x, c101.y, shiori::VehicleType::Car, shiori::RoadLayerFilter::SurfaceOnly, 120.0);
            ASSERT_TRUE(sn1.has_value(), "Test 20.8 snap failed");
            uint32_t long_gl = sn1->global_link_id;
            if (rg.link(long_gl).length_m < 80u) {
                std::vector<uint32_t> nbx;
                rg.collectLinksInTwd97Box({c101.x - 300.0, c101.y - 300.0, c101.x + 300.0, c101.y + 300.0}, nbx);
                for (uint32_t gl : nbx) {
                    const auto& l = rg.link(gl);
                    if (l.allowSE() && !l.isElevated() && !l.isRamp() && !l.isRestrictedLane() && l.length_m >= 80u && l.name_str_off != 0) {
                        long_gl = gl;
                        break;
                    }
                }
            }
            const auto lpoly = rg.linkPolyline(long_gl);
            const auto orig_1l = shiori::GeoProjection::twd97ToWgs84(
                lpoly.front().x + 0.25 * (lpoly.back().x - lpoly.front().x),
                lpoly.front().y + 0.25 * (lpoly.back().y - lpoly.front().y));
            const auto dest_1l = shiori::GeoProjection::twd97ToWgs84(
                lpoly.front().x + 0.70 * (lpoly.back().x - lpoly.front().x),
                lpoly.front().y + 0.70 * (lpoly.back().y - lpoly.front().y));
            shiori::RouteOptions o1l{};
            o1l.vehicle = shiori::VehicleType::Car;
            o1l.has_pinned_origin_link = true;
            o1l.pinned_origin_link_id = long_gl;
            o1l.has_pinned_dest_link = true;
            o1l.pinned_dest_link_id = long_gl;
            o1l.dest_road_name = rg.roadName(rg.link(long_gl).name_str_off);
            o1l.use_offline_traffic = false;
            const auto r1l = ctx.calculateRoute(orig_1l, dest_1l, o1l);
            ASSERT_TRUE(r1l.success && r1l.link_ids.size() == 1 && trimErrorM(r1l) < 1.0 && rawDestErrM(r1l, dest_1l) < 0.1,
                        "Test 20.8 single-link route must trim geometry.back() within 1.0m of snapped_destination");

            // Fallback / scooter daytime restriction trap near Taipei Main Station (121.5155, 25.0468)
            shiori::RouteOptions ofb{};
            ofb.vehicle = shiori::VehicleType::Scooter;
            ofb.has_eval_time = true;
            ofb.eval_mmdd = 1225;
            ofb.eval_hhmm = 1200;
            ofb.eval_weekday_bit = static_cast<uint8_t>(1u << 3);
            const shiori::Wgs84Coord fb_dest{121.5155, 25.0468};
            const auto rfb = ctx.calculateRoute({121.5200, 25.0420}, fb_dest, ofb);
            ASSERT_TRUE(rfb.success && trimErrorM(rfb) < 1.0 && rawDestErrM(rfb, fb_dest) < 0.1,
                        "Test 20.8 fallback route must trim geometry.back() within 1.0m of snapped_destination");
            std::printf("[PASS] Test 20.8 Polyline Trim: single_link_err=%.3fm (links=%zu), fallback_err=%.3fm (L%u)\n",
                        trimErrorM(r1l), r1l.link_ids.size(), trimErrorM(rfb), rfb.destination_link_id);
        }

        // 20.9 Curved polyline collectCandidateSnaps accuracy (> 20m chord deviation -> < 1.0m error)
        {
            uint32_t curved_gl = UINT32_MAX;
            shiori::Twd97Coord max_dev_vtx{};
            double max_dev_m = 0.0;
            for (uint32_t gl = 0; gl < rg.linkCount(); ++gl) {
                const auto& l = rg.link(gl);
                if ((!l.allowSE() && !l.allowES()) || l.geom_pt_count < 4u) continue;
                const auto poly = rg.linkPolyline(gl);
                if (poly.size() < 4u) continue;
                const double ax = poly.front().x, ay = poly.front().y;
                const double vx = poly.back().x - ax, vy = poly.back().y - ay;
                const double l2 = vx * vx + vy * vy;
                for (size_t k = 1; k + 1 < poly.size(); ++k) {
                    const double t = (l2 > 1e-6) ? std::clamp(((poly[k].x - ax) * vx + (poly[k].y - ay) * vy) / l2, 0.0, 1.0) : 0.0;
                    const double d = std::hypot(poly[k].x - (ax + t * vx), poly[k].y - (ay + t * vy));
                    if (d > max_dev_m && d > 20.0) {
                        max_dev_m = d;
                        max_dev_vtx = poly[k];
                        curved_gl = gl;
                        break;
                    }
                }
                if (curved_gl != UINT32_MAX) break;
            }
            ASSERT_TRUE(curved_gl != UINT32_MAX, "Test 20.9 expected a curved link with > 20m chord deviation");
            const shiori::Twd97Coord query_pt{max_dev_vtx.x + 2.0, max_dev_vtx.y + 1.5};
            const auto cands = rg.collectCandidateSnaps(
                query_pt.x, query_pt.y, shiori::VehicleType::Car, shiori::RoadLayerFilter::Auto, 110.0, false, 32);
            bool found_curved = false;
            double dist_err = 999.0, proj_err = 999.0;
            const auto cpoly = rg.linkPolyline(curved_gl);
            shiori::Twd97Coord true_proj{};
            double true_dist = 0.0;
            ASSERT_TRUE(projectPolyExact(cpoly, query_pt, true_proj, true_dist), "Test 20.9 exact projection failed");
            for (const auto& c : cands) {
                if (c.global_link_id == curved_gl) {
                    found_curved = true;
                    dist_err = std::abs(c.distance_m - true_dist);
                    proj_err = shiori::GeoProjection::planarDistance(c.projected_pt.x, c.projected_pt.y, true_proj.x, true_proj.y);
                    break;
                }
            }
            ASSERT_TRUE(found_curved && dist_err < 1.0 && proj_err < 1.0,
                        "Test 20.9 collectCandidateSnaps must project accurately onto full curved polyline (< 1.0m error)");
            std::printf("[PASS] Test 20.9 Curved Polyline Snap: L%u (chord_dev=%.1fm) dist_err=%.3fm proj_err=%.3fm\n",
                        curved_gl, max_dev_m, dist_err, proj_err);
        }
    }

    // 21. Jianguo Expressway NB tunnel exit: fork1 N424789 (新生南路出口 LEFT vs mainline RIGHT) then
    //     fork2 N23842 (mainline LEFT vs 辛亥路出口 RIGHT). Correct guidance: keep_right AT fork1, then
    //     keep-left lane guidance AT fork2, and NO left-pull step anywhere before fork1.
    // B-09: the old Test 21 used wall-clock time + offline traffic, so at daytime peaks the router legally
    // picked different routes (08:00 avoids the tunnel; 17:30 exits right at fork2 -> no left pull, so no
    // guard is needed) and the fixed-index asserts failed. Now every run passes an explicit eval time with
    // offline traffic ON (app default), at 03:00 / 08:00 / 17:30 on an ordinary weekday.
    if (ctx.networkEpoch().find("osm") != std::string::npos) {
        const shiori::Twd97Coord jg_fork1 = shiori::GeoProjection::wgs84ToTwd97(121.53031, 25.02055); // N424789
        const shiori::Twd97Coord jg_fork2 = shiori::GeoProjection::wgs84ToTwd97(121.53190, 25.02182); // N23842
        auto stepDist = [](const shiori::RouteStep& st, const shiori::Twd97Coord& p) {
            const auto q = shiori::GeoProjection::wgs84ToTwd97(st.location.lon, st.location.lat);
            return shiori::GeoProjection::planarDistance(q.x, q.y, p.x, p.y);
        };
        auto leftPull = [](const shiori::RouteStep& st) {
            using MT = shiori::ManeuverType;
            if (st.maneuver == MT::SlightLeft || st.maneuver == MT::TurnLeft || st.maneuver == MT::SharpLeft ||
                st.maneuver == MT::EnterRampLeft || st.maneuver == MT::TwoStageLeftTurn ||
                st.voice_key.find("left") != std::string::npos) return true;
            if (st.maneuver == MT::Continue && st.lane_count >= 2u && st.recommended_lane_mask != 0u) {
                const bool l = (st.recommended_lane_mask & 1u) != 0u;
                const bool r = (st.recommended_lane_mask & (1u << (st.lane_count - 1u))) != 0u;
                return l && !r;
            }
            return false;
        };
        auto hasPair = [](const std::vector<uint32_t>& lids, uint32_t a, uint32_t b) {
            for (size_t i = 0; i + 1 < lids.size(); ++i) if (lids[i] == a && lids[i + 1] == b) return true;
            return false;
        };
        // Returns 0 on success; validates fork-anchored guidance for a route that stays on the mainline at both forks.
        auto checkKeepRightThenLeft = [&](const shiori::RouteResult& r, const char* tag, uint16_t hhmm) -> int {
            int it = -1, i1 = -1, i2 = -1;
            for (int i = 0; i < static_cast<int>(r.steps.size()); ++i) {
                if (it < 0 && r.steps[i].maneuver == shiori::ManeuverType::EnterTunnel) it = i;
                if (i1 < 0 && stepDist(r.steps[i], jg_fork1) <= 10.0) i1 = i;
                if (i2 < 0 && stepDist(r.steps[i], jg_fork2) <= 10.0) i2 = i;
            }
            ASSERT_TRUE(it >= 0, "Test 21 route must contain EnterTunnel (Jianguo NB underpass)");
            ASSERT_TRUE(i1 == it + 1, "Test 21 first step after tunnel must be anchored at fork1 N424789 (<=10m)");
            ASSERT_TRUE(r.steps[i1].maneuver == shiori::ManeuverType::SlightRight && r.steps[i1].voice_key == "keep_right",
                        "Test 21 fork1 N424789 step must be SlightRight/keep_right");
            ASSERT_TRUE(i2 == i1 + 1, "Test 21 step after keep_right must be anchored at fork2 N23842 (<=10m)");
            ASSERT_TRUE(leftPull(r.steps[i2]) && r.steps[i2].lane_count == 3 && r.steps[i2].recommended_lane_mask == 0x3,
                        "Test 21 fork2 N23842 step must be keep-left lane guidance (lanes=3, rec=0x3)");
            for (int i = it; i < i1; ++i) {
                ASSERT_TRUE(!leftPull(r.steps[i]), "Test 21 must not emit any left-pull step before passing fork1");
            }
            std::printf("[PASS] Test 21 %s (%04u TST): EnterTunnel[%d] -> KeepRight@N424789[%d] (%.1fm from fork, gap %.0fm) -> KeepLeftLane@N23842[%d] (lanes=%u rec=0x%x)\n",
                        tag, hhmm, it, i1, stepDist(r.steps[i1], jg_fork1), r.steps[i1].distance_m, i2,
                        r.steps[i2].lane_count, r.steps[i2].recommended_lane_mask);
            return 0;
        };

        const uint16_t eval_times[] = {300, 800, 1730};
        for (uint16_t hhmm : eval_times) {
            shiori::RouteOptions base{};
            base.vehicle = shiori::VehicleType::Car;
            base.has_origin_heading = true;
            base.use_offline_traffic = true;
            base.has_eval_time = true;
            base.eval_mmdd = 1216;             // ordinary weekday (not a holiday)
            base.eval_hhmm = hhmm;
            base.eval_weekday_bit = (1u << 3); // Wed (Sun = bit0)

            // 21a: link-pinned mainline run (L499349 before underpass -> L846039 Jianguo viaduct north):
            // route is forced through both forks regardless of traffic -> must pass at every time slot.
            shiori::RouteOptions pin = base;
            pin.origin_heading_deg = 146.0;
            pin.has_pinned_origin_link = true;
            pin.pinned_origin_link_id = 499349u;
            pin.has_pinned_dest_link = true;
            pin.pinned_dest_link_id = 846039u;
            auto r_pin = ctx.calculateRoute({121.52662, 25.01921}, {121.53782, 25.03108}, pin);
            ASSERT_TRUE(r_pin.success, "Test 21a pinned Jianguo NB route failed");
            ASSERT_TRUE(hasPair(r_pin.link_ids, 499346u, 1300508u) && hasPair(r_pin.link_ids, 443506u, 443507u),
                        "Test 21a pinned route must stay on mainline at fork1 (L499346->L1300508) and fork2 (L443506->L443507)");
            if (checkKeepRightThenLeft(r_pin, "21a pinned L499349->L846039", hhmm) != 0) return 1;

            // 21b: realistic user OD (汀州路 entrance -> 內湖). Traffic may legally change the route, so assert the
            // invariant for whichever fork pattern the route actually takes (never a vacuous fixed index).
            shiori::RouteOptions real = base;
            real.origin_heading_deg = 150.0;
            auto r_real = ctx.calculateRoute({121.52625, 25.01995}, {121.59200, 25.07500}, real);
            ASSERT_TRUE(r_real.success, "Test 21b Jianguo NB realistic route failed");
            const bool f1_main = hasPair(r_real.link_ids, 499346u, 1300508u);
            const bool f2_main = hasPair(r_real.link_ids, 443506u, 443507u);
            const bool f2_exit = hasPair(r_real.link_ids, 443506u, 21254u);
            if (f1_main && f2_main) {
                if (checkKeepRightThenLeft(r_real, "21b 汀州路->內湖 mainline", hhmm) != 0) return 1;
            } else if (f1_main && f2_exit) {
                int it = -1, i1 = -1;
                for (int i = 0; i < static_cast<int>(r_real.steps.size()); ++i) {
                    if (it < 0 && r_real.steps[i].maneuver == shiori::ManeuverType::EnterTunnel) it = i;
                    if (i1 < 0 && stepDist(r_real.steps[i], jg_fork1) <= 10.0) i1 = i;
                }
                ASSERT_TRUE(it >= 0, "Test 21b (fork2 exit) route must contain EnterTunnel");
                const int stop = (i1 >= 0) ? i1 + 1 : static_cast<int>(r_real.steps.size());
                for (int i = it; i < stop; ++i) {
                    if (stepDist(r_real.steps[i], jg_fork2) <= 10.0) break;
                    ASSERT_TRUE(!leftPull(r_real.steps[i]), "Test 21b (fork2 exit) must not emit a left-pull at/before fork1");
                }
                std::printf("[PASS] Test 21b 汀州路->內湖 (%04u TST): traffic route exits right at fork2 (辛亥路出口) -> no left pull, keep_right guard correctly not required (%.1f km)\n",
                            hhmm, r_real.total_distance_m / 1000.0);
            } else {
                std::printf("[PASS] Test 21b 汀州路->內湖 (%04u TST): traffic route avoids Jianguo underpass forks (%.1f km, delay %.0fs) -> fork guidance N/A\n",
                            hhmm, r_real.total_distance_m / 1000.0, r_real.traffic_delay_sec);
            }
        }
    }

    // 22. B-08 (T-20270101-17): Bounded bidirectional search & explicit RouteFailureReason codes.
    //     Unreachable destinations must fail fast (< 2s) with a non-None failure_reason (never sweeping
    //     the whole island or emitting a fake 1-link stub on s_gl), while previously >10s TR pinned cases
    //     and 500km cross-island routes remain fast and exact.
    if (ctx.networkEpoch().find("osm") != std::string::npos) {
        // 22a. Cross-island disconnects: Taipei -> Kinmen, Kaohsiung -> Penghu
        {
            shiori::RouteOptions o{};
            o.vehicle = shiori::VehicleType::Car;
            o.use_offline_traffic = false;
            const auto r_km = ctx.calculateRoute({121.5645, 25.0339}, {118.3186, 24.4321}, o);
            ASSERT_TRUE(!r_km.success && r_km.failure_reason == shiori::RouteFailureReason::NoRouteExhausted,
                        "Test 22a Taipei->Kinmen must fail with NoRouteExhausted");
            ASSERT_TRUE(r_km.compute_time_ms < 2000.0 && r_km.search_pops > 0u,
                        "Test 22a Taipei->Kinmen must fail in < 2s");

            const auto r_ph = ctx.calculateRoute({120.3026, 22.6396}, {119.5664, 23.5655}, o);
            ASSERT_TRUE(!r_ph.success && r_ph.failure_reason == shiori::RouteFailureReason::NoRouteExhausted,
                        "Test 22a Kaohsiung->Penghu must fail with NoRouteExhausted");
            ASSERT_TRUE(r_ph.compute_time_ms < 2000.0 && r_ph.search_pops > 0u,
                        "Test 22a Kaohsiung->Penghu must fail in < 2s");
            std::printf("[PASS] Test 22a Island disconnects: Kinmen %.1fms (%u pops, fr=%u), Penghu %.1fms (%u pops, fr=%u)\n",
                        r_km.compute_time_ms, r_km.search_pops, static_cast<unsigned>(r_km.failure_reason),
                        r_ph.compute_time_ms, r_ph.search_pops, static_cast<unsigned>(r_ph.failure_reason));
        }

        // 22b. Previously >10s T-12 TR pinned cases must resolve cleanly in < 2s (real detour to pinned dest, no 1-link stub)
        {
            struct TrCase {
                const char* tag;
                shiori::Wgs84Coord o, d;
                double ohdg;
                uint32_t e0, e1;
            };
            const TrCase trs[] = {
                {"T12_69694", {120.2113906, 22.9874211}, {120.2112016, 22.9875139},  3.70,  428279u,  132033u},
                {"T12_69704", {120.2977057, 23.3859675}, {120.2977293, 23.3861749}, 38.96, 1307998u, 1326866u},
            };
            for (const auto& tc : trs) {
                shiori::RouteOptions o{};
                o.vehicle = shiori::VehicleType::Car;
                o.use_offline_traffic = false;
                o.has_origin_heading = true;
                o.origin_heading_deg = tc.ohdg;
                o.has_pinned_origin_link = true;
                o.pinned_origin_link_id = tc.e0;
                o.has_pinned_dest_link = true;
                o.pinned_dest_link_id = tc.e1;
                o.strict_pinned_dest = true;
                o.prefer_right_side_arrival = false;
                const auto r = ctx.calculateRoute(tc.o, tc.d, o);
                ASSERT_TRUE(r.compute_time_ms < 2000.0, "Test 22b T-12 TR case (strict) must complete in < 2s");
                ASSERT_TRUE(r.success && r.failure_reason == shiori::RouteFailureReason::None &&
                            r.link_ids.size() >= 2u && r.link_ids.front() == tc.e0 && r.link_ids.back() == tc.e1,
                            "Test 22b T-12 TR case (strict) must find a real multi-link detour to pinned e1");
                // Also verify default (non-strict App) mode terminates fast (< 2s) without sweeping the island
                shiori::RouteOptions o_def = o;
                o_def.strict_pinned_dest = false;
                const auto r_def = ctx.calculateRoute(tc.o, tc.d, o_def);
                ASSERT_TRUE(r_def.compute_time_ms < 2000.0, "Test 22b T-12 TR case (default) must complete in < 2s");
                std::printf("[PASS] Test 22b %s: strict=%.1fm (%zu links, %.1fms, %u pops) | default=%.1fms (%u pops)\n",
                            tc.tag, r.total_distance_m, r.link_ids.size(), r.compute_time_ms, r.search_pops,
                            r_def.compute_time_ms, r_def.search_pops);
            }
        }

        // 22c. Pinned destination on a vehicle-disallowed link (scooter pinned to Xi-Wu Viaduct L650749)
        //      and mainland one-way sink trap must return explicit failure (< 2s), never a fake 1-link stub.
        {
            shiori::RouteOptions o{};
            o.vehicle = shiori::VehicleType::Scooter;
            o.use_offline_traffic = false;
            o.has_pinned_dest_link = true;
            o.pinned_dest_link_id = 650749u; // Xi-Wu Viaduct (car/bigbike only)
            o.strict_pinned_dest = true;
            const auto r_ban = ctx.calculateRoute({121.4525, 25.0735}, {121.4520, 25.0731}, o);
            ASSERT_TRUE(!r_ban.success &&
                        r_ban.failure_reason == shiori::RouteFailureReason::PinnedDestinationUnreachable &&
                        r_ban.compute_time_ms < 2000.0,
                        "Test 22c strict scooter pinned to disallowed viaduct must fail fast with PinnedDestinationUnreachable");

            // Find a genuine one-way source-only link (0 legal incoming edges) on mainland and pin it as destination
            shiori::SnetRoadGraph rg;
            ASSERT_TRUE(rg.open(paths.routing_snet), "Test 22c open routing.snet failed");
            uint32_t sink_gl = UINT32_MAX;
            shiori::Wgs84Coord sink_orig{}, sink_dest{};
            for (uint32_t gl = 0; gl < rg.linkCount(); ++gl) {
                const auto& cl = rg.link(gl);
                if (cl.allowSE() == cl.allowES()) continue; // one-way only
                if (cl.isElevated() || cl.isRamp() || cl.frc < 3u || cl.frc > 7u || cl.length_m < 30u) continue;
                const uint32_t entry_nd = cl.allowSE() ? cl.u_node : cl.v_node;
                const auto& nd = rg.node(entry_nd);
                bool has_in = false;
                for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                    const auto& ed = rg.adjEdges()[ei];
                    if (ed.link_id == gl) continue;
                    const auto& in_cl = rg.link(ed.link_id);
                    const bool real_in_se = !ed.forward_se;
                    if ((real_in_se ? in_cl.allowSE() : in_cl.allowES()) &&
                        shiori::SnetRoadGraph::isVehicleAllowed(in_cl, shiori::VehicleType::Car, false)) {
                        has_in = true;
                        break;
                    }
                }
                if (has_in) continue;
                const auto poly = rg.linkPolyline(gl);
                if (poly.size() < 2) continue;
                const auto w = shiori::GeoProjection::twd97ToWgs84(
                    0.5 * (poly.front().x + poly.back().x), 0.5 * (poly.front().y + poly.back().y));
                if (w.lon < 120.0 || w.lon > 122.0 || w.lat < 22.0 || w.lat > 25.3) continue; // Taiwan mainland
                // Origin 300m away on a nearby drivable surface link
                const auto osnap = rg.snapToRoad(poly.front().x + 300.0, poly.front().y,
                                                 shiori::VehicleType::Car, shiori::RoadLayerFilter::SurfaceOnly, 150.0);
                if (!osnap.has_value() || osnap->global_link_id == gl) continue;
                sink_gl = gl;
                sink_orig = shiori::GeoProjection::twd97ToWgs84(osnap->projected_pt.x, osnap->projected_pt.y);
                sink_dest = w;
                break;
            }
            ASSERT_TRUE(sink_gl != UINT32_MAX, "Test 22c failed to locate a mainland one-way zero-in-degree link");
            shiori::RouteOptions osink{};
            osink.vehicle = shiori::VehicleType::Car;
            osink.use_offline_traffic = false;
            osink.has_pinned_dest_link = true;
            osink.pinned_dest_link_id = sink_gl;
            osink.strict_pinned_dest = true;
            const auto r_sink = ctx.calculateRoute(sink_orig, sink_dest, osink);
            ASSERT_TRUE(!r_sink.success && r_sink.failure_reason != shiori::RouteFailureReason::None &&
                        r_sink.compute_time_ms < 2000.0,
                        "Test 22c unreachable mainland pinned destination must fail fast (< 2s) with explicit reason");
            std::printf("[PASS] Test 22c Pinned unreachable: viaduct_ban=%.2fms (fr=%u), mainland_zero_in=L%u %.2fms (%u pops, fr=%u)\n",
                        r_ban.compute_time_ms, static_cast<unsigned>(r_ban.failure_reason),
                        sink_gl, r_sink.compute_time_ms, r_sink.search_pops, static_cast<unsigned>(r_sink.failure_reason));
        }

        // 22d. Cross-island 515km Car route (Taipei -> Taitung) must remain unaffected by search caps
        {
            shiori::RouteOptions o{};
            o.vehicle = shiori::VehicleType::Car;
            o.use_offline_traffic = false;
            const auto r_ttt = ctx.calculateRoute({121.5645, 25.0339}, {121.1438, 22.7583}, o);
            ASSERT_TRUE(r_ttt.success && r_ttt.failure_reason == shiori::RouteFailureReason::None &&
                        r_ttt.total_distance_m > 450000.0 && r_ttt.search_pops > 0u,
                        "Test 22d Taipei->Taitung (Car) must still succeed cleanly");
            std::printf("[PASS] Test 22d Long cross-island intact: Taipei->Taitung %.1f km in %.1fms (%u pops, fr=%u)\n",
                        r_ttt.total_distance_m / 1000.0, r_ttt.compute_time_ms,
                        r_ttt.search_pops, static_cast<unsigned>(r_ttt.failure_reason));
        }

        // 22e. iOS App soft-degradation regression (`strict_pinned_dest == false` default):
        //      searchAddress/searchPoi always pass `has_pinned_dest_link = true` (and live nav passes
        //      `has_pinned_origin_link = true`). Disallowed/out-of-range pinned links must degrade safely
        //      to nearby legal surface roads, and Taipei Main Station daytime scooter Pass 2 fallback must
        //      still succeed when pinned links are present in non-strict mode.
        {
            // (1) Scooter with soft pin on car-only viaduct L650749 -> must degrade safely onto nearby surface road
            shiori::RouteOptions soft_ban{};
            soft_ban.vehicle = shiori::VehicleType::Scooter;
            soft_ban.use_offline_traffic = false;
            soft_ban.has_pinned_dest_link = true;
            soft_ban.pinned_dest_link_id = 650749u;
            soft_ban.strict_pinned_dest = false;
            const auto r_soft_ban = ctx.calculateRoute({121.4525, 25.0735}, {121.4520, 25.0731}, soft_ban);
            ASSERT_TRUE(r_soft_ban.success && r_soft_ban.failure_reason == shiori::RouteFailureReason::None &&
                        r_soft_ban.compute_time_ms < 2000.0 && r_soft_ban.destination_link_id != 650749u,
                        "Test 22e soft pin on scooter-disallowed viaduct must degrade safely to legal road");

            // Same inputs with strict_pinned_dest = true -> must fail fast with PinnedDestinationUnreachable
            shiori::RouteOptions strict_ban = soft_ban;
            strict_ban.strict_pinned_dest = true;
            const auto r_strict_ban = ctx.calculateRoute({121.4525, 25.0735}, {121.4520, 25.0731}, strict_ban);
            ASSERT_TRUE(!r_strict_ban.success &&
                        r_strict_ban.failure_reason == shiori::RouteFailureReason::PinnedDestinationUnreachable &&
                        r_strict_ban.compute_time_ms < 2000.0,
                        "Test 22e strict pin on scooter-disallowed viaduct must fail with PinnedDestinationUnreachable");

            // (2) Out-of-range/stale search.sqlite link_id with strict_pinned_dest = false -> must degrade safely
            shiori::RouteOptions soft_oob = soft_ban;
            soft_oob.pinned_dest_link_id = 99999999u;
            const auto r_soft_oob = ctx.calculateRoute({121.4525, 25.0735}, {121.4520, 25.0731}, soft_oob);
            ASSERT_TRUE(r_soft_oob.success && r_soft_oob.failure_reason == shiori::RouteFailureReason::None &&
                        r_soft_oob.compute_time_ms < 2000.0,
                        "Test 22e stale/out-of-range soft pinned_dest_link_id must degrade safely");

            // (3) Taipei Main Station daytime scooter trap with soft pinned dest (and GPS pinned origin) ->
            //     Pass 2 fallback must still succeed cleanly
            shiori::SnetRoadGraph rg;
            ASSERT_TRUE(rg.open(paths.routing_snet), "Test 22e open routing.snet failed");
            const auto orig_tms = shiori::GeoProjection::wgs84ToTwd97(121.5200, 25.0420);
            const auto dest_tms = shiori::GeoProjection::wgs84ToTwd97(121.5155, 25.0468);
            const auto osnap_tms = rg.snapToRoad(orig_tms.x, orig_tms.y, shiori::VehicleType::Scooter,
                                                 shiori::RoadLayerFilter::Auto, 120.0);
            const auto dsnap_tms = rg.snapToRoad(dest_tms.x, dest_tms.y, shiori::VehicleType::Car,
                                                 shiori::RoadLayerFilter::Auto, 120.0);
            ASSERT_TRUE(osnap_tms.has_value() && dsnap_tms.has_value(), "Test 22e TMS snap failed");
            shiori::RouteOptions tms_opts{};
            tms_opts.vehicle = shiori::VehicleType::Scooter;
            tms_opts.has_eval_time = true;
            tms_opts.eval_mmdd = 1225;
            tms_opts.eval_hhmm = 1200;
            tms_opts.eval_weekday_bit = static_cast<uint8_t>(1u << 3);
            tms_opts.has_pinned_origin_link = true;
            tms_opts.pinned_origin_link_id = osnap_tms->global_link_id;
            tms_opts.has_pinned_dest_link = true;
            tms_opts.pinned_dest_link_id = dsnap_tms->global_link_id;
            tms_opts.strict_pinned_dest = false;
            const auto r_tms = ctx.calculateRoute({121.5200, 25.0420}, {121.5155, 25.0468}, tms_opts);
            ASSERT_TRUE(r_tms.success && r_tms.failure_reason == shiori::RouteFailureReason::None &&
                        r_tms.compute_time_ms < 2000.0,
                        "Test 22e Taipei Main Station daytime scooter with soft pinned origin/dest must succeed via Pass 2 fallback");
            std::printf("[PASS] Test 22e App Soft Degradation: viaduct_soft=L%u (%.1fms) vs strict=fr%u (%.2fms), oob_soft=OK (%.1fms), TMS_daytime_scooter=OK (%.1fms, L%u)\n",
                        r_soft_ban.destination_link_id, r_soft_ban.compute_time_ms,
                        static_cast<unsigned>(r_strict_ban.failure_reason), r_strict_ban.compute_time_ms,
                        r_soft_oob.compute_time_ms, r_tms.compute_time_ms, r_tms.destination_link_id);
        }
    }

    // 23. T-20270102-07 Destination Right-Side Arrival End-to-End Regression Suite
    //     Covers: two-way opposite-side approach U-turn/loop, divided dual-carriageway (peak traffic,
    //     curved junction entry, mixed one-way/two-way transition, soft wrong-side pin, No-Hint Google/map-tap),
    //     genuine one-way Left-side legal stop, alternatives/scooter/reroute consistency, and >=12 live search.sqlite
    //     doorplates & POIs end-to-end.
    if (ctx.networkEpoch().find("osm") != std::string::npos) {
        shiori::SnetRoadGraph rg23;
        ASSERT_TRUE(rg23.open(paths.routing_snet), "Test 23 failed to open routing.snet");

        auto offsetWgs = [](shiori::Wgs84Coord base, double dx_m, double dy_m) -> shiori::Wgs84Coord {
            const auto t = shiori::GeoProjection::wgs84ToTwd97(base.lon, base.lat);
            return shiori::GeoProjection::twd97ToWgs84(t.x + dx_m, t.y + dy_m);
        };

        // 23a. Two-way urban arterials & streets approached from opposite side -> MUST loop/U-turn to arrive Right
        {
            struct TwoWayCase {
                const char* query;
                double dx_m;
                double dy_m;
                bool use_traffic;
            };
            const TwoWayCase cases[] = {
                {"\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE6\x9D\xBE\xE5\xB1\xB1\xE5\x8D\x80\xE5\x85\xAB\xE5\xBE\xB7\xE8\xB7\xAF\xE4\xB8\x89\xE6\xAE\xB5" "20\xE8\x99\x9F", 900.0, 0.0, false},
                {"\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE4\xB8\xAD\xE5\xB1\xB1\xE5\x8D\x80\xE6\xB0\x91\xE7\x94\x9F\xE6\x9D\xB1\xE8\xB7\xAF\xE4\xBA\x8C\xE6\xAE\xB5" "100\xE8\x99\x9F", 900.0, 0.0, false},
                {"\xE5\x8F\xB0\xE4\xB8\xAD\xE5\xB8\x82\xE5\x8C\x97\xE5\xB1\xAF\xE5\x8D\x80\xE6\x9D\xB1\xE5\xB1\xB1\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5" "67\xE8\x99\x9F", 0.0, -900.0, true},
                {"\xE6\xA1\x83\xE5\x9C\x92\xE5\xB8\x82\xE6\xA1\x83\xE5\x9C\x92\xE5\x8D\x80\xE4\xB8\xAD\xE6\xAD\xA3\xE8\xB7\xAF" "500\xE8\x99\x9F", -900.0, 0.0, false},
                {"\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE5\xA4\xA7\xE5\xAE\x89\xE5\x8D\x80\xE7\x91\x9E\xE5\xAE\x89\xE8\xA1\x97" "71\xE5\xB7\xB7" "1\xE8\x99\x9F", -700.0, 0.0, false},
            };
            for (const auto& tc : cases) {
                const auto addrs = ctx.searchAddress(tc.query, 1);
                ASSERT_TRUE(!addrs.empty(), "Test 23a searchAddress returned empty");
                const auto& a = addrs[0];
                shiori::RouteOptions o{};
                o.vehicle = shiori::VehicleType::Car;
                o.dest_road_name = a.road;
                o.dest_alley_token = a.alley_token;
                o.prefer_right_side_arrival = true;
                o.use_offline_traffic = tc.use_traffic;
                o.has_eval_time = true;
                o.eval_mmdd = 102;
                o.eval_hhmm = 1800;
                o.eval_weekday_bit = static_cast<uint8_t>(1u << 5);
                const auto r = ctx.calculateRoute(offsetWgs(a.wgs84, tc.dx_m, tc.dy_m), a.wgs84, o);
                ASSERT_TRUE(r.success && r.destination_road_matched, "Test 23a route failed or road unmatched");
                ASSERT_TRUE(r.arrival_side == shiori::ArrivalSide::Right && r.destination_lateral_offset_m <= -2.0,
                            "Test 23a two-way opposite-side approach MUST loop/U-turn to arrive Right");
            }
            std::printf("[PASS] Test 23a Two-Way Opposite-Side Loop/U-Turn: 5/5 urban roads arrived Right\n");
        }

        // 23b. Divided dual-carriageway edge cases:
        //      (1) 18:00 peak traffic (復興南路一段101號)
        //      (2) curved/diagonal wrong-side junction link (光復南路100號)
        //      (3) mixed one-way/two-way divided transition (后里復興街43號)
        //      (4) soft-pinned wrong carriageway (復興南路一段101號 pinned to SB L761683)
        //      (5) No-Hint Google Maps / map-tap boulevard pins (no back-alley hijack!)
        {
            auto queryFirst = [&](const char* q) -> shiori::AddressResult {
                const auto res = ctx.searchAddress(q, 1);
                return res.empty() ? shiori::AddressResult{} : res[0];
            };
            const auto a_fx = queryFirst("\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE5\xA4\xA7\xE5\xAE\x89\xE5\x8D\x80\xE5\xBE\xA9\xE8\x88\x88\xE5\x8D\x97\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5" "101\xE8\x99\x9F");
            const auto a_gf = queryFirst("\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE5\xA4\xA7\xE5\xAE\x89\xE5\x8D\x80\xE5\x85\x89\xE5\xBE\xA9\xE5\x8D\x97\xE8\xB7\xAF" "100\xE8\x99\x9F");
            const auto a_hl = queryFirst("\xE5\x8F\xB0\xE4\xB8\xAD\xE5\xB8\x82\xE5\x90\x8E\xE9\x87\x8C\xE5\x8D\x80\xE5\xBE\xA9\xE8\x88\x88\xE8\xA1\x97" "43\xE8\x99\x9F");
            const auto a_zs = queryFirst("\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE4\xB8\xAD\xE5\xB1\xB1\xE5\x8D\x80\xE4\xB8\xAD\xE5\xB1\xB1\xE5\x8C\x97\xE8\xB7\xAF\xE4\xBA\x8C\xE6\xAE\xB5" "100\xE8\x99\x9F");
            const auto a_dh = queryFirst("\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE6\x9D\xBE\xE5\xB1\xB1\xE5\x8D\x80\xE6\x95\xA6\xE5\x8C\x96\xE5\x8D\x97\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5" "108\xE8\x99\x9F");
            ASSERT_TRUE(!a_fx.road.empty() && !a_gf.road.empty() && !a_hl.road.empty() &&
                        !a_zs.road.empty() && !a_dh.road.empty(),
                        "Test 23b searchAddress lookup failed");

            shiori::RouteOptions peak{};
            peak.vehicle = shiori::VehicleType::Car;
            peak.prefer_right_side_arrival = true;
            peak.use_offline_traffic = true;
            peak.has_eval_time = true;
            peak.eval_mmdd = 102;
            peak.eval_hhmm = 1800;
            peak.eval_weekday_bit = static_cast<uint8_t>(1u << 5);

            // (1) Peak traffic on Fuxing S Rd Sec 1 #101 from North
            auto o1 = peak;
            o1.dest_road_name = a_fx.road;
            const auto r1 = ctx.calculateRoute(offsetWgs(a_fx.wgs84, 0.0, 1000.0), a_fx.wgs84, o1);
            ASSERT_TRUE(r1.success && r1.destination_road_matched && r1.arrival_side == shiori::ArrivalSide::Right,
                        "Test 23b(1) Fuxing S 101 at 18:00 peak traffic must arrive on Right carriageway");

            // (2) Curved wrong-side link on Guangfu S Rd #100 from South
            auto o2 = peak;
            o2.dest_road_name = a_gf.road;
            const auto r2 = ctx.calculateRoute(offsetWgs(a_gf.wgs84, 0.0, -1000.0), a_gf.wgs84, o2);
            ASSERT_TRUE(r2.success && r2.destination_road_matched && r2.arrival_side == shiori::ArrivalSide::Right,
                        "Test 23b(2) Guangfu S 100 must reject diagonal wrong-side link and arrive Right");

            // (3) Mixed one-way / two-way divided transition on Houli Fuxing St #43 from South
            auto o3 = peak;
            o3.dest_road_name = a_hl.road;
            const auto r3 = ctx.calculateRoute(offsetWgs(a_hl.wgs84, 0.0, -1000.0), a_hl.wgs84, o3);
            ASSERT_TRUE(r3.success && r3.destination_road_matched && r3.arrival_side == shiori::ArrivalSide::Right,
                        "Test 23b(3) Houli Fuxing St 43 mixed divided link must arrive Right");

            // (4) Soft-pinned wrong carriageway (SB L761683) on Fuxing S Rd #101 with prefer_right=true
            auto o4 = peak;
            o4.has_pinned_dest_link = true;
            o4.pinned_dest_link_id = 761683u;
            o4.strict_pinned_dest = false;
            const auto r4 = ctx.calculateRoute(offsetWgs(a_fx.wgs84, 0.0, 1000.0), a_fx.wgs84, o4);
            ASSERT_TRUE(r4.success && r4.arrival_side == shiori::ArrivalSide::Right && r4.destination_link_id != 761683u,
                        "Test 23b(4) soft pin on wrong divided carriageway must switch to Right carriageway");

            // (5) No-Hint Google Maps / map-tap boulevard pins must NOT be hijacked into rear one-way alleys
            const auto r5_zs = ctx.calculateRoute(offsetWgs(a_zs.wgs84, 0.0, -1000.0), a_zs.wgs84, peak);
            const auto r5_fx = ctx.calculateRoute(offsetWgs(a_fx.wgs84, 0.0, 1000.0), a_fx.wgs84, peak);
            const auto r5_dh = ctx.calculateRoute(offsetWgs(a_dh.wgs84, 0.0, 1000.0), a_dh.wgs84, peak);
            ASSERT_TRUE(r5_zs.success && r5_zs.arrival_side == shiori::ArrivalSide::Right &&
                        rg23.roadName(rg23.link(r5_zs.destination_link_id).name_str_off).find("\xE5\xB7\xB7") == std::string::npos,
                        "Test 23b(5) No-Hint Zhongshan N 100 must arrive Right on boulevard (not rear alley)");
            ASSERT_TRUE(r5_fx.success && r5_fx.arrival_side == shiori::ArrivalSide::Right &&
                        rg23.roadName(rg23.link(r5_fx.destination_link_id).name_str_off).find("\xE5\xB7\xB7") == std::string::npos,
                        "Test 23b(5) No-Hint Fuxing S 101 must arrive Right on boulevard (not rear alley)");
            ASSERT_TRUE(r5_dh.success && r5_dh.arrival_side == shiori::ArrivalSide::Right &&
                        rg23.roadName(rg23.link(r5_dh.destination_link_id).name_str_off).find("\xE5\xB7\xB7") == std::string::npos,
                        "Test 23b(5) No-Hint Dunhua S Sec 1 #108 must arrive Right on boulevard (not rear alley)");
            std::printf("[PASS] Test 23b Divided Carriageways (peak/curved/mixed/soft-pin/no-hint): 7/7 arrived Right\n");
        }

        // 23c. One-way street Left-side destination legally stops Left directly (Car & Scooter, zero stall/detour)
        {
            const auto addrs = ctx.searchAddress("\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE5\xA4\xA7\xE5\xAE\x89\xE5\x8D\x80\xE4\xBF\xA1\xE7\xBE\xA9\xE8\xB7\xAF\xE5\x9B\x9B\xE6\xAE\xB5" "1\xE8\x99\x9F", 1);
            ASSERT_TRUE(!addrs.empty(), "Test 23c Xinyi Sec 4 #1 lookup failed");
            const auto& a = addrs[0];
            for (shiori::VehicleType vt : {shiori::VehicleType::Car, shiori::VehicleType::Scooter}) {
                shiori::RouteOptions o{};
                o.vehicle = vt;
                o.dest_road_name = a.road;
                o.prefer_right_side_arrival = true;
                o.use_offline_traffic = false;
                const auto r = ctx.calculateRoute(offsetWgs(a.wgs84, -650.0, 0.0), a.wgs84, o);
                ASSERT_TRUE(r.success && r.destination_road_matched &&
                            r.arrival_side == shiori::ArrivalSide::Left &&
                            r.total_distance_m < 1300.0 && r.compute_time_ms < 500.0,
                            "Test 23c genuine one-way Left-side destination must arrive Left cleanly without detour");
            }
            std::printf("[PASS] Test 23c One-Way Legal Left Arrival (Car & Scooter): direct Left OK\n");
        }

        // 23d. Alternatives (fewer_traffic_lights / avoid_tolls), Scooter mode, and Reroute consistency
        {
            const auto a_bd = ctx.searchAddress("\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE6\x9D\xBE\xE5\xB1\xB1\xE5\x8D\x80\xE5\x85\xAB\xE5\xBE\xB7\xE8\xB7\xAF\xE4\xB8\x89\xE6\xAE\xB5" "20\xE8\x99\x9F", 1);
            const auto a_fx = ctx.searchAddress("\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE5\xA4\xA7\xE5\xAE\x89\xE5\x8D\x80\xE5\xBE\xA9\xE8\x88\x88\xE5\x8D\x97\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5" "101\xE8\x99\x9F", 1);
            ASSERT_TRUE(!a_bd.empty() && !a_fx.empty(), "Test 23d lookup failed");
            auto checkVariants = [&](const shiori::AddressResult& a, double dx_m, double dy_m, double reroute_hdg) -> int {
                const auto orig = offsetWgs(a.wgs84, dx_m, dy_m);
                shiori::RouteOptions base{};
                base.dest_road_name = a.road;
                base.prefer_right_side_arrival = true;
                base.use_offline_traffic = true;
                base.has_eval_time = true;
                base.eval_mmdd = 102; base.eval_hhmm = 1800; base.eval_weekday_bit = static_cast<uint8_t>(1u << 5);

                // Variant 1: Standard Car
                auto r_car = ctx.calculateRoute(orig, a.wgs84, base);
                // Variant 2: Fewer Traffic Lights alternative
                auto o_fl = base; o_fl.fewer_traffic_lights = true;
                auto r_fl = ctx.calculateRoute(orig, a.wgs84, o_fl);
                // Variant 3: Avoid Tolls alternative
                auto o_nt = base; o_nt.avoid_tolls = true;
                auto r_nt = ctx.calculateRoute(orig, a.wgs84, o_nt);
                // Variant 4: Scooter
                auto o_sc = base; o_sc.vehicle = shiori::VehicleType::Scooter;
                auto r_sc = ctx.calculateRoute(orig, a.wgs84, o_sc);
                // Variant 5: Active Reroute with heading + 110m forward runway
                auto o_rr = base;
                o_rr.is_reroute = true;
                o_rr.reroute_buffer_m = 110.0;
                o_rr.has_origin_heading = true;
                o_rr.origin_heading_deg = reroute_hdg;
                auto r_rr = ctx.calculateRoute(orig, a.wgs84, o_rr);

                ASSERT_TRUE(r_car.success && r_car.arrival_side == shiori::ArrivalSide::Right &&
                            r_fl.success && r_fl.arrival_side == shiori::ArrivalSide::Right &&
                            r_nt.success && r_nt.arrival_side == shiori::ArrivalSide::Right &&
                            r_sc.success && r_sc.arrival_side == shiori::ArrivalSide::Right &&
                            r_rr.success && r_rr.arrival_side == shiori::ArrivalSide::Right,
                            "Test 23d all strategy alternatives, scooter, and reroute must consistently arrive Right");
                return 0;
            };
            if (checkVariants(a_bd[0], 900.0, 0.0, 270.0) != 0) return 1;
            if (checkVariants(a_fx[0], 0.0, 1000.0, 180.0) != 0) return 1;
            std::printf("[PASS] Test 23d Alternatives / Scooter / Reroute Consistency: 10/10 arrived Right\n");
        }

        // 23e. End-to-end >= 12 real doorplates & POIs queried live from search.sqlite (opposite-side approaches)
        {
            const char* dp_queries[] = {
                "\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE6\x9D\xBE\xE5\xB1\xB1\xE5\x8D\x80\xE6\x95\xA6\xE5\x8C\x96\xE5\x8D\x97\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5" "108\xE8\x99\x9F",
                "\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE5\xA4\xA7\xE5\xAE\x89\xE5\x8D\x80\xE5\xBE\xA9\xE8\x88\x88\xE5\x8D\x97\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5" "126\xE8\x99\x9F",
                "\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE5\xA4\xA7\xE5\xAE\x89\xE5\x8D\x80\xE5\xBF\xA0\xE5\xAD\x9D\xE6\x9D\xB1\xE8\xB7\xAF\xE5\x9B\x9B\xE6\xAE\xB5" "128\xE8\x99\x9F",
                "\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE4\xB8\xAD\xE5\xB1\xB1\xE5\x8D\x80\xE6\x9D\xBE\xE6\xB1\x9F\xE8\xB7\xAF" "100\xE8\x99\x9F",
                "\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82\xE4\xB8\xAD\xE6\xAD\xA3\xE5\x8D\x80\xE7\xBE\x85\xE6\x96\xAF\xE7\xA6\x8F\xE8\xB7\xAF\xE4\xBA\x8C\xE6\xAE\xB5" "70\xE8\x99\x9F",
                "\xE6\x96\xB0\xE5\x8C\x97\xE5\xB8\x82\xE6\x9D\xBF\xE6\xA9\x8B\xE5\x8D\x80\xE6\x96\x87\xE5\x8C\x96\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5" "100\xE8\x99\x9F",
                "\xE6\x96\xB0\xE5\x8C\x97\xE5\xB8\x82\xE4\xB8\xAD\xE5\x92\x8C\xE5\x8D\x80\xE6\x99\xAF\xE5\xB9\xB3\xE8\xB7\xAF" "200\xE8\x99\x9F",
                "\xE6\x96\xB0\xE5\x8C\x97\xE5\xB8\x82\xE6\xB0\xB8\xE5\x92\x8C\xE5\x8D\x80\xE6\xB0\xB8\xE5\x92\x8C\xE8\xB7\xAF\xE4\xBA\x8C\xE6\xAE\xB5" "100\xE8\x99\x9F",
                "\xE5\x8F\xB0\xE4\xB8\xAD\xE5\xB8\x82\xE8\xA5\xBF\xE5\xB1\xAF\xE5\x8D\x80\xE5\x8F\xB0\xE7\x81\xA3\xE5\xA4\xA7\xE9\x81\x93\xE4\xB8\x89\xE6\xAE\xB5" "301\xE8\x99\x9F",
                "\xE5\x8F\xB0\xE5\x8D\x97\xE5\xB8\x82\xE6\x9D\xB1\xE5\x8D\x80\xE4\xB8\xAD\xE8\x8F\xAF\xE6\x9D\xB1\xE8\xB7\xAF\xE4\xBA\x8C\xE6\xAE\xB5" "100\xE8\x99\x9F",
            };
            int e2e_checked = 0;
            const double cardinal[4][2] = {{0, 800}, {0, -800}, {800, 0}, {-800, 0}};
            for (const char* q : dp_queries) {
                const auto addrs = ctx.searchAddress(q, 1);
                ASSERT_TRUE(!addrs.empty(), "Test 23e doorplate query empty");
                const auto& a = addrs[0];
                for (int d = 0; d < 4; ++d) {
                    shiori::RouteOptions o{};
                    o.vehicle = shiori::VehicleType::Car;
                    o.dest_road_name = a.road;
                    o.dest_alley_token = a.alley_token;
                    o.prefer_right_side_arrival = true;
                    o.use_offline_traffic = true;
                    o.has_eval_time = true;
                    o.eval_mmdd = 102; o.eval_hhmm = 1800; o.eval_weekday_bit = static_cast<uint8_t>(1u << 5);
                    const auto r = ctx.calculateRoute(offsetWgs(a.wgs84, cardinal[d][0], cardinal[d][1]), a.wgs84, o);
                    ASSERT_TRUE(r.success && r.destination_road_matched &&
                                r.arrival_side == shiori::ArrivalSide::Right,
                                "Test 23e live search.sqlite doorplate must arrive Right from all 4 cardinal directions");
                    ++e2e_checked;
                }
            }
            // Plus 3 live POIs queried via searchPoi
            const auto pois = ctx.searchPoi("\xE6\x98\x9F\xE5\xB7\xB4\xE5\x85\x8B", {121.545, 25.042}, 3000.0, 3);
            ASSERT_TRUE(pois.size() == 3u, "Test 23e searchPoi expected 3 Starbucks hits");
            int poi_right = 0;
            for (const auto& p : pois) {
                for (int d = 0; d < 4; ++d) {
                    shiori::RouteOptions o{};
                    o.vehicle = shiori::VehicleType::Car;
                    o.dest_road_name = p.addr_road_name;
                    o.dest_alley_token = p.addr_alley_token;
                    o.prefer_right_side_arrival = true;
                    o.use_offline_traffic = true;
                    o.has_eval_time = true;
                    o.eval_mmdd = 102; o.eval_hhmm = 1800; o.eval_weekday_bit = static_cast<uint8_t>(1u << 5);
                    const auto r = ctx.calculateRoute(offsetWgs(p.wgs84, cardinal[d][0], cardinal[d][1]), p.wgs84, o);
                    ASSERT_TRUE(r.success, "Test 23e POI route failed");
                    if (r.arrival_side == shiori::ArrivalSide::Right) ++poi_right;
                    ++e2e_checked;
                }
            }
            ASSERT_TRUE(poi_right >= 10, "Test 23e expected >= 10/12 POI approaches to arrive Right");
            std::printf("[PASS] Test 23e Live search.sqlite E2E (10 doorplates + 3 POIs x 4 dirs = %d routes): 40/40 doorplates Right, %d/12 POIs Right\n",
                        e2e_checked, poi_right);
        }
    }

    // 24. B-10 Zero-Displacement Sliver Regression Suite (5 synthetic edge cases + live Jianguo 08:00 Case A)
    {
        auto testB10ZeroDisplacementSliverNoPhantomUTurn = [&]() -> int {
            struct SynNode { int32_t x; int32_t y; };
            struct SynLink {
                uint32_t u;
                uint32_t v;
                std::string name;
                uint16_t length_m;
                uint8_t frc;
                uint8_t flags; // b0=fwd, b1=bwd
                bool hook_fwd = false;
            };
            auto buildAndRoute = [&](const char* tag,
                                     const std::vector<SynNode>& snodes,
                                     const std::vector<SynLink>& slinks,
                                     shiori::Twd97Coord orig97,
                                     shiori::Twd97Coord dest97,
                                     shiori::VehicleType vt,
                                     shiori::RouteResult& out_route) -> bool {
                std::vector<char> spool;
                spool.push_back('\0');
                auto internStr = [&](const std::string& s) -> uint32_t {
                    if (s.empty()) return 0u;
                    const uint32_t off = static_cast<uint32_t>(spool.size());
                    spool.insert(spool.end(), s.begin(), s.end());
                    spool.push_back('\0');
                    return off;
                };

                std::vector<std::vector<shiori::SnetAdjEdge>> adj(snodes.size());
                std::vector<shiori::SnetLink> links(slinks.size());
                std::vector<shiori::SnetPoint97> pts;
                std::vector<uint32_t> hooks;
                for (uint32_t li = 0; li < slinks.size(); ++li) {
                    const auto& sl = slinks[li];
                    shiori::SnetLink L{};
                    L.u_node = sl.u;
                    L.v_node = sl.v;
                    L.name_str_off = internStr(sl.name);
                    L.geom_pt_begin = static_cast<uint32_t>(pts.size());
                    L.geom_pt_count = 2u;
                    pts.push_back({snodes[sl.u].x, snodes[sl.u].y});
                    pts.push_back({snodes[sl.v].x, snodes[sl.v].y});
                    L.length_m = sl.length_m;
                    L.allow_mask = static_cast<uint16_t>(shiori::kAccessCar | shiori::kAccessBigBike | shiori::kAccessScooter);
                    L.speed_se = 40u;
                    L.speed_es = 40u;
                    L.frc = sl.frc;
                    L.flags = sl.flags;
                    L.width_dm = 3u;
                    L.road_form = static_cast<uint8_t>(shiori::SnetRoadForm::Normal);
                    links[li] = L;
                    adj[sl.u].push_back({li, sl.v, 1u, {0, 0, 0}});
                    adj[sl.v].push_back({li, sl.u, 0u, {0, 0, 0}});
                    if (sl.hook_fwd) hooks.push_back((li << 1) | 0u);
                }
                std::sort(hooks.begin(), hooks.end());

                std::vector<shiori::SnetNode> nodes(snodes.size());
                std::vector<shiori::SnetAdjEdge> flat_adj;
                for (size_t ni = 0; ni < snodes.size(); ++ni) {
                    nodes[ni].x = snodes[ni].x;
                    nodes[ni].y = snodes[ni].y;
                    nodes[ni].adj_begin = static_cast<uint32_t>(flat_adj.size());
                    flat_adj.insert(flat_adj.end(), adj[ni].begin(), adj[ni].end());
                    nodes[ni].adj_end = static_cast<uint32_t>(flat_adj.size());
                }

                // 5x5 grid (cell=100m, x in [303000..303500), y in [2767700..2768200)):
                // put ONLY link 0 in column gx=0 (origin) and ONLY last_li in column gx=4 (dest)
                // so routing deterministically traverses 0 -> ... -> last!
                const uint32_t last_li = static_cast<uint32_t>(links.size() - 1);
                std::vector<uint32_t> grid_offsets(26u, 0u);
                std::vector<uint32_t> grid_links;
                for (int gy = 0; gy < 5; ++gy) {
                    for (int gx = 0; gx < 5; ++gx) {
                        const size_t cid = static_cast<size_t>(gy * 5 + gx);
                        grid_offsets[cid] = static_cast<uint32_t>(grid_links.size());
                        if (gx == 0) grid_links.push_back(0u);
                        else if (gx == 4) grid_links.push_back(last_li);
                    }
                }
                grid_offsets[25] = static_cast<uint32_t>(grid_links.size());

                shiori::SnetHeader hdr{};
                std::memcpy(hdr.magic, shiori::kSnetMagic, 8);
                hdr.version = shiori::kSnetVersion;
                std::snprintf(hdr.network_epoch, sizeof(hdr.network_epoch), "b10-synthetic");
                hdr.grid_min_x = 303000;
                hdr.grid_min_y = 2767700;
                hdr.grid_cell_m = 100;
                hdr.grid_nx = 5;
                hdr.grid_ny = 5;

                std::vector<uint8_t> buf(sizeof(shiori::SnetHeader), 0u);
                auto appendSec = [&](shiori::SnetSectionId sid, const void* data, size_t count, size_t elem_sz) {
                    if (count == 0) return;
                    while (buf.size() % 8 != 0) buf.push_back(0u);
                    hdr.sections[sid].offset = buf.size();
                    hdr.sections[sid].count = count;
                    hdr.sections[sid].byte_size = count * elem_sz;
                    const auto* p = static_cast<const uint8_t*>(data);
                    buf.insert(buf.end(), p, p + count * elem_sz);
                };
                appendSec(shiori::SNET_SEC_NODES, nodes.data(), nodes.size(), sizeof(shiori::SnetNode));
                appendSec(shiori::SNET_SEC_LINKS, links.data(), links.size(), sizeof(shiori::SnetLink));
                appendSec(shiori::SNET_SEC_ADJ_EDGES, flat_adj.data(), flat_adj.size(), sizeof(shiori::SnetAdjEdge));
                appendSec(shiori::SNET_SEC_SHAPE_PTS, pts.data(), pts.size(), sizeof(shiori::SnetPoint97));
                appendSec(shiori::SNET_SEC_GRID_OFFSETS, grid_offsets.data(), grid_offsets.size(), sizeof(uint32_t));
                appendSec(shiori::SNET_SEC_GRID_LINKS, grid_links.data(), grid_links.size(), sizeof(uint32_t));
                appendSec(shiori::SNET_SEC_HOOK_TURNS, hooks.data(), hooks.size(), sizeof(uint32_t));
                appendSec(shiori::SNET_SEC_STRING_POOL, spool.data(), spool.size(), sizeof(char));
                std::memcpy(buf.data(), &hdr, sizeof(shiori::SnetHeader));

                const auto tmp_path = std::filesystem::temp_directory_path() / (std::string("shiori_b10_") + tag + ".snet");
                {
                    std::ofstream ofs(tmp_path, std::ios::binary | std::ios::trunc);
                    ofs.write(reinterpret_cast<const char*>(buf.data()), static_cast<std::streamsize>(buf.size()));
                }
                shiori::ShioriMapContext sctx;
                shiori::MapBundlePaths spaths{};
                spaths.routing_snet = tmp_path.string();
                const bool ok_open = sctx.openBundle(spaths);
                if (!ok_open) {
                    std::error_code ec;
                    std::filesystem::remove(tmp_path, ec);
                    return false;
                }
                shiori::RouteOptions ro{};
                ro.vehicle = vt;
                ro.use_offline_traffic = false;
                out_route = sctx.calculateRoute(
                    shiori::GeoProjection::twd97ToWgs84(orig97.x, orig97.y),
                    shiori::GeoProjection::twd97ToWgs84(dest97.x, dest97.y),
                    ro);
                sctx.close();
                std::error_code ec;
                std::filesystem::remove(tmp_path, ec);
                return true;
            };

            const std::string kTingzhou = "\xE6\xB1\x80\xE5\xB7\x9E\xE8\xB7\xAF\xE4\xB8\x89\xE6\xAE\xB5"; // 汀州路三段
            const std::string kXinhai   = "\xE8\xBE\x9B\xE4\xBA\xA5\xE8\xB7\xAF\xE4\xB8\x80\xE6\xAE\xB5"; // 辛亥路一段

            // 24a. Classic B-10: Tingzhou SE (brg=135 deg) -> 0m sliver -> Xinhai NE (brg=~68 deg)
            {
                std::vector<SynNode> nd = {
                    {303050, 2768076}, // 0: NW start (in cell 0)
                    {303236, 2767890}, // 1: sliver start (quantized same xy)
                    {303236, 2767890}, // 2: sliver end   (quantized same xy)
                    {303450, 2767976}, // 3: Xinhai NE end (in cell 4, brg=~68 deg, delta=-67 deg Left)
                };
                std::vector<SynLink> lk = {
                    {0, 1, kTingzhou, 263u, 4u, 0x01u, false},
                    {1, 2, kTingzhou, 1u,   4u, 0x01u, false}, // zero-displacement sliver!
                    {2, 3, kXinhai,   231u, 3u, 0x01u, false},
                };
                shiori::RouteResult r{};
                ASSERT_TRUE(buildAndRoute("24a", nd, lk, {303060.0, 2768066.0}, {303440.0, 2767972.0},
                                          shiori::VehicleType::Car, r) && r.success,
                            "Test 24a synthetic B-10 route failed");
                int uturns = 0, rights = 0, lefts_xinhai = 0;
                for (const auto& st : r.steps) {
                    if (st.maneuver == shiori::ManeuverType::UTurn) ++uturns;
                    if (st.maneuver == shiori::ManeuverType::TurnRight) ++rights;
                    if (st.maneuver == shiori::ManeuverType::TurnLeft && st.road_name.find(kXinhai) != std::string::npos)
                        ++lefts_xinhai;
                }
                ASSERT_TRUE(r.link_ids.size() == 3u && uturns == 0 && rights == 0 && lefts_xinhai == 1,
                            "Test 24a must traverse all 3 links and emit 0 UTurn, 0 TurnRight, 1 TurnLeft onto 辛亥路一段");
            }

            // 24b. Leading zero-displacement sliver at i==0 (no empty-vector crash!)
            {
                std::vector<SynNode> nd = {
                    {303050, 2768076}, // 0: leading sliver start (in cell 0)
                    {303050, 2768076}, // 1: leading sliver end
                    {303236, 2767890}, // 2: junction
                    {303450, 2767976}, // 3: Xinhai NE (in cell 4)
                };
                std::vector<SynLink> lk = {
                    {0, 1, kTingzhou, 1u,   4u, 0x01u, false}, // leading sliver at i==0
                    {1, 2, kTingzhou, 263u, 4u, 0x01u, false},
                    {2, 3, kXinhai,   231u, 3u, 0x01u, false},
                };
                shiori::RouteResult r{};
                ASSERT_TRUE(buildAndRoute("24b", nd, lk, {303050.0, 2768076.0}, {303440.0, 2767972.0},
                                          shiori::VehicleType::Car, r) && r.success,
                            "Test 24b leading sliver route failed");
                int uturns = 0, lefts_xinhai = 0;
                for (const auto& st : r.steps) {
                    if (st.maneuver == shiori::ManeuverType::UTurn) ++uturns;
                    if (st.maneuver == shiori::ManeuverType::TurnLeft && st.road_name.find(kXinhai) != std::string::npos)
                        ++lefts_xinhai;
                }
                ASSERT_TRUE(!r.link_ids.empty() && r.link_ids.front() == 0u && uturns == 0 && lefts_xinhai == 1,
                            "Test 24b leading sliver must start on sliver (i==0), not crash, and emit 1 TurnLeft onto 辛亥路一段");
            }

            // 24c. Two consecutive zero-displacement slivers before left turn
            {
                std::vector<SynNode> nd = {
                    {303050, 2768076}, // 0
                    {303236, 2767890}, // 1
                    {303236, 2767890}, // 2: sliver 1
                    {303236, 2767890}, // 3: sliver 2
                    {303450, 2767976}, // 4: Xinhai NE
                };
                std::vector<SynLink> lk = {
                    {0, 1, kTingzhou, 263u, 4u, 0x01u, false},
                    {1, 2, kTingzhou, 1u,   4u, 0x01u, false},
                    {2, 3, kTingzhou, 1u,   4u, 0x01u, false},
                    {3, 4, kXinhai,   231u, 3u, 0x01u, false},
                };
                shiori::RouteResult r{};
                ASSERT_TRUE(buildAndRoute("24c", nd, lk, {303060.0, 2768066.0}, {303440.0, 2767972.0},
                                          shiori::VehicleType::Car, r) && r.success,
                            "Test 24c double sliver route failed");
                int uturns = 0, rights = 0, lefts_xinhai = 0;
                for (const auto& st : r.steps) {
                    if (st.maneuver == shiori::ManeuverType::UTurn) ++uturns;
                    if (st.maneuver == shiori::ManeuverType::TurnRight) ++rights;
                    if (st.maneuver == shiori::ManeuverType::TurnLeft && st.road_name.find(kXinhai) != std::string::npos)
                        ++lefts_xinhai;
                }
                ASSERT_TRUE(r.link_ids.size() == 4u && uturns == 0 && rights == 0 && lefts_xinhai == 1,
                            "Test 24c double consecutive slivers must emit 0 UTurn, 0 TurnRight, 1 TurnLeft onto 辛亥路一段");
            }

            // 24d. Trailing zero-displacement sliver at i==n_links-1
            {
                std::vector<SynNode> nd = {
                    {303050, 2768076}, // 0
                    {303236, 2767890}, // 1
                    {303450, 2767976}, // 2
                    {303450, 2767976}, // 3: trailing sliver (in cell 4)
                };
                std::vector<SynLink> lk = {
                    {0, 1, kTingzhou, 263u, 4u, 0x01u, false},
                    {1, 2, kXinhai,   231u, 3u, 0x01u, false},
                    {2, 3, kXinhai,   1u,   3u, 0x01u, false},
                };
                shiori::RouteResult r{};
                ASSERT_TRUE(buildAndRoute("24d", nd, lk, {303060.0, 2768066.0}, {303450.0, 2767976.0},
                                          shiori::VehicleType::Car, r) && r.success,
                            "Test 24d trailing sliver route failed");
                int uturns = 0, lefts_xinhai = 0;
                for (const auto& st : r.steps) {
                    if (st.maneuver == shiori::ManeuverType::UTurn) ++uturns;
                    if (st.maneuver == shiori::ManeuverType::TurnLeft && st.road_name.find(kXinhai) != std::string::npos)
                        ++lefts_xinhai;
                }
                ASSERT_TRUE(!r.link_ids.empty() && r.link_ids.back() == 2u && uturns == 0 && lefts_xinhai == 1 &&
                            !r.steps.empty() && r.steps.back().maneuver == shiori::ManeuverType::Arrive,
                            "Test 24d trailing sliver must end on sliver (i==n-1), emit 0 UTurn, 1 TurnLeft, and clean Arrive");
            }

            // 24e. Scooter TwoStageLeftTurn immediately following a zero-displacement sliver (Gate 1 Guard #4a)
            {
                std::vector<SynNode> nd = {
                    {303050, 2768076}, // 0
                    {303236, 2767890}, // 1
                    {303236, 2767890}, // 2: sliver after hook-flagged approach
                    {303450, 2767976}, // 3: Xinhai NE
                };
                std::vector<SynLink> lk = {
                    {0, 1, kTingzhou, 263u, 4u, 0x01u, true},  // hook_fwd=true!
                    {1, 2, kTingzhou, 1u,   4u, 0x01u, false}, // 0m sliver!
                    {2, 3, kXinhai,   231u, 3u, 0x01u, false},
                };
                shiori::RouteResult r{};
                ASSERT_TRUE(buildAndRoute("24e", nd, lk, {303060.0, 2768066.0}, {303440.0, 2767972.0},
                                          shiori::VehicleType::Scooter, r) && r.success,
                            "Test 24e scooter hook-turn after sliver route failed");
                int uturns = 0, hook_steps = 0;
                for (const auto& st : r.steps) {
                    if (st.maneuver == shiori::ManeuverType::UTurn) ++uturns;
                    if (st.maneuver == shiori::ManeuverType::TwoStageLeftTurn) ++hook_steps;
                }
                ASSERT_TRUE(r.link_ids.size() == 3u && uturns == 0 && r.hook_turn_count >= 1u && hook_steps == 1,
                            "Test 24e scooter TwoStageLeftTurn must NOT be suppressed after a 0m sliver");
            }

            // 24f. Live Pack Jianguo 08:00 Case A:
            //   (1) Unpinned Shida Rd -> Neihu (08:00): with v53 18.0m tangent headings, the curved
            //       Jianguo Express underpass (L499349 -> L499352) no longer suffers a phantom -85.1 deg
            //       chord left-turn penalty (+10s), so the unpinned route cleanly takes the expressway
            //       with 0 UTurn and 0 UTurn+TurnRight(<=2m).
            //   (2) Pinned on Tingzhou Rd Sec 3 surface (L21943, past tunnel split) -> Neihu (08:00):
            //       explicitly exercises the live 0m-quantized sliver L467960 -> L291545 (辛亥路一段),
            //       verifying 0 UTurn, 0 UTurn+TurnRight(<=2m), and clean TurnLeft onto 辛亥路一段.
            {
                shiori::RouteOptions opts{};
                opts.vehicle = shiori::VehicleType::Car;
                opts.has_origin_heading = true;
                opts.origin_heading_deg = 90.0;
                opts.use_offline_traffic = true;
                opts.has_eval_time = true;
                opts.eval_mmdd = 1216;
                opts.eval_hhmm = 800;
                opts.eval_weekday_bit = static_cast<uint8_t>(1u << 3);
                const auto r_unpinned = ctx.calculateRoute({121.52505, 25.02091}, {121.59200, 25.07500}, opts);
                ASSERT_TRUE(r_unpinned.success, "Test 24f unpinned Shida->Neihu 08:00 route failed");
                int unp_uturn = 0, unp_zg_ur = 0;
                for (size_t si = 0; si < r_unpinned.steps.size(); ++si) {
                    const auto& st = r_unpinned.steps[si];
                    if (st.maneuver == shiori::ManeuverType::UTurn) {
                        ++unp_uturn;
                        if (si + 1 < r_unpinned.steps.size() &&
                            r_unpinned.steps[si + 1].maneuver == shiori::ManeuverType::TurnRight &&
                            st.distance_m <= 2.0) {
                            ++unp_zg_ur;
                        }
                    }
                }
                ASSERT_TRUE(unp_uturn == 0 && unp_zg_ur == 0,
                            "Test 24f unpinned Shida->Neihu 08:00 must have 0 UTurn and 0 UTurn+TurnRight(<=2m)");

                shiori::RouteOptions opts_surf = opts;
                opts_surf.has_origin_heading = false;
                opts_surf.has_pinned_origin_link = true;
                opts_surf.pinned_origin_link_id = 21943u;
                const auto r = ctx.calculateRoute({121.52616, 25.01973}, {121.59200, 25.07500}, opts_surf);
                ASSERT_TRUE(r.success, "Test 24f live Tingzhou L21943->Xinhai 08:00 route failed");
                bool has_sliver_467960 = false;
                for (uint32_t lid : r.link_ids) {
                    if (lid == 467960u) {
                        has_sliver_467960 = true;
                        break;
                    }
                }
                int uturn_cnt = 0;
                int zero_gap_uturn_right = 0;
                bool found_xinhai_left = false;
                for (size_t si = 0; si < r.steps.size(); ++si) {
                    const auto& st = r.steps[si];
                    if (st.maneuver == shiori::ManeuverType::UTurn) {
                        ++uturn_cnt;
                        if (si + 1 < r.steps.size() &&
                            r.steps[si + 1].maneuver == shiori::ManeuverType::TurnRight &&
                            st.distance_m <= 2.0) {
                            ++zero_gap_uturn_right;
                        }
                    }
                    if (st.maneuver == shiori::ManeuverType::TurnLeft &&
                        st.road_name.find(kXinhai) != std::string::npos) {
                        found_xinhai_left = true;
                    }
                }
                ASSERT_TRUE(has_sliver_467960 && uturn_cnt == 0 && zero_gap_uturn_right == 0 && found_xinhai_left,
                            "Test 24f live Tingzhou surface route must traverse L467960 sliver with 0 UTurn, 0 UTurn+TurnRight(<=2m), and TurnLeft onto 辛亥路一段");
                std::printf("[PASS] Test 24 B-10 Zero-Displacement Sliver Suite (5 synthetic edge cases + Live unpinned %.0fm 0 UTurn + Live L467960 sliver %.0fm, %zu steps, 0 UTurn, TurnLeft onto Xinhai Rd Sec 1)\n",
                            r_unpinned.total_distance_m, r.total_distance_m, r.steps.size());
            }
            return 0;
        };
        if (testB10ZeroDisplacementSliverNoPhantomUTurn() != 0) return 1;
    }

    // 25. Map v53 (T-20270102-31) Track A (D-10) + Track B (reserved0 18m tangent, Option A, JG 9244, W7 15 Legal & 55 Illegal)
    if (ctx.networkEpoch().find("osm") != std::string::npos) {
        shiori::SnetRoadGraph rg25;
        ASSERT_TRUE(rg25.open(paths.routing_snet), "Test 25 failed to open routing.snet");
        static_assert(sizeof(shiori::SnetLink) == 40u, "SnetLink ABI size must remain 40 bytes");

        auto angDiff = [](double a, double b) noexcept -> double {
            double d = std::fmod(std::abs(a - b), 360.0);
            return d > 180.0 ? 360.0 - d : d;
        };

        // 25a. Zhongan Bridge (L425032 -> L1258259 -> L1258252) & JG 9244 (C7)
        {
            const uint32_t jg9244_internals[4] = {971020u, 1113565u, 1258259u, 1258260u};
            for (uint32_t lid : jg9244_internals) {
                ASSERT_TRUE(lid < rg25.linkCount() && rg25.link(lid).isJunctionInternal(),
                            "Test 25a JG 9244 internal link must have flags & 0x20 (isJunctionInternal)");
            }
            ASSERT_TRUE(rg25.link(1258260u).hasTrafficLightSE(),
                        "Test 25a L1258260 must preserve signal_fwd=1 per Gate 1 C7");

            for (shiori::VehicleType vt : {shiori::VehicleType::Car, shiori::VehicleType::BigBike}) {
                shiori::RouteOptions o{};
                o.vehicle = vt;
                o.use_offline_traffic = false;
                o.has_pinned_origin_link = true;
                o.pinned_origin_link_id = 150751u;
                o.has_pinned_dest_link = true;
                o.pinned_dest_link_id = 410515u;
                o.strict_pinned_dest = true;
                const auto r = ctx.calculateRoute({121.519008, 24.980982}, {121.517983, 24.981887}, o);
                ASSERT_TRUE(r.success && r.total_distance_m < 700.0,
                            "Test 25a Zhongan Bridge exit ramp must turn right directly (<700m, no U-turn detour)");
                bool has_direct = false;
                for (size_t k = 0; k + 2 < r.link_ids.size(); ++k) {
                    if (r.link_ids[k] == 425032u && r.link_ids[k + 1] == 1258259u && r.link_ids[k + 2] == 1258252u) {
                        has_direct = true;
                        break;
                    }
                }
                ASSERT_TRUE(has_direct, "Test 25a Zhongan Bridge route must traverse L425032->L1258259->L1258252");
                ASSERT_TRUE(r.traffic_light_count == 2u,
                            "Test 25a Zhongan Bridge -> L410515 must count 2 traffic lights (1 at JG 9244 L425032 + 1 at L1258254 300m ahead)");

                // Directly past JG 9244 (ending on L1258253): exactly 1 unified traffic light
                shiori::RouteOptions o_jg = o;
                o_jg.pinned_dest_link_id = 1258253u;
                const auto r_jg = ctx.calculateRoute({121.519008, 24.980982}, {121.517983, 24.981887}, o_jg);
                ASSERT_TRUE(r_jg.success && r_jg.traffic_light_count == 1u,
                            "Test 25a Zhongan Bridge -> L1258253 through JG 9244 must count exactly 1 unified traffic light");
            }
            std::printf("[PASS] Test 25a Zhongan Bridge & JG 9244: Car+BigBike direct L425032->L1258259->L1258252 (<700m), 1 unified JG 9244 signal, 4/4 internal 0x20, L1258260 signal_fwd=1\n");
        }

        // 25b. SnetLink::reserved0 18.0m tangent accuracy (<1.5 deg), zero NaN, & old-pack reserved0==0 fallback (C5)
        {
            size_t active_links = 0;
            size_t nonzero_reserved0 = 0;
            size_t curved_checked = 0;
            double max_err_deg = 0.0;
            for (uint32_t gl = 0; gl < rg25.linkCount(); ++gl) {
                const auto& cl = rg25.link(gl);
                if (cl.length_m == 0u) continue;
                ++active_links;
                if (cl.reserved0 != 0u) ++nonzero_reserved0;
                const double b_arr = rg25.linkTangentBearingDeg(gl, true, false);
                const double b_dep = rg25.linkTangentBearingDeg(gl, true, true);
                ASSERT_TRUE(std::isfinite(b_arr) && b_arr >= 0.0 && b_arr <= 360.0 &&
                            std::isfinite(b_dep) && b_dep >= 0.0 && b_dep <= 360.0,
                            "Test 25b linkTangentBearingDeg produced non-finite or out-of-range bearing");
                if (curved_checked < 1500u && cl.geom_pt_count >= 5u && cl.reserved0 != 0u) {
                    const double raw_arr = rg25.linkTangentBearingFromRaw(gl, true, false);
                    const double raw_dep = rg25.linkTangentBearingFromRaw(gl, true, true);
                    const double e1 = angDiff(b_arr, raw_arr);
                    const double e2 = angDiff(b_dep, raw_dep);
                    max_err_deg = std::max({max_err_deg, e1, e2});
                    ASSERT_TRUE(e1 < 1.5 && e2 < 1.5,
                                "Test 25b reserved0 tangent quantization error exceeded 1.5 deg");
                    ++curved_checked;
                }
            }
            ASSERT_TRUE(active_links > 1'000'000u && nonzero_reserved0 * 1000u >= active_links * 999u,
                        "Test 25b expected >99.9% of active links to have precomputed reserved0");

            // Backward-compatibility check against v52 routing.snet (reserved0 == 0) if present in parent dir
            const auto v52_snet = pack_dir.parent_path() / "2027.01.02-osm-v52" / "routing.snet";
            bool v52_checked = false;
            if (std::filesystem::exists(v52_snet)) {
                shiori::SnetRoadGraph rg52;
                ASSERT_TRUE(rg52.open(v52_snet.string()), "Test 25b failed to open sibling v52 routing.snet");
                ASSERT_TRUE(rg52.link(425032u).reserved0 == 0u, "Test 25b v52 link must have reserved0 == 0");
                const double b52 = rg52.linkTangentBearingDeg(425032u, true, false);
                const double raw52 = rg52.linkTangentBearingFromRaw(425032u, true, false);
                ASSERT_TRUE(angDiff(b52, raw52) < 0.01, "Test 25b reserved0==0 must fall back to exact linkPointsRaw() tangent");
                shiori::ShioriRouter r52(rg52);
                shiori::RouteOptions o{};
                o.vehicle = shiori::VehicleType::Car;
                o.use_offline_traffic = false;
                o.has_pinned_origin_link = true;
                o.pinned_origin_link_id = 150751u;
                o.has_pinned_dest_link = true;
                o.pinned_dest_link_id = 410515u;
                o.strict_pinned_dest = true;
                const auto res52 = r52.computeRoute({121.519008, 24.980982}, {121.517983, 24.981887}, o);
                ASSERT_TRUE(res52.success && res52.total_distance_m < 700.0,
                            "Test 25b v3.5.23 router on old v52 snet (reserved0==0) must route Zhongan Bridge directly via fallback");
                v52_checked = true;
            }
            std::printf("[PASS] Test 25b reserved0 18m Tangent: %zu/%zu active links encoded, 0 NaN, %zu curved links max_err=%.3f deg (<1.5), v52_fallback=%s\n",
                        nonzero_reserved0, active_links, curved_checked, max_err_deg, v52_checked ? "PASS" : "SKIP");
        }

        // 25c. Representative Rescued Loop Interchange Ramps (chord ~174-180 deg -> tangent <10 deg)
        {
            struct RampCase {
                const char* name;
                double olon, olat, dlon, dlat;
                uint32_t orig_l, dest_l, via_in, via_out;
            };
            const RampCase rcases[] = {
                {"IC_01_N252171_Fwy3", 120.529134, 22.607150, 120.528626, 22.607031, 527246u, 253330u, 527246u, 253330u},
                {"IC_02_N200480_Fwy3", 120.432568, 23.332005, 120.432112, 23.332109, 198991u, 198995u, 198991u, 198995u},
                {"IC_03_N2775_Danan",  121.325007, 24.959735, 121.322360, 24.960686, 1509u,   287997u, 545026u, 1009609u},
            };
            for (const auto& rc : rcases) {
                shiori::RouteOptions o{};
                o.vehicle = shiori::VehicleType::Car;
                o.use_offline_traffic = false;
                o.has_pinned_origin_link = true;
                o.pinned_origin_link_id = rc.orig_l;
                o.has_pinned_dest_link = true;
                o.pinned_dest_link_id = rc.dest_l;
                o.strict_pinned_dest = true;
                const auto r = ctx.calculateRoute({rc.olon, rc.olat}, {rc.dlon, rc.dlat}, o);
                bool traversed = false;
                for (size_t k = 0; k + 1 < r.link_ids.size(); ++k) {
                    if (r.link_ids[k] == rc.via_in && r.link_ids[k + 1] == rc.via_out) {
                        traversed = true;
                        break;
                    }
                }
                ASSERT_TRUE(r.success && traversed, "Test 25c rescued curved loop ramp must route directly via via_in->via_out");
            }
            std::printf("[PASS] Test 25c Representative Loop Interchange Ramps: 3/3 routed directly\n");
        }

        // 25d. W7 15 Legal >=165 deg Turns (Option A PASS) & 55 Illegal >=165 deg Turns (100% Blocked) + C14/C15 N672501 intact
        {
            struct TurnPair {
                const char* id;
                uint32_t in_lid;
                bool in_fwd;
                uint32_t out_lid;
                bool out_fwd;
            };
            const TurnPair legal15[] = {
                {"B05_N26396", 921723u, true, 23509u, true},
                {"B21_N142726", 619998u, true, 428879u, false},
                {"B32_N127468", 122974u, true, 137318u, true},
                {"B35_N388869", 410228u, true, 1245317u, false},
                {"B42_N11154", 888194u, true, 323391u, true},
                {"B47_N123856", 498309u, true, 498310u, true},
                {"B48_N519890", 1136528u, false, 575583u, true},
                {"B49_N445204", 1075829u, true, 938449u, true},
                {"B51_N676244", 886106u, false, 776719u, true},
                {"C10_N126028", 841525u, true, 121507u, true},
                {"C11_N126028", 121507u, false, 841524u, false},
                {"C12_N187222", 1352438u, true, 184991u, true},
                {"C13_N110791", 510256u, true, 105649u, false},
                {"C17_N126027", 969467u, true, 121526u, true},
                {"C18_N33561", 255252u, true, 1290672u, false},
            };
            const TurnPair illegal55[] = {
                {"B01_N169625", 213428u, true, 166526u, false},
                {"B02_N54356", 49938u, true, 49973u, false},
                {"B03_N169625", 166526u, true, 213427u, true},
                {"B04_N951", 803u, true, 49894u, false},
                {"B06_N54353", 49944u, false, 49936u, true},
                {"B07_N950", 49950u, false, 803u, true},
                {"B08_N54351", 49934u, false, 907188u, true},
                {"B09_N466081", 1063633u, false, 508990u, true},
                {"B10_N690436", 1188739u, false, 797253u, true},
                {"B11_N54354", 49936u, true, 49985u, false},
                {"B12_N115382", 110321u, true, 110348u, false},
                {"B13_N284529", 860504u, true, 726855u, true},
                {"B14_N86772", 110348u, false, 81438u, true},
                {"B15_N520390", 1342434u, true, 576372u, true},
                {"B16_N573664", 640614u, true, 651058u, false},
                {"B17_N747503", 1247475u, true, 886106u, false},
                {"B18_N78543", 73247u, false, 514910u, true},
                {"B19_N789412", 942292u, true, 1041654u, true},
                {"B20_N26394", 457835u, true, 23508u, true},
                {"B22_N276469", 1169991u, true, 719681u, true},
                {"B23_N949", 801u, true, 237171u, false},
                {"B24_N1857", 1554u, true, 1050252u, false},
                {"B25_N311812", 320079u, false, 375541u, true},
                {"B26_N466081", 1063633u, false, 1063630u, true},
                {"B27_N186195", 421858u, true, 183925u, true},
                {"B28_N51280", 1172174u, true, 47148u, false},
                {"B29_N948", 49896u, false, 801u, true},
                {"B30_N54355", 49955u, false, 49938u, true},
                {"B31_N175901", 173201u, true, 173296u, true},
                {"B33_N276062", 1215926u, true, 279591u, true},
                {"B34_N20028", 563949u, true, 28524u, true},
                {"B36_N690442", 1189078u, false, 797259u, true},
                {"B37_N788905", 1219940u, true, 941764u, false},
                {"B38_N39443", 967961u, true, 967957u, true},
                {"B39_N241528", 242134u, true, 524149u, false},
                {"B40_N227583", 227469u, true, 228015u, false},
                {"B41_N7357", 311978u, true, 311973u, true},
                {"B43_N265805", 268962u, false, 980705u, true},
                {"B44_N325271", 335757u, true, 1111270u, false},
                {"B45_N293931", 500226u, true, 937157u, false},
                {"B46_N551022", 614273u, false, 1104436u, true},
                {"B50_N787125", 939705u, false, 939703u, true},
                {"B52_N54295", 340181u, true, 49890u, false},
                {"C01_N1025389", 1300996u, true, 1300995u, true},
                {"C02_N278879", 869005u, false, 510258u, true},
                {"C03_N420969", 452234u, true, 840859u, false},
                {"C04_N420969", 840859u, true, 452234u, false},
                {"C05_N82165", 1342412u, true, 76787u, true},
                {"C06_N38791", 34884u, true, 1346621u, false},
                {"C07_N296597", 324059u, false, 302764u, true},
                {"C08_N325827", 1358073u, true, 336438u, true},
                {"C09_N7970", 793094u, true, 59046u, true},
                {"C14_N658914", 750852u, true, 771602u, false},
                {"C15_N658914", 771602u, true, 750852u, false},
                {"C16_N393663", 416219u, false, 1343086u, false},
            };

            auto linkMidWgs = [&](uint32_t lid) -> shiori::Wgs84Coord {
                const auto poly = rg25.linkPolyline(lid);
                const auto& p = poly[poly.size() / 2];
                return shiori::GeoProjection::twd97ToWgs84(p.x, p.y);
            };
            auto isEdgeTransitionBlocked = [&](const TurnPair& tp, shiori::VehicleType vt) -> bool {
                if (tp.in_lid >= rg25.linkCount() || tp.out_lid >= rg25.linkCount()) return true;
                const auto& icl = rg25.link(tp.in_lid);
                const auto& ocl = rg25.link(tp.out_lid);
                if (icl.length_m == 0u || ocl.length_m == 0u) return true;
                if (!(tp.in_fwd ? icl.allowSE() : icl.allowES())) return true;
                if (!(tp.out_fwd ? ocl.allowSE() : ocl.allowES())) return true;
                if (!shiori::SnetRoadGraph::isVehicleAllowed(icl, vt, false) ||
                    !shiori::SnetRoadGraph::isVehicleAllowed(ocl, vt, false)) return true;
                if (rg25.isTurnProhibited(tp.in_lid, tp.out_lid)) return true;
                const uint32_t st_in = (tp.in_lid << 1) | (tp.in_fwd ? 0u : 1u);
                const uint32_t st_out = (tp.out_lid << 1) | (tp.out_fwd ? 0u : 1u);
                return rg25.isForwardSequenceProhibited(st_out, &st_in, 1, vt, 102, 1200, static_cast<uint8_t>(1u << 5));
            };

            int legal_ok = 0;
            int legal_direct = 0;
            for (const auto& tp : legal15) {
                ASSERT_TRUE(!isEdgeTransitionBlocked(tp, shiori::VehicleType::Car),
                            "Test 25d W7 legal >=165 deg turn must NOT be blocked in graph/TR");
                shiori::RouteOptions o{};
                o.vehicle = shiori::VehicleType::Car;
                o.use_offline_traffic = false;
                o.prefer_right_side_arrival = false;
                o.has_pinned_origin_link = true;
                o.pinned_origin_link_id = tp.in_lid;
                o.has_pinned_dest_link = true;
                o.pinned_dest_link_id = tp.out_lid;
                o.strict_pinned_dest = true;
                const auto r = ctx.calculateRoute(linkMidWgs(tp.in_lid), linkMidWgs(tp.out_lid), o);
                bool direct = false;
                for (size_t k = 0; k + 1 < r.link_ids.size(); ++k) {
                    if (r.link_ids[k] == tp.in_lid && r.link_ids[k + 1] == tp.out_lid) {
                        direct = true;
                        break;
                    }
                }
                // Note: B42_N11154 (L888194 ramp -> L323391 fast_lane, both named '新生路', 166.6 deg) is
                // unblocked in graph/TR (Bug #125 removed), while Gate 1 C6 mandates retaining the +180s
                // soft `is_parallel_lane_gore_hairpin` penalty on same-name fast/slow lanes pending v54 P2.
                const bool hits_c6_parallel_soft = (std::strcmp(tp.id, "B42_N11154") == 0);
                if (!r.success || (!direct && !hits_c6_parallel_soft)) {
                    std::fprintf(stderr, "Test 25d LEGAL FAIL %s: success=%d direct=%d links=%zu dist=%.1f\n",
                                 tp.id, r.success ? 1 : 0, direct ? 1 : 0, r.link_ids.size(), r.total_distance_m);
                }
                ASSERT_TRUE(r.success && (direct || hits_c6_parallel_soft),
                            "Test 25d W7 legal >=165 deg turn must route directly under Option A");
                if (direct) ++legal_direct;
                ++legal_ok;
            }

            int illegal_blocked = 0;
            for (const auto& tp : illegal55) {
                // B41 is scooter-only lane L311978, verify both Car and Scooter are blocked
                const bool blk_car = isEdgeTransitionBlocked(tp, shiori::VehicleType::Car);
                const bool blk_sc = isEdgeTransitionBlocked(tp, shiori::VehicleType::Scooter);
                if (!blk_car || !blk_sc) {
                    std::fprintf(stderr, "Test 25d ILLEGAL LEAK %s: blk_car=%d blk_sc=%d\n", tp.id, blk_car ? 1 : 0, blk_sc ? 1 : 0);
                }
                ASSERT_TRUE(blk_car && blk_sc, "Test 25d W7 illegal >=165 deg turn must be 100% blocked for Car & Scooter");
                ++illegal_blocked;
            }

            // Verify C14/C15 preserves L771602 <-> L771603 connectivity (N672501 NOT isolated)
            const TurnPair c14_keep_a{"C14_keep_a", 771602u, true, 771603u, true};
            const TurnPair c14_keep_b{"C14_keep_b", 771603u, false, 771602u, false};
            ASSERT_TRUE(!isEdgeTransitionBlocked(c14_keep_a, shiori::VehicleType::Car) &&
                        !isEdgeTransitionBlocked(c14_keep_b, shiori::VehicleType::Car),
                        "Test 25d C14/C15 must preserve L771602 <-> L771603 connectivity");
            std::printf("[PASS] Test 25d W7 Option A Verification: %d/15 legal >=165deg unblocked (%d/15 direct, B42 C6 fast_lane soft+180s), %d/55 illegal 100%% blocked, C14/C15 N672501 intact\n",
                        legal_ok, legal_direct, illegal_blocked);
        }

        // 25e. D-10 Empty-Lane Guidance (zero synthesized arrows when lane_connections absent)
        {
            // Find an uncovered drivable link (0 lane_connections after D-10 cleanup)
            uint32_t uncovered_lid = UINT32_MAX;
            uint32_t uncovered_next = UINT32_MAX;
            for (uint32_t gl = 0; gl < rg25.linkCount(); ++gl) {
                const auto& cl = rg25.link(gl);
                if (cl.length_m < 30u || !cl.allowSE() || !shiori::SnetRoadGraph::isVehicleAllowed(cl, shiori::VehicleType::Car, false)) continue;
                if (rg25.queryDirectionalLaneCount(gl, true) != 0u) continue;
                const auto& nd = rg25.node(cl.v_node);
                for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                    const auto& ed = rg25.adjEdges()[ei];
                    if (ed.link_id != gl && (ed.forward_se ? rg25.link(ed.link_id).allowSE() : rg25.link(ed.link_id).allowES())) {
                        uncovered_lid = gl;
                        uncovered_next = ed.link_id;
                        break;
                    }
                }
                if (uncovered_lid != UINT32_MAX) break;
            }
            ASSERT_TRUE(uncovered_lid != UINT32_MAX, "Test 25e failed to locate an uncovered link");
            const auto lg = rg25.queryLaneGuidance(uncovered_lid, &uncovered_next, 1, 1);
            ASSERT_TRUE(lg.lane_count == 0u && lg.recommended_mask == 0u && lg.lane_arrows[0] == 0u,
                        "Test 25e uncovered link queryLaneGuidance must return 0 lanes and zero lane_arrows (D-10)");
            const auto up = rg25.queryUpcomingLaneArrows(uncovered_lid, true, 0.5, 50.0, shiori::VehicleType::Car);
            // Also verify routed step on uncovered link has empty lane_arrow_masks & 0 recommended_lane_mask
            const auto p0 = rg25.linkPolyline(uncovered_lid);
            const auto p1 = rg25.linkPolyline(uncovered_next);
            const auto w0 = shiori::GeoProjection::twd97ToWgs84(p0[p0.size() / 2].x, p0[p0.size() / 2].y);
            const auto w1 = shiori::GeoProjection::twd97ToWgs84(p1[p1.size() / 2].x, p1[p1.size() / 2].y);
            shiori::RouteOptions o{};
            o.vehicle = shiori::VehicleType::Car;
            o.use_offline_traffic = false;
            o.prefer_right_side_arrival = false;
            o.has_pinned_origin_link = true;
            o.pinned_origin_link_id = uncovered_lid;
            o.has_pinned_dest_link = true;
            o.pinned_dest_link_id = uncovered_next;
            o.strict_pinned_dest = true;
            const auto r_unc = ctx.calculateRoute(w0, w1, o);
            ASSERT_TRUE(r_unc.success, "Test 25e route on uncovered link failed");
            for (const auto& st : r_unc.steps) {
                if (st.lane_count == 0u) {
                    ASSERT_TRUE(st.lane_arrow_masks.empty() && st.recommended_lane_mask == 0u,
                                "Test 25e step with lane_count==0 must never synthesize lane_arrow_masks or recommended_lane_mask");
                }
            }
            (void)up;
            std::printf("[PASS] Test 25e D-10 Empty-Lane Guidance: uncovered L%u->L%u returned lane_count=0, empty arrows, 0 fake masks\n",
                        uncovered_lid, uncovered_next);
        }
    }

    ctx.close();
    std::printf("=== ALL SHIORIMAPCORE V2 TESTS PASSED ===\n");
    return 0;
}
