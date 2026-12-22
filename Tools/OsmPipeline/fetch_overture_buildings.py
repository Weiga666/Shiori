#!/usr/bin/env python3
"""Fetch Overture Maps Taiwan 3D buildings via DuckDB S3 Parquet pushdown into a local SQLite cache."""
import argparse
import json
import os
import sqlite3
import sys
import time
import urllib.request
import duckdb


def fetch_latest_overture_release() -> str:
    with urllib.request.urlopen("https://stac.overturemaps.org/catalog.json", timeout=15) as r:
        cat = json.loads(r.read().decode("utf-8"))
    latest = cat.get("latest")
    if not latest:
        raise RuntimeError("Could not determine latest Overture Maps release from STAC catalog")
    return latest


def main() -> None:
    parser = argparse.ArgumentParser(description="Download Overture Maps Taiwan 3D buildings to SQLite.")
    parser.add_argument("--release", default="", help="Overture release (default: auto-detect latest from STAC)")
    parser.add_argument("--out", required=True, help="Output SQLite path (overture_tw_buildings.sqlite)")
    parser.add_argument("--min-lon", type=float, default=118.0)
    parser.add_argument("--max-lon", type=float, default=122.2)
    parser.add_argument("--min-lat", type=float, default=21.8)
    parser.add_argument("--max-lat", type=float, default=26.4)
    args = parser.parse_args()

    release = args.release or fetch_latest_overture_release()
    print(f"[Overture] Using release: {release}", flush=True)

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    tmp_out = args.out + ".tmp"
    if os.path.exists(tmp_out):
        os.remove(tmp_out)

    t0 = time.time()
    con = duckdb.connect(":memory:")
    con.execute("INSTALL spatial; LOAD spatial;")
    con.execute("INSTALL httpfs; LOAD httpfs;")
    con.execute("SET s3_region='us-west-2';")
    con.execute("SET threads=8;")

    s3_path = f"s3://overturemaps-us-west-2/release/{release}/theme=buildings/type=building/*"
    query = f"""
    SELECT
        CASE
            WHEN height >= 45.0 OR num_floors >= 14 THEN 'highrise'
            WHEN subtype = 'education' OR class IN ('school', 'university', 'college', 'kindergarten') THEN 'school'
            WHEN subtype = 'medical' OR class IN ('hospital', 'clinic') THEN 'hospital'
            WHEN subtype = 'civic' OR class IN ('government', 'civic', 'public', 'fire_station', 'police') THEN 'government'
            WHEN subtype = 'transportation' AND class IN ('airport', 'hangar', 'terminal') THEN 'airport'
            WHEN subtype = 'transportation' OR class IN ('train_station', 'transportation') THEN 'station'
            WHEN subtype = 'commercial' OR class IN ('commercial', 'retail', 'office', 'hotel', 'supermarket') THEN 'commercial'
            WHEN subtype = 'religious' OR subtype = 'entertainment' OR class IN ('temple', 'church', 'museum', 'theatre') THEN 'cultural'
            WHEN class IN ('stadium', 'sports_hall', 'grandstand') THEN 'sports'
            WHEN subtype = 'industrial' OR class IN ('industrial', 'warehouse', 'factory', 'manufacture') THEN 'industrial'
            WHEN class IN ('apartments', 'dormitory') OR (subtype = 'residential' AND COALESCE(num_floors, 0) >= 5) THEN 'apartment'
            WHEN subtype = 'residential' OR class IN ('house', 'detached', 'semidetached_house', 'terrace', 'residential') THEN 'house'
            ELSE 'other'
        END AS building_class,
        LEAST(
            520.0,
            GREATEST(
                3.0,
                COALESCE(
                    CAST(height AS DOUBLE),
                    CASE WHEN num_floors IS NOT NULL AND num_floors > 0 THEN CAST(num_floors AS DOUBLE) * 3.2 ELSE NULL END,
                    CASE
                        WHEN subtype = 'commercial' THEN 14.0
                        WHEN subtype = 'civic' OR subtype = 'medical' OR subtype = 'education' THEN 13.5
                        WHEN subtype = 'industrial' THEN 9.0
                        WHEN class IN ('apartments', 'dormitory') THEN 18.0
                        WHEN subtype = 'residential' THEN 10.5
                        ELSE 9.5
                    END
                )
            )
        ) AS height_m,
        GREATEST(
            0.0,
            COALESCE(
                CAST(min_height AS DOUBLE),
                CASE WHEN min_floor IS NOT NULL AND min_floor > 0 THEN CAST(min_floor AS DOUBLE) * 3.2 ELSE NULL END,
                0.0
            )
        ) AS min_height_m,
        ST_AsWKB(geometry) AS geom_wkb
    FROM read_parquet('{s3_path}', filename=false, hive_partitioning=1)
    WHERE bbox.xmin >= {args.min_lon}
      AND bbox.xmax <= {args.max_lon}
      AND bbox.ymin >= {args.min_lat}
      AND bbox.ymax <= {args.max_lat}
      AND geometry IS NOT NULL
      AND ST_GeometryType(geometry) IN ('POLYGON', 'MULTIPOLYGON')
      AND COALESCE(is_underground, FALSE) = FALSE
      AND COALESCE(level, 0) >= 0
      AND COALESCE(class, '') NOT IN ('viaduct', 'tunnel', 'underground', 'bunker', 'carport', 'tent', 'static_caravan')
    """

    print("[Overture] Querying S3 GeoParquet for Taiwan bbox...", flush=True)
    cur_duck = con.execute(query)

    dst = sqlite3.connect(tmp_out)
    dst.execute("PRAGMA journal_mode=OFF;")
    dst.execute("PRAGMA synchronous=OFF;")
    dst.execute("PRAGMA temp_store=MEMORY;")
    dst.execute("PRAGMA page_size=8192;")
    dst.execute("""
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    """)
    dst.execute("INSERT INTO meta VALUES ('overture_release', ?);", (release,))
    dst.execute("""
        CREATE TABLE basemap_buildings (
            fid INTEGER PRIMARY KEY,
            building_class TEXT NOT NULL,
            height_m REAL NOT NULL,
            min_height_m REAL NOT NULL DEFAULT 0.0,
            geom BLOB NOT NULL
        );
    """)

    fid = 0
    batch_size = 50000
    insert_sql = "INSERT INTO basemap_buildings (fid, building_class, height_m, min_height_m, geom) VALUES (?, ?, ?, ?, ?)"
    with_height = 0
    while True:
        rows = cur_duck.fetchmany(batch_size)
        if not rows:
            break
        out_rows = []
        for bclass, hm, mhm, wkb in rows:
            fid += 1
            if wkb is None:
                continue
            blob = bytes(wkb)
            out_rows.append((fid, bclass, float(hm), float(mhm or 0.0), blob))
            if hm != 9.5:
                with_height += 1
        dst.executemany(insert_sql, out_rows)
        dst.commit()
        if fid % 200000 < batch_size:
            print(f"[Overture] Written {fid:,} buildings ({time.time()-t0:.1f}s)...", flush=True)

    dst.execute("INSERT INTO meta VALUES ('building_count', ?);", (str(fid),))
    dst.commit()
    dst.close()
    con.close()
    os.replace(tmp_out, args.out)
    sz_mb = os.path.getsize(args.out) / 1048576.0
    print(f"[Overture] Done! {fid:,} Taiwan 3D buildings saved to {args.out} ({sz_mb:.1f} MB) in {time.time()-t0:.1f}s", flush=True)


if __name__ == "__main__":
    main()
