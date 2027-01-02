import Foundation
import ShioriMapCoreSwift

/// Req #74 & #75 (v1.0.32–v1.0.33): Independent App UI Display Language (configurable separately from Voice Language!).
/// Note: Taiwan map road names & addresses remain in Traditional Chinese per user preference (`路名同樣使用中文就好`).
public enum SHAppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"

    public var id: String { rawValue }

    public var nativeLabel: String {
        switch self {
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        case .japanese: return "日本語"
        }
    }

    public var googleMapsHlCode: String {
        switch self {
        case .traditionalChinese: return "zh-TW"
        case .english: return "en"
        case .japanese: return "ja"
        }
    }

    public var matchingVoiceLanguage: SHVoiceLanguage {
        switch self {
        case .traditionalChinese: return .traditionalChinese
        case .english: return .english
        case .japanese: return .japanese
        }
    }
}

public extension ThemeManager {
    var isEnglishUI: Bool { appLanguage == .english }
    var isJapaneseUI: Bool { appLanguage == .japanese }

    @inline(__always)
    func tr(_ zh: String, _ en: String, _ ja: String? = nil) -> String {
        switch appLanguage {
        case .traditionalChinese:
            return zh
        case .english:
            return en
        case .japanese:
            if let ja { return ja }
            return SHAppLocalizer.japaneseUI(forZh: zh, fallbackEn: en)
        }
    }
}

// MARK: - Domain Trilingual Formatters (zh-Hant / en / ja)

