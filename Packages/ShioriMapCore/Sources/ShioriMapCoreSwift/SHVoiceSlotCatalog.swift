import Foundation

/// Independent Navigation Voice Language (configurable separately from UI language).
public enum SHVoiceLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case traditionalChinese = "zh-TW"
    case english = "en-US"
    case japanese = "ja-JP"

    public var id: String { rawValue }

    public var bcp47Code: String { rawValue }

    public var nativeLabel: String {
        switch self {
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        case .japanese: return "日本語"
        }
    }
}

/// Categories for the Custom Voice Pack Studio (`VoicePackKit`).
/// Default voice uses native zh-TW, en-US, or ja-JP TTS for every slot; once the user records or imports an audio file
/// (such as custom recordings or VOICEVOX clips) for a slot, `AudioPromptManager` seamlessly plays the custom clip instead.
public enum SHVoiceCategory: String, Sendable, CaseIterable, Codable {
    case distance = "距離播報"
    case turnAndLane = "轉彎與車道指引"
    case rampAndTunnel = "高架、匝道與圓環"
    case speedAndCamera = "測速與執法警示"
    case sessionStatus = "路線狀態與行程事件"
    case easterEgg = "彩蛋語音"
}

public struct SHVoiceSlot: Identifiable, Sendable, Codable, Hashable {
    public let id: UInt32               // Stable semantic slot ID
    public let slotNumber: Int          // 1...N human-friendly index
    public let category: SHVoiceCategory
    public let title: String            // Short label shown in studio list (zh-TW)
    public let teleprompterLine: String // Default zh-TW TTS script & recording teleprompter prompt

    public func teleprompterLine(for language: SHVoiceLanguage) -> String {
        switch language {
        case .traditionalChinese:
            return teleprompterLine
        case .english:
            let en = SHVoiceSlotCatalog.defaultText(for: id, language: .english)
            return en.isEmpty ? teleprompterLine : en
        case .japanese:
            let ja = SHVoiceSlotCatalog.defaultText(for: id, language: .japanese)
            return ja.isEmpty ? teleprompterLine : ja
        }
    }
}

/// Atomic voice token combining an optional customizable `slotID` with its canonical default TTS text.
public struct SHVoiceToken: Sendable, Equatable {
    public let slotID: UInt32?
    public let text: String
    /// When merging consecutive default-TTS tokens into one natural sentence, controls whether a pause comma follows.
    public let pauseAfter: Bool

    public init(slotID: UInt32? = nil, text: String, pauseAfter: Bool = false) {
        self.slotID = slotID
        self.text = text
        self.pauseAfter = pauseAfter
    }
}

