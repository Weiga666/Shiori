import Foundation
import CryptoKit
import ShioriMapCoreSwift
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif

public struct SHMapPackManifest: Codable, Sendable, Equatable {
    public struct FileEntry: Codable, Sendable, Equatable {
        public let size: UInt64
        public let sha256: String
        public let url: String?

        public init(size: UInt64, sha256: String, url: String? = nil) {
            self.size = size
            self.sha256 = sha256
            self.url = url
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
    public var id: String { fileName }
    public let fileName: String
    public let sizeBytes: UInt64
    public let sha256: String
    public let downloadURL: URL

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

/// Manages versioned Shiori offline map packs (`Documents/ShioriMaps/releases/<ver>/`),
/// cross-version hot-updatable modules (`overrides/alerts/` & `overrides/junctions/`),
/// SHA-256 verification, atomic `active.json` rollback, and lock-free RCU hot-swapping.
@MainActor
@Observable
public final class ShioriMapVault {
    /// Map pack format 3 = normalized ShioriMaster schema v2 (SNET0002, readable camera types).
    nonisolated public static let minimumFormatVersion = 3
    nonisolated public static let defaultUpdateFeedURLString = "https://github.com/Weiga666/Shiori/releases/download/map-latest/manifest.json"
    nonisolated private static let updateFeedDefaultsKey = "shiori.map.updateFeedURL"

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

    nonisolated public static var vaultRootDirectory: URL {
        let u = documentsDirectory.appendingPathComponent("ShioriMaps", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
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
        self.mapUpdateFeedURLString = (saved?.isEmpty == false) ? saved! : Self.defaultUpdateFeedURLString
    }

    public func resetUpdateFeedURLToDefault() {
        mapUpdateFeedURLString = Self.defaultUpdateFeedURLString
    }

    /// Scans `Documents/ShioriMaps/` (including Finder-dropped raw release folders & `.smap` archives) and mounts active pack.
    public func checkAndMountExistingMap() async {
        Self.excludeFromCloudBackup(directoryURL: Self.vaultRootDirectory)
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

        // Detect dropped .smap / .spack / .pmtiles / .snet / *.sqlite in Documents root or Documents/ShioriMaps
        var found: [URL] = []
        for folder in [Self.documentsDirectory, Self.vaultRootDirectory] {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for u in items {
                let ext = u.pathExtension.lowercased()
                let lower = u.lastPathComponent.lowercased()
                if ext == "smap" || ext == "spack" || ext == "pmtiles" || ext == "snet"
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

    // MARK: - Direct Online Delta OTA Map Updates (Per-Module SHA-256 Diff + Zero-Copy APFS Reuse)

    /// Checks remote `manifest.json` (< 2 KB) and computes the exact per-module diff so ONLY changed files are downloaded.
    public func checkForOnlineMapUpdate(silent: Bool = false) async {
        switch onlineUpdateState {
        case .downloading, .installing:
            return
        default:
            break
        }

        let trimmed = mapUpdateFeedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let feedURL = URL(string: trimmed),
              let scheme = feedURL.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            if !silent {
                onlineUpdateState = .failed("更新來源網址格式無效，請確認為 http:// 或 https:// 開頭的 manifest.json 網址。")
            }
            return
        }

        if !silent {
            onlineUpdateState = .checking
        }

        do {
            var req = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue("Shiori-iOS/2.0", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                if !silent {
                    onlineUpdateState = .failed("無法連線至圖資更新伺服器（HTTP \(code)）。")
                }
                return
            }

            let remoteManifest = try JSONDecoder().decode(SHMapPackManifest.self, from: data)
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
            let baseURL = feedURL.deletingLastPathComponent()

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
                var canReuse = false
                if let dir = activeDir {
                    let localFile = dir.appendingPathComponent(name)
                    if fm.fileExists(atPath: localFile.path),
                       let attrs = try? fm.attributesOfItem(atPath: localFile.path),
                       let localSize = attrs[.size] as? UInt64,
                       localSize == entry.size,
                       let localSha = localManifest?.files?[name]?.sha256,
                       localSha.lowercased() == entry.sha256.lowercased() {
                        canReuse = true
                    }
                }

                if canReuse {
                    reused.append(name)
                    savedBytes += entry.size
                } else {
                    let dlURL = entry.url.flatMap(URL.init(string:)) ?? baseURL.appendingPathComponent(name)
                    toDownload.append(SHMapModuleDelta(
                        fileName: name,
                        sizeBytes: entry.size,
                        sha256: entry.sha256,
                        downloadURL: dlURL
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
                    manifestData: data,
                    modulesToDownload: toDownload,
                    modulesReused: reused,
                    totalDownloadBytes: totalDownloadBytes,
                    savedBytes: savedBytes,
                    isInitialInstall: isInitialInstall
                )
                onlineUpdateState = .available(plan)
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

    /// Streams ONLY the changed modules directly to staging, verifies SHA-256, APFS-clones unchanged modules, and RCU hot-swaps!
    public func installOnlineMapUpdate() async {
        guard case .available(let plan) = onlineUpdateState else { return }
        guard activeDownloadTask == nil else { return }

        Self.removeLeftoverStagingFolders()
        let requiredBytes = Int64(plan.totalDownloadBytes) + 250 * 1024 * 1024
        if Self.availableDiskBytes() < requiredBytes {
            purgeIncompatibleReleases()
        }
        let availableBytes = Self.availableDiskBytes()
        if availableBytes < requiredBytes {
            onlineUpdateState = .failed("手機儲存空間不足：此次差異更新需要約 \(Self.gbText(requiredBytes))，目前可用 \(Self.gbText(availableBytes))。")
            return
        }

        let stagingDir = Self.vaultRootDirectory.appendingPathComponent("staging_\(UUID().uuidString)", isDirectory: true)
        let activeDir = activeReleaseDirectory()
        let totalBytes = max(Int64(1), Int64(plan.totalDownloadBytes))

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeDownloadTask = nil }
            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                var completedBytes: Int64 = 0

                for (idx, mod) in plan.modulesToDownload.enumerated() {
                    try Task.checkCancellation()
                    let dstFile = stagingDir.appendingPathComponent(mod.fileName)
                    let label = "\(mod.fileName) (\(idx + 1)/\(plan.modulesToDownload.count))"
                    let priorCompleted = completedBytes

                    self.onlineUpdateState = .downloading(
                        progress: Double(priorCompleted) / Double(totalBytes),
                        currentModule: label,
                        downloadedBytes: priorCompleted,
                        totalBytes: totalBytes
                    )

                    try await SHMapModuleDownloader.download(
                        from: mod.downloadURL,
                        to: dstFile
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
                    self.onlineUpdateState = .installing("校驗 \(mod.fileName) SHA-256 完整性...")
                    let expectedSha = mod.sha256.lowercased()
                    let queue = self.ioQueue
                    let actualSha: String? = await withCheckedContinuation { continuation in
                        queue.async {
                            continuation.resume(returning: Self.sha256Hex(of: dstFile))
                        }
                    }
                    guard actualSha?.lowercased() == expectedSha else {
                        throw NSError(domain: "ShioriMapVault", code: -2, userInfo: [
                            NSLocalizedDescriptionKey: "\(mod.fileName) SHA-256 校驗失敗，請重新下載。"
                        ])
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
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: stagingDir)
                self.onlineUpdateState = .available(plan)
            } catch {
                try? FileManager.default.removeItem(at: stagingDir)
                if (error as NSError).code == NSURLErrorCancelled {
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
        if ext == "spack" {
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

        let bundle = SHMapBundlePaths(
            basemapPMTiles: baseDir.appendingPathComponent("basemap.pmtiles"),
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

    /// Auto-adopts any raw unzipped release folder placed directly in `Documents/ShioriMaps/` via USB Finder File Sharing.
    private func adoptDroppedFoldersIfPresent() async {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: Self.vaultRootDirectory,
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
            }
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
            NSLocalizedDescriptionKey: "ZIPFoundation 未啟用，請透過 Finder 直接複製解壓後的版本資料夾至 Documents/ShioriMaps。"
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
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Void, any Error>?
    private var moveError: (any Error)?
    private var lastReportTime: TimeInterval = 0
    private var finished = false

    private init(destinationURL: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    static func download(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let delegate = SHMapModuleDownloader(destinationURL: destinationURL, onProgress: onProgress)
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        req.setValue("Shiori-iOS/2.0", forHTTPHeaderField: "User-Agent")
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
