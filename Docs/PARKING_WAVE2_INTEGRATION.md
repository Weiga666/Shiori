# 三車種停車場全端專題｜Wave 2 最小接線設計書 (`PARKING_WAVE2_INTEGRATION.md`)

> **負責對話**：3 號對話（分支 `feat/parking`，獨立 Worktree `Shiori_Work_Parking`）  
> **目標版本**：`Shiori v3.2.0 (Build 43)` + 圖資 `2026.12.25-osm-v31`  
> **核心原則**：Wave 1 零衝突預備已完成所有獨立離線建庫管線（`Tools/OsmPipeline/parking_builder.py`）與 Swift 6.3 模組（`App/Sources/Parking/**`）；Wave 2 合流時**僅需對以下 4 個現有接點做最小外科手術式修改**，即可完成全端上線。

---

## 0. 已於 Wave 1 獨立交付之資產清單

| 資產路徑 | 職責 | 驗證狀態 |
| :--- | :--- | :--- |
| `Tools/OsmPipeline/parking_builder.py` | 整合 `ShioriOsmMaster.gpkg` 既有停車 POI（自動合併重複點＋成對 `入口`/`出口`）＋ `taiwan-latest.osm.pbf`（`amenity=parking` / `motorcycle_parking` / `parking_entrance`）＋ 5 都免 Key 零額度開放資料（臺北 `TCMSV_alldesc.json`、新北、桃園、臺中、臺南）；提供 `collect_parking_records(...)` 與 `build_parking_tables(...)` | 獨立測試庫 `parking_preview.sqlite` 驗證通過（詳見第 5 節） |
| `App/Sources/Parking/ParkingModels.swift` | 三車種位元遮罩（`SHParkingVehicleMask`）、大型重機三級友善分級（`SHHeavyMotoFriendlinessTier`）、結構分類、即時空位模型（`SHParkingAvailabilitySnapshot`）、篩選排序器（`SHParkingFilterOptions`）、`SHParkingRepository` 協定與 read-only SQLite 實作（`SHParkingOfflineSQLiteStore`） | Swift 6.3 嚴格隔離合規 |
| `App/Sources/Parking/ParkingLiveAvailabilityService.swift` | 免 TDX、免金鑰、零額度直連五都官方即時空位端點（台北／新北／桃園／台中／台南），`actor` 隔離、per-city 90s TTL 快取、同城併發請求去重、離線 10 分鐘 Stale 優雅降級 | 實測 5 都端點皆為公開免 Key JSON |
| `App/Sources/Parking/ParkingDetailSheetView.swift` | Liquid Glass 停車場詳情卡：即時空位、三車種總格位配置、大型重機友善／機械警示卡、車高限高警示、費率／營業時間／電話／入口座標標示、一鍵導航（優先導至 `入口` 座標）或設為中途點 | 含 `#Preview` 隔離預覽 |
| `App/Sources/Parking/ParkingSearchDrawerView.swift` | Liquid Glass 找停車場抽屜：支援「目前位置附近 / 終點周邊」切換、汽車／大型重機／白牌機車即時切換、僅看空位／重機友善／排除機械／免費／充電樁篩選、多半徑與排序、一鍵導航或設為中途點 | 相容 `SHAppleMapsGlassDrawerContainer` |

---

## 1. 接點一：離線建庫與 `ShioriMapBuilder` SQLite Schema

### 1A. `Tools/OsmPipeline/build_osm_master.py`（單一步驟匯入 `ShioriOsmMaster.gpkg`）
在 `build_osm_master.py` 寫完 `pois` 與 `admin_polygons` 後，加入單一函式呼叫（或新增 `--build-parking` 獨立子 pass）：

```python
from parking_builder import collect_parking_records, build_parking_tables

records, parking_summary = collect_parking_records(
    master_gpkg_ro=output_gpkg_path,
    osm_pbf=osm_pbf_path,
    opendata_dir=open_data_dir / "parking",
    refresh_opendata=args.refresh_parking_opendata,
)
build_parking_tables(
    conn,
    records,
    include_gpkg_geom=True,
    include_rtree=False,  # GPKG 主檔不需額外 R-Tree，由 ShioriMapBuilder 在 search.sqlite 建立
    include_fts=False,
)
```