public enum SHAppLocalizer {
    public static func laneLabel(_ raw: String, lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese:
            return raw
        case .english:
            switch raw {
            case "快車道": return "Fast Lane"
            case "慢車道": return "Slow Lane"
            case "快速道路": return "Expressway"
            case "高架道路": return "Viaduct"
            case "隧道": return "Tunnel"
            case "地下道": return "Underpass"
            case "平面道路": return "Surface"
            default: return raw
            }
        case .japanese:
            switch raw {
            case "快車道": return "本線車道"
            case "慢車道": return "側道・緩速"
            case "快速道路": return "専用道路"
            case "高架道路": return "高架道路"
            case "隧道": return "トンネル"
            case "地下道": return "地下道"
            case "平面道路": return "一般道"
            default: return raw
            }
        }
    }

    public static func directionLabel(_ raw: String, lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese:
            return raw
        case .english:
            switch raw {
            case "北上", "北向": return "North"
            case "南下", "南向": return "South"
            case "東向", "東行": return "East"
            case "西向", "西行": return "West"
            default: return raw
            }
        case .japanese:
            switch raw {
            case "北上", "北向": return "北行き"
            case "南下", "南向": return "南行き"
            case "東向", "東行": return "東行き"
            case "西向", "西行": return "西行き"
            default: return raw
            }
        }
    }

    public static func laneGuidanceHint(laneCount: Int, mask: UInt8, lang: SHAppLanguage) -> String? {
        guard laneCount >= 2, mask != 0 else { return nil }
        let clamped = min(laneCount, 8)
        let fullMask = UInt8((1 << clamped) - 1)
        let active = mask & fullMask
        guard active != 0, active != fullMask else { return nil }

        let count = active.nonzeroBitCount
        let leftBit: UInt8 = 1
        let rightBit: UInt8 = UInt8(1 << (clamped - 1))
        let hasLeft = (active & leftBit) != 0
        let hasRight = (active & rightBit) != 0

        switch lang {
        case .english:
            if hasLeft && !hasRight {
                if count == 1 { return laneCount >= 3 ? "Leftmost lane" : "Left lane" }
                if count == 2 { return "Left 2 lanes" }
                return "Left \(count) lanes"
            }
            if hasRight && !hasLeft {
                if count == 1 { return laneCount >= 3 ? "Rightmost lane" : "Right lane" }
                if count == 2 { return "Right 2 lanes" }
                return "Right \(count) lanes"
            }
            if !hasLeft && !hasRight {
                return count == 1 ? "Middle lane" : "Middle \(count) lanes"
            }
            return nil

        case .japanese:
            if hasLeft && !hasRight {
                if count == 1 { return laneCount >= 3 ? "一番左の車線" : "左側車線" }
                if count == 2 { return "左側2車線" }
                return "左側\(count)車線"
            }
            if hasRight && !hasLeft {
                if count == 1 { return laneCount >= 3 ? "一番右の車線" : "右側車線" }
                if count == 2 { return "右側2車線" }
                return "右側\(count)車線"
            }
            if !hasLeft && !hasRight {
                return count == 1 ? "中央車線" : "中央\(count)車線"
            }
            return nil

        case .traditionalChinese:
            if hasLeft && !hasRight {
                if count == 1 { return laneCount >= 3 ? "行駛最左側車道" : "行駛左側車道" }
                if count == 2 { return "行駛左側兩車道" }
                return "行駛左側 \(count) 車道"
            }
            if hasRight && !hasLeft {
                if count == 1 { return laneCount >= 3 ? "行駛最右側車道" : "行駛右側車道" }
                if count == 2 { return "行駛右側兩車道" }
                return "行駛右側 \(count) 車道"
            }
            if !hasLeft && !hasRight {
                return count == 1 ? "行駛中間車道" : "行駛中間 \(count) 車道"
            }
            return nil
        }
    }

    public static func routeStrategyLabel(_ raw: String, lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese:
            return raw
        case .english:
            switch raw {
            case "最快推薦", "推薦路線": return "Fastest"
            case "推薦多點路線", "含中途點路線": return "Multi-Stop"
            case "少紅綠燈", "少紅綠燈優先": return "Fewer Lights"
            case "標準幹道": return "Standard"
            case "避開收費", "避開國道", "避開收費國道": return "No Tolls"
            case "允許國道": return "Allow Tolls"
            case "最短距離": return "Shortest"
            case "避開小巷": return "Main Roads"
            default: return raw
            }
        case .japanese:
            switch raw {
            case "最快推薦", "推薦路線": return "最速ルート"
            case "推薦多點路線", "含中途點路線": return "経由ルート"
            case "少紅綠燈", "少紅綠燈優先": return "信号少なめ"
            case "標準幹道": return "標準ルート"
            case "避開收費", "避開國道", "避開收費國道": return "無料優先"
            case "允許國道": return "高速利用"
            case "最短距離": return "距離優先"
            case "避開小巷": return "大通り優先"
            default: return raw
            }
        }
    }

    public static func weatherCondition(_ raw: String, lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese:
            return raw
        case .english:
            switch raw {
            case "晴朗": return "Clear"
            case "晴時多雲": return "Partly Cloudy"
            case "陰天": return "Overcast"
            case "濃霧": return "Fog"
            case "毛毛雨": return "Drizzle"
            case "陣雨": return "Showers"
            case "豪大雨": return "Heavy Rain"
            case "雷陣雨": return "Thunderstorm"
            default: return "Cloudy"
            }
        case .japanese:
            switch raw {
            case "晴朗": return "晴れ"
            case "晴時多雲": return "晴れ時々曇り"
            case "陰天": return "曇り"
            case "濃霧": return "濃霧"
            case "毛毛雨": return "小雨"
            case "陣雨": return "にわか雨"
            case "豪大雨": return "大雨"
            case "雷陣雨": return "雷雨"
            default: return "曇り"
            }
        }
    }

    public static func techViolation(_ zh: String, lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese:
            return zh
        case .english:
            let en = SHVoiceSlotCatalog.translateTechEnforcementItem(zh, to: .english)
            guard let first = en.first else { return en }
            return first.uppercased() + en.dropFirst()
        case .japanese:
            return SHVoiceSlotCatalog.translateTechEnforcementItem(zh, to: .japanese)
        }
    }

    public static func japaneseUI(forZh zh: String, fallbackEn: String) -> String {
        japaneseUIMap[zh] ?? fallbackEn
    }

    /// Complete static Japanese UI localization dictionary covering every static `theme.tr(zh, en)` string in Shiori.
    public static let japaneseUIMap: [String: String] = [
        "+10 km/h（預設／寬限值）": "+10 km/h（標準・猶予）",
        "0 km/h（嚴格）": "0 km/h（厳格）",
        "2 Hz 最省電；5 Hz 為日常平衡；10 Hz 適合頻繁進出隧道與高架匝道。": "2 Hzは最省電力、5 Hzは日常向け、10 Hzはトンネルや高架の多い走行に最適です。",
        "30 FPS 最省電低溫；60 FPS 兼顧順暢與續航；120 FPS 需 ProMotion 螢幕支援。": "30 FPSは省電力・低発熱、60 FPSはバランス重視、120 FPSはProMotion対応端末向けです。",
        "7 秒未觸控自動收合・輕點地圖喚醒": "7秒無操作で自動非表示・地図タップで再表示",
        "DEV 虛擬巡航中": "DEV 仮想クルーズ中",
        "DEV 調試中": "DEV デバッグ中",
        "Google 地圖目前選點": "Google マップ選択地点",
        "IMU 取樣頻率": "IMU 頻度",
        "IMU 姿態／高架與隧道感測取樣頻率": "IMU・気圧センサー更新頻度",
        "Liquid Glass 極簡駕馭介面": "Liquid Glass ミニマル運転UI",
        "Liquid Glass 精選主題與 3D 自由調色盤": "Liquid Glass テーマ＆カラーパレット",
        "Shiori 離線導航": "Shiori オフラインナビ",
        "WGS84 經緯度": "WGS84 緯度経度",
        "• 紅綠燈": "• 信号",
        "一鍵停車定位與找車雷達": "駐車位置メモ＆愛車探索レーダー",
        "一鍵快速套用預設組": "プリセット一括適用",
        "一鍵複製位置": "位置をコピー",
        "主題預設": "テーマプリセット",
        "介面語言": "表示言語",
        "以目前位置覆蓋更新停車點": "現在地で駐車位置を上書き",
        "例：B2 C區 18號柱": "例：B2 Cエリア 18番柱",
        "偏離時播報「重新規劃路線」語音": "ルート外れ時に「再探索」を案内",
        "停止模擬": "停止",
        "停車位置備註（樓層／柱號）": "駐車メモ（階層・柱番号）",
        "停車備註（選填）": "駐車メモ（任意）",
        "傳送": "移動",
        "儲存": "保存",
        "儲存備註": "メモを保存",
        "全台路網": "道路リンク",
        "全台離線 3D 地圖與 668 萬門牌": "台湾全域オフライン3D地図＆668万住所",
        "全覽完整路線": "ルート全体を表示",
        "全部": "すべて",
        "兩段式": "二段階",
        "兩段式左轉": "二段階左折",
        "出發": "出発",
        "分享": "共有",
        "分類": "カテゴリ",
        "切換正向": "通常表示",
        "切換純黑 OLED 鏡像超大字體時速與下個轉向，晚上平放儀表板即可將車速直接投影在擋風玻璃上。": "純黒OLED反転表示で速度と案内をフロントガラスへ投影。夜間にダッシュボードへ置くだけでHUDになります。",
        "切換車種時自動變換專屬配色": "車種切替で専用カラーを自動適用",
        "切換鏡像": "鏡像反転",
        "刪除": "削除",
        "刪除收藏": "お気に入りを削除",
        "前往設定": "設定を開く",
        "前方距離": "前方距離",
        "剩餘距離": "残り距離",
        "加入中途點": "経由地を追加",
        "動態島即時指引、行車黑盒子紀錄與可自訂語音包一次到位。": "Dynamic Island案内、走行ログ記録、カスタム音声パックを搭載。",
        "北 0°": "北 0°",
        "匯入語音包": "パック読込",
        "匯入音檔": "音声読込",
        "匯出標準 .gpx 軌跡與測速點檔": ".gpx 軌跡・オービス記録を書き出し",
        "區間執法長度": "区間取締り距離",
        "區間測速提醒": "区間速度取締りアラート",
        "南 180°": "南 180°",
        "即時遙測與語音狀態機診斷": "リアルタイム計測＆音声FSM診断",
        "原始位置": "元の住所",
        "原始地址": "元の住所",
        "取消": "キャンセル",
        "可自由指定全台任意起點進行模擬導航、車速倍速調整與語音狀態機檢視，再次長按設定即還原真實 GPS。": "台湾各地の任意の出発地からシミュレーションや速度変更、音声FSM確認が可能。設定長押しでGPSへ復帰。",
        "台灣實測熱點一鍵傳送": "台湾テスト地点クイック移動",
        "台灣常用救援專線（點擊直撥）": "台湾緊急通報ダイヤル（タップで発信）",
        "台灣道路執法監測點": "台湾交通取締りポイント",
        "台灣門牌": "住所データ",
        "台灣門牌地址（點擊加入中途點）": "台湾住所（タップで経由地追加）",
        "右轉": "右折",
        "同時播放音樂行為": "音楽再生時の動作",
        "周邊 25 公里內找不到高公局 CCTV 監視器。": "周囲25km以内に高速道路CCTVが見つかりません。",
        "周邊國道／快速即時 CCTV": "周辺の高速・専用道ライブCCTV",
        "啟動「正式導航」或「純巡航測速」後，系統將自動以 1Hz 記錄車速與通過每支測速桿的瞬間時速。": "ナビまたはクルーズ走行中、1Hzで速度軌跡と各オービス通過速度を自動記録します。",
        "啟用中語音包": "使用中の音声パック",
        "啟用導航與測速語音播報": "ナビ・オービス音声案内を有効にする",
        "回到目前位置": "現在地へ戻る",
        "固定／移動測速照相提醒": "固定式・移動式オービス警告",
        "國道救援": "高速救援",
        "圖資版本": "地図バージョン",
        "圖資載入異常 • 點此重新匯入": "地図読込エラー • タップで再読込",
        "在 Google 地圖搜尋店家、景點或地址": "Google マップでスポットや住所を検索",
        "地圖外觀與 Liquid Glass 主題": "地図スタイル＆Liquid Glass テーマ",
        "地圖外觀與主題": "地図スタイル＆テーマ",
        "地圖渲染幀率上限": "地図フレームレート上限",
        "地圖渲染與畫面流暢度": "地図描画・滑らかさ",
        "均速": "平均",
        "均速/建議": "平均/推奨",
        "執法與測速照相提醒": "オービス・交通取締り警告",
        "執法說明": "取締り詳細",
        "執法類型代碼": "取締り種別コード",
        "報案": "警察",
        "夜間擋風玻璃 HUD 鏡像投影": "夜間フロントガラス HUD 投影",
        "大型重機國道實驗解鎖": "大型バイク高速道路テスト解禁",
        "套用": "適用",
        "完成": "完了",
        "定位中...": "測位中...",
        "定位道路中...": "道路を測位中...",
        "專為台灣道路打造的三車種離線導航與測速守護": "台湾道路専用の3車種対応オフラインナビ＆オービス警告",
        "導航": "案内",
        "導航回愛車位置": "駐車場所へナビ開始",
        "導航與行車警示": "ナビ・安全アラート",
        "導航路線主色 (Route Color)": "ルート案内カラー",
        "少紅綠燈": "信号少なめ",
        "少紅綠燈優先": "信号少なめ優先",
        "尚未安裝圖資 • 點此匯入 .smap": "地図未導入 • タップで .smap を読込",
        "尚未記錄停車位置": "駐車位置は未登録です",
        "尚未載入離線圖資": "オフライン地図未導入",
        "尚無常用收藏地點": "お気に入り地点がありません",
        "尚無行車紀錄": "走行履歴がありません",
        "巡航自由行駛（無路線沿道路前進）": "フリー走行モード（ルートなしで自動進行）",
        "左轉": "左折",
        "已取車・清除停車紀錄": "出庫完了・駐車メモを消去",
        "已成功匯入 .svoice 語音包！": ".svoice 音声パックを読み込みました！",
        "已探索的隱藏實用彩蛋（5 項）": "便利な隠し機能・ショートカット（5件）",
        "已耗時間": "経過時間",
        "已自訂 (-16 LUFS)": "カスタム済 (-16 LUFS)",
        "已複製停車座標與備註": "駐車位置をコピーしました",
        "已複製完整位置": "現在地をコピーしました",
        "市民熱線": "市民窓口",
        "平均車速": "平均速度",
        "平面": "一般道",
        "建立": "作成",
        "建立新自訂語音包": "新規音声パックを作成",
        "建議騎士備妥雨衣": "レインウェアの準備をおすすめします",
        "彩蛋與關於": "便利機能・このアプリについて",
        "待機瀏覽地圖時維持螢幕常亮": "待機中も画面を常時点灯",
        "從 .sbak 備份檔一鍵還原": ".sbak バックアップから復元",
        "從「檔案」選擇 .smap 匯入／更新": "ファイルから .smap を読込／更新",
        "從常用收藏加入中途點": "お気に入りから経由地を追加",
        "快速操作": "クイック操作",
        "愛車尋車雷達": "愛車探索レーダー",
        "感測器與螢幕省電策略": "センサー・画面省電力",
        "我的自訂語音包": "マイ音声パック",
        "打包 .svoice": ".svoice 書出",
        "找不到符合目前車種條件的路線，請切換車種或路線選項。": "選択中の車種条件に合うルートが見つかりません。車種や条件を変更してください。",
        "找車雷達與停車定位": "駐車メモ＆愛車レーダー",
        "抵達目的地": "目的地に到着",
        "拖曳地圖 8 秒後自動回正車標": "地図操作8秒後に自車位置へ自動復帰",
        "提示：設定虛擬起點後關閉面板，即可直接搜尋目的地、長按地圖規劃路線、啟動模擬導航或測試巡航測速。再次長按主畫面「設定鍵」即可立即退出並回到真實 GPS 定位點。": "ヒント：仮想出発地を設定してパネルを閉じると、検索・ルート作成・シミュレーションが可能です。設定ボタン再長押しで実GPSに戻ります。",
        "提示：點擊設定中心底部的版本資訊 5 次亦可隨時叫出本彩蛋秘笈。": "ヒント：設定画面下部のバージョン情報を5回タップしてもこの画面を開けます。",
        "提醒距離一律依車速動態公式自動計算（350m–900m，區間起點 500m–1000m）。": "警告距離は車速に応じて自動計算されます（一般350m–900m、区間開始500m–1000m）。",
        "搜尋": "検索",
        "搜尋並選取過的地點會自動儲存在「最近搜尋紀錄」中。": "検索して選択した地点は自動で履歴に保存されます。",
        "搜尋地址、門牌或直接貼上 Google 地圖連結": "住所検索または Google マップURLを貼付",
        "搜尋地址或地標加入中途點（如：中油、星巴克）": "住所や店舗を検索して経由地に追加",
        "搜尋地址／地標設為虛擬起點": "住所・施設を検索して仮想出発地に設定",
        "搜尋地標、店名或直接貼上 Google 地圖連結": "スポット検索または Google マップURLを貼付",
        "搜尋引擎": "検索モード",
        "搜尋目的地": "目的地を検索",
        "搜尋目的地並點選「收藏」，即可歸類至自訂資料夾並重新命名。": "目的地を検索して「保存」を押すと、フォルダ分けや名前変更ができます。",
        "播報語音語言": "案内音声言語",
        "播放中": "再生中",
        "擋風玻璃抬頭投影、找車雷達、道路救援大字卡": "HUD鏡像投影、駐車レーダー、緊急位置カード",
        "擋風玻璃鏡像投影中（平放儀表板）": "フロントガラス鏡像投影中（ダッシュボード平置き）",
        "支援 Google 地圖分享短網址、座標或 LINE 位置連結。": "Google マップ共有URL、緯度経度、LINE位置リンクに対応。",
        "收合": "閉じる",
        "收合面板": "閉じる",
        "收藏": "保存",
        "收藏並命名地點": "お気に入り登録",
        "收藏並命名此地點": "この地点をお気に入り登録",
        "收藏目前位置": "現在地を保存",
        "收藏資料夾": "保存フォルダ",
        "改名": "名前変更",
        "效能與省電細部設定": "パフォーマンス・省電力設定",
        "效能與省電設定": "パフォーマンス・省電力",
        "救護": "救急",
        "新增收藏資料夾": "新規フォルダを作成",
        "新增語音包": "新規パック",
        "新增資料夾": "新規フォルダ",
        "時間倍速": "再生倍速",
        "智慧自動判別": "自動判定",
        "最後播報紀錄": "直近の音声案内",
        "最終目的地": "最終目的地",
        "最近搜尋紀錄": "最近の検索履歴",
        "最高時速": "最高速度",
        "未錄製（預設由系統 TTS 唸出）": "未録音（標準TTSで再生）",
        "本趟行程未經過固定測速或區間測速門檻。": "この走行ではオービスを通過していません。",
        "東 90°": "東 90°",
        "模擬": "模擬",
        "模擬 1x": "模擬 1x",
        "模擬導航倍速": "模擬倍速",
        "模擬導航時間倍速": "シミュレーション時間倍速",
        "模擬導航自訂車速": "シミュレーション速度を指定",
        "模擬目標車速": "シミュレーション目標速度",
        "模擬車速 (km/h)": "模擬速度 (km/h)",
        "檢索類別": "検索種別",
        "歡迎使用 Shiori": "Shiori へようこそ",
        "歡迎使用 Shiori OSM": "Shiori OSM へようこそ",
        "OpenStreetMap 台灣強化路網 × Overture 3D 建築 × 零偏移三車種離線導航": "OpenStreetMap 台湾強化道路網 × Overture 3D建物 × 高精度3車種オフラインナビ",
        "全台離線 3D 地圖與完整地址地標": "台湾全域オフライン3D地図＆住所・スポット検索",
        "請在地圖上長按任意位置以設定虛擬起點": "地図を長押しして仮想出発地を設定してください",
        "已退出開發者調試，回到真實定位點": "開発者デバッグを終了し、実GPSに戻りました",
        "無法解析座標或連結，請輸入如 25.0339, 121.5644": "座標またはリンクを解析できません（例：25.0339, 121.5644）",
        "正北": "北上",
        "正午強光高對比模式 (加粗邊框與字體)": "直射日光ハイコントラストモード",
        "正在以零拷貝 mmap 掛載圖資...": "オフライン地図を高速マウント中...",
        "正在掛載本機圖資...": "オフライン地図を読み込み中...",
        "正在搜尋離線圖資...": "オフライン地図を検索中...",
        "正在背景執行 -16 LUFS 響度平衡與防破音處理...": "-16 LUFS 音量正規化とリミッター処理中...",
        "正在背景打包／還原 SwiftData 與軌跡備份...": "バックアップを書き出し／復元中...",
        "正在載入 1Hz 軌跡與組裝 GPX 檔案...": "1Hz軌跡を読み込み・GPX生成中...",
        "正在載入周邊高公局即時 CCTV 監視器...": "周辺の高速道路ライブCCTVを取得中...",
        "正在載入離線地圖...": "オフライン地図を読み込み中...",
        "此路段無平行高架或快慢車道可切換": "この区間には切替可能な高架・側道がありません",
        "步驟": "行程",
        "歷史軌跡速度熱圖、測速通過紀錄與 GPX 匯出": "速度ヒートマップ、オービス通過ログ、GPX書き出し",
        "歸類至資料夾": "フォルダ分類",
        "歸類資料夾": "フォルダ選択",
        "汽車・大型重機・白牌機車專屬路權": "車・大型バイク・原付二輪の通行区分に対応",
        "沉浸無干擾自動隱藏介面": "運転中UI自動フェードアウト",
        "沿途快捷搜尋": "ルート沿いクイック検索",
        "清除全部": "すべて消去",
        "測速・科技執法詳情": "オービス・取締り詳細",
        "測速執法": "取締り点",
        "測速照相、科技執法、區間測速、複雜路口實景圖": "オービス、AI取締り、区間速度、分岐イラスト表示",
        "測速與導航提示": "警告・ルート設定",
        "測速與導航提示設定": "オービス・ルート案内設定",
        "測速通過": "通過オービス",
        "滾動切換行駛車道": "走行レイヤーを切替",
        "無匹配": "なし",
        "無法從此連結解析座標，請確認網路連線正常並貼上完整的 Google 地圖連結或座標。": "座標を解析できませんでした。通信状況とURLを確認してください。",
        "無法載入 CCTV 清單": "CCTVリストを読み込めません",
        "無觸控 7 秒自動隱藏非必要介面按鈕": "7秒無操作でサブボタンを自動非表示",
        "爆胎、拋錨或報案時一秒顯示國道里程（如國道1號 南下 24.5K）或精準門牌＋WGS84 座標，支援一鍵複製、重播語音與直撥 1968／110。": "故障や事故時に高速キロポストや正確な住所・WGS84座標を大きく表示。コピー・音声再生・緊急発信に対応。",
        "玻璃折射色調 (Glass Tint)": "ガラス色調 (Glass Tint)",
        "產生完整本機備份檔 (.sbak)": "フルバックアップを作成 (.sbak)",
        "目前位置": "現在地",
        "目前區間測速即時統計": "区間速度取締りライブ計測",
        "目前為「自動依道路速限」模式（市區約 48 km/h、高架／快速約 85 km/h）。開啟後可自由設定 10–140 km/h 實測測速與超速提醒。": "現在は道路制限速度自動モード（市街地約48km/h・高速約85km/h）。オンにすると10–140km/hで自由にテストできます。",
        "目前虛擬起點": "現在の仮想出発地",
        "目前行進方位": "進行方位",
        "目的地": "目的地",
        "相符地標": "一致するスポット",
        "科技執法與闖紅燈提醒": "AI自動取締り・信号無視カメラ警告",
        "移動至其他資料夾": "別フォルダへ移動",
        "移動至資料夾": "フォルダへ移動",
        "立即標記目前位置為停車點": "現在地を駐車位置として記録",
        "立即試用": "今すぐ試す",
        "立即開啟": "開く",
        "等紅綠燈或車輛停妥（< 1.5 km/h）時自動降低地圖更新頻率，行駛立即恢復。": "停車中（1.5km/h未満）は描画頻度を下げ、発進すると即座に復帰します。",
        "算路結合離線歷史路況": "オフライン渋滞予測をルートに反映",
        "篩選國道、快速道路或交流道名稱": "高速道路・IC名で絞り込み",
        "精準位置大字回報卡": "緊急位置レスキューカード",
        "精準位置救援卡": "緊急位置カード",
        "精準車道測速與科技執法預警": "進行方向・車線対応オービス＆AI取締り警告",
        "系統預設語音 (TTS)": "標準システム音声 (TTS)",
        "純巡航電子狗守護行程": "クルーズ・オービス監視走行",
        "純黑夜間大字模式（未鏡像）": "純黒ナイト大文字モード（通常表示）",
        "結合離線路況": "渋滞考慮",
        "結束": "終了",
        "結束抬頭投影": "HUDを終了",
        "經過測速桿瞬間時速明細（Virtual Gate 線性內插）": "オービス通過時の瞬間速度ログ（Virtual Gate）",
        "編輯收藏名稱": "お気に入り名を編集",
        "總里程": "総距離",
        "繼續行駛": "直進",
        "自動依道路速限": "道路速限に自動追従",
        "自動區分快慢車道、高架平面與兩段式待轉，並支援禁轉時段規則。": "本線／側道・高架／一般道・二段階左折や時間帯右左折禁止に対応。",
        "自由起點定位（所有導航／巡航／搜尋功能皆以起點執行）": "仮想出発地（全ナビ・検索の基準点になります）",
        "自訂地點名稱（原始地址保留不變）": "カスタム名（元の住所は保持されます）",
        "自訂收藏名稱（原始地址保留不變）": "カスタム名（元の住所は保持されます）",
        "虛擬方向、車速與自由巡航": "仮想方位・速度・シミュレーション",
        "虛擬車速": "仮想速度",
        "行程測速戰報": "走行・オービスレポート",
        "行程紀錄與介面外觀": "走行履歴・外観・パフォーマンス",
        "行駛中自動收起右側工具列與非必要按鈕，只保留導航指向、速限測速與精簡 ETA，輕點地圖即可優雅展開。": "走行中はサイドボタンを自動で収納し、案内・速度・残り時間だけをすっきり表示。地図タップで再展開します。",
        "裝置進入嚴重／過熱狀態時階梯降低幀率、IMU 頻率與 3D 建築負荷，避免發燙。": "端末が高温になるとFPS・IMU頻度・3D描画を段階的に抑え、発熱を防ぎます。",
        "複製停車位置給同行親友": "駐車位置をコピーして共有",
        "西 270°": "西 270°",
        "解析 Google 地圖連結／座標並規劃路線": "Google マップURL／座標を解析してルート検索",
        "解析導航": "解析する",
        "記住停車座標、門牌與地下室柱號（如 B2 C區 18 號），提供即時箭頭方位雷達、停車計時與導航回愛車。": "駐車座標・住所・地下柱番号を保存し、コンパス矢印レーダーや経過時間、愛車へのナビを提供します。",
        "記錄目前愛車位置、路段門牌與地下室柱號，離開逛街後可隨時開啟指北雷達找車或一鍵導航返回。": "現在の駐車位置・住所・階数や柱番号を保存し、後でレーダー探索やワンタップ案内で戻れます。",
        "設定": "設定",
        "設定中心": "設定",
        "試聽預設 TTS": "標準TTS試聴",
        "語言設定": "言語設定",
        "語音包名稱（如：專屬導航語音）": "パック名（例：ずんだもんナビ）",
        "語音包與播報設定": "音声パック＆案内スタジオ",
        "語音播報已靜音": "音声案内はミュート中",
        "語音播報音量": "音声案内ボリューム",
        "語音狀態機": "音声状態マシン",
        "語音設定與自訂語音包": "音声案内＆カスタム音声パック",
        "語音語言": "音声言語",
        "語音響度增強（數位增益＋防破音）": "音量ブースト（デジタル増幅＋リミッター）",
        "調色盤、手套模式與強光高對比": "カラー設定、グローブモード、直射日光対策",
        "貼上 Google Maps／LINE 連結": "Google マップ／LINE リンクを貼付",
        "貼上地圖連結搜尋": "地図リンクを貼付",
        "資料夾": "フォルダ",
        "資料夾名稱（如：美食、車聚點、客戶）": "フォルダ名（例：グルメ、ツーリング）",
        "超速提醒寬限值": "速度超過アラート猶予",
        "超速紅底警示與減速提醒": "速度超過の赤警告＆連続ビープ音",
        "超速與複雜路口輔助": "速度超過・分岐イラスト補助",
        "路況": "CCTV",
        "路況順暢": "順調",
        "路網匹配 Link": "マッチ済みリンク",
        "路線偏好選項": "ルート条件",
        "路線紀錄與黑盒子": "走行履歴・ブラックボックス",
        "路線紀錄（行車黑盒子）": "走行履歴（ブラックボックス）",
        "路線預覽": "ルート確認",
        "車頭": "進行方向",
        "車頭方位角": "車両方位角",
        "輸入 lat, lon 或貼上 Google Maps 連結": "緯度, 経度 または Google マップURLを入力",
        "輸入地址或地標（如：台北車站、信義路五段7號）": "台湾の住所やランドマークを検索",
        "輸入自訂名稱": "カスタム名を入力",
        "輸入自訂名稱（如：家、公司、車行）": "カスタム名を入力（例：自宅、職場）",
        "輸入門牌地址開始搜尋": "住所・スポットを入力して検索",
        "轉右後方": "右後方へ曲がる",
        "轉左後方": "左後方へ曲がる",
        "辨識行駛方向與車道，整合固定測速、區間測速與科技執法提醒。": "進行方向・車線を判別し、固定・区間・AI取締りを的確に通知。",
        "返回列表": "一覧へ戻る",
        "返回地圖長按指定新起點": "地図を長押しして出発地を指定",
        "迴轉": "Uターン",
        "退出路線預覽": "ルート確認を終了",
        "退出開發者調試並回到真實 GPS 定位點": "デバッグ終了・実GPSへ復帰",
        "通用本機完整備份 (.sbak — 重簽名免重設)": "フルバックアップ (.sbak)",
        "連線中": "接続中",
        "連線高公局即時影像串流中...": "ライブCCTVストリームに接続中...",
        "進入圓環": "ロータリーに入る",
        "進入隧道": "トンネルに入る",
        "道路 A (如：信義路五段)": "道路 A（例：信義路五段）",
        "道路 B (如：松仁路)": "道路 B（例：松仁路）",
        "道路救援／報案精準位置大字卡": "緊急ロードサービス位置カード",
        "道路與圖層": "道路・レイヤー",
        "避開小巷": "細道回避",
        "避開收費國道": "有料回避",
        "避開收費國道（汽車）": "有料高速道路を回避（車）",
        "避開極窄小巷": "狭い路地を回避",
        "重播語音": "音声を再再生",
        "重新命名收藏地點": "お気に入りの名前を変更",
        "重新命名（保留原地址）": "名前変更（住所を保持）",
        "重新掃描並掛載圖資資料夾": "地図データを再スキャン",
        "重新整理監視器清單": "CCTVリストを更新",
        "重新載入": "再読込",
        "重新連線影像": "再接続",
        "重機國道解鎖": "大型高速解禁",
        "重試連線": "再試行",
        "重選地點": "変更",
        "長按「底部路名／里程列」": "下部「道路名・キロポストバー」を長押し",
        "長按「指北針」或連點三下「底部路名列」": "「コンパス」長押し または 下部バー3回タップ",
        "長按右側「設定齒輪」": "右側の「設定歯車」を長押し",
        "長按地圖設定虛擬起點": "地図長押しで仮想出発地を設定",
        "長按頂部「右側時速數字」": "上部右側の「速度表示」を長押し",
        "開啟複雜道路實景圖片提示": "分岐リアルイラスト案内を表示",
        "開始使用": "はじめる",
        "開始導航": "ナビ開始",
        "開始錄音": "録音",
        "開發者虛擬定位與調試模式": "開発者仮想測位＆デバッグモード",
        "開發者調試模式": "開発者デバッグ",
        "關閉": "閉じる",
        "關閉後可大幅降低 GPU 填充率與發熱，地圖視野也更清爽。": "オフにするとGPU負荷と発熱を大幅に抑え、見やすい地図になります。",
        "關閉時僅在「導航中」或「行駛移動中」維持常亮；靜止瀏覽地圖將允許系統自動休眠。": "オフの場合、ナビ中・走行中のみ常時点灯し、停車閲覧時は自動スリープします。",
        "附近地標與店家（點擊加入中途點）": "周辺スポット（タップで経由地に追加）",
        "限速": "制限",
        "限高 %.1f m": "高さ制限 %.1f m",
        "隱藏彩蛋與實用快捷": "隠し機能・ショートカット",
        "離線圖資管理": "オフライン地図管理",
        "離線圖資與備份": "オフライン地図＆バックアップ",
        "離線圖資與本機備份": "オフライン地図＆.sbak 復元",
        "離線圖資與資料管理": "オフライン地図＆バックアップ",
        "離線地標": "オフライン施設",
        "離線路況廊道": "渋滞予測区間",
        "零網路也能秒速搜尋台灣門牌地址、交叉路口與常用收藏資料夾。": "圏外でも台湾の住所・交差点・お気に入りを瞬時に検索。",
        "靜止時自動降為 30 FPS": "停車時に自動で30 FPSへ低減",
        "靜默預檢剪貼簿 Google Maps / LINE 連結": "クリップボードの地図リンクを自動検出",
        "靠右上匝道": "右方向からランプへ",
        "靠右行駛": "右方向へ進む",
        "靠左上匝道": "左方向からランプへ",
        "靠左行駛": "左方向へ進む",
        "預覽路線": "ルート確認",
        "預設收藏": "デフォルト",
        "預設路徑規劃偏好": "デフォルトのルート条件",
        "顯示 3D 立體建築物": "3D建物を表示",
        "顯示離線歷史路況熱圖（僅標示車多／壅塞）": "オフライン渋滞レイヤー表示（混雑区間のみ）",
        "騎士手套大按鈕模式 (放大觸控區)": "グローブ向け大型ボタンモード",
        "騎士與環境智慧輔助": "ライダー・画面スマート補助",
        "高架": "高架",
        "高溫發熱時自動降幀與省電保護": "発熱時の自動フレーム制限・省電力保護",
        "點位座標": "座標",
        "點擊結束錄音": "録音停止",
        "點擊預設組會批次填入上方各選項，您隨時可再個別調整任意單一項目。": "プリセットを選ぶと上の項目を一括設定します。後から個別変更も可能です。",
        "點此立即解析目標位置": "タップして目的地を解析",
        "（目前）": "（現在）",
        // New Req #76 Easter Egg / VOICEVOX UI Strings
        "彩蛋語音（ずんだもん口調／VOICEVOX 音檔）": "イースターエッグ音声（ずんだもん／VOICEVOX）",
        "複製台詞": "台詞コピー",
        "已複製台詞，可直接貼入 VOICEVOX 產生音檔！": "台詞をコピーしました！VOICEVOXに貼り付けて音声作成できます",
        "提示：點擊「複製台詞」貼入 VOICEVOX 產生ずんだもん WAV 檔後，點「匯入音檔」即可立即替換本句！": "ヒント：「台詞コピー」でVOICEVOXに貼り付けてずんだもんWAVを作成し、「音声読込」で即適用できます！",
        // T-20270102-09: Refactored Settings Hub & Info Popover Labels
        "導航與路線": "ナビ・ルート",
        "愛車與車種": "車種・愛車",
        "路線與警示": "ルート・警告",
        "語音與音訊": "音声・オーディオ",
        "語音與音量": "音声・音量",
        "音樂控制": "音楽コントロール",
        "地圖與顯示": "地図・表示",
        "外觀與顯示": "外観・表示",
        "圖資與資料": "地図・データ",
        "離線圖資與憑證": "オフライン地図",
        "行程紀錄": "走行履歴",
        "備份與還原": "バックアップ・復元",
        "系統與關於": "システム・情報",
        "實用工具": "便利ツール",
        "檢查更新": "アップデート",
        "關於 Shiori": "Shiori について",
        "3D 路口引導": "3D 交差点ガイド",
        "顯示 3D 路口引導": "3D 交差点ガイド",
        "隧道車道速差": "トンネル車線速度",
        "說明": "説明"
    ]
}

