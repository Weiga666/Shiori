#!/usr/bin/env python3
"""
Automated QA Regression Suite for Shiori OSM Restriction, Barrier & Campus Tagging
(Gate 1 Conditions #1, #5, #6 — Zero-Leak Conditional & Vehicle-Scoped Parser).

Run with:
    python -m unittest discover -s Tools/OsmPipeline/tests -p "test_*.py" -v
"""
from __future__ import annotations

import os
import sys
import unittest

_PIPELINE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)

import build_osm_master as bom  # noqa: E402


class TestOsmRestrictionParserGate1(unittest.TestCase):
    """Gate 1 Condition #1: 7 mandatory golden vectors + all 18 Taiwan real-world leak cases."""

    # --- 7 Mandatory Golden Vectors from Gate 1 ---

    def test_v1_ntust_keelung_motor_vehicle_conditional(self):
        """rel/20080499 (Keelung Rd Sec 4 -> Shuiyuan Exp ramp): MUST be timed Mo-Fr 17:20-19:30, NEVER 24/7!"""
        tags = {
            "type": "restriction",
            "restriction": "no_left_turn",
            "motor_vehicle:conditional": "no @ Mo-Fr 17:20-19:30",
            "except": "bus",
        }
        r = bom.extract_restriction_from_relation(tags)
        self.assertEqual(r["status"], "ok")
        self.assertEqual(r["restriction"], "no_left_turn")
        self.assertTrue(r["is_conditional"])
        self.assertEqual(r["days"], "mon,tue,wed,thu,fri")
        self.assertEqual(r["intervals"], [("17:20", "19:30")])
        self.assertEqual((r["applies_car"], r["applies_bigbike"], r["applies_scooter"]), (1, 1, 1))

    def test_v2_restriction_conditional_two_peak_windows(self):
        """restriction=no_left_turn + restriction:conditional with semicolon-separated peak windows."""
        tags = {
            "type": "restriction",
            "restriction": "no_left_turn",
            "restriction:conditional": "no_left_turn @ (07:00-09:00; 17:00-19:00)",
        }
        r = bom.extract_restriction_from_relation(tags)
        self.assertEqual(r["status"], "ok")
        self.assertEqual(r["restriction"], "no_left_turn")
        self.assertTrue(r["is_conditional"])
        self.assertEqual(r["days"], "all")
        self.assertEqual(r["intervals"], [("07:00", "09:00"), ("17:00", "19:00")])

    def test_v3_weight_conditional_with_plain_restriction_must_not_ban_cars(self):
        """restriction=no_left_turn + restriction:conditional=@ (weight>6.5) -> NEVER ban car/bigbike/scooter!"""
        tags = {
            "type": "restriction",
            "restriction": "no_left_turn",
            "restriction:conditional": "no_left_turn @ (weight>6.5)",
        }
        r = bom.extract_restriction_from_relation(tags)
        self.assertEqual(r["status"], "skip_non_target_vehicle")

    def test_v4_hgv_and_bus_only_restrictions_must_not_ban_cars_or_scooters(self):
        """restriction:hgv / restriction:bus -> NEVER ban car/bigbike/scooter."""
        for tags in (
            {"type": "restriction", "restriction:hgv": "no_left_turn"},
            {"type": "restriction", "restriction:bus": "only_straight_on"},
            {"type": "restriction", "restriction:caravan": "no_entry", "restriction:hgv": "no_entry"},
        ):
            r = bom.extract_restriction_from_relation(tags)
            self.assertEqual(r["status"], "skip_non_target_vehicle", f"Failed for {tags}")

    def test_v5_motorcycle_only_restriction_exempts_bigbike_and_car(self):
        """Gate 1 Bug B Fix: restriction:motorcycle=no_left_turn -> car=0, bigbike=0, scooter=1 (Taiwan law!)."""
        tags = {"type": "restriction", "restriction:motorcycle": "no_left_turn"}
        r = bom.extract_restriction_from_relation(tags)
        self.assertEqual(r["status"], "ok")
        self.assertEqual(r["applies_car"], 0)
        self.assertEqual(r["applies_bigbike"], 0)
        self.assertEqual(r["applies_scooter"], 1)

    def test_v6_except_motor_vehicle_and_multi_tokens(self):
        """Gate 1 Bug A Fix: except=motor_vehicle / except=motorcar;motorcycle token parsing."""
        r1 = bom.extract_restriction_from_relation(
            {"type": "restriction", "restriction": "no_left_turn", "except": "motor_vehicle"}
        )
        self.assertEqual(r1["status"], "skip_non_target_vehicle")

        r2 = bom.extract_restriction_from_relation(
            {"type": "restriction", "restriction": "no_left_turn", "except": "motorcar;motorcycle"}
        )
        self.assertEqual(r2["status"], "skip_non_target_vehicle")

        r3 = bom.extract_restriction_from_relation(
            {"type": "restriction", "restriction": "no_left_turn", "except": "bus;moped"}
        )
        self.assertEqual(r3["status"], "ok")
        self.assertEqual((r3["applies_car"], r3["applies_bigbike"], r3["applies_scooter"]), (1, 1, 0))

    def test_v7_malformed_conditional_triggers_qa_block_never_24x7(self):
        """Fail-Safe: motor_vehicle:conditional=no @ INVALID_SYNTAX MUST trigger qa_unparsed_conditional!"""
        tags = {
            "type": "restriction",
            "restriction": "no_left_turn",
            "motor_vehicle:conditional": "no @ INVALID_SYNTAX",
        }
        r = bom.extract_restriction_from_relation(tags)
        self.assertEqual(r["status"], "qa_unparsed_conditional")

        # Also test QA Gate hard exit on downgrade > 0
        with self.assertRaises(SystemExit) as cm:
            bom.run_build_qa_gate(
                {"conditional_downgraded_to_24x7": 1, "unparsed_conditional_relations": [(999999, r["reason"])]}
            )
        self.assertEqual(cm.exception.code, 1)

    # --- All 18 Real-World Taiwan OSM Leak Cases Audited from taiwan-latest.osm.pbf ---

    def test_all_12_taiwan_hgv_bus_plain_restriction_leaks_blocked(self):
        """12 real Taiwan OSM relations that mixed hgv/bus/maxweight tags with plain `restriction`."""
        cases = [
            # rel/19213604, rel/19213605
            {"type": "restriction", "restriction": "no_right_turn", "hgv:conditional": "no @ 07:00-09:00, 17:00-19:00"},
            {"type": "restriction", "restriction": "no_left_turn", "hgv:conditional": "no @ 07:00-09:00, 17:00-19:00"},
            # rel/19617724
            {"type": "restriction", "restriction": "no_left_turn", "restriction:hgv:conditional": "no @ (06:00-09:00, 16:00-19:00)"},
            # rel/12212378, 19213748, 19213749, 19213806, 19213858
            {"type": "restriction", "restriction": "no_right_turn", "hgv": "designated"},
            {"type": "restriction", "restriction": "no_right_turn", "hgv": "no"},
            {"type": "restriction", "restriction": "no_left_turn", "hgv": "no"},
            {"type": "restriction", "restriction": "no_left_turn", "bus": "no", "hgv": "no"},
            # rel/19245785, 19245914, 19245950, 19287017
            {"type": "restriction", "restriction": "no_left_turn", "maxweight:hgv": "30"},
            {"type": "restriction", "restriction": "no_left_turn", "maxweight:hgv": "15"},
            {"type": "restriction", "restriction": "no_left_turn", "maxweight:hgv": "20"},
            {"type": "restriction", "restriction": "no_left_turn", "maxweightrating:hgv": "15"},
        ]
        for tags in cases:
            r = bom.extract_restriction_from_relation(tags)
            self.assertEqual(r["status"], "skip_non_target_vehicle", f"Leaked truck/bus relation: {tags}")

    def test_taiwan_mixed_hgv_and_motorcar_conditional_keeps_motorcar(self):
        """rel/18101369: both restriction:hgv:conditional and restriction:motorcar:conditional -> car+bigbike timed, scooter=0."""
        tags = {
            "type": "restriction",
            "restriction:hgv:conditional": "no_right_turn @ (Mo-Fr 17:30-19:00)",
            "restriction:motorcar:conditional": "no_right_turn @ (Mo-Fr 17:30-19:00)",
        }
        r = bom.extract_restriction_from_relation(tags)
        self.assertEqual(r["status"], "ok")
        self.assertEqual(r["days"], "mon,tue,wed,thu,fri")
        self.assertEqual(r["intervals"], [("17:30", "19:00")])
        self.assertEqual((r["applies_car"], r["applies_bigbike"], r["applies_scooter"]), (1, 1, 0))

    def test_taiwan_5_motorcar_no_relations_exempt_scooters(self):
        """rel/19245270, 19285976, 19257590, 19258383, 19292953: motorcar=no applies to car+bigbike, NOT white-plate scooter."""
        r_plain = bom.extract_restriction_from_relation(
            {"type": "restriction", "restriction": "no_left_turn", "motorcar": "no"}
        )
        self.assertEqual(r_plain["status"], "ok")
        self.assertEqual((r_plain["applies_car"], r_plain["applies_bigbike"], r_plain["applies_scooter"]), (1, 1, 0))

        r_cond = bom.extract_restriction_from_relation({
            "type": "restriction",
            "motorcar": "no",
            "restriction:conditional": "no_left_turn @ (Mo-Fr 07:10-08:00,11:50-12:20,15:50-16:20)",
        })
        self.assertEqual(r_cond["status"], "ok")
        self.assertTrue(r_cond["is_conditional"])
        self.assertEqual(r_cond["intervals"], [("07:10", "08:00"), ("11:50", "12:20"), ("15:50", "16:20")])
        self.assertEqual((r_cond["applies_car"], r_cond["applies_bigbike"], r_cond["applies_scooter"]), (1, 1, 0))

    def test_opening_hours_24x7_allowed_but_unparseable_opening_hours_blocked(self):
        """rel/14460372 opening_hours='24/7' is intentionally permanent; unparseable opening_hours triggers QA."""
        r_247 = bom.extract_restriction_from_relation(
            {"type": "restriction", "restriction": "no_right_turn", "opening_hours": "24/7"}
        )
        self.assertEqual(r_247["status"], "ok")
        self.assertFalse(r_247["is_conditional"])

        r_bad = bom.extract_restriction_from_relation(
            {"type": "restriction", "restriction": "no_right_turn", "opening_hours": "during school events"}
        )
        self.assertEqual(r_bad["status"], "qa_unparsed_conditional")

    def test_way_level_conditionals_never_block_24x7(self):
        """Gate 1 Condition #1: Way-level access/motor_vehicle/oneway conditionals never falsely drop drivable roads."""
        way_cases = [
            {"highway": "trunk_link", "name": "基隆路入口匝道", "oneway": "yes", "motor_vehicle:conditional": "no @ Mo-Fr 17:20-19:30"},
            {"highway": "trunk_link", "name": "市民大道入口匝道", "oneway": "yes", "access:conditional": "no @ (Mo-Fr 17:00-19:00)"},
            {"highway": "secondary", "name": "永和路二段", "oneway": "yes", "oneway:conditional": "No @ (Mo - Fr 07:00 - 09:00); Yes @ (PH)"},
            {"highway": "residential", "name": "新生南路一段139巷", "oneway": "yes", "motor_vehicle:conditional": "no@(Mo-Fr 07:20-07:50)"},
        ]
        for wtags in way_cases:
            a = bom.audit_way_conditionals(wtags)
            self.assertTrue(a["drivable"], f"Way should remain drivable: {wtags}")
            self.assertFalse(a["blocked_24x7_regression"], f"Conditional blocked way 24/7: {wtags}")


