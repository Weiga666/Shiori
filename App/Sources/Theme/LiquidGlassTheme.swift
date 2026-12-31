import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

public enum SHFontSizeScale: String, CaseIterable, Codable, Sendable, Identifiable {
    case compact = "compact"
    case standard = "standard"
    case large = "large"
    case extraLarge = "extraLarge"

    public var id: String { rawValue }

    public var multiplier: CGFloat {
        switch self {
        case .compact:    return 0.88
        case .standard:   return 1.00
        case .large:      return 1.14
        case .extraLarge: return 1.28
        }
    }

    public var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .compact:    return .small
        case .standard:   return .large
        case .large:      return .xLarge
        case .extraLarge: return .xxLarge
        }
    }

    public func localizedName(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.compact, .traditionalChinese):    return "較小"
        case (.compact, .english):               return "Small"
        case (.compact, .japanese):              return "小"
        case (.standard, .traditionalChinese):   return "標準"
        case (.standard, .english):              return "Default"
        case (.standard, .japanese):             return "標準"
        case (.large, .traditionalChinese):      return "較大"
        case (.large, .english):                 return "Large"
        case (.large, .japanese):                return "大"
        case (.extraLarge, .traditionalChinese): return "特大"
        case (.extraLarge, .english):            return "XL"
        case (.extraLarge, .japanese):           return "特大"
        }
    }
}

public enum SHInterfaceSizeScale: String, CaseIterable, Codable, Sendable, Identifiable {
    case compact = "compact"
    case standard = "standard"
    case large = "large"
    case extraLarge = "extraLarge"

    public var id: String { rawValue }

    public var multiplier: CGFloat {
        switch self {
        case .compact:    return 0.90
        case .standard:   return 1.00
        case .large:      return 1.12
        case .extraLarge: return 1.22
        }
    }

    public func localizedName(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.compact, .traditionalChinese):    return "精簡"
        case (.compact, .english):               return "Compact"
        case (.compact, .japanese):              return "小"
        case (.standard, .traditionalChinese):   return "標準"
        case (.standard, .english):              return "Default"
        case (.standard, .japanese):             return "標準"
        case (.large, .traditionalChinese):      return "放大"
        case (.large, .english):                 return "Large"
        case (.large, .japanese):                return "大"
        case (.extraLarge, .traditionalChinese): return "特大"
        case (.extraLarge, .english):            return "XL"
        case (.extraLarge, .japanese):           return "特大"
        }
    }
}

public enum SHAutoThemeScheduleMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case off = "off"
    case sunsetToSunrise = "sunset_to_sunrise"
    case customSchedule = "custom_schedule"

    public var id: String { rawValue }

    public func localizedName(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.off, .traditionalChinese):             return "關閉（手動固定）"
        case (.off, .english):                        return "Off (Manual)"
        case (.off, .japanese):                       return "オフ（手動固定）"
        case (.sunsetToSunrise, .traditionalChinese): return "日落至日出（自動計算）"
        case (.sunsetToSunrise, .english):            return "Sunset to Sunrise"
        case (.sunsetToSunrise, .japanese):           return "日の入り〜日の出"
        case (.customSchedule, .traditionalChinese):  return "自訂時段"
        case (.customSchedule, .english):             return "Custom Schedule"
        case (.customSchedule, .japanese):            return "カスタム時間帯"
        }
    }

    public func shortBadge(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.off, _):                               return ""
        case (.sunsetToSunrise, .traditionalChinese): return "日落自動"
        case (.sunsetToSunrise, .english):            return "Auto Sun"
        case (.sunsetToSunrise, .japanese):           return "日の出/入"
        case (.customSchedule, .traditionalChinese):  return "自訂時段"
        case (.customSchedule, .english):             return "Scheduled"
        case (.customSchedule, .japanese):            return "時間指定"
        }
    }
}

/// User-selectable distance multiplier for spoken speed-camera & tech-enforcement alerts.
/// Persisted in UserDefaults / `@AppStorage` under `"shiori.cameraAlertDistanceProfile"`.
public enum SHCameraAlertDistanceProfile: String, CaseIterable, Codable, Sendable, Identifiable {
    case near = "near"
    case standard = "standard"
    case far = "far"

    public static let storageKey = "shiori.cameraAlertDistanceProfile"

    public var id: String { rawValue }

    public var multiplier: Double {
        switch self {
        case .near:     return 0.75
        case .standard: return 1.0
        case .far:      return 1.35
        }
    }

    public func localizedName(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.near, .traditionalChinese):     return "近距（0.75×）"
        case (.near, .english):                return "Near (0.75×)"
        case (.near, .japanese):               return "近距離（0.75×）"
        case (.standard, .traditionalChinese): return "標準（1.0×）"
        case (.standard, .english):            return "Standard (1.0×)"
        case (.standard, .japanese):           return "標準（1.0×）"
        case (.far, .traditionalChinese):      return "遠距（1.35×）"
        case (.far, .english):                 return "Far (1.35×)"
        case (.far, .japanese):                return "遠距離（1.35×）"
        }
    }
}

/// Spoken output style for AI tech-enforcement & red-light intersection cameras.
/// Persisted in UserDefaults / `@AppStorage` under `"shiori.techEnforcementVoiceStyle"`.
public enum SHTechEnforcementVoiceStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case shortVoice = "shortVoice"
    case chimeOnly = "chimeOnly"
    case visualOnly = "visualOnly"

    public static let storageKey = "shiori.techEnforcementVoiceStyle"

    public var id: String { rawValue }

    public func localizedName(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.shortVoice, .traditionalChinese): return "精簡短句（前方科技執法）"
        case (.shortVoice, .english):            return "Short Voice"
        case (.shortVoice, .japanese):           return "短い音声"
        case (.chimeOnly, .traditionalChinese):  return "精簡短音"
        case (.chimeOnly, .english):             return "Chime Only"
        case (.chimeOnly, .japanese):            return "短い効果音のみ"
        case (.visualOnly, .traditionalChinese): return "僅畫面顯示"
        case (.visualOnly, .english):            return "Visual Only"
        case (.visualOnly, .japanese):           return "画面表示のみ"
        }
    }
}

public enum SHThemePreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case glacierWhite = "冰川白"
    case obsidianDark = "曜石黑"
    case auroraCyan = "極光青"
    case racingOrange = "重機競速橘"
    case cyberViolet = "賽博紫"
    case custom = "自由調色盤"

    public var id: String { rawValue }

    public var defaultTintHex: String {
        switch self {
        case .glacierWhite: return "#E8F4FF"
        case .obsidianDark: return "#16202E"
        case .auroraCyan:   return "#00E5FF"
        case .racingOrange: return "#FF6D00"
        case .cyberViolet:  return "#B388FF"
        case .custom:       return "#00E5FF"
        }
    }

    public var defaultRouteGlowHex: String {
        switch self {
        case .glacierWhite: return "#007AFF"
        case .obsidianDark: return "#38BDF8"
        case .auroraCyan:   return "#00F0FF"
        case .racingOrange: return "#FF7A00"
        case .cyberViolet:  return "#C084FC"
        case .custom:       return "#00F0FF"
        }
    }

    public var prefersDarkMap: Bool {
        switch self {
        case .glacierWhite: return false
        case .obsidianDark, .auroraCyan, .racingOrange, .cyberViolet, .custom: return true
        }
    }

    public static var schedulableCases: [SHThemePreset] {
        [.glacierWhite, .obsidianDark, .auroraCyan, .racingOrange, .cyberViolet]
    }
}

/// Req #60 (v1.0.27): Individual Map Rendering Frame-Rate Cap (independent of IMU / 3D / Sleep).
public enum ShioriMapFrameRateCap: Int, CaseIterable, Codable, Sendable, Identifiable {
    case fps30 = 30
    case fps60 = 60
    case fps120 = 120

    public var id: Int { rawValue }
    public var displayLabel: String {
        switch self {
        case .fps30:  return "30 FPS"
        case .fps60:  return "60 FPS"
        case .fps120: return "120 FPS"
        }
    }
}

/// Req #60 (v1.0.27): Individual IMU & Barometer Sampling Frequency (independent of Map FPS).
public enum SHImuSamplingRate: Int, CaseIterable, Codable, Sendable, Identifiable {
    case hz2 = 2
    case hz5 = 5
    case hz10 = 10

    public var id: Int { rawValue }
    public var displayLabel: String { "\(rawValue) Hz" }
    public var intervalSeconds: TimeInterval {
        switch self {
        case .hz2:  return 0.5
        case .hz5:  return 0.2
        case .hz10: return 0.1
        }
    }
}

/// Req #60 (v1.0.27): Value snapshot of all independent performance & power controls passed to MapLibre & SensorFusion.
public struct SHPerformanceSettings: Equatable, Sendable {
    public var mapFrameRateCap: ShioriMapFrameRateCap
    public var enableStationaryFrameRateDrop: Bool
    public var enableThermalFrameRateThrottle: Bool
    public var enable3DBuildings: Bool
    public var imuSamplingRate: SHImuSamplingRate
    public var keepScreenAwakeWhileIdle: Bool

    public init(
        mapFrameRateCap: ShioriMapFrameRateCap = .fps60,
        enableStationaryFrameRateDrop: Bool = true,
        enableThermalFrameRateThrottle: Bool = true,
        enable3DBuildings: Bool = true,
        imuSamplingRate: SHImuSamplingRate = .hz5,
        keepScreenAwakeWhileIdle: Bool = true
    ) {
        self.mapFrameRateCap = mapFrameRateCap
        self.enableStationaryFrameRateDrop = enableStationaryFrameRateDrop
        self.enableThermalFrameRateThrottle = enableThermalFrameRateThrottle
        self.enable3DBuildings = enable3DBuildings
        self.imuSamplingRate = imuSamplingRate
        self.keepScreenAwakeWhileIdle = keepScreenAwakeWhileIdle
    }
}

/// Legacy Quick-Apply Performance Presets (Req #16 / Req #60):
/// Users can still tap a preset to bulk-fill all independent performance switches, then fine-tune any option separately.
public enum SHPerformanceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case powerSaver = "省電預設"
    case balanced = "一般預設"
    case highRefresh = "高幀率預設"

    public var id: String { rawValue }

    public var presetSettings: SHPerformanceSettings {
        switch self {
        case .powerSaver:
            return SHPerformanceSettings(
                mapFrameRateCap: .fps30,
                enableStationaryFrameRateDrop: true,
                enableThermalFrameRateThrottle: true,
                enable3DBuildings: false,
                imuSamplingRate: .hz2,
                keepScreenAwakeWhileIdle: false
            )
        case .balanced:
            return SHPerformanceSettings(
                mapFrameRateCap: .fps60,
                enableStationaryFrameRateDrop: true,
                enableThermalFrameRateThrottle: true,
                enable3DBuildings: true,
                imuSamplingRate: .hz5,
                keepScreenAwakeWhileIdle: true
            )
        case .highRefresh:
            return SHPerformanceSettings(
                mapFrameRateCap: .fps120,
                enableStationaryFrameRateDrop: false,
                enableThermalFrameRateThrottle: true,
                enable3DBuildings: true,
                imuSamplingRate: .hz10,
                keepScreenAwakeWhileIdle: true
            )
        }
    }

    public static func fromLegacyRawValue(_ raw: String) -> SHPerformanceMode? {
        switch raw {
        case "省電模式", "省電預設": return .powerSaver
        case "一般模式", "一般預設": return .balanced
        case "高幀率模式", "高幀率預設": return .highRefresh
        default: return nil
        }
    }
}

