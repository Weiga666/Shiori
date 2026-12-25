import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Resolved iOS App update candidate (Contract A: `osm/manifest.json` `latest_app` + encrypted `app_update.json` fallback).
public struct SHAppUpdateRelease: Sendable, Equatable {
    public let version: String
    public let build: Int
    public let releasedAt: String?
    public let notes: String
    public let downloadURL: URL?
    public let isFromOnlineManifest: Bool

    public var versionBadge: String {
        "v\(version) (Build \(build))"
    }
}

/// Bundled offline fallback metadata (`App/Resources/app_update.json`).
/// Public-repo safe: `download_url_enc` stores the AES-256-GCM encrypted folder URL via `SHMapFeedCrypto`.
public struct SHBundledAppUpdateFallback: Codable, Sendable, Equatable {
    public let schema_version: Int?
    public let version: String
    public let build: Int
    public let released_at: String?
    public let notes: String?
    public let download_url_enc: String?
}

/// Manages zero-extra-quota iOS App update detection piggybacked onto `osm/manifest.json` (`latest_app`),
/// with AES-256-GCM encrypted `App/Resources/app_update.json` fallback, version/build comparison,
/// per-version "Skip This Version" persistence, and 1-tap Google Drive launcher.
@MainActor
@Observable
public final class SHAppUpdateService {
    private static let skippedBuildKey = "shiori.appUpdate.skippedBuild"
    private static let skippedVersionKey = "shiori.appUpdate.skippedVersion"
    private static let cachedLatestAppDataKey = "shiori.appUpdate.cachedLatestApp.v1"

    /// Defense-in-depth encrypted fallback matching `App/Resources/app_update.json` (zero plaintext Drive URL in repo).
    private static let compiledEncryptedFallbackURL =
        "SHURL001.b9HiNGeagRYzjXB4I2zCjfCJRWiS9hAWEr4a5iyP+r5snMlNtqx1ZuHVT5hOH2CROXaB4/91X9u07W07Di5Oo5mliO+8/+u9XczTc1Imee0teLiPlU+LHwFiVkotNOcMcR8xOg=="

    public let currentVersion: String
    public let currentBuild: Int

    public private(set) var availableUpdate: SHAppUpdateRelease?
    public private(set) var isChecking: Bool = false
    public private(set) var lastCheckedAt: Date?
    public private(set) var lastStatusMessage: String?
    public private(set) var skippedBuild: Int
    public private(set) var skippedVersion: String
    /// Controls one-time launch prompt visibility without repeatedly nagging in the same session.
    public var isPresentingUpdateSheet: Bool = false
    @ObservationIgnored private var didPromptThisSessionForBuild: Int?

    public init(
        currentVersion: String? = nil,
        currentBuild: Int? = nil
    ) {
        let bundleVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "3.1.31"
        let bundleBuildStr = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "42"
        self.currentVersion = currentVersion ?? bundleVersion
        self.currentBuild = currentBuild ?? (Int(bundleBuildStr) ?? 42)
        self.skippedBuild = UserDefaults.standard.integer(forKey: Self.skippedBuildKey)
        self.skippedVersion = UserDefaults.standard.string(forKey: Self.skippedVersionKey) ?? ""

        // Evaluate cached manifest release or bundled offline fallback on init
        if let cachedData = UserDefaults.standard.data(forKey: Self.cachedLatestAppDataKey),
           let cached = try? JSONDecoder().decode(SHMapPackManifest.LatestAppInfo.self, from: cachedData) {
            ingestManifestUpdate(cached, triggerPromptIfEligible: false)
        } else {
            evaluateBundledFallbackIfNewer(triggerPromptIfEligible: false)
        }
    }

