import os
import sqlite3
import tempfile
import unittest

import sys
_THIS_DIR = os.path.dirname(os.path.abspath(__file__))
_PIPE_DIR = os.path.normpath(os.path.join(_THIS_DIR, ".."))
_EDITOR_DIR = os.path.normpath(os.path.join(_PIPE_DIR, "..", "MapEditor"))
for p in (_PIPE_DIR, _EDITOR_DIR):
    if p not in sys.path:
        sys.path.insert(0, p)

from geo_utils import wkb_linestring, wkb_point, wgs84_to_twd97
from apply_verified_backfill import apply_verified_backfill, verify_connectivity


def _make_mini_gpkg(path: str) -> None:
    con = sqlite3.connect(path)
    con.executescript(
        """
        CREATE TABLE road_nodes (
            node_id INTEGER PRIMARY KEY,
            x_twd97 INTEGER NOT NULL,
            y_twd97 INTEGER NOT NULL,
            geom BLOB
        );
        CREATE TABLE road_links (
            link_id INTEGER PRIMARY KEY,
            from_node INTEGER NOT NULL,
            to_node INTEGER NOT NULL,
            name TEXT NOT NULL,
            route_ref TEXT NOT NULL,
            road_class TEXT NOT NULL,
            road_form TEXT NOT NULL,
            oneway TEXT NOT NULL,
            length_m INTEGER NOT NULL,
            speed_fwd_kmh INTEGER NOT NULL,
            speed_bwd_kmh INTEGER NOT NULL,
            allow_car INTEGER NOT NULL,
            allow_bigbike INTEGER NOT NULL,
            allow_scooter INTEGER NOT NULL,
            is_elevated INTEGER NOT NULL,
            is_tunnel INTEGER NOT NULL,
            is_ramp INTEGER NOT NULL,
            signal_fwd INTEGER NOT NULL,
            signal_bwd INTEGER NOT NULL,
            freeway_connected INTEGER NOT NULL,
            width_level INTEGER NOT NULL,
            height_limit_m REAL NOT NULL,
            weight_limit_t REAL NOT NULL,
            traffic_tracked_fwd INTEGER NOT NULL,
            traffic_tracked_bwd INTEGER NOT NULL,
            traffic_region_tier INTEGER NOT NULL,
            traffic_profile_slot INTEGER NOT NULL,
            source TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE scooter_two_stage_turns (id INTEGER PRIMARY KEY, link_id INTEGER, direction TEXT, source TEXT);
        CREATE TABLE turn_restrictions (restriction_id INTEGER PRIMARY KEY, rule_type TEXT, link_path TEXT, applies_car INTEGER, applies_bigbike INTEGER, applies_scooter INTEGER, days TEXT, time_window_ids TEXT, source TEXT);
        CREATE TABLE junction_groups (junction_id INTEGER PRIMARY KEY, name TEXT, node_ids TEXT, internal_link_ids TEXT, center_lon REAL, center_lat REAL, has_signal INTEGER, source TEXT, updated_at TEXT);
        CREATE TABLE lane_connections (id INTEGER PRIMARY KEY, from_link_id INTEGER, first_lane INTEGER, lane_count INTEGER, lane_arrows TEXT, to_link_ids TEXT, source TEXT);
        """
    )
    # Ground east-west road: node 1 (121.5000, 25.0000) -> node 2 (121.5010, 25.0000), ~100m
    # Elevated viaduct above it: node 3 -> node 4 at (121.5000, 25.00002) -> (121.5010, 25.00002)
    pts = [
        (1, 121.5000, 25.0000),
        (2, 121.5010, 25.0000),
        (3, 121.5000, 25.00002),
        (4, 121.5010, 25.00002),
        (5, 121.5000, 25.00001),
        (6, 121.5010, 25.00001),
    ]
    for nid, lon, lat in pts:
        x97, y97 = wgs84_to_twd97(lon, lat)
        con.execute("INSERT INTO road_nodes VALUES (?,?,?,?)", (nid, int(x97), int(y97), wkb_point(lon, lat)))

    con.execute(
        "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (10, 1, 2, "中正路", "", "major_road", "normal", "both", 100, 50, 50, 1, 1, 1, 0, 0, 0, 1, 1, 0, 2, 0.0, 0.0, 0, 0, 0, 0, "osm", "2026-12-30", wkb_linestring([(121.5000, 25.0000), (121.5010, 25.0000)])),
    )
    con.execute(
        "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (20, 3, 4, "建國高架", "", "expressway", "expressway_viaduct", "forward", 100, 70, 70, 1, 1, 0, 1, 0, 0, 0, 0, 0, 3, 0.0, 0.0, 0, 0, 0, 0, "osm", "2026-12-30", wkb_linestring([(121.5000, 25.00002), (121.5010, 25.00002)])),
    )
    # Non-motorized bicycle path right beside #10 -> MUST NOT be snapped to!
    con.execute(
        "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (25, 5, 6, "糖鐵自行車道", "", "local", "normal", "both", 100, 15, 15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0.0, 0.0, 0, 0, 0, 0, "osm", "2026-12-30", wkb_linestring([(121.5000, 25.00001), (121.5010, 25.00001)])),
    )
    con.execute("INSERT INTO scooter_two_stage_turns VALUES (1, 10, 'forward', 'osm')")
    con.execute("INSERT INTO turn_restrictions VALUES (1, 'no_left_turn', '+10,+99', 1, 1, 1, 'all', '', 'osm')")
    con.execute("INSERT INTO lane_connections VALUES (1, 10, 0, 1, 'left', '99', 'osm')")
    con.commit()
    con.close()