### 1B. `Tools/ShioriMapBuilder/src/builder_sqlite.cpp`（在 `search.sqlite` 建立 `parking_lots` + `parking_rtree` + `parking_fts`）
**修改位置**：`builder_sqlite.cpp`
1. **L274 後（`CREATE TABLE` 區段）** 新增 3 張表：
```sql
CREATE TABLE parking_lots (
    parking_id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    name_norm TEXT NOT NULL,
    operator TEXT NOT NULL,
    county TEXT NOT NULL,
    town TEXT NOT NULL,
    address TEXT NOT NULL,
    phone TEXT NOT NULL,
    lon REAL NOT NULL,
    lat REAL NOT NULL,
    entry_lon REAL,
    entry_lat REAL,
    exit_lon REAL,
    exit_lat REAL,
    vehicle_mask INTEGER NOT NULL,
    car_spaces INTEGER NOT NULL,
    scooter_spaces INTEGER NOT NULL,
    heavy_moto_spaces INTEGER NOT NULL,
    ev_spaces INTEGER NOT NULL,
    heavy_moto_tier INTEGER NOT NULL,
    structure_type TEXT NOT NULL,
    is_mechanical INTEGER NOT NULL,
    is_free INTEGER NOT NULL,
    fee_summary TEXT NOT NULL,
    opening_hours TEXT NOT NULL,
    max_height_m REAL NOT NULL,
    live_provider TEXT NOT NULL,
    live_station_id TEXT NOT NULL,
    source_mask INTEGER NOT NULL
);
CREATE VIRTUAL TABLE parking_rtree USING rtree(id, min_x, max_x, min_y, max_y);
CREATE VIRTUAL TABLE parking_fts USING fts5(
    name_norm, address, town, operator,
    content='parking_lots', content_rowid='parking_id',
    tokenize='trigram'
);
```
2. **L466 後（`intersections` 迴圈之後）** 檢查 `master_db` 是否存在 `parking_lots` 表；若存在則逐筆寫入 `parking_lots` 與 `parking_rtree`，並於 `meta_stats` 寫入 `('parking_lots', parking_cnt)`。
3. **L480 索引重建區塊** 新增：
```sql
INSERT INTO parking_fts(parking_fts) VALUES('rebuild');
INSERT INTO parking_fts(parking_fts) VALUES('optimize');
CREATE INDEX idx_parking_live ON parking_lots(live_provider, live_station_id);
CREATE INDEX idx_parking_vmask ON parking_lots(vehicle_mask, heavy_moto_tier);
```

---

## 2. 接點二：`SqliteSearchEngine`（C++）與 `ShioriMapEngine`（Swift）查詢介面

> **過渡彈性**：在 C++ 接線完成前，`SHParkingOfflineSQLiteStore`（位於 `ParkingModels.swift`）已可直接以唯讀模式讀取 `search.sqlite` 中的 `parking_lots` / `parking_rtree`；Wave 2 可直接透過 `SqliteSearchEngine` 統一管理 handle 與共用記憶體快取。

### 2A. `Packages/ShioriMapCore/Sources/ShioriMapCore/include/ShioriMapCore/SqliteSearchEngine.hpp`
在 `struct IntersectionResult`（L45）後新增：
```cpp
struct ParkingLotResult {
    int64_t parking_id = 0;
    std::string name;
    std::string operator_name;
    std::string county;
    std::string town;
    std::string address;
    std::string phone;
    double lon = 0.0;
    double lat = 0.0;
    bool has_entry = false;
    double entry_lon = 0.0;
    double entry_lat = 0.0;
    bool has_exit = false;
    double exit_lon = 0.0;
    double exit_lat = 0.0;
    uint8_t vehicle_mask = 0;
    int32_t car_spaces = -1;
    int32_t scooter_spaces = -1;
    int32_t heavy_moto_spaces = -1;
    int32_t ev_spaces = 0;
    uint8_t heavy_moto_tier = 0;
    std::string structure_type;
    bool is_mechanical = false;
    bool is_free = false;
    std::string fee_summary;
    std::string opening_hours;
    double max_height_m = 0.0;
    std::string live_provider;
    std::string live_station_id;
    double distance_m = 0.0;
};
```
在 `class SqliteSearchEngine`（L75 後）新增兩支方法：
```cpp
std::vector<ParkingLotResult> findNearbyParking(
    Wgs84Coord center,
    double max_radius_m,
    uint8_t vehicle_mask,
    size_t max_results = 80) const;

std::vector<ParkingLotResult> searchParking(
    std::string_view keyword,
    Wgs84Coord center,
    double max_radius_m,
    uint8_t vehicle_mask,
    size_t max_results = 60) const;
```
- **安全向後相容**：`open()` 時以 `SELECT 1 FROM sqlite_master WHERE type='table' AND name='parking_lots'` 設定 `bool has_parking_table_`，舊版 `search.sqlite` 不會報錯。