class TestBarrierAndCampusGuardsGate1(unittest.TestCase):
    """Gate 1 Conditions #5 & #6: Campus polygon guardrails & barrier classification (NO kerb hard-block!)."""

    def test_barrier_kerb_never_hard_blocked(self):
        """Gate 1 Condition #6: barrier=kerb MUST return 'none', never 'hard'."""
        self.assertEqual(bom.classify_barrier_node({"barrier": "kerb"}), "none")
        self.assertEqual(bom.classify_barrier_node({"barrier": "bollard"}), "hard")
        self.assertEqual(bom.classify_barrier_node({"barrier": "bollard", "bollard": "rising"}), "none")
        self.assertEqual(bom.classify_barrier_node({"barrier": "bollard", "motor_vehicle": "yes"}), "none")
        self.assertEqual(bom.classify_barrier_node({"barrier": "gate", "access": "no"}), "hard")
        self.assertEqual(bom.classify_barrier_node({"barrier": "lift_gate"}), "soft")
        self.assertEqual(bom.classify_barrier_node({"barrier": "entrance"}), "soft")

    def test_campus_tagging_protects_collector_and_named_public_local(self):
        """Gate 1 Condition #5: NEVER restrict collector or named public local streets inside campus polygons!"""
        square_poly = [[[(121.539, 25.011), (121.544, 25.011), (121.544, 25.016), (121.539, 25.016), (121.539, 25.011)]]]
        campus_polys = [("school", (121.539, 121.544, 25.011, 25.016), square_poly)]

        def mk_link(lid, rc, name, hw, acc_restr=False, ref=""):
            return {
                "link_id": lid,
                "road_class": rc,
                "road_form": "normal",
                "name": name,
                "name_norm": name,
                "route_ref": ref,
                "length_m": 80,
                "speed_fwd_kmh": 40,
                "speed_bwd_kmh": 40,
                "is_elevated": 0,
                "is_tunnel": 0,
                "is_ramp": 0,
                "signal_fwd": 0,
                "signal_bwd": 0,
                "osm_highway": hw,
                "osm_access_restricted": acc_restr,
                "coords": [(121.541, 25.013), (121.542, 25.014)],
            }

        links = [
            mk_link(1, "collector", "勝利路", "unclassified", acc_restr=False),          # MUST stay normal!
            mk_link(2, "local", "大學路西段", "residential", acc_restr=False),          # MUST stay normal!
            mk_link(3, "local", "舟山路", "residential", acc_restr=True),               # access=permissive -> restricted!
            mk_link(4, "local", "", "residential", acc_restr=False),                    # unnamed -> restricted!
            mk_link(5, "lane", "", "service", acc_restr=False),                         # campus service -> restricted!
            mk_link(6, "alley", "校內步道", "living_street", acc_restr=False),          # living_street -> restricted!
        ]
        stats = bom.tag_osm_campus_and_hospital_links(links, campus_polys)
        self.assertEqual(links[0]["road_form"], "normal", "collector must NEVER be marked restricted_lane")
        self.assertEqual(links[1]["road_form"], "normal", "named public residential local must NEVER be marked restricted_lane")
        self.assertEqual(links[2]["road_form"], "restricted_lane")
        self.assertEqual(links[2]["speed_fwd_kmh"], 15)
        self.assertEqual(links[3]["road_form"], "restricted_lane")
        self.assertEqual(links[4]["road_form"], "restricted_lane")
        self.assertEqual(links[5]["road_form"], "restricted_lane")
        self.assertEqual(stats["named_public_collector_marked_restricted"], 0)
        self.assertEqual(stats["tagged_total"], 4)


