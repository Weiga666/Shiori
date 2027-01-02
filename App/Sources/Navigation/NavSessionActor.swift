import Foundation
import CoreLocation
import UIKit
import SwiftData
import ShioriMapCoreSwift

public enum ShioriigationDriveMode: String, Sendable, Equatable {
    case idle = "瀏覽地圖"
    case cruiseRadar = "純巡航測速"
    case routePreview = "路線預覽"
    case activeNavigation = "導航中"
}

/// Alternative route overlay payload carrying `routeID` so tapping muted alternative polylines
/// on the MapLibre canvas switches the selected preview route directly.
public struct SHAlternativeRouteOverlay: Identifiable, Sendable {
    public let routeID: UUID
    public let coordinates: [CLLocationCoordinate2D]
    public var id: UUID { routeID }

    public init(routeID: UUID, coordinates: [CLLocationCoordinate2D]) {
        self.routeID = routeID
        self.coordinates = coordinates
    }
}

/// Stable actionable maneuver step entry pairing original `stepIndex` in `SHCalculatedRoute.steps`
/// with its immutable `SHRouteStep` (keyed by stable `step.id` UUID).
public struct SHActionableStepEntry: Identifiable, Sendable {
    public let stepIndex: Int
    public let step: SHRouteStep
    public var id: UUID { step.id }

    public init(stepIndex: Int, step: SHRouteStep) {
        self.stepIndex = stepIndex
        self.step = step
    }
}

public extension SHCalculatedRoute {
    /// Single source of truth for actionable maneuver step filtering shared by:
    /// 1) Route Preview step list (`RoutePreviewOverlayView`),
    /// 2) Active Navigation top banner dropdown (`TopUnifiedNavAndSpeedBannerCard`),
    /// 3) MapLibre roadside maneuver badges (`ShioriMapLibreView`).
    nonisolated static func isActionableManeuverStep(_ step: SHRouteStep) -> Bool {
        guard step.maneuver != .depart else { return false }
        if step.maneuver == .arrive || step.voiceKey == "waypoint_reached" {
            return true
        }
        return step.voiceKey != "go_straight"
    }

    /// All actionable maneuver steps with their original indices in `self.steps`.
    nonisolated var actionableManeuverEntries: [SHActionableStepEntry] {
        var result: [SHActionableStepEntry] = []
        result.reserveCapacity(steps.count)
        for (idx, step) in steps.enumerated() where Self.isActionableManeuverStep(step) {
            result.append(SHActionableStepEntry(stepIndex: idx, step: step))
        }
        return result
    }

    /// Actionable maneuver steps only (consistent with `actionableManeuverEntries`).
    nonisolated var actionableManeuverSteps: [SHRouteStep] {
        actionableManeuverEntries.map(\.step)
    }

    /// Next single actionable maneuver entry strictly after `currentStepIndex`.
    nonisolated func nextActionableManeuverEntry(after currentStepIndex: Int) -> SHActionableStepEntry? {
        let start = min(max(0, currentStepIndex + 1), steps.count)
        guard start < steps.count else { return nil }
        for idx in start..<steps.count {
            let step = steps[idx]
            if Self.isActionableManeuverStep(step) {
                return SHActionableStepEntry(stepIndex: idx, step: step)
            }
        }
        return nil
    }

    /// Upcoming actionable maneuver entries strictly after `currentStepIndex` (falls back to `currentStepIndex` if none remain).
    nonisolated func upcomingActionableManeuverEntries(after currentStepIndex: Int) -> [SHActionableStepEntry] {
        let start = min(max(0, currentStepIndex + 1), steps.count)
        var list: [SHActionableStepEntry] = []
        if start < steps.count {
            for idx in start..<steps.count {
                let step = steps[idx]
                if Self.isActionableManeuverStep(step) {
                    list.append(SHActionableStepEntry(stepIndex: idx, step: step))
                }
            }
        }
        if list.isEmpty && currentStepIndex >= 0 && currentStepIndex < steps.count {
            list.append(SHActionableStepEntry(stepIndex: currentStepIndex, step: steps[currentStepIndex]))
        }
        return list
    }
}

/// Req #50 (v1.0.24): Intermediate stop along an active multi-leg navigation route.
public struct SHRouteWaypoint: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public let name: String
    public let address: String
    public let latitude: Double
    public let longitude: Double
    public let destinationHint: SHDestinationHint?

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    public var effectiveDestinationHint: SHDestinationHint? {
        destinationHint ?? SHDestinationHint.parse(fromAddress: address, preferRightSide: true)
    }

    public init(
        id: UUID = UUID(),
        name: String,
        address: String = "",
        coordinate: CLLocationCoordinate2D,
        destinationHint: SHDestinationHint? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
        self.destinationHint = destinationHint
    }
}

/// Central navigation & cruise-mode state machine coordinating `ShioriMapRoutingClient`, `SHTelemetryProviding`,
/// `AudioPromptManager`, `TripRecorder`, `ThemeManager`, and `NavLiveActivityController`.
///
/// Stage 4 + Stage 5 Hardening:
/// - DEF-04 Fix: Live along-track polyline projection dynamically updates `remainingDistanceMeters` & `remainingDurationSeconds`.
/// - DEF-06 Fix: Exact Point-to-Segment perpendicular distance + 3-sample hysteresis + 6s cooldown + `isRerouting` lock.
/// - DEF-08 Fix: 15-second cooldown on overspeed voice warning.
/// - DEF-12a Fix: Manages `UIApplication.shared.isIdleTimerDisabled` so screen never auto-locks mid-ride.
/// - ARCH-01 Fix: Constructor dependency injection + `ShioriMapRoutingClient` / `SHTelemetryProviding` seams (zero cold-start `nil` weak wiring!).
/// - SWUI-01 Fix: Decodes 800x480 junction PNG (`activeJunctionImage: UIImage?`) ONCE per ramp instead of 10x/sec inside SwiftUI `body`!
public struct SHVoiceEngineDebugSnapshot: Sendable {
    public let stateLabel: String
    public let activeStepIndex: Int
    public let totalEffectiveSteps: Int
    public let smoothedSpeedKmh: Double
    public let dCloseMeters: Double
    public let dPreMeters: Double
    public let dPostP4MinMeters: Double
    public let dPreviewMeters: Double
    public let snappedLinkID: UInt32?
    public let roadName: String
    public let laneLabel: String
    public let isElevated: Bool
    public let speedLimitKmh: Int
    public let lastVoiceSummary: String
}

public enum SHDeveloperVoiceTestKind: String, Sendable {
    case p3Preview = "P3 預告"
    case p2PreManeuver = "P2 動作前"
    case s10Preempt = "S10 P2 搶斷 P3"
    case p1Arrival = "P1 抵達右側"
    case sectionSpeed = "區間測速起點"
}

@MainActor
@Observable
public final class NavSessionController {
    // Default to always-on Cruise Radar protection on app launch!
    public private(set) var driveMode: ShioriigationDriveMode = .cruiseRadar {
        didSet { syncAudioNavigationState() }
    }
    public var preferences = SHRoutePreferences() {
        didSet {
            guard !isLoadingPreferences else { return }
            persistPreferencesToUserDefaults()
        }
    }
    private var isLoadingPreferences: Bool = false

