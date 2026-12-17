import Foundation
import SQLite3
import ShioriMapCoreSwift

/// `SQLITE_TRANSIENT` tells SQLite to copy the temporary Swift C-string buffer immediately (`DATA-01` Fix).
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct SHTripSummary: Identifiable, Sendable, Codable, Equatable {
    public let id: String
    public let modeLabel: String // "導航行程" or "純巡航測速"
    public let vehicle: SHVehicleMode
    public let destinationTitle: String?
    public let startTime: Date
    public let endTime: Date
    public let totalDistanceMeters: Double
    public let maxSpeedKmh: Double
    public let cameraPassCount: Int
    public let overspeedCount: Int

    public init(
        id: String,
        modeLabel: String,
        vehicle: SHVehicleMode,
        destinationTitle: String?,
        startTime: Date,
        endTime: Date,
        totalDistanceMeters: Double,
        maxSpeedKmh: Double,
        cameraPassCount: Int,
        overspeedCount: Int
    ) {
        self.id = id
        self.modeLabel = modeLabel
        self.vehicle = vehicle
        self.destinationTitle = destinationTitle
        self.startTime = startTime
        self.endTime = endTime
        self.totalDistanceMeters = totalDistanceMeters
        self.maxSpeedKmh = maxSpeedKmh
        self.cameraPassCount = cameraPassCount
        self.overspeedCount = overspeedCount
    }
}

public struct SHTripTrackPoint: Sendable, Codable, Equatable {
    public let timestamp: TimeInterval
    public let latitude: Double
    public let longitude: Double
    public let altitudeMeters: Double
    public let speedKmh: Double
    public let headingDegrees: Double
    public let roadLayer: Int // 0 = Surface, 1 = Elevated

    public init(
        timestamp: TimeInterval,
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double,
        speedKmh: Double,
        headingDegrees: Double,
        roadLayer: Int
    ) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
        self.speedKmh = speedKmh
        self.headingDegrees = headingDegrees
        self.roadLayer = roadLayer
    }
}

public struct SHRecordedCameraPass: Identifiable, Sendable, Codable, Equatable {
    public let id: String
    public let cameraID: Int32
    public let latitude: Double
    public let longitude: Double
    public let timestamp: Date
    public let passSpeedKmh: Double
    public let speedLimitKmh: Int
    public let speedDeltaKmh: Double
    public let isSectionAverage: Bool

    public init(
        id: String,
        cameraID: Int32,
        latitude: Double,
        longitude: Double,
        timestamp: Date,
        passSpeedKmh: Double,
        speedLimitKmh: Int,
        speedDeltaKmh: Double,
        isSectionAverage: Bool
    ) {
        self.id = id
        self.cameraID = cameraID
        self.latitude = latitude
        self.longitude = longitude
        self.timestamp = timestamp
        self.passSpeedKmh = passSpeedKmh
        self.speedLimitKmh = speedLimitKmh
        self.speedDeltaKmh = speedDeltaKmh
        self.isSectionAverage = isSectionAverage
    }
}

