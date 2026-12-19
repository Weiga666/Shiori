import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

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
}

/// Apple MapKit basemap display style (Standard 3D vs Hybrid Satellite).
public enum SHAppleMapDisplayMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case standard3D = "standard"
    case hybridSatellite = "hybrid"

    public var id: String { rawValue }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese:
            return self == .standard3D ? "標準 3D" : "衛星混合"
        case .english:
            return self == .standard3D ? "Standard 3D" : "Satellite"
        case .japanese:
            return self == .standard3D ? "標準 3D" : "航空写真"
        }
    }
}

/// Req #60 (v1.0.27): Individual Map Rendering Frame-Rate Cap (retained for .sbak backup compatibility).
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
    public var isSunlightHighContrast: Bool { didSet { persist() } }
    public var isGloveLargeButtonMode: Bool { didSet { persist() } }
    public var autoRecenterMapAfterPan: Bool { didSet { persist() } }     // DEF-10a: 8s auto-recenter vs manual button only
    public var autoDetectClipboardLinks: Bool { didSet { persist() } }    // DEF-11b: Silent detectPatterns toggle
    public var showOfflineTrafficOverlay: Bool { didSet { persist() } }   // Live Apple Traffic overlay
    public var mapDisplayMode: SHAppleMapDisplayMode { didSet { persist() } } // Standard 3D vs Hybrid Satellite
    public var autoHideHudControls: Bool { didSet { persist() } }         // Req #65 (v1.0.29): Auto-hide non-essential HUD buttons
    /// Req #74 & #75 (v1.0.32–v1.0.33): Independent UI display language (`繁體中文` / `English` / `日本語`, decoupled from voice language!)
    public var appLanguage: SHAppLanguage {
        didSet {
            if !isReloadingFromDefaults {
                Self.syncAppleMapLanguageDefaults(appLanguage)
            }
            persist()
        }
    }

    public static func appleLanguageCode(for lang: SHAppLanguage) -> String {
        switch lang {
        case .traditionalChinese: return "zh-Hant-TW"
        case .english: return "en"
        case .japanese: return "ja"
        }
    }

    public static func syncAppleMapLanguageDefaults(_ lang: SHAppLanguage) {
        let code = appleLanguageCode(for: lang)
        UserDefaults.standard.set([code], forKey: "AppleLanguages")
        UserDefaults.standard.set(code, forKey: "shiori.ui.lastSyncedAppleLang")
    }

    private static func mapSystemLanguageTag(_ tag: String) -> SHAppLanguage? {
        let lower = tag.lowercased()
        if lower.hasPrefix("zh") { return .traditionalChinese }
        if lower.hasPrefix("ja") { return .japanese }
        if lower.hasPrefix("en") { return .english }
        return nil
    }

    // Shiori customizable alert & guidance toggles (persisted under "shiori.alert.*" -> auto-included in .sbak!)
    public var enableFixedCameraAlerts: Bool { didSet { persist() } }
    public var enableTechEnforcementAlerts: Bool { didSet { persist() } }
    public var enableSectionSpeedAlerts: Bool { didSet { persist() } }
    public var enableJunctionRealViewPopup: Bool { didSet { persist() } }
    public var junctionFallbackMode: SHJunctionFallbackMode { didSet { persist() } }
    public var enableVoiceGuidance: Bool { didSet { persist() } }
    public var enableRerouteVoicePrompt: Bool { didSet { persist() } }     // Req #26: Default OFF; user can opt in
    public var enableOverspeedWarning: Bool { didSet { persist() } }
    public var overspeedToleranceKmh: Int { didSet { persist() } }         // 0, 5, 10 km/h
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
        return "IMU \(imuSamplingRate.displayLabel) • \(bld) • \(awake)"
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
        self.isSunlightHighContrast = UserDefaults.standard.bool(forKey: "shiori.theme.sunlightHC")
        self.isGloveLargeButtonMode = UserDefaults.standard.bool(forKey: "shiori.theme.gloveMode")
        self.autoRecenterMapAfterPan = UserDefaults.standard.object(forKey: "shiori.theme.autoRecenter") as? Bool ?? true
        self.autoDetectClipboardLinks = UserDefaults.standard.object(forKey: "shiori.theme.clipboardDetect") as? Bool ?? true
        self.showOfflineTrafficOverlay = UserDefaults.standard.object(forKey: "shiori.map.showOfflineTraffic") as? Bool ?? true
        self.mapDisplayMode = UserDefaults.standard.string(forKey: "shiori.map.displayMode")
            .flatMap(SHAppleMapDisplayMode.init(rawValue:)) ?? .standard3D
        self.autoHideHudControls = UserDefaults.standard.object(forKey: "shiori.ui.autoHideHud") as? Bool ?? true
        let savedUiLang = UserDefaults.standard.string(forKey: "shiori.ui.language")
            .flatMap(SHAppLanguage.init(rawValue:)) ?? .traditionalChinese
        let currentAppleLang = (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String])?.first ?? ""
        let lastSyncedAppleLang = UserDefaults.standard.string(forKey: "shiori.ui.lastSyncedAppleLang") ?? ""
        if !lastSyncedAppleLang.isEmpty,
           !currentAppleLang.isEmpty,
           currentAppleLang.lowercased() != lastSyncedAppleLang.lowercased(),
           let iosPicked = Self.mapSystemLanguageTag(currentAppleLang) {
            // User changed language in iOS Settings -> Shiori Map -> Preferred Language
            self.appLanguage = iosPicked
            UserDefaults.standard.set(iosPicked.rawValue, forKey: "shiori.ui.language")
            UserDefaults.standard.set(currentAppleLang, forKey: "shiori.ui.lastSyncedAppleLang")
        } else {
            self.appLanguage = savedUiLang
            Self.syncAppleMapLanguageDefaults(savedUiLang)
        }

        self.enableFixedCameraAlerts = UserDefaults.standard.object(forKey: "shiori.alert.fixedCamera") as? Bool ?? true
        self.enableTechEnforcementAlerts = UserDefaults.standard.object(forKey: "shiori.alert.techEnforcement") as? Bool ?? true
        self.enableSectionSpeedAlerts = UserDefaults.standard.object(forKey: "shiori.alert.sectionSpeed") as? Bool ?? true
        self.enableJunctionRealViewPopup = UserDefaults.standard.object(forKey: "shiori.alert.junctionPopup") as? Bool ?? true
        self.junctionFallbackMode = UserDefaults.standard.string(forKey: "shiori.alert.junctionFallbackMode")
            .flatMap(SHJunctionFallbackMode.init(rawValue:)) ?? .topDownTactical
        self.enableVoiceGuidance = UserDefaults.standard.object(forKey: "shiori.alert.voiceGuidance") as? Bool ?? true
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
        self.isSunlightHighContrast = UserDefaults.standard.bool(forKey: "shiori.theme.sunlightHC")
        self.isGloveLargeButtonMode = UserDefaults.standard.bool(forKey: "shiori.theme.gloveMode")
        self.autoRecenterMapAfterPan = UserDefaults.standard.object(forKey: "shiori.theme.autoRecenter") as? Bool ?? true
        self.autoDetectClipboardLinks = UserDefaults.standard.object(forKey: "shiori.theme.clipboardDetect") as? Bool ?? true
        self.showOfflineTrafficOverlay = UserDefaults.standard.object(forKey: "shiori.map.showOfflineTraffic") as? Bool ?? true
        self.mapDisplayMode = UserDefaults.standard.string(forKey: "shiori.map.displayMode")
            .flatMap(SHAppleMapDisplayMode.init(rawValue:)) ?? .standard3D
        self.autoHideHudControls = UserDefaults.standard.object(forKey: "shiori.ui.autoHideHud") as? Bool ?? true
        let savedUiLang = UserDefaults.standard.string(forKey: "shiori.ui.language")
            .flatMap(SHAppLanguage.init(rawValue:)) ?? .traditionalChinese
        let currentAppleLang = (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String])?.first ?? ""
        let lastSyncedAppleLang = UserDefaults.standard.string(forKey: "shiori.ui.lastSyncedAppleLang") ?? ""
        if !lastSyncedAppleLang.isEmpty,
           !currentAppleLang.isEmpty,
           currentAppleLang.lowercased() != lastSyncedAppleLang.lowercased(),
           let iosPicked = Self.mapSystemLanguageTag(currentAppleLang) {
            // User changed language in iOS Settings -> Shiori Map -> Preferred Language
            self.appLanguage = iosPicked
            UserDefaults.standard.set(iosPicked.rawValue, forKey: "shiori.ui.language")
            UserDefaults.standard.set(currentAppleLang, forKey: "shiori.ui.lastSyncedAppleLang")
        } else {
            self.appLanguage = savedUiLang
            Self.syncAppleMapLanguageDefaults(savedUiLang)
        }

        self.enableFixedCameraAlerts = UserDefaults.standard.object(forKey: "shiori.alert.fixedCamera") as? Bool ?? true
        self.enableTechEnforcementAlerts = UserDefaults.standard.object(forKey: "shiori.alert.techEnforcement") as? Bool ?? true
        self.enableSectionSpeedAlerts = UserDefaults.standard.object(forKey: "shiori.alert.sectionSpeed") as? Bool ?? true
        self.enableJunctionRealViewPopup = UserDefaults.standard.object(forKey: "shiori.alert.junctionPopup") as? Bool ?? true
        self.junctionFallbackMode = UserDefaults.standard.string(forKey: "shiori.alert.junctionFallbackMode")
            .flatMap(SHJunctionFallbackMode.init(rawValue:)) ?? .topDownTactical
        self.enableVoiceGuidance = UserDefaults.standard.object(forKey: "shiori.alert.voiceGuidance") as? Bool ?? true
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
    }

    public func onVehicleModeChanged(_ vehicle: SHVehicleMode) {
        VehicleManagerSheetView.syncCustomPuck(for: vehicle, theme: self)
        guard autoSwitchByVehicle, let target = vehicleThemeBinding[vehicle] else { return }
        withAnimation(.spring(duration: 0.45)) {
            selectedPreset = target
            glassTintColor = Color(hex: target.defaultTintHex)
            routeGlowColor = Color(hex: target.defaultRouteGlowHex)
        }
    }

    public func setTunnelEnvironment(_ inTunnel: Bool) {
        guard inTunnel != isTunnelDarkActive else { return }
        // Smooth 0.6s anti-glare transition upon entering/exiting tunnel
        withAnimation(.easeInOut(duration: 0.6)) {
            isTunnelDarkActive = inTunnel
        }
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
        UserDefaults.standard.set(isSunlightHighContrast, forKey: "shiori.theme.sunlightHC")
        UserDefaults.standard.set(isGloveLargeButtonMode, forKey: "shiori.theme.gloveMode")
        UserDefaults.standard.set(autoRecenterMapAfterPan, forKey: "shiori.theme.autoRecenter")
        UserDefaults.standard.set(autoDetectClipboardLinks, forKey: "shiori.theme.clipboardDetect")
        UserDefaults.standard.set(showOfflineTrafficOverlay, forKey: "shiori.map.showOfflineTraffic")
        UserDefaults.standard.set(mapDisplayMode.rawValue, forKey: "shiori.map.displayMode")
        UserDefaults.standard.set(autoHideHudControls, forKey: "shiori.ui.autoHideHud")
        UserDefaults.standard.set(appLanguage.rawValue, forKey: "shiori.ui.language")
        UserDefaults.standard.set(enableFixedCameraAlerts, forKey: "shiori.alert.fixedCamera")
        UserDefaults.standard.set(enableTechEnforcementAlerts, forKey: "shiori.alert.techEnforcement")
        UserDefaults.standard.set(enableSectionSpeedAlerts, forKey: "shiori.alert.sectionSpeed")
        UserDefaults.standard.set(enableJunctionRealViewPopup, forKey: "shiori.alert.junctionPopup")
        UserDefaults.standard.set(junctionFallbackMode.rawValue, forKey: "shiori.alert.junctionFallbackMode")
        UserDefaults.standard.set(enableVoiceGuidance, forKey: "shiori.alert.voiceGuidance")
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
}

