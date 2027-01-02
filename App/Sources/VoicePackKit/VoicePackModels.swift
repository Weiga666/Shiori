import Foundation
import AVFoundation
import CoreMedia
import CryptoKit
#if canImport(AVFAudio)
import AVFAudio
#endif
#if canImport(CallKit)
import CallKit
#endif
import Observation
import ShioriMapCoreSwift
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif

public struct SHCustomVoicePackManifest: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID = UUID()
    public var packName: String
    public var authorName: String
    public var createdAt: Date = Date()
    /// Maps `SHVoiceSlot.id` (semantic key, e.g. `"turn_left"`) -> relative audio filename inside pack folder (e.g. `"turn_left.wav"`)
    public var slotFiles: [String: String] = [:]
    /// Req #78 (v1.0.35): Optional per-language custom TTS text overrides bundled in `.svoice` (`[bcp47: [slotKey: text]]`).
    public var customTexts: [String: [String: String]]? = nil

    public init(
        id: UUID = UUID(),
        packName: String,
        authorName: String = "自訂錄製",
        createdAt: Date = Date(),
        slotFiles: [String: String] = [:],
        customTexts: [String: [String: String]]? = nil
    ) {
        self.id = id
        self.packName = packName
        self.authorName = authorName
        self.createdAt = createdAt
        self.slotFiles = slotFiles
        self.customTexts = customTexts
    }

    private enum CodingKeys: String, CodingKey {
        case id, packName, authorName, createdAt, slotFiles, customTexts
    }

    /// Normalizes a manifest slot key; returns nil for empty or purely numeric (unsupported legacy) keys.
    static func normalizedSlotKey(_ raw: String) -> String? {
        let k = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty, !k.allSatisfy({ $0.isNumber }) else { return nil }
        return k
    }

    /// Decoder for the `.svoice` manifest: `"slotFiles": {"turn_right": "turn_right.wav"}` keyed by semantic slot keys,
    /// with optional `id`/`authorName`/`createdAt`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let uuid = try? c.decode(UUID.self, forKey: .id) {
            self.id = uuid
        } else if let uuidStr = try? c.decode(String.self, forKey: .id), let parsed = UUID(uuidString: uuidStr) {
            self.id = parsed
        } else {
            self.id = UUID()
        }
        self.packName = (try? c.decode(String.self, forKey: .packName))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.authorName = (try? c.decode(String.self, forKey: .authorName))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "自訂語音包"

        if let date = try? c.decode(Date.self, forKey: .createdAt) {
            self.createdAt = date
        } else if let isoStr = try? c.decode(String.self, forKey: .createdAt) {
            let iso = ISO8601DateFormatter()
            self.createdAt = iso.date(from: isoStr) ?? Date()
        } else {
            self.createdAt = Date()
        }

        var parsedSlots: [String: String] = [:]
        if let strMap = try? c.decode([String: String].self, forKey: .slotFiles) {
            for (k, v) in strMap {
                if let key = Self.normalizedSlotKey(k), !v.isEmpty {
                    parsedSlots[key] = v
                }
            }
        }
        self.slotFiles = parsedSlots

        if let strTexts = try? c.decode([String: [String: String]].self, forKey: .customTexts) {
            var out: [String: [String: String]] = [:]
            for (lang, inner) in strTexts {
                var innerOut: [String: String] = [:]
                for (k, v) in inner {
                    if let key = Self.normalizedSlotKey(k), !v.isEmpty {
                        innerOut[key] = v
                    }
                }
                if !innerOut.isEmpty { out[lang] = innerOut }
            }
            self.customTexts = out.isEmpty ? nil : out
        } else {
            self.customTexts = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(packName, forKey: .packName)
        try c.encode(authorName, forKey: .authorName)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(slotFiles, forKey: .slotFiles)
        if let customTexts, !customTexts.isEmpty {
            try c.encode(customTexts, forKey: .customTexts)
        }
    }
}

/// Bug #123 / Req #96 (v1.0.51): Unified broadcast loudness boost applied to custom `.svoice` audio packs
/// (WAV/MP3/M4A), VOICEVOX `.vvm`, and System TTS so Bluetooth headsets & helmet intercoms are genuinely loud!
public enum SHVoiceBoostLevel: Int, CaseIterable, Codable, Sendable, Identifiable {
    case off = 0       // 原音（不額外增益）
    case standard = 1  // 標準增強（約 -10 dBFS RMS）
    case ultra = 2     // 藍牙／安全帽超強（約 -6.9 dBFS RMS，最高 +19 dB 軟限幅，預設）

    public var id: Int { rawValue }
}

/// Req #5 (v3.2.0): Controls how navigation prompts behave during an active cellular/VoIP phone call (CallKit).
/// Eliminates the +16~+22 dB ear-blast caused by `.ultra` voice boost hitting telephony/HFP channels!
public enum SHPhoneCallVoiceBehavior: String, CaseIterable, Codable, Sendable, Identifiable {
    case muted = "muted"
    case chimeOnly = "chime_only"
    case softDucked = "soft_ducked"

    public var id: String { rawValue }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.softDucked, .traditionalChinese): return "柔和低音 (-16 dB)"
        case (.softDucked, .english):            return "Soft Ducked (-16 dB)"
        case (.softDucked, .japanese):           return "控えめ音量 (-16 dB)"
        case (.chimeOnly, .traditionalChinese):  return "僅提示音"
        case (.chimeOnly, .english):             return "Chime Only"
        case (.chimeOnly, .japanese):            return "チャイムのみ"
        case (.muted, .traditionalChinese):      return "完全靜音"
        case (.muted, .english):                 return "Muted"
        case (.muted, .japanese):                return "ミュート"
        }
    }
}

/// v3.4.3: Three-mode navigation voice volume context with strict priority:
/// `.phoneCall` (CallKit) > `.media` (background music/podcast) > `.navigation` (quiet navigation).
public enum SHAudioVolumeContext: String, Sendable {
    case navigation
    case media
    case phoneCall
}

/// Req #5 (v3.2.0) + v3.4.3: Pure deterministic equal-loudness, call-protection, and 3-mode independent volume policy.
/// Automatically bypasses `.standard`/`.ultra` loudness boost and targets `-16 dBFS` RMS on CallKit phone calls,
/// `.voiceChat` sessions, Bluetooth HFP headsets, and built-in earpiece receivers.
public enum SHVoiceLoudnessPolicy {
    /// Default navigation voice volume (100%).
    public static let defaultNavigationVoiceVolume: Double = 1.0
    /// Default voice volume while background media/podcasts are playing (80%).
    public static let defaultMediaVoiceVolume: Double = 0.80
    /// Default voice volume during an active CallKit phone call (20%, linear on -16 dBFS calibrated audio).
    public static let defaultPhoneCallVoiceVolume: Double = 0.20
    /// Unified mute threshold for all 3 volume modes (<= 0.5% treats the active context as completely silent).
    public static let muteThreshold: Double = 0.005
    /// Explicit call-mode mute threshold (<= 0.5% skips AVAudioSession activation completely during calls).
    public static let phoneCallMuteThreshold: Double = 0.005
    /// -16.0 dB linear attenuation (`10^(-16/20) ≈ 0.1585`) retained for legacy compatibility references.
    public static let phoneCallSoftDuckMultiplier: Float = 0.1585
    /// -7.5 dB linear trim (`10^(-7.5/20) ≈ 0.422`) when outputting through HFP / `.voiceChat` / receiver outside calls.
    public static let communicationChannelTrimMultiplier: Float = 0.422
    /// Target RMS for equal-loudness communication calibration (`-16.0 dBFS` RMS ≈ 0.1585).
    public static let communicationTargetRMS: Double = 0.1585

    /// Strict volume context priority: CallKit `.phoneCall` > background `.media` > `.navigation`.
    /// Never misclassifies manual non-call Bluetooth HFP / `.voiceChat` as `.phoneCall`!
    nonisolated public static func resolveVolumeContext(
        hasActivePhoneCall: Bool,
        isMediaPlaying: Bool
    ) -> SHAudioVolumeContext {
        if hasActivePhoneCall {
            return .phoneCall
        }
        if isMediaPlaying {
            return .media
        }
        return .navigation
    }

    /// Pure migration helper shared by `init()`, `reloadFromUserDefaults()`, and `applySavedDeviceProfile()`.
    /// Fresh installs default to `0.80`; existing users upgrading without `"shiori.voice.mediaVolume"` inherit `voiceVolume`.
    nonisolated public static func resolveMediaVoiceVolume(
        savedMediaVolume: Double?,
        fallbackNavigationVolume: Double,
        hasSavedLegacyNavigationVolume: Bool
    ) -> Double {
        if let savedMediaVolume {
            return min(1.0, max(0.0, savedMediaVolume))
        }
        if hasSavedLegacyNavigationVolume {
            return min(1.0, max(0.0, fallbackNavigationVolume))
        }
        return defaultMediaVoiceVolume
    }

    /// Pure migration helper shared by `init()`, `reloadFromUserDefaults()`, and `applySavedDeviceProfile()`.
    /// Legacy `.muted` or `playVoiceDuringCall == false` ALWAYS migrates to `0.0`; other legacy modes migrate to `0.20`.
    nonisolated public static func resolvePhoneCallVoiceVolume(
        savedCallVolume: Double?,
        legacyBehavior: SHPhoneCallVoiceBehavior?,
        legacyPlayDuringCall: Bool?
    ) -> Double {
        if let savedCallVolume {
            return min(1.0, max(0.0, savedCallVolume))
        }
        if let legacyBehavior {
            switch legacyBehavior {
            case .muted:
                return 0.0
            case .softDucked, .chimeOnly:
                return defaultPhoneCallVoiceVolume
            }
        }
        if let legacyPlayDuringCall {
            return legacyPlayDuringCall ? defaultPhoneCallVoiceVolume : 0.0
        }
        return defaultPhoneCallVoiceVolume
    }

    nonisolated public static func rawVolume(
        for context: SHAudioVolumeContext,
        navigationVolume: Double,
        mediaVolume: Double,
        phoneCallVolume: Double
    ) -> Double {
        let raw: Double
        switch context {
        case .navigation: raw = navigationVolume
        case .media:      raw = mediaVolume
        case .phoneCall:  raw = phoneCallVolume
        }
        return min(1.0, max(0.0, raw))
    }

    nonisolated public static func isAudible(
        for context: SHAudioVolumeContext,
        navigationVolume: Double,
        mediaVolume: Double,
        phoneCallVolume: Double
    ) -> Bool {
        let vol = rawVolume(
            for: context,
            navigationVolume: navigationVolume,
            mediaVolume: mediaVolume,
            phoneCallVolume: phoneCallVolume
        )
        let threshold = (context == .phoneCall) ? phoneCallMuteThreshold : muteThreshold
        return vol > threshold
    }

    public static func isCommunicationChannel(
        sessionMode: AVAudioSession.Mode,
        outputPorts: [AVAudioSession.Port],
        hasActivePhoneCall: Bool,
        promptPlayAsPhoneCallOnBluetooth: Bool,
        isOtherMediaPlaying: Bool = false
    ) -> Bool {
        if hasActivePhoneCall || sessionMode == .voiceChat {
            return true
        }
        if outputPorts.contains(.bluetoothHFP) || outputPorts.contains(.builtInReceiver) {
            return true
        }
        let isCarPlay = outputPorts.contains(.carAudio)
        if promptPlayAsPhoneCallOnBluetooth && !isOtherMediaPlaying && !isCarPlay && SHAudioSessionPolicy.isBluetoothAudioConnected(portTypes: outputPorts) {
            return true
        }
        return false
    }

    public static func effectiveBoostLevel(
        requested: SHVoiceBoostLevel,
        hasActivePhoneCall: Bool,
        isCommunicationChannel: Bool
    ) -> SHVoiceBoostLevel {
        if hasActivePhoneCall || isCommunicationChannel {
            return .off
        }
        return requested
    }

    /// Independent 3-mode player volume (the three sliders NEVER multiply each other):
    /// - `.navigation` / `.media`: `<= 0.005` -> `0.0`; else perceptual `pow(v, 2.2)` (with `* 0.422` `-7.5 dB` trim on non-call HFP/receiver), floor `0.015`.
    /// - `.phoneCall`: `<= 0.005` -> `0.0`; else linear `min(1.0, max(0.015, Float(callVol)))` on `-16 dBFS` calibrated audio.
    nonisolated public static func effectivePlayerVolume(
        context: SHAudioVolumeContext,
        navigationVolume: Double,
        mediaVolume: Double,
        phoneCallVolume: Double,
        isCommunicationChannel: Bool
    ) -> Float {
        switch context {
        case .phoneCall:
            let callVol = min(1.0, max(0.0, phoneCallVolume))
            if callVol <= phoneCallMuteThreshold { return 0.0 }
            return min(1.0, max(0.015, Float(callVol)))
        case .navigation, .media:
            let v = rawVolume(
                for: context,
                navigationVolume: navigationVolume,
                mediaVolume: mediaVolume,
                phoneCallVolume: phoneCallVolume
            )
            if v <= muteThreshold { return 0.0 }
            // True perceptual taper: 100% -> 1.0 (0 dB), 50% -> 0.22 (-13 dB), 25% -> 0.047 (-26 dB)
            let base = Float(pow(v, 2.2))
            let scaled = isCommunicationChannel ? (base * communicationChannelTrimMultiplier) : base
            return min(1.0, max(0.015, scaled))
        }
    }
}

/// Req #91 (v1.0.48): For Japanese voice with an active `.svoice` audio pack, chooses which engine voices slots
/// that do NOT have a custom recorded audio clip in the pack.
public enum SHJapaneseMissingSlotFallback: String, CaseIterable, Codable, Sendable, Identifiable {
    case systemTTS = "systemTTS"
    case voicevox = "voicevox"

    public var id: String { rawValue }
}

/// Req #89 (v1.0.45): Cleanly separates System TTS text scripts from per-character VOICEVOX script packs.
public enum SHVoiceScriptTarget: Hashable, Sendable {
    case systemTTS(SHVoiceLanguage)
    case voicevoxCharacter(String)
}

/// Req #78 & #89 (v1.0.45): Strict playback resolution order for every voice slot:
/// `customAudio` (imported/recorded clip) > VOICEVOX character script pack (when active) OR System TTS text;
/// Easter Egg slots (`egg_depart`–`egg_rain_alert`) resolve to `.disabledOnSystemTTS` when using System TTS without audio.
public enum SHVoiceSlotSource: Sendable, Equatable {
    case customAudio
    case voicevoxCustomScript
    case voicevoxDefaultScript
    case customText
    case defaultText
    case disabledOnSystemTTS
}

private enum SHSpeechEngineMode: Equatable {
    case auto(systemFallback: String?)
    case systemTtsOnly(SHVoiceLanguage)
    case voicevoxOnly
}

private struct SHCustomClipSegment: Equatable, Sendable {
    let url: URL
    let pauseAfterSec: Double
}

private enum SHQueuedAudioItem: Equatable {
    case customClipSequence([SHCustomClipSegment])
    case speech(String, Double, SHSpeechEngineMode) // (phrase, postUtteranceDelaySeconds, engineMode)
}

/// File-scoped Swift-6-safe capture delegate for `AVSpeechSynthesizer.write(_:toBufferCallback:)`.
/// Resolves immediately on `didFinish` / `didCancel` / empty EOF buffer OR 180ms after the last PCM chunk
/// (avoiding the 1.5s iOS 18+ stall when Apple's write callback omits the trailing `frameLength == 0` sentinel).
private final class SHTtsBufferCaptureBox: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var synth: AVSpeechSynthesizer?
    private var samples: [Float] = []
    private var sampleRate: Double = 22_050.0
    private var finished: Bool = false
    private var idleWorkItem: DispatchWorkItem?
    private var continuation: CheckedContinuation<(samples: [Float], sampleRate: Double)?, Never>?

    init(
        continuation: CheckedContinuation<(samples: [Float], sampleRate: Double)?, Never>,
        synth: AVSpeechSynthesizer
    ) {
        self.continuation = continuation
        self.synth = synth
        super.init()
        synth.delegate = self
    }

    func appendSamples(_ chunk: [Float], sampleRate sr: Double) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        if sr > 0 { sampleRate = sr }
        samples.append(contentsOf: chunk)
        idleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.finishWithCollected()
        }
        idleWorkItem = work
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    func finishWithCollected() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        idleWorkItem?.cancel()
        idleWorkItem = nil
        let collected = samples
        let sr = sampleRate
        let cont = continuation
        continuation = nil
        synth?.delegate = nil
        synth = nil
        lock.unlock()
        cont?.resume(returning: collected.isEmpty ? nil : (collected, sr))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finishWithCollected()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finishWithCollected()
    }
}

/// Section 6 Voice Priority Arbitration (P1 Highest -> P4 Lowest).
/// Smaller rawValue = higher priority.
public enum SHVoicePriority: Int, Sendable, Comparable {
    case p1Arrival = 1      // 抵達播報、終點接近提示
    case p2PreManeuver = 2  // 動作前播報、動作後改播之動作前、關鍵安全警示
    case p3Preview = 3      // 預告動作播報、一般測速照相預告
    case p4PostManeuver = 4 // 動作後「繼續行駛 X 後…」距離＋下一動作播報、系統一般狀態

    public static func < (lhs: SHVoicePriority, rhs: SHVoicePriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

private struct SHPendingUtterance {
    let items: [SHQueuedAudioItem]
    let priority: SHVoicePriority
    let isSafety: Bool
    let isProtected: Bool
    let isPostManeuverEntry: Bool
    let enqueuedAt: TimeInterval
    let expiresAt: TimeInterval
    let stepRouteIndex: Int?
    let cameraID: Int32?
}

/// Req #108 (v1.0.59): Resolved iOS `AVAudioSession` tuple following ShioriTM iOS v3.5.162 (`SHNavigationApplication`).
public struct SHAudioSessionConfig: Equatable {
    public let category: AVAudioSession.Category
    public let mode: AVAudioSession.Mode
    public let options: AVAudioSession.CategoryOptions

    public init(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) {
        self.category = category
        self.mode = mode
        self.options = options
    }
}

/// Req #108 (v1.0.59): Pure, deterministic ShioriTM iOS v3.5.162 audio session resolution policy.
/// Mirrors `-[SHNavigationApplication resolvedAVAudioSessionMode]`,
/// `-[SHNavigationApplication resolvedAVAudioSessionCategoryOptionsAllowingDuckOthers:]`,
/// `-[SHNavigationApplication isBluetoothAudioConnected]`, and
/// `-[SHNavigationApplication setAudioSessionActive:allowDuckOthers:]`.
public enum SHAudioSessionPolicy {
    public static func isBluetoothAudioConnected(portTypes: [AVAudioSession.Port]) -> Bool {
        portTypes.contains { port in
            port == .bluetoothLE || port == .bluetoothA2DP || port == .bluetoothHFP
        }
    }

    public static func isCarPlayAudioConnected(portTypes: [AVAudioSession.Port]) -> Bool {
        portTypes.contains(.carAudio)
    }

    public static func resolveMode(
        useMediaSessionForPrompts: Bool,
        useMediaSessionOnlyOnFreeDrive: Bool,
        isNavigatingOrSimulating: Bool,
        hasPhoneCall: Bool,
        supportsVoicePrompt: Bool,
        isBluetoothConnected: Bool = false,
        isCarPlayConnected: Bool = false,
        isOtherMediaPlaying: Bool = false
    ) -> AVAudioSession.Mode {
        // On non-CarPlay Bluetooth routes or whenever external media is playing, always use `.default`
        // (unified media volume channel) so iOS hardware volume buttons never bind to an independent
        // VoicePrompt/Siri channel while music plays over A2DP!
        let preferMediaForBluetoothOrMusic = (isBluetoothConnected && !isCarPlayConnected) || (isOtherMediaPlaying && !isCarPlayConnected)
        let effectiveUseMedia = useMediaSessionForPrompts && !(useMediaSessionOnlyOnFreeDrive && isNavigatingOrSimulating)
        let forceDefault = hasPhoneCall || effectiveUseMedia || preferMediaForBluetoothOrMusic
        return (supportsVoicePrompt && !forceDefault) ? .voicePrompt : .default
    }

    public static func resolveCategoryOptions(
        allowDuckOthers: Bool,
        duckOtherApps: Bool,
        interruptSpokenAudio: Bool,
        isCarPlayConnected: Bool
    ) -> AVAudioSession.CategoryOptions {
        var opts: AVAudioSession.CategoryOptions
        if !allowDuckOthers {
            opts = [.mixWithOthers]
        } else if duckOtherApps || isCarPlayConnected {
            opts = [.duckOthers]
        } else {
            opts = [.mixWithOthers]
        }
        if interruptSpokenAudio {
            opts.formUnion([.interruptSpokenAudioAndMixWithOthers, .mixWithOthers])
        }
        return opts
    }

    public static func resolveSessionConfig(
        allowDuckOthers: Bool,
        duckOtherApps: Bool,
        interruptSpokenAudio: Bool,
        promptPlayAsPhoneCallOnBluetooth: Bool,
        useMediaSessionForPrompts: Bool,
        useMediaSessionOnlyOnFreeDrive: Bool,
        isNavigatingOrSimulating: Bool,
        hasPhoneCall: Bool,
        isBluetoothConnected: Bool,
        isCarPlayConnected: Bool,
        supportsVoicePrompt: Bool,
        isOtherMediaPlaying: Bool = false
    ) -> SHAudioSessionConfig {
        let opts = resolveCategoryOptions(
            allowDuckOthers: allowDuckOthers,
            duckOtherApps: duckOtherApps,
            interruptSpokenAudio: interruptSpokenAudio,
            isCarPlayConnected: isCarPlayConnected
        )
        // Never hijack Bluetooth A2DP music, active CallKit calls, or CarPlay into HFP
        // (`.playAndRecord` + `.voiceChat` + `.allowBluetooth`), which locks hardware volume buttons
        // to the telephony/HFP channel instead of A2DP media volume!
        if promptPlayAsPhoneCallOnBluetooth && isBluetoothConnected && !hasPhoneCall && !isCarPlayConnected && !isOtherMediaPlaying {
            return SHAudioSessionConfig(
                category: .playAndRecord,
                mode: .voiceChat,
                options: opts.union([.allowBluetooth])
            )
        }
        let mode = resolveMode(
            useMediaSessionForPrompts: useMediaSessionForPrompts,
            useMediaSessionOnlyOnFreeDrive: useMediaSessionOnlyOnFreeDrive,
            isNavigatingOrSimulating: isNavigatingOrSimulating,
            hasPhoneCall: hasPhoneCall,
            supportsVoicePrompt: supportsVoicePrompt,
            isBluetoothConnected: isBluetoothConnected,
            isCarPlayConnected: isCarPlayConnected,
            isOtherMediaPlaying: isOtherMediaPlaying
        )
        return SHAudioSessionConfig(
            category: .playback,
            mode: mode,
            options: opts
        )
    }
}

// MARK: - Req #111 (v1.0.62): Per-Audio-Output-Device Voice Profile Auto-Memory

public enum SHAudioOutputDeviceCategory: String, Codable, Sendable, CaseIterable {
    case builtInSpeaker
    case bluetooth
    case wired
    case carPlay
    case airPlay

    public var sfSymbolName: String {
        switch self {
        case .builtInSpeaker: return "iphone.gen3.radiowaves.left.and.right"
        case .bluetooth:      return "headphones"
        case .wired:          return "cable.connector"
        case .carPlay:        return "car.fill"
        case .airPlay:        return "airplayaudio"
        }
    }

    public var defaultZhTitle: String {
        switch self {
        case .builtInSpeaker: return "手機喇叭"
        case .bluetooth:      return "藍牙耳機"
        case .wired:          return "有線耳機"
        case .carPlay:        return "CarPlay 車機"
        case .airPlay:        return "AirPlay 音訊"
        }
    }

    public var defaultEnTitle: String {
        switch self {
        case .builtInSpeaker: return "iPhone Speaker"
        case .bluetooth:      return "Bluetooth Audio"
        case .wired:          return "Wired Headphones"
        case .carPlay:        return "CarPlay"
        case .airPlay:        return "AirPlay Audio"
        }
    }

    public var defaultJaTitle: String {
        switch self {
        case .builtInSpeaker: return "iPhone スピーカー"
        case .bluetooth:      return "Bluetooth オーディオ"
        case .wired:          return "有線イヤホン"
        case .carPlay:        return "CarPlay"
        case .airPlay:        return "AirPlay オーディオ"
        }
    }
}

public struct SHAudioRouteIdentity: Equatable, Sendable {
    public let profileKey: String
    public let displayName: String
    public let category: SHAudioOutputDeviceCategory

    public init(profileKey: String, displayName: String, category: SHAudioOutputDeviceCategory) {
        self.profileKey = profileKey
        self.displayName = displayName
        self.category = category
    }
}

/// Pure, deterministic resolver mapping `AVAudioSession.currentRoute.outputs` to a stable per-device profile key.
/// Crucially, Bluetooth A2DP / HFP / LE on the same named headset share the same `"bt:<normalizedName>"` key
/// so toggling Bluetooth Phone-Call (HFP) mode never splits a single headset into two separate profiles!
public enum SHAudioRouteResolver {
    public static let builtInSpeakerProfileKey = "builtin_speaker"

    private static func normalizedPortSlug(_ rawName: String) -> String {
        let collapsed = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed
    }

    public static func resolve(outputs: [(portType: AVAudioSession.Port, portName: String)]) -> SHAudioRouteIdentity {
        if let car = outputs.first(where: { $0.portType == .carAudio }) {
            let trimmed = car.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            let slug = normalizedPortSlug(trimmed)
            let key = slug.isEmpty ? "carplay" : "carplay:\(slug)"
            return SHAudioRouteIdentity(profileKey: key, displayName: trimmed, category: .carPlay)
        }
        if let bt = outputs.first(where: {
            $0.portType == .bluetoothA2DP || $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE
        }) {
            let trimmed = bt.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            let slug = normalizedPortSlug(trimmed)
            let key = slug.isEmpty ? "bluetooth" : "bt:\(slug)"
            return SHAudioRouteIdentity(profileKey: key, displayName: trimmed, category: .bluetooth)
        }
        if let air = outputs.first(where: { $0.portType == .airPlay }) {
            let trimmed = air.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            let slug = normalizedPortSlug(trimmed)
            let key = slug.isEmpty ? "airplay" : "airplay:\(slug)"
            return SHAudioRouteIdentity(profileKey: key, displayName: trimmed, category: .airPlay)
        }
        if let wired = outputs.first(where: {
            $0.portType == .headphones || $0.portType == .usbAudio || $0.portType == .lineOut || $0.portType == .HDMI
        }) {
            let trimmed = wired.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            let slug = normalizedPortSlug(trimmed)
            let key = (slug.isEmpty || slug == "headphones" || slug == "耳機") ? "wired_headphones" : "wired:\(slug)"
            return SHAudioRouteIdentity(profileKey: key, displayName: trimmed, category: .wired)
        }
        return SHAudioRouteIdentity(
            profileKey: builtInSpeakerProfileKey,
            displayName: "",
            category: .builtInSpeaker
        )
    }

    public static func currentSystemRouteIdentity() -> SHAudioRouteIdentity {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map {
            (portType: $0.portType, portName: $0.portName)
        }
        return resolve(outputs: outputs)
    }
}

/// Complete snapshot of all user-configurable voice & audio parameters remembered automatically per output device.
public struct SHAudioDeviceVoiceProfile: Codable, Equatable, Sendable, Identifiable {
    public var profileKey: String
    public var displayName: String
    public var category: SHAudioOutputDeviceCategory
    public var voiceVolume: Double
    public var mediaVoiceVolume: Double? = nil
    public var phoneCallVoiceVolume: Double? = nil
    public var voiceBoostLevel: SHVoiceBoostLevel
    public var bluetoothLeadInSilenceMs: Int
    public var duckOtherAppsDuringSpeech: Bool
    public var interruptSpokenAudioDuringSpeech: Bool
    public var playVoiceDuringPhoneCall: Bool
    public var phoneCallVoiceBehavior: SHPhoneCallVoiceBehavior?
    public var promptPlayAsPhoneCallOnBluetooth: Bool
    public var useMediaSessionForPrompts: Bool
    public var useMediaSessionOnlyOnFreeDrive: Bool
    public var voiceLanguage: SHVoiceLanguage
    public var activePackID: UUID?
    public var japanesePackFallbackMode: SHJapaneseMissingSlotFallback
    public var enableEasterEggVoices: Bool
    public var voicevoxSelectionKey: String
    public var voicevoxCharacterName: String
    public var voicevoxStyleName: String
    public var updatedAt: Date

    public var id: String { profileKey }

    public init(
        profileKey: String,
        displayName: String,
        category: SHAudioOutputDeviceCategory,
        voiceVolume: Double,
        mediaVoiceVolume: Double? = nil,
        phoneCallVoiceVolume: Double? = nil,
        voiceBoostLevel: SHVoiceBoostLevel,
        bluetoothLeadInSilenceMs: Int,
        duckOtherAppsDuringSpeech: Bool,
        interruptSpokenAudioDuringSpeech: Bool,
        playVoiceDuringPhoneCall: Bool,
        phoneCallVoiceBehavior: SHPhoneCallVoiceBehavior? = nil,
        promptPlayAsPhoneCallOnBluetooth: Bool,
        useMediaSessionForPrompts: Bool,
        useMediaSessionOnlyOnFreeDrive: Bool,
        voiceLanguage: SHVoiceLanguage,
        activePackID: UUID?,
        japanesePackFallbackMode: SHJapaneseMissingSlotFallback,
        enableEasterEggVoices: Bool,
        voicevoxSelectionKey: String = "",
        voicevoxCharacterName: String = "",
        voicevoxStyleName: String = "",
        updatedAt: Date = Date()
    ) {
        self.profileKey = profileKey
        self.displayName = displayName
        self.category = category
        self.voiceVolume = voiceVolume
        self.mediaVoiceVolume = mediaVoiceVolume
        self.phoneCallVoiceVolume = phoneCallVoiceVolume
        self.voiceBoostLevel = voiceBoostLevel
        self.bluetoothLeadInSilenceMs = bluetoothLeadInSilenceMs
        self.duckOtherAppsDuringSpeech = duckOtherAppsDuringSpeech
        self.interruptSpokenAudioDuringSpeech = interruptSpokenAudioDuringSpeech
        self.playVoiceDuringPhoneCall = playVoiceDuringPhoneCall
        self.phoneCallVoiceBehavior = phoneCallVoiceBehavior
        self.promptPlayAsPhoneCallOnBluetooth = promptPlayAsPhoneCallOnBluetooth
        self.useMediaSessionForPrompts = useMediaSessionForPrompts
        self.useMediaSessionOnlyOnFreeDrive = useMediaSessionOnlyOnFreeDrive
        self.voiceLanguage = voiceLanguage
        self.activePackID = activePackID
        self.japanesePackFallbackMode = japanesePackFallbackMode
        self.enableEasterEggVoices = enableEasterEggVoices
        self.voicevoxSelectionKey = voicevoxSelectionKey
        self.voicevoxCharacterName = voicevoxCharacterName
        self.voicevoxStyleName = voicevoxStyleName
        self.updatedAt = updatedAt
    }

    public static func encodeMapToJSONString(_ map: [String: SHAudioDeviceVoiceProfile]) -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(map) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decodeMapFromJSONString(_ jsonString: String) -> [String: SHAudioDeviceVoiceProfile] {
        guard let data = jsonString.data(using: .utf8) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: SHAudioDeviceVoiceProfile].self, from: data)) ?? [:]
    }
}