public enum SHVoiceSlotCatalog {
    /// Complete 137-slot customizable voice catalog covering the Navigation Voice Guidance State Machine,
    /// speed/section cameras, AI tech enforcement items, and session lifecycle events.
    public static let allSlots: [SHVoiceSlot] = [
        // 1. 距離播報（0–900 公尺、1–20 公里，共 32 句，P3 預告與 P4 動作後共用）
        .init(id: 300050, slotNumber: 1,   category: .distance, title: "50 公尺後（0–74m）",      teleprompterLine: "50 公尺後"),
        .init(id: 300210, slotNumber: 2,   category: .distance, title: "100 公尺後",             teleprompterLine: "100 公尺後"),
        .init(id: 300215, slotNumber: 3,   category: .distance, title: "150 公尺後",             teleprompterLine: "150 公尺後"),
        .init(id: 300220, slotNumber: 4,   category: .distance, title: "200 公尺後",             teleprompterLine: "200 公尺後"),
        .init(id: 300300, slotNumber: 5,   category: .distance, title: "300 公尺後",             teleprompterLine: "300 公尺後"),
        .init(id: 300400, slotNumber: 6,   category: .distance, title: "400 公尺後",             teleprompterLine: "400 公尺後"),
        .init(id: 300500, slotNumber: 7,   category: .distance, title: "500 公尺後",             teleprompterLine: "500 公尺後"),
        .init(id: 300600, slotNumber: 8,   category: .distance, title: "600 公尺後",             teleprompterLine: "600 公尺後"),
        .init(id: 300700, slotNumber: 9,   category: .distance, title: "700 公尺後",             teleprompterLine: "700 公尺後"),
        .init(id: 300800, slotNumber: 10,  category: .distance, title: "800 公尺後",             teleprompterLine: "800 公尺後"),
        .init(id: 300900, slotNumber: 11,  category: .distance, title: "900 公尺後",             teleprompterLine: "900 公尺後"),
        .init(id: 301000, slotNumber: 12,  category: .distance, title: "1 公里後",               teleprompterLine: "1 公里後"),
        .init(id: 301500, slotNumber: 13,  category: .distance, title: "1.5 公里後",             teleprompterLine: "1.5 公里後"),
        .init(id: 302000, slotNumber: 14,  category: .distance, title: "2 公里後",               teleprompterLine: "2 公里後"),
        .init(id: 303000, slotNumber: 15,  category: .distance, title: "3 公里後",               teleprompterLine: "3 公里後"),
        .init(id: 304000, slotNumber: 16,  category: .distance, title: "4 公里後",               teleprompterLine: "4 公里後"),
        .init(id: 305000, slotNumber: 17,  category: .distance, title: "5 公里後",               teleprompterLine: "5 公里後"),
        .init(id: 306000, slotNumber: 18,  category: .distance, title: "6 公里後",               teleprompterLine: "6 公里後"),
        .init(id: 307000, slotNumber: 19,  category: .distance, title: "7 公里後",               teleprompterLine: "7 公里後"),
        .init(id: 308000, slotNumber: 20,  category: .distance, title: "8 公里後",               teleprompterLine: "8 公里後"),
        .init(id: 309000, slotNumber: 21,  category: .distance, title: "9 公里後",               teleprompterLine: "9 公里後"),
        .init(id: 310000, slotNumber: 22,  category: .distance, title: "10 公里後",              teleprompterLine: "10 公里後"),
        .init(id: 311000, slotNumber: 23,  category: .distance, title: "11 公里後",              teleprompterLine: "11 公里後"),
        .init(id: 312000, slotNumber: 24,  category: .distance, title: "12 公里後",              teleprompterLine: "12 公里後"),
        .init(id: 313000, slotNumber: 25,  category: .distance, title: "13 公里後",              teleprompterLine: "13 公里後"),
        .init(id: 314000, slotNumber: 26,  category: .distance, title: "14 公里後",              teleprompterLine: "14 公里後"),
        .init(id: 315000, slotNumber: 27,  category: .distance, title: "15 公里後",              teleprompterLine: "15 公里後"),
        .init(id: 316000, slotNumber: 28,  category: .distance, title: "16 公里後",              teleprompterLine: "16 公里後"),
        .init(id: 317000, slotNumber: 29,  category: .distance, title: "17 公里後",              teleprompterLine: "17 公里後"),
        .init(id: 318000, slotNumber: 30,  category: .distance, title: "18 公里後",              teleprompterLine: "18 公里後"),
        .init(id: 319000, slotNumber: 31,  category: .distance, title: "19 公里後",              teleprompterLine: "19 公里後"),
        .init(id: 320000, slotNumber: 32,  category: .distance, title: "20 公里後",              teleprompterLine: "20 公里後"),

        // 2. 轉彎與車道指引 (24 句)
        .init(id: 800111, slotNumber: 33,  category: .turnAndLane, title: "在紅綠燈（號誌前綴）",    teleprompterLine: "在紅綠燈"),
        .init(id: 800112, slotNumber: 34,  category: .turnAndLane, title: "雙號誌預告前綴",          teleprompterLine: "過下個紅綠燈後，在第二個紅綠燈"),
        .init(id: 800113, slotNumber: 35,  category: .turnAndLane, title: "號誌後下個路口前綴",      teleprompterLine: "過紅綠燈後的下個路口"),
        .init(id: 800114, slotNumber: 36,  category: .turnAndLane, title: "前方路口（無號誌前綴）",  teleprompterLine: "前方路口"),
        .init(id: 800115, slotNumber: 37,  category: .turnAndLane, title: "前方（非路口前綴）",      teleprompterLine: "前方"),
        .init(id: 800116, slotNumber: 38,  category: .turnAndLane, title: "然後（連續動作連接詞）",  teleprompterLine: "然後"),
        .init(id: 800117, slotNumber: 39,  category: .turnAndLane, title: "繼續行駛（動作後前綴）",  teleprompterLine: "繼續行駛"),
        .init(id: 900002, slotNumber: 40,  category: .turnAndLane, title: "左轉",                   teleprompterLine: "左轉"),
        .init(id: 900001, slotNumber: 41,  category: .turnAndLane, title: "右轉",                   teleprompterLine: "右轉"),
        .init(id: 900007, slotNumber: 42,  category: .turnAndLane, title: "微左轉",                 teleprompterLine: "微左轉"),
        .init(id: 900004, slotNumber: 43,  category: .turnAndLane, title: "微右轉",                 teleprompterLine: "微右轉"),
        .init(id: 900009, slotNumber: 44,  category: .turnAndLane, title: "急左轉",                 teleprompterLine: "急左轉"),
        .init(id: 900006, slotNumber: 45,  category: .turnAndLane, title: "急右轉",                 teleprompterLine: "急右轉"),
        .init(id: 400300, slotNumber: 46,  category: .turnAndLane, title: "迴轉",                   teleprompterLine: "迴轉"),
        .init(id: 900050, slotNumber: 47,  category: .turnAndLane, title: "兩段式左轉",              teleprompterLine: "兩段式左轉"),
        .init(id: 900003, slotNumber: 48,  category: .turnAndLane, title: "繼續行駛",               teleprompterLine: "繼續行駛"),
        .init(id: 400200, slotNumber: 49,  category: .turnAndLane, title: "請行駛左側車道",          teleprompterLine: "請行駛左側車道"),
        .init(id: 400100, slotNumber: 50,  category: .turnAndLane, title: "請行駛右側車道",          teleprompterLine: "請行駛右側車道"),
        .init(id: 800201, slotNumber: 51,  category: .turnAndLane, title: "請行駛最左側車道",        teleprompterLine: "請行駛最左側車道"),
        .init(id: 800202, slotNumber: 52,  category: .turnAndLane, title: "請行駛左側兩車道",        teleprompterLine: "請行駛左側兩車道"),
        .init(id: 800203, slotNumber: 53,  category: .turnAndLane, title: "請行駛最右側車道",        teleprompterLine: "請行駛最右側車道"),
        .init(id: 800204, slotNumber: 54,  category: .turnAndLane, title: "請行駛右側兩車道",        teleprompterLine: "請行駛右側兩車道"),
        .init(id: 800205, slotNumber: 55,  category: .turnAndLane, title: "請行駛中間車道",          teleprompterLine: "請行駛中間車道"),
        .init(id: 800206, slotNumber: 56,  category: .turnAndLane, title: "請行駛中間兩車道",        teleprompterLine: "請行駛中間兩車道"),

        // 3. 高架、匝道與圓環 (26 句)
        .init(id: 500101, slotNumber: 57,  category: .rampAndTunnel, title: "進入高架道路",          teleprompterLine: "進入高架道路"),
        .init(id: 500511, slotNumber: 58,  category: .rampAndTunnel, title: "靠右上匝道",            teleprompterLine: "靠右上匝道"),
        .init(id: 500522, slotNumber: 59,  category: .rampAndTunnel, title: "靠左上匝道",            teleprompterLine: "靠左上匝道"),
        .init(id: 500526, slotNumber: 60,  category: .rampAndTunnel, title: "右轉上匝道",            teleprompterLine: "右轉上匝道"),
        .init(id: 500525, slotNumber: 61,  category: .rampAndTunnel, title: "左轉上匝道",            teleprompterLine: "左轉上匝道"),
        .init(id: 500502, slotNumber: 62,  category: .rampAndTunnel, title: "出匝道",                teleprompterLine: "靠右出匝道"),
        .init(id: 500503, slotNumber: 63,  category: .rampAndTunnel, title: "進入快速道路",          teleprompterLine: "進入快速道路"),
        .init(id: 500501, slotNumber: 64,  category: .rampAndTunnel, title: "進入高速公路",          teleprompterLine: "進入高速公路"),
        .init(id: 500500, slotNumber: 65,  category: .rampAndTunnel, title: "離開高速公路",          teleprompterLine: "離開高速公路"),
        .init(id: 500540, slotNumber: 66,  category: .rampAndTunnel, title: "離開快速道路",          teleprompterLine: "離開快速道路"),
        .init(id: 500541, slotNumber: 67,  category: .rampAndTunnel, title: "靠左離開快速道路",      teleprompterLine: "靠左離開快速道路"),
        .init(id: 500542, slotNumber: 68,  category: .rampAndTunnel, title: "靠右離開快速道路",      teleprompterLine: "靠右離開快速道路"),
        .init(id: 400201, slotNumber: 69,  category: .rampAndTunnel, title: "靠左行駛（岔路）",      teleprompterLine: "靠左行駛"),
        .init(id: 400101, slotNumber: 70,  category: .rampAndTunnel, title: "靠右行駛（岔路）",      teleprompterLine: "靠右行駛"),
        .init(id: 500504, slotNumber: 71,  category: .rampAndTunnel, title: "進入快車道",            teleprompterLine: "進入快車道"),
        .init(id: 500505, slotNumber: 72,  category: .rampAndTunnel, title: "進入慢車道",            teleprompterLine: "進入慢車道"),
        .init(id: 500300, slotNumber: 73,  category: .rampAndTunnel, title: "進入隧道",              teleprompterLine: "進入隧道"),
        .init(id: 500201, slotNumber: 74,  category: .rampAndTunnel, title: "進入地下道",            teleprompterLine: "進入地下道"),
        .init(id: 200009, slotNumber: 75,  category: .rampAndTunnel, title: "進入圓環",              teleprompterLine: "進入圓環"),
        .init(id: 200010, slotNumber: 76,  category: .rampAndTunnel, title: "請離開圓環",            teleprompterLine: "請離開圓環"),
        .init(id: 200011, slotNumber: 77,  category: .rampAndTunnel, title: "圓環第 1 個出口駛離",    teleprompterLine: "在第 1 個出口駛離"),
        .init(id: 200012, slotNumber: 78,  category: .rampAndTunnel, title: "圓環第 2 個出口駛離",    teleprompterLine: "在第 2 個出口駛離"),
        .init(id: 200013, slotNumber: 79,  category: .rampAndTunnel, title: "圓環第 3 個出口駛離",    teleprompterLine: "在第 3 個出口駛離"),
        .init(id: 200014, slotNumber: 80,  category: .rampAndTunnel, title: "圓環第 4 個出口駛離",    teleprompterLine: "在第 4 個出口駛離"),
        .init(id: 200015, slotNumber: 81,  category: .rampAndTunnel, title: "圓環第 5 個出口駛離",    teleprompterLine: "在第 5 個出口駛離"),
        .init(id: 200016, slotNumber: 82,  category: .rampAndTunnel, title: "圓環第 6 個出口駛離",    teleprompterLine: "在第 6 個出口駛離"),

        // 4. 測速與執法警示 (37 句)
        .init(id: 700800, slotNumber: 83,  category: .speedAndCamera, title: "固定測速照相",         teleprompterLine: "有固定測速照相"),
        .init(id: 700804, slotNumber: 84,  category: .speedAndCamera, title: "區間測速",             teleprompterLine: "有區間測速"),
        .init(id: 700803, slotNumber: 85,  category: .speedAndCamera, title: "闖紅燈兼測速照相",     teleprompterLine: "有闖紅燈兼測速照相"),
        .init(id: 700805, slotNumber: 86,  category: .speedAndCamera, title: "闖紅燈照相",           teleprompterLine: "有闖紅燈照相"),
        .init(id: 700806, slotNumber: 87,  category: .speedAndCamera, title: "科技執法",             teleprompterLine: "有科技執法"),
        .init(id: 700801, slotNumber: 88,  category: .speedAndCamera, title: "員警取締超速",         teleprompterLine: "常有員警取締超速"),
        .init(id: 700050, slotNumber: 89,  category: .speedAndCamera, title: "限速 50 公里",         teleprompterLine: "限速 50 公里"),
        .init(id: 700060, slotNumber: 90,  category: .speedAndCamera, title: "限速 60 公里",         teleprompterLine: "限速 60 公里"),
        .init(id: 700080, slotNumber: 91,  category: .speedAndCamera, title: "限速 80 公里",         teleprompterLine: "限速 80 公里"),
        .init(id: 700006, slotNumber: 92,  category: .speedAndCamera, title: "請放慢速度",           teleprompterLine: "請放慢速度"),
        .init(id: 800401, slotNumber: 93,  category: .speedAndCamera, title: "進入區間測速",         teleprompterLine: "進入區間測速"),
        .init(id: 800402, slotNumber: 94,  category: .speedAndCamera, title: "即將通過區間終點",     teleprompterLine: "前方即將通過區間測速終點"),
        .init(id: 800403, slotNumber: 95,  category: .speedAndCamera, title: "區間測速結束",         teleprompterLine: "區間測速結束"),
        .init(id: 800404, slotNumber: 96,  category: .speedAndCamera, title: "區間超速降速提醒前綴", teleprompterLine: "超速中，建議降速至"),
        .init(id: 800420, slotNumber: 97,  category: .speedAndCamera, title: "建議降速：20 公里",    teleprompterLine: "20 公里"),
        .init(id: 800430, slotNumber: 98,  category: .speedAndCamera, title: "建議降速：30 公里",    teleprompterLine: "30 公里"),
        .init(id: 800440, slotNumber: 99,  category: .speedAndCamera, title: "建議降速：40 公里",    teleprompterLine: "40 公里"),
        .init(id: 800450, slotNumber: 100, category: .speedAndCamera, title: "建議降速：50 公里",    teleprompterLine: "50 公里"),
        .init(id: 800460, slotNumber: 101, category: .speedAndCamera, title: "建議降速：60 公里",    teleprompterLine: "60 公里"),
        .init(id: 800470, slotNumber: 102, category: .speedAndCamera, title: "建議降速：70 公里",    teleprompterLine: "70 公里"),
        .init(id: 800480, slotNumber: 103, category: .speedAndCamera, title: "建議降速：80 公里",    teleprompterLine: "80 公里"),
        .init(id: 800490, slotNumber: 104, category: .speedAndCamera, title: "建議降速：90 公里",    teleprompterLine: "90 公里"),
        .init(id: 800500, slotNumber: 105, category: .speedAndCamera, title: "建議降速：100 公里",   teleprompterLine: "100 公里"),
        .init(id: 800510, slotNumber: 106, category: .speedAndCamera, title: "建議降速：110 公里",   teleprompterLine: "110 公里"),
        .init(id: 700900, slotNumber: 107, category: .speedAndCamera, title: "科技執法：多種複合取締",   teleprompterLine: "有多種科技執法取締"),
        .init(id: 700901, slotNumber: 108, category: .speedAndCamera, title: "科技執法：闖紅燈",         teleprompterLine: "闖紅燈"),
        .init(id: 700902, slotNumber: 109, category: .speedAndCamera, title: "科技執法：未依標誌標線號誌", teleprompterLine: "未依標誌標線號誌行駛"),
        .init(id: 700903, slotNumber: 110, category: .speedAndCamera, title: "科技執法：車輛未禮讓行人",   teleprompterLine: "車輛未禮讓行人"),
        .init(id: 700904, slotNumber: 111, category: .speedAndCamera, title: "科技執法：跨越雙白實線",     teleprompterLine: "跨越雙白實線"),
        .init(id: 700905, slotNumber: 112, category: .speedAndCamera, title: "科技執法：轉彎未依規定",     teleprompterLine: "轉彎未依規定"),
        .init(id: 700906, slotNumber: 113, category: .speedAndCamera, title: "科技執法：機車未兩段式左轉", teleprompterLine: "機車未兩段式左轉"),
        .init(id: 700907, slotNumber: 114, category: .speedAndCamera, title: "科技執法：佔用機車停等區",   teleprompterLine: "佔用機車停等區"),
        .init(id: 700908, slotNumber: 115, category: .speedAndCamera, title: "科技執法：未保持路口淨空",   teleprompterLine: "未保持路口淨空"),
        .init(id: 700909, slotNumber: 116, category: .speedAndCamera, title: "科技執法：違規迴轉",         teleprompterLine: "違規迴轉"),
        .init(id: 700910, slotNumber: 117, category: .speedAndCamera, title: "科技執法：噪音取締",         teleprompterLine: "噪音"),
        .init(id: 700911, slotNumber: 118, category: .speedAndCamera, title: "科技執法：跨越雙黃線",       teleprompterLine: "跨越雙黃線"),
        .init(id: 700912, slotNumber: 119, category: .speedAndCamera, title: "科技執法：跨越槽化線",       teleprompterLine: "跨越槽化線"),

        // 5. 路線狀態與行程事件 (10 句)
        .init(id: 700007, slotNumber: 120, category: .sessionStatus, title: "請小心駕駛",            teleprompterLine: "請小心駕駛"),
        .init(id: 900013, slotNumber: 121, category: .sessionStatus, title: "偏離重新規劃",          teleprompterLine: "偏離行程，重新規劃路線"),
        .init(id: 900018, slotNumber: 122, category: .sessionStatus, title: "已到達中途點",          teleprompterLine: "已到達中途點"),
        .init(id: 800301, slotNumber: 123, category: .sessionStatus, title: "抵達目的地（動作詞）",  teleprompterLine: "抵達目的地"),
        .init(id: 800302, slotNumber: 124, category: .sessionStatus, title: "目的地在左側",          teleprompterLine: "目的地就在您的左側"),
        .init(id: 800303, slotNumber: 125, category: .sessionStatus, title: "目的地在右側",          teleprompterLine: "目的地就在您的右側"),
        .init(id: 800304, slotNumber: 126, category: .sessionStatus, title: "目的地就在前方",        teleprompterLine: "目的地就在前方"),
        .init(id: 900016, slotNumber: 127, category: .sessionStatus, title: "已抵達目的地",          teleprompterLine: "已抵達目的地"),
        .init(id: 900070, slotNumber: 128, category: .sessionStatus, title: "導航模擬開始",          teleprompterLine: "導航模擬開始"),
        .init(id: 900071, slotNumber: 129, category: .sessionStatus, title: "導航模擬結束",          teleprompterLine: "導航模擬結束"),

        // 6. 彩蛋語音（自訂錄音包／VOICEVOX 專用）(8 句)
        .init(id: 990001, slotNumber: 130, category: .easterEgg, title: "彩蛋：啟程元氣應援",      teleprompterLine: "出發囉！祝你行車平安順利！"),
        .init(id: 990002, slotNumber: 131, category: .easterEgg, title: "彩蛋：抵達歡呼慶祝",      teleprompterLine: "順利抵達目的地囉，辛苦了！"),
        .init(id: 990003, slotNumber: 132, category: .easterEgg, title: "彩蛋：安全通過測速",      teleprompterLine: "安全通過測速照相，太棒了！"),
        .init(id: 990004, slotNumber: 133, category: .easterEgg, title: "彩蛋：超速提醒吐槽",      teleprompterLine: "開太快囉，稍微放慢速度吧！"),
        .init(id: 990005, slotNumber: 134, category: .easterEgg, title: "彩蛋：連開一小時休息",    teleprompterLine: "已經連續行駛一小時了，找個地方休息一下吧！"),
        .init(id: 990006, slotNumber: 135, category: .easterEgg, title: "彩蛋：偏航重算打氣",      teleprompterLine: "換條路走嗎？馬上幫你重新規劃！"),
        .init(id: 990007, slotNumber: 136, category: .easterEgg, title: "彩蛋：停車位置記憶",      teleprompterLine: "停車位置已經牢牢記住囉！"),
        .init(id: 990008, slotNumber: 137, category: .easterEgg, title: "彩蛋：目的地下雨提醒",    teleprompterLine: "目的地降雨機率偏高，記得帶傘或雨衣喔！")
    ]

