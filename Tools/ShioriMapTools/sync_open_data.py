#!/usr/bin/env python3
"""
Shiori Open-Data Enforcement Camera & CCTV Updater

Merges Taiwan Government Open Data (National Police Agency speed camera CSV or
local JSON/CSV updates) into `ShioriMaster.gpkg`, deduplicating by 35m proximity
and preserving manually curated records.

Optionally invokes `shiori_map_builder --only alerts` to emit a standalone
`< 2 MB` `alerts.sqlite` hot-update package ready for 1-tap import in Shiori.

Examples:
  python sync_open_data.py ShioriMaster.gpkg --cameras-csv npa_cameras.csv
  python sync_open_data.py ShioriMaster.gpkg --cameras-csv npa_cameras.csv --build-alerts ./alerts_out
"""

import argparse
import csv
import datetime
import math
import sqlite3
import struct
import subprocess
import sys
from pathlib import Path


def make_gpkg_point(lon: float, lat: float, srs_id: int = 4326) -> bytes:
    header = struct.pack("<2sBBi", b"GP", 0, 1, srs_id)
    wkb = struct.pack("<BIdd", 1, 1, lon, lat)
    return header + wkb


def haversine_m(lon1: float, lat1: float, lon2: float, lat2: float) -> float:
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2.0 * r * math.asin(min(1.0, math.sqrt(a)))


def parse_heading(direction_text: str) -> float:
    d = (direction_text or "").strip()
    mapping = {
        "北": 0.0, "北向": 0.0, "往北": 0.0,
        "東北": 45.0, "東": 90.0, "東向": 90.0, "往東": 90.0,
        "東南": 135.0, "南": 180.0, "南向": 180.0, "往南": 180.0,
        "西南": 225.0, "西": 270.0, "西向": 270.0, "往西": 270.0,
        "西北": 315.0,
    }
    for k, deg in mapping.items():
        if k in d:
            return deg
    return 0.0


def merge_cameras_csv(gpkg_path: Path, csv_path: Path, dedup_radius_m: float = 35.0) -> tuple[int, int]:
    con = sqlite3.connect(str(gpkg_path))
    cur = con.cursor()

    existing = []
    # Camera positions are read from the GeoPackage point blob (header 8 bytes + WKB point).
    for cid, limit, heading, geom in cur.execute(
        "SELECT camera_id, speed_limit_kmh, heading_deg, geom FROM enforcement_cameras"
    ):
        if not geom or len(geom) < 29:
            continue
        lon, lat = struct.unpack_from("<dd", geom, 8 + 5)
        existing.append((cid, lon, lat, limit, heading))

    next_id = (cur.execute("SELECT COALESCE(MAX(camera_id), 0) FROM enforcement_cameras").fetchone()[0]) + 1
    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    inserted = 0
    updated = 0

    with csv_path.open("r", encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        for row in reader:
            try:
                lon = float(row.get("Longitude") or row.get("經度") or row.get("lon") or 0)
                lat = float(row.get("Latitude") or row.get("緯度") or row.get("lat") or 0)
            except ValueError:
                continue
            if not (118.0 <= lon <= 122.5 and 21.5 <= lat <= 26.5):
                continue

            limit_raw = row.get("limit") or row.get("速限") or row.get("speed_limit") or "50"
            try:
                speed_limit = int("".join(ch for ch in str(limit_raw) if ch.isdigit()) or "50")
            except ValueError:
                speed_limit = 50

            address = (row.get("Address") or row.get("設置地點") or row.get("location") or "").strip()
            dir_text = (row.get("direct") or row.get("拍攝方向") or row.get("direction") or "").strip()
            heading = parse_heading(dir_text)

            matched_id = None
            for cid, elon, elat, _elim, _edeg in existing:
                if abs(elon - lon) < 0.001 and abs(elat - lat) < 0.001:
                    if haversine_m(elon, elat, lon, lat) <= dedup_radius_m:
                        matched_id = cid
                        break

            if matched_id is not None:
                cur.execute(
                    "UPDATE enforcement_cameras SET speed_limit_kmh = ?, updated_at = ? WHERE camera_id = ? AND source != 'manual'",
                    (speed_limit, now_iso, matched_id),
                )
                updated += 1
            else:
                cur.execute(
                    """
                    INSERT INTO enforcement_cameras (
                        camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh,
                        section_length_m, paired_camera_id, heading_deg, road_name,
                        enforcement_tags, enforcement_label, source, updated_at, geom
                    ) VALUES (?, 'fixed_speed', 0, 'forward', 0, ?, 0, 0, ?, ?, '', '', 'opendata', ?, ?)
                    """,
                    # link_id = 0: the app engine snaps the camera onto the road graph when it loads alerts.sqlite.
                    (next_id, speed_limit, heading, address, now_iso, make_gpkg_point(lon, lat)),
                )
                existing.append((next_id, lon, lat, speed_limit, heading))
                next_id += 1
                inserted += 1

    con.commit()
    con.close()
    return inserted, updated


def main() -> None:
    parser = argparse.ArgumentParser(description="Merge open-data speed cameras into ShioriMaster.gpkg")
    parser.add_argument("gpkg", type=Path, help="Path to ShioriMaster.gpkg")
    parser.add_argument("--cameras-csv", type=Path, required=True, help="CSV with Longitude/Latitude/limit/Address/direct")
    parser.add_argument("--dedup-radius", type=float, default=35.0, help="Proximity merge radius in meters (default: 35m)")
    parser.add_argument("--builder", type=Path, default=None, help="Optional path to shiori_map_builder executable")
    parser.add_argument("--build-alerts", type=Path, default=None, help="Optional output folder to build alerts.sqlite")
    args = parser.parse_args()

    ins, upd = merge_cameras_csv(args.gpkg, args.cameras_csv, args.dedup_radius)
    print(f"[sync_open_data] Merged {args.cameras_csv.name}: +{ins} new cameras, {upd} updated")

    if args.build_alerts and args.builder:
        ver = datetime.date.today().strftime("%Y.%m.%d-alerts")
        cmd = [str(args.builder), str(args.gpkg), str(args.build_alerts), "--version", ver, "--only", "alerts"]
        print(f"[sync_open_data] Running: {' '.join(cmd)}")
        subprocess.run(cmd, check=True)


if __name__ == "__main__":
    main()
