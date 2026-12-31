import Foundation
import CryptoKit
import Observation
import ShioriMapCoreSwift

/// `SHVoicevoxBridge` protects all native `voicevox_core` C API calls with an internal `std::mutex`.
extension SHVoicevoxBridge: @unchecked Sendable {}

// MARK: - VOICEVOX `.vvm` Metadata Models

public struct SHVoicevoxStyle: Identifiable, Codable, Sendable, Hashable {
    public let id: UInt32
    public let name: String
    public let type: String?

    public var isTalkStyle: Bool {
        guard let t = type?.lowercased(), !t.isEmpty else { return true }
        // Bug #102 (v1.0.37): VOICEVOX Core 0.17.1 VVM v2 (`0.vvm` etc.) uses `"type": "streaming_talk"`!
        // Accept both legacy `"talk"` and v2 `"streaming_talk"` while still filtering out singing-only styles.
        return t == "talk" || t == "streaming_talk" || t.contains("talk")
    }
}

public struct SHVoicevoxStyleChoice: Identifiable, Hashable, Sendable {
    public let packFileName: String
    public let character: SHVoicevoxCharacter
    public let style: SHVoicevoxStyle

    public var id: String { "\(packFileName)|\(style.id)" }
    public var displayName: String { "\(character.name)（\(style.name)）" }
}

public struct SHVoicevoxCharacter: Identifiable, Codable, Sendable, Hashable {
    public let name: String
    public let speakerUUID: String
    public let styles: [SHVoicevoxStyle]
    public let version: String?

    public var id: String { speakerUUID }

    public var talkStyles: [SHVoicevoxStyle] {
        styles.filter(\.isTalkStyle)
    }

    enum CodingKeys: String, CodingKey {
        case name
        case speakerUUID = "speaker_uuid"
        case styles
        case version
    }
}

public struct SHVoicevoxVvmPack: Identifiable, Sendable, Hashable {
    public let fileName: String
    public let fileURL: URL
    public let fileSizeBytes: Int64
    public let modelIdHex: String
    public let characters: [SHVoicevoxCharacter]

    public var id: String { fileName }

    public var characterSummary: String {
        let names = characters.filter { !$0.talkStyles.isEmpty }.map(\.name)
        return names.isEmpty ? fileName : names.joined(separator: "・")
    }

    public var sizeLabel: String {
        String(format: "%.1f MB", Double(fileSizeBytes) / (1024.0 * 1024.0))
    }
}

public struct SHVoicevoxOfficialCatalogEntry: Identifiable, Sendable {
    public let fileName: String
    public let zhTitle: String
    public let enTitle: String
    public let jaTitle: String
    public let sizeHint: String
    public let downloadURL: URL

    public var id: String { fileName }
}

/// Req #89 (v1.0.45): Dedicated per-character VOICEVOX script pack — architecturally parallel to `.svoice` audio packs.
/// Keeps every VOICEVOX character's lines (e.g. `ずんだもん` 「〜なのだ！」 vs `四国めたん` neutral Japanese)
/// 100% isolated from System TTS (`customTtsTextsByLanguage`) so switching back to System TTS NEVER leaks character phrasing!
public struct SHVoicevoxCharacterScriptPack: Codable, Sendable, Equatable {
    public var characterKey: String
    public var useZundamonTone: Bool
    /// Per-slot user-edited Japanese script overrides for THIS VOICEVOX character only (`[slotID: customScript]`).
    public var slotScripts: [String: String] = [:]

    public init(characterKey: String, useZundamonTone: Bool, slotScripts: [String: String] = [:]) {
        self.characterKey = characterKey
        self.useZundamonTone = useZundamonTone
        self.slotScripts = slotScripts
    }
}

// MARK: - Native On-Device VOICEVOX `.vvm` Engine Manager (Req #77, v1.0.34)

/// Manages native on-device VOICEVOX Core (`voicevox_core.xcframework` + `voicevox_onnxruntime.xcframework`)
/// with dynamic `.vvm` file loading, automatic character/style discovery, persistent SHA-256 WAV caching,
/// 1-tap official `.vvm` downloading (e.g. `0.vvm` ずんだもん), and optional Zundamon 「〜なのだ！」 tone!
@MainActor
@Observable
public final class VoicevoxEngineManager {
    public private(set) var installedPacks: [SHVoicevoxVvmPack] = []
    public private(set) var isEngineInitialized: Bool = false
    public private(set) var loadedModelIdHexes: Set<String> = []
    public private(set) var isDownloadingPack: String?
    public private(set) var downloadProgress: Double = 0.0
    public private(set) var isPrecaching: Bool = false
    public private(set) var precacheCompletedCount: Int = 0
    public private(set) var precacheTotalCount: Int = 0
    public private(set) var statusMessage: String?
    public private(set) var lastErrorMessage: String?

