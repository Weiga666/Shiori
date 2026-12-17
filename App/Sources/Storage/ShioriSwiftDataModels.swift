import Foundation
@preconcurrency import SwiftData
import CoreLocation
import ShioriMapCoreSwift

// MARK: - SwiftData Schema V1 (100% Local `cloudKitDatabase: .none` — Free Apple ID & SideStore Safe)

@Model
public final class SHFavoritePlaceModel {
    @Attribute(.unique) public var placeID: UUID
    #Index<SHFavoritePlaceModel>([\.createdAt], [\.categoryTag, \.createdAt])

    public var title: String
    public var subtitle: String
    public var categoryTag: String
    public var latitude: Double
    public var longitude: Double
    public var createdAt: Date

    public init(
        placeID: UUID = UUID(),
        title: String,
        subtitle: String,
        categoryTag: String,
        latitude: Double,
        longitude: Double,
        createdAt: Date = .now
    ) {
        self.placeID = placeID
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

    public func toSnapshot() -> SHFavoritePlace {
        SHFavoritePlace(
            id: placeID,
            title: title,
            subtitle: subtitle,
            categoryTag: categoryTag,
            latitude: latitude,
            longitude: longitude,
            createdAt: createdAt
        )
    }
}

@Model
public final class SHTripRecordModel {
    @Attribute(.unique) public var tripID: String
    #Index<SHTripRecordModel>([\.startTime])

    public var modeLabel: String
    /// Stored as raw `Int` instead of enum to avoid SwiftData `#Predicate` enum pitfall.
    public var vehicleRaw: Int
    public var destinationTitle: String?
    public var startTime: Date
    public var endTime: Date
    public var totalDistanceMeters: Double
    public var maxSpeedKmh: Double
    public var cameraPassCount: Int
    public var overspeedCount: Int

    @Relationship(deleteRule: .cascade, inverse: \SHCameraPassEventModel.trip)
    public var cameraPasses: [SHCameraPassEventModel] = []

    public init(
        tripID: String,
        modeLabel: String,
        vehicleRaw: Int,
        destinationTitle: String?,
        startTime: Date,
        endTime: Date,
        totalDistanceMeters: Double = 0,
        maxSpeedKmh: Double = 0,
        cameraPassCount: Int = 0,
        overspeedCount: Int = 0
    ) {
        self.tripID = tripID
        self.modeLabel = modeLabel
        self.vehicleRaw = vehicleRaw
        self.destinationTitle = destinationTitle
        self.startTime = startTime
        self.endTime = endTime
        self.totalDistanceMeters = totalDistanceMeters
        self.maxSpeedKmh = maxSpeedKmh
        self.cameraPassCount = cameraPassCount
        self.overspeedCount = overspeedCount
    }

    public var vehicle: SHVehicleMode {
        SHVehicleMode(rawValue: UInt8(clamping: vehicleRaw)) ?? .car
    }

    public func toSummary() -> SHTripSummary {
        SHTripSummary(
            id: tripID,
            modeLabel: modeLabel,
            vehicle: vehicle,
            destinationTitle: destinationTitle,
            startTime: startTime,
            endTime: endTime,
            totalDistanceMeters: totalDistanceMeters,
            maxSpeedKmh: maxSpeedKmh,
            cameraPassCount: cameraPassCount,
            overspeedCount: overspeedCount
        )
    }
}

@Model
public final class SHCameraPassEventModel {
    @Attribute(.unique) public var eventID: String
    #Index<SHCameraPassEventModel>([\.tripID, \.timestamp])

    public var tripID: String
    public var cameraID: Int32
    public var latitude: Double
    public var longitude: Double
    public var timestamp: Date
    public var passSpeedKmh: Double
    public var speedLimitKmh: Int
    public var speedDeltaKmh: Double
    public var isSectionAverage: Bool

    public var trip: SHTripRecordModel?

    public init(
        eventID: String,
        tripID: String,
        cameraID: Int32,
        latitude: Double,
        longitude: Double,
        timestamp: Date,
        passSpeedKmh: Double,
        speedLimitKmh: Int,
        speedDeltaKmh: Double,
        isSectionAverage: Bool,
        trip: SHTripRecordModel? = nil
    ) {
        self.eventID = eventID
        self.tripID = tripID
        self.cameraID = cameraID
        self.latitude = latitude
        self.longitude = longitude
        self.timestamp = timestamp
        self.passSpeedKmh = passSpeedKmh
        self.speedLimitKmh = speedLimitKmh
        self.speedDeltaKmh = speedDeltaKmh
        self.isSectionAverage = isSectionAverage
        self.trip = trip
    }

