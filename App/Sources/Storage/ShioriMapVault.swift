import Foundation
import CryptoKit
import ShioriMapCoreSwift
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif

public struct SHMapPackManifest: Codable, Sendable, Equatable {
    public struct GzipVariant: Codable, Sendable, Equatable {
        public let file: String
        public let size: UInt64
        public let sha256: String
    }
    public struct DeltaPatch: Codable, Sendable, Equatable {
        public let from_sha256: String
        public let kind: String // "pmtiles_overlay" | "block_patch"
        public let file: String
        public let size: UInt64
        public let sha256: String
    }
    public struct FileEntry: Codable, Sendable, Equatable {
        public let size: UInt64
        public let sha256: String
        public let url: String?
        public let gzip: GzipVariant?
        public let deltas: [DeltaPatch]?

        public init(
            size: UInt64,
            sha256: String,
            url: String? = nil,
            gzip: GzipVariant? = nil,
            deltas: [DeltaPatch]? = nil
        ) {
            self.size = size
            self.sha256 = sha256
            self.url = url
            self.gzip = gzip
            self.deltas = deltas
        }
    }
    public struct Stats: Codable, Sendable, Equatable {
        public let nodes: UInt64?
        public let links: UInt64?
        public let doorplates: UInt64?
        public let pois: UInt64?
        public let cameras: UInt64?
        public let cctv: UInt64?
        public let tiles: UInt64?
    }
    public let format_version: Int
    public let pack_version: String
    public let network_epoch: String
    public let built_at: String
    public let region: String?
    public let release_notes: String?
    public let update_mode: String?
    public let stats: Stats?
    public let files: [String: FileEntry]?
}

public struct SHMapModuleDelta: Identifiable, Sendable, Equatable {
    public enum TransferMode: Sendable, Equatable {
        case full
        case gzip
        case pmtilesOverlay
        case blockPatch
    }

    public var id: String { fileName }
    public let fileName: String
    /// Actual bytes transferred over the network (delta/gzip size, NOT full module size!).
    public let sizeBytes: UInt64
    /// Full uncompressed module size (for "saved bytes" reporting).
    public let fullModuleSizeBytes: UInt64
    /// SHA-256 of the downloaded payload (patch/gzip/full) verified right after download.
    public let sha256: String
    /// Target SHA-256 of the logical module recorded in the new `manifest.json`.
    public let targetModuleSha256: String
    public let downloadURL: URL
    public let transferMode: TransferMode
    public let requiresGitHubBinaryAccept: Bool

    public var modeBadgeZh: String {
        switch transferMode {
        case .pmtilesOverlay: return "瓦片增量"
        case .blockPatch: return "區塊補丁"
        case .gzip: return "壓縮快傳"
        case .full: return "完整模組"
        }
    }

    public var displayNameZh: String {
        switch fileName {
        case "basemap.pmtiles": return "向量底圖 (basemap.pmtiles)"
        case "routing.snet": return "路徑路網 (routing.snet)"
        case "search.sqlite": return "門牌與地標 (search.sqlite)"
        case "alerts.sqlite": return "測速執法與路況 (alerts.sqlite)"
        case "junctions.spack": return "自繪路口圖 (junctions.spack)"
        default: return fileName
        }
    }
}

public struct SHMapUpdatePlan: Sendable, Equatable {
    public let targetVersion: String
    public let builtAt: String
    public let releaseNotes: String?
    public let manifest: SHMapPackManifest
    public let manifestData: Data
    public let modulesToDownload: [SHMapModuleDelta]
    public let modulesReused: [String]
    public let totalDownloadBytes: UInt64
    public let savedBytes: UInt64
    public let isInitialInstall: Bool

    public var hasChanges: Bool { !modulesToDownload.isEmpty }
}

public struct SHInstalledMapRelease: Identifiable, Sendable, Equatable {
    public var id: String { version }
    public let version: String
    public let directoryURL: URL
    public let builtAt: String
    public let networkEpoch: String
    public let totalSizeBytes: UInt64
    public let hasEmbeddedJunctions: Bool
}

public struct SHInstalledMapInfo: Sendable, Equatable {
    public let mapVersion: String
    public let rootDirectory: URL
    public let roadLinks: Int
    public let doorplates: UInt32
    public let pois: UInt32
    public let speedCameras: Int
    public let junctionAssets: Int
    public let trafficCorridors: Int
    public let activeAlertsOverrideName: String?
    public let activeJunctionsOverrideName: String?
}

/// Manages versioned Shiori offline map packs inside the private, Files-app-hidden
/// `Library/Application Support/ShioriMaps/releases/<ver>/` vault (excluded from iCloud/iTunes backup),
/// cross-version hot-updatable modules (`overrides/alerts/` & `overrides/junctions/`),
/// SHA-256 verification, atomic `active.json` rollback, and lock-free RCU hot-swapping.
@MainActor
@Observable
public final class ShioriMapVault {
    /// Map pack format 3 = normalized ShioriMaster schema v2 (SNET0002, readable camera types).
    nonisolated public static let minimumFormatVersion = 3
    /// Private by default: zero public map URLs are hardcoded in the open-source repository.
    nonisolated public static let defaultUpdateFeedURLString = ""
    nonisolated private static let updateFeedDefaultsKey = "shiori.map.updateFeedURL"
    nonisolated private static let autoSilentUpdateKey = "shiori.map.autoSilentUpdate"
    nonisolated private static let autoSilentUpdateMaxMBKey = "shiori.map.autoSilentUpdateMaxMB"

    public enum State: Sendable, Equatable {
        case notInstalled
        case extracting(progress: Double, currentEntry: String)
        case mounting
        case ready(SHInstalledMapInfo)
        case failed(String)
    }

    public enum OnlineUpdateState: Sendable, Equatable {
        case idle
        case checking
        case upToDate(version: String)
        case available(SHMapUpdatePlan)
        case downloading(progress: Double, currentModule: String, downloadedBytes: Int64, totalBytes: Int64)
        case installing(String)
        case failed(String)
    }

    private struct ActivePointer: Codable, Sendable {
        var activeReleaseVersion: String
        var alertsOverrideFile: String?
        var junctionsOverrideFile: String?
    }

    public private(set) var state: State = .notInstalled
    public private(set) var onlineUpdateState: OnlineUpdateState = .idle
    public private(set) var installedReleases: [SHInstalledMapRelease] = []
    public private(set) var activeReleaseVersion: String?
    public private(set) var activeAlertsOverrideFile: String?
    public private(set) var activeJunctionsOverrideFile: String?
    public private(set) var tileVersionStamp: String = "0"
    public private(set) var detectedImportFiles: [URL] = []
    public var lastAutoUpdateBannerMessage: String? = nil

