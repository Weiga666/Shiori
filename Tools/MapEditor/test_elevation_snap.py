"""Unit tests for elevation-isolated snapping in ShioriMapEditorEngine.add_link."""
from __future__ import annotations

import json
import math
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
from geo_utils import wgs84_to_twd97, wkb_linestring, wkb_point


def _create_fixture(tmp_dir: str) -> tuple[str, str]:
    gpkg = os.path.join(tmp_dir, "test_elev.gpkg")
    ov = os.path.join(tmp_dir, "custom_overrides.json")
    with open(ov, "w", encoding="utf-8") as f:
        json.dump({}, f)

    con = sqlite3.connect(gpkg)
    con.executescript(
        """
        CREATE TABLE road_nodes (
            node_id INTEGER PRIMARY KEY, x_twd97 INTEGER, y_twd97 INTEGER, geom BLOB
        );
        CREATE TABLE road_links (
            link_id INTEGER PRIMARY KEY, from_node INTEGER, to_node INTEGER,
            name TEXT, route_ref TEXT, road_class TEXT, road_form TEXT, oneway TEXT,
            length_m INTEGER, speed_fwd_kmh INTEGER, speed_bwd_kmh INTEGER,
            allow_car INTEGER, allow_bigbike INTEGER, allow_scooter INTEGER,
            is_elevated INTEGER, is_tunnel INTEGER, is_ramp INTEGER,
            signal_fwd INTEGER, signal_bwd INTEGER, freeway_connected INTEGER,
            width_level INTEGER, height_limit_m REAL, weight_limit_t REAL,
            traffic_tracked_fwd INTEGER, traffic_tracked_bwd INTEGER,
            traffic_region_tier INTEGER, traffic_profile_slot INTEGER,
            source TEXT, updated_at TEXT, geom BLOB
        );
        CREATE TABLE turn_restrictions (
            restriction_id INTEGER PRIMARY KEY, rule_type TEXT, link_path TEXT,
            applies_car INTEGER, applies_bigbike INTEGER, applies_scooter INTEGER,
            days TEXT, time_window_ids TEXT, source TEXT
        );
        CREATE TABLE time_windows (
            window_id INTEGER PRIMARY KEY, date_from TEXT, date_to TEXT,
            time_from TEXT, time_to TEXT
        );
        CREATE TABLE scooter_two_stage_turns (
            id INTEGER PRIMARY KEY, link_id INTEGER, direction TEXT, source TEXT
        );
        CREATE TABLE lane_connections (
            id INTEGER PRIMARY KEY, from_link_id INTEGER, first_lane INTEGER,
            lane_count INTEGER, lane_arrows TEXT, to_link_ids TEXT, source TEXT
        );
        CREATE TABLE junction_groups (
            junction_id INTEGER PRIMARY KEY, name TEXT, node_ids TEXT,
            internal_link_ids TEXT, center_lon REAL, center_lat REAL,
            has_signal INTEGER, source TEXT, updated_at TEXT
        );
        """
    )

    # Helper offset: 1m north ~= 0.0000090 deg lat; 1m east ~= 0.0000099 deg lon at 25.0N
    base_lon, base_lat = 121.500000, 25.000000
    nodes = {
        # Elevated expressway viaduct passing directly overhead; node 101 is ~1.0m east of start pt!
        100: (base_lon - 0.00050, base_lat),
        101: (base_lon + 0.000010, base_lat),
        102: (base_lon + 0.00050, base_lat),
        # Surface road underneath with NO node near base_lon/base_lat (line sits 0.2m south!)
        200: (base_lon - 0.00050, base_lat - 0.0000018),
        201: (base_lon + 0.00050, base_lat - 0.0000018),
        # Far-east surface road for end point of new under_viaduct link
        300: (base_lon + 0.00020, base_lat + 0.00025),
        301: (base_lon + 0.00060, base_lat + 0.00025),
        # Separate local river bridge far north (non-freeway/expressway bridge)
        400: (base_lon + 0.00500, base_lat + 0.00500),
        401: (base_lon + 0.00540, base_lat + 0.00500),
        # Closed link and tunnel link zone (far west)
        500: (base_lon - 0.00500, base_lat + 0.00500),
        501: (base_lon - 0.00460, base_lat + 0.00500),
        502: (base_lon - 0.00500, base_lat + 0.00505),
        503: (base_lon - 0.00460, base_lat + 0.00505),
        # Elevated ramp transition zone (surface node 601 near elevated node 602)
        600: (base_lon + 0.00500, base_lat - 0.00500),
        601: (base_lon + 0.00500, base_lat - 0.00499),
        602: (base_lon + 0.00503, base_lat - 0.00497),
        603: (base_lon + 0.00550, base_lat - 0.00497),
        # Isolated ground node zone for elevated fallback test
        700: (base_lon - 0.00500, base_lat - 0.00500),
        701: (base_lon - 0.00450, base_lat - 0.00500),
    }
    for nid, (lon, lat) in nodes.items():
        x, y = wgs84_to_twd97(lon, lat)
        con.execute("INSERT INTO road_nodes VALUES (?,?,?,?)", (nid, int(round(x)), int(round(y)), wkb_point(lon, lat)))

    links = [
        # Elevated viaduct links (is_elevated=1, expressway_viaduct)
        (10, 100, 101, "台64線", "台64", "expressway", "expressway_viaduct", "forward", 50, 1, 0, 0),
        (11, 101, 102, "台64線", "台64", "expressway", "expressway_viaduct", "forward", 50, 1, 0, 0),
        # Surface road directly underneath (is_elevated=0, normal)
        (20, 200, 201, "中正路", "", "major_road", "normal", "both", 100, 0, 0, 0),
        # End surface road
        (30, 300, 301, "中正路北側", "", "major_road", "normal", "both", 40, 0, 0, 0),
        # Local river bridge (is_elevated=1, bridge, major_road -> allowed fallback for surface)
        (40, 400, 401, "地方小橋", "", "major_road", "bridge", "both", 40, 1, 0, 0),
        # Closed link & tunnel link
        (50, 500, 501, "封閉段", "", "local", "normal", "closed", 40, 0, 0, 0),
        (51, 502, 503, "地下道", "", "major_road", "tunnel", "both", 40, 0, 1, 0),
        # Ground link + elevated viaduct link near each other (for want_elevated=1 preference)
        (60, 600, 601, "平面銜接段", "", "major_road", "normal", "both", 1, 0, 0, 0),
        (61, 602, 603, "高架主線", "國1", "freeway", "freeway_viaduct", "forward", 45, 1, 0, 0),
        # Surface-only link (for want_elevated=1 fallback when no elevated exists nearby)
        (70, 700, 701, "起坡平面段", "", "major_road", "normal", "both", 50, 0, 0, 0),
    ]
    for lid, u, v, name, rref, rc, rf, ow, lm, elev, tun, ramp in links:
        con.execute(
            "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (
                lid, u, v, name, rref, rc, rf, ow, lm,
                50, 50, 1, 1, 1, elev, tun, ramp, 0, 0, 0, 2, 0.0, 0.0,
                0, 0, 0, 0, "osm", "2026-12-29", wkb_linestring([nodes[u], nodes[v]]),
            ),
        )
    con.commit()
    con.close()
    return gpkg, ov