    private static let slotMap: [UInt32: SHVoiceSlot] = Dictionary(uniqueKeysWithValues: allSlots.map { ($0.id, $0) })

    private static let englishTextMap: [UInt32: String] = [
        300050: "In 50 meters",
        300210: "In 100 meters",
        300215: "In 150 meters",
        300220: "In 200 meters",
        300300: "In 300 meters",
        300400: "In 400 meters",
        300500: "In 500 meters",
        300600: "In 600 meters",
        300700: "In 700 meters",
        300800: "In 800 meters",
        300900: "In 900 meters",
        301000: "In 1 kilometer",
        301500: "In 1.5 kilometers",
        302000: "In 2 kilometers",
        303000: "In 3 kilometers",
        304000: "In 4 kilometers",
        305000: "In 5 kilometers",
        306000: "In 6 kilometers",
        307000: "In 7 kilometers",
        308000: "In 8 kilometers",
        309000: "In 9 kilometers",
        310000: "In 10 kilometers",
        311000: "In 11 kilometers",
        312000: "In 12 kilometers",
        313000: "In 13 kilometers",
        314000: "In 14 kilometers",
        315000: "In 15 kilometers",
        316000: "In 16 kilometers",
        317000: "In 17 kilometers",
        318000: "In 18 kilometers",
        319000: "In 19 kilometers",
        320000: "In 20 kilometers",
        800111: "at the traffic light",
        800112: "after the next traffic light, at the second light",
        800113: "at the next intersection after the traffic light",
        800114: "at the intersection ahead",
        800115: "ahead",
        800116: "then",
        800117: "Continue straight,",
        900002: "turn left",
        900001: "turn right",
        900007: "bear left",
        900004: "bear right",
        900009: "make a sharp left",
        900006: "make a sharp right",
        400300: "make a U-turn",
        900050: "make a two-stage left turn",
        900003: "continue straight",
        400200: "Use the left lane",
        400100: "Use the right lane",
        800201: "Use the leftmost lane",
        800202: "Use the left two lanes",
        800203: "Use the rightmost lane",
        800204: "Use the right two lanes",
        800205: "Use the middle lane",
        800206: "Use the middle two lanes",
        500101: "enter the viaduct",
        500511: "keep right onto the ramp",
        500522: "keep left onto the ramp",
        500526: "turn right onto the ramp",
        500525: "turn left onto the ramp",
        500502: "take the exit on the right",
        500503: "enter the expressway",
        500501: "enter the freeway",
        500500: "exit the freeway",
        500518: "keep left to exit the freeway",
        500519: "keep right to exit the freeway",
        500529: "keep left to enter the expressway",
        500530: "keep right to enter the expressway",
        500533: "keep left to enter the freeway",
        500534: "keep right to enter the freeway",
        500540: "exit the expressway",
        500541: "keep left to exit the expressway",
        500542: "keep right to exit the expressway",
        400201: "keep left",
        400101: "keep right",
        500504: "enter the fast lane",
        500505: "enter the slow lane",
        500300: "enter the tunnel",
        500201: "enter the underpass",
        200009: "enter the roundabout",
        200010: "exit the roundabout",
        200011: "take the 1st exit",
        200012: "take the 2nd exit",
        200013: "take the 3rd exit",
        200014: "take the 4th exit",
        200015: "take the 5th exit",
        200016: "take the 6th exit",
        700800: "fixed speed camera ahead",
        700804: "average speed zone ahead",
        700803: "red light and speed camera ahead",
        700805: "red light camera ahead",
        700806: "automated enforcement camera ahead",
        700801: "mobile speed trap zone ahead",
        700010: "speed limit 15",
        700020: "speed limit 20",
        700030: "speed limit 30",
        700040: "speed limit 40",
        700050: "speed limit 50",
        700060: "speed limit 60",
        700070: "speed limit 70",
        700080: "speed limit 80",
        700090: "speed limit 90",
        700100: "speed limit 100",
        700110: "speed limit 110",
        700006: "please slow down",
        800401: "entering average speed zone",
        800402: "approaching end of average speed zone",
        800403: "average speed zone ended",
        800404: "overspeeding, slow down to",
        800420: "20 kilometers per hour",
        800430: "30 kilometers per hour",
        800440: "40 kilometers per hour",
        800450: "50 kilometers per hour",
        800460: "60 kilometers per hour",
        800470: "70 kilometers per hour",
        800480: "80 kilometers per hour",
        800490: "90 kilometers per hour",
        800500: "100 kilometers per hour",
        800510: "110 kilometers per hour",
        700900: "multiple automated enforcement cameras ahead",
        700901: "running a red light",
        700902: "disobeying traffic signs or markings",
        700903: "failure to yield to pedestrians",
        700904: "crossing double solid white lines",
        700905: "improper turning",
        700906: "scooter two-stage left turn violation",
        700907: "occupying scooter waiting box",
        700908: "blocking the intersection",
        700909: "illegal U-turn",
        700910: "vehicle noise enforcement",
        700911: "crossing double yellow lines",
        700912: "crossing channelization markings",
        700007: "drive safely",
        900013: "off route, recalculating",
        900018: "waypoint reached",
        800301: "arrive at your destination",
        800302: "your destination is on the left",
        800303: "your destination is on the right",
        800304: "your destination is ahead",
        900016: "you have arrived at your destination",
        900039: "please turn on your headlights",
        900070: "simulation started",
        900071: "simulation ended",
        990001: "Let's roll! Drive safe out there!",
        990002: "We made it! Awesome driving!",
        990003: "Cleared the speed camera safely! Nice job!",
        990004: "Whoa, too fast! Ease off the throttle!",
        990005: "You've been driving for an hour! Time for a quick break!",
        990006: "Taking a detour? Recalculating a new route right away!",
        990007: "Parking spot saved! I've got it locked in!",
        990008: "Rain is likely at your destination! Don't forget rain gear!"
    ]

