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
    public let id: String               // Stable semantic slot key (e.g. "turn_left", "dist_100m")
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
    public let slotID: String?
    public let text: String
    /// When merging consecutive default-TTS tokens into one natural sentence, controls whether a pause comma follows.
    public let pauseAfter: Bool

    public init(slotID: String? = nil, text: String, pauseAfter: Bool = false) {
        self.slotID = slotID
        self.text = text
        self.pauseAfter = pauseAfter
    }
}

public enum SHVoiceSlotCatalog {
    /// Complete 159-slot customizable voice catalog covering the Navigation Voice Guidance State Machine,
    /// full multi-lane guidance, speed/section cameras, AI tech enforcement items, and session lifecycle events.
    public static let allSlots: [SHVoiceSlot] = [
        // 1. 距離播報（0–900 公尺、1–20 公里，共 32 句，P3 預告與 P4 動作後共用）
        .init(id: "dist_50m", slotNumber: 1,   category: .distance, title: "50 公尺後（0–74m）",      teleprompterLine: "50 公尺後"),
        .init(id: "dist_100m", slotNumber: 2,   category: .distance, title: "100 公尺後",             teleprompterLine: "100 公尺後"),
        .init(id: "dist_150m", slotNumber: 3,   category: .distance, title: "150 公尺後",             teleprompterLine: "150 公尺後"),
        .init(id: "dist_200m", slotNumber: 4,   category: .distance, title: "200 公尺後",             teleprompterLine: "200 公尺後"),
        .init(id: "dist_300m", slotNumber: 5,   category: .distance, title: "300 公尺後",             teleprompterLine: "300 公尺後"),
        .init(id: "dist_400m", slotNumber: 6,   category: .distance, title: "400 公尺後",             teleprompterLine: "400 公尺後"),
        .init(id: "dist_500m", slotNumber: 7,   category: .distance, title: "500 公尺後",             teleprompterLine: "500 公尺後"),
        .init(id: "dist_600m", slotNumber: 8,   category: .distance, title: "600 公尺後",             teleprompterLine: "600 公尺後"),
        .init(id: "dist_700m", slotNumber: 9,   category: .distance, title: "700 公尺後",             teleprompterLine: "700 公尺後"),
        .init(id: "dist_800m", slotNumber: 10,  category: .distance, title: "800 公尺後",             teleprompterLine: "800 公尺後"),
        .init(id: "dist_900m", slotNumber: 11,  category: .distance, title: "900 公尺後",             teleprompterLine: "900 公尺後"),
        .init(id: "dist_1km", slotNumber: 12,  category: .distance, title: "1 公里後",               teleprompterLine: "1 公里後"),
        .init(id: "dist_1_5km", slotNumber: 13,  category: .distance, title: "1.5 公里後",             teleprompterLine: "1.5 公里後"),
        .init(id: "dist_2km", slotNumber: 14,  category: .distance, title: "2 公里後",               teleprompterLine: "2 公里後"),
        .init(id: "dist_3km", slotNumber: 15,  category: .distance, title: "3 公里後",               teleprompterLine: "3 公里後"),
        .init(id: "dist_4km", slotNumber: 16,  category: .distance, title: "4 公里後",               teleprompterLine: "4 公里後"),
        .init(id: "dist_5km", slotNumber: 17,  category: .distance, title: "5 公里後",               teleprompterLine: "5 公里後"),
        .init(id: "dist_6km", slotNumber: 18,  category: .distance, title: "6 公里後",               teleprompterLine: "6 公里後"),
        .init(id: "dist_7km", slotNumber: 19,  category: .distance, title: "7 公里後",               teleprompterLine: "7 公里後"),
        .init(id: "dist_8km", slotNumber: 20,  category: .distance, title: "8 公里後",               teleprompterLine: "8 公里後"),
        .init(id: "dist_9km", slotNumber: 21,  category: .distance, title: "9 公里後",               teleprompterLine: "9 公里後"),
        .init(id: "dist_10km", slotNumber: 22,  category: .distance, title: "10 公里後",              teleprompterLine: "10 公里後"),
        .init(id: "dist_11km", slotNumber: 23,  category: .distance, title: "11 公里後",              teleprompterLine: "11 公里後"),
        .init(id: "dist_12km", slotNumber: 24,  category: .distance, title: "12 公里後",              teleprompterLine: "12 公里後"),
        .init(id: "dist_13km", slotNumber: 25,  category: .distance, title: "13 公里後",              teleprompterLine: "13 公里後"),
        .init(id: "dist_14km", slotNumber: 26,  category: .distance, title: "14 公里後",              teleprompterLine: "14 公里後"),
        .init(id: "dist_15km", slotNumber: 27,  category: .distance, title: "15 公里後",              teleprompterLine: "15 公里後"),
        .init(id: "dist_16km", slotNumber: 28,  category: .distance, title: "16 公里後",              teleprompterLine: "16 公里後"),
        .init(id: "dist_17km", slotNumber: 29,  category: .distance, title: "17 公里後",              teleprompterLine: "17 公里後"),
        .init(id: "dist_18km", slotNumber: 30,  category: .distance, title: "18 公里後",              teleprompterLine: "18 公里後"),
        .init(id: "dist_19km", slotNumber: 31,  category: .distance, title: "19 公里後",              teleprompterLine: "19 公里後"),
        .init(id: "dist_20km", slotNumber: 32,  category: .distance, title: "20 公里後",              teleprompterLine: "20 公里後"),

        // 2. 轉彎與車道指引 (30 句)
        .init(id: "prefix_at_signal", slotNumber: 33,  category: .turnAndLane, title: "在紅綠燈（號誌前綴）",    teleprompterLine: "在紅綠燈"),
        .init(id: "prefix_second_signal", slotNumber: 34,  category: .turnAndLane, title: "雙號誌預告前綴",          teleprompterLine: "過下個紅綠燈後，在第二個紅綠燈"),
        .init(id: "prefix_after_signal_junction", slotNumber: 35,  category: .turnAndLane, title: "號誌後下個路口前綴",      teleprompterLine: "過紅綠燈後的下個路口"),
        .init(id: "prefix_next_junction", slotNumber: 36,  category: .turnAndLane, title: "前方路口（無號誌前綴）",  teleprompterLine: "前方路口"),
        .init(id: "prefix_ahead", slotNumber: 37,  category: .turnAndLane, title: "前方（非路口前綴）",      teleprompterLine: "前方"),
        .init(id: "connector_then", slotNumber: 38,  category: .turnAndLane, title: "然後（連續動作連接詞）",  teleprompterLine: "然後"),
        .init(id: "prefix_continue", slotNumber: 39,  category: .turnAndLane, title: "繼續行駛（動作後前綴）",  teleprompterLine: "繼續行駛"),
        .init(id: "turn_left", slotNumber: 40,  category: .turnAndLane, title: "左轉",                   teleprompterLine: "左轉"),
        .init(id: "turn_right", slotNumber: 41,  category: .turnAndLane, title: "右轉",                   teleprompterLine: "右轉"),
        .init(id: "turn_slight_left", slotNumber: 42,  category: .turnAndLane, title: "微左轉",                 teleprompterLine: "微左轉"),
        .init(id: "turn_slight_right", slotNumber: 43,  category: .turnAndLane, title: "微右轉",                 teleprompterLine: "微右轉"),
        .init(id: "turn_sharp_left", slotNumber: 44,  category: .turnAndLane, title: "急左轉",                 teleprompterLine: "急左轉"),
        .init(id: "turn_sharp_right", slotNumber: 45,  category: .turnAndLane, title: "急右轉",                 teleprompterLine: "急右轉"),
        .init(id: "turn_u", slotNumber: 46,  category: .turnAndLane, title: "迴轉",                   teleprompterLine: "迴轉"),
        .init(id: "turn_two_stage_left", slotNumber: 47,  category: .turnAndLane, title: "兩段式左轉",              teleprompterLine: "兩段式左轉"),
        .init(id: "go_straight", slotNumber: 48,  category: .turnAndLane, title: "繼續行駛",               teleprompterLine: "繼續行駛"),
        .init(id: "lane_left", slotNumber: 49,  category: .turnAndLane, title: "請行駛左側車道",          teleprompterLine: "請行駛左側車道"),
        .init(id: "lane_right", slotNumber: 50,  category: .turnAndLane, title: "請行駛右側車道",          teleprompterLine: "請行駛右側車道"),
        .init(id: "lane_leftmost", slotNumber: 51,  category: .turnAndLane, title: "請行駛最左側車道",        teleprompterLine: "請行駛最左側車道"),
        .init(id: "lane_left_two", slotNumber: 52,  category: .turnAndLane, title: "請行駛左側兩車道",        teleprompterLine: "請行駛左側兩車道"),
        .init(id: "lane_rightmost", slotNumber: 53,  category: .turnAndLane, title: "請行駛最右側車道",        teleprompterLine: "請行駛最右側車道"),
        .init(id: "lane_right_two", slotNumber: 54,  category: .turnAndLane, title: "請行駛右側兩車道",        teleprompterLine: "請行駛右側兩車道"),
        .init(id: "lane_middle", slotNumber: 55,  category: .turnAndLane, title: "請行駛中間車道",          teleprompterLine: "請行駛中間車道"),
        .init(id: "lane_middle_two", slotNumber: 56,  category: .turnAndLane, title: "請行駛中間兩車道",        teleprompterLine: "請行駛中間兩車道"),
        .init(id: "lane_left_three", slotNumber: 139, category: .turnAndLane, title: "請行駛左側三車道",        teleprompterLine: "請行駛左側三車道"),
        .init(id: "lane_right_three", slotNumber: 140, category: .turnAndLane, title: "請行駛右側三車道",        teleprompterLine: "請行駛右側三車道"),
        .init(id: "lane_middle_three", slotNumber: 141, category: .turnAndLane, title: "請行駛中間三車道",        teleprompterLine: "請行駛中間三車道"),
        .init(id: "lane_second_from_left", slotNumber: 142, category: .turnAndLane, title: "請行駛左起第二車道",      teleprompterLine: "請行駛左起第二車道"),
        .init(id: "lane_second_from_right", slotNumber: 143, category: .turnAndLane, title: "請行駛右起第二車道",      teleprompterLine: "請行駛右起第二車道"),
        .init(id: "lane_outer_two", slotNumber: 144, category: .turnAndLane, title: "請行駛左右兩側車道",      teleprompterLine: "請行駛左右兩側車道"),

        // 3. 高架、匝道與圓環 (33 句)
        .init(id: "enter_viaduct", slotNumber: 57,  category: .rampAndTunnel, title: "進入高架道路",          teleprompterLine: "進入高架道路"),
        .init(id: "ramp_keep_right", slotNumber: 58,  category: .rampAndTunnel, title: "靠右上匝道",            teleprompterLine: "靠右上匝道"),
        .init(id: "ramp_keep_left", slotNumber: 59,  category: .rampAndTunnel, title: "靠左上匝道",            teleprompterLine: "靠左上匝道"),
        .init(id: "ramp_turn_right", slotNumber: 60,  category: .rampAndTunnel, title: "右轉上匝道",            teleprompterLine: "右轉上匝道"),
        .init(id: "ramp_turn_left", slotNumber: 61,  category: .rampAndTunnel, title: "左轉上匝道",            teleprompterLine: "左轉上匝道"),
        .init(id: "ramp_exit_right", slotNumber: 62,  category: .rampAndTunnel, title: "靠右下匝道",            teleprompterLine: "靠右下匝道"),
        .init(id: "ramp_exit_left", slotNumber: 138,  category: .rampAndTunnel, title: "靠左下匝道",            teleprompterLine: "靠左下匝道"),
        .init(id: "enter_expressway", slotNumber: 63,  category: .rampAndTunnel, title: "進入快速道路",          teleprompterLine: "進入快速道路"),
        .init(id: "enter_expressway_left", slotNumber: 147, category: .rampAndTunnel, title: "靠左進入快速道路",      teleprompterLine: "靠左進入快速道路"),
        .init(id: "enter_expressway_right", slotNumber: 148, category: .rampAndTunnel, title: "靠右進入快速道路",      teleprompterLine: "靠右進入快速道路"),
        .init(id: "enter_freeway", slotNumber: 64,  category: .rampAndTunnel, title: "進入高速公路",          teleprompterLine: "進入高速公路"),
        .init(id: "enter_freeway_left", slotNumber: 149, category: .rampAndTunnel, title: "靠左進入高速公路",      teleprompterLine: "靠左進入高速公路"),
        .init(id: "enter_freeway_right", slotNumber: 150, category: .rampAndTunnel, title: "靠右進入高速公路",      teleprompterLine: "靠右進入高速公路"),
        .init(id: "exit_freeway", slotNumber: 65,  category: .rampAndTunnel, title: "離開高速公路",          teleprompterLine: "離開高速公路"),
        .init(id: "exit_freeway_left", slotNumber: 145, category: .rampAndTunnel, title: "靠左離開高速公路",      teleprompterLine: "靠左離開高速公路"),
        .init(id: "exit_freeway_right", slotNumber: 146, category: .rampAndTunnel, title: "靠右離開高速公路",      teleprompterLine: "靠右離開高速公路"),
        .init(id: "exit_expressway", slotNumber: 66,  category: .rampAndTunnel, title: "離開快速道路",          teleprompterLine: "離開快速道路"),
        .init(id: "exit_expressway_left", slotNumber: 67,  category: .rampAndTunnel, title: "靠左離開快速道路",      teleprompterLine: "靠左離開快速道路"),
        .init(id: "exit_expressway_right", slotNumber: 68,  category: .rampAndTunnel, title: "靠右離開快速道路",      teleprompterLine: "靠右離開快速道路"),
        .init(id: "keep_left", slotNumber: 69,  category: .rampAndTunnel, title: "靠左行駛（岔路）",      teleprompterLine: "靠左行駛"),
        .init(id: "keep_right", slotNumber: 70,  category: .rampAndTunnel, title: "靠右行駛（岔路）",      teleprompterLine: "靠右行駛"),
        .init(id: "enter_fast_lane", slotNumber: 71,  category: .rampAndTunnel, title: "進入快車道",            teleprompterLine: "進入快車道"),
        .init(id: "enter_slow_lane", slotNumber: 72,  category: .rampAndTunnel, title: "進入慢車道",            teleprompterLine: "進入慢車道"),
        .init(id: "enter_tunnel", slotNumber: 73,  category: .rampAndTunnel, title: "進入隧道",              teleprompterLine: "進入隧道"),
        .init(id: "enter_underpass", slotNumber: 74,  category: .rampAndTunnel, title: "進入地下道",            teleprompterLine: "進入地下道"),
        .init(id: "roundabout_enter", slotNumber: 75,  category: .rampAndTunnel, title: "進入圓環",              teleprompterLine: "進入圓環"),
        .init(id: "roundabout_exit", slotNumber: 76,  category: .rampAndTunnel, title: "請離開圓環",            teleprompterLine: "請離開圓環"),
        .init(id: "roundabout_exit_1", slotNumber: 77,  category: .rampAndTunnel, title: "圓環第 1 個出口駛離",    teleprompterLine: "在第 1 個出口駛離"),
        .init(id: "roundabout_exit_2", slotNumber: 78,  category: .rampAndTunnel, title: "圓環第 2 個出口駛離",    teleprompterLine: "在第 2 個出口駛離"),
        .init(id: "roundabout_exit_3", slotNumber: 79,  category: .rampAndTunnel, title: "圓環第 3 個出口駛離",    teleprompterLine: "在第 3 個出口駛離"),
        .init(id: "roundabout_exit_4", slotNumber: 80,  category: .rampAndTunnel, title: "圓環第 4 個出口駛離",    teleprompterLine: "在第 4 個出口駛離"),
        .init(id: "roundabout_exit_5", slotNumber: 81,  category: .rampAndTunnel, title: "圓環第 5 個出口駛離",    teleprompterLine: "在第 5 個出口駛離"),
        .init(id: "roundabout_exit_6", slotNumber: 82,  category: .rampAndTunnel, title: "圓環第 6 個出口駛離",    teleprompterLine: "在第 6 個出口駛離"),

        // 4. 測速與執法警示 (45 句)
        .init(id: "cam_fixed_speed", slotNumber: 83,  category: .speedAndCamera, title: "固定測速照相",         teleprompterLine: "有固定測速照相"),
        .init(id: "cam_section", slotNumber: 84,  category: .speedAndCamera, title: "區間測速",             teleprompterLine: "有區間測速"),
        .init(id: "cam_red_light_speed", slotNumber: 85,  category: .speedAndCamera, title: "闖紅燈兼測速照相",     teleprompterLine: "有闖紅燈兼測速照相"),
        .init(id: "cam_red_light", slotNumber: 86,  category: .speedAndCamera, title: "闖紅燈照相",           teleprompterLine: "有闖紅燈照相"),
        .init(id: "cam_ai", slotNumber: 87,  category: .speedAndCamera, title: "科技執法",             teleprompterLine: "有科技執法"),
        .init(id: "cam_mobile_speed", slotNumber: 88,  category: .speedAndCamera, title: "員警取締超速",         teleprompterLine: "常有員警取締超速"),
        .init(id: "limit_15", slotNumber: 151, category: .speedAndCamera, title: "限速 15 公里",         teleprompterLine: "限速 15 公里"),
        .init(id: "limit_20", slotNumber: 152, category: .speedAndCamera, title: "限速 20 公里",         teleprompterLine: "限速 20 公里"),
        .init(id: "limit_30", slotNumber: 153, category: .speedAndCamera, title: "限速 30 公里",         teleprompterLine: "限速 30 公里"),
        .init(id: "limit_40", slotNumber: 154, category: .speedAndCamera, title: "限速 40 公里",         teleprompterLine: "限速 40 公里"),
        .init(id: "limit_50", slotNumber: 89,  category: .speedAndCamera, title: "限速 50 公里",         teleprompterLine: "限速 50 公里"),
        .init(id: "limit_60", slotNumber: 90,  category: .speedAndCamera, title: "限速 60 公里",         teleprompterLine: "限速 60 公里"),
        .init(id: "limit_70", slotNumber: 155, category: .speedAndCamera, title: "限速 70 公里",         teleprompterLine: "限速 70 公里"),
        .init(id: "limit_80", slotNumber: 91,  category: .speedAndCamera, title: "限速 80 公里",         teleprompterLine: "限速 80 公里"),
        .init(id: "limit_90", slotNumber: 156, category: .speedAndCamera, title: "限速 90 公里",         teleprompterLine: "限速 90 公里"),
        .init(id: "limit_100", slotNumber: 157, category: .speedAndCamera, title: "限速 100 公里",        teleprompterLine: "限速 100 公里"),
        .init(id: "limit_110", slotNumber: 158, category: .speedAndCamera, title: "限速 110 公里",        teleprompterLine: "限速 110 公里"),
        .init(id: "slow_down", slotNumber: 92,  category: .speedAndCamera, title: "請放慢速度",           teleprompterLine: "請放慢速度"),
        .init(id: "section_enter", slotNumber: 93,  category: .speedAndCamera, title: "進入區間測速",         teleprompterLine: "進入區間測速"),
        .init(id: "section_end_approaching", slotNumber: 94,  category: .speedAndCamera, title: "即將通過區間終點",     teleprompterLine: "前方即將通過區間測速終點"),
        .init(id: "section_ended", slotNumber: 95,  category: .speedAndCamera, title: "區間測速結束",         teleprompterLine: "區間測速結束"),
        .init(id: "section_overspeed_prefix", slotNumber: 96,  category: .speedAndCamera, title: "區間超速降速提醒前綴", teleprompterLine: "超速中，建議降速至"),
        .init(id: "section_target_20", slotNumber: 97,  category: .speedAndCamera, title: "建議降速：20 公里",    teleprompterLine: "20 公里"),
        .init(id: "section_target_30", slotNumber: 98,  category: .speedAndCamera, title: "建議降速：30 公里",    teleprompterLine: "30 公里"),
        .init(id: "section_target_40", slotNumber: 99,  category: .speedAndCamera, title: "建議降速：40 公里",    teleprompterLine: "40 公里"),
        .init(id: "section_target_50", slotNumber: 100, category: .speedAndCamera, title: "建議降速：50 公里",    teleprompterLine: "50 公里"),
        .init(id: "section_target_60", slotNumber: 101, category: .speedAndCamera, title: "建議降速：60 公里",    teleprompterLine: "60 公里"),
        .init(id: "section_target_70", slotNumber: 102, category: .speedAndCamera, title: "建議降速：70 公里",    teleprompterLine: "70 公里"),
        .init(id: "section_target_80", slotNumber: 103, category: .speedAndCamera, title: "建議降速：80 公里",    teleprompterLine: "80 公里"),
        .init(id: "section_target_90", slotNumber: 104, category: .speedAndCamera, title: "建議降速：90 公里",    teleprompterLine: "90 公里"),
        .init(id: "section_target_100", slotNumber: 105, category: .speedAndCamera, title: "建議降速：100 公里",   teleprompterLine: "100 公里"),
        .init(id: "section_target_110", slotNumber: 106, category: .speedAndCamera, title: "建議降速：110 公里",   teleprompterLine: "110 公里"),
        .init(id: "cam_ai_multi", slotNumber: 107, category: .speedAndCamera, title: "科技執法：多種複合取締",   teleprompterLine: "有多種科技執法取締"),
        .init(id: "ai_red_light", slotNumber: 108, category: .speedAndCamera, title: "科技執法：闖紅燈",         teleprompterLine: "闖紅燈"),
        .init(id: "ai_sign_violation", slotNumber: 109, category: .speedAndCamera, title: "科技執法：未依標誌標線號誌", teleprompterLine: "未依標誌標線號誌行駛"),
        .init(id: "ai_pedestrian_yield", slotNumber: 110, category: .speedAndCamera, title: "科技執法：車輛未禮讓行人",   teleprompterLine: "車輛未禮讓行人"),
        .init(id: "ai_double_white_line", slotNumber: 111, category: .speedAndCamera, title: "科技執法：跨越雙白實線",     teleprompterLine: "跨越雙白實線"),
        .init(id: "ai_improper_turn", slotNumber: 112, category: .speedAndCamera, title: "科技執法：轉彎未依規定",     teleprompterLine: "轉彎未依規定"),
        .init(id: "ai_scooter_two_stage", slotNumber: 113, category: .speedAndCamera, title: "科技執法：機車未兩段式左轉", teleprompterLine: "機車未兩段式左轉"),
        .init(id: "ai_scooter_box", slotNumber: 114, category: .speedAndCamera, title: "科技執法：佔用機車停等區",   teleprompterLine: "佔用機車停等區"),
        .init(id: "ai_box_junction", slotNumber: 115, category: .speedAndCamera, title: "科技執法：未保持路口淨空",   teleprompterLine: "未保持路口淨空"),
        .init(id: "ai_illegal_uturn", slotNumber: 116, category: .speedAndCamera, title: "科技執法：違規迴轉",         teleprompterLine: "違規迴轉"),
        .init(id: "ai_noise", slotNumber: 117, category: .speedAndCamera, title: "科技執法：噪音取締",         teleprompterLine: "噪音"),
        .init(id: "ai_double_yellow_line", slotNumber: 118, category: .speedAndCamera, title: "科技執法：跨越雙黃線",       teleprompterLine: "跨越雙黃線"),
        .init(id: "ai_channelization", slotNumber: 119, category: .speedAndCamera, title: "科技執法：跨越槽化線",       teleprompterLine: "跨越槽化線"),

        // 5. 路線狀態與行程事件 (11 句)
        .init(id: "drive_safely", slotNumber: 120, category: .sessionStatus, title: "請小心駕駛",            teleprompterLine: "請小心駕駛"),
        .init(id: "reroute", slotNumber: 121, category: .sessionStatus, title: "偏離重新規劃",          teleprompterLine: "偏離行程，重新規劃路線"),
        .init(id: "waypoint_reached", slotNumber: 122, category: .sessionStatus, title: "已到達中途點",          teleprompterLine: "已到達中途點"),
        .init(id: "arrive_action", slotNumber: 123, category: .sessionStatus, title: "抵達目的地（動作詞）",  teleprompterLine: "抵達目的地"),
        .init(id: "dest_on_left", slotNumber: 124, category: .sessionStatus, title: "目的地在左側",          teleprompterLine: "目的地就在您的左側"),
        .init(id: "dest_on_right", slotNumber: 125, category: .sessionStatus, title: "目的地在右側",          teleprompterLine: "目的地就在您的右側"),
        .init(id: "dest_ahead", slotNumber: 126, category: .sessionStatus, title: "目的地就在前方",        teleprompterLine: "目的地就在前方"),
        .init(id: "arrived", slotNumber: 127, category: .sessionStatus, title: "已抵達目的地",          teleprompterLine: "已抵達目的地"),
        .init(id: "headlights_on", slotNumber: 159, category: .sessionStatus, title: "請開啟大燈",            teleprompterLine: "請開啟大燈"),
        .init(id: "sim_start", slotNumber: 128, category: .sessionStatus, title: "導航模擬開始",          teleprompterLine: "導航模擬開始"),
        .init(id: "sim_end", slotNumber: 129, category: .sessionStatus, title: "導航模擬結束",          teleprompterLine: "導航模擬結束"),

        // 6. 彩蛋語音（自訂錄音包／VOICEVOX 專用）(8 句)
        .init(id: "egg_depart", slotNumber: 130, category: .easterEgg, title: "彩蛋：啟程元氣應援",      teleprompterLine: "出發囉！祝你行車平安順利！"),
        .init(id: "egg_arrived", slotNumber: 131, category: .easterEgg, title: "彩蛋：抵達歡呼慶祝",      teleprompterLine: "順利抵達目的地囉，辛苦了！"),
        .init(id: "egg_camera_passed", slotNumber: 132, category: .easterEgg, title: "彩蛋：安全通過測速",      teleprompterLine: "安全通過測速照相，太棒了！"),
        .init(id: "egg_overspeed", slotNumber: 133, category: .easterEgg, title: "彩蛋：超速提醒吐槽",      teleprompterLine: "開太快囉，稍微放慢速度吧！"),
        .init(id: "egg_rest_break", slotNumber: 134, category: .easterEgg, title: "彩蛋：連開一小時休息",    teleprompterLine: "已經連續行駛一小時了，找個地方休息一下吧！"),
        .init(id: "egg_reroute", slotNumber: 135, category: .easterEgg, title: "彩蛋：偏航重算打氣",      teleprompterLine: "換條路走嗎？馬上幫你重新規劃！"),
        .init(id: "egg_parking_saved", slotNumber: 136, category: .easterEgg, title: "彩蛋：停車位置記憶",      teleprompterLine: "停車位置已經牢牢記住囉！"),
        .init(id: "egg_rain_alert", slotNumber: 137, category: .easterEgg, title: "彩蛋：目的地下雨提醒",    teleprompterLine: "目的地降雨機率偏高，記得帶傘或雨衣喔！")
    ]

