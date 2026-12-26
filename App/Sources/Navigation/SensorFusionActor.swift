import Foundation
import CoreLocation
import Synchronization
#if canImport(CoreMotion)
import CoreMotion
#endif
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

public struct SHFusedTelemetrySample: Sendable {
    public let timestamp: TimeInterval
    public let coordinate: CLLocationCoordinate2D
    public let altitudeMeters: Double
    public let relativeClimb8sMeters: Double
    public let deltaPitchDegrees: Double
    public let speedKmh: Double
    public let headingDegrees: Double
    public let hasReliableMovementHeading: Bool
    public let isDeadReckoningInTunnel: Bool
    public let inferredLayerLock: SHRoadLayerLock
    /// Bug #131 (v1.0.60): True for 4 Hz intra-second surface forward-prediction ticks between 1 Hz GNSS fixes.
    public let isPredictedSubTick: Bool
    /// 3D Barometric/IMU vertical hint for HMM map-matching: `-1` = underpass/tunnel descent, `0` = neutral, `+1` = elevated climb.
    public let verticalLayerHint: Int8
    /// Live GNSS horizontal accuracy in meters (drives adaptive sigma_z emission weight in C++ map-matcher).
    public let horizontalAccuracyMeters: Double

    public init(
        timestamp: TimeInterval,
        coordinate: CLLocationCoordinate2D,
        altitudeMeters: Double,
        relativeClimb8sMeters: Double,
        deltaPitchDegrees: Double,
        speedKmh: Double,
        headingDegrees: Double,
        hasReliableMovementHeading: Bool,
        isDeadReckoningInTunnel: Bool,
        inferredLayerLock: SHRoadLayerLock,
        isPredictedSubTick: Bool = false,
        verticalLayerHint: Int8 = 0,
        horizontalAccuracyMeters: Double = 10.0
    ) {
        self.timestamp = timestamp
        self.coordinate = coordinate
        self.altitudeMeters = altitudeMeters
        self.relativeClimb8sMeters = relativeClimb8sMeters
        self.deltaPitchDegrees = deltaPitchDegrees
        self.speedKmh = speedKmh
        self.headingDegrees = headingDegrees
        self.hasReliableMovementHeading = hasReliableMovementHeading
        self.isDeadReckoningInTunnel = isDeadReckoningInTunnel
        self.inferredLayerLock = inferredLayerLock
        self.isPredictedSubTick = isPredictedSubTick
        self.verticalLayerHint = verticalLayerHint
        self.horizontalAccuracyMeters = horizontalAccuracyMeters
    }
}

/// Testable sensor fusion interface (`ARCH-01` Seam) so `NavSessionController` & `#Preview`s can run without hardware GPS/IMU.
@MainActor
public protocol SHTelemetryProviding: AnyObject {
    var onTelemetryUpdate: ((SHFusedTelemetrySample) -> Void)? { get set }
    /// High-frequency (~12–15 Hz) lightweight compass heading callback while stationary/low-speed (< 4.5 km/h)
    /// so puck & camera orientation track phone rotation immediately without waiting for 1 Hz GPS or C++ map-matching.
    var onCompassHeadingUpdate: ((Double) -> Void)? { get set }
    var hasValidCompassHeading: Bool { get }
    var currentRoadIsTunnel: Bool { get set }
    var tunnelReferenceHeadingDeg: Double? { get set }

    func syncHeadingOrientation()
    func startBrowseLocation()
    func start()
    func stop()
    func setPerformanceSettings(_ settings: SHPerformanceSettings)
    func toggleElevatedSurfaceManualLock(currentlyElevated: Bool) -> SHRoadLayerLock
    func setManualLayerLock(_ lock: SHRoadLayerLock)
    func notifyParallelOverlapState(_ hasParallelOverlap: Bool)
    func clearManualLayerLock()
    /// Bug #140 (v1.0.65): Clears any stale elevated barometer latch & climb window when confirmed on surface roads.
    func clearElevatedBarometerLatch()
    /// Clears underpass/tunnel barometer latch once cleanly exited via a forward-connected surface link with open-sky GPS.
    func clearUnderpassBarometerLatch()
}

/// Deterministic preview/unit-test telemetry mock (`#Preview` safe).
@MainActor
public final class SHPreviewTelemetryService: SHTelemetryProviding {
    public var onTelemetryUpdate: ((SHFusedTelemetrySample) -> Void)?
    public var onCompassHeadingUpdate: ((Double) -> Void)?
    public var hasValidCompassHeading: Bool { false }
    public var currentRoadIsTunnel: Bool = false
    public var tunnelReferenceHeadingDeg: Double?
    private var layerOverride: SHRoadLayerLock = .automatic

    public init() {}
    public func syncHeadingOrientation() {}
    public func startBrowseLocation() {}
    public func start() {}
    public func stop() {}
    public func setPerformanceSettings(_ settings: SHPerformanceSettings) {}

    public func toggleElevatedSurfaceManualLock(currentlyElevated: Bool) -> SHRoadLayerLock {
        layerOverride = currentlyElevated ? .surfaceOnly : .elevatedOnly
        return layerOverride
    }

    public func setManualLayerLock(_ lock: SHRoadLayerLock) {
        layerOverride = lock
    }

    public func notifyParallelOverlapState(_ hasParallelOverlap: Bool) {}
    public func clearManualLayerLock() { layerOverride = .automatic }
    public func clearElevatedBarometerLatch() {}
    public func clearUnderpassBarometerLatch() {}
}

/// Fuses GPS (`CLLocationManager`), Compass (`CLHeading`), Barometer (`CMAltimeter`), and 6-axis IMU (`CMDeviceMotion`).
/// Stage 4 + Stage 5 Hardening:
/// - DEF-05 Fix: Filters low-speed `< 1.5 m/s` GPS Doppler course noise & blends compass heading when stopped at lights!
/// - DEF-07 Fix: Auto-zeros handlebar mount pitch angle via low-pass filter (`deltaPitch`), computes orientation-invariant
///   world vertical yaw rate via gravity projection (`dot(rotationRate, gravity)`), and auto-releases manual layer lock!
/// - CONC-01 Fix: Strict Swift 6 `nonisolated` ObjC delegate bridging + `MainActor.assumeIsolated` main-queue CoreMotion handlers!
@MainActor
public final class SensorFusionService: NSObject, CLLocationManagerDelegate, SHTelemetryProviding {
    public var onTelemetryUpdate: ((SHFusedTelemetrySample) -> Void)?
    public var onCompassHeadingUpdate: ((Double) -> Void)?

    private let locationManager = CLLocationManager()
    #if canImport(CoreMotion)
    private let altimeter = CMAltimeter()
    private let motionManager = CMMotionManager()
    #endif