    private static let japaneseTextMap: [UInt32: String] = [
        300050: "50メートル先",
        300210: "100メートル先",
        300215: "150メートル先",
        300220: "200メートル先",
        300300: "300メートル先",
        300400: "400メートル先",
        300500: "500メートル先",
        300600: "600メートル先",
        300700: "700メートル先",
        300800: "800メートル先",
        300900: "900メートル先",
        301000: "1キロ先",
        301500: "1.5キロ先",
        302000: "2キロ先",
        303000: "3キロ先",
        304000: "4キロ先",
        305000: "5キロ先",
        306000: "6キロ先",
        307000: "7キロ先",
        308000: "8キロ先",
        309000: "9キロ先",
        310000: "10キロ先",
        311000: "11キロ先",
        312000: "12キロ先",
        313000: "13キロ先",
        314000: "14キロ先",
        315000: "15キロ先",
        316000: "16キロ先",
        317000: "17キロ先",
        318000: "18キロ先",
        319000: "19キロ先",
        320000: "20キロ先",
        800111: "信号で",
        800112: "次の信号を通過し、2つ目の信号で",
        800113: "信号の次の交差点を",
        800114: "前方の交差点を",
        800115: "前方",
        800116: "その先",
        800117: "このまま",
        900002: "左折です",
        900001: "右折です",
        900007: "斜め左方向です",
        900004: "斜め右方向です",
        900009: "左後方へ曲がります",
        900006: "右後方へ曲がります",
        400300: "Uターンです",
        900050: "二段階左折です",
        900003: "そのまま直進してください",
        400200: "左側車線を走行してください",
        400100: "右側車線を走行してください",
        800201: "一番左の車線を走行してください",
        800202: "左側2車線を走行してください",
        800203: "一番右の車線を走行してください",
        800204: "右側2車線を走行してください",
        800205: "中央車線を走行してください",
        800206: "中央2車線を走行してください",
        500101: "高架道路に入ります",
        500511: "右方向からランプへ進みます",
        500522: "左方向からランプへ進みます",
        500526: "右折してランプへ進みます",
        500525: "左折してランプへ進みます",
        500502: "右方向、出口ランプへ進みます",
        500503: "自動車専用道路に入ります",
        500501: "高速道路に入ります",
        500500: "高速道路を降ります",
        500518: "左方向から高速道路を降ります",
        500519: "右方向から高速道路を降ります",
        500529: "左方向から自動車専用道路に入ります",
        500530: "右方向から自動車専用道路に入ります",
        500533: "左方向から高速道路に入ります",
        500534: "右方向から高速道路に入ります",
        500540: "自動車専用道路を降ります",
        500541: "左方向から自動車専用道路を降ります",
        500542: "右方向から自動車専用道路を降ります",
        400201: "左方向へ進みます",
        400101: "右方向へ進みます",
        500504: "本線車道に入ります",
        500505: "側道・緩速車道に入ります",
        500300: "トンネルに入ります",
        500201: "地下道に入ります",
        200009: "ロータリーに入ります",
        200010: "ロータリーを出ます",
        200011: "1つ目の出口を出ます",
        200012: "2つ目の出口を出ます",
        200013: "3つ目の出口を出ます",
        200014: "4つ目の出口を出ます",
        200015: "5つ目の出口を出ます",
        200016: "6つ目の出口を出ます",
        700800: "固定式オービスがあります",
        700804: "区間速度取締りがあります",
        700803: "信号無視兼速度取締機があります",
        700805: "信号無視取締機があります",
        700806: "AI自動取締りがあります",
        700801: "移動式オービス取締り多発エリアです",
        700010: "制限速度は15キロです",
        700020: "制限速度は20キロです",
        700030: "制限速度は30キロです",
        700040: "制限速度は40キロです",
        700050: "制限速度は50キロです",
        700060: "制限速度は60キロです",
        700070: "制限速度は70キロです",
        700080: "制限速度は80キロです",
        700090: "制限速度は90キロです",
        700100: "制限速度は100キロです",
        700110: "制限速度は110キロです",
        700006: "速度を落としてください",
        800401: "区間速度取締りに入ります",
        800402: "まもなく区間速度取締りの終点です",
        800403: "区間速度取締り終了です",
        800404: "速度超過中です、推奨速度は",
        800420: "時速20キロです",
        800430: "時速30キロです",
        800440: "時速40キロです",
        800450: "時速50キロです",
        800460: "時速60キロです",
        800470: "時速70キロです",
        800480: "時速80キロです",
        800490: "時速90キロです",
        800500: "時速100キロです",
        800510: "時速110キロです",
        700900: "複合AI自動取締りがあります",
        700901: "信号無視",
        700902: "標識・標示違反",
        700903: "横断歩道歩行者妨害",
        700904: "車線変更禁止違反",
        700905: "右左折方法違反",
        700906: "原付二段階左折違反",
        700907: "二輪車待機ゾーン侵入",
        700908: "交差点内停車",
        700909: "転回禁止違反",
        700910: "騒音取締り",
        700911: "はみ出し通行禁止違反",
        700912: "ゼブラゾーン侵入",
        700007: "安全運転でお進みください",
        900013: "ルートを外れました、再探索します",
        900018: "経由地に到着しました",
        800301: "目的地に到着します",
        800302: "目的地は左側です",
        800303: "目的地は右側です",
        800304: "目的地は前方です",
        900016: "目的地に到着しました",
        900039: "ヘッドライトを点灯してください",
        900070: "シミュレーションを開始します",
        900071: "シミュレーションを終了しました",
        990001: "出発します！安全運転で行きましょう！",
        990002: "目的地に到着しました！運転お疲れさまでした！",
        990003: "オービスを安全に通過しました！さすがです！",
        990004: "スピードが出すぎています、少し減速しましょう！",
        990005: "連続走行が1時間になりました、そろそろ休憩しましょう！",
        990006: "ルートを変更しました、すぐに新しい経路をご案内します！",
        990007: "駐車場所を記録しました、安心してお出かけください！",
        990008: "目的地は雨の可能性があります、雨具をお忘れなく！"
    ]

