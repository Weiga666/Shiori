"""Unit tests for MapEditor endpoint dragging / update_link_geometry modes & Undo."""
from __future__ import annotations

import json
import os
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

MAP_EDITOR_DIR = Path(__file__).resolve().parent
if str(MAP_EDITOR_DIR) not in sys.path:
    sys.path.insert(0, str(MAP_EDITOR_DIR))

from editor_backend import ShioriMapEditorEngine
from geo_utils import decode_linestring, decode_point, wgs84_to_twd97, wkb_linestring, wkb_point
import math


def haversine_m(lon1: float, lat1: float, lon2: float, lat2: float) -> float:
    cos_lat = math.cos(math.radians((lat1 + lat2) * 0.5))
    return math.hypot((lon2 - lon1) * 111320.0 * cos_lat, (lat2 - lat1) * 111132.0)


def _create_fixture(tmp_dir: str) -> tuple[str, str]:
    gpkg = os.path.join(tmp_dir, "test_geom.gpkg")
    ov = os.path.join(tmp_dir, "custom_overrides.json")
    with open(ov, "w", encoding="utf-8") as f:
        json.dump({}, f)

    con = sqlite3.connect(gpkg)
    con.executescript(
        """
        CREATE TABLE road_nodes (
            node_id INTEGER PRIMARY KEY,
            x_twd97 INTEGER,
            y_twd97 INTEGER,
            geom BLOB
        );
        CREATE TABLE road_links (
            link_id INTEGER PRIMARY KEY,
            from_node INTEGER,
            to_node INTEGER,
            name TEXT,
            route_ref TEXT,
            road_class TEXT,
            road_form TEXT,
            oneway TEXT,
            length_m INTEGER,
            speed_fwd_kmh INTEGER,
            speed_bwd_kmh INTEGER,
            allow_car INTEGER,
            allow_bigbike INTEGER,
            allow_scooter INTEGER,
            is_elevated INTEGER,
            is_tunnel INTEGER,
            is_ramp INTEGER,
            signal_fwd INTEGER,
            signal_bwd INTEGER,
            freeway_connected INTEGER,
            width_level INTEGER,
            height_limit_m REAL,
            weight_limit_t REAL,
            source TEXT,
            updated_at TEXT,
            geom BLOB
        );
        CREATE TABLE turn_restrictions (
            restriction_id INTEGER PRIMARY KEY,
            rule_type TEXT,
            link_path TEXT,
            applies_car INTEGER,
            applies_bigbike INTEGER,
            applies_scooter INTEGER,
            days TEXT,
            time_window_ids TEXT,
            source TEXT
        );
        CREATE TABLE time_windows (
            window_id INTEGER PRIMARY KEY,
            date_from TEXT,
            date_to TEXT,
            time_from TEXT,
            time_to TEXT
        );
        CREATE TABLE scooter_two_stage_turns (
            id INTEGER PRIMARY KEY,
            link_id INTEGER,
            direction TEXT,
            source TEXT
        );
        CREATE TABLE lane_connections (
            id INTEGER PRIMARY KEY,
            from_link_id INTEGER,
            first_lane INTEGER,
            lane_count INTEGER,
            lane_arrows TEXT,
            to_link_ids TEXT,
            source TEXT
        );
        CREATE TABLE junction_groups (
            junction_id INTEGER PRIMARY KEY,
            name TEXT,
            node_ids TEXT,
            internal_link_ids TEXT,
            center_lon REAL,
            center_lat REAL,
            has_signal INTEGER,
            source TEXT,
            updated_at TEXT
        );
        """
    )

    # Topology mimicking 中山路三段 × 民享街:
    # N1 (83894) south, N2 (83895) north-west, N3 (458171) north-east (~12m east of N2)
    # N4 north of N3 (lane 136), N5 east of N3, N6 west of N2, N7 dead-end south-east
    nodes = {
        1: (121.47370, 25.00615),
        2: (121.47370, 25.00623),
        3: (121.47382, 25.00623),
        4: (121.47382, 25.00680),
        5: (121.47450, 25.00623),
        6: (121.47300, 25.00623),
        7: (121.47390, 25.00605),
    }
    for nid, (lon, lat) in nodes.items():
        x, y = wgs84_to_twd97(lon, lat)
        con.execute(
            "INSERT INTO road_nodes VALUES (?,?,?,?)",
            (nid, int(round(x)), int(round(y)), wkb_point(lon, lat)),
        )

    links = [
        (10, 1, 2, "民享街", "both", 9, 1, 1),
        (11, 3, 2, "中山路三段", "forward", 12, 0, 0),
        (12, 5, 3, "中山路三段", "forward", 68, 1, 0),
        (13, 2, 6, "中山路三段", "forward", 70, 0, 0),
        (14, 3, 4, "中山路三段136巷", "both", 63, 0, 1),
        (15, 7, 1, "小巷", "both", 23, 0, 0),
    ]
    for lid, u, v, name, ow, length_m, sf, sb in links:
        pts = [nodes[u], nodes[v]]
        con.execute(
            "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (
                lid, u, v, name, "", "minor_road", "normal", ow, length_m,
                40, 40, 1, 1, 1, 0, 0, 0, sf, sb, 0, 2, 0.0, 0.0,
                "osm", "2026-12-28", wkb_linestring(pts),
            ),
        )

    con.execute(
        "INSERT INTO junction_groups VALUES (1, '中山路三段 × 民享街', '1,2,3', '10,11', 121.47374, 25.00620, 1, 'auto_cluster', '2026-12-28')"
    )
    con.commit()
    con.close()
    return gpkg, ov


