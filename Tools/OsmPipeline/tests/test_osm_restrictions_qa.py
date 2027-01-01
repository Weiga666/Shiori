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


class TestJunctionGroupsPartB(unittest.TestCase):
    """Part B Gate 1 Contract: island-wide junction_groups clustering, overrides & R5 multi-hop TR repair."""

    def _mk_node(self, lon, lat):
        x, y = bom.wgs84_to_twd97(lon, lat)
        return (int(round(x)), int(round(y)), lon, lat)

    def _mk_link(self, lid, u, v, name, coords, ow="forward", rc="major_road", rf="normal",
                 length_m=20, elev=0, tun=0, ramp=0, sf=0, sb=0):
        pts97 = [bom.wgs84_to_twd97(lon, lat) for lon, lat in coords]
        return {
            "link_id": lid, "from_node": u, "to_node": v,
            "name": name, "name_norm": bom.norm_road_name(name),
            "route_ref": "", "road_class": rc, "road_form": rf,
            "oneway": ow, "length_m": length_m,
            "speed_fwd_kmh": 50, "speed_bwd_kmh": 50,
            "allow_car": 1, "allow_bigbike": 1, "allow_scooter": 1,
            "is_elevated": elev, "is_tunnel": tun, "is_ramp": ramp,
            "signal_fwd": sf, "signal_bwd": sb, "freeway_connected": 0,
            "coords": coords, "pts97": pts97,
        }

    def test_auto_cluster_cond_a_roundabout_exclusion_and_overrides(self):
        import json
        import tempfile

        # Divided arterial (eastbound at y=25.0000, westbound at y=25.00012 ~13m apart) crossed by N-S street (x=121.5000)
        nodes = {
            0: self._mk_node(121.4992, 25.00000),  # EB west approach
            1: self._mk_node(121.5000, 25.00000),  # South junction node
            2: self._mk_node(121.5008, 25.00000),  # EB east exit
            3: self._mk_node(121.5008, 25.00012),  # WB east approach
            4: self._mk_node(121.5000, 25.00012),  # North junction node (~13m N of node 1)
            5: self._mk_node(121.4992, 25.00012),  # WB west exit
            6: self._mk_node(121.5000, 24.99940),  # N-S south
            7: self._mk_node(121.5000, 25.00070),  # N-S north
            # Roundabout nodes 10-11 (MUST NEVER enter any group!)
            10: self._mk_node(121.5100, 25.01000),
            11: self._mk_node(121.5100, 25.01008),
            12: self._mk_node(121.5106, 25.01004),
        }
        links = [
            self._mk_link(1, 0, 1, "連城路", [(121.4992, 25.00000), (121.5000, 25.00000)], ow="forward", length_m=80, sf=1),
            self._mk_link(2, 1, 2, "連城路", [(121.5000, 25.00000), (121.5008, 25.00000)], ow="forward", length_m=80),
            self._mk_link(3, 3, 4, "連城路", [(121.5008, 25.00012), (121.5000, 25.00012)], ow="forward", length_m=80, sf=1),
            self._mk_link(4, 4, 5, "連城路", [(121.5000, 25.00012), (121.4992, 25.00012)], ow="forward", length_m=80),
            self._mk_link(5, 6, 1, "錦和路", [(121.5000, 24.99940), (121.5000, 25.00000)], ow="forward", rc="minor_road", length_m=66, sf=1),
            self._mk_link(6, 1, 4, "錦和路", [(121.5000, 25.00000), (121.5000, 25.00012)], ow="forward", rc="minor_road", length_m=13, sf=1),
            self._mk_link(7, 4, 7, "錦和路", [(121.5000, 25.00012), (121.5000, 25.00070)], ow="forward", rc="minor_road", length_m=64),
            # Roundabout edge + short connector
            self._mk_link(10, 10, 11, "仁愛圓環", [(121.5100, 25.01000), (121.5100, 25.01008)], ow="forward", rf="roundabout", length_m=9, sf=1),
            self._mk_link(11, 11, 12, "仁愛圓環", [(121.5100, 25.01008), (121.5106, 25.01004)], ow="forward", rf="roundabout", length_m=60),
            self._mk_link(12, 12, 10, "仁愛圓環", [(121.5106, 25.01004), (121.5100, 25.01000)], ow="forward", rf="roundabout", length_m=60),
        ]

        groups, stats = bom.build_junction_groups(nodes, links, updated_at="2026-12-28")
        self.assertEqual(len(groups), 1)
        g = groups[0]
        self.assertEqual(g["node_ids"], "1,4")
        self.assertEqual(g["internal_link_ids"], "6")
        self.assertEqual(g["has_signal"], 1)
        self.assertEqual(g["name"], "連城路 × 錦和路")
        # Auto-clustering MUST NOT touch road_form or signal_fwd
        self.assertEqual(links[5]["road_form"], "normal")
        self.assertEqual(links[5]["signal_fwd"], 1)

        # Test override: group Upsert with has_signal=0 syncs boundary/internal signals
        cfg_group = {
            "junction_groups": [{
                "id": "jg_test_upsert", "enabled": True, "action": "group",
                "name": "自訂名稱",
                "node_anchors": [
                    {"lon": 121.5000, "lat": 25.00000, "node_id_hint": 1},
                    {"lon": 121.5000, "lat": 25.00012, "node_id_hint": 4},
                ],
                "has_signal": 0, "radius_m": 12.0,
            }]
        }
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg_group, tf, ensure_ascii=False)
            ov1 = tf.name
        try:
            g_after, ov_st, mod_sigs = bom.apply_junction_group_overrides(ov1, nodes, links, groups, updated_at="2026-12-28")
            self.assertEqual(ov_st["grouped"], 1)
            self.assertEqual(len(g_after), 1)
            self.assertEqual(g_after[0]["name"], "自訂名稱")
            self.assertEqual(g_after[0]["has_signal"], 0)
            self.assertEqual(g_after[0]["source"], "custom_override")
            self.assertEqual(links[0]["signal_fwd"], 0)
            self.assertEqual(links[2]["signal_fwd"], 0)
            self.assertGreaterEqual(len(mod_sigs), 3)
        finally:
            os.remove(ov1)

        # Test override: ungroup dissolves matching group
        cfg_ungroup = {
            "junction_groups": [{
                "id": "jg_test_ungroup", "enabled": True, "action": "ungroup",
                "node_anchors": [
                    {"lon": 121.5000, "lat": 25.00000, "node_id_hint": 1},
                    {"lon": 121.5000, "lat": 25.00012, "node_id_hint": 4},
                ],
                "radius_m": 12.0,
            }]
        }
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg_ungroup, tf, ensure_ascii=False)
            ov2 = tf.name
        try:
            g_empty, ov_st2, _ = bom.apply_junction_group_overrides(ov2, nodes, links, groups, updated_at="2026-12-28")
            self.assertEqual(ov_st2["ungrouped"], 1)
            self.assertEqual(len(g_empty), 0)
        finally:
            os.remove(ov2)

    def test_r5_multihop_turn_restriction_replay_repairs_broken_middle_link(self):
        import json
        import tempfile

        # Link 0 (0->1) -> Link 1 (1->2, 11m box) -> Link 2 (2->3)
        # Override specifies broken middle coord that misses Link 1 (snaps nowhere or to unrelated link 3),
        # R5 MUST repair to +0,+1,+2 respecting oneway & <=60m!
        links = [
            self._mk_link(0, 0, 1, "連城路", [(121.4992, 25.00000), (121.5000, 25.00000)], ow="forward", length_m=80),
            self._mk_link(1, 1, 2, "錦和路", [(121.5000, 25.00000), (121.5000, 25.00010)], ow="forward", length_m=11),
            self._mk_link(2, 2, 3, "錦和路", [(121.5000, 25.00010), (121.5000, 25.00070)], ow="forward", length_m=66),
            # Unrelated decoy link 3 near offset point (not connected to 1->2!)
            self._mk_link(3, 8, 9, "干擾路", [(121.5002, 25.00000), (121.5002, 25.00010)], ow="forward", length_m=11),
        ]
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)
        cfg = {
            "turn_restrictions": [{
                "id": "r5_broken_mid_test", "enabled": True, "rule_type": "no_path",
                "links": [
                    {"lon": 121.4996, "lat": 25.00000, "heading_deg": 90.0},
                    {"lon": 121.5002, "lat": 25.00005, "heading_deg": 0.0},  # snaps to disconnected decoy link 3!
                    {"lon": 121.5000, "lat": 25.00040, "heading_deg": 0.0},
                ],
                "applies_car": 1, "applies_bigbike": 1, "applies_scooter": 1, "days": "all",
            }]
        }
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg, tf, ensure_ascii=False)
            ov_path = tf.name
        try:
            _, tr_out, applied = bom.apply_custom_overrides(ov_path, links, sidx, [], [])
            self.assertEqual(applied, 1)
            self.assertEqual(len(tr_out), 1)
            self.assertEqual(tr_out[0][1], "+0,+1,+2", "R5 MUST repair broken middle hop to +0,+1,+2!")
        finally:
            os.remove(ov_path)

    def test_two_way_fast_lane_merges_with_parallel_slow_lanes_but_normal_twoway_never_merges(self):
        # Simulates 敦化南路一段 (two-way central fast_lane + two one-way slow_lanes) x 市民大道四段 (divided E-W)
        nodes = {
            1: self._mk_node(121.5486, 25.04480),  # West slow_lane x EB
            2: self._mk_node(121.5486, 25.04502),  # West slow_lane x WB (~24m N)
            3: self._mk_node(121.54884, 25.04480), # Center fast_lane (oneway=both!) x EB (~24m E)
            4: self._mk_node(121.54884, 25.04502), # Center fast_lane (oneway=both!) x WB
            5: self._mk_node(121.54908, 25.04480), # East slow_lane x EB (~24m E)
            6: self._mk_node(121.54908, 25.04502), # East slow_lane x WB
            11: self._mk_node(121.5486, 25.04430),
            12: self._mk_node(121.5486, 25.04550),
            13: self._mk_node(121.54884, 25.04430),
            14: self._mk_node(121.54884, 25.04550),
            15: self._mk_node(121.54908, 25.04430),
            16: self._mk_node(121.54908, 25.04550),
            # Negative control: two normal two-way streets with same name? (or adjacent blocks) MUST NOT merge!
            21: self._mk_node(121.5600, 25.04000),
            22: self._mk_node(121.5602, 25.04000), # 20m apart
            23: self._mk_node(121.5600, 25.04060),
            24: self._mk_node(121.5602, 25.04060),
        }
        links = [
            # West slow_lane (one-way SB)
            self._mk_link(1, 12, 2, "敦化南路一段", [(121.5486, 25.04550), (121.5486, 25.04502)], ow="forward", rf="slow_lane", length_m=53, sf=1),
            self._mk_link(2, 2, 1, "敦化南路一段", [(121.5486, 25.04502), (121.5486, 25.04480)], ow="forward", rf="slow_lane", length_m=24, sf=1),
            self._mk_link(3, 1, 11, "敦化南路一段", [(121.5486, 25.04480), (121.5486, 25.04430)], ow="forward", rf="slow_lane", length_m=55),
            # Center fast_lane (TWO-WAY!)
            self._mk_link(4, 14, 4, "敦化南路一段", [(121.54884, 25.04550), (121.54884, 25.04502)], ow="both", rf="fast_lane", length_m=53, sf=1, sb=1),
            self._mk_link(5, 4, 3, "敦化南路一段", [(121.54884, 25.04502), (121.54884, 25.04480)], ow="both", rf="fast_lane", length_m=24, sf=1, sb=1),
            self._mk_link(6, 3, 13, "敦化南路一段", [(121.54884, 25.04480), (121.54884, 25.04430)], ow="both", rf="fast_lane", length_m=55, sf=1, sb=1),
            # East slow_lane (one-way NB)
            self._mk_link(7, 15, 5, "敦化南路一段", [(121.54908, 25.04430), (121.54908, 25.04480)], ow="forward", rf="slow_lane", length_m=55, sf=1),
            self._mk_link(8, 5, 6, "敦化南路一段", [(121.54908, 25.04480), (121.54908, 25.04502)], ow="forward", rf="slow_lane", length_m=24, sf=1),
            self._mk_link(9, 6, 16, "敦化南路一段", [(121.54908, 25.04502), (121.54908, 25.04550)], ow="forward", rf="slow_lane", length_m=53),
            # E-W divided 市民大道四段
            self._mk_link(10, 1, 3, "市民大道四段", [(121.5486, 25.04480), (121.54884, 25.04480)], ow="forward", rf="under_viaduct", length_m=24),
            self._mk_link(11, 3, 5, "市民大道四段", [(121.54884, 25.04480), (121.54908, 25.04480)], ow="forward", rf="under_viaduct", length_m=24),
            self._mk_link(12, 6, 4, "市民大道四段", [(121.54908, 25.04502), (121.54884, 25.04502)], ow="forward", rf="under_viaduct", length_m=24),
            self._mk_link(13, 4, 2, "市民大道四段", [(121.54884, 25.04502), (121.5486, 25.04502)], ow="forward", rf="under_viaduct", length_m=24),
            # Negative control: two normal two-way streets MUST NOT merge
            self._mk_link(20, 21, 22, "橫向街", [(121.5600, 25.04000), (121.5602, 25.04000)], ow="both", rf="normal", length_m=20, sf=1, sb=1),
            self._mk_link(21, 21, 23, "普通雙向路", [(121.5600, 25.04000), (121.5600, 25.04060)], ow="both", rf="normal", length_m=66, sf=1, sb=1),
            self._mk_link(22, 22, 24, "普通雙向路", [(121.5602, 25.04000), (121.5602, 25.04060)], ow="both", rf="normal", length_m=66, sf=1, sb=1),
        ]
        groups, _ = bom.build_junction_groups(nodes, links, updated_at="2026-12-28")
        self.assertEqual(len(groups), 1, f"Expected 1 unified boulevard group (and 0 for normal two-way), got {groups}")
        self.assertEqual(groups[0]["node_ids"], "1,2,3,4,5,6")
        self.assertEqual(groups[0]["has_signal"], 1)

    def test_under_viaduct_surface_ramp_median_bridge_2hop_and_3hop_and_negative_guards(self):
        # 1) 2-hop under-viaduct surface ramp median (simulates 中和 民樂路 x 中正路 under 台64線)
        # 2) 3-hop under-viaduct dual-ramp median (simulates 中和 連城路 x 中正路)
        # 3) Negative controls: elevated link / freeway link / named alley at middle node MUST NOT merge!
        nodes = {
            # Site A: 2-hop (32m total): 1 (SB 中正路) -- 2 (台64線匝道 surface) -- 3 (NB 中正路)
            1: self._mk_node(121.48480, 25.00130),
            2: self._mk_node(121.48496, 25.00130),
            3: self._mk_node(121.48512, 25.00130),
            10: self._mk_node(121.48480, 25.00050),
            11: self._mk_node(121.48480, 25.00210),
            12: self._mk_node(121.48496, 25.00050),
            13: self._mk_node(121.48496, 25.00210),
            14: self._mk_node(121.48512, 25.00050),
            15: self._mk_node(121.48512, 25.00210),
            16: self._mk_node(121.48440, 25.00130),
            # Site B: 3-hop (31m total): 21 (SB) -- 22 (mid ramp 1) -- 23 (mid ramp 2) -- 24 (NB)
            21: self._mk_node(121.48514, 24.99622),
            22: self._mk_node(121.48524, 24.99622),
            23: self._mk_node(121.48536, 24.99622),
            24: self._mk_node(121.48545, 24.99622),
            25: self._mk_node(121.48514, 24.99550),
            26: self._mk_node(121.48514, 24.99690),
            27: self._mk_node(121.48524, 24.99550),
            28: self._mk_node(121.48536, 24.99690),
            29: self._mk_node(121.48545, 24.99550),
            30: self._mk_node(121.48545, 24.99690),
            # Site C (NEGATIVE): 41 (SB) -- 42 (unrelated alley 中正路11巷) -- 43 (NB) MUST NOT merge!
            41: self._mk_node(121.49000, 25.01000),
            42: self._mk_node(121.49016, 25.01000),
            43: self._mk_node(121.49032, 25.01000),
            44: self._mk_node(121.49000, 25.00930),
            45: self._mk_node(121.49000, 25.01070),
            46: self._mk_node(121.49016, 25.01070),
            47: self._mk_node(121.49032, 25.00930),
            48: self._mk_node(121.49032, 25.01070),
            # Site D (NEGATIVE): 51 (SB) -- 52 (freeway portal!) -- 53 (NB) MUST NOT merge!
            51: self._mk_node(121.49500, 25.01500),
            52: self._mk_node(121.49515, 25.01500),
            53: self._mk_node(121.49530, 25.01500),
            54: self._mk_node(121.49500, 25.01430),
            55: self._mk_node(121.49500, 25.01570),
            56: self._mk_node(121.49515, 25.01570),
            57: self._mk_node(121.49530, 25.01430),
            58: self._mk_node(121.49530, 25.01570),
        }
        links = [
            # Site A
            self._mk_link(1, 11, 1, "中正路", [(121.48480, 25.00210), (121.48480, 25.00130)], ow="forward", rf="under_viaduct", length_m=88, sf=1),
            self._mk_link(2, 1, 10, "中正路", [(121.48480, 25.00130), (121.48480, 25.00050)], ow="forward", rf="under_viaduct", length_m=88),
            self._mk_link(3, 13, 2, "台64線匝道", [(121.48496, 25.00210), (121.48496, 25.00130)], ow="both", rf="fast_lane", ramp=1, length_m=88, sf=1),
            self._mk_link(4, 2, 12, "台64線匝道", [(121.48496, 25.00130), (121.48496, 25.00050)], ow="both", rf="slow_lane", ramp=1, length_m=88, sb=1),
            self._mk_link(5, 14, 3, "中正路", [(121.48512, 25.00050), (121.48512, 25.00130)], ow="forward", rf="under_viaduct", length_m=88, sf=1),
            self._mk_link(6, 3, 15, "中正路", [(121.48512, 25.00130), (121.48512, 25.00210)], ow="forward", rf="under_viaduct", length_m=88),
            self._mk_link(7, 3, 2, "民樂路", [(121.48512, 25.00130), (121.48496, 25.00130)], ow="both", rc="local", length_m=16, sb=1),
            self._mk_link(8, 2, 1, "民樂路", [(121.48496, 25.00130), (121.48480, 25.00130)], ow="both", rc="local", length_m=16, sf=1),
            self._mk_link(9, 1, 16, "民樂路", [(121.48480, 25.00130), (121.48440, 25.00130)], ow="both", rc="local", length_m=40, sb=1),
            # Site B (3-hop)
            self._mk_link(21, 26, 21, "中正路", [(121.48514, 24.99690), (121.48514, 24.99622)], ow="forward", rf="under_viaduct", length_m=75, sf=1),
            self._mk_link(22, 21, 25, "中正路", [(121.48514, 24.99622), (121.48514, 24.99550)], ow="forward", rf="under_viaduct", length_m=75),
            self._mk_link(23, 22, 27, "", [(121.48524, 24.99622), (121.48524, 24.99550)], ow="forward", rf="under_viaduct", length_m=75, sf=1),
            self._mk_link(24, 28, 23, "", [(121.48536, 24.99690), (121.48536, 24.99622)], ow="forward", rf="interchange_ramp", ramp=1, length_m=75, sf=1),
            self._mk_link(25, 29, 24, "中正路", [(121.48545, 24.99550), (121.48545, 24.99622)], ow="forward", rf="under_viaduct", length_m=75, sf=1),
            self._mk_link(26, 24, 30, "中正路", [(121.48545, 24.99622), (121.48545, 24.99690)], ow="forward", rf="under_viaduct", length_m=75),
            self._mk_link(27, 24, 23, "連城路", [(121.48545, 24.99622), (121.48536, 24.99622)], ow="forward", length_m=9, sf=1),
            self._mk_link(28, 23, 22, "連城路", [(121.48536, 24.99622), (121.48524, 24.99622)], ow="forward", length_m=12, sf=1),
            self._mk_link(29, 22, 21, "連城路", [(121.48524, 24.99622), (121.48514, 24.99622)], ow="forward", length_m=10, sf=1),
            # Site C (negative: named alley at middle node 42)
            self._mk_link(41, 45, 41, "大道", [(121.49000, 25.01070), (121.49000, 25.01000)], ow="forward", length_m=77, sf=1),
            self._mk_link(42, 41, 44, "大道", [(121.49000, 25.01000), (121.49000, 25.00930)], ow="forward", length_m=77),
            self._mk_link(43, 47, 43, "大道", [(121.49032, 25.00930), (121.49032, 25.01000)], ow="forward", length_m=77, sf=1),
            self._mk_link(44, 43, 48, "大道", [(121.49032, 25.01000), (121.49032, 25.01070)], ow="forward", length_m=77),
            self._mk_link(45, 41, 42, "橫街", [(121.49000, 25.01000), (121.49016, 25.01000)], ow="both", length_m=16),
            self._mk_link(46, 42, 43, "橫街", [(121.49016, 25.01000), (121.49032, 25.01000)], ow="both", length_m=16),
            self._mk_link(47, 42, 46, "橫街11巷", [(121.49016, 25.01000), (121.49016, 25.01070)], ow="both", rc="local", length_m=77),
            # Site D (negative: freeway link at middle node 52)
            self._mk_link(51, 55, 51, "聯絡道", [(121.49500, 25.01570), (121.49500, 25.01500)], ow="forward", length_m=77, sf=1),
            self._mk_link(52, 51, 54, "聯絡道", [(121.49500, 25.01500), (121.49500, 25.01430)], ow="forward", length_m=77),
            self._mk_link(53, 57, 53, "聯絡道", [(121.49530, 25.01430), (121.49530, 25.01500)], ow="forward", length_m=77, sf=1),
            self._mk_link(54, 53, 58, "聯絡道", [(121.49530, 25.01500), (121.49530, 25.01570)], ow="forward", length_m=77),
            self._mk_link(55, 51, 52, "次要路", [(121.49500, 25.01500), (121.49515, 25.01500)], ow="both", length_m=15),
            self._mk_link(56, 52, 53, "次要路", [(121.49515, 25.01500), (121.49530, 25.01500)], ow="both", length_m=15),
            self._mk_link(57, 52, 56, "國道聯絡線", [(121.49515, 25.01500), (121.49515, 25.01570)], ow="forward", rc="freeway", length_m=77),
        ]
        groups, _ = bom.build_junction_groups(nodes, links, updated_at="2027-01-01")
        node_sets = {g["node_ids"] for g in groups}
        # Strict nationwide hardlines: UNDER_VIADUCT_SEPARATE_M=26, TWO_SIGNAL_SEPARATE_M=28 ->
        # Site A (32m double-signaled two-way 民樂路) stays unmerged without override, while Site B (31m one-way chain without
        # opposing external signal in this synthetic fixture) still clusters.
        self.assertEqual(node_sets, {"21,22,23,24"}, f"Unexpected groups at strict 26/28m guard: {groups}")

    def test_wide_under_viaduct_crossings_cluster_only_beneath_overhead_viaduct(self):
        # Strict nationwide hardline UNDER_VIADUCT_SEPARATE_M = 26m / TWO_SIGNAL_SEPARATE_M = 28m:
        # - Site A (55m under 建國快速道路): MUST stay unmerged
        # - Site B (55m without overhead viaduct): MUST stay unmerged
        # - Site C (30m narrow under-viaduct without override): MUST stay unmerged automatically,
        #   and ONLY merge when explicitly listed in custom_overrides.json!
        import json
        import tempfile
        nodes = {
            # Site A: 市民大道 x 建國南路 (55m E-W under 建國快速道路)
            1: self._mk_node(121.53636, 25.04478),  # West SB
            2: self._mk_node(121.53691, 25.04478),  # East NB (~55.5m)
            3: self._mk_node(121.53636, 25.04420),
            4: self._mk_node(121.53636, 25.04530),
            5: self._mk_node(121.53691, 25.04420),
            6: self._mk_node(121.53691, 25.04530),
            7: self._mk_node(121.53663, 25.04400),  # Overhead viaduct south
            8: self._mk_node(121.53663, 25.04550),  # Overhead viaduct north
            # Site B: 55m wide gap with NO overhead viaduct (negative control)
            21: self._mk_node(121.54500, 25.04478),
            22: self._mk_node(121.54555, 25.04478),
            23: self._mk_node(121.54500, 25.04420),
            24: self._mk_node(121.54500, 25.04530),
            25: self._mk_node(121.54555, 25.04420),
            26: self._mk_node(121.54555, 25.04530),
            # Site C: 30m narrow under-viaduct (台64線 under 景平路 x 安平路 style)
            31: self._mk_node(121.50886, 24.99290),
            32: self._mk_node(121.50886, 24.99317),  # ~30m N-S
            33: self._mk_node(121.50820, 24.99290),
            34: self._mk_node(121.50950, 24.99290),
            35: self._mk_node(121.50820, 24.99317),
            36: self._mk_node(121.50950, 24.99317),
            37: self._mk_node(121.50820, 24.99303),
            38: self._mk_node(121.50950, 24.99303),
        }
        links = [
            # Site A surface + overhead viaduct (55m -> MUST stay unmerged)
            self._mk_link(1, 4, 1, "建國南路一段", [(121.53636, 25.04530), (121.53636, 25.04478)], ow="forward", rf="under_viaduct", length_m=58, sf=1),
            self._mk_link(2, 1, 3, "建國南路一段", [(121.53636, 25.04478), (121.53636, 25.04420)], ow="forward", rf="under_viaduct", length_m=64),
            self._mk_link(3, 5, 2, "建國南路一段", [(121.53691, 25.04420), (121.53691, 25.04478)], ow="forward", rf="under_viaduct", length_m=64, sf=1),
            self._mk_link(4, 2, 6, "建國南路一段", [(121.53691, 25.04478), (121.53691, 25.04530)], ow="forward", rf="under_viaduct", length_m=58),
            self._mk_link(5, 1, 2, "市民大道三段", [(121.53636, 25.04478), (121.53691, 25.04478)], ow="both", rf="fast_lane", length_m=55, sf=1, sb=1),
            self._mk_link(6, 7, 8, "建國快速道路", [(121.53663, 25.04400), (121.53663, 25.04550)], ow="forward", rc="expressway", rf="expressway_viaduct", elev=1, length_m=166),
            # Site B negative control (no overhead viaduct -> MUST stay unmerged)
            self._mk_link(21, 24, 21, "普通大道", [(121.54500, 25.04530), (121.54500, 25.04478)], ow="forward", length_m=58, sf=1),
            self._mk_link(22, 21, 23, "普通大道", [(121.54500, 25.04478), (121.54500, 25.04420)], ow="forward", length_m=64),
            self._mk_link(23, 25, 22, "普通大道", [(121.54555, 25.04420), (121.54555, 25.04478)], ow="forward", length_m=64, sf=1),
            self._mk_link(24, 22, 26, "普通大道", [(121.54555, 25.04478), (121.54555, 25.04530)], ow="forward", length_m=58),
            self._mk_link(25, 21, 22, "橫街", [(121.54500, 25.04478), (121.54555, 25.04478)], ow="both", length_m=55, sf=1, sb=1),
            # Site C narrow single-deck viaduct (30m -> MUST merge!)
            self._mk_link(31, 33, 31, "景平路", [(121.50820, 24.99290), (121.50886, 24.99290)], ow="forward", rf="under_viaduct", length_m=66, sf=1),
            self._mk_link(32, 31, 34, "景平路", [(121.50886, 24.99290), (121.50950, 24.99290)], ow="forward", rf="under_viaduct", length_m=64),
            self._mk_link(33, 36, 32, "景平路", [(121.50950, 24.99317), (121.50886, 24.99317)], ow="forward", rf="under_viaduct", length_m=64, sf=1),
            self._mk_link(34, 32, 35, "景平路", [(121.50886, 24.99317), (121.50820, 24.99317)], ow="forward", rf="under_viaduct", length_m=66),
            self._mk_link(35, 31, 32, "安平路", [(121.50886, 24.99290), (121.50886, 24.99317)], ow="both", length_m=30, sf=1, sb=1),
            self._mk_link(36, 37, 38, "台64線", [(121.50820, 24.99303), (121.50950, 24.99303)], ow="forward", rc="expressway", rf="expressway_viaduct", elev=1, length_m=130),
        ]
        groups, _ = bom.build_junction_groups(nodes, links, updated_at="2027-01-01")
        node_sets = {g["node_ids"] for g in groups}
        self.assertEqual(node_sets, set(), f"Expected strict 26m under-viaduct guard to keep A, B, and C unmerged without override, got {groups}")
        # Explicit override MUST merge verified single-signal narrow crossing Site C (31,32) only
        cfg = {
            "junction_groups": [{
                "id": "jg_test_narrow_t64", "enabled": True, "action": "group",
                "name": "景平路 × 安平路",
                "node_anchors": [
                    {"lat": 24.99290, "lon": 121.50886, "node_id_hint": 31},
                    {"lat": 24.99317, "lon": 121.50886, "node_id_hint": 32},
                ],
                "radius_m": 12.0,
            }]
        }
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(cfg, tf, ensure_ascii=False)
            ov = tf.name
        try:
            g_after, ov_st, _ = bom.apply_junction_group_overrides(ov, nodes, links, groups, updated_at="2027-01-01")
            self.assertEqual(ov_st["grouped"], 1)
            self.assertEqual({g["node_ids"] for g in g_after}, {"31,32"})
            self.assertEqual(g_after[0]["internal_link_ids"], "35")
            self.assertEqual(g_after[0]["source"], "custom_override")
        finally:
            os.remove(ov)

    def test_v44_name_backfilled_perp_median_opening_clusters(self):
        # After v44 name backfill, short median openings carry the parent boulevard name.
        # Perpendicular openings (<=26m 1-hop) MUST cluster, while longitudinal same-name links MUST NOT chain.
        nodes = {
            1: self._mk_node(121.5000, 25.00000),
            2: self._mk_node(121.5000, 25.00010),  # 11m perpendicular median opening
            3: self._mk_node(121.4992, 25.00000),
            4: self._mk_node(121.5008, 25.00000),
            5: self._mk_node(121.4992, 25.00010),
            6: self._mk_node(121.5008, 25.00010),
            # Negative control: longitudinal 12m segment along the same divided road MUST NOT chain
            11: self._mk_node(121.5050, 25.00000),
            12: self._mk_node(121.50512, 25.00000),
            13: self._mk_node(121.5042, 25.00000),
            14: self._mk_node(121.5058, 25.00000),
        }
        links = [
            self._mk_link(1, 3, 1, "中豐路二段", [(121.4992, 25.00000), (121.5000, 25.00000)], ow="forward", length_m=80),
            self._mk_link(2, 1, 4, "中豐路二段", [(121.5000, 25.00000), (121.5008, 25.00000)], ow="forward", length_m=80),
            self._mk_link(3, 6, 2, "中豐路二段", [(121.5008, 25.00010), (121.5000, 25.00010)], ow="forward", length_m=80),
            self._mk_link(4, 2, 5, "中豐路二段", [(121.5000, 25.00010), (121.4992, 25.00010)], ow="forward", length_m=80),
            self._mk_link(5, 1, 2, "中豐路二段", [(121.5000, 25.00000), (121.5000, 25.00010)], ow="both", length_m=11),
            # Longitudinal negative control
            self._mk_link(11, 13, 11, "中豐路二段", [(121.5042, 25.00000), (121.5050, 25.00000)], ow="forward", length_m=80),
            self._mk_link(12, 11, 12, "中豐路二段", [(121.5050, 25.00000), (121.50512, 25.00000)], ow="forward", length_m=12),
            self._mk_link(13, 12, 14, "中豐路二段", [(121.50512, 25.00000), (121.5058, 25.00000)], ow="forward", length_m=68),
        ]
        # Default (ENABLE_PERP_SAME_BASE_MEDIAN=False) preserves v46 behavior (no same-base match)
        self.assertFalse(bom.ENABLE_PERP_SAME_BASE_MEDIAN)
        groups_default, _ = bom.build_junction_groups(nodes, links, updated_at="2027-01-01")
        self.assertEqual({g["node_ids"] for g in groups_default}, set(), f"Default flag off should match v46: {groups_default}")
        # Opt-in (enable_perp_same_base=True): perpendicular median opening clusters; longitudinal link does not chain
        groups_on, _ = bom.build_junction_groups(nodes, links, updated_at="2027-01-01", enable_perp_same_base=True)
        self.assertEqual({g["node_ids"] for g in groups_on}, {"1,2"}, f"Unexpected groups when enabled: {groups_on}")

    def test_oblique_crossing_and_solid_median_signal_pairing_with_antichaining(self):
        # 1) Oblique 35° crossing (17m) + staggered 3rd signal (15m across solid median) -> single 3-node group {1,2,3}
        # 2) Solid-median unconnected opposite-carriageway signal pair (10m apart) -> single 2-node group {11,12}
        # 3) Negative: two separate complete intersections 18m apart MUST NOT chain via Condition E!
        # 4) Negative: non-signalized solid-median opposite nodes MUST NOT pair via Condition E!
        nodes = {
            # Site 1: oblique crossing 1 (WB) -- 2 (EB) at ~35°, plus staggered WB signal 3 (15m NE of 2)
            1: self._mk_node(121.47091, 25.00673),
            2: self._mk_node(121.47100, 25.00661),
            3: self._mk_node(121.47114, 25.00667),
            4: self._mk_node(121.47020, 25.00695),
            5: self._mk_node(121.47180, 25.00650),
            6: self._mk_node(121.47020, 25.00685),
            7: self._mk_node(121.47180, 25.00640),
            # Site 2: solid-median signal pair 11 (WB) & 12 (EB), 10m apart, NO link between them
            11: self._mk_node(121.47012, 25.00698),
            12: self._mk_node(121.47004, 25.00693),
            13: self._mk_node(121.46950, 25.00718),
            14: self._mk_node(121.46950, 25.00710),
            15: self._mk_node(121.47050, 25.00686),
            16: self._mk_node(121.47050, 25.00679),
            # Site 3 (anti-chaining): two separate complete intersections {21,22} at x=0 and {23,24} at x=18m (median=10m)
            21: self._mk_node(121.48000, 25.01010),
            22: self._mk_node(121.48000, 25.01000),
            23: self._mk_node(121.48018, 25.01010),
            24: self._mk_node(121.48018, 25.01000),
            25: self._mk_node(121.47930, 25.01010),
            26: self._mk_node(121.48080, 25.01010),
            27: self._mk_node(121.47930, 25.01000),
            28: self._mk_node(121.48080, 25.01000),
            # Site 4 (negative: unsignaled solid median pair 31 & 32)
            31: self._mk_node(121.49000, 25.02010),
            32: self._mk_node(121.49000, 25.02000),
            33: self._mk_node(121.48930, 25.02010),
            34: self._mk_node(121.49070, 25.02010),
            35: self._mk_node(121.48930, 25.02000),
            36: self._mk_node(121.49070, 25.02000),
        }
        links = [
            # Site 1
            self._mk_link(1, 5, 3, "民族路", [(121.47180, 25.00650), (121.47114, 25.00667)], ow="forward", length_m=70, sf=1),
            self._mk_link(2, 3, 1, "民族路", [(121.47114, 25.00667), (121.47091, 25.00673)], ow="forward", length_m=24, sf=1),
            self._mk_link(3, 1, 4, "民族路", [(121.47091, 25.00673), (121.47020, 25.00695)], ow="forward", length_m=76),
            self._mk_link(4, 6, 2, "民族路", [(121.47020, 25.00685), (121.47100, 25.00661)], ow="forward", length_m=85, sf=1),
            self._mk_link(5, 2, 7, "民族路", [(121.47100, 25.00661), (121.47180, 25.00640)], ow="forward", length_m=85),
            self._mk_link(6, 1, 2, "民族路273巷", [(121.47091, 25.00673), (121.47100, 25.00661)], ow="backward", rc="lane", length_m=17, sf=1, sb=1),
            # Site 2 (no link between 11 and 12!)
            self._mk_link(11, 15, 11, "民族路", [(121.47050, 25.00686), (121.47012, 25.00698)], ow="forward", length_m=41, sf=1),
            self._mk_link(12, 11, 13, "民族路", [(121.47012, 25.00698), (121.46950, 25.00718)], ow="forward", length_m=66),
            self._mk_link(13, 14, 12, "民族路", [(121.46950, 25.00710), (121.47004, 25.00693)], ow="forward", length_m=58, sf=1),
            self._mk_link(14, 12, 16, "民族路", [(121.47004, 25.00693), (121.47050, 25.00679)], ow="forward", length_m=49),
            # Site 3 (two separate complete intersections 18m apart)
            self._mk_link(21, 26, 23, "光復路", [(121.48080, 25.01010), (121.48018, 25.01010)], ow="forward", length_m=62, sf=1),
            self._mk_link(22, 23, 21, "光復路", [(121.48018, 25.01010), (121.48000, 25.01010)], ow="forward", length_m=18, sf=1),
            self._mk_link(23, 21, 25, "光復路", [(121.48000, 25.01010), (121.47930, 25.01010)], ow="forward", length_m=70),
            self._mk_link(24, 27, 22, "光復路", [(121.47930, 25.01000), (121.48000, 25.01000)], ow="forward", length_m=70, sf=1),
            self._mk_link(25, 22, 24, "光復路", [(121.48000, 25.01000), (121.48018, 25.01000)], ow="forward", length_m=18, sf=1),
            self._mk_link(26, 24, 28, "光復路", [(121.48018, 25.01000), (121.48080, 25.01000)], ow="forward", length_m=62),
            self._mk_link(27, 21, 22, "橫街甲", [(121.48000, 25.01010), (121.48000, 25.01000)], ow="both", length_m=11, sf=1, sb=1),
            self._mk_link(28, 23, 24, "橫街乙", [(121.48018, 25.01010), (121.48018, 25.01000)], ow="both", length_m=11, sf=1, sb=1),
            # Site 4 (unsignaled solid median)
            self._mk_link(31, 34, 31, "無號誌大道", [(121.49070, 25.02010), (121.49000, 25.02010)], ow="forward", length_m=70),
            self._mk_link(32, 31, 33, "無號誌大道", [(121.49000, 25.02010), (121.48930, 25.02010)], ow="forward", length_m=70),
            self._mk_link(33, 35, 32, "無號誌大道", [(121.48930, 25.02000), (121.49000, 25.02000)], ow="forward", length_m=70),
            self._mk_link(34, 32, 36, "無號誌大道", [(121.49000, 25.02000), (121.49070, 25.02000)], ow="forward", length_m=70),
        ]
        groups, _ = bom.build_junction_groups(nodes, links, updated_at="2026-12-28")
        node_sets = {g["node_ids"] for g in groups}
        self.assertEqual(node_sets, {"1,2,3", "11,12", "21,22", "23,24"}, f"Unexpected groups: {groups}")