    /// Decrypted fallback Google Drive folder URL (resolved at runtime from `App/Resources/app_update.json`).
    public var fallbackDownloadURL: URL? {
        if let bundled = Self.loadBundledFallback(),
           let enc = bundled.download_url_enc,
           let url = Self.resolveDownloadURL(plain: nil, encrypted: enc) {
            return url
        }
        return Self.resolveDownloadURL(plain: nil, encrypted: Self.compiledEncryptedFallbackURL)
    }

    public var isCurrentUpdateSkipped: Bool {
        guard let update = availableUpdate else { return false }
        return update.build <= skippedBuild &&
            Self.compareSemanticVersions(update.version, skippedVersion) <= 0
    }

    public var shouldShowUpdateBadge: Bool {
        availableUpdate != nil && !isCurrentUpdateSkipped
    }

    /// Contract A comparison: newer when `remoteBuild > currentBuild` OR semantic `remoteVersion > currentVersion`.
    nonisolated public static func isRemoteNewer(
        remoteVersion: String,
        remoteBuild: Int,
        currentVersion: String,
        currentBuild: Int
    ) -> Bool {
        if remoteBuild > currentBuild {
            return true
        }
        return compareSemanticVersions(remoteVersion, currentVersion) > 0
    }

    /// Compares dot-separated numeric semantic versions (`"3.2.0"` vs `"3.1.31"` -> `+1`).
    nonisolated public static func compareSemanticVersions(_ lhs: String, _ rhs: String) -> Int {
        func parse(_ raw: String) -> [Int] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
                ? String(trimmed.dropFirst())
                : trimmed
            let core = stripped.split(separator: "-", maxSplits: 1).first.map(String.init) ?? stripped
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parse(lhs)
        let b = parse(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv {
                return av > bv ? 1 : -1
            }
        }
        return 0
    }