// MARK: - iOS 26 Native Liquid Glass ViewModifiers (Apple Maps Minimalist Style + iOS 18 Fallback)

/// Bug #135 (v1.0.63): Normalizes user's `theme.glassOpacity` slider (`0.25...0.92`) into `0.0...1.0`
/// so ALL Apple Maps Liquid Glass surfaces visibly scale from airy ultra-transparent glass to deep frosted solid!
private func normalizedGlassOpacityProgress(_ rawOpacity: Double) -> Double {
    min(1.0, max(0.0, (rawOpacity - 0.25) / (0.92 - 0.25)))
}

/// Authentic iOS 26 Apple Maps smoked dark frosted glass for the Top Navigation Banner:
/// high-contrast neutral charcoal glass with pure white foreground over both light & dark maps.
public struct SHAppleMapsTopBannerGlassModifier: ViewModifier {
    let theme: ThemeManager
    let cornerRadius: CGFloat

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let smokeColor = theme.isTunnelDarkActive
            ? Color(red: 0.08, green: 0.09, blue: 0.12)
            : Color(red: 0.13, green: 0.14, blue: 0.16)
        let t = normalizedGlassOpacityProgress(theme.glassOpacity)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let tintAlpha = theme.isSunlightHighContrast ? 0.90 : (0.24 + t * 0.68)
            content
                .environment(\.colorScheme, .dark)
                .glassEffect(
                    .regular.tint(smokeColor.opacity(tintAlpha)),
                    in: shape
                )
                .overlay(
                    shape.strokeBorder(
                        Color.white.opacity(theme.isSunlightHighContrast ? 0.72 : (0.14 + t * 0.10)),
                        lineWidth: theme.isSunlightHighContrast ? 1.5 : 0.6
                    )
                )
                .shadow(color: .black.opacity(0.14 + t * 0.14), radius: 18, x: 0, y: 8)
        } else {
            fallbackTopSmoke(content: content, shape: shape, smokeColor: smokeColor, t: t)
        }
        #else
        fallbackTopSmoke(content: content, shape: shape, smokeColor: smokeColor, t: t)
        #endif
    }

    @ViewBuilder
    private func fallbackTopSmoke(content: Content, shape: RoundedRectangle, smokeColor: Color, t: Double) -> some View {
        let materialAlpha = theme.isSunlightHighContrast ? 1.0 : (0.32 + t * 0.68)
        let smokeFillAlpha = theme.isSunlightHighContrast ? 0.94 : (0.24 + t * 0.70)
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
                            Color.white.opacity(theme.isSunlightHighContrast ? 0.80 : (0.20 + t * 0.14)),
                            Color.white.opacity(0.06)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: theme.isSunlightHighContrast ? 1.6 : 0.7
                )
            )
            .shadow(color: .black.opacity(0.16 + t * 0.16), radius: 18, x: 0, y: 8)
    }
}