    /// True for playful Easter Egg slots (`990001`–`990008`), strictly prohibited on default System TTS
    /// and allowed only via imported custom voice packs or active VOICEVOX `.vvm` packs.
    public static func isEasterEggSlot(_ slotID: UInt32) -> Bool {
        slotID >= 990001 && slotID <= 990008
    }

    public static let zundamonEasterEggTextMap: [UInt32: String] = [
        990001: "出発するのだ！安全運転で行くのだ！",
        990002: "目的地に到着したのだ！運転お疲れさまなのだ！",
        990003: "オービスを安全に通過したのだ！さすがなのだ！",
        990004: "スピード出しすぎなのだ！ちょっと減速するのだ！",
        990005: "もう1時間走ったのだ！そろそろ休憩するのだ！",
        990006: "道を変えたのだ？すぐに新しいルートを探すのだ！",
        990007: "駐車場所をバッチリ覚えたのだ！安心して行ってくるのだ！",
        990008: "目的地は雨かもしれないのだ！傘やカッパを忘れないのだ！"
    ]

    public static func applyZundamonTone(to phrase: String) -> String {
        let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("なのだ") else { return trimmed }

        let replacements: [(String, String)] = [
            ("左折です", "左折なのだ"),
            ("右折です", "右折なのだ"),
            ("Uターンです", "Uターンなのだ"),
            ("二段階左折です", "二段階左折なのだ"),
            ("斜め左方向です", "斜め左方向なのだ"),
            ("斜め右方向です", "斜め右方向なのだ"),
            ("そのまま直進してください", "そのまま直進するのだ"),
            ("を走行してください", "を走るのだ"),
            ("速度を落としてください", "スピードを落とすのだ"),
            ("安全運転でお進みください", "安全運転で行くのだ"),
            ("ヘッドライトを点灯してください", "ヘッドライトをつけるのだ"),
            ("目的地に到着しました", "目的地に到着したのだ"),
            ("目的地に到着します", "目的地に到着するのだ"),
            ("経由地に到着しました", "経由地に到着したのだ"),
            ("があります", "があるのだ"),
            ("に入ります", "に入るのだ"),
            ("へ進みます", "へ進むのだ"),
            ("へ曲がります", "へ曲がるのだ"),
            ("を降ります", "を降りるのだ"),
            ("を出ます", "を出るのだ"),
            ("再探索します", "再探索するのだ"),
            ("開始します", "開始するのだ"),
            ("終了しました", "終了したのだ"),
            ("終了です", "終了なのだ"),
            ("エリアです", "エリアなのだ"),
            ("地点です", "地点なのだ"),
            ("キロです", "キロなのだ"),
            ("左側です", "左側なのだ"),
            ("右側です", "右側なのだ"),
            ("前方です", "前方なのだ")
        ]

        var result = trimmed
        for (src, dst) in replacements {
            result = result.replacingOccurrences(of: src, with: dst)
        }
        if result.hasSuffix("です") {
            result = String(result.dropLast(2)) + "なのだ"
        }
        return result
    }

