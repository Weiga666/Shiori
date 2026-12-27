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


if __name__ == "__main__":
    unittest.main()