    // Live Telemetry & Map-Matched Road State
    public internal(set) var currentCoordinate = CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468)
    public internal(set) var currentHeading: Double = 0.0
    public internal(set) var currentSpeedKmh: Double = 0.0
    public internal(set) var currentRoadName: String = "信義路五段"
    public internal(set) var currentLaneLabel: String = ""
    public internal(set) var currentNearbyDoorplate: String = ""
    public internal(set) var currentRouteNumber: String = ""
    public internal(set) var currentRouteDirection: String = ""
    public internal(set) var currentRouteMileageKm: Double? = nil
    // v1.0.22 Integrated MAP datasets live telemetry
    public internal(set) var currentAdminDistrict: String = ""
    public internal(set) var currentHeightLimitMeters: Float = 0.0
    public var activeVehicleHeightMeters: Double = UserDefaults.standard.double(forKey: "shiori.vehicle.activeHeightM")
    public var activeVehicleWeightTons: Double = UserDefaults.standard.double(forKey: "shiori.vehicle.activeWeightT")

    public func applyVehicleClearance(heightMeters: Double, weightTons: Double) {
        activeVehicleHeightMeters = max(0, heightMeters)
        activeVehicleWeightTons = max(0, weightTons)
        UserDefaults.standard.set(activeVehicleHeightMeters, forKey: "shiori.vehicle.activeHeightM")
        UserDefaults.standard.set(activeVehicleWeightTons, forKey: "shiori.vehicle.activeWeightT")
    }
    public internal(set) var openShoulderActive: Bool = false
    public internal(set) var openShoulderSpeedKmh: Int = 0
    public internal(set) var openShoulderHours: String = ""
    public internal(set) var roadkillHazardAhead: Bool = false
    public internal(set) var roadkillDistanceMeters: Double = 0.0
    public internal(set) var nextHighwayFacilityName: String = ""
    public internal(set) var nextHighwayFacilityDistMeters: Double = 0.0
    /// Live Taiwan Freeway Tunnel per-lane speed advisory (Freeway Bureau VDLive.xml + tw.live N5 fallback).
    public internal(set) var freewayLaneSpeedAdvisory: SHFreewayLaneSpeedAdvisory? = nil
    var cachedFreewayVDSnapshot: SHFreewayVDLiveSnapshot? = nil
    var lastFreewayLaneEvalTimestamp: TimeInterval = 0
    var freewayLaneRefreshTask: Task<Void, Never>? = nil
    var wasInTunnelForLaneAdvisory: Bool = false
    var recentlyExitedTunnelName: String = ""
    var recentlyExitedTunnelTimestamp: TimeInterval = 0
    public internal(set) var currentSpeedLimitKmh: Int = 50
    /// Legal speed limit shown on the HUD speed-limit sign, Dynamic Island and utility gauges:
    /// the active section-speed zone limit while inside a zone, otherwise the CURRENT road's limit.
    /// Approaching cameras keep their own limit on the camera alert row and never replace the road sign
    /// (e.g. a 70 km/h expressway section gate 270m ahead must NOT show 70 while still on a 30 km/h local street).
    public var displaySpeedLimitKmh: Int {
        if let zone = activeSectionSpeedZone, zone.speedLimitKmh > 0 {
            return zone.speedLimitKmh
        }
        return currentSpeedLimitKmh
    }
    public internal(set) var currentFreeDriveLaneArrows: [UInt16] = []
    public internal(set) var isOnElevatedRoad: Bool = false
    public internal(set) var isInTunnel: Bool = false
    public internal(set) var showParallelLayerSwitchButton: Bool = false
    public internal(set) var isDeadReckoningInTunnel: Bool = false
    /// Item #5 Refinement: Available nearby parallel lanes/layers for the bottom road-strip switcher.
    public internal(set) var availableParallelRoadOptions: [SHParallelRoadOption] = []

    // Bug #17 Fix: Anti-jitter map-matching hysteresis & unconnected parallel-road debounce state
    var lastSnappedLinkID: UInt32?
    public var currentSnappedLinkID: UInt32? { lastSnappedLinkID }
    var lastCommittedSnap: SHRoadSnapInfo?
    var pendingSwitchLinkID: UInt32?
    var pendingSwitchCount: Int = 0
    var lastReliableTravelHeadingDeg: Double?
    var rawGPSCoordinate = CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468)
    /// Bug #21 Fix: Independent last real hardware GPS sample (never overwritten by simulation!)
    var lastRealHardwareSample: SHFusedTelemetrySample?
    var lastParallelOptionsRefreshTimestamp: TimeInterval = 0
    var lastParallelOptionsLinkID: UInt32?
    // Req #15: Throttle nearby doorplate updates to at most once per 1.0 second
    var lastDoorplateUpdateTimestamp: TimeInterval = 0
    // Bug #30 & Req #16: Track foreground scene state for idle timer vs performance profile
    var isAppForegroundActive: Bool = true

    /// Snapshot captured when opening the live Stop & Preferred Route Editor during `.activeNavigation`
    /// so cancelling restores the exact pre-edit route, stops, destination, preferences, and simulation state.
    struct LiveStopsEditSnapshot {
        let activeRoute: SHCalculatedRoute?
        let waypoints: [SHRouteWaypoint]
        let destinationCoordinate: CLLocationCoordinate2D?
        let destinationName: String
        let previewDestinationAddress: String
        let destinationHint: SHDestinationHint?
        let preferences: SHRoutePreferences
        let wasSimulating: Bool
        let simMultiplier: Double
    }

    // Active Route & Turn-by-Turn Guidance
    public internal(set) var destinationName: String = ""
    public internal(set) var destinationCoordinate: CLLocationCoordinate2D?
    public internal(set) var destinationHint: SHDestinationHint? = nil
    /// Req #50 (v1.0.24): Active ordered intermediate stops (`中途點`) visited before final destination.
    public internal(set) var waypoints: [SHRouteWaypoint] = []
    public internal(set) var activeRoute: SHCalculatedRoute?
    // Req #31 (v1.0.19): Google Maps-style Route Preview state
    public internal(set) var previewRoutes: [SHCalculatedRoute] = []
    public internal(set) var selectedPreviewRouteID: UUID?
    public internal(set) var previewDestinationAddress: String = ""
    public internal(set) var previewFocusCoordinate: CLLocationCoordinate2D?
    public internal(set) var focusedStepID: UUID?
    public internal(set) var focusedStepTrigger: Int = 0
    public internal(set) var previewFitBoundsTrigger: Int = 0
    public internal(set) var isRecalculatingPreview: Bool = false
    /// True while the live-map Stop & Preferred Route Editor is active (in `.routePreview` OR `.activeNavigation`),
    /// surfacing alternative multi-stop polylines on the map and allowing tap/card selection before committing.
    public internal(set) var isLiveStopsEditingActive: Bool = false
    @ObservationIgnored var liveStopsEditSnapshot: LiveStopsEditSnapshot? = nil
    @ObservationIgnored var liveStopsRecalcGeneration: UInt64 = 0
    public internal(set) var currentStepIndex: Int = 0
    public internal(set) var activePolylineSegmentIndex: Int = 0
    public internal(set) var activePolylineSegmentFraction: Double = 0.0
    var activeRouteLinkIndex: Int = 0
    public internal(set) var distanceToNextManeuverMeters: Double = 0.0
    public internal(set) var remainingDistanceMeters: Double = 0.0
    public internal(set) var remainingDurationSeconds: Double = 0.0
    /// Pre-decoded once per ramp (avoids decoding junction images inside SwiftUI `body` at 10Hz).
    public internal(set) var activeJunctionImage: UIImage?
    /// Fallback schematic/top-down/3D payload when a junction has no custom artwork in `junctions.spack` yet.
    public internal(set) var activeJunctionFallback: SHJunctionFallbackPayload?
    public internal(set) var activeJunctionFallbackDistanceMeters: Double = 0.0
    /// One-shot OSM 3D building footprints extracted around `activeJunctionFallback` for SceneKit 3D view.
    public internal(set) var activeJunctionBuildings: [SHJunctionLocalBuilding] = []
    public internal(set) var approachingCameras: [SHSpeedCameraAlert] = []
    public internal(set) var activeSectionSpeedZone: SHSectionSpeedZoneState?
    /// Transition-only overspeed red-banner state: mutated strictly on Bool flip so `TopUnifiedNavAndSpeedBannerCard`
    /// keeps 0 Hz redraws during normal driving (preserving Audit #2 isolation) while instantly forcing high-contrast
    /// white/yellow foreground whenever the red overspeed backdrop activates in light Glacier White mode.
    public private(set) var isTopBannerRedOverspeedActive: Bool = false
    public internal(set) var destinationEtaWeather: SHDestinationWeatherSummary?
    /// Spatially sampled hourly forecasts along the active route for instant per-step weather badges.
    public internal(set) var routeWeatherSamples: [SHRouteWeatherSample] = []

    var loadedJunctionImageName: String?
    var loadedJunctionFallbackMode: SHJunctionFallbackMode?
    var dismissedJunctionImageName: String?
    var junctionViewCoordinator = SHJunctionViewCoordinator()
    var cachedJunctionEventsRouteID: UUID?
    var cachedJunctionEvents: [SHRouteJunctionEvent] = []
    var activeRouteToken: UInt64 = 0
    var cumulativeRemainingMeters: [Double] = []
    // Req #18 + Bug #43/#44: Section speed zone tracking
    var pendingSectionStartCam: SHSpeedCameraAlert?
    var sectionStartTimestamp: TimeInterval = 0
    var sectionTraveledMeters: Double = 0
    var sectionLastCoord: CLLocationCoordinate2D?
    var sawSectionEndGateAhead: Bool = false
    var announcedSectionEndApproaching: Bool = false
    var sectionStartedIsElevated: Bool = false
    var sectionStartedIsTunnel: Bool = false
    var sectionStartedRoadName: String = ""
    var sectionOffCorridorSamples: Int = 0
    /// Corridor baseline (layer + road name) is locked from the first committed NON-ramp snap inside the zone,
    /// so a start gate placed at an on-ramp merge (e.g. 台64 新店端 surface ramp -> elevated mainline) never
    /// mistakes the ramp-to-viaduct climb for leaving the corridor.
    var sectionBaselineLocked: Bool = false
    var sectionLastEndCamDistanceMeters: Double?
    var sectionLastEndCamCoordinate: CLLocationCoordinate2D?
    var sectionEndCamMissingSamples: Int = 0
    // Req #53 (v1.0.24): Section speed overspeed recovery target speed cadence state
    var lastSectionOverspeedVoiceTimestamp: TimeInterval = 0
    var lastSectionTargetSpeedKmh: Int?

    // Off-route debounce & reroute guard (DEF-06)
    var consecutiveOffRouteSamples: Int = 0
    var isRerouting: Bool = false
    var isSwitchingRoadLayer: Bool = false
    var lastRerouteTimestamp: TimeInterval = 0
    // v3.4.4: Sustained same-name parallel carriageway off-route accumulator (1Hz real GPS ticks only)
    @ObservationIgnored private var sustainedOffRouteLinkCount: Int = 0
    @ObservationIgnored private var sustainedOffRouteTravelMeters: Double = 0.0
    @ObservationIgnored private var sustainedOffRouteLastCoord: CLLocationCoordinate2D? = nil

    private func resetSustainedParallelOffRouteState() {
        sustainedOffRouteLinkCount = 0
        sustainedOffRouteTravelMeters = 0.0
        sustainedOffRouteLastCoord = nil
    }

    // Simulation Mode (realistic 1x / 2x arc-length speed + Bug #93 custom km/h override)
    public internal(set) var isSimulating: Bool = false {
        didSet { syncAudioNavigationState() }
    }
    public var simulationSpeedMultiplier: Double = 1.0
    public var simulationUseCustomSpeed: Bool = false
    public var simulationCustomSpeedKmh: Double = 60.0
    var simTask: Task<Void, Never>?
    var simDistanceAlongRouteMeters: Double = 0.0
    var simTotalPolylineLengthMeters: Double = 0.0
    /// Bug #55 Fix: Deterministic simulated clock so section-speed average matches simulated cruise speed!
    var simClockTimestamp: TimeInterval = 0.0

    // Developer Debug Mode (Long-press Settings to toggle; virtual origin & mock driving)
    public internal(set) var isDeveloperDebugMode: Bool = false
    public var isPickingDebugOriginOnMap: Bool = false
    public internal(set) var developerVirtualOriginCoordinate: CLLocationCoordinate2D?
    public internal(set) var developerVirtualOriginLabel: String = ""
    public var developerMockHeadingDeg: Double = 0.0
    public var developerMockSpeedKmh: Double = 0.0
    public internal(set) var isDeveloperAutoDriving: Bool = false
    public internal(set) var lastVoiceDebugSummary: String = "尚未播報"
    var developerDebugTask: Task<Void, Never>?
    var developerClockTimestamp: TimeInterval = 0.0

    // Dedup, Cooldown & Spec-Compliant Voice Guidance State Machine (`NavVoiceGuidanceEngine`)
    static let savedVehicleDefaultsKey = "shiori.prefs.selectedVehicle"
    static let savedAvoidTollsDefaultsKey = "shiori.prefs.avoidTolls"
    static let savedFewerTrafficLightsDefaultsKey = "shiori.prefs.fewerTrafficLights"
    static let savedAvoidNarrowAlleysDefaultsKey = "shiori.prefs.avoidNarrowAlleys"
    static let savedUnlockBigBikeFreewayDefaultsKey = "shiori.prefs.unlockBigBikeFreeway"
    static let savedUseOfflineTrafficDefaultsKey = "shiori.prefs.useOfflineTraffic"
    var voiceGuidanceEngine = NavVoiceGuidanceEngine()
    var lastSpokenRouteStepIndex: Int?
    var hasCompletedArrivalForActiveRoute: Bool = false
    var isProcessingTelemetrySample: Bool = false
    /// Coalesces the latest real GPS fix arriving while an async snap is in-flight so real fixes are NEVER dropped!
    var queuedRealTelemetrySample: SHFusedTelemetrySample?
    /// Monotonic record of already-announced camera IDs (mapped to pole coordinate, timestamp, trigger distance, and type)
    /// so each enforcement camera is spoken STRICTLY ONCE without resetting on deceleration or transient link switches.
    public struct AnnouncedCameraRecord: Sendable {
        public let coordinate: CLLocationCoordinate2D
        public let announcedAt: TimeInterval
        public let triggerDistM: Double
        public let cameraType: SHCameraType

        public init(
            coordinate: CLLocationCoordinate2D,
            announcedAt: TimeInterval,
            triggerDistM: Double,
            cameraType: SHCameraType = .fixedSpeed
        ) {
            self.coordinate = coordinate
            self.announcedAt = announcedAt
            self.triggerDistM = triggerDistM
            self.cameraType = cameraType
        }
    }

    var announcedCameraCoords: [Int32: AnnouncedCameraRecord] = [:]
    var activeAnnouncedCamera: SHSpeedCameraAlert?
    var activeAnnouncedCameras: [Int32: SHSpeedCameraAlert] = [:]
    var lastCameraPassedChimeTimestamp: TimeInterval = 0
    var lastSectionStartLimitSpokenTimestamp: TimeInterval = 0
    var lastSectionStartLimitSpokenKmh: Int = 0
    var overspeedSlowDownSpokenCameraIDs: Set<Int32> = []
    var lastOverspeedVoiceTimestamp: TimeInterval = 0
    var driveSessionStartTimestamp: TimeInterval = 0
    var didPlayFatigueBreakEasterEgg: Bool = false
    var previousSample: SHFusedTelemetrySample?

    // Constructor-injected collaborators (`ARCH-01` Fix)
    public let routingClient: any ShioriMapRoutingClient
    let sensorFusion: any SHTelemetryProviding
    let themeManager: ThemeManager
    let audioManager: AudioPromptManager
    let tripRecorder: TripRecorder
    public let liveClient: ServerlessLiveClient

    public init(
        routingClient: any ShioriMapRoutingClient = ShioriMapEngine.shared,
        sensorFusion: any SHTelemetryProviding,
        themeManager: ThemeManager,
        audioManager: AudioPromptManager,
        tripRecorder: TripRecorder,
        liveClient: ServerlessLiveClient = ServerlessLiveClient()
    ) {
        self.routingClient = routingClient
        self.sensorFusion = sensorFusion
        self.themeManager = themeManager
        self.audioManager = audioManager
        self.tripRecorder = tripRecorder
        self.liveClient = liveClient

        // Bug #37 & #137 (v1.0.65): Restore persisted vehicle mode & ALL route planning preferences across launches!
        reloadPreferencesFromUserDefaults()

        self.sensorFusion.onTelemetryUpdate = { [weak self] sample in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastRealHardwareSample = sample
                // Bug #21 + Developer Debug Fix: Never let hardware GPS fight an active route simulation or virtual origin!
                guard !self.isSimulating && !self.isDeveloperDebugMode else { return }
                await self.processTelemetrySample(sample)
            }
        }
        self.sensorFusion.onCompassHeadingUpdate = { [weak self] headingDeg in
            guard let self,
                  !self.isSimulating,
                  !self.isDeveloperDebugMode,
                  !self.isInTunnel,
                  self.currentSpeedKmh < 4.5 else { return }
            if Self.angleDifferenceDegrees(self.currentHeading, headingDeg) >= 0.8 {
                self.currentHeading = headingDeg
            }
        }
        refreshIdleTimerAndPerformanceMode()
        syncAudioNavigationState()
    }

    /// Preserved 100% unchanged initial speed-camera HUD lookahead distance (`420m..1200m`).
    /// At 40km/h -> ~420m, 60km/h -> ~617m, 80km/h -> ~822m, 100km/h -> ~1028m, 110km/h -> ~1131m.
    nonisolated public static func dynamicCameraAnnouncementDistanceMeters(speedKmh: Double) -> Double {
        let speedMps = max(0.0, speedKmh / 3.6)
        let speechLeadM = speedMps * 5.0
        return min(1200.0, max(420.0, speedMps * 32.0 + speechLeadM))
    }

    /// Tiered spoken camera alert trigger distance decoupled from the early HUD radar lookahead.
    /// Returns `0.0` below 5 km/h (full stop) so creeping away from a red light toward a camera still alerts in time.
    /// Standard profile (1.0x) guarantees urban 50 km/h speed alerts finish speaking BEFORE 300m (~315–325m).
    nonisolated public static func voiceCameraTriggerDistanceMeters(
        cameraType: SHCameraType,
        speedKmh: Double,
        roadFRC: UInt8,
        speedLimitKmh: Int,
        profile: SHCameraAlertDistanceProfile = .standard
    ) -> Double {
        guard speedKmh >= 5.0 else { return 0.0 }
        let v = speedKmh / 3.6
        let base: Double
        switch cameraType {
        case .aiEnforcement, .redLight:
            base = min(420.0, max(320.0, v * 22.0))
        case .fixedSpeed, .mobileSpeed, .redLightSpeed:
            if speedLimitKmh > 80 {
                base = min(950.0, max(680.0, v * 28.0))
            } else if roadFRC >= 3 || (speedLimitKmh > 0 && speedLimitKmh <= 50) {
                base = min(540.0, max(390.0, v * 28.0))
            } else if roadFRC == 2 || (51...80).contains(speedLimitKmh) {
                base = min(700.0, max(460.0, v * 28.0))
            } else {
                base = min(950.0, max(680.0, v * 28.0))
            }
        case .sectionStart:
            base = min(900.0, max(450.0, v * 28.0))
        case .sectionEnd:
            return 0.0
        }
        return base * profile.multiplier
    }

    /// Profile-aligned outer HUD/filter lookahead for non-section cameras, guaranteed `>=` the spoken trigger
    /// distance for the current road tier across every `SHCameraAlertDistanceProfile` (including `.far = 1.35x`).
    nonisolated public static func effectiveDynamicCameraLookaheadMeters(
        speedKmh: Double,
        roadFRC: UInt8,
        profile: SHCameraAlertDistanceProfile = .standard
    ) -> Double {
        let baseHudDist = dynamicCameraAnnouncementDistanceMeters(speedKmh: speedKmh)
        let tierSpeedLimit = (roadFRC <= 1) ? 110 : ((roadFRC == 2) ? 70 : 50)
        let speedVoiceCap = voiceCameraTriggerDistanceMeters(
            cameraType: .fixedSpeed,
            speedKmh: max(speedKmh, 5.0),
            roadFRC: roadFRC,
            speedLimitKmh: tierSpeedLimit,
            profile: profile
        )
        let techVoiceCap = voiceCameraTriggerDistanceMeters(
            cameraType: .aiEnforcement,
            speedKmh: max(speedKmh, 5.0),
            roadFRC: roadFRC,
            speedLimitKmh: 0,
            profile: profile
        )
        return max(baseHudDist, max(speedVoiceCap, techVoiceCap))
    }

    /// Profile-aligned outer lookahead for section-speed start gates, guaranteed `>=` `voiceCameraTriggerDistanceMeters(.sectionStart)`.
    nonisolated public static func effectiveSectionStartLookaheadMeters(
        speedKmh: Double,
        roadFRC: UInt8,
        profile: SHCameraAlertDistanceProfile = .standard
    ) -> Double {
        let baseSectionDist = min(1300.0, max(540.0, dynamicCameraAnnouncementDistanceMeters(speedKmh: speedKmh) + 100.0))
        let sectionVoiceCap = voiceCameraTriggerDistanceMeters(
            cameraType: .sectionStart,
            speedKmh: max(speedKmh, 5.0),
            roadFRC: roadFRC,
            speedLimitKmh: (roadFRC <= 1) ? 110 : 70,
            profile: profile
        )
        return max(baseSectionDist, sectionVoiceCap)
    }

    /// Profile-aligned topology query lookahead sent to the routing engine, guaranteed `>=` the maximum possible
    /// `voiceCameraTriggerDistanceMeters` across ALL camera types and speed-limit tiers (including highway `.far` 1282.5m).
    nonisolated public static func effectiveCameraQueryLookaheadMeters(
        speedKmh: Double,
        roadFRC: UInt8,
        profile: SHCameraAlertDistanceProfile = .standard
    ) -> Double {
        let dynamicCap = effectiveDynamicCameraLookaheadMeters(speedKmh: speedKmh, roadFRC: roadFRC, profile: profile)
        let sectionCap = effectiveSectionStartLookaheadMeters(speedKmh: speedKmh, roadFRC: roadFRC, profile: profile)
        let highwaySpeedVoiceCap = voiceCameraTriggerDistanceMeters(
            cameraType: .fixedSpeed,
            speedKmh: max(speedKmh, 5.0),
            roadFRC: 1,
            speedLimitKmh: 110,
            profile: profile
        )
        let highwaySectionVoiceCap = voiceCameraTriggerDistanceMeters(
            cameraType: .sectionStart,
            speedKmh: max(speedKmh, 5.0),
            roadFRC: 1,
            speedLimitKmh: 110,
            profile: profile
        )
        return max(max(dynamicCap, sectionCap), max(highwaySpeedVoiceCap, highwaySectionVoiceCap))
    }

    /// Selects the next unannounced voice camera candidate so `.sectionStart` > speed-enforced cameras > pure tech-only cameras.
    /// Ensures pure tech enforcement (`.aiEnforcement` / `.redLight`) never blocks or delays a speed camera.
    nonisolated public static func selectNextVoiceCameraCandidate(
        from eligible: [SHSpeedCameraAlert]
    ) -> SHSpeedCameraAlert? {
        if let section = eligible.first(where: { $0.cameraType == .sectionStart }) {
            return section
        }
        if let speedCam = eligible.first(where: {
            $0.cameraType != .aiEnforcement && $0.cameraType != .redLight && $0.cameraType != .sectionEnd
        }) {
            return speedCam
        }
        return eligible.first(where: { $0.cameraType != .sectionEnd })
    }

    /// Pure pruning rule for `announcedCameraCoords`.
    /// Never prunes on temporary deceleration, vanished lookahead boost, or transient link switch.
    /// Clears a camera that is no longer ahead only when expired (`> 180s`), far away (`> max(1000, triggerDistM + 350)`),
    /// or confirmed > 60m behind the vehicle while > 250m away.
    nonisolated public static func shouldRetainAnnouncedCamera(
        record: AnnouncedCameraRecord,
        isStillAhead: Bool,
        vehicleCoordinate: CLLocationCoordinate2D,
        vehicleHeadingDegrees: Double,
        now: TimeInterval
    ) -> Bool {
        if isStillAhead {
            return true
        }
        if (now - record.announcedAt) > 180.0 {
            return false
        }
        let dist = planarApproxDistanceMeters(vehicleCoordinate, record.coordinate)
        let pruneRadius = max(1000.0, record.triggerDistM + 350.0)
        if dist > pruneRadius {
            return false
        }
        if dist > 250.0 {
            let bearingToCam = bearingDegrees(from: vehicleCoordinate, to: record.coordinate)
            let relAngle = angleDifferenceDegrees(vehicleHeadingDegrees, bearingToCam)
            if relAngle >= 110.0 {
                let behindMeters = dist * cos((180.0 - relAngle) * .pi / 180.0)
                if behindMeters > 60.0 {
                    return false
                }
            }
        }
        return true
    }

    /// Req #6 (v3.2.0): Unified TTA-based overspeed alert lead distance (`max(80m, min(dynamicCamDist, (speedKmh/3.6) * leadSeconds))`).
    /// Drives fixed/mobile camera overspeed beep, `"slow_down"` voice, red banner tint, and section-end overspeed alarm
    /// consistently at `TTA <= 10.0s` without altering the original camera initial announcement distance!
    nonisolated public static func overspeedAlertLeadDistanceMeters(
        speedKmh: Double,
        leadSeconds: Double = 10.0
    ) -> Double {
        let dynamicCamDist = dynamicCameraAnnouncementDistanceMeters(speedKmh: speedKmh)
        let speedMps = max(0.0, speedKmh / 3.6)
        let ttaDist = speedMps * max(1.0, leadSeconds)
        return max(80.0, min(dynamicCamDist, ttaDist))
    }

    nonisolated public static func shouldTriggerCameraOverspeedAlert(
        cameraDistanceMeters: Double,
        cameraSpeedLimitKmh: Int,
        cameraType: SHCameraType,
        currentSpeedKmh: Double,
        toleranceKmh: Int,
        isCameraAnnounced: Bool,
        leadSeconds: Double = 10.0
    ) -> Bool {
        guard isCameraAnnounced,
              cameraType != .sectionStart,
              cameraSpeedLimitKmh > 0 else {
            return false
        }
        guard currentSpeedKmh > Double(cameraSpeedLimitKmh + toleranceKmh) else {
            return false
        }
        let leadDist = overspeedAlertLeadDistanceMeters(speedKmh: currentSpeedKmh, leadSeconds: leadSeconds)
        return cameraDistanceMeters <= leadDist
    }

    nonisolated public static func shouldTriggerSectionEndOverspeedAlert(
        remainingMeters: Double,
        traveledMeters: Double,
        averageSpeedKmh: Double,
        speedLimitKmh: Int,
        currentSpeedKmh: Double,
        toleranceKmh: Int,
        leadSeconds: Double = 10.0
    ) -> Bool {
        guard speedLimitKmh > 0,
              traveledMeters >= 120.0,
              averageSpeedKmh > Double(speedLimitKmh + toleranceKmh) else {
            return false
        }
        let leadDist = overspeedAlertLeadDistanceMeters(speedKmh: currentSpeedKmh, leadSeconds: leadSeconds)
        return remainingMeters <= leadDist
    }

    /// Single source of truth for whether the top banner red overspeed alert surface is active.
    nonisolated public static func computeTopBannerRedOverspeedActive(
        enableOverspeedWarning: Bool,
        currentSpeedKmh: Double,
        toleranceKmh: Int,
        approachingCameras: [SHSpeedCameraAlert],
        activeSectionZone: SHSectionSpeedZoneState?,
        leadSeconds: Double = 10.0
    ) -> Bool {
        guard enableOverspeedWarning else { return false }
        let roundedSpeed = Int(currentSpeedKmh.rounded())
        let leadDist = overspeedAlertLeadDistanceMeters(speedKmh: currentSpeedKmh, leadSeconds: leadSeconds)
        let targetCam = approachingCameras.first(where: { $0.speedLimitKmh > 0 && $0.cameraType != .sectionStart })
            ?? approachingCameras.first
        if let cam = targetCam,
           cam.cameraType != .sectionStart,
           cam.speedLimitKmh > 0,
           cam.distanceMeters <= leadDist,
           roundedSpeed > (cam.speedLimitKmh + toleranceKmh) {
            return true
        }
        if let zone = activeSectionZone {
            return shouldTriggerSectionEndOverspeedAlert(
                remainingMeters: zone.remainingMeters,
                traveledMeters: zone.traveledMeters,
                averageSpeedKmh: zone.averageSpeedKmh,
                speedLimitKmh: zone.speedLimitKmh,
                currentSpeedKmh: currentSpeedKmh,
                toleranceKmh: toleranceKmh,
                leadSeconds: leadSeconds
            )
        }
        return false
    }

    /// Updates `isTopBannerRedOverspeedActive` strictly on Bool flip (returns `true` only when a write occurred).
    @discardableResult
    public func syncTopBannerRedOverspeedState() -> Bool {
        let nextRed = Self.computeTopBannerRedOverspeedActive(
            enableOverspeedWarning: themeManager.enableOverspeedWarning,
            currentSpeedKmh: currentSpeedKmh,
            toleranceKmh: themeManager.overspeedToleranceKmh,
            approachingCameras: approachingCameras,
            activeSectionZone: activeSectionSpeedZone,
            leadSeconds: 10.0
        )
        if isTopBannerRedOverspeedActive != nextRed {
            isTopBannerRedOverspeedActive = nextRed
            return true
        }
        return false
    }

    private func syncAudioNavigationState() {
        audioManager.isNavigatingOrSimulating = (driveMode == .activeNavigation || isSimulating)
    }

    public func setSceneActive(_ active: Bool) {
        isAppForegroundActive = active
        refreshIdleTimerAndPerformanceMode()
    }

    /// Bug #30 & Req #60 (v1.0.27) Fix: Applies independent IMU sampling rate & screen idle-timer policy.
    public func refreshIdleTimerAndPerformanceMode() {
        sensorFusion.setPerformanceSettings(themeManager.performanceSettings)
        let isActivelyMovingOrNavigating = (driveMode == .activeNavigation) ||
            isSimulating || isDeveloperAutoDriving || currentSpeedKmh >= 5.0
        let keepAwake = isAppForegroundActive &&
            (isActivelyMovingOrNavigating || themeManager.keepScreenAwakeWhileIdle)
        UIApplication.shared.isIdleTimerDisabled = keepAwake
    }

    public static func makePreviewController(modelContainer: ModelContainer) -> NavSessionController {
        let theme = ThemeManager()
        let audio = AudioPromptManager()
        let recorder = TripRecorder(modelContainer: modelContainer)
        return NavSessionController(
            routingClient: SHPreviewMapRoutingClient(),
            sensorFusion: SHPreviewTelemetryService(),
            themeManager: theme,
            audioManager: audio,
            tripRecorder: recorder
        )
    }

    /// Restores all routing preferences from UserDefaults (cold launch & `.sbak` restore).
    public func reloadPreferencesFromUserDefaults() {
        isLoadingPreferences = true
        defer { isLoadingPreferences = false }
        let d = UserDefaults.standard
        var restored = SHRoutePreferences()
        if let savedNum = d.object(forKey: Self.savedVehicleDefaultsKey) as? NSNumber,
           let savedMode = SHVehicleMode(rawValue: savedNum.uint8Value) {
            restored.vehicle = savedMode
        }
        if d.object(forKey: Self.savedAvoidTollsDefaultsKey) != nil {
            restored.avoidTolls = d.bool(forKey: Self.savedAvoidTollsDefaultsKey)
        }
        if d.object(forKey: Self.savedFewerTrafficLightsDefaultsKey) != nil {
            restored.fewerTrafficLights = d.bool(forKey: Self.savedFewerTrafficLightsDefaultsKey)
        }
        if d.object(forKey: Self.savedAvoidNarrowAlleysDefaultsKey) != nil {
            restored.avoidNarrowAlleys = d.bool(forKey: Self.savedAvoidNarrowAlleysDefaultsKey)
        } else if restored.vehicle == .scooter {
            restored.avoidNarrowAlleys = false
        }
        if d.object(forKey: Self.savedUnlockBigBikeFreewayDefaultsKey) != nil {
            restored.unlockBigBikeFreeway = d.bool(forKey: Self.savedUnlockBigBikeFreewayDefaultsKey)
        }
        if d.object(forKey: Self.savedUseOfflineTrafficDefaultsKey) != nil {
            restored.useOfflineTraffic = d.bool(forKey: Self.savedUseOfflineTrafficDefaultsKey)
        }
        restored.startLayer = preferences.startLayer
        preferences = restored
    }

    private func persistPreferencesToUserDefaults() {
        let d = UserDefaults.standard
        d.set(Int(preferences.vehicle.rawValue), forKey: Self.savedVehicleDefaultsKey)
        d.set(preferences.avoidTolls, forKey: Self.savedAvoidTollsDefaultsKey)
        d.set(preferences.fewerTrafficLights, forKey: Self.savedFewerTrafficLightsDefaultsKey)
        d.set(preferences.avoidNarrowAlleys, forKey: Self.savedAvoidNarrowAlleysDefaultsKey)
        d.set(preferences.unlockBigBikeFreeway, forKey: Self.savedUnlockBigBikeFreewayDefaultsKey)
        d.set(preferences.useOfflineTraffic, forKey: Self.savedUseOfflineTrafficDefaultsKey)
    }

    public func setVehicleMode(_ mode: SHVehicleMode) {
        var updated = preferences
        updated.vehicle = mode
        if mode == .scooter && UserDefaults.standard.object(forKey: Self.savedAvoidNarrowAlleysDefaultsKey) == nil {
            updated.avoidNarrowAlleys = false
        }
        preferences = updated
        themeManager.onVehicleModeChanged(mode)
        if isLiveStopsEditingActive {
            Task { await recalculateLiveStopsRouteAlternatives() }
        } else if driveMode == .activeNavigation, let dest = destinationCoordinate {
            Task {
                await startNavigation(
                    to: dest,
                    title: destinationName,
                    initialWaypoints: waypoints,
                    destinationHint: destinationHint
                )
            }
        } else if driveMode == .routePreview {
            Task { await recalculatePreviewRoutes() }
        }
    }

    // MARK: - Google Maps-Style Route Preview Mode (Req #31)

    /// Unified actionable maneuver steps helper (delegates to `SHCalculatedRoute.actionableManeuverSteps`).
    public static func actionableSteps(for route: SHCalculatedRoute?) -> [SHRouteStep] {
        route?.actionableManeuverSteps ?? []
    }

    /// Alternative preview routes (all computed preview routes other than the currently selected one),
    /// carrying each route's `routeID` so tapping an alternative polyline on the map switches schemes directly.
    public var alternativePreviewRoutePolylines: [SHAlternativeRouteOverlay] {
        guard driveMode == .routePreview || isLiveStopsEditingActive else { return [] }
        return previewRoutes
            .filter { $0.id != selectedPreviewRouteID }
            .map { SHAlternativeRouteOverlay(routeID: $0.id, coordinates: $0.coordinates) }
    }

    public func enterRoutePreview(
        destination: CLLocationCoordinate2D,
        title: String,
        address: String = "",
        routes: [SHCalculatedRoute] = [],
        selectedRouteID: UUID? = nil,
        weather: SHDestinationWeatherSummary? = nil,
        initialWaypoints: [SHRouteWaypoint] = [],
        destinationHint: SHDestinationHint? = nil
    ) {
        stopSimulation(restoreRealLocation: false, playEndPrompt: false)
        audioManager.stopAllPlayback()
        isLiveStopsEditingActive = false
        liveStopsEditSnapshot = nil
        driveMode = .routePreview
        waypoints = initialWaypoints
        destinationCoordinate = destination
        destinationName = title
        previewDestinationAddress = address
        self.destinationHint = destinationHint
            ?? SHDestinationHint.parse(fromAddress: address, preferRightSide: true)
            ?? SHDestinationHint.parse(fromAddress: title, preferRightSide: true)
        destinationEtaWeather = weather
        focusedStepID = nil
        previewFocusCoordinate = nil
        previewRoutes = routes
        if let chosen = routes.first(where: { $0.id == selectedRouteID }) ?? routes.first {
            selectedPreviewRouteID = chosen.id
            activeRoute = chosen
            remainingDistanceMeters = chosen.totalDistanceMeters
            remainingDurationSeconds = chosen.expectedTravelTimeSeconds
            prewarmFreewayTunnelCacheIfNeeded(for: chosen)
        } else {
            selectedPreviewRouteID = nil
            activeRoute = nil
        }
        previewFitBoundsTrigger &+= 1
        refreshIdleTimerAndPerformanceMode()

        if routes.isEmpty {
            Task { await recalculatePreviewRoutes() }
        } else if weather == nil {
            let etaSec = activeRoute?.expectedTravelTimeSeconds ?? 900
            Task {
                let etaDate = Date().addingTimeInterval(etaSec)
                if let w = await liveClient.fetchEtaWeather(at: destination, arrivalTime: etaDate),
                   driveMode == .routePreview {
                    destinationEtaWeather = w
                }
            }
        }
    }

    public func selectPreviewRoute(_ routeID: UUID) {
        guard (driveMode == .routePreview || isLiveStopsEditingActive),
              let chosen = previewRoutes.first(where: { $0.id == routeID }) else { return }
        selectedPreviewRouteID = chosen.id
        activeRoute = chosen
        remainingDistanceMeters = chosen.totalDistanceMeters
        remainingDurationSeconds = chosen.expectedTravelTimeSeconds
        focusedStepID = nil
        previewFocusCoordinate = nil
    }

    /// Focuses the map camera smoothly onto any maneuver step (supported in both Route Preview & Active Navigation).
    /// Always increments `focusedStepTrigger` so re-tapping the same step after panning still jumps back cleanly.
    public func focusRouteStep(_ step: SHRouteStep) {
        guard driveMode == .routePreview || driveMode == .activeNavigation else { return }
        focusedStepID = step.id
        previewFocusCoordinate = step.coordinate
        focusedStepTrigger &+= 1
    }

    /// Looks up a maneuver step by stable `UUID` on the currently displayed route and focuses the map onto it.
    public func focusRouteStep(id stepID: UUID) {
        guard driveMode == .routePreview || driveMode == .activeNavigation else { return }
        let route: SHCalculatedRoute? = (driveMode == .routePreview)
            ? (previewRoutes.first(where: { $0.id == selectedPreviewRouteID }) ?? activeRoute)
            : activeRoute
        guard let step = route?.steps.first(where: { $0.id == stepID }) else { return }
        focusRouteStep(step)
    }

    /// Clears the currently focused maneuver step highlight and coordinate target.
    public func clearFocusedStep() {
        focusedStepID = nil
        previewFocusCoordinate = nil
    }

    public func focusPreviewStep(_ coordinate: CLLocationCoordinate2D) {
        guard driveMode == .routePreview || driveMode == .activeNavigation else { return }
        focusedStepID = nil
        previewFocusCoordinate = coordinate
        focusedStepTrigger &+= 1
    }

    public func fitEntirePreviewRoute(allowDuringActiveNav: Bool = false) {
        guard driveMode == .routePreview || (allowDuringActiveNav && driveMode == .activeNavigation) else { return }
        focusedStepID = nil
        previewFocusCoordinate = nil
        previewFitBoundsTrigger &+= 1
    }

    public func recalculatePreviewRoutes() async {
        guard driveMode == .routePreview, let dest = destinationCoordinate else { return }
        isRecalculatingPreview = true
        defer { isRecalculatingPreview = false }

        // Req #83 (v1.0.40): Route Preview now fully honors all intermediate stops & route extensions!
        let computed = await calculateMultiStopRouteAlternatives(
            waypoints: waypoints,
            to: dest,
            destinationHint: destinationHint
        )
        guard driveMode == .routePreview else { return }
        previewRoutes = computed
        if let first = computed.first {
            selectedPreviewRouteID = first.id
            activeRoute = first
            remainingDistanceMeters = first.totalDistanceMeters
            remainingDurationSeconds = first.expectedTravelTimeSeconds
            prewarmFreewayTunnelCacheIfNeeded(for: first)
        } else {
            selectedPreviewRouteID = nil
            activeRoute = nil
        }
        focusedStepID = nil
        previewFocusCoordinate = nil
        previewFitBoundsTrigger &+= 1
    }

    public func startNavigationFromPreview() async {
        guard let dest = destinationCoordinate else { return }
        let selected = previewRoutes.first(where: { $0.id == selectedPreviewRouteID }) ?? activeRoute
        let title = destinationName
        let preservedWaypoints = waypoints
        let preservedHint = destinationHint
        isLiveStopsEditingActive = false
        liveStopsEditSnapshot = nil
        previewRoutes = []
        selectedPreviewRouteID = nil
        focusedStepID = nil
        previewFocusCoordinate = nil
        await startNavigation(
            to: dest,
            title: title,
            precomputedRoute: selected,
            initialWaypoints: preservedWaypoints,
            destinationHint: preservedHint
        )
    }

    public func startSimulationFromPreview() async {
        await startNavigationFromPreview()
        if driveMode == .activeNavigation {
            startSimulation()
        }
    }

    public func exitRoutePreview() {
        isLiveStopsEditingActive = false
        liveStopsEditSnapshot = nil
        previewRoutes = []
        selectedPreviewRouteID = nil
        previewDestinationAddress = ""
        destinationHint = nil
        focusedStepID = nil
        previewFocusCoordinate = nil
        waypoints = []
        activeRoute = nil
        destinationCoordinate = nil
        destinationName = ""
        destinationEtaWeather = nil
        driveMode = .cruiseRadar
        refreshIdleTimerAndPerformanceMode()
    }

    // MARK: - Start / Stop Modes

    /// Starts default always-on Cruise Radar location & enforcement protection silently on launch.
    public func startBrowseLocationUpdates() {
        if driveMode != .activeNavigation {
            driveMode = .cruiseRadar
        }
        refreshIdleTimerAndPerformanceMode()
        sensorFusion.start()
        tripRecorder.beginTripIfNeeded(modeLabel: "純巡航測速", vehicle: preferences.vehicle, destinationTitle: nil)
    }

    public func dismissActiveJunctionImage() {
        junctionViewCoordinator.dismissActive()
        dismissedJunctionImageName = loadedJunctionImageName
        activeJunctionImage = nil
        activeJunctionFallback = nil
        activeJunctionBuildings = []
    }

    public func updateActiveJunctionBuildings(forKey key: String, buildings: [SHJunctionLocalBuilding]) {
        guard activeJunctionFallback?.junctionKey == key else { return }
        activeJunctionBuildings = buildings
    }

    public func startCruiseRadarMode() {
        stopSimulation()
        driveMode = .cruiseRadar
        refreshIdleTimerAndPerformanceMode()
        sensorFusion.start()
        tripRecorder.beginTripIfNeeded(modeLabel: "純巡航測速", vehicle: preferences.vehicle, destinationTitle: nil)
    }

    // Developer Debug Mode methods extracted to `NavSession+DeveloperDebug.swift` (Audit #9, v1.0.25)

    public func startNavigation(
        to destination: CLLocationCoordinate2D,
        title: String,
        precomputedRoute: SHCalculatedRoute? = nil,
        initialWaypoints: [SHRouteWaypoint] = [],
        destinationHint: SHDestinationHint? = nil
    ) async {
        stopSimulation()
        resetSustainedParallelOffRouteState()
        let matchesCurrentDest = destinationCoordinate.map {
            Self.planarApproxDistanceMeters($0, destination) <= 5.0
        } ?? false
        let resolvedDestHint: SHDestinationHint? = destinationHint
            ?? (matchesCurrentDest ? self.destinationHint : nil)
            ?? (matchesCurrentDest ? SHDestinationHint.parse(fromAddress: previewDestinationAddress, preferRightSide: true) : nil)
            ?? SHDestinationHint.parse(fromAddress: title, preferRightSide: true)
        waypoints = initialWaypoints
        destinationName = title
        destinationCoordinate = destination
        self.destinationHint = resolvedDestHint

        // Req #85 (v1.0.42) + v3.4.1 Task 2: Unified start-route heading resolution (movement -> recent reliable
        // travel heading -> live orientation-corrected compass -> snapped road heading) plus local `pinnedOriginLinkID`
        // so starting navigation ALWAYS routes forward along the facing road without a missing start gap!
        let effectiveStartHeading = Self.resolveStartRouteHeading(
            speedKmh: currentSpeedKmh,
            isDeveloperDebugMode: isDeveloperDebugMode,
            currentHeading: currentHeading,
            lastReliableTravelHeadingDeg: lastReliableTravelHeadingDeg,
            hasValidCompassHeading: sensorFusion.hasValidCompassHeading,
            snappedRoadHeadingDeg: lastCommittedSnap?.roadHeadingDegrees
        )
        let usablePrecomputedRoute: SHCalculatedRoute? = {
            guard let pre = precomputedRoute, let firstPt = pre.coordinates.first else { return nil }
            // v3.4.1 Task 2: If the vehicle moved > 30m since preview or preview started off-origin, recalculate live!
            if Self.planarApproxDistanceMeters(currentCoordinate, firstPt) > 30.0 {
                return nil
            }
            return pre
        }()
        let route: SHCalculatedRoute?
        if let pre = usablePrecomputedRoute {
            route = pre
        } else {
            // Bug #68 + v3.4.1 Fix: Respect current snapped fast lane / elevated / expressway layer AND pin origin link
            // on a local `startPrefs` copy (never mutating `self.preferences`), with automatic unpinned retry fallback!
            var startPrefs = preferences
            if startPrefs.startLayer == .automatic, let snap = lastCommittedSnap {
                if snap.isElevated {
                    startPrefs.startLayer = .elevatedOnly
                } else if snap.laneLabel == "快車道" {
                    startPrefs.startLayer = .fastLaneOnly
                }
            }
            if let snap = lastCommittedSnap, snap.distanceMeters <= 16.0 {
                startPrefs.pinnedOriginLinkID = snap.globalLinkID
            }
            if let lockedRoute = await computeMultiLegRoute(
                from: currentCoordinate,
                waypoints: waypoints,
                to: destination,
                originHeadingDegrees: effectiveStartHeading,
                preferences: startPrefs,
                strategyLabel: "推薦路線",
                isReroute: false,
                rerouteBufferMeters: 0.0,
                destinationHint: resolvedDestHint
            ) {
                route = lockedRoute
            } else if startPrefs.pinnedOriginLinkID != nil {
                var unpinnedPrefs = startPrefs
                unpinnedPrefs.pinnedOriginLinkID = nil
                if let unpinnedRoute = await computeMultiLegRoute(
                    from: currentCoordinate,
                    waypoints: waypoints,
                    to: destination,
                    originHeadingDegrees: effectiveStartHeading,
                    preferences: unpinnedPrefs,
                    strategyLabel: "推薦路線",
                    isReroute: false,
                    rerouteBufferMeters: 0.0,
                    destinationHint: resolvedDestHint
                ) {
                    route = unpinnedRoute
                } else if unpinnedPrefs.startLayer != preferences.startLayer {
                    route = await computeMultiLegRoute(
                        from: currentCoordinate,
                        waypoints: waypoints,
                        to: destination,
                        originHeadingDegrees: effectiveStartHeading,
                        preferences: preferences,
                        strategyLabel: "推薦路線",
                        isReroute: false,
                        rerouteBufferMeters: 0.0,
                        destinationHint: resolvedDestHint
                    )
                } else {
                    route = nil
                }
            } else if startPrefs.startLayer != preferences.startLayer {
                route = await computeMultiLegRoute(
                    from: currentCoordinate,
                    waypoints: waypoints,
                    to: destination,
                    originHeadingDegrees: effectiveStartHeading,
                    preferences: preferences,
                    strategyLabel: "推薦路線",
                    isReroute: false,
                    rerouteBufferMeters: 0.0,
                    destinationHint: resolvedDestHint
                )
            } else {
                route = nil
            }
        }
        guard let route else { return }

        applyNewActiveRoute(route)
        driveMode = .activeNavigation
        driveSessionStartTimestamp = Date().timeIntervalSince1970
        didPlayFatigueBreakEasterEgg = false
        refreshIdleTimerAndPerformanceMode()

        sensorFusion.start()
        tripRecorder.beginTripIfNeeded(modeLabel: "導航行程", vehicle: preferences.vehicle, destinationTitle: title)
        // Bug #71, Req #25 & Bug #141 (v1.0.65): Evaluate INIT_CHECK immediately and prepend "開始導航" (egg_depart)
        // BEFORE initial road guidance in one atomic sequence so start-navigation voice ALWAYS plays first!
        voiceGuidanceEngine.language = audioManager.voiceLanguage
        voiceGuidanceEngine.includeLaneGuidance = themeManager.enableLaneGuidanceVoice
        let initialEmission: SHVoiceGuidanceEmission? = voiceGuidanceEngine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { vStep in
                let vIdx = min(max(0, vStep.polylineVertexIndex), max(0, cumulativeRemainingMeters.count - 1))
                let rawRem: Double = (vIdx < cumulativeRemainingMeters.count)
                    ? max(0.0, remainingDistanceMeters - cumulativeRemainingMeters[vIdx])
                    : vStep.distanceFromPrevMeters
                let vStopOffset: Double = (vStep.roadFRC <= 1 || vStep.isDestination) ? 0.0 : 14.0
                return max(0.0, rawRem - vStopOffset)
            },
            currentRouteStepIndex: currentStepIndex,
            signalContextForStep: { vStep in
                self.computeSignalAheadContext(for: vStep, in: route, currentSegIndex: 0)
            }
        )

        if let initialEmission {
            let pTag: String
            switch initialEmission.priority {
            case .p1Arrival: pTag = "P1"
            case .p2PreManeuver: pTag = "P2"
            case .p3Preview: pTag = "P3"
            case .p4PostManeuver: pTag = "P4"
            }
            lastVoiceDebugSummary = "[\(pTag) 啟程] \(initialEmission.renderedDefaultText)"
            var combinedTokens: [SHVoiceToken] = []
            if voiceGuidanceEngine.state != .arrived,
               themeManager.canSpeakEasterEgg,
               let departToken = audioManager.consumeEasterEggTokenIfEligible(slotID: "egg_depart", cooldownSeconds: 30.0) {
                combinedTokens.append(departToken)
            }
            if themeManager.canSpeakTurnGuidance {
                combinedTokens.append(contentsOf: initialEmission.tokens)
            }
            if voiceGuidanceEngine.state == .arrived {
                let destStep = voiceGuidanceEngine.steps.last(where: \.isDestination)
                enqueueFinalArrivalVoiceOnce(
                    defaultTokens: combinedTokens.isEmpty ? nil : combinedTokens,
                    fallbackSide: destStep?.destinationSide ?? .ahead,
                    includeSide: true,
                    isLowConfidence: destStep?.isLowConfidenceArrival ?? false
                )
                completeNavigationOnArrival(emitFallbackVoiceIfNotSpoken: false)
                return
            }
            if !combinedTokens.isEmpty {
                let hasDepartEgg = combinedTokens.contains(where: { $0.slotID == "egg_depart" })
                let initStepRouteIdx: Int? = (voiceGuidanceEngine.activeIndex < voiceGuidanceEngine.steps.count)
                    ? voiceGuidanceEngine.steps[voiceGuidanceEngine.activeIndex].routeStepIndex
                    : nil
                if let initStepRouteIdx {
                    lastSpokenRouteStepIndex = initStepRouteIdx
                }
                audioManager.enqueueNavigationTokens(
                    combinedTokens,
                    priority: initialEmission.priority,
                    isPostManeuverEntry: hasDepartEgg || initialEmission.isPostManeuverEntry,
                    isUrgentPreempt: (initialEmission.priority == .p1Arrival),
                    stepRouteIndex: initStepRouteIdx
                )
            }
        } else if voiceGuidanceEngine.state == .arrived {
            completeNavigationOnArrival(emitFallbackVoiceIfNotSpoken: false)
            return
        } else if themeManager.canSpeakEasterEgg {
            // Req #76 (v1.0.33): Playful Depart Cheer Easter Egg (slot egg_depart — solo fallback if no initial maneuver)
            audioManager.enqueueEasterEggPrompt(slotID: "egg_depart", cooldownSeconds: 30.0, allowQueueIfBusy: true)
        }
        let firstStep = route.steps[min(currentStepIndex, max(0, route.steps.count - 1))]
        NavLiveActivityController.shared.startOrUpdate(
            destination: title,
            nextRoad: firstStep.roadName,
            maneuverSymbol: firstStep.maneuver.sfSymbolName,
            distanceMeters: Int(distanceToNextManeuverMeters),
            etaMinutes: max(1, Int(route.expectedTravelTimeSeconds / 60))
        )

        let etaDate = Date().addingTimeInterval(route.expectedTravelTimeSeconds)
        let samples = await liveClient.fetchRouteWeatherSamples(
            coordinates: route.coordinates,
            totalDistanceMeters: route.totalDistanceMeters
        )
        if driveMode == .activeNavigation {
            routeWeatherSamples = samples
        }
        var resolvedWeather = samples.last?.summary(at: etaDate)
        if resolvedWeather == nil {
            resolvedWeather = await liveClient.fetchEtaWeather(at: destination, arrivalTime: etaDate)
        }
        if let weather = resolvedWeather {
            if driveMode == .activeNavigation {
                destinationEtaWeather = weather
            }
            // Req #76: Rainy destination reminder Easter Egg (slot egg_rain_alert) when >= 60% rain chance
            if themeManager.canSpeakEasterEgg && weather.precipitationProbabilityPercent >= 60 {
                audioManager.enqueueEasterEggPrompt(slotID: "egg_rain_alert", cooldownSeconds: 300.0, allowQueueIfBusy: true)
            }
        }
    }

    /// Req #116 (v1.0.63): Predicts compact weather icon + precipitation `%` for the exact estimated arrival time
    /// after completing `stepIndex` along the currently active route!
    public func predictedWeatherBadge(forStepAt stepIndex: Int, referenceDate: Date = Date()) -> SHStepWeatherBadge? {
        guard let route = activeRoute, stepIndex >= 0, stepIndex < route.steps.count else { return nil }
        var etaOffsetSec: Double = 0.0
        if stepIndex <= currentStepIndex {
            let curStep = route.steps[min(currentStepIndex, route.steps.count - 1)]
            let ratio = curStep.distanceMeters > 1.0
                ? min(1.0, max(0.0, distanceToNextManeuverMeters / curStep.distanceMeters))
                : 0.0
            etaOffsetSec = curStep.durationSeconds * ratio
        } else {
            let curStep = route.steps[min(currentStepIndex, route.steps.count - 1)]
            let firstRatio = curStep.distanceMeters > 1.0
                ? min(1.0, max(0.0, distanceToNextManeuverMeters / curStep.distanceMeters))
                : 0.0
            etaOffsetSec += curStep.durationSeconds * firstRatio
            if currentStepIndex + 1 <= stepIndex {
                for idx in (currentStepIndex + 1)...stepIndex {
                    etaOffsetSec += max(0.0, route.steps[idx].durationSeconds)
                }
            }
        }
        let stepCoord = route.steps[stepIndex].coordinate
        let targetDate = referenceDate.addingTimeInterval(max(0.0, etaOffsetSec))
        return ServerlessLiveClient.weatherBadge(
            for: stepCoord,
            at: targetDate,
            samples: routeWeatherSamples,
            fallback: destinationEtaWeather
        )
    }

    func applyNewActiveRoute(_ route: SHCalculatedRoute) {
        let oldToken = activeRouteToken
        activeRouteToken = 0
        let newLinks = route.linkIDs
        Task { [routingClient, weak self] in
            if oldToken != 0 {
                await routingClient.clearActiveRouteHandle(oldToken)
            }
            let registered = await routingClient.registerActiveRouteLinks(newLinks)
            await MainActor.run {
                if self?.activeRoute?.id == route.id {
                    self?.activeRouteToken = registered
                } else if registered != 0 {
                    Task { await routingClient.clearActiveRouteHandle(registered) }
                }
            }
        }
        activeRoute = route
        focusedStepID = nil
        previewFocusCoordinate = nil
        currentStepIndex = (route.steps.count > 1 && route.steps[0].maneuver == .depart) ? 1 : 0
        activePolylineSegmentIndex = 0
        activePolylineSegmentFraction = 0.0
        activeRouteLinkIndex = 0
        consecutiveOffRouteSamples = 0
        resetSustainedParallelOffRouteState()
        activeAnnouncedCamera = nil
        activeAnnouncedCameras.removeAll()
        junctionViewCoordinator.reset()
        cachedJunctionEventsRouteID = nil
        cachedJunctionEvents = []
        loadedJunctionImageName = nil
        dismissedJunctionImageName = nil
        activeJunctionImage = nil
        activeJunctionFallback = nil
        activeJunctionFallbackDistanceMeters = 0.0
        activeJunctionBuildings = []
        cumulativeRemainingMeters = Self.buildCumulativeRemainingTable(for: route.coordinates)
        let effectiveVoiceSteps = NavVoiceGuidanceEngine.buildSteps(
            from: route,
            cumulativeRemainingMeters: cumulativeRemainingMeters,
            destinationCoordinate: destinationCoordinate
        )
        voiceGuidanceEngine.reset(steps: effectiveVoiceSteps, initialSpeedKmh: currentSpeedKmh)
        hasCompletedArrivalForActiveRoute = false
        lastSpokenRouteStepIndex = nil
        remainingDistanceMeters = route.totalDistanceMeters
        remainingDurationSeconds = route.expectedTravelTimeSeconds
        if currentStepIndex < route.steps.count {
            let step = route.steps[currentStepIndex]
            let vtx = min(step.polylineVertexIndex, max(0, cumulativeRemainingMeters.count - 1))
            let rawDist = max(0.0, remainingDistanceMeters - cumulativeRemainingMeters[vtx])
            let stopLineOffset: Double = (step.roadFRC <= 1) ? 0.0 : 14.0
            distanceToNextManeuverMeters = max(0.0, rawDist - stopLineOffset)
        } else {
            distanceToNextManeuverMeters = route.steps.first?.distanceMeters ?? 0
        }
        prewarmFreewayTunnelCacheIfNeeded(for: route)
    }

    /// Shared voice trigger lead-time distance compensation using smoothed speed and hardware latency only
    /// (`dPre(v) = v * 7.0s` already carries reaction time, so avoid double-counting 3+ seconds of lead).
    func currentVoiceLagPredictMeters() -> Double {
        let smoothSpeedMps = max(0.0, voiceGuidanceEngine.currentSmoothedSpeedMps)
        guard smoothSpeedMps >= (8.0 / 3.6) else { return 0.0 }
        let btLeadSec = Double(audioManager.bluetoothLeadInSilenceMs) / 1000.0
        let voiceLeadSec: Double = isSimulating
            ? min(1.5, max(0.75, 0.80 + btLeadSec))
            : min(1.8, max(0.8, 0.85 + btLeadSec))
        return smoothSpeedMps * voiceLeadSec
    }

    // Waypoints management & multi-leg chaining extracted to `NavSession+Waypoints.swift` (Audit #9, v1.0.25)

    /// Speaks the final arrival announcement STRICTLY ONCE per active route:
    /// - If custom voice pack / VOICEVOX has `egg_arrived`, plays `egg_arrived` INSTEAD OF stacking `arrived` + `egg_arrived`!
    /// - Otherwise plays standard `arrived` (without repeating left/right side if already announced moments earlier).
    private func enqueueFinalArrivalVoiceOnce(
        defaultTokens: [SHVoiceToken]?,
        fallbackSide: SHDestinationSide,
        includeSide: Bool,
        isLowConfidence: Bool = false
    ) {
        guard !hasCompletedArrivalForActiveRoute else { return }
        hasCompletedArrivalForActiveRoute = true
        guard themeManager.canSpeakTurnGuidance else { return }
        if !isLowConfidence && audioManager.canPlayEasterEggVoice(for: "egg_arrived") {
            let vLang = audioManager.voiceLanguage
            let eggTok = SHVoiceToken(
                slotID: "egg_arrived",
                text: SHVoiceSlotCatalog.defaultText(for: "egg_arrived", language: vLang),
                pauseAfter: false
            )
            audioManager.enqueueNavigationTokens([eggTok], priority: .p1Arrival, allowSoftYield: false)
        } else {
            let tokens = defaultTokens ?? NavVoiceGuidanceEngine.buildArrivalAnnouncement(
                side: fallbackSide,
                includeSide: includeSide,
                isLowConfidence: isLowConfidence,
                language: audioManager.voiceLanguage
            )
            audioManager.enqueueNavigationTokens(tokens, priority: .p1Arrival, allowSoftYield: false)
        }
    }

    /// Bug #130 (v1.0.58): Immediately ends active navigation upon arriving at the final destination
    /// while preserving the queued P1 arrival speech so it plays STRICTLY ONCE and never loops!
    func completeNavigationOnArrival(emitFallbackVoiceIfNotSpoken: Bool = false) {
        guard driveMode == .activeNavigation else { return }
        let destStep = voiceGuidanceEngine.steps.last(where: \.isDestination)
        let destSide: SHDestinationSide = destStep?.destinationSide ?? .ahead
        let alreadySpokeApproachSide = destStep?.preAnnounced ?? false
        let isLowConfidence = destStep?.isLowConfidenceArrival ?? false
        let wasSimulating = isSimulating
        if emitFallbackVoiceIfNotSpoken {
            enqueueFinalArrivalVoiceOnce(
                defaultTokens: nil,
                fallbackSide: destSide,
                includeSide: !alreadySpokeApproachSide,
                isLowConfidence: isLowConfidence
            )
        } else {
            hasCompletedArrivalForActiveRoute = true
        }
        // Stop simulation WITHOUT killing audio so "已抵達目的地" finishes cleanly!
        stopSimulation(restoreRealLocation: wasSimulating, playEndPrompt: false, stopAudio: false)
        sensorFusion.clearManualLayerLock()
        tripRecorder.finishActiveTrip()
        NavLiveActivityController.shared.end()
        driveMode = .cruiseRadar
        refreshIdleTimerAndPerformanceMode()
        let oldToken = activeRouteToken
        activeRouteToken = 0
        if oldToken != 0 {
            Task { [routingClient] in await routingClient.clearActiveRouteHandle(oldToken) }
        }
        activeRoute = nil
        isLiveStopsEditingActive = false
        liveStopsEditSnapshot = nil
        previewRoutes = []
        selectedPreviewRouteID = nil
        focusedStepID = nil
        previewFocusCoordinate = nil
        waypoints = []
        destinationCoordinate = nil
        destinationName = ""
        destinationHint = nil
        activePolylineSegmentIndex = 0
        activePolylineSegmentFraction = 0.0
        cumulativeRemainingMeters = []
        remainingDistanceMeters = 0
        remainingDurationSeconds = 0
        distanceToNextManeuverMeters = 0
        consecutiveOffRouteSamples = 0
        resetSustainedParallelOffRouteState()
        voiceGuidanceEngine.reset(steps: [])
        lastSpokenRouteStepIndex = nil
        junctionViewCoordinator.reset()
        cachedJunctionEventsRouteID = nil
        cachedJunctionEvents = []
        loadedJunctionImageName = nil
        dismissedJunctionImageName = nil
        activeJunctionImage = nil
        activeJunctionFallback = nil
        activeJunctionFallbackDistanceMeters = 0.0
        activeJunctionBuildings = []
        destinationEtaWeather = nil
        routeWeatherSamples = []
        freewayLaneSpeedAdvisory = nil
        wasInTunnelForLaneAdvisory = false
        recentlyExitedTunnelName = ""
        recentlyExitedTunnelTimestamp = 0
        showParallelLayerSwitchButton = false
        preferences.startLayer = .automatic
    }

    public func stopSession() {
        stopSimulation(restoreRealLocation: false, playEndPrompt: false)
        audioManager.stopAllPlayback()
        sensorFusion.clearManualLayerLock()
        tripRecorder.finishActiveTrip()
        NavLiveActivityController.shared.end()
        // Always return seamlessly to default always-on Cruise Radar protection (never drop to unguarded idle!)
        driveMode = .cruiseRadar
        refreshIdleTimerAndPerformanceMode()
        let oldStopToken = activeRouteToken
        activeRouteToken = 0
        if oldStopToken != 0 {
            Task { [routingClient] in await routingClient.clearActiveRouteHandle(oldStopToken) }
        }
        activeRoute = nil
        isLiveStopsEditingActive = false
        liveStopsEditSnapshot = nil
        previewRoutes = []
        selectedPreviewRouteID = nil
        focusedStepID = nil
        previewFocusCoordinate = nil
        waypoints = []
        destinationCoordinate = nil
        destinationName = ""
        destinationHint = nil
        activePolylineSegmentIndex = 0
        activePolylineSegmentFraction = 0.0
        cumulativeRemainingMeters = []
        lastDoorplateUpdateTimestamp = 0
        resetSustainedParallelOffRouteState()
        voiceGuidanceEngine.reset(steps: [])
        lastSpokenRouteStepIndex = nil
        announcedCameraCoords.removeAll()
        overspeedSlowDownSpokenCameraIDs.removeAll()
        lastSectionStartLimitSpokenTimestamp = 0
        lastSectionStartLimitSpokenKmh = 0
        junctionViewCoordinator.reset()
        cachedJunctionEventsRouteID = nil
        cachedJunctionEvents = []
        loadedJunctionImageName = nil
        dismissedJunctionImageName = nil
        activeJunctionImage = nil
        activeJunctionFallback = nil
        activeJunctionFallbackDistanceMeters = 0.0
        activeJunctionBuildings = []
        approachingCameras = []
        activeSectionSpeedZone = nil
        if isTopBannerRedOverspeedActive {
            isTopBannerRedOverspeedActive = false
        }
        pendingSectionStartCam = nil
        sectionStartTimestamp = 0
        sectionTraveledMeters = 0
        sectionLastCoord = nil
        sawSectionEndGateAhead = false
        announcedSectionEndApproaching = false
        lastSectionOverspeedVoiceTimestamp = 0
        lastSectionTargetSpeedKmh = nil
        destinationEtaWeather = nil
        routeWeatherSamples = []
        freewayLaneSpeedAdvisory = nil
        wasInTunnelForLaneAdvisory = false
        recentlyExitedTunnelName = ""
        recentlyExitedTunnelTimestamp = 0
        showParallelLayerSwitchButton = false
        preferences.startLayer = .automatic
        themeManager.setTunnelEnvironment(false)
        lastSnappedLinkID = nil
        lastCommittedSnap = nil
        pendingSwitchLinkID = nil
        pendingSwitchCount = 0
        lastReliableTravelHeadingDeg = nil
        if isDeveloperDebugMode {
            // Stay pinned at Developer virtual origin until user explicitly exits Debug Mode
            Task { @MainActor [weak self] in
                await self?.injectDeveloperTelemetryTick(dtSeconds: 0.0)
            }
        } else if let realSample = lastRealHardwareSample {
            rawGPSCoordinate = realSample.coordinate
            currentCoordinate = realSample.coordinate
            currentSpeedKmh = realSample.speedKmh
            Task { @MainActor [weak self] in
                await self?.processTelemetrySample(realSample)
            }
        }
        sensorFusion.start()
    }

    // MARK: - Item #5 Refinement: Bottom Road-Strip Parallel Lane / Layer Switcher

    public func refreshParallelRoadOptions() async {
        availableParallelRoadOptions = await routingClient.parallelRoadOptions(
            at: rawGPSCoordinate,
            headingDegrees: currentSpeedKmh > 4.0 ? currentHeading : nil,
            vehicle: preferences.vehicle,
            unlockBigBikeFreeway: preferences.unlockBigBikeFreeway,
            currentLinkID: lastSnappedLinkID
        )
    }

    public func selectRoadLayerLock(_ lock: SHRoadLayerLock) async {
        isSwitchingRoadLayer = true
        isRerouting = true
        defer {
            isSwitchingRoadLayer = false
            isRerouting = false
        }

        let prevElevated = isOnElevatedRoad
        let prevTunnel = isInTunnel
        sensorFusion.setManualLayerLock(lock)
        if lock != .elevatedOnly {
            sensorFusion.clearUnderpassBarometerLatch()
            sensorFusion.clearElevatedBarometerLatch()
        }
        preferences.startLayer = lock
        // Reset Bug #17 hysteresis immediately so the user's explicit lane/layer choice takes effect at once
        lastSnappedLinkID = nil
        lastCommittedSnap = nil
        pendingSwitchLinkID = nil
        pendingSwitchCount = 0
        consecutiveOffRouteSamples = 0
        resetSustainedParallelOffRouteState()
        lastDoorplateUpdateTimestamp = 0

        let snapHeading: Double? = lastReliableTravelHeadingDeg ?? (currentSpeedKmh > 3.5 ? currentHeading : nil)
        let freshSnap = await routingClient.snapLocation(
            rawGPSCoordinate,
            headingDegrees: snapHeading,
            vehicle: preferences.vehicle,
            layerLock: lock,
            unlockBigBikeFreeway: preferences.unlockBigBikeFreeway,
            previousLinkID: nil,
            activeRouteToken: 0,
            verticalLayerHint: (lock == .elevatedOnly) ? 1 : 0,
            horizontalAccuracyMeters: 10.0
        )
        if let freshSnap {
            let snapOnRoute = (driveMode == .activeNavigation) && (activeRoute?.linkIDs.contains(freshSnap.globalLinkID) ?? false)
            applyCommittedSnap(
                freshSnap,
                isDeadReckoningInTunnel: false,
                speedKmh: currentSpeedKmh,
                travelHeadingFallback: snapHeading,
                hasFreshMovementHeading: false,
                isOnActiveRoute: snapOnRoute
            )
        }

        // v3.1.21: If the user manually corrected out of an elevated expressway or underpass (e.g. 台64線 -> 景平路平面,
        // or 辛亥路地下道 -> 慢車道), immediately stop any falsely triggered Section Speed Zone from the wrong layer!
        if activeSectionSpeedZone != nil || pendingSectionStartCam != nil {
            let switchedOutOfElevated = (sectionStartedIsElevated || prevElevated) &&
                (lock == .surfaceOnly || lock == .slowLaneOnly || lock == .fastLaneOnly || (freshSnap != nil && !freshSnap!.isElevated))
            let switchedOutOfTunnel = (sectionStartedIsTunnel || prevTunnel) &&
                (lock == .surfaceOnly || lock == .slowLaneOnly || lock == .fastLaneOnly || (freshSnap != nil && !freshSnap!.isTunnel))
            let switchedIntoElevated = !sectionStartedIsElevated &&
                (lock == .elevatedOnly || (freshSnap?.isElevated == true))
            let switchedRoadNameChanged: Bool = {
                guard let newRoad = freshSnap?.roadName, !newRoad.isEmpty, !sectionStartedRoadName.isEmpty else { return false }
                return newRoad != sectionStartedRoadName &&
                    !newRoad.contains(sectionStartedRoadName) &&
                    !sectionStartedRoadName.contains(newRoad)
            }()
            if switchedOutOfElevated || switchedOutOfTunnel || switchedIntoElevated || switchedRoadNameChanged || lock != .automatic {
                cancelActiveSectionSpeedZone()
                syncTopBannerRedOverspeedState()
            }
        }

        if driveMode == .activeNavigation, let dest = destinationCoordinate {
            lastRerouteTimestamp = Date().timeIntervalSince1970
            if themeManager.canSpeakReroute {
                audioManager.enqueuePrompt(slotID: "reroute")
            }
            let rerouteOrigin = freshSnap?.snappedCoordinate ?? rawGPSCoordinate
            let rerouteHeading = freshSnap?.roadHeadingDegrees ?? snapHeading
            var reroutePrefs = preferences
            reroutePrefs.startLayer = lock
            var rerouted = await computeMultiLegRoute(
                from: rerouteOrigin,
                waypoints: waypoints,
                to: dest,
                originHeadingDegrees: rerouteHeading,
                preferences: reroutePrefs,
                strategyLabel: lock.displayBadge,
                isReroute: false,
                rerouteBufferMeters: 0.0,
                destinationHint: destinationHint
            )
            // Fallback: if strict fastLaneOnly / slowLaneOnly failed to find a route at this exact coordinate,
            // retry on .surfaceOnly (and then .automatic) so manual road correction ALWAYS recalculates!
            if rerouted == nil && (lock == .fastLaneOnly || lock == .slowLaneOnly) {
                reroutePrefs.startLayer = .surfaceOnly
                rerouted = await computeMultiLegRoute(
                    from: rerouteOrigin,
                    waypoints: waypoints,
                    to: dest,
                    originHeadingDegrees: rerouteHeading,
                    preferences: reroutePrefs,
                    strategyLabel: lock.displayBadge,
                    isReroute: false,
                    rerouteBufferMeters: 0.0,
                    destinationHint: destinationHint
                )
            }
            if rerouted == nil && reroutePrefs.startLayer != .automatic {
                reroutePrefs.startLayer = .automatic
                rerouted = await computeMultiLegRoute(
                    from: rerouteOrigin,
                    waypoints: waypoints,
                    to: dest,
                    originHeadingDegrees: rerouteHeading,
                    preferences: reroutePrefs,
                    strategyLabel: lock.displayBadge,
                    isReroute: false,
                    rerouteBufferMeters: 0.0,
                    destinationHint: destinationHint
                )
            }
            if let rerouted {
                applyNewActiveRoute(rerouted)
            }
        }
        await refreshParallelRoadOptions()
    }

    public func switchParallelRoadLayer() async {
        let locked = sensorFusion.toggleElevatedSurfaceManualLock(currentlyElevated: isOnElevatedRoad)
        await selectRoadLayerLock(locked)
    }

    /// v3.4.3 Pure Displayed-Heading Resolution Policy (Gate 1 & Gate 2 audited):
    /// - `snapIsWrongWay == true`: NEVER invert a wrong-way arrow; preserve `liveHeading`.
    /// - `isDeadReckoningInTunnel == true`: follow snapped tunnel road tangent.
    /// - `speedKmh >= 4.5`:
    ///   - If `!hasFreshMovementHeading` (only stale `lastReliableTravelHeadingDeg`, not fresh GPS Doppler)
    ///     and `snapDistanceMeters <= 12.0`: align cleanly to `snapRoadHeadingDegrees` so stale pre-turn
    ///     heading never vetoes the newly snapped road!
    ///   - If `hasFreshMovementHeading`: align to `snapRoadHeadingDegrees` when angle diff <= 45° (or <= 75°
    ///     on active route with `snapDistanceMeters <= 10.0`); follow `liveHeading` only on genuine > 75° cross/U-turns.
    /// - `speedKmh < 4.5`: follow live compass `liveHeading ?? snapRoadHeadingDegrees` (preserves v3.4.1 stationary/landscape compass).
    nonisolated public static func resolveDisplayedHeading(
        snapRoadHeadingDegrees: Double,
        snapIsWrongWay: Bool,
        snapDistanceMeters: Double,
        isDeadReckoningInTunnel: Bool,
        speedKmh: Double,
        liveHeading: Double?,
        hasFreshMovementHeading: Bool,
        isOnActiveRoute: Bool
    ) -> Double? {
        if snapIsWrongWay {
            return liveHeading
        }
        if isDeadReckoningInTunnel {
            return snapRoadHeadingDegrees
        }
        if speedKmh >= 4.5 {
            if !hasFreshMovementHeading {
                if snapDistanceMeters <= 12.0 {
                    return snapRoadHeadingDegrees
                }
                return liveHeading ?? snapRoadHeadingDegrees
            }
            if let liveHdg = liveHeading {
                let diff = angleDifferenceDegrees(liveHdg, snapRoadHeadingDegrees)
                if diff <= 45.0 {
                    return snapRoadHeadingDegrees
                }
                if diff <= 75.0 && isOnActiveRoute && snapDistanceMeters <= 10.0 {
                    return snapRoadHeadingDegrees
                }
                return liveHdg
            }
            return snapRoadHeadingDegrees
        }
        return liveHeading ?? snapRoadHeadingDegrees
    }

    private func applyCommittedSnap(
        _ snap: SHRoadSnapInfo,
        isDeadReckoningInTunnel: Bool,
        speedKmh: Double,
        travelHeadingFallback: Double? = nil,
        hasFreshMovementHeading: Bool = false,
        isOnActiveRoute: Bool = false,
        sampleTimestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        lastSnappedLinkID = snap.globalLinkID
        lastCommittedSnap = snap
        currentCoordinate = snap.snappedCoordinate
        if let resolvedHeading = Self.resolveDisplayedHeading(
            snapRoadHeadingDegrees: snap.roadHeadingDegrees,
            snapIsWrongWay: snap.isWrongWay,
            snapDistanceMeters: snap.distanceMeters,
            isDeadReckoningInTunnel: isDeadReckoningInTunnel,
            speedKmh: speedKmh,
            liveHeading: travelHeadingFallback,
            hasFreshMovementHeading: hasFreshMovementHeading,
            isOnActiveRoute: isOnActiveRoute
        ) {
            currentHeading = resolvedHeading
        }
        if !snap.roadName.isEmpty {
            if currentRoadName != snap.roadName { currentRoadName = snap.roadName }
        } else if currentRoadName.contains("匝道") && !snap.isElevated {
            // Avoid freezing a stale highway exit-ramp name (e.g. 長安東路出口匝道) after moving onto an unnamed surface slip lane
            currentRoadName = snap.isRamp ? "聯絡道" : ""
        }
        if currentLaneLabel != snap.laneLabel { currentLaneLabel = snap.laneLabel }
        if currentRouteNumber != snap.routeNumber { currentRouteNumber = snap.routeNumber }
        if currentRouteDirection != snap.routeDirection { currentRouteDirection = snap.routeDirection }
        if currentRouteMileageKm != snap.routeMileageKm { currentRouteMileageKm = snap.routeMileageKm }
        // v1.0.22 Integrated MAP datasets (equality-guarded to avoid unnecessary SwiftUI invalidations)
        if !snap.adminDistrict.isEmpty && currentAdminDistrict != snap.adminDistrict {
            currentAdminDistrict = snap.adminDistrict
        }
        if currentHeightLimitMeters != snap.heightLimitMeters {
            currentHeightLimitMeters = snap.heightLimitMeters
        }
        if openShoulderActive != snap.openShoulderActive {
            openShoulderActive = snap.openShoulderActive
        }
        if openShoulderSpeedKmh != snap.openShoulderSpeedKmh {
            openShoulderSpeedKmh = snap.openShoulderSpeedKmh
        }
        if openShoulderHours != snap.openShoulderHours {
            openShoulderHours = snap.openShoulderHours
        }
        if roadkillHazardAhead != snap.roadkillHazardAhead {
            roadkillHazardAhead = snap.roadkillHazardAhead
        }
        let roundedRk = (snap.roadkillDistanceMeters / 10.0).rounded() * 10.0
        if roadkillDistanceMeters != roundedRk {
            roadkillDistanceMeters = roundedRk
        }
        if nextHighwayFacilityName != snap.nextHighwayFacilityName {
            nextHighwayFacilityName = snap.nextHighwayFacilityName
        }
        let roundedFac = (snap.nextHighwayFacilityDistMeters / 50.0).rounded() * 50.0
        if nextHighwayFacilityDistMeters != roundedFac {
            nextHighwayFacilityDistMeters = roundedFac
        }
        // Req #15 Fix: Update nearby doorplate at most once every 1.0 second to avoid rapid churn
        if lastDoorplateUpdateTimestamp == 0 || (sampleTimestamp - lastDoorplateUpdateTimestamp) >= 1.0 {
            if currentNearbyDoorplate != snap.nearbyDoorplate {
                currentNearbyDoorplate = snap.nearbyDoorplate
            }
            lastDoorplateUpdateTimestamp = sampleTimestamp
        }
        if snap.speedLimitKmh > 0 && currentSpeedLimitKmh != snap.speedLimitKmh { currentSpeedLimitKmh = snap.speedLimitKmh }
        if currentFreeDriveLaneArrows != snap.upcomingLaneArrows {
            currentFreeDriveLaneArrows = snap.upcomingLaneArrows
        }
        if isOnElevatedRoad != snap.isElevated { isOnElevatedRoad = snap.isElevated }
        if isInTunnel != snap.isTunnel { isInTunnel = snap.isTunnel }
        if showParallelLayerSwitchButton != snap.hasParallelElevatedOrSurface {
            showParallelLayerSwitchButton = snap.hasParallelElevatedOrSurface
        }
        sensorFusion.notifyParallelOverlapState(snap.hasParallelElevatedOrSurface)
        // Bug #140 (v1.0.65): Once cleanly committed to a non-elevated, non-ramp surface road outside
        // parallel viaduct overlap, clear any leftover elevated barometer latch.
        if !snap.isElevated && !snap.isRamp && !snap.hasParallelElevatedOrSurface && preferences.startLayer == .automatic {
            sensorFusion.clearElevatedBarometerLatch()
        }
        sensorFusion.currentRoadIsTunnel = snap.isTunnel
        sensorFusion.tunnelReferenceHeadingDeg = snap.isTunnel ? snap.roadHeadingDegrees : nil
        themeManager.setTunnelEnvironment(snap.isTunnel)
    }

    // Simulation Mode extracted to `NavSession+Simulation.swift` (Audit #9, v1.0.25)

    // MARK: - Core 1Hz-10Hz Telemetry & Guidance Pipeline

    func processTelemetrySample(_ sample: SHFusedTelemetrySample) async {
        // Serialize overlapping telemetry tasks without EVER dropping a fresh real GPS fix!
        if isProcessingTelemetrySample && !isSimulating {
            if !sample.isPredictedSubTick {
                queuedRealTelemetrySample = sample
            }
            return
        }
        isProcessingTelemetrySample = true
        defer { isProcessingTelemetrySample = false }

        var activeSample: SHFusedTelemetrySample? = sample
        while let currentSample = activeSample {
            activeSample = nil
            await executeTelemetrySample(currentSample)
            if !isSimulating, let queued = queuedRealTelemetrySample {
                queuedRealTelemetrySample = nil
                activeSample = queued
            }
        }
    }

    private func executeTelemetrySample(_ sample: SHFusedTelemetrySample) async {
        // Never fight an in-flight manual road-layer correction & route recalculation
        if isSwitchingRoadLayer {
            rawGPSCoordinate = sample.coordinate
            currentSpeedKmh = sample.speedKmh
            syncTopBannerRedOverspeedState()
            return
        }
        // Sync preferences.startLayer back to .automatic once SensorFusion auto-releases a temporary elevated/surface lock
        if (preferences.startLayer == .elevatedOnly || preferences.startLayer == .surfaceOnly) &&
           sample.inferredLayerLock == .automatic {
            preferences.startLayer = .automatic
        }

        rawGPSCoordinate = sample.coordinate
        currentSpeedKmh = sample.speedKmh
        isDeadReckoningInTunnel = sample.isDeadReckoningInTunnel

        if sample.hasReliableMovementHeading && sample.speedKmh >= 4.5 {
            lastReliableTravelHeadingDeg = sample.headingDegrees
        } else if isSimulating {
            lastReliableTravelHeadingDeg = sample.headingDegrees
        }
        let effectiveHeadingHint: Double? = sample.hasReliableMovementHeading
            ? sample.headingDegrees
            : lastReliableTravelHeadingDeg

        // 1. Curve, Heading, 3D Barometric HMM-Hysteresis & Wrong-Way Guard (zero-copy activeRouteToken handle!)
        let routeTokenForAffinity: UInt64 = (driveMode == .activeNavigation) ? activeRouteToken : 0
        var rawMatchedSnap = await routingClient.snapLocation(
            sample.coordinate,
            headingDegrees: effectiveHeadingHint,
            vehicle: preferences.vehicle,
            layerLock: sample.inferredLayerLock,
            unlockBigBikeFreeway: preferences.unlockBigBikeFreeway,
            previousLinkID: lastSnappedLinkID,
            activeRouteToken: routeTokenForAffinity,
            verticalLayerHint: sample.verticalLayerHint,
            horizontalAccuracyMeters: sample.horizontalAccuracyMeters
        )
        if sample.inferredLayerLock != .automatic && preferences.startLayer == .automatic {
            let needsAutomaticProbe = (rawMatchedSnap == nil) ||
                (rawMatchedSnap!.distanceMeters > 18.0) ||
                rawMatchedSnap!.isWrongWay
            if needsAutomaticProbe {
                if let autoSnap = await routingClient.snapLocation(
                    sample.coordinate,
                    headingDegrees: effectiveHeadingHint,
                    vehicle: preferences.vehicle,
                    layerLock: .automatic,
                    unlockBigBikeFreeway: preferences.unlockBigBikeFreeway,
                    previousLinkID: lastSnappedLinkID,
                    activeRouteToken: routeTokenForAffinity,
                    verticalLayerHint: sample.verticalLayerHint,
                    horizontalAccuracyMeters: sample.horizontalAccuracyMeters
                ) {
                    let curDist = rawMatchedSnap?.distanceMeters ?? .greatestFiniteMagnitude
                    let autoIsClearlyBetter = (rawMatchedSnap == nil) ||
                        (rawMatchedSnap!.isWrongWay && !autoSnap.isWrongWay) ||
                        (!autoSnap.isWrongWay && autoSnap.distanceMeters <= 15.0 && (autoSnap.distanceMeters + 8.0) < curDist)
                    if autoIsClearlyBetter {
                        rawMatchedSnap = autoSnap
                        if !autoSnap.isElevated {
                            sensorFusion.clearElevatedBarometerLatch()
                        }
                    }
                }
            }
        }
        let currentlyLockedInTunnel = (lastCommittedSnap?.isTunnel == true)
        let crispOpenSkyOnSurface = !sample.isDeadReckoningInTunnel &&
            sample.horizontalAccuracyMeters <= 10.0 &&
            sample.relativeClimb8sMeters > -1.5
        let allowStatelessFallback = !currentlyLockedInTunnel || crispOpenSkyOnSurface
        if allowStatelessFallback,
           let curSnap = rawMatchedSnap,
           (curSnap.isWrongWay || (preferences.startLayer == .automatic && curSnap.distanceMeters > 20.0)),
           (lastSnappedLinkID != nil || routeTokenForAffinity != 0) {
            let currentlyOnSurface = (lastCommittedSnap?.isElevated == false && lastCommittedSnap?.isTunnel == false)
            let preferSurfaceProbe = currentlyOnSurface &&
                preferences.startLayer == .automatic &&
                sample.verticalLayerHint <= 0 &&
                sample.inferredLayerLock != .elevatedOnly &&
                sample.speedKmh < 45.0
            let probeLock: SHRoadLayerLock = preferSurfaceProbe
                ? .surfaceOnly
                : ((preferences.startLayer == .automatic) ? .automatic : sample.inferredLayerLock)
            var freshLegalSnap = await routingClient.snapLocation(
                sample.coordinate,
                headingDegrees: effectiveHeadingHint,
                vehicle: preferences.vehicle,
                layerLock: probeLock,
                unlockBigBikeFreeway: preferences.unlockBigBikeFreeway,
                previousLinkID: nil,
                activeRouteToken: 0,
                verticalLayerHint: sample.verticalLayerHint,
                horizontalAccuracyMeters: sample.horizontalAccuracyMeters
            )
            // Only fall back to automatic if surface probe found nothing within 22m
            if preferSurfaceProbe, (freshLegalSnap == nil || freshLegalSnap!.isWrongWay || freshLegalSnap!.distanceMeters > 22.0) {
                if let autoFresh = await routingClient.snapLocation(
                    sample.coordinate,
                    headingDegrees: effectiveHeadingHint,
                    vehicle: preferences.vehicle,
                    layerLock: .automatic,
                    unlockBigBikeFreeway: preferences.unlockBigBikeFreeway,
                    previousLinkID: nil,
                    activeRouteToken: 0,
                    verticalLayerHint: sample.verticalLayerHint,
                    horizontalAccuracyMeters: sample.horizontalAccuracyMeters
                ), !autoFresh.isWrongWay, (!autoFresh.isElevated || sample.speedKmh >= 40.0 || sample.verticalLayerHint > 0) {
                    freshLegalSnap = autoFresh
                }
            }
            if let freshLegalSnap, !freshLegalSnap.isWrongWay {
                if curSnap.isWrongWay || (freshLegalSnap.distanceMeters <= 14.0 && (freshLegalSnap.distanceMeters + 10.0) < curSnap.distanceMeters) {
                    rawMatchedSnap = freshLegalSnap
                    if !freshLegalSnap.isElevated && preferences.startLayer == .automatic {
                        sensorFusion.clearElevatedBarometerLatch()
                    }
                }
            }
        }

        var effectiveSnap: SHRoadSnapInfo? = rawMatchedSnap
        if let candidate = rawMatchedSnap, let prevSnap = lastCommittedSnap, let prevID = lastSnappedLinkID {
            let prevConflictedWithHeading: Bool = {
                if prevSnap.isWrongWay { return true }
                guard let hdg = effectiveHeadingHint else { return false }
                return Self.angleDifferenceDegrees(hdg, prevSnap.roadHeadingDegrees) > 100.0
            }()
            let preConnected: Bool = (candidate.globalLinkID == prevID)
                ? true
                : await routingClient.areLinksForwardConnected(
                    prevID,
                    prevForwardSE: prevSnap.snappedForwardSE,
                    to: candidate.globalLinkID,
                    nextForwardSE: candidate.snappedForwardSE
                )
            let prePrevTier: Int8 = prevSnap.isElevated ? 1 : (prevSnap.isTunnel ? -1 : 0)
            let preCandTier: Int8 = candidate.isElevated ? 1 : (candidate.isTunnel ? -1 : 0)
            let disconnectedSurfaceToElevated = !preConnected && prePrevTier == 0 && preCandTier > 0
            let barometerConfirmsElevated = (sample.verticalLayerHint > 0 || sample.inferredLayerLock == .elevatedOnly)

            if !candidate.isWrongWay && prevConflictedWithHeading &&
               (!disconnectedSurfaceToElevated || (barometerConfirmsElevated && sample.speedKmh >= 30.0)) {
                // Bug #25 Fix: Immediately escape wrong-way lane onto legal matching lane, bypassing lock & debounce!
                // Never allow a surface vehicle making an under-viaduct U-turn to levitate vertically onto an elevated deck!
                pendingSwitchLinkID = nil
                pendingSwitchCount = 0
                effectiveSnap = candidate
            } else if candidate.globalLinkID == prevID {
                pendingSwitchLinkID = nil
                pendingSwitchCount = 0
                effectiveSnap = candidate
            } else if sample.speedKmh < 2.5 && !isSimulating {
                // Bug #17 + #128 Stationary Lock: Hold current link against small GPS jitter (<= 14m),
                // and NEVER levitate vertically from a surface road onto a non-connected elevated deck while stopped!
                let liveDistFromPrevSnap = Self.planarApproxDistanceMeters(sample.coordinate, prevSnap.snappedCoordinate)
                if disconnectedSurfaceToElevated && !barometerConfirmsElevated {
                    pendingSwitchLinkID = nil
                    pendingSwitchCount = 0
                    effectiveSnap = prevSnap
                } else if !preConnected && liveDistFromPrevSnap <= 14.0 && candidate.distanceMeters > 3.0 &&
                   (candidate.distanceMeters + 4.0) >= prevSnap.distanceMeters {
                    effectiveSnap = prevSnap
                } else {
                    pendingSwitchLinkID = nil
                    pendingSwitchCount = 0
                    effectiveSnap = candidate
                }
            } else {
                // Bug #17, #33, #112, #126 & #128 (v1.0.55):
                // 1. Use DIRECTED forward connectivity (`areLinksForwardConnected`) so diverging fork siblings
                //    (e.g. yellow surface road vs red on-ramp starting at the same fork node behind the car) are NOT treated as connected!
                // 2. Treat ground-level ramps (`isRamp`) on par with elevated viaducts (`isElevated`) so a driver committed
                //    to the surface road is NEVER pulled sideways back onto a planned on-ramp or overhead deck!
                // 3. Also protect a driver already committed to an off-route surface branch from being pulled sideways back onto the planned route.
                let connected = preConnected
                let prevTier = prePrevTier
                let candTier = preCandTier
                let prevGradeSeparated = prevSnap.isElevated || prevSnap.isRamp || prevSnap.isTunnel
                let candGradeSeparated = candidate.isElevated || candidate.isRamp || candidate.isTunnel
                let disconnectedLayerOrRampJump = !connected && (prevTier != candTier || prevGradeSeparated != candGradeSeparated)
                let exitingTunnelWithoutPortal = !connected && prevSnap.isTunnel && !candidate.isTunnel
                let barometerMatchesCandidateLayer: Bool = {
                    if candTier > 0 { return barometerConfirmsElevated }
                    if candTier < 0 { return sample.verticalLayerHint < 0 }
                    if prevSnap.isTunnel {
                        let candOnActiveRoute = (driveMode == .activeNavigation) &&
                            (activeRoute?.linkIDs.contains(candidate.globalLinkID) == true)
                        if crispOpenSkyOnSurface && !candidate.isTunnel &&
                           (candOnActiveRoute || candidate.distanceMeters <= 10.0) {
                            return true
                        }
                        return sample.verticalLayerHint >= 0 && sample.relativeClimb8sMeters >= 1.5 && sample.horizontalAccuracyMeters <= 12.0
                    }
                    return sample.inferredLayerLock == .surfaceOnly
                }()
                let pullingOffRouteBackToRoute: Bool = {
                    guard !connected, driveMode == .activeNavigation, let r = activeRoute, !r.linkIDs.isEmpty else { return false }
                    return !r.linkIDs.contains(prevID) && r.linkIDs.contains(candidate.globalLinkID)
                }()
                let disconnectedParallelFastSlowDrift: Bool = {
                    guard !connected, driveMode == .activeNavigation, let r = activeRoute, !r.linkIDs.isEmpty else { return false }
                    guard r.linkIDs.contains(prevID), !r.linkIDs.contains(candidate.globalLinkID) else { return false }
                    guard !prevSnap.roadName.isEmpty, prevSnap.roadName == candidate.roadName else { return false }
                    return (prevSnap.laneLabel == "快車道" && candidate.laneLabel == "慢車道") ||
                           (prevSnap.laneLabel == "慢車道" && candidate.laneLabel == "快車道")
                }()
                let clearlyOffActiveRouteCand: Bool = {
                    guard !disconnectedLayerOrRampJump && !exitingTunnelWithoutPortal && !disconnectedParallelFastSlowDrift else { return false }
                    guard driveMode == .activeNavigation, let r = activeRoute, !r.linkIDs.isEmpty else { return false }
                    guard sample.horizontalAccuracyMeters <= 25.0 else { return false }
                    let candOff = !r.linkIDs.contains(candidate.globalLinkID)
                    let headingDivergedFromPrev = (sample.speedKmh >= 12.0) && (effectiveHeadingHint.map {
                        Self.angleDifferenceDegrees($0, prevSnap.roadHeadingDegrees) > 55.0
                    } ?? false)
                    return candOff && candidate.distanceMeters <= 12.0 &&
                        (headingDivergedFromPrev || candidate.distanceMeters + 10.0 < prevSnap.distanceMeters)
                }()
                let liveDistFromPrevSnap = Self.planarApproxDistanceMeters(sample.coordinate, prevSnap.snappedCoordinate)
                let escapedDistantPrevSnap = !candidate.isWrongWay &&
                    !exitingTunnelWithoutPortal &&
                    !disconnectedLayerOrRampJump &&
                    !disconnectedParallelFastSlowDrift &&
                    liveDistFromPrevSnap > 28.0 &&
                    candidate.distanceMeters <= 14.0
                if connected || clearlyOffActiveRouteCand || escapedDistantPrevSnap ||
                   (!disconnectedLayerOrRampJump && !disconnectedParallelFastSlowDrift && !pullingOffRouteBackToRoute &&
                    candidate.distanceMeters < 3.0 && prevSnap.distanceMeters > 14.0) {
                    pendingSwitchLinkID = nil
                    pendingSwitchCount = 0
                    effectiveSnap = candidate
                    // Clean forward-connected exit out of tunnel/underpass with open-sky GPS clears underpass latch immediately
                    if prevSnap.isTunnel && !candidate.isTunnel && sample.horizontalAccuracyMeters <= 12.0 {
                        sensorFusion.clearUnderpassBarometerLatch()
                    }
                } else if disconnectedParallelFastSlowDrift &&
                          liveDistFromPrevSnap <= 20.0 &&
                          prevSnap.distanceMeters <= 16.0 {
                    // Prevent ±8-10m GPS drift across a physical median island from falsely flipping HUD lane/speed
                    // onto an unconnected parallel fast/slow carriageway while actively following the planned lane.
                    pendingSwitchLinkID = nil
                    pendingSwitchCount = 0
                    effectiveSnap = prevSnap
                } else if exitingTunnelWithoutPortal &&
                          (sample.isDeadReckoningInTunnel || sample.horizontalAccuracyMeters > 12.0 || (sample.verticalLayerHint < 0 && !crispOpenSkyOnSurface)) {
                    // Concrete-wall protection: never allow degraded multipath GPS or DR inside an underpass
                    // to teleport the vehicle sideways onto a non-connected surface street, while allowing clean
                    // escape when crisp open-sky GPS proves the driver stayed on the surface road!
                    pendingSwitchLinkID = nil
                    pendingSwitchCount = 0
                    effectiveSnap = prevSnap
                } else if disconnectedSurfaceToElevated &&
                          !barometerMatchesCandidateLayer &&
                          !isSimulating &&
                          sample.speedKmh < 30.0 {
                    // Viaduct-deck protection: a stopped or slow-moving surface vehicle (e.g. under-viaduct U-turn
                    // or waiting at a red light) can NEVER levitate vertically onto an overhead elevated expressway!
                    pendingSwitchLinkID = nil
                    pendingSwitchCount = 0
                    effectiveSnap = prevSnap
                } else if (disconnectedLayerOrRampJump || pullingOffRouteBackToRoute) &&
                          !barometerMatchesCandidateLayer &&
                          liveDistFromPrevSnap <= 22.0 &&
                          prevSnap.distanceMeters <= 15.0 &&
                          candidate.distanceMeters + 5.0 >= prevSnap.distanceMeters {
                    // Reject spurious sideways/vertical jump (surface <-> ramp/viaduct/underpass or off-route -> route pull-back)
                    // while still tightly aligned with current committed branch!
                    pendingSwitchLinkID = nil
                    pendingSwitchCount = 0
                    effectiveSnap = prevSnap
                } else if driveMode != .activeNavigation &&
                          candidate.distanceMeters > 32.0 &&
                          prevSnap.distanceMeters < 18.0 {
                    // Bug #33 Fix: Ignore noisy off-road parallel jumps in cruise/browse while safely on current link
                    effectiveSnap = prevSnap
                } else {
                    let samePendingCorridor: Bool
                    if let pendingID = pendingSwitchLinkID {
                        if pendingID == candidate.globalLinkID {
                            samePendingCorridor = true
                        } else {
                            samePendingCorridor = await routingClient.areLinksConnected(pendingID, candidate.globalLinkID)
                        }
                    } else {
                        samePendingCorridor = false
                    }
                    if samePendingCorridor {
                        if !sample.isPredictedSubTick {
                            pendingSwitchCount += 1
                        }
                    } else if !sample.isPredictedSubTick {
                        pendingSwitchLinkID = candidate.globalLinkID
                        pendingSwitchCount = 1
                    }
                    let switchThreshold: Int = exitingTunnelWithoutPortal
                        ? (barometerMatchesCandidateLayer ? 3 : 5)
                        : (disconnectedSurfaceToElevated
                            ? (barometerMatchesCandidateLayer ? 3 : 8)
                            : (disconnectedLayerOrRampJump
                                ? (barometerMatchesCandidateLayer ? 2 : 5)
                                : (pullingOffRouteBackToRoute ? 4 : ((driveMode == .activeNavigation) ? 2 : 3))))
                    if !sample.isPredictedSubTick && pendingSwitchCount >= switchThreshold {
                        pendingSwitchLinkID = nil
                        pendingSwitchCount = 0
                        effectiveSnap = candidate
                        if prevSnap.isTunnel && !candidate.isTunnel {
                            sensorFusion.clearUnderpassBarometerLatch()
                        }
                    } else {
                        effectiveSnap = prevSnap
                    }
                }
            }
        }

        let liveHeadingForDisplay: Double? = (sample.speedKmh < 4.5 && !isSimulating)
            ? sample.headingDegrees
            : effectiveHeadingHint

        if let snap = effectiveSnap {
            let hasFreshMovementHeading = sample.hasReliableMovementHeading || isSimulating
            let snapOnActiveRoute = (driveMode == .activeNavigation) && (activeRoute?.linkIDs.contains(snap.globalLinkID) ?? false)
            applyCommittedSnap(
                snap,
                isDeadReckoningInTunnel: sample.isDeadReckoningInTunnel,
                speedKmh: sample.speedKmh,
                travelHeadingFallback: liveHeadingForDisplay,
                hasFreshMovementHeading: hasFreshMovementHeading,
                isOnActiveRoute: snapOnActiveRoute,
                sampleTimestamp: sample.timestamp
            )
            // Item #5 Refinement: Keep parallel-lane availability lightly refreshed on real GPS fixes (not 4 Hz sub-ticks)
            if !sample.isPredictedSubTick &&
               (lastParallelOptionsLinkID != snap.globalLinkID || (sample.timestamp - lastParallelOptionsRefreshTimestamp) >= 2.5) {
                lastParallelOptionsLinkID = snap.globalLinkID
                lastParallelOptionsRefreshTimestamp = sample.timestamp
                availableParallelRoadOptions = await routingClient.parallelRoadOptions(
                    at: sample.coordinate,
                    headingDegrees: effectiveHeadingHint,
                    vehicle: preferences.vehicle,
                    unlockBigBikeFreeway: preferences.unlockBigBikeFreeway,
                    currentLinkID: snap.globalLinkID
                )
            }
        } else if let prevSnap = lastCommittedSnap,
                  !sample.isDeadReckoningInTunnel,
                  Self.planarApproxDistanceMeters(prevSnap.snappedCoordinate, sample.coordinate) <= 65.0 {
            // Bug #33 Fix: Hold last road-matched position instead of flickering off-road during brief snap dropouts!
            currentCoordinate = prevSnap.snappedCoordinate
            if let fallback = effectiveHeadingHint {
                currentHeading = fallback
            }
        } else {
            lastSnappedLinkID = nil
            lastCommittedSnap = nil
            if !currentFreeDriveLaneArrows.isEmpty { currentFreeDriveLaneArrows = [] }
            if !currentLaneLabel.isEmpty { currentLaneLabel = "" }
            currentCoordinate = sample.coordinate
            if let fallback = effectiveHeadingHint {
                currentHeading = fallback
            }
        }

        // 2. Profile-Aligned Camera Lookahead & Tiered Voice Trigger Distances + Cross-Type Dedup:
        // Outer lookahead (`dynamicCamDist`, `sectionStartCamDist`, `queryLookaheadDist`) always stays `>=`
        // `voiceCameraTriggerDistanceMeters` across all profiles (including `.far = 1.35x`) so `filteredCams` never clips speech.
        let camSpeedMps = max(0.0, currentSpeedKmh / 3.6)
        let currentRoadFRC: UInt8 = effectiveSnap?.roadFRC ?? 3
        let distanceProfile = themeManager.cameraAlertDistanceProfile
        let dynamicCamDist = Self.effectiveDynamicCameraLookaheadMeters(
            speedKmh: currentSpeedKmh,
            roadFRC: currentRoadFRC,
            profile: distanceProfile
        )
        let sectionStartCamDist = Self.effectiveSectionStartLookaheadMeters(
            speedKmh: currentSpeedKmh,
            roadFRC: currentRoadFRC,
            profile: distanceProfile
        )
        // Req #51 Predictive Lookahead: Estimate Time-To-Trigger for the next P2 turn so camera alerts NEVER
        // collide with or get cut off mid-sentence by an imminent P2 navigation prompt!
        let predictedSecondsToNextP2: Double? = {
            guard driveMode == .activeNavigation, activeRoute != nil, camSpeedMps >= 2.5 else { return nil }
            let dPreNow = NavVoiceGuidanceEngine.dPre(speedMps: max(camSpeedMps, voiceGuidanceEngine.smoothedSpeedMps))
            let distUntilP2 = distanceToNextManeuverMeters - dPreNow
            return distUntilP2 / camSpeedMps
        }()
        // Collision Deferral: If a P2 turn is imminent within 0.0..3.5s, defer starting a new P3 camera prompt
        // until P2 finishes instead of starting a doomed sentence that will be preempted 1.5s later!
        let deferCameraForImminentP2: Bool = {
            guard let ttt = predictedSecondsToNextP2 else { return false }
            return ttt > 0.0 && ttt <= 3.5
        }()
        var queryLookaheadDist = Self.effectiveCameraQueryLookaheadMeters(
            speedKmh: currentSpeedKmh,
            roadFRC: currentRoadFRC,
            profile: distanceProfile
        )
        // While inside a Section Speed zone, extend the topology lookahead to cover the remaining corridor so the
        // paired END gate stays continuously tracked along the road/route (proves the vehicle is still in the zone).
        if let zone = activeSectionSpeedZone {
            queryLookaheadDist = max(queryLookaheadDist, min(20_000.0, zone.remainingMeters + 300.0))
        }
        let rawCams: [SHSpeedCameraAlert]
        if let snap = effectiveSnap {
            if driveMode == .activeNavigation, let route = activeRoute, !route.linkIDs.isEmpty {
                var matchedIdx: Int?
                let searchEnd = min(route.linkIDs.count, activeRouteLinkIndex + 16)
                if activeRouteLinkIndex < searchEnd {
                    for idx in activeRouteLinkIndex..<searchEnd where route.linkIDs[idx] == snap.globalLinkID {
                        matchedIdx = idx
                        break
                    }
                }
                if matchedIdx == nil {
                    matchedIdx = route.linkIDs.firstIndex(of: snap.globalLinkID)
                }
                if let idx = matchedIdx {
                    activeRouteLinkIndex = idx
                    if activeRouteToken != 0 {
                        rawCams = await routingClient.approachingCamerasAlongRoute(
                            snappedLinkID: snap.globalLinkID,
                            snappedForwardSE: snap.snappedForwardSE,
                            fractionAlongLink: snap.fractionAlongLink,
                            activeRouteToken: activeRouteToken,
                            startRouteIndex: idx,
                            speedKmh: currentSpeedKmh,
                            lookaheadMeters: queryLookaheadDist
                        )
                    } else {
                        rawCams = await routingClient.approachingCamerasOnRoad(
                            snappedLinkID: snap.globalLinkID,
                            snappedForwardSE: snap.snappedForwardSE,
                            fractionAlongLink: snap.fractionAlongLink,
                            speedKmh: currentSpeedKmh,
                            lookaheadMeters: queryLookaheadDist
                        )
                    }
                } else {
                    rawCams = await routingClient.approachingCamerasOnRoad(
                        snappedLinkID: snap.globalLinkID,
                        snappedForwardSE: snap.snappedForwardSE,
                        fractionAlongLink: snap.fractionAlongLink,
                        speedKmh: currentSpeedKmh,
                        lookaheadMeters: queryLookaheadDist
                    )
                }
            } else {
                rawCams = await routingClient.approachingCamerasOnRoad(
                    snappedLinkID: snap.globalLinkID,
                    snappedForwardSE: snap.snappedForwardSE,
                    fractionAlongLink: snap.fractionAlongLink,
                    speedKmh: currentSpeedKmh,
                    lookaheadMeters: queryLookaheadDist
                )
            }
        } else {
            rawCams = []
        }

        let filteredCams = rawCams.filter { cam in
            // Bug #43/#44: section_end gates is tracked internally by updateSectionSpeedZoneMonitor
            let baseCamDistCap = (cam.cameraType == .sectionStart) ? sectionStartCamDist : dynamicCamDist
            let camVoiceCap = Self.voiceCameraTriggerDistanceMeters(
                cameraType: cam.cameraType,
                speedKmh: currentSpeedKmh,
                roadFRC: currentRoadFRC,
                speedLimitKmh: cam.speedLimitKmh,
                profile: distanceProfile
            )
            let camDistCap = max(baseCamDistCap, camVoiceCap)
            guard cam.cameraType != .sectionEnd, cam.distanceMeters <= camDistCap else { return false }
            switch cam.cameraType {
            case .sectionStart, .sectionEnd:
                return themeManager.enableSectionSpeedAlerts
            case .redLight, .redLightSpeed, .aiEnforcement:
                return themeManager.enableTechEnforcementAlerts
            case .fixedSpeed, .mobileSpeed:
                return themeManager.enableFixedCameraAlerts
            }
        }
        // v3.4.1 Task 3: Dual-layer HUD & voice camera deduplication (merges adjacent fast/slow-lane sibling cameras
        // while strictly preserving sectionStart / sectionEnd gates and preferring richer AI enforcement tags).
        let cams = Self.deduplicateApproachingCameras(filteredCams)
        approachingCameras = cams
        var validSafetyCameraIDs = Set(cams.map(\.id))
        if let zone = activeSectionSpeedZone {
            validSafetyCameraIDs.insert(zone.startCameraID)
            if zone.endCameraID > 0 { validSafetyCameraIDs.insert(zone.endCameraID) }
        }
        if let pendingStart = pendingSectionStartCam {
            validSafetyCameraIDs.insert(pendingStart.id)
        }
        audioManager.dropPendingSafetyAlert(ifExpiredOrMissingIn: validSafetyCameraIDs)

        // Track all announced cameras independently so passing Camera #1 NEVER delays announcing Camera #2!
        // Play passing chime for speed-enforced cameras only (never aiEnforcement / redLight by default).
        if !activeAnnouncedCameras.isEmpty {
            let aheadIDs = Set(cams.map(\.id))
            var passedIDs: [Int32] = []
            for (cid, announced) in activeAnnouncedCameras where !aheadIDs.contains(cid) {
                passedIDs.append(cid)
                let distToAnnounced = Self.planarApproxDistanceMeters(currentCoordinate, announced.coordinate)
                if driveMode != .idle &&
                   announced.cameraType != .sectionStart &&
                   announced.cameraType != .aiEnforcement &&
                   announced.cameraType != .redLight &&
                   distToAnnounced <= 180.0 &&
                   themeManager.canPlayCameraPassedChime &&
                   (sample.timestamp - lastCameraPassedChimeTimestamp) >= 2.0 {
                    lastCameraPassedChimeTimestamp = sample.timestamp
                    audioManager.playCameraPassedChime()
                    // Req #76: Safe Speed Camera Pass Easter Egg (slot egg_camera_passed) when clearing within legal grace limit!
                    if themeManager.canSpeakEasterEgg && announced.speedLimitKmh > 0 && currentSpeedKmh <= Double(announced.speedLimitKmh + themeManager.overspeedToleranceKmh) {
                        audioManager.enqueueEasterEggPrompt(slotID: "egg_camera_passed", cooldownSeconds: 90.0, allowQueueIfBusy: false)
                    }
                }
            }
            for cid in passedIDs {
                activeAnnouncedCameras.removeValue(forKey: cid)
            }
        }
        activeAnnouncedCamera = cams.first(where: { activeAnnouncedCameras[$0.id] != nil })
        // Prune announcedCameraCoords conservatively via `shouldRetainAnnouncedCamera` so deceleration,
        // boost drop-off, or transient link switches NEVER clear and re-announce the same camera.
        if !announcedCameraCoords.isEmpty {
            let aheadIDs = Set(cams.map(\.id))
            announcedCameraCoords = announcedCameraCoords.filter { camID, record in
                Self.shouldRetainAnnouncedCamera(
                    record: record,
                    isStillAhead: aheadIDs.contains(camID),
                    vehicleCoordinate: currentCoordinate,
                    vehicleHeadingDegrees: currentHeading,
                    now: sample.timestamp
                )
            }
            overspeedSlowDownSpokenCameraIDs.formIntersection(announcedCameraCoords.keys)
        }

        // Strict Enforcement Spec:
        // 1. Voice trigger distance is tiered by cameraType, speed, roadFRC, speedLimitKmh, and user distance profile.
        // 2. Post-maneuver barrier applies ONLY to true turns/ramps/U-turns/roundabouts (NEVER slight forks!).
        // 3. Cross-type intersection grouping (<= 65m) speaks at most once per intersection using priority ranking.
        let upcomingActionRawDistanceLimit: Double? = {
            guard driveMode == .activeNavigation,
                  let route = activeRoute,
                  currentStepIndex < route.steps.count else { return nil }
            for sIdx in currentStepIndex..<route.steps.count {
                let st = route.steps[sIdx]
                if Self.isHardTurnCameraBarrier(st.maneuver) {
                    let vIdx = min(max(0, st.polylineVertexIndex), max(0, cumulativeRemainingMeters.count - 1))
                    let rawDist: Double
                    if vIdx < cumulativeRemainingMeters.count {
                        rawDist = max(0.0, remainingDistanceMeters - cumulativeRemainingMeters[vIdx])
                    } else {
                        rawDist = distanceToNextManeuverMeters + 14.0
                    }
                    // Allow cameras AT the intersection/approach itself (<= rawDist + 15m), block anything past a hard turn.
                    return rawDist + 15.0
                }
            }
            return nil
        }()

        if driveMode != .idle && driveMode != .routePreview {
            let techVoiceStyle = themeManager.techEnforcementVoiceStyle
            // 1) Independently find the highest-priority eligible unannounced camera (sectionStart > speed > tech-only).
            let eligibleUnannounced = cams.filter { cam in
                guard announcedCameraCoords[cam.id] == nil else { return false }
                if activeSectionSpeedZone != nil && cam.cameraType == .sectionStart {
                    return false
                }
                let camLimitDist = Self.voiceCameraTriggerDistanceMeters(
                    cameraType: cam.cameraType,
                    speedKmh: currentSpeedKmh,
                    roadFRC: currentRoadFRC,
                    speedLimitKmh: cam.speedLimitKmh,
                    profile: distanceProfile
                )
                guard camLimitDist > 0.0, cam.distanceMeters <= camLimitDist else { return false }
                if let turnLim = upcomingActionRawDistanceLimit, cam.distanceMeters > turnLim {
                    return false
                }
                return Self.shouldSpeakEnforcementAlert(for: cam, snap: effectiveSnap)
            }
            let unannouncedCam = Self.selectNextVoiceCameraCandidate(from: eligibleUnannounced)

            if let candidateCam = unannouncedCam {
                let group = Self.resolveVoiceCameraIntersectionGroup(
                    anchor: candidateCam,
                    candidates: filteredCams,
                    mergeRadiusMeters: 65.0
                )
                let winner = group.representative
                let winnerTriggerDist = Self.voiceCameraTriggerDistanceMeters(
                    cameraType: winner.cameraType,
                    speedKmh: currentSpeedKmh,
                    roadFRC: currentRoadFRC,
                    speedLimitKmh: winner.speedLimitKmh,
                    profile: distanceProfile
                )
                let isTechOnlyCam = (winner.cameraType == .aiEnforcement || winner.cameraType == .redLight)
                let isVisualOnlySuppressed = isTechOnlyCam && techVoiceStyle == .visualOnly
                let urgentCloseDist = max(90.0, camSpeedMps * 5.0)
                let isUrgentClose = !isTechOnlyCam && (winner.distanceMeters <= urgentCloseDist)
                let blockedByPostTurnSpeech = !isVisualOnlySuppressed && audioManager.isSpeakingNavigationPostManeuver && !isUrgentClose
                let blockedByImminentP2 = !isVisualOnlySuppressed && deferCameraForImminentP2 && winner.cameraType != .sectionStart && !isUrgentClose

                if !blockedByPostTurnSpeech && !blockedByImminentP2 {
                    let memberIDSet = Set(group.memberIDs)
                    for member in filteredCams where memberIDSet.contains(member.id) {
                        announcedCameraCoords[member.id] = AnnouncedCameraRecord(
                            coordinate: member.coordinate,
                            announcedAt: sample.timestamp,
                            triggerDistM: max(winnerTriggerDist, member.distanceMeters),
                            cameraType: member.cameraType
                        )
                    }
                    if announcedCameraCoords[winner.id] == nil {
                        announcedCameraCoords[winner.id] = AnnouncedCameraRecord(
                            coordinate: winner.coordinate,
                            announcedAt: sample.timestamp,
                            triggerDistM: winnerTriggerDist,
                            cameraType: winner.cameraType
                        )
                    }
                    for sibling in rawCams where sibling.id != winner.id && Self.areDuplicateSpeedCameras(winner, sibling) {
                        announcedCameraCoords[sibling.id] = AnnouncedCameraRecord(
                            coordinate: sibling.coordinate,
                            announcedAt: sample.timestamp,
                            triggerDistM: max(winnerTriggerDist, sibling.distanceMeters),
                            cameraType: sibling.cameraType
                        )
                    }
                    activeAnnouncedCameras[winner.id] = winner
                    activeAnnouncedCamera = winner
                    if themeManager.canSpeakCamera(winner.cameraType) && !isVisualOnlySuppressed {
                        let vLang = audioManager.voiceLanguage
                        let limitText: (Int) -> String = { spd in
                            switch vLang {
                            case .english: return "speed limit \(spd)"
                            case .japanese: return "制限速度は\(spd)キロです"
                            case .traditionalChinese: return "限速 \(spd) 公里"
                            }
                        }
                        let spokenCamDistM = max(50.0, winner.distanceMeters - camSpeedMps * 1.5)
                        let shouldSpeakDistancePrefix = winner.distanceMeters >= 100.0 && spokenCamDistM >= 70.0
                        if winner.cameraType == .sectionStart {
                            // Bug #53 Fix: Section Speed Start Gate approaching uses P2 protected so overspeed NEVER suppresses it!
                            let sectionStartText: String = {
                                if shouldSpeakDistancePrefix {
                                    switch vLang {
                                    case .english: return "average speed zone start ahead"
                                    case .japanese: return "区間速度取締りの開始地点です"
                                    case .traditionalChinese: return "有區間測速起點"
                                    }
                                } else {
                                    switch vLang {
                                    case .english: return "average speed zone start ahead"
                                    case .japanese: return "この先、区間速度取締りの開始地点です"
                                    case .traditionalChinese: return "前方有區間測速起點"
                                    }
                                }
                            }()
                            var tokens: [SHVoiceToken] = []
                            if shouldSpeakDistancePrefix {
                                tokens.append(NavVoiceGuidanceEngine.distancePrefixToken(forMeters: spokenCamDistM, pauseAfter: true, language: vLang))
                            }
                            tokens.append(SHVoiceToken(
                                slotID: "cam_section",
                                text: sectionStartText,
                                pauseAfter: winner.speedLimitKmh > 0
                            ))
                            if winner.speedLimitKmh > 0 {
                                let limitSlot = Self.speedLimitVoiceSlot(forKmh: winner.speedLimitKmh)
                                tokens.append(SHVoiceToken(slotID: limitSlot, text: limitText(winner.speedLimitKmh), pauseAfter: false))
                                lastSectionStartLimitSpokenTimestamp = sample.timestamp
                                lastSectionStartLimitSpokenKmh = winner.speedLimitKmh
                            }
                            audioManager.enqueueSafetyTokens(
                                tokens,
                                priority: .p2PreManeuver,
                                protected: true,
                                deferBehindActiveNavigation: true,
                                expiresAfterSeconds: 4.0,
                                cameraID: winner.id
                            )
                        } else if isTechOnlyCam {
                            if techVoiceStyle == .chimeOnly {
                                audioManager.playCameraPassedChime()
                            } else {
                                // `.shortVoice`: crisp short prompt without verbose violation item lists; always `.p3Preview`.
                                let camSlot = (winner.cameraType == .redLight) ? "cam_red_light" : "cam_ai"
                                let shortText: String = {
                                    switch (winner.cameraType, vLang) {
                                    case (.redLight, .english):
                                        return shouldSpeakDistancePrefix ? "red light camera" : "red light camera ahead"
                                    case (.redLight, .japanese):
                                        return shouldSpeakDistancePrefix ? "信号無視カメラです" : "この先、信号無視カメラです"
                                    case (.redLight, .traditionalChinese):
                                        return shouldSpeakDistancePrefix ? "闖紅燈照相" : "前方闖紅燈照相"
                                    case (_, .english):
                                        return shouldSpeakDistancePrefix ? "automated enforcement" : "automated enforcement ahead"
                                    case (_, .japanese):
                                        return shouldSpeakDistancePrefix ? "AI自動取締りです" : "この先、AI自動取締りです"
                                    case (_, .traditionalChinese):
                                        return shouldSpeakDistancePrefix ? "科技執法" : "前方科技執法"
                                    }
                                }()
                                var tokens: [SHVoiceToken] = []
                                if shouldSpeakDistancePrefix {
                                    tokens.append(NavVoiceGuidanceEngine.distancePrefixToken(forMeters: spokenCamDistM, pauseAfter: true, language: vLang))
                                }
                                tokens.append(SHVoiceToken(slotID: camSlot, text: shortText, pauseAfter: false))
                                audioManager.enqueueSafetyTokens(
                                    tokens,
                                    priority: .p3Preview,
                                    deferBehindActiveNavigation: true,
                                    expiresAfterSeconds: 4.0,
                                    cameraID: winner.id
                                )
                            }
                        } else {
                            // Bug #60 Fix: Speak exact enforcement type name matching alerts.sqlite camera_type!
                            let camSlot: String
                            if winner.cameraType.isSection {
                                camSlot = "cam_section" // 有區間測速
                            } else if winner.cameraType == .mobileSpeed {
                                camSlot = "cam_mobile_speed" // 常有員警取締超速
                            } else if winner.cameraType == .redLightSpeed {
                                camSlot = "cam_red_light_speed" // 有闖紅燈兼測速照相
                            } else if winner.speedLimitKmh == 0 {
                                camSlot = "cam_ai" // 有科技執法
                            } else {
                                camSlot = "cam_fixed_speed" // 有固定測速照相
                            }

                            var tokens: [SHVoiceToken] = []
                            let baseCamText = SHVoiceSlotCatalog.defaultText(for: camSlot, language: vLang)
                            let camText: String
                            if shouldSpeakDistancePrefix {
                                tokens.append(NavVoiceGuidanceEngine.distancePrefixToken(forMeters: spokenCamDistM, pauseAfter: true, language: vLang))
                                camText = baseCamText
                            } else {
                                switch vLang {
                                case .english: camText = "\(baseCamText) ahead"
                                case .japanese: camText = "この先、\(baseCamText)"
                                case .traditionalChinese:
                                    camText = baseCamText.hasPrefix("有") ? "前方\(baseCamText)" : "前方\(baseCamText)"
                                }
                            }
                            tokens.append(SHVoiceToken(
                                slotID: camSlot,
                                text: camText,
                                pauseAfter: winner.speedLimitKmh > 0
                            ))
                            if winner.speedLimitKmh > 0 {
                                let limitSlot = Self.speedLimitVoiceSlot(forKmh: winner.speedLimitKmh)
                                tokens.append(SHVoiceToken(slotID: limitSlot, text: limitText(winner.speedLimitKmh), pauseAfter: false))
                            }
                            audioManager.enqueueSafetyTokens(
                                tokens,
                                priority: isUrgentClose ? .p2PreManeuver : .p3Preview,
                                deferBehindActiveNavigation: true,
                                expiresAfterSeconds: 4.0,
                                cameraID: winner.id
                            )
                        }
                    }
                }
            }

            // Req #6 (v3.2.0): At most 1 `"slow_down"` voice per cameraID, deferred behind active navigation, TTA <= 7.0s.
            if let announcedSpeedCam = cams.first(where: {
                !overspeedSlowDownSpokenCameraIDs.contains($0.id) &&
                Self.shouldTriggerCameraOverspeedAlert(
                    cameraDistanceMeters: $0.distanceMeters,
                    cameraSpeedLimitKmh: $0.speedLimitKmh,
                    cameraType: $0.cameraType,
                    currentSpeedKmh: currentSpeedKmh,
                    toleranceKmh: themeManager.overspeedToleranceKmh,
                    isCameraAnnounced: announcedCameraCoords[$0.id] != nil,
                    leadSeconds: 7.0
                )
            }) {
                if themeManager.canSpeakOverspeedAlert &&
                   !audioManager.isSpeakingNavigationPostManeuver &&
                   !audioManager.isSpeakingSafetyAlert {
                    if sample.timestamp - lastOverspeedVoiceTimestamp >= 15.0 {
                        lastOverspeedVoiceTimestamp = sample.timestamp
                        overspeedSlowDownSpokenCameraIDs.insert(announcedSpeedCam.id)
                        let useEasterEggScold = audioManager.canPlayEasterEggVoice(for: "egg_overspeed")
                        let overSlot: String = useEasterEggScold ? "egg_overspeed" : "slow_down"
                        audioManager.enqueueSafetyTokens(
                            [SHVoiceToken(slotID: overSlot, text: SHVoiceSlotCatalog.defaultText(for: overSlot, language: audioManager.voiceLanguage), pauseAfter: false)],
                            priority: .p2PreManeuver,
                            deferBehindActiveNavigation: true,
                            expiresAfterSeconds: 4.0,
                            cameraID: announcedSpeedCam.id
                        )
                    }
                }
            }
        }

        var gateEvents: [SHVirtualGateEvent] = []
        if !sample.isPredictedSubTick, let prev = previousSample, driveMode != .idle {
            gateEvents = await routingClient.evaluateVirtualGate(
                from: prev.coordinate,
                prevTime: prev.timestamp,
                prevSpeedKmh: prev.speedKmh,
                to: currentCoordinate,
                currTime: sample.timestamp,
                currSpeedKmh: currentSpeedKmh
            )
            tripRecorder.recordSample(
                sample: sample,
                roadLayer: isOnElevatedRoad ? 1 : 0,
                virtualGateEvents: gateEvents
            )
        }
        var sectionCorridorFix: SHSectionCorridorFix? = nil
        if !sample.isPredictedSubTick, let zone = activeSectionSpeedZone {
            sectionCorridorFix = await routingClient.sectionCorridorFix(
                startCameraID: zone.startCameraID,
                coordinate: currentCoordinate
            )
        }
        updateSectionSpeedZoneMonitor(
            rawCams: rawCams,
            gateEvents: gateEvents,
            snap: effectiveSnap,
            corridorFix: sectionCorridorFix,
            timestamp: sample.timestamp,
            isPredictedSubTick: sample.isPredictedSubTick
        )

        // Req #52, #53 (v1.0.24) + Bug #95 (v1.0.31) + TTA <= 7.0s P0 Continuous Overspeed Beep
        let fixedCamOverspeedBeep: Bool = driveMode != .idle && driveMode != .routePreview &&
            themeManager.canSpeakOverspeedAlert &&
            !audioManager.isSpeakingSafetyAlert &&
            approachingCameras.contains { cam in
                Self.shouldTriggerCameraOverspeedAlert(
                    cameraDistanceMeters: cam.distanceMeters,
                    cameraSpeedLimitKmh: cam.speedLimitKmh,
                    cameraType: cam.cameraType,
                    currentSpeedKmh: currentSpeedKmh,
                    toleranceKmh: themeManager.overspeedToleranceKmh,
                    isCameraAnnounced: announcedCameraCoords[cam.id] != nil,
                    leadSeconds: 7.0
                )
            }
        let sectionEndOverspeedBeep: Bool = {
            guard driveMode != .idle && driveMode != .routePreview,
                  themeManager.canSpeakOverspeedAlert,
                  let zone = activeSectionSpeedZone else {
                return false
            }
            return Self.shouldTriggerSectionEndOverspeedAlert(
                remainingMeters: zone.remainingMeters,
                traveledMeters: zone.traveledMeters,
                averageSpeedKmh: zone.averageSpeedKmh,
                speedLimitKmh: zone.speedLimitKmh,
                currentSpeedKmh: currentSpeedKmh,
                toleranceKmh: themeManager.overspeedToleranceKmh,
                leadSeconds: 7.0
            )
        }()
        audioManager.setContinuousOverspeedAlarm(active: fixedCamOverspeedBeep || sectionEndOverspeedBeep)
        syncTopBannerRedOverspeedState()

        if !sample.isPredictedSubTick {
            previousSample = sample
            if driveMode != .activeNavigation {
                updateFreewayLaneSpeedAdvisory(sampleTimestamp: sample.timestamp)
            }
        }

        // Update Dynamic Island & Lock Screen Live Activity in Cruise Radar mode when moving, alerting,
        // or while an activity is already active (so braking to 0 km/h at a red light updates cleanly within 1s).
        if driveMode == .cruiseRadar &&
           (!approachingCameras.isEmpty || activeSectionSpeedZone != nil || currentSpeedKmh >= 8.0 || NavLiveActivityController.shared.hasActiveActivity) {
            let camText: String? = approachingCameras.first.map { cam in
                "\(cam.typeLabel) \(Int(cam.distanceMeters))m"
            }
            NavLiveActivityController.shared.startOrUpdate(
                destination: "測速守護",
                modeLabel: "巡航測速",
                nextRoad: currentRoadName,
                maneuverSymbol: "shield.checkered",
                distanceMeters: Int(approachingCameras.first?.distanceMeters ?? 0),
                etaMinutes: 0,
                speedKmh: Int(currentSpeedKmh.rounded()),
                speedLimitKmh: displaySpeedLimitKmh,
                cameraAlertText: camText
            )
        }

        // 3. Exact Point-to-Segment Projection, Live ETA Countdown & Debounced Reroute (DEF-04 & DEF-06)
        guard driveMode == .activeNavigation, !isLiveStopsEditingActive, let route = activeRoute, route.coordinates.count >= 2 else { return }

        // v3.4.1 Task 2: When stationary/low-speed without reliable movement heading, omit heading penalty during
        // polyline projection so static compass angle NEVER skips segment 0 and chops off the initial blue route line!
        let projectionHeading: Double? = (!isSimulating && sample.speedKmh < 4.5 && !sample.hasReliableMovementHeading)
            ? nil
            : (effectiveHeadingHint ?? currentHeading)
        let proj = Self.projectAlongPolyline(
            point: currentCoordinate,
            polyline: route.coordinates,
            hintIndex: activePolylineSegmentIndex,
            headingDegrees: projectionHeading
        )
        // Only commit monotonic polyline index progress on real GPS ticks (never let 4 Hz predicted sub-ticks
        // overshoot ahead while braking, which previously stranded the next real GPS tick behind `winStart`!).
        if !sample.isPredictedSubTick || isSimulating {
            activePolylineSegmentIndex = proj.segmentIndex
            activePolylineSegmentFraction = proj.segmentFraction
        }

        // Cross-check raw GPS position against the active route polyline so a brief sideways snap onto an
        // adjacent parallel lane / alley stub NEVER triggers a false reroute while real GPS stays on-route!
        let rawGPSProj = Self.projectAlongPolyline(
            point: rawGPSCoordinate,
            polyline: route.coordinates,
            hintIndex: activePolylineSegmentIndex,
            headingDegrees: projectionHeading
        )
        let effectiveOffRouteDist = min(proj.perpendicularDistanceMeters, rawGPSProj.perpendicularDistanceMeters)

        // Compute macro chord bearing (~25m along route) instead of a single 2–5m OSM vertex micro-segment
        // so normal curved intersections never spike false 45°–70° heading divergence!
        let routeSegHeadingDivergence: Double = {
            guard sample.speedKmh >= 12.0, proj.segmentIndex + 1 < route.coordinates.count else { return 0.0 }
            let startPt = route.coordinates[proj.segmentIndex]
            var endIdx = proj.segmentIndex + 1
            var accDist = Self.planarApproxDistanceMeters(startPt, route.coordinates[endIdx])
            while endIdx + 1 < route.coordinates.count && accDist < 25.0 {
                endIdx += 1
                accDist += Self.planarApproxDistanceMeters(route.coordinates[endIdx - 1], route.coordinates[endIdx])
            }
            guard accDist >= 6.0 else { return 0.0 }
            let segBrg = Self.bearingDegrees(from: startPt, to: route.coordinates[endIdx])
            let hdg = effectiveHeadingHint ?? currentHeading
            return Self.angleDifferenceDegrees(hdg, segBrg)
        }()
        let gpsAcc = max(8.0, sample.horizontalAccuracyMeters)
        let gpsTrustworthyForReroute = (sample.horizontalAccuracyMeters <= 35.0)
        let lateralOffRouteThreshold = max(28.0, min(50.0, gpsAcc * 1.6 + 10.0))
        let snappedOffRouteLink: Bool = {
            guard !route.linkIDs.isEmpty else { return false }
            let checkSnap = effectiveSnap ?? rawMatchedSnap
            guard let snap = checkSnap, snap.distanceMeters <= 16.0 else { return false }
            guard !route.linkIDs.contains(snap.globalLinkID) else { return false }
            // Require genuine lateral separation from BOTH snapped & raw GPS (never 6.5m parallel-lane drift!)
            let minOffRouteSep = max(16.0, min(28.0, gpsAcc * 0.95 + 6.0))
            return effectiveOffRouteDist > minOffRouteSep
        }()
        let sameRoadParallelSnap: Bool = {
            guard snappedOffRouteLink, let snap = effectiveSnap ?? rawMatchedSnap, !snap.roadName.isEmpty else { return false }
            let curStepRoad = (currentStepIndex < route.steps.count) ? route.steps[currentStepIndex].roadName : ""
            let prevStepRoad = (currentStepIndex > 0 && currentStepIndex - 1 < route.steps.count) ? route.steps[currentStepIndex - 1].roadName : ""
            return (!curStepRoad.isEmpty && snap.roadName == curStepRoad) ||
                   (!prevStepRoad.isEmpty && snap.roadName == prevStepRoad)
        }()
        let activeCorridorLegIndex: Int? = {
            guard !route.steps.isEmpty else { return nil }
            var idx = 0
            for i in 0..<route.steps.count {
                if route.steps[i].polylineVertexIndex <= proj.segmentIndex {
                    idx = i
                } else {
                    break
                }
            }
            return idx
        }()
        let curRemM = (proj.segmentIndex < cumulativeRemainingMeters.count)
            ? cumulativeRemainingMeters[proj.segmentIndex]
            : remainingDistanceMeters
        let verticalLayerDiverged: Bool = {
            guard !route.linkIDs.isEmpty, let curLegIdx = activeCorridorLegIndex else { return false }
            let checkSnap = effectiveSnap ?? rawMatchedSnap
            guard let snap = checkSnap, snap.distanceMeters <= 16.0 else { return false }
            guard !snap.isRamp, !snap.isTunnel else { return false }
            guard !route.linkIDs.contains(snap.globalLinkID) else { return false }
            let curLeg = route.steps[curLegIdx]
            guard !curLeg.isTunnel else { return false }
            // Trigger ONLY when the vehicle's committed vertical tier strictly disagrees with the active route leg
            // (e.g. driving on surface 建國南路一段 16m beside an active elevated route on 建國快速道路!)
            guard snap.isElevated != curLeg.isElevated else { return false }
            let isRampOrLayerStep: (SHRouteStep) -> Bool = { st in
                st.maneuver == .enterRamp || st.maneuver == .enterRampLeft ||
                st.isElevated != curLeg.isElevated
            }
            if isRampOrLayerStep(curLeg) {
                let v = min(curLeg.polylineVertexIndex, max(0, cumulativeRemainingMeters.count - 1))
                if v < cumulativeRemainingMeters.count && Swift.abs(cumulativeRemainingMeters[v] - curRemM) < 85.0 {
                    return false
                }
            }
            if curLegIdx + 1 < route.steps.count {
                let nxt = route.steps[curLegIdx + 1]
                if isRampOrLayerStep(nxt) {
                    let v = min(nxt.polylineVertexIndex, max(0, cumulativeRemainingMeters.count - 1))
                    if v < cumulativeRemainingMeters.count && Swift.abs(curRemM - cumulativeRemainingMeters[v]) < 85.0 {
                        return false
                    }
                }
            }
            return effectiveOffRouteDist >= 8.0 || snap.hasParallelElevatedOrSurface
        }()
        // v3.3.1 Blind Spot A Fix: Same-elevation parallel expressway/frontage/fast-slow corridor divergence
        // (e.g. surface 環河南路三段 frc=5 vs surface 環河快速道路 frc=1 separated by only ~14-15m!).
        let parallelCorridorDiverged: Bool = {
            guard !route.linkIDs.isEmpty, let curLegIdx = activeCorridorLegIndex else { return false }
            let checkSnap = effectiveSnap ?? rawMatchedSnap
            guard let snap = checkSnap else { return false }
            let curLeg = route.steps[curLegIdx]
            let nextLeg = (curLegIdx + 1 < route.steps.count) ? route.steps[curLegIdx + 1] : nil
            let isNearTurn: Bool = {
                if Self.isTurningManeuver(curLeg.maneuver) {
                    let v = min(curLeg.polylineVertexIndex, max(0, cumulativeRemainingMeters.count - 1))
                    if v < cumulativeRemainingMeters.count && Swift.abs(cumulativeRemainingMeters[v] - curRemM) < 25.0 {
                        return true
                    }
                }
                if let nxt = nextLeg, Self.isTurningManeuver(nxt.maneuver) {
                    let v = min(nxt.polylineVertexIndex, max(0, cumulativeRemainingMeters.count - 1))
                    if v < cumulativeRemainingMeters.count && Swift.abs(curRemM - cumulativeRemainingMeters[v]) < 25.0 {
                        return true
                    }
                }
                return false
            }()
            let isNearRampTransition: Bool = {
                let isRampStep: (SHRouteStep) -> Bool = { $0.maneuver == .enterRamp || $0.maneuver == .enterRampLeft }
                if isRampStep(curLeg) {
                    let v = min(curLeg.polylineVertexIndex, max(0, cumulativeRemainingMeters.count - 1))
                    if v < cumulativeRemainingMeters.count && Swift.abs(cumulativeRemainingMeters[v] - curRemM) < 45.0 {
                        return true
                    }
                }
                if let nxt = nextLeg, isRampStep(nxt) {
                    let v = min(nxt.polylineVertexIndex, max(0, cumulativeRemainingMeters.count - 1))
                    if v < cumulativeRemainingMeters.count && Swift.abs(curRemM - cumulativeRemainingMeters[v]) < 45.0 {
                        return true
                    }
                }
                return false
            }()
            return Self.evaluateParallelCorridorDiverged(
                snapDistanceMeters: snap.distanceMeters,
                snapIsRamp: snap.isRamp,
                snapIsTunnel: snap.isTunnel,
                routeContainsSnapLink: route.linkIDs.contains(snap.globalLinkID),
                snapRoadFRC: snap.roadFRC,
                snapRoadName: snap.roadName,
                snapLaneLabel: snap.laneLabel,
                curLegIsTunnel: curLeg.isTunnel,
                curLegRoadFRC: curLeg.roadFRC,
                curLegRoadName: curLeg.roadName,
                curLegEntersFastLane: curLeg.entersFastLane,
                curLegEntersSlowLane: curLeg.entersSlowLane,
                effectiveOffRouteDist: effectiveOffRouteDist,
                isNearIntersectionTurn: isNearTurn,
                isNearRampTransition: isNearRampTransition
            )
        }()
        // v3.3.1 Blind Spot B Fix: Stationary red-light off-route recovery (e.g. stopped at 0 km/h on 雙園街 25m off route)
        let stationaryClearlyOffRoute: Bool = {
            guard !route.linkIDs.isEmpty, let curLegIdx = activeCorridorLegIndex else { return false }
            let checkSnap = effectiveSnap ?? rawMatchedSnap
            guard let snap = checkSnap else { return false }
            let curLeg = route.steps[curLegIdx]
            return Self.evaluateStationaryClearlyOffRoute(
                speedKmh: sample.speedKmh,
                gpsTrustworthyForReroute: gpsTrustworthyForReroute,
                effectiveOffRouteDist: effectiveOffRouteDist,
                snapDistanceMeters: snap.distanceMeters,
                routeContainsSnapLink: route.linkIDs.contains(snap.globalLinkID),
                snapRoadName: snap.roadName,
                curLegRoadName: curLeg.roadName
            )
        }()
        let isStrongOffRoute =
            (effectiveOffRouteDist > max(45.0, gpsAcc * 2.2 + 16.0)) ||
            (snappedOffRouteLink && !sameRoadParallelSnap && routeSegHeadingDivergence >= 55.0 && effectiveOffRouteDist > 20.0) ||
            (effectiveOffRouteDist > 26.0 && routeSegHeadingDivergence >= 75.0)
        let isClearlyOffRoute = gpsTrustworthyForReroute && (
            isStrongOffRoute ||
            verticalLayerDiverged ||
            parallelCorridorDiverged ||
            (effectiveOffRouteDist > lateralOffRouteThreshold) ||
            (snappedOffRouteLink && (!sameRoadParallelSnap || effectiveOffRouteDist > max(26.0, lateralOffRouteThreshold * 0.85)))
        )
        // Always require >= 2 consecutive real GPS samples (never a 1-tick single multipath spike!),
        // and require 3–4 samples for parallel / same-road / vertical-layer drift.
        let requiredOffRouteSamples: Int = isStrongOffRoute
            ? 2
            : ((verticalLayerDiverged || parallelCorridorDiverged) ? 3 : (sameRoadParallelSnap ? 4 : 3))

        // Bug #130 & #138 (v1.0.65): Center arrival detection on the road-snapped destination endpoint
        // (`route.coordinates.last`, projected onto the road) rather than an off-road building pin, and
        // tighten the arrival zone so navigation never terminates prematurely 35–40m before the destination!
        // Small residential alleys/local streets (`roadFRC >= 7`) allow arriving from ANY heading without
        // forcing the driver to loop around the block just to align with the planned approach direction.
        let roadSnappedDestCoord = route.snappedDestinationCoordinate ?? route.coordinates.last ?? destinationCoordinate
        let distToRoadSnappedDest: Double = roadSnappedDestCoord.map {
            Self.planarApproxDistanceMeters(currentCoordinate, $0)
        } ?? .greatestFiniteMagnitude
        let distToRawDest: Double = destinationCoordinate.map {
            Self.planarApproxDistanceMeters(currentCoordinate, $0)
        } ?? .greatestFiniteMagnitude
        let finalDestStep = route.steps.last
        let isSmallAlleyDest: Bool = (finalDestStep?.roadFRC ?? 5) >= 7
        let isSameSurfaceAsDest: Bool = !(finalDestStep?.isElevated ?? false) && !isOnElevatedRoad
        // Only relax arrival threshold for small alleys when C++ confirmed the matched road AND
        // the vehicle is genuinely within 22m of the original building doorplate (prevents back-alley early arrival).
        let canRelaxSmallAlleyArrival = isSmallAlleyDest && isSameSurfaceAsDest &&
            route.destinationRoadMatched && distToRawDest <= 22.0
        let nearSmallAlleyDest = waypoints.isEmpty && canRelaxSmallAlleyArrival &&
            (distToRoadSnappedDest <= 32.0 || distToRawDest <= 22.0)
        let nearFinalDestination = waypoints.isEmpty && (
            nearSmallAlleyDest ||
            (distToRoadSnappedDest <= 26.0 && remainingDistanceMeters <= 42.0) ||
            remainingDistanceMeters <= NavVoiceGuidanceEngine.arrivalTriggerRadiusMeters + 6.0
        )

        // v3.4.4 Sustained Same-Name Parallel Off-Route Accumulator (1Hz real GPS ticks ONLY — never 4Hz sub-ticks,
        // and intentionally NOT suppressed by `isNearIntersectionTurn` so missed turns on same-name parallel lanes recover!)
        if !sample.isPredictedSubTick {
            if !isSimulating && !isInTunnel && !nearFinalDestination,
               !route.linkIDs.isEmpty,
               let snap = effectiveSnap ?? rawMatchedSnap {
                let curLegIsTunnel: Bool = activeCorridorLegIndex.map { route.steps[$0].isTunnel } ?? false
                let isCandidate = Self.isSustainedParallelOffRouteCandidate(
                    speedKmh: sample.speedKmh,
                    horizontalAccuracyMeters: sample.horizontalAccuracyMeters,
                    snapDistanceMeters: snap.distanceMeters,
                    snapIsRamp: snap.isRamp,
                    snapIsTunnel: snap.isTunnel,
                    snapIsWrongWay: snap.isWrongWay,
                    curLegIsTunnel: curLegIsTunnel,
                    routeContainsSnapLink: route.linkIDs.contains(snap.globalLinkID),
                    effectiveOffRouteDist: effectiveOffRouteDist,
                    rawGPSOffRouteDist: rawGPSProj.perpendicularDistanceMeters
                )
                if isCandidate {
                    sustainedOffRouteLinkCount += 1
                    if let last = sustainedOffRouteLastCoord {
                        let stepDist = min(60.0, Self.planarApproxDistanceMeters(last, rawGPSCoordinate))
                        sustainedOffRouteTravelMeters += stepDist
                    }
                    sustainedOffRouteLastCoord = rawGPSCoordinate
                } else {
                    resetSustainedParallelOffRouteState()
                }
            } else {
                resetSustainedParallelOffRouteState()
            }
        }
        let sustainedParallelOffRoute = Self.shouldTriggerSustainedParallelOffRoute(
            consecutiveSamples: sustainedOffRouteLinkCount,
            accumulatedTravelMeters: sustainedOffRouteTravelMeters
        )
        let effectiveIsClearlyOffRoute = isClearlyOffRoute || sustainedParallelOffRoute
        let effectiveRequiredOffRouteSamples: Int = sustainedParallelOffRoute ? 1 : requiredOffRouteSamples

        let canTriggerMovingOffRoute = sample.speedKmh > 6.0 && effectiveIsClearlyOffRoute
        let canTriggerStationaryOffRoute = stationaryClearlyOffRoute
        if !sample.isPredictedSubTick && !isSimulating && !isInTunnel && !nearFinalDestination &&
           (canTriggerMovingOffRoute || canTriggerStationaryOffRoute) {
            consecutiveOffRouteSamples += 1
            let neededOffRouteSamples = canTriggerMovingOffRoute ? effectiveRequiredOffRouteSamples : 3
            let rerouteCooldownSec: TimeInterval = canTriggerMovingOffRoute ? 4.0 : 12.0
            if consecutiveOffRouteSamples >= neededOffRouteSamples &&
               !isRerouting &&
               (sample.timestamp - lastRerouteTimestamp) >= rerouteCooldownSec,
               let dest = destinationCoordinate {
                isRerouting = true
                lastRerouteTimestamp = sample.timestamp
                consecutiveOffRouteSamples = 0
                resetSustainedParallelOffRouteState()
                // Req #26 Fix: Reroute prompt ("偏離行程，重新規劃路線") is OFF by default; only speak if user enabled it!
                if themeManager.canSpeakReroute {
                    audioManager.enqueuePrompt(slotID: "reroute")
                }
                // Bug #23, #47, #128 & v3.3.1 Contract C Fix: Preserve committed surface/elevated layer AND
                // pin origin link ID (local reroutePrefs only — never persisted!) so C++ routing starts strictly
                // on the actual road instead of snapping back onto an adjacent parallel expressway!
                var reroutePrefs = preferences
                let rerouteSnap = effectiveSnap ?? rawMatchedSnap
                if let snap = rerouteSnap, snap.distanceMeters <= 16.0 {
                    reroutePrefs.pinnedOriginLinkID = snap.globalLinkID
                }
                if reroutePrefs.startLayer == .automatic, let snap = rerouteSnap {
                    if snap.isElevated {
                        reroutePrefs.startLayer = .elevatedOnly
                    } else if snap.laneLabel == "快車道" {
                        reroutePrefs.startLayer = .fastLaneOnly
                    } else if snap.laneLabel == "慢車道" {
                        reroutePrefs.startLayer = .slowLaneOnly
                    } else {
                        reroutePrefs.startLayer = .surfaceOnly
                    }
                }
                // Req #85 + Bug #134 (v1.0.60): Generous forward continuation runway (110m urban / 5.5s travel distance)
                // paired with multi-hop A* & meet-boundary runway enforcement so reroute NEVER demands immediate U-turns!
                let rerouteBufferM = max(110.0, (currentSpeedKmh / 3.6) * 5.5)
                let rerouteHeading = effectiveHeadingHint ?? currentHeading
                var rerouted = await computeMultiLegRoute(
                    from: currentCoordinate,
                    waypoints: waypoints,
                    to: dest,
                    originHeadingDegrees: rerouteHeading,
                    preferences: reroutePrefs,
                    strategyLabel: "偏航重算",
                    isReroute: true,
                    rerouteBufferMeters: rerouteBufferM,
                    destinationHint: destinationHint
                )
                if rerouted == nil && reroutePrefs.pinnedOriginLinkID != nil {
                    var unpinnedPrefs = reroutePrefs
                    unpinnedPrefs.pinnedOriginLinkID = nil
                    rerouted = await computeMultiLegRoute(
                        from: currentCoordinate,
                        waypoints: waypoints,
                        to: dest,
                        originHeadingDegrees: rerouteHeading,
                        preferences: unpinnedPrefs,
                        strategyLabel: "偏航重算",
                        isReroute: true,
                        rerouteBufferMeters: rerouteBufferM,
                        destinationHint: destinationHint
                    )
                    if rerouted == nil && unpinnedPrefs.startLayer != preferences.startLayer {
                        rerouted = await computeMultiLegRoute(
                            from: currentCoordinate,
                            waypoints: waypoints,
                            to: dest,
                            originHeadingDegrees: rerouteHeading,
                            preferences: preferences,
                            strategyLabel: "偏航重算",
                            isReroute: true,
                            rerouteBufferMeters: rerouteBufferM,
                            destinationHint: destinationHint
                        )
                    }
                }
                if let rerouted {
                    applyNewActiveRoute(rerouted)
                    // Req #76: Playful Reroute Cheer Easter Egg (slot egg_reroute)
                    if themeManager.canSpeakReroute {
                        audioManager.enqueueEasterEggPrompt(slotID: "egg_reroute", cooldownSeconds: 60.0, allowQueueIfBusy: true)
                    }
                }
                isRerouting = false
                return
            }
        } else if !sample.isPredictedSubTick {
            consecutiveOffRouteSamples = 0
        }

        if proj.segmentIndex + 1 < cumulativeRemainingMeters.count {
            let remFromNextVtx = cumulativeRemainingMeters[proj.segmentIndex + 1]
            let remOnCurSeg = (1.0 - proj.segmentFraction) * proj.segmentLengthMeters
            let updatedRemDist = max(0.0, remFromNextVtx + remOnCurSeg)
            remainingDistanceMeters = updatedRemDist

            let totalDist = max(1.0, route.totalDistanceMeters)
            let progressRatio = updatedRemDist / totalDist
            remainingDurationSeconds = max(0.0, route.expectedTravelTimeSeconds * progressRatio)
        }

        // Req #50 (v1.0.24): Auto-advance completed intermediate waypoint when arriving within 45m
        if let nextWP = waypoints.first,
           Self.planarApproxDistanceMeters(currentCoordinate, nextWP.coordinate) <= 45.0 {
            waypoints.removeFirst()
            if themeManager.canSpeakTurnGuidance {
                audioManager.enqueueNavigationTokens(
                    [SHVoiceToken(slotID: "waypoint_reached", text: SHVoiceSlotCatalog.defaultText(for: "waypoint_reached", language: audioManager.voiceLanguage), pauseAfter: false)],
                    priority: .p1Arrival,
                    allowSoftYield: false
                )
            }
        }

        guard !route.steps.isEmpty else { return }
        if Self.shouldEvaluateStepAdvancement(isPredictedSubTick: sample.isPredictedSubTick, isSimulating: isSimulating) {
            while currentStepIndex + 1 < route.steps.count {
                let step = route.steps[currentStepIndex]
                let radialDist = Self.planarApproxDistanceMeters(currentCoordinate, step.coordinate)
                let isTurn = Self.isTurningManeuver(step.maneuver)
                let outgoingBrg = isTurn
                    ? Self.outgoingStepBearing(polyline: route.coordinates, vertexIndex: step.polylineVertexIndex)
                    : nil
                let passedStep = Self.shouldAdvanceCompletedStep(
                    maneuver: step.maneuver,
                    stepVertexIndex: step.polylineVertexIndex,
                    projectedSegmentIndex: proj.segmentIndex,
                    projectedSegmentFraction: proj.segmentFraction,
                    radialDistanceMeters: radialDist,
                    currentSpeedKmh: currentSpeedKmh,
                    isSimulating: isSimulating,
                    currentHeadingDegrees: currentHeading,
                    outgoingBearingDegrees: outgoingBrg
                )
                if passedStep {
                    let completedIdx = currentStepIndex
                    currentStepIndex += 1
                    // Bug #86 + T-20270103-05 Defense-in-Depth: Always cancel any stale playback/queued prompt
                    // tagged with `<= completedIdx` upon step completion (safe against nil-step easter eggs).
                    audioManager.cancelStaleNavigationPrompt(completedStepIndex: completedIdx)
                    if let spokenIdx = lastSpokenRouteStepIndex, spokenIdx <= completedIdx {
                        lastSpokenRouteStepIndex = nil
                    }
                } else {
                    break
                }
            }
        }

        let step = route.steps[min(currentStepIndex, route.steps.count - 1)]
        let stepVtx = min(step.polylineVertexIndex, max(0, cumulativeRemainingMeters.count - 1))
        let rawDistToTurn: Double
        if stepVtx < cumulativeRemainingMeters.count {
            rawDistToTurn = max(0.0, remainingDistanceMeters - cumulativeRemainingMeters[stepVtx])
        } else {
            rawDistToTurn = Self.planarApproxDistanceMeters(currentCoordinate, step.coordinate)
        }
        // Bug #19 + Bug #131 (v1.0.60): Separate razor-accurate HUD stop-line distance (0.55s residual GNSS filter lag,
        // since telemetry is already fix-age + 4 Hz compensated) from voice trigger lead time (adding BT anti-clipping
        // wake silence + audio pipeline prep so important turn prompts finish speaking BEFORE the intersection!).
        let speedMps = max(0.0, currentSpeedKmh / 3.6)
        let isHighwayStep = (step.roadFRC <= 1)
        let stopLineOffset: Double = (isHighwayStep || step.maneuver == .arrive) ? 0.0 : 14.0
        let hudLagPredictM: Double = (currentSpeedKmh >= 10.0 && !isSimulating) ? (speedMps * 0.55) : 0.0
        // Speech duration lead-time compensation: average navigation sentence takes ~2.5-3.2s (+ BT wake + 0.55s GNSS filter lag),
        // so advancing trigger & spoken distance by ~3.1-3.5s ensures speech finishes BEFORE the driver reaches the maneuver point!
        let voiceLagPredictM = currentVoiceLagPredictMeters()
        let distToStopLine = max(0.0, rawDistToTurn - stopLineOffset - hudLagPredictM)
        distanceToNextManeuverMeters = distToStopLine

        // Update tunnel lane-speed advisory synchronously AFTER fresh `remainingDistanceMeters` & `currentStepIndex`
        // so both the Top Banner strip and `voiceGuidanceEngine.evaluateTick(...)` P3 preview trigger on the exact same frame!
        if !sample.isPredictedSubTick {
            updateFreewayLaneSpeedAdvisory(sampleTimestamp: sample.timestamp)
        }

        // Spec-Compliant Navigation Voice State Machine (`INIT_CHECK -> PREVIEW -> PRE_MANEUVER -> WAIT_COMPLETE -> POST_MANEUVER -> ARRIVED`)
        voiceGuidanceEngine.language = audioManager.voiceLanguage
        voiceGuidanceEngine.includeLaneGuidance = themeManager.enableLaneGuidanceVoice
        if let voiceEmission = voiceGuidanceEngine.evaluateTick(
            remainingDistanceToStep: { vStep in
                let vIdx = min(max(0, vStep.polylineVertexIndex), max(0, cumulativeRemainingMeters.count - 1))
                let rawRem: Double
                if vIdx < cumulativeRemainingMeters.count {
                    rawRem = max(0.0, remainingDistanceMeters - cumulativeRemainingMeters[vIdx])
                } else {
                    rawRem = Self.planarApproxDistanceMeters(currentCoordinate, route.steps[min(vStep.routeStepIndex, route.steps.count - 1)].coordinate)
                }
                let vStopOffset: Double = (vStep.roadFRC <= 1 || vStep.isDestination) ? 0.0 : 14.0
                // Bug #138 (v1.0.65): Never subtract forward-prediction lag for final destination arrival
                // so the 15m arrival circle triggers right alongside the road-snapped endpoint (not ~25m early!).
                let lagComp: Double = vStep.isDestination ? 0.0 : voiceLagPredictM
                return max(0.0, rawRem - vStopOffset - lagComp)
            },
            currentRouteStepIndex: currentStepIndex,
            signalContextForStep: { vStep in
                self.computeSignalAheadContext(for: vStep, in: route, currentSegIndex: proj.segmentIndex)
            },
            tunnelLaneOverrideForStep: { vStep in
                self.tunnelVoiceLaneOverride(for: vStep)
            },
            speedKmh: currentSpeedKmh,
            timestamp: sample.timestamp
        ) {
            if themeManager.canSpeakTurnGuidance {
                let isFinalArrivalEmission = (voiceEmission.priority == .p1Arrival && voiceGuidanceEngine.state == .arrived)
                if isFinalArrivalEmission {
                    let destStep = voiceGuidanceEngine.steps.last(where: \.isDestination)
                    let destSide = destStep?.destinationSide ?? .ahead
                    let alreadySpokeApproachSide = destStep?.preAnnounced ?? false
                    let isLowConfidence = destStep?.isLowConfidenceArrival ?? false
                    lastVoiceDebugSummary = "[P1] \(voiceEmission.renderedDefaultText)"
                    enqueueFinalArrivalVoiceOnce(
                        defaultTokens: voiceEmission.tokens,
                        fallbackSide: destSide,
                        includeSide: !alreadySpokeApproachSide,
                        isLowConfidence: isLowConfidence
                    )
                } else {
                    let pTag: String
                    switch voiceEmission.priority {
                    case .p1Arrival: pTag = "P1"
                    case .p2PreManeuver: pTag = "P2"
                    case .p3Preview: pTag = "P3"
                    case .p4PostManeuver: pTag = "P4"
                    }
                    lastVoiceDebugSummary = "[\(pTag)] \(voiceEmission.renderedDefaultText)"
                    let spokenStepIdx: Int? = (voiceGuidanceEngine.activeIndex < voiceGuidanceEngine.steps.count)
                        ? voiceGuidanceEngine.steps[voiceGuidanceEngine.activeIndex].routeStepIndex
                        : nil
                    if let spokenStepIdx {
                        lastSpokenRouteStepIndex = spokenStepIdx
                    }
                    let smoothSpeedMps = max(0.0, voiceGuidanceEngine.currentSmoothedSpeedMps)
                    let isUrgentPreempt = (voiceEmission.priority == .p1Arrival) ||
                        (distToStopLine <= max(35.0, smoothSpeedMps * 2.5))
                    // Req #51: Allow soft clause-boundary yielding unless arrival or critically close to turn!
                    let allowSoftYield = !isUrgentPreempt
                    audioManager.enqueueNavigationTokens(
                        voiceEmission.tokens,
                        priority: voiceEmission.priority,
                        allowSoftYield: allowSoftYield,
                        isPostManeuverEntry: voiceEmission.isPostManeuverEntry,
                        isUrgentPreempt: isUrgentPreempt,
                        stepRouteIndex: spokenStepIdx
                    )
                }
            }
        }

        // Bug #130 & #138 (v1.0.65): Immediately terminate active navigation when reaching the destination:
        // - Main/divided roads require aligned route completion (`remainingDistanceMeters <= 24m` & final step)
        //   so driving on the opposite carriageway never falsely triggers arrival.
        // - Small alleys/local streets (`roadFRC >= 7`, same surface level) accept direct arrival from ANY direction!
        let reachedDirectDestination = waypoints.isEmpty && (
            (distToRoadSnappedDest <= NavVoiceGuidanceEngine.arrivalTriggerRadiusMeters &&
             remainingDistanceMeters <= 24.0 &&
             currentStepIndex >= max(0, route.steps.count - 1)) ||
            (canRelaxSmallAlleyArrival && !sample.isPredictedSubTick &&
             (distToRoadSnappedDest <= 18.0 || distToRawDest <= 18.0))
        )
        if voiceGuidanceEngine.state == .arrived {
            completeNavigationOnArrival(emitFallbackVoiceIfNotSpoken: false)
            return
        } else if reachedDirectDestination {
            completeNavigationOnArrival(emitFallbackVoiceIfNotSpoken: true)
            return
        }

        // Req #76: 1-Hour Continuous Drive Fatigue Break Reminder Easter Egg (slot egg_rest_break)
        if driveMode != .idle && currentSpeedKmh >= 10.0 {
            if driveSessionStartTimestamp == 0 {
                driveSessionStartTimestamp = sample.timestamp
            } else if !didPlayFatigueBreakEasterEgg && (sample.timestamp - driveSessionStartTimestamp) >= 3600.0 {
                didPlayFatigueBreakEasterEgg = true
                if themeManager.canSpeakEasterEgg {
                    audioManager.enqueueEasterEggPrompt(slotID: "egg_rest_break", cooldownSeconds: 3600.0, allowQueueIfBusy: true)
                }
            }
        }

        // Independent Junction Real-View Event Track (decoupled from `currentStepIndex`):
        // Driven purely by monotonic route mileage (`traveledMeters`) and speed-adaptive TTC lead windows.
        if !themeManager.enableJunctionRealViewPopup {
            if activeJunctionImage != nil || activeJunctionFallback != nil {
                junctionViewCoordinator.reset()
                loadedJunctionImageName = nil
                activeJunctionImage = nil
                activeJunctionFallback = nil
                activeJunctionFallbackDistanceMeters = 0.0
                activeJunctionBuildings = []
            }
        } else {
            if cachedJunctionEventsRouteID != route.id {
                cachedJunctionEventsRouteID = route.id
                cachedJunctionEvents = SHJunctionViewCoordinator.effectiveEvents(for: route)
                junctionViewCoordinator.reset()
            }
            let routeTotalM = cumulativeRemainingMeters.first ?? route.totalDistanceMeters
            let traveledM = max(0.0, routeTotalM - remainingDistanceMeters)
            let speedMps = max(0.0, currentSpeedKmh / 3.6)
            let prefersNightImg = themeManager.selectedPreset.prefersDarkMap || themeManager.isTunnelDarkActive
            let decision = junctionViewCoordinator.evaluate(
                events: cachedJunctionEvents,
                traveledMeters: traveledM,
                speedMps: speedMps,
                scope: themeManager.junctionTriggerScope,
                timing: themeManager.junctionTriggerTiming,
                prefersNightAsset: prefersNightImg,
                isFirstPerson3D: themeManager.junctionFallbackMode == .firstPerson3D
            )

            if let picked = decision {
                activeJunctionFallbackDistanceMeters = picked.distanceToAnchorMeters
                let needsLocalGeometry = (themeManager.junctionFallbackMode == .topDownTactical ||
                                          themeManager.junctionFallbackMode == .firstPerson3D)
                let needsGeometryUpgrade = (activeJunctionImage == nil &&
                                            needsLocalGeometry &&
                                            activeJunctionFallback?.geometry == nil &&
                                            loadedJunctionFallbackMode != themeManager.junctionFallbackMode)
                if loadedJunctionImageName != picked.key || needsGeometryUpgrade {
                    loadedJunctionImageName = picked.key
                    loadedJunctionFallbackMode = themeManager.junctionFallbackMode
                    let imgData: Data?
                    if let assetKey = picked.explicitAssetKey {
                        imgData = await routingClient.junctionAssetData(named: assetKey)
                    } else {
                        imgData = nil
                    }
                    if let imgData, let decoded = UIImage(data: imgData) {
                        activeJunctionImage = decoded
                        activeJunctionFallback = nil
                        activeJunctionBuildings = []
                    } else {
                        activeJunctionImage = nil
                        if themeManager.junctionFallbackMode != .customImagesOnly {
                            let ev = picked.event
                            let approachHdg: Double = ev.approachHeadingDegrees.isFinite && ev.approachHeadingDegrees >= 0.0
                                ? ev.approachHeadingDegrees
                                : currentHeading
                            let expectedRouteID = route.id
                            let expectedKey = picked.key
                            let expectedMode = themeManager.junctionFallbackMode
                            let centerRouteIdx = ev.anchorLinkIndex > 0 ? ev.anchorLinkIndex : activeRouteLinkIndex
                            let geom: SHJunctionLocalGeometry? = needsLocalGeometry
                                ? await routingClient.junctionLocalGeometry(
                                    center: ev.anchorCoordinate,
                                    approachHeadingDegrees: approachHdg,
                                    radiusMeters: picked.queryRadiusMeters,
                                    activeRouteToken: activeRouteToken,
                                    centerRouteIndex: centerRouteIdx
                                )
                                : nil
                            guard driveMode == .activeNavigation,
                                  activeRoute?.id == expectedRouteID else {
                                return
                            }
                            if loadedJunctionImageName == expectedKey,
                               !junctionViewCoordinator.dismissedKeys.contains(expectedKey),
                               themeManager.junctionFallbackMode == expectedMode {
                                activeJunctionBuildings = []
                                activeJunctionFallback = SHJunctionFallbackPayload(
                                    junctionKey: picked.key,
                                    maneuver: ev.maneuver,
                                    roadName: ev.roadName,
                                    signpostText: ev.signpostText,
                                    signpostBoardStyle: ev.signpostBoardStyle,
                                    laneCount: ev.laneCount,
                                    recommendedLaneMask: ev.recommendedLaneMask,
                                    laneArrowMasks: ev.laneArrowMasks,
                                    geometry: geom,
                                    physicalLaneCount: ev.physicalLaneCount,
                                    preMergeCutInCoordinate: ev.preMergeCutInCoordinate
                                )
                            }
                        } else {
                            activeJunctionFallback = nil
                            activeJunctionBuildings = []
                        }
                    }
                }
            } else if activeJunctionImage != nil || activeJunctionFallback != nil {
                loadedJunctionImageName = nil
                activeJunctionImage = nil
                activeJunctionFallback = nil
                activeJunctionFallbackDistanceMeters = 0.0
                activeJunctionBuildings = []
            }
        }

        let camBadge: String? = approachingCameras.first.flatMap { cam in
            cam.distanceMeters <= dynamicCamDist ? "\(cam.typeLabel) \(Int(cam.distanceMeters))m" : nil
        }
        NavLiveActivityController.shared.startOrUpdate(
            destination: destinationName,
            modeLabel: "導航中",
            nextRoad: step.roadName,
            maneuverSymbol: step.maneuver.sfSymbolName,
            distanceMeters: Int(distToStopLine),
            etaMinutes: max(1, Int(remainingDurationSeconds / 60)),
            speedKmh: Int(currentSpeedKmh.rounded()),
            speedLimitKmh: currentSpeedLimitKmh,
            cameraAlertText: camBadge
        )
    }

    private static func distanceVoiceSlot(forMeters meters: Double) -> String? {
        if meters >= 1750.0 { return "dist_2km" } // 兩公里後
        if meters >= 1250.0 { return "dist_1_5km" } // 一點五公里後
        if meters >= 950.0  { return "dist_1km" } // 一公里後
        if meters >= 850.0  { return "dist_900m" } // 九百公尺後
        if meters >= 750.0  { return "dist_800m" } // 八百公尺後
        if meters >= 650.0  { return "dist_700m" } // 七百公尺後
        if meters >= 550.0  { return "dist_600m" } // 六百公尺後
        if meters >= 450.0  { return "dist_500m" } // 五百公尺後
        if meters >= 350.0  { return "dist_400m" } // 四百公尺後
        if meters >= 250.0  { return "dist_300m" } // 三百公尺後
        if meters >= 175.0  { return "dist_200m" } // 兩百公尺後
        if meters >= 125.0  { return "dist_150m" } // 一百五十公尺後
        if meters >= 70.0   { return "dist_100m" } // 一百公尺後
        return nil
    }

    private static func midTurnDistanceVoiceSlot(forMeters meters: Double) -> String? {
        // Bug #19 Fix: Conservative floor thresholds so spoken meters never overestimate true turn distance
        if meters >= 185.0 { return "dist_200m" }       // 兩百公尺後
        if meters >= 135.0 { return "dist_150m" }       // 一百五十公尺後
        if meters >= 85.0  { return "dist_100m" }       // 一百公尺後
        return nil
    }

    // Section Speed Zone monitor extracted to `NavSession+SectionSpeed.swift` (Audit #5, #8, #9, v1.0.25)

    /// Req #22 + Req #99 (v1.0.54 — Option A): Computes traffic-light geometry AND intervening same-side unsignalized
    /// turnable cross-streets ahead of the active turning step.
    private func computeSignalAheadContext(
        for vStep: SHVoiceGuidanceStep,
        in route: SHCalculatedRoute,
        currentSegIndex: Int
    ) -> SHSignalAheadContext {
        let maxIdx = max(0, cumulativeRemainingMeters.count - 1)
        let targetVtx = min(vStep.polylineVertexIndex, maxIdx)
        let targetCumRem = (targetVtx < cumulativeRemainingMeters.count) ? cumulativeRemainingMeters[targetVtx] : 0.0

        // Req #99 (Option A) + T-20270103-01: For an unsignalized intersection turn, count turnable same-side
        // unsignalized cross-streets strictly within `12.0...65.0m` before the target turn intersection so an
        // alley 90m upstream never pins P2 all the way down to the intersection.
        var interveningUnsigCount = 0
        if !vStep.atSignal && vStep.category == .intersectionTurn {
            let isLeftTurn = ["turn_left", "turn_slight_left", "turn_sharp_left", "turn_u", "turn_two_stage_left"].contains(vStep.actionSlotID)
            let isRightTurn = ["turn_right", "turn_slight_right", "turn_sharp_right"].contains(vStep.actionSlotID)
            let candidates: [Int] = isLeftTurn
                ? route.unsignalizedLeftTurnVertexIndices
                : (isRightTurn ? route.unsignalizedRightTurnVertexIndices : [])
            interveningUnsigCount = Self.countInterveningUnsignalizedIntersections(
                candidates: candidates,
                currentSegIndex: currentSegIndex,
                targetVertexIndex: vStep.polylineVertexIndex,
                cumulativeRemainingMeters: cumulativeRemainingMeters
            )
        }

        // Bug #133 (v1.0.60): Only accept `polylineVertexIndex + 1` if it sits within <=15m of the turn vertex
        // AND deduplicate/cluster any consecutive TLs within <38m into ONE physical divided intersection!
        let rawLights = route.trafficLightVertexIndices.filter { vIdx in
            guard vIdx > currentSegIndex else { return false }
            if vIdx <= vStep.polylineVertexIndex { return true }
            if vIdx == vStep.polylineVertexIndex + 1,
               vIdx < cumulativeRemainingMeters.count,
               targetVtx < cumulativeRemainingMeters.count {
                let pastTurnM = max(0.0, targetCumRem - cumulativeRemainingMeters[vIdx])
                return pastTurnM <= 15.0
            }
            return false
        }
        var lights: [Int] = []
        lights.reserveCapacity(rawLights.count)
        for vIdx in rawLights {
            let clamped = min(vIdx, maxIdx)
            if let prev = lights.last {
                let prevClamped = min(prev, maxIdx)
                let gapM = (prevClamped < cumulativeRemainingMeters.count && clamped < cumulativeRemainingMeters.count)
                    ? Swift.abs(cumulativeRemainingMeters[prevClamped] - cumulativeRemainingMeters[clamped])
                    : 9999.0
                if gapM < 38.0 {
                    // Same physical wide/divided intersection — keep the stop-line (earlier) marker
                    continue
                }
            }
            lights.append(vIdx)
        }
        guard !lights.isEmpty else {
            return SHSignalAheadContext(
                countAhead: 0,
                interveningSameSideUnsigIntersectionCount: interveningUnsigCount
            )
        }
        let firstVtx = min(lights.first!, maxIdx)
        let distToFirst: Double = (firstVtx < cumulativeRemainingMeters.count)
            ? max(0.0, remainingDistanceMeters - cumulativeRemainingMeters[firstVtx])
            : 9999.0
        var spacingLastTwo: Double = 9999.0
        if lights.count >= 2 {
            let secondLastVtx = min(lights[lights.count - 2], maxIdx)
            let lastVtx = min(lights[lights.count - 1], maxIdx)
            if secondLastVtx < cumulativeRemainingMeters.count && lastVtx < cumulativeRemainingMeters.count {
                spacingLastTwo = max(0.0, cumulativeRemainingMeters[secondLastVtx] - cumulativeRemainingMeters[lastVtx])
            }
        }
        return SHSignalAheadContext(
            countAhead: lights.count,
            distToFirstLightMeters: distToFirst,
            spacingBetweenLastTwoLightsMeters: spacingLastTwo,
            interveningSameSideUnsigIntersectionCount: interveningUnsigCount
        )
    }

    /// Verifies enforcement camera eligibility before speaking.
    /// `rawCams` is already matched strictly along our forward road/route topology (`approachingCamerasOnRoad`/`AlongRoute`),
    /// so trust the topological corridor directly instead of delaying alerts on bridges, road-name transitions, or urban expressways!
    private static func shouldSpeakEnforcementAlert(for cam: SHSpeedCameraAlert, snap: SHRoadSnapInfo?) -> Bool {
        if cam.cameraType == .sectionStart || cam.cameraType.isIntersectionEnforcement {
            return true
        }
        return snap != nil
    }

    static func isHardTurnCameraBarrier(_ m: SHManeuverKind) -> Bool {
        switch m {
        case .turnRight, .sharpRight, .turnLeft, .sharpLeft,
             .uTurn, .twoStageLeftTurn, .enterRoundabout:
            return true
        case .depart, .straight, .slightLeft, .slightRight,
             .enterRamp, .enterRampLeft, .enterTunnel, .arrive:
            return false
        }
    }

    private static func normalizeRoadBaseName(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["快車道", "慢車道", "高架道", "高架", "平面", "(高架)", "一段", "二段", "三段", "四段", "五段", "六段", "七段", "八段", "九段", "十段"] {
            if s.hasSuffix(suffix) && s.count > suffix.count {
                s.removeLast(suffix.count)
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func laneEntrySuffix(for step: SHRouteStep) -> String? {
        if step.entersFastLane { return "進入快車道" }
        if step.entersSlowLane { return "進入慢車道" }
        return nil
    }

    private static func advanceDistanceSpeechText(forMeters meters: Double, isHighway: Bool) -> String? {
        if isHighway {
            if meters >= 720.0 { return "800公尺後" }
            if meters >= 620.0 { return "700公尺後" }
            if meters >= 520.0 { return "600公尺後" }
            if meters >= 420.0 { return "500公尺後" }
            if meters >= 320.0 { return "400公尺後" }
            if meters >= 220.0 { return "300公尺後" }
            return "200公尺後"
        }
        if meters >= 250.0 { return "300公尺後" }
        if meters >= 175.0 { return "200公尺後" }
        if meters >= 125.0 { return "150公尺後" }
        return "100公尺後"
    }

    private static func postTurnDistanceSpeechText(forMeters meters: Double) -> String {
        if meters >= 1950.0 {
            let km = (meters / 100.0).rounded() / 10.0
            return String(format: "%.1f公里後", km)
        }
        if meters >= 1000.0 {
            let km = (meters / 100.0).rounded() / 10.0
            if Swift.abs(km - 1.0) < 0.05 { return "1公里後" }
            return String(format: "%.1f公里後", km)
        }
        let rounded100 = max(100, Int((meters / 100.0).rounded() * 100))
        return "\(rounded100)公尺後"
    }

    private static func buildNextStepPostTurnPhrase(
        step: SHRouteStep,
        distanceMeters: Double,
        isHighway: Bool
    ) -> String {
        let distText = postTurnDistanceSpeechText(forMeters: distanceMeters)
        let action = turnActionSpeechText(for: step)
        let laneEntry = laneEntrySuffix(for: step).map { "，然後，\($0)" } ?? ""
        if distanceMeters <= (isHighway ? 700.0 : 300.0),
           let laneText = laneGuidanceText(laneCount: step.laneCount, mask: step.recommendedLaneMask) {
            return "\(distText)，\(laneText)，\(action)\(laneEntry)"
        }
        return "\(distText)，\(action)\(laneEntry)"
    }

    private static func midTurnDistanceSpeechText(forMeters meters: Double) -> String? {
        if meters >= 185.0 { return "200公尺後" }
        if meters >= 135.0 { return "150公尺後" }
        if meters >= 85.0  { return "100公尺後" }
        return nil
    }

    /// Generates natural Taiwan lane-guidance phrases for upcoming multi-lane maneuvers.
    /// Delegates directly to `NavVoiceGuidanceEngine.laneTokenInfo` so every voice path shares one D-10 source of truth.
    nonisolated public static func laneGuidanceText(laneCount: UInt8, mask: UInt8) -> String? {
        NavVoiceGuidanceEngine.laneTokenInfo(laneCount: laneCount, mask: mask)?.1
    }

    private static func turnActionSpeechText(for step: SHRouteStep) -> String {
        switch step.voiceKey {
        case "turn_right": return "請右轉"
        case "turn_left": return "請左轉"
        case "turn_slight_right": return "請往右前方行駛"
        case "turn_sharp_right": return "請轉右後方行駛"
        case "turn_slight_left": return "請往左前方行駛"
        case "turn_sharp_left": return "請轉左後方行駛"
        case "turn_u": return "請迴轉"
        case "turn_two_stage_left": return "請兩段式左轉"
        case "roundabout_enter": return "請進入圓環"
        case "enter_fast_lane": return "請進入快車道"
        case "enter_slow_lane": return "請進入慢車道"
        case "exit_freeway": return "請離開高速公路"
        case "enter_freeway": return "請進入高速公路"
        case "ramp_exit_right": return "請靠右下匝道"
        case "ramp_exit_left": return "請靠左下匝道"
        case "enter_expressway": return "請進入快速道路"
        case "ramp_keep_right": return "請靠右進匝道"
        case "exit_freeway_left": return "請靠左離開高速公路"
        case "exit_freeway_right": return "請靠右離開高速公路"
        case "ramp_keep_left": return "請靠左進匝道"
        case "ramp_turn_left": return "請左轉進匝道"
        case "ramp_turn_right": return "請右轉進匝道"
        case "enter_expressway_left": return "請靠左進入快速道路"
        case "enter_expressway_right": return "請靠右進入快速道路"
        case "enter_freeway_left": return "請靠左進入高速公路"
        case "enter_freeway_right": return "請靠右進入高速公路"
        default:
            switch step.maneuver {
            case .turnRight: return "請右轉"
            case .turnLeft: return "請左轉"
            case .slightRight: return "請往右前方行駛"
            case .slightLeft: return "請往左前方行駛"
            case .sharpRight: return "請轉右後方行駛"
            case .sharpLeft: return "請轉左後方行駛"
            case .uTurn: return "請迴轉"
            case .twoStageLeftTurn: return "請兩段式左轉"
            case .enterRamp: return "請靠右進入匝道"
            case .enterRampLeft: return "請靠左進入匝道"
            case .enterRoundabout: return "請進入圓環"
            default: return "請繼續行駛"
            }
        }
    }

    static func speedLimitVoiceSlot(forKmh kmh: Int) -> String? {
        switch kmh {
        case 15: return "limit_15"
        case 20: return "limit_20"
        case 30: return "limit_30"
        case 40: return "limit_40"
        case 50: return "limit_50"
        case 60: return "limit_60"
        case 70: return "limit_70"
        case 80: return "limit_80"
        case 90: return "limit_90"
        case 100: return "limit_100"
        case 110: return "limit_110"
        default: return nil
        }
    }

    // MARK: - Exact Polyline Projection & Cumulative Distance Helpers (DEF-04 & DEF-06)

    struct PolylineProjection: Sendable {
        let segmentIndex: Int
        let segmentFraction: Double
        let segmentLengthMeters: Double
        let perpendicularDistanceMeters: Double
    }

    static func buildCumulativeRemainingTable(for coords: [CLLocationCoordinate2D]) -> [Double] {
        guard coords.count >= 2 else { return [0.0] }
        var rem = Array(repeating: 0.0, count: coords.count)
        for i in stride(from: coords.count - 2, through: 0, by: -1) {
            rem[i] = rem[i + 1] + planarApproxDistanceMeters(coords[i], coords[i + 1])
        }
        return rem
    }

    nonisolated static func projectAlongPolyline(
        point: CLLocationCoordinate2D,
        polyline: [CLLocationCoordinate2D],
        hintIndex: Int,
        headingDegrees: Double? = nil
    ) -> PolylineProjection {
        let segCount = polyline.count - 1
        // Allow small bounded backward recovery (`-6` segments) so a slight GPS lag or deceleration never strands
        // the vehicle behind `hintIndex` and causes false off-route distance, while heading penalty still prevents
        // flipping onto opposite-direction U-turn legs. Extend forward lookahead to `+80` for dense OSM curves.
        let clampedHint = min(max(0, hintIndex), segCount - 1)
        let winStart = max(0, clampedHint - 6)
        let winEnd = min(segCount - 1, clampedHint + 80)

        let localBest = scanSegments(
            point: point,
            polyline: polyline,
            range: winStart...winEnd,
            headingDegrees: headingDegrees
        )
        if localBest.perpendicularDistanceMeters <= 78.0 || segCount <= 85 {
            return localBest
        }
        return scanSegments(
            point: point,
            polyline: polyline,
            range: 0...(segCount - 1),
            headingDegrees: headingDegrees
        )
    }

    nonisolated private static func scanSegments(
        point: CLLocationCoordinate2D,
        polyline: [CLLocationCoordinate2D],
        range: ClosedRange<Int>,
        headingDegrees: Double? = nil
    ) -> PolylineProjection {
        let cosLat = cos(point.latitude * .pi / 180.0)
        let mPerLat = 111_132.0
        let mPerLon = 111_320.0 * cosLat

        var bestIdx = range.lowerBound
        var bestT = 0.0
        var bestSegLen = 0.0
        var bestPerpDist = Double.greatestFiniteMagnitude
        var bestScore = Double.greatestFiniteMagnitude

        for i in range {
            let a = polyline[i]
            let b = polyline[i + 1]
            let ax = (a.longitude - point.longitude) * mPerLon
            let ay = (a.latitude - point.latitude) * mPerLat
            let bx = (b.longitude - point.longitude) * mPerLon
            let by = (b.latitude - point.latitude) * mPerLat

            let vx = bx - ax, vy = by - ay
            let len2 = vx * vx + vy * vy
            let t = (len2 > 1e-6) ? max(0.0, min(1.0, -(ax * vx + ay * vy) / len2)) : 0.0
            let px = ax + t * vx, py = ay + t * vy
            let perpDist = hypot(px, py)
            let segLen = sqrt(len2)

            var headingPenalty = 0.0
            if let hdg = headingDegrees, len2 > 0.25 {
                let segBrg = bearingDegrees(from: a, to: b)
                let diff = angleDifferenceDegrees(hdg, segBrg)
                if diff > 95.0 {
                    // Strongly reject opposite-direction return legs right across a U-turn median
                    headingPenalty = 45.0 + (diff - 95.0) * 0.8
                } else if diff > 50.0 {
                    headingPenalty = (diff - 50.0) * 0.45
                }
            }

            let score = perpDist + headingPenalty
            if score < bestScore {
                bestScore = score
                bestPerpDist = perpDist
                bestIdx = i
                bestT = t
                bestSegLen = segLen
            }
        }
        return PolylineProjection(
            segmentIndex: bestIdx,
            segmentFraction: bestT,
            segmentLengthMeters: bestSegLen,
            perpendicularDistanceMeters: bestPerpDist
        )
    }

    nonisolated static func planarApproxDistanceMeters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let mPerLat = 111_132.0
        let mPerLon = 111_320.0 * cos(a.latitude * .pi / 180.0)
        let dx = (b.longitude - a.longitude) * mPerLon
        let dy = (b.latitude - a.latitude) * mPerLat
        return hypot(dx, dy)
    }

    nonisolated static func bearingDegrees(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return fmod(atan2(y, x) * 180 / .pi + 360, 360)
    }

    /// Counts same-side unsignalized turnable alleys strictly ahead of the vehicle and within `12.0...65.0m`
    /// before the target intersection (distant alleys > 65m upstream never stall P2).
    nonisolated public static func countInterveningUnsignalizedIntersections(
        candidates: [Int],
        currentSegIndex: Int,
        targetVertexIndex: Int,
        cumulativeRemainingMeters: [Double]
    ) -> Int {
        guard !cumulativeRemainingMeters.isEmpty else { return 0 }
        let maxIdx = cumulativeRemainingMeters.count - 1
        let targetVtx = min(max(0, targetVertexIndex), maxIdx)
        let targetCumRem = cumulativeRemainingMeters[targetVtx]
        var count = 0
        for uVtx in candidates where uVtx > currentSegIndex && uVtx < targetVertexIndex {
            let clamped = min(max(0, uVtx), maxIdx)
            let distBeforeTarget = max(0.0, cumulativeRemainingMeters[clamped] - targetCumRem)
            if distBeforeTarget >= 12.0 && distBeforeTarget <= 65.0 {
                count += 1
            }
        }
        return count
    }

    /// Only advance `currentStepIndex` on real GPS ticks or active simulation — never on 4 Hz DR predicted sub-ticks.
    nonisolated public static func shouldEvaluateStepAdvancement(
        isPredictedSubTick: Bool,
        isSimulating: Bool
    ) -> Bool {
        !isPredictedSubTick || isSimulating
    }

    /// Pure step-completion predicate with tightened turn-exit verification.
    /// Polyline indexing: `projectedSegmentIndex < stepVertexIndex` is the incoming leg (`stepVertexIndex - 1` is the
    /// last incoming segment), while `projectedSegmentIndex == stepVertexIndex` is already the first outgoing leg
    /// (`polyline[stepVertexIndex] -> polyline[stepVertexIndex + 1]`).
    nonisolated public static func shouldAdvanceCompletedStep(
        maneuver: SHManeuverKind,
        stepVertexIndex: Int,
        projectedSegmentIndex: Int,
        projectedSegmentFraction: Double,
        radialDistanceMeters: Double,
        currentSpeedKmh: Double,
        isSimulating: Bool,
        currentHeadingDegrees: Double,
        outgoingBearingDegrees: Double?
    ) -> Bool {
        if isTurningManeuver(maneuver) {
            let headingAligned = outgoingBearingDegrees.map {
                angleDifferenceDegrees(currentHeadingDegrees, $0) <= 35.0
            } ?? false
            let clearlyPastIntersection =
                (projectedSegmentIndex >= stepVertexIndex + 2 && radialDistanceMeters >= 12.0) ||
                (projectedSegmentIndex > stepVertexIndex && radialDistanceMeters >= 15.0) ||
                (projectedSegmentIndex == stepVertexIndex && projectedSegmentFraction > 0.05 && radialDistanceMeters >= 15.0)
            let isMoving = (currentSpeedKmh >= 5.0 || isSimulating)
            let isSharpOrUTurn = (maneuver == .uTurn || maneuver == .sharpLeft || maneuver == .sharpRight)
            let minAlignedExitMeters: Double = isSharpOrUTurn ? 10.0 : 6.0
            let onOutgoingLegPastCorner =
                (projectedSegmentIndex > stepVertexIndex && radialDistanceMeters >= minAlignedExitMeters) ||
                (projectedSegmentIndex == stepVertexIndex && projectedSegmentFraction > 0.0 && radialDistanceMeters >= minAlignedExitMeters)
            return clearlyPastIntersection || (isMoving && headingAligned && onOutgoingLegPastCorner)
        } else {
            let passedAlongPolyline = (projectedSegmentIndex > stepVertexIndex) ||
                                      (projectedSegmentIndex == stepVertexIndex && projectedSegmentFraction > 0.65)
            let allowRadialShortcut = (projectedSegmentIndex + 2 >= stepVertexIndex && radialDistanceMeters < 16.0)
            return passedAlongPolyline || allowRadialShortcut
        }
    }

    nonisolated static func isTurningManeuver(_ m: SHManeuverKind) -> Bool {
        switch m {
        case .slightRight, .turnRight, .sharpRight,
             .slightLeft, .turnLeft, .sharpLeft,
             .uTurn, .twoStageLeftTurn,
             .enterRamp, .enterRampLeft, .enterRoundabout:
            return true
        case .depart, .straight, .enterTunnel, .arrive:
            return false
        }
    }

    static func outgoingStepBearing(polyline: [CLLocationCoordinate2D], vertexIndex: Int) -> Double? {
        guard polyline.count >= 2, vertexIndex >= 0, vertexIndex + 1 < polyline.count else { return nil }
        let start = polyline[vertexIndex]
        var end = polyline[vertexIndex + 1]
        var idx = vertexIndex + 1
        while idx + 1 < polyline.count && planarApproxDistanceMeters(start, end) < 18.0 {
            idx += 1
            end = polyline[idx]
        }
        guard planarApproxDistanceMeters(start, end) >= 2.0 else { return nil }
        return bearingDegrees(from: start, to: end)
    }

    nonisolated private static func angleDifferenceDegrees(_ a: Double, _ b: Double) -> Double {
        let d = fmod(a - b + 540.0, 360.0) - 180.0
        return Swift.abs(d)
    }

    // MARK: - v3.4.1: Unified Start-Route Heading & Co-Located Speed Camera Deduplication (Pure, Unit-Testable)

    /// v3.4.1 Task 2: Resolves authoritative forward origin heading for both Route Preview and Start Navigation.
    /// Priority: moving GPS/Dev heading -> recent reliable travel heading -> valid orientation-corrected compass -> snapped road heading.
    nonisolated public static func resolveStartRouteHeading(
        speedKmh: Double,
        isDeveloperDebugMode: Bool = false,
        currentHeading: Double,
        lastReliableTravelHeadingDeg: Double?,
        hasValidCompassHeading: Bool,
        snappedRoadHeadingDeg: Double?
    ) -> Double? {
        if speedKmh >= 3.5 || isDeveloperDebugMode {
            return currentHeading
        }
        if let reliable = lastReliableTravelHeadingDeg {
            return reliable
        }
        if hasValidCompassHeading {
            return currentHeading
        }
        return snappedRoadHeadingDeg
    }

    /// v3.4.1 Task 3: Returns true if two enforcement alerts represent the same physical camera/installation
    /// (e.g. duplicate fast/slow lane markers within 35m distance diff and 45m spatial proximity).
    /// NEVER merges `.sectionStart` or `.sectionEnd` gates!
    nonisolated public static func areDuplicateSpeedCameras(
        _ a: SHSpeedCameraAlert,
        _ b: SHSpeedCameraAlert
    ) -> Bool {
        guard a.cameraType != .sectionStart,
              a.cameraType != .sectionEnd,
              b.cameraType != .sectionStart,
              b.cameraType != .sectionEnd else {
            return false
        }
        guard a.cameraType == b.cameraType,
              a.speedLimitKmh == b.speedLimitKmh else {
            return false
        }
        guard Swift.abs(a.distanceMeters - b.distanceMeters) <= 35.0 else {
            return false
        }
        return planarApproxDistanceMeters(a.coordinate, b.coordinate) <= 45.0
    }

    /// v3.4.1 Task 3: Deduplicates co-located enforcement alerts while preserving distance order.
    /// Prefers the nearer alert; when within 5m of each other, prefers richer `enforcementTagCount` or non-empty `enforcementLabel`.
    nonisolated public static func deduplicateApproachingCameras(
        _ cams: [SHSpeedCameraAlert]
    ) -> [SHSpeedCameraAlert] {
        var result: [SHSpeedCameraAlert] = []
        result.reserveCapacity(cams.count)
        for cam in cams {
            if let existingIdx = result.firstIndex(where: { areDuplicateSpeedCameras($0, cam) }) {
                let existing = result[existingIdx]
                let distDiff = Swift.abs(existing.distanceMeters - cam.distanceMeters)
                let preferCandidate: Bool
                if distDiff <= 5.0 {
                    if cam.enforcementTagCount != existing.enforcementTagCount {
                        preferCandidate = cam.enforcementTagCount > existing.enforcementTagCount
                    } else if cam.enforcementLabel.isEmpty != existing.enforcementLabel.isEmpty {
                        preferCandidate = !cam.enforcementLabel.isEmpty
                    } else {
                        preferCandidate = cam.distanceMeters < existing.distanceMeters
                    }
                } else {
                    preferCandidate = cam.distanceMeters < existing.distanceMeters
                }
                if preferCandidate {
                    result[existingIdx] = cam
                }
            } else {
                result.append(cam)
            }
        }
        return result
    }

    /// Voice-layer priority ranking for cross-type co-located intersection camera merging.
    nonisolated public static func cameraVoicePriorityRank(_ type: SHCameraType) -> Int {
        switch type {
        case .sectionStart:   return 5
        case .redLightSpeed:  return 4
        case .fixedSpeed:     return 3
        case .mobileSpeed:    return 3
        case .redLight:       return 2
        case .aiEnforcement:  return 1
        case .sectionEnd:     return 0
        }
    }

    /// Voice-layer forced cross-type merge for co-located non-section cameras at the same intersection (`<= 65m`).
    /// Never merges `.sectionStart` or `.sectionEnd` gates with point cameras.
    nonisolated public static func resolveVoiceCameraIntersectionGroup(
        anchor: SHSpeedCameraAlert,
        candidates: [SHSpeedCameraAlert],
        mergeRadiusMeters: Double = 65.0
    ) -> (representative: SHSpeedCameraAlert, memberIDs: [Int32]) {
        guard anchor.cameraType != .sectionStart && anchor.cameraType != .sectionEnd else {
            return (anchor, [anchor.id])
        }
        var members: [SHSpeedCameraAlert] = [anchor]
        var seenIDs: Set<Int32> = [anchor.id]
        for cam in candidates where !seenIDs.contains(cam.id) {
            guard cam.cameraType != .sectionStart && cam.cameraType != .sectionEnd else { continue }
            if planarApproxDistanceMeters(anchor.coordinate, cam.coordinate) <= mergeRadiusMeters ||
               areDuplicateSpeedCameras(anchor, cam) {
                seenIDs.insert(cam.id)
                members.append(cam)
            }
        }
        let winner = members.max { lhs, rhs in
            let lRank = cameraVoicePriorityRank(lhs.cameraType)
            let rRank = cameraVoicePriorityRank(rhs.cameraType)
            if lRank != rRank { return lRank < rRank }
            let distDiff = Swift.abs(lhs.distanceMeters - rhs.distanceMeters)
            if distDiff <= 5.0 {
                if lhs.enforcementTagCount != rhs.enforcementTagCount {
                    return lhs.enforcementTagCount < rhs.enforcementTagCount
                }
                if lhs.enforcementLabel.isEmpty != rhs.enforcementLabel.isEmpty {
                    return lhs.enforcementLabel.isEmpty
                }
            }
            return lhs.distanceMeters > rhs.distanceMeters
        } ?? anchor
        return (winner, members.map(\.id))
    }

    // MARK: - v3.3.1: Parallel Corridor & Stationary Red-Light Off-Route Policies (Pure, Unit-Testable)

    /// Strips Taiwan road section suffixes (一段..十段) and fast/slow lane suffixes while preserving
    /// expressway identity (e.g. `環河南路三段` -> `環河南路`, `環河快速道路` -> `環河快速道路`).
    nonisolated public static func normalizedCorridorRoadName(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        let laneSuffixes = ["機慢車道", "快慢車道", "平面車道", "混合車道", "快車道", "慢車道"]
        for suffix in laneSuffixes {
            if s.hasSuffix(suffix) {
                s.removeLast(suffix.count)
                s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let sectionSuffixes = [
            "十段", "一段", "二段", "三段", "四段", "五段", "六段", "七段", "八段", "九段",
            "1段", "2段", "3段", "4段", "5段", "6段", "7段", "8段", "9段"
        ]
        for suffix in sectionSuffixes {
            if s.hasSuffix(suffix) {
                s.removeLast(suffix.count)
                s = s.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return s
    }

    /// Blind Spot A (v3.3.1): Detects same-elevation parallel corridor divergence (e.g. surface frontage road
    /// `環河南路三段` frc=5 vs surface expressway `環河快速道路` frc=1 separated by only 12–15m, or fast vs slow lane).
    nonisolated public static func evaluateParallelCorridorDiverged(
        snapDistanceMeters: Double,
        snapIsRamp: Bool,
        snapIsTunnel: Bool,
        routeContainsSnapLink: Bool,
        snapRoadFRC: UInt8,
        snapRoadName: String,
        snapLaneLabel: String,
        curLegIsTunnel: Bool,
        curLegRoadFRC: UInt8,
        curLegRoadName: String,
        curLegEntersFastLane: Bool,
        curLegEntersSlowLane: Bool,
        effectiveOffRouteDist: Double,
        isNearIntersectionTurn: Bool,
        isNearRampTransition: Bool
    ) -> Bool {
        guard snapDistanceMeters <= 10.5,
              !snapIsRamp,
              !snapIsTunnel,
              !curLegIsTunnel,
              !routeContainsSnapLink else {
            return false
        }

        // 1. Road class tier divergence on same elevation (expressway/freeway frc <= 1 vs surface local road frc >= 2)
        if !isNearRampTransition && (snapRoadFRC <= 1) != (curLegRoadFRC <= 1) && effectiveOffRouteDist >= 8.0 {
            return true
        }

        // 2. Different normalized road name on parallel street (suppressed within 25m of normal turning intersections)
        let normSnap = normalizedCorridorRoadName(snapRoadName)
        let normLeg = normalizedCorridorRoadName(curLegRoadName)
        if !isNearIntersectionTurn &&
           !normSnap.isEmpty &&
           !normLeg.isEmpty &&
           normSnap != normLeg &&
           effectiveOffRouteDist >= 10.5 {
            return true
        }

        // 3. Explicit fast-lane vs slow-lane physical carriageway separation
        if !isNearIntersectionTurn && effectiveOffRouteDist >= 10.5 {
            let legIsFast = curLegEntersFastLane || curLegRoadName.contains("快車道")
            let legIsSlow = curLegEntersSlowLane || curLegRoadName.contains("慢車道")
            if (snapLaneLabel == "慢車道" && legIsFast) || (snapLaneLabel == "快車道" && legIsSlow) {
                return true
            }
        }

        return false
    }

    /// Blind Spot B (v3.3.1): Allows a clean off-route reroute while stopped at a red light (`<= 6 km/h`)
    /// ONLY when GPS is trustworthy, tightly snapped (`<= 10m`) onto an off-route link with a different
    /// normalized road name, and clearly separated (`>= 18m`) from the active route polyline.
    nonisolated public static func evaluateStationaryClearlyOffRoute(
        speedKmh: Double,
        gpsTrustworthyForReroute: Bool,
        effectiveOffRouteDist: Double,
        snapDistanceMeters: Double,
        routeContainsSnapLink: Bool,
        snapRoadName: String,
        curLegRoadName: String
    ) -> Bool {
        guard speedKmh <= 6.0,
              gpsTrustworthyForReroute,
              effectiveOffRouteDist >= 18.0,
              snapDistanceMeters <= 10.0,
              !routeContainsSnapLink else {
            return false
        }
        let normSnap = normalizedCorridorRoadName(snapRoadName)
        let normLeg = normalizedCorridorRoadName(curLegRoadName)
        return !normSnap.isEmpty && !normLeg.isEmpty && normSnap != normLeg
    }

    /// v3.4.4 Sustained Same-Name Parallel Carriageway Off-Route Candidate Guard (5-layer physical filter):
    /// Catches physically separated parallel carriageways sharing the same road name (e.g. 中和環河東路五段
    /// `L1238213` vs `L554971`, ~10.3m apart) even when stuck near a missed intersection turn,
    /// while rejecting poor GPS accuracy, ambiguous mid-lane drift, ramps, tunnels, wrong-way snaps, and slow creeps.
    nonisolated public static func isSustainedParallelOffRouteCandidate(
        speedKmh: Double,
        horizontalAccuracyMeters: Double,
        snapDistanceMeters: Double,
        snapIsRamp: Bool,
        snapIsTunnel: Bool,
        snapIsWrongWay: Bool,
        curLegIsTunnel: Bool,
        routeContainsSnapLink: Bool,
        effectiveOffRouteDist: Double,
        rawGPSOffRouteDist: Double
    ) -> Bool {
        guard speedKmh >= 8.0 else { return false }
        guard horizontalAccuracyMeters >= 0.0 && horizontalAccuracyMeters <= 20.0 else { return false }
        guard !routeContainsSnapLink && snapDistanceMeters <= 7.5 else { return false }
        guard !snapIsRamp && !snapIsTunnel && !snapIsWrongWay && !curLegIsTunnel else { return false }
        guard effectiveOffRouteDist >= 8.0 && rawGPSOffRouteDist >= snapDistanceMeters + 4.0 else { return false }
        return true
    }

    /// v3.4.4 Sustained Same-Name Parallel Off-Route Trigger Threshold:
    /// Requires both >= 4 consecutive 1Hz real GPS fixes AND >= 35m cumulative travel distance
    /// so brief multipath spikes or short turn-pocket merges never cause false reroutes.
    nonisolated public static func shouldTriggerSustainedParallelOffRoute(
        consecutiveSamples: Int,
        accumulatedTravelMeters: Double
    ) -> Bool {
        consecutiveSamples >= 4 && accumulatedTravelMeters >= 35.0
    }
}