    public static func voicevoxDefaultText(
        for slotID: UInt32,
        characterName: String,
        useZundamonTone: Bool
    ) -> String {
        if useZundamonTone {
            if let zundaEgg = zundamonEasterEggTextMap[slotID] {
                return zundaEgg
            }
            let neutral = defaultText(for: slotID, language: .japanese)
            return applyZundamonTone(to: neutral)
        }
        return defaultText(for: slotID, language: .japanese)
    }

    public static func defaultText(for slotID: UInt32, language: SHVoiceLanguage = .traditionalChinese) -> String {
        switch language {
        case .english:
            if let en = englishTextMap[slotID] { return en }
        case .japanese:
            if let ja = japaneseTextMap[slotID] { return ja }
        case .traditionalChinese:
            break
        }
        if let slot = slotMap[slotID] {
            return slot.teleprompterLine
        }
        switch slotID {
        case 300215: return "150 公尺後"
        case 300700: return "700 公尺後"
        case 300800: return "800 公尺後"
        case 300900: return "900 公尺後"
        case 301500: return "1.5 公里後"
        case 302000: return "2 公里後"
        case 500518: return "靠左離開高速公路"
        case 500519: return "靠右離開高速公路"
        case 500529: return "靠左進入快速道路"
        case 500530: return "靠右進入快速道路"
        case 500533: return "靠左進入高速公路"
        case 500534: return "靠右進入高速公路"
        case 700010: return "限速 15 公里"
        case 700020: return "限速 20 公里"
        case 700030: return "限速 30 公里"
        case 700040: return "限速 40 公里"
        case 700070: return "限速 70 公里"
        case 700090: return "限速 90 公里"
        case 700100: return "限速 100 公里"
        case 700110: return "限速 110 公里"
        case 900039: return "請開啟大燈"
        default: return ""
        }
    }

