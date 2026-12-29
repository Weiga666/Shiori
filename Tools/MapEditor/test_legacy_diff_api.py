"""Unit & HTTP API tests for Legacy-vs-OSM diff overlay store and Windows zero-lock contract."""
from __future__ import annotations

import json
import os
import sqlite3
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

MAP_EDITOR_DIR = Path(__file__).resolve().parent
if str(MAP_EDITOR_DIR) not in sys.path:
    sys.path.insert(0, str(MAP_EDITOR_DIR))

from build_runner import MapBuildRunner
from editor_backend import ShioriMapEditorEngine
from geo_utils import wgs84_to_twd97, wkb_linestring, wkb_point
from legacy_diff_store import LegacyDiffStore
from reports_store import ReportsStore
from server import FastThreadingHTTPServer, make_handler


def _create_master_gpkg(path: str) -> None:
    con = sqlite3.connect(path)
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
    for nid, (lon, lat) in [(1, (121.540, 25.040)), (2, (121.542, 25.040))]:
        x, y = wgs84_to_twd97(lon, lat)
        con.execute("INSERT INTO road_nodes VALUES (?,?,?,?)", (nid, int(x), int(y), wkb_point(lon, lat)))
    con.execute(
        "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (
            100, 1, 2, "忠孝東路", "台5線", "major_road", "normal", "both",
            200, 50, 50, 1, 1, 0, 0, 0, 0, 1, 0, 0, 3, 0.0, 0.0,
            "osm", "2026-12-29", wkb_linestring([(121.540, 25.040), (121.542, 25.040)]),
        ),
    )
    con.commit()
    con.close()


