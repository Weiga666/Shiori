# Shiori OSM + Overture 3D 圖資管線 (`Tools/OsmPipeline`)

本目錄負責從 **OpenStreetMap 最新台灣路網** 與 **Overture Maps Foundation 最新台灣 3D 建物** 一鍵重建完整離線圖資 (`ShioriOsmMaster.gpkg`)，並透過既有 C++20 `shiori_map_builder` 編譯出零偏移、三車種可用的 `.smap` 圖資包。

## 1. 事前套件需求 (Python 3.11+)

```powershell
pip install osmium duckdb
```

## 2. 一鍵更新流程

```powershell
# Step 1: 下載最新台灣 OSM PBF（多執行緒高速續傳）
python Tools/OsmPipeline/fetch_taiwan_osm.py --out C:\path\to\OsmData\taiwan-latest.osm.pbf

# Step 2: 透過 DuckDB 從 Overture Maps S3 直接篩選最新台灣 3D 建物
python Tools/OsmPipeline/fetch_overture_buildings.py --out C:\path\to\OsmData\overture_tw_buildings.sqlite

# Step 3: 建立 ShioriOsmMaster.gpkg（整合 OSM 路網 + Overture 3D + 空間規則遷移 + 自訂覆寫）
python Tools/OsmPipeline/build_osm_master.py `
  --osm C:\path\to\OsmData\taiwan-latest.osm.pbf `
  --overture C:\path\to\OsmData\overture_tw_buildings.sqlite `
  --legacy C:\path\to\ShioriMaster.gpkg `
  --overrides Tools/OsmPipeline/custom_overrides.json `
  --out C:\path\to\OsmData\ShioriOsmMaster.gpkg

# Step 4: 以 C++20 Builder 編譯出完整圖資包（routing.snet / basemap.pmtiles / alerts.sqlite / search.sqlite）
.\shiori_map_builder.exe C:\path\to\OsmData\ShioriOsmMaster.gpkg C:\path\to\ReleaseDir --version 2026.12.20-osm
```

## 3. 永久自訂台灣路權規則 (`custom_overrides.json`)

修改 `Tools/OsmPipeline/custom_overrides.json` 可永久覆寫：
- `link_overrides`：指定 `(lat, lon, heading_deg)` 強制設定 `allow_scooter`、`road_form`、`speed_fwd_kmh`、`oneway` 等。
- `two_stage_left_turns`：`action: "add"` 補上或 `action: "remove"` 移除白牌機車兩段式待轉。
- `turn_restrictions`：自訂禁轉規則。

每次重抓最新 OSM 並執行 `build_osm_master.py` 時都會自動套用，不會被上游覆寫。