    nonisolated public static func resolveDownloadURL(plain: String?, encrypted: String?) -> URL? {
        if let plain = plain?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plain.isEmpty,
           let url = URL(string: plain),
           let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            return url
        }
        if let enc = encrypted?.trimmingCharacters(in: .whitespacesAndNewlines),
           !enc.isEmpty,
           let decrypted = try? SHMapFeedCrypto.decryptArmoredString(enc),
           let url = URL(string: decrypted),
           let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            return url
        }
        return nil
    }

    nonisolated public static func loadBundledFallback() -> SHBundledAppUpdateFallback? {
        guard let url = Bundle.main.url(forResource: "app_update", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(SHBundledAppUpdateFallback.self, from: data)
    }

    /// Ingests `latest_app` piggybacked from `ShioriMapVault`'s `osm/manifest.json` fetch (zero extra API quota).
    public func ingestManifestUpdate(
        _ latestApp: SHMapPackManifest.LatestAppInfo?,
        triggerPromptIfEligible: Bool = true
    ) {
        lastCheckedAt = Date()
        guard let latestApp else {
            evaluateBundledFallbackIfNewer(triggerPromptIfEligible: triggerPromptIfEligible)
            return
        }
        if let encoded = try? JSONEncoder().encode(latestApp) {
            UserDefaults.standard.set(encoded, forKey: Self.cachedLatestAppDataKey)
        }
        let resolvedURL = Self.resolveDownloadURL(
            plain: latestApp.download_url,
            encrypted: latestApp.download_url_enc
        ) ?? fallbackDownloadURL

        if Self.isRemoteNewer(
            remoteVersion: latestApp.version,
            remoteBuild: latestApp.build,
            currentVersion: currentVersion,
            currentBuild: currentBuild
        ) {
            let release = SHAppUpdateRelease(
                version: latestApp.version,
                build: latestApp.build,
                releasedAt: latestApp.released_at,
                notes: (latestApp.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? latestApp.notes!.trimmingCharacters(in: .whitespacesAndNewlines)
                    : "已有新版 Shiori OSM .ipa 可供安裝更新。",
                downloadURL: resolvedURL,
                isFromOnlineManifest: true
            )
            availableUpdate = release
            lastStatusMessage = "發現新版本 \(release.versionBadge)"
            if triggerPromptIfEligible && !isCurrentUpdateSkipped && didPromptThisSessionForBuild != release.build {
                didPromptThisSessionForBuild = release.build
                isPresentingUpdateSheet = true
            }
        } else {
            availableUpdate = nil
            lastStatusMessage = "目前已是最新版本（v\(currentVersion) Build \(currentBuild)）"
        }
    }

    private func evaluateBundledFallbackIfNewer(triggerPromptIfEligible: Bool) {
        guard let bundled = Self.loadBundledFallback() else {
            if availableUpdate == nil {
                lastStatusMessage = "目前已是最新版本（v\(currentVersion) Build \(currentBuild)）"
            }
            return
        }
        if Self.isRemoteNewer(
            remoteVersion: bundled.version,
            remoteBuild: bundled.build,
            currentVersion: currentVersion,
            currentBuild: currentBuild
        ) {
            let release = SHAppUpdateRelease(
                version: bundled.version,
                build: bundled.build,
                releasedAt: bundled.released_at,
                notes: bundled.notes ?? "已有新版 Shiori OSM .ipa 可供安裝更新。",
                downloadURL: Self.resolveDownloadURL(plain: nil, encrypted: bundled.download_url_enc) ?? fallbackDownloadURL,
                isFromOnlineManifest: false
            )
            availableUpdate = release
            lastStatusMessage = "發現新版本 \(release.versionBadge)"
            if triggerPromptIfEligible && !isCurrentUpdateSkipped && didPromptThisSessionForBuild != release.build {
                didPromptThisSessionForBuild = release.build
                isPresentingUpdateSheet = true
            }
        } else if availableUpdate == nil {
            lastStatusMessage = "目前已是最新版本（v\(currentVersion) Build \(currentBuild)）"
        }
    }

    /// Manual check triggered from Settings: piggybacks on `ShioriMapVault` manifest check when configured,
    /// otherwise evaluates the bundled encrypted fallback cleanly.
    public func checkForUpdateManually(using mapVault: ShioriMapVault) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        if mapVault.hasConfiguredPrivateFeed {
            await mapVault.checkForOnlineMapUpdate(silent: true, autoInstallIfSmall: false)
            if let manifest = mapVault.lastResolvedRemoteManifest {
                ingestManifestUpdate(manifest.latest_app, triggerPromptIfEligible: false)
                if availableUpdate != nil && !isCurrentUpdateSkipped {
                    isPresentingUpdateSheet = true
                }
                return
            }
            lastCheckedAt = Date()
            lastStatusMessage = "無法連線檢查更新，可直接前往 Google Drive 資料夾確認。"
        } else {
            evaluateBundledFallbackIfNewer(triggerPromptIfEligible: false)
            lastCheckedAt = Date()
            if availableUpdate == nil {
                lastStatusMessage = "尚未匯入圖資更新憑證 (.skey)；可直接前往 Google Drive 下載資料夾查看新版。"
            }
        }
    }

    public func skipCurrentAvailableUpdate() {
        guard let update = availableUpdate else { return }
        skippedBuild = update.build
        skippedVersion = update.version
        UserDefaults.standard.set(skippedBuild, forKey: Self.skippedBuildKey)
        UserDefaults.standard.set(skippedVersion, forKey: Self.skippedVersionKey)
        isPresentingUpdateSheet = false
    }

    public func clearSkippedVersion() {
        skippedBuild = 0
        skippedVersion = ""
        UserDefaults.standard.removeObject(forKey: Self.skippedBuildKey)
        UserDefaults.standard.removeObject(forKey: Self.skippedVersionKey)
    }

    @discardableResult
    public func openDownloadFolder() -> Bool {
        guard let url = availableUpdate?.downloadURL ?? fallbackDownloadURL else {
            return false
        }
        #if canImport(UIKit)
        UIApplication.shared.open(url)
        return true
        #else
        return false
        #endif
    }
}