    public func toSnapshot() -> SHRecordedCameraPass {
        SHRecordedCameraPass(
            id: eventID,
            cameraID: cameraID,
            latitude: latitude,
            longitude: longitude,
            timestamp: timestamp,
            passSpeedKmh: passSpeedKmh,
            speedLimitKmh: speedLimitKmh,
            speedDeltaKmh: speedDeltaKmh,
            isSectionAverage: isSectionAverage
        )
    }
}

@Model
public final class SHFavoriteFolderModel {
    @Attribute(.unique) public var folderID: UUID
    #Index<SHFavoriteFolderModel>([\.createdAt])

    public var name: String
    public var iconName: String
    public var createdAt: Date

    public init(
        folderID: UUID = UUID(),
        name: String,
        iconName: String = "folder.fill",
        createdAt: Date = .now
    ) {
        self.folderID = folderID
        self.name = name
        self.iconName = iconName
        self.createdAt = createdAt
    }
}

@Model
public final class SHRecentSearchModel {
    @Attribute(.unique) public var searchID: UUID
    #Index<SHRecentSearchModel>([\.searchedAt])

    public var queryText: String
    public var title: String
    public var address: String
    public var latitude: Double
    public var longitude: Double
    public var searchedAt: Date

    public init(
        searchID: UUID = UUID(),
        queryText: String,
        title: String,
        address: String,
        latitude: Double,
        longitude: Double,
        searchedAt: Date = .now
    ) {
        self.searchID = searchID
        self.queryText = queryText
        self.title = title
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.searchedAt = searchedAt
    }

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

public enum ShioriSchemaV1: VersionedSchema {
    nonisolated(unsafe) public static let versionIdentifier = Schema.Version(1, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [
            SHFavoritePlaceModel.self,
            SHFavoriteFolderModel.self,
            SHRecentSearchModel.self,
            SHTripRecordModel.self,
            SHCameraPassEventModel.self
        ]
    }
}

public enum ShioriMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] {
        [ShioriSchemaV1.self]
    }

    public static var stages: [MigrationStage] {
        []
    }
}

// MARK: - Container Factory (Explicit `cloudKitDatabase: .none`)

public enum ShioriDataContainerFactory {
    public static var storeFileURL: URL {
        BackupManager.userDataDirectory.appendingPathComponent("shiori_swiftdata.store")
    }

    public static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema([
            SHFavoritePlaceModel.self,
            SHFavoriteFolderModel.self,
            SHRecentSearchModel.self,
            SHTripRecordModel.self,
            SHCameraPassEventModel.self
        ])
        let config: ModelConfiguration
        if inMemory {
            config = ModelConfiguration(
                "ShioriPreviewStore",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        } else {
            config = ModelConfiguration(
                "ShioriLocalStore",
                schema: schema,
                url: storeFileURL,
                cloudKitDatabase: .none // CRITICAL: Zero paid iCloud/CloudKit entitlement!
            )
        }
        return try ModelContainer(
            for: schema,
            configurations: [config]
        )
    }

    @MainActor
    public static func makePreviewContainer() -> ModelContainer {
        let container = (try? makeContainer(inMemory: true)) ?? {
            fatalError("Failed to create in-memory SwiftData preview container")
        }()
        let ctx = container.mainContext
        let sampleFav = SHFavoritePlaceModel(
            title: "台北 101 大樓",
            subtitle: "台北市信義區信義路五段7號",
            categoryTag: "收藏",
            latitude: 25.033964,
            longitude: 121.564468
        )
        let sampleTrip = SHTripRecordModel(
            tripID: "preview-trip-001",
            modeLabel: "導航行程",
            vehicleRaw: Int(SHVehicleMode.bigBike.rawValue),
            destinationTitle: "北宜公路坪林茶業博物館",
            startTime: Date().addingTimeInterval(-2400),
            endTime: Date(),
            totalDistanceMeters: 31_450,
            maxSpeedKmh: 76.4,
            cameraPassCount: 3,
            overspeedCount: 0
        )
        let sampleCam = SHCameraPassEventModel(
            eventID: UUID().uuidString,
            tripID: "preview-trip-001",
            cameraID: 108,
            latitude: 24.9562,
            longitude: 121.6321,
            timestamp: Date().addingTimeInterval(-1200),
            passSpeedKmh: 38.2,
            speedLimitKmh: 40,
            speedDeltaKmh: -1.8,
            isSectionAverage: true,
            trip: sampleTrip
        )
        ctx.insert(sampleFav)
        ctx.insert(sampleTrip)
        ctx.insert(sampleCam)
        try? ctx.save()
        return container
    }
}

