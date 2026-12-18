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
   - `road_links` / `road_nodes`: road network topology, speed limits (`speed_fwd_kmh`, `speed_bwd_kmh`), vehicle permissions (`allow_car`, `allow_bigbike`, `allow_scooter`), `road_class` / `road_form` (see `lookup_road_class`, `lookup_road_form`), ramps & signals (`signal_fwd`, `signal_bwd`).
   - `enforcement_cameras`: fixed/red-light/AI-tech speed cameras (`camera_type`, `speed_limit_kmh`, `heading_deg`, `enforcement_tags`, `enforcement_label`; see `lookup_camera_type`, `lookup_enforcement_tag`).
   - `section_corridors`: average-speed enforcement corridors.
   - `cctv_stations`: roadside live traffic cameras.
   - `pois` / `doorplates` / `intersections`: offline search records.
   - `basemap_polygons` / `basemap_buildings`: land use (`land_class`, `detail_level`), water, road surfaces, and 3D building heights (`building_class`, `height_m`).
   - `admin_boundary_lines`: county (`boundary_level = county`) and town (`town`) border polylines drawn as dashed map boundaries.
   - `turn_restrictions`, `lane_connections`, `signposts`, `junction_views`: readable text columns (e.g. `link_path` = `+12,-34`, `lane_arrows` = `L|S|SR`).
   - `meta`: `schema_version` = 2, `network_epoch`, routing cost parameters (`routing_*`).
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

Put your finished PNG/WebP junction drawings in a folder (filename stem = junction key `j_<area>_<seq>`, e.g. `j_tpe_0001.png` or `j_fwy_0822.webp`; keys are listed in `junction_views.image_key`) and run:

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