public extension SHVehicleMode {
    func localizedName(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese: return displayName
        case .english:
            switch self {
            case .car: return "Car"
            case .bigBike: return "Big Bike"
            case .scooter: return "Scooter"
            }
        case .japanese:
            switch self {
            case .car: return "車"
            case .bigBike: return "大型バイク"
            case .scooter: return "原付・二輪"
            }
        }
    }
}

public extension SHThemePreset {
    func localizedName(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese: return rawValue
        case .english:
            switch self {
            case .glacierWhite: return "Glacier White"
            case .obsidianDark: return "Obsidian Dark"
            case .auroraCyan: return "Aurora Cyan"
            case .racingOrange: return "Racing Orange"
            case .cyberViolet: return "Cyber Violet"
            case .custom: return "Custom Palette"
            }
        case .japanese:
            switch self {
            case .glacierWhite: return "グレイシャーホワイト"
            case .obsidianDark: return "オブシディアンダーク"
            case .auroraCyan: return "オーロラシアン"
            case .racingOrange: return "レーシングオレンジ"
            case .cyberViolet: return "サイバーバイオレット"
            case .custom: return "カスタムパレット"
            }
        }
    }
}

public extension SHPerformanceMode {
    func localizedName(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese: return rawValue
        case .english:
            switch self {
            case .powerSaver: return "Power Saver"
            case .balanced: return "Balanced"
            case .highRefresh: return "High FPS"
            }
        case .japanese:
            switch self {
            case .powerSaver: return "省電力"
            case .balanced: return "バランス"
            case .highRefresh: return "高FPS"
            }
        }
    }
}