class TestElevationIsolatedSnap(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.gpkg, self.ov = _create_fixture(self.tmp.name)
        self.engine = ShioriMapEditorEngine(self.gpkg, self.ov)
        self.engine.build_index_sync()
        self.assertTrue(self.engine.index_ready)

    def tearDown(self):
        self.tmp.cleanup()

    def test_under_viaduct_skips_1m_elevated_node_and_splits_surface_link(self):
        start = [121.500000, 25.000000]  # 1.0m from elevated node 101, 0.2m from ground link #20
        end = [121.500200, 25.000250]    # exact ground node 300
        res = self.engine.add_link(
            [start, end],
            props={"name": "橋下迴轉道", "road_class": "minor_road", "road_form": "under_viaduct", "is_elevated": 0, "oneway": "forward"},
            snap_radius_m=12.0,
            auto_split_on_snap=True,
        )
        self.assertTrue(res["ok"], res)
        self.assertTrue(res["snapped"]["start"].startswith("split_link:20->node:"), res["snapped"])
        self.assertEqual(res["snapped"]["end"], "node:300")
        self.assertNotEqual(res["link"]["from_node"], 101)

    def test_normal_ground_road_also_skips_overhead_viaduct(self):
        start = [121.500000, 25.000000]
        end = [121.500200, 25.000250]
        res = self.engine.add_link(
            [start, end],
            props={"name": "平面支線", "road_class": "local", "road_form": "normal", "is_elevated": 0, "is_ramp": 0},
            snap_radius_m=12.0,
            auto_split_on_snap=True,
        )
        self.assertTrue(res["ok"], res)
        self.assertTrue(res["snapped"]["start"].startswith("split_link:20->node:"), res["snapped"])

    def test_surface_skips_closed_and_tunnel_nodes(self):
        # Near closed link (500/501) and tunnel link (502/503)
        near_closed = self.engine._find_nearest_node(121.495000, 25.005000, 3.0, want_elevated=0, road_form="normal", is_ramp=0)
        self.assertIsNone(near_closed)
        near_tunnel = self.engine._find_nearest_node(121.495000, 25.005050, 3.0, want_elevated=0, road_form="normal", is_ramp=0)
        self.assertIsNone(near_tunnel)
        # Adding a tunnel link IS allowed to snap to tunnel node 502
        near_tunnel_ok = self.engine._find_nearest_node(121.495000, 25.005050, 3.0, want_elevated=0, road_form="tunnel", is_ramp=0, want_tunnel=1)
        self.assertIsNotNone(near_tunnel_ok)
        self.assertEqual(near_tunnel_ok[0], 502)

    def test_local_river_bridge_remains_allowed_fallback_for_surface(self):
        near = self.engine._find_nearest_node(121.505000, 25.005000, 8.0, want_elevated=0, road_form="normal", is_ramp=0)
        self.assertIsNotNone(near)
        self.assertEqual(near[0], 400)
        near_l = self.engine._find_nearest_link_for_split(121.505200, 25.005000, 8.0, want_elevated=0, road_form="normal", is_ramp=0)
        self.assertIsNotNone(near_l)
        self.assertEqual(near_l[0], 40)

    def test_elevated_prefers_elevated_and_falls_back_to_surface(self):
        # Query at ground node 601 (~0m) with elevated node 602 (~3.7m away) -> elevated MUST win!
        pref = self.engine._find_nearest_node(121.505000, 24.995010, 12.0, want_elevated=1, road_form="freeway_ramp", is_ramp=1)
        self.assertIsNotNone(pref)
        self.assertEqual(pref[0], 602)

        # Query near surface-only node 700 (no elevated within 12m) -> falls back to surface node 700
        fb = self.engine._find_nearest_node(121.495000, 24.995000, 12.0, want_elevated=1, road_form="freeway_ramp", is_ramp=1)
        self.assertIsNotNone(fb)
        self.assertEqual(fb[0], 700)

    def test_legacy_call_without_elevation_args_unchanged(self):
        # Legacy call (want_elevated=None) still picks closest node 101 at 1.0m
        legacy = self.engine._find_nearest_node(121.500000, 25.000000, 12.0)
        self.assertIsNotNone(legacy)
        self.assertEqual(legacy[0], 101)

    def test_ground_ramp_connector_remains_permissive(self):
        # is_elevated=0, is_ramp=1, road_form='interchange_ramp' is allowed to connect elevated nodes
        conn = self.engine._find_nearest_node(121.500000, 25.000000, 12.0, want_elevated=0, road_form="interchange_ramp", is_ramp=1)
        self.assertIsNotNone(conn)
        self.assertEqual(conn[0], 101)


if __name__ == "__main__":
    unittest.main(verbosity=2)