    // v1.0.21 Thermal Fix: Lock-free off-main IMU/Barometer state updated directly on `motionQueue`
    // (eliminates 5-10Hz `@MainActor Task` allocations!) and read once per GPS/EKF tick.
    private struct MotionSnapshot: Sendable {
        var altitudeWindow: [(TimeInterval, Double)] = []
        var latestRelAltitude: Double = 0.0
        var latestRelAltitudeTs: TimeInterval = 0.0
        var consecutiveAltitudeSpikeCount: Int = 0
        var baselineMountPitchDeg: Double?
        var latestDeltaPitchDeg: Double = 0.0
        var latestWorldYawRateDegPerSec: Double = 0.0
        var gyroYawBiasDegPerSec: Double = 0.0
        var latestHorizontalAccelMps2: Double = 0.0
        var isVehicleStationary: Bool = true

        /// 12-second barometric altitude delta (captures both quick 4s urban underpass dives and gradual 12s viaduct ramps).
        var climbDelta12s: Double {
            guard let oldest = altitudeWindow.first else { return 0.0 }
            return latestRelAltitude - oldest.1
        }
    }
    private final class LockedMotionState: Sendable {
        let mutex = Mutex(MotionSnapshot())
    }
    private let motionState = LockedMotionState()
    private var latestCompassHeadingDeg: Double?
    private var hasInitializedHeading: Bool = false
    private var snapNextCompassSample: Bool = false
    private var lastCompassEmitTimestamp: TimeInterval = 0
    private var lastOrientationSyncTimestamp: TimeInterval = 0
    private var lastEmittedCompassHeadingDeg: Double = .nan
    private var isCompassActive: Bool = false
    private var isObservingOrientationChanges: Bool = false
    private var orientationSyncTask: Task<Void, Never>?

    public var hasValidCompassHeading: Bool {
        latestCompassHeadingDeg != nil
    }

    // HMM 3-state vertical layer state (`-1` underpass/tunnel, `0` surface, `+1` elevated) + auto-releasing manual override
    public var manualLayerOverride: SHRoadLayerLock = .automatic
    private var lastParallelOverlapTimestamp: TimeInterval = 0
    private var hmmLockedOnElevated: Bool = false
    private var hmmLockedOnUnderpass: Bool = false

    // Extended Kalman Filter (EKF) state for Tunnel/Underpass Dead Reckoning, Multipath Innovation Gating & 4 Hz Surface Prediction
    private var lastValidAltitudeMeters: Double = 0.0
    private var lastHorizontalAccuracyMeters: Double = 10.0
    private var consecutiveTunnelMultipathOutliers: Int = 0
    private var lastGPSTimestamp: TimeInterval = 0
    private var lastSurfaceEmitTimestamp: TimeInterval = 0
    private var lastTunnelStepTimestamp: TimeInterval = 0
    private var lastCourseWasReliable: Bool = false
    private var ekfLat: Double = 25.033964
    private var ekfLon: Double = 121.564468
    private var ekfSpeedMps: Double = 0.0
    private var ekfHeadingDeg: Double = 0.0
    private var tunnelEntrySpeedMps: Double?
    private var deadReckoningTask: Task<Void, Never>?
    public var currentRoadIsTunnel: Bool = false
    public var tunnelReferenceHeadingDeg: Double?

    private var isLocationConfigured: Bool = false
    private var imuUpdateIntervalSeconds: TimeInterval = SHImuSamplingRate.hz5.intervalSeconds
    private var thermalThrottleImuEnabled: Bool = true
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.shiori.coremotion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()