public extension SHVoiceCategory {
    func localizedName(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese: return rawValue
        case .english:
            switch self {
            case .distance: return "Distances"
            case .turnAndLane: return "Turns & Lanes"
            case .rampAndTunnel: return "Ramps & Roundabouts"
            case .speedAndCamera: return "Cameras & Speed"
            case .sessionStatus: return "Route & Session"
            case .easterEgg: return "Easter Eggs"
            }
        case .japanese:
            switch self {
            case .distance: return "距離案内"
            case .turnAndLane: return "右左折・車線"
            case .rampAndTunnel: return "ランプ・高架"
            case .speedAndCamera: return "オービス・取締"
            case .sessionStatus: return "ルート・状態"
            case .easterEgg: return "おまけ音声"
            }
        }
    }
}

public extension SHRoadLayerLock {
    func localizedBadge(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese: return displayBadge
        case .english:
            switch self {
            case .automatic: return "Auto"
            case .elevatedOnly: return "Elevated Lock"
            case .surfaceOnly: return "Surface Lock"
            case .fastLaneOnly: return "Fast Lane Lock"
            case .slowLaneOnly: return "Slow Lane Lock"
            }
        case .japanese:
            switch self {
            case .automatic: return "自動"
            case .elevatedOnly: return "高架固定"
            case .surfaceOnly: return "一般道固定"
            case .fastLaneOnly: return "本線固定"
            case .slowLaneOnly: return "側道固定"
            }
        }
    }
}

