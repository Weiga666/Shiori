import Foundation
import CoreLocation
import SwiftData
import ShioriMapCoreSwift

/// Records 1Hz vehicle trajectory + exact Virtual Gate pass-through speed at fixed cameras
/// AND closed-loop Section Speed Enforcement (`區間測速`, DEF-09b) average speed across
/// BOTH Active Navigation and Free-Drive Cruise Radar modes.
///
/// Stage 5 Option B Architecture:
/// - Structured trip summaries & camera pass events -> SwiftData `@ModelActor` (`SHTripPersistenceActor`)
/// - High-frequency 1Hz GPS trajectory points & GPX XML generation -> `TripTrackStoreActor` (SQLite3 WAL)
@MainActor
@Observable
public final class TripRecorder {
    public let persistenceActor: SHTripPersistenceActor
    public let trackStore: TripTrackStoreActor

    public private(set) var activeTripID: String?
    public private(set) var recentTrips: [SHTripSummary] = []
    public private(set) var activeSectionZoneAverageKmh: Double?

    private var lastLoggedTimestamp: TimeInterval = 0
    private var lastCoordinate: CLLocationCoordinate2D?
    private var accumulatedDistanceMeters: Double = 0
    private var maxSpeedKmh: Double = 0
    private var cameraPassCount: Int = 0
    private var overspeedCount: Int = 0
    private var deduplicatedCameraIDs: Set<Int32> = []
    /// Audit #4 (v1.0.25): In-memory trajectory ring buffer flushed in batches of 8 points to SQLite WAL.
    private var pendingTrackPoints: [SHTripTrackPoint] = []
    private static let trackBatchFlushCount = 8

    public init(
        modelContainer: ModelContainer,
        trackStore: TripTrackStoreActor = TripTrackStoreActor()
    ) {
        self.persistenceActor = SHTripPersistenceActor(modelContainer: modelContainer)
        self.trackStore = trackStore
    }

    public func refreshTrips() async {
        recentTrips = await persistenceActor.fetchRecentTrips()
    }

    public func beginTripIfNeeded(modeLabel: String, vehicle: SHVehicleMode, destinationTitle: String?) {
        guard activeTripID == nil else { return }
        let newID = UUID().uuidString
        let now = Date().timeIntervalSince1970
        activeTripID = newID
        lastLoggedTimestamp = 0
        lastCoordinate = nil
        accumulatedDistanceMeters = 0
        maxSpeedKmh = 0
        cameraPassCount = 0
        overspeedCount = 0
        deduplicatedCameraIDs.removeAll()
        pendingTrackPoints.removeAll(keepingCapacity: true)
        activeSectionZoneAverageKmh = nil

        let actor = persistenceActor
        Task {
            await actor.insertTripHeader(
                id: newID,
                modeLabel: modeLabel,
                vehicle: vehicle,
                destinationTitle: destinationTitle,
                startTime: now
            )
        }
    }

