# Shiori 視覺化路網編輯器（桌面 / 公網 / 行動端）

獨立原生 Windows 視窗應用程式（Edge WebView2 + MapLibre GL）與零相依 HTTP Web 伺服器，直接編輯 `ShioriOsmMaster.gpkg`、`custom_overrides.json`，並整合測速／科技執法 CRUD、車道箭頭視覺化編輯器、測試者回報收件匣、行動端三段式 Bottom Sheet 與 Cloudflare R2 發布面板。

## 快速啟動

### 1. 本機模式（免登入，僅監聽 `127.0.0.1`）
- 雙擊 **[ShioriMapEditor.exe](ShioriMapEditor.exe)**（Windows 原生視窗）
- 或執行：`python Tools/MapEditor/server.py`

### 2. 公網受保護模式（`--public` / `--host 0.0.0.0`）
公網模式強制啟用 **PBKDF2-HMAC-SHA256 密碼雜湊 + HttpOnly 簽章 Session Cookie + IP 防暴力破解限流**，憑證檔預設存放於 Repo 外部（`Shiori_OsmData/.editor_auth.json`），絕不進入 Git：

```powershell
# 初次建立管理員帳號與密碼（至少 8 碼）
python Tools\MapEditor\auth_manager.py init --username admin

# 日後變更密碼（同時作廢舊 Session）
python Tools\MapEditor\auth_manager.py passwd

# 以公網驗證模式啟動（自動監聽 0.0.0.0）
python Tools\MapEditor\server.py --public --port 8765 --no-browser
```

## 主要編輯工具與快捷鍵

| 快捷鍵 | 工具 | 功能說明 |
|---|---|---|
| `V` | **選取／屬性** | 點選道路編輯路名、等級、型態、單行道、速限、車道箭頭、汽／重／白權限；點選測速圖示編輯或刪除 |
| `C` | **測速／執法** | 點擊地圖新增測速／科技執法（自動吸附最近路段與行向），或點擊既有圖示修改／拖曳移動／刪除 |
| `E` | **拉線／幾何** | 拖曳頂點、點中點加點、右鍵／長按或點選後按「刪除選中頂點」刪點，端點自動吸附節點 |
| `D` | **畫新路** | 點擊繪製新道路或匝道，起終點自動吸附路口節點或切開既有道路接通 |
| `S` | **分割路段** | 點擊路段任意處拆分為兩段並自動遷移禁轉與待轉 |
| `O` | **快切單行道** | 點擊道路循環切換 `forward → backward → both → closed` |
| `T` | **禁轉工具** | 依序點擊「進入路段 → 目標路段」設定全天或時段禁轉 |
| `2` | **兩段式待轉** | 點擊路段開關正向或反向白牌兩段式左轉 |
| `R` | **三車種測試** | 點設起終點與時段，即時比對汽車／大型重機／白牌機車路線 |
| `Ctrl+Z` | **復原** | 復原最近一次道路、測速、車道、禁轉或待轉修改 |

## 回報收件匣與 R2 發布
- **測試者回報收件匣**：提供公開限流端點 `POST /api/public/reports` 與管理員介面 `/api/reports`、`/api/reports/<id>/resolve`，透過 `.env.r2` 與私有 Cloudflare R2 `osm/reports/` 雙向同步，可一鍵定位、刪除／新增測速並標記已處理。
- **選擇編譯並發布至 Cloudflare R2 (`osm`)**：在「編譯/R2」分頁先執行 **Dry-run 預覽**（檢查上傳／略過檔案、清理舊 delta 與 8.5 GB 免費額度上限），勾選確認後方可發布。
- **行動端介面 (`< 860px`)**：精簡頂欄、圖層選單、GPS 定位按鈕（🎯）、底部水平滑動觸控工具列、三段式 Bottom Sheet（收合／半開／全開）與觸控友善頂點刪除。