public extension SHSpeedCameraAlert {
    func localizedTypeLabel(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese: return typeLabel
        case .english:
            switch cameraType {
            case .sectionEnd: return "Zone End"
            case .sectionStart: return "Avg Speed"
            case .redLightSpeed: return "Red Light + Speed"
            case .redLight: return "Red Light Cam"
            case .aiEnforcement:
                if enforcementTagCount == 1 && !enforcementLabel.isEmpty {
                    return SHAppLocalizer.techViolation(enforcementLabel, lang: .english)
                }
                return enforcementTagCount >= 2 ? "Multi Tech Cam" : "AI Enforcement"
            case .mobileSpeed: return "Mobile Trap"
            case .fixedSpeed: return speedLimitKmh > 0 ? "Speed Camera" : "AI Enforcement"
            }
        case .japanese:
            switch cameraType {
            case .sectionEnd: return "区間終点"
            case .sectionStart: return "区間取締"
            case .redLightSpeed: return "信号・速度"
            case .redLight: return "信号監視"
            case .aiEnforcement:
                if enforcementTagCount == 1 && !enforcementLabel.isEmpty {
                    return SHAppLocalizer.techViolation(enforcementLabel, lang: .japanese)
                }
                return enforcementTagCount >= 2 ? "複合AI取締" : "AI取締り"
            case .mobileSpeed: return "移動オービス"
            case .fixedSpeed: return speedLimitKmh > 0 ? "固定オービス" : "AI取締り"
            }
        }
    }
}