class TestVerifiedBackfill(unittest.TestCase):
    def test_zero_id_shift_elevation_safe_and_multi_split_remapping(self):
        with tempfile.TemporaryDirectory() as td:
            gpkg = os.path.join(td, "mini.gpkg")
            bf = os.path.join(td, "bf.sqlite")
            _make_mini_gpkg(gpkg)

            bcon = sqlite3.connect(bf)
            bcon.execute(
                """
                CREATE TABLE verified_backfill_links (
                    legacy_link_id INTEGER PRIMARY KEY, from_node INTEGER, to_node INTEGER,
                    name TEXT, route_ref TEXT, road_class TEXT, road_form TEXT, oneway TEXT,
                    speed_fwd_kmh INTEGER, speed_bwd_kmh INTEGER,
                    allow_car INTEGER, allow_bigbike INTEGER, allow_scooter INTEGER,
                    is_elevated INTEGER, is_tunnel INTEGER, is_ramp INTEGER,
                    length_m REAL, comp_id INTEGER, geom BLOB
                )
                """
            )
            # Alley 1: T-junction onto midpoint of ground link #10 (even though elevated #20 is right next to it!)
            bcon.execute(
                "INSERT INTO verified_backfill_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (1001, 501, 502, "中正路10巷", "", "alley", "normal", "both", 30, 30, 1, 1, 1, 0, 0, 0, 50.0, 1,
                 wkb_linestring([(121.5005, 25.00002), (121.5005, 25.0005)])),
            )
            # Alley 2: floating island 5km away -> MUST be skipped!
            bcon.execute(
                "INSERT INTO verified_backfill_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (1002, 601, 602, "孤島巷", "", "alley", "normal", "both", 30, 30, 1, 1, 1, 0, 0, 0, 50.0, 2,
                 wkb_linestring([(121.5500, 25.0500), (121.5500, 25.0505)])),
            )
            bcon.commit()
            bcon.close()

            res = apply_verified_backfill(gpkg, bf, snap_radius_m=15.0, min_main_comp_size=2)
            self.assertTrue(res["ok"])
            self.assertEqual(res["inserted_links"], 1)
            self.assertEqual(res["skipped_island_components"], 1)
            self.assertEqual(res["osm_links_split"], 1)

            con = sqlite3.connect(gpkg)
            # Ground link #10 was split into #10 (from 1 -> mid) and #26 (mid -> 2), elevated #20 & bikeway #25 untouched!
            l10 = con.execute("SELECT from_node, to_node, signal_fwd, signal_bwd FROM road_links WHERE link_id=10").fetchone()
            l20 = con.execute("SELECT from_node, to_node FROM road_links WHERE link_id=20").fetchone()
            l25 = con.execute("SELECT from_node, to_node FROM road_links WHERE link_id=25").fetchone()
            l26 = con.execute("SELECT from_node, to_node, signal_fwd, signal_bwd, source FROM road_links WHERE link_id=26").fetchone()
            l27 = con.execute("SELECT from_node, to_node, name, source FROM road_links WHERE link_id=27").fetchone()
            self.assertEqual(l20, (3, 4))  # Elevated viaduct completely untouched!
            self.assertEqual(l25, (5, 6))  # Non-motorized bikeway completely untouched!
            self.assertEqual(l10[0], 1)
            self.assertEqual(l10[2], 0)    # No ghost signal at split midpoint!
            self.assertEqual(l10[3], 1)    # Preserved signal_bwd at node 1!
            self.assertEqual(l26[0], l10[1])
            self.assertEqual(l26[1], 2)
            self.assertEqual(l26[2], 1)    # Preserved signal_fwd at node 2!
            self.assertEqual(l26[3], 0)    # No ghost signal at split midpoint!
            self.assertEqual(l26[4], "backfill_split")
            self.assertEqual(l27[0], l10[1])  # Alley snapped to ground mid node, NOT elevated #20 or bikeway #25!
            self.assertEqual(l27[2], "中正路10巷")
            self.assertEqual(l27[3], "legacy_gmap_verified")

            # Check remapped dependent tables!
            self.assertEqual(con.execute("SELECT link_id FROM scooter_two_stage_turns WHERE id=1").fetchone()[0], 26)
            self.assertEqual(con.execute("SELECT link_path FROM turn_restrictions WHERE restriction_id=1").fetchone()[0], "+26,+99")
            self.assertEqual(con.execute("SELECT from_link_id FROM lane_connections WHERE id=1").fetchone()[0], 26)
            con.close()

            # Idempotency guard on duplicate run
            res2 = apply_verified_backfill(gpkg, bf)
            self.assertFalse(res2["ok"])


if __name__ == "__main__":
    unittest.main()