/// Authentic iOS 26 Apple Maps pure crystal circular Liquid Glass orb for floating edge controls.
public struct SHAppleMapsOrbGlassModifier: ViewModifier {
    let theme: ThemeManager
    let highlightedTint: Color?

    public func body(content: Content) -> some View {
        let t = normalizedGlassOpacityProgress(theme.glassOpacity)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let isDark = theme.effectiveDarkMapMode
            let baseTint: Color = highlightedTint ?? (isDark ? Color(white: 0.12) : Color.white)
            let tintAlpha = highlightedTint != nil ? (0.16 + t * 0.26) : (0.04 + t * 0.62)
            content
                .glassEffect(.regular.tint(baseTint.opacity(tintAlpha)).interactive(), in: Circle())
                .overlay(
                    Circle().strokeBorder(
                        highlightedTint?.opacity(theme.isSunlightHighContrast ? 0.90 : 0.55)
                            ?? Color.white.opacity(theme.isSunlightHighContrast ? 0.85 : 0.26),
                        lineWidth: theme.isSunlightHighContrast ? 1.6 : 0.7
                    )
                )
                .shadow(color: .black.opacity(0.12 + t * 0.12), radius: 10, x: 0, y: 4)
        } else {
            fallbackOrb(content: content, t: t)
        }
        #else
        fallbackOrb(content: content, t: t)
        #endif
    }

    @ViewBuilder
    private func fallbackOrb(content: Content, t: Double) -> some View {
        let isDark = theme.effectiveDarkMapMode
        let materialAlpha = theme.isSunlightHighContrast ? 1.0 : (0.24 + t * 0.76)
        let fillAlpha = theme.isSunlightHighContrast ? 0.90 : (isDark ? (0.12 + t * 0.78) : (0.18 + t * 0.76))
        content
            .background {
                ZStack {
                    Circle().fill(isDark ? Material.ultraThinMaterial : Material.regularMaterial)
                        .opacity(materialAlpha)
                    if let tint = highlightedTint {
                        Circle().fill(tint.opacity(0.18 + t * 0.28))
                    } else {
                        Circle().fill(isDark ? Color(white: 0.12).opacity(fillAlpha) : Color.white.opacity(fillAlpha))
                    }
                }
            }
            .overlay(
                Circle().strokeBorder(
                    highlightedTint?.opacity(0.65)
                        ?? Color.white.opacity(isDark ? 0.22 : 0.72),
                    lineWidth: theme.isSunlightHighContrast ? 1.6 : 0.7
                )
            )
            .shadow(color: .black.opacity(isDark ? (0.16 + t * 0.18) : (0.08 + t * 0.12)), radius: 10, x: 0, y: 4)
    }
}

