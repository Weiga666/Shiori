# Shiori Map Toolchain (PC Maintenance Guide)

Shiori uses an open-standard, PC-first map pipeline so you can inspect, edit, and version your own Taiwan offline maps cleanly:

```
ShioriMaster.gpkg (QGIS Editable Master, OGC GeoPackage 1.3)
        │
        ▼  shiori_map_builder (C++20 multi-threaded compiler)
Release Pack Folder (manifest.json + routing.snet + basemap.pmtiles + search.sqlite + alerts.sqlite)
        │
        ├─► Optional: pack_junctions.py  ──► junctions.spack (your custom-drawn WebP/PNG junction views)
        │
        ▼  pack_junctions.py --bundle-smap
ShioriMap-<version>.smap  ──► Transfer via AirDrop / iCloud Drive / Files App ──► Shiori iOS App
```

## 1. Editing Roads, Cameras & POIs in QGIS

1. Open `ShioriMaster.gpkg` directly in **QGIS 3.x** (drag & drop onto the canvas).
2. Key editable vector layers (all EPSG:4326):
   - `road_links` / `road_nodes`: road network topology, speed limits (`speed_se`, `speed_es`), vehicle permissions (`allow_car`, `allow_bigbike`, `allow_scooter`), FRC class, ramps & signals.
   - `enforcement_cameras`: fixed/red-light/AI-tech speed cameras (`category`, `speed_limit`, `direction_deg`, `enforcement_text`).
   - `section_corridors`: average-speed enforcement corridors.
   - `cctv_stations`: roadside live traffic cameras.
   - `pois` / `doorplates` / `intersections`: offline search records.
   - `basemap_polygons` / `basemap_buildings`: land use, water, road surfaces, and 3D building heights.
3. To discover newly opened highways or interchanges from OpenStreetMap, run:
   ```bash
   python diff_osm_roads.py ShioriMaster.gpkg osm_roads.geojson new_roads_todo.geojson
   ```
   Drag `new_roads_todo.geojson` into QGIS as a reference overlay.

## 2. Fast Speed-Camera Updates (`alerts.sqlite` Hot-Swap)

You do **not** need to recompile the full basemap to update speed cameras:

```bash
python sync_open_data.py ShioriMaster.gpkg --cameras-csv npa_cameras.csv \
    --builder ./build/shiori_map_builder --build-alerts ./alerts_patch
```

Import the resulting `alerts.sqlite` (< 2 MB) directly inside **Shiori → Settings → Map Versions → Import Alerts Patch**. It applies immediately across any installed base map version without interrupting navigation.

## 3. Packing Custom Junction Illustrations (`junctions.spack`)

Put your finished PNG/WebP junction drawings in a folder (filename stem = junction key, e.g. `2010002.png` or `2010002.webp`) and run:

```bash
python pack_junctions.py ./my_junctions ./junctions.spack --convert-webp --quality 85 --tag 2026.12.17
```

You can import `junctions.spack` incrementally at any time! Any intersection not yet present in your `.spack` automatically uses Shiori's **Top-Down Tactical Intersection Fallback View** rendered from live road geometry.

## 4. Compiling a Full Versioned Release (`.smap`)

```bash
./shiori_map_builder ShioriMaster.gpkg ./releases/2026.12.17 --version 2026.12.17
python pack_junctions.py --bundle-smap ./releases/2026.12.17 ./ShioriMap-2026.12.17.smap
```

Copy `ShioriMap-2026.12.17.smap` to your iPhone (Files App / AirDrop / iCloud Drive) and tap it to open in **Shiori**, or select it from **Settings → Map Versions → Import Map Pack (.smap)**.
