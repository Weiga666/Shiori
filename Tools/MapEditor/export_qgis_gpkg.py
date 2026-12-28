#!/usr/bin/env python3
"""
Export any bounding box (or all of Taiwan) from ShioriOsmMaster.gpkg into a
100% OGC-compliant GeoPackage (.gpkg) with gpkg_contents + gpkg_geometry_columns
+ GP binary headers so QGIS can directly drag-and-drop open, style, and inspect
road_links, road_nodes, scooter_two_stage_turns, and turn_restrictions!

Usage:
  python Tools/MapEditor/export_qgis_gpkg.py --bbox 121.48,25.00,121.60,25.09 --out taipei_qgis.gpkg
  python Tools/MapEditor/export_qgis_gpkg.py --out taiwan_full_qgis.gpkg
"""
from __future__ import annotations

import argparse
import os
import sqlite3
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

from geo_utils import (
    decode_linestring,
    decode_point,
    gpkg_geom_envelope,
    make_turn_arc,
    point_back_from_end,
    wkb_linestring,
    wkb_point,
)

REPO_ROOT = os.path.abspath(os.path.join(SCRIPT_DIR, "..", ".."))
SCRATCH_ROOT = os.path.abspath(os.path.join(REPO_ROOT, ".."))
from server import DEFAULT_GPKG


def init_ogc_gpkg(con: sqlite3.Connection) -> None:
    con.executescript(
        """
        PRAGMA application_id = 1196444487;
        PRAGMA user_version = 10300;
        CREATE TABLE gpkg_spatial_ref_sys (
            srs_name TEXT NOT NULL,
            srs_id INTEGER NOT NULL PRIMARY KEY,
            organization TEXT NOT NULL,
            organization_coordsys_id INTEGER NOT NULL,
            definition TEXT NOT NULL,
            description TEXT
        );
        INSERT INTO gpkg_spatial_ref_sys VALUES
          ('Undefined Cartesian SRS', -1, 'NONE', -1, 'undefined', NULL),
          ('Undefined Geographic SRS', 0, 'NONE', 0, 'undefined', NULL),
          ('WGS 84 geodetic', 4326, 'EPSG', 4326,
           'GEOGCS["WGS 84",DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433]]',
           'WGS 84');

        CREATE TABLE gpkg_contents (
            table_name TEXT NOT NULL PRIMARY KEY,
            data_type TEXT NOT NULL,
            identifier TEXT UNIQUE,
            description TEXT DEFAULT '',
            last_change DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
            min_x DOUBLE, min_y DOUBLE, max_x DOUBLE, max_y DOUBLE,
            srs_id INTEGER,
            CONSTRAINT fk_gc_r_srs_id FOREIGN KEY (srs_id) REFERENCES gpkg_spatial_ref_sys(srs_id)
        );
        CREATE TABLE gpkg_geometry_columns (
            table_name TEXT NOT NULL,
            column_name TEXT NOT NULL,
            geometry_type_name TEXT NOT NULL,
            srs_id INTEGER NOT NULL,
            z TINYINT NOT NULL,
            m TINYINT NOT NULL,
            CONSTRAINT pk_geom_cols PRIMARY KEY (table_name, column_name)
        );
        """
    )


def register_layer(con: sqlite3.Connection, table: str, geom_type: str, bbox: tuple[float, float, float, float]):
    minx, miny, maxx, maxy = bbox
    con.execute(
        "INSERT INTO gpkg_contents (table_name, data_type, identifier, min_x, min_y, max_x, max_y, srs_id) "
        "VALUES (?, 'features', ?, ?, ?, ?, ?, 4326)",
        (table, table, minx, miny, maxx, maxy),
    )
    con.execute(
        "INSERT INTO gpkg_geometry_columns VALUES (?, 'geom', ?, 4326, 0, 0)",
        (table, geom_type),
    )


