"""
Core backend engine for Shiori Visual Road Network Editor.
Provides:
  - Fast SQLite R-Tree sidecar spatial & search index (does NOT alter ShioriOsmMaster.gpkg schema)
  - Full read/write transactions on road_links, road_nodes, turn_restrictions, scooter_two_stage_turns, time_windows
  - Automatic persistent synchronization to custom_overrides.json (schema v2)
  - Full reversible Undo stack
"""
from __future__ import annotations

import collections
import copy
import datetime
import heapq
import json
import math
import os
import sqlite3
import threading
import time
import uuid

from geo_utils import (
    bearing_deg,
    decode_linestring,
    decode_point,
    gpkg_geom_envelope,
    make_turn_arc,
    point_back_from_end,
    polyline_length_m,
    polyline_midpoint_and_heading,
    project_and_split_polyline,
    wgs84_to_twd97,
    wkb_linestring,
    wkb_point,
)

INDEX_SCHEMA_VER = "3"

ROAD_CLASS_TIERS = {
    "freeway": 0,
    "expressway": 0,
    "major_road": 1,
    "arterial": 1,
    "collector": 2,
    "minor_road": 2,
    "local": 3,
    "lane": 3,
    "alley": 3,
    "track": 3,
}

EDITABLE_LINK_FIELDS = {
    "name": str,
    "route_ref": str,
    "road_class": str,
    "road_form": str,
    "oneway": str,
    "speed_fwd_kmh": int,
    "speed_bwd_kmh": int,
    "allow_car": int,
    "allow_bigbike": int,
    "allow_scooter": int,
    "is_elevated": int,
    "is_tunnel": int,
    "is_ramp": int,
    "signal_fwd": int,
    "signal_bwd": int,
    "freeway_connected": int,
    "width_level": int,
    "height_limit_m": float,
    "weight_limit_t": float,
}

OVERRIDE_SECTIONS = (
    "split_links",
    "added_links",
    "geometry_overrides",
    "deleted_links",
    "merged_nodes",
    "link_overrides",
    "two_stage_left_turns",
    "turn_restriction_removals",
    "turn_restrictions",
    "camera_overrides",
    "lane_overrides",
    "junction_groups",
)

JUNCTION_GROUPS_CREATE_TABLE_SQL = """
CREATE TABLE IF NOT EXISTS junction_groups (
    junction_id       INTEGER PRIMARY KEY AUTOINCREMENT,
    name              TEXT NOT NULL DEFAULT '',
    node_ids          TEXT NOT NULL,
    internal_link_ids TEXT NOT NULL DEFAULT '',
    center_lon        REAL NOT NULL,
    center_lat        REAL NOT NULL,
    has_signal        INTEGER NOT NULL DEFAULT 0,
    source            TEXT NOT NULL DEFAULT 'auto_cluster',
    updated_at        TEXT NOT NULL DEFAULT ''
)
"""

JUNCTION_GROUPS_CREATE_INDEX_SQL = (
    "CREATE INDEX IF NOT EXISTS idx_jg_center ON junction_groups(center_lon, center_lat)"
)


def _parse_int_csv(raw: str | None) -> list[int]:
    vals: set[int] = set()
    for tok in str(raw or "").split(","):
        s = tok.strip()
        if s and (s.isdigit() or (s.startswith("-") and s[1:].isdigit())):
            vals.add(int(s))
    return sorted(vals)


def _format_int_csv(vals) -> str:
    return ",".join(str(x) for x in sorted({int(v) for v in vals}))


def _has_junction_groups_table(con: sqlite3.Connection) -> bool:
    return bool(
        con.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='junction_groups'").fetchone()
    )


def _ensure_junction_groups_table(con: sqlite3.Connection) -> None:
    con.execute(JUNCTION_GROUPS_CREATE_TABLE_SQL)
    con.execute(JUNCTION_GROUPS_CREATE_INDEX_SQL)


HIGH_ELEVATED_FORMS = frozenset({
    "expressway_viaduct",
    "freeway_viaduct",
    "arterial_viaduct",
    "overpass",
})
HIGH_ELEVATED_CLASSES = frozenset({
    "freeway",
    "expressway",
})


def _is_high_elevated_link(is_elevated: int, road_form: str | None, road_class: str | None) -> bool:
    if int(is_elevated or 0) != 1:
        return False
    rf = str(road_form or "").strip().lower()
    rc = str(road_class or "").strip().lower()
    return rf in HIGH_ELEVATED_FORMS or rc in HIGH_ELEVATED_CLASSES


def _allowed_dirs(oneway: str | None) -> list[bool]:
    ow = str(oneway or "both").strip().lower()
    if ow == "forward":
        return [True]
    if ow == "backward":
        return [False]
    if ow == "closed":
        return []
    return [True, False]

CAMERA_TYPES = (
    "fixed_speed",
    "mobile_speed",
    "ai_enforcement",
    "red_light",
    "red_light_speed",
    "section_start",
    "section_end",
)

EDITABLE_CAMERA_FIELDS = {
    "camera_type": str,
    "link_id": int,
    "direction": str,
    "offset_m": int,
    "speed_limit_kmh": int,
    "section_length_m": int,
    "paired_camera_id": int,
    "heading_deg": float,
    "road_name": str,
    "enforcement_tags": str,
    "enforcement_label": str,
}


def _today_str() -> str:
    return datetime.date.today().isoformat()


def _new_rule_id(prefix: str) -> str:
    return f"{prefix}_{datetime.datetime.now().strftime('%Y%m%d_%H%M%S')}_{uuid.uuid4().hex[:6]}"


_COMPASS_8 = ("往北", "往東北", "往東", "往東南", "往南", "往西南", "往西", "往西北")