/// Manages iOS 26 Liquid Glass visual appearance, 3-dimensional custom color wheel
/// (Glass Tint, Glass Opacity, Route Glow), per-vehicle auto-switching, 0.6s tunnel anti-glare transition,
/// and noon handlebar sunlight high-contrast mode.
@MainActor
@Observable
public final class ThemeManager {
    public var selectedPreset: SHThemePreset {
        didSet { applyPresetIfNeeded(); persist() }
    }
    public var glassTintColor: Color { didSet { persist() } }
    public var routeGlowColor: Color { didSet { persist() } }
    public var glassOpacity: Double { didSet { persist() } }           // 0.25 ... 0.92
    public var autoSwitchByVehicle: Bool { didSet { persist() } }
    /// Automatic time-of-day theme switching (off / offline solar sunset-to-sunrise / custom schedule)
    public var autoThemeScheduleMode: SHAutoThemeScheduleMode {
        didSet {
            persist()
            if !isReloadingFromDefaults {
                evaluateScheduledThemeIfNeeded(animated: true)
                startOrStopScheduleTimer()
            }
        }
    }
    public var dayThemePreset: SHThemePreset {
        didSet {
            persist()
            if !isReloadingFromDefaults { evaluateScheduledThemeIfNeeded(animated: true) }
        }
    }
    public var nightThemePreset: SHThemePreset {
        didSet {
            persist()
            if !isReloadingFromDefaults { evaluateScheduledThemeIfNeeded(animated: true) }
        }
    }
    /// Minutes from local midnight (0...1439). Default 06:30 (390) -> Day, 18:00 (1080) -> Night.
    public var dayStartMinuteOfDay: Int {
        didSet {
            persist()
            if !isReloadingFromDefaults { evaluateScheduledThemeIfNeeded(animated: true) }
        }
    }
    public var nightStartMinuteOfDay: Int {
        didSet {
            persist()
            if !isReloadingFromDefaults { evaluateScheduledThemeIfNeeded(animated: true) }
        }
    }
    public private(set) var isCurrentlyNightScheduleSlot: Bool = false
    public var isSunlightHighContrast: Bool { didSet { persist() } }
    public var isGloveLargeButtonMode: Bool { didSet { persist() } }
    /// User-configurable text size scale (`較小` / `標準` / `較大` / `特大`), persisted under `"shiori.ui.fontScale"`.
    public var fontSizeScale: SHFontSizeScale { didSet { persist() } }
    /// User-configurable HUD / control interface scale (`精簡` / `標準` / `放大` / `特大`), persisted under `"shiori.ui.interfaceScale"`.
    public var interfaceSizeScale: SHInterfaceSizeScale { didSet { persist() } }
    public var autoRecenterMapAfterPan: Bool { didSet { persist() } }     // DEF-10a: 8s auto-recenter vs manual button only
    public var autoDetectClipboardLinks: Bool { didSet { persist() } }    // DEF-11b: Silent detectPatterns toggle
    public var showOfflineTrafficOverlay: Bool { didSet { persist() } }   // Req #67 (v1.0.29): Tasteful offline traffic overlay
    public var enableImmersive3DNavCamera: Bool {
        didSet {
            if enableImmersive3DNavCamera && !enable3DBuildings && !isReloadingFromDefaults {
                enable3DBuildings = true
            }
            persist()
        }
    }
    public var autoHideHudControls: Bool { didSet { persist() } }         // Req #65 (v1.0.29): Auto-hide non-essential HUD buttons
    /// Req #74 & #75 (v1.0.32–v1.0.33): Independent UI display language (`繁體中文` / `English` / `日本語`, decoupled from voice language!)
    public var appLanguage: SHAppLanguage { didSet { persist() } }

    // Shiori customizable alert & guidance toggles (persisted under "shiori.alert.*" -> auto-included in .sbak!)
    public var enableFixedCameraAlerts: Bool { didSet { persist() } }
    public var enableTechEnforcementAlerts: Bool { didSet { persist() } }
    public var enableSectionSpeedAlerts: Bool { didSet { persist() } }
    public var enableFreewayLaneSpeedAdvisory: Bool { didSet { persist() } }
    public var cameraAlertDistanceProfile: SHCameraAlertDistanceProfile { didSet { persist() } }
    public var techEnforcementVoiceStyle: SHTechEnforcementVoiceStyle { didSet { persist() } }
    public var enableJunctionRealViewPopup: Bool { didSet { persist() } }
    public var junctionFallbackMode: SHJunctionFallbackMode { didSet { persist() } }
    public var junctionTriggerScope: SHJunctionTriggerScope { didSet { persist() } }
    public var junctionTriggerTiming: SHJunctionTriggerTiming { didSet { persist() } }
    public var enableVoiceGuidance: Bool { didSet { persist() } }
    // Granular voice prompt category switches (persisted under "shiori.alert.voice.*" -> auto-included in .sbak!)
    // Group 1: Enforcement, Speed Camera & Overspeed Voice/Audio
    public var enableEnforcementVoiceGroup: Bool { didSet { persist() } }
    public var enableSpeedCameraVoice: Bool { didSet { persist() } }
    public var enableTechEnforcementVoice: Bool { didSet { persist() } }
    public var enableSectionSpeedVoice: Bool { didSet { persist() } }
    public var enableOverspeedVoice: Bool { didSet { persist() } }
    public var enableCameraPassedChime: Bool { didSet { persist() } }
    // Group 2: Navigation Guidance Voice
    public var enableNavigationVoiceGroup: Bool { didSet { persist() } }
    public var enableTurnGuidanceVoice: Bool { didSet { persist() } }
    public var enableLaneGuidanceVoice: Bool { didSet { persist() } }
    public var enableRerouteVoicePrompt: Bool { didSet { persist() } }     // Req #26: Default OFF; user can opt in
    public var enableOverspeedWarning: Bool { didSet { persist() } }
    public var overspeedToleranceKmh: Int { didSet { persist() } }         // 0, 5, 10 km/h

    // Effective granular voice gates (master toggle × category group × fine-grained item)
    public var canSpeakSpeedCamera: Bool {
        enableVoiceGuidance && enableEnforcementVoiceGroup && enableSpeedCameraVoice
    }
    public var canSpeakTechEnforcement: Bool {
        enableVoiceGuidance && enableEnforcementVoiceGroup && enableTechEnforcementVoice
    }
    public var canSpeakSectionSpeed: Bool {
        enableVoiceGuidance && enableEnforcementVoiceGroup && enableSectionSpeedVoice
    }
    public var canSpeakOverspeedAlert: Bool {
        enableVoiceGuidance && enableOverspeedWarning && enableEnforcementVoiceGroup && enableOverspeedVoice
    }
    public var canPlayCameraPassedChime: Bool {
        enableVoiceGuidance && enableEnforcementVoiceGroup && enableCameraPassedChime
    }
    public var canSpeakTurnGuidance: Bool {
        enableVoiceGuidance && enableNavigationVoiceGroup && enableTurnGuidanceVoice
    }
    public var canSpeakLaneGuidance: Bool {
        enableVoiceGuidance && enableNavigationVoiceGroup && enableTurnGuidanceVoice && enableLaneGuidanceVoice
    }
    public var canSpeakReroute: Bool {
        enableVoiceGuidance && enableNavigationVoiceGroup && enableRerouteVoicePrompt
    }
    public var canSpeakEasterEgg: Bool {
        enableVoiceGuidance && enableNavigationVoiceGroup
    }

    public func canSpeakCamera(_ type: SHCameraType) -> Bool {
        switch type {
        case .sectionStart, .sectionEnd:
            return canSpeakSectionSpeed
        case .redLight, .redLightSpeed, .aiEnforcement:
            return canSpeakTechEnforcement
        case .fixedSpeed, .mobileSpeed:
            return canSpeakSpeedCamera
        }
    }
    // Req #60 (v1.0.27): Independent granular performance & power settings (all persisted under "shiori.perf.*")
    public var mapFrameRateCap: ShioriMapFrameRateCap { didSet { persist() } }
    public var enableStationaryFrameRateDrop: Bool { didSet { persist() } }
    public var enableThermalFrameRateThrottle: Bool { didSet { persist() } }
    public var enable3DBuildings: Bool { didSet { persist() } }
    public var imuSamplingRate: SHImuSamplingRate { didSet { persist() } }
    public var keepScreenAwakeWhileIdle: Bool { didSet { persist() } }

    public var performanceSettings: SHPerformanceSettings {
        SHPerformanceSettings(
            mapFrameRateCap: mapFrameRateCap,
            enableStationaryFrameRateDrop: enableStationaryFrameRateDrop,
            enableThermalFrameRateThrottle: enableThermalFrameRateThrottle,
            enable3DBuildings: enable3DBuildings,
            imuSamplingRate: imuSamplingRate,
            keepScreenAwakeWhileIdle: keepScreenAwakeWhileIdle
        )
    }

    public var performanceSummaryText: String {
        let bld: String
        let awake: String
        switch appLanguage {
        case .traditionalChinese:
            bld = enable3DBuildings ? "3D建築開" : "3D建築關"
            awake = keepScreenAwakeWhileIdle ? "全程常亮" : "待機休眠"
        case .english:
            bld = enable3DBuildings ? "3D On" : "3D Off"
            awake = keepScreenAwakeWhileIdle ? "Always Awake" : "Idle Sleep"
        case .japanese:
            bld = enable3DBuildings ? "3D建物オン" : "3D建物オフ"
            awake = keepScreenAwakeWhileIdle ? "常時点灯" : "待機スリープ"
        }
        return "\(mapFrameRateCap.displayLabel) • IMU \(imuSamplingRate.displayLabel) • \(bld) • \(awake)"
    }

    public func applyPerformancePreset(_ mode: SHPerformanceMode) {
        let p = mode.presetSettings
        isReloadingFromDefaults = true
        self.mapFrameRateCap = p.mapFrameRateCap
        self.enableStationaryFrameRateDrop = p.enableStationaryFrameRateDrop
        self.enableThermalFrameRateThrottle = p.enableThermalFrameRateThrottle
        self.enable3DBuildings = p.enable3DBuildings
        self.imuSamplingRate = p.imuSamplingRate
        self.keepScreenAwakeWhileIdle = p.keepScreenAwakeWhileIdle
        isReloadingFromDefaults = false
        persist()
    }

    /// Automatically driven by `SensorFusionActor` / `NavSessionActor` when entering `isTunnel == true`
    public private(set) var isTunnelDarkActive: Bool = false
    /// Custom top-down 3D vehicle puck image filename inside `SHVehicleModelStore.modelsDirectory` (nil = default arrow).
    public var activeCustomPuckFileName: String? = nil
    /// Monotonically bumped whenever the active puck PNG changes on disk (e.g. yaw re-render or model swap).
    public var customPuckVersionStamp: Int = 0
    @ObservationIgnored private var isReloadingFromDefaults: Bool = false
    @ObservationIgnored private var scheduleTimerTask: Task<Void, Never>? = nil
    @ObservationIgnored private var significantTimeObserver: NSObjectProtocol? = nil
    @ObservationIgnored private var lastSunLatitude: Double = 23.7
    @ObservationIgnored private var lastSunLongitude: Double = 121.0

    public func setActiveCustomPuck(fileName: String?) {
        let normalized = (fileName?.isEmpty == false) ? fileName : nil
        activeCustomPuckFileName = normalized
        customPuckVersionStamp &+= 1
        if let normalized {
            UserDefaults.standard.set(normalized, forKey: "shiori.vehicle.activePuckFileName")
        } else {
            UserDefaults.standard.removeObject(forKey: "shiori.vehicle.activePuckFileName")
        }
    }