class TestGeometryEndpointEditing(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.gpkg, self.ov = _create_fixture(self.tmp.name)
        self.engine = ShioriMapEditorEngine(self.gpkg, self.ov)
        self.engine.build_index_sync()
        self.assertTrue(self.engine.index_ready)

    def tearDown(self):
        self.tmp.cleanup()

    def test_degree_exposed_in_link_detail(self):
        d14 = self.engine.get_link_detail(14)
        self.assertEqual(d14["from_node"], 3)
        self.assertEqual(d14["from_node_degree"], 3)  # links 11, 12, 14
        self.assertEqual(d14["to_node_degree"], 1)    # link 14 only

    def test_snap_endpoint_to_neighbor_node_and_undo(self):
        # Drag link 14's start from node 3 onto node 2 (snap_start_node=2)
        d14 = self.engine.get_link_detail(14)
        res = self.engine.update_link_geometry(
            14,
            [[121.47370, 25.00623], d14["coords"][-1]],
            snap_start_node=2,
            snap_end_node=None,
        )
        self.assertTrue(res["ok"], res)
        self.assertEqual(res["link"]["from_node"], 2)
        self.assertAlmostEqual(res["link"]["coords"][0][0], 121.47370, places=6)

        # Undo restores from_node=3 and original coords
        u = self.engine.undo_last()
        self.assertTrue(u["ok"], u)
        d14_after = self.engine.get_link_detail(14)
        self.assertEqual(d14_after["from_node"], 3)
        self.assertAlmostEqual(d14_after["coords"][0][0], 121.47382, places=6)

    def test_move_shared_intersection_node_moves_all_incident_links_and_undo(self):
        # Move shared node 3 slightly north-west without snapping (default move_node)
        new_pt = [121.47379, 25.00626]
        d14 = self.engine.get_link_detail(14)
        res = self.engine.update_link_geometry(
            14,
            [new_pt, d14["coords"][-1]],
            snap_start_node=None,
            snap_end_node=None,
            endpoint_move_mode="move_node",
        )
        self.assertTrue(res["ok"], res)
        self.assertEqual(res["moved_incident_count"], 2)  # links 11 and 12

        # Verify node 3 AND links 11 (from_node=3), 12 (to_node=3), 14 (from_node=3) all moved together!
        con = sqlite3.connect(self.gpkg)
        n3_pt = decode_point(con.execute("SELECT geom FROM road_nodes WHERE node_id=3").fetchone()[0])
        c11 = decode_linestring(con.execute("SELECT geom FROM road_links WHERE link_id=11").fetchone()[0])
        c12 = decode_linestring(con.execute("SELECT geom FROM road_links WHERE link_id=12").fetchone()[0])
        c14 = decode_linestring(con.execute("SELECT geom FROM road_links WHERE link_id=14").fetchone()[0])
        con.close()
        self.assertLess(haversine_m(n3_pt[0], n3_pt[1], new_pt[0], new_pt[1]), 0.1)
        self.assertLess(haversine_m(c11[0][0], c11[0][1], new_pt[0], new_pt[1]), 0.1)
        self.assertLess(haversine_m(c12[-1][0], c12[-1][1], new_pt[0], new_pt[1]), 0.1)
        self.assertLess(haversine_m(c14[0][0], c14[0][1], new_pt[0], new_pt[1]), 0.1)

        # Undo restores node 3 AND links 11, 12, 14 completely
        u = self.engine.undo_last()
        self.assertTrue(u["ok"], u)
        con = sqlite3.connect(self.gpkg)
        n3_orig = decode_point(con.execute("SELECT geom FROM road_nodes WHERE node_id=3").fetchone()[0])
        c11_orig = decode_linestring(con.execute("SELECT geom FROM road_links WHERE link_id=11").fetchone()[0])
        c12_orig = decode_linestring(con.execute("SELECT geom FROM road_links WHERE link_id=12").fetchone()[0])
        con.close()
        self.assertAlmostEqual(n3_orig[0], 121.47382, places=5)
        self.assertAlmostEqual(c11_orig[0][0], 121.47382, places=5)
        self.assertAlmostEqual(c12_orig[-1][0], 121.47382, places=5)

    def test_detach_shared_endpoint_creates_new_node_and_undo(self):
        new_pt = [121.47386, 25.00630]
        d14 = self.engine.get_link_detail(14)
        res = self.engine.update_link_geometry(
            14,
            [new_pt, d14["coords"][-1]],
            snap_start_node=None,
            snap_end_node=None,
            endpoint_move_mode="detach",
        )
        self.assertTrue(res["ok"], res)
        self.assertEqual(len(res["detached_nodes"]), 1)
        new_nid = res["detached_nodes"][0]
        self.assertEqual(res["link"]["from_node"], new_nid)

        # Node 3 and link 11/12 must remain untouched
        con = sqlite3.connect(self.gpkg)
        n3_pt = decode_point(con.execute("SELECT geom FROM road_nodes WHERE node_id=3").fetchone()[0])
        new_n_pt = decode_point(con.execute("SELECT geom FROM road_nodes WHERE node_id=?", (new_nid,)).fetchone()[0])
        con.close()
        self.assertAlmostEqual(n3_pt[0], 121.47382, places=5)
        self.assertLess(haversine_m(new_n_pt[0], new_n_pt[1], new_pt[0], new_pt[1]), 0.1)

        # Undo deletes created node and restores link 14's from_node=3
        u = self.engine.undo_last()
        self.assertTrue(u["ok"], u)
        con = sqlite3.connect(self.gpkg)
        gone = con.execute("SELECT 1 FROM road_nodes WHERE node_id=?", (new_nid,)).fetchone()
        fn = con.execute("SELECT from_node FROM road_links WHERE link_id=14").fetchone()[0]
        con.close()
        self.assertIsNone(gone)
        self.assertEqual(fn, 3)

    def test_orphan_dead_end_node_cleaned_on_snap_and_restored_on_undo(self):
        # Link 15 is 7 -> 1 (node 7 is dead-end). Snap start from 7 to node 3 -> node 7 becomes orphan & deleted.
        d15 = self.engine.get_link_detail(15)
        res = self.engine.update_link_geometry(
            15,
            [[121.47382, 25.00623], d15["coords"][-1]],
            snap_start_node=3,
            snap_end_node=None,
        )
        self.assertTrue(res["ok"], res)
        con = sqlite3.connect(self.gpkg)
        self.assertIsNone(con.execute("SELECT 1 FROM road_nodes WHERE node_id=7").fetchone())
        con.close()

        u = self.engine.undo_last()
        self.assertTrue(u["ok"], u)
        con = sqlite3.connect(self.gpkg)
        self.assertIsNotNone(con.execute("SELECT 1 FROM road_nodes WHERE node_id=7").fetchone())
        self.assertEqual(con.execute("SELECT from_node FROM road_links WHERE link_id=15").fetchone()[0], 7)
        con.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