    /// Every voice slot key a recorded voice pack may contain (filename stem must equal the key exactly).
    public static let allSlotKeys: Set<String> = [
        "dist_50m", "dist_100m", "dist_150m", "dist_200m", "dist_300m", "dist_400m",
        "dist_500m", "dist_600m", "dist_700m", "dist_800m", "dist_900m", "dist_1km",
        "dist_1_5km", "dist_2km", "dist_3km", "dist_4km", "dist_5km", "dist_6km",
        "dist_7km", "dist_8km", "dist_9km", "dist_10km", "dist_11km", "dist_12km",
        "dist_13km", "dist_14km", "dist_15km", "dist_16km", "dist_17km", "dist_18km",
        "dist_19km", "dist_20km", "prefix_at_signal", "prefix_second_signal", "prefix_after_signal_junction", "prefix_next_junction",
        "prefix_ahead", "connector_then", "prefix_continue", "turn_left", "turn_right", "turn_slight_left",
        "turn_slight_right", "turn_sharp_left", "turn_sharp_right", "turn_u", "turn_two_stage_left", "go_straight",
        "lane_left", "lane_right", "lane_leftmost", "lane_left_two", "lane_left_three", "lane_rightmost", "lane_right_two", "lane_right_three",
        "lane_middle", "lane_middle_two", "lane_middle_three", "lane_second_from_left", "lane_second_from_right", "lane_outer_two",
        "enter_viaduct", "ramp_keep_right", "ramp_keep_left", "ramp_turn_right",
        "ramp_turn_left", "ramp_exit_right", "ramp_exit_left", "enter_expressway", "enter_freeway", "exit_freeway", "exit_expressway",
        "exit_expressway_left", "exit_expressway_right", "exit_freeway_left", "exit_freeway_right", "enter_expressway_left", "enter_expressway_right",
        "enter_freeway_left", "enter_freeway_right", "keep_left", "keep_right", "enter_fast_lane", "enter_slow_lane",
        "enter_tunnel", "enter_underpass", "roundabout_enter", "roundabout_exit", "roundabout_exit_1", "roundabout_exit_2",
        "roundabout_exit_3", "roundabout_exit_4", "roundabout_exit_5", "roundabout_exit_6", "cam_fixed_speed", "cam_section",
        "cam_red_light_speed", "cam_red_light", "cam_ai", "cam_mobile_speed", "limit_15", "limit_20",
        "limit_30", "limit_40", "limit_50", "limit_60", "limit_70", "limit_80",
        "limit_90", "limit_100", "limit_110", "slow_down", "section_enter", "section_end_approaching",
        "section_ended", "section_overspeed_prefix", "section_target_20", "section_target_30", "section_target_40", "section_target_50",
        "section_target_60", "section_target_70", "section_target_80", "section_target_90", "section_target_100", "section_target_110",
        "cam_ai_multi", "ai_red_light", "ai_sign_violation", "ai_pedestrian_yield", "ai_double_white_line", "ai_improper_turn",
        "ai_scooter_two_stage", "ai_scooter_box", "ai_box_junction", "ai_illegal_uturn", "ai_noise", "ai_double_yellow_line",
        "ai_channelization", "drive_safely", "reroute", "waypoint_reached", "arrive_action", "dest_on_left",
        "dest_on_right", "dest_ahead", "arrived", "headlights_on", "sim_start", "sim_end",
        "egg_depart", "egg_arrived", "egg_camera_passed", "egg_overspeed", "egg_rest_break", "egg_reroute",
        "egg_parking_saved", "egg_rain_alert",
    ]

