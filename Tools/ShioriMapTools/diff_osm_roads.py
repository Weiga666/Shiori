#!/usr/bin/env python3
"""
Shiori OpenStreetMap Road Diff Detector

Compares an OSM road GeoJSON export (e.g. from Overpass Turbo or Geofabrik via ogr2ogr)
against `ShioriMaster.gpkg` (`road_links`) using a fast ~100m spatial grid.

Outputs `new_roads_todo.geojson` containing candidate newly opened roads/interchanges
that do not overlap any existing link within `--threshold-m` meters, ready to drag
into QGIS alongside `ShioriMaster.gpkg` for visual verification and digitizing.

Example:
  python diff_osm_roads.py ShioriMaster.gpkg taiwan_osm_major.geojson new_roads_todo.geojson
"""

import argparse
import json
import math
import sqlite3
import struct
from pathlib import Path


def skip_gpkg_header(blob: bytes) -> int:
    if len(blob) < 8 or blob[:2] != b"GP":
        return 0
    env = (blob[3] >> 1) & 0x07
    hdr = 8 + (32 if env == 1 else (48 if env in (2, 3) else (64 if env == 4 else 0)))
    return min(hdr, len(blob))


def decode_linestring_coords(blob: bytes) -> list[tuple[float, float]]:
    pos = skip_gpkg_header(blob)
    if pos + 9 > len(blob):
        return []
    wtype, npts = struct.unpack_from("<II", blob, pos + 1)
    if wtype != 2 or pos + 9 + npts * 16 > len(blob):
        return []
    pts = []
    off = pos + 9
    for _ in range(npts):
        lon, lat = struct.unpack_from("<dd", blob, off)
        pts.append((lon, lat))
        off += 16
    return pts


def grid_cell(lon: float, lat: float, step: float) -> tuple[int, int]:
    return (int(math.floor(lon / step)), int(math.floor(lat / step)))


def main() -> None:
    parser = argparse.ArgumentParser(description="Find newly opened OSM roads missing from ShioriMaster.gpkg")
    parser.add_argument("gpkg", type=Path, help="Path to ShioriMaster.gpkg")
    parser.add_argument("osm_geojson", type=Path, help="OSM LineString GeoJSON to diff against")
    parser.add_argument("out_geojson", type=Path, help="Output GeoJSON of candidate new roads for QGIS")
    parser.add_argument("--threshold-m", type=float, default=65.0, help="Match grid radius in meters (default: 65m)")
    args = parser.parse_args()

    cell_deg = args.threshold_m / 111000.0
    occupied: set[tuple[int, int]] = set()

    print(f"[diff_osm_roads] Indexing road_links from {args.gpkg}...")
    con = sqlite3.connect(f"file:{args.gpkg}?mode=ro", uri=True)
    for (blob,) in con.execute("SELECT geom FROM road_links"):
        if not blob:
            continue
        for lon, lat in decode_linestring_coords(blob):
            cx, cy = grid_cell(lon, lat, cell_deg)
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    occupied.add((cx + dx, cy + dy))
    con.close()
    print(f"[diff_osm_roads] Indexed {len(occupied)} spatial cells.")

    osm = json.loads(args.osm_geojson.read_text(encoding="utf-8"))
    candidates = []
    for feat in osm.get("features", []):
        geom = feat.get("geometry") or {}
        if geom.get("type") != "LineString":
            continue
        coords = geom.get("coordinates") or []
        if len(coords) < 2:
            continue
        unmatched = sum(1 for lon, lat in coords if grid_cell(lon, lat, cell_deg) not in occupied)
        if unmatched / float(len(coords)) >= 0.45:
            candidates.append(feat)

    args.out_geojson.parent.mkdir(parents=True, exist_ok=True)
    args.out_geojson.write_text(
        json.dumps({"type": "FeatureCollection", "features": candidates}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    print(f"[diff_osm_roads] Found {len(candidates)} candidate new road features -> {args.out_geojson}")


if __name__ == "__main__":
    main()