def _create_diff_sqlite(path: str, version_tag: str = "v1") -> None:
    if os.path.exists(path):
        os.remove(path)
    con = sqlite3.connect(path)
    con.executescript(
        """
        CREATE TABLE diff_meta (key TEXT PRIMARY KEY, value TEXT);
        CREATE VIRTUAL TABLE legacy_links_rtree USING rtree(id, minX, maxX, minY, maxY);
        CREATE TABLE legacy_links (
            link_id INTEGER PRIMARY KEY, tier INTEGER, name TEXT, route_ref TEXT,
            road_class TEXT, road_form TEXT, oneway TEXT, length_m INTEGER,
            speed_fwd_kmh INTEGER, speed_bwd_kmh INTEGER,
            allow_car INTEGER, allow_bigbike INTEGER, allow_scooter INTEGER,
            is_elevated INTEGER, is_tunnel INTEGER, is_ramp INTEGER,
            signal_fwd INTEGER, signal_bwd INTEGER,
            matched_osm_id INTEGER, coverage_ratio REAL, geom BLOB
        );
        CREATE VIRTUAL TABLE diff_rtree USING rtree(id, minX, maxX, minY, maxY);
        CREATE TABLE diff_items (
            diff_id INTEGER PRIMARY KEY, diff_key TEXT UNIQUE, category TEXT,
            severity TEXT, priority_score REAL, title TEXT, detail TEXT,
            road_name TEXT, legacy_link_id INTEGER, osm_link_id INTEGER,
            center_lon REAL, center_lat REAL, length_m INTEGER, has_override INTEGER,
            legacy_props_json TEXT, osm_props_json TEXT, suggested_updates_json TEXT, geom BLOB
        );
        CREATE TABLE diff_clusters (
            zoom_band TEXT, cell_key TEXT, center_lon REAL, center_lat REAL,
            total_count INTEGER, high_count INTEGER, by_category_json TEXT,
            min_lon REAL, min_lat REAL, max_lon REAL, max_lat REAL
        );
        """
    )
    con.execute("INSERT INTO diff_meta VALUES ('built_at', ?)", (f"2026-12-29T13:00:00Z-{version_tag}",))
    con.execute("INSERT INTO diff_meta VALUES ('summary_json', ?)", (json.dumps({"version": version_tag, "total": 3}),))

    # 3 legacy links: tier 1 unmatched, tier 1 matched, tier 3 unmatched
    g1 = wkb_linestring([(121.540, 25.041), (121.542, 25.041)])
    g2 = wkb_linestring([(121.540, 25.040), (121.542, 25.040)])
    g3 = wkb_linestring([(121.541, 25.042), (121.5415, 25.0425)])
    legacy_rows = [
        (1, 1, "缺失高架匝道", "國1", "freeway", "freeway_ramp", "forward", 210, 60, 60, 1, 1, 0, 1, 0, 1, 0, 0, None, 0.0, g1, (121.540, 121.542, 25.041, 25.041)),
        (2, 1, "忠孝東路", "台5線", "major_road", "normal", "both", 200, 50, 50, 1, 1, 1, 0, 0, 0, 1, 0, 100, 0.98, g2, (121.540, 121.542, 25.040, 25.040)),
        (3, 3, "測試小巷", "", "lane", "normal", "both", 80, 30, 30, 1, 1, 1, 0, 0, 0, 0, 0, None, 0.0, g3, (121.541, 121.5415, 25.042, 25.0425)),
    ]
    for r in legacy_rows:
        con.execute("INSERT INTO legacy_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", r[:21])
        con.execute("INSERT INTO legacy_links_rtree VALUES (?,?,?,?,?)", (r[0], *r[21]))

    # 3 diff items
    d_rows = [
        (
            1, "miss_ramp_1", "missing_major_or_ramp", "high", 98.5,
            "缺失高架匝道", "原圖資存在但 OSM 未匹配", "缺失高架匝道", 1, None,
            121.541, 25.041, 210, 0,
            json.dumps({"name": "缺失高架匝道", "road_class": "freeway", "oneway": "forward", "allow_scooter": 0}),
            None,
            json.dumps({}),
            g1,
            (121.540, 121.542, 25.041, 25.041),
        ),
        (
            2, "veh_100", "vehicle_access_mismatch", "medium", 75.0,
            "忠孝東路 白牌權限差異", "原圖資白牌可通，OSM 為禁行", "忠孝東路", 2, 100,
            121.541, 25.040, 200, 0,
            json.dumps({"name": "忠孝東路", "oneway": "both", "speed_fwd_kmh": 50, "allow_scooter": 1}),
            json.dumps({"name": "忠孝東路", "oneway": "both", "speed_fwd_kmh": 50, "allow_scooter": 0}),
            json.dumps({"allow_scooter": 1}),
            g2,
            (121.540, 121.542, 25.040, 25.040),
        ),
        (
            3, "new_osm_9", "new_major_in_osm", "low", 20.0,
            "OSM 新闢聯絡道", "OSM 新增主幹道", "新闢聯絡道", None, None,
            121.545, 25.045, 150, 0,
            json.dumps({}),
            json.dumps({"name": "新闢聯絡道", "road_class": "major_road"}),
            json.dumps({}),
            wkb_linestring([(121.544, 25.045), (121.546, 25.045)]),
            (121.544, 121.546, 25.045, 25.045),
        ),
    ]
    for r in d_rows:
        con.execute("INSERT INTO diff_items VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", r[:18])
        con.execute("INSERT INTO diff_rtree VALUES (?,?,?,?,?)", (r[0], *r[18]))

    # Clusters: coarse & medium
    con.execute(
        "INSERT INTO diff_clusters VALUES (?,?,?,?,?,?,?,?,?,?,?)",
        (
            "coarse", "c_tw_north", 121.542, 25.042, 3, 1,
            json.dumps({"missing_major_or_ramp": 1, "vehicle_access_mismatch": 1, "new_major_in_osm": 1}),
            121.50, 25.00, 121.60, 25.10,
        ),
    )
    con.execute(
        "INSERT INTO diff_clusters VALUES (?,?,?,?,?,?,?,?,?,?,?)",
        (
            "medium", "m_tpe", 121.541, 25.0405, 2, 1,
            json.dumps({"missing_major_or_ramp": 1, "vehicle_access_mismatch": 1}),
            121.53, 25.03, 121.55, 25.05,
        ),
    )
    con.commit()
    con.close()