/// Authentic iOS 26 Apple Maps airy crystal floating Liquid Glass card for the bottom ETA sheet & slim pills.
public struct SHAppleMapsSheetGlassModifier: ViewModifier {
    let theme: ThemeManager
    let cornerRadius: CGFloat

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let t = normalizedGlassOpacityProgress(theme.glassOpacity)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let isDark = theme.effectiveDarkMapMode
            let tintBase = isDark ? Color(white: 0.10) : Color.white
            let tintAlpha = theme.isSunlightHighContrast ? 0.86 : (0.05 + t * 0.72)
            content
                .glassEffect(.regular.tint(tintBase.opacity(tintAlpha)), in: shape)
                .overlay(
                    shape.strokeBorder(
                        Color.white.opacity(theme.isSunlightHighContrast ? 0.88 : 0.28),
                        lineWidth: theme.isSunlightHighContrast ? 1.6 : 0.6
                    )
                )
                .shadow(color: .black.opacity(0.12 + t * 0.14), radius: 16, x: 0, y: 6)
        } else {
            fallbackSheet(content: content, shape: shape, t: t)
        }
        #else
        fallbackSheet(content: content, shape: shape, t: t)
        #endif
    }

    @ViewBuilder
    private func fallbackSheet(content: Content, shape: RoundedRectangle, t: Double) -> some View {
        let isDark = theme.effectiveDarkMapMode
        let materialAlpha = theme.isSunlightHighContrast ? 1.0 : (0.22 + t * 0.78)
        let fillAlpha = theme.isSunlightHighContrast ? 0.90 : (isDark ? (0.12 + t * 0.80) : (0.18 + t * 0.76))
        content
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
                            Color.white.opacity(theme.isSunlightHighContrast ? 0.92 : (isDark ? 0.28 : 0.78)),
                            Color.white.opacity(isDark ? 0.08 : 0.26)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: theme.isSunlightHighContrast ? 1.8 : 0.7
                )
            )
            .shadow(color: .black.opacity(isDark ? (0.16 + t * 0.18) : (0.08 + t * 0.12)), radius: 16, x: 0, y: 6)
    }
}

