# Shiori 私有圖資雲端託管指南（Cloudflare R2 + Worker）

此架構將全台灣圖資與微增量補丁放在 **完全私有的 Cloudflare R2 Bucket**，並透過 **Cloudflare Worker（Bearer Token 驗證）** 從台北邊緣節點直接高速分發給你的 iPhone：

- **本機電腦不需要開機**（全雲端 Serverless）
- **免費額度足夠個人自用**：R2 每月 10 GB 儲存免費、**\$0 下載流量費**；Worker 每日 10 萬次免費請求
- **隱私安全**：Bucket 關閉公開存取、所有請求需帶入存於 iOS Keychain 的 `Authorization: Bearer` 金鑰

---

## 首次設定步驟（約 5 分鐘，只做一次）

### 步驟 1：建立私有 R2 Bucket 與 S3 API 金鑰
1. 登入 [Cloudflare Dashboard](https://dash.cloudflare.com/) → 左側選 **R2 Object Storage** → 點 **Create bucket**。
2. Bucket 名稱填 **`shiori-maps`**，位置可選 **Automatic** 或 **Asia-Pacific (APAC)**，**不要開啟 Public Access**（維持私有）。
3. 回到 R2 首頁右側點 **Manage R2 API Tokens** → **Create API token**：
   - Permissions：**Object Read & Write**
   - Specify bucket(s)：只勾 **`shiori-maps`**
4. 建立後記下頁面上顯示的：
   - **Account ID**（R2 首頁右上角或 Endpoint 網址前段 `<ACCOUNT_ID>.r2.cloudflarestorage.com`）
   - **Access Key ID**
   - **Secret Access Key**

### 步驟 2：部署驗證 Worker 並設定私有存取金鑰
1. 產生一組你自己專用的隨機密碼（存取金鑰），例如在 PowerShell 執行：
   ```powershell
   -join ((48..57)+(65..90)+(97..122) | Get-Random -Count 36 | ForEach-Object {[char]$_})
   ```
2. 進入此資料夾並登入 Cloudflare、部署 Worker：
   ```powershell
   cd C:\Users\server\.gemini\antigravity\scratch\Shiori\Tools\CloudflareMapHost
   npx wrangler login
   npx wrangler deploy
   ```
   部署完成會顯示你的專屬網址，例如：`https://shiori-map-feed.<你的子網域>.workers.dev`
3. 將剛才產生的隨機金鑰存成 Worker 加密環境變數（不會寫進程式碼）：
   ```powershell
   npx wrangler secret put MAP_ACCESS_TOKEN
   ```
   （貼上隨機金鑰並按 Enter）

### 步驟 3：填寫本機 `.env.r2` 並首次上傳圖資
1. 複製 `.env.r2.example` 為 `.env.r2`（已被 `.gitignore` 忽略，不會進 Git），填入上面取得的 `R2_ACCOUNT_ID`、`R2_ACCESS_KEY_ID`、`R2_SECRET_ACCESS_KEY`、`SHIORI_WORKER_URL`、`SHIORI_MAP_ACCESS_TOKEN`。
2. 執行上傳腳本（首次會將現有圖資透過 64 MB 分段上傳至私有 R2；**之後每次改版只會上傳數百 KB～數 MB 的微增量補丁**）：
   ```powershell
   python C:\Users\server\.gemini\antigravity\scratch\Shiori\Tools\ShioriMapTools\publish_map_update.py `
     --release-dir C:\Users\server\.gemini\antigravity\scratch\Shiori_MapReleases\2026.12.17-v2 `
     --publish-r2 `
     --notes "初次上線私有 R2 微增量更新源 (v4)"
   ```
3. 上傳完成後，終端機會印出一條專屬的 **iPhone 一鍵設定連結**：
   ```text
   shiori://map-feed?url=https%3A%2F%2Fshiori-map-feed.xxx.workers.dev%2Fmanifest.json&token=xxxx
   ```

### 步驟 4：匯入 iPhone 的 Shiori（只做一次）
- **方法 1（一鍵設定）**：將上一步產生的 `shiori://map-feed?...` 連結傳給自己（例如備忘錄或訊息），在 iPhone 點一下即可自動寫入網址與 Keychain 金鑰並立刻檢查更新。
- **方法 2（手動輸入）**：打開 Shiori → **設定 → 離線圖資與備份 → 圖資版本管理 → 設定私有圖資更新來源與金鑰**，貼上 `https://.../manifest.json` 與你的 `MAP_ACCESS_TOKEN`，點「測試連線並檢查」。

---

## 未來每次更新圖資（只需 1 行指令）
當你重新建置新版圖資後，帶上 `--prev-release-dir` 讓腳本自動計算瓦片疊加／64 KB 區塊補丁並只上傳差異檔：
```powershell
python C:\Users\server\.gemini\antigravity\scratch\Shiori\Tools\ShioriMapTools\publish_map_update.py `
  --release-dir <新版資料夾> `
  --prev-release-dir <上一版資料夾> `
  --publish-r2 `
  --notes "更新說明"
```
手機下次打開 Shiori 時，約 **1–5 秒** 就會在背景自動完成熱切換更新！

---

## 測試者回報端點（v3.2+）

Worker 除了分發圖資外，亦支援測試者單機驗證回報與管理員收件匣：

- `POST /osm/reports`：沿用 `SHIORI1` 單機 P-256 簽章（Canonical：`SHIORI1\nPOST\n/osm/reports\n<keyId>\n<ts>`），將 JSON 寫入私有 R2 `osm/reports/pending/<YYYYMMDD>-<report_id>.json` 並回傳 `201 {"ok": true, "report_id": "..."}`。
- `GET /_admin/reports?status=pending|resolved|all`（`X-Admin-Token` 驗證）：列出回報收件匣。
- `POST /_admin/reports/resolve`（`X-Admin-Token` 驗證）：將回報標記為 `resolved`、`reopen` 或 `delete`。

### 更新並部署 Worker（需先登入 Cloudflare）
```powershell
cd Tools\CloudflareMapHost
npx wrangler login
npx wrangler deploy --dry-run
npx wrangler deploy
```