    /// Audit #4 (v1.0.25): Zero-allocation pure-value planar distance formula (avoids Objective-C CLLocation allocs at 1-10Hz).
    private static func planarDistanceMeters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let cosLat = cos(a.latitude * .pi / 180.0)
        let dx = (b.longitude - a.longitude) * 111_320.0 * cosLat
        let dy = (b.latitude - a.latitude) * 111_132.0
        return hypot(dx, dy)
    }

    /// Audit #5 (v1.0.25): Mirrors the single authoritative live Section Speed average from `NavSessionController`.
    public func syncActiveSectionZoneAverage(_ avgKmh: Double?) {
        if activeSectionZoneAverageKmh != avgKmh {
            activeSectionZoneAverageKmh = avgKmh
        }
    }

    /// Audit #5 (v1.0.25): Single authoritative Section Speed completion entry written directly when
    /// `NavSessionController` crosses the verified paired section-end gate.
    public func recordCompletedSectionZone(
        startCameraID: Int32,
        coordinate: CLLocationCoordinate2D,
        timestamp: TimeInterval,
        averageSpeedKmh: Double,
        speedLimitKmh: Int,
        zoneLengthMeters: Int
    ) {
        guard let tripID = activeTripID else { return }
        let delta = speedLimitKmh > 0 ? (averageSpeedKmh - Double(speedLimitKmh)) : 0.0
        let secEvent = SHVirtualGateEvent(
            id: UUID(),
            cameraID: startCameraID,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            crossingTimestamp: timestamp,
            passSpeedKmh: averageSpeedKmh,
            speedLimitKmh: speedLimitKmh,
            speedDeltaKmh: delta,
            lateralOffsetMeters: 0.0,
            cameraType: .sectionStart,
            sectionLengthMeters: zoneLengthMeters
        )
        cameraPassCount += 1
        if delta > 0 { overspeedCount += 1 }
        activeSectionZoneAverageKmh = nil
        let pActor = persistenceActor
        Task {
            await pActor.appendCameraPass(tripID: tripID, event: secEvent, isSectionAvg: true)
        }
    }

    public func recordSample(
        sample: SHFusedTelemetrySample,
        roadLayer: Int,
        virtualGateEvents: [SHVirtualGateEvent]
    ) {
        guard let tripID = activeTripID else { return }
        let pActor = persistenceActor

        if let prev = lastCoordinate {
            let d = Self.planarDistanceMeters(prev, sample.coordinate)
            if d < 500 { accumulatedDistanceMeters += d }
        }
        lastCoordinate = sample.coordinate

        // 1. Log Virtual Gate instant pass-through speed (Section Speed averages are unified via `recordCompletedSectionZone`)
        for ev in virtualGateEvents where !deduplicatedCameraIDs.contains(ev.cameraID) {
            deduplicatedCameraIDs.insert(ev.cameraID)
            cameraPassCount += 1
            if ev.speedDeltaKmh > 0 { overspeedCount += 1 }
            Task {
                await pActor.appendCameraPass(tripID: tripID, event: ev, isSectionAvg: false)
            }
        }

        // 2. Throttle trajectory points to ~1Hz and flush in batches via TripTrackStoreActor (Audit #4)
        guard sample.timestamp - lastLoggedTimestamp >= 0.95 else { return }
        lastLoggedTimestamp = sample.timestamp
        if sample.speedKmh > maxSpeedKmh { maxSpeedKmh = sample.speedKmh }

        let pt = SHTripTrackPoint(
            timestamp: sample.timestamp,
            latitude: sample.coordinate.latitude,
            longitude: sample.coordinate.longitude,
            altitudeMeters: sample.altitudeMeters,
            speedKmh: sample.speedKmh,
            headingDegrees: sample.headingDegrees,
            roadLayer: roadLayer
        )
        pendingTrackPoints.append(pt)
        if pendingTrackPoints.count >= Self.trackBatchFlushCount {
            flushPendingTrackPoints(for: tripID)
        }
    }

    private func flushPendingTrackPoints(for tripID: String) {
        guard !pendingTrackPoints.isEmpty else { return }
        let batch = pendingTrackPoints
        pendingTrackPoints.removeAll(keepingCapacity: true)
        let tActor = trackStore
        Task {
            await tActor.appendTrackPoints(tripID: tripID, points: batch)
        }
    }

    public func finishActiveTrip() {
        guard let tripID = activeTripID else { return }
        let pendingBatch = pendingTrackPoints
        pendingTrackPoints.removeAll()
        let endTs = Date().timeIntervalSince1970
        let totalDist = accumulatedDistanceMeters
        let peakSpd = maxSpeedKmh
        let camCnt = cameraPassCount
        let overCnt = overspeedCount
        let pActor = persistenceActor
        let tActor = trackStore

        activeTripID = nil
        activeSectionZoneAverageKmh = nil

        Task { [weak self] in
            if !pendingBatch.isEmpty {
                await tActor.appendTrackPoints(tripID: tripID, points: pendingBatch)
            }
            await pActor.finalizeTripSummary(
                tripID: tripID,
                endTime: endTs,
                totalDistanceMeters: totalDist,
                maxSpeedKmh: peakSpd,
                cameraPassCount: camCnt,
                overspeedCount: overCnt
            )
            await self?.refreshTrips()
        }
    }
}