    public var activeVvmFileName: String? {
        didSet { UserDefaults.standard.set(activeVvmFileName, forKey: "shiori.voicevox.activeVvm") }
    }
    /// Selected VOICEVOX talk style ID (e.g. `3` = ずんだもん ノーマル). `nil` = use system TTS instead.
    public var activeStyleID: UInt32? {
        didSet {
            if let sid = activeStyleID {
                UserDefaults.standard.set(Int(sid), forKey: "shiori.voicevox.activeStyleID")
            } else {
                UserDefaults.standard.removeObject(forKey: "shiori.voicevox.activeStyleID")
            }
        }
    }
    public var activeCharacterName: String {
        didSet { UserDefaults.standard.set(activeCharacterName, forKey: "shiori.voicevox.activeCharacterName") }
    }
    public var activeStyleName: String {
        didSet { UserDefaults.standard.set(activeStyleName, forKey: "shiori.voicevox.activeStyleName") }
    }
    /// Req #89 (v1.0.45): Isolated per-character script packs (`[characterName: SHVoicevoxCharacterScriptPack]`),
    /// persisted in UserDefaults (`"shiori.voicevox.characterScriptPacks.v2"`) AND mirrored to `Documents/VoicevoxScripts/`.
    public private(set) var characterScriptPacks: [String: SHVoicevoxCharacterScriptPack] = [:]

    /// Automatically converts standard Japanese navigation phrases to 「〜なのだ！」 when speaking as ずんだもん!
    /// Synced with the currently active VOICEVOX character's script pack so other characters stay neutral Japanese.
    public var zundamonToneEnabled: Bool {
        didSet {
            UserDefaults.standard.set(zundamonToneEnabled, forKey: "shiori.voicevox.zundamonTone")
            let key = activeCharacterKey
            if !key.isEmpty {
                var pack = characterScriptPacks[key] ?? SHVoicevoxCharacterScriptPack(
                    characterKey: key,
                    useZundamonTone: zundamonToneEnabled
                )
                if pack.useZundamonTone != zundamonToneEnabled {
                    pack.useZundamonTone = zundamonToneEnabled
                    characterScriptPacks[key] = pack
                    persistCharacterScriptPacks(updatedKey: key)
                }
            }
        }
    }
    public var speechSpeedScale: Double {
        didSet { UserDefaults.standard.set(speechSpeedScale, forKey: "shiori.voicevox.speedScale") }
    }

    @ObservationIgnored private var activeLoadedModelIdHex: String?
    @ObservationIgnored private var loadedVvmFileName: String?
    @ObservationIgnored private var precacheTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var activeForegroundSynthCount: Int = 0
    /// Req #111 (v1.0.62): Invoked when user changes VOICEVOX character/style so `AudioPromptManager`
    /// saves the updated voice source into the currently active audio output device's profile!
    @ObservationIgnored public var onSelectionChanged: (@MainActor () -> Void)?

    public var isRuntimeAvailable: Bool {
        SHVoicevoxBridge.isRuntimeAvailable
    }

    public var coreVersion: String {
        SHVoicevoxBridge.coreVersionString
    }

    public var isActive: Bool {
        activeStyleID != nil && activeVvmFileName != nil
    }

    public var activeCreditText: String? {
        guard isActive, !activeCharacterName.isEmpty else { return nil }
        return "VOICEVOX:\(activeCharacterName)"
    }

    /// Req #80 (v1.0.37): Flattened list of all selectable talk styles across all installed `.vvm` packs
    /// for 1-tap switching directly from Voice Settings!
    public var selectableStyleChoices: [SHVoicevoxStyleChoice] {
        installedPacks.flatMap { pack in
            pack.characters.flatMap { char in
                char.talkStyles.map { style in
                    SHVoicevoxStyleChoice(packFileName: pack.fileName, character: char, style: style)
                }
            }
        }
    }

    public var activeSelectionKey: String {
        guard let file = activeVvmFileName, let sid = activeStyleID else { return "" }
        return "\(file)|\(sid)"
    }

    public func selectStyleByKey(_ key: String) {
        if key.isEmpty {
            deactivateVoicevox()
            return
        }
        for pack in installedPacks {
            for char in pack.characters {
                for style in char.talkStyles {
                    if "\(pack.fileName)|\(style.id)" == key {
                        selectStyle(pack: pack, character: char, style: style)
                        return
                    }
                }
            }
        }
    }

    /// Stored in `Documents/VoicevoxModels/` so users can ALSO drag & drop `.vvm` files directly via iOS Files App
    /// without bloating `.sbak` settings/favorites backups!
    public static var modelsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? BackupManager.userDataDirectory
        let dir = docs.appendingPathComponent("VoicevoxModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var wavCacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("VoicevoxWavCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Req #89 (v1.0.45): Per-character script pack manifests stored alongside `.vvm` packs (parallel to `VoicePacks/`).
    public static var scriptsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? BackupManager.userDataDirectory
        let dir = docs.appendingPathComponent("VoicevoxScripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let scriptPacksDefaultsKey = "shiori.voicevox.characterScriptPacks.v2"

    /// Canonical key identifying the currently active VOICEVOX character (e.g. `"ずんだもん"`).
    public var activeCharacterKey: String {
        activeCharacterName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// All VOICEVOX characters available to view/edit in the Voice Studio (installed `.vvm` characters + active + saved packs).
    public var availableCharacterKeys: [String] {
        var ordered: [String] = []
        var seen = Set<String>()
        func add(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            ordered.append(trimmed)
        }
        if !activeCharacterKey.isEmpty {
            add(activeCharacterKey)
        }
        for pack in installedPacks {
            for char in pack.characters where !char.talkStyles.isEmpty {
                add(char.name)
            }
        }
        for key in characterScriptPacks.keys.sorted() {
            add(key)
        }
        return ordered
    }

    private static func loadCharacterScriptPacks() -> [String: SHVoicevoxCharacterScriptPack] {
        var result: [String: SHVoicevoxCharacterScriptPack] = [:]
        // 1. Load from Documents/VoicevoxScripts/*.json (if present)
        let dir = scriptsDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension.lowercased() == "json" {
                if let data = try? Data(contentsOf: file),
                   let pack = try? JSONDecoder().decode(SHVoicevoxCharacterScriptPack.self, from: data),
                   !pack.characterKey.isEmpty {
                    result[pack.characterKey] = pack
                }
            }
        }
        // 2. Overlay from UserDefaults JSON string (backed up automatically in `.sbak`)
        if let jsonStr = UserDefaults.standard.string(forKey: scriptPacksDefaultsKey),
           let data = jsonStr.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: SHVoicevoxCharacterScriptPack].self, from: data) {
            for (k, v) in decoded {
                result[k] = v
            }
        }
        return result
    }

