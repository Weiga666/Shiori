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
    public let stats: Stats?
    public let files: [String: FileEntry]?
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

    public enum State: Sendable, Equatable {
        case notInstalled
        case extracting(progress: Double, currentEntry: String)
        case mounting
        case ready(SHInstalledMapInfo)
        case failed(String)
    }

    private struct ActivePointer: Codable, Sendable {
        var activeReleaseVersion: String
        var alertsOverrideFile: String?
        var junctionsOverrideFile: String?
    }

    public private(set) var state: State = .notInstalled
    public private(set) var installedReleases: [SHInstalledMapRelease] = []
    public private(set) var activeReleaseVersion: String?
    public private(set) var activeAlertsOverrideFile: String?
    public private(set) var activeJunctionsOverrideFile: String?
    public private(set) var tileVersionStamp: String = "0"
    public private(set) var detectedImportFiles: [URL] = []

    private let ioQueue = DispatchQueue(label: "com.personal.shiori.mapvault", qos: .userInitiated)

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

    public init() {}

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

        // Detect dropped .smap / .spack / alerts*.sqlite in Documents root or Documents/ShioriMaps
        var found: [URL] = []
        for folder in [Self.documentsDirectory, Self.vaultRootDirectory] {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for u in items {
                let ext = u.pathExtension.lowercased()
                let lower = u.lastPathComponent.lowercased()
                if ext == "smap" || ext == "spack" || (ext == "sqlite" && lower.contains("alert")) {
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

    // MARK: - Manual Import Entry Points (Files App / Share Sheet Open-In)

    /// Unified importer accepting `.smap` (full map pack), `alerts.sqlite`, or `junctions.spack`.
    public func importFile(from incomingURL: URL) async {
        let ext = incomingURL.pathExtension.lowercased()
        if ext == "spack" {
            await importJunctionPack(from: incomingURL)
        } else if ext == "sqlite" {
            await importAlertsPatch(from: incomingURL)
        } else if ext == "smap" {
            await importMapPack(from: incomingURL)
        } else {
            state = .failed("不支援的檔案類型（.\(ext)）。圖資包請使用 .smap、測速更新請使用 .sqlite、路口圖請使用 .spack。")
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

            // Locate extracted root (supports both flat `.smap` and single nested folder)
            let extractedRoot = Self.locateReleaseRoot(in: stagingDir)
            guard let validRoot = extractedRoot else {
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

    nonisolated private static func isValidReleaseFolder(_ dir: URL) -> Bool {
        let fm = FileManager.default
        let required = ["routing.snet", "basemap.pmtiles", "search.sqlite", "alerts.sqlite"]
        return required.allSatisfy { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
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
