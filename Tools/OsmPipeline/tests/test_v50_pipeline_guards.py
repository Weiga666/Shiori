#!/usr/bin/env python3
"""Unit tests for v50 pipeline guardrails (B-03 #1/#2/#3, build_osm_master, and v50_persistent_backfill)."""
import os
import sqlite3
import sys
import tempfile
import unittest

PIPE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if PIPE_DIR not in sys.path:
    sys.path.insert(0, PIPE_DIR)

import build_osm_master as bom
import upgrade_lane_connections_v44 as ulc
import v50_persistent_backfill as v50bf


class TestV50PipelineGuardrails(unittest.TestCase):
    def test_b03_1_ups2_4link_tr_vehicle_and_2link_filter(self):
        # Link tuple layout: (u, v, rc, rf, ow, lm, ac, as_, el, tun, ramp, wl, dep_u, arr_v, u_pt, v_pt, name)
        def mk_lk(u, v, ac=1, as_=1):
            return (u, v, "arterial", "normal", "forward", 50, ac, as_, 0, 0, 0, 3, 0.0, 0.0, (0, 0), (0, 1), "R")

        links = {
            10: mk_lk(1, 2, ac=1, as_=1),  # legal upstream u2 (car)
            11: mk_lk(1, 2, ac=1, as_=1),  # blocked by 2-link TR (+11,+20)
            12: mk_lk(1, 2, ac=0, as_=1),  # scooter-only u2 -> car ulid (vehicle incompatible)
            20: mk_lk(2, 3, ac=1, as_=0),  # ulid (car-only, scooter=0)
        }
        in_adj = {
            2: [(10, True, 1, 0.0), (11, True, 1, 0.0), (12, True, 1, 0.0)],
        }
        tr_car_2 = {(11, 20)}
        tr_sc_2 = set()
        got = ulc.filter_valid_ups2(20, True, 20, links, in_adj, tr_car_2, tr_sc_2)
        self.assertEqual(got, [10])

    def test_b03_2_oneway_both_anti_double_expansion(self):
        # Undivided two-way road with total lanes=4 and no directional tag must resolve to 2 lanes/dir (never 4!)
        self.assertEqual(ulc.resolve_directional_osm_lanes("both", 4, None), 2)
        self.assertEqual(ulc.resolve_directional_osm_lanes("both", 2, None), 1)
        # Explicit directional tag overrides halving
        self.assertEqual(ulc.resolve_directional_osm_lanes("both", 5, 3), 3)
        # Divided oneway keeps full lane count
        self.assertEqual(ulc.resolve_directional_osm_lanes("forward", 4, None), 4)
        # guard_lane_expansion blocks L431061-style 2L->4L double expansion on oneway=='both'
        self.assertFalse(ulc.guard_lane_expansion("normal", 120, "both", 4, old_max_lane=2, total_osm_lanes=4))
        self.assertTrue(ulc.guard_lane_expansion("normal", 120, "both", 2, old_max_lane=2, total_osm_lanes=4))

    def test_b03_2_build_osm_master_parse_way_and_width_guard(self):
        # Undivided two-way collector with total lanes=2 -> 1 lane/dir, yet FRC<=6 width_level guard floors at 2
        m = bom.classify_osm_way({"highway": "tertiary", "lanes": "2", "name": "測試路"})
        self.assertEqual(m["oneway"], "both")
        self.assertGreaterEqual(m["width_level"], 2)
        # Undivided two-way arterial with total lanes=4 -> 2 lanes/dir -> width_level=3 (not 4!)
        m4 = bom.classify_osm_way({"highway": "primary", "lanes": "4", "name": "測試幹道"})
        self.assertEqual(m4["oneway"], "both")
        self.assertEqual(m4["width_level"], 3)
        # Divided oneway arterial with lanes=4 -> width_level=4
        m4ow = bom.classify_osm_way({"highway": "primary", "oneway": "yes", "lanes": "4", "name": "測試單行"})
        self.assertEqual(m4ow["oneway"], "forward")
        self.assertEqual(m4ow["width_level"], 4)

    def test_b03_3_short_ramp_and_median_cutout_anti_plus2l(self):
        # L23981-style 18m median cutout / interchange_ramp with old_max_lane=1 must block >=2L
        self.assertTrue(ulc.is_short_ramp_or_median_cutout("interchange_ramp", 18, old_max_lane=1))
        self.assertTrue(ulc.is_short_ramp_or_median_cutout("junction_connector", 45, old_max_lane=1))
        self.assertFalse(ulc.guard_lane_expansion("interchange_ramp", 18, "forward", 3, old_max_lane=1))
        self.assertTrue(ulc.guard_lane_expansion("interchange_ramp", 18, "forward", 1, old_max_lane=1))
        # Longer ramp (>45m) or already multi-lane (>=2) is allowed
        self.assertFalse(ulc.is_short_ramp_or_median_cutout("interchange_ramp", 80, old_max_lane=1))
        self.assertFalse(ulc.is_short_ramp_or_median_cutout("interchange_ramp", 30, old_max_lane=2))
        # Under-construction link always blocks >=2L expansion
        self.assertFalse(ulc.guard_lane_expansion("normal", 100, "forward", 2, is_under_construction=True))

    def test_v50_width_level_meter_bucketing_frc_le6_guardrail_and_tto_dedup(self):
        # Raw integer meter bucketing (<=4->1, <=8->2, <=14->3, <=22->4, >22->5)
        self.assertEqual(v50bf.map_wl_1_5(3), 1)
        self.assertEqual(v50bf.map_wl_1_5(4), 1)
        self.assertEqual(v50bf.map_wl_1_5(6), 2)
        self.assertEqual(v50bf.map_wl_1_5(8), 2)
        self.assertEqual(v50bf.map_wl_1_5(12), 3)
        self.assertEqual(v50bf.map_wl_1_5(14), 3)
        self.assertEqual(v50bf.map_wl_1_5(20), 4)
        self.assertEqual(v50bf.map_wl_1_5(22), 4)
        self.assertEqual(v50bf.map_wl_1_5(30), 5)
        self.assertEqual(v50bf.map_wl_1_5(55), 5)

        # W5 Gate 1 guardrail: FRC <= 6 floors 3m/4m narrow legacy widths at width_level=2
        for rc in ("freeway", "expressway", "highway", "arterial", "major_road", "minor_road", "collector"):
            self.assertEqual(v50bf.map_width_level_v50(rc, 3), 2)
            self.assertEqual(v50bf.map_width_level_v50(rc, 4), 2)
            self.assertEqual(v50bf.map_width_level_v50(rc, 6), 2)
            self.assertEqual(v50bf.map_width_level_v50(rc, 12), 3)
            self.assertEqual(v50bf.map_width_level_v50(rc, 20), 4)
            self.assertEqual(v50bf.map_width_level_v50(rc, 30), 5)

        # Local/alley roads keep level 1 for 3m/4m alleys and scale properly for wider meters
        self.assertEqual(v50bf.map_width_level_v50("local", 3), 1)
        self.assertEqual(v50bf.map_width_level_v50("local", 4), 1)
        self.assertEqual(v50bf.map_width_level_v50("alley", 3), 1)
        self.assertEqual(v50bf.map_width_level_v50("local", 6), 2)
        self.assertEqual(v50bf.map_width_level_v50("local", 12), 3)

        # In-memory TTO dedup idempotency test
        con = sqlite3.connect(":memory:")
        con.execute(
            "CREATE TABLE traffic_time_overrides (id INTEGER PRIMARY KEY, link_id INT, direction TEXT, "
            "speed_kmh INT, date_from TEXT, date_to TEXT, time_from TEXT, time_to TEXT, days TEXT, extra_day_flags INT)"
        )
        con.execute("INSERT INTO traffic_time_overrides VALUES (1, 100, 'fwd', 50, '01-01', '12-31', '07:00', '09:00', 'all', 0)")
        con.execute("INSERT INTO traffic_time_overrides VALUES (4, 100, 'fwd', 50, '01-01', '12-31', '07:00', '09:00', 'all', 0)")
        con.execute("INSERT INTO traffic_time_overrides VALUES (5, 200, 'fwd', 60, '01-01', '12-31', '07:00', '09:00', 'all', 0)")
        dups1 = v50bf.deduplicate_traffic_time_overrides(con, apply=True)
        self.assertEqual(dups1, [4])
        dups2 = v50bf.deduplicate_traffic_time_overrides(con, apply=True)
        self.assertEqual(dups2, [])
        self.assertEqual(con.execute("SELECT COUNT(*) FROM traffic_time_overrides").fetchone()[0], 2)
        con.close()

    def test_v50_legacy_bulk_backfill_oneway_profile_slot_and_idempotency(self):
        schema_nodes = "CREATE TABLE road_nodes (node_id INTEGER PRIMARY KEY, x_twd97 INTEGER, y_twd97 INTEGER)"
        schema_links = (
            "CREATE TABLE road_links (link_id INTEGER PRIMARY KEY, from_node INT, to_node INT, name TEXT, "
            "road_class TEXT, oneway TEXT, is_elevated INT, is_tunnel INT, width_level INT, weight_limit_t REAL, "
            "traffic_tracked_fwd INT, traffic_tracked_bwd INT, traffic_region_tier INT, traffic_profile_slot INT)"
        )
        with tempfile.TemporaryDirectory() as tmp:
            leg_path = os.path.join(tmp, "legacy.gpkg")
            osm_path = os.path.join(tmp, "osm.gpkg")

            lcon = sqlite3.connect(leg_path)
            lcon.execute(schema_nodes)
            lcon.execute(schema_links)
            # 4 spatially separated legacy links (TWD97 meters)
            lcon.executemany(
                "INSERT INTO road_nodes VALUES (?,?,?)",
                [
                    (1, 300000, 2770000), (2, 300000, 2770100),  # Link 1: N-bound
                    (3, 301000, 2770000), (4, 301000, 2770100),  # Link 2: N-bound
                    (5, 302000, 2770000), (6, 302000, 2770100),  # Link 3: N-bound
                    (7, 303000, 2770000), (8, 303000, 2770100),  # Link 4: N-bound
                ],
            )
            lcon.executemany(
                "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                [
                    # 1: oneway='forward' target test -> legacy has BOTH fwd=1,bwd=1, tier=2, slot=9, wl=20m, wt=15.0t
                    (101, 1, 2, "忠孝東路", "arterial", "both", 0, 0, 20, 15.0, 1, 1, 2, 9),
                    # 2: reversed geometry + oneway='backward' target test -> legacy fwd=1,bwd=0, tier=3, slot=11, wl=4m
                    (102, 3, 4, "仁愛路", "arterial", "forward", 0, 0, 4, 0.0, 1, 0, 3, 11),
                    # 3: already-tracked target preserves existing tier/slot when adding opposite dir; wl=30m
                    (103, 5, 6, "信義路", "expressway", "both", 0, 0, 30, 0.0, 1, 1, 3, 12),
                    # 4: local 3m alley -> wl=1 (not clamped), closed link must be ignored
                    (104, 7, 8, "和平西路一段3巷", "local", "both", 0, 0, 3, 0.0, 1, 1, 1, 4),
                ],
            )
            lcon.commit()
            lcon.close()

            ocon = sqlite3.connect(osm_path)
            ocon.execute(schema_nodes)
            ocon.execute(schema_links)
            ocon.executemany(
                "INSERT INTO road_nodes VALUES (?,?,?)",
                [
                    (1, 300003, 2770000), (2, 300003, 2770100),  # same dir (+3m offset)
                    (3, 301002, 2770100), (4, 301002, 2770000),  # reversed dir (S-bound)
                    (5, 302001, 2770000), (6, 302001, 2770100),  # same dir
                    (7, 303001, 2770000), (8, 303001, 2770100),  # same dir
                    (9, 303002, 2770000), (10, 303002, 2770100), # closed link at same spot
                ],
            )
            ocon.executemany(
                "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                [
                    (1, 1, 2, "忠孝東路", "arterial", "forward", 0, 0, 2, 0.0, 0, 0, 0, 0),
                    (2, 3, 4, "仁愛路", "arterial", "backward", 0, 0, 3, 0.0, 0, 0, 0, 0),
                    (3, 5, 6, "信義路", "expressway", "both", 0, 0, 3, 0.0, 1, 0, 1, 5),
                    (4, 7, 8, "和平西路一段3巷", "local", "both", 0, 0, 2, 0.0, 0, 0, 0, 0),
                    (5, 9, 10, "和平西路一段3巷", "local", "closed", 0, 0, 2, 0.0, 0, 0, 0, 0),
                ],
            )
            ocon.commit()

            st1 = v50bf.apply_legacy_bulk_attributes_v50(ocon, leg_path, apply=True)
            ocon.commit()
            self.assertFalse(st1["skipped"])
            self.assertEqual(st1["rows_updated"], 4)
            self.assertEqual(st1["traffic_tracked_fwd_added"], 2)  # link 1 + link 4
            self.assertEqual(st1["traffic_tracked_bwd_added"], 3)  # link 2 (rev) + link 3 + link 4
            self.assertEqual(st1["traffic_profile_slot_updated"], 3)  # links 1, 2, 4 (link 3 kept slot=5)
            self.assertEqual(st1["weight_limit_t_filled"], 1)
            self.assertEqual(st1["width_level_updated"], 4)
            self.assertEqual(st1["width_level_frc_le6_clamped"], 1)  # link 2 (arterial 4m -> 2)

            rows = {
                r[0]: r[1:]
                for r in ocon.execute(
                    "SELECT link_id, width_level, weight_limit_t, traffic_tracked_fwd, traffic_tracked_bwd, "
                    "traffic_region_tier, traffic_profile_slot FROM road_links"
                )
            }
            # Link 1: oneway='forward' -> fwd=1, bwd MUST stay 0; tier=2, slot=9; wl=20m->4; wt=15.0
            self.assertEqual(rows[1], (4, 15.0, 1, 0, 2, 9))
            # Link 2: reversed + oneway='backward' -> fwd=0, bwd=1; tier=3, slot=11; arterial 4m -> clamped 2
            self.assertEqual(rows[2], (2, 0.0, 0, 1, 3, 11))
            # Link 3: already had fwd=1, tier=1, slot=5 -> adds bwd=1 while preserving tier=1, slot=5; 30m->5
            self.assertEqual(rows[3], (5, 0.0, 1, 1, 1, 5))
            # Link 4: local 3m -> wl=1; both tracked, tier=1, slot=4
            self.assertEqual(rows[4], (1, 0.0, 1, 1, 1, 4))
            # Link 5: closed link untouched
            self.assertEqual(rows[5], (2, 0.0, 0, 0, 0, 0))

            # Second run MUST be 100% idempotent (0 writes)
            st2 = v50bf.apply_legacy_bulk_attributes_v50(ocon, leg_path, apply=True)
            self.assertEqual(st2["rows_updated"], 0)
            self.assertEqual(st2["traffic_tracked_fwd_added"], 0)
            self.assertEqual(st2["traffic_tracked_bwd_added"], 0)
            self.assertEqual(st2["traffic_profile_slot_updated"], 0)
            self.assertEqual(st2["weight_limit_t_filled"], 0)
            self.assertEqual(st2["width_level_updated"], 0)
            ocon.close()

    def test_v52_two_stage_left_turns_link_id_hint_and_require_road_form(self):
        import json as _json

        # Parallel fast_lane (idx=0) vs slow_lane (idx=1) separated by ~6m heading North in Taipei
        lon_f, lat_f0, lat_f1 = 121.540000, 25.041000, 25.041540
        lon_s, lat_s0, lat_s1 = 121.540060, 25.041000, 25.041540
        pf0, pf1 = bom.wgs84_to_twd97(lon_f, lat_f0), bom.wgs84_to_twd97(lon_f, lat_f1)
        ps0, ps1 = bom.wgs84_to_twd97(lon_s, lat_s0), bom.wgs84_to_twd97(lon_s, lat_s1)
        links = [
            {
                "link_id": 0, "from_node": 0, "to_node": 1, "name": "忠孝東路", "name_norm": "忠孝東路",
                "road_class": "arterial", "road_form": "fast_lane", "oneway": "forward", "length_m": 60,
                "allow_car": 1, "allow_bigbike": 1, "allow_scooter": 0, "is_elevated": 0, "is_tunnel": 0, "is_ramp": 0,
                "coords": [(lon_f, lat_f0), (lon_f, lat_f1)],
                "pts97": [pf0, pf1],
            },
            {
                "link_id": 1, "from_node": 2, "to_node": 3, "name": "忠孝東路", "name_norm": "忠孝東路",
                "road_class": "arterial", "road_form": "slow_lane", "oneway": "forward", "length_m": 60,
                "allow_car": 1, "allow_bigbike": 1, "allow_scooter": 1, "is_elevated": 0, "is_tunnel": 0, "is_ramp": 0,
                "coords": [(lon_s, lat_s0), (lon_s, lat_s1)],
                "pts97": [ps0, ps1],
            },
        ]
        sidx = bom.OsmSpatialIndex(links)
        # Query point closer to fast_lane (~2m east of fast_lane, ~4m west of slow_lane) MUST match slow_lane when require_road_form="slow_lane"
        q_lon, q_lat = 121.540020, 25.041520

        with tempfile.TemporaryDirectory() as tmp:
            # 1) Hinted match
            ov1 = os.path.join(tmp, "ov_hinted.json")
            with open(ov1, "w", encoding="utf-8") as f:
                _json.dump({
                    "two_stage_left_turns": [{
                        "id": "t_hinted", "enabled": True, "action": "add",
                        "lat": q_lat, "lon": q_lon, "heading_deg": 0.0,
                        "radius_m": 12.0, "require_road_form": "slow_lane", "link_id_hint": 1,
                    }]
                }, f)
            hooks1, _, app1 = bom.apply_custom_overrides(ov1, links, sidx, [], [])
            self.assertEqual(app1, 1)
            self.assertEqual(hooks1, [(1, "forward", "custom_override")])

            # 2) Hintless pure-coordinate match with require_road_form prevents snapping onto closer fast_lane
            ov2 = os.path.join(tmp, "ov_hintless.json")
            with open(ov2, "w", encoding="utf-8") as f:
                _json.dump({
                    "two_stage_left_turns": [{
                        "id": "t_hintless", "enabled": True, "action": "add",
                        "lat": q_lat, "lon": q_lon, "heading_deg": 0.0,
                        "radius_m": 12.0, "require_road_form": "slow_lane",
                    }]
                }, f)
            hooks2, _, app2 = bom.apply_custom_overrides(ov2, links, sidx, [], [])
            self.assertEqual(app2, 1)
            self.assertEqual(hooks2, [(1, "forward", "custom_override")])

            # 3) Wrong link_id_hint (fast_lane) rejected by require_road_form and safely falls back to slow_lane
            ov3 = os.path.join(tmp, "ov_wrong_hint.json")
            with open(ov3, "w", encoding="utf-8") as f:
                _json.dump({
                    "two_stage_left_turns": [{
                        "id": "t_wrong_hint", "enabled": True, "action": "add",
                        "lat": q_lat, "lon": q_lon, "heading_deg": 0.0,
                        "radius_m": 12.0, "require_road_form": "slow_lane", "link_id_hint": 0,
                    }]
                }, f)
            hooks3, _, app3 = bom.apply_custom_overrides(ov3, links, sidx, [], [])
            self.assertEqual(app3, 1)
            self.assertEqual(hooks3, [(1, "forward", "custom_override")])

    def test_v53_c2_osm_turn_lanes_backward_no_reverse_and_b03_guard(self):
        # Two-way N-S link 0: from_node=10 (south, y=0) -> to_node=20 (north, y=100).
        # Backward driver travels north->south (20 -> 10, in_brg=180 deg).
        # From backward driver's perspective facing south:
        #   - left turn goes EAST (bearing 90 deg) -> link 1 (10 -> 11)
        #   - straight goes SOUTH (bearing 180 deg) -> link 2 (10 -> 12)
        #   - right turn goes WEST (bearing 270 deg) -> link 3 (10 -> 13)
        # Per OSM Wiki, turn:lanes:backward="left|through|right" is ALREADY left-to-right from backward driver's
        # perspective (lane 1=L -> link 1, lane 2=S -> link 2, lane 3=R -> link 3). MUST NOT reverse!
        links = [
            {
                "link_id": 0, "from_node": 10, "to_node": 20, "oneway": "both",
                "pts97": [(0.0, 0.0), (0.0, 100.0)],
                "turn_lanes": "left|through|right",  # undirected on both -> MUST be ignored (B-03 #2)
                "turn_lanes_fwd": "",
                "turn_lanes_bwd": "left|through|right",
                "dest": "", "is_ramp": 0, "road_class": "arterial", "junction_ref": "",
            },
            {
                "link_id": 1, "from_node": 10, "to_node": 11, "oneway": "both",
                "pts97": [(0.0, 0.0), (100.0, 0.0)],  # East = Left for SB driver
                "turn_lanes": "", "turn_lanes_fwd": "", "turn_lanes_bwd": "",
                "dest": "", "is_ramp": 0, "road_class": "arterial", "junction_ref": "",
            },
            {
                "link_id": 2, "from_node": 10, "to_node": 12, "oneway": "both",
                "pts97": [(0.0, 0.0), (0.0, -100.0)],  # South = Straight for SB driver
                "turn_lanes": "", "turn_lanes_fwd": "", "turn_lanes_bwd": "",
                "dest": "", "is_ramp": 0, "road_class": "arterial", "junction_ref": "",
            },
            {
                "link_id": 3, "from_node": 10, "to_node": 13, "oneway": "both",
                "pts97": [(0.0, 0.0), (-100.0, 0.0)],  # West = Right for SB driver
                "turn_lanes": "", "turn_lanes_fwd": "", "turn_lanes_bwd": "",
                "dest": "", "is_ramp": 0, "road_class": "arterial", "junction_ref": "",
            },
            {
                "link_id": 4, "from_node": 20, "to_node": 21, "oneway": "both",
                "pts97": [(0.0, 100.0), (0.0, 200.0)],  # North exit at node 20 (should receive ZERO rows from undirected turn:lanes!)
                "turn_lanes": "", "turn_lanes_fwd": "", "turn_lanes_bwd": "",
                "dest": "", "is_ramp": 0, "road_class": "arterial", "junction_ref": "",
            },
        ]
        adj = {
            10: [(1, True, 11, 90.0), (2, True, 12, 180.0), (3, True, 13, 270.0), (0, True, 20, 0.0)],
            20: [(4, True, 21, 0.0), (0, False, 10, 180.0)],
        }
        lane_rows, _ = bom.build_osm_lanes_and_signposts(links, adj)
        # Expect ONLY backward rows at node 10: lane 1 L -> link 1, lane 2 S -> link 2, lane 3 R -> link 3
        expected = [
            (0, 1, 1, "L", "1", "osm"),
            (0, 2, 1, "S", "2", "osm"),
            (0, 3, 1, "R", "3", "osm"),
        ]
        self.assertEqual(lane_rows, expected)

        # Shallow freeway gore Y-fork (+12 deg off-ramp) with real OSM `through|through|slight_right`:
        # MUST assign lanes 1-2 S|S to mainline and lane 3 R to the +12 deg off-ramp (no truncation to 2 lanes!)
        fwy_links = [
            {
                "link_id": 0, "from_node": 1, "to_node": 2, "oneway": "forward",
                "pts97": [(0.0, 0.0), (0.0, 100.0)],
                "turn_lanes": "through|through|slight_right", "turn_lanes_fwd": "", "turn_lanes_bwd": "",
                "dest": "", "is_ramp": 0, "road_class": "freeway", "junction_ref": "",
            },
        ]
        fwy_adj = {2: [(10, True, 3, 0.0), (11, True, 4, 12.0)]}
        fwy_rows, _ = bom.build_osm_lanes_and_signposts(fwy_links, fwy_adj)
        self.assertEqual(fwy_rows, [
            (0, 1, 2, "S|S", "10", "osm"),
            (0, 3, 1, "R", "11", "osm"),
        ])


if __name__ == "__main__":
    unittest.main(verbosity=2)