    private func persistCharacterScriptPacks(updatedKey: String? = nil) {
        if let data = try? JSONEncoder().encode(characterScriptPacks),
           let jsonStr = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(jsonStr, forKey: Self.scriptPacksDefaultsKey)
        }
        if let key = updatedKey, !key.isEmpty {
            let safeName = key.replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
            let fileURL = Self.scriptsDirectory.appendingPathComponent("\(safeName).json")
            if let pack = characterScriptPacks[key] {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let fileData = try? encoder.encode(pack) {
                    try? fileData.write(to: fileURL, options: .atomic)
                }
            } else {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    public func useZundamonTone(for characterKey: String) -> Bool {
        let key = characterKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pack = characterScriptPacks[key] {
            return pack.useZundamonTone
        }
        return key.contains("ずんだもん")
    }

    public func setUseZundamonTone(_ enabled: Bool, for characterKey: String) {
        let key = characterKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var pack = characterScriptPacks[key] ?? SHVoicevoxCharacterScriptPack(
            characterKey: key,
            useZundamonTone: enabled
        )
        pack.useZundamonTone = enabled
        characterScriptPacks[key] = pack
        persistCharacterScriptPacks(updatedKey: key)
        if key == activeCharacterKey && zundamonToneEnabled != enabled {
            zundamonToneEnabled = enabled
        }
    }

    /// Returns the user-edited custom script for `(characterKey, slotID)`, or `nil` when using the character's built-in script.
    public func customScript(for slotID: String, characterKey: String? = nil) -> String? {
        let key = (characterKey ?? activeCharacterKey).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty,
              let text = characterScriptPacks[key]?.slotScripts[slotID]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    /// Built-in default script for a specific VOICEVOX character (`ずんだもん` gets 「〜なのだ！」; others get clean neutral Japanese).
    public func defaultScript(for slotID: String, characterKey: String? = nil) -> String {
        let key = (characterKey ?? activeCharacterKey).trimmingCharacters(in: .whitespacesAndNewlines)
        let useTone = key.isEmpty ? zundamonToneEnabled : useZundamonTone(for: key)
        return SHVoiceSlotCatalog.voicevoxDefaultText(
            for: slotID,
            characterName: key,
            useZundamonTone: useTone
        )
    }

    /// Effective script that VOICEVOX will synthesize for `(characterKey, slotID)` (`customScript > characterDefaultScript > fallback`).
    public func effectiveScript(for slotID: String, characterKey: String? = nil, fallback: String? = nil) -> String {
        if let custom = customScript(for: slotID, characterKey: characterKey) {
            return custom
        }
        let builtIn = defaultScript(for: slotID, characterKey: characterKey)
        if !builtIn.isEmpty {
            return builtIn
        }
        if let fallback, !fallback.isEmpty {
            let key = (characterKey ?? activeCharacterKey).trimmingCharacters(in: .whitespacesAndNewlines)
            let useTone = key.isEmpty ? zundamonToneEnabled : useZundamonTone(for: key)
            return useTone ? SHVoiceSlotCatalog.applyZundamonTone(to: fallback) : fallback
        }
        return ""
    }

    public func setCustomScript(_ text: String?, for slotID: String, characterKey: String? = nil) {
        let key = (characterKey ?? activeCharacterKey).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let builtIn = defaultScript(for: slotID, characterKey: key).trimmingCharacters(in: .whitespacesAndNewlines)

        var pack = characterScriptPacks[key] ?? SHVoicevoxCharacterScriptPack(
            characterKey: key,
            useZundamonTone: useZundamonTone(for: key)
        )
        if trimmed.isEmpty || trimmed == builtIn {
            pack.slotScripts.removeValue(forKey: slotID)
        } else {
            pack.slotScripts[slotID] = trimmed
        }
        characterScriptPacks[key] = pack
        persistCharacterScriptPacks(updatedKey: key)
    }

    public func resetAllCustomScripts(for characterKey: String? = nil) {
        let key = (characterKey ?? activeCharacterKey).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if var pack = characterScriptPacks[key] {
            pack.slotScripts.removeAll()
            characterScriptPacks[key] = pack
            persistCharacterScriptPacks(updatedKey: key)
        }
    }

    public func customizedScriptCount(for characterKey: String? = nil) -> Int {
        let key = (characterKey ?? activeCharacterKey).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let scripts = characterScriptPacks[key]?.slotScripts else { return 0 }
        return SHVoiceSlotCatalog.allSlots.reduce(into: 0) { count, slot in
            if let s = scripts[slot.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                count += 1
            }
        }
    }

    public static var openJtalkDictionaryURL: URL? {
        if let bundled = Bundle.main.url(forResource: "open_jtalk_dic_utf_8-1.11", withExtension: nil),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent("sys.dic").path) {
            return bundled
        }
        let userFallback = BackupManager.userDataDirectory
            .appendingPathComponent("VoicevoxDict/open_jtalk_dic_utf_8-1.11", isDirectory: true)
        if FileManager.default.fileExists(atPath: userFallback.appendingPathComponent("sys.dic").path) {
            return userFallback
        }
        return nil
    }

    /// Official VOICEVOX 0.17.1 VVM packs ready for 1-tap in-app download (in addition to arbitrary user `.vvm` imports!).
    public static let officialCatalog: [SHVoicevoxOfficialCatalogEntry] = [
        SHVoicevoxOfficialCatalogEntry(
            fileName: "0.vvm",
            zhTitle: "0.vvm — ずんだもん・四國めたん・春日部つむぎ・雨晴はう",
            enTitle: "0.vvm — Zundamon, Shikoku Metan, Kasukabe Tsumugi, Amehare Hau",
            jaTitle: "0.vvm — ずんだもん・四国めたん・春日部つむぎ・雨晴はう",
            sizeHint: "56.6 MB",
            downloadURL: URL(string: "https://github.com/VOICEVOX/voicevox_vvm/releases/download/0.17.1/0.vvm")!
        ),
        SHVoicevoxOfficialCatalogEntry(
            fileName: "5.vvm",
            zhTitle: "5.vvm — ずんだもん／四國めたん（低語・悄悄話風格）",
            enTitle: "5.vvm — Zundamon / Metan (Whisper & Soft Styles)",
            jaTitle: "5.vvm — ずんだもん・四国めたん（ささやき・ヒソヒソ）",
            sizeHint: "54.9 MB",
            downloadURL: URL(string: "https://github.com/VOICEVOX/voicevox_vvm/releases/download/0.17.1/5.vvm")!
        ),
        SHVoicevoxOfficialCatalogEntry(
            fileName: "1.vvm",
            zhTitle: "1.vvm — 冥鳴ひまり・九州そら・もち子さん",
            enTitle: "1.vvm — Meimei Himari, Kyushu Sora, Mochiko-san",
            jaTitle: "1.vvm — 冥鳴ひまり・九州そら・もち子さん",
            sizeHint: "57.8 MB",
            downloadURL: URL(string: "https://github.com/VOICEVOX/voicevox_vvm/releases/download/0.17.1/1.vvm")!
        ),
        SHVoicevoxOfficialCatalogEntry(
            fileName: "2.vvm",
            zhTitle: "2.vvm — 劍崎雌雄・WhiteCUL・後鬼",
            enTitle: "2.vvm — Kenzaki Mesuo, WhiteCUL, Goki",
            jaTitle: "2.vvm — 剣崎雌雄・WhiteCUL・後鬼",
            sizeHint: "56.6 MB",
            downloadURL: URL(string: "https://github.com/VOICEVOX/voicevox_vvm/releases/download/0.17.1/2.vvm")!
        ),
        SHVoicevoxOfficialCatalogEntry(
            fileName: "14.vvm",
            zhTitle: "14.vvm — 櫻歌ミコ・小夜/SAYO",
            enTitle: "14.vvm — Ouka Miko, Sayo",
            jaTitle: "14.vvm — 櫻歌ミコ・小夜/SAYO",
            sizeHint: "63.2 MB",
            downloadURL: URL(string: "https://github.com/VOICEVOX/voicevox_vvm/releases/download/0.17.1/14.vvm")!
        )
    ]

    public init() {
        self.activeVvmFileName = UserDefaults.standard.string(forKey: "shiori.voicevox.activeVvm")
        if let savedStyle = UserDefaults.standard.object(forKey: "shiori.voicevox.activeStyleID") as? Int, savedStyle >= 0 {
            self.activeStyleID = UInt32(savedStyle)
        } else {
            self.activeStyleID = nil
        }
        let savedCharName = UserDefaults.standard.string(forKey: "shiori.voicevox.activeCharacterName") ?? ""
        self.activeCharacterName = savedCharName
        self.activeStyleName = UserDefaults.standard.string(forKey: "shiori.voicevox.activeStyleName") ?? ""
        let loadedPacks = Self.loadCharacterScriptPacks()
        self.characterScriptPacks = loadedPacks
        let charKey = savedCharName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !charKey.isEmpty, let pack = loadedPacks[charKey] {
            self.zundamonToneEnabled = pack.useZundamonTone
        } else if !charKey.isEmpty {
            self.zundamonToneEnabled = charKey.contains("ずんだもん")
        } else {
            self.zundamonToneEnabled = UserDefaults.standard.object(forKey: "shiori.voicevox.zundamonTone") as? Bool ?? true
        }
        let savedSpeed = UserDefaults.standard.object(forKey: "shiori.voicevox.speedScale") as? Double
        self.speechSpeedScale = (savedSpeed != nil) ? min(1.40, max(0.80, savedSpeed!)) : 1.08
        Task { await reloadInstalledPacks() }
    }

    public func reloadFromUserDefaults() {
        self.activeVvmFileName = UserDefaults.standard.string(forKey: "shiori.voicevox.activeVvm")
        if let savedStyle = UserDefaults.standard.object(forKey: "shiori.voicevox.activeStyleID") as? Int, savedStyle >= 0 {
            self.activeStyleID = UInt32(savedStyle)
        } else {
            self.activeStyleID = nil
        }
        let savedCharName = UserDefaults.standard.string(forKey: "shiori.voicevox.activeCharacterName") ?? ""
        self.activeCharacterName = savedCharName
        self.activeStyleName = UserDefaults.standard.string(forKey: "shiori.voicevox.activeStyleName") ?? ""
        let loadedPacks = Self.loadCharacterScriptPacks()
        self.characterScriptPacks = loadedPacks
        let charKey = savedCharName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !charKey.isEmpty, let pack = loadedPacks[charKey] {
            self.zundamonToneEnabled = pack.useZundamonTone
        } else if !charKey.isEmpty {
            self.zundamonToneEnabled = charKey.contains("ずんだもん")
        } else {
            self.zundamonToneEnabled = UserDefaults.standard.object(forKey: "shiori.voicevox.zundamonTone") as? Bool ?? true
        }
        let savedSpeed = UserDefaults.standard.object(forKey: "shiori.voicevox.speedScale") as? Double
        self.speechSpeedScale = (savedSpeed != nil) ? min(1.40, max(0.80, savedSpeed!)) : 1.08
        Task { await reloadInstalledPacks() }
    }

    // MARK: - Scan, Import, Download & Delete `.vvm` Packs

    public func reloadInstalledPacks(allowAutoSelect: Bool = false) async {
        let dir = Self.modelsDirectory
        let scanned: [SHVoicevoxVvmPack] = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }
            let vvmFiles = files
                .filter { $0.pathExtension.lowercased() == "vvm" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            var packs: [SHVoicevoxVvmPack] = []
            for fileURL in vvmFiles {
                let attrs = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
                let size = Int64(attrs?.fileSize ?? 0)
                var modelIdHex = ""
                var chars: [SHVoicevoxCharacter] = []

                if SHVoicevoxBridge.isRuntimeAvailable {
                    do {
                        let info = try SHVoicevoxBridge.shared().inspectVvm(atPath: fileURL.path)
                        modelIdHex = info["modelIdHex"] ?? ""
                        if let jsonStr = info["metasJson"],
                           let jsonData = jsonStr.data(using: .utf8) {
                            let decoded = try JSONDecoder().decode([SHVoicevoxCharacter].self, from: jsonData)
                            chars = decoded.filter { !$0.talkStyles.isEmpty }
                        }
                    } catch {
                        // Surface parse/load failure only if no characters decoded
                    }
                }

                packs.append(SHVoicevoxVvmPack(
                    fileName: fileURL.lastPathComponent,
                    fileURL: fileURL,
                    fileSizeBytes: size,
                    modelIdHex: modelIdHex,
                    characters: chars
                ))
            }
            return packs
        }.value

        installedPacks = scanned
        // Validate active selection still exists on disk
        if let activeName = activeVvmFileName, !scanned.contains(where: { $0.fileName == activeName }) {
            deactivateVoicevox(markUserDisabled: false)
        }
        // Bug #102 & #106: Only auto-activate a `.vvm` pack on reload when explicitly allowed (i.e. Japanese voice active)
        // and the user has not disabled VOICEVOX, so switching back to zh-TW / en-US never re-enables VOICEVOX!
        let userDisabled = UserDefaults.standard.bool(forKey: "shiori.voicevox.userDisabled")
        if allowAutoSelect, !userDisabled, activeStyleID == nil {
            if let preferredPack = scanned.first(where: { $0.characters.contains(where: { $0.name.contains("ずんだもん") }) })
                ?? scanned.first(where: { !$0.characters.isEmpty }) {
                autoSelectPreferredStyle(in: preferredPack)
            }
        } else if isActive {
            // Pre-warm already-active .vvm weights into RAM silently so first prompt speaks immediately
            Task { _ = await ensureEngineAndActiveModelLoaded() }
        }
    }

    public func importVvmFile(from incomingURL: URL) async {
        lastErrorMessage = nil
        statusMessage = nil
        let accessed = incomingURL.startAccessingSecurityScopedResource()
        defer { if accessed { incomingURL.stopAccessingSecurityScopedResource() } }

        let fileName = incomingURL.lastPathComponent
        guard fileName.lowercased().hasSuffix(".vvm") else {
            lastErrorMessage = "請選擇副檔名為 .vvm 的 VOICEVOX 模型檔。"
            return
        }
        let dstURL = Self.modelsDirectory.appendingPathComponent(fileName)
        do {
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                if fm.fileExists(atPath: dstURL.path) {
                    try fm.removeItem(at: dstURL)
                }
                try fm.copyItem(at: incomingURL, to: dstURL)
            }.value
            await reloadInstalledPacks()
            if let importedPack = installedPacks.first(where: { $0.fileName == fileName }) {
                autoSelectPreferredStyle(in: importedPack)
            }
            statusMessage = "已匯入 \(fileName)"
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        if isDownloadingPack != nil {
            isDownloadingPack = nil
            downloadProgress = 0.0
            statusMessage = nil
        }
    }

    public func downloadOfficialPack(_ entry: SHVoicevoxOfficialCatalogEntry) async {
        guard isDownloadingPack == nil else { return }
        downloadTask?.cancel()
        let task: Task<Void, Never> = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performDownloadOfficialPack(entry)
        }
        downloadTask = task
        await task.value
    }