// MARK: - Serializable Snapshot for Atomic `.sbak` Backup & Restore

public struct SHSwiftDataBackupPayload: Codable, Sendable {
    public struct StoredCameraPassDTO: Codable, Sendable {
        public let eventID: String
        public let tripID: String
        public let cameraID: Int32
        public let latitude: Double
        public let longitude: Double
        public let timestamp: Date
        public let passSpeedKmh: Double
        public let speedLimitKmh: Int
        public let speedDeltaKmh: Double
        public let isSectionAverage: Bool
    }

    public let favorites: [SHFavoritePlace]
    public let trips: [SHTripSummary]
    public let cameraPasses: [StoredCameraPassDTO]
}

// MARK: - Background `@ModelActor` (Zero `@Model` Crossing Actor Boundaries)

@ModelActor
public actor SHTripPersistenceActor {

    /// One-time seamless import of legacy `favorites.json` into SwiftData `#Unique` store.
    public func migrateLegacyJsonFavoritesIfNeeded(from legacyFileURL: URL) {
        guard FileManager.default.fileExists(atPath: legacyFileURL.path(percentEncoded: false)),
              let data = try? Data(contentsOf: legacyFileURL),
              let legacyItems = try? JSONDecoder().decode([SHFavoritePlace].self, from: data),
              !legacyItems.isEmpty else {
            return
        }
        for item in legacyItems {
            modelContext.insert(SHFavoritePlaceModel(
                placeID: item.id,
                title: item.title,
                subtitle: item.subtitle,
                categoryTag: item.categoryTag,
                latitude: item.latitude,
                longitude: item.longitude,
                createdAt: item.createdAt
            ))
        }
        try? modelContext.save()
        try? FileManager.default.removeItem(at: legacyFileURL)
    }

    public func addFavorite(_ place: SHFavoritePlace) {
        modelContext.insert(SHFavoritePlaceModel(
            placeID: place.id,
            title: place.title,
            subtitle: place.subtitle,
            categoryTag: place.categoryTag,
            latitude: place.latitude,
            longitude: place.longitude,
            createdAt: place.createdAt
        ))
        try? modelContext.save()
    }

    public func removeFavorite(id: UUID) {
        let targetID = id
        var desc = FetchDescriptor<SHFavoritePlaceModel>(
            predicate: #Predicate { $0.placeID == targetID }
        )
        desc.fetchLimit = 1
        if let found = try? modelContext.fetch(desc).first {
            modelContext.delete(found)
            try? modelContext.save()
        }
    }

    public func fetchFavorites() -> [SHFavoritePlace] {
        let desc = FetchDescriptor<SHFavoritePlaceModel>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        let models = (try? modelContext.fetch(desc)) ?? []
        return models.map { $0.toSnapshot() }
    }

    public func insertTripHeader(
        id: String,
        modeLabel: String,
        vehicle: SHVehicleMode,
        destinationTitle: String?,
        startTime: TimeInterval
    ) {
        let start = Date(timeIntervalSince1970: startTime)
        let record = SHTripRecordModel(
            tripID: id,
            modeLabel: modeLabel,
            vehicleRaw: Int(vehicle.rawValue),
            destinationTitle: destinationTitle,
            startTime: start,
            endTime: start
        )
        modelContext.insert(record)
        try? modelContext.save()
    }

    public func appendCameraPass(
        tripID: String,
        event: SHVirtualGateEvent,
        isSectionAvg: Bool
    ) {
        let targetTripID = tripID
        var tripDesc = FetchDescriptor<SHTripRecordModel>(
            predicate: #Predicate { $0.tripID == targetTripID }
        )
        tripDesc.fetchLimit = 1
        let parentTrip = try? modelContext.fetch(tripDesc).first

        let passModel = SHCameraPassEventModel(
            eventID: event.id.uuidString,
            tripID: tripID,
            cameraID: event.cameraID,
            latitude: event.latitude,
            longitude: event.longitude,
            timestamp: Date(timeIntervalSince1970: event.crossingTimestamp),
            passSpeedKmh: event.passSpeedKmh,
            speedLimitKmh: event.speedLimitKmh,
            speedDeltaKmh: event.speedDeltaKmh,
            isSectionAverage: isSectionAvg,
            trip: parentTrip
        )
        modelContext.insert(passModel)
        try? modelContext.save()
    }

    public func finalizeTripSummary(
        tripID: String,
        endTime: TimeInterval,
        totalDistanceMeters: Double,
        maxSpeedKmh: Double,
        cameraPassCount: Int,
        overspeedCount: Int
    ) {
        let targetTripID = tripID
        var desc = FetchDescriptor<SHTripRecordModel>(
            predicate: #Predicate { $0.tripID == targetTripID }
        )
        desc.fetchLimit = 1
        guard let record = try? modelContext.fetch(desc).first else { return }
        record.endTime = Date(timeIntervalSince1970: endTime)
        record.totalDistanceMeters = totalDistanceMeters
        record.maxSpeedKmh = maxSpeedKmh
        record.cameraPassCount = cameraPassCount
        record.overspeedCount = overspeedCount
        try? modelContext.save()
    }

    public func fetchRecentTrips(limit: Int = 50) -> [SHTripSummary] {
        var desc = FetchDescriptor<SHTripRecordModel>(
            sortBy: [SortDescriptor(\.startTime, order: .reverse)]
        )
        desc.fetchLimit = limit
        let models = (try? modelContext.fetch(desc)) ?? []
        return models.map { $0.toSummary() }
    }

    public func fetchCameraPasses(forTrip tripID: String) -> [SHRecordedCameraPass] {
        let targetTripID = tripID
        let desc = FetchDescriptor<SHCameraPassEventModel>(
            predicate: #Predicate { $0.tripID == targetTripID },
            sortBy: [SortDescriptor(\.timestamp, order: .forward)]
        )
        let models = (try? modelContext.fetch(desc)) ?? []
        return models.map { $0.toSnapshot() }
    }

    // MARK: - `.sbak` Safe Live Snapshot Export & Upsert Restore

    public func exportSnapshotPayload() -> SHSwiftDataBackupPayload {
        let favs = fetchFavorites()
        let tripModels = (try? modelContext.fetch(
            FetchDescriptor<SHTripRecordModel>(sortBy: [SortDescriptor(\.startTime, order: .reverse)])
        )) ?? []
        let passModels = (try? modelContext.fetch(
            FetchDescriptor<SHCameraPassEventModel>(sortBy: [SortDescriptor(\.timestamp, order: .forward)])
        )) ?? []

        let passDTOs = passModels.map {
            SHSwiftDataBackupPayload.StoredCameraPassDTO(
                eventID: $0.eventID,
                tripID: $0.tripID,
                cameraID: $0.cameraID,
                latitude: $0.latitude,
                longitude: $0.longitude,
                timestamp: $0.timestamp,
                passSpeedKmh: $0.passSpeedKmh,
                speedLimitKmh: $0.speedLimitKmh,
                speedDeltaKmh: $0.speedDeltaKmh,
                isSectionAverage: $0.isSectionAverage
            )
        }
        return SHSwiftDataBackupPayload(
            favorites: favs,
            trips: tripModels.map { $0.toSummary() },
            cameraPasses: passDTOs
        )
    }

    public func importSnapshotPayload(_ payload: SHSwiftDataBackupPayload) {
        for fav in payload.favorites {
            modelContext.insert(SHFavoritePlaceModel(
                placeID: fav.id,
                title: fav.title,
                subtitle: fav.subtitle,
                categoryTag: fav.categoryTag,
                latitude: fav.latitude,
                longitude: fav.longitude,
                createdAt: fav.createdAt
            ))
        }

        var tripByID: [String: SHTripRecordModel] = [:]
        for t in payload.trips {
            let model = SHTripRecordModel(
                tripID: t.id,
                modeLabel: t.modeLabel,
                vehicleRaw: Int(t.vehicle.rawValue),
                destinationTitle: t.destinationTitle,
                startTime: t.startTime,
                endTime: t.endTime,
                totalDistanceMeters: t.totalDistanceMeters,
                maxSpeedKmh: t.maxSpeedKmh,
                cameraPassCount: t.cameraPassCount,
                overspeedCount: t.overspeedCount
            )
            modelContext.insert(model)
            tripByID[t.id] = model
        }

        for p in payload.cameraPasses {
            let camModel = SHCameraPassEventModel(
                eventID: p.eventID,
                tripID: p.tripID,
                cameraID: p.cameraID,
                latitude: p.latitude,
                longitude: p.longitude,
                timestamp: p.timestamp,
                passSpeedKmh: p.passSpeedKmh,
                speedLimitKmh: p.speedLimitKmh,
                speedDeltaKmh: p.speedDeltaKmh,
                isSectionAverage: p.isSectionAverage,
                trip: tripByID[p.tripID]
            )
            modelContext.insert(camModel)
        }

        try? modelContext.save()
    }
}