    private static let slotMap: [String: SHVoiceSlot] = Dictionary(uniqueKeysWithValues: allSlots.map { ($0.id, $0) })

    private static let englishTextMap: [String: String] = [
        "dist_50m": "In 50 meters",
        "dist_100m": "In 100 meters",
        "dist_150m": "In 150 meters",
        "dist_200m": "In 200 meters",
        "dist_300m": "In 300 meters",
        "dist_400m": "In 400 meters",
        "dist_500m": "In 500 meters",
        "dist_600m": "In 600 meters",
        "dist_700m": "In 700 meters",
        "dist_800m": "In 800 meters",
        "dist_900m": "In 900 meters",
        "dist_1km": "In 1 kilometer",
        "dist_1_5km": "In 1.5 kilometers",
        "dist_2km": "In 2 kilometers",
        "dist_3km": "In 3 kilometers",
        "dist_4km": "In 4 kilometers",
        "dist_5km": "In 5 kilometers",
        "dist_6km": "In 6 kilometers",
        "dist_7km": "In 7 kilometers",
        "dist_8km": "In 8 kilometers",
        "dist_9km": "In 9 kilometers",
        "dist_10km": "In 10 kilometers",
        "dist_11km": "In 11 kilometers",
        "dist_12km": "In 12 kilometers",
        "dist_13km": "In 13 kilometers",
        "dist_14km": "In 14 kilometers",
        "dist_15km": "In 15 kilometers",
        "dist_16km": "In 16 kilometers",
        "dist_17km": "In 17 kilometers",
        "dist_18km": "In 18 kilometers",
        "dist_19km": "In 19 kilometers",
        "dist_20km": "In 20 kilometers",
        "prefix_at_signal": "at the traffic light",
        "prefix_second_signal": "after the next traffic light, at the second light",
        "prefix_after_signal_junction": "at the next intersection after the traffic light",
        "prefix_next_junction": "at the intersection ahead",
        "prefix_ahead": "ahead",
        "connector_then": "then",
        "prefix_continue": "Continue straight,",
        "turn_left": "turn left",
        "turn_right": "turn right",
        "turn_slight_left": "bear left",
        "turn_slight_right": "bear right",
        "turn_sharp_left": "make a sharp left",
        "turn_sharp_right": "make a sharp right",
        "turn_u": "make a U-turn",
        "turn_two_stage_left": "make a two-stage left turn",
        "go_straight": "continue straight",
        "lane_left": "Use the left lane",
        "lane_right": "Use the right lane",
        "lane_leftmost": "Use the leftmost lane",
        "lane_left_two": "Use the left two lanes",
        "lane_left_three": "Use the left three lanes",
        "lane_rightmost": "Use the rightmost lane",
        "lane_right_two": "Use the right two lanes",
        "lane_right_three": "Use the right three lanes",
        "lane_middle": "Use the middle lane",
        "lane_middle_two": "Use the middle two lanes",
        "lane_middle_three": "Use the middle three lanes",
        "lane_second_from_left": "Use the second lane from the left",
        "lane_second_from_right": "Use the second lane from the right",
        "lane_outer_two": "Use the outer lanes",
        "enter_viaduct": "enter the viaduct",
        "ramp_keep_right": "keep right onto the ramp",
        "ramp_keep_left": "keep left onto the ramp",
        "ramp_turn_right": "turn right onto the ramp",
        "ramp_turn_left": "turn left onto the ramp",
        "ramp_exit_right": "take the exit on the right",
        "ramp_exit_left": "take the exit on the left",
        "enter_expressway": "enter the expressway",
        "enter_freeway": "enter the freeway",
        "exit_freeway": "exit the freeway",
        "exit_freeway_left": "keep left to exit the freeway",
        "exit_freeway_right": "keep right to exit the freeway",
        "enter_expressway_left": "keep left to enter the expressway",
        "enter_expressway_right": "keep right to enter the expressway",
        "enter_freeway_left": "keep left to enter the freeway",
        "enter_freeway_right": "keep right to enter the freeway",
        "exit_expressway": "exit the expressway",
        "exit_expressway_left": "keep left to exit the expressway",
        "exit_expressway_right": "keep right to exit the expressway",
        "keep_left": "keep left",
        "keep_right": "keep right",
        "enter_fast_lane": "enter the fast lane",
        "enter_slow_lane": "enter the slow lane",
        "enter_tunnel": "enter the tunnel",
        "enter_underpass": "enter the underpass",
        "roundabout_enter": "enter the roundabout",
        "roundabout_exit": "exit the roundabout",
        "roundabout_exit_1": "take the 1st exit",
        "roundabout_exit_2": "take the 2nd exit",
        "roundabout_exit_3": "take the 3rd exit",
        "roundabout_exit_4": "take the 4th exit",
        "roundabout_exit_5": "take the 5th exit",
        "roundabout_exit_6": "take the 6th exit",
        "cam_fixed_speed": "fixed speed camera ahead",
        "cam_section": "average speed zone ahead",
        "cam_red_light_speed": "red light and speed camera ahead",
        "cam_red_light": "red light camera ahead",
        "cam_ai": "automated enforcement camera ahead",
        "cam_mobile_speed": "mobile speed trap zone ahead",
        "limit_15": "speed limit 15",
        "limit_20": "speed limit 20",
        "limit_30": "speed limit 30",
        "limit_40": "speed limit 40",
        "limit_50": "speed limit 50",
        "limit_60": "speed limit 60",
        "limit_70": "speed limit 70",
        "limit_80": "speed limit 80",
        "limit_90": "speed limit 90",
        "limit_100": "speed limit 100",
        "limit_110": "speed limit 110",
        "slow_down": "please slow down",
        "section_enter": "entering average speed zone",
        "section_end_approaching": "approaching end of average speed zone",
        "section_ended": "average speed zone ended",
        "section_overspeed_prefix": "overspeeding, slow down to",
        "section_target_20": "20 kilometers per hour",
        "section_target_30": "30 kilometers per hour",
        "section_target_40": "40 kilometers per hour",
        "section_target_50": "50 kilometers per hour",
        "section_target_60": "60 kilometers per hour",
        "section_target_70": "70 kilometers per hour",
        "section_target_80": "80 kilometers per hour",
        "section_target_90": "90 kilometers per hour",
        "section_target_100": "100 kilometers per hour",
        "section_target_110": "110 kilometers per hour",
        "cam_ai_multi": "multiple automated enforcement cameras ahead",
        "ai_red_light": "running a red light",
        "ai_sign_violation": "disobeying traffic signs or markings",
        "ai_pedestrian_yield": "failure to yield to pedestrians",
        "ai_double_white_line": "crossing double solid white lines",
        "ai_improper_turn": "improper turning",
        "ai_scooter_two_stage": "scooter two-stage left turn violation",
        "ai_scooter_box": "occupying scooter waiting box",
        "ai_box_junction": "blocking the intersection",
        "ai_illegal_uturn": "illegal U-turn",
        "ai_noise": "vehicle noise enforcement",
        "ai_double_yellow_line": "crossing double yellow lines",
        "ai_channelization": "crossing channelization markings",
        "drive_safely": "drive safely",
        "reroute": "off route, recalculating",
        "waypoint_reached": "waypoint reached",
        "arrive_action": "arrive at your destination",
        "dest_on_left": "your destination is on the left",
        "dest_on_right": "your destination is on the right",
        "dest_ahead": "your destination is ahead",
        "arrived": "you have arrived at your destination",
        "headlights_on": "please turn on your headlights",
        "sim_start": "simulation started",
        "sim_end": "simulation ended",
        "egg_depart": "Let's roll! Drive safe out there!",
        "egg_arrived": "We made it! Awesome driving!",
        "egg_camera_passed": "Cleared the speed camera safely! Nice job!",
        "egg_overspeed": "Whoa, too fast! Ease off the throttle!",
        "egg_rest_break": "You've been driving for an hour! Time for a quick break!",
        "egg_reroute": "Taking a detour? Recalculating a new route right away!",
        "egg_parking_saved": "Parking spot saved! I've got it locked in!",
        "egg_rain_alert": "Rain is likely at your destination! Don't forget rain gear!"
    ]