    private func performDownloadOfficialPack(_ entry: SHVoicevoxOfficialCatalogEntry) async {
        isDownloadingPack = entry.fileName
        downloadProgress = 0.0
        lastErrorMessage = nil
        statusMessage = nil
        defer {
            if isDownloadingPack == entry.fileName {
                isDownloadingPack = nil
                downloadProgress = 0.0
            }
            downloadTask = nil
        }

        let dstURL = Self.modelsDirectory.appendingPathComponent(entry.fileName)
        do {
            try Task.checkCancellation()
            let (asyncBytes, response) = try await URLSession.shared.bytes(from: entry.downloadURL)
            try Task.checkCancellation()
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                throw NSError(
                    domain: "VoicevoxDownload",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
                )
            }
            let expectedLength = max(1, response.expectedContentLength)
            let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("dl_\(UUID().uuidString)_\(entry.fileName)")
            FileManager.default.createFile(atPath: tmpURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tmpURL)
            defer {
                try? handle.close()
                try? FileManager.default.removeItem(at: tmpURL)
            }

            var buffer = Data()
            buffer.reserveCapacity(131_072)
            var downloaded: Int64 = 0
            var lastUIUpdate = Date.timeIntervalSinceReferenceDate

            for try await byte in asyncBytes {
                if Task.isCancelled {
                    throw CancellationError()
                }
                buffer.append(byte)
                downloaded += 1
                if buffer.count >= 65_536 {
                    try Task.checkCancellation()
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    let now = Date.timeIntervalSinceReferenceDate
                    if now - lastUIUpdate >= 0.12 {
                        lastUIUpdate = now
                        downloadProgress = min(0.99, Double(downloaded) / Double(expectedLength))
                    }
                }
            }
            try Task.checkCancellation()
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
            }
            try handle.close()