/// Manages custom `.svoice` voice packs, automatic per-slot fallback to the built-in TTS voice,
/// native `zh-TW` TTS for signalized traffic-light turn guidance (`prefix_at_signal`), urgent turn preemption,
/// background music ducking (`.duckOthers`), and helmet Bluetooth intercom anti-clipping lead-in silence (`0~500ms`).
@MainActor
@Observable
public final class AudioPromptManager: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    /// Req #77 (v1.0.34): Native on-device VOICEVOX `.vvm` voice engine (ずんだもん & any `.vvm` character pack!).
    public let voicevox = VoicevoxEngineManager()
    public private(set) var installedPacks: [SHCustomVoicePackManifest] = []
    /// Bug #118 (v1.0.48): `.svoice` archive files discovered inside app Documents (`VoicePacks/`, root, `VoicevoxModels/`).
    public private(set) var detectedLocalPackArchives: [URL] = []
    /// Bug #124 (v1.0.52): Live Bluetooth/audio-session diagnostics shown in Voice Settings so volume/route issues are immediately visible.
    public private(set) var lastAudioDiagnosticsSummary: String = ""
    /// Req #101 (v1.0.54): True while continuous looping test playback is active so the user can tune both
    /// the in-app volume sliders and iPhone's independent VoicePrompt hardware volume simultaneously!
    public private(set) var isContinuousVolumeTestPlaying: Bool = false
    /// v3.4.3: Transient context previewed by the continuous volume test (cleared to `nil` on `stopContinuousVolumeTest()`).
    public var volumeTestPreviewContext: SHAudioVolumeContext? = nil
    /// Req #111 (v1.0.62): Active audio output device route & per-device auto-saved voice profiles
    /// (persisted as a JSON String under `"shiori.voice.deviceProfiles.v1"` so `.sbak` backups preserve all devices!).
    public private(set) var currentAudioDeviceProfileKey: String = SHAudioRouteResolver.builtInSpeakerProfileKey
    public private(set) var currentAudioDeviceDisplayName: String = ""
    public private(set) var currentAudioDeviceCategory: SHAudioOutputDeviceCategory = .builtInSpeaker
    public private(set) var savedAudioDeviceProfiles: [String: SHAudioDeviceVoiceProfile] = [:]
    @ObservationIgnored private var isApplyingDeviceProfile: Bool = false
    @ObservationIgnored private var packFolderURLsByID: [UUID: URL] = [:]
    /// Req #78 (v1.0.35): Per-language user-edited TTS text overrides (`[SHVoiceLanguage.rawValue: [slotID: customText]]`),
    /// persisted under `"shiori.voice.customTtsTexts.v2"` so it is automatically included in `.sbak` backups!
    public private(set) var customTtsTextsByLanguage: [String: [String: String]] = [:]
    public var activePackID: UUID? {
        didSet {
            UserDefaults.standard.set(activePackID?.uuidString, forKey: "shiori.voice.activePackID")
            saveCurrentSettingsToActiveDeviceProfile()
        }
    }
    /// Req #91 (v1.0.48): When using a custom `.svoice` under Japanese voice, chooses whether missing slots fall back
    /// to standard Japanese System TTS or the active VOICEVOX `.vvm` character!
    public var japanesePackFallbackMode: SHJapaneseMissingSlotFallback {
        didSet {
            UserDefaults.standard.set(japanesePackFallbackMode.rawValue, forKey: "shiori.voice.jpPackFallbackMode")
            saveCurrentSettingsToActiveDeviceProfile()
        }
    }
    /// Configurable 0...500ms silent PCM wake-up buffer so Bluetooth HFP/A2DP intercoms never clip the first word!
    public var bluetoothLeadInSilenceMs: Int {
        didSet {
            UserDefaults.standard.set(bluetoothLeadInSilenceMs, forKey: "shiori.voice.btLeadInMs")
            saveCurrentSettingsToActiveDeviceProfile()
        }
    }
    /// Req #108 (v1.0.59) — ShioriTM `iOSMediaPlayerType == 1` (default `true`): Duck other apps while speaking.
    public var duckOtherAppsDuringSpeech: Bool {
        didSet {
            UserDefaults.standard.set(duckOtherAppsDuringSpeech, forKey: "shiori.voice.audio.duckOtherApps")
            saveCurrentSettingsToActiveDeviceProfile()
            if oldValue != duckOtherAppsDuringSpeech && isContinuousVolumeTestPlaying {
                rebuildContinuousVolumeTestLoop()
            }
        }
    }
    /// Req #108 (v1.0.59) — ShioriTM `promptInterruptSpokenAudio` (default `true`): Pause podcasts/audiobooks while speaking.
    public var interruptSpokenAudioDuringSpeech: Bool {
        didSet {
            UserDefaults.standard.set(interruptSpokenAudioDuringSpeech, forKey: "shiori.voice.audio.interruptSpokenAudio")
            saveCurrentSettingsToActiveDeviceProfile()
            if oldValue != interruptSpokenAudioDuringSpeech && isContinuousVolumeTestPlaying {
                rebuildContinuousVolumeTestLoop()
            }
        }
    }
    /// v3.4.3: Independent navigation voice volume during active CallKit phone calls (`0.0...1.0`, default `0.20`).
    /// Dual-writes legacy `"shiori.voice.audio.phoneCallBehavior"` / `"shiori.voice.audio.playVoiceDuringCall"` keys for compatibility.
    public var phoneCallVoiceVolume: Double {
        didSet {
            UserDefaults.standard.set(phoneCallVoiceVolume, forKey: "shiori.voice.audio.phoneCallVolume")
            let isCallMuted = phoneCallVoiceVolume <= SHVoiceLoudnessPolicy.phoneCallMuteThreshold
            UserDefaults.standard.set(
                isCallMuted ? SHPhoneCallVoiceBehavior.muted.rawValue : SHPhoneCallVoiceBehavior.softDucked.rawValue,
                forKey: "shiori.voice.audio.phoneCallBehavior"
            )
            UserDefaults.standard.set(!isCallMuted, forKey: "shiori.voice.audio.playVoiceDuringCall")
            saveCurrentSettingsToActiveDeviceProfile()
            applyLiveVolumeToActivePlayers()
            if currentHasPhoneCall() {
                if isCallMuted {
                    setContinuousOverspeedAlarm(active: false)
                    interruptCurrentPlaybackOnly()
                    stopContinuousVolumeTest()
                    deactivateAudioSessionImmediatelyIfIdle()
                } else if isContinuousVolumeTestPlaying && !isApplyingDeviceProfile {
                    setVolumeTestPreviewContext(.phoneCall)
                }
            } else if isContinuousVolumeTestPlaying && !isApplyingDeviceProfile {
                setVolumeTestPreviewContext(.phoneCall)
            }
        }
    }
    /// Legacy compatibility bridge for v3.2.0 `SHPhoneCallVoiceBehavior` (driven by `phoneCallVoiceVolume`).
    public var phoneCallVoiceBehavior: SHPhoneCallVoiceBehavior {
        get {
            phoneCallVoiceVolume <= SHVoiceLoudnessPolicy.phoneCallMuteThreshold ? .muted : .softDucked
        }
        set {
            switch newValue {
            case .muted:
                if phoneCallVoiceVolume > SHVoiceLoudnessPolicy.phoneCallMuteThreshold {
                    phoneCallVoiceVolume = 0.0
                }
            case .softDucked, .chimeOnly:
                if phoneCallVoiceVolume <= SHVoiceLoudnessPolicy.phoneCallMuteThreshold {
                    phoneCallVoiceVolume = SHVoiceLoudnessPolicy.defaultPhoneCallVoiceVolume
                }
            }
        }
    }
    /// Legacy compatibility bridge (`true` when `phoneCallVoiceVolume > 0.005`, `false` when muted).
    public var playVoiceDuringPhoneCall: Bool {
        get { phoneCallVoiceVolume > SHVoiceLoudnessPolicy.phoneCallMuteThreshold }
        set {
            phoneCallVoiceVolume = newValue ? SHVoiceLoudnessPolicy.defaultPhoneCallVoiceVolume : 0.0
        }
    }
    /// Req #8 coordination callback: fires `true` when navigation acquires audio focus and `false` right after `.notifyOthersOnDeactivation`.
    @ObservationIgnored public var onAudioFocusStateChanged: ((Bool) -> Void)?
    /// Req #108 (v1.0.59) — ShioriTM `promptPlayAsPhoneCall` (default `false`): Automatically route via Bluetooth HFP call channel
    /// (`.playAndRecord` + `.voiceChat` + `.allowBluetooth`) ONLY when Bluetooth audio output (A2DP/HFP/LE) is connected.
    public var promptPlayAsPhoneCallOnBluetooth: Bool {
        didSet {
            UserDefaults.standard.set(promptPlayAsPhoneCallOnBluetooth, forKey: "shiori.voice.audio.btPlayAsPhoneCall")
            saveCurrentSettingsToActiveDeviceProfile()
            if oldValue != promptPlayAsPhoneCallOnBluetooth && isContinuousVolumeTestPlaying {
                rebuildContinuousVolumeTestLoop()
            }
        }
    }
    /// Req #108 (v1.0.59) — ShioriTM `useMediaSessionToPlayIndication` (default `false`): Force `.default` Media mode instead of `.voicePrompt`.
    public var useMediaSessionForPrompts: Bool {
        didSet {
            UserDefaults.standard.set(useMediaSessionForPrompts, forKey: "shiori.voice.audio.useMediaSession")
            saveCurrentSettingsToActiveDeviceProfile()
            if oldValue != useMediaSessionForPrompts && isContinuousVolumeTestPlaying {
                rebuildContinuousVolumeTestLoop()
            }
        }
    }
    /// Req #108 (v1.0.59) — ShioriTM `useMediaSessionToPlayIndicationOnlyOnFreeNavi` (default `true`):
    /// When `useMediaSessionForPrompts` is enabled, apply Media mode only in cruise/free-drive mode (active navigation keeps `.voicePrompt`).
    public var useMediaSessionOnlyOnFreeDrive: Bool {
        didSet {
            UserDefaults.standard.set(useMediaSessionOnlyOnFreeDrive, forKey: "shiori.voice.audio.useMediaOnlyOnFreeDrive")
            saveCurrentSettingsToActiveDeviceProfile()
            if oldValue != useMediaSessionOnlyOnFreeDrive && isContinuousVolumeTestPlaying {
                rebuildContinuousVolumeTestLoop()
            }
        }
    }
    /// Synced from `NavSessionController` (`driveMode == .activeNavigation || isSimulating`) to mirror ShioriTM `isNavigating || isSimulating`.
    @ObservationIgnored public var isNavigatingOrSimulating: Bool = false
    /// Live cellular/VoIP phone call status monitored via `CallKit.CXCallObserver`.
    public private(set) var hasActivePhoneCall: Bool = false
    /// Bug #50, #123 & #127 (v1.0.54) + v3.4.3: Independent general navigation voice volume (when no media/call is active;
    /// perceptual logarithmic audio taper `pow(v, 2.2)` when > 0.005, completely silent at <= 0.005).
    public var voiceVolume: Double {
        didSet {
            UserDefaults.standard.set(voiceVolume, forKey: "shiori.voice.volume")
            saveCurrentSettingsToActiveDeviceProfile()
            applyLiveVolumeToActivePlayers()
            if !isApplyingDeviceProfile && currentEffectiveVolumeContext() == .navigation && voiceVolume <= SHVoiceLoudnessPolicy.muteThreshold {
                setContinuousOverspeedAlarm(active: false)
                interruptCurrentPlaybackOnly()
                deactivateAudioSessionImmediatelyIfIdle()
            }
            if isContinuousVolumeTestPlaying && !isApplyingDeviceProfile {
                setVolumeTestPreviewContext(.navigation)
            }
        }
    }
    /// v3.4.3: Independent navigation voice volume while background media/podcasts are playing (`0.0...1.0`, fresh default `0.80`).
    public var mediaVoiceVolume: Double {
        didSet {
            UserDefaults.standard.set(mediaVoiceVolume, forKey: "shiori.voice.mediaVolume")
            saveCurrentSettingsToActiveDeviceProfile()
            applyLiveVolumeToActivePlayers()
            if !isApplyingDeviceProfile && currentEffectiveVolumeContext() == .media && mediaVoiceVolume <= SHVoiceLoudnessPolicy.muteThreshold {
                setContinuousOverspeedAlarm(active: false)
                interruptCurrentPlaybackOnly()
                deactivateAudioSessionImmediatelyIfIdle()
            }
            if isContinuousVolumeTestPlaying && !isApplyingDeviceProfile {
                setVolumeTestPreviewContext(.media)
            }
        }
    }

    private func liveOtherMediaPlaying() -> Bool {
        let session = AVAudioSession.sharedInstance()
        return session.isOtherAudioPlaying || session.secondaryAudioShouldBeSilencedHint
    }

    private func currentMediaPlayingSnapshot() -> Bool {
        if let captured = capturedMediaActiveForSession {
            return captured
        }
        return liveOtherMediaPlaying()
    }

    /// T-20270101-16: Fresh latch whenever Shiori does not hold the session; while the session is held the
    /// latch may only be UPGRADED (`false -> true`) so music started after the first prompt of a long-lived
    /// session (overspeed beep, back-to-back prompts, stuck busy release) can never be ignored by the
    /// HFP / VoicePrompt routing decision. Pausing media mid-utterance still never flips `true -> false`.
    private func latchMediaPlayingSnapshotIfNeeded() {
        let live = liveOtherMediaPlaying()
        if !isAudioSessionActive || capturedMediaActiveForSession == nil {
            capturedMediaActiveForSession = live
        } else if live, capturedMediaActiveForSession == false {
            capturedMediaActiveForSession = true
        }
    }

    private func currentEffectiveVolumeContext() -> SHAudioVolumeContext {
        SHVoiceLoudnessPolicy.resolveVolumeContext(
            hasActivePhoneCall: currentHasPhoneCall(),
            isMediaPlaying: currentMediaPlayingSnapshot()
        )
    }

    private func isCurrentRouteCommunicationChannel(hasCall: Bool? = nil) -> Bool {
        let session = AVAudioSession.sharedInstance()
        let outputPorts = session.currentRoute.outputs.map(\.portType)
        let callActive = hasCall ?? currentHasPhoneCall()
        return SHVoiceLoudnessPolicy.isCommunicationChannel(
            sessionMode: session.mode,
            outputPorts: outputPorts,
            hasActivePhoneCall: callActive,
            promptPlayAsPhoneCallOnBluetooth: promptPlayAsPhoneCallOnBluetooth,
            isOtherMediaPlaying: currentMediaPlayingSnapshot()
        )
    }

    private func effectiveBoostLevel(for context: SHAudioVolumeContext) -> SHVoiceBoostLevel {
        let hasCall = (context == .phoneCall) || currentHasPhoneCall()
        let isComm = isCurrentRouteCommunicationChannel(hasCall: hasCall)
        return SHVoiceLoudnessPolicy.effectiveBoostLevel(
            requested: voiceBoostLevel,
            hasActivePhoneCall: hasCall,
            isCommunicationChannel: isComm
        )
    }

    private func shouldUseCommunicationEqualLoudness(for context: SHAudioVolumeContext) -> Bool {
        let hasCall = (context == .phoneCall) || currentHasPhoneCall()
        return isCurrentRouteCommunicationChannel(hasCall: hasCall)
    }

    private var effectiveBoostLevelForCurrentChannel: SHVoiceBoostLevel {
        effectiveBoostLevel(for: currentEffectiveVolumeContext())
    }

    private var shouldUseCommunicationEqualLoudness: Bool {
        shouldUseCommunicationEqualLoudness(for: currentEffectiveVolumeContext())
    }

    private var effectivePlayerVolume: Float {
        let hasCall = currentHasPhoneCall()
        let context = SHVoiceLoudnessPolicy.resolveVolumeContext(
            hasActivePhoneCall: hasCall,
            isMediaPlaying: currentMediaPlayingSnapshot()
        )
        let isComm = isCurrentRouteCommunicationChannel(hasCall: hasCall)
        return SHVoiceLoudnessPolicy.effectivePlayerVolume(
            context: context,
            navigationVolume: voiceVolume,
            mediaVolume: mediaVoiceVolume,
            phoneCallVolume: phoneCallVoiceVolume,
            isCommunicationChannel: isComm
        )
    }

    private var effectiveVolumeTestPlayerVolume: Float {
        let context = volumeTestPreviewContext ?? currentEffectiveVolumeContext()
        let hasCall = (context == .phoneCall) || currentHasPhoneCall()
        let isComm = isCurrentRouteCommunicationChannel(hasCall: hasCall)
        return SHVoiceLoudnessPolicy.effectivePlayerVolume(
            context: context,
            navigationVolume: voiceVolume,
            mediaVolume: mediaVoiceVolume,
            phoneCallVolume: phoneCallVoiceVolume,
            isCommunicationChannel: isComm
        )
    }

    private var effectiveChimeVolume: Float {
        effectivePlayerVolume
    }

    private func applyLiveVolumeToActivePlayers(forceExtraCallClamp: Bool = false) {
        let liveVol = effectivePlayerVolume
        let clampedActive = forceExtraCallClamp ? min(liveVol, 0.05) : liveVol
        activePlayer?.volume = clampedActive
        let testVol = forceExtraCallClamp ? min(effectiveVolumeTestPlayerVolume, 0.05) : effectiveVolumeTestPlayerVolume
        volumeTestLoopPlayer?.volume = testVol
        chimePlayer?.volume = forceExtraCallClamp ? min(effectiveChimeVolume, 0.05) : effectiveChimeVolume
        overspeedAlarmPlayer?.volume = clampedActive <= 0.001
            ? 0.0
            : Float(min(1.0, Double(clampedActive) * 0.92))
    }
    public var voiceBoostLevel: SHVoiceBoostLevel {
        didSet {
            UserDefaults.standard.set(voiceBoostLevel.rawValue, forKey: "shiori.voice.boostLevel")
            UserDefaults.standard.set(voiceBoostLevel != .off, forKey: "shiori.voice.loudnessBoost")
            boostedCustomClipCache.removeAll()
            synthesizedTtsWavCache.removeAll()
            saveCurrentSettingsToActiveDeviceProfile()
        }
    }
    public var voiceLoudnessBoost: Bool {
        get { voiceBoostLevel != .off }
        set { voiceBoostLevel = newValue ? .ultra : .off }
    }
    /// Req #74 & #75 (v1.0.32–v1.0.33): Independent navigation voice language (`zh-TW` / `en-US` / `ja-JP`), decoupled from UI language!
    /// Bug #106 (v1.0.39): Switching voice language resets active voice-pack selections (`.svoice` and Japanese-only VOICEVOX)
    /// back to default so the newly chosen language speaks cleanly and UI pickers stay synchronized!
    public var voiceLanguage: SHVoiceLanguage {
        didSet {
            UserDefaults.standard.set(voiceLanguage.rawValue, forKey: "shiori.voice.language")
            guard !isApplyingDeviceProfile else { return }
            guard oldValue != voiceLanguage else { return }
            if activePackID != nil {
                activePackID = nil
            }
            if voiceLanguage != .japanese && voicevox.isActive {
                voicevox.deactivateVoicevox(markUserDisabled: true, notifyChange: false)
            }
            saveCurrentSettingsToActiveDeviceProfile()
        }
    }
    /// Req #76 (v1.0.33): Enables playful Easter Egg voice prompts (Slots egg_depart–egg_rain_alert, Zundamon Japanese scripts
    /// out-of-the-box via TTS or custom imported VOICEVOX `.wav`/`.mp3`/`.m4a` files). Never blocks safety prompts!
    public var enableEasterEggVoices: Bool {
        didSet {
            UserDefaults.standard.set(enableEasterEggVoices, forKey: "shiori.voice.easterEggs")
            saveCurrentSettingsToActiveDeviceProfile()
        }
    }
    public var isMuted: Bool = false {
        didSet {
            if isMuted {
                setContinuousOverspeedAlarm(active: false)
            }
        }
    }
    /// Req #52 (v1.0.24): True while the highest-priority P0 continuous overspeed radar beep is sounding.
    public private(set) var isOverspeedAlarmActive: Bool = false

    /// True while playing a `POST_MANEUVER` (P4) or segment-entry early-P3 navigation announcement so lower/camera prompts wait cleanly.
    public var isSpeakingNavigationPostManeuver: Bool {
        (isPlayingQueue || isPreparingAudio || speechSynthesizer.isSpeaking || activePlayer != nil)
            && !activeIsSafetyAlert
            && (activePriority == .p4PostManeuver || activeIsPostManeuverSegmentEntry)
    }

    /// Bug #95 (v1.0.31) Helper: True while a speed camera / enforcement voice alert is actively playing so the P0
    /// overspeed beep waits cleanly until the camera announcement finishes or gets interrupted!
    public var isSpeakingSafetyAlert: Bool {
        (isPlayingQueue || isPreparingAudio || speechSynthesizer.isSpeaking || activePlayer != nil) && activeIsSafetyAlert
    }

    /// Req #51 (v1.0.24): True while any navigation or safety utterance is actively speaking or queued.
    public var isBusySpeaking: Bool {
        isPlayingQueue || isPreparingAudio || speechSynthesizer.isSpeaking || activePlayer != nil
    }

    private var isPreparingAudio: Bool {
        isSynthesizingAudio || isPlayingLeadInSilence
    }

    @ObservationIgnored private var promptQueue: [SHQueuedAudioItem] = []
    @ObservationIgnored private var isPlayingQueue: Bool = false
    @ObservationIgnored private var activePriority: SHVoicePriority?
    @ObservationIgnored private var activeIsSafetyAlert: Bool = false
    @ObservationIgnored private var activeIsProtected: Bool = false
    @ObservationIgnored private var activeIsPostManeuverSegmentEntry: Bool = false
    /// Req #51 (v1.0.24): Separate nav vs safety follow-up slots so camera & turn follow-ups NEVER overwrite each other!
    @ObservationIgnored private var pendingNavFollowUp: SHPendingUtterance?
    @ObservationIgnored private var pendingSafetyFollowUp: SHPendingUtterance?
    @ObservationIgnored private var currentItemStartedAt: TimeInterval = 0
    @ObservationIgnored private var currentItemEstimatedDuration: TimeInterval = 0
    @ObservationIgnored private var playbackEpoch: UInt64 = 0
    @ObservationIgnored private var activeUtteranceID: ObjectIdentifier?
    @ObservationIgnored private var activeUtteranceDidStart: Bool = false
    @ObservationIgnored private var activePlayer: AVAudioPlayer?
    @ObservationIgnored private var activePlayerWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var volumeTestLoopPlayer: AVAudioPlayer?
    @ObservationIgnored private var volumeTestPrepTask: Task<Void, Never>?
    @ObservationIgnored private var volumeTestPrepGeneration: UInt64 = 0
    @ObservationIgnored private var volumeTestLoopIsCommunicationCalibrated: Bool? = nil
    @ObservationIgnored private var volumeTestPrepCommCalibrated: Bool? = nil
    @ObservationIgnored private var leadInPlayer: AVAudioPlayer?
    @ObservationIgnored private var chimePlayer: AVAudioPlayer?
    @ObservationIgnored private var chimeWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var overspeedAlarmPlayer: AVAudioPlayer?
    @ObservationIgnored private var speechSynthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var ttsRenderSynthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var currentSpeechPauseAfterSec: Double = 0.0
    @ObservationIgnored private var isSynthesizingAudio: Bool = false
    @ObservationIgnored private var isPlayingLeadInSilence: Bool = false
    @ObservationIgnored private var queueRunnerTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var utteranceWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var sessionObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var outputVolumeObserver: NSKeyValueObservation?
    #if canImport(CallKit)
    @ObservationIgnored private let callObserver = CXCallObserver()
    #endif
    @ObservationIgnored private var isAudioSessionActive: Bool = false
    /// Tracks whether `AVAudioSession` currently holds a non-idle category/mode/options (e.g. `.voicePrompt`,
    /// `.duckOthers`, or `.playAndRecord`/`.voiceChat`) that must be reset to `.playback`/`.default`/`[.mixWithOthers]` once idle.
    @ObservationIgnored private var sessionNeedsHardwareReset: Bool = false
    /// T-20270101-16: `true` whenever Shiori MAY own an active `AVAudioSession` even though `isAudioSessionActive`
    /// is `false` (e.g. `setActive(true)` failed but `AVAudioPlayer.play()` / `AVSpeechSynthesizer` implicitly
    /// activated the shared session anyway). Idle release must still call `setActive(false)` in that case;
    /// otherwise iOS keeps the hardware volume buttons bound to Shiori's session for the rest of the drive.
    @ObservationIgnored private var sessionMayBeImplicitlyActive: Bool = false
    /// T-20270101-16: Human-readable record of the last resolved category/mode/options + inputs (diagnostics).
    @ObservationIgnored private var lastSessionDecisionNote: String = ""
    @ObservationIgnored private var sessionDeactivateRetryTask: Task<Void, Never>?
    @ObservationIgnored private var sessionDeactivateRetryAttempt: Int = 0
    /// v3.4.3: Latched right before `activateAudioSession()` when `!isAudioSessionActive` so pausing a Podcast
    /// mid-utterance never flips the active volume mode from `.media` to `.navigation` mid-sentence.
    @ObservationIgnored private var capturedMediaActiveForSession: Bool? = nil
    @ObservationIgnored private var lastEasterEggTimestamps: [String: TimeInterval] = [:]
    @ObservationIgnored private var lastArrivedSpokenTimestamp: TimeInterval = 0
    @ObservationIgnored private var boostedCustomClipCache: [String: Data] = [:]
    @ObservationIgnored private var synthesizedTtsWavCache: [String: Data] = [:]

    public static var voicePacksRootDirectory: URL {
        let dir = BackupManager.userDataDirectory.appendingPathComponent("VoicePacks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Bug #118 (v1.0.48): Top-level visible `Documents/VoicePacks/` folder in iOS Files App (`我的 iPhone → Shiori 導航 → VoicePacks`)
    /// so users can simply drop `.svoice` files or unzipped folders directly into it!
    public static var visibleVoicePacksDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? BackupManager.userDataDirectory
        let dir = docs.appendingPathComponent("VoicePacks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public override init() {
        let savedMs = UserDefaults.standard.object(forKey: "shiori.voice.btLeadInMs") as? Int
        self.bluetoothLeadInSilenceMs = savedMs ?? 220
        self.duckOtherAppsDuringSpeech = UserDefaults.standard.object(forKey: "shiori.voice.audio.duckOtherApps") as? Bool ?? true
        self.interruptSpokenAudioDuringSpeech = UserDefaults.standard.object(forKey: "shiori.voice.audio.interruptSpokenAudio") as? Bool ?? true
        let savedVol = UserDefaults.standard.object(forKey: "shiori.voice.volume") as? Double
        let resolvedNavVol = (savedVol != nil)
            ? min(1.0, max(0.0, savedVol!))
            : SHVoiceLoudnessPolicy.defaultNavigationVoiceVolume
        self.voiceVolume = resolvedNavVol
        let savedMediaVol = UserDefaults.standard.object(forKey: "shiori.voice.mediaVolume") as? Double
        self.mediaVoiceVolume = SHVoiceLoudnessPolicy.resolveMediaVoiceVolume(
            savedMediaVolume: savedMediaVol,
            fallbackNavigationVolume: resolvedNavVol,
            hasSavedLegacyNavigationVolume: savedVol != nil
        )
        let savedCallVol = UserDefaults.standard.object(forKey: "shiori.voice.audio.phoneCallVolume") as? Double
        let savedBehavior = UserDefaults.standard.string(forKey: "shiori.voice.audio.phoneCallBehavior")
            .flatMap(SHPhoneCallVoiceBehavior.init(rawValue:))
        let legacyPlayDuringCall = UserDefaults.standard.object(forKey: "shiori.voice.audio.playVoiceDuringCall") as? Bool
        self.phoneCallVoiceVolume = SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(
            savedCallVolume: savedCallVol,
            legacyBehavior: savedBehavior,
            legacyPlayDuringCall: legacyPlayDuringCall
        )
        self.promptPlayAsPhoneCallOnBluetooth = UserDefaults.standard.object(forKey: "shiori.voice.audio.btPlayAsPhoneCall") as? Bool ?? false
        self.useMediaSessionForPrompts = UserDefaults.standard.object(forKey: "shiori.voice.audio.useMediaSession") as? Bool ?? false
        self.useMediaSessionOnlyOnFreeDrive = UserDefaults.standard.object(forKey: "shiori.voice.audio.useMediaOnlyOnFreeDrive") as? Bool ?? true
        if let savedLevel = UserDefaults.standard.object(forKey: "shiori.voice.boostLevel") as? Int,
           let parsedLevel = SHVoiceBoostLevel(rawValue: savedLevel) {
            self.voiceBoostLevel = parsedLevel
        } else {
            let legacyBoost = UserDefaults.standard.object(forKey: "shiori.voice.loudnessBoost") as? Bool ?? true
            self.voiceBoostLevel = legacyBoost ? .ultra : .off
        }
        self.voiceLanguage = UserDefaults.standard.string(forKey: "shiori.voice.language")
            .flatMap(SHVoiceLanguage.init(rawValue:)) ?? .traditionalChinese
        self.enableEasterEggVoices = UserDefaults.standard.object(forKey: "shiori.voice.easterEggs") as? Bool ?? true
        self.japanesePackFallbackMode = UserDefaults.standard.string(forKey: "shiori.voice.jpPackFallbackMode")
            .flatMap(SHJapaneseMissingSlotFallback.init(rawValue:)) ?? .systemTTS
        if let savedStr = UserDefaults.standard.string(forKey: "shiori.voice.activePackID") {
            self.activePackID = UUID(uuidString: savedStr)
        }
        self.customTtsTextsByLanguage = Self.loadCustomTtsTextsFromDefaults()
        self.savedAudioDeviceProfiles = Self.loadDeviceProfilesFromDefaults()
        super.init()
        voicevox.onSelectionChanged = { [weak self] in
            self?.saveCurrentSettingsToActiveDeviceProfile()
        }
        speechSynthesizer.usesApplicationAudioSession = true
        speechSynthesizer.delegate = self
        resetAudioSessionCategoryToIdlePlayback()
        #if canImport(CallKit)
        callObserver.setDelegate(self, queue: .main)
        hasActivePhoneCall = callObserver.calls.contains { !$0.hasEnded }
        #endif
        installAudioSessionObservers()
        _ = Self.visibleVoicePacksDirectory
        reloadInstalledPacks()
        scanLocalVoicePackArchives()
        syncActiveAudioOutputDeviceProfile(forceApplyIfSaved: true)
        refreshAudioDiagnostics(note: nil)
    }

    private func currentHasPhoneCall() -> Bool {
        #if canImport(CallKit)
        let active = callObserver.calls.contains { !$0.hasEnded }
        if active != hasActivePhoneCall {
            hasActivePhoneCall = active
        }
        return active
        #else
        return hasActivePhoneCall
        #endif
    }

    /// v3.4.3: Pure orthogonal guard evaluating `isMuted` + active mode slider (`> 0.005`).
    internal func isAudioAllowed(for context: SHAudioVolumeContext) -> Bool {
        guard !isMuted else { return false }
        return SHVoiceLoudnessPolicy.isAudible(
            for: context,
            navigationVolume: voiceVolume,
            mediaVolume: mediaVoiceVolume,
            phoneCallVolume: phoneCallVoiceVolume
        )
    }

    /// Three-mode early-exit guard: zero `AVAudioSession` activation, zero Bluetooth wake-up,
    /// zero WAV synthesis, and zero media ducking/pause when `isMuted` or active context slider <= 0.005!
    private func canPlayNavigationAudioNow() -> Bool {
        isAudioAllowed(for: currentEffectiveVolumeContext())
    }

    private func canSpeakVoiceNow() -> Bool {
        canPlayNavigationAudioNow()
    }

    private func installAudioSessionObservers() {
        let nc = NotificationCenter.default
        sessionObservers.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeVal = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, let typeVal,
                      let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
                if type == .began {
                    self.sessionDeactivateRetryTask?.cancel()
                    self.sessionDeactivateRetryTask = nil
                    self.sessionDeactivateRetryAttempt = 0
                    self.isAudioSessionActive = false
                    self.sessionMayBeImplicitlyActive = false
                    self.capturedMediaActiveForSession = nil
                    self.stopContinuousVolumeTest()
                    self.chimeWatchdogTask?.cancel()
                    self.chimeWatchdogTask = nil
                    self.chimePlayer?.delegate = nil
                    self.chimePlayer?.stop()
                    self.chimePlayer = nil
                    self.interruptCurrentPlaybackOnly()
                    self.onAudioFocusStateChanged?(false)
                } else if type == .ended {
                    self.recreateSpeechSynthesizer()
                    // Audit #13 (v1.0.25): Zero-latency auto-resume of P0 overspeed alarm after interruption ends
                    if self.isOverspeedAlarmActive && self.canPlayNavigationAudioNow() {
                        self.setContinuousOverspeedAlarm(active: true)
                    } else if self.isAudioEngineIdleForDeactivation && self.sessionNeedsHardwareReset {
                        self.resetAudioSessionCategoryToIdlePlayback()
                    }
                }
            }
        })
        sessionObservers.append(nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sessionDeactivateRetryTask?.cancel()
                self.sessionDeactivateRetryTask = nil
                self.sessionDeactivateRetryAttempt = 0
                self.isAudioSessionActive = false
                self.sessionMayBeImplicitlyActive = false
                self.capturedMediaActiveForSession = nil
                self.sessionNeedsHardwareReset = false
                self.stopContinuousVolumeTest()
                self.overspeedAlarmPlayer?.stop()
                self.overspeedAlarmPlayer = nil
                self.isOverspeedAlarmActive = false
                self.chimeWatchdogTask?.cancel()
                self.chimeWatchdogTask = nil
                self.chimePlayer?.delegate = nil
                self.chimePlayer?.stop()
                self.chimePlayer = nil
                self.interruptCurrentPlaybackOnly()
                self.recreateSpeechSynthesizer()
                self.resetAudioSessionCategoryToIdlePlayback()
                self.onAudioFocusStateChanged?(false)
            }
        })
        sessionObservers.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncActiveAudioOutputDeviceProfile(forceApplyIfSaved: false)
                self.applyLiveVolumeToActivePlayers()
                // T-20270101-16: Route changes (car / helmet Bluetooth connect, HFP <-> A2DP switch) are a cheap,
                // reliable moment to release any session Shiori still (implicitly) holds while idle, so the
                // hardware volume buttons fall back to the music app's A2DP media volume.
                self.releaseIdleSessionAfterRouteChangeIfNeeded()
                self.refreshAudioDiagnostics()
            }
        })
        outputVolumeObserver = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isContinuousVolumeTestPlaying else { return }
                self.refreshAudioDiagnostics()
            }
        }
    }

    // MARK: - Req #111 (v1.0.62): Per-Audio-Device Voice Profile Persistence & Auto-Switch

    private static let deviceProfilesDefaultsKey = "shiori.voice.deviceProfiles.v1"

    private static func loadDeviceProfilesFromDefaults() -> [String: SHAudioDeviceVoiceProfile] {
        guard let raw = UserDefaults.standard.string(forKey: deviceProfilesDefaultsKey), !raw.isEmpty else {
            return [:]
        }
        return SHAudioDeviceVoiceProfile.decodeMapFromJSONString(raw)
    }

    private func persistDeviceProfilesToDefaults() {
        if let jsonStr = SHAudioDeviceVoiceProfile.encodeMapToJSONString(savedAudioDeviceProfiles) {
            UserDefaults.standard.set(jsonStr, forKey: Self.deviceProfilesDefaultsKey)
        }
    }

    private func captureCurrentDeviceProfileSnapshot(
        profileKey: String,
        displayName: String,
        category: SHAudioOutputDeviceCategory
    ) -> SHAudioDeviceVoiceProfile {
        SHAudioDeviceVoiceProfile(
            profileKey: profileKey,
            displayName: displayName,
            category: category,
            voiceVolume: voiceVolume,
            mediaVoiceVolume: mediaVoiceVolume,
            phoneCallVoiceVolume: phoneCallVoiceVolume,
            voiceBoostLevel: voiceBoostLevel,
            bluetoothLeadInSilenceMs: bluetoothLeadInSilenceMs,
            duckOtherAppsDuringSpeech: duckOtherAppsDuringSpeech,
            interruptSpokenAudioDuringSpeech: interruptSpokenAudioDuringSpeech,
            playVoiceDuringPhoneCall: playVoiceDuringPhoneCall,
            phoneCallVoiceBehavior: phoneCallVoiceBehavior,
            promptPlayAsPhoneCallOnBluetooth: promptPlayAsPhoneCallOnBluetooth,
            useMediaSessionForPrompts: useMediaSessionForPrompts,
            useMediaSessionOnlyOnFreeDrive: useMediaSessionOnlyOnFreeDrive,
            voiceLanguage: voiceLanguage,
            activePackID: activePackID,
            japanesePackFallbackMode: japanesePackFallbackMode,
            enableEasterEggVoices: enableEasterEggVoices,
            voicevoxSelectionKey: voicevox.activeSelectionKey,
            voicevoxCharacterName: voicevox.activeCharacterName,
            voicevoxStyleName: voicevox.activeStyleName,
            updatedAt: Date()
        )
    }

    public func saveCurrentSettingsToActiveDeviceProfile() {
        guard !isApplyingDeviceProfile else { return }
        let snapshot = captureCurrentDeviceProfileSnapshot(
            profileKey: currentAudioDeviceProfileKey,
            displayName: currentAudioDeviceDisplayName,
            category: currentAudioDeviceCategory
        )
        savedAudioDeviceProfiles[currentAudioDeviceProfileKey] = snapshot
        persistDeviceProfilesToDefaults()
    }

    private func applySavedDeviceProfile(_ profile: SHAudioDeviceVoiceProfile) {
        isApplyingDeviceProfile = true
        defer { isApplyingDeviceProfile = false }

        self.voiceLanguage = profile.voiceLanguage
        if let pid = profile.activePackID, installedPacks.contains(where: { $0.id == pid }) {
            self.activePackID = pid
        } else {
            self.activePackID = nil
        }
        self.japanesePackFallbackMode = profile.japanesePackFallbackMode
        self.bluetoothLeadInSilenceMs = profile.bluetoothLeadInSilenceMs
        self.duckOtherAppsDuringSpeech = profile.duckOtherAppsDuringSpeech
        self.interruptSpokenAudioDuringSpeech = profile.interruptSpokenAudioDuringSpeech
        let resolvedNavVol = min(1.0, max(0.0, profile.voiceVolume))
        self.voiceVolume = resolvedNavVol
        self.mediaVoiceVolume = SHVoiceLoudnessPolicy.resolveMediaVoiceVolume(
            savedMediaVolume: profile.mediaVoiceVolume,
            fallbackNavigationVolume: resolvedNavVol,
            hasSavedLegacyNavigationVolume: true
        )
        self.phoneCallVoiceVolume = SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(
            savedCallVolume: profile.phoneCallVoiceVolume,
            legacyBehavior: profile.phoneCallVoiceBehavior,
            legacyPlayDuringCall: profile.playVoiceDuringPhoneCall
        )
        self.promptPlayAsPhoneCallOnBluetooth = profile.promptPlayAsPhoneCallOnBluetooth
        self.useMediaSessionForPrompts = profile.useMediaSessionForPrompts
        self.useMediaSessionOnlyOnFreeDrive = profile.useMediaSessionOnlyOnFreeDrive
        self.voiceBoostLevel = profile.voiceBoostLevel
        self.enableEasterEggVoices = profile.enableEasterEggVoices

        if profile.voiceLanguage == .japanese {
            voicevox.restoreSelectionFromDeviceProfile(
                selectionKey: profile.voicevoxSelectionKey,
                characterName: profile.voicevoxCharacterName,
                styleName: profile.voicevoxStyleName
            )
        } else if voicevox.isActive {
            voicevox.deactivateVoicevox(markUserDisabled: true, notifyChange: false)
        }
    }

    /// Detects the active audio output route (e.g. iPhone Speaker, AirPods, helmet Bluetooth intercom, CarPlay, Wired)
    /// and automatically restores that device's remembered voice profile — or seeds a new profile if first seen!
    public func syncActiveAudioOutputDeviceProfile(
        forceApplyIfSaved: Bool = false,
        outputsOverride: [(portType: AVAudioSession.Port, portName: String)]? = nil
    ) {
        let identity: SHAudioRouteIdentity = {
            if let overrideOutputs = outputsOverride {
                return SHAudioRouteResolver.resolve(outputs: overrideOutputs)
            }
            return SHAudioRouteResolver.currentSystemRouteIdentity()
        }()

        let previousKey = currentAudioDeviceProfileKey
        let didSwitchDevice = (identity.profileKey != previousKey)

        if didSwitchDevice && !forceApplyIfSaved {
            saveCurrentSettingsToActiveDeviceProfile()
        }

        currentAudioDeviceProfileKey = identity.profileKey
        currentAudioDeviceDisplayName = identity.displayName
        currentAudioDeviceCategory = identity.category

        if didSwitchDevice || forceApplyIfSaved {
            if var saved = savedAudioDeviceProfiles[identity.profileKey] {
                if !identity.displayName.isEmpty && saved.displayName != identity.displayName {
                    saved.displayName = identity.displayName
                    savedAudioDeviceProfiles[identity.profileKey] = saved
                    persistDeviceProfilesToDefaults()
                }
                applySavedDeviceProfile(saved)
            } else {
                saveCurrentSettingsToActiveDeviceProfile()
            }
        }
    }

    public func deleteSavedAudioDeviceProfile(forKey key: String) {
        guard key != currentAudioDeviceProfileKey else { return }
        savedAudioDeviceProfiles.removeValue(forKey: key)
        persistDeviceProfilesToDefaults()
    }

    public var sortedSavedAudioDeviceProfiles: [SHAudioDeviceVoiceProfile] {
        savedAudioDeviceProfiles.values.sorted { lhs, rhs in
            if lhs.profileKey == currentAudioDeviceProfileKey { return true }
            if rhs.profileKey == currentAudioDeviceProfileKey { return false }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private func recreateSpeechSynthesizer() {
        speechSynthesizer.delegate = nil
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        let fresh = AVSpeechSynthesizer()
        fresh.usesApplicationAudioSession = true
        fresh.delegate = self
        speechSynthesizer = fresh
    }

    /// Bug #124 (v1.0.52): Explicitly restores idle `.playback`/`.default`/`[.mixWithOthers]` audio session
    /// after Voice Studio microphone recording without needlessly re-activating `.voicePrompt` or `.playAndRecord`!
    public func restorePlaybackAudioSessionAfterRecording() {
        sessionDeactivateRetryTask?.cancel()
        sessionDeactivateRetryTask = nil
        sessionDeactivateRetryAttempt = 0
        capturedMediaActiveForSession = nil
        sessionNeedsHardwareReset = true
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(false, options: [.notifyOthersOnDeactivation])
            isAudioSessionActive = false
            sessionMayBeImplicitlyActive = false
            resetAudioSessionCategoryToIdlePlayback()
            onAudioFocusStateChanged?(false)
        } catch {
            isAudioSessionActive = true
            deactivateAudioSessionImmediatelyIfIdle(allowRetry: true)
        }
        refreshAudioDiagnostics(note: "已退出錄音並恢復播放通道")
    }

    /// Refreshes the live Bluetooth/route/system-volume diagnostic banner shown in Voice Settings.
    public func refreshAudioDiagnostics(note: String? = nil) {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let routeStr: String = outputs.isEmpty
            ? "未知輸出"
            : outputs.map { "\($0.portName) [\($0.portType.rawValue)]" }.joined(separator: ", ")
        let sysPct = Int((session.outputVolume * 100.0).rounded())
        let navPct = Int((voiceVolume * 100.0).rounded())
        let mediaPct = Int((mediaVoiceVolume * 100.0).rounded())
        let callPct = Int((phoneCallVoiceVolume * 100.0).rounded())
        let catShort = session.category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
        let modeShort = session.mode.rawValue.replacingOccurrences(of: "AVAudioSessionMode", with: "")
        let focusStr = (isAudioSessionActive || sessionMayBeImplicitlyActive) ? "佔用中" : "已釋放"
        var parts = [
            "輸出：\(routeStr)",
            "系統 \(sysPct)%｜導航 \(navPct)%・媒體 \(mediaPct)%・通話 \(callPct)%｜\(catShort)/\(modeShort)",
            lastSessionDecisionNote.isEmpty
                ? "Shiori 音訊焦點：\(focusStr)"
                : "Shiori 音訊焦點：\(focusStr)｜\(lastSessionDecisionNote)"
        ]
        if let note, !note.isEmpty {
            parts.append(note)
        }
        lastAudioDiagnosticsSummary = parts.joined(separator: "\n")
    }

    /// Plays a clean 0.65s dual-mono stereo `-3 dBFS` reference test chime (same peak loudness as YouTube/Spotify)
    /// so the user can immediately compare hardware output volume vs. source voice pack level.
    public func playLoudnessReferenceTone() {
        stopAllPlayback()
        activateAudioSession()
        let toneData = Self.cachedReferenceLoudnessTestWav
        if let player = try? AVAudioPlayer(data: toneData, fileTypeHint: AVFileType.wav.rawValue) {
            player.delegate = self
            player.volume = 1.0
            activePlayer = player
            player.prepareToPlay()
            let started = player.play()
            if started {
                armActivePlayerWatchdog(for: player, expectedEpoch: playbackEpoch)
            } else {
                activePlayer = nil
                deactivateAudioSessionImmediatelyIfIdle()
            }
            refreshAudioDiagnostics(note: started
                ? "滿載參考音 (-3 dBFS 雙聲道) 已播放"
                : "滿載參考音播放失敗 (AVAudioPlayer.play=false)")
        } else {
            deactivateAudioSessionImmediatelyIfIdle()
            refreshAudioDiagnostics(note: "滿載參考音初始化失敗")
        }
    }

    /// Req #101 (v1.0.54): Toggles continuous looping voice playback through the active navigation audio session
    /// so the user can adjust BOTH iPhone's independent VoicePrompt volume buttons AND the in-app slider in real time!
    public func toggleContinuousVolumeTest() {
        if isContinuousVolumeTestPlaying {
            stopContinuousVolumeTest()
        } else {
            startContinuousVolumeTest()
        }
    }

    private func previewContextDiagLabel(_ context: SHAudioVolumeContext) -> String {
        switch context {
        case .navigation: return "一般導航音量"
        case .media:      return "播放媒體時音量"
        case .phoneCall:  return "通話中導航音量 (-16 dBFS)"
        }
    }

    /// v3.4.3: Switches the active continuous volume test preview context when dragging any of the 3 sliders.
    /// Only rebuilds the loop WAV when crossing non-call <-> call (`-16 dBFS` calibration change); intra-slider drags
    /// adjust `player.volume` directly with zero stutter, and `<= 0.005` immediately silences playback.
    public func setVolumeTestPreviewContext(_ context: SHAudioVolumeContext?) {
        volumeTestPreviewContext = context
        guard isContinuousVolumeTestPlaying else { return }
        let resolvedCtx = context ?? currentEffectiveVolumeContext()
        let label = previewContextDiagLabel(resolvedCtx)
        let targetVol = effectiveVolumeTestPlayerVolume
        if targetVol <= 0.001 {
            volumeTestPrepGeneration &+= 1
            volumeTestPrepTask?.cancel()
            volumeTestPrepTask = nil
            volumeTestPrepCommCalibrated = nil
            if let player = volumeTestLoopPlayer {
                player.volume = 0.0
                if player.isPlaying {
                    player.stop()
                }
            }
            deactivateAudioSessionImmediatelyIfIdle()
            refreshAudioDiagnostics(note: "預覽：\(label)（靜音）")
            return
        }
        let needsComm = shouldUseCommunicationEqualLoudness(for: resolvedCtx)
        if let player = volumeTestLoopPlayer, volumeTestLoopIsCommunicationCalibrated == needsComm {
            player.volume = targetVol
            if !player.isPlaying {
                activateAudioSession(allowDuckOthers: !currentHasPhoneCall())
                player.play()
            }
            let pct = Int((SHVoiceLoudnessPolicy.rawVolume(
                for: resolvedCtx,
                navigationVolume: voiceVolume,
                mediaVolume: mediaVoiceVolume,
                phoneCallVolume: phoneCallVoiceVolume
            ) * 100.0).rounded())
            refreshAudioDiagnostics(note: "預覽：\(label) \(pct)%（可同步按手機音量鍵調整）")
        } else if volumeTestPrepTask != nil && volumeTestPrepCommCalibrated == needsComm {
            return
        } else {
            rebuildContinuousVolumeTestLoop()
        }
    }

    public func stopContinuousVolumeTest() {
        volumeTestPrepGeneration &+= 1
        volumeTestPrepTask?.cancel()
        volumeTestPrepTask = nil
        volumeTestPrepCommCalibrated = nil
        volumeTestLoopIsCommunicationCalibrated = nil
        volumeTestPreviewContext = nil
        volumeTestLoopPlayer?.stop()
        volumeTestLoopPlayer = nil
        if isContinuousVolumeTestPlaying {
            isContinuousVolumeTestPlaying = false
            // ShioriTM `STVoiceViewController.volumeTest` OK block (0x1000ab754): 0ms immediate release!
            deactivateAudioSessionImmediatelyIfIdle()
        }
    }

    public func startContinuousVolumeTest() {
        if currentHasPhoneCall() && phoneCallVoiceVolume <= SHVoiceLoudnessPolicy.phoneCallMuteThreshold {
            stopContinuousVolumeTest()
            refreshAudioDiagnostics(note: "通話中導航音量為靜音，不啟用持續測試音")
            return
        }
        stopAllPlayback()
        isContinuousVolumeTestPlaying = true
        rebuildContinuousVolumeTestLoop()
    }

    private func rebuildContinuousVolumeTestLoop() {
        guard isContinuousVolumeTestPlaying else { return }
        let previewCtx = volumeTestPreviewContext ?? currentEffectiveVolumeContext()
        let label = previewContextDiagLabel(previewCtx)
        let targetVol = effectiveVolumeTestPlayerVolume
        volumeTestPrepGeneration &+= 1
        let prepGen = volumeTestPrepGeneration
        volumeTestPrepTask?.cancel()
        volumeTestPrepTask = nil
        volumeTestPrepCommCalibrated = nil
        volumeTestLoopPlayer?.stop()
        volumeTestLoopPlayer = nil
        volumeTestLoopIsCommunicationCalibrated = nil

        if targetVol <= 0.001 {
            deactivateAudioSessionImmediatelyIfIdle()
            refreshAudioDiagnostics(note: "預覽：\(label)（靜音）")
            return
        }

        let useComm = shouldUseCommunicationEqualLoudness(for: previewCtx)
        let level = effectiveBoostLevel(for: previewCtx)
        let lang = voiceLanguage
        let packID = activePackID
        let useVv = isVoicevoxSpeechActive
        volumeTestPrepCommCalibrated = useComm
        volumeTestPrepTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var baseWav: Data? = nil
            var sourceLabel = "基準測試音"

            if let packID,
               let pack = self.installedPacks.first(where: { $0.id == packID }) {
                let preferredSlots: [String] = ["turn_right", "turn_left", "go_straight", "drive_safely", "arrived"]
                if let slotID = preferredSlots.first(where: { pack.slotFiles[$0] != nil }) ?? pack.slotFiles.keys.sorted().first,
                   let rel = pack.slotFiles[slotID] {
                    let fileURL = self.folderURL(for: packID).appendingPathComponent(rel)
                    if useComm, let res = await self.resolveBoostedCustomClipWav(url: fileURL, level: .off, communicationCalibrated: true) {
                        baseWav = res.data
                        sourceLabel = "語音包等響度循環 (-16 dBFS)"
                    } else if level != .off, let res = await self.resolveBoostedCustomClipWav(url: fileURL, level: level) {
                        baseWav = res.data
                        sourceLabel = "語音包循環"
                    } else if let raw = Self.decodeRawClipToStereoWav(url: fileURL) {
                        baseWav = raw
                        sourceLabel = "語音包原音循環"
                    }
                }
            }
            if baseWav == nil && useVv {
                let phrase = self.voicevox.effectiveScript(for: "drive_safely")
                if let vvmWav = await self.voicevox.synthesizeLoudnessBoostedWav(
                    phrase: phrase,
                    highBoost: !useComm && level == .ultra,
                    applyTone: false,
                    communicationCalibrated: useComm
                ) {
                    baseWav = vvmWav
                    sourceLabel = useComm ? "VOICEVOX 等響度循環 (-16 dBFS)" : "VOICEVOX 循環"
                }
            }
            if baseWav == nil {
                let phrase = SHVoiceSlotCatalog.defaultText(for: "drive_safely", language: lang)
                if let ttsWav = await self.synthesizeBoostedSpeechWav(
                    phrase: phrase,
                    language: lang,
                    boostLevelOverride: level,
                    communicationCalibrated: useComm
                ) {
                    baseWav = ttsWav
                    sourceLabel = useComm ? "系統語音等響度循環 (-16 dBFS)" : "系統語音循環"
                }
            }
            guard !Task.isCancelled, self.volumeTestPrepGeneration == prepGen, self.isContinuousVolumeTestPlaying else { return }
            self.volumeTestPrepTask = nil
            self.volumeTestPrepCommCalibrated = nil

            let activeCtx = self.volumeTestPreviewContext ?? self.currentEffectiveVolumeContext()
            let activeLabel = self.previewContextDiagLabel(activeCtx)
            let liveVol = self.effectiveVolumeTestPlayerVolume
            if self.currentHasPhoneCall() && self.phoneCallVoiceVolume <= SHVoiceLoudnessPolicy.phoneCallMuteThreshold {
                self.stopContinuousVolumeTest()
                return
            }

            let loopWav = Self.appendSilenceTailToPcmWav(baseWav ?? Self.cachedReferenceLoudnessTestWav, silenceSeconds: 1.0)
            if liveVol <= 0.001 {
                if let player = try? AVAudioPlayer(data: loopWav, fileTypeHint: AVFileType.wav.rawValue) {
                    player.numberOfLoops = -1
                    player.volume = 0.0
                    player.prepareToPlay()
                    self.volumeTestLoopPlayer = player
                    self.volumeTestLoopIsCommunicationCalibrated = useComm
                }
                self.deactivateAudioSessionImmediatelyIfIdle()
                self.refreshAudioDiagnostics(note: "預覽：\(activeLabel)（靜音）")
                return
            }

            self.activateAudioSession(allowDuckOthers: !self.currentHasPhoneCall())
            if let player = try? AVAudioPlayer(data: loopWav, fileTypeHint: AVFileType.wav.rawValue) {
                player.numberOfLoops = -1
                player.volume = liveVol
                player.prepareToPlay()
                self.volumeTestLoopPlayer = player
                self.volumeTestLoopIsCommunicationCalibrated = useComm
                if player.play() {
                    let pct = Int((SHVoiceLoudnessPolicy.rawVolume(
                        for: activeCtx,
                        navigationVolume: self.voiceVolume,
                        mediaVolume: self.mediaVoiceVolume,
                        phoneCallVolume: self.phoneCallVoiceVolume
                    ) * 100.0).rounded())
                    self.refreshAudioDiagnostics(note: "預覽：\(activeLabel) \(pct)%・\(sourceLabel)中（可同步按手機音量鍵調整）")
                    return
                }
            }
            self.isContinuousVolumeTestPlaying = false
            self.volumeTestPreviewContext = nil
            self.volumeTestLoopIsCommunicationCalibrated = nil
            self.deactivateAudioSessionImmediatelyIfIdle()
            self.refreshAudioDiagnostics(note: "持續測試音啟動失敗")
        }
    }

    /// Decodes a custom clip without extra boost into 16-bit stereo PCM WAV with clean adaptive leading/trailing silence trim.
    nonisolated private static func decodeRawClipToStereoWav(url: URL) -> Data? {
        guard let (rawMono, sr) = decodeMonoFloatSamplesViaAVAudioFile(url: url)
            ?? decodeMonoFloatSamplesViaAssetReader(url: url) else {
            return nil
        }
        let mono = trimLeadingTrailingSilence(samples: rawMono, sampleRate: sr)
        let n = mono.count
        guard n > 32 else { return nil }
        let srU32 = UInt32(max(8_000, Int(sr.rounded())))
        let bytesPerFrame: UInt16 = 4
        let dataBytes = UInt32(n) * UInt32(bytesPerFrame)
        let riffSize = 36 + dataBytes
        var header = Data(capacity: 44 + Int(dataBytes))
        header.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: riffSize.littleEndian) { header.append(contentsOf: $0) }
        header.append("WAVEfmt ".data(using: .ascii)!)
        withUnsafeBytes(of: UInt32(16).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(2).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: srU32.littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: (srU32 * 4).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: bytesPerFrame.littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { header.append(contentsOf: $0) }
        header.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataBytes.littleEndian) { header.append(contentsOf: $0) }
        var pcm = [Int16](repeating: 0, count: n * 2)
        for i in 0..<n {
            let s = Int16(max(-32767.0, min(32767.0, (mono[i] * 32767.0).rounded())))
            pcm[i * 2] = s
            pcm[i * 2 + 1] = s
        }
        pcm.withUnsafeBufferPointer { buf in
            header.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: Int(dataBytes)
            ))
        }
        return header
    }

    /// Adaptive peak-relative leading/trailing dead-silence trimmer (`12ms` lead, `20ms` tail, `4ms` click-free edge ramps).
    /// Eliminates sluggish recording pauses between concatenated `.svoice` clips without clipping soft consonants.
    nonisolated private static func trimLeadingTrailingSilence(samples rawSamples: [Float], sampleRate: Double) -> [Float] {
        guard rawSamples.count > 128 else { return rawSamples }
        let sr = max(8_000.0, sampleRate)
        var peak: Float = 0.0
        for s in rawSamples {
            let a = Swift.abs(s)
            if a > peak { peak = a }
        }
        let thresh: Float = max(0.005, min(0.025, peak * 0.018))
        var firstActive = 0
        var lastActive = rawSamples.count - 1
        var foundActive = false
        for i in 0..<rawSamples.count {
            if Swift.abs(rawSamples[i]) > thresh {
                firstActive = i
                foundActive = true
                break
            }
        }
        guard foundActive else { return rawSamples }
        for i in stride(from: rawSamples.count - 1, through: firstActive, by: -1) {
            if Swift.abs(rawSamples[i]) > thresh {
                lastActive = i
                break
            }
        }
        let leadPad = Int(sr * 0.012)
        let tailPad = Int(sr * 0.020)
        let trimStart = max(0, firstActive - leadPad)
        let trimEnd = min(rawSamples.count - 1, lastActive + tailPad)
        guard trimEnd > trimStart + 64 else { return rawSamples }
        var out = Array(rawSamples[trimStart...trimEnd])
        let fadeFrames = min(out.count / 4, max(16, Int(sr * 0.004)))
        if fadeFrames > 1 {
            let denom = Float(fadeFrames)
            for i in 0..<fadeFrames {
                let g = Float(i) / denom
                out[i] *= g
                out[out.count - 1 - i] *= g
            }
        }
        return out
    }

    /// Appends silent PCM frames to the end of a standard 44-byte PCM WAV so infinite looping has a natural pause.
    nonisolated private static func appendSilenceTailToPcmWav(_ wav: Data, silenceSeconds: Double) -> Data {
        guard wav.count > 44,
              String(data: wav.prefix(4), encoding: .ascii) == "RIFF",
              String(data: wav[36..<40], encoding: .ascii) == "data" else {
            return wav
        }
        let channels = Int(wav[22]) | (Int(wav[23]) << 8)
        let sr = Int(wav[24]) | (Int(wav[25]) << 8) | (Int(wav[26]) << 16) | (Int(wav[27]) << 24)
        let blockAlign = max(2, Int(wav[32]) | (Int(wav[33]) << 8))
        guard channels >= 1, sr >= 8_000 else { return wav }

        let extraFrames = max(0, Int(Double(sr) * silenceSeconds))
        let extraBytes = extraFrames * blockAlign
        guard extraBytes > 0 else { return wav }

        var out = wav
        out.append(Data(count: extraBytes))
        let oldDataBytes = UInt32(wav[40]) | (UInt32(wav[41]) << 8) | (UInt32(wav[42]) << 16) | (UInt32(wav[43]) << 24)
        let newDataBytes = oldDataBytes &+ UInt32(extraBytes)
        let newRiffSize = 36 &+ newDataBytes
        out.replaceSubrange(4..<8, with: withUnsafeBytes(of: newRiffSize.littleEndian) { Data($0) })
        out.replaceSubrange(40..<44, with: withUnsafeBytes(of: newDataBytes.littleEndian) { Data($0) })
        return out
    }

    /// Plays one real sample from the currently selected voice source (active `.svoice` clip if present, else VOICEVOX/TTS)
    /// and prints exact input→output dBFS boost telemetry.
    public func previewActiveVoiceSample() {
        if let packID = activePackID,
           let pack = installedPacks.first(where: { $0.id == packID }) {
            let preferredSlots: [String] = ["turn_right", "turn_left", "go_straight", "drive_safely", "arrived"]
            if let slotID = preferredSlots.first(where: { pack.slotFiles[$0] != nil })
                ?? pack.slotFiles.keys.sorted().first {
                previewCustomSlot(slotID, in: packID)
                return
            }
        }
        Task { @MainActor [weak self] in
            await self?.previewEffectiveSlot("turn_right")
        }
    }

    /// Audit #12 (v1.0.25): Hot-reloads persisted voice preferences & restored custom packs right after `.sbak` restore.
    public func reloadFromUserDefaults() {
        isApplyingDeviceProfile = true
        let savedMs = UserDefaults.standard.object(forKey: "shiori.voice.btLeadInMs") as? Int
        self.bluetoothLeadInSilenceMs = savedMs ?? 220
        self.duckOtherAppsDuringSpeech = UserDefaults.standard.object(forKey: "shiori.voice.audio.duckOtherApps") as? Bool ?? true
        self.interruptSpokenAudioDuringSpeech = UserDefaults.standard.object(forKey: "shiori.voice.audio.interruptSpokenAudio") as? Bool ?? true
        let savedVol = UserDefaults.standard.object(forKey: "shiori.voice.volume") as? Double
        let resolvedNavVol = (savedVol != nil)
            ? min(1.0, max(0.0, savedVol!))
            : SHVoiceLoudnessPolicy.defaultNavigationVoiceVolume
        self.voiceVolume = resolvedNavVol
        let savedMediaVol = UserDefaults.standard.object(forKey: "shiori.voice.mediaVolume") as? Double
        self.mediaVoiceVolume = SHVoiceLoudnessPolicy.resolveMediaVoiceVolume(
            savedMediaVolume: savedMediaVol,
            fallbackNavigationVolume: resolvedNavVol,
            hasSavedLegacyNavigationVolume: savedVol != nil
        )
        let savedCallVol = UserDefaults.standard.object(forKey: "shiori.voice.audio.phoneCallVolume") as? Double
        let savedBehavior = UserDefaults.standard.string(forKey: "shiori.voice.audio.phoneCallBehavior")
            .flatMap(SHPhoneCallVoiceBehavior.init(rawValue:))
        let legacyPlayDuringCall = UserDefaults.standard.object(forKey: "shiori.voice.audio.playVoiceDuringCall") as? Bool
        self.phoneCallVoiceVolume = SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(
            savedCallVolume: savedCallVol,
            legacyBehavior: savedBehavior,
            legacyPlayDuringCall: legacyPlayDuringCall
        )
        self.promptPlayAsPhoneCallOnBluetooth = UserDefaults.standard.object(forKey: "shiori.voice.audio.btPlayAsPhoneCall") as? Bool ?? false
        self.useMediaSessionForPrompts = UserDefaults.standard.object(forKey: "shiori.voice.audio.useMediaSession") as? Bool ?? false
        self.useMediaSessionOnlyOnFreeDrive = UserDefaults.standard.object(forKey: "shiori.voice.audio.useMediaOnlyOnFreeDrive") as? Bool ?? true
        if let savedLevel = UserDefaults.standard.object(forKey: "shiori.voice.boostLevel") as? Int,
           let parsedLevel = SHVoiceBoostLevel(rawValue: savedLevel) {
            self.voiceBoostLevel = parsedLevel
        } else {
            let legacyBoost = UserDefaults.standard.object(forKey: "shiori.voice.loudnessBoost") as? Bool ?? true
            self.voiceBoostLevel = legacyBoost ? .ultra : .off
        }
        self.voiceLanguage = UserDefaults.standard.string(forKey: "shiori.voice.language")
            .flatMap(SHVoiceLanguage.init(rawValue:)) ?? .traditionalChinese
        self.enableEasterEggVoices = UserDefaults.standard.object(forKey: "shiori.voice.easterEggs") as? Bool ?? true
        self.japanesePackFallbackMode = UserDefaults.standard.string(forKey: "shiori.voice.jpPackFallbackMode")
            .flatMap(SHJapaneseMissingSlotFallback.init(rawValue:)) ?? .systemTTS
        if let savedStr = UserDefaults.standard.string(forKey: "shiori.voice.activePackID") {
            self.activePackID = UUID(uuidString: savedStr)
        } else {
            self.activePackID = nil
        }
        self.customTtsTextsByLanguage = Self.loadCustomTtsTextsFromDefaults()
        self.savedAudioDeviceProfiles = Self.loadDeviceProfilesFromDefaults()
        isApplyingDeviceProfile = false
        reloadInstalledPacks()
        scanLocalVoicePackArchives()
        voicevox.reloadFromUserDefaults()
        syncActiveAudioOutputDeviceProfile(forceApplyIfSaved: true)
    }

    // MARK: - Req #78 (v1.0.35): Per-Slot Custom TTS Text Overrides & 3-Tier Source Resolution

    private static let customTtsDefaultsKey = "shiori.voice.customTtsTexts.v2"

    private static func loadCustomTtsTextsFromDefaults() -> [String: [String: String]] {
        guard let data = UserDefaults.standard.data(forKey: customTtsDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func persistCustomTtsTexts() {
        if let data = try? JSONEncoder().encode(customTtsTextsByLanguage) {
            UserDefaults.standard.set(data, forKey: Self.customTtsDefaultsKey)
        }
    }

    public func hasCustomAudioClip(for slotID: String) -> Bool {
        guard let packID = activePackID,
              let pack = installedPacks.first(where: { $0.id == packID }),
              let relFile = pack.slotFiles[slotID] else {
            return false
        }
        let fileURL = folderURL(for: pack.id).appendingPathComponent(relFile)
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// Req #88 & #91 (v1.0.48): True when Japanese VOICEVOX `.vvm` neural character synthesis is actively governing speech:
    /// - Strictly disabled for non-Japanese voice languages (`zh-TW` / `en-US`).
    /// - When a custom `.svoice` audio pack is active under Japanese, obeys `japanesePackFallbackMode` (`.voicevox` vs `.systemTTS`)!
    public var isVoicevoxSpeechActive: Bool {
        guard voiceLanguage == .japanese && voicevox.isActive else { return false }
        if activePackID != nil {
            return japanesePackFallbackMode == .voicevox
        }
        return true
    }

    /// Req #89 (v1.0.45): The script target currently governing active playback (VOICEVOX character pack vs System TTS language).
    public var activeScriptTarget: SHVoiceScriptTarget {
        if isVoicevoxSpeechActive && !voicevox.activeCharacterKey.isEmpty {
            return .voicevoxCharacter(voicevox.activeCharacterKey)
        }
        return .systemTTS(voiceLanguage)
    }

    /// Req #88 (v1.0.45): Default System TTS is STRICTLY prohibited from speaking Easter Egg prompts (`egg_depart`–`egg_rain_alert`).
    /// Easter Eggs may ONLY play when `enableEasterEggVoices == true` AND either:
    /// 1. The active custom `.svoice` has an imported/recorded audio clip for `slotID`, OR
    /// 2. A VOICEVOX `.vvm` character pack is actively enabled (`isVoicevoxSpeechActive`).
    public func canPlayEasterEggVoice(for slotID: String) -> Bool {
        guard enableEasterEggVoices else { return false }
        return hasCustomAudioClip(for: slotID) || isVoicevoxSpeechActive
    }

    /// Returns the user-edited custom System TTS text for `(language, slotID)` if modified, or `nil` when using default text.
    /// Completely isolated from VOICEVOX character script packs!
    public func customTtsText(for slotID: String, language: SHVoiceLanguage? = nil) -> String? {
        let langKey = (language ?? voiceLanguage).rawValue
        if let packID = activePackID,
           let pack = installedPacks.first(where: { $0.id == packID }),
           let packText = pack.customTexts?[langKey]?[slotID]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !packText.isEmpty {
            return packText
        }
        if let text = customTtsTextsByLanguage[langKey]?[slotID]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return text
        }
        return nil
    }

    /// Effective System TTS text after applying user custom text override (or clean built-in default if unchanged).
    public func effectiveTtsText(for slotID: String, language: SHVoiceLanguage? = nil, fallback: String? = nil) -> String {
        let lang = language ?? voiceLanguage
        if let custom = customTtsText(for: slotID, language: lang) {
            return custom
        }
        let catalog = SHVoiceSlotCatalog.defaultText(for: slotID, language: lang)
        if !catalog.isEmpty {
            return catalog
        }
        return fallback ?? ""
    }

    /// Built-in default script for a specific `SHVoiceScriptTarget` (System TTS language vs VOICEVOX character pack).
    public func defaultScript(for slotID: String, target: SHVoiceScriptTarget) -> String {
        switch target {
        case .systemTTS(let lang):
            return SHVoiceSlotCatalog.defaultText(for: slotID, language: lang)
        case .voicevoxCharacter(let charKey):
            return voicevox.defaultScript(for: slotID, characterKey: charKey)
        }
    }

    /// User-edited custom script for a specific `SHVoiceScriptTarget` (strictly isolated between System TTS & VOICEVOX characters).
    public func customScript(for slotID: String, target: SHVoiceScriptTarget) -> String? {
        switch target {
        case .systemTTS(let lang):
            return customTtsText(for: slotID, language: lang)
        case .voicevoxCharacter(let charKey):
            return voicevox.customScript(for: slotID, characterKey: charKey)
        }
    }

    /// Effective script for a specific `SHVoiceScriptTarget` (`customScript > defaultScript`).
    public func effectiveScript(for slotID: String, target: SHVoiceScriptTarget, fallback: String? = nil) -> String {
        switch target {
        case .systemTTS(let lang):
            return effectiveTtsText(for: slotID, language: lang, fallback: fallback)
        case .voicevoxCharacter(let charKey):
            return voicevox.effectiveScript(for: slotID, characterKey: charKey, fallback: fallback)
        }
    }

    public func setCustomScript(_ text: String?, for slotID: String, target: SHVoiceScriptTarget) {
        switch target {
        case .systemTTS(let lang):
            setCustomTtsText(text, for: slotID, language: lang)
        case .voicevoxCharacter(let charKey):
            voicevox.setCustomScript(text, for: slotID, characterKey: charKey)
        }
    }

    public func resetAllCustomScripts(for target: SHVoiceScriptTarget) {
        switch target {
        case .systemTTS(let lang):
            resetAllCustomTtsTexts(for: lang)
        case .voicevoxCharacter(let charKey):
            voicevox.resetAllCustomScripts(for: charKey)
        }
    }

    public func customizedScriptCount(for target: SHVoiceScriptTarget) -> Int {
        switch target {
        case .systemTTS(let lang):
            return customizedTextCount(for: lang)
        case .voicevoxCharacter(let charKey):
            return voicevox.customizedScriptCount(for: charKey)
        }
    }

    /// Reports which tier currently governs playback for `slotID` under `target` (defaults to `activeScriptTarget`).
    public func playbackSource(for slotID: String, target: SHVoiceScriptTarget? = nil) -> SHVoiceSlotSource {
        if hasCustomAudioClip(for: slotID) {
            return .customAudio
        }
        let resolvedTarget = target ?? activeScriptTarget
        switch resolvedTarget {
        case .voicevoxCharacter(let charKey):
            if voicevox.customScript(for: slotID, characterKey: charKey) != nil {
                return .voicevoxCustomScript
            }
            return .voicevoxDefaultScript
        case .systemTTS(let lang):
            if SHVoiceSlotCatalog.isEasterEggSlot(slotID) {
                return .disabledOnSystemTTS
            }
            if customTtsText(for: slotID, language: lang) != nil {
                return .customText
            }
            return .defaultText
        }
    }

    public func setCustomTtsText(_ text: String?, for slotID: String, language: SHVoiceLanguage? = nil) {
        let lang = language ?? voiceLanguage
        let langKey = lang.rawValue
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let builtInDefault = SHVoiceSlotCatalog.defaultText(for: slotID, language: lang)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var langDict = customTtsTextsByLanguage[langKey] ?? [:]
        if trimmed.isEmpty || trimmed == builtInDefault {
            langDict.removeValue(forKey: slotID)
        } else {
            langDict[slotID] = trimmed
        }
        if langDict.isEmpty {
            customTtsTextsByLanguage.removeValue(forKey: langKey)
        } else {
            customTtsTextsByLanguage[langKey] = langDict
        }
        persistCustomTtsTexts()

        // Also mirror into active custom pack manifest if one is active so `.svoice` export preserves custom text!
        if let packID = activePackID, var pack = installedPacks.first(where: { $0.id == packID }) {
            var allPackTexts = pack.customTexts ?? [:]
            var pDict = allPackTexts[langKey] ?? [:]
            if trimmed.isEmpty || trimmed == builtInDefault {
                pDict.removeValue(forKey: slotID)
            } else {
                pDict[slotID] = trimmed
            }
            if pDict.isEmpty {
                allPackTexts.removeValue(forKey: langKey)
            } else {
                allPackTexts[langKey] = pDict
            }
            pack.customTexts = allPackTexts.isEmpty ? nil : allPackTexts
            saveManifest(pack)
        }
    }

    public func resetAllCustomTtsTexts(for language: SHVoiceLanguage? = nil) {
        let langKey = (language ?? voiceLanguage).rawValue
        customTtsTextsByLanguage.removeValue(forKey: langKey)
        persistCustomTtsTexts()
        if let packID = activePackID, var pack = installedPacks.first(where: { $0.id == packID }) {
            pack.customTexts?.removeValue(forKey: langKey)
            if pack.customTexts?.isEmpty == true {
                pack.customTexts = nil
            }
            saveManifest(pack)
        }
    }

    public func customizedTextCount(for language: SHVoiceLanguage? = nil) -> Int {
        let lang = language ?? voiceLanguage
        var count = 0
        for slot in SHVoiceSlotCatalog.allSlots where customTtsText(for: slot.id, language: lang) != nil {
            count += 1
        }
        return count
    }

    public func customizedAudioCount() -> Int {
        guard let packID = activePackID,
              let pack = installedPacks.first(where: { $0.id == packID }) else {
            return 0
        }
        return pack.slotFiles.count
    }

    public func reloadInstalledPacks() {
        var found: [SHCustomVoicePackManifest] = []
        var folderMap: [UUID: URL] = [:]
        let fm = FileManager.default
        let searchRoots = [Self.voicePacksRootDirectory, Self.visibleVoicePacksDirectory]
        for root in searchRoots {
            if let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for folder in entries {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { continue }
                    let manifestURL = folder.appendingPathComponent("manifest.json")
                    if let data = try? Data(contentsOf: manifestURL),
                       var m = try? JSONDecoder().decode(SHCustomVoicePackManifest.self, from: data) {
                        if m.packName.isEmpty {
                            m.packName = folder.lastPathComponent
                        }
                        if folderMap[m.id] == nil {
                            folderMap[m.id] = folder
                            found.append(m)
                        }
                    }
                }
            }
        }
        packFolderURLsByID = folderMap
        installedPacks = found.sorted { $0.createdAt > $1.createdAt }
        if let activeID = activePackID, !installedPacks.contains(where: { $0.id == activeID }) {
            activePackID = nil
        }
    }

    /// Bug #118 (v1.0.48): Scans visible app Documents folders (`VoicePacks/`, Documents root, and `VoicevoxModels/`)
    /// for `.svoice` archives so users can 1-tap import files dropped via Files App / Finder without fighting iOS's file picker!
    public func scanLocalVoicePackArchives() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? BackupManager.userDataDirectory
        let dirs = [
            Self.visibleVoicePacksDirectory,
            docs,
            VoicevoxEngineManager.modelsDirectory
        ]
        var seen = Set<String>()
        var archives: [URL] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for url in items {
                let ext = url.pathExtension.lowercased()
                guard ext == "svoice" else { continue }
                if seen.insert(url.standardizedFileURL.path).inserted {
                    archives.append(url)
                }
            }
        }
        detectedLocalPackArchives = archives.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    public func deletePack(_ packID: UUID) {
        if let folder = packFolderURLsByID[packID] ?? Optional(Self.voicePacksRootDirectory.appendingPathComponent(packID.uuidString, isDirectory: true)) {
            try? FileManager.default.removeItem(at: folder)
        }
        if activePackID == packID {
            activePackID = nil
        }
        reloadInstalledPacks()
    }

    public func createNewPack(name: String, author: String = "自訂錄製") -> SHCustomVoicePackManifest {
        let pack = SHCustomVoicePackManifest(packName: name, authorName: author)
        saveManifest(pack)
        reloadInstalledPacks()
        activePackID = pack.id
        return pack
    }

    public func folderURL(for packID: UUID) -> URL {
        if let mapped = packFolderURLsByID[packID] {
            return mapped
        }
        let url = Self.voicePacksRootDirectory.appendingPathComponent(packID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public func saveManifest(_ manifest: SHCustomVoicePackManifest) {
        let manifestURL = folderURL(for: manifest.id).appendingPathComponent("manifest.json")
        if let data = try? JSONEncoder().encode(manifest) {
            try? data.write(to: manifestURL, options: .atomic)
        }
        if let idx = installedPacks.firstIndex(where: { $0.id == manifest.id }) {
            installedPacks[idx] = manifest
        }
    }

    public func removeSlotOverride(slotID: String, in packID: UUID) {
        guard var pack = installedPacks.first(where: { $0.id == packID }) else { return }
        if let fileName = pack.slotFiles.removeValue(forKey: slotID) {
            try? FileManager.default.removeItem(at: folderURL(for: packID).appendingPathComponent(fileName))
        }
        saveManifest(pack)
    }

    // MARK: - `.svoice` Single-File Off-Main Export & Import (`ARCH-02` Hardened)

    public func exportVoicePack(packID: UUID) async throws -> URL {
        guard let pack = installedPacks.first(where: { $0.id == packID }) else {
            throw NSError(domain: "VoicePackKit", code: 404, userInfo: [NSLocalizedDescriptionKey: "找不到指定語音包"])
        }
        let safeName = pack.packName.replacingOccurrences(of: "/", with: "_")
        let srcFolder = folderURL(for: packID)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeName).svoice")
                    try? FileManager.default.removeItem(at: outURL)
                    #if canImport(ZIPFoundation)
                    try FileManager.default.zipItem(at: srcFolder, to: outURL, shouldKeepParent: false)
                    #endif
                    continuation.resume(returning: outURL)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Bug #117 (v1.0.47): Bulletproof `.svoice` importer:
    /// - Copies security-scoped archive locally before unzipping so iCloud / external storage providers never fail.
    /// - Finds `manifest.json` even when zipped inside a single wrapper subfolder (ignoring `__MACOSX`).
    /// - Slot audio is mapped strictly by filename: `<slotKey>.<ext>` in the pack root (e.g. `turn_left.wav`).
    @discardableResult
    public func importVoicePack(from incomingURL: URL) async throws -> SHCustomVoicePackManifest {
        let didAccess = incomingURL.startAccessingSecurityScopedResource()
        defer { if didAccess { incomingURL.stopAccessingSecurityScopedResource() } }

        let fallbackPackName = incomingURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let localZipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("svoice_src_\(UUID().uuidString).zip")
        try FileManager.default.copyItem(at: incomingURL, to: localZipURL)

        let rootVoiceDir = Self.voicePacksRootDirectory
        let knownSlotKeys: Set<String> = SHVoiceSlotCatalog.allSlotKeys
        let importedManifest: SHCustomVoicePackManifest = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let fm = FileManager.default
                let tempDir = fm.temporaryDirectory.appendingPathComponent("svoice_\(UUID().uuidString)", isDirectory: true)
                defer {
                    try? fm.removeItem(at: localZipURL)
                    try? fm.removeItem(at: tempDir)
                }

                do {
                    #if canImport(ZIPFoundation)
                    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    try fm.unzipItem(at: localZipURL, to: tempDir)

                    // Locate `manifest.json` at root or inside a single nested subfolder (ignoring __MACOSX)
                    var manifestURL: URL?
                    var contentRoot = tempDir
                    let rootManifest = tempDir.appendingPathComponent("manifest.json")
                    if fm.fileExists(atPath: rootManifest.path) {
                        manifestURL = rootManifest
                    } else if let enumerator = fm.enumerator(at: tempDir, includingPropertiesForKeys: [.isRegularFileKey]) {
                        for case let fileURL as URL in enumerator {
                            if fileURL.path.contains("__MACOSX") { continue }
                            if fileURL.lastPathComponent.lowercased() == "manifest.json" {
                                manifestURL = fileURL
                                contentRoot = fileURL.deletingLastPathComponent()
                                break
                            }
                        }
                    }

                    // If no `manifest.json` was found and the archive wraps files in a single subfolder (e.g. Finder zip), descend once.
                    if manifestURL == nil {
                        let topEntries = ((try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                            .filter { $0.lastPathComponent != "__MACOSX" }
                        if topEntries.count == 1,
                           let only = topEntries.first,
                           (try? only.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                            contentRoot = only
                        }
                    }

                    // Strict single naming rule: each recording must be `<slotKey>.<ext>` directly in the pack root,
                    // where the stem equals a slot key exactly (lowercase). One file per slot key; the slot map is
                    // derived from filenames only (`slotFiles` in manifest.json is ignored).
                    let audioExts: Set<String> = ["wav", "mp3", "m4a", "caf", "aac", "aiff"]
                    var discovered: [String: String] = [:]
                    var duplicateKeys: Set<String> = []
                    let rootItems = (try? fm.contentsOfDirectory(at: contentRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                    for fileURL in rootItems {
                        let ext = fileURL.pathExtension.lowercased()
                        guard audioExts.contains(ext) else { continue }
                        let stem = fileURL.deletingPathExtension().lastPathComponent
                        guard knownSlotKeys.contains(stem) else { continue }
                        if discovered[stem] != nil {
                            duplicateKeys.insert(stem)
                        } else {
                            discovered[stem] = fileURL.lastPathComponent
                        }
                    }
                    if !duplicateKeys.isEmpty {
                        throw NSError(
                            domain: "VoicePackKit",
                            code: 409,
                            userInfo: [NSLocalizedDescriptionKey: "語音包內同一個槽位有多個音檔（每個槽位只能有一個 <槽位鍵>.<副檔名>）：\(duplicateKeys.sorted().joined(separator: ", "))"]
                        )
                    }

                    var manifest: SHCustomVoicePackManifest
                    if let mURL = manifestURL {
                        let data = try Data(contentsOf: mURL)
                        manifest = try JSONDecoder().decode(SHCustomVoicePackManifest.self, from: data)
                    } else {
                        manifest = SHCustomVoicePackManifest(
                            packName: fallbackPackName.isEmpty ? "匯入語音包" : fallbackPackName,
                            authorName: "匯入語音包"
                        )
                    }

                    if manifest.packName.isEmpty {
                        manifest.packName = fallbackPackName.isEmpty ? "匯入語音包" : fallbackPackName
                    }
                    manifest.slotFiles = discovered

                    if manifest.slotFiles.isEmpty && (manifest.customTexts?.isEmpty ?? true) {
                        throw NSError(
                            domain: "VoicePackKit",
                            code: 422,
                            userInfo: [NSLocalizedDescriptionKey: "語音包內找不到有效的音檔或 manifest.json（請確認 .svoice 根目錄內的音檔命名為 <槽位鍵>.wav/.mp3/.m4a，例如 turn_left.wav）"]
                        )
                    }

                    manifest.id = UUID()
                    let dstFolder = rootVoiceDir.appendingPathComponent(manifest.id.uuidString, isDirectory: true)
                    try? fm.removeItem(at: dstFolder)
                    try fm.copyItem(at: contentRoot, to: dstFolder)
                    continuation.resume(returning: manifest)
                    #else
                    throw NSError(
                        domain: "VoicePackKit",
                        code: 501,
                        userInfo: [NSLocalizedDescriptionKey: "此建置未啟用 ZIPFoundation 解壓縮模組"]
                    )
                    #endif
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        saveManifest(importedManifest)
        reloadInstalledPacks()
        activePackID = importedManifest.id
        return importedManifest
    }

    // MARK: - TTS-First Voice Pack Resolution + P1–P4 Priority Preemption Engine

    /// Resolves ordered `SHVoiceToken` segments into playable items:
    /// - Tier 1: Custom recorded/imported clip plays whenever `pack.slotFiles[slotID]` exists (including Easter Eggs).
    /// - Tier 2 (VOICEVOX active): Reads from the active VOICEVOX character's isolated `SHVoicevoxCharacterScriptPack`
    ///   (never touches System TTS custom texts; Easter Eggs use `.voicevoxOnly` so System TTS never speaks them!).
    /// - Tier 3 (System TTS): Reads strictly from `customTtsTextsByLanguage` / clean neutral defaults and drops any
    ///   un-recorded Easter Egg tokens as defense-in-depth! (Req #88 & #89, v1.0.45)
    private func resolveTokensToItems(_ tokens: [SHVoiceToken]) -> [SHQueuedAudioItem] {
        let activePack = activePackID.flatMap { id in installedPacks.first(where: { $0.id == id }) }
        var resolved: [SHQueuedAudioItem] = []
        var currentClause = ""
        var currentSystemFallbackClause = ""
        var clauseHasEasterEgg = false

        let lang = voiceLanguage
        let isEnglish = (lang == .english)
        let isJapanese = (lang == .japanese)
        let useVoicevoxPipeline = isVoicevoxSpeechActive

        func cleanClauseText(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "，，", with: "，")
                .replacingOccurrences(of: ", ,", with: ",")
                .replacingOccurrences(of: "  ", with: " ")
        }

        func flushClause(pauseAfterSec: Double) {
            let clean = cleanClauseText(currentClause)
            let cleanFallback = cleanClauseText(currentSystemFallbackClause)
            let isEgg = clauseHasEasterEgg
            currentClause = ""
            currentSystemFallbackClause = ""
            clauseHasEasterEgg = false
            guard !clean.isEmpty else { return }
            if useVoicevoxPipeline {
                if isEgg {
                    resolved.append(.speech(clean, pauseAfterSec, .voicevoxOnly))
                } else {
                    resolved.append(.speech(clean, pauseAfterSec, .auto(systemFallback: cleanFallback.isEmpty ? nil : cleanFallback)))
                }
            } else {
                resolved.append(.speech(clean, pauseAfterSec, .systemTtsOnly(lang)))
            }
        }

        for (idx, token) in tokens.enumerated() {
            // Tier 1 (Highest Priority): Imported or recorded custom audio file for this slot.
            // Coalesce consecutive custom clips into ONE gapless stitched WAV sequence so there is
            // ZERO AVAudioPlayer teardown/startup gap between words/clauses!
            if let slotID = token.slotID,
               let pack = activePack,
               let relFile = pack.slotFiles[slotID] {
                let fileURL = folderURL(for: pack.id).appendingPathComponent(relFile)
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    flushClause(pauseAfterSec: 0.02)
                    let clipPause: Double = {
                        guard idx < tokens.count - 1 else { return 0.0 }
                        if slotID == "connector_then" { return 0.0 }
                        return token.pauseAfter ? 0.045 : 0.0
                    }()
                    let seg = SHCustomClipSegment(url: fileURL, pauseAfterSec: clipPause)
                    if case .customClipSequence(var existing) = resolved.last {
                        existing.append(seg)
                        resolved[resolved.count - 1] = .customClipSequence(existing)
                    } else {
                        resolved.append(.customClipSequence([seg]))
                    }
                    continue
                }
            }

            let isEggToken = token.slotID.map(SHVoiceSlotCatalog.isEasterEggSlot) ?? false

            // Req #88 (v1.0.45): Defense-in-depth — System TTS NEVER speaks Easter Egg tokens!
            if isEggToken && !useVoicevoxPipeline {
                continue
            }

            let part: String
            let fallbackPart: String
            if useVoicevoxPipeline {
                if let slotID = token.slotID {
                    part = voicevox.effectiveScript(for: slotID, fallback: token.text)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    fallbackPart = isEggToken
                        ? ""
                        : effectiveTtsText(for: slotID, language: .japanese, fallback: token.text)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    let cleanToken = token.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    part = voicevox.applyZundamonToneIfNeeded(cleanToken)
                    fallbackPart = cleanToken
                }
            } else {
                let rawText: String = {
                    if let slotID = token.slotID, let edited = customTtsText(for: slotID, language: lang) {
                        return edited
                    }
                    return token.text
                }()
                part = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                fallbackPart = part
            }

            if !part.isEmpty {
                if isEggToken {
                    clauseHasEasterEgg = true
                }
                if isEnglish && !currentClause.isEmpty && !currentClause.hasSuffix(" ") && !part.hasPrefix(",") {
                    currentClause.append(" ")
                }
                currentClause.append(part)
                if !fallbackPart.isEmpty {
                    currentSystemFallbackClause.append(fallbackPart)
                }
                if token.pauseAfter && idx < tokens.count - 1 {
                    if useVoicevoxPipeline {
                        // Keep short/medium Japanese sentences as ONE continuous VOICEVOX synthesis call
                        // (only split very long multi-clause chains >= 24 chars with zero artificial sleep gap).
                        if currentClause.count >= 24 {
                            flushClause(pauseAfterSec: 0.0)
                        } else if token.slotID != "connector_then" &&
                                  !currentClause.hasSuffix("、") && !currentClause.hasSuffix("。") && !currentClause.hasSuffix("！") {
                            currentClause.append("、")
                            if !currentSystemFallbackClause.isEmpty && !currentSystemFallbackClause.hasSuffix("、") {
                                currentSystemFallbackClause.append("、")
                            }
                        }
                    } else if isJapanese {
                        if token.slotID != "connector_then" &&
                           !currentClause.hasSuffix("、") && !currentClause.hasSuffix("。") && !currentClause.hasSuffix("！") {
                            currentClause.append("、")
                        }
                    } else if isEnglish {
                        if token.slotID != "connector_then" &&
                           !currentClause.hasSuffix(",") && !currentClause.hasSuffix(".") && !currentClause.hasSuffix("!") {
                            currentClause.append(",")
                        }
                    } else {
                        // Traditional Chinese System TTS: keep the entire prompt as ONE fluid continuous utterance
                        // joined with natural Chinese commas (never splitting into separate AVSpeechSynthesizer jobs
                        // and never pausing awkwardly right after "然後")!
                        if token.slotID != "connector_then" &&
                           !currentClause.hasSuffix("，") && !currentClause.hasSuffix("。") &&
                           !currentClause.hasSuffix("！") && !currentClause.hasSuffix(",") {
                            currentClause.append("，")
                        }
                    }
                }
            }
        }
        flushClause(pauseAfterSec: 0.0)
        return resolved
    }

    /// Bug #109 (v1.0.41): Accurate remaining playback duration of the current item (uses exact `AVAudioPlayer`
    /// clock when playing, or protected estimate during active synthesis / Bluetooth lead-in silence so incoming
    /// prompts never think `remainingEstSec == 0` before audio starts!).
    private func currentRemainingPlaybackSeconds() -> Double {
        if let player = activePlayer, player.isPlaying {
            return max(0.0, (player.duration - player.currentTime) + currentSpeechPauseAfterSec)
        }
        if isPreparingAudio {
            return max(1.8, (currentItemStartedAt + currentItemEstimatedDuration) - nowProvider())
        }
        return max(0.0, (currentItemStartedAt + currentItemEstimatedDuration) - nowProvider())
    }

    private func estimateInitialDuration(for items: [SHQueuedAudioItem]) -> Double {
        guard let first = items.first else { return 1.5 }
        switch first {
        case .speech(let text, let pause, _):
            return max(1.8, Double(text.count) * 0.16 + pause)
        case .customClipSequence(let segments):
            return max(1.2, Double(segments.count) * 0.85)
        }
    }

    @ObservationIgnored private var activeStepRouteIndex: Int?
    /// T-20270103-02: Extended to 12.0s so VOICEVOX synthesis + Bluetooth lead-in + safety alert handoff
    /// never expire queued P2 / early-P3 / P4 prompts prematurely.
    internal static let navFollowUpTTLSeconds: TimeInterval = 12.0
    /// Injectable wall clock for deterministic queue-TTL unit tests.
    @ObservationIgnored internal var nowProvider: () -> TimeInterval = { Date().timeIntervalSince1970 }
    /// Test-only switch to verify synchronous queue arbitration without spawning live audio/TTS hardware tasks.
    @ObservationIgnored internal var suppressAsyncPlaybackForTesting: Bool = false

    private func purgeExpiredPendingFollowUps(now: TimeInterval? = nil) {
        let ts = now ?? nowProvider()
        if let nav = pendingNavFollowUp, ts >= nav.expiresAt {
            pendingNavFollowUp = nil
        }
        if let safety = pendingSafetyFollowUp, ts >= safety.expiresAt {
            pendingSafetyFollowUp = nil
        }
    }

    private func isPendingNavFromOlderStep(_ existing: SHPendingUtterance, incomingStepRouteIndex: Int?) -> Bool {
        guard let incomingStep = incomingStepRouteIndex,
              let existingStep = existing.stepRouteIndex else {
            return false
        }
        return existingStep < incomingStep
    }

    /// T-20270103-02: Protected write into `pendingNavFollowUp`.
    /// - Never lets a lower-priority prompt overwrite an existing same/newer-step higher-priority nav follow-up
    ///   (e.g. P3/P4 never overwrite queued P2; non-P1 never overwrites queued P1).
    /// - Allows a strictly newer route step (`existing.stepRouteIndex < candidate.stepRouteIndex`) to replace
    ///   a stale older-step follow-up (except `.p1Arrival`).
    @discardableResult
    private func storePendingNavIfEligible(_ candidate: SHPendingUtterance, now: TimeInterval) -> Bool {
        purgeExpiredPendingFollowUps(now: now)
        guard let existing = pendingNavFollowUp else {
            pendingNavFollowUp = candidate
            return true
        }
        if existing.priority == .p1Arrival && candidate.priority != .p1Arrival {
            return false
        }
        if isPendingNavFromOlderStep(existing, incomingStepRouteIndex: candidate.stepRouteIndex) {
            pendingNavFollowUp = candidate
            return true
        }
        if let incomingStep = candidate.stepRouteIndex,
           let existingStep = existing.stepRouteIndex,
           existingStep > incomingStep,
           candidate.priority != .p1Arrival {
            return false
        }
        switch candidate.priority {
        case .p1Arrival:
            pendingNavFollowUp = candidate
            return true
        case .p2PreManeuver:
            pendingNavFollowUp = candidate
            return true
        case .p3Preview:
            guard existing.priority >= .p3Preview else { return false }
            pendingNavFollowUp = candidate
            return true
        case .p4PostManeuver:
            guard existing.priority == .p4PostManeuver else { return false }
            pendingNavFollowUp = candidate
            return true
        }
    }

    private func dequeueNextPendingFollowUp(now: TimeInterval) -> SHPendingUtterance? {
        purgeExpiredPendingFollowUps(now: now)
        switch (pendingNavFollowUp, pendingSafetyFollowUp) {
        case (let n?, let s?):
            if s.isProtected && !n.isProtected && n.priority != .p1Arrival {
                pendingSafetyFollowUp = nil
                return s
            }
            if n.priority <= s.priority {
                pendingNavFollowUp = nil
                return n
            } else {
                pendingSafetyFollowUp = nil
                return s
            }
        case (let n?, nil):
            pendingNavFollowUp = nil
            return n
        case (nil, let s?):
            pendingSafetyFollowUp = nil
            return s
        case (nil, nil):
            return nil
        }
    }

    private func activateDeferredFollowUpSynchronously(_ deferred: SHPendingUtterance, now: TimeInterval) {
        isPlayingQueue = true
        activePriority = deferred.priority
        activeIsSafetyAlert = deferred.isSafety
        activeIsProtected = deferred.isProtected
        activeIsPostManeuverSegmentEntry = deferred.isPostManeuverEntry || (!deferred.isSafety && deferred.priority == .p4PostManeuver)
        activeStepRouteIndex = deferred.stepRouteIndex
        promptQueue = deferred.items
        currentItemStartedAt = now
        currentItemEstimatedDuration = estimateInitialDuration(for: deferred.items)
    }

    private func scheduleQueueRunner(needsBluetoothWakeLeadIn: Bool, expectedEpoch: UInt64) {
        queueRunnerTask?.cancel()
        guard !suppressAsyncPlaybackForTesting else {
            queueRunnerTask = nil
            return
        }
        queueRunnerTask = Task { @MainActor [weak self] in
            await self?.playNextInQueue(needsBluetoothWakeLeadIn: needsBluetoothWakeLeadIn, expectedEpoch: expectedEpoch)
        }
    }

    /// Drops a deferred safety alert immediately if its TTL elapsed or its target camera is no longer ahead.
    public func dropPendingSafetyAlert(ifExpiredOrMissingIn aheadCameraIDs: Set<Int32>) {
        guard let pending = pendingSafetyFollowUp else { return }
        let now = nowProvider()
        if now >= pending.expiresAt {
            pendingSafetyFollowUp = nil
            return
        }
        if let camID = pending.cameraID, !aheadCameraIDs.contains(camID) {
            pendingSafetyFollowUp = nil
        }
    }

    /// Section 6 + Post-Maneuver Continuity Navigation Priority Arbitration (T-20270103-02):
    /// - P1 Arrival: Always hard-preempts immediately.
    /// - P2 Pre-maneuver vs active P4 / early-P3 / P3: Hard-preempts ONLY when `isUrgentPreempt || !allowSoftYield`;
    ///   otherwise soft-yields into `pendingNavFollowUp` (12.0s TTL) without overwriting `.p1Arrival`.
    /// - P2 Pre-maneuver vs protected safety alert: Preempts when `isUrgentPreempt == true` so critical turns are never masked.
    /// - P3 Early post-maneuver (`isPostManeuverEntry == true`): Queues into `pendingNavFollowUp` when busy (unless P1 active)
    ///   instead of silently dropping, without overwriting higher-priority same/newer-step pending prompts.
    /// - P3 General preview: Never interrupts active post-maneuver speech; queues behind safety alerts without overwriting queued P2.
    /// - P4 Post-maneuver: Queues into `pendingNavFollowUp` when busy (unless P1 active) instead of silently dropping,
    ///   replacing only another P4 or a strictly older step's pending prompt.
    public func enqueueNavigationTokens(
        _ tokens: [SHVoiceToken],
        priority: SHVoicePriority,
        allowSoftYield: Bool = true,
        isPostManeuverEntry: Bool = false,
        isUrgentPreempt: Bool = false,
        stepRouteIndex: Int? = nil
    ) {
        guard canPlayNavigationAudioNow(), canSpeakVoiceNow() else { return }
        let now = nowProvider()
        if tokens.contains(where: { $0.slotID == "arrived" || $0.slotID == "egg_arrived" }) {
            if (now - lastArrivedSpokenTimestamp) < 15.0 {
                return
            }
            lastArrivedSpokenTimestamp = now
        }
        let items = resolveTokensToItems(tokens)
        guard !items.isEmpty else { return }

        let makeNavPending = {
            SHPendingUtterance(
                items: items,
                priority: priority,
                isSafety: false,
                isProtected: false,
                isPostManeuverEntry: isPostManeuverEntry,
                enqueuedAt: now,
                expiresAt: now + Self.navFollowUpTTLSeconds,
                stepRouteIndex: stepRouteIndex,
                cameraID: nil
            )
        }

        let currentlyBusy = isPlayingQueue || isPreparingAudio || speechSynthesizer.isSpeaking || activePlayer != nil
        if currentlyBusy, let currentP = activePriority {
            let canPreemptProtectedSafety = (priority == .p2PreManeuver && activeIsSafetyAlert && activeIsProtected && isUrgentPreempt)
            if activeIsProtected && priority != .p1Arrival && !canPreemptProtectedSafety {
                if priority <= .p2PreManeuver || isPostManeuverEntry || priority == .p4PostManeuver {
                    storePendingNavIfEligible(makeNavPending(), now: now)
                }
                return
            }

            switch priority {
            case .p1Arrival:
                break // P1 always hard-preempts immediately
            case .p2PreManeuver:
                if currentP == .p1Arrival {
                    return
                }
                if allowSoftYield && !isUrgentPreempt {
                    storePendingNavIfEligible(makeNavPending(), now: now)
                    return
                }
            case .p3Preview:
                if isPostManeuverEntry {
                    if currentP != .p1Arrival {
                        storePendingNavIfEligible(makeNavPending(), now: now)
                    }
                    return
                }
                if !activeIsSafetyAlert && (activeIsPostManeuverSegmentEntry || currentP == .p4PostManeuver) {
                    return // Never interrupt or queue general P3 over active post-maneuver speech
                }
                if activeIsSafetyAlert {
                    if currentP != .p1Arrival {
                        storePendingNavIfEligible(makeNavPending(), now: now)
                    }
                    return
                }
                return
            case .p4PostManeuver:
                if currentP != .p1Arrival {
                    storePendingNavIfEligible(makeNavPending(), now: now)
                }
                return
            }
            interruptCurrentPlaybackOnly()
        }

        // Bug #109 (v1.0.41): Mark busy & initialize timing SYNCHRONOUSLY before spawning the async playback Task!
        // Prevents same-tick follow-ups (like Departure + Zundamon Easter Egg, or Arrival + Easter Egg) from
        // seeing `isPlayingQueue == false` and killing the first utterance before it even starts!
        isPlayingQueue = true
        activePriority = priority
        activeIsSafetyAlert = false
        activeIsProtected = false
        activeIsPostManeuverSegmentEntry = isPostManeuverEntry || (priority == .p4PostManeuver)
        activeStepRouteIndex = stepRouteIndex
        promptQueue = items
        currentItemStartedAt = now
        currentItemEstimatedDuration = estimateInitialDuration(for: items)
        playbackEpoch &+= 1
        let epoch = playbackEpoch
        scheduleQueueRunner(needsBluetoothWakeLeadIn: true, expectedEpoch: epoch)
    }

    /// Safety alerts (speed cameras, overspeed, section speed start/end & recovery speed):
    /// - Uses dedicated `pendingSafetyFollowUp` (default 4.0s TTL) so safety alerts and navigation turns never overwrite each other!
    /// - `deferBehindActiveNavigation`: When true (e.g. Section Speed entry), politely queues behind any currently
    ///   speaking road navigation prompt instead of cutting it off mid-sentence!
    public func enqueueSafetyTokens(
        _ tokens: [SHVoiceToken],
        priority: SHVoicePriority = .p3Preview,
        protected: Bool = false,
        deferBehindActiveNavigation: Bool = false,
        expiresAfterSeconds: TimeInterval = 4.0,
        cameraID: Int32? = nil
    ) {
        guard canPlayNavigationAudioNow(), canSpeakVoiceNow() else { return }
        let items = resolveTokensToItems(tokens)
        guard !items.isEmpty else { return }
        let now = nowProvider()
        let makeSafetyPending = {
            SHPendingUtterance(
                items: items,
                priority: priority,
                isSafety: true,
                isProtected: protected,
                isPostManeuverEntry: false,
                enqueuedAt: now,
                expiresAt: now + max(0.0, expiresAfterSeconds),
                stepRouteIndex: nil,
                cameraID: cameraID
            )
        }

        let currentlyBusy = isPlayingQueue || isPreparingAudio || speechSynthesizer.isSpeaking || activePlayer != nil
        if currentlyBusy, let currentP = activePriority {
            let remainingEstSec = currentRemainingPlaybackSeconds()
            let nearlyDone = promptQueue.isEmpty && !isPreparingAudio && remainingEstSec <= 1.5

            if deferBehindActiveNavigation && !activeIsSafetyAlert {
                purgeExpiredPendingFollowUps(now: now)
                if let existing = pendingSafetyFollowUp, existing.isProtected && !protected {
                    return
                }
                pendingSafetyFollowUp = makeSafetyPending()
                return
            }

            if protected && !activeIsProtected && currentP > .p1Arrival && !nearlyDone && !isPreparingAudio {
                interruptCurrentPlaybackOnly()
            } else if !activeIsSafetyAlert && !activeIsProtected && priority <= .p2PreManeuver && currentP > .p2PreManeuver && !nearlyDone && !isPreparingAudio {
                interruptCurrentPlaybackOnly()
            } else {
                purgeExpiredPendingFollowUps(now: now)
                if let existing = pendingSafetyFollowUp {
                    if existing.isProtected && !protected {
                        return
                    }
                    if protected || priority <= existing.priority {
                        pendingSafetyFollowUp = makeSafetyPending()
                    }
                } else {
                    pendingSafetyFollowUp = makeSafetyPending()
                }
                return
            }
        }

        isPlayingQueue = true
        activePriority = priority
        activeIsSafetyAlert = true
        activeIsProtected = protected
        activeIsPostManeuverSegmentEntry = false
        activeStepRouteIndex = nil
        promptQueue = items
        currentItemStartedAt = now
        currentItemEstimatedDuration = estimateInitialDuration(for: items)
        playbackEpoch &+= 1
        let epoch = playbackEpoch
        scheduleQueueRunner(needsBluetoothWakeLeadIn: true, expectedEpoch: epoch)
    }

    /// Req #52 (v1.0.24) + Req #5 (v3.2.0): Highest-priority (`P0`) continuous radar overspeed beep on an independent audio channel.
    /// Automatically silenced during active phone calls so continuous beeping never blasts into a caller's ear!
    public func setContinuousOverspeedAlarm(active: Bool) {
        let shouldPlay = active && canPlayNavigationAudioNow() && !currentHasPhoneCall()
        guard shouldPlay != isOverspeedAlarmActive else {
            if shouldPlay, let p = overspeedAlarmPlayer, !p.isPlaying {
                // T-20270101-16: Never let `play()` implicitly re-activate the shared session behind the
                // policy's back (stale category, untracked focus) — re-resolve category/mode/options first.
                if !isAudioSessionActive {
                    activateAudioSession()
                }
                p.play()
            }
            return
        }
        isOverspeedAlarmActive = shouldPlay
        if shouldPlay {
            let clampedVol = Double(effectivePlayerVolume)
            guard clampedVol > 0.001 else {
                isOverspeedAlarmActive = false
                overspeedAlarmPlayer?.stop()
                overspeedAlarmPlayer = nil
                deactivateAudioSessionImmediatelyIfIdle()
                return
            }
            guard activateAudioSession() else {
                isOverspeedAlarmActive = false
                overspeedAlarmPlayer?.stop()
                overspeedAlarmPlayer = nil
                deactivateAudioSessionImmediatelyIfIdle()
                return
            }
            if overspeedAlarmPlayer == nil {
                overspeedAlarmPlayer = try? AVAudioPlayer(data: Self.cachedOverspeedBeepLoopWav)
                overspeedAlarmPlayer?.numberOfLoops = -1
            }
            overspeedAlarmPlayer?.volume = Float(min(1.0, max(0.08, clampedVol * 0.92)))
            overspeedAlarmPlayer?.currentTime = 0
            if overspeedAlarmPlayer?.play() != true {
                isOverspeedAlarmActive = false
                overspeedAlarmPlayer?.stop()
                overspeedAlarmPlayer = nil
                deactivateAudioSessionImmediatelyIfIdle()
            }
        } else {
            overspeedAlarmPlayer?.stop()
            overspeedAlarmPlayer = nil
            deactivateAudioSessionImmediatelyIfIdle()
        }
    }

    public func enqueuePrompt(slotID: String, urgent: Bool = false) {
        enqueuePromptSequence([slotID], urgent: urgent)
    }

    public func enqueuePromptSequence(_ slotIDs: [String], urgent: Bool = false) {
        guard !isMuted, !slotIDs.isEmpty else { return }
        let lang = voiceLanguage
        let tokens = slotIDs.map { SHVoiceToken(slotID: $0, text: SHVoiceSlotCatalog.defaultText(for: $0, language: lang)) }
        let isSafety = slotIDs.contains(where: { Self.isSafetySlotKey($0) })
        if isSafety {
            enqueueSafetyTokens(tokens, priority: urgent ? .p2PreManeuver : .p3Preview)
        } else {
            enqueueNavigationTokens(tokens, priority: urgent ? .p2PreManeuver : .p4PostManeuver)
        }
    }

    /// Safety/enforcement slots (speed cameras, section speed, speed limits, AI enforcement items, slow-down warning).
    static func isSafetySlotKey(_ key: String) -> Bool {
        key.hasPrefix("cam_") || key.hasPrefix("limit_") || key.hasPrefix("section_") || key.hasPrefix("ai_") || key == "slow_down"
    }

    public func enqueueTrafficLightTurnPrompt(turnSlotID: String, turnSpeechText: String, urgent: Bool = false) {
        let lang = voiceLanguage
        let tokens: [SHVoiceToken]
        switch lang {
        case .english:
            tokens = [
                SHVoiceToken(slotID: turnSlotID, text: turnSpeechText.isEmpty ? "turn" : turnSpeechText),
                SHVoiceToken(slotID: "prefix_at_signal", text: SHVoiceSlotCatalog.defaultText(for: "prefix_at_signal", language: .english))
            ]
        case .japanese:
            tokens = [
                SHVoiceToken(slotID: "prefix_at_signal", text: SHVoiceSlotCatalog.defaultText(for: "prefix_at_signal", language: .japanese)),
                SHVoiceToken(slotID: turnSlotID, text: turnSpeechText.isEmpty ? "曲がります" : turnSpeechText)
            ]
        case .traditionalChinese:
            tokens = [
                SHVoiceToken(slotID: "prefix_at_signal", text: SHVoiceSlotCatalog.defaultText(for: "prefix_at_signal", language: .traditionalChinese)),
                SHVoiceToken(slotID: turnSlotID, text: turnSpeechText.isEmpty ? "轉彎" : turnSpeechText)
            ]
        }
        enqueueNavigationTokens(tokens, priority: urgent ? .p2PreManeuver : .p3Preview)
    }

    /// Req #76 & #88 (v1.0.45): Plays a non-intrusive Easter Egg voice slot (`egg_depart`–`egg_rain_alert`).
    /// STRICT RULE: Default System TTS is NEVER permitted to speak Easter Eggs!
    /// Only triggers when `enableEasterEggVoices == true` AND either:
    /// - The active `.svoice` has an imported/recorded audio clip for `slotID`, OR
    /// - A VOICEVOX `.vvm` character pack is actively enabled (`isVoicevoxSpeechActive`).
    public func enqueueEasterEggPrompt(slotID: String, cooldownSeconds: TimeInterval = 30.0, allowQueueIfBusy: Bool = false) {
        guard canPlayNavigationAudioNow(), !isOverspeedAlarmActive, canPlayEasterEggVoice(for: slotID) else { return }
        let now = nowProvider()
        if let last = lastEasterEggTimestamps[slotID], (now - last) < cooldownSeconds {
            return
        }
        let text = isVoicevoxSpeechActive
            ? voicevox.effectiveScript(for: slotID)
            : SHVoiceSlotCatalog.defaultText(for: slotID, language: voiceLanguage)
        let tokens = [SHVoiceToken(slotID: slotID, text: text, pauseAfter: false)]
        let items = resolveTokensToItems(tokens)
        guard !items.isEmpty else { return }

        let currentlyBusy = isPlayingQueue || isPreparingAudio || speechSynthesizer.isSpeaking || activePlayer != nil
        if currentlyBusy {
            purgeExpiredPendingFollowUps(now: now)
            if allowQueueIfBusy && pendingNavFollowUp == nil && pendingSafetyFollowUp == nil {
                lastEasterEggTimestamps[slotID] = now
                pendingNavFollowUp = SHPendingUtterance(
                    items: items,
                    priority: .p4PostManeuver,
                    isSafety: false,
                    isProtected: false,
                    isPostManeuverEntry: false,
                    enqueuedAt: now,
                    expiresAt: now + 8.0,
                    stepRouteIndex: nil,
                    cameraID: nil
                )
            }
            return
        }
        lastEasterEggTimestamps[slotID] = now
        enqueueNavigationTokens(tokens, priority: .p4PostManeuver, allowSoftYield: true)
    }

    /// Bug #141 (v1.0.65): Returns an eligible Easter Egg token (e.g. `egg_depart` "開始導航") and marks its
    /// cooldown so callers can prepend it atomically BEFORE initial route guidance tokens — ensuring
    /// "開始導航" ALWAYS plays first, followed naturally by the initial road direction!
    public func consumeEasterEggTokenIfEligible(slotID: String, cooldownSeconds: TimeInterval = 30.0) -> SHVoiceToken? {
        guard canPlayNavigationAudioNow(), !isOverspeedAlarmActive, canPlayEasterEggVoice(for: slotID) else { return nil }
        let now = nowProvider()
        if let last = lastEasterEggTimestamps[slotID], (now - last) < cooldownSeconds {
            return nil
        }
        let text = isVoicevoxSpeechActive
            ? voicevox.effectiveScript(for: slotID)
            : SHVoiceSlotCatalog.defaultText(for: slotID, language: voiceLanguage)
        let token = SHVoiceToken(slotID: slotID, text: text, pauseAfter: true)
        guard !resolveTokensToItems([token]).isEmpty else { return nil }
        lastEasterEggTimestamps[slotID] = now
        return token
    }

    public func enqueueGuidedTurnSpeech(_ phrase: String, urgent: Bool = false) {
        enqueueNavigationTokens([SHVoiceToken(slotID: nil, text: phrase)], priority: urgent ? .p2PreManeuver : .p3Preview)
    }

    public func enqueueSpokenText(_ text: String, urgent: Bool = false) {
        guard !isMuted, !text.isEmpty else { return }
        enqueueSafetyTokens([SHVoiceToken(slotID: nil, text: text)], priority: urgent ? .p2PreManeuver : .p3Preview)
    }

    /// Bug #41 + #50 + #53 Fix: Plays a crisp two-tone passing chime (`880Hz -> 1319Hz`) when clearing an
    /// ordinary enforcement camera, using uniform volume & delegate-tracked session deactivation.
    /// Skipped if a voice prompt is already queued/speaking to prevent overlapping audio or ducking glitches.
    public func playCameraPassedChime() {
        guard canPlayNavigationAudioNow() else { return }
        guard !isPlayingQueue && !isPreparingAudio && promptQueue.isEmpty && !speechSynthesizer.isSpeaking else { return }
        let chimeData = Self.cachedCameraPassedChimeWav
        let hasCall = currentHasPhoneCall()
        activateAudioSession(allowDuckOthers: !hasCall)
        if let player = try? AVAudioPlayer(data: chimeData, fileTypeHint: AVFileType.wav.rawValue) {
            player.delegate = self
            player.volume = effectiveChimeVolume
            chimePlayer = player
            if player.play() {
                armChimeWatchdog(for: player)
            } else {
                chimePlayer = nil
                deactivateAudioSessionImmediatelyIfIdle()
            }
        } else {
            deactivateAudioSessionImmediatelyIfIdle()
        }
    }

    public func stopAllPlayback() {
        stopContinuousVolumeTest()
        pendingNavFollowUp = nil
        pendingSafetyFollowUp = nil
        setContinuousOverspeedAlarm(active: false)
        interruptCurrentPlaybackOnly()
        chimeWatchdogTask?.cancel()
        chimeWatchdogTask = nil
        chimePlayer?.delegate = nil
        chimePlayer?.stop()
        chimePlayer = nil
        deactivateAudioSessionImmediatelyIfIdle()
    }

    /// Bug #86 + T-20270103-02 + T-20270103-06 Defense-in-Depth:
    /// - Immediately purges any queued `pendingNavFollowUp` belonging to `<= completedStepIndex` (even when a safety
    ///   alert or standalone Easter Egg is currently speaking) so stale turn prompts never leak out or push a same-tick P4 into busy wait.
    /// - Cancels a stale non-arrival, non-safety active navigation prompt; when `completedStepIndex` is provided, only
    ///   cancels if the active utterance is explicitly step-bound with `activeStep <= completedIdx` (preserving
    ///   standalone step-less Easter Eggs such as `egg_rest_break` / `egg_camera_passed` and newer-step speech).
    /// - Promotes any remaining valid `pendingSafetyFollowUp` or `pendingNavFollowUp` SYNCHRONOUSLY before spawning
    ///   `playNextInQueue` so `isPlayingQueue` / `activePriority` never drift on same-frame follow-up enqueues.
    public func cancelStaleNavigationPrompt(completedStepIndex: Int? = nil) {
        let now = nowProvider()
        purgeExpiredPendingFollowUps(now: now)
        if let completedIdx = completedStepIndex,
           let pendingNav = pendingNavFollowUp,
           let pendingStep = pendingNav.stepRouteIndex,
           pendingStep <= completedIdx {
            pendingNavFollowUp = nil
        }

        guard !activeIsSafetyAlert && !activeIsProtected,
              let curP = activePriority, curP != .p1Arrival else { return }

        if let completedIdx = completedStepIndex {
            guard let activeStep = activeStepRouteIndex, activeStep <= completedIdx else {
                return
            }
        }

        if isPlayingQueue || isPreparingAudio || speechSynthesizer.isSpeaking || activePlayer != nil || !promptQueue.isEmpty {
            interruptCurrentPlaybackOnly()
            if let nextDeferred = dequeueNextPendingFollowUp(now: now) {
                activateDeferredFollowUpSynchronously(nextDeferred, now: now)
                let epoch = playbackEpoch
                scheduleQueueRunner(needsBluetoothWakeLeadIn: false, expectedEpoch: epoch)
            } else {
                deactivateAudioSessionImmediatelyIfIdle()
            }
        }
    }

    private func interruptCurrentPlaybackOnly() {
        let hadActiveSpeech = speechSynthesizer.isSpeaking || activeUtteranceID != nil
        playbackEpoch &+= 1
        queueRunnerTask?.cancel()
        queueRunnerTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        utteranceWatchdogTask?.cancel()
        utteranceWatchdogTask = nil
        activePlayerWatchdogTask?.cancel()
        activePlayerWatchdogTask = nil
        isSynthesizingAudio = false
        isPlayingLeadInSilence = false
        activeUtteranceID = nil
        activeUtteranceDidStart = false
        promptQueue.removeAll()
        isPlayingQueue = false
        activePriority = nil
        activeIsSafetyAlert = false
        activeIsProtected = false
        activeIsPostManeuverSegmentEntry = false
        activeStepRouteIndex = nil
        leadInPlayer?.stop()
        leadInPlayer = nil
        activePlayer?.delegate = nil
        activePlayer?.stop()
        activePlayer = nil
        if hadActiveSpeech {
            // Bug #91 (v1.0.26): iOS AVSpeechSynthesizer frequently wedges if `speak()` is called on the
            // same synthesizer instance immediately after `stopSpeaking(at: .immediate)`. Always replace with a fresh instance!
            recreateSpeechSynthesizer()
        }
    }

    // MARK: - Queue Arbitration Testing Hooks (`@testable import Shiori`)

    private static func firstDebugLabel(in items: [SHQueuedAudioItem]) -> String? {
        guard let first = items.first else { return nil }
        switch first {
        case .speech(let text, _, _):
            return text
        case .customClipSequence(let segments):
            return segments.first?.url.lastPathComponent
        }
    }

    internal var debugIsPlayingQueue: Bool { isPlayingQueue }
    internal var debugActivePriority: SHVoicePriority? { activePriority }
    internal var debugActiveIsSafetyAlert: Bool { activeIsSafetyAlert }
    internal var debugActiveIsProtected: Bool { activeIsProtected }
    internal var debugActiveIsPostManeuverSegmentEntry: Bool { activeIsPostManeuverSegmentEntry }
    internal var debugActiveStepRouteIndex: Int? { activeStepRouteIndex }
    internal var debugActiveFirstText: String? { Self.firstDebugLabel(in: promptQueue) }

    internal var debugPendingNavPriority: SHVoicePriority? { pendingNavFollowUp?.priority }
    internal var debugPendingNavStepRouteIndex: Int? { pendingNavFollowUp?.stepRouteIndex }
    internal var debugPendingNavIsPostManeuverEntry: Bool { pendingNavFollowUp?.isPostManeuverEntry ?? false }
    internal var debugPendingNavExpiresAt: TimeInterval? { pendingNavFollowUp?.expiresAt }
    internal var debugPendingNavFirstText: String? { pendingNavFollowUp.flatMap { Self.firstDebugLabel(in: $0.items) } }

    internal var debugPendingSafetyPriority: SHVoicePriority? { pendingSafetyFollowUp?.priority }
    internal var debugPendingSafetyIsProtected: Bool { pendingSafetyFollowUp?.isProtected ?? false }
    internal var debugPendingSafetyCameraID: Int32? { pendingSafetyFollowUp?.cameraID }
    internal var debugPendingSafetyExpiresAt: TimeInterval? { pendingSafetyFollowUp?.expiresAt }

    internal func debugPurgeExpiredPendingFollowUps() {
        purgeExpiredPendingFollowUps(now: nowProvider())
    }

    /// Simulates completion of the currently active utterance and drains the next eligible follow-up
    /// using the exact same `dequeueNextPendingFollowUp` + `activateDeferredFollowUpSynchronously` path
    /// as `playNextInQueue`. Returns `true` if a follow-up became active, `false` if queue transitioned to idle.
    @discardableResult
    internal func debugCompleteActiveItemAndAdvance() -> Bool {
        let now = nowProvider()
        promptQueue.removeAll()
        if let deferred = dequeueNextPendingFollowUp(now: now) {
            activateDeferredFollowUpSynchronously(deferred, now: now)
            return true
        }
        isPlayingQueue = false
        activePriority = nil
        activeIsSafetyAlert = false
        activeIsProtected = false
        activeIsPostManeuverSegmentEntry = false
        activeStepRouteIndex = nil
        return false
    }

    /// Previews the effective output for a catalog slot under `target` (defaults to `activeScriptTarget`):
    /// 1. Custom Audio Clip (highest priority) > 2. VOICEVOX Character Script OR System TTS Script.
    /// Respects Req #88: System TTS preview refuses un-recorded Easter Egg slots instead of leaking TTS.
    public func previewEffectiveSlot(_ slotID: String, target: SHVoiceScriptTarget? = nil) async {
        stopAllPlayback()
        if let packID = activePackID, hasCustomAudioClip(for: slotID) {
            previewCustomSlot(slotID, in: packID)
            return
        }
        let resolvedTarget = target ?? activeScriptTarget
        if case .systemTTS = resolvedTarget, SHVoiceSlotCatalog.isEasterEggSlot(slotID) {
            return
        }
        let text = effectiveScript(for: slotID, target: resolvedTarget)
        await previewScriptText(text, target: resolvedTarget)
    }

    /// Previews a specific text phrase through the exact engine selected by `target` (strictly isolated!).
    public func previewScriptText(_ text: String, target: SHVoiceScriptTarget) async {
        stopAllPlayback()
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        activePriority = .p2PreManeuver
        activeIsSafetyAlert = false
        activeIsProtected = false
        activeIsPostManeuverSegmentEntry = false
        switch target {
        case .systemTTS(let lang):
            promptQueue = [.speech(clean, 0.0, .systemTtsOnly(lang))]
        case .voicevoxCharacter:
            promptQueue = [.speech(clean, 0.0, .voicevoxOnly)]
        }
        let epoch = playbackEpoch
        await playNextInQueue(needsBluetoothWakeLeadIn: false, expectedEpoch: epoch)
    }

    /// Previews a slot strictly through the active VOICEVOX `.vvm` character script pack.
    public func previewVoicevoxSlot(_ slotID: String) async {
        guard voicevox.isActive else { return }
        let text = voicevox.effectiveScript(for: slotID)
        await previewScriptText(text, target: .voicevoxCharacter(voicevox.activeCharacterKey))
    }

    /// Previews any TTS text immediately using the currently active script engine.
    public func previewTtsPhrase(_ text: String) async {
        await previewScriptText(text, target: activeScriptTarget)
    }

    /// Previews the effective text for a catalog slot under the currently active script target.
    public func previewDefaultSlot(_ slotID: String) async {
        let target = activeScriptTarget
        let text = effectiveScript(for: slotID, target: target)
        await previewScriptText(text, target: target)
    }

    public func previewCustomSlot(_ slotID: String, in packID: UUID) {
        stopAllPlayback()
        guard canPlayNavigationAudioNow() else { return }
        guard let pack = installedPacks.first(where: { $0.id == packID }),
              let rel = pack.slotFiles[slotID] else { return }
        let fileURL = folderURL(for: packID).appendingPathComponent(rel)
        let level = voiceBoostLevel
        let targetVol = effectivePlayerVolume
        let epoch = playbackEpoch
        Task { @MainActor [weak self] in
            guard let self else { return }
            let boostedResult: (data: Data, note: String)? = (level != .off)
                ? await self.resolveBoostedCustomClipWav(url: fileURL, level: level)
                : nil
            guard self.playbackEpoch == epoch, !self.isMuted else { return }
            self.activateAudioSession()
            let player: AVAudioPlayer? = boostedResult.flatMap {
                try? AVAudioPlayer(data: $0.data, fileTypeHint: AVFileType.wav.rawValue)
            } ?? (try? AVAudioPlayer(contentsOf: fileURL))
            if let player {
                player.delegate = self
                player.volume = targetVol
                player.prepareToPlay()
                self.activePlayer = player
                let started = player.play()
                if started {
                    self.armActivePlayerWatchdog(for: player, expectedEpoch: epoch)
                } else {
                    self.activePlayer = nil
                    self.deactivateAudioSessionImmediatelyIfIdle()
                }
                let boostNote = boostedResult?.note ?? (level == .off ? "原音未增益" : "解碼失敗→改播原檔")
                self.refreshAudioDiagnostics(note: started ? boostNote : "\(boostNote) (play=false)")
            } else {
                self.deactivateAudioSessionImmediatelyIfIdle()
                self.refreshAudioDiagnostics(note: "自訂音檔開啟失敗：\(fileURL.lastPathComponent)")
            }
        }
    }

    private func abortIdleQueueAndDeactivate(expectedEpoch: UInt64) {
        guard expectedEpoch == playbackEpoch else { return }
        isSynthesizingAudio = false
        isPlayingLeadInSilence = false
        leadInPlayer?.stop()
        leadInPlayer = nil
        isPlayingQueue = false
        activePriority = nil
        activeIsSafetyAlert = false
        activeIsProtected = false
        activeIsPostManeuverSegmentEntry = false
        activeStepRouteIndex = nil
        promptQueue.removeAll()
        currentSpeechPauseAfterSec = 0.0
        deactivateAudioSessionImmediatelyIfIdle()
    }

    private func playNextInQueue(needsBluetoothWakeLeadIn: Bool, expectedEpoch: UInt64) async {
        guard expectedEpoch == playbackEpoch else { return }
        guard canPlayNavigationAudioNow() else {
            abortIdleQueueAndDeactivate(expectedEpoch: expectedEpoch)
            return
        }
        if promptQueue.isEmpty {
            let now = nowProvider()
            if let deferred = dequeueNextPendingFollowUp(now: now) {
                activateDeferredFollowUpSynchronously(deferred, now: now)
            } else {
                isPlayingQueue = false
                activePriority = nil
                activeIsSafetyAlert = false
                activeIsProtected = false
                activeIsPostManeuverSegmentEntry = false
                activeStepRouteIndex = nil
                deactivateAudioSessionImmediatelyIfIdle()
                return
            }
        }
        isPlayingQueue = true
        let nextItem = promptQueue.removeFirst()
        latchMediaPlayingSnapshotIfNeeded()
        let otherAudioWasPlaying = currentMediaPlayingSnapshot()
        let useCommCalibration = shouldUseCommunicationEqualLoudness
        let effectiveLevel = effectiveBoostLevelForCurrentChannel

        // 1. Prepare audio buffer BEFORE activating AVAudioSession so synthesis latency never ducks
        //    music, never binds hardware volume buttons prematurely, and never triggers AVAudioSessionErrorCodeIsBusy.
        struct PreparedTtsFallback {
            let phrase: String
            let language: SHVoiceLanguage
            let pauseAfterSec: Double
        }
        let preparedPlayer: AVAudioPlayer?
        let preparedPauseAfterSec: Double
        let preparedDiagNote: String
        let fallbackTts: PreparedTtsFallback?

        switch nextItem {
        case .speech(let phrase, let pauseAfterSec, let engineMode):
            let shouldTryVoicevox: Bool = {
                switch engineMode {
                case .voicevoxOnly: return voicevox.isActive
                case .auto: return isVoicevoxSpeechActive
                case .systemTtsOnly: return false
                }
            }()

            var vvmPlayer: AVAudioPlayer? = nil
            if shouldTryVoicevox {
                prefetchTask?.cancel()
                prefetchTask = nil
                isSynthesizingAudio = true
                let vvmWav = await voicevox.synthesizeLoudnessBoostedWav(
                    phrase: phrase,
                    highBoost: !useCommCalibration && effectiveLevel == .ultra,
                    applyTone: false,
                    communicationCalibrated: useCommCalibration
                )
                if expectedEpoch == playbackEpoch {
                    isSynthesizingAudio = false
                }
                guard expectedEpoch == playbackEpoch else { return }
                guard !Task.isCancelled, canSpeakVoiceNow() else {
                    abortIdleQueueAndDeactivate(expectedEpoch: expectedEpoch)
                    return
                }
                if let vvmWav {
                    vvmPlayer = try? AVAudioPlayer(data: vvmWav, fileTypeHint: AVFileType.wav.rawValue)
                }
            }

            if let vvmPlayer {
                preparedPlayer = vvmPlayer
                preparedPauseAfterSec = pauseAfterSec
                preparedDiagNote = useCommCalibration ? "VOICEVOX 通話／HFP 等響度 (-16 dBFS)" : "VOICEVOX 雙聲道增幅播放中"
                fallbackTts = nil
            } else if case .voicevoxOnly = engineMode {
                // Req #88 (v1.0.45): Strictly VOICEVOX-only items NEVER fall through to System TTS.
                await playNextInQueue(needsBluetoothWakeLeadIn: needsBluetoothWakeLeadIn, expectedEpoch: expectedEpoch)
                return
            } else {
                let systemLang: SHVoiceLanguage
                let systemPhrase: String
                switch engineMode {
                case .systemTtsOnly(let explicitLang):
                    systemLang = explicitLang
                    systemPhrase = phrase
                case .auto(let neutralFallback):
                    systemLang = voiceLanguage
                    guard let fallback = neutralFallback, !fallback.isEmpty else {
                        await playNextInQueue(needsBluetoothWakeLeadIn: needsBluetoothWakeLeadIn, expectedEpoch: expectedEpoch)
                        return
                    }
                    systemPhrase = fallback
                case .voicevoxOnly:
                    await playNextInQueue(needsBluetoothWakeLeadIn: needsBluetoothWakeLeadIn, expectedEpoch: expectedEpoch)
                    return
                }

                // Bug #100 (v1.0.31) + Req #5 (v3.2.0): Equal-loudness `-16 dBFS` on communication/call channels;
                // full headroom boost on normal A2DP/Speaker channels. Rendered offscreen BEFORE activating AVAudioSession!
                prefetchTask?.cancel()
                prefetchTask = nil
                isSynthesizingAudio = true
                let boostedWav = await synthesizeBoostedSpeechWav(
                    phrase: systemPhrase,
                    language: systemLang,
                    boostLevelOverride: effectiveLevel,
                    communicationCalibrated: useCommCalibration
                )
                if expectedEpoch == playbackEpoch {
                    isSynthesizingAudio = false
                }
                guard expectedEpoch == playbackEpoch else { return }
                guard !Task.isCancelled, canSpeakVoiceNow() else {
                    abortIdleQueueAndDeactivate(expectedEpoch: expectedEpoch)
                    return
                }
                preparedPlayer = boostedWav.flatMap {
                    try? AVAudioPlayer(data: $0, fileTypeHint: AVFileType.wav.rawValue)
                }
                preparedPauseAfterSec = pauseAfterSec
                preparedDiagNote = useCommCalibration ? "系統 TTS 通話／HFP 等響度 (-16 dBFS)" : "系統 TTS 雙聲道增幅播放中"
                fallbackTts = PreparedTtsFallback(
                    phrase: systemPhrase,
                    language: systemLang,
                    pauseAfterSec: pauseAfterSec
                )
            }

        case .customClipSequence(let segments):
            let level = effectiveLevel
            prefetchTask?.cancel()
            prefetchTask = nil
            isSynthesizingAudio = true
            let processedResult = await resolveStitchedCustomClipsWav(
                segments: segments,
                level: level,
                communicationCalibrated: useCommCalibration
            )
            if expectedEpoch == playbackEpoch {
                isSynthesizingAudio = false
            }
            guard expectedEpoch == playbackEpoch else { return }
            guard !Task.isCancelled, canSpeakVoiceNow() else {
                abortIdleQueueAndDeactivate(expectedEpoch: expectedEpoch)
                return
            }
            let fallbackURL = segments.first?.url
            guard let player = processedResult.flatMap({
                try? AVAudioPlayer(data: $0.data, fileTypeHint: AVFileType.wav.rawValue)
            }) ?? fallbackURL.flatMap({ try? AVAudioPlayer(contentsOf: $0) }) else {
                await playNextInQueue(needsBluetoothWakeLeadIn: needsBluetoothWakeLeadIn, expectedEpoch: expectedEpoch)
                return
            }
            preparedPlayer = player
            preparedPauseAfterSec = 0.0
            preparedDiagNote = processedResult?.note ?? (level == .off ? "原音立體聲播放" : "解碼失敗→改播原檔")
            fallbackTts = nil
        }

        // 2. Activate AVAudioSession only when audio is ready to play.
        if needsBluetoothWakeLeadIn || !isAudioSessionActive {
            guard activateAudioSession(allowDuckOthers: !currentHasPhoneCall()) else {
                abortIdleQueueAndDeactivate(expectedEpoch: expectedEpoch)
                return
            }
        }

        // 3. Wake sleeping helmet Bluetooth headset with configurable silent PCM lead-in (0~500ms)
        //    immediately before audio starts (zero synthesis gap afterward!).
        if needsBluetoothWakeLeadIn && bluetoothLeadInSilenceMs > 0 {
            let outputPorts = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
            let isBT = SHAudioSessionPolicy.isBluetoothAudioConnected(portTypes: outputPorts)
            let isCarPlay = SHAudioSessionPolicy.isCarPlayAudioConnected(portTypes: outputPorts)
            let isUsingBluetoothHFP = promptPlayAsPhoneCallOnBluetooth
                && isBT
                && !isCarPlay
                && !currentHasPhoneCall()
                && !otherAudioWasPlaying
            let effectiveLeadInMs = (otherAudioWasPlaying && !isUsingBluetoothHFP)
                ? min(bluetoothLeadInSilenceMs, 50)
                : bluetoothLeadInSilenceMs
            if effectiveLeadInMs > 0 {
                let silenceData = Self.makeSilentWavData(milliseconds: effectiveLeadInMs)
                if let wakePlayer = try? AVAudioPlayer(data: silenceData, fileTypeHint: AVFileType.wav.rawValue) {
                    leadInPlayer = wakePlayer
                    isPlayingLeadInSilence = true
                    defer {
                        if expectedEpoch == playbackEpoch {
                            isPlayingLeadInSilence = false
                            leadInPlayer?.stop()
                            leadInPlayer = nil
                        }
                    }
                    wakePlayer.prepareToPlay()
                    if wakePlayer.play() {
                        try? await Task.sleep(nanoseconds: UInt64(effectiveLeadInMs) * 1_000_000)
                    }
                    guard expectedEpoch == playbackEpoch else { return }
                    guard !Task.isCancelled, canPlayNavigationAudioNow() else {
                        abortIdleQueueAndDeactivate(expectedEpoch: expectedEpoch)
                        return
                    }
                }
            }
        }

        // 4. Play prepared WAV player, or fall back to live AVSpeechSynthesizer.
        if let player = preparedPlayer {
            player.delegate = self
            player.volume = effectivePlayerVolume
            player.prepareToPlay()
            currentSpeechPauseAfterSec = preparedPauseAfterSec
            currentItemStartedAt = Date().timeIntervalSince1970
            currentItemEstimatedDuration = max(0.35, player.duration + preparedPauseAfterSec)
            activePlayer = player
            if player.play() {
                armActivePlayerWatchdog(for: player, expectedEpoch: expectedEpoch)
                refreshAudioDiagnostics(note: preparedDiagNote)
                prefetchNextQueueItemIfNeeded(expectedEpoch: expectedEpoch)
                return
            } else {
                activePlayer = nil
            }
        }

        if let fallbackTts {
            guard expectedEpoch == playbackEpoch else { return }
            guard !Task.isCancelled, canSpeakVoiceNow() else {
                abortIdleQueueAndDeactivate(expectedEpoch: expectedEpoch)
                return
            }
            currentSpeechPauseAfterSec = 0.0
            speakPhraseWithRecovery(
                phrase: fallbackTts.phrase,
                language: fallbackTts.language,
                pauseAfterSec: fallbackTts.pauseAfterSec,
                targetVol: effectivePlayerVolume,
                expectedEpoch: expectedEpoch,
                allowRetry: true
            )
            return
        }

        await playNextInQueue(needsBluetoothWakeLeadIn: false, expectedEpoch: expectedEpoch)
    }

    /// Bug #110 + #123 + Gapless Continuity: Pre-synthesizes/pre-stitches the next queued OR deferred
    /// follow-up utterance (Custom `.svoice` sequence, VOICEVOX `.vvm`, OR System TTS) while the current
    /// audio plays, eliminating dead pauses between consecutive prompts!
    private func prefetchNextQueueItemIfNeeded(expectedEpoch: UInt64) {
        purgeExpiredPendingFollowUps()
        let nextItem: SHQueuedAudioItem? = promptQueue.first
            ?? pendingSafetyFollowUp?.items.first
            ?? pendingNavFollowUp?.items.first
        guard let nextItem else { return }
        switch nextItem {
        case .customClipSequence(let segments):
            let level = voiceBoostLevel
            prefetchTask?.cancel()
            prefetchTask = Task(priority: .utility) { @MainActor [weak self] in
                guard let self, !Task.isCancelled, self.playbackEpoch == expectedEpoch, !self.isSynthesizingAudio else { return }
                _ = await self.resolveStitchedCustomClipsWav(segments: segments, level: level)
            }
        case .speech(let nextPhrase, _, let mode):
            switch mode {
            case .systemTtsOnly(let nextLang):
                prefetchTask?.cancel()
                prefetchTask = Task(priority: .utility) { @MainActor [weak self] in
                    guard let self, !Task.isCancelled, self.playbackEpoch == expectedEpoch, !self.isSynthesizingAudio else { return }
                    _ = await self.synthesizeBoostedSpeechWav(phrase: nextPhrase, language: nextLang)
                }
            case .voicevoxOnly, .auto:
                guard isVoicevoxSpeechActive else {
                    if case .auto(let fallback?) = mode, !fallback.isEmpty {
                        let lang = voiceLanguage
                        prefetchTask?.cancel()
                        prefetchTask = Task(priority: .utility) { @MainActor [weak self] in
                            guard let self, !Task.isCancelled, self.playbackEpoch == expectedEpoch, !self.isSynthesizingAudio else { return }
                            _ = await self.synthesizeBoostedSpeechWav(phrase: fallback, language: lang)
                        }
                    }
                    return
                }
                let boost = voiceLoudnessBoost
                prefetchTask?.cancel()
                prefetchTask = Task(priority: .utility) { @MainActor [weak self] in
                    guard let self, !Task.isCancelled, self.playbackEpoch == expectedEpoch, !self.isSynthesizingAudio else { return }
                    _ = await self.voicevox.synthesizeLoudnessBoostedWav(
                        phrase: nextPhrase,
                        highBoost: boost,
                        applyTone: false,
                        isBackgroundPrefetch: true
                    )
                }
            }
        }
    }

    private func prefetchNextVoicevoxClauseIfNeeded(expectedEpoch: UInt64) {
        prefetchNextQueueItemIfNeeded(expectedEpoch: expectedEpoch)
    }

    private static var customClipBoostCacheDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("CustomPackBoostCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Stitches one or more consecutive custom `.svoice` clips into a single gapless Dual-Mono Stereo WAV
    /// with adaptive silence trimming and crisp micro-pauses, eliminating inter-clip CoreAudio startup stalls!
    private func resolveStitchedCustomClipsWav(
        segments: [SHCustomClipSegment],
        level: SHVoiceBoostLevel,
        communicationCalibrated: Bool = false
    ) async -> (data: Data, note: String)? {
        guard !segments.isEmpty else { return nil }
        if segments.count == 1, let only = segments.first {
            if communicationCalibrated {
                return await resolveBoostedCustomClipWav(url: only.url, level: .off, communicationCalibrated: true)
            }
            if level != .off {
                return await resolveBoostedCustomClipWav(url: only.url, level: level, communicationCalibrated: false)
            }
            return await resolveLosslessStereoRawClipWav(url: only.url)
        }

        var keyParts = ["v6_stitch|\(level.rawValue)|\(communicationCalibrated ? "comm" : "norm")"]
        for seg in segments {
            let attrs = try? FileManager.default.attributesOfItem(atPath: seg.url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = Int64(((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0).rounded())
            let pauseMs = Int((seg.pauseAfterSec * 1000.0).rounded())
            keyParts.append("\(seg.url.path)|\(size)|\(mtime)|\(pauseMs)")
        }
        let stitchKey = keyParts.joined(separator: ";")
        if let mem = boostedCustomClipCache[stitchKey] {
            return (mem, "語音包無縫串接（快取，\(segments.count) 段）")
        }

        var clipWavs: [(wav: Data, pauseAfterSec: Double)] = []
        clipWavs.reserveCapacity(segments.count)
        for seg in segments {
            let single: (data: Data, note: String)?
            if communicationCalibrated {
                single = await resolveBoostedCustomClipWav(url: seg.url, level: .off, communicationCalibrated: true)
            } else if level != .off {
                single = await resolveBoostedCustomClipWav(url: seg.url, level: level)
            } else {
                single = await resolveLosslessStereoRawClipWav(url: seg.url)
            }
            if let wav = single?.data {
                clipWavs.append((wav, seg.pauseAfterSec))
            }
        }
        guard !clipWavs.isEmpty else { return nil }
        if clipWavs.count == 1 {
            return (clipWavs[0].wav, "語音包單段播放")
        }

        let clipsToStitch = clipWavs
        let stitched: Data? = await Task.detached(priority: .userInitiated) {
            Self.stitchStereoPcm16Wavs(clipsToStitch)
        }.value

        guard let stitched else {
            return (clipWavs[0].wav, "語音包串接回退")
        }
        if boostedCustomClipCache.count >= 180 {
            boostedCustomClipCache.removeAll(keepingCapacity: true)
        }
        boostedCustomClipCache[stitchKey] = stitched
        return (stitched, "語音包無縫串接（\(clipWavs.count) 段，零斷句延遲）")
    }

    /// Concatenates multiple 16-bit Dual-Mono Stereo RIFF WAV buffers into one continuous WAV buffer,
    /// linearly resampling if sample rates differ and inserting exact requested micro-pauses.
    nonisolated private static func stitchStereoPcm16Wavs(_ items: [(wav: Data, pauseAfterSec: Double)]) -> Data? {
        struct DecodedWav {
            let sampleRate: Int
            let frames: [Int16] // interleaved L, R
            let pauseAfterSec: Double
        }
        var decoded: [DecodedWav] = []
        decoded.reserveCapacity(items.count)

        for item in items {
            let wav = item.wav
            guard wav.count > 44,
                  String(data: wav.prefix(4), encoding: .ascii) == "RIFF" else { continue }
            var offset = 12
            var channels = 2
            var sr = 24_000
            var bits = 16
            var dataRange: Range<Int>?
            while offset + 8 <= wav.count {
                let cid = String(data: wav[offset..<(offset + 4)], encoding: .ascii) ?? ""
                let sz = Int(wav[offset + 4]) |
                         (Int(wav[offset + 5]) << 8) |
                         (Int(wav[offset + 6]) << 16) |
                         (Int(wav[offset + 7]) << 24)
                let bodyStart = offset + 8
                let bodyEnd = min(wav.count, bodyStart + max(0, sz))
                if cid == "fmt " && bodyEnd - bodyStart >= 16 {
                    channels = Int(wav[bodyStart + 2]) | (Int(wav[bodyStart + 3]) << 8)
                    sr = Int(wav[bodyStart + 4]) |
                         (Int(wav[bodyStart + 5]) << 8) |
                         (Int(wav[bodyStart + 6]) << 16) |
                         (Int(wav[bodyStart + 7]) << 24)
                    bits = Int(wav[bodyStart + 14]) | (Int(wav[bodyStart + 15]) << 8)
                } else if cid == "data" {
                    dataRange = bodyStart..<bodyEnd
                    break
                }
                offset = bodyStart + max(0, sz) + (sz & 1)
            }
            guard let range = dataRange, bits == 16, channels >= 1, sr >= 8_000 else { continue }
            let frameStride = channels * 2
            let frameCount = (range.upperBound - range.lowerBound) / frameStride
            guard frameCount > 0 else { continue }
            var stereo = [Int16](repeating: 0, count: frameCount * 2)
            wav.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                let ptr = base.advanced(by: range.lowerBound).assumingMemoryBound(to: UInt8.self)
                for i in 0..<frameCount {
                    let b0 = UInt16(ptr[i * frameStride])
                    let b1 = UInt16(ptr[i * frameStride + 1])
                    let left = Int16(bitPattern: b0 | (b1 << 8))
                    let right: Int16
                    if channels >= 2 {
                        let r0 = UInt16(ptr[i * frameStride + 2])
                        let r1 = UInt16(ptr[i * frameStride + 3])
                        right = Int16(bitPattern: r0 | (r1 << 8))
                    } else {
                        right = left
                    }
                    stereo[i * 2] = left
                    stereo[i * 2 + 1] = right
                }
            }
            decoded.append(DecodedWav(sampleRate: sr, frames: stereo, pauseAfterSec: item.pauseAfterSec))
        }
        guard let first = decoded.first else { return nil }
        let targetSR = first.sampleRate
        var merged: [Int16] = []
        merged.reserveCapacity(decoded.reduce(0) { $0 + $1.frames.count } + targetSR / 2)

        for (idx, seg) in decoded.enumerated() {
            if seg.sampleRate == targetSR {
                merged.append(contentsOf: seg.frames)
            } else {
                let srcFrames = seg.frames.count / 2
                let ratio = Double(seg.sampleRate) / Double(targetSR)
                let dstFrames = max(1, Int((Double(srcFrames) / ratio).rounded()))
                for j in 0..<dstFrames {
                    let srcPos = Double(j) * ratio
                    let i0 = min(srcFrames - 1, Int(srcPos))
                    let i1 = min(srcFrames - 1, i0 + 1)
                    let frac = Float(srcPos - Double(i0))
                    let l = Float(seg.frames[i0 * 2]) * (1 - frac) + Float(seg.frames[i1 * 2]) * frac
                    let r = Float(seg.frames[i0 * 2 + 1]) * (1 - frac) + Float(seg.frames[i1 * 2 + 1]) * frac
                    merged.append(Int16(max(-32767.0, min(32767.0, l.rounded()))))
                    merged.append(Int16(max(-32767.0, min(32767.0, r.rounded()))))
                }
            }
            if idx < decoded.count - 1 && seg.pauseAfterSec > 0.001 {
                let pauseFrames = Int(Double(targetSR) * seg.pauseAfterSec)
                if pauseFrames > 0 {
                    merged.append(contentsOf: repeatElement(Int16(0), count: pauseFrames * 2))
                }
            }
        }

        let totalFrames = merged.count / 2
        guard totalFrames > 0 else { return nil }
        let srU32 = UInt32(targetSR)
        let bytesPerFrame: UInt16 = 4
        let dataBytes = UInt32(totalFrames) * UInt32(bytesPerFrame)
        let riffSize = 36 + dataBytes

        var header = Data(capacity: 44 + Int(dataBytes))
        header.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: riffSize.littleEndian) { header.append(contentsOf: $0) }
        header.append("WAVEfmt ".data(using: .ascii)!)
        withUnsafeBytes(of: UInt32(16).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(2).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: srU32.littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: (srU32 * 4).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: bytesPerFrame.littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { header.append(contentsOf: $0) }
        header.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataBytes.littleEndian) { header.append(contentsOf: $0) }
        merged.withUnsafeBufferPointer { buf in
            header.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: Int(dataBytes)
            ))
        }
        return header
    }

    /// Returns a cached loudness-boosted (or `-16 dBFS` communication-calibrated) 16-bit dual-mono stereo WAV for any custom clip.
    private func resolveBoostedCustomClipWav(
        url: URL,
        level: SHVoiceBoostLevel,
        communicationCalibrated: Bool = false
    ) async -> (data: Data, note: String)? {
        guard level != .off || communicationCalibrated else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = Int64(((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0).rounded())
        let modeTag = communicationCalibrated ? "comm16" : "\(level.rawValue)"
        let cacheKey = "v6|\(modeTag)|\(url.path)|\(size)|\(mtime)"
        if let mem = boostedCustomClipCache[cacheKey] {
            return (mem, communicationCalibrated ? "語音包通話等響度 (-16 dBFS，快取)" : "語音包雙聲道增幅（快取命中，\(level == .ultra ? "超強" : "標準")）")
        }
        let cacheDir = Self.customClipBoostCacheDir
        let result: (data: Data, note: String)? = await Task.detached(priority: .userInitiated) {
            let digest = SHA256.hash(data: Data(cacheKey.utf8))
            let hex = digest.compactMap { String(format: "%02x", $0) }.joined()
            let diskURL = cacheDir.appendingPathComponent("\(hex).wav")
            if let cached = try? Data(contentsOf: diskURL), cached.count > 64 {
                return (cached, communicationCalibrated ? "語音包通話等響度 (-16 dBFS，磁碟快取)" : "語音包雙聲道增幅（磁碟快取，\(level == .ultra ? "超強" : "標準")）")
            }
            guard let boosted = Self.decodeAndBoostAudioFile(url: url, level: level, communicationCalibrated: communicationCalibrated) else {
                return nil
            }
            try? boosted.data.write(to: diskURL, options: .atomic)
            return boosted
        }.value

        if let result {
            if boostedCustomClipCache.count >= 180 {
                boostedCustomClipCache.removeAll(keepingCapacity: true)
            }
            boostedCustomClipCache[cacheKey] = result.data
        }
        return result
    }

    /// Req #107 (v1.0.57) + Gapless Trim: In `原音` (`.off`) mode, trims leading/trailing dead silence
    /// cleanly (zero compression/EQ, 100% original timbre) and outputs 2-channel Dual-Mono Stereo WAV
    /// so custom clips never have long recording pauses or CoreAudio's -3 dB mono pan-law drop!
    private func resolveLosslessStereoRawClipWav(url: URL) async -> (data: Data, note: String)? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = Int64(((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0).rounded())
        let cacheKey = "v5_raw_stereo|\(url.path)|\(size)|\(mtime)"
        if let mem = boostedCustomClipCache[cacheKey] {
            return (mem, "原音雙聲道（無損，快取命中）")
        }
        let cacheDir = Self.customClipBoostCacheDir
        let result: (data: Data, note: String)? = await Task.detached(priority: .userInitiated) {
            let digest = SHA256.hash(data: Data(cacheKey.utf8))
            let hex = digest.compactMap { String(format: "%02x", $0) }.joined()
            let diskURL = cacheDir.appendingPathComponent("\(hex).wav")
            if let cached = try? Data(contentsOf: diskURL), cached.count > 64 {
                return (cached, "原音雙聲道（無損，磁碟快取）")
            }
            guard let wav = Self.decodeRawClipToStereoWav(url: url) else {
                return nil
            }
            try? wav.write(to: diskURL, options: .atomic)
            return (wav, "原音無損雙聲道（已裁切前後靜音）")
        }.value

        if let result {
            if boostedCustomClipCache.count >= 180 {
                boostedCustomClipCache.removeAll(keepingCapacity: true)
            }
            boostedCustomClipCache[cacheKey] = result.data
        }
        return result
    }

    /// Decodes ANY iOS-supported audio file (WAV, MP3, M4A, AAC, CAF) via `AVAudioFile` with an `AVAssetReader`
    /// Linear-PCM fallback for unusual compressed containers, then applies broadcast speech DRC + Presence EQ +
    /// Dual-Mono Stereo loudness maximization!
    nonisolated private static func decodeAndBoostAudioFile(
        url: URL,
        level: SHVoiceBoostLevel,
        communicationCalibrated: Bool = false
    ) -> (data: Data, note: String)? {
        if let (mono, sampleRate) = decodeMonoFloatSamplesViaAVAudioFile(url: url)
            ?? decodeMonoFloatSamplesViaAssetReader(url: url) {
            let encoded = encodeLoudnessBoostedWavWithMetrics(
                samples: mono,
                sampleRate: sampleRate,
                boostLevel: communicationCalibrated ? .off : level,
                communicationCalibrated: communicationCalibrated
            )
            let liftDb = encoded.outputDb - encoded.inputDb
            let note = String(
                format: communicationCalibrated
                    ? "通話／HFP 等響度校準：%.1f → %.1f dBFS (%+.1f dB)"
                    : "語音包雙聲道增幅：%.1f → %.1f dBFS (%+.1f dB)",
                encoded.inputDb,
                encoded.outputDb,
                liftDb
            )
            return (encoded.data, note)
        }
        return nil
    }

    nonisolated private static func decodeMonoFloatSamplesViaAVAudioFile(url: URL) -> ([Float], Double)? {
        guard let inFile = try? AVAudioFile(forReading: url) else { return nil }
        let format = inFile.processingFormat
        let chCount = Int(format.channelCount)
        let sampleRate = format.sampleRate
        guard chCount >= 1, sampleRate >= 8_000 else { return nil }

        let maxFrames = Int(sampleRate * 60.0) // 60s safety cap per navigation clip
        let chunkFrames: AVAudioFrameCount = 8_192
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            return nil
        }

        let estimated = max(0, min(maxFrames, Int(inFile.length)))
        var mono: [Float] = []
        mono.reserveCapacity(estimated)
        let invCh = 1.0 / Float(chCount)

        while mono.count < maxFrames {
            pcmBuffer.frameLength = 0
            do {
                try inFile.read(into: pcmBuffer, frameCount: chunkFrames)
            } catch {
                break
            }
            let readCount = Int(pcmBuffer.frameLength)
            if readCount <= 0 { break }
            guard let chData = pcmBuffer.floatChannelData else { break }

            if chCount == 1 {
                let ptr = chData[0]
                for i in 0..<readCount { mono.append(ptr[i]) }
            } else {
                let baseIdx = mono.count
                mono.append(contentsOf: repeatElement(Float(0), count: readCount))
                for c in 0..<chCount {
                    let ptr = chData[c]
                    for i in 0..<readCount { mono[baseIdx + i] += ptr[i] * invCh }
                }
            }
            if readCount < Int(chunkFrames) { break }
        }

        guard mono.count > 64 else { return nil }
        return (mono, sampleRate)
    }

    nonisolated private static func decodeMonoFloatSamplesViaAssetReader(url: URL) -> ([Float], Double)? {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }
        let targetSR: Double = 24_000
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: targetSR,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        let maxFrames = Int(targetSR * 60.0)
        var mono: [Float] = []
        while reader.status == .reading, mono.count < maxFrames, let sampleBuffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var lengthAtOffset = 0
            var totalLength = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, let ptr = dataPointer, totalLength >= 4 else { continue }
            let count = min(totalLength / 4, maxFrames - mono.count)
            ptr.withMemoryRebound(to: Float.self, capacity: count) { fptr in
                for i in 0..<count { mono.append(fptr[i]) }
            }
        }
        guard mono.count > 64 else { return nil }
        return (mono, targetSR)
    }

    /// Bug #100 + Req #74/#75 (v1.0.32–v1.0.33): Prefers the highest-quality installed voice for the active `voiceLanguage`
    /// (Enhanced/Premium `ja-JP`, `en-US`, or `zh-TW`).
    private static func bestVoice(for language: SHVoiceLanguage) -> AVSpeechSynthesisVoice? {
        let targetPrefix = language.bcp47Code.lowercased()
        let exact = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix(targetPrefix)
        }
        if let best = exact.max(by: { $0.quality.rawValue < $1.quality.rawValue }) {
            return best
        }
        let langRoot: String = {
            switch language {
            case .english: return "en"
            case .japanese: return "ja"
            case .traditionalChinese: return "zh"
            }
        }()
        let broad = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix(langRoot)
        }
        if let best = broad.max(by: { $0.quality.rawValue < $1.quality.rawValue }) {
            return best
        }
        return AVSpeechSynthesisVoice(language: language.bcp47Code)
    }

    /// Bug #100 (v1.0.31) + Fast Completion Fix: Renders `AVSpeechUtterance` offscreen via Apple's documented
    /// `write(_:toBufferCallback:)` with a real `AVSpeechSynthesizerDelegate` + 180ms idle-buffer completion guard
    /// (eliminating the 1.5s iOS 18+ stall when EOF `frameLength == 0` is omitted) and in-memory WAV caching!
    private func synthesizeBoostedSpeechWav(
        phrase: String,
        language: SHVoiceLanguage,
        boostLevelOverride: SHVoiceBoostLevel? = nil,
        communicationCalibrated: Bool = false
    ) async -> Data? {
        let level = communicationCalibrated ? .off : (boostLevelOverride ?? voiceBoostLevel)
        let ttsCacheKey = "\(language.rawValue)|\(level.rawValue)|\(communicationCalibrated ? "comm" : "norm")|\(phrase)"
        if let cached = synthesizedTtsWavCache[ttsCacheKey] {
            return cached
        }

        let utterance = AVSpeechUtterance(string: phrase)
        utterance.voice = Self.bestVoice(for: language)
        utterance.rate = voiceLoudnessBoost ? 0.51 : 0.52
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0

        let pcmResult: (samples: [Float], sampleRate: Double)? = await withCheckedContinuation { continuation in
            let localSynth = AVSpeechSynthesizer()
            let box = SHTtsBufferCaptureBox(continuation: continuation, synth: localSynth)

            // Hard safety ceiling (1.5s) ONLY if the voice asset completely stalls before delivering buffers
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.5) {
                box.finishWithCollected()
            }

            localSynth.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                let count = Int(pcm.frameLength)
                if count == 0 {
                    box.finishWithCollected()
                    return
                }
                let sr = pcm.format.sampleRate
                var chunk = [Float]()
                chunk.reserveCapacity(count)
                if let fData = pcm.floatChannelData?[0] {
                    for i in 0..<count { chunk.append(fData[i]) }
                } else if let i16Data = pcm.int16ChannelData?[0] {
                    let inv: Float = 1.0 / 32768.0
                    for i in 0..<count { chunk.append(Float(i16Data[i]) * inv) }
                } else if let i32Data = pcm.int32ChannelData?[0] {
                    let inv: Float = 1.0 / 2147483648.0
                    for i in 0..<count { chunk.append(Float(i32Data[i]) * inv) }
                }
                if !chunk.isEmpty {
                    box.appendSamples(chunk, sampleRate: sr)
                }
            }
        }

        guard let (rawSamples, sr) = pcmResult, rawSamples.count > 128 else {
            return nil
        }
        let encoded = Self.encodeLoudnessBoostedWav(
            samples: rawSamples,
            sampleRate: sr,
            boostLevel: level,
            communicationCalibrated: communicationCalibrated
        )
        if synthesizedTtsWavCache.count >= 120 {
            synthesizedTtsWavCache.removeAll(keepingCapacity: true)
        }
        synthesizedTtsWavCache[ttsCacheKey] = encoded
        return encoded
    }

    /// Req #77 & Bug #123: Parses a 16-bit mono/stereo PCM RIFF WAVE buffer (such as VOICEVOX Core output)
    /// and applies the same broadcast RMS loudness lift + smooth `tanh` soft-clipping limiter.
    nonisolated public static func boostWavLoudness(
        wavData: Data,
        highBoost: Bool,
        communicationCalibrated: Bool = false
    ) -> Data {
        let level: SHVoiceBoostLevel = communicationCalibrated ? .off : (highBoost ? .ultra : .standard)
        guard wavData.count > 44,
              String(data: wavData.prefix(4), encoding: .ascii) == "RIFF" else {
            return wavData
        }
        var offset = 12
        var sampleRate: Double = 24_000.0
        var channels: Int = 1
        var bitsPerSample: Int = 16
        var pcmRange: Range<Int>?

        while offset + 8 <= wavData.count {
            let chunkID = String(data: wavData[offset..<(offset + 4)], encoding: .ascii) ?? ""
            let size = Int(wavData[offset + 4]) |
                       (Int(wavData[offset + 5]) << 8) |
                       (Int(wavData[offset + 6]) << 16) |
                       (Int(wavData[offset + 7]) << 24)
            let bodyStart = offset + 8
            let bodyEnd = min(wavData.count, bodyStart + max(0, size))
            if chunkID == "fmt " && bodyEnd - bodyStart >= 16 {
                channels = Int(wavData[bodyStart + 2]) | (Int(wavData[bodyStart + 3]) << 8)
                let sr = UInt32(wavData[bodyStart + 4]) |
                         (UInt32(wavData[bodyStart + 5]) << 8) |
                         (UInt32(wavData[bodyStart + 6]) << 16) |
                         (UInt32(wavData[bodyStart + 7]) << 24)
                if sr >= 8_000 { sampleRate = Double(sr) }
                bitsPerSample = Int(wavData[bodyStart + 14]) | (Int(wavData[bodyStart + 15]) << 8)
            } else if chunkID == "data" {
                pcmRange = bodyStart..<bodyEnd
                break
            }
            offset = bodyStart + max(0, size) + (size & 1)
        }

        guard let range = pcmRange, bitsPerSample == 16, channels >= 1 else {
            return wavData
        }
        let frameStride = channels * 2
        let frameCount = (range.upperBound - range.lowerBound) / frameStride
        guard frameCount > 64 else { return wavData }

        var samples = [Float]()
        samples.reserveCapacity(frameCount)
        let inv: Float = 1.0 / 32768.0
        wavData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            let ptr = base.advanced(by: range.lowerBound).assumingMemoryBound(to: UInt8.self)
            for i in 0..<frameCount {
                let b0 = UInt16(ptr[i * frameStride])
                let b1 = UInt16(ptr[i * frameStride + 1])
                let s16 = Int16(bitPattern: b0 | (b1 << 8))
                samples.append(Float(s16) * inv)
            }
        }
        return encodeLoudnessBoostedWav(
            samples: samples,
            sampleRate: sampleRate,
            boostLevel: level,
            communicationCalibrated: communicationCalibrated
        )
    }

    nonisolated private static func encodeLoudnessBoostedWav(
        samples rawSamples: [Float],
        sampleRate: Double,
        boostLevel: SHVoiceBoostLevel,
        communicationCalibrated: Bool = false
    ) -> Data {
        encodeLoudnessBoostedWavWithMetrics(
            samples: rawSamples,
            sampleRate: sampleRate,
            boostLevel: boostLevel,
            communicationCalibrated: communicationCalibrated
        ).data
    }

    /// Bug #124 (v1.0.52) + Req #5 (v3.2.0): Broadcast Speech Loudness Maximizer + Communication Equal-Loudness (`-16 dBFS` RMS):
    /// 1. Leading/trailing dead-silence trim (12ms lead / 20ms tail)
    /// 2. 120 Hz High-Pass Filter (clears DC offset & sub-bass rumble)
    /// 3. Vocal Presence Peaking EQ (skipped when `communicationCalibrated == true`)
    /// 4. Speech Envelope Compressor (skipped when `communicationCalibrated == true`)
    /// 5. RMS Target (`communicationCalibrated` = `-16 dBFS` RMS / `.off` = `-12.5 dBFS` / `.standard` = `-8.8 dBFS` / `.ultra` = `-5.7 dBFS`)
    /// 6. Dual-Mono Stereo (`2 channels`, L = R)
    nonisolated private static func encodeLoudnessBoostedWavWithMetrics(
        samples rawSamples: [Float],
        sampleRate: Double,
        boostLevel: SHVoiceBoostLevel,
        communicationCalibrated: Bool = false
    ) -> (data: Data, inputDb: Double, outputDb: Double) {
        let sr = max(8_000.0, sampleRate)
        // 1. Adaptive leading/trailing dead-silence trim (`12ms` lead-in, `20ms` tail, click-free ramps)
        let trimmed = trimLeadingTrailingSilence(samples: rawSamples, sampleRate: sr)

        let n = trimmed.count
        // Measure original active RMS for telemetry
        var inSumSq: Double = 0.0
        var inActiveCount = 0
        for s in trimmed {
            let a = Double(Swift.abs(s))
            if a > 0.003 {
                inSumSq += a * a
                inActiveCount += 1
            }
        }
        let inRms = inActiveCount > 0 ? sqrt(inSumSq / Double(inActiveCount)) : 0.05
        let inputDb = 20.0 * log10(max(1e-5, inRms))

        // 2. DC removal + 120 Hz 1st-order High-Pass Filter
        let rc = 1.0 / (2.0 * Double.pi * 120.0)
        let dt = 1.0 / sr
        let hpAlpha = Float(rc / (rc + dt))
        var work = [Float](repeating: 0, count: n)
        var prevX: Float = 0
        var prevY: Float = 0
        var idx = 0
        for x in trimmed {
            let y = hpAlpha * (prevY + x - prevX)
            prevX = x
            prevY = y
            work[idx] = y
            idx += 1
        }

        // 3. Vocal Presence Peaking EQ (+4.5 dB @ 2.6 kHz for `.ultra`, +2.5 dB for `.standard`; bypassed on comm channels)
        let eqGainDb: Double = communicationCalibrated ? 0.0 : ((boostLevel == .ultra) ? 4.5 : (boostLevel == .standard ? 2.5 : 0.0))
        if eqGainDb > 0.1 && sr >= 12_000 {
            let f0 = min(2_600.0, sr * 0.35)
            let A = pow(10.0, eqGainDb / 40.0)
            let w0 = 2.0 * Double.pi * f0 / sr
            let sinW = sin(w0)
            let cosW = cos(w0)
            let alpha = sinW / (2.0 * 0.85)
            let a0 = 1.0 + alpha / A
            let b0 = Float((1.0 + alpha * A) / a0)
            let b1 = Float((-2.0 * cosW) / a0)
            let b2 = Float((1.0 - alpha * A) / a0)
            let a1 = Float((-2.0 * cosW) / a0)
            let a2 = Float((1.0 - alpha / A) / a0)
            var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
            for i in 0..<n {
                let x = work[i]
                let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x2 = x1; x1 = x
                y2 = y1; y1 = y
                work[i] = y
            }
        }

        // 4. Pre-level RMS to 0.35 & apply Fast 4:1 Speech Dynamic Range Compressor (lifts soft anime/whisper syllables!)
        var preSumSq: Double = 0.0
        var preActive = 0
        for s in work {
            let a = Double(Swift.abs(s))
            if a > 0.003 {
                preSumSq += a * a
                preActive += 1
            }
        }
        let preRms = preActive > 0 ? sqrt(preSumSq / Double(preActive)) : 0.06
        let preTarget = communicationCalibrated ? SHVoiceLoudnessPolicy.communicationTargetRMS : 0.35
        let preGain = communicationCalibrated
            ? Float(min(2.2, max(0.25, preTarget / max(0.015, preRms))))
            : Float(min(28.0, max(1.0, preTarget / max(0.008, preRms))))
        for i in 0..<n {
            work[i] *= preGain
        }

        if !communicationCalibrated && boostLevel != .off {
            let atk = Float(exp(-1.0 / (sr * 0.004)))
            let rel = Float(exp(-1.0 / (sr * 0.060)))
            let thresh: Float = (boostLevel == .ultra) ? 0.24 : 0.32
            let compExp: Float = (boostLevel == .ultra) ? (1.0 / 4.0 - 1.0) : (1.0 / 2.8 - 1.0)
            var env: Float = 0
            for i in 0..<n {
                let ax = Swift.abs(work[i])
                env = (ax > env) ? (atk * env + (1.0 - atk) * ax) : (rel * env + (1.0 - rel) * ax)
                if env > thresh {
                    let over = env / thresh
                    work[i] *= powf(over, compExp)
                }
            }
        }

        // 5. Final loudness maximization + warm tanh brickwall soft-limiter
        var postSumSq: Double = 0.0
        var postActive = 0
        for s in work {
            let a = Double(Swift.abs(s))
            if a > 0.008 {
                postSumSq += a * a
                postActive += 1
            }
        }
        let postRms = postActive > 0 ? sqrt(postSumSq / Double(postActive)) : 0.15
        let targetRMS: Double
        let maxPostGain: Double
        let limiterDrive: Float
        let limiterCeiling: Float
        if communicationCalibrated {
            targetRMS = SHVoiceLoudnessPolicy.communicationTargetRMS // ~ -16.0 dBFS RMS (equal-loudness for HFP/Call/Receiver)
            maxPostGain = 1.6
            limiterDrive = 1.0
            limiterCeiling = 0.72
        } else {
            switch boostLevel {
            case .ultra:
                targetRMS = 0.62       // ~ -5.7 dBFS RMS after tanh (+8~10 dB louder than Spotify -14 LUFS!)
                maxPostGain = 8.0
                limiterDrive = 1.18
                limiterCeiling = 0.992
            case .standard:
                targetRMS = 0.40       // ~ -8.8 dBFS RMS
                maxPostGain = 5.0
                limiterDrive = 1.06
                limiterCeiling = 0.97
            case .off:
                targetRMS = 0.24       // ~ -12.5 dBFS RMS
                maxPostGain = 2.5
                limiterDrive = 1.0
                limiterCeiling = 0.95
            }
        }
        let postGain = communicationCalibrated
            ? Float(min(maxPostGain, max(0.25, targetRMS / max(0.02, postRms))))
            : Float(min(maxPostGain, max(1.0, targetRMS / max(0.02, postRms))))

        // 6. Encode 2-channel Dual-Mono Stereo (L = R) 16-bit PCM WAV so CoreAudio avoids -3 dB mono pan-law drop!
        let srU32 = UInt32(max(8_000, Int(sr.rounded())))
        let channels: UInt16 = 2
        let bytesPerFrame: UInt16 = channels * 2 // 4 bytes per stereo frame
        let dataBytes = UInt32(n) * UInt32(bytesPerFrame)
        let riffSize = 36 + dataBytes

        var header = Data(capacity: 44 + Int(dataBytes))
        header.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: riffSize.littleEndian) { header.append(contentsOf: $0) }
        header.append("WAVEfmt ".data(using: .ascii)!)
        withUnsafeBytes(of: UInt32(16).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) } // PCM
        withUnsafeBytes(of: channels.littleEndian) { header.append(contentsOf: $0) } // Dual-Mono Stereo (2 ch)
        withUnsafeBytes(of: srU32.littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: (srU32 * UInt32(bytesPerFrame)).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: bytesPerFrame.littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { header.append(contentsOf: $0) }
        header.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataBytes.littleEndian) { header.append(contentsOf: $0) }

        var pcm = [Int16](repeating: 0, count: n * 2)
        var outSumSq: Double = 0.0
        for i in 0..<n {
            let driven = work[i] * postGain
            let limited = tanh(driven * limiterDrive) * limiterCeiling
            outSumSq += Double(limited * limited)
            let sample16 = Int16(max(-32767.0, min(32767.0, (limited * 32767.0).rounded())))
            pcm[i * 2] = sample16
            pcm[i * 2 + 1] = sample16
        }
        let outRms = n > 0 ? sqrt(outSumSq / Double(n)) : 0.0
        let outputDb = 20.0 * log10(max(1e-5, outRms))

        pcm.withUnsafeBufferPointer { buf in
            header.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: Int(dataBytes)
            ))
        }
        return (header, inputDb, outputDb)
    }

    /// Req #108 (v1.0.59) — ShioriTM `KWSynchronizedAudioPlayer.play` (`0x1005b9244`) `duration + 1.0s` timeout guard:
    /// Guarantees a dropped `audioPlayerDidFinishPlaying` callback never wedges the queue or leaves audio ducked forever.
    private func armActivePlayerWatchdog(for player: AVAudioPlayer, expectedEpoch: UInt64) {
        activePlayerWatchdogTask?.cancel()
        let watchedID = ObjectIdentifier(player)
        let timeoutSec = max(0.5, player.duration) + 1.0
        activePlayerWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSec * 1_000_000_000))
            guard let self, !Task.isCancelled,
                  self.playbackEpoch == expectedEpoch,
                  let cur = self.activePlayer,
                  ObjectIdentifier(cur) == watchedID else { return }
            cur.delegate = nil
            cur.stop()
            self.activePlayer = nil
            self.currentSpeechPauseAfterSec = 0.0
            if self.isPlayingQueue && !self.isMuted {
                await self.playNextInQueue(needsBluetoothWakeLeadIn: false, expectedEpoch: expectedEpoch)
            } else {
                self.isPlayingQueue = false
                self.activePriority = nil
                self.activeIsSafetyAlert = false
                self.activeIsProtected = false
                self.activeIsPostManeuverSegmentEntry = false
                self.deactivateAudioSessionImmediatelyIfIdle()
            }
        }
    }

    private func armChimeWatchdog(for player: AVAudioPlayer) {
        chimeWatchdogTask?.cancel()
        let watchedID = ObjectIdentifier(player)
        let timeoutSec = max(0.3, player.duration) + 1.0
        chimeWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSec * 1_000_000_000))
            guard let self, !Task.isCancelled,
                  let cur = self.chimePlayer,
                  ObjectIdentifier(cur) == watchedID else { return }
            cur.delegate = nil
            cur.stop()
            self.chimePlayer = nil
            self.deactivateAudioSessionImmediatelyIfIdle()
        }
    }

    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedPlayerID = ObjectIdentifier(player)
        Task { @MainActor in
            await self.handleAudioPlayerCompleted(finishedPlayerID: finishedPlayerID)
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let failedPlayerID = ObjectIdentifier(player)
        Task { @MainActor in
            await self.handleAudioPlayerCompleted(finishedPlayerID: failedPlayerID)
        }
    }

    private func handleAudioPlayerCompleted(finishedPlayerID: ObjectIdentifier) async {
        if chimePlayer.map({ ObjectIdentifier($0) }) == finishedPlayerID {
            chimeWatchdogTask?.cancel()
            chimeWatchdogTask = nil
            chimePlayer = nil
            deactivateAudioSessionImmediatelyIfIdle()
            return
        }
        guard activePlayer.map({ ObjectIdentifier($0) }) == finishedPlayerID else {
            return
        }
        activePlayerWatchdogTask?.cancel()
        activePlayerWatchdogTask = nil
        activePlayer = nil
        guard !isMuted else {
            abortIdleQueueAndDeactivate(expectedEpoch: playbackEpoch)
            return
        }
        let pauseSec = currentSpeechPauseAfterSec
        currentSpeechPauseAfterSec = 0.0
        let expectedEpoch = playbackEpoch
        if pauseSec > 0.01 && isPlayingQueue && !promptQueue.isEmpty {
            try? await Task.sleep(nanoseconds: UInt64(pauseSec * 1_000_000_000))
            guard expectedEpoch == playbackEpoch else { return }
            guard !isMuted else {
                abortIdleQueueAndDeactivate(expectedEpoch: expectedEpoch)
                return
            }
        }
        if isPlayingQueue {
            await playNextInQueue(needsBluetoothWakeLeadIn: false, expectedEpoch: expectedEpoch)
        } else {
            deactivateAudioSessionImmediatelyIfIdle()
        }
    }

    /// Bug #91 (v1.0.26): Two-stage TTS watchdog — if iOS fails to fire `didStart` within 2.0s, immediately
    /// recreates `AVSpeechSynthesizer` and RETRIES the exact same phrase once (so alerts like "進入區間測速" are never lost!).
    private func speakPhraseWithRecovery(
        phrase: String,
        language: SHVoiceLanguage,
        pauseAfterSec: Double,
        targetVol: Float,
        expectedEpoch: UInt64,
        allowRetry: Bool
    ) {
        guard expectedEpoch == playbackEpoch else { return }
        let utterance = AVSpeechUtterance(string: phrase)
        utterance.voice = Self.bestVoice(for: language)
        utterance.rate = voiceLoudnessBoost ? 0.50 : 0.52
        utterance.pitchMultiplier = 1.0
        utterance.volume = targetVol
        utterance.postUtteranceDelay = pauseAfterSec
        currentItemStartedAt = Date().timeIntervalSince1970
        currentItemEstimatedDuration = max(0.7, Double(phrase.count) * 0.21 + pauseAfterSec)
        let uid = ObjectIdentifier(utterance)
        activeUtteranceID = uid
        activeUtteranceDidStart = false

        utteranceWatchdogTask?.cancel()
        let maxWaitSec = max(4.5, Double(phrase.count) * 0.42 + pauseAfterSec + 3.0)
        utteranceWatchdogTask = Task { @MainActor [weak self] in
            // Stage 1: Fast start-stall check (2.0s)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled,
                  self.playbackEpoch == expectedEpoch,
                  self.activeUtteranceID == uid else { return }
            if !self.activeUtteranceDidStart {
                self.activeUtteranceID = nil
                self.recreateSpeechSynthesizer()
                if allowRetry {
                    self.speakPhraseWithRecovery(
                        phrase: phrase,
                        language: language,
                        pauseAfterSec: pauseAfterSec,
                        targetVol: targetVol,
                        expectedEpoch: expectedEpoch,
                        allowRetry: false
                    )
                } else {
                    await self.playNextInQueue(needsBluetoothWakeLeadIn: false, expectedEpoch: expectedEpoch)
                }
                return
            }
            // Stage 2: Full completion watchdog if didFinish never arrives
            let remainingSec = max(2.5, maxWaitSec - 2.0)
            try? await Task.sleep(nanoseconds: UInt64(remainingSec * 1_000_000_000))
            guard !Task.isCancelled,
                  self.playbackEpoch == expectedEpoch,
                  self.activeUtteranceID == uid else { return }
            self.activeUtteranceID = nil
            self.activeUtteranceDidStart = false
            self.recreateSpeechSynthesizer()
            await self.playNextInQueue(needsBluetoothWakeLeadIn: false, expectedEpoch: expectedEpoch)
        }
        speechSynthesizer.speak(utterance)
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let startedID = ObjectIdentifier(utterance)
        Task { @MainActor in
            if self.activeUtteranceID == startedID {
                self.activeUtteranceDidStart = true
            }
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finishedID = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.activeUtteranceID == finishedID else { return }
            self.activeUtteranceID = nil
            self.utteranceWatchdogTask?.cancel()
            self.utteranceWatchdogTask = nil
            guard !self.isMuted else {
                self.isPlayingQueue = false
                self.activePriority = nil
                self.activeIsSafetyAlert = false
                self.activeIsProtected = false
                self.activeIsPostManeuverSegmentEntry = false
                self.deactivateAudioSessionImmediatelyIfIdle()
                return
            }
            await self.playNextInQueue(needsBluetoothWakeLeadIn: false, expectedEpoch: self.playbackEpoch)
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let cancelledID = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.activeUtteranceID == cancelledID else { return }
            self.activeUtteranceID = nil
            self.utteranceWatchdogTask?.cancel()
            self.utteranceWatchdogTask = nil
            if self.isMuted {
                self.abortIdleQueueAndDeactivate(expectedEpoch: self.playbackEpoch)
            } else if !self.promptQueue.isEmpty {
                await self.playNextInQueue(needsBluetoothWakeLeadIn: false, expectedEpoch: self.playbackEpoch)
            } else if !self.speechSynthesizer.isSpeaking {
                self.isPlayingQueue = false
                self.activePriority = nil
                self.activeIsSafetyAlert = false
                self.activeIsProtected = false
                self.activeIsPostManeuverSegmentEntry = false
                self.deactivateAudioSessionImmediatelyIfIdle()
            }
        }
    }

    private var isAudioEngineIdleForDeactivation: Bool {
        !isPlayingQueue
            && !isSynthesizingAudio
            && !isPlayingLeadInSilence
            && !isOverspeedAlarmActive
            && promptQueue.isEmpty
            && leadInPlayer == nil
            && chimePlayer == nil
            && overspeedAlarmPlayer == nil
            && !(volumeTestLoopPlayer?.isPlaying == true)
            && volumeTestPrepTask == nil
            && activePlayer == nil
            && !speechSynthesizer.isSpeaking
    }

    private func resetAudioSessionCategoryToIdlePlayback() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        sessionNeedsHardwareReset = false
    }

    /// T-20270101-16: Route-change triggered idle release. Only acts when Shiori itself (explicitly or implicitly)
    /// holds the session, and never touches a Voice Studio microphone recording session
    /// (`.playAndRecord` + non-`.voiceChat`, configured directly by `VoicePackStudioView`).
    private func releaseIdleSessionAfterRouteChangeIfNeeded() {
        guard isAudioSessionActive || sessionMayBeImplicitlyActive else { return }
        let session = AVAudioSession.sharedInstance()
        if session.category == .playAndRecord && session.mode != .voiceChat {
            return
        }
        deactivateAudioSessionImmediatelyIfIdle()
    }

    /// Req #108 (v1.0.59) + Bluetooth Volume-Button Fix:
    /// 1. Resolves category/mode/options freshly from live Bluetooth/CarPlay route, background media playback,
    ///    CallKit call state, navigation state & settings.
    /// 2. Always keeps non-CarPlay Bluetooth & background music sessions on `.playback` + `.default` so iOS
    ///    hardware volume buttons always adjust real A2DP media volume instead of VoicePrompt/HFP channels!
    /// 3. Cancels any pending deactivation retry immediately before activating.
    /// 4. Resets category back to idle `.playback` + `.default` + `[.mixWithOthers]` if activation fails.
    @discardableResult
    private func activateAudioSession(allowDuckOthers: Bool = true) -> Bool {
        sessionDeactivateRetryTask?.cancel()
        sessionDeactivateRetryTask = nil
        sessionDeactivateRetryAttempt = 0
        // T-20270101-16: Every caller starts an `AVAudioPlayer` / synthesizer right after this call even when
        // activation fails, and `play()` implicitly activates the shared session. Mark it so idle release
        // ALWAYS issues `setActive(false, .notifyOthersOnDeactivation)` and hands the volume keys back.
        sessionMayBeImplicitlyActive = true
        latchMediaPlayingSnapshotIfNeeded()
        let session = AVAudioSession.sharedInstance()
        let outputPorts = session.currentRoute.outputs.map(\.portType)
        let isBT = SHAudioSessionPolicy.isBluetoothAudioConnected(portTypes: outputPorts)
        let isCarPlay = SHAudioSessionPolicy.isCarPlayAudioConnected(portTypes: outputPorts)
        let hasCall = currentHasPhoneCall()
        let supportsVoicePrompt = session.availableModes.contains(.voicePrompt)
        // T-20270101-16: The HFP (`.playAndRecord`/`.voiceChat`) and `.voicePrompt` branches must never ignore
        // music that is playing RIGHT NOW (the latch alone can be stale for long-lived sessions).
        let otherMediaPlaying = currentMediaPlayingSnapshot() || liveOtherMediaPlaying()

        let cfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: allowDuckOthers,
            duckOtherApps: duckOtherAppsDuringSpeech,
            interruptSpokenAudio: interruptSpokenAudioDuringSpeech,
            promptPlayAsPhoneCallOnBluetooth: promptPlayAsPhoneCallOnBluetooth,
            useMediaSessionForPrompts: useMediaSessionForPrompts,
            useMediaSessionOnlyOnFreeDrive: useMediaSessionOnlyOnFreeDrive,
            isNavigatingOrSimulating: isNavigatingOrSimulating,
            hasPhoneCall: hasCall,
            isBluetoothConnected: isBT,
            isCarPlayConnected: isCarPlay,
            supportsVoicePrompt: supportsVoicePrompt,
            isOtherMediaPlaying: otherMediaPlaying
        )
        lastSessionDecisionNote = Self.describeSessionDecision(
            cfg: cfg,
            outputPorts: outputPorts,
            otherMediaPlaying: otherMediaPlaying,
            hasCall: hasCall
        )

        do {
            try session.setCategory(cfg.category, mode: cfg.mode, options: cfg.options)
            sessionNeedsHardwareReset = (cfg.category != .playback || cfg.mode != .default || cfg.options != [.mixWithOthers])
        } catch {
            do {
                try session.setCategory(.playback, mode: .default, options: cfg.options)
                sessionNeedsHardwareReset = (cfg.options != [.mixWithOthers])
            } catch {
                isAudioSessionActive = false
                capturedMediaActiveForSession = nil
                resetAudioSessionCategoryToIdlePlayback()
                return false
            }
        }
        do {
            try session.setActive(true)
            isAudioSessionActive = true
            onAudioFocusStateChanged?(true)
            return true
        } catch {
            isAudioSessionActive = false
            capturedMediaActiveForSession = nil
            resetAudioSessionCategoryToIdlePlayback()
            return false
        }
    }

    /// Req #108 (v1.0.59) + Guaranteed Release Fix:
    /// Deactivates immediately with `.notifyOthersOnDeactivation`, resets category back to idle
    /// `.playback`/`.default`/`[.mixWithOthers]`, and retries with bounded backoff if CoreAudio
    /// temporarily returns `AVAudioSessionErrorCodeIsBusy` (`560030580`) while I/O drains.
    private func deactivateAudioSessionImmediatelyIfIdle(allowRetry: Bool = true) {
        guard isAudioEngineIdleForDeactivation else {
            return
        }
        guard isAudioSessionActive || sessionNeedsHardwareReset || sessionMayBeImplicitlyActive else {
            sessionDeactivateRetryTask?.cancel()
            sessionDeactivateRetryTask = nil
            sessionDeactivateRetryAttempt = 0
            return
        }
        if !isAudioSessionActive && !sessionMayBeImplicitlyActive && sessionNeedsHardwareReset {
            resetAudioSessionCategoryToIdlePlayback()
            return
        }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            sessionDeactivateRetryTask?.cancel()
            sessionDeactivateRetryTask = nil
            sessionDeactivateRetryAttempt = 0
            isAudioSessionActive = false
            sessionMayBeImplicitlyActive = false
            capturedMediaActiveForSession = nil
            resetAudioSessionCategoryToIdlePlayback()
            onAudioFocusStateChanged?(false)
        } catch let err as NSError {
            // `560030580` (`!act` / `AVAudioSessionErrorCodeIsBusy`): CoreAudio I/O may still be draining.
            // T-20270101-16: The old 4-step budget (~1.85 s) could give up for good while a Bluetooth route was
            // still draining, leaving Shiori's session (and the hardware volume buttons) held until the next
            // prompt. Keep retrying with a bounded ~27 s tail; the retry no longer dies on a playbackEpoch bump
            // (e.g. `cancelStaleNavigationPrompt()`), because the idle guard alone is the correct condition.
            let delaysMs: [UInt64] = [100, 250, 500, 1000, 2000, 3000, 5000, 5000, 5000, 5000]
            if allowRetry && sessionDeactivateRetryAttempt < delaysMs.count {
                let delayMs = delaysMs[min(sessionDeactivateRetryAttempt, delaysMs.count - 1)]
                sessionDeactivateRetryAttempt += 1
                sessionDeactivateRetryTask?.cancel()
                sessionDeactivateRetryTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                    guard let self, !Task.isCancelled,
                          self.isAudioEngineIdleForDeactivation else { return }
                    self.deactivateAudioSessionImmediatelyIfIdle(allowRetry: true)
                }
            } else if err.code != 560030580 {
                sessionDeactivateRetryTask?.cancel()
                sessionDeactivateRetryTask = nil
                sessionDeactivateRetryAttempt = 0
                isAudioSessionActive = false
                sessionMayBeImplicitlyActive = false
                capturedMediaActiveForSession = nil
                resetAudioSessionCategoryToIdlePlayback()
                onAudioFocusStateChanged?(false)
            } else {
                // Retry budget exhausted while CoreAudio remained busy; reset counter so the next idle
                // transition, route change or teardown retries cleanly instead of giving up permanently.
                sessionDeactivateRetryTask = nil
                sessionDeactivateRetryAttempt = 0
            }
        }
    }

    /// T-20270101-16: Compact, user-screenshot-friendly record of the last session decision, surfaced through
    /// `lastAudioDiagnosticsSummary` (shown while "持續播放語音以調整音量" is on) for in-car verification.
    private static func describeSessionDecision(
        cfg: SHAudioSessionConfig,
        outputPorts: [AVAudioSession.Port],
        otherMediaPlaying: Bool,
        hasCall: Bool
    ) -> String {
        let cat = cfg.category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
        let mode = cfg.mode.rawValue.replacingOccurrences(of: "AVAudioSessionMode", with: "")
        var opts: [String] = []
        if cfg.options.contains(.mixWithOthers) { opts.append("mix") }
        if cfg.options.contains(.duckOthers) { opts.append("duck") }
        if cfg.options.contains(.interruptSpokenAudioAndMixWithOthers) { opts.append("interruptSpoken") }
        if cfg.options.contains(.allowBluetooth) { opts.append("HFP") }
        if cfg.options.contains(.allowBluetoothA2DP) { opts.append("A2DP") }
        if cfg.options.contains(.defaultToSpeaker) { opts.append("speaker") }
        let ports = outputPorts.isEmpty
            ? "-"
            : outputPorts.map { $0.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "") }.joined(separator: ",")
        let optStr = opts.isEmpty ? "-" : opts.joined(separator: ",")
        return "最近播報 \(cat)/\(mode) [\(optStr)]｜媒體播放中=\(otherMediaPlaying ? "是" : "否")｜通話=\(hasCall ? "是" : "否")｜路由=\(ports)"
    }

    /// DEF-08 Fix: Synthesizes a 16kHz 16-bit mono RIFF WAVE buffer with `-65 dBFS` imperceptible
    /// comfort-noise dither (`±12` LSB alternating samples) instead of pure digital zeros (`0x0000`),
    /// guaranteeing Qualcomm/CSR helmet Bluetooth intercom DSP gates wake up before the voice prompt starts!
    private static func makeSilentWavData(milliseconds: Int) -> Data {
        let sampleRate: UInt32 = 16_000
        let numSamples = max(160, Int(sampleRate) * milliseconds / 1000)
        let dataBytes = UInt32(numSamples * 2)
        let riffSize = 36 + dataBytes

        var header = Data(capacity: 44 + Int(dataBytes))
        header.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: riffSize.littleEndian) { header.append(contentsOf: $0) }
        header.append("WAVEfmt ".data(using: .ascii)!)
        withUnsafeBytes(of: UInt32(16).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) } // PCM
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) } // Mono
        withUnsafeBytes(of: sampleRate.littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: (sampleRate * 2).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(2).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { header.append(contentsOf: $0) }
        header.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataBytes.littleEndian) { header.append(contentsOf: $0) }

        var pcm = [Int16](repeating: 0, count: numSamples)
        for i in 0..<numSamples {
            pcm[i] = (i & 1 == 0) ? Int16(12) : Int16(-12) // ~ -68 dBFS wake-up tone
        }
        pcm.withUnsafeBufferPointer { buf in
            header.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: Int(dataBytes)
            ))
        }
        return header
    }

    private static let cachedCameraPassedChimeWav: Data = makeCameraPassedChimeWav()
    private static let cachedOverspeedBeepLoopWav: Data = makeOverspeedBeepLoopWav()
    private static let cachedReferenceLoudnessTestWav: Data = makeReferenceLoudnessTestWav()

    /// Bug #124 (v1.0.52): Clean 0.65s dual-mono stereo `-3 dBFS` two-tone reference chime (880Hz + 1318.5Hz)
    /// at full digital ceiling for instant Bluetooth/hardware volume comparison against Spotify/YouTube.
    private static func makeReferenceLoudnessTestWav() -> Data {
        let sampleRate = 44_100
        let tone1 = Int(Double(sampleRate) * 0.25)
        let gap = Int(Double(sampleRate) * 0.08)
        let tone2 = Int(Double(sampleRate) * 0.32)
        let totalFrames = tone1 + gap + tone2
        let channels: UInt16 = 2
        let bytesPerFrame: UInt16 = 4
        let dataBytes = UInt32(totalFrames) * UInt32(bytesPerFrame)
        let riffSize = 36 + dataBytes

        var header = Data(capacity: 44 + Int(dataBytes))
        header.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: riffSize.littleEndian) { header.append(contentsOf: $0) }
        header.append("WAVEfmt ".data(using: .ascii)!)
        withUnsafeBytes(of: UInt32(16).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: channels.littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate * Int(bytesPerFrame)).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: bytesPerFrame.littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { header.append(contentsOf: $0) }
        header.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataBytes.littleEndian) { header.append(contentsOf: $0) }

        var pcm = [Int16](repeating: 0, count: totalFrames * 2)
        let amp = 31_500.0 // ~ -0.3 dBFS peak (-3.3 dBFS RMS) stereo tone
        for i in 0..<tone1 {
            let t = Double(i) / Double(sampleRate)
            let fadeIn = min(1.0, Double(i) / 400.0)
            let fadeOut = min(1.0, Double(tone1 - 1 - i) / 400.0)
            let s = Int16((amp * min(fadeIn, fadeOut) * sin(2.0 * Double.pi * 880.0 * t)).rounded())
            pcm[i * 2] = s
            pcm[i * 2 + 1] = s
        }
        let t2Start = tone1 + gap
        for i in 0..<tone2 {
            let t = Double(i) / Double(sampleRate)
            let fadeIn = min(1.0, Double(i) / 400.0)
            let fadeOut = min(1.0, Double(tone2 - 1 - i) / 400.0)
            let s = Int16((amp * min(fadeIn, fadeOut) * sin(2.0 * Double.pi * 1318.5 * t)).rounded())
            pcm[(t2Start + i) * 2] = s
            pcm[(t2Start + i) * 2 + 1] = s
        }
        pcm.withUnsafeBufferPointer { buf in
            header.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: Int(dataBytes)
            ))
        }
        return header
    }

    /// Req #52 (v1.0.24): Synthesizes a clean, unmistakable radar-style double-chirp continuous overspeed
    /// alarm WAV (~0.68s loop: 1320Hz 75ms -> 45ms gap -> 1760Hz 75ms -> 485ms pause) with smooth sine envelopes.
    private static func makeOverspeedBeepLoopWav() -> Data {
        let sampleRate = 22_050
        let pulse1 = Int(Double(sampleRate) * 0.075)
        let gap = Int(Double(sampleRate) * 0.045)
        let pulse2 = Int(Double(sampleRate) * 0.075)
        let rest = Int(Double(sampleRate) * 0.485)
        let totalSamples = pulse1 + gap + pulse2 + rest
        let dataBytes = UInt32(totalSamples * 2)
        let riffSize = 36 + dataBytes

        var header = Data(capacity: 44 + Int(dataBytes))
        header.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: riffSize.littleEndian) { header.append(contentsOf: $0) }
        header.append("WAVEfmt ".data(using: .ascii)!)
        withUnsafeBytes(of: UInt32(16).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate * 2).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(2).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { header.append(contentsOf: $0) }
        header.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataBytes.littleEndian) { header.append(contentsOf: $0) }

        var pcm = [Int16](repeating: 0, count: totalSamples)
        let amp = 13_500.0
        for i in 0..<pulse1 {
            let t = Double(i) / Double(sampleRate)
            let env = sin(Double.pi * Double(i) / Double(pulse1))
            pcm[i] = Int16((amp * env * sin(2.0 * Double.pi * 1320.0 * t)).rounded())
        }
        let p2Start = pulse1 + gap
        for i in 0..<pulse2 {
            let t = Double(i) / Double(sampleRate)
            let env = sin(Double.pi * Double(i) / Double(pulse2))
            pcm[p2Start + i] = Int16((amp * env * sin(2.0 * Double.pi * 1760.0 * t)).rounded())
        }
        pcm.withUnsafeBufferPointer { buf in
            header.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: Int(dataBytes)
            ))
        }
        return header
    }

    private static func makeCameraPassedChimeWav() -> Data {
        let sampleRate = 22_050
        let tone1Count = Int(Double(sampleRate) * 0.085)
        let gapCount = Int(Double(sampleRate) * 0.020)
        let tone2Count = Int(Double(sampleRate) * 0.135)
        let totalSamples = tone1Count + gapCount + tone2Count
        let dataBytes = UInt32(totalSamples * 2)
        let riffSize = 36 + dataBytes

        var header = Data(capacity: 44 + Int(dataBytes))
        header.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: riffSize.littleEndian) { header.append(contentsOf: $0) }
        header.append("WAVEfmt ".data(using: .ascii)!)
        withUnsafeBytes(of: UInt32(16).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate * 2).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(2).littleEndian) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { header.append(contentsOf: $0) }
        header.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataBytes.littleEndian) { header.append(contentsOf: $0) }

        var pcm = [Int16](repeating: 0, count: totalSamples)
        let amp = 9500.0
        for i in 0..<tone1Count {
            let t = Double(i) / Double(sampleRate)
            let env = sin(Double.pi * Double(i) / Double(tone1Count))
            pcm[i] = Int16((amp * env * sin(2.0 * Double.pi * 880.0 * t)).rounded())
        }
        let tone2Start = tone1Count + gapCount
        for i in 0..<tone2Count {
            let t = Double(i) / Double(sampleRate)
            let env = sin(Double.pi * Double(i) / Double(tone2Count))
            pcm[tone2Start + i] = Int16((amp * env * sin(2.0 * Double.pi * 1318.5 * t)).rounded())
        }
        pcm.withUnsafeBufferPointer { buf in
            header.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: Int(dataBytes)
            ))
        }
        return header
    }
}