    /// Per-vehicle bound presets so riders instantly distinguish Car vs BigBike vs Scooter road rights!
    public var vehicleThemeBinding: [SHVehicleMode: SHThemePreset] = [
        .car: .auroraCyan,
        .bigBike: .racingOrange,
        .scooter: .cyberViolet
    ]

    public init() {
        let savedPreset = UserDefaults.standard.string(forKey: "shiori.theme.preset")
            .flatMap(SHThemePreset.init(rawValue:)) ?? .auroraCyan
        self.selectedPreset = savedPreset
        self.glassTintColor = Color(hex: UserDefaults.standard.string(forKey: "shiori.theme.tintHex") ?? savedPreset.defaultTintHex)
        self.routeGlowColor = Color(hex: UserDefaults.standard.string(forKey: "shiori.theme.glowHex") ?? savedPreset.defaultRouteGlowHex)
        let op = UserDefaults.standard.double(forKey: "shiori.theme.opacity")
        self.glassOpacity = (op > 0.1) ? op : 0.58
        self.autoSwitchByVehicle = UserDefaults.standard.object(forKey: "shiori.theme.autoVehicle") as? Bool ?? true
        self.autoThemeScheduleMode = UserDefaults.standard.string(forKey: "shiori.theme.autoScheduleMode")
            .flatMap(SHAutoThemeScheduleMode.init(rawValue:)) ?? .off
        let savedDayPreset = UserDefaults.standard.string(forKey: "shiori.theme.dayPreset")
            .flatMap(SHThemePreset.init(rawValue:)) ?? .glacierWhite
        self.dayThemePreset = (savedDayPreset == .custom) ? .glacierWhite : savedDayPreset
        let savedNightPreset = UserDefaults.standard.string(forKey: "shiori.theme.nightPreset")
            .flatMap(SHThemePreset.init(rawValue:)) ?? .auroraCyan
        self.nightThemePreset = (savedNightPreset == .custom) ? .auroraCyan : savedNightPreset
        let savedDayMin = UserDefaults.standard.object(forKey: "shiori.theme.dayStartMin") as? Int
        self.dayStartMinuteOfDay = (savedDayMin != nil) ? max(0, min(1439, savedDayMin!)) : 390
        let savedNightMin = UserDefaults.standard.object(forKey: "shiori.theme.nightStartMin") as? Int
        self.nightStartMinuteOfDay = (savedNightMin != nil) ? max(0, min(1439, savedNightMin!)) : 1080
        self.isSunlightHighContrast = UserDefaults.standard.bool(forKey: "shiori.theme.sunlightHC")
        self.isGloveLargeButtonMode = UserDefaults.standard.bool(forKey: "shiori.theme.gloveMode")
        self.fontSizeScale = UserDefaults.standard.string(forKey: "shiori.ui.fontScale")
            .flatMap(SHFontSizeScale.init(rawValue:)) ?? .standard
        self.interfaceSizeScale = UserDefaults.standard.string(forKey: "shiori.ui.interfaceScale")
            .flatMap(SHInterfaceSizeScale.init(rawValue:)) ?? .standard
        self.autoRecenterMapAfterPan = UserDefaults.standard.object(forKey: "shiori.theme.autoRecenter") as? Bool ?? true
        self.autoDetectClipboardLinks = UserDefaults.standard.object(forKey: "shiori.theme.clipboardDetect") as? Bool ?? true
        self.showOfflineTrafficOverlay = UserDefaults.standard.object(forKey: "shiori.map.showOfflineTraffic") as? Bool ?? true
        self.enableImmersive3DNavCamera = UserDefaults.standard.object(forKey: "shiori.map.immersive3DCamera") as? Bool ?? false
        self.autoHideHudControls = UserDefaults.standard.object(forKey: "shiori.ui.autoHideHud") as? Bool ?? true
        let savedUiLang = UserDefaults.standard.string(forKey: "shiori.ui.language")
            .flatMap(SHAppLanguage.init(rawValue:)) ?? .traditionalChinese
        let currentAppleLang = (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String])?.first ?? ""
        let lastSyncedAppleLang = UserDefaults.standard.string(forKey: "shiori.ui.lastSyncedAppleLang") ?? ""
        if !lastSyncedAppleLang.isEmpty,
           !currentAppleLang.isEmpty,
           currentAppleLang.lowercased() != lastSyncedAppleLang.lowercased(),
           let iosPicked = Self.mapSystemLanguageTag(currentAppleLang) {
            self.appLanguage = iosPicked
            UserDefaults.standard.set(iosPicked.rawValue, forKey: "shiori.ui.language")
            UserDefaults.standard.set(currentAppleLang, forKey: "shiori.ui.lastSyncedAppleLang")
        } else {
            self.appLanguage = savedUiLang
            Self.syncSystemLanguageDefaults(savedUiLang)
        }