class TestSlipLaneOverridesGate1(unittest.TestCase):
    """Gate 1 Condition #4: deleted_links remove_from_graph + require_is_ramp/max_length_m guards + lane_connection_overrides."""

    def _make_link(self, lid, u, v, name, coords, is_ramp=0, length_m=150, rc="minor_road", rf="normal"):
        pts97 = [bom.wgs84_to_twd97(lon, lat) for lon, lat in coords]
        return {
            "link_id": lid,
            "from_node": u,
            "to_node": v,
            "name": name,
            "name_norm": bom.norm_road_name(name),
            "route_ref": "",
            "road_class": rc,
            "road_form": rf,
            "oneway": "forward",
            "length_m": length_m,
            "speed_fwd_kmh": 40,
            "speed_bwd_kmh": 40,
            "allow_car": 1,
            "allow_bigbike": 1,
            "allow_scooter": 1,
            "is_elevated": 0,
            "is_tunnel": 0,
            "is_ramp": is_ramp,
            "signal_fwd": 0,
            "signal_bwd": 0,
            "freeway_connected": 0,
            "coords": coords,
            "pts97": pts97,
        }

    def test_deleted_links_require_is_ramp_and_max_length_never_hit_mainline(self):
        import json
        import tempfile

        # Mainline M (link 0) sits only ~1.0m from query point, while slip S (link 1) sits ~5m away!
        # Without require_is_ramp, spatial match would wrongly delete M!
        m_coords = [(120.18850, 22.98884), (120.18703, 22.98910)]
        s_coords = [(120.18850, 22.98889), (120.18704, 22.98915)]
        links = [
            self._make_link(0, 10, 11, "永華路一段", m_coords, is_ramp=0, length_m=154, rf="normal"),
            self._make_link(1, 10, 12, "右彎專用車道", s_coords, is_ramp=1, length_m=155, rf="interchange_ramp"),
            self._make_link(2, 11, 13, "永華路二段", [(120.18703, 22.98910), (120.18680, 22.98914)], is_ramp=0, length_m=24),
            self._make_link(3, 13, 14, "中華西路二段", [(120.18680, 22.98914), (120.18678, 22.98895)], is_ramp=0, length_m=20),
            self._make_link(4, 13, 15, "永華路二段", [(120.18680, 22.98914), (120.18610, 22.98924)], is_ramp=0, length_m=85),
            self._make_link(5, 11, 12, "中華西路二段", [(120.18703, 22.98910), (120.18704, 22.98920)], is_ramp=0, length_m=11),
        ]
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)

        # Query point placed 0.5m from M (link 0) with stale link_id_hint=0!
        # Guard MUST reject link 0 (is_ramp=0) and remove ONLY link 1 (is_ramp=1, len<=175).
        cfg = {
            "deleted_links": [
                {
                    "id": "test_guard_no_mainline_hit",
                    "enabled": True,
                    "link_id_hint": 0,  # deliberately stale hint pointing to mainline M!
                    "lat": 22.98897,
                    "lon": 120.18776,
                    "heading_deg": 281.0,
                    "radius_m": 15.0,
                    "remove_from_graph": True,
                    "require_is_ramp": True,
                    "max_length_m": 175,
                },
                {
                    "id": "test_max_length_blocks_too_long_ramp",
                    "enabled": True,
                    "lat": 22.98902,
                    "lon": 120.18776,
                    "heading_deg": 281.0,
                    "radius_m": 15.0,
                    "remove_from_graph": True,
                    "require_is_ramp": True,
                    "max_length_m": 50,  # too short -> must not match anything
                },
            ],
            "lane_connection_overrides": [
                {
                    "id": "test_lc_override_tainan",
                    "enabled": True,
                    "link_id_hint": 999999,  # stale hint -> tests spatial fallback!
                    "lat": 22.98897,
                    "lon": 120.18776,
                    "heading_deg": 281.0,
                    "radius_m": 20.0,
                    "replace_existing": True,
                    "connections": [
                        {
                            "first_lane": 1, "lane_count": 1, "lane_arrows": "L",
                            "to_links": [
                                {"lat": 22.98912, "lon": 120.18691, "heading_deg": 280.0},
                                {"lat": 22.98904, "lon": 120.18679, "heading_deg": 185.0},
                            ],
                        },
                        {
                            "first_lane": 2, "lane_count": 2, "lane_arrows": "S|S",
                            "to_links": [
                                {"lat": 22.98912, "lon": 120.18691, "heading_deg": 280.0},
                                {"lat": 22.98919, "lon": 120.18645, "heading_deg": 278.0},
                            ],
                        },
                        {
                            "first_lane": 4, "lane_count": 1, "lane_arrows": "R",
                            "to_links": [
                                {"lat": 22.98915, "lon": 120.187035, "heading_deg": 5.0},
                            ],
                        },
                    ],
                }
            ],
        }

        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg, tf, ensure_ascii=False)
            ov_path = tf.name

        try:
            _hooks, _trs, ov_cnt = bom.apply_custom_overrides(ov_path, links, sidx, [], [])
            self.assertEqual(ov_cnt, 1, "Only the guarded slip-link deletion should apply")
            self.assertFalse(links[0].get("_removed_from_graph", False), "Mainline M MUST NOT be removed!")
            self.assertEqual(links[0]["allow_car"], 1, "Mainline M MUST remain open!")
            self.assertTrue(links[1].get("_removed_from_graph", False), "Slip S MUST be marked _removed_from_graph!")
            self.assertEqual(links[1]["allow_car"], 0)

            orig_lanes = [
                (0, 1, 4, "LS|S|S|R", "2,3", "migrated"),
                (1, 1, 1, "R", "5", "migrated"),  # should be pruned because link 1 is removed
            ]
            new_lanes, lc_cnt = bom.apply_lane_connection_overrides(ov_path, links, sidx, orig_lanes)
            self.assertEqual(lc_cnt, 1)
            self.assertEqual(len(new_lanes), 3, "Old LC on M replaced + removed S LC pruned -> 3 standard rows")
            self.assertEqual(
                [(r[0], r[1], r[2], r[3], r[4]) for r in new_lanes],
                [(0, 1, 1, "L", "2,3"), (0, 2, 2, "S|S", "2,4"), (0, 4, 1, "R", "5")],
            )
        finally:
            os.remove(ov_path)