def _bearing_to_compass(deg: float) -> str:
    d = float(deg) % 360.0
    idx = int((d + 22.5) // 45.0) % 8
    return _COMPASS_8[idx]


class ShioriMapEditorEngine:
    def __init__(self, gpkg_path: str, overrides_path: str, index_path: str | None = None):
        self.gpkg_path = os.path.abspath(gpkg_path)
        self.overrides_path = os.path.abspath(overrides_path)
        self.index_path = os.path.abspath(index_path or (self.gpkg_path + ".editor_index.sqlite"))
        self._lock = threading.RLock()
        self._undo_stack: list[dict] = []

        self.index_ready = False
        self.index_building = False
        self.index_progress = 0.0
        self.index_message = "尚未檢查空間索引"
        self.index_error: str | None = None
        self.stats: dict = {}

    # -------------------------------------------------------------------------
    # Sidecar Spatial Index Lifecycle
    # -------------------------------------------------------------------------
    def _gpkg_fingerprint(self) -> tuple[int, int]:
        st = os.stat(self.gpkg_path)
        return int(st.st_size), int(st.st_mtime_ns)

    def _is_index_fresh(self) -> bool:
        if not os.path.exists(self.index_path):
            return False
        try:
            gsize, gmtime = self._gpkg_fingerprint()
            con = sqlite3.connect(self.index_path)
            meta = dict(con.execute("SELECT key, value FROM index_meta").fetchall())
            con.close()
            return (
                meta.get("schema_ver") == INDEX_SCHEMA_VER
                and meta.get("gpkg_size") == str(gsize)
                and meta.get("gpkg_mtime_ns") == str(gmtime)
            )
        except Exception:
            return False

    def _sync_index_fingerprint(self, idx_con: sqlite3.Connection) -> None:
        gsize, gmtime = self._gpkg_fingerprint()
        idx_con.execute("INSERT OR REPLACE INTO index_meta (key, value) VALUES ('gpkg_size', ?)", (str(gsize),))
        idx_con.execute("INSERT OR REPLACE INTO index_meta (key, value) VALUES ('gpkg_mtime_ns', ?)", (str(gmtime),))

    def ensure_index_async(self) -> None:
        if self._is_index_fresh():
            self.index_ready = True
            self.index_progress = 1.0
            self.index_message = "空間索引已就緒"
            self._refresh_stats()
            return
        if self.index_building:
            return
        self.index_building = True
        self.index_ready = False
        self.index_progress = 0.01
        self.index_message = "初次建立高速空間索引中..."
        t = threading.Thread(target=self.build_index_sync, daemon=True)
        t.start()

    def build_index_sync(self) -> None:
        t0 = time.perf_counter()
        self.index_building = True
        self.index_ready = False
        self.index_error = None
        tmp_idx = self.index_path + ".building"
        try:
            if os.path.exists(tmp_idx):
                os.remove(tmp_idx)
            src = sqlite3.connect(self.gpkg_path)
            idx = sqlite3.connect(tmp_idx)
            idx.execute("PRAGMA synchronous = OFF;")
            idx.execute("PRAGMA journal_mode = MEMORY;")
            idx.execute("PRAGMA temp_store = MEMORY;")
            idx.executescript(
                """
                CREATE TABLE index_meta (key TEXT PRIMARY KEY, value TEXT);
                CREATE VIRTUAL TABLE links_rtree USING rtree(id, minX, maxX, minY, maxY);
                CREATE VIRTUAL TABLE nodes_rtree USING rtree(id, minX, maxX, minY, maxY);
                CREATE VIRTUAL TABLE cameras_rtree USING rtree(id, minX, maxX, minY, maxY);
                CREATE TABLE link_meta (link_id INTEGER PRIMARY KEY, tier INTEGER, name TEXT, route_ref TEXT, lon REAL, lat REAL);
                CREATE TABLE camera_meta (camera_id INTEGER PRIMARY KEY, camera_type TEXT, speed_limit_kmh INTEGER, road_name TEXT, enforcement_label TEXT, lon REAL, lat REAL);
                CREATE TABLE tr_link_map (link_id INTEGER, restriction_id INTEGER);
                CREATE TABLE hook_link_map (link_id INTEGER, direction TEXT);
                """
            )

            total_links = src.execute("SELECT COUNT(*) FROM road_links").fetchone()[0]
            total_nodes = src.execute("SELECT COUNT(*) FROM road_nodes").fetchone()[0]

            # 1. Index road_links
            self.index_message = f"正在建立路段空間索引（共 {total_links:,} 條）..."
            rt_batch = []
            meta_batch = []
            done = 0
            for lid, name, rref, rclass, geom in src.execute(
                "SELECT link_id, name, route_ref, road_class, geom FROM road_links"
            ):
                coords = decode_linestring(geom)
                if len(coords) >= 2:
                    xs = [p[0] for p in coords]
                    ys = [p[1] for p in coords]
                    minx, maxx = min(xs), max(xs)
                    miny, maxy = min(ys), max(ys)
                    rt_batch.append((lid, minx, maxx, miny, maxy))
                    tier = ROAD_CLASS_TIERS.get(str(rclass or "local"), 3)
                    mid = coords[len(coords) // 2]
                    meta_batch.append((lid, tier, str(name or ""), str(rref or ""), mid[0], mid[1]))
                done += 1
                if len(rt_batch) >= 20000:
                    idx.executemany("INSERT INTO links_rtree VALUES (?,?,?,?,?)", rt_batch)
                    idx.executemany("INSERT INTO link_meta VALUES (?,?,?,?,?,?)", meta_batch)
                    rt_batch.clear()
                    meta_batch.clear()
                    self.index_progress = 0.05 + 0.55 * (done / max(1, total_links))
            if rt_batch:
                idx.executemany("INSERT INTO links_rtree VALUES (?,?,?,?,?)", rt_batch)
                idx.executemany("INSERT INTO link_meta VALUES (?,?,?,?,?,?)", meta_batch)
                rt_batch.clear()
                meta_batch.clear()

            # 2. Index road_nodes
            self.index_message = f"正在建立路口節點索引（共 {total_nodes:,} 個）..."
            n_batch = []
            done_n = 0
            for nid, geom in src.execute("SELECT node_id, geom FROM road_nodes"):
                pt = decode_point(geom)
                if pt:
                    n_batch.append((nid, pt[0], pt[0], pt[1], pt[1]))
                done_n += 1
                if len(n_batch) >= 30000:
                    idx.executemany("INSERT INTO nodes_rtree VALUES (?,?,?,?,?)", n_batch)
                    n_batch.clear()
                    self.index_progress = 0.60 + 0.25 * (done_n / max(1, total_nodes))
            if n_batch:
                idx.executemany("INSERT INTO nodes_rtree VALUES (?,?,?,?,?)", n_batch)
                n_batch.clear()

            # 3. Index turn_restrictions & scooter_two_stage_turns
            self.index_message = "正在建立禁轉、兩段式待轉與路名搜尋索引..."
            tr_rows = []
            for rid, lpath in src.execute("SELECT restriction_id, link_path FROM turn_restrictions"):
                for tok in str(lpath or "").split(","):
                    tok = tok.strip()
                    if not tok:
                        continue
                    try:
                        tr_rows.append((abs(int(tok)), int(rid)))
                    except ValueError:
                        pass
            idx.executemany("INSERT INTO tr_link_map VALUES (?,?)", tr_rows)

            hook_rows = [
                (int(lid), str(d))
                for lid, d in src.execute("SELECT link_id, direction FROM scooter_two_stage_turns")
            ]
            idx.executemany("INSERT INTO hook_link_map VALUES (?,?)", hook_rows)

            # 4. Index enforcement_cameras (if table exists)
            has_cam_tbl = src.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='enforcement_cameras'"
            ).fetchone()
            if has_cam_tbl:
                self.index_message = "正在建立測速與科技執法空間索引..."
                cam_rt_batch = []
                cam_meta_batch = []
                for cid, ctype, spd, rname, elabel, geom in src.execute(
                    "SELECT camera_id, camera_type, speed_limit_kmh, road_name, enforcement_label, geom FROM enforcement_cameras"
                ):
                    pt = decode_point(geom)
                    if pt:
                        cam_rt_batch.append((int(cid), pt[0], pt[0], pt[1], pt[1]))
                        cam_meta_batch.append(
                            (int(cid), str(ctype or "fixed_speed"), int(spd or 0), str(rname or ""), str(elabel or ""), pt[0], pt[1])
                        )
                if cam_rt_batch:
                    idx.executemany("INSERT INTO cameras_rtree VALUES (?,?,?,?,?)", cam_rt_batch)
                    idx.executemany("INSERT INTO camera_meta VALUES (?,?,?,?,?,?,?)", cam_meta_batch)

            idx.executescript(
                """
                CREATE INDEX idx_link_meta_name ON link_meta(name);
                CREATE INDEX idx_link_meta_rref ON link_meta(route_ref);
                CREATE INDEX idx_cam_meta_road ON camera_meta(road_name);
                CREATE INDEX idx_cam_meta_label ON camera_meta(enforcement_label);
                CREATE INDEX idx_tr_link ON tr_link_map(link_id);
                CREATE INDEX idx_tr_rid ON tr_link_map(restriction_id);
                CREATE INDEX idx_hook_link ON hook_link_map(link_id);
                """
            )
            idx.execute("INSERT OR REPLACE INTO index_meta VALUES ('schema_ver', ?)", (INDEX_SCHEMA_VER,))
            self._sync_index_fingerprint(idx)
            idx.commit()
            idx.close()
            src.close()

            with self._lock:
                os.replace(tmp_idx, self.index_path)
            self._refresh_stats()
            elapsed = time.perf_counter() - t0
            self.index_progress = 1.0
            self.index_ready = True
            self.index_building = False
            self.index_message = f"空間索引建立完成（耗時 {elapsed:.1f} 秒）"
        except Exception as e:
            self.index_error = str(e)
            self.index_building = False
            self.index_ready = False
            self.index_message = f"索引建立失敗：{e}"
            if os.path.exists(tmp_idx):
                try:
                    os.remove(tmp_idx)
                except OSError:
                    pass

    def _refresh_stats(self) -> None:
        con = sqlite3.connect(self.gpkg_path)
        has_cam = con.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='enforcement_cameras'"
        ).fetchone()
        cam_cnt = con.execute("SELECT COUNT(*) FROM enforcement_cameras").fetchone()[0] if has_cam else 0
        jg_cnt = con.execute("SELECT COUNT(*) FROM junction_groups").fetchone()[0] if _has_junction_groups_table(con) else 0
        self.stats = {
            "links": con.execute("SELECT COUNT(*) FROM road_links").fetchone()[0],
            "nodes": con.execute("SELECT COUNT(*) FROM road_nodes").fetchone()[0],
            "turn_restrictions": con.execute("SELECT COUNT(*) FROM turn_restrictions").fetchone()[0],
            "two_stage_turns": con.execute("SELECT COUNT(*) FROM scooter_two_stage_turns").fetchone()[0],
            "cameras": cam_cnt,
            "junction_groups": jg_cnt,
            "gpkg_path": self.gpkg_path,
            "gpkg_name": os.path.basename(self.gpkg_path),
            "overrides_path": self.overrides_path,
        }
        con.close()

    def get_status(self) -> dict:
        ov = self._load_overrides()
        active_rules = sum(
            sum(1 for r in ov.get(sec, []) if r.get("enabled", True))
            for sec in OVERRIDE_SECTIONS
        )
        return {
            "index_ready": self.index_ready,
            "index_building": self.index_building,
            "index_progress": round(self.index_progress, 3),
            "index_message": self.index_message,
            "index_error": self.index_error,
            "stats": self.stats,
            "active_overrides": active_rules,
            "undo_count": len(self._undo_stack),
        }

    # -------------------------------------------------------------------------
    # Overrides File Management (custom_overrides.json, schema v2)
    # -------------------------------------------------------------------------
    def _load_overrides(self) -> dict:
        if not os.path.exists(self.overrides_path):
            return {
                "schema_version": 2,
                "description": "Shiori OSM 台灣自訂路權、幾何與導航規則覆寫檔（重編 OSM 自動重播）",
                **{sec: [] for sec in OVERRIDE_SECTIONS},
            }
        with open(self.overrides_path, "r", encoding="utf-8") as f:
            data = json.load(f)
        data["schema_version"] = 2
        for sec in OVERRIDE_SECTIONS:
            data.setdefault(sec, [])
        return data

    def _save_overrides(self, data: dict) -> None:
        os.makedirs(os.path.dirname(self.overrides_path), exist_ok=True)
        tmp = self.overrides_path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        os.replace(tmp, self.overrides_path)

    def _append_override(self, section: str, rule: dict) -> None:
        data = self._load_overrides()
        data.setdefault(section, []).append(rule)
        self._save_overrides(data)

    # -------------------------------------------------------------------------
    # Viewport Query & Inspection
    # -------------------------------------------------------------------------
    def query_viewport(
        self,
        min_lon: float,
        min_lat: float,
        max_lon: float,
        max_lat: float,
        zoom: float = 16.0,
        include_nodes: bool = False,
        include_tr: bool = True,
        include_cameras: bool = True,
        include_signals: bool = True,
        include_junction_groups: bool = True,
    ) -> dict:
        if not self.index_ready:
            return {"ready": False, "message": self.index_message, "progress": self.index_progress}

        # Filter detail level cleanly by zoom so WebGL stays 60fps
        if zoom < 11.5:
            max_tier, limit = 0, 5000
        elif zoom < 13.5:
            max_tier, limit = 1, 7000
        elif zoom < 14.8:
            max_tier, limit = 2, 9000
        else:
            max_tier, limit = 3, 12000

        with self._lock:
            idx = sqlite3.connect(self.index_path)
            lids = [
                r[0]
                for r in idx.execute(
                    "SELECT r.id FROM links_rtree r JOIN link_meta m ON m.link_id = r.id "
                    "WHERE r.maxX >= ? AND r.minX <= ? AND r.maxY >= ? AND r.minY <= ? AND m.tier <= ? "
                    "LIMIT ?",
                    (min_lon, max_lon, min_lat, max_lat, max_tier, limit),
                )
            ]

            hook_map: dict[int, set[str]] = collections.defaultdict(set)
            tr_rids: set[int] = set()
            tr_count_by_link: dict[int, int] = collections.defaultdict(int)

            for i in range(0, len(lids), 900):
                ch = lids[i : i + 900]
                ph = ",".join("?" for _ in ch)
                for lid, d in idx.execute(f"SELECT link_id, direction FROM hook_link_map WHERE link_id IN ({ph})", ch):
                    hook_map[int(lid)].add(str(d))
                for lid, rid in idx.execute(f"SELECT link_id, restriction_id FROM tr_link_map WHERE link_id IN ({ph})", ch):
                    tr_rids.add(int(rid))
                    tr_count_by_link[int(lid)] += 1

            node_ids = []
            if include_nodes and zoom >= 15.2:
                node_ids = [
                    r[0]
                    for r in idx.execute(
                        "SELECT id FROM nodes_rtree WHERE maxX >= ? AND minX <= ? AND maxY >= ? AND minY <= ? LIMIT 6000",
                        (min_lon, max_lon, min_lat, max_lat),
                    )
                ]
            cam_ids = []
            if include_cameras and zoom >= 10.5:
                cam_ids = [
                    r[0]
                    for r in idx.execute(
                        "SELECT id FROM cameras_rtree WHERE maxX >= ? AND minX <= ? AND maxY >= ? AND minY <= ? LIMIT 2000",
                        (min_lon, max_lon, min_lat, max_lat),
                    )
                ]
            idx.close()

            con = sqlite3.connect(self.gpkg_path)
            link_features = []
            hook_features = []
            signal_nodes: dict[int, dict] = {}
            coords_cache: dict[int, list[tuple[float, float]]] = {}
            name_cache: dict[int, str] = {}

            for i in range(0, len(lids), 900):
                ch = lids[i : i + 900]
                ph = ",".join("?" for _ in ch)
                rows = con.execute(
                    f"SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
                    f"length_m, speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
                    f"is_elevated, is_tunnel, is_ramp, signal_fwd, signal_bwd, freeway_connected, "
                    f"width_level, height_limit_m, weight_limit_t, source, updated_at, geom "
                    f"FROM road_links WHERE link_id IN ({ph})",
                    ch,
                ).fetchall()
                for r in rows:
                    coords = decode_linestring(r[25])
                    if len(coords) < 2:
                        continue
                    lid = int(r[0])
                    coords_cache[lid] = coords
                    name_cache[lid] = str(r[3] or r[4] or f"#{lid}")
                    hs = hook_map.get(lid, set())
                    ow = str(r[7] or "both")
                    # Visual arrow direction: +1 forward, -1 backward, 0 both/closed
                    ow_dir = 1 if ow == "forward" else (-1 if ow == "backward" else 0)
                    # Build arrow geometry aligned with traffic flow if backward
                    geom_coords = [[round(p[0], 6), round(p[1], 6)] for p in coords]
                    link_features.append(
                        {
                            "type": "Feature",
                            "id": lid,
                            "geometry": {"type": "LineString", "coordinates": geom_coords},
                            "properties": {
                                "link_id": lid,
                                "from_node": int(r[1]),
                                "to_node": int(r[2]),
                                "name": str(r[3] or ""),
                                "route_ref": str(r[4] or ""),
                                "road_class": str(r[5] or "local"),
                                "road_form": str(r[6] or "normal"),
                                "oneway": ow,
                                "ow_dir": ow_dir,
                                "length_m": int(r[8] or 0),
                                "speed_fwd_kmh": int(r[9] or 40),
                                "speed_bwd_kmh": int(r[10] or 40),
                                "allow_car": int(r[11] or 0),
                                "allow_bigbike": int(r[12] or 0),
                                "allow_scooter": int(r[13] or 0),
                                "is_elevated": int(r[14] or 0),
                                "is_tunnel": int(r[15] or 0),
                                "is_ramp": int(r[16] or 0),
                                "signal_fwd": int(r[17] or 0),
                                "signal_bwd": int(r[18] or 0),
                                "freeway_connected": int(r[19] or 0),
                                "width_level": int(r[20] or 2),
                                "height_limit_m": float(r[21] or 0.0),
                                "weight_limit_t": float(r[22] or 0.0),
                                "source": str(r[23] or ""),
                                "updated_at": str(r[24] or ""),
                                "has_2stage_fwd": "forward" in hs,
                                "has_2stage_bwd": "backward" in hs,
                                "tr_count": tr_count_by_link.get(lid, 0),
                                "is_custom": str(r[23] or "").startswith("manual") or str(r[23] or "") == "custom_override",
                            },
                        }
                    )
                    if zoom >= 14.8 and hs:
                        for d in hs:
                            hlon, hlat, hbrg = point_back_from_end(coords, dist_m=11.0, forward=(d == "forward"))
                            hook_features.append(
                                {
                                    "type": "Feature",
                                    "geometry": {"type": "Point", "coordinates": [round(hlon, 6), round(hlat, 6)]},
                                    "properties": {
                                        "link_id": lid,
                                        "direction": d,
                                        "bearing": round(hbrg, 1),
                                        "road": name_cache[lid],
                                    },
                                }
                            )
                    if include_signals and zoom >= 15.0:
                        sig_f = int(r[17] or 0)
                        sig_b = int(r[18] or 0)
                        tier_val = ROAD_CLASS_TIERS.get(str(r[5] or "local"), 3)
                        if sig_f == 1:
                            snid = int(r[2])
                            spt = coords[-1]
                            rec = signal_nodes.get(snid)
                            if rec is None:
                                rec = {
                                    "node_id": snid,
                                    "lon": spt[0],
                                    "lat": spt[1],
                                    "link_ids": [],
                                    "names": [],
                                    "best_tier": 99,
                                    "primary_link_id": lid,
                                }
                                signal_nodes[snid] = rec
                            if lid not in rec["link_ids"]:
                                rec["link_ids"].append(lid)
                            rnm = str(r[3] or r[4] or "").strip()
                            if rnm and rnm not in rec["names"]:
                                rec["names"].append(rnm)
                            if tier_val < rec["best_tier"]:
                                rec["best_tier"] = tier_val
                                rec["primary_link_id"] = lid
                        if sig_b == 1:
                            snid = int(r[1])
                            spt = coords[0]
                            rec = signal_nodes.get(snid)
                            if rec is None:
                                rec = {
                                    "node_id": snid,
                                    "lon": spt[0],
                                    "lat": spt[1],
                                    "link_ids": [],
                                    "names": [],
                                    "best_tier": 99,
                                    "primary_link_id": lid,
                                }
                                signal_nodes[snid] = rec
                            if lid not in rec["link_ids"]:
                                rec["link_ids"].append(lid)
                            rnm = str(r[3] or r[4] or "").strip()
                            if rnm and rnm not in rec["names"]:
                                rec["names"].append(rnm)
                            if tier_val < rec["best_tier"]:
                                rec["best_tier"] = tier_val
                                rec["primary_link_id"] = lid

            # Nodes
            node_features = []
            if node_ids:
                for i in range(0, len(node_ids), 900):
                    ch = node_ids[i : i + 900]
                    ph = ",".join("?" for _ in ch)
                    for nid, geom in con.execute(f"SELECT node_id, geom FROM road_nodes WHERE node_id IN ({ph})", ch):
                        pt = decode_point(geom)
                        if pt:
                            node_features.append(
                                {
                                    "type": "Feature",
                                    "id": int(nid),
                                    "geometry": {"type": "Point", "coordinates": [round(pt[0], 6), round(pt[1], 6)]},
                                    "properties": {"node_id": int(nid)},
                                }
                            )

            # Turn restriction visual arcs (zoom >= 15.5)
            tr_features = []
            if include_tr and zoom >= 15.5 and tr_rids:
                tw_map = {
                    int(w): (str(df or "01-01"), str(dt or "12-31"), str(tf or ""), str(tt or ""))
                    for w, df, dt, tf, tt in con.execute(
                        "SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"
                    )
                }
                _all7 = {"mon", "tue", "wed", "thu", "fri", "sat", "sun"}
                rlist = list(tr_rids)[:1200]
                for i in range(0, len(rlist), 900):
                    ch = rlist[i : i + 900]
                    ph = ",".join("?" for _ in ch)
                    for rid, rtype, lpath, ac, ab, asc, days_s, tw_s, src in con.execute(
                        f"SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, "
                        f"applies_scooter, days, time_window_ids, source FROM turn_restrictions WHERE restriction_id IN ({ph})",
                        ch,
                    ):
                        toks = [t.strip() for t in str(lpath or "").split(",") if t.strip()]
                        if len(toks) < 2:
                            continue
                        try:
                            lid_from = abs(int(toks[0]))
                            fwd_from = not toks[0].startswith("-")
                            lid_to = abs(int(toks[-1]))
                            fwd_to = not toks[-1].startswith("-")
                        except ValueError:
                            continue
                        c_from = coords_cache.get(lid_from)
                        c_to = coords_cache.get(lid_to)
                        if not c_from or not c_to:
                            continue
                        arc = make_turn_arc(c_from, fwd_from, c_to, fwd_to)
                        veh_tags = []
                        if ac:
                            veh_tags.append("汽")
                        if ab:
                            veh_tags.append("重")
                        if asc:
                            veh_tags.append("白")
                        tw_labels = []
                        for x in str(tw_s or "").split(","):
                            if x.strip().isdigit() and int(x) in tw_map:
                                df, dt, tf, tt = tw_map[int(x)]
                                is_full_year = (df in ("", "01-01")) and (dt in ("", "12-31"))
                                is_full_day = (tf in ("00:00", "0:00")) and (tt in ("24:00", "23:59", "23:59:59"))
                                if is_full_year and is_full_day:
                                    continue
                                if is_full_year:
                                    tw_labels.append(f"{tf}-{tt}")
                                else:
                                    tw_labels.append(f"{df}~{dt} {tf}-{tt}")
                        days_clean = str(days_s or "all").strip() or "all"
                        day_toks = {d.strip().lower() for d in days_clean.split(",") if d.strip()}
                        is_all_days = (days_clean.lower() == "all") or (day_toks == _all7)
                        is_timed = bool(tw_labels) or (not is_all_days)
                        tr_features.append(
                            {
                                "type": "Feature",
                                "id": int(rid),
                                "geometry": {"type": "LineString", "coordinates": arc},
                                "properties": {
                                    "restriction_id": int(rid),
                                    "rule_type": str(rtype or "no_turn"),
                                    "link_path": str(lpath),
                                    "from_link": lid_from,
                                    "to_link": lid_to,
                                    "from_name": name_cache.get(lid_from, f"#{lid_from}"),
                                    "to_name": name_cache.get(lid_to, f"#{lid_to}"),
                                    "applies_car": int(ac or 0),
                                    "applies_bigbike": int(ab or 0),
                                    "applies_scooter": int(asc or 0),
                                    "vehicles": "/".join(veh_tags) or "無",
                                    "days": "all" if is_all_days else days_clean,
                                    "time_windows_text": ", ".join(tw_labels) if tw_labels else "全天",
                                    "is_timed": is_timed,
                                    "source": str(src or ""),
                                },
                            }
                        )

            # Enforcement cameras
            camera_features = []
            if cam_ids:
                for i in range(0, len(cam_ids), 900):
                    ch = cam_ids[i : i + 900]
                    ph = ",".join("?" for _ in ch)
                    for cr in con.execute(
                        f"SELECT camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, "
                        f"section_length_m, paired_camera_id, heading_deg, road_name, enforcement_tags, "
                        f"enforcement_label, source, updated_at, geom "
                        f"FROM enforcement_cameras WHERE camera_id IN ({ph})",
                        ch,
                    ):
                        pt = decode_point(cr[14])
                        if not pt:
                            continue
                        spd_val = int(cr[5] or 0)
                        camera_features.append(
                            {
                                "type": "Feature",
                                "id": int(cr[0]),
                                "geometry": {"type": "Point", "coordinates": [round(pt[0], 6), round(pt[1], 6)]},
                                "properties": {
                                    "camera_id": int(cr[0]),
                                    "camera_type": str(cr[1] or "fixed_speed"),
                                    "link_id": int(cr[2] or 0),
                                    "direction": str(cr[3] or "forward"),
                                    "offset_m": int(cr[4] or 0),
                                    "speed_limit_kmh": spd_val,
                                    "speed_label": str(spd_val) if spd_val > 0 else ("AI" if cr[1] == "ai_enforcement" else ""),
                                    "section_length_m": int(cr[6] or 0),
                                    "paired_camera_id": int(cr[7] or 0),
                                    "heading_deg": round(float(cr[8] or 0.0), 1),
                                    "road_name": str(cr[9] or ""),
                                    "enforcement_tags": str(cr[10] or ""),
                                    "enforcement_label": str(cr[11] or ""),
                                    "source": str(cr[12] or ""),
                                    "updated_at": str(cr[13] or ""),
                                    "lon": round(pt[0], 6),
                                    "lat": round(pt[1], 6),
                                },
                            }
                        )

            # Junction groups (query padded bbox so member nodes near viewport edge are suppressed cleanly)
            jg_features = []
            suppressed_signal_nodes: set[int] = set()
            if (include_junction_groups or include_signals) and zoom >= 14.0 and _has_junction_groups_table(con):
                pad = 0.0012  # ~120m > 90m max group span
                jg_rows = con.execute(
                    "SELECT junction_id, name, node_ids, internal_link_ids, center_lon, center_lat, "
                    "has_signal, source, updated_at FROM junction_groups "
                    "WHERE center_lon BETWEEN ? AND ? AND center_lat BETWEEN ? AND ? LIMIT 2000",
                    (min_lon - pad, max_lon + pad, min_lat - pad, max_lat + pad),
                ).fetchall()
                all_jg_nids: set[int] = set()
                parsed_jgs: list[tuple] = []
                for jr in jg_rows:
                    nids = _parse_int_csv(jr[2])
                    ilids = _parse_int_csv(jr[3])
                    suppressed_signal_nodes.update(nids)
                    all_jg_nids.update(nids)
                    parsed_jgs.append((jr, nids, ilids))

                jg_node_coord_map: dict[int, list[float]] = {}
                if all_jg_nids:
                    nid_list = sorted(all_jg_nids)
                    for i in range(0, len(nid_list), 900):
                        ch = nid_list[i : i + 900]
                        ph = ",".join("?" for _ in ch)
                        for nid, ngeom in con.execute(f"SELECT node_id, geom FROM road_nodes WHERE node_id IN ({ph})", ch):
                            npt = decode_point(ngeom)
                            if npt:
                                jg_node_coord_map[int(nid)] = [round(npt[0], 6), round(npt[1], 6)]

                for jr, nids, ilids in parsed_jgs:
                    clon, clat = float(jr[4]), float(jr[5])
                    # Include feature if center or any member node lies inside viewport
                    ncoords = [jg_node_coord_map[n] for n in nids if n in jg_node_coord_map]
                    in_view = (min_lon <= clon <= max_lon and min_lat <= clat <= max_lat) or any(
                        min_lon <= pt[0] <= max_lon and min_lat <= pt[1] <= max_lat for pt in ncoords
                    )
                    if not in_view:
                        continue
                    jg_features.append(
                        {
                            "type": "Feature",
                            "id": int(jr[0]),
                            "geometry": {"type": "Point", "coordinates": [round(clon, 6), round(clat, 6)]},
                            "properties": {
                                "junction_id": int(jr[0]),
                                "name": str(jr[1] or ""),
                                "node_ids": nids,
                                "internal_link_ids": ilids,
                                "has_signal": int(jr[6] or 0),
                                "source": str(jr[7] or "auto_cluster"),
                                "updated_at": str(jr[8] or ""),
                                "node_coords": ncoords,
                                "node_count": len(nids),
                                "internal_link_count": len(ilids),
                            },
                        }
                    )

            con.close()

            signal_features = [
                {
                    "type": "Feature",
                    "id": rec["node_id"],
                    "geometry": {"type": "Point", "coordinates": [round(rec["lon"], 6), round(rec["lat"], 6)]},
                    "properties": {
                        "node_id": rec["node_id"],
                        "primary_link_id": rec["primary_link_id"],
                        "link_ids": rec["link_ids"],
                        "road_names": " × ".join(rec["names"][:3]) if rec["names"] else f"路口 #{rec['node_id']}",
                        "signal_count": len(rec["link_ids"]),
                    },
                }
                for rec in signal_nodes.values()
                if rec["node_id"] not in suppressed_signal_nodes
            ]
            unified_jg_signals = sum(1 for jf in jg_features if int(jf["properties"].get("has_signal", 0)) == 1)

        return {
            "ready": True,
            "truncated": len(lids) >= limit,
            "link_count": len(link_features),
            "camera_count": len(camera_features),
            "signal_count": len(signal_features) + (unified_jg_signals if include_signals and zoom >= 15.0 else 0),
            "junction_group_count": len(jg_features),
            "links": {"type": "FeatureCollection", "features": link_features},
            "nodes": {"type": "FeatureCollection", "features": node_features},
            "hooks": {"type": "FeatureCollection", "features": hook_features},
            "turn_restrictions": {"type": "FeatureCollection", "features": tr_features},
            "cameras": {"type": "FeatureCollection", "features": camera_features},
            "signals": {"type": "FeatureCollection", "features": signal_features},
            "junction_groups": {"type": "FeatureCollection", "features": jg_features},
        }

    get_viewport_data = query_viewport

    def get_link_detail(self, link_id: int) -> dict | None:
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            r = con.execute(
                "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
                "length_m, speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
                "is_elevated, is_tunnel, is_ramp, signal_fwd, signal_bwd, freeway_connected, "
                "width_level, height_limit_m, weight_limit_t, source, updated_at, geom "
                "FROM road_links WHERE link_id = ?",
                (link_id,),
            ).fetchone()
            if not r:
                con.close()
                return None

            coords = decode_linestring(r[25])
            from_node, to_node = int(r[1]), int(r[2])
            self_name = str(r[3] or "").strip()

            # Compute overall forward/backward bearing & Chinese compass direction
            if len(coords) >= 2:
                if abs(coords[0][0] - coords[-1][0]) > 1e-7 or abs(coords[0][1] - coords[-1][1]) > 1e-7:
                    fwd_bearing_deg = round(bearing_deg(coords[0][0], coords[0][1], coords[-1][0], coords[-1][1]), 1)
                else:
                    fwd_bearing_deg = round(bearing_deg(coords[0][0], coords[0][1], coords[1][0], coords[1][1]), 1)
            else:
                fwd_bearing_deg = 0.0
            bwd_bearing_deg = round((fwd_bearing_deg + 180.0) % 360.0, 1)
            fwd_compass = _bearing_to_compass(fwd_bearing_deg)
            bwd_compass = _bearing_to_compass(bwd_bearing_deg)

            # Incident links sharing either endpoint (with compass direction away from shared node)
            incident_rows = con.execute(
                "SELECT link_id, from_node, to_node, name, route_ref, road_class, oneway, geom "
                "FROM road_links WHERE (from_node IN (?, ?) OR to_node IN (?, ?)) AND link_id != ?",
                (from_node, to_node, from_node, to_node, link_id),
            ).fetchall()
            incidents = []
            from_cands: list[tuple[int, int, str]] = []
            to_cands: list[tuple[int, int, str]] = []
            for ir in incident_rows:
                i_lid = int(ir[0])
                i_u, i_v = int(ir[1]), int(ir[2])
                i_name_raw = str(ir[3] or "").strip()
                i_rref = str(ir[4] or "").strip()
                i_disp = i_name_raw or i_rref or f"#{i_lid}"
                i_rclass = str(ir[5] or "")
                i_tier = ROAD_CLASS_TIERS.get(i_rclass, 3)
                i_coords = decode_linestring(ir[7])
                shared_at = "to_node" if (i_u == to_node or i_v == to_node) else "from_node"
                shared_nid = to_node if shared_at == "to_node" else from_node
                i_compass = ""
                if len(i_coords) >= 2:
                    if i_u == shared_nid:
                        ib = bearing_deg(i_coords[0][0], i_coords[0][1], i_coords[-1][0], i_coords[-1][1])
                    else:
                        ib = bearing_deg(i_coords[-1][0], i_coords[-1][1], i_coords[0][0], i_coords[0][1])
                    i_compass = _bearing_to_compass(ib)
                incidents.append(
                    {
                        "link_id": i_lid,
                        "from_node": i_u,
                        "to_node": i_v,
                        "name": i_disp,
                        "road_class": i_rclass,
                        "oneway": str(ir[6] or "both"),
                        "shared_at": shared_at,
                        "compass": i_compass,
                    }
                )
                cand_label = i_name_raw or i_rref
                if cand_label:
                    same_penalty = 1 if (self_name and cand_label == self_name) else 0
                    if i_u == from_node or i_v == from_node:
                        from_cands.append((same_penalty, i_tier, cand_label))
                    if i_u == to_node or i_v == to_node:
                        to_cands.append((same_penalty, i_tier, cand_label))

            from_cands.sort(key=lambda x: (x[0], x[1], x[2]))
            to_cands.sort(key=lambda x: (x[0], x[1], x[2]))
            from_cross_name = from_cands[0][2] if from_cands else ""
            to_cross_name = to_cands[0][2] if to_cands else ""
            fwd_cross_part = f"・朝{to_cross_name}" if to_cross_name else ""
            bwd_cross_part = f"・朝{from_cross_name}" if from_cross_name else ""
            fwd_label = f"正向（{fwd_compass}{fwd_cross_part}，A→B）"
            bwd_label = f"反向（{bwd_compass}{bwd_cross_part}，B→A）"

            # Two-stage turns on this link
            hooks = [
                {"id": int(hr[0]), "direction": str(hr[1]), "source": str(hr[2] or "")}
                for hr in con.execute(
                    "SELECT id, direction, source FROM scooter_two_stage_turns WHERE link_id = ?", (link_id,)
                ).fetchall()
            ]

            # Turn restrictions touching this link (via sidecar index if ready)
            tr_ids = []
            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                tr_ids = [
                    x[0] for x in idx.execute("SELECT DISTINCT restriction_id FROM tr_link_map WHERE link_id = ?", (link_id,))
                ]
                idx.close()
            else:
                pat1 = f"+{link_id}"
                pat2 = f"-{link_id}"
                for rid, lpath in con.execute("SELECT restriction_id, link_path FROM turn_restrictions"):
                    toks = [t.strip() for t in str(lpath or "").split(",")]
                    if pat1 in toks or pat2 in toks:
                        tr_ids.append(int(rid))

            tw_map = {
                int(w): {"window_id": int(w), "date_from": df, "date_to": dt, "time_from": tf, "time_to": tt}
                for w, df, dt, tf, tt in con.execute(
                    "SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"
                )
            }

            turn_restrictions = []
            if tr_ids:
                ph = ",".join("?" for _ in tr_ids)
                for tr in con.execute(
                    f"SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, "
                    f"applies_scooter, days, time_window_ids, source FROM turn_restrictions WHERE restriction_id IN ({ph})",
                    tr_ids,
                ).fetchall():
                    toks = [t.strip() for t in str(tr[2] or "").split(",") if t.strip()]
                    lids_in_path = [abs(int(t)) for t in toks if t[1:].isdigit() or t.isdigit()]
                    names_map = {}
                    if lids_in_path:
                        ph2 = ",".join("?" for _ in lids_in_path)
                        for lid_p, nm, rr in con.execute(
                            f"SELECT link_id, name, route_ref FROM road_links WHERE link_id IN ({ph2})", lids_in_path
                        ):
                            names_map[int(lid_p)] = str(nm or rr or f"#{lid_p}")
                    tws = [
                        tw_map[int(x)]
                        for x in str(tr[7] or "").split(",")
                        if x.strip().isdigit() and int(x) in tw_map
                    ]
                    eff_tws = [
                        w
                        for w in tws
                        if not (
                            str(w.get("date_from") or "01-01") in ("", "01-01")
                            and str(w.get("date_to") or "12-31") in ("", "12-31")
                            and str(w.get("time_from") or "") in ("00:00", "0:00")
                            and str(w.get("time_to") or "") in ("24:00", "23:59", "23:59:59")
                        )
                    ]
                    days_raw = str(tr[6] or "all").strip() or "all"
                    day_toks = {d.strip().lower() for d in days_raw.split(",") if d.strip()}
                    is_all_days = (days_raw.lower() == "all") or (day_toks == {"mon", "tue", "wed", "thu", "fri", "sat", "sun"})
                    is_timed_tr = bool(eff_tws) or (not is_all_days)
                    tw_text = (
                        "、".join(
                            (
                                f"{w['time_from']}–{w['time_to']}"
                                if str(w.get("date_from") or "01-01") in ("", "01-01")
                                and str(w.get("date_to") or "12-31") in ("", "12-31")
                                else f"{w['date_from']}~{w['date_to']} {w['time_from']}–{w['time_to']}"
                            )
                            for w in eff_tws
                        )
                        if eff_tws
                        else "全天"
                    )
                    turn_restrictions.append(
                        {
                            "restriction_id": int(tr[0]),
                            "rule_type": str(tr[1] or "no_turn"),
                            "link_path": str(tr[2]),
                            "path_labels": [names_map.get(abs(int(t)), t) for t in toks],
                            "applies_car": int(tr[3] or 0),
                            "applies_bigbike": int(tr[4] or 0),
                            "applies_scooter": int(tr[5] or 0),
                            "days": "all" if is_all_days else days_raw,
                            "time_window_ids": str(tr[7] or ""),
                            "time_windows": eff_tws,
                            "time_windows_text": tw_text,
                            "is_timed": is_timed_tr,
                            "source": str(tr[8] or ""),
                        }
                    )

            # Lane connections (tagged with travel direction 'fwd' = A->B exit at to_node, 'bwd' = B->A exit at from_node)
            inc_dir_map = {
                int(inc["link_id"]): ("fwd" if inc["shared_at"] == "to_node" else "bwd")
                for inc in incidents
            }
            link_oneway = str(r[7] or "both")
            default_lc_dir = "bwd" if link_oneway == "bwd" else "fwd"
            lanes = []
            for lr in con.execute(
                "SELECT id, first_lane, lane_count, lane_arrows, to_link_ids, source "
                "FROM lane_connections WHERE from_link_id = ? ORDER BY first_lane, id LIMIT 100",
                (link_id,),
            ).fetchall():
                to_raw = str(lr[4] or "").strip()
                lc_dir = default_lc_dir
                for tok in to_raw.split(","):
                    ts = tok.strip().lstrip("-")
                    if ts.isdigit() and int(ts) in inc_dir_map:
                        lc_dir = inc_dir_map[int(ts)]
                        break
                lanes.append(
                    {
                        "id": int(lr[0]),
                        "first_lane": int(lr[1]),
                        "lane_count": int(lr[2]),
                        "lane_arrows": str(lr[3] or ""),
                        "to_link_ids": to_raw,
                        "direction": lc_dir,
                        "source": str(lr[5] or ""),
                    }
                )
            # Associated junction groups (if table exists)
            link_jgs = []
            if _has_junction_groups_table(con):
                for jr in con.execute(
                    "SELECT junction_id, name, node_ids, internal_link_ids, has_signal, source FROM junction_groups"
                ).fetchall():
                    jnids = _parse_int_csv(jr[2])
                    jilids = _parse_int_csv(jr[3])
                    if from_node in jnids or to_node in jnids or link_id in jilids:
                        link_jgs.append(
                            {
                                "junction_id": int(jr[0]),
                                "name": str(jr[1] or ""),
                                "has_signal": int(jr[4] or 0),
                                "source": str(jr[5] or ""),
                                "is_internal": link_id in jilids,
                            }
                        )
            from_node_degree = 1 + sum(
                1 for inc in incidents if inc["from_node"] == from_node or inc["to_node"] == from_node
            )
            to_node_degree = 1 + sum(
                1 for inc in incidents if inc["from_node"] == to_node or inc["to_node"] == to_node
            )
            con.close()

        return {
            "link_id": int(r[0]),
            "from_node": from_node,
            "to_node": to_node,
            "from_node_degree": from_node_degree,
            "to_node_degree": to_node_degree,
            "name": str(r[3] or ""),
            "route_ref": str(r[4] or ""),
            "road_class": str(r[5] or "local"),
            "road_form": str(r[6] or "normal"),
            "oneway": str(r[7] or "both"),
            "length_m": int(r[8] or 0),
            "speed_fwd_kmh": int(r[9] or 40),
            "speed_bwd_kmh": int(r[10] or 40),
            "allow_car": int(r[11] or 0),
            "allow_bigbike": int(r[12] or 0),
            "allow_scooter": int(r[13] or 0),
            "is_elevated": int(r[14] or 0),
            "is_tunnel": int(r[15] or 0),
            "is_ramp": int(r[16] or 0),
            "signal_fwd": int(r[17] or 0),
            "signal_bwd": int(r[18] or 0),
            "freeway_connected": int(r[19] or 0),
            "width_level": int(r[20] or 2),
            "height_limit_m": float(r[21] or 0.0),
            "weight_limit_t": float(r[22] or 0.0),
            "source": str(r[23] or ""),
            "updated_at": str(r[24] or ""),
            "coords": [[round(p[0], 7), round(p[1], 7)] for p in coords],
            "fwd_bearing_deg": fwd_bearing_deg,
            "bwd_bearing_deg": bwd_bearing_deg,
            "fwd_compass": fwd_compass,
            "bwd_compass": bwd_compass,
            "from_cross_name": from_cross_name,
            "to_cross_name": to_cross_name,
            "fwd_label": fwd_label,
            "bwd_label": bwd_label,
            "incidents": incidents,
            "hooks": hooks,
            "turn_restrictions": turn_restrictions,
            "lanes": lanes,
            "junction_groups": link_jgs,
        }

    def get_camera_detail(self, camera_id: int) -> dict | None:
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            r = con.execute(
                "SELECT camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, "
                "section_length_m, paired_camera_id, heading_deg, road_name, enforcement_tags, "
                "enforcement_label, source, updated_at, geom "
                "FROM enforcement_cameras WHERE camera_id = ?",
                (int(camera_id),),
            ).fetchone()
            con.close()
            if not r:
                return None
            pt = decode_point(r[14]) or (121.54, 25.04)
            return {
                "camera_id": int(r[0]),
                "camera_type": str(r[1] or "fixed_speed"),
                "link_id": int(r[2] or 0),
                "direction": str(r[3] or "forward"),
                "offset_m": int(r[4] or 0),
                "speed_limit_kmh": int(r[5] or 0),
                "section_length_m": int(r[6] or 0),
                "paired_camera_id": int(r[7] or 0),
                "heading_deg": round(float(r[8] or 0.0), 1),
                "road_name": str(r[9] or ""),
                "enforcement_tags": str(r[10] or ""),
                "enforcement_label": str(r[11] or ""),
                "source": str(r[12] or ""),
                "updated_at": str(r[13] or ""),
                "lon": round(pt[0], 7),
                "lat": round(pt[1], 7),
            }

    # -------------------------------------------------------------------------
    # Search (Coordinates / Camera ID / Link ID / Node ID / Road / Camera / POI)
    # -------------------------------------------------------------------------
    def search(self, q: str) -> list[dict]:
        q = (q or "").strip()
        if not q:
            return []

        # 1. Coordinates: "25.0419, 121.5438" or "25.0419 121.5438"
        parts = [p.strip() for p in q.replace("，", ",").replace(",", " ").split() if p.strip()]
        if len(parts) == 2:
            try:
                a, b = float(parts[0]), float(parts[1])
                if 18.0 <= a <= 28.0 and 115.0 <= b <= 125.0:
                    return [{"type": "coord", "label": f"座標 {a:.6f}, {b:.6f}", "lat": a, "lon": b}]
                if 18.0 <= b <= 28.0 and 115.0 <= a <= 125.0:
                    return [{"type": "coord", "label": f"座標 {b:.6f}, {a:.6f}", "lat": b, "lon": a}]
            except ValueError:
                pass

        low = q.lower()
        out: list[dict] = []

        # 2. Direct Camera ID: "cam:6933" or "camera:6933"
        if low.startswith("cam:") or low.startswith("camera:"):
            num_s = low.split(":", 1)[1].strip().lstrip("#")
            if num_s.isdigit():
                cam = self.get_camera_detail(int(num_s))
                if cam:
                    spd_s = f" {cam['speed_limit_kmh']}km/h" if cam["speed_limit_kmh"] > 0 else ""
                    return [
                        {
                            "type": "camera",
                            "camera_id": cam["camera_id"],
                            "label": f"📷 測速 #{cam['camera_id']} {cam['road_name'] or '(無路名)'}{spd_s} [{cam['camera_type']}]",
                            "lon": round(cam["lon"], 6),
                            "lat": round(cam["lat"], 6),
                        }
                    ]
                return []

        # 3. Link ID / pure integer: "link:12345" or "#12345" or pure digits (also checks camera_id!)
        if low.startswith("link:") or low.startswith("#") or q.isdigit():
            num_s = low.replace("link:", "").lstrip("#")
            if num_s.isdigit():
                num_i = int(num_s)
                con = sqlite3.connect(self.gpkg_path)
                row = con.execute(
                    "SELECT link_id, name, route_ref, road_class, geom FROM road_links WHERE link_id = ?", (num_i,)
                ).fetchone()
                if row:
                    coords = decode_linestring(row[4])
                    mid = coords[len(coords) // 2] if coords else (121.54, 25.04)
                    out.append(
                        {
                            "type": "link",
                            "link_id": int(row[0]),
                            "label": f"路段 #{row[0]} {row[1] or row[2] or '(無路名)'} [{row[3]}]",
                            "lon": round(mid[0], 6),
                            "lat": round(mid[1], 6),
                        }
                    )
                if not low.startswith("link:"):
                    crow = con.execute(
                        "SELECT camera_id, camera_type, speed_limit_kmh, road_name, geom FROM enforcement_cameras WHERE camera_id = ?",
                        (num_i,),
                    ).fetchone()
                    if crow:
                        pt = decode_point(crow[4])
                        if pt:
                            spd_s = f" {crow[2]}km/h" if int(crow[2] or 0) > 0 else ""
                            out.append(
                                {
                                    "type": "camera",
                                    "camera_id": int(crow[0]),
                                    "label": f"📷 測速 #{crow[0]} {crow[3] or '(無路名)'}{spd_s} [{crow[1]}]",
                                    "lon": round(pt[0], 6),
                                    "lat": round(pt[1], 6),
                                }
                            )
                con.close()
                if out:
                    return out

        # 4. Node ID: "node:12345"
        if low.startswith("node:"):
            num_s = low.replace("node:", "").strip()
            if num_s.isdigit():
                nid = int(num_s)
                con = sqlite3.connect(self.gpkg_path)
                row = con.execute("SELECT node_id, geom FROM road_nodes WHERE node_id = ?", (nid,)).fetchone()
                con.close()
                if row:
                    pt = decode_point(row[1])
                    if pt:
                        return [
                            {
                                "type": "node",
                                "node_id": int(row[0]),
                                "label": f"節點 #{row[0]}",
                                "lon": round(pt[0], 6),
                                "lat": round(pt[1], 6),
                            }
                        ]

        like_pat = f"%{q}%"

        # 5. Road name / route_ref & Enforcement cameras via sidecar index
        if self.index_ready:
            idx = sqlite3.connect(self.index_path)
            rows = idx.execute(
                "SELECT name, route_ref, COUNT(*), AVG(lon), AVG(lat), MIN(link_id) "
                "FROM link_meta WHERE name LIKE ? OR route_ref LIKE ? "
                "GROUP BY name, route_ref ORDER BY COUNT(*) DESC LIMIT 12",
                (like_pat, like_pat),
            ).fetchall()
            for nm, rr, cnt, alon, alat, sample_lid in rows:
                title = f"{nm} ({rr})" if (nm and rr) else (nm or rr)
                out.append(
                    {
                        "type": "road",
                        "link_id": int(sample_lid),
                        "label": f"{title} · {cnt} 條路段",
                        "lon": round(float(alon), 6),
                        "lat": round(float(alat), 6),
                    }
                )

            crows = idx.execute(
                "SELECT camera_id, camera_type, speed_limit_kmh, road_name, enforcement_label, lon, lat "
                "FROM camera_meta WHERE road_name LIKE ? OR enforcement_label LIKE ? OR camera_type LIKE ? "
                "LIMIT 10",
                (like_pat, like_pat, like_pat),
            ).fetchall()
            for cid, ctype, spd, rname, elabel, clon, clat in crows:
                spd_s = f" {spd}km/h" if int(spd or 0) > 0 else ""
                extra = f" · {elabel}" if elabel else ""
                out.append(
                    {
                        "type": "camera",
                        "camera_id": int(cid),
                        "label": f"📷 #{cid} {rname or '(無路名)'}{spd_s} [{ctype}]{extra}",
                        "lon": round(float(clon), 6),
                        "lat": round(float(clat), 6),
                    }
                )
            idx.close()

        # 6. POI search directly on pois table (fast LIMIT 12)
        try:
            con = sqlite3.connect(self.gpkg_path)
            has_pois = con.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='pois'").fetchone()
            if has_pois:
                prows = con.execute(
                    "SELECT poi_id, name, branch_name, full_address, geom FROM pois "
                    "WHERE name LIKE ? OR branch_name LIKE ? OR full_address LIKE ? LIMIT 12",
                    (like_pat, like_pat, like_pat),
                ).fetchall()
                for pid, pname, branch, addr, geom in prows:
                    pt = decode_point(geom)
                    if not pt:
                        continue
                    title = f"{pname} ({branch})" if branch else pname
                    suffix = f" · {addr}" if addr else ""
                    out.append(
                        {
                            "type": "poi",
                            "poi_id": int(pid),
                            "label": f"📍 {title}{suffix}",
                            "lon": round(pt[0], 6),
                            "lat": round(pt[1], 6),
                        }
                    )
            con.close()
        except Exception:
            pass

        return out

    # -------------------------------------------------------------------------
    # Mutations (Atomic GPKG + Sidecar Index + custom_overrides.json + Undo)
    # -------------------------------------------------------------------------
    def _update_sidecar_link(self, idx: sqlite3.Connection, lid: int, coords: list[tuple[float, float]], rclass: str, name: str, route_ref: str) -> None:
        xs = [p[0] for p in coords]
        ys = [p[1] for p in coords]
        idx.execute("DELETE FROM links_rtree WHERE id = ?", (lid,))
        idx.execute("INSERT INTO links_rtree VALUES (?,?,?,?,?)", (lid, min(xs), max(xs), min(ys), max(ys)))
        mid = coords[len(coords) // 2]
        tier = ROAD_CLASS_TIERS.get(str(rclass or "local"), 3)
        idx.execute(
            "INSERT OR REPLACE INTO link_meta VALUES (?,?,?,?,?,?)",
            (lid, tier, str(name or ""), str(route_ref or ""), mid[0], mid[1]),
        )

    def _update_sidecar_node(self, idx: sqlite3.Connection, nid: int, lon: float, lat: float) -> None:
        idx.execute("DELETE FROM nodes_rtree WHERE id = ?", (nid,))
        idx.execute("INSERT INTO nodes_rtree VALUES (?,?,?,?,?)", (nid, lon, lon, lat, lat))

    def _update_sidecar_camera(
        self,
        idx: sqlite3.Connection,
        cid: int,
        lon: float,
        lat: float,
        ctype: str,
        speed_limit: int,
        road_name: str,
        enforcement_label: str,
    ) -> None:
        idx.execute("DELETE FROM cameras_rtree WHERE id = ?", (cid,))
        idx.execute("INSERT INTO cameras_rtree VALUES (?,?,?,?,?)", (cid, lon, lon, lat, lat))
        idx.execute(
            "INSERT OR REPLACE INTO camera_meta VALUES (?,?,?,?,?,?,?)",
            (cid, str(ctype or "fixed_speed"), int(speed_limit or 0), str(road_name or ""), str(enforcement_label or ""), lon, lat),
        )

    def _delete_sidecar_camera(self, idx: sqlite3.Connection, cid: int) -> None:
        idx.execute("DELETE FROM cameras_rtree WHERE id = ?", (cid,))
        idx.execute("DELETE FROM camera_meta WHERE camera_id = ?", (cid,))

    def _push_undo(self, snapshot: dict) -> None:
        self._undo_stack.append(snapshot)
        if len(self._undo_stack) > 50:
            self._undo_stack.pop(0)

    def update_link(self, link_id: int, updates: dict, note: str = "") -> dict:
        clean: dict = {}
        for k, v in updates.items():
            if k in EDITABLE_LINK_FIELDS:
                clean[k] = EDITABLE_LINK_FIELDS[k](v)
        if not clean:
            return {"ok": False, "error": "沒有可更新的欄位"}

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            cols = list(clean.keys())
            old_row = con.execute(
                f"SELECT {', '.join(cols)}, road_class, name, route_ref, source, updated_at, geom, from_node, to_node FROM road_links WHERE link_id = ?",
                (link_id,),
            ).fetchone()
            if not old_row:
                con.close()
                return {"ok": False, "error": f"找不到路段 #{link_id}"}

            old_vals = {cols[i]: old_row[i] for i in range(len(cols))}
            old_source = old_row[len(cols) + 3]
            old_updated = old_row[len(cols) + 4]
            coords = decode_linestring(old_row[len(cols) + 5])
            link_u = int(old_row[len(cols) + 6])
            link_v = int(old_row[len(cols) + 7])

            set_sql = ", ".join(f"{c} = ?" for c in cols) + ", source = 'manual_edit', updated_at = ?"
            params = [clean[c] for c in cols] + [_today_str(), link_id]
            con.execute(f"UPDATE road_links SET {set_sql} WHERE link_id = ?", params)

            # R4 Bidirectional sync: if signal_fwd/signal_bwd/oneway/elevated/tunnel/ramp changed, sync affected junction_groups
            jg_undo: list[list] = []
            affected_jgs: list[tuple[int, set[int], int]] = []  # (jid, node_set, new_has_signal)
            if (
                any(k in clean for k in ("signal_fwd", "signal_bwd", "oneway", "is_elevated", "is_tunnel", "is_ramp"))
                and _has_junction_groups_table(con)
            ):
                today = _today_str()
                for jr in self._find_junction_groups_for_nodes(con, {link_u, link_v}, {link_id}):
                    jid = int(jr[0])
                    jnids = _parse_int_csv(jr[2])
                    jnset = set(jnids)
                    new_ilids_csv = _format_int_csv(self._compute_group_internal_links(con, jnset))
                    new_hs = self._compute_group_has_signal(con, jnset)
                    if new_hs != int(jr[6] or 0) or new_ilids_csv != str(jr[3] or ""):
                        jg_undo.append(list(jr))
                        con.execute(
                            "UPDATE junction_groups SET internal_link_ids = ?, has_signal = ?, updated_at = ? WHERE junction_id = ?",
                            (new_ilids_csv, new_hs, today, jid),
                        )
                        affected_jgs.append((jid, jnset, new_hs))

            con.commit()

            new_rclass = clean.get("road_class", old_row[len(cols)])
            new_name = clean.get("name", old_row[len(cols) + 1])
            new_rref = clean.get("route_ref", old_row[len(cols) + 2])
            con.close()

            if self.index_ready and len(coords) >= 2:
                idx = sqlite3.connect(self.index_path)
                self._update_sidecar_link(idx, link_id, coords, new_rclass, new_name, new_rref)
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            mlon, mlat, mbrg = polyline_midpoint_and_heading(coords, forward=True)
            rule_id = _new_rule_id(f"link_{link_id}")
            rule = {
                "id": rule_id,
                "enabled": True,
                "note": note or f"編輯路段 #{link_id} {new_name or ''}".strip(),
                "link_id_hint": link_id,
                "lat": round(mlat, 6),
                "lon": round(mlon, 6),
                "heading_deg": round(mbrg, 1),
                "radius_m": 25,
                "set": clean,
            }
            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            # Merge with existing link_overrides rule for same link_id_hint if present
            merged = False
            for existing in ov_after["link_overrides"]:
                if existing.get("link_id_hint") == link_id and existing.get("enabled", True):
                    existing["set"].update(clean)
                    if note:
                        existing["note"] = note
                    merged = True
                    break
            if not merged:
                ov_after["link_overrides"].append(rule)
            # Keep any matching junction_groups override rule's has_signal consistent
            for jid, jnset, new_hs in affected_jgs:
                for jrule in ov_after.get("junction_groups", []):
                    if not jrule.get("enabled", True) or jrule.get("action") != "group":
                        continue
                    hint_ids = {int(a["node_id_hint"]) for a in jrule.get("node_anchors", []) if a.get("node_id_hint") is not None}
                    if jrule.get("junction_id_hint") == jid or (hint_ids and hint_ids == jnset):
                        jrule["has_signal"] = new_hs
            self._save_overrides(ov_after)

            self._push_undo(
                {
                    "kind": "update_link",
                    "link_id": link_id,
                    "old_vals": {**old_vals, "source": old_source, "updated_at": old_updated},
                    "coords": coords,
                    "old_rclass": old_row[len(cols)],
                    "old_name": old_row[len(cols) + 1],
                    "old_rref": old_row[len(cols) + 2],
                    "jg_undo": jg_undo,
                    "overrides_before": ov_before,
                }
            )
            return {
                "ok": True,
                "link": self.get_link_detail(link_id),
                "affected_junction_ids": [x[0] for x in affected_jgs],
            }

    def flip_oneway(self, link_id: int, mode: str = "cycle", note: str = "") -> dict:
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            row = con.execute("SELECT oneway FROM road_links WHERE link_id = ?", (link_id,)).fetchone()
            con.close()
            if not row:
                return {"ok": False, "error": f"找不到路段 #{link_id}"}
            cur = str(row[0] or "both")
            if mode == "cycle":
                order = ["forward", "backward", "both", "closed"]
                nxt = order[(order.index(cur) + 1) % len(order)] if cur in order else "forward"
            elif mode == "flip":
                nxt = "backward" if cur == "forward" else ("forward" if cur == "backward" else "forward")
            else:
                nxt = mode if mode in ("forward", "backward", "both", "closed") else "both"
            return self.update_link(link_id, {"oneway": nxt}, note=note or f"單行道變更 {cur} -> {nxt}")

    def update_link_geometry(
        self,
        link_id: int,
        coords: list[list[float]],
        snap_start_node: int | None = None,
        snap_end_node: int | None = None,
        note: str = "",
        endpoint_move_mode: str = "move_node",
    ) -> dict:
        if len(coords) < 2:
            return {"ok": False, "error": "路段至少需要 2 個座標點"}
        if endpoint_move_mode not in ("move_node", "detach"):
            endpoint_move_mode = "move_node"
        pts = [(float(p[0]), float(p[1])) for p in coords]

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            row = con.execute(
                "SELECT from_node, to_node, length_m, road_class, name, route_ref, source, updated_at, geom "
                "FROM road_links WHERE link_id = ?",
                (link_id,),
            ).fetchone()
            if not row:
                con.close()
                return {"ok": False, "error": f"找不到路段 #{link_id}"}

            old_u, old_v, old_len = int(row[0]), int(row[1]), int(row[2])
            old_coords = decode_linestring(row[8])
            new_u, new_v = old_u, old_v
            node_undo: list[tuple[int, int, int, bytes]] = []
            created_nodes_undo: list[int] = []
            deleted_orphan_nodes: list[tuple[int, int, int, bytes]] = []
            incident_links_undo: dict[int, dict] = {}
            incident_links_new: dict[int, dict] = {}
            today = _today_str()

            def _node_pt(nid: int) -> tuple[float, float] | None:
                nr = con.execute("SELECT geom FROM road_nodes WHERE node_id = ?", (nid,)).fetchone()
                return decode_point(nr[0]) if nr else None

            old_u_pt = _node_pt(old_u) or (old_coords[0] if old_coords else pts[0])
            old_v_pt = _node_pt(old_v) or (old_coords[-1] if old_coords else pts[-1])

            snapped_start = False
            snapped_end = False
            if snap_start_node is not None and int(snap_start_node) != old_u:
                npt = _node_pt(int(snap_start_node))
                if npt:
                    new_u = int(snap_start_node)
                    pts[0] = npt
                    snapped_start = True
            if snap_end_node is not None and int(snap_end_node) != old_v:
                npt = _node_pt(int(snap_end_node))
                if npt:
                    new_v = int(snap_end_node)
                    pts[-1] = npt
                    snapped_end = True

            if new_u == new_v:
                con.close()
                return {"ok": False, "error": "起點與終點不可吸附至同一個節點"}

            max_nid_cache: int | None = None

            def _alloc_node_id() -> int:
                nonlocal max_nid_cache
                if max_nid_cache is None:
                    max_nid_cache = int(con.execute("SELECT COALESCE(MAX(node_id), -1) FROM road_nodes").fetchone()[0])
                max_nid_cache += 1
                return max_nid_cache

            # Handle free-moved endpoints cleanly so link endpoints NEVER visually detach from their node
            endpoint_specs = (
                (0, old_u, new_u, old_u_pt, snapped_start),
                (-1, old_v, new_v, old_v_pt, snapped_end),
            )
            moved_node_ids: set[int] = set()
            for ep_idx, orig_nid, cur_nid, orig_pt, was_snapped in endpoint_specs:
                if was_snapped:
                    continue
                target_pt = pts[ep_idx]
                cos_lat = math.cos(math.radians((orig_pt[1] + target_pt[1]) * 0.5))
                dist_moved = math.hypot(
                    (target_pt[0] - orig_pt[0]) * 111320.0 * cos_lat,
                    (target_pt[1] - orig_pt[1]) * 111132.0,
                )
                if dist_moved <= 0.05:
                    # Keep exact node coordinate to avoid sub-centimeter drift
                    pts[ep_idx] = orig_pt
                    continue

                other_rows = con.execute(
                    "SELECT link_id, from_node, to_node, length_m, road_class, name, route_ref, source, updated_at, geom "
                    "FROM road_links WHERE (from_node = ? OR to_node = ?) AND link_id != ?",
                    (cur_nid, cur_nid, link_id),
                ).fetchall()

                if not other_rows or endpoint_move_mode == "move_node":
                    # Move the node itself (and keep all incident links smoothly attached!)
                    if cur_nid not in moved_node_ids:
                        old_n = con.execute(
                            "SELECT node_id, x_twd97, y_twd97, geom FROM road_nodes WHERE node_id = ?", (cur_nid,)
                        ).fetchone()
                        if old_n:
                            node_undo.append(old_n)
                            nx, ny = wgs84_to_twd97(target_pt[0], target_pt[1])
                            con.execute(
                                "UPDATE road_nodes SET x_twd97 = ?, y_twd97 = ?, geom = ? WHERE node_id = ?",
                                (int(round(nx)), int(round(ny)), wkb_point(target_pt[0], target_pt[1]), cur_nid),
                            )
                            moved_node_ids.add(cur_nid)
                    for orow in other_rows:
                        olid = int(orow[0])
                        ou, ov = int(orow[1]), int(orow[2])
                        if olid not in incident_links_undo:
                            ocoords = decode_linestring(orow[9])
                            if len(ocoords) < 2:
                                continue
                            incident_links_undo[olid] = {
                                "link_id": olid,
                                "old_len": int(orow[3] or 1),
                                "old_rclass": str(orow[4] or "local"),
                                "old_name": str(orow[5] or ""),
                                "old_rref": str(orow[6] or ""),
                                "old_source": orow[7],
                                "old_updated": orow[8],
                                "old_wkb": orow[9],
                                "old_coords": list(ocoords),
                            }
                            incident_links_new[olid] = {
                                "coords": list(ocoords),
                                "rclass": str(orow[4] or "local"),
                                "name": str(orow[5] or ""),
                                "rref": str(orow[6] or ""),
                            }
                        nc = incident_links_new[olid]["coords"]
                        if ou == cur_nid:
                            nc[0] = target_pt
                        if ov == cur_nid:
                            nc[-1] = target_pt
                else:
                    # Detach: allocate a brand-new node for this link's moved endpoint
                    alloc_nid = _alloc_node_id()
                    nx, ny = wgs84_to_twd97(target_pt[0], target_pt[1])
                    con.execute(
                        "INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)",
                        (alloc_nid, int(round(nx)), int(round(ny)), wkb_point(target_pt[0], target_pt[1])),
                    )
                    created_nodes_undo.append(alloc_nid)
                    if ep_idx == 0:
                        new_u = alloc_nid
                    else:
                        new_v = alloc_nid

            # Persist updated incident links (if any shared intersection node moved)
            for olid, info in incident_links_new.items():
                oc = info["coords"]
                olen = polyline_length_m(oc)
                con.execute(
                    "UPDATE road_links SET length_m = ?, geom = ?, source = 'manual_edit', updated_at = ? WHERE link_id = ?",
                    (olen, wkb_linestring(oc), today, olid),
                )

            new_len = polyline_length_m(pts)
            new_wkb = wkb_linestring(pts)
            con.execute(
                "UPDATE road_links SET from_node = ?, to_node = ?, length_m = ?, geom = ?, source = 'manual_edit', updated_at = ? "
                "WHERE link_id = ?",
                (new_u, new_v, new_len, new_wkb, today, link_id),
            )

            # Clean up any old endpoint node that became completely orphaned after snapping away
            for old_ep_nid, new_ep_nid in ((old_u, new_u), (old_v, new_v)):
                if old_ep_nid != new_ep_nid:
                    rem = con.execute(
                        "SELECT COUNT(*) FROM road_links WHERE from_node = ? OR to_node = ?",
                        (old_ep_nid, old_ep_nid),
                    ).fetchone()[0]
                    if rem == 0:
                        old_n = con.execute(
                            "SELECT node_id, x_twd97, y_twd97, geom FROM road_nodes WHERE node_id = ?",
                            (old_ep_nid,),
                        ).fetchone()
                        if old_n:
                            deleted_orphan_nodes.append(old_n)
                            con.execute("DELETE FROM road_nodes WHERE node_id = ?", (old_ep_nid,))

            # R7 Hook: update affected junction_groups if endpoints snapped or member nodes moved/deleted
            jg_undo: list[list] = []
            if _has_junction_groups_table(con):
                orphan_nids = {int(n[0]) for n in deleted_orphan_nodes}
                touched_nids = {old_u, old_v, new_u, new_v} | {int(n[0]) for n in node_undo} | orphan_nids
                for jr in self._find_junction_groups_for_nodes(con, touched_nids, {link_id}):
                    jid = int(jr[0])
                    jnids = [nid for nid in _parse_int_csv(jr[2]) if nid not in orphan_nids]
                    if len(jnids) < 2:
                        jg_undo.append(list(jr))
                        con.execute("DELETE FROM junction_groups WHERE junction_id = ?", (jid,))
                        continue
                    jnset = set(jnids)
                    new_nids_csv = _format_int_csv(jnids)
                    new_ilids_csv = _format_int_csv(self._compute_group_internal_links(con, jnset))
                    new_hs = self._compute_group_has_signal(con, jnset)
                    new_clon, new_clat = float(jr[4]), float(jr[5])
                    if str(jr[7] or "") == "auto_cluster" and (
                        any(int(n[0]) in jnset for n in node_undo) or new_nids_csv != str(jr[2] or "")
                    ):
                        pts_map = self._fetch_node_pts(con, jnids)
                        if pts_map:
                            new_clon, new_clat = self._compute_group_center(con, jnids, pts_map)
                    if (
                        new_nids_csv != str(jr[2] or "")
                        or new_ilids_csv != str(jr[3] or "")
                        or new_hs != int(jr[6] or 0)
                        or abs(new_clon - float(jr[4])) > 1e-7
                        or abs(new_clat - float(jr[5])) > 1e-7
                    ):
                        jg_undo.append(list(jr))
                        con.execute(
                            "UPDATE junction_groups SET node_ids = ?, internal_link_ids = ?, center_lon = ?, center_lat = ?, has_signal = ?, updated_at = ? "
                            "WHERE junction_id = ?",
                            (new_nids_csv, new_ilids_csv, new_clon, new_clat, new_hs, today, jid),
                        )

            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._update_sidecar_link(idx, link_id, pts, row[3], row[4], row[5])
                for olid, info in incident_links_new.items():
                    self._update_sidecar_link(idx, olid, info["coords"], info["rclass"], info["name"], info["rref"])
                for nid, _, _, _ in node_undo:
                    p = pts[0] if nid == new_u else pts[-1]
                    self._update_sidecar_node(idx, nid, p[0], p[1])
                for cnid in created_nodes_undo:
                    p = pts[0] if cnid == new_u else pts[-1]
                    self._update_sidecar_node(idx, cnid, p[0], p[1])
                for onid, _, _, _ in deleted_orphan_nodes:
                    idx.execute("DELETE FROM nodes_rtree WHERE id = ?", (onid,))
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            mlon, mlat, mbrg = polyline_midpoint_and_heading(old_coords, forward=True)
            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            geom_rule: dict = {
                "id": _new_rule_id(f"geom_{link_id}"),
                "enabled": True,
                "note": note or f"調整路段 #{link_id} 幾何形狀",
                "link_id_hint": link_id,
                "lat": round(mlat, 6),
                "lon": round(mlon, 6),
                "heading_deg": round(mbrg, 1),
                "radius_m": 30,
                "new_coords": [[round(p[0], 7), round(p[1], 7)] for p in pts],
            }
            if snapped_start:
                geom_rule["snap_start_coord"] = [round(pts[0][0], 7), round(pts[0][1], 7)]
            if snapped_end:
                geom_rule["snap_end_coord"] = [round(pts[-1][0], 7), round(pts[-1][1], 7)]
            ov_after["geometry_overrides"].append(geom_rule)
            for olid, old_info in incident_links_undo.items():
                omlon, omlat, ombrg = polyline_midpoint_and_heading(old_info["old_coords"], forward=True)
                ov_after["geometry_overrides"].append(
                    {
                        "id": _new_rule_id(f"geom_{olid}"),
                        "enabled": True,
                        "note": note or f"隨路口節點連動調整路段 #{olid}",
                        "link_id_hint": olid,
                        "lat": round(omlat, 6),
                        "lon": round(omlon, 6),
                        "heading_deg": round(ombrg, 1),
                        "radius_m": 30,
                        "new_coords": [[round(p[0], 7), round(p[1], 7)] for p in incident_links_new[olid]["coords"]],
                    }
                )
            self._save_overrides(ov_after)

            self._push_undo(
                {
                    "kind": "update_geometry",
                    "link_id": link_id,
                    "old_u": old_u,
                    "old_v": old_v,
                    "old_len": old_len,
                    "old_wkb": row[8],
                    "old_coords": old_coords,
                    "old_rclass": row[3],
                    "old_name": row[4],
                    "old_rref": row[5],
                    "old_source": row[6],
                    "old_updated": row[7],
                    "node_undo": node_undo,
                    "created_nodes_undo": created_nodes_undo,
                    "deleted_orphan_nodes": deleted_orphan_nodes,
                    "incident_links_undo": list(incident_links_undo.values()),
                    "jg_undo": jg_undo,
                    "overrides_before": ov_before,
                }
            )
            if created_nodes_undo or deleted_orphan_nodes:
                self._refresh_stats()
            return {
                "ok": True,
                "link": self.get_link_detail(link_id),
                "moved_incident_count": len(incident_links_new),
                "detached_nodes": created_nodes_undo,
            }

    def split_link(self, link_id: int, lon: float, lat: float, note: str = "", _record_override: bool = True) -> dict:
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            r = con.execute("SELECT * FROM road_links WHERE link_id = ?", (link_id,)).fetchone()
            if not r:
                con.close()
                return {"ok": False, "error": f"找不到路段 #{link_id}"}
            col_names = [d[0] for d in con.execute("SELECT * FROM road_links LIMIT 0").description]
            link_dict = dict(zip(col_names, r))
            coords = decode_linestring(link_dict["geom"])
            if len(coords) < 2:
                con.close()
                return {"ok": False, "error": "路段幾何無效"}

            (mlon, mlat), c1, c2, _dist = project_and_split_polyline(coords, lon, lat)
            len1 = polyline_length_m(c1)
            len2 = polyline_length_m(c2)
            if len1 < 2 or len2 < 2:
                con.close()
                return {"ok": False, "error": "分割點過於接近端點（分割後每段需至少 2 公尺）"}

            max_nid = con.execute("SELECT COALESCE(MAX(node_id), -1) FROM road_nodes").fetchone()[0]
            max_lid = con.execute("SELECT COALESCE(MAX(link_id), -1) FROM road_links").fetchone()[0]
            mid_nid = int(max_nid) + 1
            new_lid = int(max_lid) + 1

            mx, my = wgs84_to_twd97(mlon, mlat)
            con.execute(
                "INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)",
                (mid_nid, int(round(mx)), int(round(my)), wkb_point(mlon, mlat)),
            )

            orig_to = int(link_dict["to_node"])
            orig_signal_fwd = int(link_dict.get("signal_fwd") or 0)
            # Update original link -> (from_node -> mid_nid). Do NOT keep signal_fwd at new midpoint (avoid ghost signal!).
            con.execute(
                "UPDATE road_links SET to_node = ?, length_m = ?, signal_fwd = 0, geom = ?, updated_at = ? WHERE link_id = ?",
                (mid_nid, len1, wkb_linestring(c1), _today_str(), link_id),
            )
            # Insert new second half -> (mid_nid -> orig_to). Do NOT keep signal_bwd at new midpoint (avoid ghost signal!).
            new_row = dict(link_dict)
            new_row["link_id"] = new_lid
            new_row["from_node"] = mid_nid
            new_row["to_node"] = orig_to
            new_row["length_m"] = len2
            new_row["signal_bwd"] = 0
            new_row["geom"] = wkb_linestring(c2)
            new_row["source"] = "manual_split"
            new_row["updated_at"] = _today_str()
            ph = ",".join("?" for _ in col_names)
            con.execute(
                f"INSERT INTO road_links ({', '.join(col_names)}) VALUES ({ph})",
                [new_row[c] for c in col_names],
            )

            # R7 Hook: if split link is in a junction_group's internal_link_ids, add mid_nid & new_lid to that group
            jg_undo: list[list] = []
            if _has_junction_groups_table(con):
                today = _today_str()
                for jr in self._find_junction_groups_for_nodes(con, set(), {link_id}):
                    jid = int(jr[0])
                    jnids = _parse_int_csv(jr[2])
                    jilids = _parse_int_csv(jr[3])
                    if link_id in jilids:
                        jg_undo.append(list(jr))
                        new_nids_csv = _format_int_csv(jnids + [mid_nid])
                        new_ilids_csv = _format_int_csv(jilids + [new_lid])
                        con.execute(
                            "UPDATE junction_groups SET node_ids = ?, internal_link_ids = ?, updated_at = ? WHERE junction_id = ?",
                            (new_nids_csv, new_ilids_csv, today, jid),
                        )

            # Remap forward 2-stage left turn to new_lid (since forward approaches orig_to)
            hook_remapped = con.execute(
                "UPDATE scooter_two_stage_turns SET link_id = ? WHERE link_id = ? AND direction = 'forward'",
                (new_lid, link_id),
            ).rowcount

            # Remap turn_restrictions touching link_id cleanly
            tr_updates: list[tuple[int, str, str]] = []  # (rid, old_path, new_path)
            pt_pos = f"+{link_id}"
            pt_neg = f"-{link_id}"
            for rid, lpath in con.execute("SELECT restriction_id, link_path FROM turn_restrictions"):
                toks = [t.strip() for t in str(lpath or "").split(",") if t.strip()]
                if pt_pos not in toks and pt_neg not in toks:
                    continue
                new_toks = []
                for idx_t, tok in enumerate(toks):
                    is_first = idx_t == 0
                    is_last = idx_t == len(toks) - 1
                    if tok == pt_pos:
                        if is_first and not is_last:
                            new_toks.append(f"+{new_lid}")
                        elif is_last and not is_first:
                            new_toks.append(f"+{link_id}")
                        else:
                            new_toks.extend([f"+{link_id}", f"+{new_lid}"])
                    elif tok == pt_neg:
                        if is_first and not is_last:
                            new_toks.append(f"-{link_id}")
                        elif is_last and not is_first:
                            new_toks.append(f"-{new_lid}")
                        else:
                            new_toks.extend([f"-{new_lid}", f"-{link_id}"])
                    else:
                        new_toks.append(tok)
                new_path = ",".join(new_toks)
                if new_path != lpath:
                    tr_updates.append((int(rid), str(lpath), new_path))
                    con.execute("UPDATE turn_restrictions SET link_path = ? WHERE restriction_id = ?", (new_path, rid))

            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._update_sidecar_node(idx, mid_nid, mlon, mlat)
                self._update_sidecar_link(idx, link_id, c1, link_dict["road_class"], link_dict["name"], link_dict["route_ref"])
                self._update_sidecar_link(idx, new_lid, c2, link_dict["road_class"], link_dict["name"], link_dict["route_ref"])
                if hook_remapped:
                    idx.execute("UPDATE hook_link_map SET link_id = ? WHERE link_id = ? AND direction = 'forward'", (new_lid, link_id))
                for rid, _op, np in tr_updates:
                    idx.execute("DELETE FROM tr_link_map WHERE restriction_id = ?", (rid,))
                    for tok in np.split(","):
                        idx.execute("INSERT INTO tr_link_map VALUES (?,?)", (abs(int(tok)), rid))
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            ov_before = self._load_overrides()
            split_undo_snap = {
                "kind": "split_link",
                "link_id": link_id,
                "new_lid": new_lid,
                "mid_nid": mid_nid,
                "orig_to": orig_to,
                "orig_len": link_dict["length_m"],
                "orig_signal_fwd": orig_signal_fwd,
                "orig_wkb": link_dict["geom"],
                "orig_coords": coords,
                "orig_updated": link_dict["updated_at"],
                "rclass": link_dict["road_class"],
                "name": link_dict["name"],
                "rref": link_dict["route_ref"],
                "hook_remapped": hook_remapped,
                "tr_updates": tr_updates,
                "jg_undo": jg_undo,
                "overrides_before": ov_before,
            }
            if _record_override:
                _, _, mbrg = polyline_midpoint_and_heading(coords, forward=True)
                ov_after = copy.deepcopy(ov_before)
                ov_after["split_links"].append(
                    {
                        "id": _new_rule_id(f"split_{link_id}"),
                        "enabled": True,
                        "note": note or f"分割路段 #{link_id} -> #{link_id} + #{new_lid}",
                        "lat": round(mlat, 6),
                        "lon": round(mlon, 6),
                        "heading_deg": round(mbrg, 1),
                        "radius_m": 25,
                    }
                )
                self._save_overrides(ov_after)
                self._push_undo(split_undo_snap)

            self._refresh_stats()
            res_out = {
                "ok": True,
                "mid_node_id": mid_nid,
                "mid_coord": [round(mlon, 7), round(mlat, 7)],
                "link_a": link_id,
                "link_b": new_lid,
                "detail_a": self.get_link_detail(link_id),
                "detail_b": self.get_link_detail(new_lid),
            }
            if not _record_override:
                res_out["_undo_snap"] = split_undo_snap
            return res_out

    def _find_nearest_node(
        self,
        lon: float,
        lat: float,
        snap_m: float,
        want_elevated: int | None = None,
        road_form: str = "",
        is_ramp: int = 0,
        want_tunnel: int = 0,
    ) -> tuple[int, tuple[float, float]] | None:
        if not self.index_ready:
            return None
        deg = snap_m / 90_000.0 + 0.0002
        idx = sqlite3.connect(self.index_path)
        nids = [
            r[0]
            for r in idx.execute(
                "SELECT id FROM nodes_rtree WHERE maxX >= ? AND minX <= ? AND maxY >= ? AND minY <= ?",
                (lon - deg, lon + deg, lat - deg, lat + deg),
            )
        ]
        idx.close()
        if not nids:
            return None
        qx, qy = wgs84_to_twd97(lon, lat)
        con = sqlite3.connect(self.gpkg_path)
        ph = ",".join("?" for _ in nids)
        rf_norm = str(road_form or "").strip().lower()
        strict_ground = want_elevated == 0 and (rf_norm == "under_viaduct" or not int(is_ramp or 0))
        prefer_elevated = want_elevated == 1

        incident_by_node: dict[int, list[tuple[int, int, str, str, str]]] = {}
        if strict_ground or prefer_elevated:
            nid_set = {int(x) for x in nids}
            for u, v, is_elev, is_tun, rf, rc, ow in con.execute(
                f"SELECT from_node, to_node, is_elevated, is_tunnel, road_form, road_class, oneway "
                f"FROM road_links WHERE from_node IN ({ph}) OR to_node IN ({ph})",
                list(nids) + list(nids),
            ):
                rec = (int(is_elev or 0), int(is_tun or 0), str(rf or ""), str(rc or ""), str(ow or "both"))
                if int(u) in nid_set:
                    incident_by_node.setdefault(int(u), []).append(rec)
                if int(v) in nid_set and int(v) != int(u):
                    incident_by_node.setdefault(int(v), []).append(rec)

        best_primary = None
        best_primary_d = snap_m
        best_fallback = None
        best_fallback_d = snap_m
        for nid, nx, ny, geom in con.execute(f"SELECT node_id, x_twd97, y_twd97, geom FROM road_nodes WHERE node_id IN ({ph})", nids):
            d = math.hypot(nx - qx, ny - qy)
            if d > snap_m:
                continue
            pt = decode_point(geom)
            if not pt:
                continue
            nid_i = int(nid)
            if strict_ground:
                inc = incident_by_node.get(nid_i, [])
                if inc:
                    has_ground = False
                    has_allowed = False
                    for is_elev, is_tun, rf, rc, ow in inc:
                        if ow.strip().lower() == "closed":
                            continue
                        if is_tun == 1 and int(want_tunnel or 0) != 1:
                            continue
                        if _is_high_elevated_link(is_elev, rf, rc):
                            continue
                        has_allowed = True
                        if is_elev == 0:
                            has_ground = True
                            break
                    if not has_allowed:
                        # Skip elevated-only (viaduct/overpass/freeway/expressway), tunnel-only, or closed-only nodes
                        continue
                    if has_ground:
                        if d <= best_primary_d:
                            best_primary_d = d
                            best_primary = (nid_i, pt)
                    elif d <= best_fallback_d:
                        best_fallback_d = d
                        best_fallback = (nid_i, pt)
                else:
                    if d <= best_fallback_d:
                        best_fallback_d = d
                        best_fallback = (nid_i, pt)
            elif prefer_elevated:
                inc = incident_by_node.get(nid_i, [])
                has_elev = any(is_elev == 1 and ow.strip().lower() != "closed" for is_elev, _, _, _, ow in inc)
                if has_elev:
                    if d <= best_primary_d:
                        best_primary_d = d
                        best_primary = (nid_i, pt)
                elif d <= best_fallback_d:
                    best_fallback_d = d
                    best_fallback = (nid_i, pt)
            else:
                if d <= best_primary_d:
                    best_primary_d = d
                    best_primary = (nid_i, pt)
        con.close()
        return best_primary if best_primary is not None else best_fallback

    def _find_nearest_link_for_split(
        self,
        lon: float,
        lat: float,
        snap_m: float,
        want_elevated: int | None = None,
        road_form: str = "",
        is_ramp: int = 0,
        want_tunnel: int = 0,
    ) -> tuple[int, float] | None:
        if not self.index_ready:
            return None
        deg = snap_m / 90_000.0 + 0.0004
        idx = sqlite3.connect(self.index_path)
        lids = [
            r[0]
            for r in idx.execute(
                "SELECT id FROM links_rtree WHERE maxX >= ? AND minX <= ? AND maxY >= ? AND minY <= ?",
                (lon - deg, lon + deg, lat - deg, lat + deg),
            )
        ]
        idx.close()
        if not lids:
            return None
        con = sqlite3.connect(self.gpkg_path)
        ph = ",".join("?" for _ in lids)
        rf_norm = str(road_form or "").strip().lower()
        strict_ground = want_elevated == 0 and (rf_norm == "under_viaduct" or not int(is_ramp or 0))
        prefer_elevated = want_elevated == 1

        best_primary = None
        best_primary_d = snap_m
        best_fallback = None
        best_fallback_d = snap_m
        for lid, is_elev, is_tun, rf, rc, ow, geom in con.execute(
            f"SELECT link_id, is_elevated, is_tunnel, road_form, road_class, oneway, geom "
            f"FROM road_links WHERE link_id IN ({ph})",
            lids,
        ):
            is_elev_i = int(is_elev or 0)
            is_tun_i = int(is_tun or 0)
            ow_s = str(ow or "both").strip().lower()
            if strict_ground:
                if ow_s == "closed":
                    continue
                if is_tun_i == 1 and int(want_tunnel or 0) != 1:
                    continue
                if _is_high_elevated_link(is_elev_i, rf, rc):
                    continue
            elif prefer_elevated:
                if ow_s == "closed":
                    continue

            coords = decode_linestring(geom)
            if len(coords) < 2:
                continue
            _, _, _, d = project_and_split_polyline(coords, lon, lat)
            if d > snap_m:
                continue
            if strict_ground:
                if is_elev_i == 0:
                    if d <= best_primary_d:
                        best_primary_d = d
                        best_primary = (int(lid), d)
                elif d <= best_fallback_d:
                    best_fallback_d = d
                    best_fallback = (int(lid), d)
            elif prefer_elevated:
                if is_elev_i == 1:
                    if d <= best_primary_d:
                        best_primary_d = d
                        best_primary = (int(lid), d)
                elif d <= best_fallback_d:
                    best_fallback_d = d
                    best_fallback = (int(lid), d)
            else:
                if d <= best_primary_d:
                    best_primary_d = d
                    best_primary = (int(lid), d)
        con.close()
        return best_primary if best_primary is not None else best_fallback

    def add_link(
        self,
        coords: list[list[float]],
        props: dict,
        snap_radius_m: float = 12.0,
        auto_split_on_snap: bool = True,
        note: str = "",
    ) -> dict:
        if len(coords) < 2:
            return {"ok": False, "error": "新道路至少需要 2 個點"}
        pts = [(float(p[0]), float(p[1])) for p in coords]
        req_elevated = int(props.get("is_elevated", 0))
        req_tunnel = int(props.get("is_tunnel", 0))
        req_ramp = int(props.get("is_ramp", 0))
        req_road_form = str(props.get("road_form", "normal"))

        with self._lock:
            ov_before = self._load_overrides()
            created_nodes: list[int] = []
            auto_splits: list[dict] = []
            snapped_info: dict = {"start": "new_node", "end": "new_node"}

            def _resolve_endpoint(ep_idx: int, label: str) -> int:
                ep_lon, ep_lat = pts[ep_idx]
                near_node = self._find_nearest_node(
                    ep_lon,
                    ep_lat,
                    snap_radius_m,
                    want_elevated=req_elevated,
                    road_form=req_road_form,
                    is_ramp=req_ramp,
                    want_tunnel=req_tunnel,
                )
                if near_node:
                    pts[ep_idx] = near_node[1]
                    snapped_info[label] = f"node:{near_node[0]}"
                    return near_node[0]
                if auto_split_on_snap:
                    near_link = self._find_nearest_link_for_split(
                        ep_lon,
                        ep_lat,
                        snap_radius_m,
                        want_elevated=req_elevated,
                        road_form=req_road_form,
                        is_ramp=req_ramp,
                        want_tunnel=req_tunnel,
                    )
                    if near_link:
                        sp = self.split_link(near_link[0], ep_lon, ep_lat, _record_override=False)
                        if sp.get("ok"):
                            if sp.get("_undo_snap"):
                                auto_splits.append(sp["_undo_snap"])
                            pts[ep_idx] = (sp["mid_coord"][0], sp["mid_coord"][1])
                            snapped_info[label] = f"split_link:{near_link[0]}->node:{sp['mid_node_id']}"
                            return int(sp["mid_node_id"])
                con_n = sqlite3.connect(self.gpkg_path)
                max_nid = con_n.execute("SELECT COALESCE(MAX(node_id), -1) FROM road_nodes").fetchone()[0]
                nid = int(max_nid) + 1
                nx, ny = wgs84_to_twd97(ep_lon, ep_lat)
                con_n.execute(
                    "INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)",
                    (nid, int(round(nx)), int(round(ny)), wkb_point(ep_lon, ep_lat)),
                )
                con_n.commit()
                con_n.close()
                if self.index_ready:
                    idx_n = sqlite3.connect(self.index_path)
                    self._update_sidecar_node(idx_n, nid, ep_lon, ep_lat)
                    self._sync_index_fingerprint(idx_n)
                    idx_n.commit()
                    idx_n.close()
                created_nodes.append(nid)
                return nid

            u_nid = _resolve_endpoint(0, "start")
            v_nid = _resolve_endpoint(-1, "end")
            if u_nid == v_nid:
                return {"ok": False, "error": "新道路起點與終點不可相同"}

            con = sqlite3.connect(self.gpkg_path)
            max_lid = con.execute("SELECT COALESCE(MAX(link_id), -1) FROM road_links").fetchone()[0]
            new_lid = int(max_lid) + 1
            length_m = polyline_length_m(pts)
            name = str(props.get("name", ""))
            route_ref = str(props.get("route_ref", ""))
            road_class = str(props.get("road_class", "local"))
            road_form = str(props.get("road_form", "normal"))
            oneway = str(props.get("oneway", "both"))
            spd_f = int(props.get("speed_fwd_kmh", 40))
            spd_b = int(props.get("speed_bwd_kmh", spd_f))
            allow_car = int(props.get("allow_car", 1))
            allow_bigbike = int(props.get("allow_bigbike", 1))
            allow_scooter = int(props.get("allow_scooter", 1))
            is_elevated = int(props.get("is_elevated", 0))
            is_tunnel = int(props.get("is_tunnel", 0))
            is_ramp = int(props.get("is_ramp", 0))
            signal_fwd = int(props.get("signal_fwd", 0))
            signal_bwd = int(props.get("signal_bwd", 0))
            freeway_conn = int(props.get("freeway_connected", 0))
            width_level = int(props.get("width_level", 2))
            height_lim = float(props.get("height_limit_m", 0.0))
            weight_lim = float(props.get("weight_limit_t", 0.0))

            con.execute(
                "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (
                    new_lid, u_nid, v_nid, name, route_ref, road_class, road_form, oneway, length_m,
                    spd_f, spd_b, allow_car, allow_bigbike, allow_scooter,
                    is_elevated, is_tunnel, is_ramp, signal_fwd, signal_bwd, freeway_conn,
                    width_level, height_lim, weight_lim,
                    0, 0, 0, 0,
                    "manual_add", _today_str(), wkb_linestring(pts),
                ),
            )
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._update_sidecar_link(idx, new_lid, pts, road_class, name, route_ref)
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            ov_after = copy.deepcopy(ov_before)
            ov_after["added_links"].append(
                {
                    "id": _new_rule_id(f"add_{new_lid}"),
                    "enabled": True,
                    "note": note or f"手動繪製新路 #{new_lid} {name}".strip(),
                    "link_id_hint": new_lid,
                    "coords": [[round(p[0], 7), round(p[1], 7)] for p in pts],
                    "snap_radius_m": snap_radius_m,
                    "auto_split_on_snap": auto_split_on_snap,
                    "name": name,
                    "route_ref": route_ref,
                    "road_class": road_class,
                    "road_form": road_form,
                    "oneway": oneway,
                    "speed_fwd_kmh": spd_f,
                    "speed_bwd_kmh": spd_b,
                    "allow_car": allow_car,
                    "allow_bigbike": allow_bigbike,
                    "allow_scooter": allow_scooter,
                    "is_elevated": is_elevated,
                    "is_tunnel": is_tunnel,
                    "is_ramp": is_ramp,
                    "signal_fwd": signal_fwd,
                    "signal_bwd": signal_bwd,
                    "freeway_connected": freeway_conn,
                    "width_level": width_level,
                    "height_limit_m": height_lim,
                    "weight_limit_t": weight_lim,
                }
            )
            self._save_overrides(ov_after)

            self._push_undo(
                {
                    "kind": "add_link",
                    "link_id": new_lid,
                    "created_nodes": created_nodes,
                    "auto_splits": auto_splits,
                    "overrides_before": ov_before,
                }
            )
            self._refresh_stats()
            return {"ok": True, "link_id": new_lid, "snapped": snapped_info, "link": self.get_link_detail(new_lid)}

    def delete_link(self, link_id: int, hard_delete: bool = False, note: str = "") -> dict:
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            r = con.execute("SELECT * FROM road_links WHERE link_id = ?", (link_id,)).fetchone()
            if not r:
                con.close()
                return {"ok": False, "error": f"找不到路段 #{link_id}"}
            col_names = [d[0] for d in con.execute("SELECT * FROM road_links LIMIT 0").description]
            link_dict = dict(zip(col_names, r))
            coords = decode_linestring(link_dict["geom"])

            if hard_delete:
                con.execute("DELETE FROM road_links WHERE link_id = ?", (link_id,))
            else:
                con.execute(
                    "UPDATE road_links SET oneway = 'closed', allow_car = 0, allow_bigbike = 0, allow_scooter = 0, "
                    "source = 'manual_closed', updated_at = ? WHERE link_id = ?",
                    (_today_str(), link_id),
                )

            # R7 Hook: remove deleted/closed link from any junction_group internal_link_ids & refresh has_signal
            jg_undo: list[list] = []
            if _has_junction_groups_table(con):
                l_u = int(link_dict["from_node"])
                l_v = int(link_dict["to_node"])
                today = _today_str()
                for jr in self._find_junction_groups_for_nodes(con, {l_u, l_v}, {link_id}):
                    jid = int(jr[0])
                    jnids = _parse_int_csv(jr[2])
                    jilids = _parse_int_csv(jr[3])
                    new_ilids = [x for x in jilids if x != link_id]
                    new_ilids_csv = _format_int_csv(new_ilids)
                    new_hs = self._compute_group_has_signal(con, set(jnids))
                    if new_ilids_csv != str(jr[3] or "") or new_hs != int(jr[6] or 0):
                        jg_undo.append(list(jr))
                        con.execute(
                            "UPDATE junction_groups SET internal_link_ids = ?, has_signal = ?, updated_at = ? WHERE junction_id = ?",
                            (new_ilids_csv, new_hs, today, jid),
                        )

            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                if hard_delete:
                    idx.execute("DELETE FROM links_rtree WHERE id = ?", (link_id,))
                    idx.execute("DELETE FROM link_meta WHERE link_id = ?", (link_id,))
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            mlon, mlat, mbrg = polyline_midpoint_and_heading(coords, forward=True)
            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            ov_after["deleted_links"].append(
                {
                    "id": _new_rule_id(f"del_{link_id}"),
                    "enabled": True,
                    "note": note or f"封閉/刪除路段 #{link_id} {link_dict.get('name', '')}".strip(),
                    "link_id_hint": link_id,
                    "lat": round(mlat, 6),
                    "lon": round(mlon, 6),
                    "heading_deg": round(mbrg, 1),
                    "radius_m": 25,
                }
            )
            self._save_overrides(ov_after)

            self._push_undo(
                {
                    "kind": "delete_link",
                    "hard_delete": hard_delete,
                    "col_names": col_names,
                    "old_row": list(r),
                    "link_id": link_id,
                    "coords": coords,
                    "rclass": link_dict["road_class"],
                    "name": link_dict["name"],
                    "rref": link_dict["route_ref"],
                    "jg_undo": jg_undo,
                    "overrides_before": ov_before,
                }
            )
            self._refresh_stats()
            return {"ok": True, "link_id": link_id, "hard_delete": hard_delete}

    def set_two_stage_turn(self, link_id: int, direction: str, enabled: bool, note: str = "") -> dict:
        if direction not in ("forward", "backward"):
            return {"ok": False, "error": "direction 必須為 forward 或 backward"}
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            r = con.execute("SELECT name, geom FROM road_links WHERE link_id = ?", (link_id,)).fetchone()
            if not r:
                con.close()
                return {"ok": False, "error": f"找不到路段 #{link_id}"}
            coords = decode_linestring(r[1])
            existing = con.execute(
                "SELECT id, source FROM scooter_two_stage_turns WHERE link_id = ? AND direction = ?",
                (link_id, direction),
            ).fetchall()

            if enabled and not existing:
                con.execute(
                    "INSERT INTO scooter_two_stage_turns (link_id, direction, source) VALUES (?, ?, 'custom_override')",
                    (link_id, direction),
                )
            elif not enabled and existing:
                con.execute(
                    "DELETE FROM scooter_two_stage_turns WHERE link_id = ? AND direction = ?",
                    (link_id, direction),
                )
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                idx.execute("DELETE FROM hook_link_map WHERE link_id = ? AND direction = ?", (link_id, direction))
                if enabled:
                    idx.execute("INSERT INTO hook_link_map VALUES (?,?)", (link_id, direction))
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            hlon, hlat, hbrg = point_back_from_end(coords, dist_m=8.0, forward=(direction == "forward"))
            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            ov_after["two_stage_left_turns"].append(
                {
                    "id": _new_rule_id(f"hook_{link_id}_{direction[0]}"),
                    "enabled": True,
                    "note": note or f"{'新增' if enabled else '移除'}兩段式待轉 #{link_id} ({r[0] or ''}, {direction})",
                    "action": "add" if enabled else "remove",
                    "link_id_hint": link_id,
                    "direction": direction,
                    "lat": round(hlat, 6),
                    "lon": round(hlon, 6),
                    "heading_deg": round(hbrg, 1),
                    "radius_m": 25,
                }
            )
            self._save_overrides(ov_after)

            self._push_undo(
                {
                    "kind": "two_stage",
                    "link_id": link_id,
                    "direction": direction,
                    "had_rows": existing,
                    "overrides_before": ov_before,
                }
            )
            self._refresh_stats()
            return {"ok": True, "link": self.get_link_detail(link_id)}

    def resolve_tr_path(
        self,
        from_link_id: int,
        to_link_id: int,
        max_bridge_m: float | None = None,
        max_links: int | None = None,
    ) -> dict:
        f_lid = int(from_link_id)
        t_lid = int(to_link_id)
        if f_lid == t_lid:
            return {"ok": False, "code": "no_path", "error": "起點路段與目標路段不可相同"}

        eff_max_links = 8 if max_links is None else int(max_links)
        if eff_max_links < 2 or eff_max_links > 8:
            return {"ok": False, "code": "exceeds_limit", "error": "禁轉路徑段數上限必須介於 2 至 8 段之間"}
        base_bridge_m = 60.0 if max_bridge_m is None else max(0.0, float(max_bridge_m))

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            ft_rows = con.execute(
                "SELECT link_id, from_node, to_node, name, route_ref, oneway, length_m, geom "
                "FROM road_links WHERE link_id IN (?, ?)",
                (f_lid, t_lid),
            ).fetchall()
            ft_map = {int(r[0]): r for r in ft_rows}
            if f_lid not in ft_map:
                con.close()
                return {"ok": False, "code": "no_path", "error": f"找不到起點路段 #{f_lid}"}
            if t_lid not in ft_map:
                con.close()
                return {"ok": False, "code": "no_path", "error": f"找不到目標路段 #{t_lid}"}

            f_row, t_row = ft_map[f_lid], ft_map[t_lid]
            f_ow = str(f_row[5] or "both").strip().lower()
            t_ow = str(t_row[5] or "both").strip().lower()
            if f_ow == "closed" or t_ow == "closed":
                con.close()
                return {"ok": False, "code": "closed_link", "error": "起點或目標路段為封閉禁行狀態 (closed)"}

            f_dirs = _allowed_dirs(f_ow)
            t_dirs = _allowed_dirs(t_ow)
            if not f_dirs or not t_dirs:
                con.close()
                return {"ok": False, "code": "closed_link", "error": "起點或目標路段無法通行"}

            f_u, f_v = int(f_row[1]), int(f_row[2])
            t_u, t_v = int(t_row[1]), int(t_row[2])
            f_coords = decode_linestring(f_row[7])
            t_coords = decode_linestring(t_row[7])

            # Check if from_link and to_link share a junction_group -> relax bridge to 80m & prefer internal links
            shared_junction_id: int | None = None
            preferred_internal: set[int] = set()
            all_pts = list(f_coords) + list(t_coords)
            if _has_junction_groups_table(con):
                f_nset = {f_u, f_v}
                t_nset = {t_u, t_v}
                if all_pts:
                    jg_pad = 0.0018
                    jg_rows = con.execute(
                        "SELECT junction_id, node_ids, internal_link_ids FROM junction_groups "
                        "WHERE center_lon BETWEEN ? AND ? AND center_lat BETWEEN ? AND ?",
                        (
                            min(p[0] for p in all_pts) - jg_pad,
                            max(p[0] for p in all_pts) + jg_pad,
                            min(p[1] for p in all_pts) - jg_pad,
                            max(p[1] for p in all_pts) + jg_pad,
                        ),
                    ).fetchall()
                else:
                    jg_rows = con.execute(
                        "SELECT junction_id, node_ids, internal_link_ids FROM junction_groups"
                    ).fetchall()
                for jr in jg_rows:
                    jnset = set(_parse_int_csv(jr[1]))
                    if (f_nset & jnset) and (t_nset & jnset):
                        if shared_junction_id is None:
                            shared_junction_id = int(jr[0])
                        preferred_internal.update(_parse_int_csv(jr[2]))

            eff_bridge_m = max(base_bridge_m, 80.0) if shared_junction_id is not None else base_bridge_m

            # Gather local road subgraph via sidecar R-Tree (or BFS fallback if index not ready)
            local_lids: set[int] = {f_lid, t_lid}
            if self.index_ready and all_pts:
                minx = min(p[0] for p in all_pts)
                maxx = max(p[0] for p in all_pts)
                miny = min(p[1] for p in all_pts)
                maxy = max(p[1] for p in all_pts)
                pad_deg = (eff_bridge_m + 100.0) / 90_000.0 + 0.0006
                idx = sqlite3.connect(self.index_path)
                for (lid_x,) in idx.execute(
                    "SELECT id FROM links_rtree WHERE maxX >= ? AND minX <= ? AND maxY >= ? AND minY <= ? LIMIT 2500",
                    (minx - pad_deg, maxx + pad_deg, miny - pad_deg, maxy + pad_deg),
                ):
                    local_lids.add(int(lid_x))
                idx.close()

            local_lids.update(preferred_internal)

            links_meta: dict[int, dict] = {}
            adj_out: dict[int, list[tuple[int, bool, int, float]]] = collections.defaultdict(list)
            # node_id -> list of (link_id, fwd, next_exit_node, length_m)

            def _register_link_rows(rows_iter) -> None:
                for lr in rows_iter:
                    lid = int(lr[0])
                    if lid in links_meta:
                        continue
                    ow = str(lr[5] or "both").strip().lower()
                    dirs = _allowed_dirs(ow)
                    u_n, v_n = int(lr[1]), int(lr[2])
                    lm = max(0.0, float(lr[6] or 0))
                    nm = str(lr[3] or lr[4] or f"#{lid}").strip()
                    coords = decode_linestring(lr[7])
                    links_meta[lid] = {
                        "link_id": lid,
                        "u": u_n,
                        "v": v_n,
                        "name": nm,
                        "oneway": ow,
                        "length_m": lm,
                        "coords": [[round(p[0], 6), round(p[1], 6)] for p in coords],
                    }
                    if not dirs:
                        continue
                    for fwd in dirs:
                        en = u_n if fwd else v_n
                        ex = v_n if fwd else u_n
                        adj_out[en].append((lid, fwd, ex, lm))

            if self.index_ready:
                lid_list = sorted(local_lids)
                for i in range(0, len(lid_list), 900):
                    ch = lid_list[i : i + 900]
                    ph = ",".join("?" for _ in ch)
                    _register_link_rows(
                        con.execute(
                            f"SELECT link_id, from_node, to_node, name, route_ref, oneway, length_m, geom "
                            f"FROM road_links WHERE link_id IN ({ph})",
                            ch,
                        ).fetchall()
                    )
            else:
                # Fallback without sidecar index: register f/t & expand small BFS over nodes
                _register_link_rows([f_row, t_row])
                frontier = {f_u, f_v, t_u, t_v}
                seen_n: set[int] = set()
                for _hop in range(min(eff_max_links, 8)):
                    todo = sorted(frontier - seen_n)
                    if not todo:
                        break
                    seen_n.update(todo)
                    next_f: set[int] = set()
                    for i in range(0, len(todo), 400):
                        ch = todo[i : i + 400]
                        ph = ",".join("?" for _ in ch)
                        rows = con.execute(
                            f"SELECT link_id, from_node, to_node, name, route_ref, oneway, length_m, geom "
                            f"FROM road_links WHERE from_node IN ({ph}) OR to_node IN ({ph})",
                            ch + ch,
                        ).fetchall()
                        _register_link_rows(rows)
                        for lr in rows:
                            if float(lr[6] or 0) <= eff_bridge_m:
                                next_f.add(int(lr[1]))
                                next_f.add(int(lr[2]))
                    frontier = next_f
            con.close()

            target_entries: dict[int, list[bool]] = collections.defaultdict(list)
            for t_fwd in t_dirs:
                t_enter = t_u if t_fwd else t_v
                target_entries[t_enter].append(t_fwd)

            def _search_k_paths(hop_limit: int, k_limit: int = 3) -> list[dict]:
                # Dijkstra over directed simple link paths
                # heap item: (rank_cost, bridge_m, hop_count, seq_id, cur_exit_node, path_list, visited_nodes)
                pq: list[tuple] = []
                seq = 0
                for f_fwd in f_dirs:
                    f_enter = f_u if f_fwd else f_v
                    f_exit = f_v if f_fwd else f_u
                    seq += 1
                    heapq.heappush(
                        pq,
                        (0.0, 0.0, 1, seq, f_exit, [(f_lid, f_fwd)], {f_enter, f_exit}),
                    )

                found_paths: list[dict] = []
                seen_sig: set[tuple[str, ...]] = set()
                state_visits: dict[tuple[int, bool], int] = collections.defaultdict(int)
                pops = 0
                max_pops = 4500

                while pq and len(found_paths) < k_limit and pops < max_pops:
                    rank_cost, bridge_m, hops, _seq, cur_node, path, vis_nodes = heapq.heappop(pq)
                    pops += 1
                    last_state = path[-1]
                    state_visits[last_state] += 1
                    if state_visits[last_state] > k_limit + 4:
                        continue

                    # Check if cur_node directly enters to_link
                    if cur_node in target_entries and hops + 1 <= hop_limit:
                        for t_fwd in target_entries[cur_node]:
                            full_path = path + [(t_lid, t_fwd)]
                            sig = tuple(f"{'+' if fw else '-'}{ld}" for ld, fw in full_path)
                            if sig in seen_sig:
                                continue
                            seen_sig.add(sig)
                            inter_lids = [ld for ld, _ in full_path[1:-1]]
                            all_int = all(ld in preferred_internal for ld in inter_lids) if shared_junction_id is not None else False
                            found_paths.append(
                                {
                                    "signed_path": list(sig),
                                    "link_ids": [ld for ld, _ in full_path],
                                    "link_names": [links_meta[ld]["name"] for ld, _ in full_path],
                                    "bridge_length_m": int(round(bridge_m)),
                                    "bridge_link_count": len(inter_lids),
                                    "all_internal": bool(all_int),
                                    "coords_list": [links_meta[ld]["coords"] for ld, _ in full_path],
                                }
                            )
                            if len(found_paths) >= k_limit:
                                break
                        if len(found_paths) >= k_limit:
                            break

                    # Expand intermediate bridge links (must leave room for to_link => hops + 2 <= hop_limit)
                    if hops + 2 > hop_limit:
                        continue

                    used_lids = {ld for ld, _ in path}
                    for n_lid, n_fwd, n_exit, n_len in adj_out.get(cur_node, ()):
                        if n_lid == t_lid or n_lid in used_lids:
                            continue
                        if n_exit in vis_nodes:
                            continue
                        new_bridge = bridge_m + n_len
                        if new_bridge > eff_bridge_m + 1e-6:
                            continue
                        ext_pen = 0.0
                        if shared_junction_id is not None and n_lid not in preferred_internal:
                            ext_pen = 6.0
                        seq += 1
                        heapq.heappush(
                            pq,
                            (
                                rank_cost + n_len + ext_pen,
                                new_bridge,
                                hops + 1,
                                seq,
                                n_exit,
                                path + [(n_lid, n_fwd)],
                                vis_nodes | {n_exit},
                            ),
                        )

                found_paths.sort(
                    key=lambda c: (
                        0 if (shared_junction_id is not None and c["all_internal"]) else 1,
                        c["bridge_length_m"],
                        len(c["signed_path"]),
                    )
                )
                return found_paths[:k_limit]

            candidates = _search_k_paths(eff_max_links, k_limit=3)
            if not candidates:
                # Check if a path exists within bridge_m if hop limit were relaxed -> exceeds_limit
                relaxed = _search_k_paths(min(16, eff_max_links + 8), k_limit=1)
                if relaxed:
                    return {
                        "ok": False,
                        "code": "exceeds_limit",
                        "error": f"兩路段間最短連通路徑需要 {len(relaxed[0]['signed_path'])} 段，超過上限 {eff_max_links} 段",
                    }
                return {
                    "ok": False,
                    "code": "no_path",
                    "error": f"在 {int(eff_bridge_m)}m 範圍內找不到符合單行道方向之連通路徑（{links_meta[f_lid]['name']} → {links_meta[t_lid]['name']}）",
                }

            best = candidates[0]
            status = "resolved"
            if len(candidates) >= 2:
                c0, c1 = candidates[0], candidates[1]
                # Direct shared-node turn (0 bridge links) should not be flagged ambiguous by a nearby detour alley
                if not (c0["bridge_link_count"] == 0 and c1["bridge_link_count"] > 0):
                    d0 = float(c0["bridge_length_m"])
                    d1 = float(c1["bridge_length_m"])
                    # Ambiguous if runner-up is within <= 15m OR <= 1.5x of shortest
                    if (d1 - d0 <= 15.0) or (d0 > 0.0 and d1 <= 1.5 * d0):
                        status = "ambiguous"

            return {
                "ok": True,
                "status": status,
                "signed_path": best["signed_path"],
                "link_ids": best["link_ids"],
                "link_names": best["link_names"],
                "bridge_length_m": best["bridge_length_m"],
                "bridge_link_count": best["bridge_link_count"],
                "junction_id": shared_junction_id,
                "max_bridge_m": int(eff_bridge_m),
                "candidates": candidates,
            }

    def add_turn_restriction(
        self,
        link_ids: list[int],
        rule_type: str = "no_turn",
        applies_car: int = 1,
        applies_bigbike: int = 1,
        applies_scooter: int = 1,
        days: str = "all",
        time_windows: list[dict] | None = None,
        note: str = "",
        signed_path: list[str] | None = None,
    ) -> dict:
        use_signed = bool(signed_path and len(signed_path) > 0)
        if use_signed:
            if len(signed_path) < 2:
                return {"ok": False, "error": "禁轉路徑至少需要 2 條相連路段"}
            if len(signed_path) > 8:
                return {"ok": False, "error": f"禁轉路徑不可超過 8 段（目前 {len(signed_path)} 段）"}
            parsed_signed: list[tuple[int, bool]] = []
            for raw_tok in signed_path:
                tok = str(raw_tok or "").strip()
                if not tok:
                    return {"ok": False, "error": "signed_path 含有空項目"}
                sign_char = tok[0]
                if sign_char in ("+", "-"):
                    num_part = tok[1:]
                    fwd = sign_char == "+"
                else:
                    num_part = tok
                    fwd = True
                if not num_part.isdigit():
                    return {"ok": False, "error": f"無效的 signed_path 項目：{tok}"}
                parsed_signed.append((int(num_part), fwd))
            query_lids = [lid for lid, _ in parsed_signed]
        else:
            if len(link_ids) < 2:
                return {"ok": False, "error": "禁轉至少需要點選 2 條相連路段（進入路段 → 目標路段）"}
            if len(link_ids) > 8:
                return {"ok": False, "error": f"禁轉路徑不可超過 8 段（目前 {len(link_ids)} 段）"}
            query_lids = [int(x) for x in link_ids]
            parsed_signed = []

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            info_map = {}
            for lid in query_lids:
                if lid in info_map:
                    continue
                row = con.execute(
                    "SELECT link_id, from_node, to_node, name, oneway, geom FROM road_links WHERE link_id = ?", (int(lid),)
                ).fetchone()
                if not row:
                    con.close()
                    return {"ok": False, "error": f"找不到路段 #{lid}"}
                info_map[int(lid)] = {
                    "u": int(row[1]),
                    "v": int(row[2]),
                    "name": str(row[3] or f"#{lid}"),
                    "oneway": str(row[4] or "both").strip().lower(),
                    "coords": decode_linestring(row[5]),
                }

            signed_tokens: list[tuple[int, bool]] = []
            if use_signed:
                signed_tokens = parsed_signed
                # Verify connectivity for consecutive directed segments
                for i in range(len(signed_tokens) - 1):
                    a_id, a_fwd = signed_tokens[i]
                    b_id, b_fwd = signed_tokens[i + 1]
                    if a_id == b_id:
                        con.close()
                        return {"ok": False, "error": f"禁轉路徑不可連續重複同一路段 #{a_id}"}
                    a, b = info_map[a_id], info_map[b_id]
                    a_exit = a["v"] if a_fwd else a["u"]
                    b_enter = b["u"] if b_fwd else b["v"]
                    if a_exit != b_enter:
                        con.close()
                        return {
                            "ok": False,
                            "error": f"路段 {'+' if a_fwd else '-'}{a_id} ({a['name']}) 出口節點 #{a_exit} 與 {'+' if b_fwd else '-'}{b_id} ({b['name']}) 入口節點 #{b_enter} 未相連",
                        }
            else:
                # Resolve exact traversal directions (+ or -) from shared junction nodes
                for i in range(len(query_lids) - 1):
                    a_id, b_id = query_lids[i], query_lids[i + 1]
                    if a_id == b_id:
                        con.close()
                        return {"ok": False, "error": f"禁轉路徑不可連續重複同一路段 #{a_id}"}
                    a, b = info_map[a_id], info_map[b_id]
                    shared = {a["u"], a["v"]} & {b["u"], b["v"]}
                    if not shared:
                        con.close()
                        return {
                            "ok": False,
                            "error": f"路段 #{a_id} ({a['name']}) 與 #{b_id} ({b['name']}) 未在同一個節點相連！請先確認拓撲或使用分割工具。",
                        }
                    if len(shared) == 1:
                        jct = next(iter(shared))
                    else:
                        # Parallel double-node links: prefer oneway-legal traversal if unique
                        cand_jct = a["v"]
                        for test_jct in (a["v"], a["u"]):
                            af = a["v"] == test_jct
                            bf = b["u"] == test_jct
                            if (af in _allowed_dirs(a["oneway"])) and (bf in _allowed_dirs(b["oneway"])):
                                if i == 0 or signed_tokens[-1][1] == af:
                                    cand_jct = test_jct
                                    break
                        jct = cand_jct
                    a_fwd = a["v"] == jct
                    b_fwd = b["u"] == jct
                    if i == 0:
                        signed_tokens.append((a_id, a_fwd))
                    else:
                        if signed_tokens[-1][1] != a_fwd:
                            con.close()
                            return {"ok": False, "error": f"路段 #{a_id} 在連續路徑中行進方向不一致"}
                    signed_tokens.append((b_id, b_fwd))

            # Strict oneway legality check for EVERY segment
            for lid, fwd in signed_tokens:
                ow = info_map[lid]["oneway"]
                nm = info_map[lid]["name"]
                if ow == "closed":
                    con.close()
                    return {"ok": False, "error": f"路段 #{lid} ({nm}) 為封閉禁行狀態 (closed)，無法建立禁轉"}
                if fwd and ow == "backward":
                    con.close()
                    return {"ok": False, "error": f"路段 #{lid} ({nm}) 為反向單行道，不可正向 (+{lid}) 通行"}
                if (not fwd) and ow == "forward":
                    con.close()
                    return {"ok": False, "error": f"路段 #{lid} ({nm}) 為正向單行道，不可反向 (-{lid}) 通行"}

            link_path = ",".join(f"{'+' if fwd else '-'}{lid}" for lid, fwd in signed_tokens)

            # Intern optional time windows into time_windows table
            tw_ids: list[str] = []
            tw_clean_list: list[dict] = []
            for tw in (time_windows or []):
                tf = str(tw.get("time_from", "")).strip()
                tt = str(tw.get("time_to", "")).strip()
                if not tf or not tt:
                    continue
                df = str(tw.get("date_from", "01-01")).strip() or "01-01"
                dt = str(tw.get("date_to", "12-31")).strip() or "12-31"
                tw_clean_list.append({"date_from": df, "date_to": dt, "time_from": tf, "time_to": tt})
                ex = con.execute(
                    "SELECT window_id FROM time_windows WHERE date_from=? AND date_to=? AND time_from=? AND time_to=?",
                    (df, dt, tf, tt),
                ).fetchone()
                if ex:
                    tw_ids.append(str(ex[0]))
                else:
                    max_w = con.execute("SELECT COALESCE(MAX(window_id), 0) FROM time_windows").fetchone()[0]
                    new_w = int(max_w) + 1
                    con.execute(
                        "INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)",
                        (new_w, df, dt, tf, tt),
                    )
                    tw_ids.append(str(new_w))
            tw_ids_str = ",".join(tw_ids)

            cur = con.execute(
                "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) "
                "VALUES (?,?,?,?,?,?,?,'custom_override')",
                (
                    rule_type or "no_turn",
                    link_path,
                    int(applies_car),
                    int(applies_bigbike),
                    int(applies_scooter),
                    days or "all",
                    tw_ids_str,
                ),
            )
            new_rid = int(cur.lastrowid)
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                for lid, _fwd in signed_tokens:
                    idx.execute("INSERT INTO tr_link_map VALUES (?,?)", (lid, new_rid))
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            # Build spatial anchor list for custom_overrides.json
            link_anchors = []
            for lid, fwd in signed_tokens:
                mlon, mlat, mbrg = polyline_midpoint_and_heading(info_map[lid]["coords"], forward=fwd)
                link_anchors.append({"lat": round(mlat, 6), "lon": round(mlon, 6), "heading_deg": round(mbrg, 1)})

            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            rule_obj = {
                "id": _new_rule_id(f"tr_{new_rid}"),
                "enabled": True,
                "note": note or f"禁轉 {' -> '.join(info_map[lid]['name'] for lid, _ in signed_tokens)}",
                "restriction_id_hint": new_rid,
                "rule_type": rule_type or "no_turn",
                "from_lat": link_anchors[0]["lat"],
                "from_lon": link_anchors[0]["lon"],
                "from_heading_deg": link_anchors[0]["heading_deg"],
                "to_lat": link_anchors[-1]["lat"],
                "to_lon": link_anchors[-1]["lon"],
                "to_heading_deg": link_anchors[-1]["heading_deg"],
                "links": link_anchors,
                "applies_car": int(applies_car),
                "applies_bigbike": int(applies_bigbike),
                "applies_scooter": int(applies_scooter),
                "days": days or "all",
                "time_windows": tw_clean_list,
            }
            ov_after["turn_restrictions"].append(rule_obj)
            self._save_overrides(ov_after)

            self._push_undo({"kind": "add_tr", "restriction_id": new_rid, "overrides_before": ov_before})
            self._refresh_stats()
            return {"ok": True, "restriction_id": new_rid, "link_path": link_path}

    def delete_turn_restriction(self, restriction_id: int, note: str = "") -> dict:
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            r = con.execute(
                "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source "
                "FROM turn_restrictions WHERE restriction_id = ?",
                (restriction_id,),
            ).fetchone()
            if not r:
                con.close()
                return {"ok": False, "error": f"找不到禁轉規則 #{restriction_id}"}

            toks = [t.strip() for t in str(r[2] or "").split(",") if t.strip()]
            anchors = []
            for tok in toks:
                try:
                    lid = abs(int(tok))
                    fwd = not tok.startswith("-")
                except ValueError:
                    continue
                lr = con.execute("SELECT geom FROM road_links WHERE link_id = ?", (lid,)).fetchone()
                if lr:
                    coords = decode_linestring(lr[0])
                    if len(coords) >= 2:
                        mlon, mlat, mbrg = polyline_midpoint_and_heading(coords, forward=fwd)
                        anchors.append({"lat": round(mlat, 6), "lon": round(mlon, 6), "heading_deg": round(mbrg, 1)})

            con.execute("DELETE FROM turn_restrictions WHERE restriction_id = ?", (restriction_id,))
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                idx.execute("DELETE FROM tr_link_map WHERE restriction_id = ?", (restriction_id,))
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            if r[8] == "custom_override":
                ov_after["turn_restrictions"] = [
                    x for x in ov_after["turn_restrictions"] if x.get("restriction_id_hint") != restriction_id
                ]
            elif len(anchors) >= 2:
                ov_after["turn_restriction_removals"].append(
                    {
                        "id": _new_rule_id(f"rmtr_{restriction_id}"),
                        "enabled": True,
                        "note": note or f"移除既有禁轉 #{restriction_id} ({r[2]})",
                        "from_lat": anchors[0]["lat"],
                        "from_lon": anchors[0]["lon"],
                        "from_heading_deg": anchors[0]["heading_deg"],
                        "to_lat": anchors[-1]["lat"],
                        "to_lon": anchors[-1]["lon"],
                        "to_heading_deg": anchors[-1]["heading_deg"],
                        "links": anchors,
                    }
                )
            self._save_overrides(ov_after)

            self._push_undo({"kind": "delete_tr", "old_row": list(r), "overrides_before": ov_before})
            self._refresh_stats()
            return {"ok": True, "restriction_id": restriction_id}

    # -------------------------------------------------------------------------
    # Enforcement Cameras CRUD (fixed / mobile / ai_enforcement / section / red_light)
    # -------------------------------------------------------------------------
    def _snap_camera_to_link(
        self,
        lon: float,
        lat: float,
        explicit_link_id: int | None = None,
        explicit_heading: float | None = None,
    ) -> dict:
        """Snaps a camera point to explicit_link_id or nearest road_link within 80m."""
        con = sqlite3.connect(self.gpkg_path)
        chosen = None
        if explicit_link_id and int(explicit_link_id) > 0:
            r = con.execute(
                "SELECT link_id, name, oneway, geom FROM road_links WHERE link_id = ?",
                (int(explicit_link_id),),
            ).fetchone()
            if r:
                chosen = (int(r[0]), str(r[1] or ""), str(r[2] or "both"), decode_linestring(r[3]))
        if chosen is None and self.index_ready:
            deg = 80.0 / 90_000.0 + 0.0005
            idx = sqlite3.connect(self.index_path)
            lids = [
                x[0]
                for x in idx.execute(
                    "SELECT id FROM links_rtree WHERE maxX >= ? AND minX <= ? AND maxY >= ? AND minY <= ? LIMIT 200",
                    (lon - deg, lon + deg, lat - deg, lat + deg),
                )
            ]
            idx.close()
            if lids:
                ph = ",".join("?" for _ in lids)
                best_d = 85.0
                for lid, nm, ow, geom in con.execute(
                    f"SELECT link_id, name, oneway, geom FROM road_links WHERE link_id IN ({ph})", lids
                ):
                    coords = decode_linestring(geom)
                    if len(coords) < 2:
                        continue
                    _, _, _, d = project_and_split_polyline(coords, lon, lat)
                    if d < best_d:
                        best_d = d
                        chosen = (int(lid), str(nm or ""), str(ow or "both"), coords)
        con.close()

        if chosen is None or len(chosen[3]) < 2:
            return {
                "link_id": int(explicit_link_id or 0),
                "direction": "forward",
                "offset_m": 0,
                "heading_deg": round(float(explicit_heading or 0.0) % 360.0, 1),
                "road_name": "",
            }

        lid, nm, ow, coords = chosen
        _, c1, c2, _ = project_and_split_polyline(coords, lon, lat)
        fwd_brg = bearing_deg(c1[-2][0], c1[-2][1], c1[-1][0], c1[-1][1]) if len(c1) >= 2 else polyline_midpoint_and_heading(coords, True)[2]
        bwd_brg = (fwd_brg + 180.0) % 360.0

        direction = "forward"
        heading = fwd_brg
        if explicit_heading is not None:
            eh = float(explicit_heading) % 360.0
            df = abs((eh - fwd_brg + 180.0) % 360.0 - 180.0)
            db = abs((eh - bwd_brg + 180.0) % 360.0 - 180.0)
            if db < df and ow != "forward":
                direction = "backward"
            heading = eh
        elif ow == "backward":
            direction = "backward"
            heading = bwd_brg

        offset_m = polyline_length_m(c1) if direction == "forward" else polyline_length_m(c2)
        return {
            "link_id": lid,
            "direction": direction,
            "offset_m": int(offset_m),
            "heading_deg": round(heading % 360.0, 1),
            "road_name": nm,
        }

    def add_camera(self, data: dict, note: str = "") -> dict:
        try:
            lon = float(data["lon"])
            lat = float(data["lat"])
        except (KeyError, TypeError, ValueError):
            return {"ok": False, "error": "新增測速必須提供有效的 lon 與 lat 座標"}
        if not (-180.0 <= lon <= 180.0 and -90.0 <= lat <= 90.0):
            return {"ok": False, "error": "座標超出範圍"}

        ctype = str(data.get("camera_type") or "fixed_speed").strip()
        if ctype not in CAMERA_TYPES:
            return {"ok": False, "error": f"不支援的測速類型：{ctype}"}

        explicit_lid = int(data["link_id"]) if data.get("link_id") else None
        explicit_hdg = float(data["heading_deg"]) if data.get("heading_deg") not in (None, "") else None
        snapped = self._snap_camera_to_link(lon, lat, explicit_lid, explicit_hdg)

        link_id = int(data.get("link_id") or snapped["link_id"] or 0)
        direction = str(data.get("direction") or snapped["direction"] or "forward")
        if direction not in ("forward", "backward"):
            direction = "forward"
        offset_m = int(data.get("offset_m") if data.get("offset_m") not in (None, "") else snapped["offset_m"])
        speed_limit = int(data.get("speed_limit_kmh") or 0)
        section_len = int(data.get("section_length_m") or 0)
        paired_id = int(data.get("paired_camera_id") or 0)
        heading_deg = float(data["heading_deg"]) if data.get("heading_deg") not in (None, "") else snapped["heading_deg"]
        road_name = str(data.get("road_name") if data.get("road_name") is not None else snapped["road_name"]).strip()
        if not road_name:
            road_name = snapped["road_name"]
        enf_tags = str(data.get("enforcement_tags") or "").strip()
        enf_label = str(data.get("enforcement_label") or "").strip()
        geom_blob = gpkg_geom_envelope(wkb_point(lon, lat), srid=4326)

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            max_cid = con.execute("SELECT COALESCE(MAX(camera_id), 0) FROM enforcement_cameras").fetchone()[0]
            new_cid = int(max_cid) + 1
            con.execute(
                "INSERT INTO enforcement_cameras "
                "(camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, section_length_m, "
                "paired_camera_id, heading_deg, road_name, enforcement_tags, enforcement_label, source, updated_at, geom) "
                "VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (
                    new_cid, ctype, link_id, direction, offset_m, speed_limit, section_len,
                    paired_id, heading_deg, road_name, enf_tags, enf_label, "manual_edit", _today_str(), geom_blob,
                ),
            )
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._update_sidecar_camera(idx, new_cid, lon, lat, ctype, speed_limit, road_name, enf_label)
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            ov_after["camera_overrides"].append(
                {
                    "id": _new_rule_id(f"cam_add_{new_cid}"),
                    "enabled": True,
                    "action": "add",
                    "note": note or f"新增測速 #{new_cid} {road_name} ({ctype}, {speed_limit}km/h)".strip(),
                    "camera_id_hint": new_cid,
                    "lat": round(lat, 6),
                    "lon": round(lon, 6),
                    "camera_type": ctype,
                    "link_id": link_id,
                    "direction": direction,
                    "offset_m": offset_m,
                    "speed_limit_kmh": speed_limit,
                    "section_length_m": section_len,
                    "paired_camera_id": paired_id,
                    "heading_deg": round(heading_deg, 1),
                    "road_name": road_name,
                    "enforcement_tags": enf_tags,
                    "enforcement_label": enf_label,
                }
            )
            self._save_overrides(ov_after)
            self._push_undo({"kind": "add_camera", "camera_id": new_cid, "overrides_before": ov_before})
            self._refresh_stats()
            return {"ok": True, "camera_id": new_cid, "camera": self.get_camera_detail(new_cid)}

    def update_camera(self, camera_id: int, updates: dict, note: str = "") -> dict:
        cid = int(camera_id)
        clean: dict = {}
        for k, v in updates.items():
            if k in EDITABLE_CAMERA_FIELDS:
                clean[k] = EDITABLE_CAMERA_FIELDS[k](v)
        if "camera_type" in clean and clean["camera_type"] not in CAMERA_TYPES:
            return {"ok": False, "error": f"不支援的測速類型：{clean['camera_type']}"}
        if "direction" in clean and clean["direction"] not in ("forward", "backward"):
            return {"ok": False, "error": "direction 必須為 forward 或 backward"}

        move_pt = None
        if "lon" in updates and "lat" in updates:
            mlon, mlat = float(updates["lon"]), float(updates["lat"])
            if not (-180.0 <= mlon <= 180.0 and -90.0 <= mlat <= 90.0):
                return {"ok": False, "error": "座標超出範圍"}
            move_pt = (mlon, mlat)

        if not clean and move_pt is None:
            return {"ok": False, "error": "沒有可更新的測速欄位"}

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            old_row = con.execute(
                "SELECT camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, "
                "section_length_m, paired_camera_id, heading_deg, road_name, enforcement_tags, "
                "enforcement_label, source, updated_at, geom "
                "FROM enforcement_cameras WHERE camera_id = ?",
                (cid,),
            ).fetchone()
            if not old_row:
                con.close()
                return {"ok": False, "error": f"找不到測速點 #{cid}"}

            old_pt = decode_point(old_row[14]) or (121.54, 25.04)
            new_pt = move_pt or old_pt

            set_parts = [f"{c} = ?" for c in clean.keys()]
            params = [clean[c] for c in clean.keys()]
            if move_pt is not None:
                set_parts.append("geom = ?")
                params.append(gpkg_geom_envelope(wkb_point(new_pt[0], new_pt[1]), srid=4326))
            set_parts.extend(["source = 'manual_edit'", "updated_at = ?"])
            params.extend([_today_str(), cid])

            con.execute(f"UPDATE enforcement_cameras SET {', '.join(set_parts)} WHERE camera_id = ?", params)
            con.commit()
            con.close()

            new_detail = self.get_camera_detail(cid)
            assert new_detail is not None
            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._update_sidecar_camera(
                    idx,
                    cid,
                    new_detail["lon"],
                    new_detail["lat"],
                    new_detail["camera_type"],
                    new_detail["speed_limit_kmh"],
                    new_detail["road_name"],
                    new_detail["enforcement_label"],
                )
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            merged = False
            for existing in ov_after["camera_overrides"]:
                if existing.get("camera_id_hint") == cid and existing.get("action") == "update" and existing.get("enabled", True):
                    existing.setdefault("set", {}).update(clean)
                    if move_pt is not None:
                        existing["lon"] = round(new_pt[0], 6)
                        existing["lat"] = round(new_pt[1], 6)
                    if note:
                        existing["note"] = note
                    merged = True
                    break
            if not merged:
                ov_after["camera_overrides"].append(
                    {
                        "id": _new_rule_id(f"cam_upd_{cid}"),
                        "enabled": True,
                        "action": "update",
                        "note": note or f"編輯測速 #{cid} {new_detail['road_name']}".strip(),
                        "camera_id_hint": cid,
                        "lat": round(new_detail["lat"], 6),
                        "lon": round(new_detail["lon"], 6),
                        "set": clean,
                    }
                )
            self._save_overrides(ov_after)
            self._push_undo({"kind": "update_camera", "camera_id": cid, "old_row": list(old_row), "overrides_before": ov_before})
            return {"ok": True, "camera": new_detail}

    def delete_camera(self, camera_id: int, note: str = "") -> dict:
        cid = int(camera_id)
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            old_row = con.execute(
                "SELECT camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, "
                "section_length_m, paired_camera_id, heading_deg, road_name, enforcement_tags, "
                "enforcement_label, source, updated_at, geom "
                "FROM enforcement_cameras WHERE camera_id = ?",
                (cid,),
            ).fetchone()
            if not old_row:
                con.close()
                return {"ok": False, "error": f"找不到測速點 #{cid}"}

            pt = decode_point(old_row[14]) or (121.54, 25.04)
            con.execute("DELETE FROM enforcement_cameras WHERE camera_id = ?", (cid,))
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._delete_sidecar_camera(idx, cid)
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            ov_after["camera_overrides"].append(
                {
                    "id": _new_rule_id(f"cam_del_{cid}"),
                    "enabled": True,
                    "action": "delete",
                    "note": note or f"刪除測速 #{cid} {old_row[9] or ''} ({old_row[1]})".strip(),
                    "camera_id_hint": cid,
                    "lat": round(pt[1], 6),
                    "lon": round(pt[0], 6),
                }
            )
            self._save_overrides(ov_after)
            self._push_undo({"kind": "delete_camera", "camera_id": cid, "old_row": list(old_row), "overrides_before": ov_before})
            self._refresh_stats()
            return {"ok": True, "camera_id": cid}

    # -------------------------------------------------------------------------
    # Lane Connections Visual Editor CRUD
    # -------------------------------------------------------------------------
    def set_link_lanes(self, link_id: int, lanes: list[dict], note: str = "") -> dict:
        lid = int(link_id)
        cleaned: list[dict] = []
        allowed_arrows = set("LSRU")
        for item in (lanes or []):
            try:
                first_lane = max(1, int(item.get("first_lane", 1)))
                lane_count = max(1, int(item.get("lane_count", 1)))
            except (TypeError, ValueError):
                return {"ok": False, "error": "first_lane / lane_count 必須為正整數"}
            raw_arrows = str(item.get("lane_arrows") or "").strip().upper()
            if not raw_arrows:
                continue
            segs = [s.strip() for s in raw_arrows.split("|") if s.strip()]
            if not segs:
                continue
            norm_segs = []
            for seg in segs:
                chars = "".join(ch for ch in "LSRU" if ch in seg)
                if not chars or any(ch not in allowed_arrows for ch in seg):
                    return {"ok": False, "error": f"無效的車道箭頭代碼：{seg}（僅允許 L / S / R / U 與 | 分隔）"}
                norm_segs.append(chars)
            norm_arrows = "|".join(norm_segs)
            to_raw = str(item.get("to_link_ids") or "").strip()
            to_clean = ",".join(t.strip() for t in to_raw.split(",") if t.strip().lstrip("-").isdigit())
            cleaned.append(
                {
                    "first_lane": first_lane,
                    "lane_count": max(lane_count, len(norm_segs)) if len(norm_segs) > 1 else lane_count,
                    "lane_arrows": norm_arrows,
                    "to_link_ids": to_clean,
                }
            )

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            lrow = con.execute("SELECT name, geom FROM road_links WHERE link_id = ?", (lid,)).fetchone()
            if not lrow:
                con.close()
                return {"ok": False, "error": f"找不到路段 #{lid}"}
            coords = decode_linestring(lrow[1])
            old_rows = con.execute(
                "SELECT id, from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source "
                "FROM lane_connections WHERE from_link_id = ?",
                (lid,),
            ).fetchall()

            con.execute("DELETE FROM lane_connections WHERE from_link_id = ?", (lid,))
            for ln in cleaned:
                con.execute(
                    "INSERT INTO lane_connections (from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source) "
                    "VALUES (?,?,?,?,?,'manual_edit')",
                    (lid, ln["first_lane"], ln["lane_count"], ln["lane_arrows"], ln["to_link_ids"]),
                )
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            mlon, mlat, mbrg = polyline_midpoint_and_heading(coords, forward=True)
            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            merged = False
            for existing in ov_after["lane_overrides"]:
                if existing.get("link_id_hint") == lid and existing.get("enabled", True):
                    existing["lanes"] = cleaned
                    if note:
                        existing["note"] = note
                    merged = True
                    break
            if not merged:
                ov_after["lane_overrides"].append(
                    {
                        "id": _new_rule_id(f"lane_{lid}"),
                        "enabled": True,
                        "note": note or f"編輯路段 #{lid} ({lrow[0] or ''}) 車道箭頭".strip(),
                        "link_id_hint": lid,
                        "lat": round(mlat, 6),
                        "lon": round(mlon, 6),
                        "heading_deg": round(mbrg, 1),
                        "lanes": cleaned,
                    }
                )
            self._save_overrides(ov_after)
            self._push_undo({"kind": "set_lanes", "link_id": lid, "old_rows": [list(r) for r in old_rows], "overrides_before": ov_before})
            return {"ok": True, "link": self.get_link_detail(lid)}

    # -------------------------------------------------------------------------
    # Merge Intersection Nodes (Safe Topology Migration + Override + Full Undo)
    # -------------------------------------------------------------------------
    def merge_nodes(self, node_ids: list[int], target_mode: str = "first", note: str = "") -> dict:
        unique_nids: list[int] = []
        seen_n: set[int] = set()
        for raw in (node_ids or []):
            nid = int(raw)
            if nid not in seen_n:
                seen_n.add(nid)
                unique_nids.append(nid)
        if len(unique_nids) < 2:
            return {"ok": False, "error": "合併路口至少需要選擇 2 個不同的節點"}
        if target_mode not in ("first", "centroid"):
            return {"ok": False, "error": "target_mode 必須為 first 或 centroid"}

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            ph_n = ",".join("?" for _ in unique_nids)
            node_rows = con.execute(
                f"SELECT node_id, x_twd97, y_twd97, geom FROM road_nodes WHERE node_id IN ({ph_n})",
                unique_nids,
            ).fetchall()
            node_map = {int(r[0]): r for r in node_rows}
            missing = [nid for nid in unique_nids if nid not in node_map]
            if missing:
                con.close()
                return {"ok": False, "error": f"找不到節點：{', '.join('#' + str(m) for m in missing)}"}

            # Decode coords & verify max pairwise distance <= 80m
            node_pts: dict[int, tuple[float, float]] = {}
            node_xy97: dict[int, tuple[float, float]] = {}
            for nid in unique_nids:
                nr = node_map[nid]
                pt = decode_point(nr[3])
                if not pt:
                    con.close()
                    return {"ok": False, "error": f"節點 #{nid} 幾何無效"}
                node_pts[nid] = pt
                node_xy97[nid] = (float(nr[1]), float(nr[2]))

            max_dist = 0.0
            for i in range(len(unique_nids)):
                x1, y1 = node_xy97[unique_nids[i]]
                for j in range(i + 1, len(unique_nids)):
                    x2, y2 = node_xy97[unique_nids[j]]
                    d = math.hypot(x2 - x1, y2 - y1)
                    if d > max_dist:
                        max_dist = d
            if max_dist > 80.0:
                con.close()
                return {
                    "ok": False,
                    "error": f"所選節點相距過遠（最大距離 {max_dist:.1f}m > 80m 上限），為避免破壞路網拓撲已拒絕合併。",
                }

            keep_nid = unique_nids[0]
            drop_nids = unique_nids[1:]
            merge_set = set(unique_nids)

            if target_mode == "centroid":
                tgt_lon = sum(node_pts[n][0] for n in unique_nids) / len(unique_nids)
                tgt_lat = sum(node_pts[n][1] for n in unique_nids) / len(unique_nids)
                tx, ty = wgs84_to_twd97(tgt_lon, tgt_lat)
                tgt_x, tgt_y = int(round(tx)), int(round(ty))
            else:
                tgt_lon, tgt_lat = node_pts[keep_nid]
                tgt_x, tgt_y = int(node_map[keep_nid][1]), int(node_map[keep_nid][2])

            col_names = [d[0] for d in con.execute("SELECT * FROM road_links LIMIT 0").description]
            c_idx = {c: i for i, c in enumerate(col_names)}

            touching_rows = con.execute(
                f"SELECT * FROM road_links WHERE from_node IN ({ph_n}) OR to_node IN ({ph_n})",
                unique_nids + unique_nids,
            ).fetchall()

            internal_rows: list[list] = []
            internal_lids: list[int] = []
            incident_undo: list[dict] = []
            rewired_links_info: list[dict] = []
            road_names_seen: list[str] = []

            for row in touching_rows:
                lid = int(row[c_idx["link_id"]])
                u = int(row[c_idx["from_node"]])
                v = int(row[c_idx["to_node"]])
                nm = str(row[c_idx["name"]] or row[c_idx["route_ref"]] or "").strip()
                if nm and nm not in road_names_seen:
                    road_names_seen.append(nm)
                if u in merge_set and v in merge_set:
                    internal_rows.append(list(row))
                    internal_lids.append(lid)
                else:
                    old_coords = decode_linestring(row[c_idx["geom"]])
                    new_coords = list(old_coords)
                    new_u = keep_nid if u in merge_set else u
                    new_v = keep_nid if v in merge_set else v
                    if u in merge_set and new_coords:
                        new_coords[0] = (tgt_lon, tgt_lat)
                    if v in merge_set and new_coords:
                        new_coords[-1] = (tgt_lon, tgt_lat)
                    new_len = polyline_length_m(new_coords) if len(new_coords) >= 2 else int(row[c_idx["length_m"]] or 1)
                    incident_undo.append(
                        {
                            "link_id": lid,
                            "old_u": u,
                            "old_v": v,
                            "old_len": int(row[c_idx["length_m"]] or 1),
                            "old_geom": row[c_idx["geom"]],
                            "old_coords": old_coords,
                            "old_source": row[c_idx["source"]],
                            "old_updated": row[c_idx["updated_at"]],
                            "road_class": str(row[c_idx["road_class"]] or "local"),
                            "name": str(row[c_idx["name"]] or ""),
                            "route_ref": str(row[c_idx["route_ref"]] or ""),
                        }
                    )
                    rewired_links_info.append(
                        {
                            "link_id": lid,
                            "new_u": new_u,
                            "new_v": new_v,
                            "new_len": new_len,
                            "new_coords": new_coords,
                            "road_class": str(row[c_idx["road_class"]] or "local"),
                            "name": str(row[c_idx["name"]] or ""),
                            "route_ref": str(row[c_idx["route_ref"]] or ""),
                        }
                    )

            internal_lid_set = set(internal_lids)
            today = _today_str()

            # 1. Update keep_nid & delete drop_nids
            if target_mode == "centroid":
                con.execute(
                    "UPDATE road_nodes SET x_twd97 = ?, y_twd97 = ?, geom = ? WHERE node_id = ?",
                    (tgt_x, tgt_y, wkb_point(tgt_lon, tgt_lat), keep_nid),
                )
            for dnid in drop_nids:
                con.execute("DELETE FROM road_nodes WHERE node_id = ?", (dnid,))

            # 2. Delete internal short links & rewire incident links
            for ilid in internal_lids:
                con.execute("DELETE FROM road_links WHERE link_id = ?", (ilid,))
            for rw in rewired_links_info:
                con.execute(
                    "UPDATE road_links SET from_node = ?, to_node = ?, length_m = ?, geom = ?, "
                    "source = 'manual_edit', updated_at = ? WHERE link_id = ?",
                    (rw["new_u"], rw["new_v"], rw["new_len"], wkb_linestring(rw["new_coords"]), today, rw["link_id"]),
                )

            # 3. Migrate turn_restrictions referencing any deleted internal link
            tr_updated: list[tuple[int, str, str]] = []  # (rid, old_path, new_path)
            tr_deleted: list[list] = []
            if internal_lid_set:
                affected_rids: list[int] = []
                if self.index_ready:
                    idx_r = sqlite3.connect(self.index_path)
                    ph_i = ",".join("?" for _ in internal_lids)
                    affected_rids = [
                        int(x[0])
                        for x in idx_r.execute(
                            f"SELECT DISTINCT restriction_id FROM tr_link_map WHERE link_id IN ({ph_i})",
                            internal_lids,
                        )
                    ]
                    idx_r.close()
                else:
                    for rid, lpath in con.execute("SELECT restriction_id, link_path FROM turn_restrictions"):
                        toks = [t.strip() for t in str(lpath or "").split(",") if t.strip()]
                        for tok in toks:
                            try:
                                if abs(int(tok)) in internal_lid_set:
                                    affected_rids.append(int(rid))
                                    break
                            except ValueError:
                                pass

                if affected_rids:
                    ph_r = ",".join("?" for _ in affected_rids)
                    tr_rows = con.execute(
                        f"SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, "
                        f"applies_scooter, days, time_window_ids, source FROM turn_restrictions WHERE restriction_id IN ({ph_r})",
                        affected_rids,
                    ).fetchall()
                    for tr in tr_rows:
                        rid = int(tr[0])
                        old_path = str(tr[2] or "")
                        toks = [t.strip() for t in old_path.split(",") if t.strip()]
                        kept_toks: list[str] = []
                        for tok in toks:
                            try:
                                if abs(int(tok)) in internal_lid_set:
                                    continue
                            except ValueError:
                                pass
                            if not kept_toks or kept_toks[-1] != tok:
                                kept_toks.append(tok)
                        is_valid = len(kept_toks) >= 2
                        if is_valid and len(kept_toks) == 2:
                            try:
                                if abs(int(kept_toks[0])) == abs(int(kept_toks[1])):
                                    is_valid = False
                            except ValueError:
                                is_valid = False
                        if is_valid:
                            new_path = ",".join(kept_toks)
                            if new_path != old_path:
                                con.execute(
                                    "UPDATE turn_restrictions SET link_path = ? WHERE restriction_id = ?",
                                    (new_path, rid),
                                )
                                tr_updated.append((rid, old_path, new_path))
                        else:
                            con.execute("DELETE FROM turn_restrictions WHERE restriction_id = ?", (rid,))
                            tr_deleted.append(list(tr))

            # 4. Clean scooter_two_stage_turns on deleted internal links
            deleted_hooks: list[list] = []
            if internal_lids:
                ph_i = ",".join("?" for _ in internal_lids)
                deleted_hooks = [
                    list(hr)
                    for hr in con.execute(
                        f"SELECT id, link_id, direction, source FROM scooter_two_stage_turns WHERE link_id IN ({ph_i})",
                        internal_lids,
                    ).fetchall()
                ]
                if deleted_hooks:
                    con.execute(f"DELETE FROM scooter_two_stage_turns WHERE link_id IN ({ph_i})", internal_lids)

            # 5. Clean lane_connections on deleted internal links & strip invalid to_link_ids on incident links
            deleted_lanes: list[list] = []
            updated_lanes: list[tuple[int, str, str]] = []  # (id, old_to, new_to)
            if internal_lids:
                ph_i = ",".join("?" for _ in internal_lids)
                deleted_lanes = [
                    list(lr)
                    for lr in con.execute(
                        f"SELECT id, from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source "
                        f"FROM lane_connections WHERE from_link_id IN ({ph_i})",
                        internal_lids,
                    ).fetchall()
                ]
                if deleted_lanes:
                    con.execute(f"DELETE FROM lane_connections WHERE from_link_id IN ({ph_i})", internal_lids)
                inc_lids = [rw["link_id"] for rw in rewired_links_info]
                if inc_lids:
                    ph_inc = ",".join("?" for _ in inc_lids)
                    for lane_row_id, to_str in con.execute(
                        f"SELECT id, to_link_ids FROM lane_connections WHERE from_link_id IN ({ph_inc})",
                        inc_lids,
                    ).fetchall():
                        raw_to = str(to_str or "").strip()
                        if not raw_to:
                            continue
                        parts = [p.strip() for p in raw_to.split(",") if p.strip()]
                        kept_parts = [p for p in parts if not (p.lstrip("-").isdigit() and abs(int(p)) in internal_lid_set)]
                        new_to = ",".join(kept_parts)
                        if new_to != raw_to:
                            con.execute("UPDATE lane_connections SET to_link_ids = ? WHERE id = ?", (new_to, lane_row_id))
                            updated_lanes.append((int(lane_row_id), raw_to, new_to))

            # 6. Re-snap enforcement_cameras attached to deleted internal links
            updated_cameras: list[list] = []
            has_cam_tbl = con.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='enforcement_cameras'"
            ).fetchone()
            if has_cam_tbl and internal_lids:
                ph_i = ",".join("?" for _ in internal_lids)
                cam_rows = con.execute(
                    f"SELECT camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, "
                    f"section_length_m, paired_camera_id, heading_deg, road_name, enforcement_tags, "
                    f"enforcement_label, source, updated_at, geom "
                    f"FROM enforcement_cameras WHERE link_id IN ({ph_i})",
                    internal_lids,
                ).fetchall()
                for cr in cam_rows:
                    updated_cameras.append(list(cr))
                    cpt = decode_point(cr[14])
                    new_cam_lid = 0
                    new_cam_off = 0
                    new_cam_rname = str(cr[9] or "")
                    if cpt and rewired_links_info:
                        best_d = 1e18
                        best_rw = None
                        for rw in rewired_links_info:
                            if len(rw["new_coords"]) < 2:
                                continue
                            _, c1, c2, d = project_and_split_polyline(rw["new_coords"], cpt[0], cpt[1])
                            if d < best_d:
                                best_d = d
                                best_rw = (rw, c1, c2)
                        if best_rw is not None:
                            rw_pick, c1, c2 = best_rw
                            new_cam_lid = rw_pick["link_id"]
                            new_cam_off = polyline_length_m(c1) if str(cr[3]) == "forward" else polyline_length_m(c2)
                            if not new_cam_rname and rw_pick["name"]:
                                new_cam_rname = rw_pick["name"]
                    con.execute(
                        "UPDATE enforcement_cameras SET link_id = ?, offset_m = ?, road_name = ?, updated_at = ? WHERE camera_id = ?",
                        (new_cam_lid, new_cam_off, new_cam_rname, today, int(cr[0])),
                    )

            # 6b. R7 Hook: update affected junction_groups (remap drop_nids -> keep_nid, prune degenerate < 2 nodes)
            jg_undo: list[list] = []
            if _has_junction_groups_table(con):
                affected_jgs = self._find_junction_groups_for_nodes(con, merge_set, internal_lid_set)
                if affected_jgs:
                    for jr in affected_jgs:
                        jg_undo.append(list(jr))
                    # Group any colliding junction groups that now share keep_nid
                    merged_into_keep: list[tuple[list, list[int]]] = []
                    other_jgs: list[tuple[list, list[int]]] = []
                    for jr in affected_jgs:
                        old_nids = _parse_int_csv(jr[2])
                        mapped = sorted({keep_nid if n in merge_set else n for n in old_nids})
                        if keep_nid in mapped:
                            merged_into_keep.append((list(jr), mapped))
                        else:
                            other_jgs.append((list(jr), mapped))

                    # Handle groups containing keep_nid (merge into first if >1)
                    if merged_into_keep:
                        primary_jr, _ = merged_into_keep[0]
                        combined_nids = sorted({n for _, m in merged_into_keep for n in m})
                        # Delete extra absorbed groups
                        for extra_jr, _ in merged_into_keep[1:]:
                            con.execute("DELETE FROM junction_groups WHERE junction_id = ?", (int(extra_jr[0]),))
                        p_jid = int(primary_jr[0])
                        if len(combined_nids) < 2:
                            con.execute("DELETE FROM junction_groups WHERE junction_id = ?", (p_jid,))
                        else:
                            cset = set(combined_nids)
                            new_ilids_csv = _format_int_csv(self._compute_group_internal_links(con, cset))
                            new_hs = self._compute_group_has_signal(con, cset)
                            new_clon, new_clat = float(primary_jr[4]), float(primary_jr[5])
                            if str(primary_jr[7] or "") == "auto_cluster":
                                pts_map = self._fetch_node_pts(con, combined_nids)
                                if pts_map:
                                    new_clon, new_clat = self._compute_group_center(con, combined_nids, pts_map)
                            con.execute(
                                "UPDATE junction_groups SET node_ids = ?, internal_link_ids = ?, center_lon = ?, center_lat = ?, "
                                "has_signal = ?, updated_at = ? WHERE junction_id = ?",
                                (_format_int_csv(combined_nids), new_ilids_csv, new_clon, new_clat, new_hs, today, p_jid),
                            )

                    # Handle any other affected groups (only internal_link_ids touched)
                    for ojr, mapped in other_jgs:
                        ojid = int(ojr[0])
                        if len(mapped) < 2:
                            con.execute("DELETE FROM junction_groups WHERE junction_id = ?", (ojid,))
                        else:
                            oset = set(mapped)
                            new_ilids_csv = _format_int_csv(self._compute_group_internal_links(con, oset))
                            new_hs = self._compute_group_has_signal(con, oset)
                            con.execute(
                                "UPDATE junction_groups SET node_ids = ?, internal_link_ids = ?, has_signal = ?, updated_at = ? "
                                "WHERE junction_id = ?",
                                (_format_int_csv(mapped), new_ilids_csv, new_hs, today, ojid),
                            )

            con.commit()
            con.close()

            # 7. Sync sidecar spatial index
            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._update_sidecar_node(idx, keep_nid, tgt_lon, tgt_lat)
                for dnid in drop_nids:
                    idx.execute("DELETE FROM nodes_rtree WHERE id = ?", (dnid,))
                for ilid in internal_lids:
                    idx.execute("DELETE FROM links_rtree WHERE id = ?", (ilid,))
                    idx.execute("DELETE FROM link_meta WHERE link_id = ?", (ilid,))
                    idx.execute("DELETE FROM hook_link_map WHERE link_id = ?", (ilid,))
                    idx.execute("DELETE FROM tr_link_map WHERE link_id = ?", (ilid,))
                for rw in rewired_links_info:
                    if len(rw["new_coords"]) >= 2:
                        self._update_sidecar_link(
                            idx, rw["link_id"], rw["new_coords"], rw["road_class"], rw["name"], rw["route_ref"]
                        )
                for rid, _op, np in tr_updated:
                    idx.execute("DELETE FROM tr_link_map WHERE restriction_id = ?", (rid,))
                    for tok in np.split(","):
                        if tok.strip():
                            idx.execute("INSERT INTO tr_link_map VALUES (?,?)", (abs(int(tok.strip())), rid))
                for dtr in tr_deleted:
                    idx.execute("DELETE FROM tr_link_map WHERE restriction_id = ?", (int(dtr[0]),))
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            # 8. Persist to custom_overrides.json
            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            cross_txt = " × ".join(road_names_seen[:3])
            default_note = (
                f"合併 {len(unique_nids)} 節點 ({cross_txt}) → #{keep_nid}（消除 {len(internal_lids)} 條短段）"
                if cross_txt
                else f"合併 {len(unique_nids)} 節點 → #{keep_nid}（消除 {len(internal_lids)} 條短段）"
            )
            ov_after["merged_nodes"].append(
                {
                    "id": _new_rule_id(f"merge_{keep_nid}"),
                    "enabled": True,
                    "note": note or default_note,
                    "keep_node_id_hint": keep_nid,
                    "node_ids_hint": unique_nids,
                    "target_mode": target_mode,
                    "lat": round(tgt_lat, 6),
                    "lon": round(tgt_lon, 6),
                    "target_coord": [round(tgt_lon, 7), round(tgt_lat, 7)],
                    "node_coords": [[round(node_pts[n][0], 7), round(node_pts[n][1], 7)] for n in unique_nids],
                }
            )
            self._save_overrides(ov_after)

            # 9. Push full reversible Undo snapshot
            self._push_undo(
                {
                    "kind": "merge_nodes",
                    "keep_nid": keep_nid,
                    "drop_nids": drop_nids,
                    "old_nodes": [list(node_map[n]) for n in unique_nids],
                    "col_names": col_names,
                    "internal_rows": internal_rows,
                    "incident_undo": incident_undo,
                    "tr_updated": tr_updated,
                    "tr_deleted": tr_deleted,
                    "deleted_hooks": deleted_hooks,
                    "deleted_lanes": deleted_lanes,
                    "updated_lanes": updated_lanes,
                    "updated_cameras": updated_cameras,
                    "jg_undo": jg_undo,
                    "overrides_before": ov_before,
                }
            )
            self._refresh_stats()
            return {
                "ok": True,
                "keep_node_id": keep_nid,
                "merged_count": len(unique_nids),
                "target_coord": [round(tgt_lon, 7), round(tgt_lat, 7)],
                "deleted_links": internal_lids,
                "rewired_links": [rw["link_id"] for rw in rewired_links_info],
                "tr_migrated": len(tr_updated),
                "tr_deleted": len(tr_deleted),
                "hooks_deleted": len(deleted_hooks),
                "cameras_resnapped": len(updated_cameras),
            }

    # -------------------------------------------------------------------------
    # Junction Groups Helpers & CRUD (R4 Bidirectional Signal Sync + Overrides + Undo)
    # -------------------------------------------------------------------------
    def _fetch_node_pts(self, con: sqlite3.Connection, node_ids: list[int]) -> dict[int, tuple[float, float]]:
        out: dict[int, tuple[float, float]] = {}
        if not node_ids:
            return out
        ph = ",".join("?" for _ in node_ids)
        for nid, ngeom in con.execute(f"SELECT node_id, geom FROM road_nodes WHERE node_id IN ({ph})", node_ids):
            pt = decode_point(ngeom)
            if pt:
                out[int(nid)] = pt
        return out

    def _find_junction_groups_for_nodes(
        self, con: sqlite3.Connection, node_set: set[int], link_set: set[int] | None = None
    ) -> list[tuple]:
        if not _has_junction_groups_table(con):
            return []
        lset = link_set or set()
        pts_list: list[tuple[float, float]] = []
        if node_set and not lset:
            npts = self._fetch_node_pts(con, sorted(node_set))
            pts_list = list(npts.values())
        if pts_list:
            pad = 0.0018
            rows = con.execute(
                "SELECT junction_id, name, node_ids, internal_link_ids, center_lon, center_lat, has_signal, source, updated_at "
                "FROM junction_groups WHERE center_lon BETWEEN ? AND ? AND center_lat BETWEEN ? AND ?",
                (
                    min(p[0] for p in pts_list) - pad,
                    max(p[0] for p in pts_list) + pad,
                    min(p[1] for p in pts_list) - pad,
                    max(p[1] for p in pts_list) + pad,
                ),
            ).fetchall()
        else:
            rows = con.execute(
                "SELECT junction_id, name, node_ids, internal_link_ids, center_lon, center_lat, has_signal, source, updated_at "
                "FROM junction_groups"
            ).fetchall()
        hits: list[tuple] = []
        for jr in rows:
            jnids = set(_parse_int_csv(jr[2]))
            jilids = set(_parse_int_csv(jr[3]))
            if (node_set and (jnids & node_set)) or (lset and (jilids & lset)):
                hits.append(jr)
        return hits

    def _compute_group_internal_links(self, con: sqlite3.Connection, node_set: set[int]) -> list[int]:
        if len(node_set) < 2:
            return []
        nlist = sorted(node_set)
        ph = ",".join("?" for _ in nlist)
        rows = con.execute(
            f"SELECT link_id FROM road_links WHERE from_node IN ({ph}) AND to_node IN ({ph}) "
            f"AND oneway != 'closed' AND is_elevated = 0 AND is_tunnel = 0 AND is_ramp = 0",
            nlist + nlist,
        ).fetchall()
        return sorted({int(r[0]) for r in rows})

    def _compute_group_has_signal(self, con: sqlite3.Connection, node_set: set[int]) -> int:
        if not node_set:
            return 0
        nlist = sorted(node_set)
        ph = ",".join("?" for _ in nlist)
        hit = con.execute(
            f"SELECT 1 FROM road_links WHERE (to_node IN ({ph}) AND signal_fwd = 1) "
            f"OR (from_node IN ({ph}) AND signal_bwd = 1) LIMIT 1",
            nlist + nlist,
        ).fetchone()
        return 1 if hit else 0

    def _compute_group_center(
        self, con: sqlite3.Connection, node_ids: list[int], node_pts: dict[int, tuple[float, float]]
    ) -> tuple[float, float]:
        nlist = [n for n in node_ids if n in node_pts]
        if not nlist:
            return 121.54, 25.04
        ph = ",".join("?" for _ in nlist)
        sig_nodes: set[int] = set()
        for u, v, sf, sb in con.execute(
            f"SELECT from_node, to_node, signal_fwd, signal_bwd FROM road_links "
            f"WHERE (to_node IN ({ph}) AND signal_fwd = 1) OR (from_node IN ({ph}) AND signal_bwd = 1)",
            nlist + nlist,
        ).fetchall():
            if int(sf or 0) == 1 and int(v) in node_pts:
                sig_nodes.add(int(v))
            if int(sb or 0) == 1 and int(u) in node_pts:
                sig_nodes.add(int(u))
        pick = sorted(sig_nodes) if sig_nodes else nlist
        clon = sum(node_pts[n][0] for n in pick) / len(pick)
        clat = sum(node_pts[n][1] for n in pick) / len(pick)
        return clon, clat

    def _compute_group_default_name(self, con: sqlite3.Connection, node_set: set[int]) -> str:
        nlist = sorted(node_set)
        if not nlist:
            return "複合路口"
        ph = ",".join("?" for _ in nlist)
        name_stats: dict[str, list] = {}  # name -> [best_tier, count]
        rows = con.execute(
            f"SELECT from_node, to_node, name, route_ref, road_class FROM road_links "
            f"WHERE from_node IN ({ph}) OR to_node IN ({ph})",
            nlist + nlist,
        ).fetchall()
        # Prefer boundary approach roads first
        for boundary_only in (True, False):
            for u, v, nm, rr, rclass in rows:
                in_u = int(u) in node_set
                in_v = int(v) in node_set
                if boundary_only and (in_u == in_v):
                    continue
                label = str(nm or rr or "").strip()
                if not label:
                    continue
                tier = ROAD_CLASS_TIERS.get(str(rclass or "local"), 3)
                if label not in name_stats:
                    name_stats[label] = [tier, 1]
                else:
                    name_stats[label][0] = min(name_stats[label][0], tier)
                    name_stats[label][1] += 1
            if name_stats:
                break
        if not name_stats:
            return f"複合路口 ({len(node_set)}點)"
        ranked = sorted(name_stats.items(), key=lambda kv: (kv[1][0], -kv[1][1], kv[0]))
        return " × ".join(k for k, _ in ranked[:2])

    def _sync_junction_signal_to_links(
        self, con: sqlite3.Connection, node_set: set[int], has_signal: int
    ) -> list[dict]:
        """R4 Single-source-of-truth sync from junction_group.has_signal to road_links.signal_fwd/bwd."""
        nlist = sorted(node_set)
        if not nlist:
            return []
        ph = ",".join("?" for _ in nlist)
        rows = con.execute(
            f"SELECT link_id, from_node, to_node, oneway, is_elevated, is_tunnel, is_ramp, "
            f"signal_fwd, signal_bwd, source, updated_at FROM road_links "
            f"WHERE from_node IN ({ph}) OR to_node IN ({ph})",
            nlist + nlist,
        ).fetchall()
        today = _today_str()
        modified_undo: list[dict] = []
        for r in rows:
            lid, u, v = int(r[0]), int(r[1]), int(r[2])
            ow = str(r[3] or "both").strip().lower()
            is_elev, is_tun, is_ramp = int(r[4] or 0), int(r[5] or 0), int(r[6] or 0)
            old_sf, old_sb = int(r[7] or 0), int(r[8] or 0)
            new_sf, new_sb = old_sf, old_sb
            if has_signal == 0:
                if v in node_set and old_sf != 0:
                    new_sf = 0
                if u in node_set and old_sb != 0:
                    new_sb = 0
            else:
                # Set signals on valid external surface approach links entering the junction group
                if is_elev == 0 and is_tun == 0 and is_ramp == 0 and ow != "closed":
                    if v in node_set and u not in node_set and ow in ("both", "forward"):
                        new_sf = 1
                    if u in node_set and v not in node_set and ow in ("both", "backward"):
                        new_sb = 1
            if new_sf != old_sf or new_sb != old_sb:
                modified_undo.append(
                    {
                        "link_id": lid,
                        "signal_fwd": old_sf,
                        "signal_bwd": old_sb,
                        "source": str(r[9] or ""),
                        "updated_at": str(r[10] or ""),
                    }
                )
                con.execute(
                    "UPDATE road_links SET signal_fwd = ?, signal_bwd = ?, source = 'manual_edit', updated_at = ? WHERE link_id = ?",
                    (new_sf, new_sb, today, lid),
                )
        return modified_undo

    def _restore_jg_rows(self, con: sqlite3.Connection, rows: list[list]) -> None:
        if not rows:
            return
        _ensure_junction_groups_table(con)
        for jr in rows:
            con.execute(
                "INSERT OR REPLACE INTO junction_groups "
                "(junction_id, name, node_ids, internal_link_ids, center_lon, center_lat, has_signal, source, updated_at) "
                "VALUES (?,?,?,?,?,?,?,?,?)",
                jr,
            )

    def _restore_signal_links(self, con: sqlite3.Connection, modified_links: list[dict]) -> None:
        for ml in (modified_links or []):
            con.execute(
                "UPDATE road_links SET signal_fwd = ?, signal_bwd = ?, source = ?, updated_at = ? WHERE link_id = ?",
                (ml["signal_fwd"], ml["signal_bwd"], ml["source"], ml["updated_at"], ml["link_id"]),
            )

    def get_junction_group_detail(self, junction_id: int) -> dict | None:
        jid = int(junction_id)
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            if not _has_junction_groups_table(con):
                con.close()
                return None
            jr = con.execute(
                "SELECT junction_id, name, node_ids, internal_link_ids, center_lon, center_lat, has_signal, source, updated_at "
                "FROM junction_groups WHERE junction_id = ?",
                (jid,),
            ).fetchone()
            if not jr:
                con.close()
                return None

            nids = _parse_int_csv(jr[2])
            ilids = _parse_int_csv(jr[3])
            nset = set(nids)
            ilset = set(ilids)

            node_pts = self._fetch_node_pts(con, nids)
            nodes_detail = [
                {"node_id": n, "lon": round(node_pts[n][0], 7), "lat": round(node_pts[n][1], 7)}
                for n in nids
                if n in node_pts
            ]

            internal_links = []
            approach_links = []
            if nids:
                ph = ",".join("?" for _ in nids)
                for lr in con.execute(
                    f"SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
                    f"length_m, signal_fwd, signal_bwd, is_elevated, is_tunnel, is_ramp, geom "
                    f"FROM road_links WHERE from_node IN ({ph}) OR to_node IN ({ph})",
                    nids + nids,
                ).fetchall():
                    lid, u, v = int(lr[0]), int(lr[1]), int(lr[2])
                    nm = str(lr[3] or lr[4] or f"#{lid}").strip()
                    ow = str(lr[7] or "both")
                    coords = [[round(p[0], 6), round(p[1], 6)] for p in decode_linestring(lr[14])]
                    if lid in ilset or (u in nset and v in nset):
                        internal_links.append(
                            {
                                "link_id": lid,
                                "from_node": u,
                                "to_node": v,
                                "name": nm,
                                "road_class": str(lr[5] or ""),
                                "road_form": str(lr[6] or ""),
                                "oneway": ow,
                                "length_m": int(lr[8] or 0),
                                "signal_fwd": int(lr[9] or 0),
                                "signal_bwd": int(lr[10] or 0),
                                "coords": coords,
                            }
                        )
                    else:
                        if v in nset and u not in nset:
                            app_dir = "forward"
                            app_sig = int(lr[9] or 0)
                            can_enter = ow in ("both", "forward")
                        else:
                            app_dir = "backward"
                            app_sig = int(lr[10] or 0)
                            can_enter = ow in ("both", "backward")
                        approach_links.append(
                            {
                                "link_id": lid,
                                "from_node": u,
                                "to_node": v,
                                "name": nm,
                                "road_class": str(lr[5] or ""),
                                "road_form": str(lr[6] or ""),
                                "oneway": ow,
                                "length_m": int(lr[8] or 0),
                                "approach_dir": app_dir,
                                "can_enter": can_enter,
                                "approach_signal": app_sig,
                                "signal_fwd": int(lr[9] or 0),
                                "signal_bwd": int(lr[10] or 0),
                                "is_elevated": int(lr[11] or 0),
                                "is_tunnel": int(lr[12] or 0),
                                "is_ramp": int(lr[13] or 0),
                            }
                        )
            con.close()

            return {
                "junction_id": int(jr[0]),
                "name": str(jr[1] or ""),
                "node_ids": nids,
                "internal_link_ids": ilids,
                "center_lon": round(float(jr[4]), 7),
                "center_lat": round(float(jr[5]), 7),
                "has_signal": int(jr[6] or 0),
                "source": str(jr[7] or "auto_cluster"),
                "updated_at": str(jr[8] or ""),
                "nodes": nodes_detail,
                "node_coords": [[n["lon"], n["lat"]] for n in nodes_detail],
                "internal_links": sorted(internal_links, key=lambda x: x["link_id"]),
                "approach_links": sorted(approach_links, key=lambda x: (not x["can_enter"], x["link_id"])),
            }

    def create_junction_group(
        self,
        node_ids: list[int],
        name: str = "",
        center_lon: float | None = None,
        center_lat: float | None = None,
        has_signal: int | None = None,
        note: str = "",
        replace_existing: bool = False,
    ) -> dict:
        sorted_nids = sorted({int(x) for x in (node_ids or [])})
        if len(sorted_nids) < 2:
            return {"ok": False, "error": "複合路口至少需要 2 個相異節點"}

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            ph = ",".join("?" for _ in sorted_nids)
            nrows = con.execute(
                f"SELECT node_id, x_twd97, y_twd97, geom FROM road_nodes WHERE node_id IN ({ph})",
                sorted_nids,
            ).fetchall()
            nmap = {int(r[0]): r for r in nrows}
            missing = [n for n in sorted_nids if n not in nmap]
            if missing:
                con.close()
                return {"ok": False, "error": f"找不到節點：{', '.join('#' + str(m) for m in missing)}"}

            node_pts: dict[int, tuple[float, float]] = {}
            node_xy97: dict[int, tuple[float, float]] = {}
            for nid in sorted_nids:
                nr = nmap[nid]
                pt = decode_point(nr[3])
                if not pt:
                    con.close()
                    return {"ok": False, "error": f"節點 #{nid} 幾何無效"}
                node_pts[nid] = pt
                node_xy97[nid] = (float(nr[1]), float(nr[2]))

            # Pairwise span <= 90m check
            max_span = 0.0
            for i in range(len(sorted_nids)):
                x1, y1 = node_xy97[sorted_nids[i]]
                for j in range(i + 1, len(sorted_nids)):
                    x2, y2 = node_xy97[sorted_nids[j]]
                    d = math.hypot(x2 - x1, y2 - y1)
                    if d > max_span:
                        max_span = d
            if max_span > 90.0:
                con.close()
                return {
                    "ok": False,
                    "code": "span_exceeded",
                    "error": f"所選節點最大跨距 {max_span:.1f}m 超過 90m 上限，請縮小選取範圍",
                }

            _ensure_junction_groups_table(con)
            nset = set(sorted_nids)
            conflicts = self._find_junction_groups_for_nodes(con, nset)
            if conflicts and not replace_existing:
                conflict_info = [
                    {
                        "junction_id": int(c[0]),
                        "name": str(c[1] or ""),
                        "node_ids": _parse_int_csv(c[2]),
                        "source": str(c[7] or ""),
                    }
                    for c in conflicts
                ]
                con.close()
                return {
                    "ok": False,
                    "code": "overlap",
                    "conflicts": conflict_info,
                    "error": f"選取節點與既有 {len(conflict_info)} 個複合路口重疊（可勾選取代既有群組）",
                }

            replaced_undo: list[list] = []
            replaced_jids: set[int] = set()
            if conflicts and replace_existing:
                for c in conflicts:
                    replaced_undo.append(list(c))
                    replaced_jids.add(int(c[0]))
                    con.execute("DELETE FROM junction_groups WHERE junction_id = ?", (int(c[0]),))

            ilids = self._compute_group_internal_links(con, nset)
            final_name = (name or "").strip() or self._compute_group_default_name(con, nset)
            if center_lon is not None and center_lat is not None:
                final_clon, final_clat = float(center_lon), float(center_lat)
            else:
                final_clon, final_clat = self._compute_group_center(con, sorted_nids, node_pts)

            computed_hs = self._compute_group_has_signal(con, nset)
            modified_links_undo: list[dict] = []
            if has_signal is not None:
                final_hs = 1 if int(has_signal) else 0
                if final_hs != computed_hs:
                    modified_links_undo = self._sync_junction_signal_to_links(con, nset, final_hs)
            else:
                final_hs = computed_hs

            today = _today_str()
            cur = con.execute(
                "INSERT INTO junction_groups "
                "(name, node_ids, internal_link_ids, center_lon, center_lat, has_signal, source, updated_at) "
                "VALUES (?,?,?,?,?,?,'manual_edit',?)",
                (
                    final_name,
                    _format_int_csv(sorted_nids),
                    _format_int_csv(ilids),
                    final_clon,
                    final_clat,
                    final_hs,
                    today,
                ),
            )
            new_jid = int(cur.lastrowid)
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            if replaced_jids:
                ov_after["junction_groups"] = [
                    r for r in ov_after["junction_groups"] if r.get("junction_id_hint") not in replaced_jids
                ]
            node_anchors = [
                {"lat": round(node_pts[nid][1], 6), "lon": round(node_pts[nid][0], 6), "node_id_hint": nid}
                for nid in sorted_nids
            ]
            new_rule: dict = {
                "id": _new_rule_id("jg"),
                "enabled": True,
                "action": "group",
                "note": (note or "").strip() or f"複合路口 #{new_jid} {final_name}".strip(),
                "junction_id_hint": new_jid,
                "name": final_name,
                "node_anchors": node_anchors,
                "center_lon": round(final_clon, 6),
                "center_lat": round(final_clat, 6),
                "lat": round(final_clat, 6),
                "lon": round(final_clon, 6),
                "radius_m": 12.0,
            }
            if has_signal is not None and final_hs != computed_hs:
                new_rule["has_signal"] = final_hs
            ov_after["junction_groups"].append(new_rule)
            self._save_overrides(ov_after)

            self._push_undo(
                {
                    "kind": "create_junction_group",
                    "junction_id": new_jid,
                    "replaced_groups": replaced_undo,
                    "modified_links": modified_links_undo,
                    "overrides_before": ov_before,
                }
            )
            self._refresh_stats()
            return {
                "ok": True,
                "junction_id": new_jid,
                "junction_group": self.get_junction_group_detail(new_jid),
                "replaced_count": len(replaced_undo),
            }

    def update_junction_group(
        self,
        junction_id: int,
        name: str | None = None,
        center_lon: float | None = None,
        center_lat: float | None = None,
        has_signal: int | None = None,
        note: str = "",
    ) -> dict:
        jid = int(junction_id)
        if name is None and center_lon is None and center_lat is None and has_signal is None:
            return {"ok": False, "error": "沒有可更新的複合路口欄位"}

        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            if not _has_junction_groups_table(con):
                con.close()
                return {"ok": False, "error": f"找不到複合路口 #{jid}"}
            old_row = con.execute(
                "SELECT junction_id, name, node_ids, internal_link_ids, center_lon, center_lat, has_signal, source, updated_at "
                "FROM junction_groups WHERE junction_id = ?",
                (jid,),
            ).fetchone()
            if not old_row:
                con.close()
                return {"ok": False, "error": f"找不到複合路口 #{jid}"}

            nids = _parse_int_csv(old_row[2])
            nset = set(nids)
            node_pts = self._fetch_node_pts(con, nids)

            new_name = str(old_row[1] or "") if name is None else str(name).strip()
            new_clon = float(old_row[4]) if center_lon is None else float(center_lon)
            new_clat = float(old_row[5]) if center_lat is None else float(center_lat)
            if not (-180.0 <= new_clon <= 180.0 and -90.0 <= new_clat <= 90.0):
                con.close()
                return {"ok": False, "error": "中心點座標超出範圍"}

            new_hs = int(old_row[6] or 0)
            modified_links_undo: list[dict] = []
            if has_signal is not None:
                new_hs = 1 if int(has_signal) else 0
                modified_links_undo = self._sync_junction_signal_to_links(con, nset, new_hs)

            today = _today_str()
            con.execute(
                "UPDATE junction_groups SET name = ?, center_lon = ?, center_lat = ?, has_signal = ?, "
                "source = 'manual_edit', updated_at = ? WHERE junction_id = ?",
                (new_name, new_clon, new_clat, new_hs, today, jid),
            )
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            node_anchors = [
                {"lat": round(node_pts[nid][1], 6), "lon": round(node_pts[nid][0], 6), "node_id_hint": nid}
                for nid in nids
                if nid in node_pts
            ]
            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            merged = False
            for existing in ov_after["junction_groups"]:
                if not existing.get("enabled", True) or existing.get("action") != "group":
                    continue
                hint_ids = {
                    int(a["node_id_hint"])
                    for a in existing.get("node_anchors", [])
                    if a.get("node_id_hint") is not None
                }
                if existing.get("junction_id_hint") == jid or (hint_ids and hint_ids == nset):
                    existing["name"] = new_name
                    existing["center_lon"] = round(new_clon, 6)
                    existing["center_lat"] = round(new_clat, 6)
                    existing["lat"] = round(new_clat, 6)
                    existing["lon"] = round(new_clon, 6)
                    if has_signal is not None:
                        existing["has_signal"] = new_hs
                    if node_anchors:
                        existing["node_anchors"] = node_anchors
                    if note:
                        existing["note"] = note
                    merged = True
                    break
            if not merged:
                upd_rule: dict = {
                    "id": _new_rule_id("jg"),
                    "enabled": True,
                    "action": "group",
                    "note": (note or "").strip() or f"編輯複合路口 #{jid} {new_name}".strip(),
                    "junction_id_hint": jid,
                    "name": new_name,
                    "node_anchors": node_anchors,
                    "center_lon": round(new_clon, 6),
                    "center_lat": round(new_clat, 6),
                    "lat": round(new_clat, 6),
                    "lon": round(new_clon, 6),
                    "radius_m": 12.0,
                }
                if has_signal is not None:
                    upd_rule["has_signal"] = new_hs
                ov_after["junction_groups"].append(upd_rule)
            self._save_overrides(ov_after)

            self._push_undo(
                {
                    "kind": "update_junction_group",
                    "old_row": list(old_row),
                    "modified_links": modified_links_undo,
                    "overrides_before": ov_before,
                }
            )
            return {
                "ok": True,
                "junction_group": self.get_junction_group_detail(jid),
                "modified_links_count": len(modified_links_undo),
            }

    def ungroup_junction_group(self, junction_id: int, note: str = "") -> dict:
        jid = int(junction_id)
        with self._lock:
            con = sqlite3.connect(self.gpkg_path)
            if not _has_junction_groups_table(con):
                con.close()
                return {"ok": False, "error": f"找不到複合路口 #{jid}"}
            old_row = con.execute(
                "SELECT junction_id, name, node_ids, internal_link_ids, center_lon, center_lat, has_signal, source, updated_at "
                "FROM junction_groups WHERE junction_id = ?",
                (jid,),
            ).fetchone()
            if not old_row:
                con.close()
                return {"ok": False, "error": f"找不到複合路口 #{jid}"}

            nids = _parse_int_csv(old_row[2])
            nset = set(nids)
            node_pts = self._fetch_node_pts(con, nids)
            old_source = str(old_row[7] or "auto_cluster")

            con.execute("DELETE FROM junction_groups WHERE junction_id = ?", (jid,))
            con.commit()
            con.close()

            if self.index_ready:
                idx = sqlite3.connect(self.index_path)
                self._sync_index_fingerprint(idx)
                idx.commit()
                idx.close()

            node_anchors = [
                {"lat": round(node_pts[nid][1], 6), "lon": round(node_pts[nid][0], 6), "node_id_hint": nid}
                for nid in nids
                if nid in node_pts
            ]
            ov_before = self._load_overrides()
            ov_after = copy.deepcopy(ov_before)
            if old_source == "auto_cluster":
                ov_after["junction_groups"].append(
                    {
                        "id": _new_rule_id("jg_ungroup"),
                        "enabled": True,
                        "action": "ungroup",
                        "note": (note or "").strip() or f"解散自動複合路口 #{jid} {old_row[1] or ''}".strip(),
                        "junction_id_hint": jid,
                        "name": str(old_row[1] or ""),
                        "node_anchors": node_anchors,
                        "center_lon": round(float(old_row[4]), 6),
                        "center_lat": round(float(old_row[5]), 6),
                        "lat": round(float(old_row[5]), 6),
                        "lon": round(float(old_row[4]), 6),
                        "radius_m": 12.0,
                    }
                )
            else:
                kept = []
                removed_any = False
                for r in ov_after["junction_groups"]:
                    hint_ids = {
                        int(a["node_id_hint"])
                        for a in r.get("node_anchors", [])
                        if a.get("node_id_hint") is not None
                    }
                    if r.get("action") == "group" and (
                        r.get("junction_id_hint") == jid or (hint_ids and hint_ids == nset)
                    ):
                        removed_any = True
                        continue
                    kept.append(r)
                ov_after["junction_groups"] = kept
                if not removed_any:
                    ov_after["junction_groups"].append(
                        {
                            "id": _new_rule_id("jg_ungroup"),
                            "enabled": True,
                            "action": "ungroup",
                            "note": (note or "").strip() or f"解散複合路口 #{jid} {old_row[1] or ''}".strip(),
                            "junction_id_hint": jid,
                            "name": str(old_row[1] or ""),
                            "node_anchors": node_anchors,
                            "center_lon": round(float(old_row[4]), 6),
                            "center_lat": round(float(old_row[5]), 6),
                            "lat": round(float(old_row[5]), 6),
                            "lon": round(float(old_row[4]), 6),
                            "radius_m": 12.0,
                        }
                    )
            self._save_overrides(ov_after)

            self._push_undo(
                {
                    "kind": "ungroup_junction_group",
                    "old_row": list(old_row),
                    "overrides_before": ov_before,
                }
            )
            self._refresh_stats()
            return {"ok": True, "junction_id": jid}

    # -------------------------------------------------------------------------
    # Undo & Override Listing
    # -------------------------------------------------------------------------
    def undo_last(self) -> dict:
        with self._lock:
            if not self._undo_stack:
                return {"ok": False, "error": "沒有可復原的操作"}
            snap = self._undo_stack.pop()
            kind = snap["kind"]
            con = sqlite3.connect(self.gpkg_path)
            idx = sqlite3.connect(self.index_path) if self.index_ready else None

            try:
                if kind == "update_link":
                    lid = snap["link_id"]
                    old_vals = snap["old_vals"]
                    cols = list(old_vals.keys())
                    set_sql = ", ".join(f"{c} = ?" for c in cols)
                    con.execute(f"UPDATE road_links SET {set_sql} WHERE link_id = ?", [old_vals[c] for c in cols] + [lid])
                    if snap.get("jg_undo"):
                        self._restore_jg_rows(con, snap["jg_undo"])
                    if idx and len(snap["coords"]) >= 2:
                        self._update_sidecar_link(idx, lid, snap["coords"], snap["old_rclass"], snap["old_name"], snap["old_rref"])

                elif kind == "update_geometry":
                    lid = snap["link_id"]
                    for onid, onx, ony, ongeom in snap.get("deleted_orphan_nodes", []):
                        con.execute(
                            "INSERT OR REPLACE INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)",
                            (onid, onx, ony, ongeom),
                        )
                        if idx:
                            pt = decode_point(ongeom)
                            if pt:
                                self._update_sidecar_node(idx, onid, pt[0], pt[1])
                    con.execute(
                        "UPDATE road_links SET from_node=?, to_node=?, length_m=?, geom=?, source=?, updated_at=? WHERE link_id=?",
                        (snap["old_u"], snap["old_v"], snap["old_len"], snap["old_wkb"], snap["old_source"], snap["old_updated"], lid),
                    )
                    for inc_u in snap.get("incident_links_undo", []):
                        con.execute(
                            "UPDATE road_links SET length_m=?, geom=?, source=?, updated_at=? WHERE link_id=?",
                            (inc_u["old_len"], inc_u["old_wkb"], inc_u["old_source"], inc_u["old_updated"], inc_u["link_id"]),
                        )
                        if idx and len(inc_u["old_coords"]) >= 2:
                            self._update_sidecar_link(
                                idx, inc_u["link_id"], inc_u["old_coords"], inc_u["old_rclass"], inc_u["old_name"], inc_u["old_rref"]
                            )
                    for nid, nx, ny, ngeom in snap["node_undo"]:
                        con.execute("UPDATE road_nodes SET x_twd97=?, y_twd97=?, geom=? WHERE node_id=?", (nx, ny, ngeom, nid))
                        if idx:
                            pt = decode_point(ngeom)
                            if pt:
                                self._update_sidecar_node(idx, nid, pt[0], pt[1])
                    for cnid in snap.get("created_nodes_undo", []):
                        con.execute("DELETE FROM road_nodes WHERE node_id = ?", (cnid,))
                        if idx:
                            idx.execute("DELETE FROM nodes_rtree WHERE id = ?", (cnid,))
                    if snap.get("jg_undo"):
                        self._restore_jg_rows(con, snap["jg_undo"])
                    if idx and len(snap["old_coords"]) >= 2:
                        self._update_sidecar_link(idx, lid, snap["old_coords"], snap["old_rclass"], snap["old_name"], snap["old_rref"])

                elif kind == "split_link":
                    lid, new_lid, mid_nid = snap["link_id"], snap["new_lid"], snap["mid_nid"]
                    con.execute(
                        "UPDATE road_links SET to_node=?, length_m=?, signal_fwd=?, geom=?, updated_at=? WHERE link_id=?",
                        (snap["orig_to"], snap["orig_len"], snap.get("orig_signal_fwd", 0), snap["orig_wkb"], snap["orig_updated"], lid),
                    )
                    con.execute("DELETE FROM road_links WHERE link_id = ?", (new_lid,))
                    con.execute("DELETE FROM road_nodes WHERE node_id = ?", (mid_nid,))
                    if snap["hook_remapped"]:
                        con.execute(
                            "UPDATE scooter_two_stage_turns SET link_id=? WHERE link_id=? AND direction='forward'",
                            (lid, new_lid),
                        )
                    for rid, old_path, _np in snap["tr_updates"]:
                        con.execute("UPDATE turn_restrictions SET link_path=? WHERE restriction_id=?", (old_path, rid))
                    if snap.get("jg_undo"):
                        self._restore_jg_rows(con, snap["jg_undo"])
                    if idx:
                        idx.execute("DELETE FROM links_rtree WHERE id = ?", (new_lid,))
                        idx.execute("DELETE FROM link_meta WHERE link_id = ?", (new_lid,))
                        idx.execute("DELETE FROM nodes_rtree WHERE id = ?", (mid_nid,))
                        self._update_sidecar_link(idx, lid, snap["orig_coords"], snap["rclass"], snap["name"], snap["rref"])
                        if snap["hook_remapped"]:
                            idx.execute("UPDATE hook_link_map SET link_id=? WHERE link_id=? AND direction='forward'", (lid, new_lid))
                        for rid, old_path, _np in snap["tr_updates"]:
                            idx.execute("DELETE FROM tr_link_map WHERE restriction_id = ?", (rid,))
                            for tok in old_path.split(","):
                                idx.execute("INSERT INTO tr_link_map VALUES (?,?)", (abs(int(tok)), rid))

                elif kind == "add_link":
                    lid = snap["link_id"]
                    con.execute("DELETE FROM road_links WHERE link_id = ?", (lid,))
                    for nid in snap["created_nodes"]:
                        con.execute("DELETE FROM road_nodes WHERE node_id = ?", (nid,))
                    if idx:
                        idx.execute("DELETE FROM links_rtree WHERE id = ?", (lid,))
                        idx.execute("DELETE FROM link_meta WHERE link_id = ?", (lid,))
                        for nid in snap["created_nodes"]:
                            idx.execute("DELETE FROM nodes_rtree WHERE id = ?", (nid,))
                    for sp in reversed(snap.get("auto_splits", [])):
                        slid, snew_lid, smid_nid = sp["link_id"], sp["new_lid"], sp["mid_nid"]
                        con.execute(
                            "UPDATE road_links SET to_node=?, length_m=?, signal_fwd=?, geom=?, updated_at=? WHERE link_id=?",
                            (sp["orig_to"], sp["orig_len"], sp.get("orig_signal_fwd", 0), sp["orig_wkb"], sp["orig_updated"], slid),
                        )
                        con.execute("DELETE FROM road_links WHERE link_id = ?", (snew_lid,))
                        con.execute("DELETE FROM road_nodes WHERE node_id = ?", (smid_nid,))
                        if sp["hook_remapped"]:
                            con.execute(
                                "UPDATE scooter_two_stage_turns SET link_id=? WHERE link_id=? AND direction='forward'",
                                (slid, snew_lid),
                            )
                        for rid, old_path, _np in sp["tr_updates"]:
                            con.execute("UPDATE turn_restrictions SET link_path=? WHERE restriction_id=?", (old_path, rid))
                        if sp.get("jg_undo"):
                            self._restore_jg_rows(con, sp["jg_undo"])
                        if idx:
                            idx.execute("DELETE FROM links_rtree WHERE id = ?", (snew_lid,))
                            idx.execute("DELETE FROM link_meta WHERE link_id = ?", (snew_lid,))
                            idx.execute("DELETE FROM nodes_rtree WHERE id = ?", (smid_nid,))
                            self._update_sidecar_link(idx, slid, sp["orig_coords"], sp["rclass"], sp["name"], sp["rref"])
                            if sp["hook_remapped"]:
                                idx.execute("UPDATE hook_link_map SET link_id=? WHERE link_id=? AND direction='forward'", (slid, snew_lid))
                            for rid, old_path, _np in sp["tr_updates"]:
                                idx.execute("DELETE FROM tr_link_map WHERE restriction_id = ?", (rid,))
                                for tok in old_path.split(","):
                                    idx.execute("INSERT INTO tr_link_map VALUES (?,?)", (abs(int(tok)), rid))

                elif kind == "delete_link":
                    cols = snap["col_names"]
                    row_vals = snap["old_row"]
                    if snap["hard_delete"]:
                        ph = ",".join("?" for _ in cols)
                        con.execute(f"INSERT INTO road_links ({', '.join(cols)}) VALUES ({ph})", row_vals)
                    else:
                        set_sql = ", ".join(f"{c} = ?" for c in cols if c != "link_id")
                        vals = [v for c, v in zip(cols, row_vals) if c != "link_id"] + [snap["link_id"]]
                        con.execute(f"UPDATE road_links SET {set_sql} WHERE link_id = ?", vals)
                    if snap.get("jg_undo"):
                        self._restore_jg_rows(con, snap["jg_undo"])
                    if idx and len(snap["coords"]) >= 2:
                        self._update_sidecar_link(idx, snap["link_id"], snap["coords"], snap["rclass"], snap["name"], snap["rref"])

                elif kind == "two_stage":
                    lid, d = snap["link_id"], snap["direction"]
                    con.execute("DELETE FROM scooter_two_stage_turns WHERE link_id = ? AND direction = ?", (lid, d))
                    for old_id, old_src in snap["had_rows"]:
                        con.execute(
                            "INSERT INTO scooter_two_stage_turns (id, link_id, direction, source) VALUES (?,?,?,?)",
                            (old_id, lid, d, old_src),
                        )
                    if idx:
                        idx.execute("DELETE FROM hook_link_map WHERE link_id = ? AND direction = ?", (lid, d))
                        if snap["had_rows"]:
                            idx.execute("INSERT INTO hook_link_map VALUES (?,?)", (lid, d))

                elif kind == "add_tr":
                    rid = snap["restriction_id"]
                    con.execute("DELETE FROM turn_restrictions WHERE restriction_id = ?", (rid,))
                    if idx:
                        idx.execute("DELETE FROM tr_link_map WHERE restriction_id = ?", (rid,))

                elif kind == "delete_tr":
                    r = snap["old_row"]
                    con.execute(
                        "INSERT INTO turn_restrictions (restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) "
                        "VALUES (?,?,?,?,?,?,?,?,?)",
                        r,
                    )
                    if idx:
                        for tok in str(r[2]).split(","):
                            if tok.strip():
                                idx.execute("INSERT INTO tr_link_map VALUES (?,?)", (abs(int(tok.strip())), int(r[0])))

                elif kind == "add_camera":
                    cid = snap["camera_id"]
                    con.execute("DELETE FROM enforcement_cameras WHERE camera_id = ?", (cid,))
                    if idx:
                        self._delete_sidecar_camera(idx, cid)

                elif kind == "update_camera":
                    r = snap["old_row"]
                    con.execute(
                        "UPDATE enforcement_cameras SET camera_type=?, link_id=?, direction=?, offset_m=?, "
                        "speed_limit_kmh=?, section_length_m=?, paired_camera_id=?, heading_deg=?, road_name=?, "
                        "enforcement_tags=?, enforcement_label=?, source=?, updated_at=?, geom=? WHERE camera_id=?",
                        (r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9], r[10], r[11], r[12], r[13], r[14], r[0]),
                    )
                    if idx:
                        pt = decode_point(r[14])
                        if pt:
                            self._update_sidecar_camera(idx, int(r[0]), pt[0], pt[1], r[1], int(r[5] or 0), r[9], r[11])

                elif kind == "delete_camera":
                    r = snap["old_row"]
                    con.execute(
                        "INSERT INTO enforcement_cameras "
                        "(camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, section_length_m, "
                        "paired_camera_id, heading_deg, road_name, enforcement_tags, enforcement_label, source, updated_at, geom) "
                        "VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        r,
                    )
                    if idx:
                        pt = decode_point(r[14])
                        if pt:
                            self._update_sidecar_camera(idx, int(r[0]), pt[0], pt[1], r[1], int(r[5] or 0), r[9], r[11])

                elif kind == "set_lanes":
                    lid = snap["link_id"]
                    con.execute("DELETE FROM lane_connections WHERE from_link_id = ?", (lid,))
                    for r in snap["old_rows"]:
                        con.execute(
                            "INSERT INTO lane_connections (id, from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source) "
                            "VALUES (?,?,?,?,?,?,?)",
                            r,
                        )

                elif kind == "merge_nodes":
                    keep_nid = snap["keep_nid"]
                    for nr in snap["old_nodes"]:
                        nid, nx, ny, ngeom = int(nr[0]), nr[1], nr[2], nr[3]
                        if nid == keep_nid:
                            con.execute(
                                "UPDATE road_nodes SET x_twd97=?, y_twd97=?, geom=? WHERE node_id=?",
                                (nx, ny, ngeom, nid),
                            )
                        else:
                            con.execute(
                                "INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)",
                                (nid, nx, ny, ngeom),
                            )
                        if idx:
                            pt = decode_point(ngeom)
                            if pt:
                                self._update_sidecar_node(idx, nid, pt[0], pt[1])

                    cols = snap["col_names"]
                    c_idx = {c: i for i, c in enumerate(cols)}
                    ph = ",".join("?" for _ in cols)
                    for irow in snap["internal_rows"]:
                        con.execute(f"INSERT INTO road_links ({', '.join(cols)}) VALUES ({ph})", irow)
                        if idx:
                            ic = decode_linestring(irow[c_idx["geom"]])
                            if len(ic) >= 2:
                                self._update_sidecar_link(
                                    idx,
                                    int(irow[c_idx["link_id"]]),
                                    ic,
                                    str(irow[c_idx["road_class"]] or "local"),
                                    str(irow[c_idx["name"]] or ""),
                                    str(irow[c_idx["route_ref"]] or ""),
                                )

                    for inc in snap["incident_undo"]:
                        con.execute(
                            "UPDATE road_links SET from_node=?, to_node=?, length_m=?, geom=?, source=?, updated_at=? WHERE link_id=?",
                            (
                                inc["old_u"],
                                inc["old_v"],
                                inc["old_len"],
                                inc["old_geom"],
                                inc["old_source"],
                                inc["old_updated"],
                                inc["link_id"],
                            ),
                        )
                        if idx and len(inc["old_coords"]) >= 2:
                            self._update_sidecar_link(
                                idx, inc["link_id"], inc["old_coords"], inc["road_class"], inc["name"], inc["route_ref"]
                            )

                    for rid, old_path, _np in snap["tr_updated"]:
                        con.execute("UPDATE turn_restrictions SET link_path=? WHERE restriction_id=?", (old_path, rid))
                        if idx:
                            idx.execute("DELETE FROM tr_link_map WHERE restriction_id = ?", (rid,))
                            for tok in old_path.split(","):
                                if tok.strip():
                                    idx.execute("INSERT INTO tr_link_map VALUES (?,?)", (abs(int(tok.strip())), rid))

                    for dtr in snap["tr_deleted"]:
                        con.execute(
                            "INSERT INTO turn_restrictions (restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) "
                            "VALUES (?,?,?,?,?,?,?,?,?)",
                            dtr,
                        )
                        if idx:
                            for tok in str(dtr[2]).split(","):
                                if tok.strip():
                                    idx.execute("INSERT INTO tr_link_map VALUES (?,?)", (abs(int(tok.strip())), int(dtr[0])))

                    for hr in snap["deleted_hooks"]:
                        con.execute(
                            "INSERT INTO scooter_two_stage_turns (id, link_id, direction, source) VALUES (?,?,?,?)",
                            hr,
                        )
                        if idx:
                            idx.execute("INSERT INTO hook_link_map VALUES (?,?)", (int(hr[1]), str(hr[2])))

                    for lr in snap["deleted_lanes"]:
                        con.execute(
                            "INSERT INTO lane_connections (id, from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source) "
                            "VALUES (?,?,?,?,?,?,?)",
                            lr,
                        )
                    for lane_row_id, old_to, _new_to in snap["updated_lanes"]:
                        con.execute("UPDATE lane_connections SET to_link_ids=? WHERE id=?", (old_to, lane_row_id))

                    for cr in snap["updated_cameras"]:
                        con.execute(
                            "UPDATE enforcement_cameras SET link_id=?, offset_m=?, road_name=?, updated_at=? WHERE camera_id=?",
                            (cr[2], cr[4], cr[9], cr[13], cr[0]),
                        )

                    if snap.get("jg_undo"):
                        self._restore_jg_rows(con, snap["jg_undo"])

                elif kind == "create_junction_group":
                    if _has_junction_groups_table(con):
                        con.execute("DELETE FROM junction_groups WHERE junction_id = ?", (snap["junction_id"],))
                    if snap.get("replaced_groups"):
                        self._restore_jg_rows(con, snap["replaced_groups"])
                    if snap.get("modified_links"):
                        self._restore_signal_links(con, snap["modified_links"])

                elif kind == "update_junction_group":
                    self._restore_jg_rows(con, [snap["old_row"]])
                    if snap.get("modified_links"):
                        self._restore_signal_links(con, snap["modified_links"])

                elif kind == "ungroup_junction_group":
                    self._restore_jg_rows(con, [snap["old_row"]])

                con.commit()
                if idx:
                    self._sync_index_fingerprint(idx)
                    idx.commit()
            finally:
                con.close()
                if idx:
                    idx.close()

            self._save_overrides(snap["overrides_before"])
            self._refresh_stats()
            return {"ok": True, "undone_kind": kind, "undo_count": len(self._undo_stack)}

    def list_overrides(self) -> dict:
        return self._load_overrides()

    def mutate_override_entry(self, section: str, rule_id: str, action: str) -> dict:
        if section not in OVERRIDE_SECTIONS:
            return {"ok": False, "error": f"未知覆寫類別：{section}"}
        with self._lock:
            data = self._load_overrides()
            arr = data.get(section, [])
            if action == "delete":
                data[section] = [r for r in arr if r.get("id") != rule_id]
            elif action in ("enable", "disable"):
                for r in arr:
                    if r.get("id") == rule_id:
                        r["enabled"] = (action == "enable")
            else:
                return {"ok": False, "error": f"不支援的操作：{action}"}
            self._save_overrides(data)
            return {"ok": True, "overrides": data}