def export_qgis(gpkg_path: str, out_path: str, bbox: tuple[float, float, float, float] | None = None):
    if os.path.exists(out_path):
        os.remove(out_path)
    src = sqlite3.connect(gpkg_path)
    dst = sqlite3.connect(out_path)
    dst.execute("PRAGMA synchronous = OFF;")
    init_ogc_gpkg(dst)

    dst.executescript(
        """
        CREATE TABLE road_links (
            fid INTEGER PRIMARY KEY,
            link_id INTEGER, from_node INTEGER, to_node INTEGER,
            name TEXT, route_ref TEXT, road_class TEXT, road_form TEXT, oneway TEXT,
            length_m INTEGER, speed_fwd_kmh INTEGER, speed_bwd_kmh INTEGER,
            allow_car INTEGER, allow_bigbike INTEGER, allow_scooter INTEGER,
            is_elevated INTEGER, is_tunnel INTEGER, is_ramp INTEGER,
            signal_fwd INTEGER, signal_bwd INTEGER, source TEXT,
            geom BLOB
        );
        CREATE TABLE road_nodes (
            fid INTEGER PRIMARY KEY,
            node_id INTEGER, x_twd97 INTEGER, y_twd97 INTEGER,
            geom BLOB
        );
        CREATE TABLE two_stage_left_turns (
            fid INTEGER PRIMARY KEY AUTOINCREMENT,
            link_id INTEGER, direction TEXT, source TEXT,
            geom BLOB
        );
        CREATE TABLE turn_restrictions (
            fid INTEGER PRIMARY KEY,
            restriction_id INTEGER, rule_type TEXT, link_path TEXT,
            applies_car INTEGER, applies_bigbike INTEGER, applies_scooter INTEGER,
            days TEXT, time_window_ids TEXT, source TEXT,
            geom BLOB
        );
        """
    )

    minx = miny = 1e9
    maxx = maxy = -1e9
    kept_links: dict[int, list[tuple[float, float]]] = {}
    kept_nodes: set[int] = set()
    link_batch = []

    for r in src.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
        "is_elevated, is_tunnel, is_ramp, signal_fwd, signal_bwd, source, geom FROM road_links"
    ):
        coords = decode_linestring(r[20])
        if len(coords) < 2:
            continue
        xs = [p[0] for p in coords]
        ys = [p[1] for p in coords]
        lx0, lx1, ly0, ly1 = min(xs), max(xs), min(ys), max(ys)
        if bbox is not None:
            bx0, by0, bx1, by1 = bbox
            if lx1 < bx0 or lx0 > bx1 or ly1 < by0 or ly0 > by1:
                continue
        minx, miny = min(minx, lx0), min(miny, ly0)
        maxx, maxy = max(maxx, lx1), max(maxy, ly1)
        lid = int(r[0])
        kept_links[lid] = coords
        kept_nodes.add(int(r[1]))
        kept_nodes.add(int(r[2]))
        gblob = gpkg_geom_envelope(wkb_linestring(coords), 4326, (lx0, ly0, lx1, ly1))
        link_batch.append((lid, *r[:20], gblob))
        if len(link_batch) >= 15000:
            dst.executemany("INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", link_batch)
            link_batch.clear()
    if link_batch:
        dst.executemany("INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", link_batch)

    if not kept_links:
        print("[Export] 指定範圍內沒有任何道路資料。")
        src.close()
        dst.close()
        return

    # Nodes
    node_batch = []
    n_list = list(kept_nodes)
    for i in range(0, len(n_list), 900):
        ch = n_list[i : i + 900]
        ph = ",".join("?" for _ in ch)
        for nid, x97, y97, geom in src.execute(f"SELECT node_id, x_twd97, y_twd97, geom FROM road_nodes WHERE node_id IN ({ph})", ch):
            pt = decode_point(geom)
            if not pt:
                continue
            gblob = gpkg_geom_envelope(wkb_point(pt[0], pt[1]), 4326, (pt[0], pt[1], pt[0], pt[1]))
            node_batch.append((int(nid), int(nid), int(x97), int(y97), gblob))
    dst.executemany("INSERT INTO road_nodes VALUES (?,?,?,?,?)", node_batch)

    # 2-stage left turns
    hook_batch = []
    for lid, d, source in src.execute("SELECT link_id, direction, source FROM scooter_two_stage_turns"):
        coords = kept_links.get(int(lid))
        if not coords:
            continue
        hlon, hlat, _ = point_back_from_end(coords, dist_m=10.0, forward=(str(d) == "forward"))
        gblob = gpkg_geom_envelope(wkb_point(hlon, hlat), 4326, (hlon, hlat, hlon, hlat))
        hook_batch.append((int(lid), str(d), str(source or ""), gblob))
    dst.executemany("INSERT INTO two_stage_left_turns (link_id, direction, source, geom) VALUES (?,?,?,?)", hook_batch)

    # Turn restrictions
    tr_batch = []
    for rid, rtype, lpath, ac, ab, asc, days_s, tw_s, source in src.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source FROM turn_restrictions"
    ):
        toks = [t.strip() for t in str(lpath or "").split(",") if t.strip()]
        if len(toks) < 2:
            continue
        try:
            lf, ff = abs(int(toks[0])), not toks[0].startswith("-")
            lt, ft = abs(int(toks[-1])), not toks[-1].startswith("-")
        except ValueError:
            continue
        if lf not in kept_links or lt not in kept_links:
            continue
        arc = make_turn_arc(kept_links[lf], ff, kept_links[lt], ft)
        xs = [p[0] for p in arc]
        ys = [p[1] for p in arc]
        gblob = gpkg_geom_envelope(wkb_linestring(arc), 4326, (min(xs), min(ys), max(xs), max(ys)))
        tr_batch.append((int(rid), int(rid), str(rtype), str(lpath), int(ac), int(ab), int(asc), str(days_s), str(tw_s), str(source), gblob))
    dst.executemany("INSERT INTO turn_restrictions VALUES (?,?,?,?,?,?,?,?,?,?,?)", tr_batch)

    bounds = (minx, miny, maxx, maxy)
    register_layer(dst, "road_links", "LINESTRING", bounds)
    register_layer(dst, "road_nodes", "POINT", bounds)
    register_layer(dst, "two_stage_left_turns", "POINT", bounds)
    register_layer(dst, "turn_restrictions", "LINESTRING", bounds)

    dst.commit()
    dst.close()
    src.close()
    print(
        f"[QGIS Export] 完成！已匯出 {len(kept_links):,} 條路段、{len(node_batch):,} 個節點、"
        f"{len(hook_batch):,} 筆兩段式待轉、{len(tr_batch):,} 筆禁轉 -> {out_path}"
    )


def main():
    p = argparse.ArgumentParser(description="Export ShioriOsmMaster.gpkg to QGIS-compatible OGC GeoPackage")
    p.add_argument("--gpkg", default=DEFAULT_GPKG)
    p.add_argument("--out", required=True, help="Output OGC .gpkg path for QGIS")
    p.add_argument("--bbox", default="", help="Optional min_lon,min_lat,max_lon,max_lat (e.g. 121.48,25.00,121.60,25.09)")
    args = p.parse_args()
    bbox = None
    if args.bbox.strip():
        vals = [float(x.strip()) for x in args.bbox.split(",")]
        assert len(vals) == 4, "--bbox must be min_lon,min_lat,max_lon,max_lat"
        bbox = (vals[0], vals[1], vals[2], vals[3])
    export_qgis(args.gpkg, args.out, bbox)


if __name__ == "__main__":
    main()