class TestV35LinkAndCameraOverrides(unittest.TestCase):
    """v35 P0 overrides: link_overrides link_id_hint + require_road_form anti-cross-snap & camera_overrides action='rebind'."""

    def _make_link(self, lid, u, v, name, coords, ow="forward", length_m=200, rc="arterial", rf="fast_lane", sc=1):
        pts97 = [bom.wgs84_to_twd97(lon, lat) for lon, lat in coords]
        return {
            "link_id": lid,
            "from_node": u,
            "to_node": v,
            "name": name,
            "name_norm": bom.norm_road_name(name),
            "route_ref": "",
            "road_class": rc,
            "road_form": rf,
            "oneway": ow,
            "length_m": length_m,
            "speed_fwd_kmh": 60 if rf == "fast_lane" else 40,
            "speed_bwd_kmh": 60 if rf == "fast_lane" else 40,
            "allow_car": 1,
            "allow_bigbike": 1,
            "allow_scooter": sc,
            "is_elevated": 0,
            "is_tunnel": 0,
            "is_ramp": 1 if rf == "interchange_ramp" else 0,
            "signal_fwd": 0,
            "signal_bwd": 0,
            "freeway_connected": 0,
            "coords": coords,
            "pts97": pts97,
        }

    def test_link_overrides_hint_and_require_road_form_prevent_fast_slow_cross_snap(self):
        import json
        import tempfile

        # Fast lane (link 0) and slow lane (link 1) separated by ~8m laterally, same northbound heading (0 deg).
        fast_coords = [(121.52280, 25.06750), (121.52280, 25.06930)]
        slow_coords = [(121.52288, 25.06750), (121.52288, 25.06930)]
        # Bidirectional link (link 2) mis-marked backward to restore to both
        bwd_coords = [(121.35000, 23.37300), (121.35000, 23.37480)]
        links = [
            self._make_link(0, 1, 2, "中山北路三段", fast_coords, ow="forward", length_m=200, rf="fast_lane", sc=1),
            self._make_link(1, 3, 4, "中山北路三段", slow_coords, ow="forward", length_m=200, rf="slow_lane", sc=1),
            self._make_link(2, 5, 6, "樂德公路", bwd_coords, ow="backward", length_m=200, rc="major_road", rf="normal", sc=1),
        ]
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)

        # Place query point 1m from slow_lane (link 1) & 7m from fast_lane (link 0):
        # 1) Stale link_id_hint=1 with require_road_form='fast_lane' MUST reject link 1 and fall back to link 0!
        # 2) Tightened radius_m=4.0 with require_road_form='fast_lane' from slow_lane point MUST match nothing!
        # 3) Exact link_id_hint=2 restores oneway='both'.
        cfg = {
            "link_overrides": [
                {
                    "id": "test_fast_lane_guard_rejects_slow_hint",
                    "enabled": True,
                    "link_id_hint": 1,  # deliberately points to slow_lane!
                    "lat": 25.06840,
                    "lon": 121.52287,   # 1m from slow_lane, ~7m from fast_lane
                    "heading_deg": 0.0,
                    "radius_m": 12.0,
                    "require_road_form": "fast_lane",
                    "set": {"allow_scooter": 0},
                },
                {
                    "id": "test_tight_radius_blocks_far_fast_lane",
                    "enabled": True,
                    "lat": 25.06840,
                    "lon": 121.52287,
                    "heading_deg": 0.0,
                    "radius_m": 4.0,
                    "require_road_form": "fast_lane",
                    "set": {"speed_fwd_kmh": 99},
                },
                {
                    "id": "test_p03_restore_both",
                    "enabled": True,
                    "link_id_hint": 2,
                    "lat": 23.37390,
                    "lon": 121.35000,
                    "heading_deg": 180.0,
                    "radius_m": 15.0,
                    "require_road_form": "normal",
                    "set": {"oneway": "both"},
                },
            ]
        }

        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg, tf, ensure_ascii=False)
            ov_path = tf.name

        try:
            _h, _t, ov_cnt = bom.apply_custom_overrides(ov_path, links, sidx, [], [])
            self.assertEqual(ov_cnt, 2, "Exactly 2 link_overrides should apply (tight-radius rule must skip)")
            self.assertEqual(links[0]["allow_scooter"], 0, "Fast lane MUST be set allow_scooter=0")
            self.assertEqual(links[0]["speed_fwd_kmh"], 60, "Tight-radius rule MUST NOT modify fast lane")
            self.assertEqual(links[1]["allow_scooter"], 1, "Slow lane MUST NOT be cross-snapped!")
            self.assertEqual(links[2]["oneway"], "both", "P0-3 link MUST be restored to oneway='both'")
        finally:
            os.remove(ov_path)

    def test_camera_overrides_rebind_updates_link_direction_and_offset_fwd_and_bwd(self):
        import json
        import tempfile

        # Link 0: northbound fast_lane (200m, u=south -> v=north), oneway='forward'
        # Link 1: northbound slow_lane (200m, u=south -> v=north), oneway='forward'
        # Link 2: bidirectional road (200m, u=south -> v=north), oneway='both'
        fast_coords = [(121.52280, 25.06750), (121.52280, 25.06930)]
        slow_coords = [(121.52288, 25.06750), (121.52288, 25.06930)]
        bi_coords = [(121.53000, 25.06750), (121.53000, 25.06930)]
        links = [
            self._make_link(0, 1, 2, "中山北路三段", fast_coords, ow="forward", length_m=200, rf="fast_lane"),
            self._make_link(1, 3, 4, "中山北路三段", slow_coords, ow="forward", length_m=200, rf="slow_lane"),
            self._make_link(2, 5, 6, "承德路", bi_coords, ow="both", length_m=200, rf="normal"),
        ]
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)

        # Camera 101 at ~1/4 from south end (off_from_u ~ 50m), heading=0 (north), currently wrongly bound to slow_lane (1)
        # Camera 102 at ~1/4 from south end (off_from_u ~ 50m -> off_from_v ~ 150m!), heading=180 (south), wrongly on link 0
        # Camera 103 to be deleted
        cam101_pt = bom.wkb_point(121.52286, 25.06795)
        cam102_pt = bom.wkb_point(121.53001, 25.06795)
        cam103_pt = bom.wkb_point(121.54000, 25.06795)
        cameras = [
            (101, "fixed_speed", 1, "forward", 48, 50, 0, 0, 0.0, "中山北路三段", "", "", "migrated", "2026-12-28", cam101_pt),
            (102, "fixed_speed", 0, "forward", 10, 50, 0, 0, 180.0, "承德路", "", "", "migrated", "2026-12-28", cam102_pt),
            (103, "red_light_speed", 1, "forward", 20, 50, 0, 0, 0.0, "測試路", "", "", "migrated", "2026-12-28", cam103_pt),
        ]

        cfg = {
            "camera_overrides": [
                {
                    "id": "rebind_cam_101_spatial_fallback_fast_lane",
                    "enabled": True,
                    "action": "rebind",
                    "camera_id": 101,
                    "link_id_hint": 1,  # deliberately stale slow_lane hint -> require_road_form must redirect to fast_lane 0!
                    "lat": 25.06795,
                    "lon": 121.52286,
                    "heading_deg": 0.0,
                    "require_road_form": "fast_lane",
                    "target_radius_m": 20.0,
                },
                {
                    "id": "rebind_cam_102_backward_offset_from_to_node",
                    "enabled": True,
                    "action": "rebind",
                    "camera_id": 102,
                    "link_id_hint": 2,
                    "lat": 25.06795,
                    "lon": 121.53001,
                    "heading_deg": 180.0,
                    "require_road_form": "normal",
                    "target_radius_m": 15.0,
                },
                {
                    "id": "delete_cam_103",
                    "enabled": True,
                    "action": "delete",
                    "camera_id_hint": 103,
                    "lat": 25.06795,
                    "lon": 121.54000,
                    "radius_m": 25.0,
                },
            ]
        }

        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg, tf, ensure_ascii=False)
            ov_path = tf.name

        try:
            out_cams, applied = bom.apply_camera_overrides(ov_path, cameras, links=links, sidx=sidx)
            self.assertEqual(applied, 3, "1 delete + 2 rebinds should apply")
            self.assertEqual(len(out_cams), 2)
            by_id = {r[0]: r for r in out_cams}
            # cam 101 -> link 0 (fast_lane), forward, offset ~50m from south (from_node)
            self.assertEqual(by_id[101][2], 0)
            self.assertEqual(by_id[101][3], "forward")
            self.assertTrue(40 <= by_id[101][4] <= 60, f"Unexpected forward offset_m={by_id[101][4]}")
            # cam 102 -> link 2 (normal), backward, offset ~150m from north (to_node, SqliteAlertEngine convention!)
            self.assertEqual(by_id[102][2], 2)
            self.assertEqual(by_id[102][3], "backward")
            self.assertTrue(140 <= by_id[102][4] <= 160, f"Unexpected backward offset_m={by_id[102][4]}")
        finally:
            os.remove(ov_path)