    public var mapUpdateFeedURLString: String {
        didSet {
            let trimmed = mapUpdateFeedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.updateFeedDefaultsKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: Self.updateFeedDefaultsKey)
            }
        }
    }

    /// Private access token stored securely in iOS Keychain (never written to UserDefaults or git).
    public var mapFeedAccessToken: String {
        didSet {
            SHMapFeedKeychain.saveToken(mapFeedAccessToken)
        }
    }

    /// Single-device credential ID stored in iOS Keychain (bound to this iPhone's P-256 key on first use).
    public var mapFeedKeyID: String {
        didSet {
            SHMapFeedKeychain.saveKeyID(mapFeedKeyID)
        }
    }

    /// Optional display label for the imported single-device credential (e.g., "owner" or tester name).
    public var mapFeedCredentialLabel: String {
        didSet {
            SHMapFeedKeychain.saveLabel(mapFeedCredentialLabel)
        }
    }

    /// When enabled, micro-delta updates (<= `autoSilentUpdateMaxMB`, typically 0.3–15 MB) auto-download & RCU hot-swap on launch in ~1–5s!
    public var autoSilentUpdateEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoSilentUpdateEnabled, forKey: Self.autoSilentUpdateKey)
        }
    }

    public var autoSilentUpdateMaxMB: Int {
        didSet {
            UserDefaults.standard.set(autoSilentUpdateMaxMB, forKey: Self.autoSilentUpdateMaxMBKey)
        }
    }

    public var hasConfiguredPrivateFeed: Bool {
        !mapUpdateFeedURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var hasAvailableOnlineUpdate: Bool {
        if case .available(let plan) = onlineUpdateState {
            return plan.hasChanges
        }
        return false
    }

    private let ioQueue = DispatchQueue(label: "com.personal.shiori.mapvault", qos: .userInitiated)
    @ObservationIgnored private var activeDownloadTask: Task<Void, Never>?

    nonisolated public static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Legacy visible path (`Documents/ShioriMaps`) used only for one-time silent migration
    /// into the private `Library/Application Support/ShioriMaps` vault.
    nonisolated private static var legacyDocumentsVaultDirectory: URL {
        documentsDirectory.appendingPathComponent("ShioriMaps", isDirectory: true)
    }

    /// Private map vault stored in `Library/Application Support/ShioriMaps`:
    /// - Hidden from the iOS Files app and Finder/iTunes File Sharing
    /// - Persistent across low-storage cleanups (unlike `Caches/` or `tmp/`)
    /// - Excluded from iCloud / Finder / iTunes backups (`isExcludedFromBackup = true`)
    nonisolated public static var vaultRootDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? documentsDirectory
        let u = base.appendingPathComponent("ShioriMaps", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        excludeFromCloudBackup(directoryURL: u)
        return u
    }

    nonisolated public static var releasesDirectory: URL {
        let u = vaultRootDirectory.appendingPathComponent("releases", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    nonisolated public static var alertsOverridesDirectory: URL {
        let u = vaultRootDirectory.appendingPathComponent("overrides/alerts", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    nonisolated public static var junctionsOverridesDirectory: URL {
        let u = vaultRootDirectory.appendingPathComponent("overrides/junctions", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    nonisolated private static var activePointerURL: URL {
        vaultRootDirectory.appendingPathComponent("active.json")
    }

    public init() {
        let saved = UserDefaults.standard.string(forKey: Self.updateFeedDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Migrate away from old hardcoded public GitHub release URL if present
        if let saved, saved.contains("Weiga666/Shiori/releases/download/map-latest") {
            self.mapUpdateFeedURLString = ""
            UserDefaults.standard.removeObject(forKey: Self.updateFeedDefaultsKey)
        } else {
            self.mapUpdateFeedURLString = saved ?? ""
        }
        self.mapFeedAccessToken = SHMapFeedKeychain.loadToken()
        self.mapFeedKeyID = SHMapFeedKeychain.loadKeyID()
        self.mapFeedCredentialLabel = SHMapFeedKeychain.loadLabel()
        self.autoSilentUpdateEnabled = UserDefaults.standard.object(forKey: Self.autoSilentUpdateKey) as? Bool ?? true
        let savedMax = UserDefaults.standard.integer(forKey: Self.autoSilentUpdateMaxMBKey)
        self.autoSilentUpdateMaxMB = (savedMax >= 5 && savedMax <= 500) ? savedMax : 25
    }

    public func clearPrivateFeedConfiguration() {
        mapUpdateFeedURLString = ""
        mapFeedAccessToken = ""
        mapFeedKeyID = ""
        mapFeedCredentialLabel = ""
        onlineUpdateState = .idle
    }

    /// Decrypts and imports a `.skey` AES-256-GCM single-device credential into Keychain, then runs one update check.
    @discardableResult
    public func importEncryptedFeedKey(from securityScopedURL: URL) async -> Bool {
        let accessed = securityScopedURL.startAccessingSecurityScopedResource()
        defer { if accessed { securityScopedURL.stopAccessingSecurityScopedResource() } }
        do {
            let raw = try Data(contentsOf: securityScopedURL)
            let cred = try SHMapFeedCrypto.decryptKeyFile(data: raw)
            mapUpdateFeedURLString = cred.url
            mapFeedAccessToken = cred.token
            mapFeedKeyID = cred.keyId ?? ""
            mapFeedCredentialLabel = cred.label ?? ""
            onlineUpdateState = .idle
            Self.cleanupInboxCopyIfNeeded(url: securityScopedURL)
            await checkForOnlineMapUpdate(silent: false, autoInstallIfSmall: true)
            return true
        } catch {
            onlineUpdateState = .failed("匯入憑證失敗：\(error.localizedDescription)")
            return false
        }
    }

    /// Migrates any legacy `Documents/ShioriMaps/` data into the private `Library/Application Support/ShioriMaps/` vault
    /// via instant APFS move (0 extra disk space, 0 re-download), then mounts the active pack.
    public func checkAndMountExistingMap() async {
        Self.excludeFromCloudBackup(directoryURL: Self.vaultRootDirectory)
        Self.migrateLegacyDocumentsVaultIfNeeded()
        await adoptDroppedFoldersIfPresent()
        refreshCatalog()

        guard let targetVersion = resolveActiveVersion() else {
            state = .notInstalled
            return
        }
        await mountRelease(version: targetVersion)
    }

    public func refreshCatalog() {
        let fm = FileManager.default
        var releases: [SHInstalledMapRelease] = []

        if let dirs = try? fm.contentsOfDirectory(
            at: Self.releasesDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for dir in dirs {
                guard Self.isValidReleaseFolder(dir) else { continue }
                let manifest = Self.readManifest(in: dir)
                let version = manifest?.pack_version ?? dir.lastPathComponent
                let sizeBytes = Self.directorySizeBytes(dir)
                let hasJunc = fm.fileExists(atPath: dir.appendingPathComponent("junctions.spack").path)
                releases.append(SHInstalledMapRelease(
                    version: version,
                    directoryURL: dir,
                    builtAt: manifest?.built_at ?? "",
                    networkEpoch: manifest?.network_epoch ?? version,
                    totalSizeBytes: sizeBytes,
                    hasEmbeddedJunctions: hasJunc
                ))
            }
        }
        installedReleases = releases.sorted { $0.version > $1.version }

        // Detect dropped .smap / .spack / .pmtiles / .snet / *.sqlite in Documents root (never exposing private vault)
        var found: [URL] = []
        var scanFolders: [URL] = [Self.documentsDirectory]
        if fm.fileExists(atPath: Self.legacyDocumentsVaultDirectory.path) {
            scanFolders.append(Self.legacyDocumentsVaultDirectory)
        }
        for folder in scanFolders {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for u in items {
                let ext = u.pathExtension.lowercased()
                let lower = u.lastPathComponent.lowercased()
                if ext == "smap" || ext == "spack" || ext == "pmtiles" || ext == "snet" || ext == "skey"
                    || (ext == "sqlite" && (lower.contains("alert") || lower.contains("search"))) {
                    found.append(u)
                }
            }
        }
        detectedImportFiles = found.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Switches active map version atomically with zero-downtime RCU swap (supports instant rollback!).
    public func switchActiveRelease(to version: String) async {
        guard installedReleases.contains(where: { $0.version == version }) else { return }
        saveActivePointer(ActivePointer(
            activeReleaseVersion: version,
            alertsOverrideFile: activeAlertsOverrideFile,
            junctionsOverrideFile: activeJunctionsOverrideFile
        ))
        await mountRelease(version: version)
    }

    /// Deletes an inactive installed release to reclaim disk space.
    public func deleteRelease(version: String) async {
        guard version != activeReleaseVersion,
              let rel = installedReleases.first(where: { $0.version == version }) else {
            return
        }
        try? FileManager.default.removeItem(at: rel.directoryURL)
        refreshCatalog()
    }

    public func clearAlertsOverride() async {
        activeAlertsOverrideFile = nil
        if let v = activeReleaseVersion {
            saveActivePointer(ActivePointer(
                activeReleaseVersion: v,
                alertsOverrideFile: nil,
                junctionsOverrideFile: activeJunctionsOverrideFile
            ))
            await mountRelease(version: v)
        }
    }

    public func clearJunctionsOverride() async {
        activeJunctionsOverrideFile = nil
        if let v = activeReleaseVersion {
            saveActivePointer(ActivePointer(
                activeReleaseVersion: v,
                alertsOverrideFile: activeAlertsOverrideFile,
                junctionsOverrideFile: nil
            ))
            await mountRelease(version: v)
        }
    }

    // MARK: - Direct Online Micro-Delta OTA Updates (Tile Overlay + 64KB Block Patch + Gzip + Keychain Auth)

    /// Checks remote `manifest.json` (< 2 KB) from the configured private feed and picks the smallest transfer per module:
    ///   unchanged (0 B) > tile overlay / 64KB block patch (0.2–10 MB) > gzip (~300 KB) > full module.
    /// If `autoInstallIfSmall == true` and total delta <= `autoSilentUpdateMaxMB`, automatically updates in ~1–5s!
    public func checkForOnlineMapUpdate(silent: Bool = false, autoInstallIfSmall: Bool = false) async {
        switch onlineUpdateState {
        case .downloading, .installing:
            return
        default:
            break
        }

        let trimmed = mapUpdateFeedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if !silent {
                onlineUpdateState = .failed("尚未設定私有圖資更新來源。請於下方填入私有網址（支援私有 GitHub Repo、Cloudflare R2 或個人 NAS）與存取金鑰。")
            }
            return
        }

        if !silent {
            onlineUpdateState = .checking
        }

        do {
            let resolved = try await SHMapFeedResolver.fetchFeed(
                feedURLString: trimmed,
                bearerToken: mapFeedAccessToken,
                keyID: mapFeedKeyID
            )

            let remoteManifest = try JSONDecoder().decode(SHMapPackManifest.self, from: resolved.manifestData)
            guard remoteManifest.format_version >= Self.minimumFormatVersion else {
                if !silent {
                    onlineUpdateState = .failed("遠端圖資格式過舊（format \(remoteManifest.format_version)），無法相容此版本 App。")
                }
                return
            }

            let remoteFiles = remoteManifest.files ?? [:]
            guard !remoteFiles.isEmpty else {
                if !silent {
                    onlineUpdateState = .failed("遠端 manifest.json 缺少檔案清單。")
                }
                return
            }

            let activeDir = activeReleaseDirectory()
            let localManifest = activeDir.flatMap { Self.readManifest(in: $0) }
            let isInitialInstall = (activeDir == nil)

            let canonicalOrder = ["alerts.sqlite", "basemap.pmtiles", "routing.snet", "search.sqlite", "junctions.spack"]
            let orderedNames = canonicalOrder.filter { remoteFiles[$0] != nil }
                + remoteFiles.keys.filter { !canonicalOrder.contains($0) }.sorted()

            var toDownload: [SHMapModuleDelta] = []
            var reused: [String] = []
            var totalDownloadBytes: UInt64 = 0
            var savedBytes: UInt64 = 0
            let fm = FileManager.default

            for name in orderedNames {
                guard let entry = remoteFiles[name] else { continue }
                let localSha = localManifest?.files?[name]?.sha256.lowercased()
                let localFileExists: Bool = {
                    guard let dir = activeDir else { return false }
                    return fm.fileExists(atPath: dir.appendingPathComponent(name).path)
                }()

                // 1. Exact SHA-256 match -> 0 bytes downloaded (zero-copy APFS reuse!)
                if localFileExists, let localSha, localSha == entry.sha256.lowercased() {
                    reused.append(name)
                    savedBytes += entry.size
                    continue
                }

                // 2. Micro-Delta match (tile-level PMTiles overlay or 64KB SHPATCH1 block delta!)
                if localFileExists, let localSha, let deltas = entry.deltas,
                   let match = deltas.first(where: { $0.from_sha256.lowercased() == localSha }),
                   match.size < entry.size,
                   let dlURL = resolved.downloadURL(forRelativePath: match.file, explicitURL: nil) {
                    let mode: SHMapModuleDelta.TransferMode? = {
                        if match.kind == "pmtiles_overlay" && name == "basemap.pmtiles" {
                            return .pmtilesOverlay
                        } else if match.kind == "block_patch" {
                            return .blockPatch
                        }
                        return nil
                    }()
                    if let mode {
                        toDownload.append(SHMapModuleDelta(
                            fileName: name,
                            sizeBytes: match.size,
                            fullModuleSizeBytes: entry.size,
                            sha256: match.sha256,
                            targetModuleSha256: entry.sha256,
                            downloadURL: dlURL,
                            transferMode: mode,
                            requiresGitHubBinaryAccept: resolved.isGitHubPrivateAPI
                        ))
                        totalDownloadBytes += match.size
                        savedBytes += (entry.size > match.size ? entry.size - match.size : 0)
                        continue
                    }
                }

                // 3. Gzip compressed fast-transfer (e.g. alerts.sqlite.gz ~300 KB!)
                if let gz = entry.gzip, gz.size < entry.size,
                   let dlURL = resolved.downloadURL(forRelativePath: gz.file, explicitURL: nil) {
                    toDownload.append(SHMapModuleDelta(
                        fileName: name,
                        sizeBytes: gz.size,
                        fullModuleSizeBytes: entry.size,
                        sha256: gz.sha256,
                        targetModuleSha256: entry.sha256,
                        downloadURL: dlURL,
                        transferMode: .gzip,
                        requiresGitHubBinaryAccept: resolved.isGitHubPrivateAPI
                    ))
                    totalDownloadBytes += gz.size
                    savedBytes += (entry.size > gz.size ? entry.size - gz.size : 0)
                    continue
                }

                // 4. Full module fallback (initial install or major rebuild without delta)
                if let dlURL = resolved.downloadURL(forRelativePath: name, explicitURL: entry.url) {
                    toDownload.append(SHMapModuleDelta(
                        fileName: name,
                        sizeBytes: entry.size,
                        fullModuleSizeBytes: entry.size,
                        sha256: entry.sha256,
                        targetModuleSha256: entry.sha256,
                        downloadURL: dlURL,
                        transferMode: .full,
                        requiresGitHubBinaryAccept: resolved.isGitHubPrivateAPI
                    ))
                    totalDownloadBytes += entry.size
                }
            }

            if toDownload.isEmpty {
                onlineUpdateState = .upToDate(version: remoteManifest.pack_version)
            } else {
                let plan = SHMapUpdatePlan(
                    targetVersion: remoteManifest.pack_version,
                    builtAt: remoteManifest.built_at,
                    releaseNotes: remoteManifest.release_notes,
                    manifest: remoteManifest,
                    manifestData: resolved.manifestData,
                    modulesToDownload: toDownload,
                    modulesReused: reused,
                    totalDownloadBytes: totalDownloadBytes,
                    savedBytes: savedBytes,
                    isInitialInstall: isInitialInstall
                )
                onlineUpdateState = .available(plan)

                // Fast ~1–5s silent auto-update on launch when delta fits within user's threshold!
                let maxAutoBytes = UInt64(max(1, autoSilentUpdateMaxMB)) * 1_048_576
                if autoInstallIfSmall && autoSilentUpdateEnabled && !isInitialInstall && totalDownloadBytes <= maxAutoBytes {
                    await installOnlineMapUpdate(isAutoSilent: true)
                }
            }
        } catch {
            if !silent {
                onlineUpdateState = .failed("檢查更新失敗：\(error.localizedDescription)")
            }
        }
    }

    /// Cancels an in-flight online map module download and returns to the available update prompt.
    public func cancelOnlineUpdate() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
    }

    /// Streams ONLY micro-deltas / compressed patches, verifies SHA-256, applies zero-copy APFS merge, and RCU hot-swaps!
    public func installOnlineMapUpdate(isAutoSilent: Bool = false) async {
        guard case .available(let plan) = onlineUpdateState else { return }
        guard activeDownloadTask == nil else { return }

        Self.removeLeftoverStagingFolders()
        let requiredBytes = Int64(plan.totalDownloadBytes) + 180 * 1024 * 1024
        if Self.availableDiskBytes() < requiredBytes {
            purgeIncompatibleReleases()
        }
        let availableBytes = Self.availableDiskBytes()
        if availableBytes < requiredBytes {
            if isAutoSilent {
                onlineUpdateState = .available(plan)
            } else {
                onlineUpdateState = .failed("手機儲存空間不足：此次差異更新需要約 \(Self.gbText(requiredBytes))，目前可用 \(Self.gbText(availableBytes))。")
            }
            return
        }

        let stagingDir = Self.vaultRootDirectory.appendingPathComponent("staging_\(UUID().uuidString)", isDirectory: true)
        let activeDir = activeReleaseDirectory()
        let totalBytes = max(Int64(1), Int64(plan.totalDownloadBytes))
        let token = mapFeedAccessToken
        let keyID = mapFeedKeyID

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeDownloadTask = nil }
            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                var completedBytes: Int64 = 0

                for (idx, mod) in plan.modulesToDownload.enumerated() {
                    try Task.checkCancellation()
                    let label = "\(mod.fileName) [\(mod.modeBadgeZh)] (\(idx + 1)/\(plan.modulesToDownload.count))"
                    let priorCompleted = completedBytes
                    let dlTmpFile = stagingDir.appendingPathComponent("._dl_\(idx)_\(mod.fileName)")

                    self.onlineUpdateState = .downloading(
                        progress: Double(priorCompleted) / Double(totalBytes),
                        currentModule: label,
                        downloadedBytes: priorCompleted,
                        totalBytes: totalBytes
                    )

                    try await SHMapModuleDownloader.download(
                        from: mod.downloadURL,
                        to: dlTmpFile,
                        bearerToken: token,
                        keyID: keyID,
                        acceptBinaryOctetStream: mod.requiresGitHubBinaryAccept
                    ) { written, _ in
                        let overall = min(totalBytes, priorCompleted + written)
                        let frac = min(0.95, Double(overall) / Double(totalBytes))
                        Task { @MainActor [weak self] in
                            self?.onlineUpdateState = .downloading(
                                progress: frac,
                                currentModule: label,
                                downloadedBytes: overall,
                                totalBytes: totalBytes
                            )
                        }
                    }

                    try Task.checkCancellation()
                    self.onlineUpdateState = .installing("校驗 \(mod.fileName) 完整性...")
                    let expectedSha = mod.sha256.lowercased()
                    let queue = self.ioQueue
                    let actualSha: String? = await withCheckedContinuation { continuation in
                        queue.async {
                            continuation.resume(returning: Self.sha256Hex(of: dlTmpFile))
                        }
                    }
                    guard actualSha?.lowercased() == expectedSha else {
                        throw NSError(domain: "ShioriMapVault", code: -2, userInfo: [
                            NSLocalizedDescriptionKey: "\(mod.fileName) SHA-256 校驗失敗，請重新下載。"
                        ])
                    }

                    // Apply according to micro-delta transfer mode (zero full-file rewrite!)
                    let dstFile = stagingDir.appendingPathComponent(mod.fileName)
                    switch mod.transferMode {
                    case .full:
                        try? FileManager.default.removeItem(at: dstFile)
                        try FileManager.default.moveItem(at: dlTmpFile, to: dstFile)

                    case .gzip:
                        self.onlineUpdateState = .installing("極速解壓 \(mod.fileName)...")
                        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                            queue.async {
                                do {
                                    try SHMapBinaryPatchEngine.decompressGzipFile(from: dlTmpFile, to: dstFile)
                                    try? FileManager.default.removeItem(at: dlTmpFile)
                                    cont.resume()
                                } catch {
                                    cont.resume(throwing: error)
                                }
                            }
                        }

                    case .pmtilesOverlay:
                        // Stack tiny tile-level PMTiles overlay on top of APFS CoW-cloned base basemap.pmtiles (0 ms rewrite!)
                        self.onlineUpdateState = .installing("疊加瓦片增量層 \(mod.fileName)...")
                        guard let srcDir = activeDir else {
                            throw NSError(domain: "ShioriMapVault", code: -3, userInfo: [
                                NSLocalizedDescriptionKey: "找不到既有基底底圖以疊加瓦片增量。"
                            ])
                        }
                        let fm = FileManager.default
                        let srcBase = srcDir.appendingPathComponent("basemap.pmtiles")
                        try? fm.removeItem(at: dstFile)
                        try fm.copyItem(at: srcBase, to: dstFile)

                        let dstDeltasDir = stagingDir.appendingPathComponent("basemap_deltas", isDirectory: true)
                        try fm.createDirectory(at: dstDeltasDir, withIntermediateDirectories: true)
                        let srcDeltasDir = srcDir.appendingPathComponent("basemap_deltas", isDirectory: true)
                        var existingCount = 0
                        if let prior = try? fm.contentsOfDirectory(at: srcDeltasDir, includingPropertiesForKeys: nil) {
                            let sortedPrior = prior.filter { $0.pathExtension.lowercased() == "pmtiles" }
                                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                            for p in sortedPrior {
                                try fm.copyItem(at: p, to: dstDeltasDir.appendingPathComponent(p.lastPathComponent))
                                existingCount += 1
                            }
                        }
                        let nextName = String(format: "%04d_delta.pmtiles", existingCount + 1)
                        try fm.moveItem(at: dlTmpFile, to: dstDeltasDir.appendingPathComponent(nextName))

                    case .blockPatch:
                        // APFS zero-copy clone base file (< 1ms) then patch ONLY changed 64KB chunks in-place (< 0.2s)!
                        self.onlineUpdateState = .installing("套用區塊差異補丁 \(mod.fileName)...")
                        guard let srcDir = activeDir else {
                            throw NSError(domain: "ShioriMapVault", code: -3, userInfo: [
                                NSLocalizedDescriptionKey: "找不到既有基底模組以套用區塊補丁。"
                            ])
                        }
                        let srcBase = srcDir.appendingPathComponent(mod.fileName)
                        try? FileManager.default.removeItem(at: dstFile)
                        try FileManager.default.copyItem(at: srcBase, to: dstFile)
                        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                            queue.async {
                                do {
                                    try SHMapBinaryPatchEngine.applySHPatch1(patchURL: dlTmpFile, toTargetFile: dstFile)
                                    try? FileManager.default.removeItem(at: dlTmpFile)
                                    cont.resume()
                                } catch {
                                    cont.resume(throwing: error)
                                }
                            }
                        }
                    }

                    completedBytes += Int64(mod.sizeBytes)
                }

                // Zero-copy APFS clone for every unchanged module from the currently installed release
                if !plan.modulesReused.isEmpty {
                    self.onlineUpdateState = .installing("合併未變動的本機模組（零空間複製）...")
                    guard let srcDir = activeDir else {
                        throw NSError(domain: "ShioriMapVault", code: -3, userInfo: [
                            NSLocalizedDescriptionKey: "找不到既有圖資以合併未變動模組，請重新檢查更新。"
                        ])
                    }
                    let fm = FileManager.default
                    for name in plan.modulesReused {
                        let src = srcDir.appendingPathComponent(name)
                        let dst = stagingDir.appendingPathComponent(name)
                        try? fm.removeItem(at: dst)
                        try fm.copyItem(at: src, to: dst)
                        // Preserve any stacked basemap tile deltas when basemap.pmtiles itself was unchanged!
                        if name == "basemap.pmtiles" {
                            let srcDeltas = srcDir.appendingPathComponent("basemap_deltas", isDirectory: true)
                            if fm.fileExists(atPath: srcDeltas.path) {
                                let dstDeltas = stagingDir.appendingPathComponent("basemap_deltas", isDirectory: true)
                                try? fm.removeItem(at: dstDeltas)
                                try fm.copyItem(at: srcDeltas, to: dstDeltas)
                            }
                        }
                    }
                }

                // Write verified manifest.json
                let manifestURL = stagingDir.appendingPathComponent("manifest.json")
                try plan.manifestData.write(to: manifestURL, options: .atomic)

                guard Self.isValidReleaseFolder(stagingDir) else {
                    throw NSError(domain: "ShioriMapVault", code: -4, userInfo: [
                        NSLocalizedDescriptionKey: "組裝後的圖資缺少必要核心模組，請重新檢查更新。"
                    ])
                }

                self.onlineUpdateState = .installing("無縫切換至圖資 \(plan.targetVersion)...")
                let safeVersion = Self.sanitizeVersionFolderName(plan.targetVersion)
                let targetDir = Self.releasesDirectory.appendingPathComponent(safeVersion, isDirectory: true)
                let fm = FileManager.default
                if fm.fileExists(atPath: targetDir.path) {
                    _ = try fm.replaceItemAt(targetDir, withItemAt: stagingDir)
                } else {
                    try fm.moveItem(at: stagingDir, to: targetDir)
                }
                Self.excludeFromCloudBackup(directoryURL: targetDir)

                self.saveActivePointer(ActivePointer(
                    activeReleaseVersion: plan.targetVersion,
                    alertsOverrideFile: self.activeAlertsOverrideFile,
                    junctionsOverrideFile: self.activeJunctionsOverrideFile
                ))
                self.refreshCatalog()
                await self.mountRelease(version: plan.targetVersion)
                self.onlineUpdateState = .upToDate(version: plan.targetVersion)
                if isAutoSilent {
                    let dlLabel = ByteCountFormatter.string(fromByteCount: Int64(plan.totalDownloadBytes), countStyle: .file)
                    self.lastAutoUpdateBannerMessage = "圖資已背景更新至 \(plan.targetVersion)（\(dlLabel)）"
                }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: stagingDir)
                self.onlineUpdateState = .available(plan)
            } catch {
                try? FileManager.default.removeItem(at: stagingDir)
                if (error as NSError).code == NSURLErrorCancelled || isAutoSilent {
                    self.onlineUpdateState = .available(plan)
                } else {
                    self.onlineUpdateState = .failed("線上更新失敗：\(error.localizedDescription)")
                }
            }
        }
        activeDownloadTask = task
        await task.value
    }

    // MARK: - Manual Import Entry Points (Files App / Share Sheet Open-In)

    /// Unified importer accepting `.smap` (full or delta patch), `.pmtiles`, `.snet`, `search.sqlite`, `alerts.sqlite`, or `.spack`.
    public func importFile(from incomingURL: URL) async {
        let ext = incomingURL.pathExtension.lowercased()
        let lower = incomingURL.lastPathComponent.lowercased()
        if ext == "skey" {
            _ = await importEncryptedFeedKey(from: incomingURL)
        } else if ext == "spack" {
            await importJunctionPack(from: incomingURL)
        } else if ext == "sqlite" {
            if lower.contains("search") {
                await importSingleModulePatch(from: incomingURL, moduleFileName: "search.sqlite")
            } else {
                await importAlertsPatch(from: incomingURL)
            }
        } else if ext == "pmtiles" {
            await importSingleModulePatch(from: incomingURL, moduleFileName: "basemap.pmtiles")
        } else if ext == "snet" {
            await importSingleModulePatch(from: incomingURL, moduleFileName: "routing.snet")
        } else if ext == "smap" {
            await importMapPack(from: incomingURL)
        } else {
            state = .failed("不支援的檔案類型（.\(ext)）。支援 .smap（完整或差異包）、.pmtiles、.snet、.sqlite 與 .spack。")
        }
    }

    /// Hot-replaces a single core module (`basemap.pmtiles`, `routing.snet`, or `search.sqlite`) using zero-copy APFS cloning!
    public func importSingleModulePatch(from securityScopedURL: URL, moduleFileName: String) async {
        let didAccess = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { securityScopedURL.stopAccessingSecurityScopedResource() }
        }

        guard let baseDir = activeReleaseDirectory() else {
            state = .failed("尚無已安裝的基底圖資，無法單獨套用 \(moduleFileName)。請先使用線上更新或匯入完整 .smap。")
            return
        }

        state = .extracting(progress: 0.15, currentEntry: "正在套用模組更新：\(moduleFileName)...")
        let stagingDir = Self.vaultRootDirectory.appendingPathComponent("staging_\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let coreFiles = ["basemap.pmtiles", "routing.snet", "search.sqlite", "alerts.sqlite", "junctions.spack"]
            for name in coreFiles where name != moduleFileName {
                let src = baseDir.appendingPathComponent(name)
                if fm.fileExists(atPath: src.path) {
                    try fm.copyItem(at: src, to: stagingDir.appendingPathComponent(name))
                }
            }

            let dstModule = stagingDir.appendingPathComponent(moduleFileName)
            try fm.copyItem(at: securityScopedURL, to: dstModule)

            state = .extracting(progress: 0.78, currentEntry: "計算 \(moduleFileName) 校驗碼...")
            let queue = ioQueue
            let (newSize, newSha): (UInt64, String) = await withCheckedContinuation { continuation in
                queue.async {
                    let sz = (try? FileManager.default.attributesOfItem(atPath: dstModule.path)[.size] as? UInt64) ?? 0
                    let sha = Self.sha256Hex(of: dstModule) ?? ""
                    continuation.resume(returning: (sz, sha))
                }
            }

            let oldManifest = Self.readManifest(in: baseDir)
            var updatedFiles = oldManifest?.files ?? [:]
            updatedFiles[moduleFileName] = SHMapPackManifest.FileEntry(size: newSize, sha256: newSha)
            let df = DateFormatter()
            df.dateFormat = "yyyy.MM.dd-HHmm"
            let newVersion = "\(oldManifest?.pack_version ?? "custom")-patch-\(df.string(from: Date()))"
            let newManifest = SHMapPackManifest(
                format_version: max(Self.minimumFormatVersion, oldManifest?.format_version ?? Self.minimumFormatVersion),
                pack_version: newVersion,
                network_epoch: oldManifest?.network_epoch ?? newVersion,
                built_at: ISO8601DateFormatter().string(from: Date()),
                region: oldManifest?.region ?? "TW",
                release_notes: "單模組更新：\(moduleFileName)",
                update_mode: "delta",
                stats: oldManifest?.stats,
                files: updatedFiles
            )
            let mData = try JSONEncoder().encode(newManifest)
            try mData.write(to: stagingDir.appendingPathComponent("manifest.json"), options: .atomic)

            let safeVersion = Self.sanitizeVersionFolderName(newVersion)
            let targetDir = Self.releasesDirectory.appendingPathComponent(safeVersion, isDirectory: true)
            try? fm.removeItem(at: targetDir)
            try fm.moveItem(at: stagingDir, to: targetDir)
            Self.excludeFromCloudBackup(directoryURL: targetDir)

            saveActivePointer(ActivePointer(
                activeReleaseVersion: newVersion,
                alertsOverrideFile: activeAlertsOverrideFile,
                junctionsOverrideFile: activeJunctionsOverrideFile
            ))
            refreshCatalog()
            await mountRelease(version: newVersion)
            Self.cleanupInboxCopyIfNeeded(url: securityScopedURL)
        } catch {
            try? fm.removeItem(at: stagingDir)
            state = .failed("套用 \(moduleFileName) 更新失敗：\(error.localizedDescription)")
        }
    }

    /// Imports a `.smap` full Taiwan map release with streaming unzip, SHA-256 verification, and atomic RCU hot-swap.
    public func importMapPack(from securityScopedURL: URL) async {
        let didAccess = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { securityScopedURL.stopAccessingSecurityScopedResource() }
        }

        state = .extracting(progress: 0.0, currentEntry: "準備讀取圖資包...")

        // Free space pre-flight: leftover staging folders and incompatible (old-format) releases are
        // removed first, then the uncompressed pack size (+ 300 MB margin) must fit on the device.
        Self.removeLeftoverStagingFolders()
        let requiredBytes = Self.uncompressedSize(ofZip: securityScopedURL) + 300 * 1024 * 1024
        if Self.availableDiskBytes() < requiredBytes {
            purgeIncompatibleReleases()
        }
        let availableBytes = Self.availableDiskBytes()
        if availableBytes < requiredBytes {
            state = .failed("手機儲存空間不足：匯入此圖資包需要約 \(Self.gbText(requiredBytes))，目前可用 \(Self.gbText(availableBytes))。請刪除舊圖資版本或其他檔案後再試。")
            return
        }

        let stagingDir = Self.vaultRootDirectory.appendingPathComponent("staging_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let queue = ioQueue
            let progressHandler: @MainActor @Sendable (Double, String) -> Void = { [weak self] frac, name in
                self?.state = .extracting(progress: frac, currentEntry: name)
            }

            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                queue.async {
                    do {
                        try Self.extractZipSync(zipURL: securityScopedURL, to: stagingDir) { frac, name in
                            Task { await progressHandler(frac, name) }
                        }
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }

            // Locate extracted root (supports full `.smap`, nested folder, AND compact delta patch `.smap`!)
            let validRoot: URL
            if let fullRoot = Self.locateReleaseRoot(in: stagingDir) {
                validRoot = fullRoot
            } else if let patchRoot = Self.locateDeltaPatchRoot(in: stagingDir) {
                guard let baseDir = activeReleaseDirectory() else {
                    try? FileManager.default.removeItem(at: stagingDir)
                    state = .failed("此為差異更新包 (.smap Patch)，需先有已安裝的基底圖資（或使用上方線上更新）才能套用。")
                    return
                }
                state = .extracting(progress: 0.90, currentEntry: "合併未變動的本機圖資模組...")
                let fm = FileManager.default
                for name in ["routing.snet", "basemap.pmtiles", "search.sqlite", "alerts.sqlite", "junctions.spack"] {
                    let dst = patchRoot.appendingPathComponent(name)
                    if !fm.fileExists(atPath: dst.path) {
                        let src = baseDir.appendingPathComponent(name)
                        if fm.fileExists(atPath: src.path) {
                            try fm.copyItem(at: src, to: dst)
                        }
                    }
                }
                guard Self.isValidReleaseFolder(patchRoot) else {
                    try? FileManager.default.removeItem(at: stagingDir)
                    state = .failed("差異更新包合併後仍缺少必要核心檔案，請改用完整圖資包或線上更新。")
                    return
                }
                validRoot = patchRoot
            } else {
                try? FileManager.default.removeItem(at: stagingDir)
                state = .failed("圖資包缺少必要檔案（routing.snet / basemap.pmtiles / search.sqlite / alerts.sqlite）。")
                return
            }

            // Verify SHA-256 checksums if manifest.json is present
            if let manifest = Self.readManifest(in: validRoot) {
                state = .extracting(progress: 0.94, currentEntry: "驗證 SHA-256 完整性...")
                let verifyOK: Bool = await withCheckedContinuation { continuation in
                    queue.async {
                        continuation.resume(returning: Self.verifyManifestChecksums(manifest, in: validRoot))
                    }
                }
                guard verifyOK else {
                    try? FileManager.default.removeItem(at: stagingDir)
                    state = .failed("圖資包 SHA-256 校驗失敗，檔案可能不完整或已損毀。")
                    return
                }
            }

            let manifest = Self.readManifest(in: validRoot)
            if let fmt = manifest?.format_version, fmt < Self.minimumFormatVersion {
                try? FileManager.default.removeItem(at: stagingDir)
                state = .failed("此圖資包為舊版格式（format \(fmt)），請匯入 format \(Self.minimumFormatVersion) 以上的新版圖資包。")
                return
            }
            let rawVersion = manifest?.pack_version
                ?? securityScopedURL.deletingPathExtension().lastPathComponent
            let safeVersion = Self.sanitizeVersionFolderName(rawVersion)
            let targetDir = Self.releasesDirectory.appendingPathComponent(safeVersion, isDirectory: true)

            try? FileManager.default.removeItem(at: targetDir)
            try FileManager.default.moveItem(at: validRoot, to: targetDir)
            try? FileManager.default.removeItem(at: stagingDir)
            Self.excludeFromCloudBackup(directoryURL: targetDir)

            saveActivePointer(ActivePointer(
                activeReleaseVersion: manifest?.pack_version ?? safeVersion,
                alertsOverrideFile: activeAlertsOverrideFile,
                junctionsOverrideFile: activeJunctionsOverrideFile
            ))
            refreshCatalog()
            await mountRelease(version: manifest?.pack_version ?? safeVersion)
            Self.cleanupInboxCopyIfNeeded(url: securityScopedURL)
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            if Self.availableDiskBytes() < 512 * 1024 * 1024 || String(describing: error).contains("unwritable") {
                state = .failed("匯入圖資包失敗：解壓縮時無法寫入檔案（可能是儲存空間不足）。目前可用 \(Self.gbText(Self.availableDiskBytes()))。")
            } else {
                state = .failed("匯入圖資包失敗：\(error.localizedDescription)")
            }
        }
    }

    /// Hot-swaps `alerts.sqlite` (< 2 MB) independently across any installed base map version.
    public func importAlertsPatch(from securityScopedURL: URL) async {
        let didAccess = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { securityScopedURL.stopAccessingSecurityScopedResource() }
        }

        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        let dstName = "alerts_\(df.string(from: Date())).sqlite"
        let dstURL = Self.alertsOverridesDirectory.appendingPathComponent(dstName)

        do {
            try FileManager.default.createDirectory(at: Self.alertsOverridesDirectory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dstURL)
            try FileManager.default.copyItem(at: securityScopedURL, to: dstURL)
            activeAlertsOverrideFile = dstName
            if let v = activeReleaseVersion {
                saveActivePointer(ActivePointer(
                    activeReleaseVersion: v,
                    alertsOverrideFile: dstName,
                    junctionsOverrideFile: activeJunctionsOverrideFile
                ))
                await mountRelease(version: v)
            }
            refreshCatalog()
            Self.cleanupInboxCopyIfNeeded(url: securityScopedURL)
        } catch {
            state = .failed("匯入測速執法更新檔失敗：\(error.localizedDescription)")
        }
    }

    /// Hot-swaps custom-drawn `junctions.spack` independently across any installed base map version.
    public func importJunctionPack(from securityScopedURL: URL) async {
        let didAccess = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { securityScopedURL.stopAccessingSecurityScopedResource() }
        }

        let baseName = securityScopedURL.lastPathComponent
        let dstName = baseName.lowercased().hasSuffix(".spack") ? baseName : "\(baseName).spack"
        let dstURL = Self.junctionsOverridesDirectory.appendingPathComponent(dstName)

        do {
            try FileManager.default.createDirectory(at: Self.junctionsOverridesDirectory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dstURL)
            try FileManager.default.copyItem(at: securityScopedURL, to: dstURL)
            activeJunctionsOverrideFile = dstName
            if let v = activeReleaseVersion {
                saveActivePointer(ActivePointer(
                    activeReleaseVersion: v,
                    alertsOverrideFile: activeAlertsOverrideFile,
                    junctionsOverrideFile: dstName
                ))
                await mountRelease(version: v)
            }
            refreshCatalog()
            Self.cleanupInboxCopyIfNeeded(url: securityScopedURL)
        } catch {
            state = .failed("匯入路口圖包 (.spack) 失敗：\(error.localizedDescription)")
        }
    }

    // MARK: - Internal Mounting & Validation

    private func mountRelease(version: String) async {
        guard let release = installedReleases.first(where: { $0.version == version })
                ?? installedReleases.first else {
            state = .notInstalled
            return
        }

        state = .mounting

        let fm = FileManager.default
        let baseDir = release.directoryURL
        let alertsURL: URL = {
            if let ov = activeAlertsOverrideFile {
                let candidate = Self.alertsOverridesDirectory.appendingPathComponent(ov)
                if fm.fileExists(atPath: candidate.path) { return candidate }
            }
            return baseDir.appendingPathComponent("alerts.sqlite")
        }()

        let junctionsURL: URL? = {
            if let ov = activeJunctionsOverrideFile {
                let candidate = Self.junctionsOverridesDirectory.appendingPathComponent(ov)
                if fm.fileExists(atPath: candidate.path) { return candidate }
            }
            let embedded = baseDir.appendingPathComponent("junctions.spack")
            return fm.fileExists(atPath: embedded.path) ? embedded : nil
        }()

        let basemapDeltas: [URL] = {
            let deltaDir = baseDir.appendingPathComponent("basemap_deltas", isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(at: deltaDir, includingPropertiesForKeys: nil) else {
                return []
            }
            return items
                .filter { $0.pathExtension.lowercased() == "pmtiles" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }()

        let bundle = SHMapBundlePaths(
            basemapPMTiles: baseDir.appendingPathComponent("basemap.pmtiles"),
            basemapDeltaPMTiles: basemapDeltas,
            routingSnet: baseDir.appendingPathComponent("routing.snet"),
            searchSqlite: baseDir.appendingPathComponent("search.sqlite"),
            alertsSqlite: alertsURL,
            junctionsSpack: junctionsURL
        )

        let stamp = "\(release.version)_\(activeAlertsOverrideFile ?? "base")_\(Int(Date().timeIntervalSince1970))"
        let ok = await ShioriMapEngine.shared.openBundle(bundle, versionTag: stamp)
        guard ok else {
            state = .failed("無法掛載圖資版本 \(release.version)，請確認檔案完整。")
            return
        }

        activeReleaseVersion = release.version
        tileVersionStamp = stamp

        let diag = await ShioriMapEngine.shared.diagnostics()
        state = .ready(SHInstalledMapInfo(
            mapVersion: release.version,
            rootDirectory: baseDir,
            roadLinks: diag.roadLinks,
            doorplates: diag.doorplates,
            pois: diag.pois,
            speedCameras: diag.speedCameras,
            junctionAssets: diag.junctionAssets,
            trafficCorridors: diag.trafficCorridors,
            activeAlertsOverrideName: activeAlertsOverrideFile,
            activeJunctionsOverrideName: activeJunctionsOverrideFile
        ))
    }

    private func resolveActiveVersion() -> String? {
        if let ptr = loadActivePointer() {
            activeAlertsOverrideFile = ptr.alertsOverrideFile
            activeJunctionsOverrideFile = ptr.junctionsOverrideFile
            if installedReleases.contains(where: { $0.version == ptr.activeReleaseVersion }) {
                return ptr.activeReleaseVersion
            }
        }
        return installedReleases.first?.version
    }

    private func loadActivePointer() -> ActivePointer? {
        guard let data = try? Data(contentsOf: Self.activePointerURL) else { return nil }
        return try? JSONDecoder().decode(ActivePointer.self, from: data)
    }

    private func saveActivePointer(_ ptr: ActivePointer) {
        if let data = try? JSONEncoder().encode(ptr) {
            try? data.write(to: Self.activePointerURL, options: .atomic)
        }
    }

    /// One-time instant APFS migration from legacy visible `Documents/ShioriMaps/`
    /// into private, Files-app-hidden `Library/Application Support/ShioriMaps/`.
    nonisolated private static func migrateLegacyDocumentsVaultIfNeeded() {
        let fm = FileManager.default
        let legacyRoot = legacyDocumentsVaultDirectory
        guard fm.fileExists(atPath: legacyRoot.path) else { return }

        let targetRoot = vaultRootDirectory
        guard legacyRoot.standardizedFileURL != targetRoot.standardizedFileURL else { return }

        // 1. Move installed releases (`releases/<ver>`)
        let legacyReleases = legacyRoot.appendingPathComponent("releases", isDirectory: true)
        if let relItems = try? fm.contentsOfDirectory(
            at: legacyReleases,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for item in relItems {
                let dst = releasesDirectory.appendingPathComponent(item.lastPathComponent, isDirectory: true)
                if fm.fileExists(atPath: dst.path) {
                    try? fm.removeItem(at: item)
                } else {
                    try? fm.moveItem(at: item, to: dst)
                }
            }
            try? fm.removeItem(at: legacyReleases)
        }

        // 2. Move cross-version overrides (`overrides/alerts`, `overrides/junctions`)
        let legacyAlerts = legacyRoot.appendingPathComponent("overrides/alerts", isDirectory: true)
        if let items = try? fm.contentsOfDirectory(at: legacyAlerts, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for item in items {
                let dst = alertsOverridesDirectory.appendingPathComponent(item.lastPathComponent)
                if fm.fileExists(atPath: dst.path) {
                    try? fm.removeItem(at: item)
                } else {
                    try? fm.moveItem(at: item, to: dst)
                }
            }
        }
        let legacyJunctions = legacyRoot.appendingPathComponent("overrides/junctions", isDirectory: true)
        if let items = try? fm.contentsOfDirectory(at: legacyJunctions, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for item in items {
                let dst = junctionsOverridesDirectory.appendingPathComponent(item.lastPathComponent)
                if fm.fileExists(atPath: dst.path) {
                    try? fm.removeItem(at: item)
                } else {
                    try? fm.moveItem(at: item, to: dst)
                }
            }
        }
        try? fm.removeItem(at: legacyRoot.appendingPathComponent("overrides", isDirectory: true))

        // 3. Move active.json pointer
        let legacyActive = legacyRoot.appendingPathComponent("active.json")
        if fm.fileExists(atPath: legacyActive.path) {
            if fm.fileExists(atPath: activePointerURL.path) {
                try? fm.removeItem(at: legacyActive)
            } else {
                try? fm.moveItem(at: legacyActive, to: activePointerURL)
            }
        }

        // 4. Adopt any raw release folders & delete leftover staging folders inside legacy root
        if let leftover = try? fm.contentsOfDirectory(at: legacyRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for item in leftover {
                let name = item.lastPathComponent
                if name.hasPrefix("staging_") {
                    try? fm.removeItem(at: item)
                } else if isValidReleaseFolder(item) {
                    let manifest = readManifest(in: item)
                    let safeVer = sanitizeVersionFolderName(manifest?.pack_version ?? name)
                    let dst = releasesDirectory.appendingPathComponent(safeVer, isDirectory: true)
                    if fm.fileExists(atPath: dst.path) {
                        try? fm.removeItem(at: item)
                    } else {
                        try? fm.moveItem(at: item, to: dst)
                    }
                }
            }
        }

        // 5. Remove legacy Documents/ShioriMaps folder completely if no user import files remain
        let remaining = (try? fm.contentsOfDirectory(at: legacyRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        if remaining.isEmpty {
            try? fm.removeItem(at: legacyRoot)
        }

        excludeFromCloudBackup(directoryURL: targetRoot)
    }

    /// Removes temporary copies placed by iOS into `Documents/Inbox/` after Share Sheet open-in import.
    nonisolated private static func cleanupInboxCopyIfNeeded(url: URL) {
        let inboxPath = documentsDirectory.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path
        let filePath = url.standardizedFileURL.path
        guard filePath.hasPrefix(inboxPath + "/") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Auto-adopts any raw unzipped release folder placed in legacy `Documents/ShioriMaps/` into the private vault.
    private func adoptDroppedFoldersIfPresent() async {
        let fm = FileManager.default
        let legacyRoot = Self.legacyDocumentsVaultDirectory
        guard fm.fileExists(atPath: legacyRoot.path) else { return }
        guard let items = try? fm.contentsOfDirectory(
            at: legacyRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for item in items {
            let name = item.lastPathComponent
            if name == "releases" || name == "overrides" || name.hasPrefix("staging_") { continue }
            guard Self.isValidReleaseFolder(item) else { continue }
            let manifest = Self.readManifest(in: item)
            let safeVer = Self.sanitizeVersionFolderName(manifest?.pack_version ?? name)
            let dst = Self.releasesDirectory.appendingPathComponent(safeVer, isDirectory: true)
            if !fm.fileExists(atPath: dst.path) {
                try? fm.moveItem(at: item, to: dst)
            } else {
                try? fm.removeItem(at: item)
            }
        }

        let remaining = (try? fm.contentsOfDirectory(at: legacyRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        if remaining.isEmpty {
            try? fm.removeItem(at: legacyRoot)
        }
    }

    private func activeReleaseDirectory() -> URL? {
        if let active = activeReleaseVersion,
           let rel = installedReleases.first(where: { $0.version == active }) {
            return rel.directoryURL
        }
        return installedReleases.first?.directoryURL
    }

    nonisolated private static func isValidReleaseFolder(_ dir: URL) -> Bool {
        let fm = FileManager.default
        let required = ["routing.snet", "basemap.pmtiles", "search.sqlite", "alerts.sqlite"]
        return required.allSatisfy { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
    }

    nonisolated private static func isDeltaPatchFolder(_ dir: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.appendingPathComponent("manifest.json").path) else { return false }
        let modules = ["routing.snet", "basemap.pmtiles", "search.sqlite", "alerts.sqlite", "junctions.spack"]
        return modules.contains { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
    }

    nonisolated private static func locateDeltaPatchRoot(in dir: URL) -> URL? {
        if isDeltaPatchFolder(dir) { return dir }
        if let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for child in children where isDeltaPatchFolder(child) {
                return child
            }
        }
        return nil
    }

    nonisolated private static func locateReleaseRoot(in dir: URL) -> URL? {
        if isValidReleaseFolder(dir) { return dir }
        if let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for child in children where isValidReleaseFolder(child) {
                return child
            }
        }
        return nil
    }

    nonisolated private static func readManifest(in dir: URL) -> SHMapPackManifest? {
        let url = dir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SHMapPackManifest.self, from: data)
    }

    nonisolated private static func verifyManifestChecksums(_ manifest: SHMapPackManifest, in dir: URL) -> Bool {
        guard let files = manifest.files else { return true }
        for (name, entry) in files {
            let fp = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: fp.path) else {
                if name == "junctions.spack" { continue }
                return false
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fp.path),
               let fsz = attrs[.size] as? UInt64, fsz != entry.size {
                return false
            }
            guard let actualSha = sha256Hex(of: fp), actualSha.lowercased() == entry.sha256.lowercased() else {
                return false
            }
        }
        return true
    }

    nonisolated private static func sha256Hex(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = (try? handle.read(upToCount: 1024 * 1024)) ?? Data()
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func extractZipSync(
        zipURL: URL,
        to destination: URL,
        onProgress: @Sendable (Double, String) -> Void
    ) throws {
        #if canImport(ZIPFoundation)
        let archive = try Archive(url: zipURL, accessMode: .read)
        let entries = Array(archive)
        let total = max(entries.count, 1)
        let fm = FileManager.default

        for (index, entry) in entries.enumerated() {
            let outURL = destination.appendingPathComponent(entry.path)
            if entry.type == .directory {
                try fm.createDirectory(at: outURL, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = try archive.extract(entry, to: outURL, bufferSize: 512 * 1024)
            }
            onProgress(Double(index + 1) / Double(total) * 0.92, (entry.path as NSString).lastPathComponent)
        }
        #else
        throw NSError(domain: "ShioriMapVault", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "ZIPFoundation 未啟用，請使用線上更新匯入圖資。"
        ])
        #endif
    }

    /// Deletes installed releases whose manifest format is older than `minimumFormatVersion`
    /// (they can no longer be opened by this app version) to reclaim space.
    private func purgeIncompatibleReleases() {
        for rel in installedReleases {
            let fmt = Self.readManifest(in: rel.directoryURL)?.format_version ?? 0
            if fmt < Self.minimumFormatVersion {
                if rel.version == activeReleaseVersion {
                    activeReleaseVersion = nil
                }
                try? FileManager.default.removeItem(at: rel.directoryURL)
            }
        }
        refreshCatalog()
    }

    nonisolated private static func removeLeftoverStagingFolders() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: vaultRootDirectory, includingPropertiesForKeys: nil) else { return }
        for u in items where u.lastPathComponent.hasPrefix("staging_") {
            try? fm.removeItem(at: u)
        }
    }

    nonisolated private static func uncompressedSize(ofZip url: URL) -> Int64 {
        #if canImport(ZIPFoundation)
        guard let archive = try? Archive(url: url, accessMode: .read) else { return 0 }
        var total: Int64 = 0
        for entry in archive {
            total += Int64(clamping: entry.uncompressedSize)
        }
        return total
        #else
        return 0
        #endif
    }

    nonisolated private static func availableDiskBytes() -> Int64 {
        let values = try? vaultRootDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    }

    nonisolated private static func gbText(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824.0)
    }

    nonisolated private static func sanitizeVersionFolderName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let s = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return s.isEmpty ? "release_\(Int(Date().timeIntervalSince1970))" : s
    }

    nonisolated private static func directorySizeBytes(_ dir: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: UInt64 = 0
        for case let u as URL in enumerator {
            if let sz = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += UInt64(max(0, sz))
            }
        }
        return total
    }

    nonisolated private static func excludeFromCloudBackup(directoryURL: URL) {
        var url = directoryURL
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? url.setResourceValues(resourceValues)
    }
}