#if canImport(CallKit)
extension AudioPromptManager: CXCallObserverDelegate {
    nonisolated public func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let activeNow = callObserver.calls.contains { !$0.hasEnded }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let wasActive = self.hasActivePhoneCall
            self.hasActivePhoneCall = activeNow
            if activeNow && !wasActive {
                // Req #5 (v3.2.0) + v3.4.3: ALWAYS kill continuous overspeed beep the instant a call connects!
                self.setContinuousOverspeedAlarm(active: false)
                let isCallMuted = self.phoneCallVoiceVolume <= SHVoiceLoudnessPolicy.phoneCallMuteThreshold
                if isCallMuted {
                    self.interruptCurrentPlaybackOnly()
                    self.stopContinuousVolumeTest()
                    self.deactivateAudioSessionImmediatelyIfIdle()
                } else {
                    // Immediately duck any already-playing `.ultra`/`.standard` audio down to safe call level
                    // so mid-sentence clips never blast into the user's ear when CallKit takes over!
                    self.applyLiveVolumeToActivePlayers(forceExtraCallClamp: true)
                    if self.speechSynthesizer.isSpeaking {
                        self.interruptCurrentPlaybackOnly()
                        self.deactivateAudioSessionImmediatelyIfIdle()
                    }
                }
                let callPct = Int((self.phoneCallVoiceVolume * 100.0).rounded())
                let callLabel = isCallMuted ? "靜音" : "音量 \(callPct)%"
                self.refreshAudioDiagnostics(note: "偵測到通話中（\(callLabel)）")
            } else if !activeNow && wasActive {
                self.applyLiveVolumeToActivePlayers(forceExtraCallClamp: false)
                self.refreshAudioDiagnostics(note: "通話已結束，恢復一般導航音量")
            }
        }
    }
}
#endif