        self.enableFixedCameraAlerts = UserDefaults.standard.object(forKey: "shiori.alert.fixedCamera") as? Bool ?? true
        self.enableTechEnforcementAlerts = UserDefaults.standard.object(forKey: "shiori.alert.techEnforcement") as? Bool ?? true
        self.enableSectionSpeedAlerts = UserDefaults.standard.object(forKey: "shiori.alert.sectionSpeed") as? Bool ?? true
        self.enableFreewayLaneSpeedAdvisory = UserDefaults.standard.object(forKey: "shiori.alert.freewayLaneSpeed") as? Bool ?? true
        self.cameraAlertDistanceProfile = UserDefaults.standard.string(forKey: SHCameraAlertDistanceProfile.storageKey)
            .flatMap(SHCameraAlertDistanceProfile.init(rawValue:)) ?? .standard
        self.techEnforcementVoiceStyle = UserDefaults.standard.string(forKey: SHTechEnforcementVoiceStyle.storageKey)
            .flatMap(SHTechEnforcementVoiceStyle.init(rawValue:)) ?? .shortVoice
        self.enableJunctionRealViewPopup = UserDefaults.standard.object(forKey: "shiori.alert.junctionPopup") as? Bool ?? true
        self.junctionFallbackMode = Self.resolveMigratedJunctionFallbackMode(defaults: UserDefaults.standard)
        self.junctionTriggerScope = UserDefaults.standard.string(forKey: "shiori.alert.junctionTriggerScope")
            .flatMap(SHJunctionTriggerScope.init(rawValue:)) ?? .highwaysAndComplex
        self.junctionTriggerTiming = UserDefaults.standard.string(forKey: "shiori.alert.junctionTriggerTiming")
            .flatMap(SHJunctionTriggerTiming.init(rawValue:)) ?? .standard
        self.enableVoiceGuidance = UserDefaults.standard.object(forKey: "shiori.alert.voiceGuidance") as? Bool ?? true
        self.enableEnforcementVoiceGroup = UserDefaults.standard.object(forKey: "shiori.alert.voice.enforcementGroup") as? Bool ?? true
        self.enableSpeedCameraVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.speedCamera") as? Bool ?? true
        self.enableTechEnforcementVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.techEnforcement") as? Bool ?? true
        self.enableSectionSpeedVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.sectionSpeed") as? Bool ?? true
        self.enableOverspeedVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.overspeed") as? Bool ?? true
        self.enableCameraPassedChime = UserDefaults.standard.object(forKey: "shiori.alert.voice.cameraPassedChime") as? Bool ?? true
        self.enableNavigationVoiceGroup = UserDefaults.standard.object(forKey: "shiori.alert.voice.navigationGroup") as? Bool ?? true
        self.enableTurnGuidanceVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.turnGuidance") as? Bool ?? true
        self.enableLaneGuidanceVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.laneGuidance") as? Bool ?? true
        self.enableRerouteVoicePrompt = UserDefaults.standard.object(forKey: "shiori.alert.rerouteVoice") as? Bool ?? false
        self.enableOverspeedWarning = UserDefaults.standard.object(forKey: "shiori.alert.overspeedWarning") as? Bool ?? true
        // New Req #9: Default overspeed grace tolerance is +10 km/h (Taiwan enforcement tolerance)
        let tol = UserDefaults.standard.object(forKey: "shiori.alert.overspeedToleranceV2") as? Int ?? 10
        self.overspeedToleranceKmh = tol
        let legacyFallback = (UserDefaults.standard.string(forKey: "shiori.perf.mode")
            .flatMap(SHPerformanceMode.fromLegacyRawValue) ?? .balanced).presetSettings
        let savedFps = (UserDefaults.standard.object(forKey: "shiori.perf.fpsCap") as? Int)
            .flatMap(ShioriMapFrameRateCap.init(rawValue:))
        self.mapFrameRateCap = savedFps ?? legacyFallback.mapFrameRateCap
        self.enableStationaryFrameRateDrop = UserDefaults.standard.object(forKey: "shiori.perf.stationaryFpsDrop") as? Bool
            ?? legacyFallback.enableStationaryFrameRateDrop
        self.enableThermalFrameRateThrottle = UserDefaults.standard.object(forKey: "shiori.perf.thermalFpsThrottle") as? Bool
            ?? legacyFallback.enableThermalFrameRateThrottle
        self.enable3DBuildings = UserDefaults.standard.object(forKey: "shiori.perf.buildings3D") as? Bool
            ?? legacyFallback.enable3DBuildings
        let savedImu = (UserDefaults.standard.object(forKey: "shiori.perf.imuRateHz") as? Int)
            .flatMap(SHImuSamplingRate.init(rawValue:))
        self.imuSamplingRate = savedImu ?? legacyFallback.imuSamplingRate
        self.keepScreenAwakeWhileIdle = UserDefaults.standard.object(forKey: "shiori.perf.keepAwakeIdle") as? Bool
            ?? legacyFallback.keepScreenAwakeWhileIdle
        let savedPuck = UserDefaults.standard.string(forKey: "shiori.vehicle.activePuckFileName")
        self.activeCustomPuckFileName = (savedPuck?.isEmpty == false) ? savedPuck : nil
        evaluateScheduledThemeIfNeeded(animated: false)
        startOrStopScheduleTimer()
    }

    /// Hot-reloads all persisted theme, alert, and performance settings immediately after `.sbak` restore.
    public func reloadFromUserDefaults() {
        isReloadingFromDefaults = true
        defer { isReloadingFromDefaults = false }
        let savedPreset = UserDefaults.standard.string(forKey: "shiori.theme.preset")
            .flatMap(SHThemePreset.init(rawValue:)) ?? .auroraCyan
        self.selectedPreset = savedPreset
        self.glassTintColor = Color(hex: UserDefaults.standard.string(forKey: "shiori.theme.tintHex") ?? savedPreset.defaultTintHex)
        self.routeGlowColor = Color(hex: UserDefaults.standard.string(forKey: "shiori.theme.glowHex") ?? savedPreset.defaultRouteGlowHex)
        let op = UserDefaults.standard.double(forKey: "shiori.theme.opacity")
        self.glassOpacity = (op > 0.1) ? op : 0.58
        self.autoSwitchByVehicle = UserDefaults.standard.object(forKey: "shiori.theme.autoVehicle") as? Bool ?? true
        self.autoThemeScheduleMode = UserDefaults.standard.string(forKey: "shiori.theme.autoScheduleMode")
            .flatMap(SHAutoThemeScheduleMode.init(rawValue:)) ?? .off
        let savedDayPreset = UserDefaults.standard.string(forKey: "shiori.theme.dayPreset")
            .flatMap(SHThemePreset.init(rawValue:)) ?? .glacierWhite
        self.dayThemePreset = (savedDayPreset == .custom) ? .glacierWhite : savedDayPreset
        let savedNightPreset = UserDefaults.standard.string(forKey: "shiori.theme.nightPreset")
            .flatMap(SHThemePreset.init(rawValue:)) ?? .auroraCyan
        self.nightThemePreset = (savedNightPreset == .custom) ? .auroraCyan : savedNightPreset
        let savedDayMin = UserDefaults.standard.object(forKey: "shiori.theme.dayStartMin") as? Int
        self.dayStartMinuteOfDay = (savedDayMin != nil) ? max(0, min(1439, savedDayMin!)) : 390
        let savedNightMin = UserDefaults.standard.object(forKey: "shiori.theme.nightStartMin") as? Int
        self.nightStartMinuteOfDay = (savedNightMin != nil) ? max(0, min(1439, savedNightMin!)) : 1080
        self.isSunlightHighContrast = UserDefaults.standard.bool(forKey: "shiori.theme.sunlightHC")
        self.isGloveLargeButtonMode = UserDefaults.standard.bool(forKey: "shiori.theme.gloveMode")
        self.fontSizeScale = UserDefaults.standard.string(forKey: "shiori.ui.fontScale")
            .flatMap(SHFontSizeScale.init(rawValue:)) ?? .standard
        self.interfaceSizeScale = UserDefaults.standard.string(forKey: "shiori.ui.interfaceScale")
            .flatMap(SHInterfaceSizeScale.init(rawValue:)) ?? .standard
        self.autoRecenterMapAfterPan = UserDefaults.standard.object(forKey: "shiori.theme.autoRecenter") as? Bool ?? true
        self.autoDetectClipboardLinks = UserDefaults.standard.object(forKey: "shiori.theme.clipboardDetect") as? Bool ?? true
        self.showOfflineTrafficOverlay = UserDefaults.standard.object(forKey: "shiori.map.showOfflineTraffic") as? Bool ?? true
        self.enableImmersive3DNavCamera = UserDefaults.standard.object(forKey: "shiori.map.immersive3DCamera") as? Bool ?? false
        self.autoHideHudControls = UserDefaults.standard.object(forKey: "shiori.ui.autoHideHud") as? Bool ?? true
        let savedUiLang = UserDefaults.standard.string(forKey: "shiori.ui.language")
            .flatMap(SHAppLanguage.init(rawValue:)) ?? .traditionalChinese
        let currentAppleLang = (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String])?.first ?? ""
        let lastSyncedAppleLang = UserDefaults.standard.string(forKey: "shiori.ui.lastSyncedAppleLang") ?? ""
        if !lastSyncedAppleLang.isEmpty,
           !currentAppleLang.isEmpty,
           currentAppleLang.lowercased() != lastSyncedAppleLang.lowercased(),
           let iosPicked = Self.mapSystemLanguageTag(currentAppleLang) {
            self.appLanguage = iosPicked
            UserDefaults.standard.set(iosPicked.rawValue, forKey: "shiori.ui.language")
            UserDefaults.standard.set(currentAppleLang, forKey: "shiori.ui.lastSyncedAppleLang")
        } else {
            self.appLanguage = savedUiLang
            Self.syncSystemLanguageDefaults(savedUiLang)
        }

        self.enableFixedCameraAlerts = UserDefaults.standard.object(forKey: "shiori.alert.fixedCamera") as? Bool ?? true
        self.enableTechEnforcementAlerts = UserDefaults.standard.object(forKey: "shiori.alert.techEnforcement") as? Bool ?? true
        self.enableSectionSpeedAlerts = UserDefaults.standard.object(forKey: "shiori.alert.sectionSpeed") as? Bool ?? true
        self.enableFreewayLaneSpeedAdvisory = UserDefaults.standard.object(forKey: "shiori.alert.freewayLaneSpeed") as? Bool ?? true
        self.cameraAlertDistanceProfile = UserDefaults.standard.string(forKey: SHCameraAlertDistanceProfile.storageKey)
            .flatMap(SHCameraAlertDistanceProfile.init(rawValue:)) ?? .standard
        self.techEnforcementVoiceStyle = UserDefaults.standard.string(forKey: SHTechEnforcementVoiceStyle.storageKey)
            .flatMap(SHTechEnforcementVoiceStyle.init(rawValue:)) ?? .shortVoice
        self.enableJunctionRealViewPopup = UserDefaults.standard.object(forKey: "shiori.alert.junctionPopup") as? Bool ?? true
        self.junctionFallbackMode = UserDefaults.standard.string(forKey: "shiori.alert.junctionFallbackMode")
            .flatMap(SHJunctionFallbackMode.init(rawValue:)) ?? .firstPerson3D
        self.enableVoiceGuidance = UserDefaults.standard.object(forKey: "shiori.alert.voiceGuidance") as? Bool ?? true
        self.enableEnforcementVoiceGroup = UserDefaults.standard.object(forKey: "shiori.alert.voice.enforcementGroup") as? Bool ?? true
        self.enableSpeedCameraVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.speedCamera") as? Bool ?? true
        self.enableTechEnforcementVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.techEnforcement") as? Bool ?? true
        self.enableSectionSpeedVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.sectionSpeed") as? Bool ?? true
        self.enableOverspeedVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.overspeed") as? Bool ?? true
        self.enableCameraPassedChime = UserDefaults.standard.object(forKey: "shiori.alert.voice.cameraPassedChime") as? Bool ?? true
        self.enableNavigationVoiceGroup = UserDefaults.standard.object(forKey: "shiori.alert.voice.navigationGroup") as? Bool ?? true
        self.enableTurnGuidanceVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.turnGuidance") as? Bool ?? true
        self.enableLaneGuidanceVoice = UserDefaults.standard.object(forKey: "shiori.alert.voice.laneGuidance") as? Bool ?? true
        self.enableRerouteVoicePrompt = UserDefaults.standard.object(forKey: "shiori.alert.rerouteVoice") as? Bool ?? false
        self.enableOverspeedWarning = UserDefaults.standard.object(forKey: "shiori.alert.overspeedWarning") as? Bool ?? true
        let tol = UserDefaults.standard.object(forKey: "shiori.alert.overspeedToleranceV2") as? Int ?? 10
        self.overspeedToleranceKmh = tol
        let legacyFallback = (UserDefaults.standard.string(forKey: "shiori.perf.mode")
            .flatMap(SHPerformanceMode.fromLegacyRawValue) ?? .balanced).presetSettings
        let savedFps = (UserDefaults.standard.object(forKey: "shiori.perf.fpsCap") as? Int)
            .flatMap(ShioriMapFrameRateCap.init(rawValue:))
        self.mapFrameRateCap = savedFps ?? legacyFallback.mapFrameRateCap
        self.enableStationaryFrameRateDrop = UserDefaults.standard.object(forKey: "shiori.perf.stationaryFpsDrop") as? Bool
            ?? legacyFallback.enableStationaryFrameRateDrop
        self.enableThermalFrameRateThrottle = UserDefaults.standard.object(forKey: "shiori.perf.thermalFpsThrottle") as? Bool
            ?? legacyFallback.enableThermalFrameRateThrottle
        self.enable3DBuildings = UserDefaults.standard.object(forKey: "shiori.perf.buildings3D") as? Bool
            ?? legacyFallback.enable3DBuildings
        let savedImu = (UserDefaults.standard.object(forKey: "shiori.perf.imuRateHz") as? Int)
            .flatMap(SHImuSamplingRate.init(rawValue:))
        self.imuSamplingRate = savedImu ?? legacyFallback.imuSamplingRate
        self.keepScreenAwakeWhileIdle = UserDefaults.standard.object(forKey: "shiori.perf.keepAwakeIdle") as? Bool
            ?? legacyFallback.keepScreenAwakeWhileIdle
        let savedPuck = UserDefaults.standard.string(forKey: "shiori.vehicle.activePuckFileName")
        self.activeCustomPuckFileName = (savedPuck?.isEmpty == false) ? savedPuck : nil
        self.customPuckVersionStamp &+= 1
        evaluateScheduledThemeIfNeeded(animated: false)
        startOrStopScheduleTimer()
    }

    public func onVehicleModeChanged(_ vehicle: SHVehicleMode) {
        VehicleManagerSheetView.syncCustomPuck(for: vehicle, theme: self)
        guard autoSwitchByVehicle, autoThemeScheduleMode == .off, let target = vehicleThemeBinding[vehicle] else { return }
        withAnimation(.spring(duration: 0.45)) {
            selectedPreset = target
            glassTintColor = Color(hex: target.defaultTintHex)
            routeGlowColor = Color(hex: target.defaultRouteGlowHex)
        }
    }

    /// Evaluates the active time-of-day schedule (offline solar sunset/sunrise or custom clock window)
    /// and smoothly applies `dayThemePreset` or `nightThemePreset` when transitioning slots.
    public func evaluateScheduledThemeIfNeeded(
        latitude: Double? = nil,
        longitude: Double? = nil,
        now: Date = Date(),
        animated: Bool = true
    ) {
        if let lat = latitude, let lon = longitude, lat.isFinite, lon.isFinite, lat.magnitude <= 85.0, lon.magnitude <= 180.0, !(lat == 0.0 && lon == 0.0) {
            lastSunLatitude = lat
            lastSunLongitude = lon
        }
        guard autoThemeScheduleMode != .off else { return }

        let (startDayMin, startNightMin) = effectiveScheduleMinutes(for: now)
        let cal = Calendar.current
        let comps = cal.dateComponents([.hour, .minute], from: now)
        let nowMin = (comps.hour ?? 12) * 60 + (comps.minute ?? 0)

        let isNight: Bool
        if startDayMin < startNightMin {
            isNight = (nowMin < startDayMin) || (nowMin >= startNightMin)
        } else if startDayMin > startNightMin {
            isNight = (nowMin >= startNightMin) && (nowMin < startDayMin)
        } else {
            isNight = false
        }

        isCurrentlyNightScheduleSlot = isNight
        let targetPreset = isNight ? nightThemePreset : dayThemePreset
        guard selectedPreset != targetPreset else { return }

        let applyBlock = {
            self.selectedPreset = targetPreset
            self.glassTintColor = Color(hex: targetPreset.defaultTintHex)
            self.routeGlowColor = Color(hex: targetPreset.defaultRouteGlowHex)
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.45)) { applyBlock() }
        } else {
            applyBlock()
        }
    }

    public func effectiveScheduleMinutes(for date: Date = Date()) -> (dayStartMin: Int, nightStartMin: Int) {
        switch autoThemeScheduleMode {
        case .off:
            return (dayStartMinuteOfDay, nightStartMinuteOfDay)
        case .customSchedule:
            return (dayStartMinuteOfDay, nightStartMinuteOfDay)
        case .sunsetToSunrise:
            return Self.computeSolarMinutes(for: date, latitude: lastSunLatitude, longitude: lastSunLongitude)
        }
    }

    public var settingsRowThemeSubtitle: String {
        let presetName = selectedPreset.localizedName(appLanguage)
        let badge = autoThemeScheduleMode.shortBadge(appLanguage)
        return badge.isEmpty ? presetName : "\(presetName) • \(badge)"
    }

    public func scheduleStatusDescription(now: Date = Date()) -> String {
        guard autoThemeScheduleMode != .off else {
            return tr(
                "開啟後可依日出日落或自訂時間自動切換日間／夜間主題（進隧道仍自動防眩光）。",
                "Automatically switches between day and night themes by sunrise/sunset or custom hours (tunnel anti-glare still applies).",
                "オンにすると日の出・日の入りまたは指定時刻で昼・夜テーマを自動切替します（トンネル防眩も維持）。"
            )
        }
        let (dayMin, nightMin) = effectiveScheduleMinutes(for: now)
        let dayStr = Self.formatMinuteOfDay(dayMin)
        let nightStr = Self.formatMinuteOfDay(nightMin)
        let slotPreset = (isCurrentlyNightScheduleSlot ? nightThemePreset : dayThemePreset).localizedName(appLanguage)
        if autoThemeScheduleMode == .sunsetToSunrise {
            let slotLabel = isCurrentlyNightScheduleSlot
                ? tr("夜間", "Night", "夜間")
                : tr("日間", "Day", "昼間")
            return tr(
                "今日日出 \(dayStr) • 日落 \(nightStr)（目前：\(slotLabel)・\(slotPreset)）",
                "Today Sunrise \(dayStr) • Sunset \(nightStr) (Active: \(slotLabel) • \(slotPreset))",
                "本日 日の出 \(dayStr) • 日の入り \(nightStr)（適用中：\(slotLabel)・\(slotPreset)）"
            )
        } else {
            let slotLabel = isCurrentlyNightScheduleSlot
                ? tr("夜間", "Night", "夜間")
                : tr("日間", "Day", "昼間")
            return tr(
                "日間 \(dayStr) 起 • 夜間 \(nightStr) 起（目前：\(slotLabel)・\(slotPreset)）",
                "Day from \(dayStr) • Night from \(nightStr) (Active: \(slotLabel) • \(slotPreset))",
                "昼間 \(dayStr)〜 • 夜間 \(nightStr)〜（適用中：\(slotLabel)・\(slotPreset)）"
            )
        }
    }

    public static func formatMinuteOfDay(_ minute: Int) -> String {
        let clamped = max(0, min(1439, minute))
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    /// 100% offline NOAA solar equation giving local sunrise & sunset in minutes from local midnight (±2 min).
    public static func computeSolarMinutes(for date: Date, latitude: Double, longitude: Double) -> (dayStartMin: Int, nightStartMin: Int) {
        let cal = Calendar.current
        let doy = Double(cal.ordinality(of: .day, in: .year, for: date) ?? 172)
        let tzOffsetHours = Double(TimeZone.current.secondsFromGMT(for: date)) / 3600.0

        // Fractional year in radians
        let gamma = 2.0 * Double.pi / 365.0 * (doy - 1.0)
        // Equation of time (minutes)
        let eqTime = 229.18 * (
            0.000075
            + 0.001868 * Foundation.cos(gamma)
            - 0.032077 * Foundation.sin(gamma)
            - 0.014615 * Foundation.cos(2.0 * gamma)
            - 0.040849 * Foundation.sin(2.0 * gamma)
        )
        // Solar declination (radians)
        let decl = 0.006918
            - 0.399912 * Foundation.cos(gamma)
            + 0.070257 * Foundation.sin(gamma)
            - 0.006758 * Foundation.cos(2.0 * gamma)
            + 0.000907 * Foundation.sin(2.0 * gamma)
            - 0.002697 * Foundation.cos(3.0 * gamma)
            + 0.001480 * Foundation.sin(3.0 * gamma)

        let latRad = latitude * Double.pi / 180.0
        let zenithRad = 90.833 * Double.pi / 180.0
        let cosHA = (Foundation.cos(zenithRad) / (Foundation.cos(latRad) * Foundation.cos(decl))) - Foundation.tan(latRad) * Foundation.tan(decl)
        let clampedCosHA = Swift.max(-0.999, Swift.min(0.999, cosHA))
        let haDeg = Foundation.acos(clampedCosHA) * 180.0 / Double.pi

        let solarNoonMin = 720.0 - 4.0 * longitude - eqTime + tzOffsetHours * 60.0
        let sunriseMin = Int((solarNoonMin - haDeg * 4.0).rounded())
        let sunsetMin = Int((solarNoonMin + haDeg * 4.0).rounded())
        return (max(0, min(1439, sunriseMin)), max(0, min(1439, sunsetMin)))
    }

    private func startOrStopScheduleTimer() {
        scheduleTimerTask?.cancel()
        scheduleTimerTask = nil
        if let obs = significantTimeObserver {
            NotificationCenter.default.removeObserver(obs)
            significantTimeObserver = nil
        }
        guard autoThemeScheduleMode != .off else { return }

        #if canImport(UIKit)
        significantTimeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.significantTimeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateScheduledThemeIfNeeded(animated: true)
            }
        }
        #endif

        scheduleTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { break }
                self.evaluateScheduledThemeIfNeeded(animated: true)
            }
        }
    }

    public func setTunnelEnvironment(_ inTunnel: Bool) {
        guard inTunnel != isTunnelDarkActive else { return }
        #if canImport(UIKit)
        if UIAccessibility.isReduceMotionEnabled {
            isTunnelDarkActive = inTunnel
            return
        }
        #endif
        // Smooth 0.6s anti-glare transition upon entering/exiting tunnel
        withAnimation(.easeInOut(duration: 0.6)) {
            isTunnelDarkActive = inTunnel
        }
    }

    public var effectiveFontScale: CGFloat {
        fontSizeScale.multiplier
    }

    public var effectiveUiScale: CGFloat {
        min(1.30, max(0.86, interfaceSizeScale.multiplier * (isGloveLargeButtonMode ? 1.12 : 1.0)))
    }

    public var effectiveDynamicTypeSize: DynamicTypeSize {
        fontSizeScale.dynamicTypeSize
    }

    public func hudFontScale(compact: Bool) -> CGFloat {
        let raw = fontSizeScale.multiplier
        return compact ? min(1.16, max(0.86, raw)) : raw
    }

    public func hudControlScale(compact: Bool) -> CGFloat {
        let base: CGFloat = compact ? 0.90 : 1.0
        return min(compact ? 1.12 : 1.28, max(0.82, base * effectiveUiScale))
    }

    public var effectiveDarkMapMode: Bool {
        if isSunlightHighContrast && !isTunnelDarkActive {
            return false // High-luminance daytime map under direct sunlight
        }
        return isTunnelDarkActive || selectedPreset.prefersDarkMap
    }

    public var effectiveGlassTint: Color {
        if isTunnelDarkActive {
            return Color(hex: "#0F172A")
        }
        return glassTintColor
    }

    public var effectiveRouteHex: String {
        routeGlowColor.toHexString()
    }

    /// Contract D1 (v3.4.0): Dynamic WCAG-legible foreground color for controls tinted with `routeGlowColor`.
    public var routeGlowForegroundColor: Color {
        #if canImport(UIKit)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if UIColor(routeGlowColor).getRed(&r, green: &g, blue: &b, alpha: &a) {
            let cr = min(1.0, max(0.0, r))
            let cg = min(1.0, max(0.0, g))
            let cb = min(1.0, max(0.0, b))
            let luminance = 0.2126 * cr + 0.7152 * cg + 0.0722 * cb
            return luminance > 0.52 ? .black : .white
        }
        #endif
        return .black
    }

    private func applyPresetIfNeeded() {
        guard !isReloadingFromDefaults, selectedPreset != .custom else { return }
        glassTintColor = Color(hex: selectedPreset.defaultTintHex)
        routeGlowColor = Color(hex: selectedPreset.defaultRouteGlowHex)
    }

    private func persist() {
        guard !isReloadingFromDefaults else { return }
        UserDefaults.standard.set(selectedPreset.rawValue, forKey: "shiori.theme.preset")
        UserDefaults.standard.set(glassTintColor.toHexString(), forKey: "shiori.theme.tintHex")
        UserDefaults.standard.set(routeGlowColor.toHexString(), forKey: "shiori.theme.glowHex")
        UserDefaults.standard.set(glassOpacity, forKey: "shiori.theme.opacity")
        UserDefaults.standard.set(autoSwitchByVehicle, forKey: "shiori.theme.autoVehicle")
        UserDefaults.standard.set(autoThemeScheduleMode.rawValue, forKey: "shiori.theme.autoScheduleMode")
        UserDefaults.standard.set(dayThemePreset.rawValue, forKey: "shiori.theme.dayPreset")
        UserDefaults.standard.set(nightThemePreset.rawValue, forKey: "shiori.theme.nightPreset")
        UserDefaults.standard.set(dayStartMinuteOfDay, forKey: "shiori.theme.dayStartMin")
        UserDefaults.standard.set(nightStartMinuteOfDay, forKey: "shiori.theme.nightStartMin")
        UserDefaults.standard.set(isSunlightHighContrast, forKey: "shiori.theme.sunlightHC")
        UserDefaults.standard.set(isGloveLargeButtonMode, forKey: "shiori.theme.gloveMode")
        UserDefaults.standard.set(fontSizeScale.rawValue, forKey: "shiori.ui.fontScale")
        UserDefaults.standard.set(interfaceSizeScale.rawValue, forKey: "shiori.ui.interfaceScale")
        UserDefaults.standard.set(autoRecenterMapAfterPan, forKey: "shiori.theme.autoRecenter")
        UserDefaults.standard.set(autoDetectClipboardLinks, forKey: "shiori.theme.clipboardDetect")
        UserDefaults.standard.set(showOfflineTrafficOverlay, forKey: "shiori.map.showOfflineTraffic")
        UserDefaults.standard.set(enableImmersive3DNavCamera, forKey: "shiori.map.immersive3DCamera")
        UserDefaults.standard.set(autoHideHudControls, forKey: "shiori.ui.autoHideHud")
        UserDefaults.standard.set(appLanguage.rawValue, forKey: "shiori.ui.language")
        Self.syncSystemLanguageDefaults(appLanguage)
        UserDefaults.standard.set(enableFixedCameraAlerts, forKey: "shiori.alert.fixedCamera")
        UserDefaults.standard.set(enableTechEnforcementAlerts, forKey: "shiori.alert.techEnforcement")
        UserDefaults.standard.set(enableSectionSpeedAlerts, forKey: "shiori.alert.sectionSpeed")
        UserDefaults.standard.set(enableFreewayLaneSpeedAdvisory, forKey: "shiori.alert.freewayLaneSpeed")
        UserDefaults.standard.set(cameraAlertDistanceProfile.rawValue, forKey: SHCameraAlertDistanceProfile.storageKey)
        UserDefaults.standard.set(techEnforcementVoiceStyle.rawValue, forKey: SHTechEnforcementVoiceStyle.storageKey)
        UserDefaults.standard.set(enableJunctionRealViewPopup, forKey: "shiori.alert.junctionPopup")
        UserDefaults.standard.set(junctionFallbackMode.rawValue, forKey: "shiori.alert.junctionFallbackMode")
        UserDefaults.standard.set(junctionTriggerScope.rawValue, forKey: "shiori.alert.junctionTriggerScope")
        UserDefaults.standard.set(junctionTriggerTiming.rawValue, forKey: "shiori.alert.junctionTriggerTiming")
        UserDefaults.standard.set(enableVoiceGuidance, forKey: "shiori.alert.voiceGuidance")
        UserDefaults.standard.set(enableEnforcementVoiceGroup, forKey: "shiori.alert.voice.enforcementGroup")
        UserDefaults.standard.set(enableSpeedCameraVoice, forKey: "shiori.alert.voice.speedCamera")
        UserDefaults.standard.set(enableTechEnforcementVoice, forKey: "shiori.alert.voice.techEnforcement")
        UserDefaults.standard.set(enableSectionSpeedVoice, forKey: "shiori.alert.voice.sectionSpeed")
        UserDefaults.standard.set(enableOverspeedVoice, forKey: "shiori.alert.voice.overspeed")
        UserDefaults.standard.set(enableCameraPassedChime, forKey: "shiori.alert.voice.cameraPassedChime")
        UserDefaults.standard.set(enableNavigationVoiceGroup, forKey: "shiori.alert.voice.navigationGroup")
        UserDefaults.standard.set(enableTurnGuidanceVoice, forKey: "shiori.alert.voice.turnGuidance")
        UserDefaults.standard.set(enableLaneGuidanceVoice, forKey: "shiori.alert.voice.laneGuidance")
        UserDefaults.standard.set(enableRerouteVoicePrompt, forKey: "shiori.alert.rerouteVoice")
        UserDefaults.standard.set(enableOverspeedWarning, forKey: "shiori.alert.overspeedWarning")
        UserDefaults.standard.set(overspeedToleranceKmh, forKey: "shiori.alert.overspeedTolerance")
        UserDefaults.standard.set(overspeedToleranceKmh, forKey: "shiori.alert.overspeedToleranceV2")
        UserDefaults.standard.set(mapFrameRateCap.rawValue, forKey: "shiori.perf.fpsCap")
        UserDefaults.standard.set(enableStationaryFrameRateDrop, forKey: "shiori.perf.stationaryFpsDrop")
        UserDefaults.standard.set(enableThermalFrameRateThrottle, forKey: "shiori.perf.thermalFpsThrottle")
        UserDefaults.standard.set(enable3DBuildings, forKey: "shiori.perf.buildings3D")
        UserDefaults.standard.set(imuSamplingRate.rawValue, forKey: "shiori.perf.imuRateHz")
        UserDefaults.standard.set(keepScreenAwakeWhileIdle, forKey: "shiori.perf.keepAwakeIdle")
    }

    private static func mapSystemLanguageTag(_ tag: String) -> SHAppLanguage? {
        let lower = tag.lowercased()
        if lower.hasPrefix("zh") { return .traditionalChinese }
        if lower.hasPrefix("ja") { return .japanese }
        if lower.hasPrefix("en") { return .english }
        return nil
    }

    /// One-time v3.5.0+ migration: upgrades existing users on the legacy `"topDownTactical"` default
    /// to `.firstPerson3D` once, while preserving custom selections (`.signboardAndLaneCard` / `.customImagesOnly`)
    /// and permanently respecting any subsequent manual switch back to 2D.
    public static func resolveMigratedJunctionFallbackMode(defaults: UserDefaults = .standard) -> SHJunctionFallbackMode {
        let migrationKey = "shiori.migration.v350DefaultFirstPerson3D"
        let modeKey = "shiori.alert.junctionFallbackMode"
        let savedRaw = defaults.string(forKey: modeKey)

        if !defaults.bool(forKey: migrationKey) {
            defaults.set(true, forKey: migrationKey)
            if savedRaw == SHJunctionFallbackMode.topDownTactical.rawValue {
                defaults.set(SHJunctionFallbackMode.firstPerson3D.rawValue, forKey: modeKey)
                return .firstPerson3D
            }
        }
        return savedRaw.flatMap(SHJunctionFallbackMode.init(rawValue:)) ?? .firstPerson3D
    }

    private static func syncSystemLanguageDefaults(_ lang: SHAppLanguage) {
        let appleLang: String
        switch lang {
        case .traditionalChinese: appleLang = "zh-Hant-TW"
        case .english: appleLang = "en"
        case .japanese: appleLang = "ja"
        }
        UserDefaults.standard.set([appleLang], forKey: "AppleLanguages")
        UserDefaults.standard.set(appleLang, forKey: "shiori.ui.lastSyncedAppleLang")
    }
}