class TestLegacyDiffAPI(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.gpkg = os.path.join(self.tmp.name, "master.gpkg")
        self.ov = os.path.join(self.tmp.name, "custom_overrides.json")
        self.diff_db = os.path.join(self.tmp.name, "legacy_osm_diff.sqlite")
        self.reviews = os.path.join(self.tmp.name, "legacy_diff_reviews.json")
        self.rep_dir = os.path.join(self.tmp.name, "reports")
        with open(self.ov, "w", encoding="utf-8") as f:
            json.dump({}, f)
        _create_master_gpkg(self.gpkg)

        self.engine = ShioriMapEditorEngine(self.gpkg, self.ov)
        self.engine.build_index_sync()
        self.builder = MapBuildRunner("nonexistent.exe", self.gpkg, self.tmp.name)
        self.reports = ReportsStore(reports_dir=self.rep_dir, env_file="")
        self.diff_store = LegacyDiffStore(self.gpkg, db_path=self.diff_db, reviews_path=self.reviews)

        self.srv = FastThreadingHTTPServer(
            ("127.0.0.1", 0),
            make_handler(self.engine, self.builder, reports=self.reports, diff_store=self.diff_store),
        )
        self.port = self.srv.server_address[1]
        self.base = f"http://127.0.0.1:{self.port}"
        self.thr = threading.Thread(target=self.srv.serve_forever, daemon=True)
        self.thr.start()

    def tearDown(self):
        self.srv.shutdown()
        self.srv.server_close()
        self.thr.join(timeout=2)
        self.tmp.cleanup()

    def _get(self, path: str) -> tuple[int, dict]:
        try:
            with urllib.request.urlopen(self.base + path, timeout=5) as resp:
                return resp.status, json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read().decode("utf-8"))

    def _post(self, path: str, body: dict) -> tuple[int, dict]:
        raw = json.dumps(body).encode("utf-8")
        req = urllib.request.Request(
            self.base + path, data=raw, headers={"Content-Type": "application/json"}, method="POST"
        )
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read().decode("utf-8"))

    def test_missing_db_graceful_degradation(self):
        st, sm = self._get("/api/diff/summary")
        self.assertEqual(st, 200)
        self.assertTrue(sm["ok"])
        self.assertFalse(sm["available"])

        st, vp = self._get("/api/diff/viewport?min_lon=121&min_lat=24&max_lon=122&max_lat=26&zoom=16&ghost=1&diffs=1")
        self.assertEqual(st, 200)
        self.assertTrue(vp["ok"])
        self.assertFalse(vp["available"])
        self.assertEqual(vp["ghost"]["features"], [])
        self.assertEqual(vp["diffs"]["features"], [])

    def test_clusters_items_ghost_list_review_live_osm_and_windows_zero_lock(self):
        _create_diff_sqlite(self.diff_db, "v1")

        # 1. Summary
        st, sm = self._get("/api/diff/summary")
        self.assertEqual(st, 200)
        self.assertTrue(sm["available"])
        self.assertEqual(sm["review_counts"]["total"], 3)
        self.assertEqual(sm["review_counts"]["pending_high"], 1)
        self.assertEqual(sm["review_counts"]["pending_default"], 2)

        # 2. Clusters z=9 with dynamic category filtering
        st, c9 = self._get(
            "/api/diff/viewport?min_lon=121&min_lat=24&max_lon=122&max_lat=26&zoom=9&ghost=0&diffs=1"
            "&categories=missing_major_or_ramp,vehicle_access_mismatch"
        )
        self.assertEqual(st, 200)
        self.assertEqual(c9["mode"], "clusters")
        self.assertEqual(len(c9["diffs"]["features"]), 1)
        self.assertEqual(c9["diffs"]["features"][0]["properties"]["count"], 2)

        # 3. Clusters z=12 (medium)
        st, c12 = self._get("/api/diff/viewport?min_lon=121&min_lat=24&max_lon=122&max_lat=26&zoom=12&ghost=0&diffs=1")
        self.assertEqual(st, 200)
        self.assertEqual(c12["mode"], "clusters")
        self.assertEqual(c12["diffs"]["features"][0]["properties"]["zoom_band"], "medium")

        # 4. Ghost tier filtering at z=14.5 (tier <= 1 -> 2 links, excludes tier 3)
        st, g14 = self._get(
            "/api/diff/viewport?min_lon=121.5&min_lat=25.0&max_lon=121.6&max_lat=25.1&zoom=14.5&ghost=1&diffs=0"
        )
        self.assertEqual(st, 200)
        self.assertEqual(g14["ghost_count"], 2)

        # 5. Full z=17 ghost + items
        st, v17 = self._get(
            "/api/diff/viewport?min_lon=121.5&min_lat=25.0&max_lon=121.6&max_lat=25.1&zoom=17&ghost=1&diffs=1"
        )
        self.assertEqual(st, 200)
        self.assertEqual(v17["mode"], "items")
        self.assertEqual(v17["ghost_count"], 3)
        self.assertEqual(v17["diff_count"], 3)
        self.assertEqual(len(v17["diff_points"]["features"]), 3)

        # 6. List filtering & pagination (percent-encoded UTF-8 query)
        q_enc = urllib.parse.quote("匝道")
        st, lst = self._get(f"/api/diff/list?category=missing_major_or_ramp&severity=high&q={q_enc}&status=pending&limit=10&offset=0")
        self.assertEqual(st, 200)
        self.assertEqual(lst["total"], 1)
        self.assertEqual(lst["items"][0]["diff_key"], "miss_ramp_1")

        # bbox list filter excludes item 3 at 121.545
        st, blst = self._get(
            "/api/diff/list?status=all&in_bbox=1&min_lon=121.539&min_lat=25.039&max_lon=121.543&max_lat=25.042"
        )
        self.assertEqual(st, 200)
        self.assertEqual(blst["total"], 2)

        # 7. Item detail reads LIVE GPKG properties after live edit
        upd_res = self.engine.update_link(100, {"allow_scooter": 1}, note="test live")
        self.assertTrue(upd_res["ok"])
        st, det = self._get("/api/diff/item/2")
        self.assertEqual(st, 200)
        self.assertEqual(det["item"]["osm_props_source"], "live_gpkg")
        self.assertEqual(det["item"]["live_osm_props"]["allow_scooter"], 1)
        self.assertEqual(det["item"]["osm_props"]["allow_scooter"], 0)

        # Missing item -> 404 JSON
        st404, _ = self._get("/api/diff/item/99999")
        self.assertEqual(st404, 404)

        # 8. Review persistence & hide_reviewed
        st, rev = self._post("/api/diff/review", {"diff_key": "veh_100", "status": "resolved", "note": "fixed"})
        self.assertEqual(st, 200)
        self.assertTrue(rev["ok"])
        self.assertEqual(rev["review_counts"]["resolved"], 1)
        self.assertEqual(rev["review_counts"]["pending"], 2)

        st, v17h = self._get(
            "/api/diff/viewport?min_lon=121.5&min_lat=25.0&max_lon=121.6&max_lat=25.1&zoom=17&ghost=0&diffs=1&hide_reviewed=1"
        )
        self.assertEqual(st, 200)
        self.assertEqual(v17h["diff_count"], 2)

        # Re-instantiate store -> review still persists!
        store2 = LegacyDiffStore(self.gpkg, db_path=self.diff_db, reviews_path=self.reviews)
        self.assertEqual(store2.get_summary()["review_counts"]["resolved"], 1)

        # 9. Windows zero-lock contract: os.replace immediately after queries MUST succeed!
        replacement = self.diff_db + ".new"
        _create_diff_sqlite(replacement, "v2")
        os.replace(replacement, self.diff_db)

        # Subsequent query immediately sees v2 AND retains review from legacy_diff_reviews.json!
        st, sm2 = self._get("/api/diff/summary")
        self.assertEqual(st, 200)
        self.assertEqual(sm2["summary"]["version"], "v2")
        self.assertEqual(sm2["review_counts"]["resolved"], 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
