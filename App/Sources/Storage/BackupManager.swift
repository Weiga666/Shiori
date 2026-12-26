import Foundation
import CoreLocation
import SwiftData
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif

public struct SHFavoritePlace: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var title: String
    public var subtitle: String
    public var categoryTag: String  // "住家", "公司", "車聚點", "收藏"
    public var latitude: Double
    public var longitude: Double
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        categoryTag: String,
        latitude: Double,
        longitude: Double,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.categoryTag = categoryTag
        self.latitude = latitude
        self.longitude = longitude
        self.createdAt = createdAt
    }

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Manages `Documents/UserData/` (Local SwiftData `cloudKitDatabase: .none` store, Custom Voice Packs,
/// 1Hz `TripTrackStoreActor` SQLite WAL, and Theme Preferences) with off-main single-file `.sbak` export & restore.
///
/// Stage 5 Option B Hardening (`DATA-02` & `ARCH-02`):
/// - Favorites, Trip summaries, and Camera pass events live in SwiftData (`ShioriSchemaV1` + `SHTripPersistenceActor`).
/// - Before zipping `.sbak`, snapshots SwiftData into `swiftdata_backup_snapshot.json` and checkpoints `trip_blackbox.sqlite` WAL,
///   then runs ZIP compression/extraction on a dedicated background queue so `@MainActor` never stalls and live CoreData `.store`
///   descriptors are never overwritten mid-flight!
@MainActor
@Observable
public final class BackupManager {
    public private(set) var isProcessingBackup: Bool = false
    public private(set) var lastBackupMessage: String?

    private let persistenceActor: SHTripPersistenceActor
    private let trackStore: TripTrackStoreActor
    private let archiveQueue = DispatchQueue(label: "com.personal.shiori.backup", qos: .userInitiated)

    nonisolated public static var userDataDirectory: URL {
        let url = ShioriMapVault.documentsDirectory.appendingPathComponent("UserData", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static var legacyFavoritesFileURL: URL {
        userDataDirectory.appendingPathComponent("favorites.json")
    }

    private static var swiftDataSnapshotURL: URL {
        userDataDirectory.appendingPathComponent("swiftdata_backup_snapshot.json")
    }

    private static var settingsSnapshotURL: URL {
        userDataDirectory.appendingPathComponent("user_settings.json")
    }

    public init(
        modelContainer: ModelContainer,
        trackStore: TripTrackStoreActor
    ) {
        let pActor = SHTripPersistenceActor(modelContainer: modelContainer)
        self.persistenceActor = pActor
        self.trackStore = trackStore

        let legacyURL = Self.legacyFavoritesFileURL
        Task {
            await pActor.migrateLegacyJsonFavoritesIfNeeded(from: legacyURL)
        }
    }

    public func addFavorite(_ place: SHFavoritePlace) {
        let pActor = persistenceActor
        Task {
            await pActor.addFavorite(place)
        }
    }

    public func removeFavorite(id: UUID) {
        let pActor = persistenceActor
        Task {
            await pActor.removeFavorite(id: id)
        }
    }

    // MARK: - Off-Main Single-File `.sbak` Full Local Backup & Restore (`ARCH-02` Fix)

    public func exportBackupArchive() async throws -> URL {
        isProcessingBackup = true
        defer { isProcessingBackup = false }

        // 1. Snapshot SwiftData models & flush 1Hz SQLite WAL safely before archiving
        let payload = await persistenceActor.exportSnapshotPayload()
        await trackStore.checkpointForBackup()

        let defaultsDict = UserDefaults.standard.dictionaryRepresentation().filter { key, _ in
            key.hasPrefix("shiori.")
        }
        let settingsData: Data? = JSONSerialization.isValidJSONObject(defaultsDict)
            ? (try? JSONSerialization.data(withJSONObject: defaultsDict, options: [.prettyPrinted]))
            : nil

        let userDataDir = Self.userDataDirectory
        let sdSnapURL = Self.swiftDataSnapshotURL
        let settingsURL = Self.settingsSnapshotURL
        let queue = archiveQueue

        let outURL = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, any Error>) in
            queue.async {
                do {
                    let payloadData = try JSONEncoder().encode(payload)
                    try payloadData.write(to: sdSnapURL, options: .atomic)
                    if let settingsData {
                        try settingsData.write(to: settingsURL, options: .atomic)
                    }

                    let df = DateFormatter()
                    df.dateFormat = "yyyyMMdd_HHmmss"
                    let targetOut = FileManager.default.temporaryDirectory
                        .appendingPathComponent("Shiori_Backup_\(df.string(from: Date())).sbak")
                    try? FileManager.default.removeItem(at: targetOut)

                    #if canImport(ZIPFoundation)
                    try FileManager.default.zipItem(at: userDataDir, to: targetOut, shouldKeepParent: false)
                    #endif
                    continuation.resume(returning: targetOut)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        lastBackupMessage = "已產生備份檔：\(outURL.lastPathComponent)"
        return outURL
    }

    public func restoreBackupArchive(from incomingURL: URL) async throws {
        isProcessingBackup = true
        defer { isProcessingBackup = false }

        let didAccess = incomingURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { incomingURL.stopAccessingSecurityScopedResource() }
        }

        let userDataDir = Self.userDataDirectory
        let sdSnapURL = Self.swiftDataSnapshotURL
        let legacyFavURL = Self.legacyFavoritesFileURL
        let settingsURL = Self.settingsSnapshotURL
        let queue = archiveQueue

        let restoredPayload: SHSwiftDataBackupPayload? = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("sbak_restore_\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: staging) }

                do {
                    #if canImport(ZIPFoundation)
                    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                    try FileManager.default.unzipItem(at: incomingURL, to: staging)

                    let contents = try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
                    for item in contents {
                        let name = item.lastPathComponent
                        // Never overwrite live open SwiftData `.store` / `-wal` / `-shm` mmap files directly!
                        // SwiftData entities are restored cleanly via `swiftdata_backup_snapshot.json` upsert below.
                        if name.hasPrefix("shiori_swiftdata.store") || name.hasSuffix("_swiftdata.store") {
                            continue
                        }
                        let dst = userDataDir.appendingPathComponent(name)
                        try? FileManager.default.removeItem(at: dst)
                        try FileManager.default.copyItem(at: item, to: dst)
                    }
                    #endif

                    if let data = try? Data(contentsOf: sdSnapURL),
                       let decoded = try? JSONDecoder().decode(SHSwiftDataBackupPayload.self, from: data) {
                        continuation.resume(returning: decoded)
                    } else {
                        continuation.resume(returning: nil)
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        await trackStore.reopenAfterRestore()

        if let payload = restoredPayload {
            await persistenceActor.importSnapshotPayload(payload)
        } else {
            await persistenceActor.migrateLegacyJsonFavoritesIfNeeded(from: legacyFavURL)
        }

        if let jsonData = try? Data(contentsOf: settingsURL),
           let dict = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            if dict["shiori.voice.mediaVolume"] == nil && dict["shiori.voice.volume"] != nil {
                UserDefaults.standard.removeObject(forKey: "shiori.voice.mediaVolume")
            }
            if dict["shiori.voice.audio.phoneCallVolume"] == nil &&
                (dict["shiori.voice.audio.phoneCallBehavior"] != nil || dict["shiori.voice.audio.playVoiceDuringCall"] != nil) {
                UserDefaults.standard.removeObject(forKey: "shiori.voice.audio.phoneCallVolume")
            }
            for (k, v) in dict where k.hasPrefix("shiori.") {
                UserDefaults.standard.set(v, forKey: k)
            }
        }

        lastBackupMessage = "已成功還原完整備份（SwiftData 收藏與戰報、自訂語音包與 1Hz 軌跡黑盒子）"
    }
}