            let fm = FileManager.default
            if fm.fileExists(atPath: dstURL.path) {
                try fm.removeItem(at: dstURL)
            }
            try fm.moveItem(at: tmpURL, to: dstURL)
            downloadProgress = 1.0

            await reloadInstalledPacks()
            if let pack = installedPacks.first(where: { $0.fileName == entry.fileName }) {
                autoSelectPreferredStyle(in: pack)
            }
            statusMessage = "已下載 \(entry.fileName)"
        } catch is CancellationError {
            // Cancelled cleanly by user; temporary file already removed by defer.
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            // Cancelled cleanly by user; temporary file already removed by defer.
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func deletePack(_ pack: SHVoicevoxVvmPack) async {
        if activeVvmFileName == pack.fileName {
            deactivateVoicevox()
        }
        if loadedVvmFileName == pack.fileName {
            loadedVvmFileName = nil
            activeLoadedModelIdHex = nil
        }
        if !pack.modelIdHex.isEmpty {
            let hex = pack.modelIdHex
            await Task.detached(priority: .utility) {
                try? SHVoicevoxBridge.shared().unloadVvm(idHex: hex)
            }.value
            loadedModelIdHexes.remove(hex)
        }
        try? FileManager.default.removeItem(at: pack.fileURL)
        await reloadInstalledPacks()
    }

    public func selectStyle(pack: SHVoicevoxVvmPack, character: SHVoicevoxCharacter, style: SHVoicevoxStyle, notifyChange: Bool = true) {
        UserDefaults.standard.set(false, forKey: "shiori.voicevox.userDisabled")
        activeVvmFileName = pack.fileName
        activeStyleID = style.id
        activeCharacterName = character.name
        activeStyleName = style.name
        // Req #89 (v1.0.45): Restore THIS character's saved tone preference (defaulting to Zundamon tone ONLY for ずんだもん!)
        zundamonToneEnabled = useZundamonTone(for: character.name)
        lastErrorMessage = nil
        if notifyChange {
            onSelectionChanged?()
        }
        // Bug #110 (v1.0.41): Warm up ONNX + .vvm weights in background so the first road prompt has zero cold-start delay!
        Task { _ = await ensureEngineAndActiveModelLoaded() }
    }

    public func deactivateVoicevox(markUserDisabled: Bool = true, notifyChange: Bool = true) {
        if markUserDisabled {
            UserDefaults.standard.set(true, forKey: "shiori.voicevox.userDisabled")
        }
        activeVvmFileName = nil
        activeStyleID = nil
        activeCharacterName = ""
        activeStyleName = ""
        if notifyChange {
            onSelectionChanged?()
        }
    }

    /// Req #111 (v1.0.62): Atomically restores a saved per-audio-device VOICEVOX character/style without
    /// re-triggering `onSelectionChanged` (works both before and after async `.vvm` pack discovery completes).
    public func restoreSelectionFromDeviceProfile(selectionKey: String, characterName: String, styleName: String) {
        let trimmed = selectionKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deactivateVoicevox(markUserDisabled: true, notifyChange: false)
            return
        }
        for pack in installedPacks {
            for char in pack.characters {
                for style in char.talkStyles {
                    if "\(pack.fileName)|\(style.id)" == trimmed {
                        selectStyle(pack: pack, character: char, style: style, notifyChange: false)
                        return
                    }
                }
            }
        }
        let parts = trimmed.split(separator: "|", maxSplits: 1)
        guard parts.count == 2, let sid = UInt32(parts[1]) else {
            deactivateVoicevox(markUserDisabled: true, notifyChange: false)
            return
        }
        UserDefaults.standard.set(false, forKey: "shiori.voicevox.userDisabled")
        activeVvmFileName = String(parts[0])
        activeStyleID = sid
        activeCharacterName = characterName
        activeStyleName = styleName
        if !characterName.isEmpty {
            zundamonToneEnabled = useZundamonTone(for: characterName)
        }
        lastErrorMessage = nil
    }

    private func autoSelectPreferredStyle(in pack: SHVoicevoxVvmPack) {
        // Prefer ずんだもん (ノーマル id=3) when importing 0.vvm!
        if let zunda = pack.characters.first(where: { $0.name.contains("ずんだもん") }),
           let normal = zunda.talkStyles.first(where: { $0.id == 3 || $0.name.contains("ノーマル") }) ?? zunda.talkStyles.first {
            selectStyle(pack: pack, character: zunda, style: normal)
            return
        }
        if let firstChar = pack.characters.first(where: { !$0.talkStyles.isEmpty }),
           let firstStyle = firstChar.talkStyles.first {
            selectStyle(pack: pack, character: firstChar, style: firstStyle)
        }
    }

    // MARK: - On-Device Neural Synthesis + SHA-256 Disk Cache + Pre-Caching

    public func applyZundamonToneIfNeeded(_ phrase: String) -> String {
        guard zundamonToneEnabled else { return phrase }
        return SHVoiceSlotCatalog.applyZundamonTone(to: phrase)
    }

    private func ensureEngineAndActiveModelLoaded() async -> Bool {
        guard SHVoicevoxBridge.isRuntimeAvailable else {
            lastErrorMessage = "VOICEVOX Core XCFramework is unavailable in this build."
            return false
        }
        guard let activeFile = activeVvmFileName else { return false }
        // Bug #110 (v1.0.41): Fast-path! Never re-open the 59MB .vvm ZIP from flash disk once already loaded in RAM!
        if isEngineInitialized && loadedVvmFileName == activeFile && activeLoadedModelIdHex != nil {
            return true
        }
        guard let dictURL = Self.openJtalkDictionaryURL else {
            lastErrorMessage = "OpenJTalk 辞書が見つかりません (open_jtalk_dic_utf_8-1.11)。"
            return false
        }
        let vvmURL = Self.modelsDirectory.appendingPathComponent(activeFile)
        guard FileManager.default.fileExists(atPath: vvmURL.path) else { return false }

        let dictPath = dictURL.path
        let vvmPath = vvmURL.path
        let prevLoadedHex = activeLoadedModelIdHex

        let outcome: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let bridge = SHVoicevoxBridge.shared()
                try bridge.initialize(openJtalkDictPath: dictPath, cpuThreads: 4)
                let newHex = try bridge.loadVvm(atPath: vvmPath)
                if let prev = prevLoadedHex, !prev.isEmpty, prev != newHex {
                    // Unload previously loaded VVM model weights to keep iOS memory footprint low!
                    try? bridge.unloadVvm(idHex: prev)
                }
                return .success(newHex)
            } catch {
                return .failure(error)
            }
        }.value

        switch outcome {
        case .success(let hex):
            isEngineInitialized = true
            activeLoadedModelIdHex = hex
            loadedVvmFileName = activeFile
            loadedModelIdHexes = [hex]
            lastErrorMessage = nil
            return true
        case .failure(let err):
            lastErrorMessage = err.localizedDescription
            return false
        }
    }

    private static func cacheFileURL(
        styleID: UInt32,
        speedScale: Double,
        highBoost: Bool,
        communicationCalibrated: Bool = false,
        text: String
    ) -> URL {
        // v4 cache key separates normal boost from `-16 dBFS` communication-calibrated WAVs cleanly
        let boostTag = communicationCalibrated ? "comm16" : (highBoost ? "1" : "0")
        let key = "v4|\(styleID)|\(String(format: "%.2f", speedScale))|\(boostTag)|\(text)"
        let digest = SHA256.hash(data: Data(key.utf8))
        let hashHex = digest.compactMap { String(format: "%02x", $0) }.joined()
        let styleDir = wavCacheDirectory.appendingPathComponent("style_\(styleID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: styleDir, withIntermediateDirectories: true)
        return styleDir.appendingPathComponent("\(hashHex).wav")
    }

    /// Synthesizes or retrieves cached loudness-boosted (or `-16 dBFS` communication-calibrated) WAV data!
    /// - Parameters:
    ///   - applyTone: Set `false` (default) when `phrase` has ALREADY been resolved through the character's
    ///     `SHVoicevoxCharacterScriptPack` so user manual script edits are spoken verbatim without mangling!
    ///   - isBackgroundPrefetch: When `true`, yields immediately if foreground navigation synthesis is active
    ///     and executes at `.utility` priority so prefetching never starves live driving prompts.
    public func synthesizeLoudnessBoostedWav(
        phrase: String,
        highBoost: Bool,
        applyTone: Bool = false,
        communicationCalibrated: Bool = false,
        isBackgroundPrefetch: Bool = false
    ) async -> Data? {
        guard !Task.isCancelled else { return nil }
        guard let styleID = activeStyleID, activeVvmFileName != nil else { return nil }
        let finalText = (applyTone ? applyZundamonToneIfNeeded(phrase) : phrase)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalText.isEmpty else { return nil }
        let speed = speechSpeedScale
        let cacheURL = Self.cacheFileURL(
            styleID: styleID,
            speedScale: speed,
            highBoost: highBoost,
            communicationCalibrated: communicationCalibrated,
            text: finalText
        )

        // 1. Instant disk cache hit (< 2 ms, zero CPU!)
        if let cached = try? Data(contentsOf: cacheURL), cached.count > 64 {
            return Task.isCancelled ? nil : cached
        }

        // Background prefetch immediately yields whenever foreground navigation speech is synthesizing.
        if isBackgroundPrefetch && activeForegroundSynthCount > 0 {
            return nil
        }

        if !isBackgroundPrefetch {
            activeForegroundSynthCount += 1
        }
        defer {
            if !isBackgroundPrefetch {
                activeForegroundSynthCount = max(0, activeForegroundSynthCount - 1)
            }
        }

        guard !Task.isCancelled else { return nil }

        // 2. Ensure native VOICEVOX synthesizer + active `.vvm` are loaded
        guard await ensureEngineAndActiveModelLoaded() else { return nil }
        guard !Task.isCancelled else { return nil }
        if isBackgroundPrefetch && activeForegroundSynthCount > 0 {
            return nil
        }

        // 3. Off-main neural synthesis via `voicevox_core` + loudness normalization with cancellation forwarding
        let synthPriority: TaskPriority = isBackgroundPrefetch ? .utility : .userInitiated
        let worker = Task.detached(priority: synthPriority) { () -> Result<Data, Error> in
            if Task.isCancelled {
                return .failure(CancellationError())
            }
            do {
                let rawWav = try SHVoicevoxBridge.shared().synthesize(text: finalText, styleId: styleID, speedScale: speed)
                if Task.isCancelled {
                    return .failure(CancellationError())
                }
                let boosted = AudioPromptManager.boostWavLoudness(
                    wavData: rawWav,
                    highBoost: highBoost,
                    communicationCalibrated: communicationCalibrated
                )
                if Task.isCancelled {
                    return .failure(CancellationError())
                }
                try? boosted.write(to: cacheURL, options: .atomic)
                return .success(boosted)
            } catch {
                return .failure(error)
            }
        }
        let synthResult: Result<Data, Error> = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }

        guard !Task.isCancelled else { return nil }

        switch synthResult {
        case .success(let wav):
            return wav
        case .failure(let err):
            if !(err is CancellationError) {
                lastErrorMessage = err.localizedDescription
            }
            return nil
        }
    }

    /// Pre-synthesizes all catalog navigation + Easter Egg slots for the currently selected `.vvm` style
    /// into the persistent disk cache so every driving prompt plays with ZERO latency and ZERO CPU spike!
    /// Always reads from THIS VOICEVOX character's own `SHVoicevoxCharacterScriptPack` (never System TTS!).
    public func startPrecachingAllSlots(
        highBoost: Bool,
        textResolver: ((String) -> String)? = nil
    ) {
        guard isActive, !isPrecaching else { return }
        precacheTask?.cancel()
        isPrecaching = true
        let allPhrases = SHVoiceSlotCatalog.allSlots.map { slot in
            textResolver?(slot.id) ?? effectiveScript(for: slot.id)
        }.filter { !$0.isEmpty }
        precacheCompletedCount = 0
        precacheTotalCount = allPhrases.count

        precacheTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPrecaching = false }
            for phrase in allPhrases {
                while self.activeForegroundSynthCount > 0 && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                if Task.isCancelled { break }
                _ = await self.synthesizeLoudnessBoostedWav(
                    phrase: phrase,
                    highBoost: highBoost,
                    applyTone: false,
                    isBackgroundPrefetch: true
                )
                if Task.isCancelled { break }
                self.precacheCompletedCount += 1
            }
            if !Task.isCancelled {
                self.statusMessage = "\(self.activeCharacterName)（\(self.activeStyleName)）\(self.precacheCompletedCount) 句快取完成！"
            }
        }
    }

    public func cancelPrecaching() {
        precacheTask?.cancel()
        precacheTask = nil
        isPrecaching = false
    }

    public func clearWavCache() {
        try? FileManager.default.removeItem(at: Self.wavCacheDirectory)
        try? FileManager.default.createDirectory(at: Self.wavCacheDirectory, withIntermediateDirectories: true)
    }
}