public extension SHEnforcementDetailItem {
    func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese: return title
        case .english:
            switch cameraType {
            case .sectionEnd: return "Average Speed Zone End"
            case .sectionStart: return "Average Speed Zone"
            case .redLightSpeed: return "Red Light & Speed Camera"
            case .redLight: return "Red Light Camera"
            case .aiEnforcement:
                if enforcementTagCount == 1 && !enforcementLabel.isEmpty {
                    return "AI Enforcement: \(SHAppLocalizer.techViolation(enforcementLabel, lang: .english))"
                }
                return enforcementTagCount >= 2 ? "Multi-Violation AI Enforcement" : "AI Automated Enforcement"
            case .mobileSpeed: return "Frequent Mobile Speed Trap"
            case .fixedSpeed: return speedLimitKmh > 0 ? "Fixed Speed Camera" : "AI Automated Enforcement"
            }
        case .japanese:
            switch cameraType {
            case .sectionEnd: return "区間速度取締り（終点）"
            case .sectionStart: return "区間速度取締り"
            case .redLightSpeed: return "信号無視・速度取締機"
            case .redLight: return "信号無視取締機"
            case .aiEnforcement:
                if enforcementTagCount == 1 && !enforcementLabel.isEmpty {
                    return "AI取締り：\(SHAppLocalizer.techViolation(enforcementLabel, lang: .japanese))"
                }
                return enforcementTagCount >= 2 ? "複合AI自動取締り" : "AI自動取締り"
            case .mobileSpeed: return "移動式オービス多発地点"
            case .fixedSpeed: return speedLimitKmh > 0 ? "固定式オービス" : "AI自動取締り"
            }
        }
    }

    func localizedDescription(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese: return descriptionText
        case .english:
            switch cameraType {
            case .sectionStart, .sectionEnd:
                if sectionLengthMeters > 0 {
                    return "Measures average speed across a \(sectionLengthMeters) m corridor. Keep average speed within the posted limit."
                }
                return "Average speed enforcement corridor. Maintain steady speed within the posted limit."
            case .redLightSpeed:
                return "Monitors both red-light running and overspeeding at this intersection."
            case .redLight:
                return "Monitors red-light violations and stop-line crossings at this intersection."
            case .aiEnforcement:
                if !enforcementItems.isEmpty {
                    let translated = enforcementItems.map { SHAppLocalizer.techViolation($0, lang: .english) }.joined(separator: ", ")
                    return "AI camera actively enforces: \(translated)."
                }
                return "Automated AI enforcement camera monitoring traffic violations."
            case .mobileSpeed:
                return "Frequent mobile police speed enforcement zone. Watch your speed."
            case .fixedSpeed:
                return speedLimitKmh > 0
                    ? "Fixed speed enforcement camera with a posted speed limit of \(speedLimitKmh) km/h."
                    : "Automated traffic enforcement monitoring point."
            }
        case .japanese:
            switch cameraType {
            case .sectionStart, .sectionEnd:
                if sectionLengthMeters > 0 {
                    return "全長 \(sectionLengthMeters) m の区間平均速度を計測します。制限速度内での走行を心がけてください。"
                }
                return "区間平均速度の取締りエリアです。制限速度内で安全に走行してください。"
            case .redLightSpeed:
                return "この交差点では信号無視と速度超過の両方を監視しています。"
            case .redLight:
                return "この交差点では信号無視や停止線超過を監視しています。"
            case .aiEnforcement:
                if !enforcementItems.isEmpty {
                    let translated = enforcementItems.map { SHAppLocalizer.techViolation($0, lang: .japanese) }.joined(separator: "・")
                    return "AIカメラによる自動取締り項目：\(translated)。"
                }
                return "AIカメラによる交通違反の自動取締り地点です。"
            case .mobileSpeed:
                return "警察による移動式オービス・速度取締りが頻繁に行われる区間です。"
            case .fixedSpeed:
                return speedLimitKmh > 0
                    ? "制限速度 \(speedLimitKmh) km/h の固定式速度取締機（オービス）です。"
                    : "交通違反の自動監視ポイントです。"
            }
        }
    }
}