    public static func translateTechEnforcementItem(_ zhItem: String, to language: SHVoiceLanguage) -> String {
        let trimmed = zhItem.trimmingCharacters(in: .whitespacesAndNewlines)
        switch language {
        case .traditionalChinese:
            return zhItem
        case .english:
            switch trimmed {
            case "闖紅燈": return "running a red light"
            case "未依標誌標線號誌行駛": return "disobeying traffic signs or markings"
            case "車輛未禮讓行人": return "failure to yield to pedestrians"
            case "跨越雙白實線": return "crossing double solid white lines"
            case "轉彎未依規定": return "improper turning"
            case "機車未兩段式左轉": return "scooter two-stage left turn violation"
            case "佔用機車停等區": return "occupying scooter waiting box"
            case "未保持路口淨空": return "blocking the intersection"
            case "違規迴轉": return "illegal U-turn"
            case "噪音": return "vehicle noise enforcement"
            case "跨越雙黃線": return "crossing double yellow lines"
            case "跨越槽化線": return "crossing channelization markings"
            default: return "automated traffic enforcement"
            }
        case .japanese:
            switch trimmed {
            case "闖紅燈": return "信号無視"
            case "未依標誌標線號誌行駛": return "標識・標示違反"
            case "車輛未禮讓行人": return "横断歩道歩行者妨害"
            case "跨越雙白實線": return "車線変更禁止違反"
            case "轉彎未依規定": return "右左折方法違反"
            case "機車未兩段式左轉": return "原付二段階左折違反"
            case "佔用機車停等區": return "二輪車待機ゾーン侵入"
            case "未保持路口淨空": return "交差点内停車"
            case "違規迴轉": return "転回禁止違反"
            case "噪音": return "騒音取締り"
            case "跨越雙黃線": return "はみ出し通行禁止違反"
            case "跨越槽化線": return "ゼブラゾーン侵入"
            default: return "AI自動取締り"
            }
        }
    }

