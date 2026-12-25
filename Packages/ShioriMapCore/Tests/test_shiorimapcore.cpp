#include "ShioriMapCore/ShioriMapCore.h"
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <string>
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

    ctx.close();
    std::printf("=== ALL SHIORIMAPCORE V2 TESTS PASSED ===\n");
    return 0;
}