// MARK: - iOS 26 Native Liquid Glass ViewModifiers (Apple Maps Minimalist Style + iOS 18 Fallback)

/// Bug #135 (v1.0.63): Normalizes user's `theme.glassOpacity` slider (`0.25...0.92`) into `0.0...1.0`
/// so ALL Apple Maps Liquid Glass surfaces visibly scale from airy ultra-transparent glass to deep frosted solid!
private func normalizedGlassOpacityProgress(_ rawOpacity: Double) -> Double {
    min(1.0, max(0.0, (rawOpacity - 0.25) / (0.92 - 0.25)))
}

/// Authentic iOS 26 Apple Maps frosted glass for the Top Navigation Banner:
/// adapts between Glacier White translucent glass (light mode) and smoked charcoal glass (dark/tunnel/red overspeed),
/// strictly following `theme.glassOpacity` and `theme.isSunlightHighContrast` across iOS 26 & iOS 18.
public struct SHAppleMapsTopBannerGlassModifier: ViewModifier {
    let theme: ThemeManager
    let cornerRadius: CGFloat
    let forceDarkSurface: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(
        theme: ThemeManager,
        cornerRadius: CGFloat,
        forceDarkSurface: Bool = false
    ) {
        self.theme = theme
        self.cornerRadius = cornerRadius
        self.forceDarkSurface = forceDarkSurface
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let useDark = forceDarkSurface || theme.effectiveDarkMapMode
        let t = normalizedGlassOpacityProgress(theme.glassOpacity)
        let increasedContrast = (colorSchemeContrast == .increased)

        if reduceTransparency {
            opaqueTopBanner(content: content, shape: shape, useDark: useDark, increasedContrast: increasedContrast)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                if useDark {
                    let smokeColor = theme.isTunnelDarkActive
                        ? Color(red: 0.07, green: 0.08, blue: 0.11)
                        : Color(red: 0.11, green: 0.12, blue: 0.15)
                    let baseAlpha = theme.isSunlightHighContrast ? 0.88 : (0.14 + t * 0.66)
                    let tintAlpha = increasedContrast ? max(baseAlpha, 0.74) : baseAlpha
                    content
                        .environment(\.colorScheme, .dark)
                        .glassEffect(
                            .regular.tint(smokeColor.opacity(tintAlpha)),
                            in: shape
                        )
                        .overlay {
                            if theme.isSunlightHighContrast || increasedContrast {
                                shape.strokeBorder(
                                    Color.white.opacity(theme.isSunlightHighContrast ? 0.76 : 0.68),
                                    lineWidth: 1.5
                                )
                                .allowsHitTesting(false)
                            }
                        }
                } else {
                    let lightTint = Color(red: 0.96, green: 0.975, blue: 0.995)
                    let baseAlpha = theme.isSunlightHighContrast ? 0.90 : (0.28 + t * 0.50)
                    let tintAlpha = increasedContrast ? max(baseAlpha, 0.78) : baseAlpha
                    content
                        .environment(\.colorScheme, .light)
                        .glassEffect(
                            .regular.tint(lightTint.opacity(tintAlpha)),
                            in: shape
                        )
                        .overlay {
                            shape.strokeBorder(
                                Color.black.opacity(
                                    theme.isSunlightHighContrast ? 0.24 : (increasedContrast ? 0.34 : 0.08)
                                ),
                                lineWidth: (theme.isSunlightHighContrast || increasedContrast) ? 1.5 : 0.65
                            )
                            .allowsHitTesting(false)
                        }
                }
            } else {
                fallbackTopGlass(content: content, shape: shape, useDark: useDark, t: t, increasedContrast: increasedContrast)
            }
            #else
            fallbackTopGlass(content: content, shape: shape, useDark: useDark, t: t, increasedContrast: increasedContrast)
            #endif
        }
    }

    @ViewBuilder
    private func opaqueTopBanner(content: Content, shape: RoundedRectangle, useDark: Bool, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        let fillColor: Color = useDark
            ? (theme.isTunnelDarkActive ? Color(red: 0.06, green: 0.07, blue: 0.10) : Color(red: 0.11, green: 0.12, blue: 0.15))
            : Color(red: 0.96, green: 0.975, blue: 0.995)
        let strokeColor: Color = useDark
            ? Color.white.opacity(highContrast ? 0.82 : 0.24)
            : Color.black.opacity(highContrast ? 0.36 : 0.16)
        content
            .environment(\.colorScheme, useDark ? .dark : .light)
            .background {
                shape.fill(fillColor)
            }
            .overlay {
                shape.strokeBorder(strokeColor, lineWidth: highContrast ? 1.6 : 0.9)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(useDark ? 0.28 : 0.14), radius: 14, x: 0, y: 6)
    }

    @ViewBuilder
    private func fallbackTopGlass(content: Content, shape: RoundedRectangle, useDark: Bool, t: Double, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        if useDark {
            let smokeColor = theme.isTunnelDarkActive
                ? Color(red: 0.07, green: 0.08, blue: 0.11)
                : Color(red: 0.11, green: 0.12, blue: 0.15)
            let materialAlpha = highContrast ? 1.0 : (0.34 + t * 0.66)
            let baseFill = theme.isSunlightHighContrast ? 0.90 : (0.20 + t * 0.72)
            let smokeFillAlpha = increasedContrast ? max(baseFill, 0.82) : baseFill
            content
                .environment(\.colorScheme, .dark)
                .background {
                    ZStack {
                        shape.fill(Material.ultraThinMaterial)
                            .opacity(materialAlpha)
                        shape.fill(smokeColor.opacity(smokeFillAlpha))
                    }
                }
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(theme.isSunlightHighContrast ? 0.80 : (increasedContrast ? 0.72 : (0.18 + t * 0.12))),
                                Color.white.opacity(increasedContrast ? 0.22 : 0.05)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: highContrast ? 1.6 : 0.65
                    )
                    .allowsHitTesting(false)
                )
                .shadow(color: .black.opacity(0.16 + t * 0.14), radius: 16, x: 0, y: 7)
        } else {
            let lightTint = Color(red: 0.96, green: 0.975, blue: 0.995)
            let materialAlpha = highContrast ? 1.0 : (0.42 + t * 0.58)
            let baseFill = theme.isSunlightHighContrast ? 0.90 : (0.58 + t * 0.22)
            let fillAlpha = increasedContrast ? max(baseFill, 0.84) : baseFill
            content
                .environment(\.colorScheme, .light)
                .background {
                    ZStack {
                        shape.fill(Material.ultraThinMaterial)
                            .opacity(materialAlpha)
                        shape.fill(lightTint.opacity(fillAlpha))
                    }
                }
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(theme.isSunlightHighContrast ? 0.94 : 0.82),
                                Color.black.opacity(theme.isSunlightHighContrast ? 0.22 : (increasedContrast ? 0.34 : 0.08))
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: highContrast ? 1.6 : 0.75
                    )
                    .allowsHitTesting(false)
                )
                .shadow(color: .black.opacity(0.14), radius: 14, x: 0, y: 6)
        }
    }
}