    private static let japaneseTextMap: [String: String] = [
        "dist_50m": "50メートル先",
        "dist_100m": "100メートル先",
        "dist_150m": "150メートル先",
        "dist_200m": "200メートル先",
        "dist_300m": "300メートル先",
        "dist_400m": "400メートル先",
        "dist_500m": "500メートル先",
        "dist_600m": "600メートル先",
        "dist_700m": "700メートル先",
        "dist_800m": "800メートル先",
        "dist_900m": "900メートル先",
        "dist_1km": "1キロ先",
        "dist_1_5km": "1.5キロ先",
        "dist_2km": "2キロ先",
        "dist_3km": "3キロ先",
        "dist_4km": "4キロ先",
        "dist_5km": "5キロ先",
        "dist_6km": "6キロ先",
        "dist_7km": "7キロ先",
        "dist_8km": "8キロ先",
        "dist_9km": "9キロ先",
        "dist_10km": "10キロ先",
        "dist_11km": "11キロ先",
        "dist_12km": "12キロ先",
        "dist_13km": "13キロ先",
        "dist_14km": "14キロ先",
        "dist_15km": "15キロ先",
        "dist_16km": "16キロ先",
        "dist_17km": "17キロ先",
        "dist_18km": "18キロ先",
        "dist_19km": "19キロ先",
        "dist_20km": "20キロ先",
        "prefix_at_signal": "信号で",
        "prefix_second_signal": "次の信号を通過し、2つ目の信号で",
        "prefix_after_signal_junction": "信号の次の交差点を",
        "prefix_next_junction": "前方の交差点を",
        "prefix_ahead": "前方",
        "connector_then": "そのあとすぐ",
        "prefix_continue": "このまま",
        "turn_left": "左折です",
        "turn_right": "右折です",
        "turn_slight_left": "斜め左方向です",
        "turn_slight_right": "斜め右方向です",
        "turn_sharp_left": "左後方へ曲がります",
        "turn_sharp_right": "右後方へ曲がります",
        "turn_u": "Uターンです",
        "turn_two_stage_left": "二段階左折です",
        "go_straight": "そのまま直進してください",
        "lane_left": "左側車線を走行してください",
        "lane_right": "右側車線を走行してください",
        "lane_leftmost": "一番左の車線を走行してください",
        "lane_left_two": "左側2車線を走行してください",
        "lane_left_three": "左側3車線を走行してください",
        "lane_rightmost": "一番右の車線を走行してください",
        "lane_right_two": "右側2車線を走行してください",
        "lane_right_three": "右側3車線を走行してください",
        "lane_middle": "中央車線を走行してください",
        "lane_middle_two": "中央2車線を走行してください",
        "lane_middle_three": "中央3車線を走行してください",
        "lane_second_from_left": "左から2番目の車線を走行してください",
        "lane_second_from_right": "右から2番目の車線を走行してください",
        "lane_outer_two": "両側の車線を走行してください",
        "enter_viaduct": "高架道路に入ります",
        "ramp_keep_right": "右方向からランプへ進みます",
        "ramp_keep_left": "左方向からランプへ進みます",
        "ramp_turn_right": "右折してランプへ進みます",
        "ramp_turn_left": "左折してランプへ進みます",
        "ramp_exit_right": "右方向、出口ランプへ進みます",
        "ramp_exit_left": "左方向、出口ランプへ進みます",
        "enter_expressway": "自動車専用道路に入ります",
        "enter_freeway": "高速道路に入ります",
        "exit_freeway": "高速道路を降ります",
        "exit_freeway_left": "左方向から高速道路を降ります",
        "exit_freeway_right": "右方向から高速道路を降ります",
        "enter_expressway_left": "左方向から自動車専用道路に入ります",
        "enter_expressway_right": "右方向から自動車専用道路に入ります",
        "enter_freeway_left": "左方向から高速道路に入ります",
        "enter_freeway_right": "右方向から高速道路に入ります",
        "exit_expressway": "自動車専用道路を降ります",
        "exit_expressway_left": "左方向から自動車専用道路を降ります",
        "exit_expressway_right": "右方向から自動車専用道路を降ります",
        "keep_left": "左方向へ進みます",
        "keep_right": "右方向へ進みます",
        "enter_fast_lane": "本線車道に入ります",
        "enter_slow_lane": "側道・緩速車道に入ります",
        "enter_tunnel": "トンネルに入ります",
        "enter_underpass": "地下道に入ります",
        "roundabout_enter": "ロータリーに入ります",
        "roundabout_exit": "ロータリーを出ます",
        "roundabout_exit_1": "1つ目の出口を出ます",
        "roundabout_exit_2": "2つ目の出口を出ます",
        "roundabout_exit_3": "3つ目の出口を出ます",
        "roundabout_exit_4": "4つ目の出口を出ます",
        "roundabout_exit_5": "5つ目の出口を出ます",
        "roundabout_exit_6": "6つ目の出口を出ます",
        "cam_fixed_speed": "固定式オービスがあります",
        "cam_section": "区間速度取締りがあります",
        "cam_red_light_speed": "信号無視兼速度取締機があります",
        "cam_red_light": "信号無視取締機があります",
        "cam_ai": "AI自動取締りがあります",
        "cam_mobile_speed": "移動式オービス取締り多発エリアです",
        "limit_15": "制限速度は15キロです",
        "limit_20": "制限速度は20キロです",
        "limit_30": "制限速度は30キロです",
        "limit_40": "制限速度は40キロです",
        "limit_50": "制限速度は50キロです",
        "limit_60": "制限速度は60キロです",
        "limit_70": "制限速度は70キロです",
        "limit_80": "制限速度は80キロです",
        "limit_90": "制限速度は90キロです",
        "limit_100": "制限速度は100キロです",
        "limit_110": "制限速度は110キロです",
        "slow_down": "速度を落としてください",
        "section_enter": "区間速度取締りに入ります",
        "section_end_approaching": "まもなく区間速度取締りの終点です",
        "section_ended": "区間速度取締り終了です",
        "section_overspeed_prefix": "速度超過中です、推奨速度は",
        "section_target_20": "時速20キロです",
        "section_target_30": "時速30キロです",
        "section_target_40": "時速40キロです",
        "section_target_50": "時速50キロです",
        "section_target_60": "時速60キロです",
        "section_target_70": "時速70キロです",
        "section_target_80": "時速80キロです",
        "section_target_90": "時速90キロです",
        "section_target_100": "時速100キロです",
        "section_target_110": "時速110キロです",
        "cam_ai_multi": "複合AI自動取締りがあります",
        "ai_red_light": "信号無視",
        "ai_sign_violation": "標識・標示違反",
        "ai_pedestrian_yield": "横断歩道歩行者妨害",
        "ai_double_white_line": "車線変更禁止違反",
        "ai_improper_turn": "右左折方法違反",
        "ai_scooter_two_stage": "原付二段階左折違反",
        "ai_scooter_box": "二輪車待機ゾーン侵入",
        "ai_box_junction": "交差点内停車",
        "ai_illegal_uturn": "転回禁止違反",
        "ai_noise": "騒音取締り",
        "ai_double_yellow_line": "はみ出し通行禁止違反",
        "ai_channelization": "ゼブラゾーン侵入",
        "drive_safely": "安全運転でお進みください",
        "reroute": "ルートを外れました、再探索します",
        "waypoint_reached": "経由地に到着しました",
        "arrive_action": "目的地に到着します",
        "dest_on_left": "目的地は左側です",
        "dest_on_right": "目的地は右側です",
        "dest_ahead": "目的地は前方です",
        "arrived": "目的地に到着しました",
        "headlights_on": "ヘッドライトを点灯してください",
        "sim_start": "シミュレーションを開始します",
        "sim_end": "シミュレーションを終了しました",
        "egg_depart": "出発します！安全運転で行きましょう！",
        "egg_arrived": "目的地に到着しました！運転お疲れさまでした！",
        "egg_camera_passed": "オービスを安全に通過しました！さすがです！",
        "egg_overspeed": "スピードが出すぎています、少し減速しましょう！",
        "egg_rest_break": "連続走行が1時間になりました、そろそろ休憩しましょう！",
        "egg_reroute": "ルートを変更しました、すぐに新しい経路をご案内します！",
        "egg_parking_saved": "駐車場所を記録しました、安心してお出かけください！",
        "egg_rain_alert": "目的地は雨の可能性があります、雨具をお忘れなく！"
    ]