    public static func distanceSlotID(forMeters meters: Double) -> UInt32? {
        if meters < 75.0 { return 300050 }
        if meters < 125.0 { return 300210 }
        if meters < 175.0 { return 300215 }
        if meters < 250.0 { return 300220 }
        if meters < 950.0 {
            let hundreds = min(9, max(3, Int((meters / 100.0).rounded())))
            return UInt32(300000 + hundreds * 100)
        }
        if meters < 1250.0 { return 301000 }
        if meters < 1750.0 { return 301500 }
        let roundedKm = Int((meters / 1000.0).rounded())
        if roundedKm >= 2 && roundedKm <= 20 {
            return UInt32(300000 + roundedKm * 1000)
        }
        return nil
    }

    public static func roundaboutExitSlotID(for exitNumber: UInt8) -> UInt32? {
        guard exitNumber >= 1 && exitNumber <= 6 else { return nil }
        return 200010 + UInt32(exitNumber)
    }

    public static func sectionRecommendedSpeedSlotID(forKmh kmh: Int) -> UInt32? {
        guard kmh >= 20 && kmh <= 110 && kmh % 10 == 0 else { return nil }
        return UInt32(800400 + kmh)
    }

    public static func techEnforcementSlotID(forZhItem zhItem: String) -> UInt32? {
        switch zhItem.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "闖紅燈": return 700901
        case "未依標誌標線號誌行駛": return 700902
        case "車輛未禮讓行人": return 700903
        case "跨越雙白實線": return 700904
        case "轉彎未依規定": return 700905
        case "機車未兩段式左轉": return 700906
        case "佔用機車停等區": return 700907
        case "未保持路口淨空": return 700908
        case "違規迴轉": return 700909
        case "噪音": return 700910
        case "跨越雙黃線": return 700911
        case "跨越槽化線": return 700912
        default: return nil
        }
    }
}