/// Authentic iOS 26 Apple Maps pure crystal circular Liquid Glass orb for floating edge controls.
public struct SHAppleMapsOrbGlassModifier: ViewModifier {
    let theme: ThemeManager
    let highlightedTint: Color?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(theme: ThemeManager, highlightedTint: Color? = nil) {
        self.theme = theme
        self.highlightedTint = highlightedTint
    }

    public func body(content: Content) -> some View {
        let t = normalizedGlassOpacityProgress(theme.glassOpacity)
        let isDark = theme.effectiveDarkMapMode
        let increasedContrast = (colorSchemeContrast == .increased)

        if reduceTransparency {
            opaqueOrb(content: content, isDark: isDark, increasedContrast: increasedContrast)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                let baseTint: Color = highlightedTint ?? (isDark ? Color(white: 0.12) : Color.white)
                let baseAlpha = highlightedTint != nil ? (0.20 + t * 0.24) : (0.08 + t * 0.58)
                let tintAlpha = increasedContrast
                    ? max(baseAlpha, highlightedTint != nil ? 0.42 : 0.74)
                    : baseAlpha
                content
                    .environment(\.colorScheme, isDark ? .dark : .light)
                    // v3.4.5 Fix: Omit `.interactive()` on circular HUD orbs so iOS 26 glassEffect never competes with
                    // SwiftUI `Button` hit-testing; crisp press scaling is driven by `SHOrbPressButtonStyle` instead.
                    .glassEffect(.regular.tint(baseTint.opacity(tintAlpha)), in: Circle())
                    .overlay {
                        if theme.isSunlightHighContrast || highlightedTint != nil || increasedContrast {
                            Circle().strokeBorder(
                                highlightedTint?.opacity((theme.isSunlightHighContrast || increasedContrast) ? 0.92 : 0.60)
                                    ?? (theme.isSunlightHighContrast
                                        ? Color.white.opacity(0.85)
                                        : (isDark ? Color.white.opacity(0.75) : Color.black.opacity(0.32))),
                                lineWidth: (theme.isSunlightHighContrast || increasedContrast) ? 1.6 : 0.9
                            )
                            .allowsHitTesting(false)
                        }
                    }
            } else {
                fallbackOrb(content: content, isDark: isDark, t: t, increasedContrast: increasedContrast)
            }
            #else
            fallbackOrb(content: content, isDark: isDark, t: t, increasedContrast: increasedContrast)
            #endif
        }
    }

    @ViewBuilder
    private func opaqueOrb(content: Content, isDark: Bool, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        content
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background {
                ZStack {
                    Circle().fill(isDark ? Color(white: 0.13) : Color(white: 0.97))
                    if let tint = highlightedTint {
                        Circle().fill(tint.opacity(highContrast ? 0.42 : 0.30))
                    }
                }
            }
            .overlay(
                Circle().strokeBorder(
                    highlightedTint?.opacity(highContrast ? 0.96 : 0.78)
                        ?? (isDark
                            ? Color.white.opacity(highContrast ? 0.80 : 0.26)
                            : Color.black.opacity(highContrast ? 0.40 : 0.18)),
                    lineWidth: highContrast ? 1.8 : (highlightedTint != nil ? 1.2 : 0.9)
                )
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isDark ? 0.28 : 0.14), radius: 10, x: 0, y: 4)
    }

    @ViewBuilder
    private func fallbackOrb(content: Content, isDark: Bool, t: Double, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        let materialAlpha = highContrast ? 1.0 : (0.30 + t * 0.70)
        let baseFill = theme.isSunlightHighContrast ? 0.90 : (isDark ? (0.16 + t * 0.74) : (0.22 + t * 0.72))
        let fillAlpha = increasedContrast ? max(baseFill, 0.82) : baseFill
        content
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background {
                ZStack {
                    Circle().fill(isDark ? Material.ultraThinMaterial : Material.regularMaterial)
                        .opacity(materialAlpha)
                    if let tint = highlightedTint {
                        let baseTintAlpha = 0.18 + t * 0.28
                        Circle().fill(tint.opacity(increasedContrast ? max(baseTintAlpha, 0.40) : baseTintAlpha))
                    } else {
                        Circle().fill(isDark ? Color(white: 0.12).opacity(fillAlpha) : Color.white.opacity(fillAlpha))
                    }
                }
            }
            .overlay(
                Circle().strokeBorder(
                    highlightedTint?.opacity(highContrast ? 0.92 : 0.65)
                        ?? (increasedContrast && !theme.isSunlightHighContrast
                            ? (isDark ? Color.white.opacity(0.75) : Color.black.opacity(0.32))
                            : Color.white.opacity(isDark ? 0.22 : 0.72)),
                    lineWidth: highContrast ? 1.6 : 0.7
                )
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isDark ? (0.16 + t * 0.16) : (0.08 + t * 0.10)), radius: 10, x: 0, y: 4)
    }
}