class TestTRMigrationGuardsTR28908(unittest.TestCase):
    """Regression suite for TR#28908 four-layer root cause fix in build_osm_master.py."""

    def _mk_osm_link(self, lid, u, v, name, coords, ow="both", rc="major_road", rf="normal", ref="", length_m=None):
        pts97 = [bom.wgs84_to_twd97(lon, lat) for lon, lat in coords]
        if length_m is None:
            length_m = int(round(sum(
                ((pts97[i + 1][0] - pts97[i][0]) ** 2 + (pts97[i + 1][1] - pts97[i][1]) ** 2) ** 0.5
                for i in range(len(pts97) - 1)
            )))
        return {
            "link_id": lid, "from_node": u, "to_node": v,
            "name": name, "name_norm": bom.norm_road_name(name),
            "route_ref": ref, "road_class": rc, "road_form": rf,
            "oneway": ow, "length_m": max(1, length_m),
            "speed_fwd_kmh": 50, "speed_bwd_kmh": 50,
            "allow_car": 1, "allow_bigbike": 1, "allow_scooter": 1,
            "is_elevated": 0, "is_tunnel": 0, "is_ramp": 0,
            "signal_fwd": 0, "signal_bwd": 0, "freeway_connected": 0,
            "coords": coords, "pts97": pts97,
        }

    def test_tr_names_conflict_rules(self):
        # Empty / exact / carriageway suffix stripping
        self.assertFalse(bom._tr_names_conflict("", "景平路"))
        self.assertFalse(bom._tr_names_conflict("景平路", ""))
        self.assertFalse(bom._tr_names_conflict("景平路", "景平路"))
        self.assertFalse(bom._tr_names_conflict("景平路慢車道", "景平路"))
        self.assertFalse(bom._tr_names_conflict("市民大道高架", "市民大道平面"))
        self.assertFalse(bom._tr_names_conflict("永福橋", "永福橋機車道"))
        self.assertFalse(bom._tr_names_conflict("景平路橋下", "景平路快車道"))
        # Preserves lane/alley numbers strictly
        self.assertTrue(bom._tr_names_conflict("中興路405巷", "中興路419巷"))
        self.assertTrue(bom._tr_names_conflict("景平路", "景平路221巷"))
        self.assertTrue(bom._tr_names_conflict("中豐路南勢二段355巷", "中豐路南勢二段369巷"))
        self.assertFalse(bom._tr_names_conflict("355巷", "中豐路南勢二段355巷"))
        # Distinct roads must conflict unless route_ref matches
        self.assertTrue(bom._tr_names_conflict("景新街", "景平路", "市道111線", "市道106線"))
        self.assertFalse(bom._tr_names_conflict("台1線", "忠孝西路一段", "", "台1線"))
        self.assertFalse(bom._tr_names_conflict("中正路", "中華路", "台3線", "台3線"))
        self.assertFalse(bom._tr_names_conflict("景新街", "景新街", "縣道111線", "市道111線"))
        # Lane/alley mismatch is NEVER waived by route_ref
        self.assertTrue(bom._tr_names_conflict("中興路405巷", "中興路419巷", "市道113線", "市道113線"))

    def test_tr_leg_side_mismatch_connector_and_general(self):
        # TR#28908 approach (-1082407 north connector vs -423624 south alley): MUST reject!
        leg_piv = bom.wgs84_to_twd97(121.510368, 24.992791)
        leg_pts = [leg_piv, bom.wgs84_to_twd97(121.510348, 24.992682)]
        l_mid, l_iu, l_iv, _ = bom._poly_mid_and_inners(leg_pts)
        osm_pts = [
            bom.wgs84_to_twd97(121.510411, 24.99268),
            bom.wgs84_to_twd97(121.510379, 24.992477),
            bom.wgs84_to_twd97(121.510083, 24.992203),
        ]
        o_mid, o_iu, o_iv, o_len = bom._poly_mid_and_inners(osm_pts)
        self.assertTrue(bom._tr_leg_side_mismatch(
            l_mid, o_mid, leg_piv, osm_pts[0], 8.3, True,
            leg_form="junction_connector", osm_form="normal", osm_len_m=o_len,
            leg_inner=l_iu, osm_inner=o_iu,
        ))
        # TR#28904 exit leg (-1082415 34m connector vs -533440 62m normal, same side NW): MUST allow!
        e_piv_leg = bom.wgs84_to_twd97(121.510665, 24.992645)
        e_leg_pts = [e_piv_leg, bom.wgs84_to_twd97(121.510368, 24.992791)]
        el_mid, el_iu, el_iv, _ = bom._poly_mid_and_inners(e_leg_pts)
        e_osm_pts = [
            bom.wgs84_to_twd97(121.510586, 24.992656),
            bom.wgs84_to_twd97(121.510097, 24.992995),
        ]
        eo_mid, eo_iu, eo_iv, eo_len = bom._poly_mid_and_inners(e_osm_pts)
        e_brg = bom.bearing_deg(e_osm_pts[0][0], e_osm_pts[0][1], e_osm_pts[1][0], e_osm_pts[1][1])
        self.assertFalse(bom._tr_leg_side_mismatch(
            el_mid, eo_mid, e_piv_leg, e_osm_pts[0], e_brg, False,
            leg_form="junction_connector", osm_form="normal", osm_len_m=eo_len,
            leg_inner=el_iu, osm_inner=eo_iu,
        ))
        # General opposite-side guard: proj < -4.0, pivot_dist >= 8.0, mid_dist >= 18.0
        self.assertTrue(bom._tr_leg_side_mismatch(
            (0.0, 10.0), (0.0, -15.0), (0.0, 9.0), (0.0, 0.0), 0.0, True,
            leg_form="normal", osm_form="normal", osm_len_m=30.0,
        ))
        # Same-side with slight jitter MUST pass
        self.assertFalse(bom._tr_leg_side_mismatch(
            (1.0, -10.0), (0.0, -12.0), (0.0, -2.0), (0.0, 0.0), 0.0, True,
            leg_form="normal", osm_form="normal", osm_len_m=24.0,
        ))

    def test_colocated_alias_exemption_thresholds(self):
        osm_pts = [(0.0, 0.0), (0.0, 50.0)]
        self.assertTrue(bom._tr_is_colocated_alias_ok(9.5, 14.0, (5.5, 20.0), osm_pts))
        self.assertFalse(bom._tr_is_colocated_alias_ok(10.5, 14.0, (5.5, 20.0), osm_pts))
        self.assertFalse(bom._tr_is_colocated_alias_ok(9.5, 16.0, (5.5, 20.0), osm_pts))
        self.assertFalse(bom._tr_is_colocated_alias_ok(9.5, 14.0, (6.5, 20.0), osm_pts))

    def test_gate1_variants_highway_aliases_bridge_and_v31_curved_lane(self):
        # CJK variants and 之 <-> -
        self.assertFalse(bom._tr_names_conflict("恆公路", "恒公路"))
        self.assertFalse(bom._tr_names_conflict("鹽埕街", "塩埕街"))
        self.assertFalse(bom._tr_names_conflict("中山路73之6巷", "中山路73-6巷"))
        self.assertTrue(bom._tr_names_conflict("中山路73之6巷", "中山路73-7巷"))
        # Highway suffix normalization (公路 <-> 路)
        self.assertFalse(bom._tr_names_conflict("尖豐公路", "尖豐路"))
        self.assertFalse(bom._tr_names_conflict("中豐公路", "中豐路"))
        self.assertFalse(bom._tr_names_conflict("淡金公路", "淡金路"))
        # Highway code alias requires tight geometry (dist <= 12m, err <= 15 deg)
        self.assertFalse(bom._tr_names_conflict("台17線", "臨港路二段", dist_m=8.0, angle_diff=10.0))
        self.assertTrue(bom._tr_names_conflict("台17線", "臨港路二段", dist_m=15.0, angle_diff=10.0))
        # Bridge / directional / road-street switch (dist <= 12m, err <= 15 deg)
        self.assertFalse(bom._tr_names_conflict("德民橋", "右昌街", dist_m=7.0, angle_diff=8.0, leg_form="bridge", osm_form="normal"))
        self.assertFalse(bom._tr_names_conflict("愛國東路", "愛國西路", dist_m=9.2, angle_diff=5.0))
        self.assertFalse(bom._tr_names_conflict("民生一路", "民生二路", dist_m=9.5, angle_diff=6.0))
        self.assertFalse(bom._tr_names_conflict("上林路", "上林街", dist_m=6.0, angle_diff=4.0))
        self.assertFalse(bom._tr_names_conflict("民安路", "民安街", dist_m=6.0, angle_diff=4.0))
        # Collinear 10m connector -> 35m OSM normal link & tiny -0.1m jitter MUST pass
        self.assertFalse(bom._tr_leg_side_mismatch(
            (0.0, -5.0), (0.0, -17.5), (0.0, 0.0), (0.0, 0.0), 0.0, True,
            leg_form="junction_connector", osm_form="normal", osm_len_m=35.0,
            leg_inner=(0.0, -5.0), osm_inner=(0.0, -5.0),
        ))
        self.assertFalse(bom._tr_leg_side_mismatch(
            (0.0, 0.1), (0.0, -10.0), (0.0, 0.2), (0.0, 0.0), 0.0, True,
            leg_form="junction_connector", osm_form="normal", osm_len_m=20.0,
            leg_inner=(0.0, -2.0), osm_inner=(0.0, -2.0),
        ))
        # ShioriMaster quirk: provincial highways 台1..台99 were encoded as 市道1..市道99
        self.assertFalse(bom._tr_names_conflict("台19線", "中山路", "市道19線", "台19線"))
        self.assertFalse(bom._tr_names_conflict("麻善公路", "進學路", "市道19甲線", "台19甲線"))
        self.assertFalse(bom._tr_names_conflict("內山公路", "南部橫貫公路", "台3線", "市道3線"))
        self.assertTrue(bom._tr_names_conflict("景新街", "景平路", "市道111線", "市道106線"))
        # v31 curved side lane regression (TR#44529: +17556,-633539 vs ORIG#645243 left turn!)
        l_633539 = [(120.295352, 22.7975), (120.295108, 22.797441), (120.29512, 22.797216), (120.295426, 22.797196)]
        p_in = bom.wgs84_to_twd97(*l_633539[0])
        p1 = bom.wgs84_to_twd97(*l_633539[1])
        p2 = bom.wgs84_to_twd97(*l_633539[2])
        p_out = bom.wgs84_to_twd97(*l_633539[3])
        bd = bom.bearing_deg(p_in[0], p_in[1], p1[0], p1[1])   # ~255 deg (westbound at start)
        ba = bom.bearing_deg(p2[0], p2[1], p_out[0], p_out[1]) # ~94 deg (eastbound at end)
        dep_bwd = bom._match_dir_link_bearing(bd, ba, is_fwd=False, is_out=True)
        self.assertGreater(bom.angle_diff_deg(90.0, dep_bwd), 150.0, "Outgoing -633539 departs west, NOT east!")
        self.assertFalse(bom._v31_turn_consistent(-79.0, 169.0, dep_bwd), "Left-turn ORIG#645243 MUST NOT match right-turn -633539!")

    def _build_legacy_fixture_db(self, db_path, road_links_rows, tr_rows):
        import sqlite3
        con = sqlite3.connect(db_path)
        con.execute(
            "CREATE TABLE road_links (link_id INTEGER PRIMARY KEY, from_node INTEGER, to_node INTEGER, "
            "name TEXT, route_ref TEXT, road_class TEXT, road_form TEXT, oneway TEXT, "
            "speed_fwd_kmh INTEGER, speed_bwd_kmh INTEGER, allow_car INTEGER, allow_bigbike INTEGER, allow_scooter INTEGER, "
            "is_ramp INTEGER, is_elevated INTEGER, is_tunnel INTEGER, signal_fwd INTEGER, signal_bwd INTEGER, "
            "height_limit_m REAL, traffic_tracked_fwd INTEGER, traffic_tracked_bwd INTEGER, "
            "traffic_region_tier INTEGER, traffic_profile_slot INTEGER, length_m INTEGER, geom BLOB)"
        )
        con.execute("CREATE TABLE turn_restrictions (restriction_id INTEGER PRIMARY KEY, rule_type TEXT, link_path TEXT, applies_car INTEGER, applies_bigbike INTEGER, applies_scooter INTEGER, days TEXT, time_window_ids TEXT)")
        con.execute("CREATE TABLE time_windows (window_id INTEGER PRIMARY KEY, date_from TEXT, date_to TEXT, time_from TEXT, time_to TEXT)")
        con.execute("INSERT INTO time_windows VALUES (26, '01-01', '12-31', '00:00', '24:00')")
        con.execute("CREATE TABLE scooter_two_stage_turns (id INTEGER PRIMARY KEY, link_id INTEGER, direction TEXT, source TEXT)")
        con.execute("CREATE TABLE road_mileage_markers (id INTEGER PRIMARY KEY, link_id INTEGER, offset_m REAL, km_marker INTEGER)")
        con.execute("CREATE TABLE highway_facilities (facility_id INTEGER PRIMARY KEY, link_id INTEGER, direction TEXT, name TEXT, facility_code TEXT, geom BLOB)")
        con.execute("CREATE TABLE wildlife_zones (zone_id INTEGER PRIMARY KEY, link_id INTEGER, direction TEXT, offset_m REAL, geom BLOB)")
        con.execute("CREATE TABLE traffic_time_overrides (id INTEGER PRIMARY KEY, link_id INTEGER, direction TEXT, speed_kmh INTEGER, date_from TEXT, date_to TEXT, time_from TEXT, time_to TEXT, days TEXT, extra_day_flags INTEGER)")
        con.execute("CREATE TABLE open_shoulders (zone_id INTEGER PRIMARY KEY, speed_limit_kmh INTEGER, length_m REAL, link_path TEXT, schedules TEXT)")
        con.execute("CREATE TABLE signposts (signpost_id INTEGER PRIMARY KEY, link_path TEXT, exit_label TEXT, destination_text TEXT, board_style TEXT, is_secondary INTEGER, source TEXT)")
        con.execute("CREATE TABLE junction_views (view_id INTEGER PRIMARY KEY, view_kind TEXT, link_ids TEXT, image_key TEXT, night_image_key TEXT, source TEXT)")
        con.execute("CREATE TABLE lane_connections (id INTEGER PRIMARY KEY, from_link_id INTEGER, first_lane INTEGER, lane_count INTEGER, lane_arrows TEXT, to_link_ids TEXT, source TEXT)")
        con.execute("CREATE TABLE enforcement_cameras (camera_id INTEGER PRIMARY KEY, camera_type TEXT, link_id INTEGER, direction TEXT, offset_m INTEGER, speed_limit_kmh INTEGER, section_length_m INTEGER, paired_camera_id INTEGER, heading_deg REAL, road_name TEXT, enforcement_tags TEXT, enforcement_label TEXT, source TEXT, updated_at TEXT, geom BLOB)")
        con.execute("CREATE TABLE section_corridors (start_camera_id INTEGER PRIMARY KEY, speed_limit_kmh INTEGER, length_m INTEGER, geom BLOB)")
        con.execute("CREATE TABLE cctv_stations (cctv_id INTEGER PRIMARY KEY, name TEXT, stream_id TEXT, mileage_m INTEGER, is_exit INTEGER, source TEXT, geom BLOB)")
        con.executemany(
            "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            road_links_rows,
        )
        con.executemany("INSERT INTO turn_restrictions VALUES (?,?,?,?,?,?,?,?)", tr_rows)
        con.commit()
        con.close()

    def _wkb_ls(self, coords):
        import struct
        buf = bytearray(struct.pack("<BII", 1, 2, len(coords)))
        for lon, lat in coords:
            buf.extend(struct.pack("<dd", lon, lat))
        return bytes(buf)

    def test_tr28908_blocked_while_tr28904_passes_end_to_end(self):
        import tempfile
        # Exact geometry from ShioriOsmMaster_v37.gpkg & ShioriMaster.gpkg around 景平路221巷 × 景平路 × 景新街
        links = [
            self._mk_osm_link(0, 6298, 6299, "景平路", [(121.509877, 24.992736), (121.510411, 24.99268)], ow="forward", rc="major_road", rf="under_viaduct", ref="市道106線"),
            self._mk_osm_link(1, 6299, 6300, "景平路", [(121.510411, 24.99268), (121.510586, 24.992656)], ow="forward", rc="major_road", rf="under_viaduct", ref="市道106線"),
            self._mk_osm_link(2, 6299, 399840, "景平路221巷", [(121.510411, 24.99268), (121.510379, 24.992477), (121.510083, 24.992203)], ow="both", rc="lane", rf="normal"),
            self._mk_osm_link(3, 226632, 6300, "景新街", [(121.510097, 24.992995), (121.510586, 24.992656)], ow="both", rc="major_road", rf="normal", ref="市道111線"),
        ]
        adj = {n: [] for n in (6298, 6299, 6300, 399840, 226632)}
        for l in links:
            if l["oneway"] in ("both", "forward"):
                adj[l["from_node"]].append((l["link_id"], True, l["to_node"], float(l["length_m"])))
            if l["oneway"] in ("both", "backward"):
                adj[l["to_node"]].append((l["link_id"], False, l["from_node"], float(l["length_m"])))
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)
        leg_rows = [
            (1082407, 871422, 871421, "景平路221巷", "", "alley", "junction_connector", "both", 40, 40, 1, 1, 1, 0, 0, 0, 0, 0, 0.0, 0, 0, 0, 0, 13, self._wkb_ls([(121.510368, 24.992791), (121.510348, 24.992682)])),
            (1082415, 871422, 871426, "景新街", "市道111線", "major_road", "junction_connector", "both", 50, 50, 1, 1, 1, 0, 0, 0, 0, 0, 0.0, 0, 0, 0, 0, 35, self._wkb_ls([(121.510368, 24.992791), (121.510665, 24.992645)])),
            (1082416, 871421, 871426, "景平路", "市道106線", "major_road", "junction_connector", "forward", 50, 50, 1, 1, 1, 0, 0, 0, 0, 0, 0.0, 0, 0, 0, 0, 32, self._wkb_ls([(121.510348, 24.992682), (121.510665, 24.992645)])),
        ]
        tr_rows = [
            (738748, "no_path", "-1082407,+1082415", 1, 1, 1, "all", "26"),  # MUST NOT transplant to -2,+1 (TR#28908)!
            (738742, "no_path", "+1082416,-1082415", 1, 1, 1, "all", "26"),  # MUST migrate to +1,-3 (TR#28904)!
        ]
        with tempfile.NamedTemporaryFile(suffix=".gpkg", delete=False) as tf:
            db_path = tf.name
        try:
            self._build_legacy_fixture_db(db_path, leg_rows, tr_rows)
            res = bom.migrate_from_legacy(db_path, links, adj, sidx, [], [], [], [(26, "01-01", "12-31", "00:00", "24:00")])
            paths = [r[1] for r in res["turn_restrictions"]]
            self.assertNotIn("-2,+1", paths, "ORIG#738748 MUST NOT transplant into TR#28908 (-423624,+5486)!")
            self.assertIn("+1,-3", paths, "ORIG#738742 MUST migrate normally as TR#28904 (+5486,-533440)!")
        finally:
            os.remove(db_path)

    def test_single_exit_sealed_guard(self):
        import tempfile
        # Alley link 0 (northbound -> node 2) meets one-way eastbound road link 1 (node 2 -> node 3) — ONLY 1 legal exit!
        # Legacy has TWO legal exits (1002 and 1003), so banning 1001->1002 does NOT seal legacy,
        # hence emitting a permanent [1,1,1] ban on +0,+1 MUST be rejected!
        links = [
            self._mk_osm_link(0, 1, 2, "測試巷", [(121.5000, 25.0000), (121.5000, 25.0005)], ow="both", rc="lane", rf="normal"),
            self._mk_osm_link(1, 2, 3, "單行大道", [(121.5000, 25.0005), (121.5006, 25.0005)], ow="forward", rc="major_road", rf="normal"),
        ]
        adj = {1: [(0, True, 2, 55.0)], 2: [(0, False, 1, 55.0), (1, True, 3, 60.0)], 3: []}
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)
        leg_rows = [
            (1001, 10, 20, "測試巷", "", "lane", "normal", "both", 30, 30, 1, 1, 1, 0, 0, 0, 0, 0, 0.0, 0, 0, 0, 0, 55, self._wkb_ls([(121.5000, 25.0000), (121.5000, 25.0005)])),
            (1002, 20, 30, "單行大道", "", "major_road", "normal", "forward", 50, 50, 1, 1, 1, 0, 0, 0, 0, 0, 0.0, 0, 0, 0, 0, 60, self._wkb_ls([(121.5000, 25.0005), (121.5006, 25.0005)])),
            (1003, 20, 40, "另一出口路", "", "major_road", "normal", "both", 40, 40, 1, 1, 1, 0, 0, 0, 0, 0, 0.0, 0, 0, 0, 0, 60, self._wkb_ls([(121.5000, 25.0005), (121.4994, 25.0005)])),
        ]
        tr_rows = [(9001, "no_path", "+1001,+1002", 1, 1, 1, "all", "26")]
        with tempfile.NamedTemporaryFile(suffix=".gpkg", delete=False) as tf:
            db1 = tf.name
        try:
            self._build_legacy_fixture_db(db1, leg_rows, tr_rows)
            res1 = bom.migrate_from_legacy(db1, links, adj, sidx, [], [], [], [(26, "01-01", "12-31", "00:00", "24:00")])
            self.assertNotIn("+0,+1", [r[1] for r in res1["turn_restrictions"]], "Single-exit [1,1,1] seal MUST be blocked when legacy has another exit!")
        finally:
            os.remove(db1)

        # Now legacy ALSO has only 1 legal exit (1002) and seals it -> allowed!
        with tempfile.NamedTemporaryFile(suffix=".gpkg", delete=False) as tf:
            db2 = tf.name
        try:
            self._build_legacy_fixture_db(db2, leg_rows[:2], tr_rows)
            res2 = bom.migrate_from_legacy(db2, links, adj, sidx, [], [], [], [(26, "01-01", "12-31", "00:00", "24:00")])
            self.assertIn("+0,+1", [r[1] for r in res2["turn_restrictions"]], "Single-exit [1,1,1] seal allowed when legacy itself seals all exits!")
        finally:
            os.remove(db2)