class TestV36P1LaneJvTrafficOverrides(unittest.TestCase):
    """v36 Wave 2 P1 overrides: not_adjacent LC auto-prune + delete_only, junction_view_overrides, traffic_time_overrides."""

    def _make_link(self, lid, u, v, name, coords, ow="forward", length_m=80, rc="arterial", rf="normal"):
        pts97 = [bom.wgs84_to_twd97(lon, lat) for lon, lat in coords]
        return {
            "link_id": lid,
            "from_node": u,
            "to_node": v,
            "name": name,
            "name_norm": bom.norm_road_name(name),
            "route_ref": "",
            "road_class": rc,
            "road_form": rf,
            "oneway": ow,
            "length_m": length_m,
            "speed_fwd_kmh": 50,
            "speed_bwd_kmh": 50,
            "allow_car": 1,
            "allow_bigbike": 1,
            "allow_scooter": 1,
            "is_elevated": 0,
            "is_tunnel": 0,
            "is_ramp": 0,
            "signal_fwd": 0,
            "signal_bwd": 0,
            "freeway_connected": 0,
            "coords": coords,
            "pts97": pts97,
        }

    def test_not_adjacent_auto_prune_and_delete_only_lane_override(self):
        import json
        import tempfile

        # Link 0 (10->11) connects cleanly to Link 1 (11->12); Link 2 (99->100) is disconnected by a barrier split at 0.0m!
        links = [
            self._make_link(0, 10, 11, "承德路二段", [(121.5180, 25.0565), (121.5180, 25.0573)], ow="forward"),
            self._make_link(1, 11, 12, "承德路二段", [(121.5180, 25.0573), (121.5180, 25.0581)], ow="forward"),
            self._make_link(2, 99, 100, "台糖街", [(120.4939, 22.6613), (120.4945, 22.6613)], ow="forward"),
            self._make_link(3, 12, 13, "測試路", [(121.5180, 25.0581), (121.5180, 25.0589)], ow="forward"),
        ]
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)
        lanes = [
            (0, 1, 2, "S|S", "1", "migrated"),      # valid adjacent
            (0, 1, 1, "R", "2", "migrated"),        # not_adjacent (10/11 vs 99/100) -> MUST be auto-pruned!
            (1, 1, 2, "S|S", "3", "migrated"),      # targeted by delete_only=True -> MUST be deleted!
        ]
        cfg = {
            "lane_connection_overrides": [
                {
                    "id": "test_delete_only_link1",
                    "enabled": True,
                    "link_id_hint": 1,
                    "lat": 25.0577,
                    "lon": 121.5180,
                    "radius_m": 20.0,
                    "delete_only": True,
                }
            ]
        }
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg, tf, ensure_ascii=False)
            ov_path = tf.name
        try:
            out_lanes, applied = bom.apply_lane_connection_overrides(ov_path, links, sidx, lanes)
            self.assertEqual(applied, 1)
            self.assertEqual(out_lanes, [(0, 1, 2, "S|S", "1", "migrated")])
        finally:
            os.remove(ov_path)

    def test_junction_view_overrides_continuity_and_dedup_guards(self):
        import json
        import tempfile

        links = [
            self._make_link(10, 1, 2, "國道3號", [(120.5190, 24.1460), (120.5191, 24.1465)], ow="forward", rc="freeway"),
            self._make_link(11, 2, 3, "和美交流道", [(120.5191, 24.1465), (120.5195, 24.1470)], ow="forward", rc="freeway"),
            self._make_link(12, 4, 3, "逆向匝道", [(120.5200, 24.1470), (120.5195, 24.1470)], ow="forward", rc="freeway"),
            self._make_link(13, 3, 5, "出口段", [(120.5195, 24.1470), (120.5200, 24.1475)], ow="forward", rc="freeway"),
        ]
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)
        existing_jvs = [
            ("approach", "10,11", "j_existing_0001", "", "migrated"),
        ]
        cfg = {
            "junction_view_overrides": [
                # Valid new continuous chain 10->11->13 -> MUST apply!
                {"id": "jv_valid", "enabled": True, "view_kind": "approach", "image_key": "j_fwy_1039", "link_ids_hint": "10,11,13"},
                # Duplicate image_key -> MUST skip!
                {"id": "jv_dup_key", "enabled": True, "view_kind": "approach", "image_key": "j_existing_0001", "link_ids_hint": "11,13"},
                # Duplicate (in, out) pair (10,11) -> MUST skip!
                {"id": "jv_dup_inout", "enabled": True, "view_kind": "approach", "image_key": "j_new_dup_path", "link_ids_hint": "10,11"},
                # Illegal wrong-way / broken chain 11->12 (link 12 is 4->3 forward!) -> MUST reject!
                {"id": "jv_wrong_way", "enabled": True, "view_kind": "approach", "image_key": "j_bad_dir", "link_ids_hint": "11,12"},
            ]
        }
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg, tf, ensure_ascii=False)
            ov_path = tf.name
        try:
            out_jv, applied = bom.apply_junction_view_overrides(ov_path, links, sidx, existing_jvs)
            self.assertEqual(applied, 1)
            self.assertEqual(len(out_jv), 2)
            self.assertEqual(out_jv[1], ("approach", "10,11,13", "j_fwy_1039", "", "custom_override"))
        finally:
            os.remove(ov_path)

    def test_traffic_time_overrides_no_weekday_double_rotation_and_oneway_guard(self):
        import json
        import tempfile

        links = [
            self._make_link(100, 1, 2, "三爪子坑路", [(121.8140, 25.1076), (121.8144, 25.1078)], ow="both", rc="local"),
            self._make_link(101, 3, 4, "東勢大橋", [(120.8210, 24.2612), (120.8220, 24.2614)], ow="forward", rc="arterial"),
        ]
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)
        existing_tto = [
            (100, "backward", 50, "01-01", "12-31", "00:00", "06:00", "mon,tue,wed,thu,fri", 0),
        ]
        cfg = {
            "traffic_time_overrides": [
                # Duplicate of existing -> MUST skip
                {"id": "tto_dup", "enabled": True, "link_id_hint": 100, "lat": 25.1077, "lon": 121.8142, "direction": "backward",
                 "speed_kmh": 50, "date_from": "01-01", "date_to": "12-31", "time_from": "00:00", "time_to": "06:00", "days": "mon,tue,wed,thu,fri", "extra_day_flags": 0},
                # Weekday rule -> days MUST stay mon,tue,wed,thu,fri (NO double rotation to tue..sat!)
                {"id": "tto_wkday", "enabled": True, "link_id_hint": 100, "lat": 25.1077, "lon": 121.8142, "direction": "backward",
                 "speed_kmh": 50, "date_from": "01-01", "date_to": "12-31", "time_from": "08:30", "time_to": "16:00", "days": "mon,tue,wed,thu,fri", "extra_day_flags": 0},
                # Weekend holiday rule -> days MUST stay sun,sat & extra_day_flags=128
                {"id": "tto_wkend", "enabled": True, "link_id_hint": 100, "lat": 25.1077, "lon": 121.8142, "direction": "backward",
                 "speed_kmh": 50, "date_from": "01-01", "date_to": "12-31", "time_from": "00:00", "time_to": "24:00", "days": "sun,sat", "extra_day_flags": 128},
                # Illegal backward on oneway='forward' -> MUST reject!
                {"id": "tto_bad_ow", "enabled": True, "link_id_hint": 101, "lat": 24.2613, "lon": 120.8215, "direction": "backward",
                 "speed_kmh": 50, "date_from": "01-01", "date_to": "12-31", "time_from": "00:00", "time_to": "24:00", "days": "all", "extra_day_flags": 0},
                # Legal forward on oneway='forward' -> MUST apply!
                {"id": "tto_good_ow", "enabled": True, "link_id_hint": 101, "lat": 24.2613, "lon": 120.8215, "direction": "forward",
                 "speed_kmh": 50, "date_from": "01-01", "date_to": "12-31", "time_from": "00:00", "time_to": "24:00", "days": "all", "extra_day_flags": 0},
            ]
        }
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg, tf, ensure_ascii=False)
            ov_path = tf.name
        try:
            out_tto, applied = bom.apply_traffic_time_overrides(ov_path, links, sidx, existing_tto)
            self.assertEqual(applied, 3)
            self.assertEqual(len(out_tto), 4)
            self.assertEqual(out_tto[1][7], "mon,tue,wed,thu,fri", "days MUST NOT be double-rotated!")
            self.assertEqual(out_tto[2][7], "sun,sat", "weekend days MUST NOT be double-rotated!")
            self.assertEqual(out_tto[2][8], 128, "extra_day_flags=128 MUST be preserved!")
            self.assertEqual((out_tto[3][0], out_tto[3][1], out_tto[3][2]), (101, "forward", 50))
        finally:
            os.remove(ov_path)


if __name__ == "__main__":
    unittest.main()