/// Dedicated background `actor` managing high-frequency 1Hz GPS trajectory points (`track_points`) in SQLite3 WAL
/// and off-main GPX 1.1 XML file generation (`DATA-01`, `DATA-02` Option B & `ARCH-02` Fix).
/// Structured trip headers, favorites, and speed-camera pass events live in SwiftData (`SHTripPersistenceActor`).
public actor TripTrackStoreActor {
    private static let currentSchemaVersion: Int32 = 1
    /// Serialized by `TripTrackStoreActor` during lifetime and uniquely owned (`refcount == 0`) inside `deinit`.
    nonisolated(unsafe) private var db: OpaquePointer?
    private let databaseURL: URL

    public init(databaseURL: URL? = nil) {
        let url = databaseURL ?? BackupManager.userDataDirectory.appendingPathComponent("trip_blackbox.sqlite")
        self.databaseURL = url

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(url.path(percentEncoded: false), &handle, flags, nil) == SQLITE_OK {
            self.db = handle
            Self.execStatic(on: handle, sql: "PRAGMA journal_mode = WAL;")
            Self.execStatic(on: handle, sql: "PRAGMA synchronous = NORMAL;")
            Self.migrateAndEnsureSchema(on: handle)
        }
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private static func execStatic(on handle: OpaquePointer?, sql: String) {
        guard let handle else { return }
        sqlite3_exec(handle, sql, nil, nil, nil)
    }

    private static func migrateAndEnsureSchema(on handle: OpaquePointer?) {
        guard let handle else { return }
        execStatic(on: handle, sql: """
        CREATE TABLE IF NOT EXISTS track_points (
            trip_id TEXT NOT NULL,
            ts REAL NOT NULL,
            lat REAL NOT NULL,
            lon REAL NOT NULL,
            alt_m REAL NOT NULL,
            speed_kmh REAL NOT NULL,
            heading_deg REAL NOT NULL,
            road_layer INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_track_trip ON track_points(trip_id, ts);
        """)
        execStatic(on: handle, sql: "PRAGMA user_version = \(currentSchemaVersion);")
    }

    private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        value.withCString { cStr in
            _ = sqlite3_bind_text(stmt, index, cStr, -1, SQLITE_TRANSIENT)
        }
    }

    public func appendTrackPoint(tripID: String, point: SHTripTrackPoint) {
        appendTrackPoints(tripID: tripID, points: [point])
    }

    /// Audit #4 (v1.0.25): Batched WAL transaction insert reusing a single prepared statement to minimize SSD wakes.
    public func appendTrackPoints(tripID: String, points: [SHTripTrackPoint]) {
        guard let db, !points.isEmpty else { return }
        let sql = """
        INSERT INTO track_points (trip_id, ts, lat, lon, alt_m, speed_kmh, heading_deg, road_layer)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        let useTx = points.count > 1
        if useTx { Self.execStatic(on: db, sql: "BEGIN IMMEDIATE;") }
        for point in points {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, index: 1, value: tripID)
            sqlite3_bind_double(stmt, 2, point.timestamp)
            sqlite3_bind_double(stmt, 3, point.latitude)
            sqlite3_bind_double(stmt, 4, point.longitude)
            sqlite3_bind_double(stmt, 5, point.altitudeMeters)
            sqlite3_bind_double(stmt, 6, point.speedKmh)
            sqlite3_bind_double(stmt, 7, point.headingDegrees)
            sqlite3_bind_int(stmt, 8, Int32(point.roadLayer))
            sqlite3_step(stmt)
        }
        if useTx { Self.execStatic(on: db, sql: "COMMIT;") }
    }

    public func fetchTrackPoints(forTrip tripID: String) -> [SHTripTrackPoint] {
        guard let db else { return [] }
        var out: [SHTripTrackPoint] = []
        let sql = """
        SELECT ts, lat, lon, alt_m, speed_kmh, heading_deg, road_layer
        FROM track_points WHERE trip_id = ? ORDER BY ts ASC;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: tripID)
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(SHTripTrackPoint(
                    timestamp: sqlite3_column_double(stmt, 0),
                    latitude: sqlite3_column_double(stmt, 1),
                    longitude: sqlite3_column_double(stmt, 2),
                    altitudeMeters: sqlite3_column_double(stmt, 3),
                    speedKmh: sqlite3_column_double(stmt, 4),
                    headingDegrees: sqlite3_column_double(stmt, 5),
                    roadLayer: Int(sqlite3_column_int(stmt, 6))
                ))
            }
        }
        sqlite3_finalize(stmt)
        return out
    }

    public func deleteTrackPoints(forTrip tripID: String) {
        guard let db else { return }
        let sql = "DELETE FROM track_points WHERE trip_id = ?;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: tripID)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    /// Flushes WAL pages into the main `.sqlite` file before `.sbak` single-file backup archiving,
    /// and re-opens cleanly after `.sbak` restore.
    public func checkpointForBackup() {
        guard let db else { return }
        sqlite3_wal_checkpoint_v2(db, nil, SQLITE_FULL, nil, nil)
    }

    public func reopenAfterRestore() {
        if let current = db {
            sqlite3_close_v2(current)
            db = nil
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path(percentEncoded: false), &handle, flags, nil) == SQLITE_OK {
            self.db = handle
            Self.execStatic(on: handle, sql: "PRAGMA journal_mode = WAL;")
            Self.execStatic(on: handle, sql: "PRAGMA synchronous = NORMAL;")
            Self.migrateAndEnsureSchema(on: handle)
        }
    }

    // MARK: - Off-Main Standard GPX 1.1 Exporter (`ARCH-02` Fix)

    public func exportTripToGPX(
        trip: SHTripSummary,
        cameraPasses: [SHRecordedCameraPass]
    ) throws -> URL {
        let pts = fetchTrackPoints(forTrip: trip.id)
        let iso = ISO8601DateFormatter()

        var xml = String()
        xml.reserveCapacity(1024 + pts.count * 180 + cameraPasses.count * 200)
        xml += """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Shiori TripBlackBox" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata>
            <name>\(Self.escapeXML(trip.modeLabel)) - \(Self.escapeXML(trip.destinationTitle ?? "巡航紀錄"))</name>
            <time>\(iso.string(from: trip.startTime))</time>
          </metadata>

        """

        for cam in cameraPasses {
            let badge = cam.speedDeltaKmh > 0 ? "超速 +\(String(format: "%.1f", cam.speedDeltaKmh))" : "安全通過"
            xml += """
              <wpt lat="\(cam.latitude)" lon="\(cam.longitude)">
                <time>\(iso.string(from: cam.timestamp))</time>
                <name>測速桿 #\(cam.cameraID) 通過 \(String(format: "%.1f", cam.passSpeedKmh)) km/h (限速 \(cam.speedLimitKmh) • \(badge))</name>
              </wpt>

            """
        }

        xml += "  <trk>\n    <name>\(Self.escapeXML(trip.vehicle.displayName))軌跡</name>\n    <trkseg>\n"
        for p in pts {
            let tStr = iso.string(from: Date(timeIntervalSince1970: p.timestamp))
            xml += """
                  <trkpt lat="\(p.latitude)" lon="\(p.longitude)">
                    <ele>\(String(format: "%.1f", p.altitudeMeters))</ele>
                    <time>\(tStr)</time>
                    <extensions><speed_kmh>\(String(format: "%.1f", p.speedKmh))</speed_kmh></extensions>
                  </trkpt>

            """
        }
        xml += "    </trkseg>\n  </trk>\n</gpx>\n"

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Shiori_Trip_\(trip.id.prefix(8)).gpx")
        try xml.write(to: outURL, atomically: true, encoding: .utf8)
        return outURL
    }

    private static func escapeXML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