### 2B. `ShioriMapCore.h` / `ShioriMapCore.cpp` / `ShioriMapEngine.swift`
1. `ShioriMapContext`（`ShioriMapCore.h` L126 後）轉發 `findNearbyParking(...)` 與 `searchParking(...)`。
2. `ShioriMapEngine.swift`（L1876 後）新增 `nearbyParkingLots(...)` 與 `searchParkingLots(...)`，並讓 `ShioriMapEngine` 在 App 層透過 extension 實作 `SHParkingRepository`（或於 `ParkingModels.swift` 提供 `SHMapEngineParkingAdapter`），零改動即可注入 `ParkingSearchDrawerView`！

---

## 3. 接點三：`ShioriMapLibreView.swift` 地圖 `P` 標記圖層與點擊事件

**修改位置**：`App/Sources/Map/ShioriMapLibreView.swift`
1. **屬性與回呼**（L56 與 `ShioriMapLibreRepresentable`）：
   - `public let visibleParkingLots: [SHParkingLotItem] = []`
   - `public var onSelectParkingLot: ((SHParkingLotItem) -> Void)? = nil`
2. **離線 Retina `P` 向量圖示註冊**（`registerBuiltinMapIcons(on:)` L1451）：
   - `shiori-icon-parking-car`（藍底白字 `P` 圓角方徽章）
   - `shiori-icon-parking-bigbike`（綠／青底白字 `P` + 重機徽記）
   - `shiori-icon-parking-scooter`（紫底白字 `P`）
   - `shiori-icon-parking-caution`（橘底白字 `P` + 機械警示角標）
3. **圖層建立與同步**（`syncOverlaysIfNeeded(on:force:)` L2217 後）：
   - 建立 `MLNShapeSource(identifier: "shiori-ov-parking-src")` 與 `MLNSymbolStyleLayer(identifier: "shiori-ov-parking-layer")`。
   - 依 `parking_id` 簽章 diff，僅在清單變更時更新 `MLNShapeCollectionFeature`（維持 120Hz 零卡頓）。
   - `minimumZoomLevel = 13.5`（避免遠景縮放畫面雜亂），`iconAllowsOverlap = false`（自動避讓避免重疊）。
   - 於 `enforceOverlayZOrder(in:)`（L2126）將 `shiori-ov-parking-layer` 置於 `shiori-ov-cam-active-icon` 下方、路線圖層上方。
4. **點擊命中處理**（`handleMapTap(_:)` L2379 前）：
   - 若點擊未命中測速照相，再檢查 `mapView.visibleFeatures(in: hitRect, styleLayerIdentifiers: Set(["shiori-ov-parking-layer"]))`，由 `attrs["parking_id"]` 對應 `parent.visibleParkingLots` 並呼叫 `parent.onSelectParkingLot?(lot)`，開啟 `ParkingDetailSheetView`！
5. **自動載入機制**：於 `ShioriApp.swift` 監聽「開啟停車場圖層開關」或「進入目的地 1.2 km 內 / 路線預覽模式」，非同步呼叫 `nearbyParkingLots(center:radiusMeters:1200, vehicleMode:nav.preferences.vehicle, limit:40)` 餵給 `visibleParkingLots`。

---

## 4. 接點四：`NavigationHUDView.swift` 入口按鈕與 `ShioriApp.swift` 抽屜／詳情卡接線

### 4A. `App/Sources/Navigation/NavigationHUDView.swift`
1. `NavigationHUDView`（L22 附近）新增可選閉包：`public var onOpenParking: (() -> Void)? = nil`（預設 `nil` 不破壞任何既有呼叫端）。
2. `EdgeActionIconRailView`（L512–580）於 `searchOrb` 旁新增一顆 Liquid Glass 圓形按鈕 `parkingOrb`（`parkingsign.circle.fill`），點擊觸發 `onHudInteraction(); onOpenParking?()`；同時在橫向 6–7 顆 orb 模式下採自動緊湊間距避免擠壓。
   - *備案*（若 Wave 1 的 2 號對話調整了右側欄膠囊數量上限）：亦可將「找停車場」設為 **搜尋抽屜頂部快捷膠囊** 或 **底部導航展開列快捷按鈕**，同樣呼叫 `onOpenParking?()`。