// MARK: - Streaming Disk-Backed Module Downloader (Swift 6 Concurrency-Safe)

private final class SHMapModuleDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let destinationURL: URL
    private let originalHost: String?
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Void, any Error>?
    private var moveError: (any Error)?
    private var lastReportTime: TimeInterval = 0
    private var finished = false

    private init(destinationURL: URL, originalHost: String?, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destinationURL = destinationURL
        self.originalHost = originalHost
        self.onProgress = onProgress
    }

    static func download(
        from url: URL,
        to destinationURL: URL,
        bearerToken: String = "",
        keyID: String = "",
        acceptBinaryOctetStream: Bool = false,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let delegate = SHMapModuleDownloader(
            destinationURL: destinationURL,
            originalHost: url.host?.lowercased(),
            onProgress: onProgress
        )
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        req.setValue("Shiori-iOS/2.0", forHTTPHeaderField: "User-Agent")
        if acceptBinaryOctetStream {
            req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        }
        let trimmedTok = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTok.isEmpty {
            req.setValue("Bearer \(trimmedTok)", forHTTPHeaderField: "Authorization")
        }
        let trimmedKeyID = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKeyID.isEmpty {
            for (hk, hv) in SHDeviceIdentityKeychain.signedHeaders(method: "GET", url: url, keyID: trimmedKeyID) {
                req.setValue(hv, forHTTPHeaderField: hk)
            }
        }
        let task = session.downloadTask(with: req)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                delegate.installContinuation(cont)
                task.resume()
            }
        } onCancel: {
            task.cancel()
            session.invalidateAndCancel()
        }
        session.finishTasksAndInvalidate()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var nextReq = request
        if let newHost = request.url?.host?.lowercased(),
           let orig = originalHost,
           newHost != orig {
            nextReq.setValue(nil, forHTTPHeaderField: "Authorization")
            nextReq.setValue(nil, forHTTPHeaderField: "Accept")
        }
        completionHandler(nextReq)
    }

    private func installContinuation(_ cont: CheckedContinuation<Void, any Error>) {
        lock.lock()
        continuation = cont
        lock.unlock()
    }

    private func resumeOnce(with result: Result<Void, any Error>) {
        lock.lock()
        guard !finished, let cont = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        lock.unlock()
        cont.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date.timeIntervalSinceReferenceDate
        lock.lock()
        let shouldReport = (now - lastReportTime >= 0.16) || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite)
        if shouldReport { lastReportTime = now }
        lock.unlock()
        if shouldReport {
            onProgress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            lock.lock()
            moveError = NSError(domain: "ShioriMapDownloader", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "下載失敗（HTTP \(http.statusCode)）"
            ])
            lock.unlock()
            return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: destinationURL)
            try fm.moveItem(at: location, to: destinationURL)
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            resumeOnce(with: .failure(error))
            return
        }
        lock.lock()
        let err = moveError
        lock.unlock()
        if let err {
            resumeOnce(with: .failure(err))
        } else {
            resumeOnce(with: .success(()))
        }
    }
}