class TestDeg2SignalDedup(unittest.TestCase):
    """Regression suite for _dedup_stopline_deg2_signals (A1 ghost stopline/bridge-split signals)."""

    def _mk_link(
        self, lid, u, v, name="測試路", length_m=12, ow="forward",
        rc="major_road", rf="normal", elev=0, tun=0, rmp=0, sf=0, sb=0,
    ):
        return {
            "link_id": lid, "from_node": u, "to_node": v,
            "name": name, "route_ref": "", "road_class": rc, "road_form": rf,
            "oneway": ow, "length_m": length_m,
            "is_elevated": elev, "is_tunnel": tun, "is_ramp": rmp,
            "signal_fwd": sf, "signal_bwd": sb,
        }

    def test_positive_64169_bridge_split_and_2hop_cleared(self):
        # 1) Exact #64169 (景美溪橋) topology: 69123->69119 (bridge, elev=1, sf=1) -> 12m -> 69120 (deg=3, JG has_signal=1)
        links = [
            self._mk_link(64169, 69123, 69119, "景美溪橋", 268, ow="forward", rf="bridge", elev=1, sf=1),
            self._mk_link(64167, 69119, 69120, "市道106線", 12, ow="forward", rf="normal", elev=0, sf=1),
            self._mk_link(64191, 69120, 60832, "木柵路一段", 65, ow="forward", sf=1),
            self._mk_link(64209, 69120, 38255, "木柵路一段", 7, ow="both", sf=1, sb=1),
        ]
        jgs = [{"junction_id": 3916, "node_ids": "38255,69120", "has_signal": 1}]
        res = bom._dedup_stopline_deg2_signals(links, jgs, dry_run=False)
        self.assertTrue(res["summary"]["case_64169_included"])
        self.assertEqual(links[0]["signal_fwd"], 0, "#64169 ghost bridge-end signal MUST be cleared")
        self.assertEqual(links[1]["signal_fwd"], 1, "#64167 real junction signal MUST be preserved")

        # 2) 2-hop <= 35m collinear stopline -> deg=3 signaled junction -> MUST clear upstream
        links2 = [
            self._mk_link(1, 10, 11, "中正路", 80, ow="forward", sf=1),
            self._mk_link(2, 11, 12, "中正路", 15, ow="forward", sf=0),
            self._mk_link(3, 12, 13, "中正路", 15, ow="forward", sf=1),
            self._mk_link(4, 13, 14, "中正路", 60, ow="forward", sf=0),
            self._mk_link(5, 13, 15, "中山路", 50, ow="both", sf=0, sb=1),
        ]
        res2 = bom._dedup_stopline_deg2_signals(links2, [], dry_run=False)
        self.assertEqual(res2["summary"]["total_links_to_clear"], 1)
        self.assertEqual(links2[0]["signal_fwd"], 0)
        self.assertEqual(links2[2]["signal_fwd"], 1)

    def test_negative_redlines_never_cleared(self):
        # 1) B-class: downstream 12m deg=3 junction has NO signal -> MUST preserve
        links_b = [
            self._mk_link(10, 1, 2, "中正路", 50, ow="forward", sf=1),
            self._mk_link(11, 2, 3, "中正路", 12, ow="forward", sf=0),
            self._mk_link(12, 3, 4, "中正路", 50, ow="forward", sf=0),
            self._mk_link(13, 3, 5, "橫街", 50, ow="both", sf=0, sb=0),
        ]
        bom._dedup_stopline_deg2_signals(links_b, [], dry_run=False)
        self.assertEqual(links_b[0]["signal_fwd"], 1, "B-class stopline-only signal MUST be preserved")

        # 2) A2/C-class: downstream signal at 42m (> 35m) -> MUST preserve
        links_far = [
            self._mk_link(20, 1, 2, "中正路", 50, ow="forward", sf=1),
            self._mk_link(21, 2, 3, "中正路", 42, ow="forward", sf=1),
            self._mk_link(22, 3, 4, "中正路", 50, ow="forward", sf=0),
            self._mk_link(23, 3, 5, "橫街", 50, ow="both", sf=0, sb=1),
        ]
        bom._dedup_stopline_deg2_signals(links_far, [], dry_run=False)
        self.assertEqual(links_far[0]["signal_fwd"], 1, "Downstream signal > 35m MUST be preserved")

        # 3) Protected road types: tunnel, ramp, freeway, expressway, mountain_road, roundabout -> MUST preserve
        for idx, kwargs in enumerate([
            {"tun": 1}, {"rmp": 1}, {"rc": "freeway"}, {"rc": "expressway"},
            {"rf": "mountain_road"}, {"rf": "roundabout"},
        ]):
            lks = [
                self._mk_link(100 + idx, 1, 2, "保護路", 50, ow="forward", sf=1, **kwargs),
                self._mk_link(200 + idx, 2, 3, "保護路", 12, ow="forward", sf=1),
                self._mk_link(300 + idx, 3, 4, "保護路", 50, ow="forward", sf=0),
                self._mk_link(400 + idx, 3, 5, "橫街", 50, ow="both", sf=0, sb=1),
            ]
            bom._dedup_stopline_deg2_signals(lks, [], dry_run=False)
            self.assertEqual(lks[0]["signal_fwd"], 1, f"Protected link {kwargs} MUST be preserved")

        # 4) Opposite-direction signal only (signal_bwd at node 2 vs signal_fwd at node 3) -> MUST preserve
        links_opp = [
            self._mk_link(50, 1, 2, "雙向路", 50, ow="both", sf=1, sb=0),
            self._mk_link(51, 2, 3, "雙向路", 12, ow="both", sf=0, sb=1),
            self._mk_link(52, 3, 4, "雙向路", 50, ow="both", sf=0, sb=0),
            self._mk_link(53, 3, 5, "橫街", 50, ow="both", sf=0, sb=0),
        ]
        bom._dedup_stopline_deg2_signals(links_opp, [], dry_run=False)
        self.assertEqual(links_opp[0]["signal_fwd"], 1, "Opposite-direction-only downstream signal MUST be preserved")

        # 5) override_locked_lids -> MUST preserve
        links_lock = [
            self._mk_link(60, 1, 2, "鎖定路", 50, ow="forward", sf=1),
            self._mk_link(61, 2, 3, "鎖定路", 12, ow="forward", sf=1),
            self._mk_link(62, 3, 4, "鎖定路", 50, ow="forward", sf=0),
            self._mk_link(63, 3, 5, "橫街", 50, ow="both", sf=0, sb=1),
        ]
        bom._dedup_stopline_deg2_signals(links_lock, [], override_locked_lids={60}, dry_run=False)
        self.assertEqual(links_lock[0]["signal_fwd"], 1, "override_locked_lids MUST be preserved")

    def test_same_jg_unique_signal_never_self_clears(self):
        # Case A (like link_id=1205428 in JG#22686): m (node 2) and nxt_n (node 3) share JG#22686,
        # and m is the ONLY signaled node in JG#22686 -> MUST NOT self-clear!
        links_unique = [
            self._mk_link(1205428, 1, 2, "橋科十路", 50, ow="forward", sf=1),
            self._mk_link(1205429, 2, 3, "橋科十路", 12, ow="forward", sf=0),
            self._mk_link(1205430, 3, 4, "橋科十路", 50, ow="forward", sf=0),
            self._mk_link(1205431, 3, 5, "滾水路", 50, ow="both", sf=0, sb=0),
        ]
        jgs = [{"junction_id": 22686, "node_ids": "2,3", "has_signal": 1}]
        res_u = bom._dedup_stopline_deg2_signals(links_unique, jgs, dry_run=False)
        self.assertEqual(res_u["summary"]["total_links_to_clear"], 0)
        self.assertEqual(links_unique[0]["signal_fwd"], 1, "Unique signal node in JG MUST NOT self-clear!")

        # Case B: same JG has ANOTHER signaled node (node 3 via link 1205431 sb=1) -> MUST clear upstream m!
        links_other = [
            self._mk_link(1205428, 1, 2, "橋科十路", 50, ow="forward", sf=1),
            self._mk_link(1205429, 2, 3, "橋科十路", 12, ow="forward", sf=0),
            self._mk_link(1205430, 3, 4, "橋科十路", 50, ow="forward", sf=0),
            self._mk_link(1205431, 3, 5, "滾水路", 50, ow="both", sf=0, sb=1),
        ]
        res_o = bom._dedup_stopline_deg2_signals(links_other, jgs, dry_run=False)
        self.assertEqual(res_o["summary"]["total_links_to_clear"], 1)
        self.assertEqual(links_other[0]["signal_fwd"], 0, "Should clear when same JG has another signaled node")