public extension SHMapModuleDelta {
    func localizedDisplayName(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese:
            return displayNameZh
        case .english:
            switch fileName {
            case "basemap.pmtiles": return "Vector Basemap (basemap.pmtiles)"
            case "routing.snet": return "Routing Network (routing.snet)"
            case "search.sqlite": return "Addresses & POIs (search.sqlite)"
            case "alerts.sqlite": return "Cameras & Traffic (alerts.sqlite)"
            case "junctions.spack": return "Junction Views (junctions.spack)"
            default: return fileName
            }
        case .japanese:
            switch fileName {
            case "basemap.pmtiles": return "ベクター地図 (basemap.pmtiles)"
            case "routing.snet": return "ルート道路網 (routing.snet)"
            case "search.sqlite": return "住所・スポットDB (search.sqlite)"
            case "alerts.sqlite": return "取締り・渋滞DB (alerts.sqlite)"
            case "junctions.spack": return "交差点イラスト (junctions.spack)"
            default: return fileName
            }
        }
    }

    func localizedModeBadge(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese:
            return modeBadgeZh
        case .english:
            switch transferMode {
            case .pmtilesOverlay: return "Tile Delta"
            case .blockPatch: return "Block Patch"
            case .gzip: return "Gzip"
            case .full: return "Full"
            }
        case .japanese:
            switch transferMode {
            case .pmtilesOverlay: return "タイル差分"
            case .blockPatch: return "ブロック差分"
            case .gzip: return "圧縮転送"
            case .full: return "完全版"
            }
        }
    }
}