public struct SHLiquidGlassModifier: ViewModifier {
    let theme: ThemeManager
    let cornerRadius: CGFloat
    let prominent: Bool

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let t = normalizedGlassOpacityProgress(theme.glassOpacity)
        // Req #109 + Bug #135: Keep standard presets crystal-neutral while faithfully responding to `theme.glassOpacity`!
        let useNeutralCrystal = (theme.selectedPreset != .custom && !theme.isTunnelDarkActive)
        let effectiveTintAlpha: Double = useNeutralCrystal
            ? (0.06 + t * (prominent ? 0.68 : 0.54))
            : (0.14 + t * (prominent ? 0.70 : 0.56))
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let isDark = theme.effectiveDarkMapMode
            let baseTint: Color = useNeutralCrystal
                ? (isDark ? Color(white: 0.12) : Color.white)
                : theme.effectiveGlassTint
            content
                .glassEffect(
                    .regular.tint(baseTint.opacity(effectiveTintAlpha)),
                    in: shape
                )
                .overlay(
                    shape.strokeBorder(
                        Color.white.opacity(theme.isSunlightHighContrast ? 0.88 : 0.24),
                        lineWidth: theme.isSunlightHighContrast ? 1.8 : 0.6
                    )
                )
                .shadow(color: .black.opacity(0.12 + t * 0.12), radius: 12, x: 0, y: 5)
        } else {
            fallbackGlass(content: content, shape: shape, useNeutralCrystal: useNeutralCrystal, tintAlpha: effectiveTintAlpha, t: t)
        }
        #else
        fallbackGlass(content: content, shape: shape, useNeutralCrystal: useNeutralCrystal, tintAlpha: effectiveTintAlpha, t: t)
        #endif
    }

    @ViewBuilder
    private func fallbackGlass(content: Content, shape: RoundedRectangle, useNeutralCrystal: Bool, tintAlpha: Double, t: Double) -> some View {
        let isDark = theme.effectiveDarkMapMode
        let materialAlpha = theme.isSunlightHighContrast ? 1.0 : (0.22 + t * 0.78)
        let neutralFillAlpha = theme.isSunlightHighContrast
            ? 0.90
            : (isDark ? ((prominent ? 0.16 : 0.10) + t * 0.76) : (0.18 + t * 0.76))
        content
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
                            Color.white.opacity(theme.isSunlightHighContrast ? 0.92 : (isDark ? 0.30 : 0.72)),
                            Color.white.opacity(isDark ? 0.08 : 0.22)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: theme.isSunlightHighContrast ? 1.8 : 0.7
                )
            )
            .shadow(color: .black.opacity(isDark ? (0.14 + t * 0.16) : (0.08 + t * 0.12)), radius: 12, x: 0, y: 5)
    }
}

public extension View {
    func shLiquidGlass(_ theme: ThemeManager, cornerRadius: CGFloat = 24, prominent: Bool = false) -> some View {
        modifier(SHLiquidGlassModifier(theme: theme, cornerRadius: cornerRadius, prominent: prominent))
    }

    func shAppleMapsTopBannerGlass(_ theme: ThemeManager, cornerRadius: CGFloat = 28) -> some View {
        modifier(SHAppleMapsTopBannerGlassModifier(theme: theme, cornerRadius: cornerRadius))
    }

    func shAppleMapsOrbGlass(_ theme: ThemeManager, highlightedTint: Color? = nil) -> some View {
        modifier(SHAppleMapsOrbGlassModifier(theme: theme, highlightedTint: highlightedTint))
    }

    func shAppleMapsSheetGlass(_ theme: ThemeManager, cornerRadius: CGFloat = 30) -> some View {
        modifier(SHAppleMapsSheetGlassModifier(theme: theme, cornerRadius: cornerRadius))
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