class TestV49TurnRestrictionOverrides(unittest.TestCase):
    """Regression suite for v49 turn_restriction_removals source_filter/link_id_hint & source preservation."""

    def _mk_link(self, lid, u, v, coords, ow="both"):
        pts97 = [bom.wgs84_to_twd97(lon, lat) for lon, lat in coords]
        return {
            "link_id": lid, "from_node": u, "to_node": v,
            "name": f"road_{lid}", "route_ref": "", "road_class": "local", "road_form": "normal",
            "oneway": ow, "length_m": 50,
            "allow_car": 1, "allow_bigbike": 1, "allow_scooter": 1,
            "coords": coords, "pts97": pts97,
        }

    def test_source_filter_removal_and_source_preserved_dedup_restore(self):
        import json, tempfile
        links = [
            self._mk_link(0, 1, 2, [(121.5000, 25.0000), (121.5000, 25.0005)]),
            self._mk_link(1, 2, 3, [(121.5000, 25.0005), (121.5005, 25.0005)]),
            self._mk_link(2, 2, 4, [(121.5000, 25.0005), (121.4995, 25.0005)]),
        ]
        sidx = bom.OsmSpatialIndex(links, cell_m=100.0)
        trs = [
            ("no_path", "+0,+1", 1, 1, 1, "all", "26", "migrated_v45"),
            ("no_path", "+0,+1", 1, 1, 1, "all", "26", "osm"),
        ]
        cfg = {
            "turn_restriction_removals": [
                {
                    "id": "rm_v45_only",
                    "enabled": True,
                    "source_filter": "migrated_v45",
                    "links": [
                        {"lat": 25.00025, "lon": 121.5000, "heading_deg": 0.0, "link_id_hint": 0},
                        {"lat": 25.0005, "lon": 121.50025, "heading_deg": 90.0, "link_id_hint": 1},
                    ],
                }
            ],
            "turn_restrictions": [
                {
                    "id": "v49_restore_1",
                    "enabled": True,
                    "source": "migrated_v49_restore",
                    "rule_type": "no_path",
                    "links": [
                        {"lat": 25.00025, "lon": 121.5000, "heading_deg": 0.0, "link_id_hint": 0},
                        {"lat": 25.0005, "lon": 121.49975, "heading_deg": 270.0, "link_id_hint": 2},
                    ],
                    "applies_car": 1, "applies_bigbike": 1, "applies_scooter": 1,
                    "days": "all", "time_window_ids": "26",
                },
                {
                    "id": "v49_restore_1_dup",
                    "enabled": True,
                    "source": "migrated_v49_restore",
                    "rule_type": "no_path",
                    "links": [
                        {"lat": 25.00025, "lon": 121.5000, "heading_deg": 0.0, "link_id_hint": 0},
                        {"lat": 25.0005, "lon": 121.49975, "heading_deg": 270.0, "link_id_hint": 2},
                    ],
                    "applies_car": 1, "applies_bigbike": 1, "applies_scooter": 1,
                    "days": "all", "time_window_ids": "26",
                },
            ],
        }
        with tempfile.NamedTemporaryFile("w", suffix=".json", encoding="utf-8", delete=False) as tf:
            json.dump(cfg, tf)
            ov_path = tf.name
        try:
            _, tr_out, applied = bom.apply_custom_overrides(
                ov_path, links, sidx, [], trs, nodes=None, time_windows=[(26, "01-01", "12-31", "00:00", "24:00")]
            )
        finally:
            os.remove(ov_path)
        self.assertEqual(applied, 2)
        self.assertEqual(len(tr_out), 2)
        self.assertIn(("no_path", "+0,+1", 1, 1, 1, "all", "26", "osm"), tr_out)
        self.assertNotIn(("no_path", "+0,+1", 1, 1, 1, "all", "26", "migrated_v45"), tr_out)
        self.assertIn(("no_path", "+0,+2", 1, 1, 1, "all", "26", "migrated_v49_restore"), tr_out)


if __name__ == "__main__":
    unittest.main()