/// Authentic iOS 26 Apple Maps airy crystal floating Liquid Glass card for bottom ETA sheet & floating cards.
public struct SHAppleMapsSheetGlassModifier: ViewModifier {
    let theme: ThemeManager
    let cornerRadius: CGFloat

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(theme: ThemeManager, cornerRadius: CGFloat) {
        self.theme = theme
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let t = normalizedGlassOpacityProgress(theme.glassOpacity)
        let isDark = theme.effectiveDarkMapMode
        let increasedContrast = (colorSchemeContrast == .increased)

        if reduceTransparency {
            opaqueSheet(content: content, shape: shape, isDark: isDark, increasedContrast: increasedContrast)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                let tintBase = isDark ? Color(white: 0.10) : Color.white
                let baseAlpha = theme.isSunlightHighContrast ? 0.88 : (0.14 + t * 0.66)
                let tintAlpha = increasedContrast ? max(baseAlpha, 0.76) : baseAlpha
                content
                    .environment(\.colorScheme, isDark ? .dark : .light)
                    .glassEffect(.regular.tint(tintBase.opacity(tintAlpha)), in: shape)
                    .overlay {
                        if theme.isSunlightHighContrast || increasedContrast {
                            shape.strokeBorder(
                                theme.isSunlightHighContrast
                                    ? Color.white.opacity(0.88)
                                    : (isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.32)),
                                lineWidth: 1.6
                            )
                            .allowsHitTesting(false)
                        }
                    }
            } else {
                fallbackSheet(content: content, shape: shape, isDark: isDark, t: t, increasedContrast: increasedContrast)
            }
            #else
            fallbackSheet(content: content, shape: shape, isDark: isDark, t: t, increasedContrast: increasedContrast)
            #endif
        }
    }

    @ViewBuilder
    private func opaqueSheet(content: Content, shape: RoundedRectangle, isDark: Bool, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        content
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background {
                shape.fill(isDark ? Color(white: 0.12) : Color(white: 0.97))
            }
            .overlay(
                shape.strokeBorder(
                    isDark
                        ? Color.white.opacity(highContrast ? 0.78 : 0.24)
                        : Color.black.opacity(highContrast ? 0.36 : 0.16),
                    lineWidth: highContrast ? 1.6 : 0.9
                )
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isDark ? 0.28 : 0.14), radius: 14, x: 0, y: 6)
    }

    @ViewBuilder
    private func fallbackSheet(content: Content, shape: RoundedRectangle, isDark: Bool, t: Double, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        let materialAlpha = highContrast ? 1.0 : (0.34 + t * 0.66)
        let baseFill = theme.isSunlightHighContrast ? 0.90 : (isDark ? (0.20 + t * 0.72) : (0.26 + t * 0.68))
        let fillAlpha = increasedContrast ? max(baseFill, 0.82) : baseFill
        content
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background {
                ZStack {
                    shape.fill(isDark ? Material.ultraThinMaterial : Material.regularMaterial)
                        .opacity(materialAlpha)
                    shape.fill(isDark ? Color(white: 0.11).opacity(fillAlpha) : Color.white.opacity(fillAlpha))
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            (increasedContrast && !theme.isSunlightHighContrast && !isDark)
                                ? Color.black.opacity(0.32)
                                : Color.white.opacity(theme.isSunlightHighContrast ? 0.92 : (increasedContrast ? 0.72 : (isDark ? 0.24 : 0.74))),
                            (increasedContrast && !theme.isSunlightHighContrast && !isDark)
                                ? Color.black.opacity(0.24)
                                : Color.white.opacity(isDark ? (increasedContrast ? 0.28 : 0.06) : 0.22)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: theme.isSunlightHighContrast ? 1.8 : (increasedContrast ? 1.5 : 0.65)
                )
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isDark ? (0.16 + t * 0.16) : (0.08 + t * 0.10)), radius: 14, x: 0, y: 6)
    }
}

/// True `Capsule(style: .continuous)` Liquid Glass pill modifier (replaces fake `cornerRadius: 100` rounded rects).
public struct SHAppleMapsCapsuleGlassModifier: ViewModifier {
    let theme: ThemeManager
    let interactive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(theme: ThemeManager, interactive: Bool = false) {
        self.theme = theme
        self.interactive = interactive
    }

    public func body(content: Content) -> some View {
        let shape = Capsule(style: .continuous)
        let t = normalizedGlassOpacityProgress(theme.glassOpacity)
        let isDark = theme.effectiveDarkMapMode
        let increasedContrast = (colorSchemeContrast == .increased)

        if reduceTransparency {
            opaqueCapsule(content: content, shape: shape, isDark: isDark, increasedContrast: increasedContrast)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                let tintBase = isDark ? Color(white: 0.10) : Color.white
                let baseAlpha = theme.isSunlightHighContrast ? 0.88 : (0.14 + t * 0.66)
                let tintAlpha = increasedContrast ? max(baseAlpha, 0.76) : baseAlpha
                // v3.4.6 Fix: Omit `.interactive()` on capsule glass surfaces so iOS 26/27 glassEffect never steals
                // taps from `Button` (`RecenterCameraButtonView`, vehicle drawer options, music/parking/DEV pills)
                // or inner controls; interactive press feedback is driven deterministically by `SHOrbPressButtonStyle`.
                content
                    .environment(\.colorScheme, isDark ? .dark : .light)
                    .glassEffect(.regular.tint(tintBase.opacity(tintAlpha)), in: shape)
                    .overlay {
                        if theme.isSunlightHighContrast || increasedContrast {
                            shape.strokeBorder(
                                theme.isSunlightHighContrast
                                    ? Color.white.opacity(0.88)
                                    : (isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.32)),
                                lineWidth: 1.6
                            )
                            .allowsHitTesting(false)
                        }
                    }
            } else {
                fallbackCapsule(content: content, shape: shape, isDark: isDark, t: t, increasedContrast: increasedContrast)
            }
            #else
            fallbackCapsule(content: content, shape: shape, isDark: isDark, t: t, increasedContrast: increasedContrast)
            #endif
        }
    }

    @ViewBuilder
    private func opaqueCapsule(content: Content, shape: Capsule, isDark: Bool, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        content
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background {
                shape.fill(isDark ? Color(white: 0.12) : Color(white: 0.97))
            }
            .overlay(
                shape.strokeBorder(
                    isDark
                        ? Color.white.opacity(highContrast ? 0.78 : 0.24)
                        : Color.black.opacity(highContrast ? 0.36 : 0.16),
                    lineWidth: highContrast ? 1.6 : 0.9
                )
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isDark ? 0.26 : 0.13), radius: 12, x: 0, y: 5)
    }

    @ViewBuilder
    private func fallbackCapsule(content: Content, shape: Capsule, isDark: Bool, t: Double, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        let materialAlpha = highContrast ? 1.0 : (0.34 + t * 0.66)
        let baseFill = theme.isSunlightHighContrast ? 0.90 : (isDark ? (0.20 + t * 0.72) : (0.26 + t * 0.68))
        let fillAlpha = increasedContrast ? max(baseFill, 0.82) : baseFill
        content
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background {
                ZStack {
                    shape.fill(isDark ? Material.ultraThinMaterial : Material.regularMaterial)
                        .opacity(materialAlpha)
                    shape.fill(isDark ? Color(white: 0.11).opacity(fillAlpha) : Color.white.opacity(fillAlpha))
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            (increasedContrast && !theme.isSunlightHighContrast && !isDark)
                                ? Color.black.opacity(0.32)
                                : Color.white.opacity(theme.isSunlightHighContrast ? 0.92 : (increasedContrast ? 0.72 : (isDark ? 0.24 : 0.74))),
                            (increasedContrast && !theme.isSunlightHighContrast && !isDark)
                                ? Color.black.opacity(0.24)
                                : Color.white.opacity(isDark ? (increasedContrast ? 0.28 : 0.06) : 0.22)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: theme.isSunlightHighContrast ? 1.8 : (increasedContrast ? 1.5 : 0.65)
                )
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isDark ? (0.14 + t * 0.14) : (0.08 + t * 0.10)), radius: 12, x: 0, y: 5)
    }
}