### 4B. `App/Sources/App/ShioriApp.swift`
1. `ActiveGlassDrawer`（L205）新增 `case parking`。
2. `ActiveSheet`（L186）新增 `case parkingDetail(SHParkingLotItem)`。
3. 在 `SHAppleMapsGlassDrawerContainer` 的 `switch drawer`（L297）新增：
```swift
case .parking:
    ParkingSearchDrawerView(
        userCoordinate: nav.currentCoordinate,
        destinationCoordinate: nav.destinationCoordinate,
        destinationTitle: nav.destinationName,
        initialVehicleMode: nav.preferences.vehicle,
        vehicleHeightMeters: nav.activeVehicleHeightMeters,
        theme: theme,
        repository: parkingRepository, // Wave 2: ShioriMapEngine adapter 或 SHParkingOfflineSQLiteStore
        onNavigateToLot: { lot in
            isFollowingMapCamera = false
            nav.enterRoutePreview(
                destination: lot.navigationCoordinate,
                title: lot.name,
                address: lot.displayAddress
            )
        },
        onAddAsWaypoint: (nav.driveMode == .activeNavigation || nav.driveMode == .routePreview) ? { lot in
            Task {
                await nav.addWaypoint(
                    title: lot.name,
                    address: lot.displayAddress,
                    coordinate: lot.navigationCoordinate
                )
                showTransientToast(theme.tr("已將「\(lot.name)」設為中途點", "Added \(lot.name) as stop"))
            }
        } : nil,
        onRequestDismiss: requestDismiss
    )
```
4. 在 `.sheet(item: $activeSheet)` 新增 `.parkingDetail(let lot)` 呈現 `ParkingDetailSheetView(...)`，與地圖點擊 `onSelectParkingLot` 串通。

---

## 5. 獨立測試庫 (`parking_preview.sqlite`) 驗證數據

由 `Tools/OsmPipeline/parking_builder.py`（唯讀 GPKG、`BelowNormal` 低優先權、單執行緒）實跑產出並完成驗證：

### 5A. 總體覆蓋與三車種統計
- **獨立測試庫大小**：`9.48 MB`（含 `parking_lots` + `parking_rtree` + `parking_fts` trigram + GPKG `geom`）
- **合併後全台停車場總數**：**`22,104` 筆**（由 `34,444` 筆原始停車 POI 去重/配對為 `19,141` 筆 ＋ `18,973` 筆 OSM 停車場 ＋ `5,065` 筆五都免 Key 開放資料融合而成）
- **三車種支援分佈**：
  - 汽車（`vehicle_mask & 1`）：**`20,718` 筆**
  - 大型重機（`vehicle_mask & 2`）：**`20,718` 筆**
    - Tier 1（大型重機專用格位）：**`274` 筆**（如府前廣場 28 格、花木批發市場 28 格、洛陽立體 20 格）
    - Tier 2（重機友善平面／非機械公有場）：**`9,367` 筆**
    - Tier 3（機械／停車塔／限入警示）：**`60` 筆**（自動標示橘色警示）
    - Tier 0（未標示／依現場為準）：**`12,403` 筆**
  - 白牌機車（`vehicle_mask & 4`）：**`2,852` 筆**
- **導航關鍵強化欄位**：
  - 已配對專屬入口座標（`entry_lon/entry_lat`）：**`9,726` 筆**（含 POI 成對 `入口`/`出入口` + OSM `parking_entrance` + 北市 `EntranceCoord`）
  - 已配對出口座標（`exit_lon/exit_lat`）：**`2,091` 筆**
  - 已綁定免 Key 官方即時空位場站 ID：**`5,065` 筆**（臺北 `1,767` / 臺中 `1,438` / 新北 `1,324` / 臺南 `284` / 桃園 `252`）
  - 含費率說明：**`6,128` 筆**｜含 EV 充電樁：**`710` 筆**｜含明確限高：**`125` 筆**

### 5B. 六都核心熱點 1 km R-Tree 空間查詢抽測

| 抽測熱點 | 1km 汽車場數 | 1km 重機友善／專用 | 1km 白牌機車 | 最近代表場站（含即時／入口配對驗證） |
| :--- | :---: | :---: | :---: | :--- |
| 台北 101 | 151 | 114 | 44 | 台北101停車場（汽車 1298 / 機車 1509 / `taipei` / 入口✓） |
| 板橋車站 | 87 | 42 | 23 | 板橋車站地下停車場（汽車 883 / 機車 245 / `new_taipei` / 入口✓） |
| 桃園車站 | 101 | 41 | 16 | 台灣聯通遠東場（入口✓）＋周邊機車停車區 |
| 台中車站 | 132 | 100 | 16 | 台中火車站停車場（入口✓）、大智北機車停車場（`taichung` / 入口✓） |
| 台南海安路 | 121 | 60 | 10 | 海安路地下停車場（汽車 909 / `tainan` / 入口✓） |
| 高雄巨蛋 | 148 | 64 | 5 | 壹誠停車場（友善平面）、蔦松博愛立信停車場（入口✓） |

- **FTS5 Trigram 搜尋驗證**：查詢 `"府前廣場"` 精準命中 `府前廣場地下停車場`（汽車 1,998 格、重機專用 28 格、`live_provider = taipei`），且與 OSM 跨來源成功融合無重複點。