    public override init() {
        super.init()
        // Defer touching CLLocationManager hardware & background flags until the user actually starts Cruise / Navigation!
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    #if canImport(UIKit)
    /// v3.4.1 Task 1: Maps UIKit interface orientation (with `UIDeviceOrientation` fallback) to CoreLocation's
    /// `CLDeviceOrientation`. Note Apple's opposite landscape polarity:
    /// - `UIInterfaceOrientation.landscapeRight` (earpiece/Dynamic Island on LEFT, home bar on RIGHT)
    ///   corresponds to `UIDeviceOrientation.landscapeLeft` -> `CLDeviceOrientation.landscapeLeft`.
    /// - `UIInterfaceOrientation.landscapeLeft` (earpiece/Dynamic Island on RIGHT)
    ///   corresponds to `UIDeviceOrientation.landscapeRight` -> `CLDeviceOrientation.landscapeRight`.
    nonisolated public static func clDeviceOrientation(
        for interfaceOrientation: UIInterfaceOrientation,
        fallbackDeviceOrientation: UIDeviceOrientation
    ) -> CLDeviceOrientation {
        switch interfaceOrientation {
        case .portrait:
            return .portrait
        case .portraitUpsideDown:
            return .portraitUpsideDown
        case .landscapeRight:
            return .landscapeLeft
        case .landscapeLeft:
            return .landscapeRight
        case .unknown:
            switch fallbackDeviceOrientation {
            case .landscapeLeft:
                return .landscapeLeft
            case .landscapeRight:
                return .landscapeRight
            case .portraitUpsideDown:
                return .portraitUpsideDown
            default:
                return .portrait
            }
        @unknown default:
            return .portrait
        }
    }
    #endif

    /// v3.4.1 Task 1: Synchronizes `locationManager.headingOrientation` with the active foreground `UIWindowScene`
    /// orientation so rotating the phone to landscape NEVER introduces a 90° compass/puck heading offset!
    public func syncHeadingOrientation() {
        lastOrientationSyncTimestamp = Date().timeIntervalSince1970
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let interfaceOrientation: UIInterfaceOrientation = {
            if let active = scenes.first(where: { $0.activationState == .foregroundActive }) {
                return active.interfaceOrientation
            }
            if let inactive = scenes.first(where: { $0.activationState == .foregroundInactive }) {
                return inactive.interfaceOrientation
            }
            return scenes.first?.interfaceOrientation ?? .unknown
        }()
        let desired = Self.clDeviceOrientation(
            for: interfaceOrientation,
            fallbackDeviceOrientation: UIDevice.current.orientation
        )
        if locationManager.headingOrientation != desired {
            locationManager.headingOrientation = desired
            snapNextCompassSample = true
        }
        #else
        if locationManager.headingOrientation != .portrait {
            locationManager.headingOrientation = .portrait
            snapNextCompassSample = true
        }
        #endif
    }

    private func installOrientationObserversIfNeeded() {
        guard !isObservingOrientationChanges else { return }
        isObservingOrientationChanges = true
        #if canImport(UIKit)
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        let nc = NotificationCenter.default
        nc.addObserver(
            self,
            selector: #selector(handleOrientationOrSceneNotification(_:)),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleOrientationOrSceneNotification(_:)),
            name: UIScene.didActivateNotification,
            object: nil
        )
        #endif
    }

    @objc nonisolated private func handleOrientationOrSceneNotification(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.syncHeadingOrientation()
            // iOS often fires `UIDevice.orientationDidChangeNotification` 50–150ms before
            // `UIWindowScene.interfaceOrientation` commits; re-sync once after 250ms!
            self.orientationSyncTask?.cancel()
            self.orientationSyncTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.syncHeadingOrientation()
            }
        }
    }

    /// Foreground-only GPS & compass tracking for Browse mode so the map immediately centers on the user's real position
    /// with responsive 1Hz speed updates (Bug #12 fix: kCLDistanceFilterNone so stopping drops speed to 0 immediately!).
    public func startBrowseLocation() {
        installOrientationObserversIfNeeded()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.headingFilter = 3.0
        syncHeadingOrientation()
        locationManager.activityType = .automotiveNavigation
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        locationManager.startUpdatingLocation()
        setCompassRunning(true)
        ensureWatchdogLoopRunning()
    }

    private func setCompassRunning(_ shouldRun: Bool) {
        guard shouldRun != isCompassActive else { return }
        isCompassActive = shouldRun
        if shouldRun {
            installOrientationObserversIfNeeded()
            locationManager.headingFilter = 3.0
            syncHeadingOrientation()
            locationManager.startUpdatingHeading()
        } else {
            locationManager.stopUpdatingHeading()
        }
    }

    private func configureLocationManagerIfNeeded() {
        installOrientationObserversIfNeeded()
        if !isLocationConfigured {
            isLocationConfigured = true
            locationManager.delegate = self
            locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            locationManager.distanceFilter = kCLDistanceFilterNone
            locationManager.headingFilter = 2.0
            syncHeadingOrientation()
            locationManager.activityType = .automotiveNavigation
            locationManager.pausesLocationUpdatesAutomatically = false
        } else {
            syncHeadingOrientation()
        }

        // Bug #14 Fix: Only enable background location updates when authorized AND Info.plist includes "location".
        let bgModes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        let status = locationManager.authorizationStatus
        if bgModes.contains("location") && (status == .authorizedAlways || status == .authorizedWhenInUse) {
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = true
        }
    }

    public func start() {
        configureLocationManagerIfNeeded()
        motionState.mutex.withLock { $0.baselineMountPitchDeg = nil }
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone

        // Bug #14 Fix: Request authorization progressively instead of firing two permission dialogs simultaneously.
        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            locationManager.requestAlwaysAuthorization()
        default:
            break
        }
        locationManager.startUpdatingLocation()
        setCompassRunning(ekfSpeedMps < 2.0)

        #if canImport(CoreMotion)
        startCoreMotionSensorsSafely()
        #endif

        ensureWatchdogLoopRunning()
    }

    #if canImport(CoreMotion)
    /// Bug #14 + v1.0.21 Thermal Fix: Process barometer & IMU completely off-main inside `motionQueue` via `Mutex`
    /// so Swift 6 NEVER hops to `@MainActor` 5–10 times per second!
    private func startCoreMotionSensorsSafely() {
        altimeter.stopRelativeAltitudeUpdates()
        motionManager.stopDeviceMotionUpdates()

        let altAuth = CMAltimeter.authorizationStatus()
        if CMAltimeter.isRelativeAltitudeAvailable() && altAuth != .denied && altAuth != .restricted {
            let queue = motionQueue
            let stateBox = motionState
            Self.attachAltimeter(altimeter, queue: queue) { rel, ts in
                stateBox.mutex.withLock { st in
                    // Reject 1-2 single-sample cabin pressure spikes (door slam / AC gust: > 3.5 m/s vertical rate),
                    // WITHOUT resetting `latestRelAltitudeTs` — and re-baseline cleanly if >= 3 consecutive samples
                    // confirm a genuine new pressure level (prevents permanent barometer lockup!).
                    if st.latestRelAltitudeTs > 0 {
                        let dtAlt = max(0.08, ts - st.latestRelAltitudeTs)
                        let rateMps = Swift.abs(rel - st.latestRelAltitude) / dtAlt
                        if rateMps > 3.5 {
                            st.consecutiveAltitudeSpikeCount += 1
                            if st.consecutiveAltitudeSpikeCount < 3 {
                                return
                            }
                            // Confirmed new pressure baseline (e.g. garage exit or pause/resume jump)
                            st.altitudeWindow.removeAll(keepingCapacity: true)
                        }
                    }
                    st.consecutiveAltitudeSpikeCount = 0
                    st.latestRelAltitude = rel
                    st.latestRelAltitudeTs = ts
                    st.altitudeWindow.append((ts, rel))
                    st.altitudeWindow.removeAll { ts - $0.0 > 12.0 }
                }
            }
        }

        if motionManager.isDeviceMotionAvailable {
            let thermal = ProcessInfo.processInfo.thermalState
            let effectiveInterval = (thermalThrottleImuEnabled && (thermal == .serious || thermal == .critical))
                ? max(0.5, imuUpdateIntervalSeconds)
                : imuUpdateIntervalSeconds
            motionManager.deviceMotionUpdateInterval = effectiveInterval
            let queue = motionQueue
            let stateBox = motionState
            Self.attachDeviceMotion(motionManager, queue: queue) { rawPitch, yawRate, signedAccel in
                stateBox.mutex.withLock { st in
                    // Auto-zero static MEMS gyroscope yaw bias while vehicle is stationary (prevents tunnel heading drift)
                    if st.isVehicleStationary && Swift.abs(yawRate) < 1.5 {
                        st.gyroYawBiasDegPerSec = st.gyroYawBiasDegPerSec * 0.98 + yawRate * 0.02
                    }
                    let debiasedYaw = yawRate - st.gyroYawBiasDegPerSec

                    if let base = st.baselineMountPitchDeg {
                        if Swift.abs(st.climbDelta12s) < 0.8 {
                            st.baselineMountPitchDeg = base * 0.997 + rawPitch * 0.003
                        }
                    } else {
                        st.baselineMountPitchDeg = rawPitch
                    }
                    st.latestDeltaPitchDeg = rawPitch - (st.baselineMountPitchDeg ?? rawPitch)
                    st.latestWorldYawRateDegPerSec = debiasedYaw
                    st.latestHorizontalAccelMps2 = signedAccel
                }
            }
        }
    }

    nonisolated private static func attachAltimeter(
        _ altimeter: CMAltimeter,
        queue: OperationQueue,
        handler: @escaping @Sendable (Double, TimeInterval) -> Void
    ) {
        altimeter.startRelativeAltitudeUpdates(to: queue) { data, error in
            guard error == nil, let rel = data?.relativeAltitude.doubleValue else { return }
            handler(rel, Date().timeIntervalSince1970)
        }
    }

    nonisolated private static func attachDeviceMotion(
        _ motionManager: CMMotionManager,
        queue: OperationQueue,
        handler: @escaping @Sendable (Double, Double, Double) -> Void
    ) {
        motionManager.startDeviceMotionUpdates(to: queue) { motion, error in
            guard error == nil, let m = motion else { return }
            let rawPitch = m.attitude.pitch * (180.0 / .pi)
            let gx = m.gravity.x, gy = m.gravity.y, gz = m.gravity.z
            let ox = m.rotationRate.x, oy = m.rotationRate.y, oz = m.rotationRate.z
            let yawRateDegPerSec = (ox * gx + oy * gy + oz * gz) * (180.0 / .pi)

            let ax = m.userAcceleration.x, ay = m.userAcceleration.y, az = m.userAcceleration.z
            let vertAcc = ax * gx + ay * gy + az * gz
            let hx = ax - vertAcc * gx, hy = ay - vertAcc * gy, hz = az - vertAcc * gz
            let horizMag = sqrt(hx * hx + hy * hy + hz * hz) * 9.80665
            // Bug #40 Fix: Dead-band small cradle/engine vibrations (< 0.85 m/s^2) and use symmetric forward-axis sign
            // so positive vibration magnitude never biases tunnel dead-reckoning upward to 100+ km/h!
            let effectiveMag = horizMag > 0.85 ? (horizMag - 0.85) : 0.0
            let signedHorizAccel = min(effectiveMag, 1.8) * (ay < 0 ? 1.0 : -1.0)
            handler(rawPitch, yawRateDegPerSec, signedHorizAccel)
        }
    }
    #endif

    private func ensureWatchdogLoopRunning() {
        guard deadReckoningTask == nil else { return }
        deadReckoningTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // Bug #131 (v1.0.60): 4 Hz (250ms) watchdog drives smooth intra-second surface prediction
                // while moving and timely voice trigger evaluation without 1-second GNSS quantization lag!
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { break }
                self?.stepDeadReckoningAndSpeedDecay()
            }
        }
    }

    public func stop() {
        locationManager.stopUpdatingLocation()
        setCompassRunning(false)
        #if canImport(CoreMotion)
        altimeter.stopRelativeAltitudeUpdates()
        motionManager.stopDeviceMotionUpdates()
        #endif
        deadReckoningTask?.cancel()
        deadReckoningTask = nil
        orientationSyncTask?.cancel()
        orientationSyncTask = nil
    }

    public func setPerformanceSettings(_ settings: SHPerformanceSettings) {
        imuUpdateIntervalSeconds = settings.imuSamplingRate.intervalSeconds
        thermalThrottleImuEnabled = settings.enableThermalFrameRateThrottle
        #if canImport(CoreMotion)
        if motionManager.isDeviceMotionActive {
            let thermal = ProcessInfo.processInfo.thermalState
            let effectiveInterval = (thermalThrottleImuEnabled && (thermal == .serious || thermal == .critical))
                ? max(0.5, imuUpdateIntervalSeconds)
                : imuUpdateIntervalSeconds
            motionManager.deviceMotionUpdateInterval = effectiveInterval
        }
        #endif
    }

    public func toggleElevatedSurfaceManualLock(currentlyElevated: Bool) -> SHRoadLayerLock {
        let next: SHRoadLayerLock = currentlyElevated ? .surfaceOnly : .elevatedOnly
        setManualLayerLock(next)
        return next
    }

    public func setManualLayerLock(_ lock: SHRoadLayerLock) {
        manualLayerOverride = lock
        lastParallelOverlapTimestamp = Date().timeIntervalSince1970
        if lock == .elevatedOnly {
            hmmLockedOnElevated = true
            hmmLockedOnUnderpass = false
            currentRoadIsTunnel = false
            tunnelReferenceHeadingDeg = nil
        } else {
            // Bug #140 (v1.0.65) + v3.1.21: Explicitly switching to .automatic ("智慧自動判別") OR any surface/lane mode
            // MUST clear any stale elevated/underpass barometer latch, tunnel flag & climb history so the next tick won't yank back!
            hmmLockedOnElevated = false
            hmmLockedOnUnderpass = false
            currentRoadIsTunnel = false
            tunnelReferenceHeadingDeg = nil
            consecutiveTunnelMultipathOutliers = 0
            motionState.mutex.withLock { $0.altitudeWindow.removeAll() }
        }
    }

    /// Auto-releases elevated/surface override 10 seconds after leaving the parallel viaduct zone (DEF-07),
    /// while preserving explicit Fast/Slow lane locks along divided surface boulevards!
    public func notifyParallelOverlapState(_ hasParallelOverlap: Bool) {
        let now = Date().timeIntervalSince1970
        if hasParallelOverlap {
            lastParallelOverlapTimestamp = now
        } else if (manualLayerOverride == .elevatedOnly || manualLayerOverride == .surfaceOnly) &&
                  lastParallelOverlapTimestamp > 0 && (now - lastParallelOverlapTimestamp) > 10.0 {
            manualLayerOverride = .automatic
        }
    }

    public func clearManualLayerLock() {
        manualLayerOverride = .automatic
        hmmLockedOnElevated = false
        hmmLockedOnUnderpass = false
        motionState.mutex.withLock { $0.altitudeWindow.removeAll() }
    }

    public func clearElevatedBarometerLatch() {
        hmmLockedOnElevated = false
        motionState.mutex.withLock { $0.altitudeWindow.removeAll() }
    }

    public func clearUnderpassBarometerLatch() {
        hmmLockedOnUnderpass = false
        consecutiveTunnelMultipathOutliers = 0
        motionState.mutex.withLock { $0.altitudeWindow.removeAll() }
    }

    private func currentMotionMetrics() -> (climbDelta12s: Double, deltaPitch: Double, yawRate: Double, horizAccel: Double) {
        motionState.mutex.withLock { st in
            (st.climbDelta12s, st.latestDeltaPitchDeg, st.latestWorldYawRateDegPerSec, st.latestHorizontalAccelMps2)
        }
    }

    /// 3-state mount-independent vertical layer HMM (`-1` underpass/tunnel, `0` neutral/surface, `+1` elevated).
    /// Uses orientation-invariant barometer relative altitude (`CMAltimeter`) for sign + `abs(deltaPitch)` for ramp confirmation
    /// so upright windshield/handlebar phone mounts never invert climb vs descent detection!
    func inferVerticalLayerHint(climbDelta12s dh: Double, deltaPitch: Double, isMoving: Bool = true) -> Int8 {
        if manualLayerOverride == .elevatedOnly { return 1 }
        if manualLayerOverride == .surfaceOnly || manualLayerOverride == .fastLaneOnly || manualLayerOverride == .slowLaneOnly {
            return 0
        }

        let pitchTiltMag = Swift.abs(deltaPitch)
        let now = Date().timeIntervalSince1970
        let gpsSilenceSec = lastGPSTimestamp > 0 ? (now - lastGPSTimestamp) : 0.0
        let hasCrispOpenSkyGPS = lastGPSTimestamp > 0 && gpsSilenceSec < 1.2 && lastHorizontalAccuracyMeters <= 10.0
        if currentRoadIsTunnel {
            // Only latch underpass barometer state when genuinely underground (descended, degraded GPS, or GPS silence),
            // NEVER create a circular deadlock when a surface vehicle briefly touches an adjacent underpass link in open sky!
            if dh <= -1.5 || !hasCrispOpenSkyGPS {
                hmmLockedOnUnderpass = true
            } else if dh > -1.0 {
                hmmLockedOnUnderpass = false
            }
            hmmLockedOnElevated = false
        } else if hmmLockedOnUnderpass && hasCrispOpenSkyGPS && dh > -1.2 {
            hmmLockedOnUnderpass = false
        }

        if isMoving {
            let wasUnderpass = hmmLockedOnUnderpass
            let wasElevated = hmmLockedOnElevated

            // 1. Entering/exiting underpass/tunnel (typical Taiwan underpass depth 4.5–6.5m; triggers cleanly at portal descent)
            if !wasElevated && !wasUnderpass && (dh <= -2.2 || (dh <= -1.5 && pitchTiltMag >= 1.5)) {
                hmmLockedOnUnderpass = true
            } else if wasUnderpass && (dh >= 1.8 || (dh >= 1.2 && pitchTiltMag >= 1.5)) {
                // Climbing back up out of underpass portal -> return cleanly to surface (0), never jump straight to elevated (+1)
                hmmLockedOnUnderpass = false
            }

            // 2. Entering/exiting elevated viaduct/overpass
            // Only latch elevated barometer state while actually inside/entering a parallel viaduct corridor
            // (prevents false elevated lock when climbing normal mountain/uphill roads like Yangmingshan or Linkou!).
            let inRecentParallelCorridor = (lastParallelOverlapTimestamp > 0) && ((now - lastParallelOverlapTimestamp) <= 15.0)
            if !wasUnderpass && !wasElevated && inRecentParallelCorridor && (dh >= 4.2 || (dh >= 3.0 && pitchTiltMag >= 2.0)) {
                hmmLockedOnElevated = true
            } else if wasElevated && (dh <= -2.5 || (dh <= -1.8 && pitchTiltMag >= 1.5)) {
                // Descending exit ramp -> return cleanly to surface (0), never jump straight to underpass (-1)
                hmmLockedOnElevated = false
            } else if wasElevated && !inRecentParallelCorridor && hasCrispOpenSkyGPS && dh <= 0.5 {
                hmmLockedOnElevated = false
            }
        }

        if hmmLockedOnUnderpass { return -1 }
        if hmmLockedOnElevated { return 1 }
        return 0
    }

    func inferEffectiveLayerLock(climbDelta8s dh: Double, deltaPitch: Double) -> SHRoadLayerLock {
        if manualLayerOverride != .automatic {
            return manualLayerOverride
        }
        let hint = inferVerticalLayerHint(climbDelta12s: dh, deltaPitch: deltaPitch, isMoving: true)
        return (hint > 0) ? .elevatedOnly : .automatic
    }

    // MARK: - Strict Swift 6 `nonisolated` CLLocationManagerDelegate Bridging (`CONC-01` Fix)

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let accuracy = newHeading.headingAccuracy
        let resolvedHeading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        // Allow up to 65 deg indoor/in-car magnetic interference tolerance (weighted smoothly by accuracy)
        guard accuracy >= 0 && accuracy <= 65.0 else { return }

        Task { @MainActor [weak self] in
            self?.ingestCompassHeading(resolvedHeading, accuracy: accuracy)
        }
    }

    private func ingestCompassHeading(_ resolvedHeading: Double, accuracy: Double) {
        latestCompassHeadingDeg = resolvedHeading
        guard !currentRoadIsTunnel, ekfSpeedMps < 1.5 else { return }

        let now = Date().timeIntervalSince1970
        if (now - lastOrientationSyncTimestamp) >= 1.0 {
            syncHeadingOrientation()
        }
        let snappedNow: Bool
        if !hasInitializedHeading || snapNextCompassSample {
            hasInitializedHeading = true
            snapNextCompassSample = false
            ekfHeadingDeg = resolvedHeading
            snappedNow = true
        } else {
            snappedNow = false
            // Velocity-adaptive shortest-angle low-pass filter:
            // absorbs handheld tremor on small angle jitter (< 8°) while still tracking deliberate turns smoothly.
            var diff = fmod(resolvedHeading - ekfHeadingDeg + 540.0, 360.0) - 180.0
            if diff < -180.0 { diff += 360.0 }
            let absDiff = Swift.abs(diff)
            let turnFactor = min(1.0, max(0.0, (absDiff - 8.0) / 28.0))
            let baseAlpha = 0.14 + 0.18 * turnFactor // 0.14 for subtle jitter -> 0.32 for deliberate turns
            let accScale = (accuracy <= 25.0) ? 1.0 : 0.65
            let alpha = baseAlpha * accScale
            ekfHeadingDeg = fmod(ekfHeadingDeg + diff * alpha + 360.0, 360.0)
        }

        let deltaSinceEmit: Double = {
            if lastEmittedCompassHeadingDeg.isNaN { return 180.0 }
            var d = fmod(ekfHeadingDeg - lastEmittedCompassHeadingDeg + 540.0, 360.0) - 180.0
            if d < -180.0 { d += 360.0 }
            return Swift.abs(d)
        }()
        if snappedNow || ((now - lastCompassEmitTimestamp) >= 0.085 && deltaSinceEmit >= 1.8) {
            lastCompassEmitTimestamp = now
            lastEmittedCompassHeadingDeg = ekfHeadingDeg
            onCompassHeadingUpdate?(ekfHeadingDeg)
        }
    }

    nonisolated public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            if status == .authorizedAlways || status == .authorizedWhenInUse {
                let bgModes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
                if self.isLocationConfigured && bgModes.contains("location") {
                    self.locationManager.allowsBackgroundLocationUpdates = true
                    self.locationManager.showsBackgroundLocationIndicator = true
                }
            }
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        // Ignore stale cached locations older than 5 seconds or invalid horizontal fixes
        guard loc.horizontalAccuracy >= 0,
              Swift.abs(loc.timestamp.timeIntervalSinceNow) <= 5.0 else { return }
        let coord = loc.coordinate
        let altitude = loc.altitude
        let horizontalAccuracy = loc.horizontalAccuracy
        let speed = loc.speed
        let speedAccuracy = loc.speedAccuracy
        let course = loc.course
        let courseAccuracy = loc.courseAccuracy
        let now = Date().timeIntervalSince1970
        let fixAgeSeconds = max(0.0, min(0.95, now - loc.timestamp.timeIntervalSince1970))

        Task { @MainActor [weak self] in
            self?.ingestExtractedLocation(
                coordinate: coord,
                altitude: altitude,
                horizontalAccuracy: horizontalAccuracy,
                speed: speed,
                speedAccuracy: speedAccuracy,
                course: course,
                courseAccuracy: courseAccuracy,
                timestamp: now,
                fixAgeSeconds: fixAgeSeconds
            )
        }
    }

    private func ingestExtractedLocation(
        coordinate: CLLocationCoordinate2D,
        altitude: Double,
        horizontalAccuracy: Double,
        speed: Double,
        speedAccuracy: Double,
        course: Double,
        courseAccuracy: Double,
        timestamp: TimeInterval,
        fixAgeSeconds: TimeInterval
    ) {
        let preMetrics = currentMotionMetrics()
        let inUnderpassOrTunnel = currentRoadIsTunnel || hmmLockedOnUnderpass
        if inUnderpassOrTunnel && horizontalAccuracy > 22.0 {
            // Strict underpass/tunnel multipath rejection: discard severely degraded GPS (>22m accuracy)
            // so concrete reflections cannot fling the vehicle onto surface lanes above, while NOT starving
            // real surface urban-canyon/rain GPS (15–22m) into 180s blind tunnel dead-reckoning!
            if speed >= 0.0 && speedAccuracy >= 0.0 && speedAccuracy <= 4.5 && horizontalAccuracy <= 50.0 {
                let clampedSpeed = speed < 0.7 ? 0.0 : speed
                ekfSpeedMps = ekfSpeedMps * 0.35 + clampedSpeed * 0.65
                tunnelEntrySpeedMps = ekfSpeedMps
            }
            return
        }

        // EKF Cross-Track (Lateral) Innovation Gate inside underpasses/tunnels:
        // Even if iOS reports horizontalAccuracy <= 22m via Wi-Fi/cell fusion, reject sudden sideways multipath
        // teleports onto the parallel surface street when gyroscope confirms straight travel, unless 3 consecutive
        // solid GPS fixes (<= 16m) confirm the driver actually stayed on / exited onto the surface road!
        let preDt = lastGPSTimestamp > 0 ? (timestamp - lastGPSTimestamp) : 0.0
        if inUnderpassOrTunnel && preDt > 0.1 && preDt <= 4.5 && ekfSpeedMps >= 3.0 && lastCourseWasReliable {
            let metersPerDegLat = 111_132.0
            let metersPerDegLon = max(10_000.0, 111_320.0 * cos(ekfLat * .pi / 180.0))
            let dNorth = (coordinate.latitude - ekfLat) * metersPerDegLat
            let dEast = (coordinate.longitude - ekfLon) * metersPerDegLon
            let hdgRad = ekfHeadingDeg * (.pi / 180.0)
            // Cross-track (perpendicular) displacement from predicted straight trajectory
            let crossTrackMeters = Swift.abs(dEast * cos(hdgRad) - dNorth * sin(hdgRad))
            let totalJumpMeters = hypot(dNorth, dEast)
            let maxPlausibleStep = max(22.0, ekfSpeedMps * preDt * 1.8 + 12.0)
            let gyroGoingStraight = Swift.abs(preMetrics.yawRate) < 15.0

            if (gyroGoingStraight && crossTrackMeters > 9.5) || totalJumpMeters > maxPlausibleStep {
                consecutiveTunnelMultipathOutliers += 1
                // Require 3 consecutive solid open-sky fixes (<=16m) before overriding an underpass trajectory
                if consecutiveTunnelMultipathOutliers < 3 || horizontalAccuracy > 16.0 {
                    return
                }
            } else {
                consecutiveTunnelMultipathOutliers = 0
            }
        } else {
            consecutiveTunnelMultipathOutliers = 0
        }

        if !currentRoadIsTunnel {
            tunnelEntrySpeedMps = nil
        }
        lastHorizontalAccuracyMeters = horizontalAccuracy

        // Bug #12 Fix: Compute displacement-checked instantaneous speed & snap stationary jitter (< 2.5 km/h) cleanly to 0!
        let prevTimestamp = lastGPSTimestamp
        let prevLat = ekfLat
        let prevLon = ekfLon
        let dt = prevTimestamp > 0 ? (timestamp - prevTimestamp) : 0.0

        var displacementMps: Double? = nil
        if dt >= 0.4 && dt <= 6.0 {
            let d = CLLocation(latitude: prevLat, longitude: prevLon)
                .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
            displacementMps = d / dt
        }

        var resolvedSpeedMps: Double
        if speed >= 0.0 && (speedAccuracy < 0 || speedAccuracy <= 5.0) {
            resolvedSpeedMps = speed
        } else if let dMps = displacementMps {
            resolvedSpeedMps = dMps
        } else {
            resolvedSpeedMps = 0.0
        }

        // If displacement over the last second is tiny (< 0.5m) AND GPS accuracy is decent, the vehicle is stopped.
        if let dMps = displacementMps, dMps < 0.45 && horizontalAccuracy <= 20.0 && resolvedSpeedMps < 2.2 {
            resolvedSpeedMps = 0.0
        }
        // Zero-snap below 0.7 m/s (~2.5 km/h) so stopped vehicles show crisp 0 km/h instead of creeping 3-5 km/h.
        if resolvedSpeedMps < 0.7 {
            resolvedSpeedMps = 0.0
        }

        // Fast-braking response: drop immediately when decelerating, light smoothing only on acceleration.
        if resolvedSpeedMps == 0.0 || resolvedSpeedMps < ekfSpeedMps {
            ekfSpeedMps = resolvedSpeedMps
        } else {
            ekfSpeedMps = ekfSpeedMps * 0.25 + resolvedSpeedMps * 0.75
        }
        if currentRoadIsTunnel {
            tunnelEntrySpeedMps = ekfSpeedMps
        }
        let stationaryNow = (ekfSpeedMps < 0.3)
        motionState.mutex.withLock { $0.isVehicleStationary = stationaryNow }

        lastValidAltitudeMeters = altitude
        lastGPSTimestamp = timestamp
        lastSurfaceEmitTimestamp = timestamp
        lastTunnelStepTimestamp = timestamp

        // Dynamically power down magnetometer only above 2.5 m/s (9 km/h) so there is zero gap
        // between stationary/low-speed compass (< 1.8 m/s) and authoritative GPS Doppler course (>= 1.2 m/s)!
        if ekfSpeedMps >= 2.5 {
            setCompassRunning(false)
        } else if ekfSpeedMps <= 1.8 {
            setCompassRunning(true)
        }

        // DEF-05 + v3.4.3 Fix: Use GPS Doppler course above 1.2 m/s (4.3 km/h) with adaptive turn alpha,
        // bridge the slow-turn accuracy dead zone (35..65 deg) without marking course reliable for reroute,
        // and gracefully fall back to smoothed live compass below 2.2 m/s when GPS course is absent/poor!
        let reliableCourse = (ekfSpeedMps >= 1.2) && (course >= 0) && (courseAccuracy < 0 || courseAccuracy <= 35.0)
        lastCourseWasReliable = reliableCourse
        if reliableCourse {
            if !hasInitializedHeading {
                hasInitializedHeading = true
                ekfHeadingDeg = course
            } else {
                var diff = fmod(course - ekfHeadingDeg + 540.0, 360.0) - 180.0
                if diff < -180.0 { diff += 360.0 }
                let courseAlpha: Double
                if ekfSpeedMps < 5.0 {
                    // Faster convergence during crisp >=25° turns while preserving straight-line stability
                    if Swift.abs(diff) >= 25.0 && (courseAccuracy < 0 || courseAccuracy <= 25.0) {
                        courseAlpha = 0.80
                    } else {
                        courseAlpha = 0.55
                    }
                } else {
                    courseAlpha = 0.80
                }
                ekfHeadingDeg = fmod(ekfHeadingDeg + diff * courseAlpha + 360.0, 360.0)
            }
        } else if ekfSpeedMps >= 1.2 && course >= 0 && courseAccuracy > 35.0 && courseAccuracy <= 65.0 {
            // Slow-turn transitional GPS course: gently advance heading without flipping `reliableCourse = true`
            if !hasInitializedHeading {
                hasInitializedHeading = true
                ekfHeadingDeg = course
            } else {
                var diff = fmod(course - ekfHeadingDeg + 540.0, 360.0) - 180.0
                if diff < -180.0 { diff += 360.0 }
                ekfHeadingDeg = fmod(ekfHeadingDeg + diff * 0.35 + 360.0, 360.0)
            }
        } else if ekfSpeedMps < 2.2,
                  (ekfSpeedMps < 1.2 || course < 0 || courseAccuracy > 65.0),
                  let compass = latestCompassHeadingDeg {
            if !hasInitializedHeading {
                hasInitializedHeading = true
                ekfHeadingDeg = compass
            } else {
                var diff = fmod(compass - ekfHeadingDeg + 540.0, 360.0) - 180.0
                if diff < -180.0 { diff += 360.0 }
                ekfHeadingDeg = fmod(ekfHeadingDeg + diff * 0.24 + 360.0, 360.0)
            }
        }

        // Bug #131 (v1.0.60): Compensate actual CoreLocation `loc.timestamp` delivery age on moving fixes
        // so the vehicle puck and guidance triggers start from present-time position instead of stale fix time!
        var compensatedCoord = coordinate
        if !currentRoadIsTunnel && reliableCourse && ekfSpeedMps >= 1.8 &&
           horizontalAccuracy <= 25.0 && fixAgeSeconds >= 0.03 {
            let leadMeters = min(22.0, ekfSpeedMps * fixAgeSeconds)
            let hdgRad = ekfHeadingDeg * (.pi / 180.0)
            let metersPerDegLat = 111_132.0
            let metersPerDegLon = max(10_000.0, 111_320.0 * cos(coordinate.latitude * .pi / 180.0))
            compensatedCoord = CLLocationCoordinate2D(
                latitude: coordinate.latitude + (leadMeters * cos(hdgRad)) / metersPerDegLat,
                longitude: coordinate.longitude + (leadMeters * sin(hdgRad)) / metersPerDegLon
            )
        }
        ekfLat = compensatedCoord.latitude
        ekfLon = compensatedCoord.longitude

        let metrics = currentMotionMetrics()
        let isMovingEnoughForGrade = (ekfSpeedMps >= 2.8)
        let vHint = inferVerticalLayerHint(climbDelta12s: metrics.climbDelta12s, deltaPitch: metrics.deltaPitch, isMoving: isMovingEnoughForGrade)
        let effectiveLock: SHRoadLayerLock = (manualLayerOverride != .automatic)
            ? manualLayerOverride
            : (vHint > 0 ? .elevatedOnly : .automatic)
        let sample = SHFusedTelemetrySample(
            timestamp: timestamp,
            coordinate: compensatedCoord,
            altitudeMeters: altitude,
            relativeClimb8sMeters: metrics.climbDelta12s,
            deltaPitchDegrees: metrics.deltaPitch,
            speedKmh: ekfSpeedMps * 3.6,
            headingDegrees: ekfHeadingDeg,
            hasReliableMovementHeading: reliableCourse,
            isDeadReckoningInTunnel: false,
            inferredLayerLock: effectiveLock,
            isPredictedSubTick: false,
            verticalLayerHint: vHint,
            horizontalAccuracyMeters: horizontalAccuracy
        )
        onTelemetryUpdate?(sample)
    }

    /// Bug #12 + Bug #131 (v1.0.60):
    /// 1. On surface roads while moving (`>= 2.0 m/s`) between 1 Hz GNSS fixes (`0.22s..1.05s`), emits smooth
    ///    4 Hz bounded forward-prediction sub-ticks (`isPredictedSubTick = true`) eliminating 1-second lag!
    /// 2. On surface roads with GPS silence >= 1.8s (stopped), speed decays rapidly to 0 km/h WITHOUT drifting position.
    /// 3. Tunnel EKF dead-reckoning remains STRICTLY gated on `currentRoadIsTunnel == true`.
    private func stepDeadReckoningAndSpeedDecay() {
        let now = Date().timeIntervalSince1970
        guard lastGPSTimestamp > 0 else { return }
        let silenceSec = now - lastGPSTimestamp

        if !currentRoadIsTunnel {
            if silenceSec >= 0.22 && silenceSec <= 1.05 && ekfSpeedMps >= 1.2 && lastCourseWasReliable {
                let dt = max(0.05, min(0.30, now - lastSurfaceEmitTimestamp))
                lastSurfaceEmitTimestamp = now
                let metrics = currentMotionMetrics()
                if Swift.abs(metrics.yawRate) >= 3.0 && Swift.abs(metrics.yawRate) <= 65.0 {
                    ekfHeadingDeg = fmod(ekfHeadingDeg + metrics.yawRate * dt + 360.0, 360.0)
                }
                let stepMeters = ekfSpeedMps * dt
                let hdgRad = ekfHeadingDeg * (.pi / 180.0)
                let metersPerDegLat = 111_132.0
                let metersPerDegLon = max(10_000.0, 111_320.0 * cos(ekfLat * .pi / 180.0))
                ekfLat += (stepMeters * cos(hdgRad)) / metersPerDegLat
                ekfLon += (stepMeters * sin(hdgRad)) / metersPerDegLon

                let vHint = inferVerticalLayerHint(climbDelta12s: metrics.climbDelta12s, deltaPitch: metrics.deltaPitch, isMoving: ekfSpeedMps >= 2.8)
                let effectiveLock: SHRoadLayerLock = (manualLayerOverride != .automatic)
                    ? manualLayerOverride
                    : (vHint > 0 ? .elevatedOnly : .automatic)
                let sample = SHFusedTelemetrySample(
                    timestamp: now,
                    coordinate: CLLocationCoordinate2D(latitude: ekfLat, longitude: ekfLon),
                    altitudeMeters: lastValidAltitudeMeters,
                    relativeClimb8sMeters: metrics.climbDelta12s,
                    deltaPitchDegrees: metrics.deltaPitch,
                    speedKmh: ekfSpeedMps * 3.6,
                    headingDegrees: ekfHeadingDeg,
                    hasReliableMovementHeading: true,
                    isDeadReckoningInTunnel: false,
                    inferredLayerLock: effectiveLock,
                    isPredictedSubTick: true,
                    verticalLayerHint: vHint,
                    horizontalAccuracyMeters: lastHorizontalAccuracyMeters
                )
                onTelemetryUpdate?(sample)
                return
            }

            if silenceSec >= 1.8 && ekfSpeedMps > 0.0 {
                ekfSpeedMps = silenceSec >= 3.0 ? 0.0 : (ekfSpeedMps * 0.4)
                if ekfSpeedMps < 0.7 { ekfSpeedMps = 0.0 }
                motionState.mutex.withLock { $0.isVehicleStationary = (ekfSpeedMps < 0.3) }
                let metrics = currentMotionMetrics()
                let vHint = inferVerticalLayerHint(climbDelta12s: metrics.climbDelta12s, deltaPitch: metrics.deltaPitch, isMoving: false)
                let effectiveLock: SHRoadLayerLock = (manualLayerOverride != .automatic)
                    ? manualLayerOverride
                    : (vHint > 0 ? .elevatedOnly : .automatic)
                let sample = SHFusedTelemetrySample(
                    timestamp: now,
                    coordinate: CLLocationCoordinate2D(latitude: ekfLat, longitude: ekfLon),
                    altitudeMeters: lastValidAltitudeMeters,
                    relativeClimb8sMeters: metrics.climbDelta12s,
                    deltaPitchDegrees: metrics.deltaPitch,
                    speedKmh: ekfSpeedMps * 3.6,
                    headingDegrees: ekfHeadingDeg,
                    hasReliableMovementHeading: false,
                    isDeadReckoningInTunnel: false,
                    inferredLayerLock: effectiveLock,
                    isPredictedSubTick: false,
                    verticalLayerHint: vHint,
                    horizontalAccuracyMeters: lastHorizontalAccuracyMeters
                )
                onTelemetryUpdate?(sample)
            }
            return
        }

        // Tunnel / Underpass Dead Reckoning (0.65s handoff prevents portal freeze while multipath GPS is gated)
        guard silenceSec >= 0.65,
              silenceSec <= 180.0,
              ekfSpeedMps >= 3.0 else {
            return
        }

        // Bug #40 Fix: Anchor tunnel speed to entry speed with gentle mean-reversion and strict envelope caps
        // so uncalibrated IMU vibration NEVER integrates from <50 km/h up to 100+ km/h!
        let metrics = currentMotionMetrics()
        let anchorSpeed = tunnelEntrySpeedMps ?? ekfSpeedMps
        if tunnelEntrySpeedMps == nil {
            tunnelEntrySpeedMps = anchorSpeed
        }
        let dt = (lastTunnelStepTimestamp > 0) ? max(0.15, min(0.60, now - lastTunnelStepTimestamp)) : 0.25
        lastTunnelStepTimestamp = now
        let dampedAccel = max(-1.2, min(1.2, metrics.horizAccel * 0.15))
        let integrated = ekfSpeedMps + dampedAccel * dt
        let reverted = integrated + (anchorSpeed - integrated) * 0.12
        let minBound = max(3.0, anchorSpeed * 0.70)
        let maxBound = min(anchorSpeed + (12.0 / 3.6), max(anchorSpeed * 1.25, 60.0 / 3.6))
        ekfSpeedMps = max(minBound, min(maxBound, reverted))
        if Swift.abs(metrics.yawRate) >= 1.2 && Swift.abs(metrics.yawRate) <= 65.0 {
            ekfHeadingDeg = fmod(ekfHeadingDeg + metrics.yawRate * dt + 360.0, 360.0)
        }

        if let refHdg = tunnelReferenceHeadingDeg {
            let err = fmod(refHdg - ekfHeadingDeg + 540.0, 360.0) - 180.0
            if Swift.abs(err) < 55.0 {
                ekfHeadingDeg = fmod(ekfHeadingDeg + err * 0.42 + 360.0, 360.0)
            }
        }

        let stepMeters = ekfSpeedMps * dt
        let hdgRad = ekfHeadingDeg * (.pi / 180.0)
        let dNorth = stepMeters * cos(hdgRad)
        let dEast = stepMeters * sin(hdgRad)

        let metersPerDegLat = 111_132.0
        let metersPerDegLon = max(10_000.0, 111_320.0 * cos(ekfLat * .pi / 180.0))
        ekfLat += dNorth / metersPerDegLat
        ekfLon += dEast / metersPerDegLon

        let vHint = inferVerticalLayerHint(climbDelta12s: metrics.climbDelta12s, deltaPitch: metrics.deltaPitch, isMoving: true)
        let effectiveLock: SHRoadLayerLock = (manualLayerOverride != .automatic)
            ? manualLayerOverride
            : (vHint > 0 ? .elevatedOnly : .automatic)
        let sample = SHFusedTelemetrySample(
            timestamp: now,
            coordinate: CLLocationCoordinate2D(latitude: ekfLat, longitude: ekfLon),
            altitudeMeters: lastValidAltitudeMeters,
            relativeClimb8sMeters: metrics.climbDelta12s,
            deltaPitchDegrees: metrics.deltaPitch,
            speedKmh: ekfSpeedMps * 3.6,
            headingDegrees: ekfHeadingDeg,
            hasReliableMovementHeading: true,
            isDeadReckoningInTunnel: true,
            inferredLayerLock: effectiveLock,
            isPredictedSubTick: false,
            verticalLayerHint: min(-1, vHint),
            horizontalAccuracyMeters: 25.0
        )
        onTelemetryUpdate?(sample)
    }
}