public struct SHLiquidGlassModifier: ViewModifier {
    let theme: ThemeManager
    let cornerRadius: CGFloat
    let prominent: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(theme: ThemeManager, cornerRadius: CGFloat = 24, prominent: Bool = false) {
        self.theme = theme
        self.cornerRadius = cornerRadius
        self.prominent = prominent
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let t = normalizedGlassOpacityProgress(theme.glassOpacity)
        // Req #109 + Bug #135: Keep standard presets crystal-neutral while faithfully responding to `theme.glassOpacity`!
        let useNeutralCrystal = (theme.selectedPreset != .custom && !theme.isTunnelDarkActive)
        let baseTintAlpha: Double = useNeutralCrystal
            ? (0.12 + t * (prominent ? 0.64 : 0.50))
            : (0.18 + t * (prominent ? 0.66 : 0.52))
        let isDark = theme.effectiveDarkMapMode
        let increasedContrast = (colorSchemeContrast == .increased)
        let effectiveTintAlpha: Double = increasedContrast ? max(baseTintAlpha, 0.74) : baseTintAlpha

        if reduceTransparency {
            opaqueGlass(content: content, shape: shape, isDark: isDark, useNeutralCrystal: useNeutralCrystal, increasedContrast: increasedContrast)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                let baseTint: Color = useNeutralCrystal
                    ? (isDark ? Color(white: 0.12) : Color.white)
                    : theme.effectiveGlassTint
                content
                    .environment(\.colorScheme, isDark ? .dark : .light)
                    .glassEffect(
                        .regular.tint(baseTint.opacity(effectiveTintAlpha)),
                        in: shape
                    )
                    .overlay {
                        if theme.isSunlightHighContrast || increasedContrast {
                            shape.strokeBorder(
                                theme.isSunlightHighContrast
                                    ? Color.white.opacity(0.88)
                                    : (isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.32)),
                                lineWidth: theme.isSunlightHighContrast ? 1.8 : 1.5
                            )
                            .allowsHitTesting(false)
                        }
                    }
            } else {
                fallbackGlass(content: content, shape: shape, isDark: isDark, useNeutralCrystal: useNeutralCrystal, tintAlpha: effectiveTintAlpha, t: t, increasedContrast: increasedContrast)
            }
            #else
            fallbackGlass(content: content, shape: shape, isDark: isDark, useNeutralCrystal: useNeutralCrystal, tintAlpha: effectiveTintAlpha, t: t, increasedContrast: increasedContrast)
            #endif
        }
    }

    @ViewBuilder
    private func opaqueGlass(content: Content, shape: RoundedRectangle, isDark: Bool, useNeutralCrystal: Bool, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        content
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background {
                ZStack {
                    shape.fill(isDark ? Color(white: 0.12) : Color(white: 0.97))
                    if !useNeutralCrystal {
                        shape.fill(theme.effectiveGlassTint.opacity(prominent ? 0.36 : 0.26))
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    isDark
                        ? Color.white.opacity(highContrast ? 0.78 : 0.24)
                        : Color.black.opacity(highContrast ? 0.36 : 0.16),
                    lineWidth: highContrast ? 1.6 : 0.9
                )
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isDark ? 0.26 : 0.13), radius: 12, x: 0, y: 5)
    }

    @ViewBuilder
    private func fallbackGlass(content: Content, shape: RoundedRectangle, isDark: Bool, useNeutralCrystal: Bool, tintAlpha: Double, t: Double, increasedContrast: Bool) -> some View {
        let highContrast = theme.isSunlightHighContrast || increasedContrast
        let materialAlpha = highContrast ? 1.0 : (0.28 + t * 0.72)
        let baseNeutralFill = theme.isSunlightHighContrast
            ? 0.90
            : (isDark ? ((prominent ? 0.20 : 0.14) + t * 0.72) : (0.22 + t * 0.72))
        let neutralFillAlpha = increasedContrast ? max(baseNeutralFill, 0.82) : baseNeutralFill
        content
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background {
                ZStack {
                    shape.fill(isDark ? Material.ultraThinMaterial : Material.regularMaterial)
                        .opacity(materialAlpha)
                    if useNeutralCrystal {
                        shape.fill(isDark ? Color(white: 0.12).opacity(neutralFillAlpha) : Color.white.opacity(neutralFillAlpha))
                    } else {
                        shape.fill(theme.effectiveGlassTint.opacity(tintAlpha))
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            (increasedContrast && !theme.isSunlightHighContrast && !isDark)
                                ? Color.black.opacity(0.32)
                                : Color.white.opacity(theme.isSunlightHighContrast ? 0.92 : (increasedContrast ? 0.72 : (isDark ? 0.26 : 0.72))),
                            (increasedContrast && !theme.isSunlightHighContrast && !isDark)
                                ? Color.black.opacity(0.24)
                                : Color.white.opacity(isDark ? (increasedContrast ? 0.28 : 0.08) : 0.22)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: theme.isSunlightHighContrast ? 1.8 : (increasedContrast ? 1.5 : 0.65)
                )
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isDark ? (0.14 + t * 0.14) : (0.08 + t * 0.10)), radius: 12, x: 0, y: 5)
    }
}

/// Semantic grouped card surface for scrollable content cards inside Sheets & Drawers (never stacks `.glassEffect()`).
/// Respects inherited `@Environment(\.colorScheme)`, `.colorSchemeContrast`, and `.accessibilityReduceTransparency`.
public struct SHContentCardSurfaceModifier: ViewModifier {
    let theme: ThemeManager
    let cornerRadius: CGFloat
    let prominent: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(theme: ThemeManager, cornerRadius: CGFloat = 20, prominent: Bool = false) {
        self.theme = theme
        self.cornerRadius = cornerRadius
        self.prominent = prominent
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = (colorScheme == .dark)
        let isIncreasedContrast = (colorSchemeContrast == .increased) || theme.isSunlightHighContrast
        #if canImport(UIKit)
        let baseFill = Color(uiColor: .secondarySystemGroupedBackground)
        #else
        let baseFill = isDark ? Color(white: 0.14) : Color(white: 0.96)
        #endif

        let borderColor: Color = {
            if isIncreasedContrast {
                return isDark
                    ? Color.white.opacity(prominent ? 0.56 : 0.42)
                    : Color.black.opacity(prominent ? 0.44 : 0.30)
            }
            if prominent {
                return isDark
                    ? Color.white.opacity(reduceTransparency ? 0.24 : 0.16)
                    : Color.black.opacity(reduceTransparency ? 0.16 : 0.10)
            }
            return isDark
                ? Color.white.opacity(reduceTransparency ? 0.14 : 0.08)
                : Color.black.opacity(reduceTransparency ? 0.10 : 0.05)
        }()
        let borderWidth: CGFloat = isIncreasedContrast ? 1.25 : (prominent ? 0.75 : 0.5)

        content
            .background {
                shape.fill(baseFill)
            }
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: borderWidth)
                    .allowsHitTesting(false)
            }
            .shadow(
                color: prominent ? Color.black.opacity(isDark ? 0.20 : 0.06) : .clear,
                radius: prominent ? 8 : 0,
                x: 0,
                y: prominent ? 3 : 0
            )
    }
}

/// Single-branch Dynamic Type adapter that preserves SwiftUI view identity (zero `_ConditionalContent` rebuilds):
/// - `.standard`: honors iOS system Dynamic Type up to `maxHudSize` (or `.accessibility5` when unbounded).
/// - Custom user scale: clamps fixed scale to `maxHudSize` when provided.
public struct SHAdaptiveDynamicTypeModifier: ViewModifier {
    let theme: ThemeManager
    let maxHudSize: DynamicTypeSize?

    public init(theme: ThemeManager, maxHudSize: DynamicTypeSize? = nil) {
        self.theme = theme
        self.maxHudSize = maxHudSize
    }

    public func body(content: Content) -> some View {
        let range: ClosedRange<DynamicTypeSize> = (theme.fontSizeScale == .standard)
            ? (.xSmall...(maxHudSize ?? .accessibility5))
            : {
                let fixed = maxHudSize.map { min(theme.fontSizeScale.dynamicTypeSize, $0) }
                    ?? theme.fontSizeScale.dynamicTypeSize
                return fixed...fixed
            }()
        content.dynamicTypeSize(range)
    }
}

/// v3.4.5 Native Tactile Orb Press Style:
/// Replaces `.glassEffect(...).interactive()` on HUD orb buttons with deterministic `configuration.isPressed`
/// scaling + brightness feedback and a zero-DragGesture touch-down hook (`onPressDown`) for instant auto-hide renewal.
@MainActor
public struct SHOrbPressButtonStyle: ButtonStyle {
    public let onPressDown: (() -> Void)?

    public init(onPressDown: (() -> Void)? = nil) {
        self.onPressDown = onPressDown
    }

    public func makeBody(configuration: Configuration) -> some View {
        SHOrbPressButtonBody(configuration: configuration, onPressDown: onPressDown)
    }
}

private struct SHOrbPressButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let onPressDown: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(configuration: ButtonStyleConfiguration, onPressDown: (() -> Void)?) {
        self.configuration = configuration
        self.onPressDown = onPressDown
    }

    var body: some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 1.08 : 1.0))
            .brightness(configuration.isPressed ? 0.05 : 0.0)
            .opacity(reduceMotion && configuration.isPressed ? 0.82 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.22, dampingFraction: 0.72),
                value: configuration.isPressed
            )
            .onChange(of: configuration.isPressed) { wasPressed, isPressed in
                if !wasPressed && isPressed {
                    onPressDown?()
                }
            }
    }
}

public extension View {
    func shLiquidGlass(_ theme: ThemeManager, cornerRadius: CGFloat = 24, prominent: Bool = false) -> some View {
        modifier(SHLiquidGlassModifier(theme: theme, cornerRadius: cornerRadius, prominent: prominent))
    }

    func shContentCardSurface(_ theme: ThemeManager, cornerRadius: CGFloat = 20, prominent: Bool = false) -> some View {
        modifier(SHContentCardSurfaceModifier(theme: theme, cornerRadius: cornerRadius, prominent: prominent))
    }

    func shAdaptiveDynamicType(_ theme: ThemeManager, maxHudSize: DynamicTypeSize? = nil) -> some View {
        modifier(SHAdaptiveDynamicTypeModifier(theme: theme, maxHudSize: maxHudSize))
    }

    func shAppleMapsTopBannerGlass(
        _ theme: ThemeManager,
        cornerRadius: CGFloat = SHLayout.primaryCardRadius(compact: false),
        forceDarkSurface: Bool = false
    ) -> some View {
        modifier(SHAppleMapsTopBannerGlassModifier(theme: theme, cornerRadius: cornerRadius, forceDarkSurface: forceDarkSurface))
    }

    func shAppleMapsOrbGlass(_ theme: ThemeManager, highlightedTint: Color? = nil) -> some View {
        modifier(SHAppleMapsOrbGlassModifier(theme: theme, highlightedTint: highlightedTint))
    }

    func shAppleMapsSheetGlass(_ theme: ThemeManager, cornerRadius: CGFloat = SHLayout.primaryCardRadius(compact: false)) -> some View {
        modifier(SHAppleMapsSheetGlassModifier(theme: theme, cornerRadius: cornerRadius))
    }

    func shAppleMapsCapsuleGlass(_ theme: ThemeManager, interactive: Bool = false) -> some View {
        modifier(SHAppleMapsCapsuleGlassModifier(theme: theme, interactive: interactive))
    }
}

// MARK: - Hex <-> Color Utilities

public extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&rgb)
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }

    func toHexString() -> String {
        #if canImport(UIKit)
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
        #else
        return "#00E5FF"
        #endif
    }
}