    /// True for playful Easter Egg slots (keys prefixed `egg_`), strictly prohibited on default System TTS
    /// and allowed only via imported custom voice packs or active VOICEVOX `.vvm` packs.
    public static func isEasterEggSlot(_ slotID: String) -> Bool {
        slotID.hasPrefix("egg_")
    }

    public static let zundamonEasterEggTextMap: [String: String] = [
        "egg_depart": "出発するのだ！安全運転で行くのだ！",
        "egg_arrived": "目的地に到着したのだ！運転お疲れさまなのだ！",
        "egg_camera_passed": "オービスを安全に通過したのだ！さすがなのだ！",
        "egg_overspeed": "スピード出しすぎなのだ！ちょっと減速するのだ！",
        "egg_rest_break": "もう1時間走ったのだ！そろそろ休憩するのだ！",
        "egg_reroute": "道を変えたのだ？すぐに新しいルートを探すのだ！",
        "egg_parking_saved": "駐車場所をバッチリ覚えたのだ！安心して行ってくるのだ！",
        "egg_rain_alert": "目的地は雨かもしれないのだ！傘やカッパを忘れないのだ！"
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
        for slotID: String,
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

    public static func defaultText(for slotID: String, language: SHVoiceLanguage = .traditionalChinese) -> String {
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
        return ""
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

    public static func distanceSlotID(forMeters meters: Double) -> String? {
        if meters < 75.0 { return "dist_50m" }
        if meters < 125.0 { return "dist_100m" }
        if meters < 175.0 { return "dist_150m" }
        if meters < 250.0 { return "dist_200m" }
        if meters < 950.0 {
            let hundreds = min(9, max(3, Int((meters / 100.0).rounded())))
            return "dist_\(hundreds * 100)m"
        }
        if meters < 1250.0 { return "dist_1km" }
        if meters < 1750.0 { return "dist_1_5km" }
        let roundedKm = Int((meters / 1000.0).rounded())
        if roundedKm >= 2 && roundedKm <= 20 {
            return "dist_\(roundedKm)km"
        }
        return nil
    }

    public static func roundaboutExitSlotID(for exitNumber: UInt8) -> String? {
        guard exitNumber >= 1 && exitNumber <= 6 else { return nil }
        return "roundabout_exit_\(exitNumber)"
    }

    public static func sectionRecommendedSpeedSlotID(forKmh kmh: Int) -> String? {
        guard kmh >= 20 && kmh <= 110 && kmh % 10 == 0 else { return nil }
        return "section_target_\(kmh)"
    }

    public static func techEnforcementSlotID(forZhItem zhItem: String) -> String? {
        switch zhItem.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "闖紅燈": return "ai_red_light"
        case "未依標誌標線號誌行駛": return "ai_sign_violation"
        case "車輛未禮讓行人": return "ai_pedestrian_yield"
        case "跨越雙白實線": return "ai_double_white_line"
        case "轉彎未依規定": return "ai_improper_turn"
        case "機車未兩段式左轉": return "ai_scooter_two_stage"
        case "佔用機車停等區": return "ai_scooter_box"
        case "未保持路口淨空": return "ai_box_junction"
        case "違規迴轉": return "ai_illegal_uturn"
        case "噪音": return "ai_noise"
        case "跨越雙黃線": return "ai_double_yellow_line"
        case "跨越槽化線": return "ai_channelization"
        default: return nil
        }
    }
}
