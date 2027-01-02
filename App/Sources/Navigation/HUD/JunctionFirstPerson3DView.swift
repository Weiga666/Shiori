import SwiftUI
import CoreLocation
#if canImport(os)
import os
#endif
#if canImport(Synchronization)
import Synchronization
#endif
import ShioriMapCoreSwift
#if canImport(UIKit)
import UIKit
#endif
#if canImport(QuartzCore)
import QuartzCore
#endif
#if canImport(SceneKit)
import SceneKit
#endif

// MARK: - 3D Building & Query Data Contracts (Sendable, Equatable)

/// Local-meter OSM building footprint extracted once per junction from MapLibre's loaded vector tiles.
public struct SHJunctionLocalBuilding: Sendable, Equatable {
    /// Outer polygon ring in heading-up local meters (`+X` right, `+Y` ahead).
    public let footprint: [CGPoint]
    /// Roof height in meters (`"height"`, fallback `10.0`).
    public let heightMeters: Float
    /// Base elevation in meters (`"min_height"`, fallback `0.0`).
    public let minHeightMeters: Float
    /// Footprint centroid in heading-up local meters (`+X` right, `+Y` ahead).
    public let centroid: CGPoint

    public init(
        footprint: [CGPoint],
        heightMeters: Float,
        minHeightMeters: Float = 0.0,
        centroid: CGPoint
    ) {
        self.footprint = footprint
        self.heightMeters = heightMeters
        self.minHeightMeters = minHeightMeters
        self.centroid = centroid
    }
}

/// One-shot query request forwarded to `ShioriMapLibreView` whenever a new 3D junction activates.
public struct SHJunctionBuildingQueryRequest: Sendable, Equatable {
    public let junctionKey: String
    public let centerLatitude: Double
    public let centerLongitude: Double
    public let approachHeadingDegrees: Double
    public let radiusMeters: Double

    public init(
        junctionKey: String,
        centerLatitude: Double,
        centerLongitude: Double,
        approachHeadingDegrees: Double,
        radiusMeters: Double
    ) {
        self.junctionKey = junctionKey
        self.centerLatitude = centerLatitude
        self.centerLongitude = centerLongitude
        self.approachHeadingDegrees = approachHeadingDegrees
        self.radiusMeters = radiusMeters
    }
}

/// Thread-safe monotonic `RenderEpoch` gate for static SceneKit junction rendering.
/// Eliminates the `didRenderScene` async race (Bug 1A) where a stale empty frame decrements a newly
/// committed road subtree's render pulse to 0, and preserves `hasPendingRenderWhenReady` when the view
/// is not yet attached to a window or has zero bounds (Bug 1C).
public final class SHJunction3DStaticRenderGate: Sendable {
    private struct State: Sendable {
        var currentEpoch: UInt64 = 0
        var inFlightFrameEpoch: UInt64 = 0
        var remainingFrames: Int = 0
        var hasPendingRenderWhenReady: Bool = false
    }

    #if canImport(os)
    private let lock = OSAllocatedUnfairLock(initialState: State())
    #else
    private let lock = Mutex(State())
    #endif

    public init() {}

    public var currentEpoch: UInt64 {
        lock.withLock { $0.currentEpoch }
    }

    public var remainingFrames: Int {
        lock.withLock { $0.remainingFrames }
    }

    public var hasPendingRenderWhenReady: Bool {
        lock.withLock { $0.hasPendingRenderWhenReady }
    }

    public func markPendingWhenReady() {
        lock.withLock { state in
            state.hasPendingRenderWhenReady = true
        }
    }

    public func clearPendingWhenReady() {
        lock.withLock { state in
            state.hasPendingRenderWhenReady = false
        }
    }

    @discardableResult
    public func beginRenderPulse(frames: Int = 3) -> UInt64 {
        lock.withLock { state in
            state.hasPendingRenderWhenReady = false
            state.currentEpoch &+= 1
            state.remainingFrames = max(3, frames)
            return state.currentEpoch
        }
    }

    public func recordWillRenderScene() {
        lock.withLock { state in
            state.inFlightFrameEpoch = state.currentEpoch
        }
    }

    public func recordDidRenderScene() -> UInt64 {
        lock.withLock { state in
            state.inFlightFrameEpoch
        }
    }

    public func completeFrame(
        forEpoch completedEpoch: UInt64,
        forceStop: Bool = false
    ) -> (shouldStopRendering: Bool, didDecrement: Bool) {
        lock.withLock { state in
            if forceStop {
                state.remainingFrames = 0
                return (true, false)
            }
            guard completedEpoch == state.currentEpoch else {
                return (false, false)
            }
            if state.remainingFrames > 0 {
                state.remainingFrames -= 1
                return (state.remainingFrames == 0, true)
            }
            return (true, false)
        }
    }

    public func cancelActivePulse(markPendingIfNeeded: Bool = false) {
        lock.withLock { state in
            let hadWork = state.remainingFrames > 0 || state.hasPendingRenderWhenReady
            state.remainingFrames = 0
            if markPendingIfNeeded && hadWork {
                state.hasPendingRenderWhenReady = true
            }
        }
    }

    public func reset() {
        lock.withLock { state in
            state.currentEpoch &+= 1
            state.inFlightFrameEpoch = 0
            state.remainingFrames = 0
            state.hasPendingRenderWhenReady = false
        }
    }
}

/// Passive, zero-timer retry state machine for extracting OSM 3D buildings from MapLibre vector tiles.
/// - Skips without locking or counting retries when `zoomLevel < 14.8` or style is not loaded.
/// - Locks a junction key ONLY once non-empty buildings are extracted, OR after `maxRetries` (6)
///   consecutive empty queries at `zoomLevel >= 15.0`.
/// - Enforces a `>= 1.0s` throttle between retries so 60fps map rendering is never impacted.
public struct SHJunctionBuildingFetchStateMachine: Sendable, Equatable {
    public private(set) var succeededJunctionKey: String? = nil
    public private(set) var lastAttemptKey: String? = nil
    public private(set) var lastAttemptTime: Double = -.greatestFiniteMagnitude
    public private(set) var attemptCountForKey: Int = 0
    public private(set) var hasAttemptedCurrentKey: Bool = false

    public let minZoom: Double
    public let retryLockZoom: Double
    public let minRetryIntervalSeconds: Double
    public let maxRetries: Int

    public init(
        minZoom: Double = 14.8,
        retryLockZoom: Double = 15.0,
        minRetryIntervalSeconds: Double = 1.0,
        maxRetries: Int = 6
    ) {
        self.minZoom = minZoom
        self.retryLockZoom = retryLockZoom
        self.minRetryIntervalSeconds = minRetryIntervalSeconds
        self.maxRetries = maxRetries
    }

    public mutating func reset() {
        succeededJunctionKey = nil
        lastAttemptKey = nil
        lastAttemptTime = -.greatestFiniteMagnitude
        attemptCountForKey = 0
        hasAttemptedCurrentKey = false
    }

    public mutating func shouldQuery(
        junctionKey: String,
        zoomLevel: Double,
        now: Double,
        styleLoaded: Bool
    ) -> Bool {
        if lastAttemptKey != junctionKey {
            lastAttemptKey = junctionKey
            attemptCountForKey = 0
            succeededJunctionKey = nil
            lastAttemptTime = -.greatestFiniteMagnitude
            hasAttemptedCurrentKey = false
        }
        if succeededJunctionKey == junctionKey {
            return false
        }
        guard styleLoaded, zoomLevel.isFinite, zoomLevel >= minZoom else {
            return false
        }
        if hasAttemptedCurrentKey && (now - lastAttemptTime) < minRetryIntervalSeconds {
            return false
        }
        return true
    }

    public mutating func recordResult(
        junctionKey: String,
        zoomLevel: Double,
        extractedCount: Int,
        now: Double
    ) {
        if lastAttemptKey != junctionKey {
            lastAttemptKey = junctionKey
            attemptCountForKey = 0
            succeededJunctionKey = nil
        }
        lastAttemptTime = now
        hasAttemptedCurrentKey = true
        if extractedCount > 0 {
            succeededJunctionKey = junctionKey
        } else if zoomLevel.isFinite && zoomLevel >= retryLockZoom {
            attemptCountForKey += 1
            if attemptCountForKey >= maxRetries {
                succeededJunctionKey = junctionKey
            }
        }
    }
}

/// Computed first-person 3D camera & ego-marker pose in both local meters and SceneKit world coordinates.
public struct SHJunction3DCameraPose: Sendable, Equatable {
    public let eyeX: Float
    public let eyeY: Float
    public let eyeZ: Float
    public let lookAtX: Float
    public let lookAtY: Float
    public let lookAtZ: Float
    public let sceneEyeX: Float
    public let sceneEyeY: Float
    public let sceneEyeZ: Float
    public let sceneLookAtX: Float
    public let sceneLookAtY: Float
    public let sceneLookAtZ: Float
    public let userProgressMeters: Float
    public let userX: Float
    public let userY: Float
    public let userZ: Float
    public let userHeadingRad: Float
    public let wasOverheadClamped: Bool
}

/// Line-of-sight visibility classification for a 3D OSM building around the junction.
public enum SHJunctionBuildingVisibility: Sendable, Equatable {
    case culled
    case faded(alpha: Float)
    case visible(alpha: Float)
}

/// Lightweight overhead deck & branch descriptor used by pure math camera clearance, framing & bridge pier checks.
public struct SHJunction3DSegmentElevationProfile: Sendable, Equatable {
    public let points: [CGPoint]
    public let zValues: [Float]
    public let isElevated: Bool
    public let isOnActiveRoute: Bool
    public let isCompetingFork: Bool

    public init(
        points: [CGPoint],
        zValues: [Float],
        isElevated: Bool,
        isOnActiveRoute: Bool,
        isCompetingFork: Bool = false
    ) {
        self.points = points
        self.zValues = zValues
        self.isElevated = isElevated
        self.isOnActiveRoute = isOnActiveRoute
        self.isCompetingFork = isCompetingFork
    }
}

/// Projected 2D road-name label anchored beside a roadway in the 3D junction viewport.
public struct SHJunction3DRoadLabel: Sendable, Equatable, Identifiable {
    public let id: String
    public let text: String
    public let position: CGPoint
    public let estimatedSize: CGSize
    public let isPrimaryRoute: Bool

    public init(
        id: String,
        text: String,
        position: CGPoint,
        estimatedSize: CGSize,
        isPrimaryRoute: Bool
    ) {
        self.id = id
        self.text = text
        self.position = position
        self.estimatedSize = estimatedSize
        self.isPrimaryRoute = isPrimaryRoute
    }
}

/// Resolved lane-conserving Y-fork layout (all widths strictly `lanes * 3.55m`).
public struct SHJunctionForkLaneLayout: Sendable, Equatable {
    public let approachLanes: Int
    public let exitLanes: Int
    public let competingLanes: Int
    public let isSplit: Bool
    public let approachWidth: Float
    public let exitWidth: Float
    public let competingWidth: Float
    public let exitCenterOffset: Float
    public let competingStartOffset: Float

    public init(
        approachLanes: Int,
        exitLanes: Int,
        competingLanes: Int,
        isSplit: Bool,
        approachWidth: Float,
        exitWidth: Float,
        competingWidth: Float,
        exitCenterOffset: Float,
        competingStartOffset: Float
    ) {
        self.approachLanes = approachLanes
        self.exitLanes = exitLanes
        self.competingLanes = competingLanes
        self.isSplit = isSplit
        self.approachWidth = approachWidth
        self.exitWidth = exitWidth
        self.competingWidth = competingWidth
        self.exitCenterOffset = exitCenterOffset
        self.competingStartOffset = competingStartOffset
    }
}

/// One closed outer-edge segment of a clean urban intersection plaza (e.g. the closed top bar of a T-junction)
/// where a continuous road edge stripe connects seamlessly with the perpendicular cross-street edges.
public struct SHJunctionCleanBoxEdgeSegment: Sendable, Equatable {
    public let start: CGPoint
    public let end: CGPoint
    public let startZ: Float
    public let endZ: Float
    /// Unit outward normal in local XY (`+X` right, `+Y` ahead), pointing away from the plaza interior.
    public let outwardNormal: CGPoint

    public init(
        start: CGPoint,
        end: CGPoint,
        startZ: Float,
        endZ: Float,
        outwardNormal: CGPoint
    ) {
        self.start = start
        self.end = end
        self.startZ = startZ
        self.endZ = endZ
        self.outwardNormal = outwardNormal
    }
}

/// Pure geometric specification of a clean, marking-free surface urban intersection plaza.
/// All coordinates are in heading-up local meters (`+X` right, `+Y` ahead, `+Z` up).
/// Corners are ordered CCW in local XY: `[backLeft, backRight, frontRight, frontLeft]`.
public struct SHJunctionCleanIntersectionBoxSpec: Sendable, Equatable {
    public let cornerXY: [CGPoint]
    /// Local linear slope plane surface elevation `z(x, y)` at each corner (1:1 with `cornerXY`).
    public let cornerZ: [Float]
    /// Plaza deck elevation at each corner (`cornerZ[i] + 0.132m`), strictly between pavement (`+0.12m`) and guidance band (`+0.18m`).
    public let cornerDeckZ: [Float]
    public let sBoxIn: Float
    public let sBoxOut: Float
    public let approachDeckEndS: Float
    public let exitDeckStartS: Float
    public let boxHalfBack: Float
    public let boxHalfFront: Float
    public let boxHalfLeft: Float
    public let boxHalfRight: Float
    public let openBack: Bool
    public let openFront: Bool
    public let openRight: Bool
    public let openLeft: Bool
    public let closedEdgeSegments: [SHJunctionCleanBoxEdgeSegment]
    public let guidanceFilletRadius: Float
    public let approachUVVOffsetMeters: Float
    public let slopeGradientX: Float
    public let slopeGradientY: Float
    public let isObliqueParallelogram: Bool

    public init(
        cornerXY: [CGPoint],
        cornerZ: [Float],
        cornerDeckZ: [Float],
        sBoxIn: Float,
        sBoxOut: Float,
        approachDeckEndS: Float,
        exitDeckStartS: Float,
        boxHalfBack: Float,
        boxHalfFront: Float,
        boxHalfLeft: Float,
        boxHalfRight: Float,
        openBack: Bool,
        openFront: Bool,
        openRight: Bool,
        openLeft: Bool,
        closedEdgeSegments: [SHJunctionCleanBoxEdgeSegment],
        guidanceFilletRadius: Float,
        approachUVVOffsetMeters: Float,
        slopeGradientX: Float,
        slopeGradientY: Float,
        isObliqueParallelogram: Bool
    ) {
        self.cornerXY = cornerXY
        self.cornerZ = cornerZ
        self.cornerDeckZ = cornerDeckZ
        self.sBoxIn = sBoxIn
        self.sBoxOut = sBoxOut
        self.approachDeckEndS = approachDeckEndS
        self.exitDeckStartS = exitDeckStartS
        self.boxHalfBack = boxHalfBack
        self.boxHalfFront = boxHalfFront
        self.boxHalfLeft = boxHalfLeft
        self.boxHalfRight = boxHalfRight
        self.openBack = openBack
        self.openFront = openFront
        self.openRight = openRight
        self.openLeft = openLeft
        self.closedEdgeSegments = closedEdgeSegments
        self.guidanceFilletRadius = guidanceFilletRadius
        self.approachUVVOffsetMeters = approachUVVOffsetMeters
        self.slopeGradientX = slopeGradientX
        self.slopeGradientY = slopeGradientY
        self.isObliqueParallelogram = isObliqueParallelogram
    }
}

// MARK: - Pure Logic Layer (100% Unit-Testable Without SceneKit Runtime)

public enum SHJunction3DMath {
    public static let standardLaneWidthMeters: Float = 3.55
    public static let borderWidthMeters: Float = 0.24
    public static let lightOuterCasingInsetMeters: Float = 0.12
    public static let borderFadeStartDistanceMeters: Double = 72.0
    public static let borderFadeEndDistanceMeters: Double = 125.0
    public static let cleanPlazaZOffsetMeters: Float = 0.132
    public static let cleanPlazaEdgeZOffsetMeters: Float = 0.137
    public static let laneDividerZOffsetMeters: Float = 0.126
    public static let goreMarkingZOffsetMeters: Float = 0.128
    public static let curbCornerMaskZOffsetMeters: Float = 0.134
    public static let asphaltTextureRepeatMeters: Float = 18.0
    public static let defaultCameraFovDegrees: CGFloat = 54.0
    public static let targetHorizontalFovDegrees: Double = 68.0
    public static let minAdaptiveVerticalFovDegrees: CGFloat = 30.0
    public static let defaultCameraZNear: Double = 0.8
    public static let defaultCameraZFar: Double = 340.0

    /// Adaptive vertical FOV keeping wide landscape/card viewports (`aspect > 1.30`) locked to a natural
    /// ~68° horizontal FOV (clamped to `30°...54°`), preventing fisheye distortion on flat banners while
    /// preserving the 54° vertical baseline on narrow portrait viewports.
    public static func effectiveVerticalFovDegrees(for viewSize: CGSize) -> CGFloat {
        guard viewSize.width.isFinite, viewSize.height.isFinite,
              viewSize.width > 1.0, viewSize.height > 1.0 else {
            return defaultCameraFovDegrees
        }
        let aspect = Double(viewSize.width) / Double(viewSize.height)
        guard aspect.isFinite, aspect > 1.30 else {
            return defaultCameraFovDegrees
        }
        let tanHalfH = tan((targetHorizontalFovDegrees * 0.5) * .pi / 180.0)
        let vFovDeg = 2.0 * atan(tanHalfH / aspect) * 180.0 / .pi
        guard vFovDeg.isFinite else {
            return defaultCameraFovDegrees
        }
        return min(defaultCameraFovDegrees, max(minAdaptiveVerticalFovDegrees, CGFloat(vFovDeg)))
    }

    /// Projects `payload.preMergeCutInCoordinate` into heading-up local meters when valid.
    public static func cutInLocalPoint(
        payload: SHJunctionFallbackPayload,
        geometry: SHJunctionLocalGeometry
    ) -> CGPoint? {
        guard let coord = payload.preMergeCutInCoordinate,
              coord.latitude.isFinite, coord.longitude.isFinite,
              geometry.centerLatitude.isFinite, geometry.centerLongitude.isFinite,
              (geometry.centerLatitude != 0.0 || geometry.centerLongitude != 0.0) else {
            return nil
        }
        let pt = projectToLocalMeters(
            coordinate: coord,
            centerLat: geometry.centerLatitude,
            centerLon: geometry.centerLongitude,
            approachHeadingDeg: geometry.approachHeadingDegrees
        )
        return (pt.x.isFinite && pt.y.isFinite) ? pt : nil
    }

    /// Returns `true` only when real OSM lane metadata (`payload.laneCount > 0`) is present;
    /// when `false`, pavement textures render clean uniform asphalt + crisp outer white edges
    /// without guessing internal dashed lane dividers or pavement arrows.
    public static func shouldDrawLaneDividers(payloadLaneCount: UInt8) -> Bool {
        payloadLaneCount > 0
    }

    /// Infers realistic physical lane count when OSM `turn:lanes` metadata (`payload.laneCount == 0`) is absent.
    /// Calibrated against Taiwan real `.snet` GPKG `width_level` distributions (e.g. Zhonghe/Wugu 2-lane ramps
    /// with `widthLevel == 3` and `frc == 4` secondary arterials such as Muxin Rd Sec. 3).
    public static func inferredLaneCount(
        frc: UInt8,
        widthLevel: UInt8,
        isRamp: Bool,
        roadForm: UInt8 = 0
    ) -> Int {
        let lvl = Int(widthLevel)
        var lanes: Int
        if isRamp {
            if lvl >= 5 {
                lanes = 3
            } else if lvl >= 3 {
                lanes = 2
            } else {
                lanes = 1
            }
        } else if frc == 0 {
            // Freeway mainline (3...4 lanes)
            lanes = lvl >= 4 ? 4 : 3
        } else if frc == 1 {
            // Expressway mainline (2...3 lanes)
            lanes = lvl >= 3 ? 3 : 2
        } else if frc <= 4 {
            // Urban & secondary arterial including frc == 4 (1...3 lanes)
            if lvl <= 1 {
                lanes = 1
            } else if lvl >= 4 {
                lanes = 3
            } else {
                lanes = 2
            }
        } else {
            // Local street (1...2 lanes)
            lanes = lvl >= 4 ? 2 : 1
        }

        // SlowLane (4) / LaneConnector (5) / TurnBay (7) capped at 2 lanes
        if !isRamp && (roadForm == 4 || roadForm == 5 || roadForm == 7) {
            lanes = min(lanes, 2)
        }
        return max(1, min(6, lanes))
    }

    /// Computes dynamic ground-plane elevation (`SceneKit +Y`) so subterranean underpasses & tunnels
    /// (`z < 0`, e.g. `-5.0m`) descend cleanly beneath surface cross-bridges without being sliced off
    /// by an opaque ground plane. Returns `-0.25` whenever all finite roadway elevations are `>= 0`.
    public static func groundPlaneElevation(
        activeRouteZ: [Float],
        segmentZLists: [[Float]]
    ) -> Float {
        var minFiniteZ: Float = .greatestFiniteMagnitude
        for z in activeRouteZ where z.isFinite {
            if z < minFiniteZ { minFiniteZ = z }
        }
        for zList in segmentZLists {
            for z in zList where z.isFinite {
                if z < minFiniteZ { minFiniteZ = z }
            }
        }
        guard minFiniteZ < 0.0 else {
            return -0.25
        }
        return min(-0.25, minFiniteZ - 2.0)
    }

    /// Applies multi-pass 3-point vertical smoothing (`0.25 * z[k-1] + 0.50 * z[k] + 0.25 * z[k+1]`)
    /// to interior elevation samples (`1 ..< count - 1`) while keeping both endpoints fixed and
    /// sanitizing non-finite values, eliminating sharp vertical kinks at underpass and ramp portals.
    public static func smoothVerticalProfile(_ zValues: [Float], passes: Int = 3) -> [Float] {
        guard !zValues.isEmpty else { return [] }
        var curr = zValues.map { $0.isFinite ? $0 : 0.0 }
        guard curr.count >= 3, passes > 0 else { return curr }
        for _ in 0..<passes {
            var next = curr
            for k in 1..<(curr.count - 1) {
                next[k] = 0.25 * curr[k - 1] + 0.50 * curr[k] + 0.25 * curr[k + 1]
            }
            curr = next
        }
        return curr
    }

    /// Resolves strict lane-count-conserving Y-fork widths and lateral alignment offsets (`lanes * 3.55m`).
    public static func resolveForkLaneLayout(
        approachLaneCount: Int,
        recommendedLaneMask: UInt8,
        hasForwardCompetingFork: Bool,
        competingSide: Float,
        competingInferredLanes: Int,
        activePostForkIsRamp: Bool,
        explicitExitLanes: Int = 0
    ) -> SHJunctionForkLaneLayout {
        let appLanes = max(1, min(6, approachLaneCount))
        let compInferred = max(1, min(6, competingInferredLanes))
        let compSideSign: Float = competingSide >= 0.0 ? 1.0 : -1.0
        let appW = Float(appLanes) * standardLaneWidthMeters

        guard hasForwardCompetingFork else {
            return SHJunctionForkLaneLayout(
                approachLanes: appLanes,
                exitLanes: appLanes,
                competingLanes: compInferred,
                isSplit: false,
                approachWidth: appW,
                exitWidth: appW,
                competingWidth: Float(compInferred) * standardLaneWidthMeters,
                exitCenterOffset: 0.0,
                competingStartOffset: 0.0
            )
        }

        if appLanes == 1 {
            let compW = Float(compInferred) * standardLaneWidthMeters
            return SHJunctionForkLaneLayout(
                approachLanes: 1,
                exitLanes: 1,
                competingLanes: compInferred,
                isSplit: false,
                approachWidth: appW,
                exitWidth: appW,
                competingWidth: compW,
                exitCenterOffset: 0.0,
                competingStartOffset: compSideSign * (appW * 0.5 - 0.15)
            )
        }

        // Count explicit recommended lanes within 0..<appLanes
        var recCount = 0
        if recommendedLaneMask != 0 {
            for idx in 0..<appLanes {
                if (Int(recommendedLaneMask) & (1 << idx)) != 0 {
                    recCount += 1
                }
            }
        }

        let exitLanes: Int
        let compLanes: Int
        if recCount > 0 && recCount < appLanes {
            exitLanes = recCount
            compLanes = appLanes - exitLanes
        } else if explicitExitLanes > 0 && explicitExitLanes < appLanes {
            exitLanes = explicitExitLanes
            compLanes = appLanes - exitLanes
        } else if activePostForkIsRamp {
            // Prefer giving ramp 1 lane (compLanes = appLanes - 1) unless competing road is naturally narrower
            let preferredRampExit = min(1, appLanes - 1)
            let desiredComp = appLanes - preferredRampExit
            compLanes = min(desiredComp, compInferred)
            exitLanes = appLanes - compLanes
        } else {
            compLanes = min(appLanes - 1, max(1, compInferred))
            exitLanes = appLanes - compLanes
        }

        let exitW = Float(exitLanes) * standardLaneWidthMeters
        let compW = Float(compLanes) * standardLaneWidthMeters
        let exitLat = -compSideSign * (appW * 0.5 - exitW * 0.5)
        let innerEdgeLat = exitLat + compSideSign * (exitW * 0.5)
        let compStartLat = innerEdgeLat + compSideSign * (compW * 0.5)

        return SHJunctionForkLaneLayout(
            approachLanes: appLanes,
            exitLanes: exitLanes,
            competingLanes: compLanes,
            isSplit: true,
            approachWidth: appW,
            exitWidth: exitW,
            competingWidth: compW,
            exitCenterOffset: exitLat,
            competingStartOffset: compStartLat
        )
    }

    /// C¹ Cubic Hermite lane-aligned branch builder: glides monotonically from lane-aligned fork start `startPos`
    /// (tangent orthogonal to `rFork`) onto the true downstream OSM carriageway without double-shifting or wishbone S-bulges.
    public static func buildHermiteAlignedBranch(
        basePoints: [CGPoint],
        baseZ: [Float],
        forkPos: CGPoint,
        forkZ: Float,
        rFork: (rx: Float, ry: Float),
        startLat: Float,
        sideSign: Float,
        blendCap: Float = 28.0,
        skipResidual: Bool = false
    ) -> (points: [CGPoint], zValues: [Float]) {
        guard basePoints.count >= 2, baseZ.count == basePoints.count else {
            return (basePoints, basePoints.count == baseZ.count ? baseZ : Array(repeating: Float(0.0), count: basePoints.count))
        }
        let baseCum = cumulativeArcLengths(basePoints)
        guard let branchLen = baseCum.last,
              branchLen.isFinite,
              branchLen >= 2.0,
              forkZ.isFinite,
              startLat.isFinite,
              blendCap.isFinite,
              forkPos.x.isFinite,
              forkPos.y.isFinite,
              rFork.rx.isFinite,
              rFork.ry.isFinite else {
            return (basePoints, baseZ.map { $0.isFinite ? $0 : 0.0 })
        }

        let rLen = max(Float(1e-4), hypot(rFork.rx, rFork.ry))
        let forkTx = -rFork.ry / rLen
        let forkTy = rFork.rx / rLen
        let p0x = Float(forkPos.x) + rFork.rx * startLat
        let p0y = Float(forkPos.y) + rFork.ry * startLat
        let safeBaseZ0 = baseZ[0].isFinite ? baseZ[0] : 0.0
        let dz0 = forkZ - safeBaseZ0

        let joinLen = min(blendCap, max(Float(6.0), branchLen * 0.65))
        let joinSmp = samplePolyline3D(
            points: basePoints,
            zValues: baseZ,
            cumulativeLengths: baseCum,
            atArcMeters: joinLen
        )
        let jRx = joinSmp.ty
        let jRy = -joinSmp.tx

        var residualLat: Float = 0.0
        if !skipResidual && Swift.abs(startLat) > 0.05 {
            let osmLatAtJoin = ((joinSmp.x - Float(forkPos.x)) * rFork.rx + (joinSmp.y - Float(forkPos.y)) * rFork.ry) * sideSign
            if osmLatAtJoin < Swift.abs(startLat) {
                residualLat = sideSign * (Swift.abs(startLat) - osmLatAtJoin)
            }
        }

        let p1x = joinSmp.x + jRx * residualLat
        let p1y = joinSmp.y + jRy * residualLat
        let chordDist = max(Float(4.0), hypot(p1x - p0x, p1y - p0y))
        let m0x = forkTx * chordDist
        let m0y = forkTy * chordDist
        let m1x = joinSmp.tx * chordDist
        let m1y = joinSmp.ty * chordDist

        var outPts: [CGPoint] = []
        var outZ: [Float] = []
        outPts.reserveCapacity(basePoints.count)
        outZ.reserveCapacity(basePoints.count)

        for k in 0..<basePoints.count {
            let d = baseCum[k]
            let px: Float
            let py: Float
            if d <= joinLen && joinLen > 1e-3 {
                let u = min(Float(1.0), max(Float(0.0), d / joinLen))
                let u2 = u * u
                let u3 = u2 * u
                let h00 = 2.0 * u3 - 3.0 * u2 + 1.0
                let h10 = u3 - 2.0 * u2 + u
                let h01 = -2.0 * u3 + 3.0 * u2
                let h11 = u3 - u2
                px = h00 * p0x + h10 * m0x + h01 * p1x + h11 * m1x
                py = h00 * p0y + h10 * m0y + h01 * p1y + h11 * m1y
            } else {
                let smp = samplePolyline3D(
                    points: basePoints,
                    zValues: baseZ,
                    cumulativeLengths: baseCum,
                    atArcMeters: d
                )
                let fadeU = min(Float(1.0), max(Float(0.0), (d - joinLen) / 45.0))
                let effRes = residualLat * (1.0 - 0.5 * fadeU * fadeU * (3.0 - 2.0 * fadeU))
                px = smp.x + smp.ty * effRes
                py = smp.y + (-smp.tx) * effRes
            }
            let uz = min(Float(1.0), max(Float(0.0), d / 16.0))
            let sz = uz * uz * (3.0 - 2.0 * uz)
            let safeZk = baseZ[k].isFinite ? baseZ[k] : 0.0
            let pz = safeZk + dz0 * (1.0 - sz)
            let outPt = (px.isFinite && py.isFinite) ? CGPoint(x: CGFloat(px), y: CGFloat(py)) : basePoints[k]
            outPts.append(outPt)
            outZ.append(pz.isFinite ? pz : safeZk)
        }
        return (outPts, outZ)
    }

    /// Replaces sharp polyline corners (`turnRad >= 3°`, including 90°/120° urban turns) with smooth C¹ circular
    /// fillets of radius >= `minRadius` (clamped safely to `0.45 * min(len0, len1)` so adjacent fillets never overlap),
    /// interpolating elevation `zValues` smoothly along each arc.
    public static func filletPolyline3D(
        points: [CGPoint],
        zValues: [Float],
        minRadius: Float,
        maxAngleStepDeg: Float = 9.0,
        adaptiveGentle: Bool = true
    ) -> (points: [CGPoint], zValues: [Float]) {
        guard !points.isEmpty else { return ([], []) }
        let rawZ = (zValues.count == points.count)
            ? zValues.map { $0.isFinite ? $0 : 0.0 }
            : Array(repeating: Float(0.0), count: points.count)

        // 0. Filter out non-finite coordinates before any geometry calculations
        var finitePts: [CGPoint] = []
        var finiteZ: [Float] = []
        finitePts.reserveCapacity(points.count)
        finiteZ.reserveCapacity(points.count)
        for i in 0..<points.count {
            let pt = points[i]
            if pt.x.isFinite && pt.y.isFinite {
                finitePts.append(pt)
                finiteZ.append(rawZ[i])
            }
        }
        guard !finitePts.isEmpty else { return ([], []) }
        guard finitePts.count >= 3, minRadius.isFinite, minRadius > 0.1 else {
            return (finitePts, finiteZ)
        }

        // Closed-loop circular/oval fillet (e.g. roundabout rings #001)
        let isClosed = finitePts.count >= 4 && Float(hypot(finitePts[0].x - finitePts[finitePts.count - 1].x, finitePts[0].y - finitePts[finitePts.count - 1].y)) <= 0.45
        if isClosed {
            var ringPts: [CGPoint] = []
            var ringZ: [Float] = []
            for i in 0..<(finitePts.count - 1) {
                if ringPts.isEmpty || Float(hypot(finitePts[i].x - ringPts[ringPts.count - 1].x, finitePts[i].y - ringPts[ringPts.count - 1].y)) >= 0.20 {
                    ringPts.append(finitePts[i])
                    ringZ.append(finiteZ[i])
                }
            }
            if ringPts.count >= 4 {
                let m = ringPts.count
                let padPts = [ringPts[m - 1]] + ringPts + [ringPts[0], ringPts[1]]
                let padZ = [ringZ[m - 1]] + ringZ + [ringZ[0], ringZ[1]]
                let openFil = filletPolyline3D(points: padPts, zValues: padZ, minRadius: minRadius, maxAngleStepDeg: maxAngleStepDeg, adaptiveGentle: adaptiveGentle)
                let oc = cumulativeArcLengths(openFil.points)
                if openFil.points.count >= 2,
                   openFil.zValues.count == openFil.points.count,
                   oc.count == openFil.points.count {
                    let headCount = min(openFil.points.count, 16)
                    let s0 = projectPointOntoPolyline(ringPts[0], polyline: Array(openFil.points.prefix(headCount))).arcMeters
                    let tailStart = max(0, openFil.points.count - 20)
                    let tailPts = Array(openFil.points[tailStart...])
                    let tailPr = projectPointOntoPolyline(ringPts[0], polyline: tailPts)
                    let s1 = oc[tailStart] + tailPr.arcMeters
                    if s0.isFinite && s1.isFinite && s1 > s0 + 5.0 {
                        var slPts: [CGPoint] = []
                        var slZ: [Float] = []
                        let pStart = samplePolyline3D(points: openFil.points, zValues: openFil.zValues, cumulativeLengths: oc, atArcMeters: s0)
                        slPts.append(CGPoint(x: CGFloat(pStart.x), y: CGFloat(pStart.y)))
                        slZ.append(pStart.z)
                        for idx in 0..<openFil.points.count where oc[idx] > s0 + 0.05 && oc[idx] < s1 - 0.05 {
                            slPts.append(openFil.points[idx])
                            slZ.append(openFil.zValues[idx])
                        }
                        if let firstPt = slPts.first, let firstZ = slZ.first {
                            slPts.append(firstPt)
                            slZ.append(firstZ)
                        }
                        if slPts.count >= 4 {
                            return (slPts, slZ)
                        }
                    }
                }
            }
        }

        // 1. Remove near-coincident duplicate vertices (< 0.05m)
        var dedupPts: [CGPoint] = [finitePts[0]]
        var dedupZ: [Float] = [finiteZ[0]]
        dedupPts.reserveCapacity(finitePts.count)
        dedupZ.reserveCapacity(finitePts.count)
        for i in 1..<finitePts.count {
            let prev = dedupPts[dedupPts.count - 1]
            let dist = Float(hypot(finitePts[i].x - prev.x, finitePts[i].y - prev.y))
            guard dist.isFinite else { continue }
            if dist >= 0.05 || i == finitePts.count - 1 {
                if dist < 0.05 && dedupPts.count > 1 {
                    dedupPts[dedupPts.count - 1] = finitePts[i]
                    dedupZ[dedupZ.count - 1] = finiteZ[i]
                } else if dist >= 0.05 {
                    dedupPts.append(finitePts[i])
                    dedupZ.append(finiteZ[i])
                }
            }
        }
        guard dedupPts.count >= 3 else { return (dedupPts, dedupZ) }

        // 2. Collapse redundant collinear OSM stub vertices (< 1.5° bend & < 0.05m Z deviation)
        //    so short 2m approach stubs before a 90° intersection never starve the fillet radius
        var cleanPts: [CGPoint] = [dedupPts[0]]
        var cleanZ: [Float] = [dedupZ[0]]
        cleanPts.reserveCapacity(dedupPts.count)
        cleanZ.reserveCapacity(dedupPts.count)
        let collinearRad: Float = 1.5 * .pi / 180.0
        for i in 1..<(dedupPts.count - 1) {
            let prev = cleanPts[cleanPts.count - 1]
            let prevZ = cleanZ[cleanZ.count - 1]
            let curr = dedupPts[i]
            let next = dedupPts[i + 1]
            let v0x = Float(curr.x - prev.x), v0y = Float(curr.y - prev.y)
            let v1x = Float(next.x - curr.x), v1y = Float(next.y - curr.y)
            let l0 = hypot(v0x, v0y)
            let l1 = hypot(v1x, v1y)
            if l0.isFinite && l1.isFinite && l0 > 1e-4 && l1 > 1e-4 {
                let dot = min(1.0, max(-1.0, (v0x * v1x + v0y * v1y) / (l0 * l1)))
                let turn = acos(dot)
                let t = l0 / (l0 + l1)
                let lerpZ = prevZ + (dedupZ[i + 1] - prevZ) * t
                if turn < collinearRad && Swift.abs(dedupZ[i] - lerpZ) < 0.05 {
                    continue
                }
            }
            cleanPts.append(curr)
            cleanZ.append(dedupZ[i])
        }
        cleanPts.append(dedupPts[dedupPts.count - 1])
        cleanZ.append(dedupZ[dedupZ.count - 1])
        guard cleanPts.count >= 3 else { return (cleanPts, cleanZ) }

        // 3. Fillet every interior vertex with turnRad >= 3°
        let minTurnRad: Float = 3.0 * .pi / 180.0
        let maxHalfTurnRad: Float = 78.0 * .pi / 180.0
        let safeStepDeg: Float = (maxAngleStepDeg.isFinite && maxAngleStepDeg >= 1.0) ? maxAngleStepDeg : 9.0
        let stepRad: Float = safeStepDeg * .pi / 180.0

        var outPts: [CGPoint] = [cleanPts[0]]
        var outZ: [Float] = [cleanZ[0]]
        outPts.reserveCapacity(cleanPts.count * 3)
        outZ.reserveCapacity(cleanPts.count * 3)

        for i in 1..<(cleanPts.count - 1) {
            let pPrev = cleanPts[i - 1]
            let pCurr = cleanPts[i]
            let pNext = cleanPts[i + 1]
            let zPrev = cleanZ[i - 1]
            let zCurr = cleanZ[i]
            let zNext = cleanZ[i + 1]

            let v0x = Float(pCurr.x - pPrev.x)
            let v0y = Float(pCurr.y - pPrev.y)
            let v1x = Float(pNext.x - pCurr.x)
            let v1y = Float(pNext.y - pCurr.y)
            let len0 = hypot(v0x, v0y)
            let len1 = hypot(v1x, v1y)
            guard len0.isFinite, len1.isFinite, len0 > 1e-3, len1 > 1e-3 else {
                outPts.append(pCurr)
                outZ.append(zCurr)
                continue
            }

            let u0x = v0x / len0, u0y = v0y / len0
            let u1x = v1x / len1, u1y = v1y / len1
            let dot = min(1.0, max(-1.0, u0x * u1x + u0y * u1y))
            let turnRad = acos(dot)
            guard turnRad >= minTurnRad else {
                outPts.append(pCurr)
                outZ.append(zCurr)
                continue
            }

            let clampedHalfTurn = min(turnRad * 0.5, maxHalfTurnRad)
            let turnDeg = turnRad * 180.0 / .pi
            let rTarget: Float = (adaptiveGentle && turnDeg < 28.0)
                ? minRadius * min(Float(6.0), max(Float(1.0), 28.0 / max(Float(3.2), turnDeg)))
                : minRadius
            let idealD = rTarget * tan(clampedHalfTurn)
            let d = min(idealD, 0.45 * min(len0, len1))
            guard d.isFinite, d > 0.05 else {
                outPts.append(pCurr)
                outZ.append(zCurr)
                continue
            }

            let ax = Float(pCurr.x) - u0x * d
            let ay = Float(pCurr.y) - u0y * d
            let za = zCurr - (zCurr - zPrev) * (d / len0)

            let bx = Float(pCurr.x) + u1x * d
            let by = Float(pCurr.y) + u1y * d
            let zb = zCurr + (zNext - zCurr) * (d / len1)

            let rawStepRatio = turnRad / stepRad
            let steps = rawStepRatio.isFinite ? max(2, min(24, Int(ceil(rawStepRatio)))) : 2
            let cross = u0x * u1y - u0y * u1x
            let tanHalf = tan(turnRad * 0.5)

            if turnRad <= 170.0 * .pi / 180.0 && Swift.abs(cross) > 1e-4 && tanHalf > 1e-4 {
                // Exact constant-curvature circular fillet
                let rEff = d / tanHalf
                guard rEff.isFinite else {
                    outPts.append(pCurr)
                    outZ.append(zCurr)
                    continue
                }
                let turnSign: Float = cross >= 0.0 ? 1.0 : -1.0
                let inNx = -u0y * turnSign
                let inNy = u0x * turnSign
                let cx = ax + inNx * rEff
                let cy = ay + inNy * rEff
                let theta0 = atan2(ay - cy, ax - cx)
                let sweep = turnSign * turnRad

                for s in 0...steps {
                    let t = Float(s) / Float(steps)
                    let angle = theta0 + sweep * t
                    let px = cx + rEff * cos(angle)
                    let py = cy + rEff * sin(angle)
                    let pz = za + (zb - za) * t
                    guard px.isFinite, py.isFinite, pz.isFinite else { continue }
                    let pt = CGPoint(x: CGFloat(px), y: CGFloat(py))
                    let last = outPts[outPts.count - 1]
                    if hypot(pt.x - last.x, pt.y - last.y) >= 0.02 {
                        outPts.append(pt)
                        outZ.append(pz)
                    }
                }
            } else {
                // Hairpin fallback: smooth quadratic Bezier
                let ctrlX = Float(pCurr.x)
                let ctrlY = Float(pCurr.y)
                for s in 0...steps {
                    let t = Float(s) / Float(steps)
                    let omt = 1.0 - t
                    let px = omt * omt * ax + 2.0 * omt * t * ctrlX + t * t * bx
                    let py = omt * omt * ay + 2.0 * omt * t * ctrlY + t * t * by
                    let pz = za + (zb - za) * t
                    guard px.isFinite, py.isFinite, pz.isFinite else { continue }
                    let pt = CGPoint(x: CGFloat(px), y: CGFloat(py))
                    let last = outPts[outPts.count - 1]
                    if hypot(pt.x - last.x, pt.y - last.y) >= 0.02 {
                        outPts.append(pt)
                        outZ.append(pz)
                    }
                }
            }
        }

        let finalPt = cleanPts[cleanPts.count - 1]
        let finalZ = cleanZ[cleanZ.count - 1]
        if let last = outPts.last, hypot(finalPt.x - last.x, finalPt.y - last.y) >= 0.02 {
            outPts.append(finalPt)
            outZ.append(finalZ)
        } else if !outPts.isEmpty {
            outPts[outPts.count - 1] = finalPt
            outZ[outZ.count - 1] = finalZ
        }
        return (outPts, outZ)
    }

    /// Returns true for explicit left/right/U-turn/two-stage maneuvers that should never be misclassified as highway Y-splits.
    public static func isExplicitTurnManeuver(_ maneuver: SHManeuverKind) -> Bool {
        switch maneuver {
        case .turnLeft, .turnRight, .sharpLeft, .sharpRight, .uTurn, .twoStageLeftTurn:
            return true
        default:
            return false
        }
    }

    /// Computes turn angle in degrees between the approach tangent (`sFork - 12m`) and exit tangents across
    /// multi-window lookaheads `[7m, 14m, 24m, 34m]`, returning the maximum angle so median-delayed turns and S-jogs are caught.
    public static func turnAngleDegreesAtFork(
        points: [CGPoint],
        cumulativeLengths: [Float],
        sFork: Float
    ) -> Float {
        guard points.count >= 2, cumulativeLengths.count == points.count,
              let totalLen = cumulativeLengths.last, totalLen.isFinite, totalLen > 1.0,
              sFork.isFinite else {
            return 0.0
        }
        let dummyZ = Array(repeating: Float(0.0), count: points.count)
        let sIn = max(0.0, sFork - 12.0)
        let inSample = samplePolyline3D(points: points, zValues: dummyZ, cumulativeLengths: cumulativeLengths, atArcMeters: sIn)
        let lookaheads: [Float] = [7.0, 14.0, 24.0, 34.0]
        var maxDeg: Float = 0.0
        var hasAny = false
        for ahead in lookaheads {
            let sOut = min(totalLen, sFork + ahead)
            if sOut <= sFork + 1.0 { continue }
            let outSample = samplePolyline3D(points: points, zValues: dummyZ, cumulativeLengths: cumulativeLengths, atArcMeters: sOut)
            let dot = min(1.0, max(-1.0, inSample.tx * outSample.tx + inSample.ty * outSample.ty))
            let deg = acos(dot) * 180.0 / .pi
            if deg > maxDeg { maxDeg = deg }
            hasAny = true
        }
        if hasAny { return maxDeg }
        let sOutFallback = min(totalLen, sFork + 16.0)
        let outSample = samplePolyline3D(points: points, zValues: dummyZ, cumulativeLengths: cumulativeLengths, atArcMeters: sOutFallback)
        let dot = min(1.0, max(-1.0, inSample.tx * outSample.tx + inSample.ty * outSample.ty))
        return acos(dot) * 180.0 / .pi
    }

    /// Computes lateral offset (meters; negative = left, positive = right) and width
    /// for the 3D guidance ribbon so it aligns directly over the recommended lane(s).
    public static func recommendedLaneLateralOffset(
        laneCount: UInt8,
        recommendedLaneMask: UInt8,
        roadWidth: Float
    ) -> (centerOffset: Float, ribbonWidth: Float) {
        let safeRoadW = max(0.0, roadWidth)
        guard laneCount > 0, safeRoadW > 0 else {
            return (centerOffset: 0.0, ribbonWidth: safeRoadW * 0.48)
        }
        let n = max(1, min(6, Int(laneCount)))
        var sumIdx = 0
        var recCount = 0
        for idx in 0..<n {
            if (Int(recommendedLaneMask) & (1 << idx)) != 0 {
                sumIdx += idx
                recCount += 1
            }
        }
        guard recCount > 0 else {
            return (centerOffset: 0.0, ribbonWidth: safeRoadW * 0.48)
        }
        let laneW = safeRoadW / Float(n)
        let avgIdx = Float(sumIdx) / Float(recCount)
        let centerOffset = (avgIdx + 0.5) * laneW - safeRoadW * 0.5
        let ribbonWidth = Float(recCount) * laneW * 0.70
        return (centerOffset: centerOffset, ribbonWidth: ribbonWidth)
    }

    /// Computes a safe lateral center offset (meters; negative = left, positive = right) for the slim
    /// 3D guidance ribbon that ALWAYS lands on an actual recommended lane—even when OSM `recommendedLaneMask`
    /// is non-contiguous (e.g. `0b101`, lanes 0 & 2 without middle lane 1).
    public static func guidanceCenterOffset(
        laneCount: UInt8,
        recommendedLaneMask: UInt8,
        roadWidth: Float,
        preferredSideSign: Float = 0.0
    ) -> Float {
        let safeRoadW = (roadWidth.isFinite && roadWidth > 0.0) ? roadWidth : 0.0
        guard laneCount > 0, safeRoadW > 0.0 else { return 0.0 }
        let n = max(1, min(6, Int(laneCount)))
        var recIndices: [Int] = []
        recIndices.reserveCapacity(n)
        for idx in 0..<n {
            if (Int(recommendedLaneMask) & (1 << idx)) != 0 {
                recIndices.append(idx)
            }
        }
        guard !recIndices.isEmpty else { return 0.0 }
        let laneW = safeRoadW / Float(n)

        // Contiguous run (standard case): exact mean lane center
        if let first = recIndices.first, let last = recIndices.last, (last - first + 1) == recIndices.count {
            let avgIdx = Float(first + last) * 0.5
            return (avgIdx + 0.5) * laneW - safeRoadW * 0.5
        }

        // Non-contiguous mask (e.g. 0b101): partition into contiguous runs and pick the strongest real run
        var runs: [[Int]] = []
        var currentRun: [Int] = [recIndices[0]]
        for k in 1..<recIndices.count {
            if recIndices[k] == recIndices[k - 1] + 1 {
                currentRun.append(recIndices[k])
            } else {
                runs.append(currentRun)
                currentRun = [recIndices[k]]
            }
        }
        runs.append(currentRun)

        let chosenRun = runs.max { lhs, rhs in
            if lhs.count != rhs.count {
                return lhs.count < rhs.count
            }
            let lhsMean = Float((lhs.first ?? 0) + (lhs.last ?? 0)) * 0.5
            let rhsMean = Float((rhs.first ?? 0) + (rhs.last ?? 0)) * 0.5
            if preferredSideSign > 0.1 {
                return lhsMean < rhsMean
            } else if preferredSideSign < -0.1 {
                return lhsMean > rhsMean
            }
            return lhsMean > rhsMean
        } ?? [recIndices[0]]

        let avgIdx = Float((chosenRun.first ?? recIndices[0]) + (chosenRun.last ?? recIndices[0])) * 0.5
        return (avgIdx + 0.5) * laneW - safeRoadW * 0.5
    }

    /// Computes a sleek, narrow 3D guidance ribbon width that leaves clean asphalt margins on both sides
    /// of the recommended lane instead of flooding the entire lane width:
    /// - Single recommended lane (`3.55m`): `~1.60m` (~45% lane width, leaving `~0.97m` margin per side)
    /// - Multi-lane recommendation (`2+` lanes): capped gracefully in `1.80...2.05m`
    /// - Always clamped strictly within `<= 2.05m` and `<= exitWidth * 0.56` (narrow 1-lane guard).
    public static func narrowGuidanceRibbonWidth(
        laneWidth: Float = standardLaneWidthMeters,
        recommendedLaneCount: Int,
        exitWidth: Float
    ) -> Float {
        let safeLaneW = (laneWidth.isFinite && laneWidth > 0.5) ? laneWidth : standardLaneWidthMeters
        let safeExitW = (exitWidth.isFinite && exitWidth > 0.5) ? exitWidth : safeLaneW
        let recCount = max(1, recommendedLaneCount)

        let rawTarget: Float
        if recCount <= 1 {
            rawTarget = safeLaneW * 0.45
        } else {
            let stepped = safeLaneW * 0.45 + Float(min(recCount - 1, 3)) * 0.14
            rawTarget = min(max(1.80, stepped), 2.05)
        }

        let upperCap = min(2.05, safeExitW * 0.56)
        let lowerFloor = min(1.45, upperCap)
        let exitScaled = min(max(lowerFloor, safeExitW * 0.48), upperCap)
        let candidate = recCount <= 1 ? min(rawTarget, upperCap) : min(rawTarget, exitScaled)
        return min(max(lowerFloor, candidate), upperCap)
    }

    /// Right-handed coordinate conversion from heading-up local meters (`+X` right, `+Y` ahead, `+Z` up)
    /// to SceneKit world coordinates (`+X` right, `+Y` up, `-Z` forward). Preserves handedness with zero mirroring.
    public static func localToSceneKit(x: Float, y: Float, z: Float) -> (x: Float, y: Float, z: Float) {
        (x: x, y: z, z: -y)
    }

    /// Projects WGS84 coordinates into heading-up local meters (`+X` right, `+Y` ahead),
    /// matching `JunctionFallbackSchematicView` identically.
    public static func projectToLocalMeters(
        coordinate: CLLocationCoordinate2D,
        centerLat: Double,
        centerLon: Double,
        approachHeadingDeg: Double
    ) -> CGPoint {
        let cosLat = cos(centerLat * .pi / 180.0)
        let dx = (coordinate.longitude - centerLon) * 111_320.0 * cosLat
        let dy = (coordinate.latitude - centerLat) * 110_540.0
        let rad = approachHeadingDeg * .pi / 180.0
        let sinH = sin(rad)
        let cosH = cos(rad)
        let localX = dx * cosH - dy * sinH
        let localY = dx * sinH + dy * cosH
        return CGPoint(x: localX, y: localY)
    }

    /// Converts SNET discrete `width_level` (`widthDecimeters` field storing GPKG `width_level` 1...5)
    /// plus `frc` and `isRamp` into true physical roadway width in meters. Never divides by 10!
    public static func roadWidthMeters(
        frc: UInt8,
        widthLevel: UInt8,
        isRamp: Bool,
        roadForm: UInt8 = 0
    ) -> Float {
        let lvl = Int(widthLevel)
        var baseWidth: Float
        if isRamp {
            switch lvl {
            case 1: baseWidth = 5.5
            case 2: baseWidth = 6.0
            case 3: baseWidth = 6.5
            case 4: baseWidth = 7.0
            case 5...: baseWidth = 7.5
            default: baseWidth = 6.2
            }
        } else if frc == 0 {
            // Freeway mainline (10.5 - 14.5 m)
            switch lvl {
            case 1: baseWidth = 10.5
            case 2: baseWidth = 11.5
            case 3: baseWidth = 12.5
            case 4: baseWidth = 13.5
            case 5...: baseWidth = 14.5
            default: baseWidth = 12.0
            }
        } else if frc == 1 {
            // Expressway mainline (9.0 - 12.0 m)
            switch lvl {
            case 1: baseWidth = 9.0
            case 2: baseWidth = 9.8
            case 3: baseWidth = 10.5
            case 4: baseWidth = 11.2
            case 5...: baseWidth = 12.0
            default: baseWidth = 10.2
            }
        } else if frc <= 3 {
            // Urban arterial (7.5 - 11.5 m)
            switch lvl {
            case 1: baseWidth = 7.5
            case 2: baseWidth = 8.5
            case 3: baseWidth = 9.5
            case 4: baseWidth = 10.5
            case 5...: baseWidth = 11.5
            default: baseWidth = 9.0
            }
        } else {
            // Secondary / local street (5.5 - 7.0 m)
            switch lvl {
            case 1: baseWidth = 5.5
            case 2: baseWidth = 5.8
            case 3: baseWidth = 6.2
            case 4: baseWidth = 6.6
            case 5...: baseWidth = 7.0
            default: baseWidth = 6.2
            }
        }

        // SlowLane (4) / LaneConnector (5) / TurnBay (7) remain visually crisp and compact
        if !isRamp && frc >= 2 && (roadForm == 4 || roadForm == 5 || roadForm == 7) {
            baseWidth = min(baseWidth, 7.2)
        }
        return baseWidth
    }

    /// Safe Z-profile resolver for any segment: if `localZ.count != pointsCount`, gracefully falls back
    /// to `6.5` (elevated), `-5.0` (tunnel), or `0.0` (surface).
    public static func resolvedSegmentZ(
        pointsCount: Int,
        localZ: [Float],
        isElevated: Bool,
        isTunnel: Bool
    ) -> [Float] {
        guard pointsCount > 0 else { return [] }
        let fallback: Float = isElevated ? 6.5 : (isTunnel ? -5.0 : 0.0)
        guard localZ.count == pointsCount else {
            return Array(repeating: fallback, count: pointsCount)
        }
        return localZ.map { $0.isFinite ? $0 : fallback }
    }

    /// Convenience resolver reading Worker 4's `SHJunctionLocalSegment.localZ` with count mismatch guard.
    public static func resolvedZ(for segment: SHJunctionLocalSegment) -> [Float] {
        resolvedSegmentZ(
            pointsCount: segment.points.count,
            localZ: segment.localZ,
            isElevated: segment.isElevated || segment.baseTier > 0,
            isTunnel: segment.isTunnel || segment.baseTier < 0
        )
    }

    /// Safe Z-profile resolver for `activeRoutePoints` / `activeRouteZ`.
    public static func resolvedActiveRouteZ(
        pointsCount: Int,
        activeRouteZ: [Float],
        fallbackElevated: Bool = false,
        fallbackTunnel: Bool = false
    ) -> [Float] {
        resolvedSegmentZ(
            pointsCount: pointsCount,
            localZ: activeRouteZ,
            isElevated: fallbackElevated,
            isTunnel: fallbackTunnel
        )
    }

    /// Convenience resolver reading Worker 4's `SHJunctionLocalGeometry.activeRouteZ` with count mismatch guard.
    public static func resolvedActiveRouteZ(for geometry: SHJunctionLocalGeometry) -> [Float] {
        let count = geometry.activeRoutePoints.count
        guard count > 0 else { return [] }
        if geometry.activeRouteZ.count == count {
            return geometry.activeRouteZ.map { $0.isFinite ? $0 : 0.0 }
        }
        let activeSegs = geometry.segments.filter(\.isOnActiveRoute)
        let elevated = activeSegs.contains { $0.isElevated || $0.baseTier > 0 }
        let tunnel = !elevated && activeSegs.contains { $0.isTunnel || $0.baseTier < 0 }
        return resolvedActiveRouteZ(
            pointsCount: count,
            activeRouteZ: [],
            fallbackElevated: elevated,
            fallbackTunnel: tunnel
        )
    }

    public static func cumulativeArcLengths(_ points: [CGPoint]) -> [Float] {
        guard !points.isEmpty else { return [] }
        var cum: [Float] = [0.0]
        cum.reserveCapacity(points.count)
        var acc: Float = 0.0
        for i in 1..<points.count {
            let dx = Float(points[i].x - points[i - 1].x)
            let dy = Float(points[i].y - points[i - 1].y)
            let d = hypot(dx, dy)
            if d.isFinite && d >= 0.0 && (acc + d).isFinite {
                acc += d
            }
            cum.append(acc)
        }
        return cum
    }

    public static func projectPointOntoPolyline(
        _ target: CGPoint,
        polyline: [CGPoint],
        cumulativeLengths: [Float]? = nil
    ) -> (arcMeters: Float, projectedPoint: CGPoint, distanceMeters: Float) {
        guard polyline.count >= 2 else {
            let p = polyline.first ?? .zero
            let safeP = (p.x.isFinite && p.y.isFinite) ? p : .zero
            let d = (target.x.isFinite && target.y.isFinite) ? Float(hypot(target.x - safeP.x, target.y - safeP.y)) : .greatestFiniteMagnitude
            return (0.0, safeP, d.isFinite ? d : .greatestFiniteMagnitude)
        }
        guard target.x.isFinite && target.y.isFinite else {
            let p = polyline.first ?? .zero
            let safeP = (p.x.isFinite && p.y.isFinite) ? p : .zero
            return (0.0, safeP, .greatestFiniteMagnitude)
        }
        let cum: [Float]
        if let cumIn = cumulativeLengths, cumIn.count == polyline.count {
            cum = cumIn
        } else {
            cum = cumulativeArcLengths(polyline)
        }
        var bestD2: Float = .greatestFiniteMagnitude
        var bestS: Float = 0.0
        var bestPt: CGPoint = (polyline[0].x.isFinite && polyline[0].y.isFinite) ? polyline[0] : .zero
        let tx = Float(target.x)
        let ty = Float(target.y)

        for i in 0..<(polyline.count - 1) {
            let ax = Float(polyline[i].x)
            let ay = Float(polyline[i].y)
            let bx = Float(polyline[i + 1].x)
            let by = Float(polyline[i + 1].y)
            guard ax.isFinite && ay.isFinite && bx.isFinite && by.isFinite else { continue }
            let vx = bx - ax
            let vy = by - ay
            let len2 = vx * vx + vy * vy
            guard len2.isFinite else { continue }
            let t: Float
            if len2 > 1e-6 {
                let rawT = ((tx - ax) * vx + (ty - ay) * vy) / len2
                t = rawT.isFinite ? min(max(rawT, 0.0), 1.0) : 0.0
            } else {
                t = 0.0
            }
            let px = ax + vx * t
            let py = ay + vy * t
            let d2 = (tx - px) * (tx - px) + (ty - py) * (ty - py)
            if d2.isFinite && d2 < bestD2 {
                bestD2 = d2
                let baseS = cum[i].isFinite ? cum[i] : 0.0
                let candS = baseS + sqrt(len2) * t
                bestS = candS.isFinite ? candS : baseS
                bestPt = CGPoint(x: CGFloat(px), y: CGFloat(py))
            }
        }
        let bestDist = bestD2.isFinite ? sqrt(bestD2) : .greatestFiniteMagnitude
        return (bestS, bestPt, bestDist.isFinite ? bestDist : .greatestFiniteMagnitude)
    }

    public static func samplePolyline3D(
        points: [CGPoint],
        zValues: [Float],
        cumulativeLengths: [Float],
        atArcMeters s: Float
    ) -> (x: Float, y: Float, z: Float, tx: Float, ty: Float) {
        guard points.count >= 2 else {
            let p = points.first ?? .zero
            let px = p.x.isFinite ? Float(p.x) : 0.0
            let py = p.y.isFinite ? Float(p.y) : 0.0
            let rawZ = zValues.first ?? 0.0
            let z = rawZ.isFinite ? rawZ : 0.0
            return (px, py, z, 0.0, 1.0)
        }
        let hasAlignedZ = (zValues.count == points.count)
        let cum = (cumulativeLengths.count == points.count) ? cumulativeLengths : cumulativeArcLengths(points)
        let total = cum.last ?? 0.0
        let clampedS: Float = (s.isFinite && total.isFinite && total > 0.0) ? min(max(s, 0.0), total) : 0.0

        for i in 0..<(points.count - 1) {
            let s0 = cum[i].isFinite ? cum[i] : 0.0
            let s1 = cum[i + 1].isFinite ? cum[i + 1] : s0
            let segLen = s1 - s0
            if clampedS <= s1 || i == points.count - 2 {
                let t: Float
                if segLen.isFinite && segLen > 1e-4 {
                    let rawT = (clampedS - s0) / segLen
                    t = rawT.isFinite ? min(max(rawT, 0.0), 1.0) : 0.0
                } else {
                    t = 0.0
                }
                let ax = points[i].x.isFinite ? Float(points[i].x) : 0.0
                let ay = points[i].y.isFinite ? Float(points[i].y) : 0.0
                let bx = points[i + 1].x.isFinite ? Float(points[i + 1].x) : ax
                let by = points[i + 1].y.isFinite ? Float(points[i + 1].y) : ay
                let x = ax + (bx - ax) * t
                let y = ay + (by - ay) * t
                let z0 = (hasAlignedZ && zValues[i].isFinite) ? zValues[i] : 0.0
                let z1 = (hasAlignedZ && zValues[i + 1].isFinite) ? zValues[i + 1] : z0
                let z = z0 + (z1 - z0) * t
                let dx = bx - ax
                let dy = by - ay
                let invLen = hypot(dx, dy)
                let tx: Float = (invLen.isFinite && invLen > 1e-4) ? dx / invLen : 0.0
                let ty: Float = (invLen.isFinite && invLen > 1e-4) ? dy / invLen : 1.0
                return (x.isFinite ? x : ax, y.isFinite ? y : ay, z.isFinite ? z : z0, tx.isFinite ? tx : 0.0, ty.isFinite ? ty : 1.0)
            }
        }
        let last = points.last ?? .zero
        let lastX = last.x.isFinite ? Float(last.x) : 0.0
        let lastY = last.y.isFinite ? Float(last.y) : 0.0
        let rawLastZ = (hasAlignedZ ? zValues.last : nil) ?? 0.0
        let lastZ = rawLastZ.isFinite ? rawLastZ : 0.0
        return (lastX, lastY, lastZ, 0.0, 1.0)
    }

    /// Collapses gentle micro-zigzag stub vertices (`min(len0, len1) < 10.0m`, `turn < 18°`, `|Δz| < 0.25m`)
    /// inside compound intersections so tiny intermediate segments never starve circular fillet radii.
    public static func simplifyMicroZigzag(
        points: [CGPoint],
        zValues: [Float]
    ) -> (points: [CGPoint], zValues: [Float]) {
        guard !points.isEmpty else { return ([], []) }
        let safeZ: [Float]
        if zValues.count == points.count {
            safeZ = zValues.allSatisfy(\.isFinite) ? zValues : zValues.map { $0.isFinite ? $0 : 0.0 }
        } else {
            safeZ = Array(repeating: Float(0.0), count: points.count)
        }
        guard points.count >= 3 else {
            return (points, safeZ)
        }
        var outPts: [CGPoint] = [points[0]]
        var outZ: [Float] = [safeZ[0]]
        outPts.reserveCapacity(points.count)
        outZ.reserveCapacity(safeZ.count)
        let maxMicroTurnRad: Float = 18.0 * .pi / 180.0
        for i in 1..<(points.count - 1) {
            let prev = outPts[outPts.count - 1]
            let prevZ = outZ[outZ.count - 1]
            let curr = points[i]
            let next = points[i + 1]
            if prev.x.isFinite && prev.y.isFinite && curr.x.isFinite && curr.y.isFinite && next.x.isFinite && next.y.isFinite {
                let v0x = Float(curr.x - prev.x)
                let v0y = Float(curr.y - prev.y)
                let v1x = Float(next.x - curr.x)
                let v1y = Float(next.y - curr.y)
                let l0 = hypot(v0x, v0y)
                let l1 = hypot(v1x, v1y)
                if l0.isFinite && l1.isFinite && l0 > 1e-4 && l1 > 1e-4 && min(l0, l1) < 10.0 {
                    let rawDot = (v0x * v1x + v0y * v1y) / (l0 * l1)
                    if rawDot.isFinite {
                        let dot = min(1.0, max(-1.0, rawDot))
                        let turn = acos(dot)
                        let t = l0 / (l0 + l1)
                        let lerpZ = prevZ + (safeZ[i + 1] - prevZ) * t
                        if turn.isFinite && lerpZ.isFinite && turn < maxMicroTurnRad && Swift.abs(safeZ[i] - lerpZ) < 0.25 {
                            continue
                        }
                    }
                }
            }
            outPts.append(curr)
            outZ.append(safeZ[i])
        }
        outPts.append(points[points.count - 1])
        outZ.append(safeZ[safeZ.count - 1])
        return (outPts, outZ)
    }

    /// Selects the target fork apex closest to origin `(0, 0)` within `<= 12m`
    /// so unrelated side alleys 15–35m away never hijack camera/gantry/narrowing anchors.
    /// Falls back to `.zero` (the maneuver vertex emitted by `NavSessionActor`) when none qualify.
    public static func primaryForkPoint(in forkPoints: [CGPoint]) -> CGPoint {
        var bestPoint: CGPoint? = nil
        var bestDist: Double = .greatestFiniteMagnitude
        for pt in forkPoints {
            let d = hypot(Double(pt.x), Double(pt.y))
            if d.isFinite && d <= 12.0 && d < bestDist {
                bestDist = d
                bestPoint = pt
            }
        }
        return bestPoint ?? .zero
    }

    /// Computes static dual-focus / dynamic pitch-yaw 3D camera eye & look-at pose anchored to the primary fork
    /// (and optional pre-merge cut-in opening), keeping gentle highway Y-forks low and steady while smoothly
    /// raising and yawing turns (`>= 38°`) and dual-focus cut-in intersections so approach, cut-in, corner,
    /// and exit lanes all stay framed cleanly. Strictly enforces overhead viaduct anti-clipping clearance.
    public static func computeFirstPersonCameraPose(
        activeRoutePoints: [CGPoint],
        activeRouteZ: [Float],
        forkPoints: [CGPoint],
        userLocalPoint: CGPoint?,
        overheadCandidates: [SHJunction3DSegmentElevationProfile],
        cutInLocalPoint: CGPoint? = nil,
        isExplicitTurnManeuver: Bool = false,
        roundaboutSpec: RoundaboutSystemSpec? = nil
    ) -> SHJunction3DCameraPose {
        _ = userLocalPoint // Static fork framing: ignore live GPS position for camera placement
        guard activeRoutePoints.count >= 2 else {
            let eye = localToSceneKit(x: 0, y: -30, z: 9.0)
            let look = localToSceneKit(x: 0, y: 22, z: 0.6)
            return SHJunction3DCameraPose(
                eyeX: 0, eyeY: -30, eyeZ: 9.0,
                lookAtX: 0, lookAtY: 22, lookAtZ: 0.6,
                sceneEyeX: eye.x, sceneEyeY: eye.y, sceneEyeZ: eye.z,
                sceneLookAtX: look.x, sceneLookAtY: look.y, sceneLookAtZ: look.z,
                userProgressMeters: 0,
                userX: 0, userY: -30, userZ: 0,
                userHeadingRad: 0,
                wasOverheadClamped: false
            )
        }

        let safeRouteZ = resolvedActiveRouteZ(pointsCount: activeRoutePoints.count, activeRouteZ: activeRouteZ)
        let cumLen = cumulativeArcLengths(activeRoutePoints)
        let totalLen = cumLen.last ?? 0.0

        let forkAnchor = primaryForkPoint(in: forkPoints)
        let forkProj = projectPointOntoPolyline(forkAnchor, polyline: activeRoutePoints, cumulativeLengths: cumLen)
        let sFork = forkProj.arcMeters

        // Optional dual-focus cut-in anchor (valid strictly 5m...60m before sFork and >= 2m from route start)
        let activeCutInS: Float? = {
            guard let cutPt = cutInLocalPoint, cutPt.x.isFinite, cutPt.y.isFinite else { return nil }
            let sCut = projectPointOntoPolyline(cutPt, polyline: activeRoutePoints, cumulativeLengths: cumLen).arcMeters
            guard sCut.isFinite, sCut >= 2.0, sCut <= sFork - 5.0, (sFork - sCut) <= 60.0 else {
                return nil
            }
            return sCut
        }()
        let hasDualFocus = (activeCutInS != nil)

        // Compute max elevation ahead of fork in [sFork, min(totalLen, sFork + 45m)] so camera overlooks uphill crests
        let sAheadEnd = min(totalLen, sFork + 45.0)
        let forkSample = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: sFork)
        let aheadEndSample = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: sAheadEnd)
        var maxForkAheadZ = max(forkSample.z, aheadEndSample.z)
        for i in 0..<activeRoutePoints.count {
            let s = cumLen[i]
            if s >= sFork && s <= sAheadEnd {
                maxForkAheadZ = max(maxForkAheadZ, safeRouteZ[i])
            }
        }

        let turnAngleDeg = turnAngleDegreesAtFork(points: activeRoutePoints, cumulativeLengths: cumLen, sFork: sFork)
        let isTurnOrDual = (turnAngleDeg >= 38.0) || hasDualFocus || isExplicitTurnManeuver

        let sCam: Float
        if let rb = roundaboutSpec {
            let stepBack = min(Float(35.0), max(Float(24.0), 22.0 + rb.innerRadius * 0.22))
            sCam = max(Float(0.0), rb.sFirstRingEntry - stepBack)
        } else {
            sCam = activeCutInS.map { max(0.0, $0 - 22.0) } ?? max(0.0, sFork - 30.0)
        }
        let camSample = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: sCam)

        var finalLookX: Float
        var finalLookY: Float
        var lookZ: Float
        let baseEyeOffset: Float

        if let rb = roundaboutSpec {
            baseEyeOffset = min(Float(34.5), max(Float(18.0), 14.5 + rb.innerRadius * 0.40))
            let entrySmp = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: rb.sFirstRingEntry)
            let exitSmp = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: min(totalLen, rb.sLastRingExit + 14.0))
            finalLookX = 0.26 * entrySmp.x + 0.40 * Float(rb.center.x) + 0.34 * exitSmp.x
            finalLookY = 0.26 * entrySmp.y + 0.40 * Float(rb.center.y) + 0.34 * exitSmp.y
            lookZ = forkSample.z + 0.5
        } else if isTurnOrDual {
            let effectiveTurnDeg = isExplicitTurnManeuver ? max(turnAngleDeg, 68.0) : turnAngleDeg
            let rawTurnBlend = min(1.0, max(0.0, (effectiveTurnDeg - 35.0) / 55.0))
            let turnBlend = hasDualFocus ? max(rawTurnBlend, 0.55) : rawTurnBlend
            let spanBonus: Float = activeCutInS.map { min(3.5, (sFork - $0) * 0.08) } ?? 0.0
            let uTurnBonus: Float = (turnAngleDeg >= 135.0) ? 3.5 : 0.0
            baseEyeOffset = 9.0 + 7.5 * turnBlend + spanBonus + uTurnBonus

            let sExitLook = min(totalLen, sFork + (hasDualFocus ? 22.0 : 18.0))
            let exitLook = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: sExitLook)

            if let sCut = activeCutInS {
                let cutSample = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: sCut)
                finalLookX = 0.28 * cutSample.x + 0.34 * forkSample.x + 0.38 * exitLook.x
                finalLookY = 0.28 * cutSample.y + 0.34 * forkSample.y + 0.38 * exitLook.y
                lookZ = 0.30 * cutSample.z + 0.35 * forkSample.z + 0.35 * exitLook.z + 0.5
            } else {
                finalLookX = 0.52 * forkSample.x + 0.48 * exitLook.x
                finalLookY = 0.52 * forkSample.y + 0.48 * exitLook.y
                lookZ = 0.50 * forkSample.z + 0.50 * exitLook.z + 0.5
            }

            if hypot(finalLookX - camSample.x, finalLookY - camSample.y) < 1.5 {
                finalLookX = camSample.x + camSample.tx * 16.0
                finalLookY = camSample.y + camSample.ty * 16.0
            }
        } else {
            baseEyeOffset = 9.0
            let sLook = min(totalLen, sFork + 22.0)
            var lookSample = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: sLook)

            // Prevent degenerate eye == lookAt near the very end of the clipped route
            if hypot(lookSample.x - camSample.x, lookSample.y - camSample.y) < 1.5 {
                lookSample = (
                    x: camSample.x + camSample.tx * 16.0,
                    y: camSample.y + camSample.ty * 16.0,
                    z: camSample.z,
                    tx: camSample.tx,
                    ty: camSample.ty
                )
            }

            // Lateral midpoint framing: gently bias lookAt toward midpoint between active exit and competing fork (±5.5m)
            finalLookX = lookSample.x
            finalLookY = lookSample.y
            lookZ = lookSample.z + 0.6

            let rightX = forkSample.ty
            let rightY = -forkSample.tx
            let lookLat = (lookSample.x - forkSample.x) * rightX + (lookSample.y - forkSample.y) * rightY
            var compLatSum: Float = 0.0
            var compLatCount: Int = 0

            for seg in overheadCandidates where seg.isCompetingFork && !seg.isOnActiveRoute && seg.points.count >= 2 {
                // Only consider competing forks starting reasonably near the primary fork apex
                let nearForkDist = minDistanceToPolyline2D(forkAnchor, polyline: seg.points)
                guard nearForkDist <= 28.0 else { continue }
                for i in 0..<(seg.points.count - 1) {
                    let ax = Float(seg.points[i].x)
                    let ay = Float(seg.points[i].y)
                    let bx = Float(seg.points[i + 1].x)
                    let by = Float(seg.points[i + 1].y)
                    let segLen = hypot(bx - ax, by - ay)
                    let steps: Int
                    if segLen.isFinite && segLen > 0.0 {
                        let rawRatio = min(segLen / 5.0, 256.0)
                        steps = rawRatio.isFinite ? min(256, max(1, Int(ceil(rawRatio)))) : 1
                    } else {
                        steps = 1
                    }
                    for step in 0...steps {
                        let t = Float(step) / Float(steps)
                        let px = ax + (bx - ax) * t
                        let py = ay + (by - ay) * t
                        let dx = px - forkSample.x
                        let dy = py - forkSample.y
                        let along = dx * forkSample.tx + dy * forkSample.ty
                        if along >= 4.0 && along <= 36.0 && hypot(dx, dy) <= 48.0 {
                            let lat = dx * rightX + dy * rightY
                            compLatSum += lat
                            compLatCount += 1
                        }
                    }
                }
            }
            if compLatCount > 0 {
                let avgCompLat = compLatSum / Float(compLatCount)
                let midShift = min(5.5, max(-5.5, (avgCompLat - lookLat) * 0.5))
                finalLookX = lookSample.x + rightX * midShift
                finalLookY = lookSample.y + rightY * midShift
            }
        }

        let deckZ = camSample.z
        var eyeZ = max(deckZ + baseEyeOffset, maxForkAheadZ + 5.2)
        var lowestOverheadZ: Float = .greatestFiniteMagnitude

        // Scan the entire camera -> fork sightline corridor every 4.0m (including sFork endpoint)
        // so overhead cross-viaducts spanning 12–20m ahead of the camera (e.g. Pinglin Interchange)
        // are caught and never occlude the lower roadway.
        var scanArcs: [Float] = []
        var sScan = sCam
        while sScan < sFork - 0.1 {
            scanArcs.append(sScan)
            sScan += 4.0
        }
        scanArcs.append(sFork)

        let scanSamples = scanArcs.map { arc in
            let sample = samplePolyline3D(
                points: activeRoutePoints,
                zValues: safeRouteZ,
                cumulativeLengths: cumLen,
                atArcMeters: arc
            )
            return (xy: CGPoint(x: CGFloat(sample.x), y: CGFloat(sample.y)), z: sample.z)
        }

        for seg in overheadCandidates where !seg.isOnActiveRoute && seg.points.count >= 2 {
            let segZ = resolvedSegmentZ(pointsCount: seg.points.count, localZ: seg.zValues, isElevated: seg.isElevated, isTunnel: false)
            for station in scanSamples {
                if let hitZ = nearestZWithinRadius(point: station.xy, radius: 8.5, polyline: seg.points, zValues: segZ),
                   hitZ > station.z + 2.2 {
                    if hitZ < lowestOverheadZ {
                        lowestOverheadZ = hitZ
                    }
                }
            }
        }

        var wasClamped = false
        if roundaboutSpec == nil && lowestOverheadZ < .greatestFiniteMagnitude {
            let clearance = lowestOverheadZ - deckZ
            let safeFloor: Float
            let overheadCeiling: Float
            if clearance >= 6.0 {
                safeFloor = deckZ + 4.5
                overheadCeiling = lowestOverheadZ - 1.5
            } else if clearance >= 4.2 {
                safeFloor = deckZ + 3.2
                overheadCeiling = lowestOverheadZ - 1.2
            } else {
                safeFloor = deckZ + 2.4
                overheadCeiling = lowestOverheadZ - 1.3
            }
            let clamped = max(safeFloor, min(eyeZ, overheadCeiling))
            if clamped < eyeZ - 1e-4 {
                wasClamped = true
            }
            eyeZ = clamped
        }

        let sceneEye = localToSceneKit(x: camSample.x, y: camSample.y, z: eyeZ)
        let sceneLook = localToSceneKit(x: finalLookX, y: finalLookY, z: lookZ)
        let headingRad = atan2(camSample.tx, camSample.ty)

        return SHJunction3DCameraPose(
            eyeX: camSample.x,
            eyeY: camSample.y,
            eyeZ: eyeZ,
            lookAtX: finalLookX,
            lookAtY: finalLookY,
            lookAtZ: lookZ,
            sceneEyeX: sceneEye.x,
            sceneEyeY: sceneEye.y,
            sceneEyeZ: sceneEye.z,
            sceneLookAtX: sceneLook.x,
            sceneLookAtY: sceneLook.y,
            sceneLookAtZ: sceneLook.z,
            userProgressMeters: sCam,
            userX: camSample.x,
            userY: camSample.y,
            userZ: camSample.z,
            userHeadingRad: headingRad,
            wasOverheadClamped: wasClamped
        )
    }

    /// Convenience wrapper computing first-person camera pose directly from `SHJunctionLocalGeometry`.
    public static func computeFirstPersonCameraPose(
        geometry: SHJunctionLocalGeometry,
        userLocalPoint: CGPoint?,
        cutInLocalPoint: CGPoint? = nil,
        isExplicitTurnManeuver: Bool = false,
        maneuver: SHManeuverKind = .straight
    ) -> SHJunction3DCameraPose {
        let rawRouteZ = resolvedActiveRouteZ(for: geometry)
        let forkAnchor = primaryForkPoint(in: geometry.forkPoints)
        let hasNearbyRb = (maneuver == .enterRoundabout) || geometry.segments.contains {
            !$0.isOtherVerticalLayer && $0.roadForm == 1 && minDistanceToPolyline2D(forkAnchor, polyline: $0.points) <= 28.0
        }
        let win = extractLocalManeuverWindow(
            rawPts: geometry.activeRoutePoints,
            rawZ: rawRouteZ,
            forkAnchor: forkAnchor,
            hasNearbyRoundabout: hasNearbyRb
        )
        let winCum = cumulativeArcLengths(win.points)
        let winSFork = win.points.count >= 2
            ? projectPointOntoPolyline(forkAnchor, polyline: win.points, cumulativeLengths: winCum).arcMeters
            : 0.0
        let rbSys = analyzeRoundaboutSystem(
            routePts: win.points,
            routeZ: win.zValues,
            routeCum: winCum,
            sFork: winSFork,
            forkAnchor: forkAnchor,
            segments: geometry.segments,
            maneuver: maneuver
        )
        let candidates: [SHJunction3DSegmentElevationProfile] = geometry.segments.map { seg in
            SHJunction3DSegmentElevationProfile(
                points: seg.points,
                zValues: resolvedZ(for: seg),
                isElevated: seg.isElevated || seg.baseTier > 0,
                isOnActiveRoute: seg.isOnActiveRoute,
                isCompetingFork: seg.isCompetingFork
            )
        }
        return computeFirstPersonCameraPose(
            activeRoutePoints: win.points,
            activeRouteZ: win.zValues,
            forkPoints: geometry.forkPoints,
            userLocalPoint: userLocalPoint,
            overheadCandidates: candidates,
            cutInLocalPoint: cutInLocalPoint,
            isExplicitTurnManeuver: isExplicitTurnManeuver,
            roundaboutSpec: rbSys
        )
    }

    /// Line-of-sight guard for 3D OSM buildings:
    /// - Culls any building within `< 6.0m` of `activeRoutePoints`
    /// - Culls any building whose centroid or footprint vertex lies inside or within `<= 5.0m` of the
    ///   sight triangle `(cameraLocalXY, forkLocalXY, exitLocalXY)` so inner-corner blocks never occlude turns
    /// - Fades buildings inside the camera-to-fork corridor (`±12m` lateral between camera and fork) to `0.10`
    /// - Renders surrounding context buildings semi-transparently (`0.62` dark / `0.56` light)
    public static func evaluateBuildingVisibility(
        building: SHJunctionLocalBuilding,
        activeRoutePoints: [CGPoint],
        cameraLocalXY: CGPoint,
        forkLocalXY: CGPoint,
        isDark: Bool,
        exitLocalXY: CGPoint? = nil,
        roadClearCorridors: [(points: [CGPoint], halfWidth: Float)] = []
    ) -> SHJunctionBuildingVisibility {
        if activeRoutePoints.count >= 2 {
            let centroidDist = minDistanceToPolyline2D(building.centroid, polyline: activeRoutePoints)
            if centroidDist < 6.5 {
                return .culled
            }
            for vertex in building.footprint {
                if minDistanceToPolyline2D(vertex, polyline: activeRoutePoints) < 6.5 {
                    return .culled
                }
            }
        }
        for cor in roadClearCorridors where cor.points.count >= 2 {
            let clearD = cor.halfWidth + 1.35
            if minDistanceToPolyline2D(building.centroid, polyline: cor.points) < clearD {
                return .culled
            }
            for vertex in building.footprint {
                if minDistanceToPolyline2D(vertex, polyline: cor.points) < clearD {
                    return .culled
                }
            }
        }

        if let exitXY = exitLocalXY, exitXY.x.isFinite, exitXY.y.isFinite {
            let margin: CGFloat = 5.0
            if pointInOrNearTriangle(building.centroid, cameraLocalXY, forkLocalXY, exitXY, margin: margin) {
                return .culled
            }
            for vertex in building.footprint {
                if pointInOrNearTriangle(vertex, cameraLocalXY, forkLocalXY, exitXY, margin: margin) {
                    return .culled
                }
            }
        }

        let vx = Float(forkLocalXY.x - cameraLocalXY.x)
        let vy = Float(forkLocalXY.y - cameraLocalXY.y)
        let corridorLen = hypot(vx, vy)
        if corridorLen > 1.0 {
            let ux = vx / corridorLen
            let uy = vy / corridorLen
            let dx = Float(building.centroid.x - cameraLocalXY.x)
            let dy = Float(building.centroid.y - cameraLocalXY.y)
            let along = dx * ux + dy * uy
            let lateral = Swift.abs(-dx * uy + dy * ux)
            if along >= -2.0 && along <= corridorLen + 4.0 && lateral <= 12.0 {
                return .faded(alpha: 0.10)
            }
        }

        return .visible(alpha: isDark ? 0.62 : 0.56)
    }

    private static func pointInOrNearTriangle(
        _ p: CGPoint,
        _ a: CGPoint,
        _ b: CGPoint,
        _ c: CGPoint,
        margin: CGFloat
    ) -> Bool {
        guard p.x.isFinite, p.y.isFinite else { return false }
        let twiceArea = Swift.abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
        if twiceArea > 1e-3 && pointInTriangle(p, a, b, c) {
            return true
        }
        let m = Float(margin)
        if minDistanceToPolyline2D(p, polyline: [a, b, c, a]) <= m {
            return true
        }
        return false
    }

    /// Step 4B rollback trim for seamless competing forks:
    /// - General Y-forks / ramps (`!isRoundaboutBranch`): trims rollback tails `> 85°` vs fork tangent (unchanged for E02/E06/E08/underpasses).
    /// - Roundabout rings (`isRoundaboutBranch`, `roadForm == 1`): relaxes rollback limit to `128°` and protects a minimum retained arc length `>= 18.0m`
    ///   (extending up to `140°` / `>= 22.0m` when available) so circular rings never collapse into flat-topped short stubs.
    public static func trimCompetingForkRollbackCount(
        points: [CGPoint],
        forkTangentX: Float,
        forkTangentY: Float,
        isRoundaboutBranch: Bool
    ) -> Int {
        guard points.count >= 3 else { return points.count }
        let maxRollbackDeg: Float = isRoundaboutBranch ? 128.0 : 85.0
        let maxForwardCos = cos(maxRollbackDeg * .pi / 180.0)
        var trimCount = points.count
        for k in 2..<points.count {
            let sdx = Float(points[k].x - points[k - 1].x)
            let sdy = Float(points[k].y - points[k - 1].y)
            let sLen = hypot(sdx, sdy)
            if sLen > 1e-3 {
                let cosAng = (sdx / sLen) * forkTangentX + (sdy / sLen) * forkTangentY
                if cosAng < maxForwardCos {
                    trimCount = max(2, k)
                    break
                }
            }
        }
        if isRoundaboutBranch && trimCount < points.count {
            let cum = cumulativeArcLengths(points)
            let trimmedLen = trimCount - 1 < cum.count ? cum[trimCount - 1] : 0.0
            if trimmedLen < 18.0 {
                let relaxedCos = cos(Float(140.0 * .pi / 180.0))
                var extended = trimCount
                for k in trimCount..<points.count {
                    let sdx = Float(points[k].x - points[k - 1].x)
                    let sdy = Float(points[k].y - points[k - 1].y)
                    let sLen = hypot(sdx, sdy)
                    if sLen > 1e-3 {
                        let cosAng = (sdx / sLen) * forkTangentX + (sdy / sLen) * forkTangentY
                        if cosAng < relaxedCos {
                            break
                        }
                    }
                    extended = k + 1
                    if (extended - 1 < cum.count) && cum[extended - 1] >= 22.0 {
                        break
                    }
                }
                trimCount = extended
            }
        }
        return trimCount
    }

    /// Ensures bridge piers only spawn on genuinely elevated decks (`z >= 3.2m`)
    /// and NEVER impale a lower roadway passing within horizontal `4.5m`.
    public static func isBridgePierSafe(
        atXY point: CGPoint,
        deckZ: Float,
        allSegments: [SHJunction3DSegmentElevationProfile]
    ) -> Bool {
        guard deckZ >= 3.2 else { return false }
        for seg in allSegments where seg.points.count >= 2 {
            let segZ = resolvedSegmentZ(pointsCount: seg.points.count, localZ: seg.zValues, isElevated: seg.isElevated, isTunnel: false)
            if let hitZ = nearestZWithinRadius(point: point, radius: 4.5, polyline: seg.points, zValues: segZ),
               hitZ < deckZ - 1.5 {
                return false
            }
        }
        return true
    }

    public static func minDistanceToPolyline2D(_ target: CGPoint, polyline: [CGPoint]) -> Float {
        guard target.x.isFinite && target.y.isFinite else {
            return .greatestFiniteMagnitude
        }
        guard polyline.count >= 2 else {
            if let first = polyline.first, first.x.isFinite && first.y.isFinite {
                let d = Float(hypot(target.x - first.x, target.y - first.y))
                return d.isFinite ? d : .greatestFiniteMagnitude
            }
            return .greatestFiniteMagnitude
        }
        let tx = Float(target.x)
        let ty = Float(target.y)
        var bestD2: Float = .greatestFiniteMagnitude
        for i in 0..<(polyline.count - 1) {
            let ax = Float(polyline[i].x)
            let ay = Float(polyline[i].y)
            let bx = Float(polyline[i + 1].x)
            let by = Float(polyline[i + 1].y)
            guard ax.isFinite && ay.isFinite && bx.isFinite && by.isFinite else { continue }
            let vx = bx - ax
            let vy = by - ay
            let len2 = vx * vx + vy * vy
            guard len2.isFinite else { continue }
            let t: Float
            if len2 > 1e-6 {
                let rawT = ((tx - ax) * vx + (ty - ay) * vy) / len2
                t = rawT.isFinite ? min(max(rawT, 0.0), 1.0) : 0.0
            } else {
                t = 0.0
            }
            let px = ax + vx * t
            let py = ay + vy * t
            let d2 = (tx - px) * (tx - px) + (ty - py) * (ty - py)
            if d2.isFinite && d2 < bestD2 { bestD2 = d2 }
        }
        let d = bestD2.isFinite ? sqrt(bestD2) : .greatestFiniteMagnitude
        return d.isFinite ? d : .greatestFiniteMagnitude
    }

    private static func nearestZWithinRadius(
        point: CGPoint,
        radius: Float,
        polyline: [CGPoint],
        zValues: [Float]
    ) -> Float? {
        guard polyline.count >= 2, zValues.count == polyline.count,
              point.x.isFinite && point.y.isFinite && radius.isFinite && radius >= 0.0 else {
            return nil
        }
        let r2 = radius * radius
        let tx = Float(point.x)
        let ty = Float(point.y)
        var bestD2: Float = r2
        var bestZ: Float? = nil

        for i in 0..<(polyline.count - 1) {
            let ax = Float(polyline[i].x)
            let ay = Float(polyline[i].y)
            let bx = Float(polyline[i + 1].x)
            let by = Float(polyline[i + 1].y)
            guard ax.isFinite && ay.isFinite && bx.isFinite && by.isFinite else { continue }
            let vx = bx - ax
            let vy = by - ay
            let len2 = vx * vx + vy * vy
            guard len2.isFinite else { continue }
            let t: Float
            if len2 > 1e-6 {
                let rawT = ((tx - ax) * vx + (ty - ay) * vy) / len2
                t = rawT.isFinite ? min(max(rawT, 0.0), 1.0) : 0.0
            } else {
                t = 0.0
            }
            let px = ax + vx * t
            let py = ay + vy * t
            let d2 = (tx - px) * (tx - px) + (ty - py) * (ty - py)
            if d2.isFinite && d2 <= bestD2 {
                let z0 = zValues[i].isFinite ? zValues[i] : 0.0
                let z1 = zValues[i + 1].isFinite ? zValues[i + 1] : z0
                let candZ = z0 + (z1 - z0) * t
                if candZ.isFinite {
                    bestD2 = d2
                    bestZ = candZ
                }
            }
        }
        return bestZ
    }

    /// Returns `true` when a non-active roadway segment physically connects to or crosses the current
    /// junction on the same vertical level (`|nearestZToFork - forkZ| < 2.0m`, not another vertical layer) —
    /// either as a competing fork branch or passing within `<= 38.0m` of `forkAnchor` (wide-median cross-streets,
    /// roundabout rings, T/Y legs).
    public static func isSegmentConnectedToJunction(
        segmentPoints: [CGPoint],
        segmentZ: [Float],
        isCompetingFork: Bool,
        forkAnchor: CGPoint,
        forkZ: Float,
        isOtherVerticalLayer: Bool = false
    ) -> Bool {
        guard !isOtherVerticalLayer, segmentPoints.count >= 2 else { return false }
        let distToFork = minDistanceToPolyline2D(forkAnchor, polyline: segmentPoints)
        guard isCompetingFork || distToFork <= 38.0 else { return false }
        let safeZ = resolvedSegmentZ(
            pointsCount: segmentPoints.count,
            localZ: segmentZ,
            isElevated: false,
            isTunnel: false
        )
        let nearestZ = nearestElevationOnPolyline(to: forkAnchor, polyline: segmentPoints, zValues: safeZ)
        return nearestZ.isFinite && forkZ.isFinite && Swift.abs(nearestZ - forkZ) < 2.0
    }

    private static func nearestElevationOnPolyline(
        to point: CGPoint,
        polyline: [CGPoint],
        zValues: [Float]
    ) -> Float {
        guard polyline.count >= 2, zValues.count == polyline.count,
              point.x.isFinite && point.y.isFinite else {
            let z = zValues.first ?? 0.0
            return z.isFinite ? z : 0.0
        }
        let tx = Float(point.x)
        let ty = Float(point.y)
        var bestD2: Float = .greatestFiniteMagnitude
        var bestZ: Float = zValues[0].isFinite ? zValues[0] : 0.0

        for i in 0..<(polyline.count - 1) {
            let ax = Float(polyline[i].x)
            let ay = Float(polyline[i].y)
            let bx = Float(polyline[i + 1].x)
            let by = Float(polyline[i + 1].y)
            guard ax.isFinite && ay.isFinite && bx.isFinite && by.isFinite else { continue }
            let vx = bx - ax
            let vy = by - ay
            let len2 = vx * vx + vy * vy
            guard len2.isFinite else { continue }
            let t: Float
            if len2 > 1e-6 {
                let rawT = ((tx - ax) * vx + (ty - ay) * vy) / len2
                t = rawT.isFinite ? min(max(rawT, 0.0), 1.0) : 0.0
            } else {
                t = 0.0
            }
            let px = ax + vx * t
            let py = ay + vy * t
            let d2 = (tx - px) * (tx - px) + (ty - py) * (ty - py)
            if d2.isFinite && d2 < bestD2 {
                let z0 = zValues[i].isFinite ? zValues[i] : 0.0
                let z1 = zValues[i + 1].isFinite ? zValues[i + 1] : z0
                let candZ = z0 + (z1 - z0) * t
                if candZ.isFinite {
                    bestD2 = d2
                    bestZ = candZ
                }
            }
        }
        return bestZ
    }

    // MARK: - 3D-to-2D Perspective Projection & Non-Occluding Road-Side Label Layout

    /// Projects a heading-up local 3D point `(x, y, z)` (`+X` right, `+Y` ahead, `+Z` up) into SwiftUI 2D
    /// card coordinates matching `SCNCamera(projectionDirection: .vertical)` + `SCNNode.look(at:up:(0,1,0):localFront:(0,0,-1))`.
    /// Returns `nil` when inputs are non-finite, view direction is degenerate, or depth lies outside `8.0...125.0m`.
    public static func projectLocalPointToScreen(
        x: Float,
        y: Float,
        z: Float,
        pose: SHJunction3DCameraPose,
        viewSize: CGSize,
        fovDegrees: CGFloat = defaultCameraFovDegrees
    ) -> (point: CGPoint, depth: Float)? {
        projectLocalPointToScreenInternal(
            x: x,
            y: y,
            z: z,
            pose: pose,
            viewSize: viewSize,
            fovDegrees: fovDegrees,
            minDepth: 8.0,
            maxDepth: 125.0
        )
    }

    private static func projectLocalPointToScreenInternal(
        x: Float,
        y: Float,
        z: Float,
        pose: SHJunction3DCameraPose,
        viewSize: CGSize,
        fovDegrees: CGFloat,
        minDepth: Float,
        maxDepth: Float
    ) -> (point: CGPoint, depth: Float)? {
        guard x.isFinite, y.isFinite, z.isFinite,
              viewSize.width.isFinite, viewSize.height.isFinite,
              viewSize.width > 1.0, viewSize.height > 1.0,
              fovDegrees.isFinite, fovDegrees > 1.0, fovDegrees < 175.0,
              pose.sceneEyeX.isFinite, pose.sceneEyeY.isFinite, pose.sceneEyeZ.isFinite,
              pose.sceneLookAtX.isFinite, pose.sceneLookAtY.isFinite, pose.sceneLookAtZ.isFinite else {
            return nil
        }

        let p = localToSceneKit(x: x, y: y, z: z)
        let fxRaw = pose.sceneLookAtX - pose.sceneEyeX
        let fyRaw = pose.sceneLookAtY - pose.sceneEyeY
        let fzRaw = pose.sceneLookAtZ - pose.sceneEyeZ
        let fLen = sqrt(fxRaw * fxRaw + fyRaw * fyRaw + fzRaw * fzRaw)
        guard fLen.isFinite, fLen > 1e-4 else { return nil }
        let fx = fxRaw / fLen
        let fy = fyRaw / fLen
        let fz = fzRaw / fLen

        // Right = normalize(F x (0, 1, 0)) = normalize((-fz, 0, fx))
        let rxRaw = -fz
        let rzRaw = fx
        let rLen = hypot(rxRaw, rzRaw)
        guard rLen.isFinite, rLen > 1e-4 else { return nil }
        let rx = rxRaw / rLen
        let ry: Float = 0.0
        let rz = rzRaw / rLen

        // True camera up = R x F (right-handed orthonormal basis matching SCNNode.look)
        let ux = ry * fz - rz * fy
        let uy = rz * fx - rx * fz
        let uz = rx * fy - ry * fx

        let dx = p.x - pose.sceneEyeX
        let dy = p.y - pose.sceneEyeY
        let dz = p.z - pose.sceneEyeZ

        let depth = dx * fx + dy * fy + dz * fz
        guard depth.isFinite, depth >= minDepth, depth <= maxDepth else { return nil }

        let camX = dx * rx + dy * ry + dz * rz
        let camY = dx * ux + dy * uy + dz * uz

        let fovRad = Double(fovDegrees) * .pi / 180.0
        let tanHalfV = tan(fovRad * 0.5)
        guard tanHalfV.isFinite, tanHalfV > 1e-5 else { return nil }
        let aspect = Double(viewSize.width) / Double(viewSize.height)
        let tanHalfH = tanHalfV * aspect
        guard tanHalfH.isFinite, tanHalfH > 1e-5 else { return nil }

        let ndcX = Double(camX) / (Double(depth) * tanHalfH)
        let ndcY = Double(camY) / (Double(depth) * tanHalfV)
        let screenX = (0.5 + 0.5 * ndcX) * Double(viewSize.width)
        let screenY = (0.5 - 0.5 * ndcY) * Double(viewSize.height)
        guard screenX.isFinite, screenY.isFinite else { return nil }

        return (point: CGPoint(x: screenX, y: screenY), depth: depth)
    }

    /// Computes subtle, strictly non-occluding 2D road-name labels positioned outside roadway pavement,
    /// avoiding all 4 HUD chrome zones, card safe margins (`>= 8pt`), and inter-label overlaps.
    public static func computeProjectedRoadLabels(
        payload: SHJunctionFallbackPayload,
        geometry: SHJunctionLocalGeometry,
        viewSize: CGSize,
        isLandscape: Bool,
        hasBottomLeftBadge: Bool,
        laneCount: UInt8
    ) -> [SHJunction3DRoadLabel] {
        guard viewSize.width.isFinite, viewSize.height.isFinite,
              viewSize.width >= 80.0, viewSize.height >= 48.0,
              geometry.activeRoutePoints.count >= 2 else {
            return []
        }

        let maxLabels: Int
        if viewSize.height < 115.0 {
            maxLabels = 1
        } else if viewSize.height < 200.0 {
            maxLabels = 2
        } else {
            maxLabels = 3
        }

        let effectiveFov = effectiveVerticalFovDegrees(for: viewSize)
        let cutInPt = cutInLocalPoint(payload: payload, geometry: geometry)
        let pose = computeFirstPersonCameraPose(
            geometry: geometry,
            userLocalPoint: nil,
            cutInLocalPoint: cutInPt,
            isExplicitTurnManeuver: isExplicitTurnManeuver(payload.maneuver),
            maneuver: payload.maneuver
        )
        let routePts = geometry.activeRoutePoints
        let routeZ = resolvedActiveRouteZ(for: geometry)
        let routeCum = cumulativeArcLengths(routePts)
        let totalLen = routeCum.last ?? 0.0
        guard totalLen > 4.0 else { return [] }

        let forkAnchor = primaryForkPoint(in: geometry.forkPoints)
        let sFork = projectPointOntoPolyline(forkAnchor, polyline: routePts, cumulativeLengths: routeCum).arcMeters
        let forkSample = samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: sFork)
        let forkZ = forkSample.z
        let turnAngleDeg = turnAngleDegreesAtFork(points: routePts, cumulativeLengths: routeCum, sFork: sFork)
        let isSharpTurn = (turnAngleDeg >= 50.0) || isExplicitTurnManeuver(payload.maneuver)

        let appSample = samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: max(0.0, sFork - 4.0))
        let exitDirSample = samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: min(totalLen, sFork + 16.0))
        let appTx = appSample.tx
        let appTy = appSample.ty

        // Infer approach lane count & post-fork ramp status consistently with 3D roadway builder
        var inferredApproachLanes = 0
        var inferredExitLanes = 0
        var fallbackMaxActiveLanes = 0
        var activePostForkIsRamp = false
        var explicitAppSegLanes = 0
        var explicitExitSegLanes = 0
        var longExpAppSegLanes = 0
        var longInfAppLanes = 0
        for seg in geometry.segments where seg.isOnActiveRoute && seg.points.count >= 2 {
            let segLanes = seg.laneCount > 0
                ? max(1, min(6, Int(seg.laneCount)))
                : inferredLaneCount(
                    frc: seg.frc,
                    widthLevel: seg.widthDecimeters,
                    isRamp: seg.isRamp,
                    roadForm: seg.roadForm
                )
            fallbackMaxActiveLanes = max(fallbackMaxActiveLanes, segLanes)
            guard let pFirst = seg.points.first, let pLast = seg.points.last else { continue }
            let s0 = projectPointOntoPolyline(pFirst, polyline: routePts, cumulativeLengths: routeCum).arcMeters
            let s1 = projectPointOntoPolyline(pLast, polyline: routePts, cumulativeLengths: routeCum).arcMeters
            let minS = min(s0, s1)
            let maxS = max(s0, s1)
            let preOverlap = max(Float(0.0), min(maxS, sFork) - max(minS, sFork - 55.0))
            if minS < sFork - 0.5 && maxS > sFork - 55.0 && seg.roadForm != 1 {
                inferredApproachLanes = max(inferredApproachLanes, segLanes)
                if seg.laneCount > 0 {
                    explicitAppSegLanes = max(explicitAppSegLanes, max(1, min(6, Int(seg.laneCount))))
                }
                if preOverlap >= 6.5 {
                    longInfAppLanes = max(longInfAppLanes, segLanes)
                    if seg.laneCount > 0 {
                        longExpAppSegLanes = max(longExpAppSegLanes, max(1, min(6, Int(seg.laneCount))))
                    }
                }
            }
            if maxS > sFork + 1.5 && minS < sFork + 25.0 {
                inferredExitLanes = max(inferredExitLanes, segLanes)
                if seg.laneCount > 0 {
                    explicitExitSegLanes = max(explicitExitSegLanes, max(1, min(6, Int(seg.laneCount))))
                }
                if seg.isRamp {
                    activePostForkIsRamp = true
                }
            }
        }
        let effExpApp = longExpAppSegLanes > 0 ? longExpAppSegLanes : explicitAppSegLanes
        let effInfApp = longInfAppLanes > 0 ? longInfAppLanes : inferredApproachLanes
        let knownPayloadLanes = max(Int(payload.laneCount), Int(payload.physicalLaneCount))
        let approachLaneCount: Int = knownPayloadLanes > 0
            ? max(1, min(6, knownPayloadLanes))
            : (effExpApp > 0
                ? effExpApp
                : (effInfApp > 0 ? effInfApp : max(1, fallbackMaxActiveLanes > 0 ? fallbackMaxActiveLanes : 2)))
        let resolvedExitSegLanes = explicitExitSegLanes > 0 ? explicitExitSegLanes : inferredExitLanes
        let isRoundaboutLabelManeuver = (payload.maneuver == .enterRoundabout) || geometry.segments.contains {
            !$0.isOtherVerticalLayer && $0.roadForm == 1 && minDistanceToPolyline2D(forkAnchor, polyline: $0.points) <= 18.0
        }
        let effectiveSharpTurn = isSharpTurn || isRoundaboutLabelManeuver
        let recAppOffsetHint = guidanceCenterOffset(
            laneCount: payload.laneCount,
            recommendedLaneMask: payload.recommendedLaneMask,
            roadWidth: Float(approachLaneCount) * standardLaneWidthMeters,
            preferredSideSign: 0.0
        )

        // Locate primary same-level forward competing fork
        struct CompetingBranchInfo {
            let seg: SHJunctionLocalSegment
            let points: [CGPoint]
            let zValues: [Float]
            let cumLen: [Float]
            let startS: Float
            let sideSign: Float
            let inferredLanes: Int
            let minForkDist: Float
            let divAngleDeg: Float
        }
        var competingBranches: [CompetingBranchInfo] = []
        if !effectiveSharpTurn {
            for seg in geometry.segments where seg.isCompetingFork && !seg.isOnActiveRoute && !seg.isOtherVerticalLayer && seg.roadForm != 1 && seg.points.count >= 2 {
                var segPts = seg.points
                var segZ = resolvedZ(for: seg)
                if let first = segPts.first, let last = segPts.last {
                    let dFirst = hypot(first.x - forkAnchor.x, first.y - forkAnchor.y)
                    let dLast = hypot(last.x - forkAnchor.x, last.y - forkAnchor.y)
                    if dLast + 2.0 < dFirst {
                        segPts.reverse()
                        segZ.reverse()
                    }
                }
                let nearestZ = nearestElevationOnPolyline(to: forkAnchor, polyline: segPts, zValues: segZ)
                guard Swift.abs(nearestZ - forkZ) <= 3.5 else { continue }

                let compCum = cumulativeArcLengths(segPts)
                var minForkDist: Float = .greatestFiniteMagnitude
                var closestIdx = 0
                var maxProjS: Float = -1e6
                var wLatSum: Float = 0.0
                var wSum: Float = 0.0
                for (k, pt) in segPts.enumerated() {
                    let dFork = Float(hypot(pt.x - forkAnchor.x, pt.y - forkAnchor.y))
                    if dFork < minForkDist {
                        minForkDist = dFork
                        closestIdx = k
                    }
                    let projS = projectPointOntoPolyline(pt, polyline: routePts, cumulativeLengths: routeCum).arcMeters
                    if projS > maxProjS { maxProjS = projS }
                    if projS >= sFork + 6.0 && projS <= min(totalLen, sFork + 85.0) {
                        let actS = samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: projS)
                        let lat = (Float(pt.x) - actS.x) * actS.ty + (Float(pt.y) - actS.y) * (-actS.tx)
                        let w = min(Float(40.0), max(Float(1.0), projS - sFork))
                        wLatSum += lat * w
                        wSum += w
                    }
                }
                let startS = closestIdx < compCum.count ? compCum[closestIdx] : 0.0
                let probeS = min(compCum.last ?? startS, startS + 18.0)
                let pStart = samplePolyline3D(points: segPts, zValues: segZ, cumulativeLengths: compCum, atArcMeters: startS)
                let pProbe = samplePolyline3D(points: segPts, zValues: segZ, cumulativeLengths: compCum, atArcMeters: probeS)
                let ddx = pProbe.x - pStart.x
                let ddy = pProbe.y - pStart.y
                let dLen = hypot(ddx, ddy)
                let divAngleDeg: Float
                if dLen > 1.0 {
                    let dot = min(1.0, max(-1.0, (ddx / dLen) * appTx + (ddy / dLen) * appTy))
                    divAngleDeg = acos(dot) * 180.0 / .pi
                } else {
                    divAngleDeg = 90.0
                }
                if minForkDist <= 18.0 && maxProjS >= sFork + 8.0 && divAngleDeg < 50.0 {
                    var side: Float = 1.0
                    if wSum > 0.0 && Swift.abs(wLatSum / wSum) >= 0.35 {
                        side = (wLatSum / wSum) >= 0.0 ? 1.0 : -1.0
                    } else if Swift.abs(recAppOffsetHint) > 0.15 {
                        side = recAppOffsetHint <= 0.0 ? 1.0 : -1.0
                    }
                    let lanes = seg.laneCount > 0
                        ? max(1, min(6, Int(seg.laneCount)))
                        : inferredLaneCount(frc: seg.frc, widthLevel: seg.widthDecimeters, isRamp: seg.isRamp, roadForm: seg.roadForm)
                    competingBranches.append(
                        CompetingBranchInfo(
                            seg: seg,
                            points: segPts,
                            zValues: segZ,
                            cumLen: compCum,
                            startS: startS,
                            sideSign: side,
                            inferredLanes: lanes,
                            minForkDist: minForkDist,
                            divAngleDeg: divAngleDeg
                        )
                    )
                }
            }
            competingBranches.sort { lhs, rhs in
                if Swift.abs(lhs.minForkDist - rhs.minForkDist) > 1.0 {
                    return lhs.minForkDist < rhs.minForkDist
                }
                return lhs.divAngleDeg < rhs.divAngleDeg
            }
        }
        let primaryCompeting = competingBranches.first

        let hasKnownLaneData = shouldDrawLaneDividers(payloadLaneCount: payload.laneCount)
        let layout = resolveForkLaneLayout(
            approachLaneCount: approachLaneCount,
            recommendedLaneMask: hasKnownLaneData ? payload.recommendedLaneMask : 0,
            hasForwardCompetingFork: primaryCompeting != nil,
            competingSide: primaryCompeting?.sideSign ?? 1.0,
            competingInferredLanes: primaryCompeting?.inferredLanes ?? 1,
            activePostForkIsRamp: activePostForkIsRamp,
            explicitExitLanes: resolvedExitSegLanes
        )

        // Apply the exact same `compStartLat` lateral shift as `buildSeamlessCompetingFork` so both
        // competing road-corridor obstacle quads and Priority 2 anchors match the rendered 3D deck.
        let shiftedCompPts: [CGPoint]
        if let comp = primaryCompeting {
            let compStartLat: Float = layout.isSplit
                ? layout.competingStartOffset
                : comp.sideSign * (layout.approachWidth * 0.5 - 0.15)
            let forkRightX = appTy
            let forkRightY = -appTx
            let compStartSample = samplePolyline3D(
                points: comp.points,
                zValues: comp.zValues,
                cumulativeLengths: comp.cumLen,
                atArcMeters: comp.startS
            )
            let targetStartX = forkSample.x + forkRightX * compStartLat
            let targetStartY = forkSample.y + forkRightY * compStartLat
            let compShiftX = CGFloat(targetStartX - compStartSample.x)
            let compShiftY = CGFloat(targetStartY - compStartSample.y)
            shiftedCompPts = comp.points.map { CGPoint(x: $0.x + compShiftX, y: $0.y + compShiftY) }
        } else {
            shiftedCompPts = []
        }

        // Build projected 2D road-corridor obstacle quads for active route + primary competing fork
        var roadCorridors: [ScreenRoadQuad] = []
        roadCorridors.append(
            contentsOf: buildProjectedRoadCorridorQuads(
                points: routePts,
                zValues: routeZ,
                cumLen: routeCum,
                startS: max(0.0, sFork - 34.0),
                endS: min(totalLen, sFork + 64.0),
                stepS: 3.0,
                latCenterAtS: { s in s < sFork ? 0.0 : layout.exitCenterOffset },
                halfWidthAtS: { s in (s < sFork ? layout.approachWidth : layout.exitWidth) * 0.5 },
                pose: pose,
                viewSize: viewSize,
                fovDegrees: effectiveFov
            )
        )
        if let comp = primaryCompeting, let compTotal = comp.cumLen.last, compTotal > 2.0, shiftedCompPts.count == comp.points.count {
            let compHalfW = layout.competingWidth * 0.5
            roadCorridors.append(
                contentsOf: buildProjectedRoadCorridorQuads(
                    points: shiftedCompPts,
                    zValues: comp.zValues,
                    cumLen: comp.cumLen,
                    startS: comp.startS,
                    endS: min(compTotal, comp.startS + 64.0),
                    stepS: 3.0,
                    latCenterAtS: { _ in 0.0 },
                    halfWidthAtS: { _ in compHalfW },
                    pose: pose,
                    viewSize: viewSize,
                    fovDegrees: effectiveFov
                )
            )
        }

        // 4 HUD Exclusion Zones (each expanded by 4pt buffer) + 8pt card perimeter inset
        let w = viewSize.width
        let h = viewSize.height
        let safeBounds = CGRect(x: 8.0, y: 8.0, width: max(0.0, w - 16.0), height: max(0.0, h - 16.0))
        guard safeBounds.width > 20.0, safeBounds.height > 16.0 else { return [] }

        var hudExclusionRects: [CGRect] = [
            // Top-left distance pill + expand button
            CGRect(x: 0.0, y: 0.0, width: min(w * 0.58, 178.0), height: isLandscape ? 36.0 : 42.0).insetBy(dx: -4.0, dy: -4.0),
            // Top-right close X button
            CGRect(x: w - 48.0, y: 0.0, width: 48.0, height: 48.0).insetBy(dx: -4.0, dy: -4.0),
            // Bottom-center resize handle
            CGRect(x: w * 0.5 - 66.0, y: h - 32.0, width: 132.0, height: 32.0).insetBy(dx: -4.0, dy: -4.0)
        ]
        if hasBottomLeftBadge {
            let blH: CGFloat = isLandscape ? 48.0 : 58.0
            let blW: CGFloat = min(w * 0.65, CGFloat(max(4, Int(laneCount))) * 24.0 + 36.0)
            hudExclusionRects.append(
                CGRect(x: 0.0, y: h - blH, width: blW, height: blH).insetBy(dx: -4.0, dy: -4.0)
            )
        }

        var placedLabels: [SHJunction3DRoadLabel] = []
        var placedRects: [CGRect] = []
        var usedNormalizedNames: Set<String> = []

        struct RoadLabelAnchor {
            let centerX: Float
            let centerY: Float
            let centerZ: Float
            let outX: Float
            let outY: Float
            let halfWidth: Float
        }

        func tryPlaceCandidate(
            id: String,
            cleanedName: String,
            isPrimaryRoute: Bool,
            anchors: [RoadLabelAnchor],
            extraCorridors: [ScreenRoadQuad] = [],
            requiredScreenSide: (forkScreenX: CGFloat, exitScreenDx: CGFloat)? = nil
        ) -> Bool {
            guard placedLabels.count < maxLabels else { return false }
            let normKey = normalizedRoadLabelKey(cleanedName)
            guard !normKey.isEmpty, !usedNormalizedNames.contains(normKey) else { return false }

            let displayText = truncateRoadLabelText(cleanedName)
            let estSize = estimateRoadLabelSize(text: displayText, isPrimaryRoute: isPrimaryRoute, isLandscape: isLandscape)
            let margins: [Float] = [2.8, 4.4, 6.2]

            for anchor in anchors {
                for margin in margins {
                    let curbX = anchor.centerX + anchor.outX * anchor.halfWidth
                    let curbY = anchor.centerY + anchor.outY * anchor.halfWidth
                    let curbZ = anchor.centerZ + 0.12

                    let offX = anchor.centerX + anchor.outX * (anchor.halfWidth + margin)
                    let offY = anchor.centerY + anchor.outY * (anchor.halfWidth + margin)
                    let offZ = anchor.centerZ + 0.12

                    guard let projAnchor = projectLocalPointToScreen(
                        x: offX,
                        y: offY,
                        z: offZ,
                        pose: pose,
                        viewSize: viewSize,
                        fovDegrees: effectiveFov
                    ) else {
                        continue
                    }

                    let dir2D: CGPoint = {
                        if let projCurb = projectLocalPointToScreenInternal(
                            x: curbX,
                            y: curbY,
                            z: curbZ,
                            pose: pose,
                            viewSize: viewSize,
                            fovDegrees: effectiveFov,
                            minDepth: 1.5,
                            maxDepth: 145.0
                        ) {
                            let vx = projAnchor.point.x - projCurb.point.x
                            let vy = projAnchor.point.y - projCurb.point.y
                            let len = hypot(vx, vy)
                            if len.isFinite && len > 0.25 {
                                return CGPoint(x: vx / len, y: vy / len)
                            }
                        }
                        let len = hypot(CGFloat(anchor.outX), CGFloat(-anchor.outY))
                        if len > 1e-3 {
                            return CGPoint(x: CGFloat(anchor.outX) / len, y: CGFloat(-anchor.outY) / len)
                        }
                        return CGPoint(x: 1.0, y: 0.0)
                    }()

                    var candidateCenters: [CGPoint] = [
                        // Primary: inner edge sits cleanly outside the curb, extending outward into open space
                        CGPoint(
                            x: projAnchor.point.x + dir2D.x * (estSize.width * 0.5 + 2.0),
                            y: projAnchor.point.y + dir2D.y * (estSize.height * 0.5 + 2.0)
                        ),
                        // Secondary: slightly further outward along the road normal
                        CGPoint(
                            x: projAnchor.point.x + dir2D.x * (estSize.width * 0.5 + 8.0),
                            y: projAnchor.point.y + dir2D.y * (estSize.height * 0.5 + 8.0)
                        )
                    ]
                    if Swift.abs(dir2D.x) >= 0.25 {
                        let sx: CGFloat = dir2D.x >= 0.0 ? 1.0 : -1.0
                        candidateCenters.append(
                            CGPoint(x: projAnchor.point.x + sx * (estSize.width * 0.5 + 3.0), y: projAnchor.point.y)
                        )
                    }
                    if Swift.abs(dir2D.y) < 0.75 {
                        candidateCenters.append(
                            CGPoint(
                                x: projAnchor.point.x + dir2D.x * (estSize.width * 0.5 + 3.0),
                                y: projAnchor.point.y - 10.0
                            )
                        )
                        candidateCenters.append(
                            CGPoint(
                                x: projAnchor.point.x + dir2D.x * (estSize.width * 0.5 + 3.0),
                                y: projAnchor.point.y + 10.0
                            )
                        )
                    }

                    for center in candidateCenters {
                        guard center.x.isFinite, center.y.isFinite else { continue }
                        if let reqSide = requiredScreenSide {
                            let labelDx = center.x - reqSide.forkScreenX
                            if labelDx * reqSide.exitScreenDx < -2.0 {
                                continue
                            }
                        }
                        let rect = CGRect(
                            x: center.x - estSize.width * 0.5,
                            y: center.y - estSize.height * 0.5,
                            width: estSize.width,
                            height: estSize.height
                        )
                        guard safeBounds.contains(rect) else { continue }
                        if hudExclusionRects.contains(where: { $0.intersects(rect) }) { continue }
                        if placedRects.contains(where: { $0.insetBy(dx: -6.0, dy: -4.0).intersects(rect) }) { continue }
                        if rectIntersectsRoadCorridors(rect, corridors: roadCorridors) { continue }
                        if !extraCorridors.isEmpty && rectIntersectsRoadCorridors(rect, corridors: extraCorridors) { continue }

                        placedRects.append(rect)
                        usedNormalizedNames.insert(normKey)
                        placedLabels.append(
                            SHJunction3DRoadLabel(
                                id: id,
                                text: displayText,
                                position: center,
                                estimatedSize: estSize,
                                isPrimaryRoute: isPrimaryRoute
                            )
                        )
                        return true
                    }
                }
            }
            return false
        }

        // Roundabout-specific label attribution guard (strictly gated to `roadForm == 1` or `.enterRoundabout`
        // so non-roundabout Y-forks E02/E06/E08 and underpasses remain 100% untouched).
        let isRoundaboutLabelContext = (payload.maneuver == .enterRoundabout) ||
            (primaryCompeting?.seg.roadForm == 1) ||
            competingBranches.contains { $0.seg.roadForm == 1 }

        var roundaboutNormNames: Set<String> = []
        if isRoundaboutLabelContext {
            for seg in geometry.segments where seg.roadForm == 1 {
                if let cleaned = cleanRoadLabelName(seg.roadName) {
                    let key = normalizedRoadLabelKey(cleaned)
                    if !key.isEmpty { roundaboutNormNames.insert(key) }
                }
            }
        }

        // Priority 1: Primary active-route exit road name
        var roundaboutExitStartS: Float? = nil
        let primaryRoadName: String? = {
            if isRoundaboutLabelContext {
                // Prefer the named exit road leaving the roundabout within <= 40m of sFork
                var bestExitName: String? = nil
                var bestExitS: Float = .greatestFiniteMagnitude
                for seg in geometry.segments where seg.isOnActiveRoute && seg.roadForm != 1 && seg.points.count >= 2 {
                    guard let cleaned = cleanRoadLabelName(seg.roadName) else { continue }
                    let normKey = normalizedRoadLabelKey(cleaned)
                    guard !normKey.isEmpty, !roundaboutNormNames.contains(normKey),
                          let pFirst = seg.points.first, let pLast = seg.points.last else { continue }
                    let s0 = projectPointOntoPolyline(pFirst, polyline: routePts, cumulativeLengths: routeCum).arcMeters
                    let s1 = projectPointOntoPolyline(pLast, polyline: routePts, cumulativeLengths: routeCum).arcMeters
                    let maxS = max(s0, s1)
                    let minS = min(s0, s1)
                    if maxS > sFork + 2.0 && minS <= sFork + 40.0 {
                        let scoreS = max(sFork, minS)
                        if scoreS < bestExitS {
                            bestExitS = scoreS
                            bestExitName = cleaned
                        }
                    }
                }
                if let bestExitName {
                    roundaboutExitStartS = bestExitS
                    return bestExitName
                }
                if let payloadCleaned = cleanRoadLabelName(payload.roadName) {
                    let payloadKey = normalizedRoadLabelKey(payloadCleaned)
                    if !payloadKey.isEmpty && !roundaboutNormNames.contains(payloadKey) {
                        return payloadCleaned
                    }
                }
            }
            var bestPostForkName: String? = nil
            var bestPostForkS: Float = .greatestFiniteMagnitude
            for seg in geometry.segments where seg.isOnActiveRoute && seg.points.count >= 2 {
                guard let cleaned = cleanRoadLabelName(seg.roadName),
                      let pFirst = seg.points.first, let pLast = seg.points.last else { continue }
                let s0 = projectPointOntoPolyline(pFirst, polyline: routePts, cumulativeLengths: routeCum).arcMeters
                let s1 = projectPointOntoPolyline(pLast, polyline: routePts, cumulativeLengths: routeCum).arcMeters
                let maxS = max(s0, s1)
                let minS = min(s0, s1)
                if maxS > sFork + 2.0 {
                    let scoreS = max(sFork, minS)
                    if scoreS < bestPostForkS {
                        bestPostForkS = scoreS
                        bestPostForkName = cleaned
                    }
                }
            }
            return bestPostForkName ?? cleanRoadLabelName(payload.roadName)
        }()

        if let primaryName = primaryRoadName {
            let primaryArcs: [Float]
            let sideSigns: [Float]
            var requiredScreenSide: (forkScreenX: CGFloat, exitScreenDx: CGFloat)? = nil
            if isRoundaboutLabelContext {
                let exitProbeS = min(totalLen - 1.0, max(sFork + 12.0, sFork + 24.0))
                let exitSample = samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: exitProbeS)
                let projFork = projectLocalPointToScreen(
                    x: forkSample.x,
                    y: forkSample.y,
                    z: forkSample.z + 0.12,
                    pose: pose,
                    viewSize: viewSize,
                    fovDegrees: effectiveFov
                )
                let projExit = projectLocalPointToScreen(
                    x: exitSample.x,
                    y: exitSample.y,
                    z: exitSample.z + 0.12,
                    pose: pose,
                    viewSize: viewSize,
                    fovDegrees: effectiveFov
                )
                let baseExitS = max(sFork + 14.0, (roundaboutExitStartS ?? sFork) + 6.0)
                primaryArcs = [baseExitS, sFork + 24.0, sFork + 18.0, sFork + 30.0, sFork + 12.0]
                if let pf = projFork, let pe = projExit, Swift.abs(pe.point.x - pf.point.x) > 4.0 {
                    let dx = pe.point.x - pf.point.x
                    let exitScreenSign: Float = dx >= 0.0 ? 1.0 : -1.0
                    sideSigns = [exitScreenSign]
                    requiredScreenSide = (forkScreenX: pf.point.x, exitScreenDx: dx)
                } else if let rbComp = competingBranches.first(where: { $0.seg.roadForm == 1 }) {
                    sideSigns = [-rbComp.sideSign]
                } else if let comp = primaryCompeting {
                    sideSigns = [-comp.sideSign]
                } else {
                    sideSigns = [1.0, -1.0]
                }
            } else if isSharpTurn {
                // 90° turn: push strictly to the outer convex side of the bend (never the inner corner)
                let turnCross = appTx * exitDirSample.ty - appTy * exitDirSample.tx
                let outerSide: Float = turnCross >= 0.0 ? 1.0 : -1.0
                primaryArcs = [sFork + 14.0, sFork + 18.0, sFork + 10.0, sFork + 24.0]
                sideSigns = [outerSide]
            } else if let comp = primaryCompeting {
                // Y-fork: push strictly away from the competing fork branch
                primaryArcs = [sFork + 18.0, sFork + 12.0, sFork + 26.0, sFork + 32.0]
                sideSigns = [-comp.sideSign]
            } else {
                // Straight / gentle curve without competing fork: try outer right then left
                primaryArcs = [sFork + 18.0, sFork + 12.0, sFork + 26.0]
                sideSigns = [1.0, -1.0]
            }

            var anchors: [RoadLabelAnchor] = []
            let exitHalfW = layout.exitWidth * 0.5
            for sideSign in sideSigns {
                for rawS in primaryArcs {
                    guard rawS <= totalLen - 1.5 else { continue }
                    let s = min(totalLen - 1.0, max(sFork + 4.0, rawS))
                    let sample = samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: s)
                    let rx = sample.ty
                    let ry = -sample.tx
                    let cx = sample.x + rx * layout.exitCenterOffset
                    let cy = sample.y + ry * layout.exitCenterOffset
                    anchors.append(
                        RoadLabelAnchor(
                            centerX: cx,
                            centerY: cy,
                            centerZ: sample.z,
                            outX: rx * sideSign,
                            outY: ry * sideSign,
                            halfWidth: exitHalfW
                        )
                    )
                }
            }
            _ = tryPlaceCandidate(
                id: "primary-\(normalizedRoadLabelKey(primaryName))",
                cleanedName: primaryName,
                isPrimaryRoute: true,
                anchors: anchors,
                requiredScreenSide: requiredScreenSide
            )
        }

        // Priority 2: Primary forward competing fork road name (and roundabout ring secondary label without blue dot)
        if placedLabels.count < maxLabels {
            let candidatesForP2: [CompetingBranchInfo] = {
                if isRoundaboutLabelContext {
                    return competingBranches.sorted { lhs, rhs in
                        let lRing = lhs.seg.roadForm == 1 ? 0 : 1
                        let rRing = rhs.seg.roadForm == 1 ? 0 : 1
                        if lRing != rRing { return lRing < rRing }
                        return lhs.minForkDist < rhs.minForkDist
                    }
                }
                return primaryCompeting.map { [$0] } ?? []
            }()

            for comp in candidatesForP2 {
                guard placedLabels.count < maxLabels else { break }
                guard let compName = cleanRoadLabelName(comp.seg.roadName),
                      let compTotal = comp.cumLen.last else {
                    continue
                }
                let isPrimaryComp = (comp.seg.id == primaryCompeting?.seg.id)
                let ptsToSample: [CGPoint]
                if isPrimaryComp && shiftedCompPts.count == comp.points.count {
                    ptsToSample = shiftedCompPts
                } else {
                    let compStartLat: Float = comp.sideSign * (layout.approachWidth * 0.5 - 0.15)
                    let forkRightX = appTy
                    let forkRightY = -appTx
                    let compStartSample = samplePolyline3D(
                        points: comp.points,
                        zValues: comp.zValues,
                        cumulativeLengths: comp.cumLen,
                        atArcMeters: comp.startS
                    )
                    let shiftX = CGFloat((forkSample.x + forkRightX * compStartLat) - compStartSample.x)
                    let shiftY = CGFloat((forkSample.y + forkRightY * compStartLat) - compStartSample.y)
                    ptsToSample = comp.points.map { CGPoint(x: $0.x + shiftX, y: $0.y + shiftY) }
                }
                let compHalfW = isPrimaryComp
                    ? layout.competingWidth * 0.5
                    : Float(max(1, min(6, comp.inferredLanes))) * standardLaneWidthMeters * 0.5
                let compArcs: [Float] = [comp.startS + 18.0, comp.startS + 12.0, comp.startS + 26.0, comp.startS + 32.0]
                var anchors: [RoadLabelAnchor] = []
                for rawS in compArcs {
                    guard rawS <= compTotal - 1.0 else { continue }
                    let sample = samplePolyline3D(points: ptsToSample, zValues: comp.zValues, cumulativeLengths: comp.cumLen, atArcMeters: rawS)
                    let rx = sample.ty
                    let ry = -sample.tx
                    anchors.append(
                        RoadLabelAnchor(
                            centerX: sample.x,
                            centerY: sample.y,
                            centerZ: sample.z,
                            outX: rx * comp.sideSign,
                            outY: ry * comp.sideSign,
                            halfWidth: compHalfW
                        )
                    )
                }
                if tryPlaceCandidate(
                    id: "competing-\(comp.seg.id)-\(normalizedRoadLabelKey(compName))",
                    cleanedName: compName,
                    isPrimaryRoute: false,
                    anchors: anchors
                ) {
                    break
                }
            }
        }

        // Priority 3: Same-level connected cross-street major roads (frc <= 5, |dz| <= 3.5m)
        if placedLabels.count < maxLabels {
            var crossCandidates: [(seg: SHJunctionLocalSegment, name: String, zValues: [Float], distToFork: Float)] = []
            for seg in geometry.segments where !seg.isOnActiveRoute && !seg.isOtherVerticalLayer && seg.frc <= 5 && seg.points.count >= 2 {
                if let primaryCompId = primaryCompeting?.seg.id, seg.id == primaryCompId { continue }
                guard let cleaned = cleanRoadLabelName(seg.roadName) else { continue }
                let normKey = normalizedRoadLabelKey(cleaned)
                guard !usedNormalizedNames.contains(normKey) else { continue }

                let segZ = resolvedZ(for: seg)
                guard isSegmentConnectedToJunction(
                    segmentPoints: seg.points,
                    segmentZ: segZ,
                    isCompetingFork: seg.isCompetingFork,
                    forkAnchor: forkAnchor,
                    forkZ: forkZ,
                    isOtherVerticalLayer: seg.isOtherVerticalLayer
                ) else {
                    continue
                }
                let nearestZ = nearestElevationOnPolyline(to: forkAnchor, polyline: seg.points, zValues: segZ)
                guard Swift.abs(nearestZ - forkZ) <= 3.5 else { continue }
                let dist = minDistanceToPolyline2D(forkAnchor, polyline: seg.points)
                crossCandidates.append((seg, cleaned, segZ, dist))
            }

            crossCandidates.sort { lhs, rhs in
                if lhs.seg.frc != rhs.seg.frc {
                    return lhs.seg.frc < rhs.seg.frc
                }
                return lhs.distToFork < rhs.distToFork
            }

            for cand in crossCandidates {
                guard placedLabels.count < maxLabels else { break }
                let segPts = cand.seg.points
                let segZ = cand.zValues
                let segCum = cumulativeArcLengths(segPts)
                guard let segTotal = segCum.last, segTotal >= 8.0 else { continue }
                let segLanes = cand.seg.laneCount > 0
                    ? max(1, min(6, Int(cand.seg.laneCount)))
                    : inferredLaneCount(
                        frc: cand.seg.frc,
                        widthLevel: cand.seg.widthDecimeters,
                        isRamp: cand.seg.isRamp,
                        roadForm: cand.seg.roadForm
                    )
                let segHalfW = Float(segLanes) * standardLaneWidthMeters * 0.5
                let crossS = projectPointOntoPolyline(forkAnchor, polyline: segPts, cumulativeLengths: segCum).arcMeters

                let probeOffsets: [Float] = [14.0, -14.0, 22.0, -22.0, 9.0, -9.0]
                var primarySideAnchors: [RoadLabelAnchor] = []
                var secondarySideAnchors: [RoadLabelAnchor] = []
                for delta in probeOffsets {
                    let s = crossS + delta
                    guard s >= 1.5, s <= segTotal - 1.5 else { continue }
                    let sample = samplePolyline3D(points: segPts, zValues: segZ, cumulativeLengths: segCum, atArcMeters: s)
                    guard Swift.abs(sample.z - forkZ) <= 3.5 else { continue }
                    let rx = sample.ty
                    let ry = -sample.tx
                    // Always push cross-street label to its far side (+Y / approach forward side), never the inner corner
                    let dotRightWithFwd = rx * appTx + ry * appTy
                    let farSign: Float = dotRightWithFwd >= 0.0 ? 1.0 : -1.0
                    primarySideAnchors.append(
                        RoadLabelAnchor(
                            centerX: sample.x,
                            centerY: sample.y,
                            centerZ: sample.z,
                            outX: rx * farSign,
                            outY: ry * farSign,
                            halfWidth: segHalfW
                        )
                    )
                    // When a connected road runs nearly parallel to the approach (e.g. straight-ahead leg at a 90° turn),
                    // keep the opposite outer side as a secondary fallback candidate to improve label placement rate.
                    if Swift.abs(dotRightWithFwd) < 0.3 {
                        secondarySideAnchors.append(
                            RoadLabelAnchor(
                                centerX: sample.x,
                                centerY: sample.y,
                                centerZ: sample.z,
                                outX: rx * (-farSign),
                                outY: ry * (-farSign),
                                halfWidth: segHalfW
                            )
                        )
                    }
                }
                let anchors = primarySideAnchors + secondarySideAnchors

                let crossCorridors = buildProjectedRoadCorridorQuads(
                    points: segPts,
                    zValues: segZ,
                    cumLen: segCum,
                    startS: 0.0,
                    endS: segTotal,
                    stepS: 3.5,
                    latCenterAtS: { _ in 0.0 },
                    halfWidthAtS: { _ in segHalfW },
                    pose: pose,
                    viewSize: viewSize,
                    fovDegrees: effectiveFov
                )

                _ = tryPlaceCandidate(
                    id: "cross-\(cand.seg.id)-\(normalizedRoadLabelKey(cand.name))",
                    cleanedName: cand.name,
                    isPrimaryRoute: false,
                    anchors: anchors,
                    extraCorridors: crossCorridors
                )
            }
        }

        return placedLabels
    }

    // MARK: - Road Label Text, Corridor & Geometry Helpers

    private struct ScreenRoadQuad {
        let p0: CGPoint
        let p1: CGPoint
        let p2: CGPoint
        let p3: CGPoint
        let bounds: CGRect
    }

    private static func cleanRoadLabelName(_ raw: String) -> String? {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{3000}"))
        let trimmed = raw.trimmingCharacters(in: trimSet)
        guard trimmed.count >= 2 else { return nil }
        if trimmed == "目的地" { return nil }
        let isPureDigits = trimmed.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) || (scalar.value >= 0xFF10 && scalar.value <= 0xFF19)
        }
        guard !isPureDigits else { return nil }
        return trimmed
    }

    private static func normalizedRoadLabelKey(_ cleaned: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{3000}"))
        return cleaned
            .components(separatedBy: trimSet)
            .filter { !$0.isEmpty }
            .joined()
            .lowercased()
    }

    private static func containsCJKCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (v >= 0x4E00 && v <= 0x9FFF)
                || (v >= 0x3400 && v <= 0x4DBF)
                || (v >= 0x3040 && v <= 0x30FF)
                || (v >= 0xAC00 && v <= 0xD7AF)
                || (v >= 0xF900 && v <= 0xFAFF)
        }
    }

    private static func truncateRoadLabelText(_ cleaned: String) -> String {
        if containsCJKCharacters(cleaned) {
            return cleaned.count > 13 ? String(cleaned.prefix(12)) + "…" : cleaned
        }
        return cleaned.count > 14 ? String(cleaned.prefix(13)) + "…" : cleaned
    }

    private static func estimateRoadLabelSize(
        text: String,
        isPrimaryRoute: Bool,
        isLandscape: Bool
    ) -> CGSize {
        let fontPt: CGFloat = isLandscape ? 9.5 : 10.0
        var textW: CGFloat = 0.0
        for ch in text {
            if ch == "…" {
                textW += fontPt * 0.90
            } else if ch.unicodeScalars.contains(where: { $0.value > 0x2E7F }) {
                textW += fontPt * 1.05
            } else if ch == "i" || ch == "l" || ch == "1" || ch == "." || ch == " " || ch == "-" || ch == "/" {
                textW += fontPt * 0.42
            } else {
                textW += fontPt * 0.62
            }
        }
        let dotExtra: CGFloat = isPrimaryRoute ? 8.5 : 0.0
        let width = ceil(textW + dotExtra + 13.0)
        let height = ceil(fontPt * 1.35 + 5.0)
        return CGSize(width: width, height: height)
    }

    private static func buildProjectedRoadCorridorQuads(
        points: [CGPoint],
        zValues: [Float],
        cumLen: [Float],
        startS: Float,
        endS: Float,
        stepS: Float,
        latCenterAtS: (Float) -> Float,
        halfWidthAtS: (Float) -> Float,
        pose: SHJunction3DCameraPose,
        viewSize: CGSize,
        fovDegrees: CGFloat
    ) -> [ScreenRoadQuad] {
        guard endS > startS + 0.5, points.count >= 2 else { return [] }
        var quads: [ScreenRoadQuad] = []
        var slices: [(left: CGPoint, right: CGPoint)] = []
        func flushSlices() {
            guard slices.count >= 2 else {
                slices.removeAll(keepingCapacity: true)
                return
            }
            for i in 0..<(slices.count - 1) {
                let p0 = slices[i].left
                let p1 = slices[i].right
                let p2 = slices[i + 1].right
                let p3 = slices[i + 1].left
                let minX = min(min(p0.x, p1.x), min(p2.x, p3.x))
                let maxX = max(max(p0.x, p1.x), max(p2.x, p3.x))
                let minY = min(min(p0.y, p1.y), min(p2.y, p3.y))
                let maxY = max(max(p0.y, p1.y), max(p2.y, p3.y))
                quads.append(
                    ScreenRoadQuad(
                        p0: p0,
                        p1: p1,
                        p2: p2,
                        p3: p3,
                        bounds: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                    )
                )
            }
            slices.removeAll(keepingCapacity: true)
        }

        var s = startS
        while true {
            let clampedS = min(s, endS)
            let sample = samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cumLen, atArcMeters: clampedS)
            let rx = sample.ty
            let ry = -sample.tx
            let latC = latCenterAtS(clampedS)
            let halfW = halfWidthAtS(clampedS) + 0.35
            let lx = sample.x + rx * (latC - halfW)
            let ly = sample.y + ry * (latC - halfW)
            let rxx = sample.x + rx * (latC + halfW)
            let ryy = sample.y + ry * (latC + halfW)
            let pz = sample.z + 0.12

            if let projL = projectLocalPointToScreenInternal(
                x: lx, y: ly, z: pz, pose: pose, viewSize: viewSize,
                fovDegrees: fovDegrees, minDepth: 1.5, maxDepth: 160.0
            ),
               let projR = projectLocalPointToScreenInternal(
                x: rxx, y: ryy, z: pz, pose: pose, viewSize: viewSize,
                fovDegrees: fovDegrees, minDepth: 1.5, maxDepth: 160.0
            ) {
                slices.append((projL.point, projR.point))
            } else {
                flushSlices()
            }
            if clampedS >= endS - 1e-3 { break }
            s += stepS
        }
        flushSlices()
        return quads
    }

    private static func rectIntersectsRoadCorridors(_ rect: CGRect, corridors: [ScreenRoadQuad]) -> Bool {
        let padded = rect.insetBy(dx: -2.5, dy: -2.5)
        let r0 = CGPoint(x: padded.minX, y: padded.minY)
        let r1 = CGPoint(x: padded.maxX, y: padded.minY)
        let r2 = CGPoint(x: padded.maxX, y: padded.maxY)
        let r3 = CGPoint(x: padded.minX, y: padded.maxY)
        let rectCorners = [r0, r1, r2, r3]
        let rectEdges = [(r0, r1), (r1, r2), (r2, r3), (r3, r0)]

        for q in corridors {
            guard q.bounds.intersects(padded) else { continue }
            if padded.contains(q.p0) || padded.contains(q.p1) || padded.contains(q.p2) || padded.contains(q.p3) {
                return true
            }
            for corner in rectCorners {
                if pointInTriangle(corner, q.p0, q.p1, q.p2) || pointInTriangle(corner, q.p0, q.p2, q.p3) {
                    return true
                }
            }
            let quadEdges = [(q.p0, q.p1), (q.p1, q.p2), (q.p2, q.p3), (q.p3, q.p0)]
            for (qa, qb) in quadEdges {
                for (ra, rb) in rectEdges {
                    if segmentsIntersect2D(qa, qb, ra, rb) {
                        return true
                    }
                }
            }
        }
        return false
    }

    private static func pointInTriangle(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Bool {
        let d1 = (p.x - b.x) * (a.y - b.y) - (a.x - b.x) * (p.y - b.y)
        let d2 = (p.x - c.x) * (b.y - c.y) - (b.x - c.x) * (p.y - c.y)
        let d3 = (p.x - a.x) * (c.y - a.y) - (c.x - a.x) * (p.y - a.y)
        let hasNeg = (d1 < 0) || (d2 < 0) || (d3 < 0)
        let hasPos = (d1 > 0) || (d2 > 0) || (d3 > 0)
        return !(hasNeg && hasPos)
    }

    private static func segmentsIntersect2D(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func orient(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        func onSegment(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> Bool {
            q.x <= max(p.x, r.x) + 1e-6 && q.x >= min(p.x, r.x) - 1e-6
                && q.y <= max(p.y, r.y) + 1e-6 && q.y >= min(p.y, r.y) - 1e-6
        }
        let o1 = orient(a, b, c)
        let o2 = orient(a, b, d)
        let o3 = orient(c, d, a)
        let o4 = orient(c, d, b)
        if ((o1 > 0 && o2 < 0) || (o1 < 0 && o2 > 0)) && ((o3 > 0 && o4 < 0) || (o3 < 0 && o4 > 0)) {
            return true
        }
        if Swift.abs(o1) < 1e-6 && onSegment(a, c, b) { return true }
        if Swift.abs(o2) < 1e-6 && onSegment(a, d, b) { return true }
        if Swift.abs(o3) < 1e-6 && onSegment(c, a, d) { return true }
        if Swift.abs(o4) < 1e-6 && onSegment(c, b, d) { return true }
        return false
    }

    // MARK: - Clean Surface Urban Intersection Box Classification & Geometry (Pure Math)

    /// Convenience predicate returning `true` when the junction qualifies for a marking-free surface
    /// urban intersection plaza instead of continuous ramp/viaduct lane markings.
    public static func shouldUseCleanIntersectionBox(
        geometry: SHJunctionLocalGeometry,
        hasForwardCompetingFork: Bool,
        approachWidth: Float = 7.1,
        exitWidth: Float = 7.1,
        filletMinRadius: Float = 7.5,
        safeApproachCenter: Float = 0.0,
        guidanceBandWidth: Float = 1.60
    ) -> Bool {
        computeCleanIntersectionBox(
            geometry: geometry,
            hasForwardCompetingFork: hasForwardCompetingFork,
            approachWidth: approachWidth,
            exitWidth: exitWidth,
            filletMinRadius: filletMinRadius,
            safeApproachCenter: safeApproachCenter,
            guidanceBandWidth: guidanceBandWidth
        ) != nil
    }

    /// Classifies whether a junction is a surface urban intersection requiring a clean, marking-free
    /// central plaza and computes its exact 3D quad/parallelogram, local slope plane, stop-line UV offset,
    /// closed-side curb segments, and coordinated guidance fillet radius.
    ///
    /// Returns `nil` for all Y-fork splits, grade-separated viaducts/tunnels/bridges, roundabouts,
    /// freeway/expressway mainlines, pure ramp-to-ramp systems, isolated bends without cross-legs,
    /// short routes (`< 5.5m` approach or exit), or non-finite inputs.
    public static func computeCleanIntersectionBox(
        geometry: SHJunctionLocalGeometry,
        hasForwardCompetingFork: Bool,
        approachWidth: Float,
        exitWidth: Float,
        filletMinRadius: Float,
        safeApproachCenter: Float = 0.0,
        guidanceBandWidth: Float = 1.60
    ) -> SHJunctionCleanIntersectionBoxSpec? {
        // Hard Exclusion (1): All forward competing Y-forks keep continuous lane dividers & white edges.
        guard !hasForwardCompetingFork else { return nil }

        // Finite scalar & coordinate safety guards.
        guard approachWidth.isFinite, approachWidth > 0.5,
              exitWidth.isFinite, exitWidth > 0.5,
              filletMinRadius.isFinite, filletMinRadius > 0.5,
              safeApproachCenter.isFinite,
              guidanceBandWidth.isFinite, guidanceBandWidth > 0.1 else {
            return nil
        }

        let rawPts = geometry.activeRoutePoints
        guard rawPts.count >= 2 else { return nil }
        for pt in rawPts {
            guard pt.x.isFinite && pt.y.isFinite else { return nil }
        }
        for fp in geometry.forkPoints {
            guard fp.x.isFinite && fp.y.isFinite else { return nil }
        }
        for rz in geometry.activeRouteZ {
            guard rz.isFinite else { return nil }
        }

        let rawRouteZ = resolvedActiveRouteZ(for: geometry)
        let rawRouteCum = cumulativeArcLengths(rawPts)
        guard let rawTotalLen = rawRouteCum.last, rawTotalLen.isFinite else { return nil }

        let forkAnchor = primaryForkPoint(in: geometry.forkPoints)
        guard forkAnchor.x.isFinite && forkAnchor.y.isFinite else { return nil }

        let forkProj = projectPointOntoPolyline(forkAnchor, polyline: rawPts, cumulativeLengths: rawRouteCum)
        let rawSFork = forkProj.arcMeters

        // Hard Exclusion (5): Short approach or exit route guard.
        guard rawSFork.isFinite,
              rawSFork >= 5.5,
              (rawTotalLen - rawSFork) >= 5.5 else {
            return nil
        }

        let forkSample = samplePolyline3D(
            points: rawPts,
            zValues: rawRouteZ,
            cumulativeLengths: rawRouteCum,
            atArcMeters: rawSFork
        )
        let forkZ = forkSample.z

        // Hard Exclusion (2a): Non-planar / elevated / subterranean fork elevation.
        guard forkZ.isFinite && Swift.abs(forkZ) < 1.5,
              forkSample.x.isFinite && forkSample.y.isFinite else {
            return nil
        }

        // Keep `forkAnchor` for nearby-segment filtering, while anchoring the plaza quad,
        // ray-exit intersection, and local slope plane strictly on `forkCenter` (projected onto `activeRoutePoints`)
        // so `appDeck` / `exDeck` / `plaza` remain millimeter-aligned even if `forkAnchor` sits 1–3m off centerline.
        let forkCenter = CGPoint(x: CGFloat(forkSample.x), y: CGFloat(forkSample.y))
        let fx = forkSample.x
        let fy = forkSample.y

        // Hard Exclusion (2b), (3), and (4) scan over all geometry segments.
        var nearApproachActiveSegs: [SHJunctionLocalSegment] = []
        var nearExitActiveSegs: [SHJunctionLocalSegment] = []
        var nearActiveSegs: [SHJunctionLocalSegment] = []

        for seg in geometry.segments where seg.points.count >= 2 {
            guard !seg.points.contains(where: { !$0.x.isFinite || !$0.y.isFinite }) else { continue }
            let distToFork = minDistanceToPolyline2D(forkAnchor, polyline: seg.points)
            let segZ = resolvedZ(for: seg)
            let nearestZ = nearestElevationOnPolyline(to: forkAnchor, polyline: seg.points, zValues: segZ)

            // Hard Exclusion (3): Roundabout within <= 20.0m on same vertical layer.
            if distToFork <= 20.0,
               nearestZ.isFinite,
               Swift.abs(nearestZ - forkZ) <= 2.2,
               seg.roadForm == 1 {
                return nil
            }

            if seg.isOnActiveRoute {
                // Hard Exclusion (2b): Active segment within <= 15.0m is grade-separated structure.
                if distToFork <= 15.0 {
                    if seg.isElevated || seg.baseTier != 0 || seg.isTunnel
                        || isGradeSeparatedRoadForm(seg.roadForm)
                        || !nearestZ.isFinite || Swift.abs(nearestZ) >= 1.5 {
                        return nil
                    }
                }

                if distToFork <= 18.0 {
                    nearActiveSegs.append(seg)
                    var minS: Float = .greatestFiniteMagnitude
                    var maxS: Float = -.greatestFiniteMagnitude
                    for pt in seg.points {
                        let s = projectPointOntoPolyline(pt, polyline: rawPts, cumulativeLengths: rawRouteCum).arcMeters
                        if s < minS { minS = s }
                        if s > maxS { maxS = s }
                    }
                    if minS < rawSFork - 0.5 {
                        nearApproachActiveSegs.append(seg)
                    }
                    if maxS > rawSFork + 0.5 {
                        nearExitActiveSegs.append(seg)
                    }
                }
            }
        }

        // Hard Exclusion (4): Freeway/expressway mainline approach or pure ramp-to-ramp system;
        // at least one side must be a surface urban road (`!isRamp && frc >= 2`).
        guard !nearActiveSegs.isEmpty else { return nil }
        if nearApproachActiveSegs.contains(where: { $0.frc <= 1 && !$0.isRamp }) {
            return nil
        }
        if !nearApproachActiveSegs.isEmpty && !nearExitActiveSegs.isEmpty
            && nearApproachActiveSegs.allSatisfy(\.isRamp)
            && nearExitActiveSegs.allSatisfy(\.isRamp) {
            return nil
        }
        if nearActiveSegs.allSatisfy(\.isRamp) {
            return nil
        }
        guard nearActiveSegs.contains(where: { !$0.isRamp && $0.frc >= 2 }) else {
            return nil
        }

        // Compute approach & exit local unit tangents near forkAnchor.
        let sAppProbe = max(0.0, rawSFork - min(8.0, max(2.0, rawSFork * 0.5)))
        let sExProbe = min(rawTotalLen, rawSFork + min(12.0, max(2.0, (rawTotalLen - rawSFork) * 0.5)))
        let appSample = samplePolyline3D(points: rawPts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: sAppProbe)
        let exSample = samplePolyline3D(points: rawPts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: sExProbe)
        let appTx = appSample.tx
        let appTy = appSample.ty
        let rAppX = appTy
        let rAppY = -appTx
        let exTx = exSample.tx
        let exTy = exSample.ty

        let rawTurnAngleDeg = turnAngleDegreesAtFork(points: rawPts, cumulativeLengths: rawRouteCum, sFork: rawSFork)
        let isSharpTurn = rawTurnAngleDeg >= 50.0

        // Required Cross-Leg Condition + gather same-level non-active legs for sizing, openness & oblique detection.
        struct NonActiveLegInfo {
            let seg: SHJunctionLocalSegment
            let zValues: [Float]
            let distToFork: Float
            let segWidth: Float
            let tangentX: Float
            let tangentY: Float
            let angleToAppDeg: Float
        }

        var hasQualifyingCrossLeg = false
        var nearbyLegs: [NonActiveLegInfo] = []

        for seg in geometry.segments where !seg.isOnActiveRoute
            && !seg.isOtherVerticalLayer
            && !seg.isElevated
            && seg.baseTier == 0
            && !seg.isTunnel
            && seg.points.count >= 2 {
            guard !seg.points.contains(where: { !$0.x.isFinite || !$0.y.isFinite }) else { continue }
            let distToFork = minDistanceToPolyline2D(forkAnchor, polyline: seg.points)
            guard distToFork <= 18.0 else { continue }

            let segZ = resolvedZ(for: seg)
            let nearestZ = nearestElevationOnPolyline(to: forkAnchor, polyline: seg.points, zValues: segZ)
            guard nearestZ.isFinite && Swift.abs(nearestZ - forkZ) <= 2.2 else { continue }

            let segCum = cumulativeArcLengths(seg.points)
            guard let segTotal = segCum.last, segTotal > 0.5 else { continue }
            let proj = projectPointOntoPolyline(forkAnchor, polyline: seg.points, cumulativeLengths: segCum)

            // Robust near-fork local tangent over ±4m window around closest point to forkAnchor.
            let sA = max(0.0, proj.arcMeters - 4.0)
            let sB = min(segTotal, proj.arcMeters + 4.0)
            let segTx: Float
            let segTy: Float
            if sB - sA >= 1.0 {
                let pA = samplePolyline3D(points: seg.points, zValues: segZ, cumulativeLengths: segCum, atArcMeters: sA)
                let pB = samplePolyline3D(points: seg.points, zValues: segZ, cumulativeLengths: segCum, atArcMeters: sB)
                let dx = pB.x - pA.x
                let dy = pB.y - pA.y
                let dLen = hypot(dx, dy)
                if dLen > 1e-3 {
                    segTx = dx / dLen
                    segTy = dy / dLen
                } else {
                    let sMid = samplePolyline3D(points: seg.points, zValues: segZ, cumulativeLengths: segCum, atArcMeters: proj.arcMeters)
                    segTx = sMid.tx
                    segTy = sMid.ty
                }
            } else {
                let sMid = samplePolyline3D(points: seg.points, zValues: segZ, cumulativeLengths: segCum, atArcMeters: proj.arcMeters)
                segTx = sMid.tx
                segTy = sMid.ty
            }

            let dotApp = min(1.0, Swift.abs(segTx * appTx + segTy * appTy))
            let angleToAppDeg = acos(dotApp) * 180.0 / .pi
            let dotExit = min(1.0, Swift.abs(segTx * exTx + segTy * exTy))
            let angleToExitDeg = acos(dotExit) * 180.0 / .pi

            var maxAlong: Float = -.greatestFiniteMagnitude
            for pt in seg.points {
                let along = (Float(pt.x) - fx) * appTx + (Float(pt.y) - fy) * appTy
                if along > maxAlong { maxAlong = along }
            }

            if isSharpTurn {
                if angleToAppDeg >= 45.0 || (angleToExitDeg >= 45.0 && maxAlong > 2.0 && distToFork <= 8.0) {
                    hasQualifyingCrossLeg = true
                }
            } else {
                if angleToAppDeg >= 50.0 && !seg.isRamp {
                    hasQualifyingCrossLeg = true
                }
            }

            let segLanes = inferredLaneCount(
                frc: seg.frc,
                widthLevel: seg.widthDecimeters,
                isRamp: seg.isRamp,
                roadForm: seg.roadForm
            )
            let segWidth = Float(segLanes) * standardLaneWidthMeters

            if distToFork <= 10.0 {
                nearbyLegs.append(
                    NonActiveLegInfo(
                        seg: seg,
                        zValues: segZ,
                        distToFork: distToFork,
                        segWidth: segWidth,
                        tangentX: segTx,
                        tangentY: segTy,
                        angleToAppDeg: angleToAppDeg
                    )
                )
            }
        }

        guard hasQualifyingCrossLeg else { return nil }

        // Direct-connected same-level legs (`distToFork <= 6.0m`) ONLY for plaza sizing to prevent
        // 10–14m parallel opposite-direction arterials from bloating the plaza.
        let appHalfW = approachWidth * 0.5
        let exitHalfW = exitWidth * 0.5
        var maxDirectCrossHalfW: Float = 0.0
        var maxDirectStraightHalfW: Float = 0.0

        let exitAngleToAppDeg = acos(min(1.0, Swift.abs(exTx * appTx + exTy * appTy))) * 180.0 / .pi
        if exitAngleToAppDeg >= 45.0 {
            maxDirectCrossHalfW = max(maxDirectCrossHalfW, exitHalfW)
        } else {
            maxDirectStraightHalfW = max(maxDirectStraightHalfW, exitHalfW)
        }

        var primaryCrossVec: (x: Float, y: Float)? = nil
        var primaryCrossScore: Float = -1.0
        if exitAngleToAppDeg >= 45.0 {
            primaryCrossVec = (exTx, exTy)
            primaryCrossScore = 1000.0 + exitWidth
        }

        for leg in nearbyLegs where leg.distToFork <= 6.0 {
            let halfW = leg.segWidth * 0.5
            if leg.angleToAppDeg >= 45.0 {
                maxDirectCrossHalfW = max(maxDirectCrossHalfW, halfW)
                let score = leg.segWidth - leg.distToFork * 0.5
                if score > primaryCrossScore {
                    primaryCrossScore = score
                    primaryCrossVec = (leg.tangentX, leg.tangentY)
                }
            } else {
                maxDirectStraightHalfW = max(maxDirectStraightHalfW, halfW)
            }
        }

        let crossBaseHalf = maxDirectCrossHalfW > 0.5 ? maxDirectCrossHalfW : appHalfW
        let alongSideHalf = max(appHalfW, maxDirectStraightHalfW)

        // Detect 4-side openness (`-T_app` always open; `+T_app`, `+R_app`, `-R_app` via active exit or `dist <= 10m` legs extending >= 4m outside).
        let openBack = true
        var openFront = false
        var openRight = false
        var openLeft = false

        let exAlong = exTx * appTx + exTy * appTy
        let exLat = exTx * rAppX + exTy * rAppY
        if exAlong >= cos(Float(50.0 * .pi / 180.0)) {
            openFront = true
        }
        if exLat >= cos(Float(55.0 * .pi / 180.0)) {
            openRight = true
        }
        if exLat <= -cos(Float(55.0 * .pi / 180.0)) {
            openLeft = true
        }

        let prelimCrossHalf = min(12.5, max(3.5, crossBaseHalf))
        let prelimAppHalf = min(max(appHalfW, 11.5), max(appHalfW, alongSideHalf))

        for leg in nearbyLegs where leg.distToFork <= 10.0 {
            for pt in leg.seg.points {
                let dx = Float(pt.x) - fx
                let dy = Float(pt.y) - fy
                let along = dx * appTx + dy * appTy
                let lat = dx * rAppX + dy * rAppY

                if along >= prelimCrossHalf + 4.0 && along >= Swift.abs(lat) * 0.85 {
                    openFront = true
                }
                if lat >= prelimAppHalf + 4.0 && lat >= Swift.abs(along) * 0.55 {
                    openRight = true
                }
                if lat <= -(prelimAppHalf + 4.0) && (-lat) >= Swift.abs(along) * 0.55 {
                    openLeft = true
                }
            }
        }

        // Open sides use clamped road half-widths with clean stop-line clearance;
        // closed sides (e.g. T-junction dead-end side) sit strictly flush to perpendicular leg outer edge (0 extra padding).
        let sCam = max(0.0, rawSFork - 30.0)
        let maxBackForCamera: Float = (sCam + 12.0 <= rawSFork - 3.8)
            ? (rawSFork - max(2.0, sCam + 12.0))
            : (rawSFork - 2.5)
        var boxHalfBack = min(12.5, max(3.8, crossBaseHalf + 0.4))
        boxHalfBack = min(boxHalfBack, maxBackForCamera)
        guard boxHalfBack >= 2.5 else { return nil }

        let boxHalfFront: Float = openFront
            ? min(12.5, max(3.8, crossBaseHalf + 0.4))
            : min(12.5, max(1.5, crossBaseHalf))

        let lateralCap = max(appHalfW, 11.5)
        let boxHalfLeft = min(lateralCap, max(appHalfW, alongSideHalf))
        let boxHalfRight = min(lateralCap, max(appHalfW, alongSideHalf))

        // Oblique parallelogram check (`θ ∈ [50°, 75°]` or `[105°, 130°]`; `75°–105°` remains orthogonal rectangle).
        var isOblique = false
        var uCrossX = rAppX
        var uCrossY = rAppY
        var sinTheta: Float = 1.0
        var cosTheta: Float = 0.0

        if let rawCross = primaryCrossVec {
            let len = hypot(rawCross.x, rawCross.y)
            if len > 1e-4 {
                var cx = rawCross.x / len
                var cy = rawCross.y / len
                if (cx * rAppX + cy * rAppY) < 0.0 {
                    cx = -cx
                    cy = -cy
                }
                let sT = cx * rAppX + cy * rAppY
                let cT = cx * appTx + cy * appTy
                let thetaDeg = atan2(sT, cT) * 180.0 / .pi
                if sT > 0.5 && ((thetaDeg >= 50.0 && thetaDeg <= 75.0) || (thetaDeg >= 105.0 && thetaDeg <= 130.0)) {
                    isOblique = true
                    uCrossX = cx
                    uCrossY = cy
                    sinTheta = sT
                    cosTheta = cT
                }
            }
        }

        // Compute 4 CCW convex quad corners `[BL, BR, FR, FL]` in local XY.
        let cornerXY: [CGPoint]
        let sBoxIn: Float
        let approachDeckEndS: Float

        if isOblique {
            let maxHalfAcross = max(boxHalfLeft, boxHalfRight)
            let absCos = Swift.abs(cosTheta)
            let halfBackEff = max(boxHalfBack, maxHalfAcross * absCos + 0.5)
            let halfFrontEff = max(boxHalfFront, maxHalfAcross * absCos + 0.5)

            let dBackCenter = halfBackEff / sinTheta
            if rawSFork - dBackCenter < 2.5 {
                return nil
            }
            // Clamp if needed against camera sightline margin while preserving anti-piercing minimum.
            let finalBackCenter = min(dBackCenter, max(maxHalfAcross * absCos / sinTheta + 0.5, maxBackForCamera))
            let finalHalfBackEff = finalBackCenter * sinTheta

            let aL = boxHalfLeft / sinTheta
            let aR = boxHalfRight / sinTheta
            let bB = finalHalfBackEff / sinTheta
            let bF = halfFrontEff / sinTheta

            let bl = CGPoint(x: CGFloat(fx - aL * uCrossX - bB * appTx), y: CGFloat(fy - aL * uCrossY - bB * appTy))
            let br = CGPoint(x: CGFloat(fx + aR * uCrossX - bB * appTx), y: CGFloat(fy + aR * uCrossY - bB * appTy))
            let fr = CGPoint(x: CGFloat(fx + aR * uCrossX + bF * appTx), y: CGFloat(fy + aR * uCrossY + bF * appTy))
            let fl = CGPoint(x: CGFloat(fx - aL * uCrossX + bF * appTx), y: CGFloat(fy - aL * uCrossY + bF * appTy))
            cornerXY = [bl, br, fr, fl]

            sBoxIn = max(2.0, rawSFork - bB)
            let cotTheta = absCos / max(0.2, sinTheta)
            let appBite = min(bB, appHalfW * cotTheta + 0.25)
            approachDeckEndS = min(rawSFork, sBoxIn + appBite)
        } else {
            let bl = CGPoint(x: CGFloat(fx - boxHalfLeft * rAppX - boxHalfBack * appTx), y: CGFloat(fy - boxHalfLeft * rAppY - boxHalfBack * appTy))
            let br = CGPoint(x: CGFloat(fx + boxHalfRight * rAppX - boxHalfBack * appTx), y: CGFloat(fy + boxHalfRight * rAppY - boxHalfBack * appTy))
            let fr = CGPoint(x: CGFloat(fx + boxHalfRight * rAppX + boxHalfFront * appTx), y: CGFloat(fy + boxHalfRight * rAppY + boxHalfFront * appTy))
            let fl = CGPoint(x: CGFloat(fx - boxHalfLeft * rAppX + boxHalfFront * appTx), y: CGFloat(fy - boxHalfLeft * rAppY + boxHalfFront * appTy))
            cornerXY = [bl, br, fr, fl]

            sBoxIn = max(2.0, rawSFork - boxHalfBack)
            approachDeckEndS = min(rawSFork, sBoxIn + 0.25)
        }

        for c in cornerXY {
            guard c.x.isFinite && c.y.isFinite else { return nil }
        }

        // Exact exit intersection along `T_exit` with the 4 quad edges (equals `boxHalfFront` on straight,
        // `boxHalfRight/Left` on 90° turns, and `halfAcross / sin θ` on oblique turns -> zero gap).
        let rayExitDist = rayExitDistanceFromConvexQuad(
            origin: forkCenter,
            dirX: exTx,
            dirY: exTy,
            ccwQuad: cornerXY
        ) ?? boxHalfFront

        var sBoxOut = min(rawTotalLen - 2.0, rawSFork + rayExitDist)
        if sBoxIn < 2.5 || (rawTotalLen - sBoxOut) < 2.5 {
            sBoxOut = min(rawTotalLen - 2.5, sBoxOut)
            guard sBoxIn >= 2.5, sBoxOut > rawSFork + 0.5, (rawTotalLen - sBoxOut) >= 2.5 else {
                return nil
            }
        }

        let exitDeckStartS: Float
        if isOblique {
            let cotTheta = Swift.abs(cosTheta) / max(0.2, sinTheta)
            let exBite = min(rayExitDist, exitHalfW * cotTheta + 0.25)
            exitDeckStartS = max(rawSFork, sBoxOut - exBite)
        } else {
            exitDeckStartS = max(rawSFork, sBoxOut - 0.25)
        }

        // P0 Local 2D Linear Slope Plane: `z(x, y) = forkZ + gx * (x - fx) + gy * (y - fy)`
        let directLegsForSlope = nearbyLegs
            .filter { $0.distToFork <= 6.0 }
            .map { (points: $0.seg.points, zValues: $0.zValues) }
        let (gx, gy) = estimateLocalSlopeGradient(
            forkAnchor: forkCenter,
            forkZ: forkZ,
            rawRoutePoints: rawPts,
            rawRouteZ: rawRouteZ,
            rawRouteCum: rawRouteCum,
            rawSFork: rawSFork,
            directLegs: directLegsForSlope
        )

        var cornerZ: [Float] = []
        var cornerDeckZ: [Float] = []
        cornerZ.reserveCapacity(4)
        cornerDeckZ.reserveCapacity(4)
        for c in cornerXY {
            let zLocal = forkZ + gx * (Float(c.x) - fx) + gy * (Float(c.y) - fy)
            guard zLocal.isFinite else { return nil }
            cornerZ.append(zLocal)
            cornerDeckZ.append(zLocal + cleanPlazaZOffsetMeters)
        }

        // Emit closed-side outer edge segments (e.g. T-junction closed curb).
        let sideEdges: [(open: Bool, i0: Int, i1: Int)] = [
            (openBack, 0, 1),
            (openRight, 1, 2),
            (openFront, 2, 3),
            (openLeft, 3, 0)
        ]
        var closedEdges: [SHJunctionCleanBoxEdgeSegment] = []
        for side in sideEdges where !side.open {
            let a = cornerXY[side.i0]
            let b = cornerXY[side.i1]
            let edx = Float(b.x - a.x)
            let edy = Float(b.y - a.y)
            let eLen = hypot(edx, edy)
            guard eLen > 0.2 else { continue }
            // Right-hand normal of CCW polygon edge points outward away from interior.
            let outN = CGPoint(x: CGFloat(edy / eLen), y: CGFloat(-edx / eLen))
            closedEdges.append(
                SHJunctionCleanBoxEdgeSegment(
                    start: a,
                    end: b,
                    startZ: cornerZ[side.i0],
                    endZ: cornerZ[side.i1],
                    outwardNormal: outN
                )
            )
        }

        // Zero half-arrow / half-dash UV alignment at stop-line `sBoxIn`.
        let repeatM = asphaltTextureRepeatMeters
        let approachUVVOffsetMeters = ceil(sBoxIn / repeatM) * repeatM - sBoxIn

        // Guidance ribbon fillet coordination: stay straight into stop line before smoothly curving.
        let minSafeR = max(5.5, Swift.abs(safeApproachCenter) + guidanceBandWidth * 0.5 + 1.0)
        let guidanceFilletRadius = min(filletMinRadius, max(minSafeR, boxHalfBack))

        return SHJunctionCleanIntersectionBoxSpec(
            cornerXY: cornerXY,
            cornerZ: cornerZ,
            cornerDeckZ: cornerDeckZ,
            sBoxIn: sBoxIn,
            sBoxOut: sBoxOut,
            approachDeckEndS: approachDeckEndS,
            exitDeckStartS: exitDeckStartS,
            boxHalfBack: boxHalfBack,
            boxHalfFront: boxHalfFront,
            boxHalfLeft: boxHalfLeft,
            boxHalfRight: boxHalfRight,
            openBack: openBack,
            openFront: openFront,
            openRight: openRight,
            openLeft: openLeft,
            closedEdgeSegments: closedEdges,
            guidanceFilletRadius: guidanceFilletRadius,
            approachUVVOffsetMeters: approachUVVOffsetMeters,
            slopeGradientX: gx,
            slopeGradientY: gy,
            isObliqueParallelogram: isOblique
        )
    }

    private static func isGradeSeparatedRoadForm(_ roadForm: UInt8) -> Bool {
        roadForm == 10 || roadForm == 11 || roadForm == 12 || roadForm == 13 || roadForm == 16 || roadForm == 17
    }

    private static func rayExitDistanceFromConvexQuad(
        origin: CGPoint,
        dirX: Float,
        dirY: Float,
        ccwQuad: [CGPoint]
    ) -> Float? {
        guard ccwQuad.count == 4 else { return nil }
        let ox = Float(origin.x)
        let oy = Float(origin.y)
        var bestT: Float? = nil
        for i in 0..<4 {
            let a = ccwQuad[i]
            let b = ccwQuad[(i + 1) % 4]
            let ex = Float(b.x - a.x)
            let ey = Float(b.y - a.y)
            let wx = Float(a.x) - ox
            let wy = Float(a.y) - oy
            let denom = dirX * ey - dirY * ex
            guard Swift.abs(denom) > 1e-5 else { continue }
            let t = (wx * ey - wy * ex) / denom
            let u = (wx * dirY - wy * dirX) / denom
            if t.isFinite && t > 0.0 && u >= -1e-3 && u <= 1.0 + 1e-3 {
                if let prev = bestT {
                    if t < prev { bestT = t }
                } else {
                    bestT = t
                }
            }
        }
        return bestT
    }

    private static func estimateLocalSlopeGradient(
        forkAnchor: CGPoint,
        forkZ: Float,
        rawRoutePoints: [CGPoint],
        rawRouteZ: [Float],
        rawRouteCum: [Float],
        rawSFork: Float,
        directLegs: [(points: [CGPoint], zValues: [Float])]
    ) -> (gx: Float, gy: Float) {
        let fx = Float(forkAnchor.x)
        let fy = Float(forkAnchor.y)
        let totalLen = rawRouteCum.last ?? 0.0

        var sXX: Float = 0.0
        var sXY: Float = 0.0
        var sYY: Float = 0.0
        var sXZ: Float = 0.0
        var sYZ: Float = 0.0

        func addSample(x: Float, y: Float, z: Float) {
            guard x.isFinite && y.isFinite && z.isFinite else { return }
            let dx = x - fx
            let dy = y - fy
            let dist = hypot(dx, dy)
            guard dist >= 1.0 && dist <= 16.0 else { return }
            let dz = z - forkZ
            guard Swift.abs(dz) <= 2.2 else { return }
            sXX += dx * dx
            sXY += dx * dy
            sYY += dy * dy
            sXZ += dx * dz
            sYZ += dy * dz
        }

        let routeOffsets: [Float] = [-12.0, -8.0, -4.0, 4.0, 8.0, 12.0]
        for delta in routeOffsets {
            let s = rawSFork + delta
            guard s >= 0.0 && s <= totalLen else { continue }
            let sample = samplePolyline3D(
                points: rawRoutePoints,
                zValues: rawRouteZ,
                cumulativeLengths: rawRouteCum,
                atArcMeters: s
            )
            addSample(x: sample.x, y: sample.y, z: sample.z)
        }

        let legOffsets: [Float] = [-10.0, -5.0, 5.0, 10.0]
        for leg in directLegs where leg.points.count >= 2 && leg.zValues.count == leg.points.count {
            let cum = cumulativeArcLengths(leg.points)
            guard let legLen = cum.last, legLen > 1.0 else { continue }
            let projS = projectPointOntoPolyline(forkAnchor, polyline: leg.points, cumulativeLengths: cum).arcMeters
            for delta in legOffsets {
                let s = projS + delta
                guard s >= 0.0 && s <= legLen else { continue }
                let sample = samplePolyline3D(
                    points: leg.points,
                    zValues: leg.zValues,
                    cumulativeLengths: cum,
                    atArcMeters: s
                )
                addSample(x: sample.x, y: sample.y, z: sample.z)
            }
        }

        let det = sXX * sYY - sXY * sXY
        let rawGx: Float
        let rawGy: Float
        if det > 1e-2 {
            rawGx = (sYY * sXZ - sXY * sYZ) / det
            rawGy = (-sXY * sXZ + sXX * sYZ) / det
        } else if (sXX + sYY) > 1e-2 {
            let denom = sXX + sYY
            rawGx = sXZ / denom
            rawGy = sYZ / denom
        } else {
            return (0.0, 0.0)
        }

        let maxSlope: Float = 0.12
        let gx = rawGx.isFinite ? min(maxSlope, max(-maxSlope, rawGx)) : 0.0
        let gy = rawGy.isFinite ? min(maxSlope, max(-maxSlope, rawGy)) : 0.0
        return (gx, gy)
    }

    // MARK: - v3.5.6 Two-Pass Road Borders, Anti-Dotting Distance Fade & Roundabout Stop-Line Alignment

    /// Smoothly fades Pass 1 outer border color into asphalt color over `40m -> 75m` from the camera
    /// using Hermite smoothstep (`t*t*(3 - 2*t)`), eliminating sub-pixel dotted lines at far distances
    /// while keeping Pass 1 100% opaque (`writesToDepthBuffer = true`).
    public static func borderDistanceFadeFactor(
        distanceFromCamera: Double,
        fadeStart: Double = borderFadeStartDistanceMeters,
        fadeEnd: Double = borderFadeEndDistanceMeters
    ) -> Double {
        guard !distanceFromCamera.isNaN else { return 0.0 }
        if distanceFromCamera <= fadeStart { return 0.0 }
        if distanceFromCamera >= fadeEnd { return 1.0 }
        let span = fadeEnd - fadeStart
        guard span > 1e-6 else { return 1.0 }
        let t = (distanceFromCamera - fadeStart) / span
        return t * t * (3.0 - 2.0 * t)
    }

    /// Smoothly transitions the adjacent inner-side Pass 2 inset of split Y-fork branches from `0.0m`
    /// at `d = 0` (`sFork`) to `borderWidth` (`0.24m`) over `d = 0...6m`, guaranteeing zero white seam
    /// at the split origin while cleanly revealing the V-notch inner white border once branches separate.
    public static func forkInnerPass2Inset(
        distanceFromForkMeters d: Float,
        borderWidth: Float = borderWidthMeters,
        transitionMeters: Float = 6.0
    ) -> Float {
        guard d.isFinite, borderWidth.isFinite, borderWidth > 0.0 else { return 0.0 }
        guard transitionMeters.isFinite, transitionMeters > 1e-3 else { return borderWidth }
        let u = min(1.0, max(0.0, d / transitionMeters))
        let smooth = u * u * (3.0 - 2.0 * u)
        return borderWidth * smooth
    }

    /// Resolves Pass 2 left/right insets and guaranteed-positive effective width (`>= minPass2Width`),
    /// explicitly guarding `isOneLaneExpansion` (`wK = 0.30m -> 3.55m`) against negative width or face flips.
    public static func resolvePass2RibbonInsets(
        roadWidth: Float,
        requestedLeftInset: Float,
        requestedRightInset: Float,
        isOneLaneExpansion: Bool = false,
        expansionSideSign: Float = 1.0,
        distanceFromForkMeters: Float = 0.0,
        borderWidth: Float = borderWidthMeters,
        minPass2Width: Float = 0.20
    ) -> (insetLeft: Float, insetRight: Float, effectiveWidth: Float) {
        let safeW = (roadWidth.isFinite && roadWidth > 0.0) ? roadWidth : minPass2Width
        let safeMinW = (minPass2Width.isFinite && minPass2Width > 0.01) ? minPass2Width : 0.20
        let safeBorderW = (borderWidth.isFinite && borderWidth >= 0.0) ? borderWidth : borderWidthMeters

        var inL: Float
        var inR: Float

        if isOneLaneExpansion {
            let outerInset = min(safeBorderW, max(0.0, (safeW - safeMinW) * 0.5))
            // Keep inner side flush (`0.0m`) while tucked against mainline (`0...12m`),
            // then ramp smoothly to `outerInset` over `12...18m` once separated.
            let innerInset: Float
            if distanceFromForkMeters.isFinite && distanceFromForkMeters > 12.0 {
                let u = min(1.0, max(0.0, (distanceFromForkMeters - 12.0) / 6.0))
                let smooth = u * u * (3.0 - 2.0 * u)
                innerInset = outerInset * smooth
            } else {
                innerInset = 0.0
            }
            if expansionSideSign >= 0.0 {
                inL = innerInset
                inR = outerInset
            } else {
                inL = outerInset
                inR = innerInset
            }
        } else {
            inL = requestedLeftInset.isFinite ? max(0.0, requestedLeftInset) : 0.0
            inR = requestedRightInset.isFinite ? max(0.0, requestedRightInset) : 0.0
        }

        let maxInsetSum = max(0.0, safeW - safeMinW)
        let insetSum = inL + inR
        if insetSum > maxInsetSum && insetSum > 1e-6 {
            let scale = maxInsetSum / insetSum
            inL *= scale
            inR *= scale
        }

        let effectiveWidth = max(safeMinW, safeW - inL - inR)
        return (insetLeft: inL, insetRight: inR, effectiveWidth: effectiveWidth)
    }

    /// Calibrates the normalized `U` coordinate (`0...1`) of dashed lane divider `dividerIndex` (`1 ..< laneCount`)
    /// on the inset Pass 2 asphalt ribbon (`width = roadWidth - 2 * borderW`), ensuring millimeter alignment
    /// with physical lane centers and the 3D blue guidance ribbon on 3+ lane arterials/freeways.
    public static func calibratedPass2LaneDividerU(
        dividerIndex: Int,
        laneCount: Int,
        laneWidth: Float = standardLaneWidthMeters,
        borderWidth: Float = borderWidthMeters
    ) -> Float {
        let clampedLanes = max(2, min(6, laneCount))
        let safeLaneW = (laneWidth.isFinite && laneWidth > 0.5) ? laneWidth : standardLaneWidthMeters
        let safeBorderW = (borderWidth.isFinite && borderWidth >= 0.0) ? borderWidth : borderWidthMeters
        let roadWidth = Float(clampedLanes) * safeLaneW
        let innerWidth = max(0.20, roadWidth - 2.0 * safeBorderW)
        let rawU = (Float(dividerIndex) * safeLaneW - safeBorderW) / innerWidth
        return min(1.0, max(0.0, rawU))
    }

    /// Calibrates the normalized `U` coordinate (`0...1`) of lane `laneIndex` (`0 ..< laneCount`) center
    /// for pavement arrows on the inset Pass 2 asphalt ribbon (`width = roadWidth - 2 * borderW`).
    public static func calibratedPass2LaneCenterU(
        laneIndex: Int,
        laneCount: Int,
        laneWidth: Float = standardLaneWidthMeters,
        borderWidth: Float = borderWidthMeters
    ) -> Float {
        let clampedLanes = max(1, min(6, laneCount))
        let safeLaneW = (laneWidth.isFinite && laneWidth > 0.5) ? laneWidth : standardLaneWidthMeters
        let safeBorderW = (borderWidth.isFinite && borderWidth >= 0.0) ? borderWidth : borderWidthMeters
        let roadWidth = Float(clampedLanes) * safeLaneW
        let innerWidth = max(0.20, roadWidth - 2.0 * safeBorderW)
        let rawU = ((Float(laneIndex) + 0.5) * safeLaneW - safeBorderW) / innerWidth
        return min(1.0, max(0.0, rawU))
    }

    /// Computes the arc-length stop-line position `sRoundaboutEntry` along the final active route polyline
    /// (`fullPts` / `fullCum`) where the approach meets a same-level roundabout ring (`roadForm == 1`),
    /// returning `nil` when no roundabout is present or when `sEntry < 3.0m` (short-approach guard).
    public static func computeRoundaboutEntryArc(
        routePoints: [CGPoint],
        routeZ: [Float],
        routeCumulativeLengths: [Float],
        sFork: Float,
        forkAnchor: CGPoint,
        segments: [SHJunctionLocalSegment],
        stopLineClearanceMeters: Float = 1.5
    ) -> (sEntry: Float, approachUVVOffsetMeters: Float)? {
        guard routePoints.count >= 2,
              routeZ.count == routePoints.count,
              routeCumulativeLengths.count == routePoints.count,
              let totalLen = routeCumulativeLengths.last,
              totalLen.isFinite, totalLen > 5.0,
              sFork.isFinite,
              forkAnchor.x.isFinite, forkAnchor.y.isFinite else {
            return nil
        }

        let forkSample = samplePolyline3D(
            points: routePoints,
            zValues: routeZ,
            cumulativeLengths: routeCumulativeLengths,
            atArcMeters: sFork
        )
        let forkZ = forkSample.z
        guard forkZ.isFinite else { return nil }

        var foundSameLevelRoundabout = false
        var minRingS: Float = .greatestFiniteMagnitude

        for seg in segments where seg.roadForm == 1 && seg.points.count >= 2 {
            guard !seg.points.contains(where: { !$0.x.isFinite || !$0.y.isFinite }) else { continue }
            let distToFork = minDistanceToPolyline2D(forkAnchor, polyline: seg.points)
            guard distToFork <= 25.0 else { continue }

            let segZ = resolvedZ(for: seg)
            let nearestZ = nearestElevationOnPolyline(to: forkAnchor, polyline: seg.points, zValues: segZ)
            guard nearestZ.isFinite, Swift.abs(nearestZ - forkZ) <= 2.2 else { continue }

            foundSameLevelRoundabout = true

            if seg.isOnActiveRoute {
                for pt in seg.points {
                    let proj = projectPointOntoPolyline(pt, polyline: routePoints, cumulativeLengths: routeCumulativeLengths)
                    if proj.arcMeters.isFinite && proj.arcMeters <= sFork + 12.0 && proj.arcMeters < minRingS {
                        minRingS = proj.arcMeters
                    }
                }
            } else {
                let segLanes = inferredLaneCount(
                    frc: seg.frc,
                    widthLevel: seg.widthDecimeters,
                    isRamp: seg.isRamp,
                    roadForm: seg.roadForm
                )
                let matchTol = max(4.5, Float(segLanes) * standardLaneWidthMeters * 0.5 + 1.0)
                for i in 0..<(seg.points.count - 1) {
                    let a = seg.points[i]
                    let b = seg.points[i + 1]
                    let segLen = Float(hypot(b.x - a.x, b.y - a.y))
                    let rawRatio = min(segLen / 2.0, 32.0)
                    let steps = (segLen.isFinite && segLen > 2.0 && rawRatio.isFinite) ? min(32, max(2, Int(ceil(rawRatio)))) : 1
                    for step in 0...steps {
                        let t = CGFloat(step) / CGFloat(steps)
                        let pt = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                        let proj = projectPointOntoPolyline(pt, polyline: routePoints, cumulativeLengths: routeCumulativeLengths)
                        if proj.distanceMeters <= matchTol && proj.arcMeters <= sFork + 12.0 && proj.arcMeters < minRingS {
                            minRingS = proj.arcMeters
                        }
                    }
                }
            }
        }

        guard foundSameLevelRoundabout else { return nil }

        let anchorS = (minRingS < .greatestFiniteMagnitude) ? min(minRingS, sFork) : sFork
        let clearance = (stopLineClearanceMeters.isFinite && stopLineClearanceMeters >= 0.0) ? stopLineClearanceMeters : 1.5
        let sEntry = anchorS - clearance
        guard sEntry.isFinite, sEntry >= 3.0, sEntry < totalLen - 1.0 else {
            return nil
        }

        let repeatM = asphaltTextureRepeatMeters
        let uvOffset = ceil(sEntry / repeatM) * repeatM - sEntry
        return (sEntry: sEntry, approachUVVOffsetMeters: uvOffset)
    }
}

// MARK: - Bounded Process-Wide Texture Cache Core (Pure Logic, Sendable & Unit-Testable)

/// Pure bounded LRU key-value store backing `SHJunction3DTextureCache` (default cap: 24 entries).
public struct SHJunction3DTextureCacheStore<Value: Sendable>: Sendable {
    public static var defaultMaxEntries: Int { 24 }

    public let maxEntries: Int
    private var entries: [String: Value] = [:]
    private var accessOrder: [String] = []

    public init(maxEntries: Int = Self.defaultMaxEntries) {
        self.maxEntries = max(1, maxEntries)
    }

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var orderedKeys: [String] { accessOrder }

    public mutating func value(forKey key: String) -> Value? {
        guard let existing = entries[key] else { return nil }
        touchKey(key)
        return existing
    }

    public mutating func setValue(_ value: Value, forKey key: String) {
        if entries[key] != nil {
            entries[key] = value
            touchKey(key)
            return
        }
        while entries.count >= maxEntries, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        entries[key] = value
        accessOrder.append(key)
    }

    public mutating func removeAll() {
        entries.removeAll(keepingCapacity: false)
        accessOrder.removeAll(keepingCapacity: false)
    }

    private mutating func touchKey(_ key: String) {
        if let idx = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: idx)
        }
        accessOrder.append(key)
    }
}

// MARK: - SwiftUI Entrypoint

/// Real-time SceneKit 3D first-person junction renderer with Metal background safety,
/// process-wide texture cache, async two-stage background scene builder, reusable prewarmed SCNView pool,
/// lane-conserving C¹ Y-fork splits, filleted 90° turns, safe bridge piers, and semi-transparent OSM buildings.
public struct JunctionFirstPerson3DView: View {
    public let payload: SHJunctionFallbackPayload
    public let geometry: SHJunctionLocalGeometry
    public let buildings: [SHJunctionLocalBuilding]
    public let isDark: Bool
    public let routeGlowHex: String
    public let userCoordinate: CLLocationCoordinate2D?
    public let userHeadingDegrees: Double
    public let isResizing: Bool

    public init(
        payload: SHJunctionFallbackPayload,
        geometry: SHJunctionLocalGeometry,
        buildings: [SHJunctionLocalBuilding] = [],
        isDark: Bool,
        routeGlowHex: String,
        userCoordinate: CLLocationCoordinate2D? = nil,
        userHeadingDegrees: Double = 0.0,
        isResizing: Bool = false
    ) {
        self.payload = payload
        self.geometry = geometry
        self.buildings = buildings
        self.isDark = isDark
        self.routeGlowHex = routeGlowHex
        self.userCoordinate = userCoordinate
        self.userHeadingDegrees = userHeadingDegrees
        self.isResizing = isResizing
    }

    public var body: some View {
        #if canImport(SceneKit) && canImport(UIKit)
        JunctionFirstPerson3DRepresentable(
            payload: payload,
            geometry: geometry,
            buildings: buildings,
            isDark: isDark,
            routeGlowHex: routeGlowHex,
            userCoordinate: userCoordinate,
            userHeadingDegrees: userHeadingDegrees,
            isResizing: isResizing
        )
        #else
        Color(isDark ? .black : .gray)
        #endif
    }
}

// MARK: - Process-Wide Texture Cache, Prewarmed SCNView Pool & Metal-Safe Async Coordinator

#if canImport(SceneKit) && canImport(UIKit)
/// Transfers an immutable `UIImage` produced by pure CoreGraphics `CGContext` across concurrency domains.
private struct SendableImageBox: @unchecked Sendable {
    let image: UIImage
}

/// Holds a `NotificationCenter` observer token solely for deregistration on teardown.
private struct SendableObserverBox: @unchecked Sendable {
    let token: NSObjectProtocol
}

/// Process-wide thread-safe texture cache shared across junctions to eliminate redundant
/// `1024×1024` CoreGraphics asphalt and sky gradient redraws (bounded to 24 asphalt textures,
/// automatically purged on `UIApplication.didReceiveMemoryWarningNotification`).
public final class SHJunction3DTextureCache: Sendable {
    public static let shared = SHJunction3DTextureCache(observeMemoryWarnings: true)
    public static let defaultMaxAsphaltEntries: Int = SHJunction3DTextureCacheStore<Int>.defaultMaxEntries

    private struct CacheState: Sendable {
        var asphalt: SHJunction3DTextureCacheStore<SendableImageBox>
        var sky: [Bool: SendableImageBox] = [:]
        var contextRoad: [Bool: SendableImageBox] = [:]
        var plaza: [Bool: SendableImageBox] = [:]
        var memoryWarningObserver: SendableObserverBox?
    }

    private let state: Mutex<CacheState>

    public init(maxAsphaltEntries: Int = defaultMaxAsphaltEntries, observeMemoryWarnings: Bool = false) {
        self.state = Mutex(CacheState(
            asphalt: SHJunction3DTextureCacheStore<SendableImageBox>(maxEntries: maxAsphaltEntries)
        ))
        if observeMemoryWarnings {
            Task { @MainActor [weak self] in
                self?.installMemoryWarningObserverIfNeeded()
            }
        }
    }

    deinit {
        let token = state.withLock { s -> SendableObserverBox? in
            let existing = s.memoryWarningObserver
            s.memoryWarningObserver = nil
            return existing
        }
        if let token {
            NotificationCenter.default.removeObserver(token.token)
        }
    }

    @MainActor
    public func installMemoryWarningObserverIfNeeded() {
        let alreadyInstalled = state.withLock { $0.memoryWarningObserver != nil }
        guard !alreadyInstalled else { return }
        let token = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearAll()
        }
        let tokenBox = SendableObserverBox(token: token)
        let redundant = state.withLock { s -> SendableObserverBox? in
            if s.memoryWarningObserver == nil {
                s.memoryWarningObserver = tokenBox
                return nil
            }
            return tokenBox
        }
        if let redundant {
            NotificationCenter.default.removeObserver(redundant.token)
        }
    }

    public var maxAsphaltEntries: Int {
        state.withLock { $0.asphalt.maxEntries }
    }

    public var asphaltCount: Int {
        state.withLock { $0.asphalt.count }
    }

    public var skyCount: Int {
        state.withLock { $0.sky.count }
    }

    public var contextRoadCount: Int {
        state.withLock { $0.contextRoad.count }
    }

    public var plazaCount: Int {
        state.withLock { $0.plaza.count }
    }

    public func asphaltImage(forKey key: String) -> UIImage? {
        let box = state.withLock { $0.asphalt.value(forKey: key) }
        return box?.image
    }

    public func storeAsphaltImage(_ image: UIImage, forKey key: String) {
        let box = SendableImageBox(image: image)
        state.withLock { $0.asphalt.setValue(box, forKey: key) }
    }

    /// Returns a cached asphalt texture or renders it outside the lock before inserting into the LRU store.
    public func asphaltImage(forKey key: String, builder: () -> UIImage) -> UIImage {
        if let cached = state.withLock({ $0.asphalt.value(forKey: key) }) {
            return cached.image
        }
        let built = builder()
        let box = SendableImageBox(image: built)
        state.withLock { $0.asphalt.setValue(box, forKey: key) }
        return built
    }

    public func skyImageIfCached(isDark: Bool) -> UIImage? {
        let box = state.withLock { $0.sky[isDark] }
        return box?.image
    }

    /// Returns a cached sky gradient image or renders it outside the lock before storing.
    public func skyImage(isDark: Bool, builder: () -> UIImage) -> UIImage {
        if let cached = state.withLock({ $0.sky[isDark] }) {
            return cached.image
        }
        let built = builder()
        let box = SendableImageBox(image: built)
        state.withLock { $0.sky[isDark] = box }
        return built
    }

    public func contextRoadImageIfCached(isDark: Bool) -> UIImage? {
        let box = state.withLock { $0.contextRoad[isDark] }
        return box?.image
    }

    /// Returns a cached bordered context-road texture for roads connected to the current junction.
    public func contextRoadImage(isDark: Bool, builder: () -> UIImage) -> UIImage {
        if let cached = state.withLock({ $0.contextRoad[isDark] }) {
            return cached.image
        }
        let built = builder()
        let box = SendableImageBox(image: built)
        state.withLock { $0.contextRoad[isDark] = box }
        return built
    }

    public func plazaImageIfCached(isDark: Bool) -> UIImage? {
        let box = state.withLock { $0.plaza[isDark] }
        return box?.image
    }

    /// Returns a cached uniform asphalt texture for clean urban intersection plazas (stored separately from the 24-entry asphalt LRU).
    public func plazaImage(isDark: Bool, builder: () -> UIImage) -> UIImage {
        if let cached = state.withLock({ $0.plaza[isDark] }) {
            return cached.image
        }
        let built = builder()
        let box = SendableImageBox(image: built)
        state.withLock { $0.plaza[isDark] = box }
        return built
    }

    public func clearAll() {
        state.withLock { s in
            s.asphalt.removeAll()
            s.sky.removeAll(keepingCapacity: false)
            s.contextRoad.removeAll(keepingCapacity: false)
            s.plaza.removeAll(keepingCapacity: false)
        }
    }
}

private final class StaticJunctionSCNView: SCNView {
    var onNeedsStaticRedraw: (() -> Void)?
    var hasPendingRedrawCheck: (() -> Bool)?
    var isResizing: Bool = false
    private var lastLaidOutSize: CGSize = .zero
    private var hasDeferredRedrawWhileResizing: Bool = false

    func resetLayoutTracking() {
        lastLaidOutSize = .zero
        hasDeferredRedrawWhileResizing = false
    }

    func markDeferredRedraw() {
        hasDeferredRedrawWhileResizing = true
    }

    func consumeDeferredRedraw() -> Bool {
        let sizeChanged = Swift.abs(bounds.width - lastLaidOutSize.width) > 0.5
            || Swift.abs(bounds.height - lastLaidOutSize.height) > 0.5
        let needed = hasDeferredRedrawWhileResizing || sizeChanged
        hasDeferredRedrawWhileResizing = false
        if bounds.width > 1, bounds.height > 1 {
            lastLaidOutSize = bounds.size
        }
        return needed
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil,
              UIApplication.shared.applicationState == .active,
              bounds.width > 1,
              bounds.height > 1 else {
            return
        }
        let dw = Swift.abs(bounds.width - lastLaidOutSize.width)
        let dh = Swift.abs(bounds.height - lastLaidOutSize.height)
        let pendingReady = hasPendingRedrawCheck?() ?? false
        if dw > 0.5 || dh > 0.5 || pendingReady {
            if isResizing {
                hasDeferredRedrawWhileResizing = true
                return
            }
            lastLaidOutSize = bounds.size
            onNeedsStaticRedraw?()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil,
              UIApplication.shared.applicationState == .active,
              bounds.width > 1,
              bounds.height > 1 else {
            return
        }
        if isResizing {
            hasDeferredRedrawWhileResizing = true
            return
        }
        lastLaidOutSize = bounds.size
        onNeedsStaticRedraw?()
    }
}

/// Reusable single-instance `StaticJunctionSCNView` pool eliminating the 150–300ms Metal pipeline
/// cold-start hitch across junction popups. Automatically drains on background entry, memory warnings,
/// or serious/critical thermal states to guarantee zero background Metal crashes and zero idle power draw.
@MainActor
public final class SHJunction3DViewPool {
    public static let shared = SHJunction3DViewPool()

    private var pooledView: StaticJunctionSCNView?
    private var hasPrewarmed: Bool = false
    private var lifecycleObservers: [NSObjectProtocol] = []

    private init() {
        SHJunction3DTextureCache.shared.installMemoryWarningObserverIfNeeded()
        installObservers()
    }

    public var hasPooledView: Bool {
        pooledView != nil
    }

    private static func isThermalSeriousOrCritical() -> Bool {
        let state = ProcessInfo.processInfo.thermalState
        return state == .serious || state == .critical
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        let bgObs = nc.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.releasePooledView()
            }
        }
        let memObs = nc.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.releasePooledView()
            }
        }
        let thermalObs = nc.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if Self.isThermalSeriousOrCritical() {
                    self?.releasePooledView()
                }
            }
        }
        lifecycleObservers = [bgObs, memObs, thermalObs]
    }

    /// Lightweight foreground-only prewarm initializing `MTLDevice`/`SCNRenderer` and CPU sky textures
    /// with zero ongoing GPU rendering or background power draw.
    public func prewarmIfNeeded() {
        guard !hasPrewarmed,
              pooledView == nil,
              UIApplication.shared.applicationState == .active,
              !Self.isThermalSeriousOrCritical() else {
            return
        }
        SHJunction3DTextureCache.shared.installMemoryWarningObserverIfNeeded()
        let view = makeConfiguredView(isDark: true)
        // Briefly attach an empty scene to initialize SCNRenderer/MTLDevice without submitting GPU frames.
        let warmupScene = SCNScene()
        warmupScene.isPaused = true
        view.scene = warmupScene
        view.rendersContinuously = false
        view.isPlaying = false
        view.scene = nil
        pooledView = view
        hasPrewarmed = true

        // Pre-populate tiny CPU sky & bordered context-road textures off the main thread (pure CoreGraphics, zero Metal).
        Task.detached(priority: .utility) {
            _ = SHJunction3DTextureCache.shared.skyImage(isDark: true) {
                SHJunction3DSceneBuilder.makeSkyGradientImage(isDark: true)
            }
            _ = SHJunction3DTextureCache.shared.skyImage(isDark: false) {
                SHJunction3DSceneBuilder.makeSkyGradientImage(isDark: false)
            }
            _ = SHJunction3DTextureCache.shared.contextRoadImage(isDark: true) {
                SHJunction3DSceneBuilder.makeConnectedContextRoadTexture(isDark: true)
            }
            _ = SHJunction3DTextureCache.shared.contextRoadImage(isDark: false) {
                SHJunction3DSceneBuilder.makeConnectedContextRoadTexture(isDark: false)
            }
            _ = SHJunction3DTextureCache.shared.plazaImage(isDark: true) {
                SHJunction3DSceneBuilder.makeCleanPlazaTexture(isDark: true)
            }
            _ = SHJunction3DTextureCache.shared.plazaImage(isDark: false) {
                SHJunction3DSceneBuilder.makeCleanPlazaTexture(isDark: false)
            }
        }
    }

    fileprivate func acquireView(isDark: Bool) -> StaticJunctionSCNView {
        SHJunction3DTextureCache.shared.installMemoryWarningObserverIfNeeded()
        if let candidate = pooledView {
            pooledView = nil
            // Safety guard: never reuse a view still attached to a superview or window.
            if candidate.superview == nil && candidate.window == nil {
                configureView(candidate, isDark: isDark)
                return candidate
            }
        }
        return makeConfiguredView(isDark: isDark)
    }

    fileprivate func recycleView(_ scnView: SCNView) {
        scrubView(scnView)

        guard let staticView = scnView as? StaticJunctionSCNView else { return }
        guard UIApplication.shared.applicationState == .active,
              !Self.isThermalSeriousOrCritical(),
              pooledView == nil else {
            return
        }

        if staticView.superview == nil && staticView.window == nil {
            pooledView = staticView
            hasPrewarmed = true
            return
        }

        // SwiftUI's dismantleUIView can run immediately before UIKit removes the view from its superview;
        // retain `staticView` for one MainActor turn so teardown completes detachment before deciding to pool or drop.
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.pooledView == nil,
                  staticView.superview == nil,
                  staticView.window == nil,
                  UIApplication.shared.applicationState == .active,
                  !Self.isThermalSeriousOrCritical() else {
                return
            }
            self.scrubView(staticView)
            self.pooledView = staticView
            self.hasPrewarmed = true
        }
    }

    public func releasePooledView() {
        if let view = pooledView {
            scrubView(view)
        }
        pooledView = nil
        hasPrewarmed = false
    }

    private func makeConfiguredView(isDark: Bool) -> StaticJunctionSCNView {
        let scnView = StaticJunctionSCNView(frame: .zero)
        configureView(scnView, isDark: isDark)
        return scnView
    }

    private func configureView(_ scnView: StaticJunctionSCNView, isDark: Bool) {
        scnView.onNeedsStaticRedraw = nil
        scnView.hasPendingRedrawCheck = nil
        scnView.isResizing = false
        scnView.resetLayoutTracking()
        scnView.delegate = nil
        scnView.backgroundColor = isDark
            ? UIColor(shioriHex: "#182C4D")
            : UIColor(shioriHex: "#DCE9F7")
        scnView.preferredFramesPerSecond = 30
        scnView.antialiasingMode = .multisampling2X
        scnView.allowsCameraControl = false
        scnView.autoenablesDefaultLighting = false
        scnView.rendersContinuously = false
        scnView.isPlaying = false
        scnView.isUserInteractionEnabled = false
        scnView.clipsToBounds = true
        scnView.contentMode = .scaleToFill
    }

    private func scrubView(_ scnView: SCNView) {
        if let staticView = scnView as? StaticJunctionSCNView {
            staticView.onNeedsStaticRedraw = nil
            staticView.hasPendingRedrawCheck = nil
            staticView.isResizing = false
            staticView.resetLayoutTracking()
        }
        scnView.rendersContinuously = false
        scnView.isPlaying = false
        scnView.delegate = nil
        scnView.pointOfView = nil
        let oldScene = scnView.scene
        scnView.scene = nil
        if let oldScene {
            oldScene.isPaused = true
            oldScene.background.contents = nil
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            SCNTransaction.animationDuration = 0.0
            SHJunction3DSceneBuilder.purgeChildren(of: oldScene.rootNode)
            SCNTransaction.commit()
            SCNTransaction.flush()
        }
    }
}

private struct GuidanceBuildSpec: Sendable {
    let fullPts: [CGPoint]
    let fullZ: [Float]
    let fullCum: [Float]
    let sFork: Float
    let totalRouteLen: Float
    let mainTurnAngleDeg: Float
    let layout: SHJunctionForkLaneLayout
    let laneCount: UInt8
    let recommendedLaneMask: UInt8
    let isDark: Bool
    let routeGlowHex: String
    let roadWidths: [Float]?
    let precomputedBandPts: [CGPoint]?
    let precomputedBandZ: [Float]?
    let precomputedBaseBandW: Float?
    let precomputedExitRoadWidth: Float?
    let precomputedChevPeriod: Float?
    let precomputedSCamOnBand: Float?

    init(
        fullPts: [CGPoint],
        fullZ: [Float],
        fullCum: [Float],
        sFork: Float,
        totalRouteLen: Float,
        mainTurnAngleDeg: Float,
        layout: SHJunctionForkLaneLayout,
        laneCount: UInt8,
        recommendedLaneMask: UInt8,
        isDark: Bool,
        routeGlowHex: String,
        roadWidths: [Float]?,
        precomputedBandPts: [CGPoint]? = nil,
        precomputedBandZ: [Float]? = nil,
        precomputedBaseBandW: Float? = nil,
        precomputedExitRoadWidth: Float? = nil,
        precomputedChevPeriod: Float? = nil,
        precomputedSCamOnBand: Float? = nil
    ) {
        self.fullPts = fullPts
        self.fullZ = fullZ
        self.fullCum = fullCum
        self.sFork = sFork
        self.totalRouteLen = totalRouteLen
        self.mainTurnAngleDeg = mainTurnAngleDeg
        self.layout = layout
        self.laneCount = laneCount
        self.recommendedLaneMask = recommendedLaneMask
        self.isDark = isDark
        self.routeGlowHex = routeGlowHex
        self.roadWidths = roadWidths
        self.precomputedBandPts = precomputedBandPts
        self.precomputedBandZ = precomputedBandZ
        self.precomputedBaseBandW = precomputedBaseBandW
        self.precomputedExitRoadWidth = precomputedExitRoadWidth
        self.precomputedChevPeriod = precomputedChevPeriod
        self.precomputedSCamOnBand = precomputedSCamOnBand
    }
}

private struct PreparedRGBAColor: Sendable, Equatable {
    let r: Float
    let g: Float
    let b: Float
    let a: Float

    var uiColor: UIColor {
        UIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    func makeCGColor() -> CGColor {
        CGColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }
}


extension SHJunction3DMath {
    public static let minBridgeClearanceMeters: Float = 5.8

    // MARK: - Undivided Two-Way Road Layout & Oneway Normalization (v3.5.13 Build 67)

    public struct UndividedTwoWayLayout: Sendable, Equatable {
        public let isDividedCenter: Bool
        public let fwdLanes: Int
        public let oppLanes: Int
        public let totalLanes: Int
        public let laneW: CGFloat
        public let totalWidth: CGFloat
        public let yellowCenterLat: CGFloat?
        public var laneWidth: CGFloat { laneW }
        public var deckWidth: CGFloat { totalWidth }

        public init(
            isDividedCenter: Bool,
            fwdLanes: Int,
            oppLanes: Int,
            totalLanes: Int,
            laneW: CGFloat,
            totalWidth: CGFloat,
            yellowCenterLat: CGFloat?
        ) {
            self.isDividedCenter = isDividedCenter
            self.fwdLanes = fwdLanes
            self.oppLanes = oppLanes
            self.totalLanes = totalLanes
            self.laneW = laneW
            self.totalWidth = totalWidth
            self.yellowCenterLat = yellowCenterLat
        }
    }

    public static func resolveUndividedTwoWayLayout(
        dirLanesIn: Int,
        isSharedAlley: Bool,
        allowThreeFwdTurnBays: Bool = false
    ) -> UndividedTwoWayLayout {
        if isSharedAlley {
            return UndividedTwoWayLayout(
                isDividedCenter: false,
                fwdLanes: 1,
                oppLanes: 0,
                totalLanes: 1,
                laneW: 4.10,
                totalWidth: 4.10,
                yellowCenterLat: nil
            )
        }
        let maxFwd = allowThreeFwdTurnBays ? 3 : 2
        let fwdLanes = max(1, min(maxFwd, dirLanesIn))
        let oppLanes = fwdLanes >= 3 ? 1 : fwdLanes
        let totalLanes = fwdLanes + oppLanes
        let laneW: CGFloat = totalLanes <= 2 ? 3.20 : 3.05
        let totalWidth = CGFloat(totalLanes) * laneW
        let yellowCenterLat = (CGFloat(oppLanes) - CGFloat(totalLanes) * 0.5) * laneW
        return UndividedTwoWayLayout(
            isDividedCenter: true,
            fwdLanes: fwdLanes,
            oppLanes: oppLanes,
            totalLanes: totalLanes,
            laneW: laneW,
            totalWidth: totalWidth,
            yellowCenterLat: yellowCenterLat
        )
    }

    /// Maps a forward-direction lane index (`0..<fwdLanes`, left-to-right within the forward half)
    /// to its physical lateral offset on the full deck. On undivided two-way roads with a double-yellow
    /// centerline, forward lanes ALWAYS map to `physIdx = oppLanes + clampedIdx` (strictly on the right `+R` side).
    public static func forwardPhysicalLaneCenterOnDeck(
        fwdLaneIdx: Int,
        fwdLanes: Int,
        deckWidth: CGFloat,
        twoWaySpec: UndividedTwoWayLayout?
    ) -> CGFloat {
        if let spec = twoWaySpec, spec.isDividedCenter {
            let clampedFwd = max(0, min(max(1, spec.fwdLanes) - 1, fwdLaneIdx))
            let physIdx = spec.oppLanes + clampedFwd
            let laneW = deckWidth / CGFloat(max(1, spec.totalLanes))
            return (CGFloat(physIdx) + 0.5 - CGFloat(spec.totalLanes) * 0.5) * laneW
        }
        let n = max(1, fwdLanes)
        let clamped = max(0, min(n - 1, fwdLaneIdx))
        let laneW = deckWidth / CGFloat(n)
        return (CGFloat(clamped) + 0.5 - CGFloat(n) * 0.5) * laneW
    }

    /// Returns the lateral center of the forward carriageway when real lane guidance data is absent (D-10 / Gate 1 C3):
    /// - On undivided two-way roads (`isDividedCenter == true`), returns the exact center of the forward half-carriageway
    ///   (`+R` side of the double-yellow centerline) so the guidance ribbon NEVER rides on the double-yellow line.
    /// - On one-way, physically divided, or shared-alley roads, returns `0.0`.
    public static func forwardCarriagewayCenterOffset(
        deckWidth: Float,
        twoWaySpec: UndividedTwoWayLayout?
    ) -> Float {
        if let spec = twoWaySpec, spec.isDividedCenter, spec.totalLanes > 0 {
            let effDeckW = (deckWidth.isFinite && deckWidth > 0.1) ? deckWidth : Float(spec.deckWidth)
            let laneW = effDeckW / Float(spec.totalLanes)
            return ((Float(spec.oppLanes) + Float(spec.fwdLanes) * 0.5) - Float(spec.totalLanes) * 0.5) * laneW
        }
        return 0.0
    }

    /// Normalizes a segment's `onewayFlags`: when `ow == 2` (reverse one-way), reverses both `points` and `zValues`
    /// and sets `normalizedOneway = 1` so `+T` ALWAYS points in the legal forward driving direction.
    public static func normalizeSegmentOnewayDirection(
        points: [CGPoint],
        zValues: [Float],
        onewayFlags: UInt8
    ) -> (points: [CGPoint], zValues: [Float], normalizedOneway: UInt8) {
        let safeZ: [Float]
        if zValues.count == points.count {
            safeZ = zValues.allSatisfy(\.isFinite) ? zValues : zValues.map { $0.isFinite ? $0 : 0.0 }
        } else {
            safeZ = Array(repeating: Float(0.0), count: points.count)
        }
        let ow = onewayFlags & 3
        if ow == 2 {
            return (Array(points.reversed()), Array(safeZ.reversed()), 1)
        }
        return (points, safeZ, ow)
    }

    // MARK: - Module 1: Local Maneuver Window Extraction

    internal struct LocalManeuverWindow: Sendable {
        let points: [CGPoint]
        let zValues: [Float]
        let winStartS: Float
        let winEndS: Float
        let allCum: [Float]
    }

    internal static func extractLocalManeuverWindow(
        rawPts: [CGPoint],
        rawZ: [Float],
        forkAnchor: CGPoint,
        hasNearbyRoundabout: Bool
    ) -> LocalManeuverWindow {
        let alignedZ: [Float]
        if rawZ.count == rawPts.count {
            alignedZ = rawZ.allSatisfy(\.isFinite) ? rawZ : rawZ.map { $0.isFinite ? $0 : 0.0 }
        } else {
            alignedZ = Array(repeating: Float(0.0), count: rawPts.count)
        }
        let pts: [CGPoint]
        let zs: [Float]
        if rawPts.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) {
            pts = rawPts
            zs = alignedZ
        } else {
            var fPts: [CGPoint] = []
            var fZ: [Float] = []
            fPts.reserveCapacity(rawPts.count)
            fZ.reserveCapacity(rawPts.count)
            for i in 0..<rawPts.count where rawPts[i].x.isFinite && rawPts[i].y.isFinite {
                fPts.append(rawPts[i])
                fZ.append(alignedZ[i])
            }
            pts = fPts
            zs = fZ
        }
        guard pts.count >= 2 else {
            return LocalManeuverWindow(points: pts, zValues: zs, winStartS: 0, winEndS: 0, allCum: cumulativeArcLengths(pts))
        }
        let cum = cumulativeArcLengths(pts)
        let tot = cum.last ?? 0.0
        guard tot.isFinite else {
            return LocalManeuverWindow(points: pts, zValues: zs, winStartS: 0, winEndS: 0, allCum: cum)
        }
        let postSpan: Float = hasNearbyRoundabout ? 240.0 : 155.0
        let preSpan: Float = 95.0
        if tot <= preSpan + postSpan + 20.0 {
            return LocalManeuverWindow(points: pts, zValues: zs, winStartS: 0, winEndS: tot, allCum: cum)
        }
        let safeAnchor = (forkAnchor.x.isFinite && forkAnchor.y.isFinite) ? forkAnchor : .zero
        var rawHits: [(s: Float, d: Float)] = []
        for i in 0..<(pts.count - 1) {
            let ax = Float(pts[i].x), ay = Float(pts[i].y)
            let bx = Float(pts[i + 1].x), by = Float(pts[i + 1].y)
            let vx = bx - ax, vy = by - ay
            let len2 = vx * vx + vy * vy
            guard len2.isFinite else { continue }
            let t: Float
            if len2 > 1e-6 {
                let rawT = ((Float(safeAnchor.x) - ax) * vx + (Float(safeAnchor.y) - ay) * vy) / len2
                t = rawT.isFinite ? min(1.0, max(0.0, rawT)) : 0.0
            } else {
                t = 0.0
            }
            let px = ax + vx * t, py = ay + vy * t
            let d = hypot(Float(safeAnchor.x) - px, Float(safeAnchor.y) - py)
            let sHit = cum[i] + sqrt(len2) * t
            if d.isFinite && sHit.isFinite && d <= 24.0 {
                rawHits.append((sHit, d))
            }
        }
        if rawHits.isEmpty {
            let pr = projectPointOntoPolyline(safeAnchor, polyline: pts, cumulativeLengths: cum)
            let prS = pr.arcMeters.isFinite ? pr.arcMeters : 0.0
            let prD = pr.distanceMeters.isFinite ? pr.distanceMeters : 0.0
            rawHits.append((prS, prD))
        }
        rawHits.sort { $0.s < $1.s }
        var clusters: [(bestS: Float, bestD: Float, maxS: Float)] = []
        for h in rawHits {
            if clusters.isEmpty || h.s - clusters[clusters.count - 1].maxS > 36.0 {
                clusters.append((h.s, h.d, h.s))
            } else {
                let lastIdx = clusters.count - 1
                clusters[lastIdx].maxS = h.s
                if h.d < clusters[lastIdx].bestD {
                    clusters[lastIdx].bestD = h.d
                    clusters[lastIdx].bestS = h.s
                }
            }
        }
        guard let firstCluster = clusters.first else {
            return LocalManeuverWindow(points: pts, zValues: zs, winStartS: 0, winEndS: tot, allCum: cum)
        }
        var chosenS = firstCluster.bestS
        var bestScore: Float = -1e9
        for cl in clusters {
            let p0 = samplePolyline3D(points: pts, zValues: zs, cumulativeLengths: cum, atArcMeters: max(0.0, cl.bestS - 22.0))
            let p1 = samplePolyline3D(points: pts, zValues: zs, cumulativeLengths: cum, atArcMeters: max(0.0, cl.bestS - 2.0))
            let dl = hypot(p1.x - p0.x, p1.y - p0.y)
            let alignY: Float = (dl.isFinite && dl > 0.4) ? ((p1.y - p0.y) / dl) : p1.ty
            let score = alignY * 2.5 - cl.bestD * 0.06
            if score.isFinite && score > bestScore { bestScore = score; chosenS = cl.bestS }
        }
        guard chosenS.isFinite else {
            return LocalManeuverWindow(points: pts, zValues: zs, winStartS: 0, winEndS: tot, allCum: cum)
        }
        let winStartS = max(Float(0.0), chosenS - preSpan)
        let winEndS = min(tot, chosenS + postSpan)
        guard winStartS.isFinite && winEndS.isFinite && winEndS > winStartS + 0.1 else {
            return LocalManeuverWindow(points: pts, zValues: zs, winStartS: 0, winEndS: tot, allCum: cum)
        }
        var slPts: [CGPoint] = []
        var slZ: [Float] = []
        let pS = samplePolyline3D(points: pts, zValues: zs, cumulativeLengths: cum, atArcMeters: winStartS)
        slPts.append(CGPoint(x: CGFloat(pS.x), y: CGFloat(pS.y)))
        slZ.append(pS.z)
        for i in 0..<pts.count where cum[i] > winStartS + 0.05 && cum[i] < winEndS - 0.05 {
            slPts.append(pts[i])
            slZ.append(zs[i])
        }
        let pE = samplePolyline3D(points: pts, zValues: zs, cumulativeLengths: cum, atArcMeters: winEndS)
        slPts.append(CGPoint(x: CGFloat(pE.x), y: CGFloat(pE.y)))
        slZ.append(pE.z)
        if slPts.count >= 2 && slPts.count == slZ.count {
            return LocalManeuverWindow(points: slPts, zValues: slZ, winStartS: winStartS, winEndS: winEndS, allCum: cum)
        }
        return LocalManeuverWindow(points: pts, zValues: zs, winStartS: 0, winEndS: tot, allCum: cum)
    }

    // MARK: - Module 2: Roundabout System Analysis

    public struct RoundaboutSystemSpec: Sendable {
        public let center: CGPoint
        public let innerRadius: Float
        public let outerRadius: Float
        public var sInnerEntry: Float
        public var sInnerExit: Float
        public let sFirstRingEntry: Float
        public var sLastRingExit: Float
        public var innerRingWidth: Float

        public init(
            center: CGPoint,
            innerRadius: Float,
            outerRadius: Float,
            sInnerEntry: Float,
            sInnerExit: Float,
            sFirstRingEntry: Float,
            sLastRingExit: Float,
            innerRingWidth: Float
        ) {
            self.center = center
            self.innerRadius = innerRadius
            self.outerRadius = outerRadius
            self.sInnerEntry = sInnerEntry
            self.sInnerExit = sInnerExit
            self.sFirstRingEntry = sFirstRingEntry
            self.sLastRingExit = sLastRingExit
            self.innerRingWidth = innerRingWidth
        }
    }

    internal static func analyzeRoundaboutSystem(
        routePts: [CGPoint],
        routeZ: [Float],
        routeCum: [Float],
        sFork: Float,
        forkAnchor: CGPoint,
        segments: [SHJunctionLocalSegment],
        maneuver: SHManeuverKind
    ) -> RoundaboutSystemSpec? {
        let rbSegs = segments.enumerated().filter {
            !$0.element.isOtherVerticalLayer && !$0.element.isElevated && $0.element.baseTier == 0 && $0.element.roadForm == 1 && $0.element.points.count >= 2
        }
        let isRb = (maneuver == .enterRoundabout) || rbSegs.contains { minDistanceToPolyline2D(forkAnchor, polyline: $0.element.points) <= 22.0 }
        guard isRb, !rbSegs.isEmpty, routePts.count >= 2 else { return nil }

        let tot = routeCum.last ?? 0.0
        var sFirstRing: Float? = nil
        var sLastRing: Float? = nil
        var s = max(Float(0.0), sFork - 70.0)
        while s <= min(tot, sFork + 150.0) {
            let sm = samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: s)
            let pt = CGPoint(x: CGFloat(sm.x), y: CGFloat(sm.y))
            if rbSegs.contains(where: { minDistanceToPolyline2D(pt, polyline: $0.element.points) <= 4.5 }) {
                if sFirstRing == nil { sFirstRing = s }
                sLastRing = s
            }
            s += 2.0
        }
        let effFirst = sFirstRing ?? sFork
        let effLast = sLastRing ?? min(tot, sFork + 36.0)

        let seedRb = rbSegs.filter { minDistanceToPolyline2D(forkAnchor, polyline: $0.element.points) <= 28.0 }
        var innerGroup = Set((seedRb.isEmpty ? rbSegs : seedRb).map(\.offset))
        var grown = true
        var iter = 0
        while grown && iter < 12 {
            iter += 1
            grown = false
            for cand in rbSegs where !innerGroup.contains(cand.offset) {
                let a0 = cand.element.points[0], a1 = cand.element.points[cand.element.points.count - 1]
                for cur in rbSegs where innerGroup.contains(cur.offset) {
                    let b0 = cur.element.points[0], b1 = cur.element.points[cur.element.points.count - 1]
                    if Float(hypot(a0.x - b0.x, a0.y - b0.y)) <= 1.2 || Float(hypot(a0.x - b1.x, a0.y - b1.y)) <= 1.2 ||
                       Float(hypot(a1.x - b0.x, a1.y - b0.y)) <= 1.2 || Float(hypot(a1.x - b1.x, a1.y - b1.y)) <= 1.2 {
                        innerGroup.insert(cand.offset)
                        grown = true
                        break
                    }
                }
            }
        }
        var ringVerts: [CGPoint] = []
        for item in rbSegs where innerGroup.contains(item.offset) {
            ringVerts.append(contentsOf: item.element.points)
        }
        guard ringVerts.count >= 3 else { return nil }
        var minX = CGFloat.greatestFiniteMagnitude, maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for p in ringVerts {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let cx = 0.5 * (minX + maxX)
        let cy = 0.5 * (minY + maxY)
        var rSum: Float = 0.0
        for p in ringVerts { rSum += Float(hypot(p.x - cx, p.y - cy)) }
        let rMean = min(Float(95.0), max(Float(8.0), rSum / Float(ringVerts.count)))

        var maxRingR = rMean
        for item in rbSegs {
            for p in item.element.points {
                let d = Float(hypot(p.x - cx, p.y - cy))
                if d <= rMean * 2.15 { maxRingR = max(maxRingR, d) }
            }
        }
        var sApproachOuter = effFirst
        var sp = effFirst
        while sp >= max(Float(0.0), effFirst - 55.0) {
            let sm = samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: sp)
            if Float(hypot(CGFloat(sm.x) - cx, CGFloat(sm.y) - cy)) <= maxRingR + 5.0 {
                sApproachOuter = sp
            } else { break }
            sp -= 2.0
        }
        var sDepartOuter = effLast
        var sd = effLast
        while sd <= min(tot, effLast + 55.0) {
            let sm = samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: sd)
            if Float(hypot(CGFloat(sm.x) - cx, CGFloat(sm.y) - cy)) <= maxRingR + 5.0 {
                sDepartOuter = sd
            } else { break }
            sd += 2.0
        }
        return RoundaboutSystemSpec(
            center: CGPoint(x: cx, y: cy),
            innerRadius: rMean,
            outerRadius: maxRingR,
            sInnerEntry: effFirst,
            sInnerExit: effLast,
            sFirstRingEntry: sApproachOuter,
            sLastRingExit: sDepartOuter,
            innerRingWidth: 3.0 * standardLaneWidthMeters
        )
    }

    // MARK: - Module 6: Signed Turn Angle & Single-Physical-Lane Selector

    internal static func signedTurnDegreesAtFork(
        points: [CGPoint],
        cumulativeLengths: [Float],
        sFork: Float
    ) -> Float {
        guard points.count >= 2, cumulativeLengths.count == points.count,
              let total = cumulativeLengths.last, total.isFinite, total > 1.0,
              sFork.isFinite else { return 0.0 }
        let dz = Array(repeating: Float(0.0), count: points.count)
        let a = samplePolyline3D(points: points, zValues: dz, cumulativeLengths: cumulativeLengths, atArcMeters: max(0.0, sFork - 12.0))
        var bestAbs: Float = 0.0
        var bestSigned: Float = 0.0
        for ahead: Float in [7.0, 14.0, 24.0, 34.0] {
            let sOut = min(total, sFork + ahead)
            if sOut <= sFork + 1.0 { continue }
            let b = samplePolyline3D(points: points, zValues: dz, cumulativeLengths: cumulativeLengths, atArcMeters: sOut)
            let dot = min(Float(1.0), max(Float(-1.0), a.tx * b.tx + a.ty * b.ty))
            let cross = a.tx * b.ty - a.ty * b.tx
            let deg = acos(dot) * 180.0 / .pi
            if deg > bestAbs {
                bestAbs = deg
                bestSigned = cross >= 0.0 ? -deg : deg
            }
        }
        return bestSigned
    }

    internal static func pickSinglePhysicalLaneIndex(
        laneCount: Int,
        recommendedLaneMask: UInt8,
        arrowMasks: [UInt16]? = nil,
        turnBiasSign: Float
    ) -> Int {
        let n = max(1, min(6, laneCount))
        if n <= 1 { return 0 }
        var cands: [Int] = []
        if recommendedLaneMask != 0 {
            for i in 0..<n where (Int(recommendedLaneMask) & (1 << i)) != 0 {
                cands.append(i)
            }
        }
        if cands.isEmpty, let masks = arrowMasks, !masks.isEmpty, turnBiasSign != 0.0 {
            for i in 0..<min(n, masks.count) {
                let m = masks[i]
                if turnBiasSign < 0.0 && ((m & 0x30) != 0 || (m & 0x80) != 0) { cands.append(i) }
                if turnBiasSign > 0.0 && (m & 0x0C) != 0 { cands.append(i) }
            }
        }
        if cands.isEmpty {
            cands = Array(0..<n)
        }
        if turnBiasSign < 0.0 { return cands[0] }
        if turnBiasSign > 0.0 { return cands[cands.count - 1] }
        let targetCenter = Float(n - 1) * 0.5 + 0.08
        var best = cands[0]
        var bestDist = Float.greatestFiniteMagnitude
        for idx in cands {
            let d = Swift.abs(Float(idx) - targetCenter)
            if d < bestDist { bestDist = d; best = idx }
        }
        return best
    }

    internal static func singlePhysicalLaneOffset(laneCount: Int, laneIdx: Int, roadWidth: Float) -> Float {
        let n = max(1, min(6, laneCount))
        guard n > 1, roadWidth > 0.0 else { return 0.0 }
        let idx = max(0, min(n - 1, laneIdx))
        let laneW = roadWidth / Float(n)
        return (Float(idx) + 0.5 - Float(n) * 0.5) * laneW
    }

    // MARK: - Module 5: Convex CCW Quad Helpers

    internal static func ensureConvexCCWQuad(_ qIn: [CGPoint]) -> [CGPoint]? {
        guard qIn.count == 4,
              qIn.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        var area2: CGFloat = 0.0
        for i in 0..<4 {
            let a = qIn[i], b = qIn[(i + 1) % 4]
            area2 += a.x * b.y - b.x * a.y
        }
        guard area2.isFinite, Swift.abs(area2) > 0.2 else { return nil }
        let q = area2 >= 0 ? qIn : Array(qIn.reversed())
        for i in 0..<4 {
            let a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if !cross.isFinite || cross <= 0.05 { return nil }
        }
        return q
    }

    internal static func insetConvexCCWQuad(_ quad: [CGPoint], inset: Float) -> [CGPoint]? {
        guard inset.isFinite, inset >= 0.0,
              let clean = ensureConvexCCWQuad(quad) else { return nil }
        if inset <= 1e-4 { return clean }
        var lines: [(px: Float, py: Float, ux: Float, uy: Float)] = []
        lines.reserveCapacity(4)
        for i in 0..<4 {
            let a = clean[i], b = clean[(i + 1) % 4]
            let dx = Float(b.x - a.x), dy = Float(b.y - a.y)
            let l = hypot(dx, dy)
            guard l.isFinite, l >= 0.1 else { return nil }
            let nx = -dy / l, ny = dx / l
            let px = Float(a.x) + nx * inset
            let py = Float(a.y) + ny * inset
            guard nx.isFinite, ny.isFinite, px.isFinite, py.isFinite else { return nil }
            lines.append((px, py, dx / l, dy / l))
        }
        let maxCornerShift = max(inset * 4.5, inset + 1.0)
        var out: [CGPoint] = []
        out.reserveCapacity(4)
        for i in 0..<4 {
            let l0 = lines[(i + 3) % 4], l1 = lines[i]
            let det = l0.ux * l1.uy - l0.uy * l1.ux
            let outX: Float
            let outY: Float
            if !det.isFinite || Swift.abs(det) < 1e-3 {
                outX = l1.px
                outY = l1.py
            } else {
                let wx = l1.px - l0.px, wy = l1.py - l0.py
                let t = (wx * l1.uy - wy * l1.ux) / det
                guard t.isFinite else { return nil }
                outX = l0.px + l0.ux * t
                outY = l0.py + l0.uy * t
            }
            guard outX.isFinite, outY.isFinite else { return nil }
            let shift = hypot(outX - Float(clean[i].x), outY - Float(clean[i].y))
            guard shift.isFinite, shift <= maxCornerShift else { return nil }
            out.append(CGPoint(x: CGFloat(outX), y: CGFloat(outY)))
        }
        // Reject inside-out or bowtie-flipped inset quads (e.g. a 0.3m strip inset by 0.24m).
        var outArea2: CGFloat = 0.0
        for i in 0..<4 {
            let a = out[i], b = out[(i + 1) % 4]
            let oa = clean[i], ob = clean[(i + 1) % 4]
            outArea2 += a.x * b.y - b.x * a.y
            let edgeDot = (b.x - a.x) * (ob.x - oa.x) + (b.y - a.y) * (ob.y - oa.y)
            if !edgeDot.isFinite || edgeDot <= 0.0 { return nil }
        }
        guard outArea2.isFinite, outArea2 > 0.2 else { return nil }
        return ensureConvexCCWQuad(out)
    }

    /// Guarantees valid matching UV coordinates whenever a mesh is bound to an image-textured material,
    /// preventing SceneKit's Metal renderer from falling back to pure solid white `(1, 1, 1)` when `texcoord` is absent.
    public static func resolvedMeshTexCoords(
        vertexCount: Int,
        texCoords: [CGPoint]?,
        requiresTexCoords: Bool
    ) -> [CGPoint]? {
        guard vertexCount > 0 else { return nil }
        if let existing = texCoords, existing.count == vertexCount {
            if existing.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) {
                return existing
            }
            return existing.map { pt in
                CGPoint(
                    x: pt.x.isFinite ? pt.x : 0.5,
                    y: pt.y.isFinite ? pt.y : 0.5
                )
            }
        }
        guard requiresTexCoords else { return nil }
        return Array(repeating: CGPoint(x: 0.5, y: 0.5), count: vertexCount)
    }

    public static let pavementArrowZOffsetMeters: Float = 0.125

    internal static func pointInOrNearConvexQuad(_ pt: CGPoint, quad: [CGPoint], margin: Float) -> Bool {
        guard quad.count == 4 else { return false }
        var allPos = true
        var allNeg = true
        for i in 0..<4 {
            let a = quad[i]
            let b = quad[(i + 1) % 4]
            let cr = (b.x - a.x) * (pt.y - a.y) - (b.y - a.y) * (pt.x - a.x)
            if cr < -1e-4 { allPos = false }
            if cr > 1e-4 { allNeg = false }
        }
        if allPos || allNeg { return true }
        if margin > 0.0 {
            let loop = [quad[0], quad[1], quad[2], quad[3], quad[0]]
            return minDistanceToPolyline2D(pt, polyline: loop) <= margin
        }
        return false
    }

    internal struct PrimaryDeckProfile: Sendable {
        let id: String
        let points: [CGPoint]
        let zValues: [Float]
        let cum: [Float]
        let widths: [Float]
        let maxW: Float
    }

    internal static func interpWidthAtCum(_ vals: [Float], cum: [Float], atArc s: Float, fallback: Float) -> Float {
        guard !vals.isEmpty, vals.count == cum.count, cum.count >= 2 else { return fallback }
        for i in 0..<(cum.count - 1) {
            if s <= cum[i + 1] || i == cum.count - 2 {
                let sp = cum[i + 1] - cum[i]
                let t: Float = sp > 1e-4 ? min(1.0, max(0.0, (s - cum[i]) / sp)) : 0.0
                return vals[i] + (vals[i + 1] - vals[i]) * t
            }
        }
        return vals.last ?? fallback
    }

    /// Grade-separates non-joining crossing/overlapping elevated decks over `primaryDecks` to maintain >= 5.8m clearance,
    /// while leaving side-by-side parallel opposing bridge carriageways untouched.
    internal static func applyOverpassGradeSeparation(
        points: [CGPoint],
        zValues: inout [Float],
        cumulativeLengths: [Float],
        widths: [Float],
        maxWidth: Float,
        primaryDecks: [PrimaryDeckProfile],
        isConnectedChain: Bool
    ) -> Bool {
        let tot = cumulativeLengths.last ?? 0.0
        guard points.count >= 2, zValues.count == points.count, cumulativeLengths.count == points.count,
              tot.isFinite, tot >= 2.0 else {
            return false
        }
        var startJoined = false
        var endJoined = false
        for pd in primaryDecks where pd.points.count >= 2 && pd.cum.count == pd.points.count && pd.zValues.count == pd.points.count {
            let p0 = projectPointOntoPolyline(points[0], polyline: pd.points, cumulativeLengths: pd.cum)
            if p0.distanceMeters <= 3.5 {
                let rz0 = samplePolyline3D(points: pd.points, zValues: pd.zValues, cumulativeLengths: pd.cum, atArcMeters: p0.arcMeters).z
                if Swift.abs(zValues[0] - rz0) < 1.8 { startJoined = true }
            }
            let p1 = projectPointOntoPolyline(points[points.count - 1], polyline: pd.points, cumulativeLengths: pd.cum)
            if p1.distanceMeters <= 3.5 {
                let rz1 = samplePolyline3D(points: pd.points, zValues: pd.zValues, cumulativeLengths: pd.cum, atArcMeters: p1.arcMeters).z
                if Swift.abs(zValues[zValues.count - 1] - rz1) < 1.8 { endJoined = true }
            }
        }

        var reqLift = Array(repeating: Float(0.0), count: points.count)
        var hasLift = false
        let cos20: Float = cos(20.0 * .pi / 180.0)

        for k in 0..<points.count {
            let s = cumulativeLengths[k]
            if (startJoined && s < 10.0) || (endJoined && s > tot - 10.0) { continue }
            let pPrev = points[max(0, k - 1)]
            let pNext = points[min(points.count - 1, k + 1)]
            let dl = Float(hypot(pNext.x - pPrev.x, pNext.y - pPrev.y))
            let tx: Float = dl > 1e-3 ? Float(pNext.x - pPrev.x) / dl : 0.0
            let ty: Float = dl > 1e-3 ? Float(pNext.y - pPrev.y) / dl : 1.0
            let hwS = interpWidthAtCum(widths, cum: cumulativeLengths, atArc: s, fallback: maxWidth) * 0.5

            for pd in primaryDecks where pd.points.count >= 2 && pd.cum.count == pd.points.count && pd.zValues.count == pd.points.count {
                let pr = projectPointOntoPolyline(points[k], polyline: pd.points, cumulativeLengths: pd.cum)
                let hwP = interpWidthAtCum(pd.widths, cum: pd.cum, atArc: pr.arcMeters, fallback: pd.maxW) * 0.5
                if pr.distanceMeters > hwP + hwS + 2.4 { continue }
                let ps = samplePolyline3D(points: pd.points, zValues: pd.zValues, cumulativeLengths: pd.cum, atArcMeters: pr.arcMeters)
                let dot = Swift.abs(tx * ps.tx + ty * ps.ty)
                let isCrossingOrOverlap = (dot < cos20) || (pr.distanceMeters < hwP + hwS - 0.65 && !isConnectedChain)
                if !isCrossingOrOverlap { continue }
                if max(zValues[k], ps.z) >= 1.8 && zValues[k] >= ps.z - 0.35 && (zValues[k] - ps.z) < minBridgeClearanceMeters {
                    let need = (ps.z + 6.0) - zValues[k]
                    if need > reqLift[k] {
                        reqLift[k] = need
                        hasLift = true
                    }
                }
            }
        }
        guard hasLift else { return false }

        let maxLift = reqLift.max() ?? 0.0
        for k in 0..<points.count {
            var lift = maxLift
            if startJoined && cumulativeLengths[k] < 24.0 {
                let u = min(Float(1.0), max(Float(0.0), cumulativeLengths[k] / 24.0))
                lift *= u * u * (3.0 - 2.0 * u)
            }
            if endJoined && (tot - cumulativeLengths[k]) < 24.0 {
                let u = min(Float(1.0), max(Float(0.0), (tot - cumulativeLengths[k]) / 24.0))
                lift *= u * u * (3.0 - 2.0 * u)
            }
            if lift.isFinite {
                zValues[k] += lift
            }
        }
        return true
    }

    internal struct PavementArrowExclusionCorridor: Sendable {
        let points: [CGPoint]
        let zValues: [Float]
        let cumLen: [Float]
        let halfWidth: Float
        let requireCrossAngle: Bool
    }

    private static func linearRGBFromHex(_ hex: String) -> (r: Float, g: Float, b: Float) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var intVal: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&intVal)
        let r = Float((intVal >> 16) & 0xFF) / 255.0
        let g = Float((intVal >> 8) & 0xFF) / 255.0
        let b = Float(intVal & 0xFF) / 255.0
        func toLin(_ c: Float) -> Float {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return (toLin(r), toLin(g), toLin(b))
    }

    /// Pure 3D vector forward pavement lane arrows builder (Sendable, off-MainActor safe).
    /// Projects `camXY` onto `points` so filleted vs unfilleted 3km+ route arc-lengths never mismatch.
    internal static func buildPavementLaneArrowVertices(
        points: [CGPoint],
        zValues: [Float],
        lanes: Int,
        twoWaySpec: UndividedTwoWayLayout? = nil,
        recommendedLaneMask: UInt8,
        arrowMasks: [UInt16],
        sCam: Float,
        stopS: Float,
        isDark: Bool,
        camXY: CGPoint,
        normalsOverride: [(rx: Float, ry: Float)]? = nil,
        roadWidthAtS: ((Float) -> Float)? = nil,
        exclusionQuad: [CGPoint]? = nil,
        exclusionQuadMargin: Float = 1.6,
        exclusionCorridors: [PavementArrowExclusionCorridor] = [],
        guidanceBandPts: [CGPoint]? = nil,
        guidanceHalfClear: Float = 1.25
    ) -> (vertices: [(x: Float, y: Float, z: Float)], colors: [Float], arrowCount: Int) {
        let nLanes = max(1, min(6, lanes))
        guard !arrowMasks.isEmpty, points.count >= 2, zValues.count == points.count else {
            return ([], [], 0)
        }
        let cum = cumulativeArcLengths(points)
        let totalLen = cum.last ?? 0.0
        let sCamLocal = projectPointOntoPolyline(camXY, polyline: points, cumulativeLengths: cum).arcMeters
        let effStop = min(totalLen - 1.2, stopS)
        let minS = max(Float(3.0), sCamLocal + 7.8)
        guard effStop - 2.2 >= minS else { return ([], [], 0) }

        var rowStations: [Float] = []
        for candS in [effStop - 5.2, effStop - 21.5] {
            if candS >= minS && candS <= effStop - 2.2 {
                rowStations.append(candS)
            }
        }
        if rowStations.isEmpty && effStop - 2.2 >= minS {
            rowStations.append(max(minS, effStop - 2.8))
        }
        guard !rowStations.isEmpty else { return ([], [], 0) }

        let useNorms = (normalsOverride?.count == points.count)

        struct LocalFrame {
            let cx: Float, cy: Float, s: Float
            let tx: Float, ty: Float
            let rx: Float, ry: Float
        }

        func frameAtS(_ s: Float) -> LocalFrame {
            let cs = min(totalLen, max(0.0, s))
            let cen = samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: cs)
            let pb = samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: max(0.0, cs - 1.6))
            let pf = samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: min(totalLen, cs + 1.6))
            let dl = hypot(pf.x - pb.x, pf.y - pb.y)
            let tx: Float = dl > 1e-3 ? (pf.x - pb.x) / dl : cen.tx
            let ty: Float = dl > 1e-3 ? (pf.y - pb.y) / dl : cen.ty
            var rx: Float = ty
            var ry: Float = -tx
            if useNorms, let nOv = normalsOverride {
                for i in 0..<(cum.count - 1) {
                    if cs <= cum[i + 1] || i == cum.count - 2 {
                        let sp = cum[i + 1] - cum[i]
                        let t: Float = sp > 1e-4 ? min(1.0, max(0.0, (cs - cum[i]) / sp)) : 0.0
                        let nrx = nOv[i].rx + (nOv[i + 1].rx - nOv[i].rx) * t
                        let nry = nOv[i].ry + (nOv[i + 1].ry - nOv[i].ry) * t
                        let nl = hypot(nrx, nry)
                        if nl > 1e-4 && (nrx * rx + nry * ry) > 0.2 {
                            rx = nrx / nl
                            ry = nry / nl
                        }
                        break
                    }
                }
            }
            return LocalFrame(cx: cen.x, cy: cen.y, s: cs, tx: tx, ty: ty, rx: rx, ry: ry)
        }

        let guideCum: [Float]?
        if let gPts = guidanceBandPts, gPts.count >= 2 {
            guideCum = cumulativeArcLengths(gPts)
        } else {
            guideCum = nil
        }
        let cos28: Float = cos(28.0 * .pi / 180.0)
        func isExcluded(_ pt: CGPoint, tx: Float, ty: Float) -> Bool {
            if let quad = exclusionQuad, pointInOrNearConvexQuad(pt, quad: quad, margin: exclusionQuadMargin) {
                return true
            }
            if let gPts = guidanceBandPts, let gCum = guideCum,
               projectPointOntoPolyline(pt, polyline: gPts, cumulativeLengths: gCum).distanceMeters <= guidanceHalfClear {
                return true
            }
            for cor in exclusionCorridors where cor.points.count >= 2 && cor.halfWidth > 0.0 {
                let pr = projectPointOntoPolyline(pt, polyline: cor.points, cumulativeLengths: cor.cumLen)
                if pr.distanceMeters <= cor.halfWidth + 0.6 {
                    if cor.requireCrossAngle {
                        let cs = samplePolyline3D(points: cor.points, zValues: cor.zValues, cumulativeLengths: cor.cumLen, atArcMeters: pr.arcMeters)
                        if Swift.abs(cs.tx * tx + cs.ty * ty) > cos28 { continue }
                    }
                    return true
                }
            }
            return false
        }

        let recLin = linearRGBFromHex(isDark ? "#F4F8FF" : "#243F63")
        let dimLin = linearRGBFromHex(isDark ? "#DCE6F4" : "#516B8A")
        var outVerts: [(x: Float, y: Float, z: Float)] = []
        var outColors: [Float] = []
        var arrowCount = 0

        func evalWorld(_ f: LocalFrame, laneLat: Float, fwd: Float, lat: Float) -> (x: Float, y: Float, z: Float) {
            let zBack = samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: max(0.0, f.s - 2.0)).z
            let zFwd = samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: min(totalLen, f.s + 2.4)).z
            let spanZ = max(Float(0.5), min(totalLen, f.s + 2.4) - max(Float(0.0), f.s - 2.0))
            let dzDs = min(Float(0.14), max(Float(-0.14), (zFwd - zBack) / spanZ))
            let centerZ = samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: f.s).z + pavementArrowZOffsetMeters + 0.002
            return (
                x: f.cx + f.tx * fwd + f.rx * (laneLat + lat),
                y: f.cy + f.ty * fwd + f.ry * (laneLat + lat),
                z: centerZ + dzDs * fwd
            )
        }

        func pushTri(
            _ f: LocalFrame,
            laneLat: Float,
            _ a: (fwd: Float, lat: Float),
            _ b: (fwd: Float, lat: Float),
            _ c: (fwd: Float, lat: Float),
            baseLin: (r: Float, g: Float, b: Float),
            baseAlpha: Float
        ) {
            let pa = evalWorld(f, laneLat: laneLat, fwd: a.fwd, lat: a.lat)
            let pb = evalWorld(f, laneLat: laneLat, fwd: b.fwd, lat: b.lat)
            let pc = evalWorld(f, laneLat: laneLat, fwd: c.fwd, lat: c.lat)
            let midX = (pa.x + pb.x + pc.x) / 3.0
            let midY = (pa.y + pb.y + pc.y) / 3.0
            let fade = Float(borderDistanceFadeFactor(distanceFromCamera: Double(hypot(midX - Float(camXY.x), midY - Float(camXY.y)))))
            let alpha = baseAlpha * (1.0 - 0.65 * fade)
            guard alpha > 0.03 else { return }
            let cross = (pb.x - pa.x) * (pc.y - pa.y) - (pb.y - pa.y) * (pc.x - pa.x)
            guard Swift.abs(cross) > 1e-6 else { return }
            let v0 = pa
            let v1 = cross > 0 ? pb : pc
            let v2 = cross > 0 ? pc : pb
            for v in [v0, v1, v2] {
                let s = localToSceneKit(x: v.x, y: v.y, z: v.z)
                outVerts.append((s.x, s.y, s.z))
                outColors.append(contentsOf: [baseLin.r, baseLin.g, baseLin.b, alpha])
            }
        }

        func pushStripLocal(
            _ f: LocalFrame,
            laneLat: Float,
            _ ptsLoc: [(fwd: Float, lat: Float)],
            halfW: Float,
            baseLin: (r: Float, g: Float, b: Float),
            baseAlpha: Float
        ) {
            guard ptsLoc.count >= 2 else { return }
            var norms: [(nf: Float, nl: Float)] = []
            norms.reserveCapacity(ptsLoc.count)
            for i in 0..<ptsLoc.count {
                let p0 = ptsLoc[max(0, i - 1)]
                let p1 = ptsLoc[min(ptsLoc.count - 1, i + 1)]
                let df = p1.fwd - p0.fwd
                let dl = p1.lat - p0.lat
                let len = max(Float(1e-4), hypot(df, dl))
                norms.append((-dl / len, df / len))
            }
            for i in 0..<(ptsLoc.count - 1) {
                let a = ptsLoc[i], b = ptsLoc[i + 1]
                let na = norms[i], nb = norms[i + 1]
                let aL = (fwd: a.fwd - na.nf * halfW, lat: a.lat - na.nl * halfW)
                let aR = (fwd: a.fwd + na.nf * halfW, lat: a.lat + na.nl * halfW)
                let bR = (fwd: b.fwd + nb.nf * halfW, lat: b.lat + nb.nl * halfW)
                let bL = (fwd: b.fwd - nb.nf * halfW, lat: b.lat - nb.nl * halfW)
                pushTri(f, laneLat: laneLat, aL, aR, bR, baseLin: baseLin, baseAlpha: baseAlpha)
                pushTri(f, laneLat: laneLat, aL, bR, bL, baseLin: baseLin, baseAlpha: baseAlpha)
            }
        }

        func pushHeadLocal(
            _ f: LocalFrame,
            laneLat: Float,
            tipFwd: Float,
            tipLat: Float,
            dirFwd: Float,
            dirLat: Float,
            headLen: Float,
            headHW: Float,
            baseLin: (r: Float, g: Float, b: Float),
            baseAlpha: Float
        ) {
            let l = max(Float(1e-4), hypot(dirFwd, dirLat))
            let uf = dirFwd / l, ul = dirLat / l
            let pf = -ul, pl = uf
            let bf = tipFwd - uf * headLen, bl = tipLat - ul * headLen
            pushTri(
                f, laneLat: laneLat,
                (tipFwd, tipLat),
                (bf - pf * headHW, bl - pl * headHW),
                (bf + pf * headHW, bl + pl * headHW),
                baseLin: baseLin, baseAlpha: baseAlpha
            )
        }

        for sRow in rowStations {
            let f = frameAtS(sRow)
            let roadW = roadWidthAtS?(sRow) ?? (twoWaySpec.map { Float($0.deckWidth) } ?? (Float(nLanes) * standardLaneWidthMeters))
            let maxArrowLanes = twoWaySpec.map { min(nLanes, $0.fwdLanes) } ?? nLanes
            for li in 0..<maxArrowLanes {
                let mask: UInt8 = li < arrowMasks.count ? UInt8(truncatingIfNeeded: arrowMasks[li]) : 0
                if mask == 0 { continue }
                let laneLat = Float(forwardPhysicalLaneCenterOnDeck(
                    fwdLaneIdx: li,
                    fwdLanes: nLanes,
                    deckWidth: CGFloat(roadW),
                    twoWaySpec: twoWaySpec
                ))
                let cWorld = CGPoint(x: CGFloat(f.cx + f.rx * laneLat), y: CGFloat(f.cy + f.ry * laneLat))
                if isExcluded(cWorld, tx: f.tx, ty: f.ty) { continue }

                let isRec = recommendedLaneMask == 0 || ((Int(recommendedLaneMask) & (1 << li)) != 0)
                let baseLin = isRec ? recLin : dimLin
                let baseAlpha: Float = isDark ? (isRec ? 0.94 : 0.48) : (isRec ? 0.88 : 0.54)

                let hasS = (mask & 0x02) != 0 || (mask & 0x40) != 0 || (mask & 0x01) != 0
                let hasR = (mask & 0x08) != 0 || (mask & 0x04) != 0
                let hasL = (mask & 0x20) != 0 || (mask & 0x10) != 0
                let hasU = (mask & 0x80) != 0
                let defS = !hasS && !hasL && !hasR && !hasU
                let stemHW: Float = 0.12

                if (hasS || defS) && !hasL && !hasR && !hasU {
                    pushStripLocal(f, laneLat: laneLat, [(-2.10, 0.0), (1.05, 0.0)], halfW: stemHW, baseLin: baseLin, baseAlpha: baseAlpha)
                    pushHeadLocal(f, laneLat: laneLat, tipFwd: 2.20, tipLat: 0.0, dirFwd: 1.0, dirLat: 0.0, headLen: 1.25, headHW: 0.42, baseLin: baseLin, baseAlpha: baseAlpha)
                } else if !hasS && !hasU && (hasL != hasR) {
                    let dir: Float = hasR ? 1.0 : -1.0
                    let baseLat: Float = -dir * 0.16
                    var curve: [(fwd: Float, lat: Float)] = [(-2.05, baseLat), (0.10, baseLat)]
                    let p0f: Float = 0.10, p0l: Float = baseLat, cf: Float = 1.02, cl: Float = baseLat
                    let p1f: Float = 1.22, p1l: Float = baseLat + dir * 0.52
                    for s in 1...5 {
                        let t = Float(s) / 5.0
                        let omt = 1.0 - t
                        curve.append((
                            omt * omt * p0f + 2.0 * omt * t * cf + t * t * p1f,
                            omt * omt * p0l + 2.0 * omt * t * cl + t * t * p1l
                        ))
                    }
                    pushStripLocal(f, laneLat: laneLat, curve, halfW: stemHW, baseLin: baseLin, baseAlpha: baseAlpha)
                    let df = p1f - cf, dl = p1l - cl, dLen = max(Float(1e-4), hypot(df, dl))
                    pushHeadLocal(f, laneLat: laneLat, tipFwd: p1f + (df / dLen) * 0.48, tipLat: p1l + (dl / dLen) * 0.48, dirFwd: df, dirLat: dl, headLen: 0.92, headHW: 0.40, baseLin: baseLin, baseAlpha: baseAlpha)
                } else if hasU && !hasS && !hasL && !hasR {
                    var uPts: [(fwd: Float, lat: Float)] = [(-2.00, 0.36), (0.72, 0.36)]
                    for s in 1...8 {
                        let th = (Float(s) / 8.0) * .pi
                        uPts.append((0.72 + 0.40 * sin(th), -0.04 + 0.40 * cos(th)))
                    }
                    uPts.append((0.18, -0.44))
                    pushStripLocal(f, laneLat: laneLat, uPts, halfW: 0.11, baseLin: baseLin, baseAlpha: baseAlpha)
                    pushHeadLocal(f, laneLat: laneLat, tipFwd: -0.58, tipLat: -0.44, dirFwd: -1.0, dirLat: 0.0, headLen: 0.85, headHW: 0.36, baseLin: baseLin, baseAlpha: baseAlpha)
                } else {
                    let baseLat: Float = (hasL && !hasR) ? 0.14 : ((!hasL && hasR) ? -0.14 : 0.0)
                    if hasS || defS {
                        pushStripLocal(f, laneLat: laneLat, [(-2.12, baseLat), (1.05, baseLat)], halfW: stemHW, baseLin: baseLin, baseAlpha: baseAlpha)
                        pushHeadLocal(f, laneLat: laneLat, tipFwd: 2.20, tipLat: baseLat, dirFwd: 1.0, dirLat: 0.0, headLen: 1.22, headHW: 0.39, baseLin: baseLin, baseAlpha: baseAlpha)
                    } else {
                        pushStripLocal(f, laneLat: laneLat, [(-2.05, baseLat), (0.25, baseLat)], halfW: stemHW, baseLin: baseLin, baseAlpha: baseAlpha)
                    }
                    for dir: Float in [-1.0, 1.0] {
                        if (dir < 0.0 && !hasL) || (dir > 0.0 && !hasR) { continue }
                        var bPts: [(fwd: Float, lat: Float)] = []
                        let p0f: Float = -0.32, p0l: Float = baseLat, cf: Float = 0.48, cl: Float = baseLat
                        let p1f: Float = 0.68, p1l: Float = baseLat + dir * 0.50
                        for s in 0...5 {
                            let t = Float(s) / 5.0
                            let omt = 1.0 - t
                            bPts.append((
                                omt * omt * p0f + 2.0 * omt * t * cf + t * t * p1f,
                                omt * omt * p0l + 2.0 * omt * t * cl + t * t * p1l
                            ))
                        }
                        pushStripLocal(f, laneLat: laneLat, bPts, halfW: 0.11, baseLin: baseLin, baseAlpha: baseAlpha)
                        let df = p1f - cf, dl = p1l - cl, dLen = max(Float(1e-4), hypot(df, dl))
                        pushHeadLocal(f, laneLat: laneLat, tipFwd: p1f + (df / dLen) * 0.44, tipLat: p1l + (dl / dLen) * 0.44, dirFwd: df, dirLat: dl, headLen: 0.84, headHW: 0.35, baseLin: baseLin, baseAlpha: baseAlpha)
                    }
                }
                arrowCount += 1
            }
        }
        return (outVerts, outColors, arrowCount)
    }

    internal struct CompoundSolidPlazaRibbon: Sendable {
        let id: String
        let name: String
        let points: [CGPoint]
        let zValues: [Float]
        let cum: [Float]
        let widths: [Float]?
        let maxW: Float
        let isAct: Bool

        init(id: String, name: String = "", points: [CGPoint], zValues: [Float], cum: [Float], widths: [Float]?, maxW: Float, isAct: Bool) {
            self.id = id
            self.name = name
            self.points = points
            self.zValues = zValues
            self.cum = cum
            self.widths = widths
            self.maxW = maxW
            self.isAct = isAct
        }
    }

    internal struct CompoundSolidPlazaSpec: Sendable {
        let quad: [CGPoint]
        let loA: Float
        let hiA: Float
        let loB: Float
        let hiB: Float
        let uAx: Float
        let uAy: Float
        let uBx: Float
        let uBy: Float
        let sinTheta: Float
        let forkAnchor: CGPoint
        let forkZ: Float
        let gx: Float
        let gy: Float

        func evalZ(x: Float, y: Float) -> Float {
            forkZ + gx * (x - Float(forkAnchor.x)) + gy * (y - Float(forkAnchor.y))
        }
    }

    /// Self-judging commercial-grade solid compound intersection plaza builder.
    internal static func buildCompoundSolidPlaza(
        forkPoints: [CGPoint],
        forkAnchor: CGPoint,
        forkZ: Float,
        isForkLocallyElevated: Bool,
        canSplit: Bool,
        isSplit: Bool,
        isRoundaboutManeuver: Bool,
        rawTurnDeg: Float,
        maneuver: SHManeuverKind,
        rawRoutePts: [CGPoint],
        rawRouteZ: [Float],
        rawRouteCum: [Float],
        rawSFork: Float,
        renderRoutePts: [CGPoint],
        renderRouteZ: [Float],
        renderRouteCum: [Float],
        renderSFork: Float,
        renderActiveWidths: [Float],
        approachWidth: Float,
        ribbons: [CompoundSolidPlazaRibbon],
        camXY: CGPoint? = nil
    ) -> CompoundSolidPlazaSpec? {
        if isForkLocallyElevated || Swift.abs(forkZ) >= 1.25 || (canSplit && isSplit) || isRoundaboutManeuver {
            return nil
        }
        if (maneuver == .enterRamp || maneuver == .enterRampLeft) && rawTurnDeg < 35.0 {
            return nil
        }
        guard rawRoutePts.count >= 2,
              rawRouteZ.count == rawRoutePts.count,
              rawRouteCum.count == rawRoutePts.count,
              rawSFork.isFinite,
              renderRoutePts.count >= 2,
              renderRouteZ.count == renderRoutePts.count,
              renderRouteCum.count == renderRoutePts.count,
              renderSFork.isFinite else { return nil }

        let nearForkNodes = forkPoints.filter {
            $0.x.isFinite && $0.y.isFinite && Float(hypot($0.x - forkAnchor.x, $0.y - forkAnchor.y)) <= 32.0
        }
        var refX = Float(forkAnchor.x)
        var refY = Float(forkAnchor.y)
        if nearForkNodes.count >= 2 {
            refX = Float(nearForkNodes.reduce(CGFloat(0)) { $0 + $1.x }) / Float(nearForkNodes.count)
            refY = Float(nearForkNodes.reduce(CGFloat(0)) { $0 + $1.y }) / Float(nearForkNodes.count)
        }
        let refPt = CGPoint(x: CGFloat(refX), y: CGFloat(refY))

        let pA0 = samplePolyline3D(points: rawRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: max(0.0, rawSFork - 18.0))
        let pA1 = samplePolyline3D(points: rawRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: max(0.5, rawSFork - 1.5))
        var uAx = pA1.x - pA0.x
        var uAy = pA1.y - pA0.y
        var uAl = hypot(uAx, uAy)
        if uAl < 0.5 {
            uAx = pA1.tx
            uAy = pA1.ty
            uAl = hypot(uAx, uAy)
        }
        guard uAl >= 1e-3 else { return nil }
        uAx /= uAl
        uAy /= uAl
        let nAx = uAy
        let nAy = -uAx

        let cos28: Float = cos(28.0 * .pi / 180.0)
        let cos36: Float = cos(36.0 * .pi / 180.0)

        struct CandA {
            let rb: CompoundSolidPlazaRibbon
            let lo: Float, hi: Float, c: Float, w: Float
        }
        struct CandCross {
            let rb: CompoundSolidPlazaRibbon
            let smpX: Float, smpY: Float
            let w: Float, tx: Float, ty: Float, dist: Float
            let minLatA: Float, maxLatA: Float
            var lo: Float = 0, hi: Float = 0, c: Float = 0
        }

        var candA: [CandA] = []
        var candCross: [CandCross] = []
        var candOblique: [CandCross] = []

        for rb in ribbons where rb.points.count >= 2 {
            let pr = projectPointOntoPolyline(refPt, polyline: rb.points, cumulativeLengths: rb.cum)
            let tot = rb.cum.last ?? 0.0
            let p0 = samplePolyline3D(points: rb.points, zValues: rb.zValues, cumulativeLengths: rb.cum, atArcMeters: max(0.0, pr.arcMeters - 4.5))
            let p1 = samplePolyline3D(points: rb.points, zValues: rb.zValues, cumulativeLengths: rb.cum, atArcMeters: min(tot, pr.arcMeters + 4.5))
            let dl = hypot(p1.x - p0.x, p1.y - p0.y)
            if dl < 0.4 { continue }
            let tx = (p1.x - p0.x) / dl
            let ty = (p1.y - p0.y) / dl
            let smp = samplePolyline3D(points: rb.points, zValues: rb.zValues, cumulativeLengths: rb.cum, atArcMeters: pr.arcMeters)
            let w = rb.widths.map { interpWidthAtCum($0, cum: rb.cum, atArc: pr.arcMeters, fallback: rb.maxW) } ?? rb.maxW
            let dotA = Swift.abs(tx * uAx + ty * uAy)

            var minAlA: Float = .greatestFiniteMagnitude
            var maxAlA: Float = -.greatestFiniteMagnitude
            var minLatA: Float = .greatestFiniteMagnitude
            var maxLatA: Float = -.greatestFiniteMagnitude
            for pi in 0..<(rb.points.count - 1) {
                let dx0 = Float(rb.points[pi].x - forkAnchor.x)
                let dy0 = Float(rb.points[pi].y - forkAnchor.y)
                let dx1 = Float(rb.points[pi + 1].x - forkAnchor.x)
                let dy1 = Float(rb.points[pi + 1].y - forkAnchor.y)
                let x0 = dx0 * uAx + dy0 * uAy, y0 = dx0 * nAx + dy0 * nAy
                let x1 = dx1 * uAx + dy1 * uAy, y1 = dx1 * nAx + dy1 * nAy
                let ddx = x1 - x0, ddy = y1 - y0
                var t0: Float = 0.0, t1: Float = 1.0
                func clip(_ p: Float, _ q: Float) -> Bool {
                    if Swift.abs(p) < 1e-6 { return q >= 0.0 }
                    let r = q / p
                    if p < 0.0 {
                        if r > t1 { return false }
                        if r > t0 { t0 = r }
                    } else {
                        if r < t0 { return false }
                        if r < t1 { t1 = r }
                    }
                    return true
                }
                if clip(-ddx, x0 + 36.0) && clip(ddx, 36.0 - x0) && clip(-ddy, y0 + 44.0) && clip(ddy, 44.0 - y0) {
                    for t in [t0, t1] {
                        let al = x0 + t * ddx
                        let lt = y0 + t * ddy
                        minAlA = min(minAlA, al)
                        maxAlA = max(maxAlA, al)
                        minLatA = min(minLatA, lt - w * 0.5)
                        maxLatA = max(maxLatA, lt + w * 0.5)
                    }
                }
            }
            if minAlA == .greatestFiniteMagnitude { continue }

            if dotA >= cos28 {
                if maxAlA >= -10.0 && minAlA <= 22.0 {
                    let cA = (smp.x - Float(forkAnchor.x)) * nAx + (smp.y - Float(forkAnchor.y)) * nAy
                    candA.append(CandA(rb: rb, lo: cA - w * 0.5, hi: cA + w * 0.5, c: cA, w: w))
                }
            } else if dotA <= cos36 {
                let dFork = projectPointOntoPolyline(forkAnchor, polyline: rb.points, cumulativeLengths: rb.cum).distanceMeters
                let dMin = min(pr.distanceMeters, dFork)
                if dMin <= 16.0 {
                    candCross.append(CandCross(rb: rb, smpX: smp.x, smpY: smp.y, w: w, tx: tx, ty: ty, dist: dMin, minLatA: minLatA, maxLatA: maxLatA))
                }
            } else {
                candOblique.append(CandCross(rb: rb, smpX: smp.x, smpY: smp.y, w: w, tx: tx, ty: ty, dist: pr.distanceMeters, minLatA: minLatA, maxLatA: maxLatA))
            }
        }
        guard !candA.isEmpty else { return nil }

        func clusterIntervals<T>(
            _ list: [T],
            loOf: (T) -> Float,
            hiOf: (T) -> Float,
            cOf: (T) -> Float,
            spanLo: Float,
            spanHi: Float,
            maxGap: Float
        ) -> (lo: Float, hi: Float, chosen: [T], distinct: Int)? {
            let reach = list.filter { hiOf($0) >= spanLo - 1.8 && loOf($0) <= spanHi + 1.8 }
            guard !reach.isEmpty else { return nil }
            var seedIdx = 0
            var bestD: Float = .greatestFiniteMagnitude
            for (idx, it) in reach.enumerated() {
                let lo = loOf(it), hi = hiOf(it)
                let d: Float = (lo <= 0.0 && hi >= 0.0) ? 0.0 : min(Swift.abs(lo), Swift.abs(hi))
                if d < bestD { bestD = d; seedIdx = idx }
            }
            var lo = loOf(reach[seedIdx])
            var hi = hiOf(reach[seedIdx])
            var used: Set<Int> = [seedIdx]
            var changed = true
            while changed {
                changed = false
                for (idx, it) in reach.enumerated() where !used.contains(idx) {
                    let gap = max(Float(0.0), max(lo - hiOf(it), loOf(it) - hi))
                    if gap <= maxGap {
                        lo = min(lo, loOf(it))
                        hi = max(hi, hiOf(it))
                        used.insert(idx)
                        changed = true
                    }
                }
            }
            let chosen = used.map { reach[$0] }
            let centers = chosen.map(cOf).sorted()
            var distinct = 0
            var lastC: Float = -1e9
            for c in centers {
                if c - lastC >= 2.8 { distinct += 1; lastC = c }
            }
            return (lo, hi, chosen, distinct)
        }

        var spanLatALo = -approachWidth * 0.5
        var spanLatAHi = approachWidth * 0.5
        for i in 0..<renderRoutePts.count {
            let s = renderRouteCum[i]
            if s >= renderSFork - 16.0 && s <= renderSFork + 34.0 {
                let hw = (i < renderActiveWidths.count ? renderActiveWidths[i] : approachWidth) * 0.5
                let lt = Float(renderRoutePts[i].x - forkAnchor.x) * nAx + Float(renderRoutePts[i].y - forkAnchor.y) * nAy
                spanLatALo = min(spanLatALo, lt - hw)
                spanLatAHi = max(spanLatAHi, lt + hw)
            }
        }
        for cr in candCross + candOblique {
            spanLatALo = min(spanLatALo, cr.minLatA)
            spanLatAHi = max(spanLatAHi, cr.maxLatA)
        }

        let isUTurn = (maneuver == .uTurn) || rawTurnDeg >= 135.0
        var uBx = -nAx
        var uBy = -nAy
        var loA: Float = 0, hiA: Float = 0, loB: Float = 0, hiB: Float = 0
        var sinTheta: Float = 1.0

        if !candCross.isEmpty {
            guard let clA = clusterIntervals(candA, loOf: { $0.lo }, hiOf: { $0.hi }, cOf: { $0.c }, spanLo: spanLatALo, spanHi: spanLatAHi, maxGap: 22.0) else {
                return nil
            }
            var bestCr = candCross[0]
            var bestScore: Float = -1e9
            for cr in candCross {
                let sc = cr.w + (cr.rb.isAct ? 6.0 : 0.0) - cr.dist * 0.35
                if sc > bestScore { bestScore = sc; bestCr = cr }
            }
            uBx = bestCr.tx
            uBy = bestCr.ty
            if uAx * uBy - uAy * uBx < 0.0 { uBx = -uBx; uBy = -uBy }
            sinTheta = uAx * uBy - uAy * uBx
            if !sinTheta.isFinite || sinTheta < sin(34.0 * .pi / 180.0) { return nil }
            let nBx = uBy, nBy = -uBx

            var candB: [CandCross] = []
            for var cr in candCross {
                if Swift.abs(cr.tx * uBx + cr.ty * uBy) >= cos28 {
                    let cB = (cr.smpX - Float(forkAnchor.x)) * nBx + (cr.smpY - Float(forkAnchor.y)) * nBy
                    cr.lo = cB - cr.w * 0.5
                    cr.hi = cB + cr.w * 0.5
                    cr.c = cB
                    candB.append(cr)
                }
            }
            guard !candB.isEmpty else { return nil }

            var spanLatBLo: Float = -.greatestFiniteMagnitude
            var spanLatBHi: Float = .greatestFiniteMagnitude
            var bMin: Float = .greatestFiniteMagnitude
            var bMax: Float = -.greatestFiniteMagnitude
            for ca in clA.chosen {
                let pts = ca.rb.points
                guard pts.count >= 2 else { continue }
                for pi in 0..<(pts.count - 1) {
                    let dx0 = Float(pts[pi].x - forkAnchor.x), dy0 = Float(pts[pi].y - forkAnchor.y)
                    let dx1 = Float(pts[pi + 1].x - forkAnchor.x), dy1 = Float(pts[pi + 1].y - forkAnchor.y)
                    let a0 = dx0 * uAx + dy0 * uAy, a1 = dx1 * uAx + dy1 * uAy
                    let da = a1 - a0
                    var t0: Float = 0.0, t1: Float = 1.0
                    if Swift.abs(da) < 1e-6 {
                        if Swift.abs(a0) > 28.0 { continue }
                    } else {
                        var r0 = (-28.0 - a0) / da
                        var r1 = (28.0 - a0) / da
                        if r0 > r1 { swap(&r0, &r1) }
                        t0 = max(0.0, r0)
                        t1 = min(1.0, r1)
                        if t0 > t1 { continue }
                    }
                    for t in [t0, t1] {
                        let lb = (dx0 + t * (dx1 - dx0)) * nBx + (dy0 + t * (dy1 - dy0)) * nBy
                        bMin = min(bMin, lb - ca.w * 0.5)
                        bMax = max(bMax, lb + ca.w * 0.5)
                    }
                }
            }
            if bMin < bMax { spanLatBLo = bMin; spanLatBHi = bMax }
            guard let clB = clusterIntervals(candB, loOf: { $0.lo }, hiOf: { $0.hi }, cOf: { $0.c }, spanLo: spanLatBLo, spanHi: spanLatBHi, maxGap: 22.0) else {
                return nil
            }

            let spansNearFork = clB.lo <= 11.5 && clB.hi >= -11.5
            if !spansNearFork { return nil }
            let partOblique = candOblique.filter { $0.dist <= 16.0 && ($0.minLatA < clA.lo - 5.5 || $0.maxLatA > clA.hi + 5.5) }.count
            let hasExternalCrossLeg = clB.chosen.contains { $0.minLatA < clA.lo - 5.5 || $0.maxLatA > clA.hi + 5.5 }
            if !hasExternalCrossLeg && !isUTurn { return nil }
            if clA.distinct < 2 && clB.distinct < 2 && partOblique == 0 { return nil }

            loA = clA.lo; hiA = clA.hi
            loB = clB.lo; hiB = clB.hi
        } else if isUTurn {
            guard let clA = clusterIntervals(candA, loOf: { $0.lo }, hiOf: { $0.hi }, cOf: { $0.c }, spanLo: spanLatALo, spanHi: spanLatAHi, maxGap: 14.5),
                  clA.distinct >= 2 else {
                return nil
            }
            uBx = -nAx; uBy = -nAy
            sinTheta = uAx * uBy - uAy * uBx
            if !sinTheta.isFinite || sinTheta < 0.5 { return nil }
            var minTurnAl: Float = -4.0
            var maxTurnAl: Float = 4.0
            for i in 0..<renderRoutePts.count {
                let s = renderRouteCum[i]
                if s >= renderSFork - 12.0 && s <= renderSFork + 18.0 {
                    let al = Float(renderRoutePts[i].x - forkAnchor.x) * uAx + Float(renderRoutePts[i].y - forkAnchor.y) * uAy
                    let hw = (i < renderActiveWidths.count ? renderActiveWidths[i] : approachWidth) * 0.5
                    minTurnAl = min(minTurnAl, al - hw * 0.65)
                    maxTurnAl = max(maxTurnAl, al + hw * 0.65)
                }
            }
            loA = clA.lo; hiA = clA.hi
            loB = min(-3.5, max(-18.0, minTurnAl - 1.2))
            hiB = min(22.0, max(3.5, maxTurnAl + 1.2))
        } else {
            return nil
        }

        if (hiA - loA) < 3.2 || (hiA - loA) > 64.0 || (hiB - loB) < 3.2 || (hiB - loB) > 64.0 {
            return nil
        }

        let nBxF = uBy, nByF = -uBx
        if let cam = camXY {
            let camLatB = Float(cam.x - forkAnchor.x) * nBxF + Float(cam.y - forkAnchor.y) * nByF
            let minSafeLoB = camLatB + 13.0 * sinTheta
            if loB < minSafeLoB {
                if hiB - minSafeLoB < 4.5 { return nil }
                loB = minSafeLoB
            }
        }
        func evalCorner(_ latA: Float, _ latB: Float) -> CGPoint {
            let a = -latA / sinTheta
            let b = latB / sinTheta
            return CGPoint(
                x: forkAnchor.x + CGFloat(a * uBx + b * uAx),
                y: forkAnchor.y + CGFloat(a * uBy + b * uAy)
            )
        }
        let rawQuad = [
            evalCorner(loA, loB),
            evalCorner(hiA, loB),
            evalCorner(hiA, hiB),
            evalCorner(loA, hiB)
        ]
        guard let quad = ensureConvexCCWQuad(rawQuad) else { return nil }

        let camSmp = samplePolyline3D(points: renderRoutePts, zValues: renderRouteZ, cumulativeLengths: renderRouteCum, atArcMeters: max(0.0, renderSFork - 30.0))
        if pointInOrNearConvexQuad(CGPoint(x: CGFloat(camSmp.x), y: CGFloat(camSmp.y)), quad: quad, margin: 3.0) {
            return nil
        }

        var sXX: Float = 0, sXY: Float = 0, sYY: Float = 0, sXZ: Float = 0, sYZ: Float = 0
        for rb in ribbons {
            for i in 0..<min(rb.points.count, rb.zValues.count) {
                let p = rb.points[i]
                if !pointInOrNearConvexQuad(p, quad: quad, margin: 6.0) { continue }
                let dx = Float(p.x - forkAnchor.x), dy = Float(p.y - forkAnchor.y), dz = rb.zValues[i] - forkZ
                if Swift.abs(dz) > 0.75 { continue }
                sXX += dx * dx; sXY += dx * dy; sYY += dy * dy; sXZ += dx * dz; sYZ += dy * dz
            }
        }
        var gx: Float = 0, gy: Float = 0
        let det = sXX * sYY - sXY * sXY
        if det.isFinite && det > 1.0 {
            let candGx = (sYY * sXZ - sXY * sYZ) / det
            let candGy = (sXX * sYZ - sXY * sXZ) / det
            if candGx.isFinite && candGy.isFinite {
                gx = candGx
                gy = candGy
                let gMag = hypot(gx, gy)
                if gMag.isFinite && gMag > 0.014 {
                    gx *= 0.014 / gMag
                    gy *= 0.014 / gMag
                }
            }
        }
        return CompoundSolidPlazaSpec(
            quad: quad, loA: loA, hiA: hiA, loB: loB, hiB: hiB,
            uAx: uAx, uAy: uAy, uBx: uBx, uBy: uBy, sinTheta: sinTheta,
            forkAnchor: forkAnchor, forkZ: forkZ, gx: gx, gy: gy
        )
    }

    internal static func weldSurfacePolylineToSolidPlaza(
        points: [CGPoint],
        zValues: inout [Float],
        plaza: CompoundSolidPlazaSpec
    ) {
        guard points.count == zValues.count, plaza.quad.count == 4 else { return }
        let feather: Float = 5.0
        let loop = [plaza.quad[0], plaza.quad[1], plaza.quad[2], plaza.quad[3], plaza.quad[0]]
        for i in 0..<points.count {
            let p = points[i]
            let tz = plaza.evalZ(x: Float(p.x), y: Float(p.y))
            if pointInOrNearConvexQuad(p, quad: plaza.quad, margin: 0.0) {
                zValues[i] = tz
            } else {
                let d = minDistanceToPolyline2D(p, polyline: loop)
                if d < feather && Swift.abs(zValues[i] - tz) < 1.35 {
                    let u = min(Float(1.0), max(Float(0.0), d / feather))
                    let s = u * u * (3.0 - 2.0 * u)
                    zValues[i] = tz + (zValues[i] - tz) * s
                }
            }
        }
    }
}

private struct PreparedVec3: Sendable {
    let x: Float
    let y: Float
    let z: Float
}

private struct PreparedMeshData: Sendable {
    let vertices: [PreparedVec3]
    let normals: [PreparedVec3]
    let texCoords: [CGPoint]?
    let colorData: Data?
    let indices: [UInt32]
}

private enum PreparedLightingModel: Sendable {
    case lambert
    case constant
}

private enum PreparedMaterialDiffuse: Sendable {
    case solid(PreparedRGBAColor)
    case image(SendableImageBox, repeatT: Bool)
}

private struct PreparedMaterialSpec: Sendable {
    let diffuse: PreparedMaterialDiffuse
    let lightingModel: PreparedLightingModel
    let isDoubleSided: Bool
    let writesToDepthBuffer: Bool
    let readsFromDepthBuffer: Bool
    let usesAlphaBlend: Bool
}

private enum PreparedRoadRenderGeometry: Sendable {
    case mesh(PreparedMeshData)
    case cylinderPier(radius: Float, height: Float, radialSegmentCount: Int, position: PreparedVec3)
    case boxPierCap(width: Float, height: Float, length: Float, chamferRadius: Float, position: PreparedVec3, yawRadians: Float)
}

private struct PreparedRoadRenderItem: Sendable {
    let geometry: PreparedRoadRenderGeometry
    let materialKey: String
    let renderingOrder: Int
}

private struct PreparedRoadScenePlan: Sendable {
    let generation: UInt64
    let roadSignature: String
    let pose: SHJunction3DCameraPose
    let groundY: Float
    let materials: [String: PreparedMaterialSpec]
    let items: [PreparedRoadRenderItem]
    let skyImage: SendableImageBox
    let guidanceSpec: GuidanceBuildSpec?
    let isRoundabout: Bool
}

private struct PreparedBuildingExtrusion: Sendable {
    let cleanRing: [CGPoint]
    let extrudeHeight: Float
    let minHeightMeters: Float
    let alpha: Float
}

private struct PreparedBuildingsPlan: Sendable {
    let generation: UInt64
    let roadSignature: String
    let isDark: Bool
    let items: [PreparedBuildingExtrusion]
}

private struct JunctionFirstPerson3DRepresentable: UIViewRepresentable {
    let payload: SHJunctionFallbackPayload
    let geometry: SHJunctionLocalGeometry
    let buildings: [SHJunctionLocalBuilding]
    let isDark: Bool
    let routeGlowHex: String
    let userCoordinate: CLLocationCoordinate2D?
    let userHeadingDegrees: Double
    let isResizing: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> SCNView {
        let scnView = SHJunction3DViewPool.shared.acquireView(isDark: isDark)

        context.coordinator.attach(scnView: scnView)
        context.coordinator.sync(
            on: scnView,
            payload: payload,
            geometry: geometry,
            buildings: buildings,
            isDark: isDark,
            routeGlowHex: routeGlowHex,
            isResizing: isResizing
        )
        return scnView
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        // Static fork view: GPS coordinate / heading updates never trigger SCNView redraws.
        context.coordinator.sync(
            on: uiView,
            payload: payload,
            geometry: geometry,
            buildings: buildings,
            isDark: isDark,
            routeGlowHex: routeGlowHex,
            isResizing: isResizing
        )
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) {
        coordinator.teardown(scnView: uiView)
    }

    @MainActor
    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        private weak var scnViewRef: SCNView?
        private var scene: SCNScene?
        private var roadRootNode: SCNNode?
        private var buildingsRootNode: SCNNode?
        private var cameraNode: SCNNode?
        private var groundNode: SCNNode?
        private var ambientLightNode: SCNNode?
        private var directionalLightNode: SCNNode?

        private var lastRequestedRoadSignature: String?
        private var lastAppliedRoadSignature: String?
        private var lastAppliedBuildingsRoadSignature: String?
        private var lastIsDark: Bool?
        private var lastRequestedBuildings: [SHJunctionLocalBuilding] = []
        private var isPausedForLifecycle: Bool = false
        private var isResizing: Bool = false
        nonisolated private let renderGate = SHJunction3DStaticRenderGate()

        private struct DeferredSyncRequest {
            let payload: SHJunctionFallbackPayload
            let geometry: SHJunctionLocalGeometry
            let buildings: [SHJunctionLocalBuilding]
            let isDark: Bool
            let routeGlowHex: String
        }

        private var roadBuildGeneration: UInt64 = 0
        private var buildingsBuildGeneration: UInt64 = 0
        private var roadBuildTask: Task<Void, Never>?
        private var buildingsBuildTask: Task<Void, Never>?
        private var pendingRoadPlan: PreparedRoadScenePlan?
        private var pendingBuildingsPlan: PreparedBuildingsPlan?
        private var deferredSyncRequest: DeferredSyncRequest?

        private var lifecycleObservers: [NSObjectProtocol] = []

        func attach(scnView: SCNView) {
            SHJunction3DTextureCache.shared.installMemoryWarningObserverIfNeeded()
            scnViewRef = scnView
            renderGate.reset()
            isResizing = false

            let newScene = SCNScene()
            scene = newScene

            let roadRoot = SCNNode()
            roadRoot.name = "ShioriRoadRoot"
            newScene.rootNode.addChildNode(roadRoot)
            roadRootNode = roadRoot

            let bldRoot = SCNNode()
            bldRoot.name = "ShioriBuildingsRoot"
            newScene.rootNode.addChildNode(bldRoot)
            buildingsRootNode = bldRoot

            let cam = SCNCamera()
            cam.fieldOfView = SHJunction3DMath.effectiveVerticalFovDegrees(for: scnView.bounds.size)
            cam.projectionDirection = .vertical
            cam.zNear = SHJunction3DMath.defaultCameraZNear
            cam.zFar = SHJunction3DMath.defaultCameraZFar
            cam.wantsHDR = false
            let camNode = SCNNode()
            camNode.name = "ShioriFPCamera"
            camNode.camera = cam
            newScene.rootNode.addChildNode(camNode)
            cameraNode = camNode

            let ambLight = SCNLight()
            ambLight.type = .ambient
            let ambNode = SCNNode()
            ambNode.light = ambLight
            newScene.rootNode.addChildNode(ambNode)
            ambientLightNode = ambNode

            let dirLight = SCNLight()
            dirLight.type = .directional
            dirLight.castsShadow = false
            let dirNode = SCNNode()
            dirNode.light = dirLight
            dirNode.eulerAngles = SCNVector3(-Float.pi * 0.34, Float.pi * 0.22, 0)
            newScene.rootNode.addChildNode(dirNode)
            directionalLightNode = dirNode

            let plane = SCNPlane(width: 480, height: 480)
            let gNode = SCNNode(geometry: plane)
            gNode.name = "ShioriGroundPlane"
            gNode.eulerAngles.x = -.pi * 0.5
            gNode.position = SCNVector3(0, -0.25, 0)
            gNode.renderingOrder = -10
            newScene.rootNode.addChildNode(gNode)
            groundNode = gNode

            scnView.scene = newScene
            scnView.pointOfView = camNode
            scnView.delegate = self
            scnView.rendersContinuously = false
            scnView.isPlaying = false

            if let staticView = scnView as? StaticJunctionSCNView {
                staticView.isResizing = false
                staticView.resetLayoutTracking()
                staticView.hasPendingRedrawCheck = { [weak self] in
                    self?.renderGate.hasPendingRenderWhenReady ?? false
                }
                staticView.onNeedsStaticRedraw = { [weak self, weak staticView] in
                    guard let self, let staticView else { return }
                    self.syncCameraFov(on: staticView)
                    guard !self.isResizing else {
                        self.renderGate.markPendingWhenReady()
                        staticView.markDeferredRedraw()
                        return
                    }
                    if self.renderGate.hasPendingRenderWhenReady || self.lastAppliedRoadSignature != nil {
                        self.requestStaticFrameRender(on: staticView, frames: 3)
                    }
                }
            }

            installLifecycleObservers()
            if UIApplication.shared.applicationState == .active {
                isPausedForLifecycle = false
                newScene.isPaused = false
            } else {
                isPausedForLifecycle = true
                newScene.isPaused = true
            }
        }

        /// Deterministic epoch-guarded 3-frame Metal render pulse: guarantees CAMetalLayer compiles PSOs,
        /// commits & presents the latest static road/guidance frame, prevents stale empty frames from
        /// cancelling new pulses (Bug 1A), remembers `hasPendingRenderWhenReady` if not yet attached (Bug 1C),
        /// then drops back to `rendersContinuously = false` (0% idle GPU/CPU load).
        private func requestStaticFrameRender(on scnView: SCNView, frames: Int = 3) {
            guard UIApplication.shared.applicationState == .active,
                  !isPausedForLifecycle,
                  !isResizing,
                  scnView.window != nil,
                  scnView.bounds.width > 1,
                  scnView.bounds.height > 1 else {
                renderGate.markPendingWhenReady()
                return
            }
            _ = renderGate.beginRenderPulse(frames: max(3, frames))
            scnView.scene?.isPaused = false
            scnView.isPlaying = true
            scnView.rendersContinuously = true
            SCNTransaction.flush()
        }

        private func updateResizingState(_ resizing: Bool, on scnView: SCNView) {
            let wasResizing = isResizing
            isResizing = resizing
            syncCameraFov(on: scnView)
            if let staticView = scnView as? StaticJunctionSCNView {
                staticView.isResizing = resizing
                if (wasResizing && !resizing) || (!resizing && renderGate.hasPendingRenderWhenReady) {
                    _ = staticView.consumeDeferredRedraw()
                    requestStaticFrameRender(on: staticView, frames: 3)
                }
            } else if (wasResizing && !resizing) || (!resizing && renderGate.hasPendingRenderWhenReady) {
                requestStaticFrameRender(on: scnView, frames: 3)
            }
        }

        nonisolated func renderer(_ renderer: any SCNSceneRenderer, willRenderScene scene: SCNScene, atTime time: TimeInterval) {
            renderGate.recordWillRenderScene()
        }

        nonisolated func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
            let completedEpoch = renderGate.recordDidRenderScene()
            Task { @MainActor [weak self] in
                self?.handleStaticFrameRendered(completedEpoch: completedEpoch)
            }
        }

        private func handleStaticFrameRendered(completedEpoch: UInt64) {
            let forceStop = isPausedForLifecycle
                || isResizing
                || UIApplication.shared.applicationState != .active
            let result = renderGate.completeFrame(forEpoch: completedEpoch, forceStop: forceStop)
            if result.shouldStopRendering {
                scnViewRef?.rendersContinuously = false
                scnViewRef?.isPlaying = false
            }
        }

        private func installLifecycleObservers() {
            removeLifecycleObservers()
            let nc = NotificationCenter.default
            let resignObs = nc.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pauseForBackground()
                }
            }
            let bgObs = nc.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pauseForBackground()
                }
            }
            let activeObs = nc.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resumeFromBackground()
                }
            }
            lifecycleObservers = [resignObs, bgObs, activeObs]
        }

        private func removeLifecycleObservers() {
            for obs in lifecycleObservers {
                NotificationCenter.default.removeObserver(obs)
            }
            lifecycleObservers.removeAll()
        }

        private func pauseForBackground() {
            isPausedForLifecycle = true
            renderGate.cancelActivePulse(markPendingIfNeeded: true)
            scnViewRef?.rendersContinuously = false
            scnViewRef?.isPlaying = false
            scene?.isPaused = true
        }

        private static func makeRoadSignature(
            payload: SHJunctionFallbackPayload,
            isDark: Bool,
            routeGlowHex: String
        ) -> String {
            let arrowSig = payload.laneArrowMasks.map(String.init).joined(separator: ",")
            let cutInSig = payload.preMergeCutInCoordinate.map {
                String(format: "%.6f,%.6f", $0.latitude, $0.longitude)
            } ?? "nil"
            return "\(payload.junctionKey)|\(isDark)|\(routeGlowHex)|\(payload.laneCount)|\(payload.physicalLaneCount)|\(payload.recommendedLaneMask)|\(arrowSig)|\(payload.maneuver.sfSymbolName)|\(cutInSig)"
        }

        private func syncCameraFov(on scnView: SCNView) {
            guard let cam = cameraNode?.camera else { return }
            let targetFov = SHJunction3DMath.effectiveVerticalFovDegrees(for: scnView.bounds.size)
            if Swift.abs(cam.fieldOfView - targetFov) > 0.05 {
                cam.fieldOfView = targetFov
            }
        }

        private func resumeFromBackground() {
            guard UIApplication.shared.applicationState == .active else { return }
            let thermal = ProcessInfo.processInfo.thermalState
            guard thermal != .serious && thermal != .critical else {
                pauseForBackground()
                return
            }
            isPausedForLifecycle = false

            if let deferred = deferredSyncRequest, let scnView = scnViewRef {
                deferredSyncRequest = nil
                let deferredSig = Self.makeRoadSignature(
                    payload: deferred.payload,
                    isDark: deferred.isDark,
                    routeGlowHex: deferred.routeGlowHex
                )
                let deferredHasNewState = (lastIsDark != deferred.isDark)
                    || (lastRequestedRoadSignature != deferredSig)
                    || (lastRequestedBuildings != deferred.buildings)
                if deferredHasNewState {
                    pendingRoadPlan = nil
                    pendingBuildingsPlan = nil
                    sync(
                        on: scnView,
                        payload: deferred.payload,
                        geometry: deferred.geometry,
                        buildings: deferred.buildings,
                        isDark: deferred.isDark,
                        routeGlowHex: deferred.routeGlowHex,
                        isResizing: isResizing
                    )
                    return
                }
            }

            if let pendingRoad = pendingRoadPlan {
                pendingRoadPlan = nil
                applyBuiltRoadSubtree(pendingRoad)
            }
            if let pendingBuildings = pendingBuildingsPlan {
                pendingBuildingsPlan = nil
                applyBuiltBuildingsSubtree(pendingBuildings)
            }
            if let scnView = scnViewRef {
                requestStaticFrameRender(on: scnView, frames: 3)
            }
        }

        func teardown(scnView: SCNView) {
            removeLifecycleObservers()
            isPausedForLifecycle = true
            isResizing = false
            renderGate.reset()

            roadBuildGeneration &+= 1
            buildingsBuildGeneration &+= 1
            roadBuildTask?.cancel()
            buildingsBuildTask?.cancel()
            roadBuildTask = nil
            buildingsBuildTask = nil
            pendingRoadPlan = nil
            pendingBuildingsPlan = nil
            deferredSyncRequest = nil

            if let staticView = scnView as? StaticJunctionSCNView {
                staticView.onNeedsStaticRedraw = nil
                staticView.hasPendingRedrawCheck = nil
                staticView.isResizing = false
                staticView.resetLayoutTracking()
            }
            scnView.rendersContinuously = false
            scnView.isPlaying = false
            scnView.delegate = nil
            scnView.pointOfView = nil
            let oldScene = scnView.scene ?? scene
            scnView.scene = nil
            scene = nil

            if let oldScene {
                oldScene.isPaused = true
                oldScene.background.contents = nil
                SCNTransaction.begin()
                SCNTransaction.disableActions = true
                SCNTransaction.animationDuration = 0.0
                SHJunction3DSceneBuilder.purgeChildren(of: oldScene.rootNode)
                SCNTransaction.commit()
                SCNTransaction.flush()
            }
            roadRootNode = nil
            buildingsRootNode = nil
            cameraNode = nil
            groundNode = nil
            ambientLightNode = nil
            directionalLightNode = nil
            scnViewRef = nil
            lastRequestedBuildings = []
            lastRequestedRoadSignature = nil
            lastAppliedRoadSignature = nil
            lastAppliedBuildingsRoadSignature = nil
            lastIsDark = nil

            SHJunction3DViewPool.shared.recycleView(scnView)
        }

        func sync(
            on scnView: SCNView,
            payload: SHJunctionFallbackPayload,
            geometry: SHJunctionLocalGeometry,
            buildings: [SHJunctionLocalBuilding],
            isDark: Bool,
            routeGlowHex: String,
            isResizing: Bool
        ) {
            updateResizingState(isResizing, on: scnView)

            // Strict P0 Metal safety: never mutate or draw while app is backgrounded/inactive.
            // Preserve the latest props in `deferredSyncRequest` so returning to foreground rebuilds cleanly.
            guard UIApplication.shared.applicationState == .active, !isPausedForLifecycle else {
                deferredSyncRequest = DeferredSyncRequest(
                    payload: payload,
                    geometry: geometry,
                    buildings: buildings,
                    isDark: isDark,
                    routeGlowHex: routeGlowHex
                )
                renderGate.cancelActivePulse(markPendingIfNeeded: true)
                scnView.isPlaying = false
                scnView.rendersContinuously = false
                scene?.isPaused = true
                return
            }
            deferredSyncRequest = nil
            guard let scene else { return }

            let roadSignature = Self.makeRoadSignature(
                payload: payload,
                isDark: isDark,
                routeGlowHex: routeGlowHex
            )

            let needsAtmosphereRebuild = (lastIsDark != isDark)
            let needsRoadRebuild = (lastRequestedRoadSignature != roadSignature)
            let needsBuildingsRebuild = needsRoadRebuild || (lastRequestedBuildings != buildings)

            // Zero-cost static early-out: nothing structural changed -> 0% GPU work!
            guard needsAtmosphereRebuild || needsRoadRebuild || needsBuildingsRebuild else {
                if renderGate.hasPendingRenderWhenReady && lastAppliedRoadSignature != nil && !isResizing {
                    requestStaticFrameRender(on: scnView, frames: 3)
                }
                return
            }

            if needsAtmosphereRebuild {
                lastIsDark = isDark
                configureAtmosphere(on: scene, scnView: scnView, isDark: isDark)
            }

            // Stage 1 (High Priority): Off-main pure value-type road plan & CoreGraphics textures;
            // all SceneKit nodes/geometries/materials are instantiated directly on @MainActor in one SCNTransaction.
            // Bug 1B Fix: NEVER purge `roadRoot` early before the new plan finishes — swap atomically inside `applyBuiltRoadSubtree`!
            if needsRoadRebuild {
                lastRequestedRoadSignature = roadSignature
                roadBuildGeneration &+= 1
                let roadGen = roadBuildGeneration
                roadBuildTask?.cancel()
                pendingRoadPlan = nil

                // Prevent stale buildings from an earlier junction landing onto the new junction.
                buildingsBuildGeneration &+= 1
                buildingsBuildTask?.cancel()
                pendingBuildingsPlan = nil

                let payloadSnapshot = payload
                let geometrySnapshot = geometry
                let isDarkSnapshot = isDark
                let routeGlowHexSnapshot = routeGlowHex

                roadBuildTask = Task.detached(priority: .userInitiated) { [weak self] in
                    guard !Task.isCancelled else { return }
                    guard let plan = SHJunction3DSceneBuilder.prepareRoadScenePlan(
                        generation: roadGen,
                        roadSignature: roadSignature,
                        payload: payloadSnapshot,
                        geometry: geometrySnapshot,
                        isDark: isDarkSnapshot,
                        routeGlowHex: routeGlowHexSnapshot
                    ) else {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    await self?.applyBuiltRoadSubtree(plan)
                }
            }

            // Stage 2 (Independent Background Pass): Pure value-type building extrusion plan built off-main;
            // UIBezierPath / SCNShape / SCNNode materialized strictly on @MainActor.
            if needsBuildingsRebuild {
                lastRequestedBuildings = buildings
                buildingsBuildGeneration &+= 1
                let bldGen = buildingsBuildGeneration
                buildingsBuildTask?.cancel()
                pendingBuildingsPlan = nil

                if buildings.isEmpty {
                    if !needsRoadRebuild {
                        if let bldRoot = buildingsRootNode {
                            SCNTransaction.begin()
                            SCNTransaction.disableActions = true
                            SCNTransaction.animationDuration = 0.0
                            SHJunction3DSceneBuilder.purgeChildren(of: bldRoot)
                            SCNTransaction.commit()
                            lastAppliedBuildingsRoadSignature = roadSignature
                        }
                        requestStaticFrameRender(on: scnView, frames: 3)
                    }
                } else {
                    let payloadSnapshot = payload
                    let buildingsSnapshot = buildings
                    let geometrySnapshot = geometry
                    let isDarkSnapshot = isDark

                    buildingsBuildTask = Task.detached(priority: .medium) { [weak self] in
                        guard !Task.isCancelled else { return }
                        guard let plan = SHJunction3DSceneBuilder.prepareBuildingsPlan(
                            generation: bldGen,
                            roadSignature: roadSignature,
                            buildings: buildingsSnapshot,
                            geometry: geometrySnapshot,
                            isDark: isDarkSnapshot,
                            payload: payloadSnapshot
                        ) else {
                            return
                        }
                        guard !Task.isCancelled else { return }
                        await self?.applyBuiltBuildingsSubtree(plan)
                    }
                }
            }
        }

        private func applyBuiltRoadSubtree(_ plan: PreparedRoadScenePlan) {
            guard plan.generation == roadBuildGeneration,
                  let scnView = scnViewRef,
                  let roadRoot = roadRootNode,
                  let scene else {
                return
            }
            guard UIApplication.shared.applicationState == .active, !isPausedForLifecycle else {
                pendingRoadPlan = plan
                return
            }

            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            SCNTransaction.animationDuration = 0.0
            SHJunction3DSceneBuilder.purgeChildren(of: roadRoot)
            if let bldRoot = buildingsRootNode,
               lastAppliedRoadSignature != nil,
               lastAppliedRoadSignature != plan.roadSignature,
               lastAppliedBuildingsRoadSignature != plan.roadSignature {
                SHJunction3DSceneBuilder.purgeChildren(of: bldRoot)
                lastAppliedBuildingsRoadSignature = nil
            }
            // Instantiate every road SCNNode directly on @MainActor (parent == nil -> roadRoot.addChildNode, zero cross-thread reparenting).
            SHJunction3DSceneBuilder.materializeRoadPlan(plan, into: roadRoot)
            // Build lightweight 3D guidance ribbon & vector arrows synchronously on @MainActor.
            if let guidanceSpec = plan.guidanceSpec {
                SHJunction3DSceneBuilder.addPure3DVectorGuidance(to: roadRoot, spec: guidanceSpec)
            }
            groundNode?.position = SCNVector3(0, plan.groundY, 0)
            scene.background.contents = plan.skyImage.image
            syncCameraFov(on: scnView)
            applyStaticCameraTransform(pose: plan.pose)
            SCNTransaction.commit()

            lastAppliedRoadSignature = plan.roadSignature
            if isResizing {
                renderGate.markPendingWhenReady()
                (scnView as? StaticJunctionSCNView)?.markDeferredRedraw()
            } else {
                requestStaticFrameRender(on: scnView, frames: 3)
            }
        }

        private func applyBuiltBuildingsSubtree(_ plan: PreparedBuildingsPlan) {
            guard plan.generation == buildingsBuildGeneration,
                  plan.roadSignature == lastRequestedRoadSignature,
                  let scnView = scnViewRef,
                  let bldRoot = buildingsRootNode else {
                return
            }
            guard UIApplication.shared.applicationState == .active, !isPausedForLifecycle else {
                pendingBuildingsPlan = plan
                return
            }

            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            SCNTransaction.animationDuration = 0.0
            SHJunction3DSceneBuilder.purgeChildren(of: bldRoot)
            SHJunction3DSceneBuilder.materializeBuildingsPlan(plan, into: bldRoot)
            SCNTransaction.commit()

            lastAppliedBuildingsRoadSignature = plan.roadSignature
            if lastAppliedRoadSignature == plan.roadSignature {
                if isResizing {
                    renderGate.markPendingWhenReady()
                    (scnView as? StaticJunctionSCNView)?.markDeferredRedraw()
                } else {
                    requestStaticFrameRender(on: scnView, frames: 3)
                }
            }
        }

        // MARK: - Atmosphere & Fog

        private func configureAtmosphere(on scene: SCNScene, scnView: SCNView, isDark: Bool, isRoundabout: Bool = false) {
            let fogColor = isDark ? UIColor(shioriHex: "#182C4D") : UIColor(shioriHex: "#DCE9F7")
            scnView.backgroundColor = fogColor
            scene.fogColor = fogColor
            scene.fogStartDistance = isRoundabout ? 125.0 : 65.0
            scene.fogEndDistance = isRoundabout ? 265.0 : 155.0
            scene.fogDensityExponent = 1.25

            if let cachedSky = SHJunction3DTextureCache.shared.skyImageIfCached(isDark: isDark) {
                scene.background.contents = cachedSky
            }

            if let amb = ambientLightNode?.light {
                amb.color = isDark ? UIColor(shioriHex: "#9EB7DC") : UIColor(shioriHex: "#F1F5FA")
                amb.intensity = isDark ? 920 : 520
            }
            if let dir = directionalLightNode?.light {
                dir.color = isDark ? UIColor(shioriHex: "#C7DCFA") : UIColor(shioriHex: "#FFFDF9")
                dir.intensity = isDark ? 780 : 550
            }
            if let gMat = groundNode?.geometry?.firstMaterial {
                gMat.diffuse.contents = isDark ? UIColor(shioriHex: "#13223B") : UIColor(shioriHex: "#EDF1F6")
                gMat.lightingModel = .constant
                gMat.writesToDepthBuffer = true
            }
        }

        // MARK: - Static Camera Transform (Set Once Per Junction)

        private func applyStaticCameraTransform(pose: SHJunction3DCameraPose) {
            guard let camNode = cameraNode else { return }
            let targetEye = SCNVector3(pose.sceneEyeX, pose.sceneEyeY, pose.sceneEyeZ)
            let targetLook = SCNVector3(pose.sceneLookAtX, pose.sceneLookAtY, pose.sceneLookAtZ)

            camNode.position = targetEye
            camNode.look(at: targetLook, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        }
    }
}

// MARK: - Off-Main Pure Plan Builder & @MainActor SceneKit Materializer (Swift 6 Strict Safe)

private enum SHJunction3DSceneBuilder {
    // MARK: - @MainActor SceneKit Materialization & Texture Sampler Helpers

    @MainActor
    private static func configureCrispTextureSampler(_ prop: SCNMaterialProperty, repeatT: Bool) {
        prop.maxAnisotropy = 16
        prop.minificationFilter = .linear
        prop.magnificationFilter = .linear
        prop.mipFilter = .linear
        prop.wrapS = .clamp
        prop.wrapT = repeatT ? .repeat : .clamp
    }

    @MainActor
    private static func makeSCNGeometry(
        from data: PreparedMeshData,
        requiresTexCoords: Bool = false
    ) -> SCNGeometry? {
        guard !data.vertices.isEmpty,
              data.normals.count == data.vertices.count,
              !data.indices.isEmpty else { return nil }
        let vertices = data.vertices.map { SCNVector3($0.x, $0.y, $0.z) }
        let normals = data.normals.map { SCNVector3($0.x, $0.y, $0.z) }
        var sources: [SCNGeometrySource] = [
            SCNGeometrySource(vertices: vertices),
            SCNGeometrySource(normals: normals)
        ]
        if let resolvedUVs = SHJunction3DMath.resolvedMeshTexCoords(
            vertexCount: vertices.count,
            texCoords: data.texCoords,
            requiresTexCoords: requiresTexCoords
        ) {
            sources.append(SCNGeometrySource(textureCoordinates: resolvedUVs))
        }
        if let colorData = data.colorData,
           colorData.count == vertices.count * 4 * MemoryLayout<Float>.size {
            sources.append(
                SCNGeometrySource(
                    data: colorData,
                    semantic: .color,
                    vectorCount: vertices.count,
                    usesFloatComponents: true,
                    componentsPerVector: 4,
                    bytesPerComponent: MemoryLayout<Float>.size,
                    dataOffset: 0,
                    dataStride: MemoryLayout<Float>.size * 4
                )
            )
        }
        let elem = SCNGeometryElement(indices: data.indices, primitiveType: .triangles)
        return SCNGeometry(sources: sources, elements: [elem])
    }

    @MainActor
    private static func makeSCNMaterial(from spec: PreparedMaterialSpec) -> SCNMaterial {
        let mat = SCNMaterial()
        switch spec.diffuse {
        case .solid(let color):
            mat.diffuse.contents = color.uiColor
        case .image(let box, let repeatT):
            mat.diffuse.contents = box.image
            configureCrispTextureSampler(mat.diffuse, repeatT: repeatT)
        }
        switch spec.lightingModel {
        case .lambert:
            mat.lightingModel = .lambert
        case .constant:
            mat.lightingModel = .constant
        }
        mat.isDoubleSided = spec.isDoubleSided
        mat.readsFromDepthBuffer = spec.readsFromDepthBuffer
        mat.writesToDepthBuffer = spec.writesToDepthBuffer
        if spec.usesAlphaBlend {
            mat.blendMode = .alpha
            mat.transparencyMode = .aOne
        }
        return mat
    }

    @MainActor
    static func materializeRoadPlan(_ plan: PreparedRoadScenePlan, into roadRoot: SCNNode) {
        var materializedMaterials: [String: SCNMaterial] = [:]
        materializedMaterials.reserveCapacity(plan.materials.count)
        for (key, spec) in plan.materials {
            materializedMaterials[key] = makeSCNMaterial(from: spec)
        }
        for item in plan.items {
            guard let material = materializedMaterials[item.materialKey] else { continue }
            let node: SCNNode
            switch item.geometry {
            case .mesh(let meshData):
                let needsTexCoords: Bool
                if let spec = plan.materials[item.materialKey], case .image = spec.diffuse {
                    needsTexCoords = true
                } else {
                    needsTexCoords = false
                }
                guard let geom = makeSCNGeometry(from: meshData, requiresTexCoords: needsTexCoords) else { continue }
                geom.materials = [material]
                node = SCNNode(geometry: geom)
            case .cylinderPier(let radius, let height, let radialSegmentCount, let position):
                let cyl = SCNCylinder(radius: CGFloat(radius), height: CGFloat(height))
                cyl.radialSegmentCount = radialSegmentCount
                cyl.materials = [material]
                node = SCNNode(geometry: cyl)
                node.position = SCNVector3(position.x, position.y, position.z)
            case .boxPierCap(let width, let height, let length, let chamferRadius, let position, let yawRadians):
                let cap = SCNBox(
                    width: CGFloat(width),
                    height: CGFloat(height),
                    length: CGFloat(length),
                    chamferRadius: CGFloat(chamferRadius)
                )
                cap.materials = [material]
                node = SCNNode(geometry: cap)
                node.position = SCNVector3(position.x, position.y, position.z)
                node.eulerAngles = SCNVector3(0, yawRadians, 0)
            }
            node.renderingOrder = item.renderingOrder
            roadRoot.addChildNode(node)
        }
    }

    @MainActor
    static func materializeBuildingsPlan(_ plan: PreparedBuildingsPlan, into bldRoot: SCNNode) {
        guard !plan.items.isEmpty else { return }
        let wallColor = plan.isDark ? UIColor(shioriHex: "#324E78") : UIColor(shioriHex: "#8FA6C2")
        let roofColor = plan.isDark ? UIColor(shioriHex: "#4E74AB") : UIColor(shioriHex: "#C2D4E8")
        var materialCache: [UInt32: (roof: SCNMaterial, side: SCNMaterial)] = [:]

        for item in plan.items {
            guard item.cleanRing.count >= 3 else { continue }
            let path = UIBezierPath()
            path.move(to: item.cleanRing[0])
            for pt in item.cleanRing.dropFirst() {
                path.addLine(to: pt)
            }
            path.close()

            let shape = SCNShape(path: path, extrusionDepth: CGFloat(item.extrudeHeight))
            shape.chamferRadius = 0.0

            let alphaKey = item.alpha.bitPattern
            let mats: (roof: SCNMaterial, side: SCNMaterial)
            if let cached = materialCache[alphaKey] {
                mats = cached
            } else {
                let roofMat = SCNMaterial()
                roofMat.diffuse.contents = roofColor.withAlphaComponent(CGFloat(item.alpha))
                roofMat.lightingModel = .lambert
                roofMat.blendMode = .alpha
                roofMat.transparencyMode = .aOne
                roofMat.readsFromDepthBuffer = true
                roofMat.writesToDepthBuffer = false

                let sideMat = SCNMaterial()
                sideMat.diffuse.contents = wallColor.withAlphaComponent(CGFloat(item.alpha))
                sideMat.lightingModel = .lambert
                sideMat.blendMode = .alpha
                sideMat.transparencyMode = .aOne
                sideMat.readsFromDepthBuffer = true
                sideMat.writesToDepthBuffer = false

                mats = (roofMat, sideMat)
                materialCache[alphaKey] = mats
            }

            // SCNShape materials order: [front (+Z -> roof after -90° X rot), back (-Z -> floor), side]
            shape.materials = [mats.roof, mats.side, mats.side]

            let node = SCNNode(geometry: shape)
            // Rotate -90° around X: (x, y, z) -> (x, +z, -y) == exact localToSceneKit(x, y, z)!
            node.eulerAngles.x = -.pi * 0.5
            node.position = SCNVector3(0, item.minHeightMeters + item.extrudeHeight * 0.5, 0)
            node.renderingOrder = 25
            bldRoot.addChildNode(node)
        }
    }

    private static func srgbToLinear(_ c: Float) -> Float {
        let clamped = min(1.0, max(0.0, c))
        if clamped <= 0.04045 {
            return clamped / 12.92
        }
        return pow((clamped + 0.055) / 1.055, 2.4)
    }

    private static func hexToLinearRGB(_ hex: String) -> (r: Float, g: Float, b: Float) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&rgb)
        let sr = Float((rgb >> 16) & 0xFF) / 255.0
        let sg = Float((rgb >> 8) & 0xFF) / 255.0
        let sb = Float(rgb & 0xFF) / 255.0
        return (srgbToLinear(sr), srgbToLinear(sg), srgbToLinear(sb))
    }

    private static func hexToRGBA(_ hex: String, alpha: Float = 1.0) -> PreparedRGBAColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&rgb)
        return PreparedRGBAColor(
            r: Float((rgb >> 16) & 0xFF) / 255.0,
            g: Float((rgb >> 8) & 0xFF) / 255.0,
            b: Float(rgb & 0xFF) / 255.0,
            a: alpha
        )
    }

    private struct VertexColorFadeSpec {
        let camXY: CGPoint
        let nearLinear: (r: Float, g: Float, b: Float)
        let farLinear: (r: Float, g: Float, b: Float)
    }

    /// Emits Pass 1 opaque outer casing / border layer(s) with per-vertex distance-based fade (`40m -> 75m`)
    /// into the active asphalt base color so far-away borders dissolve smoothly instead of dotting into sub-pixel specks.
    private static func addPass1BorderItems(
        to items: inout [PreparedRoadRenderItem],
        points: [CGPoint],
        zValues: [Float],
        width: Float,
        isDark: Bool,
        camXY: CGPoint,
        pass1MaterialKey: String,
        lateralOffsets: [Float]? = nil,
        widths: [Float]? = nil,
        normalsOverride: [(rx: Float, ry: Float)]? = nil,
        roundStartCap: Bool = false,
        roundEndCap: Bool = false,
        isOneLaneExpansion: Bool = false,
        lightInnerInsetsLeft: [Float]? = nil,
        lightInnerInsetsRight: [Float]? = nil
    ) {
        let darkZ: Float = isOneLaneExpansion ? 0.088 : 0.090
        let lightOuterZ: Float = isOneLaneExpansion ? 0.080 : 0.082
        let lightInnerZ: Float = isOneLaneExpansion ? 0.088 : 0.092

        if isDark {
            let fadeSpec = VertexColorFadeSpec(
                camXY: camXY,
                nearLinear: hexToLinearRGB("#DCE6F4"),
                farLinear: hexToLinearRGB("#2C3F5A")
            )
            if let borderData = makeRibbonData(
                points: points,
                zValues: zValues,
                zOffset: darkZ,
                width: width,
                uvRepeatMeters: 16.0,
                lateralOffsets: lateralOffsets,
                widths: widths,
                normalsOverride: normalsOverride,
                roundStartCap: roundStartCap,
                roundEndCap: roundEndCap,
                vertexColorFade: fadeSpec
            ) {
                items.append(PreparedRoadRenderItem(geometry: .mesh(borderData), materialKey: pass1MaterialKey, renderingOrder: 1))
            }
        } else {
            let asphaltLinear = hexToLinearRGB("#B4C9E2")
            // Pass 1a: Outer Glacier blue-gray casing (#748CA8) at full width
            let outerFade = VertexColorFadeSpec(
                camXY: camXY,
                nearLinear: hexToLinearRGB("#748CA8"),
                farLinear: asphaltLinear
            )
            if let outerData = makeRibbonData(
                points: points,
                zValues: zValues,
                zOffset: lightOuterZ,
                width: width,
                uvRepeatMeters: 16.0,
                lateralOffsets: lateralOffsets,
                widths: widths,
                normalsOverride: normalsOverride,
                roundStartCap: roundStartCap,
                roundEndCap: roundEndCap,
                vertexColorFade: outerFade
            ) {
                items.append(PreparedRoadRenderItem(geometry: .mesh(outerData), materialKey: pass1MaterialKey, renderingOrder: 1))
            }

            // Pass 1b: Inner crisp white line (#F8FBFF), inset 0.12m per side to reveal 0.12m outer blue-gray casing
            let innerFade = VertexColorFadeSpec(
                camXY: camXY,
                nearLinear: hexToLinearRGB("#F8FBFF"),
                farLinear: asphaltLinear
            )
            let defaultInnerInset = SHJunction3DMath.lightOuterCasingInsetMeters
            if let innerData = makeRibbonData(
                points: points,
                zValues: zValues,
                zOffset: lightInnerZ,
                width: width,
                uvRepeatMeters: 16.0,
                lateralOffsets: lateralOffsets,
                widths: widths,
                normalsOverride: normalsOverride,
                insetLeft: lightInnerInsetsLeft == nil ? defaultInnerInset : 0.0,
                insetRight: lightInnerInsetsRight == nil ? defaultInnerInset : 0.0,
                insetsLeft: lightInnerInsetsLeft,
                insetsRight: lightInnerInsetsRight,
                minEffectiveWidth: 0.20,
                roundStartCap: roundStartCap,
                roundEndCap: roundEndCap,
                vertexColorFade: innerFade
            ) {
                items.append(PreparedRoadRenderItem(geometry: .mesh(innerData), materialKey: pass1MaterialKey, renderingOrder: 1))
            }
        }
    }

    private static func addConnectedTwoPassRoadItems(
        to items: inout [PreparedRoadRenderItem],
        points: [CGPoint],
        zValues: [Float],
        width: Float,
        isDark: Bool,
        camXY: CGPoint,
        pass1MaterialKey: String,
        connectedPass2MaterialKey: String
    ) {
        let resampled = resamplePolyline3D(points: points, zValues: zValues, maxStepMeters: 4.0)
        guard resampled.points.count >= 2 else { return }

        addPass1BorderItems(
            to: &items,
            points: resampled.points,
            zValues: resampled.zValues,
            width: width,
            isDark: isDark,
            camXY: camXY,
            pass1MaterialKey: pass1MaterialKey,
            roundStartCap: false,
            roundEndCap: false
        )

        let borderW = SHJunction3DMath.borderWidthMeters
        if let pass2Data = makeRibbonData(
            points: resampled.points,
            zValues: resampled.zValues,
            zOffset: 0.115,
            width: width,
            uvRepeatMeters: 16.0,
            insetLeft: borderW,
            insetRight: borderW,
            minEffectiveWidth: 0.20,
            roundStartCap: false,
            roundEndCap: false
        ) {
            items.append(PreparedRoadRenderItem(geometry: .mesh(pass2Data), materialKey: connectedPass2MaterialKey, renderingOrder: 2))
        }
    }

    // MARK: - Road Network, Lane-Strict C¹ Y-Fork Pavement, Vector Chevrons & Piers Plan Builder

    private struct ForwardCompetingCandidate {
        var points: [CGPoint]
        var zValues: [Float]
        var inferredLanes: Int
        var explicitLanes: Int
        let sideSign: Float
        let minForkVertDist: Float
        let divergenceAngleDeg: Float
        let isElevated: Bool
        let roadForm: UInt8
        let roadName: String?
        let segIdx: Int
    }

    private static func resolvedSegmentLaneCount(_ seg: SHJunctionLocalSegment) -> Int {
        if seg.laneCount > 0 {
            return max(1, min(6, Int(seg.laneCount)))
        }
        return SHJunction3DMath.inferredLaneCount(
            frc: seg.frc,
            widthLevel: seg.widthDecimeters,
            isRamp: seg.isRamp,
            roadForm: seg.roadForm
        )
    }

    private static func ensurePureAsphaltMaterialKey(
        in materials: inout [String: PreparedMaterialSpec],
        isDark: Bool
    ) -> String {
        let matKey = "pureAsphalt"
        if materials[matKey] == nil {
            let image = SHJunction3DTextureCache.shared.plazaImage(isDark: isDark) {
                makeCleanPlazaTexture(isDark: isDark)
            }
            materials[matKey] = PreparedMaterialSpec(
                diffuse: .image(SendableImageBox(image: image), repeatT: false),
                lightingModel: .lambert,
                isDoubleSided: false,
                writesToDepthBuffer: true,
                readsFromDepthBuffer: true,
                usesAlphaBlend: false
            )
        }
        return matKey
    }

    /// Builds solid double-yellow centerline ribbons (`centerLat ± 0.125m`, `lineHalfW = 0.055m`)
    /// with distance-faded linear vertex colors for undivided two-way roads.
    private static func addDoubleYellowDividerItems(
        to items: inout [PreparedRoadRenderItem],
        materials: inout [String: PreparedMaterialSpec],
        points: [CGPoint],
        zValues: [Float],
        centerLat: Float,
        startArc: Float = 0.0,
        endArc: Float? = nil,
        isDark: Bool,
        camXY: CGPoint,
        normalsOverride: [(rx: Float, ry: Float)]? = nil,
        exclusionQuad: [CGPoint]? = nil,
        exclusionQuadMargin: Float = 0.8,
        exclusionCorridors: [DashExclusionCorridor] = [],
        ignoreParallelCorridors: Bool = false
    ) {
        guard points.count >= 2, zValues.count == points.count else { return }
        let cum = SHJunction3DMath.cumulativeArcLengths(points)
        guard let totalLen = cum.last, totalLen.isFinite, totalLen >= 1.5 else { return }
        let sStart = max(Float(0.0), startArc)
        let sEnd = min(totalLen, endArc ?? totalLen)
        guard sEnd > sStart + 0.8 else { return }

        let nearLin = hexToLinearRGB(isDark ? "#F7C232" : "#DF9400")
        let farLin = hexToLinearRGB(isDark ? "#3B424F" : "#B4C4DA")
        let lineHalfW: Float = 0.055
        let zOff = SHJunction3DMath.laneDividerZOffsetMeters + 0.001
        let crossAngleCosThreshold: Float = cos(28.0 * .pi / 180.0)

        func isExcluded(_ pt: CGPoint, tx: Float, ty: Float) -> Bool {
            if let quad = exclusionQuad, pointInOrNearConvexQuad(pt, quad: quad, margin: exclusionQuadMargin) {
                return true
            }
            for cor in exclusionCorridors where cor.points.count >= 2 {
                let pr = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: cor.points, cumulativeLengths: cor.cumLen)
                if pr.distanceMeters <= cor.halfWidth + 0.35 {
                    if ignoreParallelCorridors || cor.requireCrossAngle {
                        let cs = SHJunction3DMath.samplePolyline3D(points: cor.points, zValues: cor.zValues, cumulativeLengths: cor.cumLen, atArcMeters: pr.arcMeters)
                        if Swift.abs(tx * cs.tx + ty * cs.ty) >= crossAngleCosThreshold { continue }
                    }
                    return true
                }
            }
            return false
        }

        var vertices: [PreparedVec3] = []
        var normals: [PreparedVec3] = []
        var colorFloats: [Float] = []
        var indices: [UInt32] = []

        func appendFadeColor(localX: Float, localY: Float) {
            let dist = hypot(Double(localX) - Double(camXY.x), Double(localY) - Double(camXY.y))
            let f = Float(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: dist))
            colorFloats.append(nearLin.r + (farLin.r - nearLin.r) * f)
            colorFloats.append(nearLin.g + (farLin.g - nearLin.g) * f)
            colorFloats.append(nearLin.b + (farLin.b - nearLin.b) * f)
            colorFloats.append(1.0)
        }

        let stepS: Float = 1.6
        for latOff in [centerLat - 0.125, centerLat + 0.125] {
            var s = sStart
            while s < sEnd - 0.15 {
                let sNext = min(sEnd, s + stepS)
                let sMid = 0.5 * (s + sNext)
                let smMid = SHJunction3DMath.samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: sMid)
                let midPt = CGPoint(x: CGFloat(smMid.x + smMid.ty * latOff), y: CGFloat(smMid.y - smMid.tx * latOff))
                if !isExcluded(midPt, tx: smMid.tx, ty: smMid.ty) {
                    let s0 = SHJunction3DMath.samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: s)
                    let s1 = SHJunction3DMath.samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: sNext)
                    let r0x = s0.ty, r0y = -s0.tx
                    let r1x = s1.ty, r1y = -s1.tx
                    let base = UInt32(vertices.count)
                    let p0L = (x: s0.x + r0x * (latOff - lineHalfW), y: s0.y + r0y * (latOff - lineHalfW), z: s0.z + zOff)
                    let p0R = (x: s0.x + r0x * (latOff + lineHalfW), y: s0.y + r0y * (latOff + lineHalfW), z: s0.z + zOff)
                    let p1L = (x: s1.x + r1x * (latOff - lineHalfW), y: s1.y + r1y * (latOff - lineHalfW), z: s1.z + zOff)
                    let p1R = (x: s1.x + r1x * (latOff + lineHalfW), y: s1.y + r1y * (latOff + lineHalfW), z: s1.z + zOff)
                    for p in [p0L, p0R, p1L, p1R] {
                        let sc = SHJunction3DMath.localToSceneKit(x: p.x, y: p.y, z: p.z)
                        vertices.append(PreparedVec3(x: sc.x, y: sc.y, z: sc.z))
                        normals.append(PreparedVec3(x: 0, y: 1, z: 0))
                        appendFadeColor(localX: p.x, localY: p.y)
                    }
                    indices.append(contentsOf: [base, base + 2, base + 1, base + 1, base + 2, base + 3])
                }
                s = sNext
            }
        }
        guard !vertices.isEmpty else { return }
        let matKey = ensureLaneDividerMaterialKey(in: &materials)
        let colorData = colorFloats.withUnsafeBufferPointer { Data(buffer: $0) }
        let mesh = PreparedMeshData(vertices: vertices, normals: normals, texCoords: nil, colorData: colorData, indices: indices)
        items.append(PreparedRoadRenderItem(geometry: .mesh(mesh), materialKey: matKey, renderingOrder: 4))
    }

    /// Builds subtle 3D directional flow arrows across all physical lanes (`0..<totalLanes`),
    /// pointing `-T` for opposing lanes (`li < oppLanes`) and `+T` for forward lanes (`li >= oppLanes`),
    /// with longitudinal slope fitting (`dzDs`) and automatic suppression near `exclusionQuad`, `guidanceBandPts`, `arrowTip`, and cross corridors.
    private static func addDirectionalFlowArrowItems(
        to items: inout [PreparedRoadRenderItem],
        materials: inout [String: PreparedMaterialSpec],
        points: [CGPoint],
        zValues: [Float],
        totalLanes: Int,
        oppLanes: Int = 0,
        roadWidth: Float,
        startArc: Float = 0.0,
        endArc: Float? = nil,
        isDark: Bool,
        camXY: CGPoint,
        maxCamDist: Float = 94.0,
        exclusionQuad: [CGPoint]? = nil,
        exclusionQuadMargin: Float = 1.4,
        exclusionCorridors: [DashExclusionCorridor] = [],
        guidanceBandPts: [CGPoint]? = nil,
        guidanceHalfClear: Float = 1.25,
        arrowTip: CGPoint? = nil,
        skipForwardLanes: Bool = false
    ) {
        let nTot = max(1, min(6, totalLanes))
        guard points.count >= 2, zValues.count == points.count, roadWidth > 0.5 else { return }
        let cum = SHJunction3DMath.cumulativeArcLengths(points)
        guard let totalLen = cum.last, totalLen.isFinite, totalLen >= 5.0 else { return }
        let sStart = max(Float(2.0), startArc)
        let sEnd = min(totalLen - 2.0, endArc ?? (totalLen - 2.0))
        guard sEnd > sStart + 2.0 else { return }

        let laneW = roadWidth / Float(nTot)
        let fwdLin = hexToLinearRGB(isDark ? "#DCE8FA" : "#38567A")
        let oppLin = hexToLinearRGB(isDark ? "#B8CCE8" : "#4E6A8C")
        let fwdAlpha: Float = isDark ? 0.47 : 0.52
        let oppAlpha: Float = isDark ? 0.39 : 0.44
        let zOff: Float = 0.126
        let stepS: Float = 16.0

        var vertices: [PreparedVec3] = []
        var normals: [PreparedVec3] = []
        var colorFloats: [Float] = []
        var indices: [UInt32] = []

        let shaftHalfW: Float = 0.14
        let shaftLen: Float = 1.55
        let headHalfW: Float = 0.44
        let headLen: Float = 1.05

        var s = sStart + 3.0
        while s <= sEnd - 2.0 {
            let sm = SHJunction3DMath.samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: s)
            let sBack = max(Float(0.0), s - 1.5)
            let sFwd = min(totalLen, s + 1.5)
            let zBack = SHJunction3DMath.samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: sBack).z
            let zFwd = SHJunction3DMath.samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: sFwd).z
            let spanZ = max(Float(0.5), sFwd - sBack)
            let dzDs = min(Float(0.14), max(Float(-0.14), (zFwd - zBack) / spanZ))

            let rx = sm.ty, ry = -sm.tx
            for li in 0..<nTot {
                let lat = (Float(li) + 0.5 - Float(nTot) * 0.5) * laneW
                let cx = sm.x + rx * lat
                let cy = sm.y + ry * lat
                let cpt = CGPoint(x: CGFloat(cx), y: CGFloat(cy))
                let camDist = Float(hypot(Double(cx) - Double(camXY.x), Double(cy) - Double(camXY.y)))
                if camDist > maxCamDist { continue }
                if let quad = exclusionQuad, pointInOrNearConvexQuad(cpt, quad: quad, margin: exclusionQuadMargin) { continue }
                if let tip = arrowTip, Float(hypot(cpt.x - tip.x, cpt.y - tip.y)) <= 3.8 { continue }
                if let gPts = guidanceBandPts, gPts.count >= 2,
                   SHJunction3DMath.minDistanceToPolyline2D(cpt, polyline: gPts) <= guidanceHalfClear { continue }
                var blocked = false
                for cor in exclusionCorridors where cor.points.count >= 2 {
                    let pr = SHJunction3DMath.projectPointOntoPolyline(cpt, polyline: cor.points, cumulativeLengths: cor.cumLen)
                    if pr.distanceMeters <= cor.halfWidth + 0.6 {
                        blocked = true
                        break
                    }
                }
                if blocked { continue }

                let isOpp = li < oppLanes
                if !isOpp && skipForwardLanes { continue }
                let dir: Float = isOpp ? -1.0 : 1.0
                let fx = sm.tx * dir, fy = sm.ty * dir
                let lx = -fy, ly = fx
                let fade = max(Float(0.0), min(Float(1.0), 1.0 - max(Float(0.0), (camDist - maxCamDist * 0.55) / max(Float(1.0), maxCamDist * 0.45))))
                let col = isOpp ? oppLin : fwdLin
                let alpha = (isOpp ? oppAlpha : fwdAlpha) * fade
                if alpha < 0.04 { continue }

                func pushVert(_ fOff: Float, _ rOff: Float) {
                    let px = cx + fx * fOff + lx * rOff
                    let py = cy + fy * fOff + ly * rOff
                    let pz = sm.z + zOff + dzDs * (fOff * dir)
                    let sc = SHJunction3DMath.localToSceneKit(x: px, y: py, z: pz)
                    vertices.append(PreparedVec3(x: sc.x, y: sc.y, z: sc.z))
                    normals.append(PreparedVec3(x: 0, y: 1, z: 0))
                    colorFloats.append(contentsOf: [col.r, col.g, col.b, alpha])
                }

                let b0 = UInt32(vertices.count)
                pushVert(-shaftLen * 0.5, -shaftHalfW)
                pushVert(-shaftLen * 0.5, shaftHalfW)
                pushVert(shaftLen * 0.5, -shaftHalfW)
                pushVert(shaftLen * 0.5, shaftHalfW)
                indices.append(contentsOf: [b0, b0 + 2, b0 + 1, b0 + 1, b0 + 2, b0 + 3])

                let b1 = UInt32(vertices.count)
                pushVert(shaftLen * 0.5, -headHalfW)
                pushVert(shaftLen * 0.5, headHalfW)
                pushVert(shaftLen * 0.5 + headLen, 0.0)
                indices.append(contentsOf: [b1, b1 + 2, b1 + 1])
            }
            s += stepS
        }

        guard !vertices.isEmpty else { return }
        let matKey = ensurePavementArrowMaterialKey(in: &materials)
        let colorData = colorFloats.withUnsafeBufferPointer { Data(buffer: $0) }
        let mesh = PreparedMeshData(vertices: vertices, normals: normals, texCoords: nil, colorData: colorData, indices: indices)
        items.append(PreparedRoadRenderItem(geometry: .mesh(mesh), materialKey: matKey, renderingOrder: 4))
    }

    private static func ensureLaneDividerMaterialKey(
        in materials: inout [String: PreparedMaterialSpec]
    ) -> String {
        let matKey = "laneDivider"
        if materials[matKey] == nil {
            materials[matKey] = PreparedMaterialSpec(
                diffuse: .solid(PreparedRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0)),
                lightingModel: .lambert,
                isDoubleSided: false,
                writesToDepthBuffer: false,
                readsFromDepthBuffer: true,
                usesAlphaBlend: false
            )
        }
        return matKey
    }

    private static func ensurePavementArrowMaterialKey(
        in materials: inout [String: PreparedMaterialSpec]
    ) -> String {
        let matKey = "pavementArrow"
        if materials[matKey] == nil {
            materials[matKey] = PreparedMaterialSpec(
                diffuse: .solid(PreparedRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0)),
                lightingModel: .lambert,
                isDoubleSided: false,
                writesToDepthBuffer: false,
                readsFromDepthBuffer: true,
                usesAlphaBlend: true
            )
        }
        return matKey
    }

    private static func addPavementLaneArrowItems(
        to items: inout [PreparedRoadRenderItem],
        materials: inout [String: PreparedMaterialSpec],
        points: [CGPoint],
        zValues: [Float],
        lanes: Int,
        twoWaySpec: SHJunction3DMath.UndividedTwoWayLayout? = nil,
        recommendedLaneMask: UInt8,
        arrowMasks: [UInt16],
        sCam: Float,
        stopS: Float,
        isDark: Bool,
        camXY: CGPoint,
        normalsOverride: [(rx: Float, ry: Float)]? = nil,
        roadWidthAtS: ((Float) -> Float)? = nil,
        exclusionQuad: [CGPoint]? = nil,
        exclusionQuadMargin: Float = 1.6,
        exclusionCorridors: [DashExclusionCorridor] = [],
        guidanceBandPts: [CGPoint]? = nil,
        guidanceHalfClear: Float = 1.25
    ) {
        let mappedCorridors = exclusionCorridors.map {
            SHJunction3DMath.PavementArrowExclusionCorridor(
                points: $0.points,
                zValues: $0.zValues,
                cumLen: $0.cumLen,
                halfWidth: $0.halfWidth,
                requireCrossAngle: $0.requireCrossAngle
            )
        }
        let built = SHJunction3DMath.buildPavementLaneArrowVertices(
            points: points,
            zValues: zValues,
            lanes: lanes,
            twoWaySpec: twoWaySpec,
            recommendedLaneMask: recommendedLaneMask,
            arrowMasks: arrowMasks,
            sCam: sCam,
            stopS: stopS,
            isDark: isDark,
            camXY: camXY,
            normalsOverride: normalsOverride,
            roadWidthAtS: roadWidthAtS,
            exclusionQuad: exclusionQuad,
            exclusionQuadMargin: exclusionQuadMargin,
            exclusionCorridors: mappedCorridors,
            guidanceBandPts: guidanceBandPts,
            guidanceHalfClear: guidanceHalfClear
        )
        guard !built.vertices.isEmpty else { return }
        let verts = built.vertices.map { PreparedVec3(x: $0.x, y: $0.y, z: $0.z) }
        let norms = Array(repeating: PreparedVec3(x: 0, y: 1, z: 0), count: verts.count)
        let indices = (0..<verts.count).map { UInt32($0) }
        let colorData = built.colors.withUnsafeBufferPointer { Data(buffer: $0) }
        let mesh = PreparedMeshData(
            vertices: verts,
            normals: norms,
            texCoords: nil,
            colorData: colorData,
            indices: indices
        )
        let matKey = ensurePavementArrowMaterialKey(in: &materials)
        items.append(PreparedRoadRenderItem(geometry: .mesh(mesh), materialKey: matKey, renderingOrder: 4))
    }

    private static func addCompoundSolidPlazaItems(
        to items: inout [PreparedRoadRenderItem],
        plaza: SHJunction3DMath.CompoundSolidPlazaSpec,
        isDark: Bool,
        camXY: CGPoint,
        pass1MaterialKey: String,
        pureAsphaltMaterialKey: String
    ) {
        func buildSubdividedQuadMesh(insetPerp: Float, zOff: Float, nearHex: String, farHex: String, useFade: Bool) -> PreparedMeshData? {
            guard let q = SHJunction3DMath.insetConvexCCWQuad(plaza.quad, inset: insetPerp) else { return nil }
            let span0 = max(Float(hypot(q[1].x - q[0].x, q[1].y - q[0].y)), Float(hypot(q[2].x - q[3].x, q[2].y - q[3].y)))
            let span1 = max(Float(hypot(q[3].x - q[0].x, q[3].y - q[0].y)), Float(hypot(q[2].x - q[1].x, q[2].y - q[1].y)))
            let rU = min(span0 / 3.0, Float(18.0))
            let rV = min(span1 / 3.0, Float(18.0))
            let nU = rU.isFinite ? max(2, min(18, Int(ceil(rU)))) : 2
            let nV = rV.isFinite ? max(2, min(18, Int(ceil(rV)))) : 2
            let nearLin = useFade ? hexToLinearRGB(nearHex) : (r: Float(1), g: Float(1), b: Float(1))
            let farLin = useFade ? hexToLinearRGB(farHex) : (r: Float(1), g: Float(1), b: Float(1))
            var verts: [PreparedVec3] = []
            var norms: [PreparedVec3] = []
            var uvs: [CGPoint] = []
            var colorFloats: [Float] = []
            verts.reserveCapacity(nU * nV * 6)
            norms.reserveCapacity(nU * nV * 6)
            if useFade {
                colorFloats.reserveCapacity(nU * nV * 24)
            } else {
                uvs.reserveCapacity(nU * nV * 6)
            }

            func evalBilinear(_ u: Float, _ v: Float) -> (x: Float, y: Float, z: Float, u: Float, v: Float) {
                let omtU = 1.0 - u, omtV = 1.0 - v
                let x = omtU * omtV * Float(q[0].x) + u * omtV * Float(q[1].x) + u * v * Float(q[2].x) + omtU * v * Float(q[3].x)
                let y = omtU * omtV * Float(q[0].y) + u * omtV * Float(q[1].y) + u * v * Float(q[2].y) + omtU * v * Float(q[3].y)
                return (x, y, plaza.evalZ(x: x, y: y) + zOff, u, v)
            }

            func pushTri(
                _ p0: (x: Float, y: Float, z: Float, u: Float, v: Float),
                _ p1: (x: Float, y: Float, z: Float, u: Float, v: Float),
                _ p2: (x: Float, y: Float, z: Float, u: Float, v: Float)
            ) {
                guard p0.x.isFinite, p0.y.isFinite, p0.z.isFinite,
                      p1.x.isFinite, p1.y.isFinite, p1.z.isFinite,
                      p2.x.isFinite, p2.y.isFinite, p2.z.isFinite else { return }
                let cross = (p1.x - p0.x) * (p2.y - p0.y) - (p1.y - p0.y) * (p2.x - p0.x)
                guard cross.isFinite, Swift.abs(cross) > 1e-6 else { return }
                let v0 = p0, v1 = cross > 0 ? p1 : p2, v2 = cross > 0 ? p2 : p1
                for v in [v0, v1, v2] {
                    let s = SHJunction3DMath.localToSceneKit(x: v.x, y: v.y, z: v.z)
                    verts.append(PreparedVec3(x: s.x, y: s.y, z: s.z))
                    norms.append(PreparedVec3(x: 0, y: 1, z: 0))
                    if useFade {
                        let f = Float(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: Double(hypot(v.x - Float(camXY.x), v.y - Float(camXY.y)))))
                        colorFloats.append(contentsOf: [
                            nearLin.r + (farLin.r - nearLin.r) * f,
                            nearLin.g + (farLin.g - nearLin.g) * f,
                            nearLin.b + (farLin.b - nearLin.b) * f,
                            1.0
                        ])
                    } else {
                        uvs.append(CGPoint(x: CGFloat(v.u), y: CGFloat(v.v)))
                    }
                }
            }

            for iu in 0..<nU {
                let u0 = Float(iu) / Float(nU), u1 = Float(iu + 1) / Float(nU)
                for iv in 0..<nV {
                    let v0 = Float(iv) / Float(nV), v1 = Float(iv + 1) / Float(nV)
                    let p00 = evalBilinear(u0, v0), p10 = evalBilinear(u1, v0)
                    let p11 = evalBilinear(u1, v1), p01 = evalBilinear(u0, v1)
                    pushTri(p00, p10, p11)
                    pushTri(p00, p11, p01)
                }
            }
            guard !verts.isEmpty else { return nil }
            let indices = (0..<verts.count).map { UInt32($0) }
            let colorData: Data? = (useFade && colorFloats.count == verts.count * 4)
                ? colorFloats.withUnsafeBufferPointer { Data(buffer: $0) }
                : nil
            let texCoords: [CGPoint]? = (!useFade && uvs.count == verts.count) ? uvs : nil
            return PreparedMeshData(vertices: verts, normals: norms, texCoords: texCoords, colorData: colorData, indices: indices)
        }

        // Build interior asphalt cover FIRST so an orphaned uncovered white/border base slab can never be emitted.
        guard let m2 = buildSubdividedQuadMesh(insetPerp: SHJunction3DMath.borderWidthMeters, zOff: 0.121, nearHex: "", farHex: "", useFade: false) else {
            return
        }
        if isDark {
            if let m1 = buildSubdividedQuadMesh(insetPerp: 0.0, zOff: 0.090, nearHex: "#DCE6F4", farHex: "#2C3F5A", useFade: true) {
                items.append(PreparedRoadRenderItem(geometry: .mesh(m1), materialKey: pass1MaterialKey, renderingOrder: 1))
            }
        } else {
            if let m1a = buildSubdividedQuadMesh(insetPerp: 0.0, zOff: 0.082, nearHex: "#748CA8", farHex: "#B4C9E2", useFade: true) {
                items.append(PreparedRoadRenderItem(geometry: .mesh(m1a), materialKey: pass1MaterialKey, renderingOrder: 1))
            }
            if let m1b = buildSubdividedQuadMesh(insetPerp: SHJunction3DMath.lightOuterCasingInsetMeters, zOff: 0.092, nearHex: "#F8FBFF", farHex: "#B4C9E2", useFade: true) {
                items.append(PreparedRoadRenderItem(geometry: .mesh(m1b), materialKey: pass1MaterialKey, renderingOrder: 1))
            }
        }
        items.append(PreparedRoadRenderItem(geometry: .mesh(m2), materialKey: pureAsphaltMaterialKey, renderingOrder: 2))
    }
    private struct InnerTurnCurbFilletResult: Sendable {
        let sideSign: Float
        let radius: Float
        let center: CGPoint
    }

    private static func computeAndAddInnerTurnCurbFillet(
        to items: inout [PreparedRoadRenderItem],
        appPts: [CGPoint],
        appZ: [Float],
        appCum: [Float],
        exPts: [CGPoint],
        exZ: [Float],
        exCum: [Float],
        appW: Float,
        exW: Float,
        signedTurnDeg: Float,
        solidPlaza: SHJunction3DMath.CompoundSolidPlazaSpec?,
        chainCorridors: [(points: [CGPoint], cum: [Float], maxWidth: Float, isElevated: Bool)],
        isDark: Bool,
        camXY: CGPoint,
        pass1MaterialKey: String,
        pureAsphaltMaterialKey: String,
        evalZFn: (Float, Float) -> Float
    ) -> InnerTurnCurbFilletResult? {
        let turnDeg = Swift.abs(signedTurnDeg)
        guard appPts.count >= 2, exPts.count >= 2, turnDeg >= 28.0, turnDeg <= 142.0 else { return nil }
        let sideSign: Float = signedTurnDeg >= 0.0 ? 1.0 : -1.0
        let aTot = appCum.last ?? 0.0
        let eTot = exCum.last ?? 0.0
        guard aTot >= 3.0, eTot >= 3.0 else { return nil }

        let sA = SHJunction3DMath.samplePolyline3D(points: appPts, zValues: appZ, cumulativeLengths: appCum, atArcMeters: max(0.0, aTot - 2.5))
        let sE = SHJunction3DMath.samplePolyline3D(points: exPts, zValues: exZ, cumulativeLengths: exCum, atArcMeters: min(eTot, 2.5))
        let u0x = sA.tx, u0y = sA.ty
        let u1x = sE.tx, u1y = sE.ty
        let n0x = sideSign * u0y, n0y = sideSign * (-u0x)
        let n1x = sideSign * u1y, n1y = sideSign * (-u1x)

        let pAx = sA.x + n0x * (appW * 0.5), pAy = sA.y + n0y * (appW * 0.5)
        let pEx = sE.x + n1x * (exW * 0.5), pEy = sE.y + n1y * (exW * 0.5)
        let det = u0x * u1y - u0y * u1x
        guard Swift.abs(det) >= 0.18 else { return nil }
        let dx = pEx - pAx, dy = pEy - pAy
        let t0 = (dx * u1y - dy * u1x) / det
        let t1 = (dx * u0y - dy * u0x) / det
        guard Swift.abs(t0) <= 28.0, Swift.abs(t1) <= 28.0 else { return nil }
        let vx = pAx + u0x * t0, vy = pAy + u0y * t0

        let bxRaw = n0x + n1x, byRaw = n0y + n1y
        let bLen = hypot(bxRaw, byRaw)
        guard bLen >= 0.15 else { return nil }
        let bx = bxRaw / bLen, by = byRaw / bLen
        let probe = CGPoint(x: CGFloat(vx + bx * 2.2), y: CGFloat(vy + by * 2.2))
        if let plaza = solidPlaza, SHJunction3DMath.pointInOrNearConvexQuad(probe, quad: plaza.quad, margin: -0.25) {
            return nil
        }
        for ch in chainCorridors where !ch.isElevated && ch.points.count >= 2 {
            let pr = SHJunction3DMath.projectPointOntoPolyline(probe, polyline: ch.points, cumulativeLengths: ch.cum)
            if pr.distanceMeters <= ch.maxWidth * 0.5 - 0.15 { return nil }
        }

        let borderW = SHJunction3DMath.borderWidthMeters
        let theta = acos(min(Float(1.0), max(Float(-1.0), u0x * u1x + u0y * u1y)))
        let halfTh = theta * 0.5
        let tanH = tan(halfTh)
        let cosH = max(Float(0.25), cos(halfTh))
        let minW = min(appW, exW)
        let maxByLegs = min(aTot * 0.55, eTot * 0.55) / max(Float(0.25), tanH)
        let maxBySpikeCover = (minW - borderW - 0.52) / max(Float(0.12), (1.0 / cosH) - 1.0)
        let rc = min(Float(4.6), max(Float(1.8), min(4.6, min(minW * 0.90, min(maxByLegs, maxBySpikeCover)))))
        let dc = rc * tanH
        let t1x = vx - u0x * dc, t1y = vy - u0y * dc
        let t2x = vx + u1x * dc, t2y = vy + u1y * dc
        let ocX = t1x + n0x * rc, ocY = t1y + n0y * rc

        let rSpike = rc / cosH
        let rAnchor = min(rSpike + 1.0, rc + minW - borderW - 0.22)
        guard rc.isFinite, dc.isFinite, t1x.isFinite, t1y.isFinite, t2x.isFinite, t2y.isFinite,
              ocX.isFinite, ocY.isFinite, rSpike.isFinite, rAnchor.isFinite,
              rAnchor > rc + borderW + 0.18 else { return nil }

        let ang0 = atan2(t1y - ocY, t1x - ocX)
        var dAng = atan2(t2y - ocY, t2x - ocX) - ang0
        guard ang0.isFinite, dAng.isFinite else { return nil }
        while dAng > .pi { dAng -= 2.0 * .pi }
        while dAng < -.pi { dAng += 2.0 * .pi }
        let steps = 16

        func buildRingBand(rInner: Float, rOuter: Float, zOff: Float, nearHex: String, farHex: String, useFade: Bool) -> PreparedMeshData? {
            guard rInner.isFinite, rOuter.isFinite, rOuter > rInner + 1e-3 else { return nil }
            let nearLin = useFade ? hexToLinearRGB(nearHex) : (r: Float(1), g: Float(1), b: Float(1))
            let farLin = useFade ? hexToLinearRGB(farHex) : (r: Float(1), g: Float(1), b: Float(1))
            var verts: [PreparedVec3] = []
            var norms: [PreparedVec3] = []
            var uvs: [CGPoint] = []
            var colorFloats: [Float] = []
            verts.reserveCapacity(steps * 6)
            norms.reserveCapacity(steps * 6)
            if useFade {
                colorFloats.reserveCapacity(steps * 24)
            } else {
                uvs.reserveCapacity(steps * 6)
            }
            func pushTri(
                _ p0: (x: Float, y: Float, z: Float, u: Float, v: Float),
                _ p1: (x: Float, y: Float, z: Float, u: Float, v: Float),
                _ p2: (x: Float, y: Float, z: Float, u: Float, v: Float)
            ) {
                guard p0.x.isFinite, p0.y.isFinite, p0.z.isFinite,
                      p1.x.isFinite, p1.y.isFinite, p1.z.isFinite,
                      p2.x.isFinite, p2.y.isFinite, p2.z.isFinite else { return }
                let cr = (p1.x - p0.x) * (p2.y - p0.y) - (p1.y - p0.y) * (p2.x - p0.x)
                guard cr.isFinite, Swift.abs(cr) > 1e-6 else { return }
                let v0 = p0, v1 = cr > 0 ? p1 : p2, v2 = cr > 0 ? p2 : p1
                for v in [v0, v1, v2] {
                    let s = SHJunction3DMath.localToSceneKit(x: v.x, y: v.y, z: v.z)
                    verts.append(PreparedVec3(x: s.x, y: s.y, z: s.z))
                    norms.append(PreparedVec3(x: 0, y: 1, z: 0))
                    if useFade {
                        let f = Float(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: Double(hypot(v.x - Float(camXY.x), v.y - Float(camXY.y)))))
                        colorFloats.append(contentsOf: [
                            nearLin.r + (farLin.r - nearLin.r) * f,
                            nearLin.g + (farLin.g - nearLin.g) * f,
                            nearLin.b + (farLin.b - nearLin.b) * f,
                            1.0
                        ])
                    } else {
                        uvs.append(CGPoint(x: CGFloat(v.u), y: CGFloat(v.v)))
                    }
                }
            }
            for k in 0..<steps {
                let u0 = Float(k) / Float(steps)
                let u1 = Float(k + 1) / Float(steps)
                let a0 = ang0 + dAng * u0
                let a1 = ang0 + dAng * u1
                let c0 = cos(a0), s0 = sin(a0), c1 = cos(a1), s1 = sin(a1)
                let q00x = ocX + c0 * rInner, q00y = ocY + s0 * rInner
                let q10x = ocX + c1 * rInner, q10y = ocY + s1 * rInner
                let q11x = ocX + c1 * rOuter, q11y = ocY + s1 * rOuter
                let q01x = ocX + c0 * rOuter, q01y = ocY + s0 * rOuter
                let p00 = (q00x, q00y, evalZFn(q00x, q00y) + zOff, u0, Float(0.0))
                let p10 = (q10x, q10y, evalZFn(q10x, q10y) + zOff, u1, Float(0.0))
                let p11 = (q11x, q11y, evalZFn(q11x, q11y) + zOff, u1, Float(1.0))
                let p01 = (q01x, q01y, evalZFn(q01x, q01y) + zOff, u0, Float(1.0))
                pushTri(p00, p10, p11)
                pushTri(p00, p11, p01)
            }
            guard !verts.isEmpty else { return nil }
            let indices = (0..<verts.count).map { UInt32($0) }
            let colorData: Data? = (useFade && colorFloats.count == verts.count * 4)
                ? colorFloats.withUnsafeBufferPointer { Data(buffer: $0) }
                : nil
            let texCoords: [CGPoint]? = (!useFade && uvs.count == verts.count) ? uvs : nil
            return PreparedMeshData(vertices: verts, normals: norms, texCoords: texCoords, colorData: colorData, indices: indices)
        }

        // Build interior asphalt cover FIRST so an orphaned uncovered white/border ring band can never be emitted.
        guard let m2 = buildRingBand(rInner: rc + borderW, rOuter: rAnchor + 0.12, zOff: 0.1215, nearHex: "", farHex: "", useFade: false) else {
            return nil
        }
        if isDark {
            if let m1 = buildRingBand(rInner: rc, rOuter: rAnchor, zOff: 0.091, nearHex: "#DCE6F4", farHex: "#2C3F5A", useFade: true) {
                items.append(PreparedRoadRenderItem(geometry: .mesh(m1), materialKey: pass1MaterialKey, renderingOrder: 1))
            }
        } else {
            if let m1a = buildRingBand(rInner: rc, rOuter: rAnchor, zOff: 0.083, nearHex: "#748CA8", farHex: "#B4C9E2", useFade: true) {
                items.append(PreparedRoadRenderItem(geometry: .mesh(m1a), materialKey: pass1MaterialKey, renderingOrder: 1))
            }
            if let m1b = buildRingBand(rInner: rc + SHJunction3DMath.lightOuterCasingInsetMeters, rOuter: rAnchor, zOff: 0.093, nearHex: "#F8FBFF", farHex: "#B4C9E2", useFade: true) {
                items.append(PreparedRoadRenderItem(geometry: .mesh(m1b), materialKey: pass1MaterialKey, renderingOrder: 1))
            }
        }
        items.append(PreparedRoadRenderItem(geometry: .mesh(m2), materialKey: pureAsphaltMaterialKey, renderingOrder: 2))
        return InnerTurnCurbFilletResult(sideSign: sideSign, radius: rc, center: CGPoint(x: CGFloat(ocX), y: CGFloat(ocY)))
    }

    private static func pointInOrNearConvexQuad(_ pt: CGPoint, quad: [CGPoint], margin: Float) -> Bool {
        guard quad.count == 4 else { return false }
        var allPos = true
        var allNeg = true
        for i in 0..<4 {
            let a = quad[i]
            let b = quad[(i + 1) % 4]
            let cross = (b.x - a.x) * (pt.y - a.y) - (b.y - a.y) * (pt.x - a.x)
            if cross < -1e-4 { allPos = false }
            if cross > 1e-4 { allNeg = false }
        }
        if allPos || allNeg { return true }
        if margin > 0.0 {
            return SHJunction3DMath.minDistanceToPolyline2D(pt, polyline: [quad[0], quad[1], quad[2], quad[3], quad[0]]) <= margin
        }
        return false
    }

    private struct DashExclusionCorridor {
        let id: Int
        let points: [CGPoint]
        let zValues: [Float]
        let cumLen: [Float]
        let halfWidth: Float
        let requireCrossAngle: Bool
    }

    /// Generates pure-3D vector dashed lane divider strips (`dash = 3.6m, gap = 4.8m, width = 0.14m`,
    /// `zOffset = 0.126m`, `renderingOrder = 4`, `writesToDepthBuffer = false`) with smooth far-distance fade.
    private static func addLaneDividerDashItems(
        to items: inout [PreparedRoadRenderItem],
        materials: inout [String: PreparedMaterialSpec],
        points: [CGPoint],
        zValues: [Float],
        lanes: Int,
        centerOffset: Float = 0.0,
        startArc: Float = 0.0,
        endArc: Float? = nil,
        isDark: Bool,
        camXY: CGPoint,
        normalsOverride: [(rx: Float, ry: Float)]? = nil,
        exclusionQuad: [CGPoint]? = nil,
        exclusionQuadMargin: Float = 0.8,
        exclusionPolyline: [CGPoint]? = nil,
        exclusionPolylineHalfWidth: Float = 0.0,
        exclusionCorridors: [DashExclusionCorridor] = [],
        skipDivIdx: Int = -1,
        laneWidthOverride: Float? = nil,
        ignoreParallelCorridors: Bool = false
    ) {
        guard lanes >= 2, points.count >= 2, zValues.count == points.count else { return }
        let cum = SHJunction3DMath.cumulativeArcLengths(points)
        guard let totalLen = cum.last, totalLen.isFinite, totalLen >= 1.5 else { return }
        let sStart = max(0.0, startArc)
        let sEnd = min(totalLen, endArc ?? totalLen)
        guard sEnd > sStart + 0.8 else { return }

        let useNormals = (normalsOverride?.count == points.count)
        func rightNormal(atArc s: Float, fallbackSample: (x: Float, y: Float, z: Float, tx: Float, ty: Float)) -> (rx: Float, ry: Float) {
            if useNormals, let norms = normalsOverride {
                for i in 0..<(cum.count - 1) {
                    if s <= cum[i + 1] || i == cum.count - 2 {
                        let span = cum[i + 1] - cum[i]
                        let t: Float = span > 1e-4 ? min(1.0, max(0.0, (s - cum[i]) / span)) : 0.0
                        let rx = norms[i].rx + (norms[i + 1].rx - norms[i].rx) * t
                        let ry = norms[i].ry + (norms[i + 1].ry - norms[i].ry) * t
                        let len = hypot(rx, ry)
                        if len > 1e-4 { return (rx / len, ry / len) }
                        break
                    }
                }
            }
            return (fallbackSample.ty, -fallbackSample.tx)
        }

        let nearLin = hexToLinearRGB(isDark ? "#DCE6F4" : "#F8FBFF")
        let farLin = hexToLinearRGB(isDark ? "#2C3F5A" : "#B4C9E2")
        let dashLen: Float = 3.6
        let period: Float = 8.4 // 3.6m dash + 4.8m gap
        let halfW: Float = 0.07 // 0.14m total width
        let zOff = SHJunction3DMath.laneDividerZOffsetMeters

        var vertices: [PreparedVec3] = []
        var normals: [PreparedVec3] = []
        var colorFloats: [Float] = []
        var indices: [UInt32] = []

        func appendFadeColor(localX: Float, localY: Float) {
            let dist = hypot(Double(localX) - Double(camXY.x), Double(localY) - Double(camXY.y))
            let f = Float(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: dist))
            colorFloats.append(nearLin.r + (farLin.r - nearLin.r) * f)
            colorFloats.append(nearLin.g + (farLin.g - nearLin.g) * f)
            colorFloats.append(nearLin.b + (farLin.b - nearLin.b) * f)
            colorFloats.append(1.0)
        }

        let crossAngleCosThreshold: Float = cos(28.0 * .pi / 180.0)
        func isExcluded(_ pt: CGPoint, tx: Float, ty: Float) -> Bool {
            if let quad = exclusionQuad, pointInOrNearConvexQuad(pt, quad: quad, margin: exclusionQuadMargin) {
                return true
            }
            if let poly = exclusionPolyline, exclusionPolylineHalfWidth > 0.0,
               SHJunction3DMath.minDistanceToPolyline2D(pt, polyline: poly) <= exclusionPolylineHalfWidth {
                return true
            }
            for cor in exclusionCorridors where cor.points.count >= 2 && cor.cumLen.count == cor.points.count {
                let proj = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: cor.points, cumulativeLengths: cor.cumLen)
                if proj.distanceMeters <= cor.halfWidth {
                    if !cor.requireCrossAngle {
                        return true
                    }
                    let corSample = SHJunction3DMath.samplePolyline3D(
                        points: cor.points,
                        zValues: cor.zValues,
                        cumulativeLengths: cor.cumLen,
                        atArcMeters: proj.arcMeters
                    )
                    let dot = Swift.abs(tx * corSample.tx + ty * corSample.ty)
                    if dot <= crossAngleCosThreshold {
                        return true
                    }
                }
            }
            return false
        }

        func flushStrip(_ strip: [(x: Float, y: Float, z: Float, rx: Float, ry: Float)]) {
            guard strip.count >= 2 else { return }
            let base = UInt32(vertices.count)
            for p in strip {
                let lx = p.x - p.rx * halfW
                let ly = p.y - p.ry * halfW
                let rx = p.x + p.rx * halfW
                let ry = p.y + p.ry * halfW
                let sL = SHJunction3DMath.localToSceneKit(x: lx, y: ly, z: p.z)
                let sR = SHJunction3DMath.localToSceneKit(x: rx, y: ry, z: p.z)
                vertices.append(PreparedVec3(x: sL.x, y: sL.y, z: sL.z))
                vertices.append(PreparedVec3(x: sR.x, y: sR.y, z: sR.z))
                normals.append(PreparedVec3(x: 0, y: 1, z: 0))
                normals.append(PreparedVec3(x: 0, y: 1, z: 0))
                appendFadeColor(localX: lx, localY: ly)
                appendFadeColor(localX: rx, localY: ry)
            }
            for i in 0..<(strip.count - 1) {
                let l0 = base + UInt32(i * 2)
                let r0 = l0 + 1
                let l1 = l0 + 2
                let r1 = l0 + 3
                indices.append(contentsOf: [l0, r0, l1, r0, r1, l1])
            }
        }

        let laneW = laneWidthOverride ?? SHJunction3DMath.standardLaneWidthMeters
        guard laneW.isFinite, laneW > 0.1 else { return }
        for divIdx in 1..<lanes {
            let lat = centerOffset + (Float(divIdx) - Float(lanes) * 0.5) * laneW
            var dCursor = sStart
            while dCursor < sEnd - 0.35 {
                let dEnd = min(sEnd, dCursor + dashLen)
                if dEnd - dCursor >= 0.45 {
                    let rawSegSteps = min((dEnd - dCursor) / 1.2, Float(6.0))
                    let segSteps = rawSegSteps.isFinite ? max(1, min(6, Int(ceil(rawSegSteps)))) : 1
                    var strip: [(x: Float, y: Float, z: Float, rx: Float, ry: Float)] = []
                    strip.reserveCapacity(segSteps + 1)
                    for step in 0...segSteps {
                        let s = dCursor + (dEnd - dCursor) * (Float(step) / Float(segSteps))
                        let sample = SHJunction3DMath.samplePolyline3D(
                            points: points,
                            zValues: zValues,
                            cumulativeLengths: cum,
                            atArcMeters: s
                        )
                        let r = rightNormal(atArc: s, fallbackSample: sample)
                        let px = sample.x + r.rx * lat
                        let py = sample.y + r.ry * lat
                        let pt2D = CGPoint(x: CGFloat(px), y: CGFloat(py))
                        if isExcluded(pt2D, tx: sample.tx, ty: sample.ty) {
                            flushStrip(strip)
                            strip.removeAll(keepingCapacity: true)
                            continue
                        }
                        strip.append((x: px, y: py, z: sample.z + zOff, rx: r.rx, ry: r.ry))
                    }
                    flushStrip(strip)
                }
                dCursor += period
            }
        }

        guard !vertices.isEmpty, colorFloats.count == vertices.count * 4 else { return }
        let colorData = colorFloats.withUnsafeBufferPointer { Data(buffer: $0) }
        let matKey = ensureLaneDividerMaterialKey(in: &materials)
        items.append(
            PreparedRoadRenderItem(
                geometry: .mesh(
                    PreparedMeshData(
                        vertices: vertices,
                        normals: normals,
                        texCoords: nil,
                        colorData: colorData,
                        indices: indices
                    )
                ),
                materialKey: matKey,
                renderingOrder: 4
            )
        )
    }

    /// Generates continuous V-nose diverging white borders + 2–3 crisp white gore chevrons inside the
    /// Y-fork separation zone (`d = 0...18m`, `zOffset = 0.128m`, `renderingOrder = 5`, `writesToDepthBuffer = false`).
    private static func addGoreZoneItems(
        to items: inout [PreparedRoadRenderItem],
        materials: inout [String: PreparedMaterialSpec],
        exPts: [CGPoint],
        exZ: [Float],
        exNormals: [(rx: Float, ry: Float)],
        exCenterOffset: Float,
        exWidth: Float,
        compPts: [CGPoint],
        compZ: [Float],
        compWidths: [Float],
        compNominalWidth: Float,
        compNormals: [(rx: Float, ry: Float)],
        compSide: Float,
        forkPos: CGPoint,
        forkZ: Float,
        forkNormal: (rx: Float, ry: Float),
        isDark: Bool
    ) {
        let exCum = SHJunction3DMath.cumulativeArcLengths(exPts)
        let compCum = SHJunction3DMath.cumulativeArcLengths(compPts)
        guard let exLen = exCum.last, let compLen = compCum.last else { return }
        let maxLen = min(Float(18.0), min(exLen, compLen))
        guard maxLen >= 2.0 else { return }

        func interpNormal(_ norms: [(rx: Float, ry: Float)], cum: [Float], atArc s: Float, fallback: (rx: Float, ry: Float)) -> (rx: Float, ry: Float) {
            guard norms.count == cum.count, norms.count >= 2 else { return fallback }
            for i in 0..<(cum.count - 1) {
                if s <= cum[i + 1] || i == cum.count - 2 {
                    let span = cum[i + 1] - cum[i]
                    let t: Float = span > 1e-4 ? min(1.0, max(0.0, (s - cum[i]) / span)) : 0.0
                    let rx = norms[i].rx + (norms[i + 1].rx - norms[i].rx) * t
                    let ry = norms[i].ry + (norms[i + 1].ry - norms[i].ry) * t
                    let len = hypot(rx, ry)
                    if len > 1e-4 { return (rx / len, ry / len) }
                    break
                }
            }
            return fallback
        }

        let apexX = Float(forkPos.x) + forkNormal.rx * (exCenterOffset + compSide * exWidth * 0.5)
        let apexY = Float(forkPos.y) + forkNormal.ry * (exCenterOffset + compSide * exWidth * 0.5)

        var exInner: [(x: Float, y: Float, z: Float)] = []
        var compInner: [(x: Float, y: Float, z: Float)] = []
        var dists: [Float] = []
        var gaps: [Float] = []

        let stepD: Float = 0.75
        var d: Float = 0.0
        while true {
            let clampedD = min(d, maxLen)
            if clampedD <= 1e-4 {
                exInner.append((x: apexX, y: apexY, z: forkZ))
                compInner.append((x: apexX, y: apexY, z: forkZ))
                dists.append(0.0)
                gaps.append(0.0)
            } else {
                let eS = SHJunction3DMath.samplePolyline3D(points: exPts, zValues: exZ, cumulativeLengths: exCum, atArcMeters: clampedD)
                let eR = interpNormal(exNormals, cum: exCum, atArc: clampedD, fallback: (eS.ty, -eS.tx))
                let exX = eS.x + eR.rx * (exCenterOffset + compSide * exWidth * 0.5)
                let exY = eS.y + eR.ry * (exCenterOffset + compSide * exWidth * 0.5)

                let cS = SHJunction3DMath.samplePolyline3D(points: compPts, zValues: compZ, cumulativeLengths: compCum, atArcMeters: clampedD)
                let cR = interpNormal(compNormals, cum: compCum, atArc: clampedD, fallback: (cS.ty, -cS.tx))
                let cW = compWidths.count == compPts.count
                    ? Self.interpolatedScalar(compWidths, cumulativeLengths: compCum, atArcMeters: clampedD)
                    : compNominalWidth
                let cX = cS.x - cR.rx * (compSide * cW * 0.5)
                let cY = cS.y - cR.ry * (compSide * cW * 0.5)
                let gap = hypot(exX - cX, exY - cY)
                if dists.count >= 3 && gap > 4.2 { break }

                exInner.append((x: exX, y: exY, z: eS.z))
                compInner.append((x: cX, y: cY, z: cS.z))
                dists.append(clampedD)
                gaps.append(gap)
            }
            if clampedD >= maxLen - 1e-3 { break }
            d += stepD
        }

        func appendStrip(
            _ pts: [(x: Float, y: Float, z: Float)],
            halfWidth: Float,
            zOff: Float,
            vertices: inout [PreparedVec3],
            normals: inout [PreparedVec3],
            indices: inout [UInt32]
        ) {
            guard pts.count >= 2 else { return }
            let cgPts = pts.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            let norms = computeMiteredNormals(cgPts)
            let base = UInt32(vertices.count)
            for i in 0..<pts.count {
                let p = pts[i]
                let r = norms[i]
                let sL = SHJunction3DMath.localToSceneKit(x: p.x - r.rx * halfWidth, y: p.y - r.ry * halfWidth, z: p.z + zOff)
                let sR = SHJunction3DMath.localToSceneKit(x: p.x + r.rx * halfWidth, y: p.y + r.ry * halfWidth, z: p.z + zOff)
                vertices.append(PreparedVec3(x: sL.x, y: sL.y, z: sL.z))
                vertices.append(PreparedVec3(x: sR.x, y: sR.y, z: sR.z))
                normals.append(PreparedVec3(x: 0, y: 1, z: 0))
                normals.append(PreparedVec3(x: 0, y: 1, z: 0))
            }
            for i in 0..<(pts.count - 1) {
                let l0 = base + UInt32(i * 2)
                let r0 = l0 + 1
                let l1 = l0 + 2
                let r1 = l0 + 3
                indices.append(contentsOf: [l0, r0, l1, r0, r1, l1])
            }
        }

        func appendSegmentQuad(
            _ a: (x: Float, y: Float, z: Float),
            _ b: (x: Float, y: Float, z: Float),
            halfWidth: Float,
            zOff: Float,
            vertices: inout [PreparedVec3],
            normals: inout [PreparedVec3],
            indices: inout [UInt32]
        ) {
            let dx = b.x - a.x
            let dy = b.y - a.y
            let len = hypot(dx, dy)
            guard len > 0.08 else { return }
            let rx = dy / len
            let ry = -dx / len
            let p0 = (x: a.x - rx * halfWidth, y: a.y - ry * halfWidth, z: a.z + zOff)
            let p1 = (x: a.x + rx * halfWidth, y: a.y + ry * halfWidth, z: a.z + zOff)
            let p2 = (x: b.x + rx * halfWidth, y: b.y + ry * halfWidth, z: b.z + zOff)
            let p3 = (x: b.x - rx * halfWidth, y: b.y - ry * halfWidth, z: b.z + zOff)
            appendUpwardCCWTriangle(p0, p1, p2, vertices: &vertices, normals: &normals, indices: &indices)
            appendUpwardCCWTriangle(p0, p2, p3, vertices: &vertices, normals: &normals, indices: &indices)
        }

        func sampleEdge(_ pts: [(x: Float, y: Float, z: Float)], atD targetD: Float) -> (x: Float, y: Float, z: Float) {
            guard !pts.isEmpty, pts.count == dists.count else { return (0, 0, 0) }
            if !targetD.isFinite || targetD <= 0.0 { return pts[0] }
            for i in 0..<(dists.count - 1) {
                if targetD <= dists[i + 1] || i == dists.count - 2 {
                    let span = dists[i + 1] - dists[i]
                    let t: Float = (span.isFinite && span > 1e-4) ? min(1.0, max(0.0, (targetD - dists[i]) / span)) : 0.0
                    return (
                        x: pts[i].x + (pts[i + 1].x - pts[i].x) * t,
                        y: pts[i].y + (pts[i + 1].y - pts[i].y) * t,
                        z: pts[i].z + (pts[i + 1].z - pts[i].z) * t
                    )
                }
            }
            return pts.last ?? (0, 0, 0)
        }

        func buildChevronArmQuads(halfWidth: Float, zOff: Float, vertices: inout [PreparedVec3], normals: inout [PreparedVec3], indices: inout [UInt32]) {
            var dMin: Float? = nil
            var dMax: Float = 0.0
            for i in 0..<dists.count {
                if gaps[i] >= 0.9 && gaps[i] <= 3.6 {
                    if dMin == nil { dMin = dists[i] }
                    dMax = dists[i]
                }
            }
            guard let startD = dMin else { return }
            let span = dMax - startD
            let fractions: [Float]
            if span >= 8.0 {
                fractions = [0.18, 0.50, 0.82]
            } else if span >= 1.8 {
                fractions = [0.28, 0.72]
            } else if span >= 0.6 {
                fractions = [0.50]
            } else {
                fractions = []
            }
            for frac in fractions {
                let dCenter = startD + span * frac
                let eC = sampleEdge(exInner, atD: dCenter)
                let cC = sampleEdge(compInner, atD: dCenter)
                let g = hypot(eC.x - cC.x, eC.y - cC.y)
                guard g >= 0.85 else { continue }
                let slant = min(1.5, max(0.6, g * 0.48))
                let dTip = max(0.4, dCenter - slant)
                let dLeg = min(maxLen - 0.1, dCenter + slant)

                let eTip = sampleEdge(exInner, atD: dTip)
                let cTip = sampleEdge(compInner, atD: dTip)
                let tip = (x: 0.5 * (eTip.x + cTip.x), y: 0.5 * (eTip.y + cTip.y), z: 0.5 * (eTip.z + cTip.z))

                let eLegRaw = sampleEdge(exInner, atD: dLeg)
                let cLegRaw = sampleEdge(compInner, atD: dLeg)
                let legDx = cLegRaw.x - eLegRaw.x
                let legDy = cLegRaw.y - eLegRaw.y
                let legLen = max(1e-4, hypot(legDx, legDy))
                let inset = min(0.22, legLen * 0.18)
                let eLeg = (x: eLegRaw.x + legDx / legLen * inset, y: eLegRaw.y + legDy / legLen * inset, z: eLegRaw.z)
                let cLeg = (x: cLegRaw.x - legDx / legLen * inset, y: cLegRaw.y - legDy / legLen * inset, z: cLegRaw.z)

                appendSegmentQuad(tip, eLeg, halfWidth: halfWidth, zOff: zOff, vertices: &vertices, normals: &normals, indices: &indices)
                appendSegmentQuad(tip, cLeg, halfWidth: halfWidth, zOff: zOff, vertices: &vertices, normals: &normals, indices: &indices)
            }
        }

        let baseZOff = SHJunction3DMath.goreMarkingZOffsetMeters
        if isDark {
            var v: [PreparedVec3] = []; var n: [PreparedVec3] = []; var idx: [UInt32] = []
            appendStrip(exInner, halfWidth: 0.12, zOff: baseZOff, vertices: &v, normals: &n, indices: &idx)
            appendStrip(compInner, halfWidth: 0.12, zOff: baseZOff, vertices: &v, normals: &n, indices: &idx)
            buildChevronArmQuads(halfWidth: 0.11, zOff: baseZOff, vertices: &v, normals: &n, indices: &idx)
            if !v.isEmpty {
                materials["goreDark"] = PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA("#DCE6F4")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: false,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                )
                items.append(PreparedRoadRenderItem(geometry: .mesh(PreparedMeshData(vertices: v, normals: n, texCoords: nil, colorData: nil, indices: idx)), materialKey: "goreDark", renderingOrder: 5))
            }
        } else {
            var cv: [PreparedVec3] = []; var cn: [PreparedVec3] = []; var cidx: [UInt32] = []
            appendStrip(exInner, halfWidth: 0.12, zOff: baseZOff, vertices: &cv, normals: &cn, indices: &cidx)
            appendStrip(compInner, halfWidth: 0.12, zOff: baseZOff, vertices: &cv, normals: &cn, indices: &cidx)
            if !cv.isEmpty {
                materials["goreCasing"] = PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA("#748CA8")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: false,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                )
                items.append(PreparedRoadRenderItem(geometry: .mesh(PreparedMeshData(vertices: cv, normals: cn, texCoords: nil, colorData: nil, indices: cidx)), materialKey: "goreCasing", renderingOrder: 5))
            }

            var wv: [PreparedVec3] = []; var wn: [PreparedVec3] = []; var widx: [UInt32] = []
            appendStrip(exInner, halfWidth: 0.06, zOff: baseZOff + 0.001, vertices: &wv, normals: &wn, indices: &widx)
            appendStrip(compInner, halfWidth: 0.06, zOff: baseZOff + 0.001, vertices: &wv, normals: &wn, indices: &widx)
            buildChevronArmQuads(halfWidth: 0.11, zOff: baseZOff + 0.001, vertices: &wv, normals: &wn, indices: &widx)
            if !wv.isEmpty {
                materials["goreWhite"] = PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA("#F8FBFF")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: false,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                )
                items.append(PreparedRoadRenderItem(geometry: .mesh(PreparedMeshData(vertices: wv, normals: wn, texCoords: nil, colorData: nil, indices: widx)), materialKey: "goreWhite", renderingOrder: 5))
            }
        }
    }

    /// Rounds open adjacent corners of a clean urban intersection plaza using smooth quadratic Bezier
    /// curb fillet arcs (`R <= 3.2m`) connected flush to adjacent road outer edges (`zOffset = 0.137m`,
    /// `renderingOrder = 6`, `writesToDepthBuffer = false`), with a matching ground-color outer corner mask
    /// trimming the sharp square plaza corner.
    private static func addCleanPlazaCurbCornerArcItems(
        to items: inout [PreparedRoadRenderItem],
        materials: inout [String: PreparedMaterialSpec],
        spec: SHJunctionCleanIntersectionBoxSpec,
        forkCenter: CGPoint,
        forkZ: Float,
        appHalfW: Float,
        exitHalfW: Float,
        crossHalfW: Float,
        isDark: Bool
    ) {
        guard spec.cornerXY.count == 4 else { return }
        let fx = Float(forkCenter.x)
        let fy = Float(forkCenter.y)
        func slopeZ(_ x: Float, _ y: Float) -> Float {
            forkZ + spec.slopeGradientX * (x - fx) + spec.slopeGradientY * (y - fy)
        }

        // Corners [0: BL, 1: BR, 2: FR, 3: FL]; edges [0: Back, 1: Right, 2: Front, 3: Left]
        let cornerConfigs: [(idx: Int, openA: Bool, openB: Bool, insetA: Float, insetB: Float)] = [
            (0, spec.openLeft, spec.openBack, max(0.0, spec.boxHalfBack - crossHalfW), max(0.0, spec.boxHalfLeft - appHalfW)),
            (1, spec.openBack, spec.openRight, max(0.0, spec.boxHalfRight - appHalfW), max(0.0, spec.boxHalfBack - crossHalfW)),
            (2, spec.openRight, spec.openFront, max(0.0, spec.boxHalfFront - crossHalfW), max(0.0, spec.boxHalfRight - exitHalfW)),
            (3, spec.openFront, spec.openLeft, max(0.0, spec.boxHalfLeft - exitHalfW), max(0.0, spec.boxHalfFront - crossHalfW))
        ]

        var maskV: [PreparedVec3] = []; var maskN: [PreparedVec3] = []; var maskIdx: [UInt32] = []
        var outerV: [PreparedVec3] = []; var outerN: [PreparedVec3] = []; var outerIdx: [UInt32] = []
        var innerV: [PreparedVec3] = []; var innerN: [PreparedVec3] = []; var innerIdx: [UInt32] = []

        let maskZOff = SHJunction3DMath.curbCornerMaskZOffsetMeters
        let arcZOff = SHJunction3DMath.cleanPlazaEdgeZOffsetMeters

        for cfg in cornerConfigs where cfg.openA && cfg.openB {
            let corner = spec.cornerXY[cfg.idx]
            let prev = spec.cornerXY[(cfg.idx + 3) % 4]
            let next = spec.cornerXY[(cfg.idx + 1) % 4]
            let vAx = Float(prev.x - corner.x)
            let vAy = Float(prev.y - corner.y)
            let vBx = Float(next.x - corner.x)
            let vBy = Float(next.y - corner.y)
            let lenA = hypot(vAx, vAy)
            let lenB = hypot(vBx, vBy)
            guard lenA > 1.0, lenB > 1.0 else { continue }
            let uAx = vAx / lenA, uAy = vAy / lenA
            let uBx = vBx / lenB, uBy = vBy / lenB

            let rCurb = min(Float(3.2), min(lenA, lenB) * 0.35)
            guard rCurb >= 0.4 else { continue }

            let pAx = Float(corner.x) + uAx * rCurb
            let pAy = Float(corner.y) + uAy * rCurb
            let pBx = Float(corner.x) + uBx * rCurb
            let pBy = Float(corner.y) + uBy * rCurb
            let cx = Float(corner.x)
            let cy = Float(corner.y)

            let segs = 8
            var arcPts: [(x: Float, y: Float, z: Float)] = []
            arcPts.reserveCapacity(segs + 1)
            for s in 0...segs {
                let t = Float(s) / Float(segs)
                let omt = 1.0 - t
                let px = omt * omt * pAx + 2.0 * omt * t * cx + t * t * pBx
                let py = omt * omt * pAy + 2.0 * omt * t * cy + t * t * pBy
                arcPts.append((x: px, y: py, z: slopeZ(px, py)))
            }

            // Trim sharp square plaza corner outside the Bezier curve using exact ground color.
            let cPt = (x: cx, y: cy, z: slopeZ(cx, cy) + maskZOff)
            for s in 0..<segs {
                let a = (x: arcPts[s].x, y: arcPts[s].y, z: arcPts[s].z + maskZOff)
                let b = (x: arcPts[s + 1].x, y: arcPts[s + 1].y, z: arcPts[s + 1].z + maskZOff)
                appendUpwardCCWTriangle(cPt, a, b, vertices: &maskV, normals: &maskN, indices: &maskIdx)
            }

            // Stitch straight boundary connectors when the adjacent road edge lies further inward than `rCurb`.
            var curbPath: [(x: Float, y: Float, z: Float)] = []
            let effInsetA = min(lenA * 0.48, cfg.insetA)
            if effInsetA > rCurb + 0.1 {
                let sx = cx + uAx * effInsetA
                let sy = cy + uAy * effInsetA
                curbPath.append((x: sx, y: sy, z: slopeZ(sx, sy)))
            }
            curbPath.append(contentsOf: arcPts)
            let effInsetB = min(lenB * 0.48, cfg.insetB)
            if effInsetB > rCurb + 0.1 {
                let ex = cx + uBx * effInsetB
                let ey = cy + uBy * effInsetB
                curbPath.append((x: ex, y: ey, z: slopeZ(ex, ey)))
            }

            guard curbPath.count >= 2 else { continue }
            let cgPath = curbPath.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            let pathNorms = computeMiteredNormals(cgPath)

            // Ensure inward offset points TOWARD the plaza interior (away from corner vertex).
            func appendInsetRibbon(
                insetOuter: Float,
                insetInner: Float,
                zOff: Float,
                vertices: inout [PreparedVec3],
                normals: inout [PreparedVec3],
                indices: inout [UInt32]
            ) {
                let midIdx = curbPath.count / 2
                let midP = curbPath[midIdx]
                let toInteriorX = (spec.cornerXY[0].x + spec.cornerXY[1].x + spec.cornerXY[2].x + spec.cornerXY[3].x) * 0.25 - CGFloat(midP.x)
                let toInteriorY = (spec.cornerXY[0].y + spec.cornerXY[1].y + spec.cornerXY[2].y + spec.cornerXY[3].y) * 0.25 - CGFloat(midP.y)
                let signDot = Float(toInteriorX) * pathNorms[midIdx].rx + Float(toInteriorY) * pathNorms[midIdx].ry
                let inSign: Float = signDot >= 0.0 ? 1.0 : -1.0

                for i in 0..<(curbPath.count - 1) {
                    let a = curbPath[i]; let b = curbPath[i + 1]
                    let ra = pathNorms[i]; let rb = pathNorms[i + 1]
                    let p0 = (x: a.x + ra.rx * inSign * insetOuter, y: a.y + ra.ry * inSign * insetOuter, z: a.z + zOff)
                    let p1 = (x: b.x + rb.rx * inSign * insetOuter, y: b.y + rb.ry * inSign * insetOuter, z: b.z + zOff)
                    let p2 = (x: b.x + rb.rx * inSign * insetInner, y: b.y + rb.ry * inSign * insetInner, z: b.z + zOff)
                    let p3 = (x: a.x + ra.rx * inSign * insetInner, y: a.y + ra.ry * inSign * insetInner, z: a.z + zOff)
                    appendUpwardCCWTriangle(p0, p1, p2, vertices: &vertices, normals: &normals, indices: &indices)
                    appendUpwardCCWTriangle(p0, p2, p3, vertices: &vertices, normals: &normals, indices: &indices)
                }
            }

            if isDark {
                appendInsetRibbon(
                    insetOuter: 0.00,
                    insetInner: SHJunction3DMath.borderWidthMeters,
                    zOff: arcZOff,
                    vertices: &outerV,
                    normals: &outerN,
                    indices: &outerIdx
                )
            } else {
                let midInset = SHJunction3DMath.lightOuterCasingInsetMeters
                let fullInset = SHJunction3DMath.borderWidthMeters
                appendInsetRibbon(
                    insetOuter: 0.00,
                    insetInner: midInset,
                    zOff: arcZOff,
                    vertices: &outerV,
                    normals: &outerN,
                    indices: &outerIdx
                )
                appendInsetRibbon(
                    insetOuter: midInset,
                    insetInner: fullInset,
                    zOff: arcZOff,
                    vertices: &innerV,
                    normals: &innerN,
                    indices: &innerIdx
                )
            }
        }

        if !maskV.isEmpty {
            materials["curbCornerMask"] = PreparedMaterialSpec(
                diffuse: .solid(hexToRGBA(isDark ? "#13223B" : "#EDF1F6")),
                lightingModel: .constant,
                isDoubleSided: false,
                writesToDepthBuffer: false,
                readsFromDepthBuffer: true,
                usesAlphaBlend: false
            )
            items.append(PreparedRoadRenderItem(geometry: .mesh(PreparedMeshData(vertices: maskV, normals: maskN, texCoords: nil, colorData: nil, indices: maskIdx)), materialKey: "curbCornerMask", renderingOrder: 5))
        }
        if isDark {
            if !outerV.isEmpty {
                materials["curbArcDark"] = PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA("#DCE6F4")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: false,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                )
                items.append(PreparedRoadRenderItem(geometry: .mesh(PreparedMeshData(vertices: outerV, normals: outerN, texCoords: nil, colorData: nil, indices: outerIdx)), materialKey: "curbArcDark", renderingOrder: 6))
            }
        } else {
            if !outerV.isEmpty {
                materials["curbArcCasing"] = PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA("#748CA8")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: false,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                )
                items.append(PreparedRoadRenderItem(geometry: .mesh(PreparedMeshData(vertices: outerV, normals: outerN, texCoords: nil, colorData: nil, indices: outerIdx)), materialKey: "curbArcCasing", renderingOrder: 6))
            }
            if !innerV.isEmpty {
                materials["curbArcWhite"] = PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA("#F8FBFF")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: false,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                )
                items.append(PreparedRoadRenderItem(geometry: .mesh(PreparedMeshData(vertices: innerV, normals: innerN, texCoords: nil, colorData: nil, indices: innerIdx)), materialKey: "curbArcWhite", renderingOrder: 6))
            }
        }
    }

    private static func ensureAsphaltMaterialKey(
        in materials: inout [String: PreparedMaterialSpec],
        laneCount: Int,
        recommendedLaneMask: UInt8,
        laneArrowMasks: [UInt16],
        showLaneDividers: Bool,
        isDark: Bool,
        routeGlowHex: String
    ) -> String {
        let clampedLanes = max(1, min(6, laneCount))
        let hasArrows = !laneArrowMasks.isEmpty
        // Pavement no longer floods lanes with route color; only keep recommendedLaneMask in cache key when arrows exist
        let effectiveMask: UInt8 = hasArrows ? recommendedLaneMask : 0
        let arrowKey = hasArrows ? laneArrowMasks.map(String.init).joined(separator: ",") : ""
        let key = "\(clampedLanes)|\(effectiveMask)|\(arrowKey)|\(showLaneDividers)|\(isDark)"
        let matKey = "asphalt|\(key)"
        if materials[matKey] == nil {
            let image = SHJunction3DTextureCache.shared.asphaltImage(forKey: key) {
                makeMultiLaneAsphaltTexture(
                    laneCount: clampedLanes,
                    recommendedLaneMask: effectiveMask,
                    laneArrowMasks: hasArrows ? laneArrowMasks : [],
                    showLaneDividers: showLaneDividers,
                    isDark: isDark,
                    routeAccentHex: routeGlowHex
                )
            }
            materials[matKey] = PreparedMaterialSpec(
                diffuse: .image(SendableImageBox(image: image), repeatT: true),
                lightingModel: .lambert,
                isDoubleSided: false,
                writesToDepthBuffer: true,
                readsFromDepthBuffer: true,
                usesAlphaBlend: false
            )
        }
        return matKey
    }

    static func prepareRoadScenePlan(
        generation: UInt64,
        roadSignature: String,
        payload: SHJunctionFallbackPayload,
        geometry: SHJunctionLocalGeometry,
        isDark: Bool,
        routeGlowHex: String
    ) -> PreparedRoadScenePlan? {
        guard !Task.isCancelled else { return nil }

        let cutInPt = SHJunction3DMath.cutInLocalPoint(payload: payload, geometry: geometry)
        let forkAnchor = SHJunction3DMath.primaryForkPoint(in: geometry.forkPoints)
        let rawHasActiveRoute = geometry.activeRoutePoints.count >= 2
        let rawAllRouteZ = rawHasActiveRoute ? SHJunction3DMath.resolvedActiveRouteZ(for: geometry) : []
        let hasNearbyRb = (payload.maneuver == .enterRoundabout) || geometry.segments.contains {
            !$0.isOtherVerticalLayer && $0.roadForm == 1 && SHJunction3DMath.minDistanceToPolyline2D(forkAnchor, polyline: $0.points) <= 28.0
        }
        let winRoute = rawHasActiveRoute
            ? SHJunction3DMath.extractLocalManeuverWindow(
                rawPts: geometry.activeRoutePoints,
                rawZ: rawAllRouteZ,
                forkAnchor: forkAnchor,
                hasNearbyRoundabout: hasNearbyRb
            )
            : SHJunction3DMath.LocalManeuverWindow(points: [], zValues: [], winStartS: 0, winEndS: 0, allCum: [])
        let activeRoutePts = winRoute.points
        let hasActiveRoute = activeRoutePts.count >= 2
        let rawRouteZ = winRoute.zValues
        let rawRouteCum = hasActiveRoute ? SHJunction3DMath.cumulativeArcLengths(activeRoutePts) : []
        let rawSFork: Float = hasActiveRoute
            ? SHJunction3DMath.projectPointOntoPolyline(forkAnchor, polyline: activeRoutePts, cumulativeLengths: rawRouteCum).arcMeters
            : 0.0
        var rbSys = hasActiveRoute
            ? SHJunction3DMath.analyzeRoundaboutSystem(
                routePts: activeRoutePts,
                routeZ: rawRouteZ,
                routeCum: rawRouteCum,
                sFork: rawSFork,
                forkAnchor: forkAnchor,
                segments: geometry.segments,
                maneuver: payload.maneuver
            )
            : nil
        let allProfiles: [SHJunction3DSegmentElevationProfile] = geometry.segments.map { seg in
            SHJunction3DSegmentElevationProfile(
                points: seg.points,
                zValues: SHJunction3DMath.resolvedZ(for: seg),
                isElevated: seg.isElevated || seg.baseTier > 0,
                isOnActiveRoute: seg.isOnActiveRoute,
                isCompetingFork: seg.isCompetingFork
            )
        }
        let pose = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: activeRoutePts,
            activeRouteZ: rawRouteZ,
            forkPoints: geometry.forkPoints,
            userLocalPoint: nil,
            overheadCandidates: allProfiles,
            cutInLocalPoint: cutInPt,
            isExplicitTurnManeuver: SHJunction3DMath.isExplicitTurnManeuver(payload.maneuver),
            roundaboutSpec: rbSys
        )
        let skyImage = SHJunction3DTextureCache.shared.skyImage(isDark: isDark) {
            makeSkyGradientImage(isDark: isDark)
        }

            var materials: [String: PreparedMaterialSpec] = [
                "context": PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA(isDark ? "#1E2F4A" : "#DCE5F0")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: true,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                ),
                "girder": PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA(isDark ? "#2E405C" : "#8FA4BC")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: true,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                ),
                "guardrail": PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA(isDark ? "#6A82A3" : "#CBD8E8")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: true,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                ),
                "shadow": PreparedMaterialSpec(
                    diffuse: .solid(PreparedRGBAColor(r: 0, g: 0, b: 0, a: isDark ? 0.36 : 0.14)),
                    lightingModel: .constant,
                    isDoubleSided: false,
                    writesToDepthBuffer: false,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: true
                ),
                "pier": PreparedMaterialSpec(
                    diffuse: .solid(hexToRGBA(isDark ? "#3E5270" : "#9BB0C6")),
                    lightingModel: .lambert,
                    isDoubleSided: false,
                    writesToDepthBuffer: true,
                    readsFromDepthBuffer: true,
                    usesAlphaBlend: false
                )
            ]
            var renderItems: [PreparedRoadRenderItem] = []

            // 0. Scan active route segments to resolve true approach/exit lane counts strictly near fork ([preRef - 55 .. sExitProbeStart + 25]),
            //    excluding short (< 6.5m) pre-fork stubs & roundabout ring links from inflating approach width (#001),
            //    and collecting downstream mainline merges (`[sExitProbeStart + 16 .. sExitProbeStart + 95]`) for smooth post-fork widening (#073).
            let preRef: Float = rbSys?.sFirstRingEntry ?? rawSFork
            let sExitProbeStart: Float = rbSys?.sLastRingExit ?? rawSFork
            var explicitApproachSegLanes: Int = 0
            var explicitExitSegLanes: Int = 0
            var inferredApproachLanes: Int = 0
            var inferredExitLanes: Int = 0
            var longExplicitApproachSegLanes: Int = 0
            var longInferredApproachLanes: Int = 0
            var fallbackMaxActiveLanes: Int = 0
            var activeHasElevated: Bool = false
            var activePostForkIsRamp: Bool = false
            var isActiveFreewayMainline: Bool = false
            var downstreamMerges: [(dAfterFork: Float, lanes: Int, hasExplicitLanes: Bool)] = []
            var appTwoWayM: Float = 0.0
            var appAlleyM: Float = 0.0
            var appOneWayM: Float = 0.0
            var exTwoWayM: Float = 0.0
            var exAlleyM: Float = 0.0
            var exOneWayM: Float = 0.0

            for seg in geometry.segments where seg.isOnActiveRoute && seg.points.count >= 2 {
                let zVals = SHJunction3DMath.resolvedZ(for: seg)
                let segLanes = resolvedSegmentLaneCount(seg)
                fallbackMaxActiveLanes = max(fallbackMaxActiveLanes, segLanes)
                if seg.isElevated || seg.baseTier > 0 || (zVals.max() ?? 0.0) >= 1.5 {
                    activeHasElevated = true
                }
                if seg.frc <= 1 && !seg.isRamp {
                    isActiveFreewayMainline = true
                }
                if hasActiveRoute, let pFirst = seg.points.first, let pLast = seg.points.last {
                    let s0 = SHJunction3DMath.projectPointOntoPolyline(pFirst, polyline: activeRoutePts, cumulativeLengths: rawRouteCum).arcMeters
                    let s1 = SHJunction3DMath.projectPointOntoPolyline(pLast, polyline: activeRoutePts, cumulativeLengths: rawRouteCum).arcMeters
                    let minS = min(s0, s1)
                    let maxS = max(s0, s1)
                    let preOverlap = max(Float(0.0), min(maxS, preRef) - max(minS, preRef - 55.0))
                    let nearExOverlap = max(Float(0.0), min(maxS, sExitProbeStart + 38.0) - max(minS, sExitProbeStart))
                    let segIsTwoWay = ((seg.onewayFlags & 3) == 3 || (seg.onewayFlags & 3) == 0) && !seg.isRamp && seg.roadForm != 1
                    let segIsSharedAlley = segIsTwoWay && seg.frc >= 7 && seg.widthDecimeters <= 1 && segLanes <= 1
                    if preOverlap > 0.2 && seg.roadForm != 1 {
                        if segIsSharedAlley { appAlleyM += preOverlap }
                        else if segIsTwoWay { appTwoWayM += preOverlap }
                        else { appOneWayM += preOverlap }
                    }
                    if nearExOverlap > 0.2 && seg.roadForm != 1 {
                        if segIsSharedAlley { exAlleyM += nearExOverlap }
                        else if segIsTwoWay { exTwoWayM += nearExOverlap }
                        else { exOneWayM += nearExOverlap }
                    }
                    if minS < preRef - 0.5 && maxS > preRef - 55.0 && seg.roadForm != 1 {
                        inferredApproachLanes = max(inferredApproachLanes, segLanes)
                        if seg.laneCount > 0 {
                            explicitApproachSegLanes = max(explicitApproachSegLanes, max(1, min(6, Int(seg.laneCount))))
                        }
                        if preOverlap >= 6.5 {
                            longInferredApproachLanes = max(longInferredApproachLanes, segLanes)
                            if seg.laneCount > 0 {
                                longExplicitApproachSegLanes = max(longExplicitApproachSegLanes, max(1, min(6, Int(seg.laneCount))))
                            }
                        }
                    }
                    if maxS > sExitProbeStart + 1.5 && minS < sExitProbeStart + 25.0 {
                        inferredExitLanes = max(inferredExitLanes, segLanes)
                        if seg.laneCount > 0 {
                            explicitExitSegLanes = max(explicitExitSegLanes, max(1, min(6, Int(seg.laneCount))))
                        }
                        if seg.isRamp {
                            activePostForkIsRamp = true
                        }
                    }
                    if minS >= sExitProbeStart + 16.0 && minS <= sExitProbeStart + 95.0 {
                        downstreamMerges.append((dAfterFork: minS - sExitProbeStart, lanes: segLanes, hasExplicitLanes: seg.laneCount > 0))
                    }
                } else if seg.isRamp {
                    activePostForkIsRamp = true
                }
            }

            let effectiveExpApp = longExplicitApproachSegLanes > 0 ? longExplicitApproachSegLanes : explicitApproachSegLanes
            let effectiveInfApp = longInferredApproachLanes > 0 ? longInferredApproachLanes : inferredApproachLanes
            let knownAppLanes = max(Int(payload.laneCount), Int(payload.physicalLaneCount))
            let approachLaneCount: Int = knownAppLanes > 0
                ? max(1, min(6, knownAppLanes))
                : (effectiveExpApp > 0
                    ? effectiveExpApp
                    : (effectiveInfApp > 0 ? effectiveInfApp : max(1, fallbackMaxActiveLanes > 0 ? fallbackMaxActiveLanes : 2)))
            let resolvedExitSegLanes = explicitExitSegLanes > 0 ? explicitExitSegLanes : inferredExitLanes
            let approachRoadWidth = Float(approachLaneCount) * SHJunction3DMath.standardLaneWidthMeters

            let filletMinRadius = max(8.5, approachRoadWidth * 0.5 + 3.5)

            // Evaluate raw fork turn angle & forward competing candidate BEFORE filleting so real Y-forks
            // use Fork-First Split (keeping approach strictly straight into sFork with an orthogonal seam).
            let rawTurnAngleDeg: Float = hasActiveRoute
                ? SHJunction3DMath.turnAngleDegreesAtFork(
                    points: activeRoutePts,
                    cumulativeLengths: rawRouteCum,
                    sFork: rawSFork
                )
                : 0.0
            let isExplicitTurn = SHJunction3DMath.isExplicitTurnManeuver(payload.maneuver)
            let isRoundaboutManeuver = (payload.maneuver == .enterRoundabout) || geometry.segments.contains {
                !$0.isOtherVerticalLayer && $0.roadForm == 1 && SHJunction3DMath.minDistanceToPolyline2D(forkAnchor, polyline: $0.points) <= 18.0
            }
            let isSharpTurn = (rawTurnAngleDeg >= 50.0) || isExplicitTurn || isRoundaboutManeuver

            var hasRawCompetingCandidate = false
            if hasActiveRoute && !isSharpTurn {
                let rawAppSample = SHJunction3DMath.samplePolyline3D(
                    points: activeRoutePts,
                    zValues: rawRouteZ,
                    cumulativeLengths: rawRouteCum,
                    atArcMeters: max(0.0, rawSFork - 4.0)
                )
                let rawAppTx = rawAppSample.tx
                let rawAppTy = rawAppSample.ty
                for seg in geometry.segments where !seg.isOnActiveRoute && seg.isCompetingFork && seg.points.count >= 2 {
                    var segPts = seg.points
                    var segZ = SHJunction3DMath.resolvedZ(for: seg)
                    if let first = segPts.first, let last = segPts.last {
                        let dFirst = hypot(first.x - forkAnchor.x, first.y - forkAnchor.y)
                        let dLast = hypot(last.x - forkAnchor.x, last.y - forkAnchor.y)
                        if dLast + 2.0 < dFirst {
                            segPts.reverse()
                            segZ.reverse()
                        }
                    }
                    let resampled = Self.resamplePolyline3D(points: segPts, zValues: segZ, maxStepMeters: 2.5)
                    let compPts = resampled.points
                    let compZ = resampled.zValues
                    var minForkVertDist: Float = .greatestFiniteMagnitude
                    var closestIdx = 0
                    var maxProjS: Float = -1e6
                    for (k, pt) in compPts.enumerated() {
                        let dFork = Float(hypot(pt.x - forkAnchor.x, pt.y - forkAnchor.y))
                        if dFork < minForkVertDist {
                            minForkVertDist = dFork
                            closestIdx = k
                        }
                        let s = SHJunction3DMath.projectPointOntoPolyline(
                            pt,
                            polyline: activeRoutePts,
                            cumulativeLengths: rawRouteCum
                        ).arcMeters
                        if s > maxProjS { maxProjS = s }
                    }
                    let compCum = SHJunction3DMath.cumulativeArcLengths(compPts)
                    let startS = closestIdx < compCum.count ? compCum[closestIdx] : 0.0
                    let probeS = min(compCum.last ?? startS, startS + 18.0)
                    let pStart = SHJunction3DMath.samplePolyline3D(points: compPts, zValues: compZ, cumulativeLengths: compCum, atArcMeters: startS)
                    let pProbe = SHJunction3DMath.samplePolyline3D(points: compPts, zValues: compZ, cumulativeLengths: compCum, atArcMeters: probeS)
                    let ddx = pProbe.x - pStart.x
                    let ddy = pProbe.y - pStart.y
                    let dLen = hypot(ddx, ddy)
                    let divAngleDeg: Float
                    if dLen > 1.0 {
                        let dot = min(1.0, max(-1.0, (ddx / dLen) * rawAppTx + (ddy / dLen) * rawAppTy))
                        divAngleDeg = acos(dot) * 180.0 / .pi
                    } else {
                        divAngleDeg = 90.0
                    }
                    if minForkVertDist <= 22.0 && maxProjS >= rawSFork + 6.0 && divAngleDeg < 55.0 {
                        hasRawCompetingCandidate = true
                        break
                    }
                }
            }

            let appIsUndivTwoWay = (rbSys == nil) && !(!isSharpTurn && hasRawCompetingCandidate) && (appTwoWayM > appOneWayM + 2.0)
            let appIsSharedAlley = (rbSys == nil) && !(!isSharpTurn && hasRawCompetingCandidate) && !appIsUndivTwoWay && (appAlleyM > appOneWayM + 2.0)
            let appTwoWaySpec: SHJunction3DMath.UndividedTwoWayLayout? = appIsUndivTwoWay
                ? SHJunction3DMath.resolveUndividedTwoWayLayout(dirLanesIn: approachLaneCount, isSharedAlley: false, allowThreeFwdTurnBays: payload.laneCount >= 3)
                : (appIsSharedAlley ? SHJunction3DMath.resolveUndividedTwoWayLayout(dirLanesIn: 1, isSharedAlley: true, allowThreeFwdTurnBays: false) : nil)
            let effectiveApproachRoadWidth: Float = appTwoWaySpec.map { Float($0.deckWidth) }
                ?? (Float(approachLaneCount) * (approachLaneCount >= 4 ? Float(3.32) : SHJunction3DMath.standardLaneWidthMeters))
            let effectiveFilletMinRadius = max(Float(8.5), effectiveApproachRoadWidth * 0.5 + 3.5)

            let buildWholeRouteFilletSplit: () -> (points: [CGPoint], zValues: [Float], cumulativeLengths: [Float], splitIndex: Int, sFork: Float) = {
                let simplifiedRoute = SHJunction3DMath.simplifyMicroZigzag(
                    points: activeRoutePts,
                    zValues: rawRouteZ
                )
                let filletedRoute = SHJunction3DMath.filletPolyline3D(
                    points: simplifiedRoute.points,
                    zValues: simplifiedRoute.zValues,
                    minRadius: filletMinRadius,
                    maxAngleStepDeg: 9.0
                )
                let filletedCum = SHJunction3DMath.cumulativeArcLengths(filletedRoute.points)
                let filletedSFork = SHJunction3DMath.projectPointOntoPolyline(
                    forkAnchor,
                    polyline: filletedRoute.points,
                    cumulativeLengths: filletedCum
                ).arcMeters
                let forkSplit = Self.buildForkSplitPolyline3D(
                    points: filletedRoute.points,
                    zValues: filletedRoute.zValues,
                    splitArcMeters: filletedSFork,
                    maxStepMeters: 2.0
                )
                let smoothedZ = SHJunction3DMath.smoothVerticalProfile(forkSplit.zValues)
                let resolvedSFork = (forkSplit.splitIndex < forkSplit.cumulativeLengths.count)
                    ? forkSplit.cumulativeLengths[forkSplit.splitIndex]
                    : filletedSFork
                return (forkSplit.points, smoothedZ, forkSplit.cumulativeLengths, forkSplit.splitIndex, resolvedSFork)
            }

            let fullPts: [CGPoint]
            var fullZ: [Float]
            let fullCum: [Float]
            let splitIdx: Int
            let sFork: Float
            var rawPostForkPts: [CGPoint]? = nil
            var rawPostForkZ: [Float]? = nil

            if !hasActiveRoute {
                fullPts = []
                fullZ = []
                fullCum = []
                splitIdx = 0
                sFork = 0.0
            } else if !isSharpTurn && hasRawCompetingCandidate {
                // Fork-First Split: split raw route at rawSFork first, fillet approach & exit independently,
                // preserving unwarped `rawPostForkPts` for C¹ Cubic Hermite lane-aligned branch launch (zero double-shift!).
                let rawSplit = Self.buildForkSplitPolyline3D(
                    points: activeRoutePts,
                    zValues: rawRouteZ,
                    splitArcMeters: rawSFork,
                    maxStepMeters: 2.0
                )
                let spIdx = rawSplit.splitIndex
                if spIdx > 0 && spIdx < (rawSplit.points.count - 1) && rawSplit.zValues.count == rawSplit.points.count {
                    let rawAppPts = Array(rawSplit.points[0...spIdx])
                    let rawAppZ = Array(rawSplit.zValues[0...spIdx])
                    let rawExPts = Array(rawSplit.points[spIdx..<rawSplit.points.count])
                    let rawExZ = Array(rawSplit.zValues[spIdx..<rawSplit.zValues.count])

                    let simApp = SHJunction3DMath.simplifyMicroZigzag(points: rawAppPts, zValues: rawAppZ)
                    let filletedApp = SHJunction3DMath.filletPolyline3D(
                        points: simApp.points,
                        zValues: simApp.zValues,
                        minRadius: filletMinRadius,
                        maxAngleStepDeg: 9.0
                    )
                    let resampledApp = Self.resamplePolyline3D(
                        points: filletedApp.points,
                        zValues: filletedApp.zValues,
                        maxStepMeters: 2.0
                    )

                    let simEx = SHJunction3DMath.simplifyMicroZigzag(points: rawExPts, zValues: rawExZ)
                    let filletedEx = SHJunction3DMath.filletPolyline3D(
                        points: simEx.points,
                        zValues: simEx.zValues,
                        minRadius: filletMinRadius,
                        maxAngleStepDeg: 9.0
                    )
                    let resampledEx = Self.resamplePolyline3D(
                        points: filletedEx.points,
                        zValues: filletedEx.zValues,
                        maxStepMeters: 2.0
                    )

                    let appPts = resampledApp.points
                    let appZ = resampledApp.zValues
                    let exPts = resampledEx.points
                    let exZ = resampledEx.zValues

                    if appPts.count >= 2 && exPts.count >= 2 {
                        rawPostForkPts = exPts
                        rawPostForkZ = SHJunction3DMath.smoothVerticalProfile(exZ)
                        let mergedPts = appPts + Array(exPts.dropFirst())
                        let mergedZ = appZ + Array(exZ.dropFirst())
                        fullPts = mergedPts
                        fullZ = SHJunction3DMath.smoothVerticalProfile(mergedZ)
                        fullCum = SHJunction3DMath.cumulativeArcLengths(fullPts)
                        splitIdx = appPts.count - 1
                        sFork = (splitIdx < fullCum.count) ? fullCum[splitIdx] : rawSFork
                    } else {
                        let built = buildWholeRouteFilletSplit()
                        fullPts = built.points
                        fullZ = built.zValues
                        fullCum = built.cumulativeLengths
                        splitIdx = built.splitIndex
                        sFork = built.sFork
                    }
                } else {
                    let built = buildWholeRouteFilletSplit()
                    fullPts = built.points
                    fullZ = built.zValues
                    fullCum = built.cumulativeLengths
                    splitIdx = built.splitIndex
                    sFork = built.sFork
                }
            } else {
                let built = buildWholeRouteFilletSplit()
                fullPts = built.points
                fullZ = built.zValues
                fullCum = built.cumulativeLengths
                splitIdx = built.splitIndex
                sFork = built.sFork
            }

            // Dynamically compute ground plane elevation beneath subterranean underpasses/tunnels so they are never clipped
            let groundY = SHJunction3DMath.groundPlaneElevation(
                activeRouteZ: fullZ.isEmpty ? rawRouteZ : fullZ,
                segmentZLists: allProfiles.map(\.zValues)
            )

            let totalRouteLen = fullCum.last ?? 0.0
            var fullNormals = fullPts.count >= 2 ? Self.computeMiteredNormals(fullPts) : []
            if splitIdx > 0 && splitIdx < fullNormals.count {
                let adx = Float(fullPts[splitIdx].x - fullPts[splitIdx - 1].x)
                let ady = Float(fullPts[splitIdx].y - fullPts[splitIdx - 1].y)
                let aLen = hypot(adx, ady)
                if aLen > 1e-4 {
                    let atx = adx / aLen
                    let aty = ady / aLen
                    fullNormals[splitIdx] = (rx: aty, ry: -atx)
                }
            }

            let mainTurnAngleDeg = rawTurnAngleDeg

            let recLaneApproach = SHJunction3DMath.recommendedLaneLateralOffset(
                laneCount: payload.laneCount,
                recommendedLaneMask: payload.recommendedLaneMask,
                roadWidth: approachRoadWidth
            )

            // 1. Pre-classify non-active segments: separate true forward Y-fork competing branches (< 55° & !isSharpTurn)
            //    from cross-streets / opposite-direction context roads (rendered flat at zOffset = 0.00).
            let appTangentSample = fullPts.count >= 2
                ? SHJunction3DMath.samplePolyline3D(
                    points: fullPts,
                    zValues: fullZ,
                    cumulativeLengths: fullCum,
                    atArcMeters: max(0.0, sFork - 4.0)
                )
                : (x: Float(0), y: Float(0), z: Float(0), tx: Float(0), ty: Float(1))
            let appTx = appTangentSample.tx
            let appTy = appTangentSample.ty

            let recAppOffsetHint = SHJunction3DMath.guidanceCenterOffset(
                laneCount: payload.laneCount,
                recommendedLaneMask: payload.recommendedLaneMask,
                roadWidth: approachRoadWidth,
                preferredSideSign: 0.0
            )

            struct RawContextSeg {
                let segIdx: Int
                var points: [CGPoint]
                var zValues: [Float]
                let width: Float
                let lanes: Int
                let explicitLanes: Int
                let frc: UInt8
                let roadForm: UInt8
                let isRamp: Bool
                let isElevated: Bool
                let isCompetingFork: Bool
                let isOtherVerticalLayer: Bool
                let isTwoWay: Bool
                let isSharedAlley: Bool
                let widthDecimeters: UInt16
                let roadName: String?
            }

            var forwardCompetingCandidates: [ForwardCompetingCandidate] = []
            var rawContextSegments: [RawContextSeg] = []
            let rawTotalRouteLen: Float = rawRouteCum.last ?? 0.0

            for (segIdx, seg) in geometry.segments.enumerated() where seg.points.count >= 2 {
                if seg.isOnActiveRoute && !(rbSys != nil && seg.roadForm == 1) { continue }
                let normDir = SHJunction3DMath.normalizeSegmentOnewayDirection(
                    points: seg.points,
                    zValues: SHJunction3DMath.resolvedZ(for: seg),
                    onewayFlags: seg.onewayFlags
                )
                var segPts = normDir.points
                var segZ = normDir.zValues
                let segLanes = resolvedSegmentLaneCount(seg)
                let segWidth = Float(segLanes) * SHJunction3DMath.standardLaneWidthMeters
                let segIsElevated = seg.isElevated || seg.baseTier > 0 || (segZ.max() ?? 0.0) >= 1.5

                if !isSharpTurn && seg.isCompetingFork && seg.roadForm != 1 && fullPts.count >= 2 && hasActiveRoute {
                    if let first = segPts.first, let last = segPts.last {
                        let dFirst = hypot(first.x - forkAnchor.x, first.y - forkAnchor.y)
                        let dLast = hypot(last.x - forkAnchor.x, last.y - forkAnchor.y)
                        if dLast + 2.0 < dFirst {
                            segPts.reverse()
                            segZ.reverse()
                        }
                    }

                    let resampled = Self.resamplePolyline3D(points: segPts, zValues: segZ, maxStepMeters: 2.5)
                    let compPts = resampled.points
                    let compZ = resampled.zValues

                    var minForkVertDist: Float = .greatestFiniteMagnitude
                    var closestIdx: Int = 0
                    var maxProjS: Float = -1e6
                    var wLatSum: Float = 0.0
                    var wSum: Float = 0.0

                    for (k, pt) in compPts.enumerated() {
                        let dFork = Float(hypot(pt.x - forkAnchor.x, pt.y - forkAnchor.y))
                        if dFork < minForkVertDist {
                            minForkVertDist = dFork
                            closestIdx = k
                        }
                        let proj = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: fullPts, cumulativeLengths: fullCum)
                        if proj.arcMeters > maxProjS { maxProjS = proj.arcMeters }
                        // Measure physical side against UNWARPED raw active route over [rawSFork + 6 .. rawSFork + 85m]
                        let rsProj = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: activeRoutePts, cumulativeLengths: rawRouteCum).arcMeters
                        if rsProj >= rawSFork + 6.0 && rsProj <= min(rawTotalRouteLen, rawSFork + 85.0) {
                            let actSample = SHJunction3DMath.samplePolyline3D(
                                points: activeRoutePts,
                                zValues: rawRouteZ,
                                cumulativeLengths: rawRouteCum,
                                atArcMeters: rsProj
                            )
                            let lat = (Float(pt.x) - actSample.x) * actSample.ty + (Float(pt.y) - actSample.y) * (-actSample.tx)
                            let w = min(Float(40.0), max(Float(1.0), rsProj - rawSFork))
                            wLatSum += lat * w
                            wSum += w
                        }
                    }

                    let compCum = SHJunction3DMath.cumulativeArcLengths(compPts)
                    let startS = closestIdx < compCum.count ? compCum[closestIdx] : 0.0
                    let probeS = min(compCum.last ?? startS, startS + 18.0)
                    let pStart = SHJunction3DMath.samplePolyline3D(points: compPts, zValues: compZ, cumulativeLengths: compCum, atArcMeters: startS)
                    let pProbe = SHJunction3DMath.samplePolyline3D(points: compPts, zValues: compZ, cumulativeLengths: compCum, atArcMeters: probeS)
                    let ddx = pProbe.x - pStart.x
                    let ddy = pProbe.y - pStart.y
                    let dLen = hypot(ddx, ddy)
                    let divAngleDeg: Float
                    if dLen > 1.0 {
                        let dot = min(1.0, max(-1.0, (ddx / dLen) * appTx + (ddy / dLen) * appTy))
                        divAngleDeg = acos(dot) * 180.0 / .pi
                    } else {
                        divAngleDeg = 90.0
                    }

                    if minForkVertDist <= 18.0 && maxProjS >= sFork + 8.0 && divAngleDeg < 50.0 {
                        var compSide: Float = 1.0
                        if wSum > 0.0 && Swift.abs(wLatSum / wSum) >= 0.35 {
                            compSide = (wLatSum / wSum) >= 0.0 ? 1.0 : -1.0
                        } else if Swift.abs(recAppOffsetHint) > 0.15 {
                            compSide = recAppOffsetHint <= 0.0 ? 1.0 : -1.0
                        }
                        let segExplicitLanes = seg.laneCount > 0 ? max(1, min(6, Int(seg.laneCount))) : 0
                        forwardCompetingCandidates.append(
                            ForwardCompetingCandidate(
                                points: compPts,
                                zValues: compZ,
                                inferredLanes: segLanes,
                                explicitLanes: segExplicitLanes,
                                sideSign: compSide,
                                minForkVertDist: minForkVertDist,
                                divergenceAngleDeg: divAngleDeg,
                                isElevated: segIsElevated,
                                roadForm: seg.roadForm,
                                roadName: seg.roadName,
                                segIdx: segIdx
                            )
                        )
                        continue
                    }
                }

                let segExplicitLanes = seg.laneCount > 0 ? max(1, min(6, Int(seg.laneCount))) : 0
                let segIsTwoWay = ((seg.onewayFlags & 3) == 3 || (seg.onewayFlags & 3) == 0) && !seg.isRamp && seg.roadForm != 1
                let segIsSharedAlley = segIsTwoWay && seg.frc >= 7 && seg.widthDecimeters <= 1 && segLanes <= 1
                rawContextSegments.append(
                    RawContextSeg(
                        segIdx: segIdx,
                        points: segPts,
                        zValues: segZ,
                        width: segWidth,
                        lanes: segLanes,
                        explicitLanes: segExplicitLanes,
                        frc: seg.frc,
                        roadForm: seg.roadForm,
                        isRamp: seg.isRamp,
                        isElevated: segIsElevated,
                        isCompetingFork: seg.isCompetingFork,
                        isOtherVerticalLayer: seg.isOtherVerticalLayer,
                        isTwoWay: segIsTwoWay,
                        isSharedAlley: segIsSharedAlley,
                        widthDecimeters: UInt16(seg.widthDecimeters),
                        roadName: seg.roadName
                    )
                )
            }

            forwardCompetingCandidates.sort { lhs, rhs in
                if Swift.abs(lhs.minForkVertDist - rhs.minForkVertDist) > 1.0 {
                    return lhs.minForkVertDist < rhs.minForkVertDist
                }
                return lhs.divergenceAngleDeg < rhs.divergenceAngleDeg
            }

            // Stitch downstream continuation links onto forward competing forks — checking BOTH secondary `fwdComp`
            // (#040 忠孝橋) AND `rawContextSegments` with actual 3D Z continuity (#018 建國南路一段)
            var consumedCtxIds: Set<Int> = []
            var consumedCompIdxs: Set<Int> = []
            let cos42: Float = cos(42.0 * .pi / 180.0)
            for fcIdx in 0..<forwardCompetingCandidates.count {
                if consumedCompIdxs.contains(fcIdx) { continue }
                var guardCount = 0
                while guardCount < 6 {
                    guardCount += 1
                    let fcPts = forwardCompetingCandidates[fcIdx].points
                    let fcZ = forwardCompetingCandidates[fcIdx].zValues
                    guard fcPts.count >= 2, fcZ.count == fcPts.count else { break }
                    let tail = fcPts[fcPts.count - 1]
                    let tailZ = fcZ[fcZ.count - 1]
                    let prev = fcPts[fcPts.count - 2]
                    let tl = Float(hypot(tail.x - prev.x, tail.y - prev.y))
                    guard tl > 1e-3 else { break }
                    let ttx = Float(tail.x - prev.x) / tl
                    let tty = Float(tail.y - prev.y) / tl
                    let curLen = SHJunction3DMath.cumulativeArcLengths(fcPts).last ?? 0.0
                    if curLen >= 135.0 { break }

                    var bestCtxSeg: RawContextSeg? = nil
                    var bestCompIdx: Int = -1
                    var bestRev = false
                    var bestDot = cos42
                    let fcIsElev = forwardCompetingCandidates[fcIdx].isElevated
                    let fcName = forwardCompetingCandidates[fcIdx].roadName

                    for fj in 0..<forwardCompetingCandidates.count {
                        if fj == fcIdx || consumedCompIdxs.contains(fj) { continue }
                        let cf = forwardCompetingCandidates[fj]
                        if cf.isElevated != fcIsElev || cf.points.count < 2 || cf.zValues.count != cf.points.count { continue }
                        let d0 = Float(hypot(cf.points[0].x - tail.x, cf.points[0].y - tail.y))
                        let d1 = Float(hypot(cf.points[cf.points.count - 1].x - tail.x, cf.points[cf.points.count - 1].y - tail.y))
                        if min(d0, d1) > 1.2 { continue }
                        let rev = d1 < d0
                        let candZ = rev ? cf.zValues[cf.zValues.count - 1] : cf.zValues[0]
                        if Swift.abs(candZ - tailZ) > 1.5 { continue }
                        let pA = rev ? cf.points[cf.points.count - 1] : cf.points[0]
                        let pB = rev ? cf.points[cf.points.count - 2] : cf.points[1]
                        let cl = Float(hypot(pB.x - pA.x, pB.y - pA.y))
                        guard cl > 1e-3 else { continue }
                        let dot = (Float(pB.x - pA.x) / cl) * ttx + (Float(pB.y - pA.y) / cl) * tty
                        if dot > bestDot {
                            bestDot = dot
                            bestCompIdx = fj
                            bestCtxSeg = nil
                            bestRev = rev
                        }
                    }

                    for cs in rawContextSegments {
                        if consumedCtxIds.contains(cs.segIdx) || cs.isElevated != fcIsElev || cs.points.count < 2 || cs.zValues.count != cs.points.count {
                            continue
                        }
                        let d0 = Float(hypot(cs.points[0].x - tail.x, cs.points[0].y - tail.y))
                        let d1 = Float(hypot(cs.points[cs.points.count - 1].x - tail.x, cs.points[cs.points.count - 1].y - tail.y))
                        if min(d0, d1) > 1.2 { continue }
                        let rev = d1 < d0
                        let candZ = rev ? cs.zValues[cs.zValues.count - 1] : cs.zValues[0]
                        if Swift.abs(candZ - tailZ) > 1.5 { continue }
                        let sameName = (fcName != nil && !fcName!.isEmpty && fcName == cs.roadName)
                        if cs.isOtherVerticalLayer && !sameName && cs.frc > 4 { continue }
                        let pA = rev ? cs.points[cs.points.count - 1] : cs.points[0]
                        let pB = rev ? cs.points[cs.points.count - 2] : cs.points[1]
                        let cl = Float(hypot(pB.x - pA.x, pB.y - pA.y))
                        guard cl > 1e-3 else { continue }
                        let dot = (Float(pB.x - pA.x) / cl) * ttx + (Float(pB.y - pA.y) / cl) * tty
                        if dot > bestDot {
                            bestDot = dot
                            bestCtxSeg = cs
                            bestCompIdx = -1
                            bestRev = rev
                        }
                    }

                    if bestCompIdx >= 0 {
                        consumedCompIdxs.insert(bestCompIdx)
                        let chosen = forwardCompetingCandidates[bestCompIdx]
                        forwardCompetingCandidates[fcIdx].inferredLanes = max(forwardCompetingCandidates[fcIdx].inferredLanes, chosen.inferredLanes)
                        forwardCompetingCandidates[fcIdx].explicitLanes = max(forwardCompetingCandidates[fcIdx].explicitLanes, chosen.explicitLanes)
                        let addPts = bestRev ? Array(chosen.points.reversed()) : chosen.points
                        let addZ = bestRev ? Array(chosen.zValues.reversed()) : chosen.zValues
                        let rsAdd = Self.resamplePolyline3D(points: addPts, zValues: addZ, maxStepMeters: 2.5)
                        if rsAdd.points.count >= 2 {
                            forwardCompetingCandidates[fcIdx].points.append(contentsOf: rsAdd.points.dropFirst())
                            forwardCompetingCandidates[fcIdx].zValues.append(contentsOf: rsAdd.zValues.dropFirst())
                        }
                    } else if let chosen = bestCtxSeg {
                        consumedCtxIds.insert(chosen.segIdx)
                        forwardCompetingCandidates[fcIdx].explicitLanes = max(forwardCompetingCandidates[fcIdx].explicitLanes, chosen.explicitLanes)
                        let addPts = bestRev ? Array(chosen.points.reversed()) : chosen.points
                        let addZ = bestRev ? Array(chosen.zValues.reversed()) : chosen.zValues
                        let rsAdd = Self.resamplePolyline3D(points: addPts, zValues: addZ, maxStepMeters: 2.5)
                        if rsAdd.points.count >= 2 {
                            forwardCompetingCandidates[fcIdx].points.append(contentsOf: rsAdd.points.dropFirst())
                            forwardCompetingCandidates[fcIdx].zValues.append(contentsOf: rsAdd.zValues.dropFirst())
                        }
                    } else {
                        break
                    }
                }
            }
            forwardCompetingCandidates = forwardCompetingCandidates.enumerated()
                .filter { !consumedCompIdxs.contains($0.offset) }
                .map { $0.element }
            let unconsumedCtx = rawContextSegments.filter { !consumedCtxIds.contains($0.segIdx) }

            let primaryCompeting = forwardCompetingCandidates.first
            let canSplitDeck = splitIdx > 0 && splitIdx < (fullPts.count - 1) && fullZ.count == fullPts.count && fullNormals.count == fullPts.count

            // 2. Resolve strict lane-conserving Y-fork layout (with explicitExitLanes for 6->3+3 etc.)
            let hasKnownLaneData = SHJunction3DMath.shouldDrawLaneDividers(payloadLaneCount: payload.laneCount)
            let rawLayout = SHJunction3DMath.resolveForkLaneLayout(
                approachLaneCount: approachLaneCount,
                recommendedLaneMask: hasKnownLaneData ? payload.recommendedLaneMask : 0,
                hasForwardCompetingFork: canSplitDeck && primaryCompeting != nil,
                competingSide: primaryCompeting?.sideSign ?? 1.0,
                competingInferredLanes: primaryCompeting?.inferredLanes ?? 1,
                activePostForkIsRamp: activePostForkIsRamp,
                explicitExitLanes: resolvedExitSegLanes
            )
            let layout: SHJunctionForkLaneLayout = {
                if let twApp = appTwoWaySpec, !(canSplitDeck && rawLayout.isSplit) {
                    return SHJunctionForkLaneLayout(
                        approachLanes: rawLayout.approachLanes,
                        exitLanes: rawLayout.exitLanes,
                        competingLanes: rawLayout.competingLanes,
                        isSplit: rawLayout.isSplit,
                        approachWidth: Float(twApp.deckWidth),
                        exitWidth: rawLayout.exitWidth,
                        competingWidth: rawLayout.competingWidth,
                        exitCenterOffset: rawLayout.exitCenterOffset,
                        competingStartOffset: rawLayout.competingStartOffset
                    )
                }
                if !rawLayout.isSplit && approachLaneCount >= 4 {
                    return SHJunctionForkLaneLayout(
                        approachLanes: rawLayout.approachLanes,
                        exitLanes: rawLayout.exitLanes,
                        competingLanes: rawLayout.competingLanes,
                        isSplit: rawLayout.isSplit,
                        approachWidth: effectiveApproachRoadWidth,
                        exitWidth: rawLayout.exitWidth,
                        competingWidth: rawLayout.competingWidth,
                        exitCenterOffset: rawLayout.exitCenterOffset,
                        competingStartOffset: rawLayout.competingStartOffset
                    )
                }
                return rawLayout
            }()

            let camXY = CGPoint(x: CGFloat(pose.eyeX), y: CGFloat(pose.eyeY))
            let corDx = Float(forkAnchor.x - camXY.x)
            let corDy = Float(forkAnchor.y - camXY.y)
            let corLen = hypot(corDx, corDy)
            let corUx: Float = corLen > 1e-3 ? corDx / corLen : 0.0
            let corUy: Float = corLen > 1e-3 ? corDy / corLen : 1.0
            let forkZ: Float = (splitIdx < fullZ.count) ? fullZ[splitIdx] : (rawRouteZ.first ?? 0.0)
            let overheadFadeMinZ: Float = max(pose.userZ, forkZ) + 2.0

            let pureAsphaltMatKey = ensurePureAsphaltMaterialKey(in: &materials, isDark: isDark)
            materials["pass1Border"] = PreparedMaterialSpec(
                diffuse: .solid(PreparedRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0)),
                lightingModel: .lambert,
                isDoubleSided: false,
                writesToDepthBuffer: true,
                readsFromDepthBuffer: true,
                usesAlphaBlend: false
            )
            let pass1BorderMatKey = "pass1Border"
            let pass1StructureZOffset: Float = isDark ? 0.090 : 0.082
            let borderW = SHJunction3DMath.borderWidthMeters

            let isTrueSplitDeck = canSplitDeck && layout.isSplit
            let trueExitLanes = (!isTrueSplitDeck && resolvedExitSegLanes > 0) ? resolvedExitSegLanes : layout.exitLanes
            let exitIsUndivTwoWay = (rbSys == nil) && !isTrueSplitDeck && (exTwoWayM > exOneWayM + 2.0)
            let exitIsSharedAlley = (rbSys == nil) && !isTrueSplitDeck && !exitIsUndivTwoWay && (exAlleyM > exOneWayM + 2.0)
            let exitTwoWaySpec: SHJunction3DMath.UndividedTwoWayLayout? = exitIsUndivTwoWay
                ? SHJunction3DMath.resolveUndividedTwoWayLayout(dirLanesIn: trueExitLanes, isSharedAlley: false, allowThreeFwdTurnBays: false)
                : (exitIsSharedAlley ? SHJunction3DMath.resolveUndividedTwoWayLayout(dirLanesIn: 1, isSharedAlley: true, allowThreeFwdTurnBays: false) : nil)
            let trueExitWidth: Float = exitTwoWaySpec.map { Float($0.deckWidth) }
                ?? (Float(trueExitLanes) * ((!isTrueSplitDeck && trueExitLanes >= 4) ? Float(3.32) : SHJunction3DMath.standardLaneWidthMeters))
            let routeElevated = activeHasElevated || (fullZ.max() ?? 0.0) >= 1.5

            // Determine whether the junction ITSELF (within ±26m of forkAnchor) is grade-separated/elevated/tunnel
            var isForkLocallyElevated = Swift.abs(forkZ) >= 1.25
            if !isForkLocallyElevated {
                for i in 0..<min(fullPts.count, min(fullCum.count, fullZ.count)) {
                    if fullCum[i] >= sFork - 26.0 && fullCum[i] <= sFork + 26.0 && Swift.abs(fullZ[i]) >= 1.35 {
                        isForkLocallyElevated = true
                        break
                    }
                }
            }
            if !isForkLocallyElevated {
                for seg in geometry.segments where seg.isOnActiveRoute && (seg.isElevated || seg.baseTier != 0 || seg.isTunnel) && seg.points.count >= 2 {
                    if SHJunction3DMath.minDistanceToPolyline2D(forkAnchor, polyline: seg.points) <= 22.0 {
                        isForkLocallyElevated = true
                        break
                    }
                }
            }

            // 2A. Topological Connected BFS across shared endpoints (up to 8 rounds)
            // Elevated / freeway mainlines require strict topological graph-vertex seeding (endpoint <= 1.35m, |Δz| < 1.8m)
            // so adjacent opposite-direction viaducts are never grabbed by midpoint projection (#033).
            let requireStrictTopologicalSeed = isForkLocallyElevated || isActiveFreewayMainline
            var activeGraphNodes: [(pt: CGPoint, z: Float)] = []
            if requireStrictTopologicalSeed {
                for seg in geometry.segments where seg.isOnActiveRoute && !seg.isOtherVerticalLayer && seg.points.count >= 2 {
                    let zs = SHJunction3DMath.resolvedZ(for: seg)
                    if let p0 = seg.points.first, let z0 = zs.first {
                        activeGraphNodes.append((pt: p0, z: z0))
                    }
                    if let p1 = seg.points.last, let z1 = zs.last {
                        activeGraphNodes.append((pt: p1, z: z1))
                    }
                }
            }
            var connectedSet: Set<Int> = []
            for cs in unconsumedCtx {
                if cs.isOtherVerticalLayer { continue }
                if rbSys != nil && cs.roadForm == 1 {
                    connectedSet.insert(cs.segIdx)
                    continue
                }
                if requireStrictTopologicalSeed {
                    let p0 = cs.points[0]
                    let p1 = cs.points[cs.points.count - 1]
                    let z0 = cs.zValues[0]
                    let z1 = cs.zValues[cs.zValues.count - 1]
                    let touchesNode = activeGraphNodes.contains { node in
                        (Float(hypot(p0.x - node.pt.x, p0.y - node.pt.y)) <= 1.35 && Swift.abs(z0 - node.z) < 1.8) ||
                        (Float(hypot(p1.x - node.pt.x, p1.y - node.pt.y)) <= 1.35 && Swift.abs(z1 - node.z) < 1.8)
                    }
                    if touchesNode {
                        connectedSet.insert(cs.segIdx)
                    }
                    continue
                }
                if SHJunction3DMath.isSegmentConnectedToJunction(
                    segmentPoints: cs.points,
                    segmentZ: cs.zValues,
                    isCompetingFork: cs.isCompetingFork,
                    forkAnchor: forkAnchor,
                    forkZ: forkZ,
                    isOtherVerticalLayer: cs.isOtherVerticalLayer
                ) {
                    connectedSet.insert(cs.segIdx)
                    continue
                }
                if hasActiveRoute {
                    let p0 = cs.points[0]
                    let p1 = cs.points[cs.points.count - 1]
                    let z0 = cs.zValues[0]
                    let z1 = cs.zValues[cs.zValues.count - 1]
                    let pr0 = SHJunction3DMath.projectPointOntoPolyline(p0, polyline: activeRoutePts, cumulativeLengths: rawRouteCum)
                    if pr0.distanceMeters <= 2.2 {
                        let rz = SHJunction3DMath.samplePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: pr0.arcMeters).z
                        if Swift.abs(rz - z0) < 1.8 { connectedSet.insert(cs.segIdx); continue }
                    }
                    let pr1 = SHJunction3DMath.projectPointOntoPolyline(p1, polyline: activeRoutePts, cumulativeLengths: rawRouteCum)
                    if pr1.distanceMeters <= 2.2 {
                        let rz = SHJunction3DMath.samplePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: pr1.arcMeters).z
                        if Swift.abs(rz - z1) < 1.8 { connectedSet.insert(cs.segIdx); continue }
                    }
                }
            }
            var bfsChanged = true
            var bfsIter = 0
            while bfsChanged && bfsIter < 8 {
                bfsIter += 1
                bfsChanged = false
                let connSegs = unconsumedCtx.filter { connectedSet.contains($0.segIdx) }
                for cs in unconsumedCtx {
                    if connectedSet.contains(cs.segIdx) || cs.frc >= 8 { continue }
                    let a0 = cs.points[0], a1 = cs.points[cs.points.count - 1]
                    let az0 = cs.zValues[0], az1 = cs.zValues[cs.zValues.count - 1]
                    for ks in connSegs where ks.isElevated == cs.isElevated {
                        let sameName = (ks.roadName != nil && !ks.roadName!.isEmpty && ks.roadName == cs.roadName)
                        if cs.isOtherVerticalLayer && !sameName && cs.frc > 4 { continue }
                        let b0 = ks.points[0], b1 = ks.points[ks.points.count - 1]
                        let bz0 = ks.zValues[0], bz1 = ks.zValues[ks.zValues.count - 1]
                        if (Float(hypot(a0.x - b0.x, a0.y - b0.y)) <= 1.0 && Swift.abs(az0 - bz0) < 1.3) ||
                           (Float(hypot(a0.x - b1.x, a0.y - b1.y)) <= 1.0 && Swift.abs(az0 - bz1) < 1.3) ||
                           (Float(hypot(a1.x - b0.x, a1.y - b0.y)) <= 1.0 && Swift.abs(az1 - bz0) < 1.3) ||
                           (Float(hypot(a1.x - b1.x, a1.y - b1.y)) <= 1.0 && Swift.abs(az1 - bz1) < 1.3) {
                            connectedSet.insert(cs.segIdx)
                            bfsChanged = true
                            break
                        }
                    }
                }
            }

            // 2B. Stitch connected segments into continuous smooth chains + 16m Hermite lane tapers + acute tip taper
            struct ChainInterval {
                let s0: Float
                let s1: Float
                let lanes: Int
                let explicitLanes: Int
                let frc: UInt8
                let roadForm: UInt8
            }
            struct StitchedChain {
                let id: Int
                var points: [CGPoint]
                var zValues: [Float]
                var cum: [Float]
                var widths: [Float]
                var maxWidth: Float
                let intervals: [ChainInterval]
                let scaleS: Float
                let isElevated: Bool
                let isAllRamp: Bool
                let minFrc: UInt8
                let isRoundabout: Bool
                let isClosedLoop: Bool
                var dominantLanes: Int
                var dominantExplicitLanes: Int
                var laneW: Float
                let isTwoWay: Bool
                var twoWaySpec: SHJunction3DMath.UndividedTwoWayLayout?
                var pinnedSide: Float
                var pinRank: Int
            }

            let connRawList = unconsumedCtx.filter { connectedSet.contains($0.segIdx) }
            let disconnRawList = unconsumedCtx.filter { !connectedSet.contains($0.segIdx) }

            func buildStitchedConnectedChains(_ sourceList: [RawContextSeg]) -> [StitchedChain] {
                var used: Set<Int> = []
                var chains: [StitchedChain] = []
                let seeds = sourceList.sorted { lhs, rhs in
                    let lhsRb = lhs.roadForm == 1 ? 0 : 1
                    let rhsRb = rhs.roadForm == 1 ? 0 : 1
                    if lhsRb != rhsRb { return lhsRb < rhsRb }
                    if lhs.frc != rhs.frc { return lhs.frc < rhs.frc }
                    return lhs.lanes > rhs.lanes
                }
                let cosMaxBendDiff: Float = cos(48.0 * .pi / 180.0)
                let cosMaxBendSame: Float = cos(68.0 * .pi / 180.0)
                let cosMaxBendRb: Float = cos(82.0 * .pi / 180.0)

                func findBestNeighbor(endPt: CGPoint, endZ: Float, dirX: Float, dirY: Float, isElev: Bool, isRbMode: Bool, isTwoWayMode: Bool, prefName: String?, prefLanes: Int) -> (seg: RawContextSeg, rev: Bool)? {
                    var best: RawContextSeg? = nil
                    var bestRev = false
                    var bestScore: Float = -1e9
                    for cand in seeds {
                        if used.contains(cand.segIdx) || cand.isElevated != isElev || (cand.roadForm == 1) != isRbMode || cand.isTwoWay != isTwoWayMode || cand.points.count < 2 || cand.zValues.count != cand.points.count { continue }
                        let p0 = cand.points[0], p1 = cand.points[cand.points.count - 1]
                        let d0 = Float(hypot(p0.x - endPt.x, p0.y - endPt.y))
                        let d1 = Float(hypot(p1.x - endPt.x, p1.y - endPt.y))
                        if min(d0, d1) > 0.9 { continue }
                        let rev = d1 < d0
                        let cz = rev ? cand.zValues[cand.zValues.count - 1] : cand.zValues[0]
                        if Swift.abs(cz - endZ) > 1.5 { continue }
                        let cA = rev ? p1 : p0
                        let cB = rev ? cand.points[cand.points.count - 2] : cand.points[1]
                        let cl = Float(hypot(cB.x - cA.x, cB.y - cA.y))
                        guard cl > 1e-3 else { continue }
                        let dot = (Float(cB.x - cA.x) / cl) * dirX + (Float(cB.y - cA.y) / cl) * dirY
                        let hasSameName = (prefName != nil && !prefName!.isEmpty && prefName == cand.roadName)
                        let minCos = isRbMode ? cosMaxBendRb : (hasSameName ? cosMaxBendSame : cosMaxBendDiff)
                        if dot < minCos { continue }
                        let sc = dot + (hasSameName ? Float(0.35) : 0.0) - Float(abs(cand.lanes - prefLanes)) * 0.08
                        if sc > bestScore { bestScore = sc; best = cand; bestRev = rev }
                    }
                    return best.map { ($0, bestRev) }
                }

                for seed in seeds {
                    if used.contains(seed.segIdx) { continue }
                    used.insert(seed.segIdx)
                    let isRbMode = seed.roadForm == 1
                    let isTwoWayMode = seed.isTwoWay && !isRbMode
                    var links: [(seg: RawContextSeg, pts: [CGPoint], zs: [Float], lanes: Int)] = [
                        (seed, seed.points, seed.zValues, seed.lanes)
                    ]

                    var guardFwd = 0
                    while guardFwd < 24 {
                        guardFwd += 1
                        let cur = links[links.count - 1]
                        guard cur.pts.count >= 2, cur.zs.count == cur.pts.count else { break }
                        let pLast = cur.pts[cur.pts.count - 1], pPrev = cur.pts[cur.pts.count - 2]
                        if isRbMode && links.count >= 3 && Float(hypot(pLast.x - links[0].pts[0].x, pLast.y - links[0].pts[0].y)) <= 0.6 {
                            break
                        }
                        let dl = Float(hypot(pLast.x - pPrev.x, pLast.y - pPrev.y))
                        guard dl > 1e-3 else { break }
                        guard let hit = findBestNeighbor(
                            endPt: pLast, endZ: cur.zs[cur.zs.count - 1],
                            dirX: Float(pLast.x - pPrev.x) / dl, dirY: Float(pLast.y - pPrev.y) / dl,
                            isElev: seed.isElevated, isRbMode: isRbMode, isTwoWayMode: isTwoWayMode, prefName: cur.seg.roadName, prefLanes: cur.lanes
                        ) else { break }
                        used.insert(hit.seg.segIdx)
                        let np = hit.rev ? Array(hit.seg.points.reversed()) : hit.seg.points
                        let nz = hit.rev ? Array(hit.seg.zValues.reversed()) : hit.seg.zValues
                        links.append((hit.seg, np, nz, hit.seg.lanes))
                    }

                    let fwdClosed = isRbMode && links.count >= 3 && Float(hypot(
                        links[links.count - 1].pts[links[links.count - 1].pts.count - 1].x - links[0].pts[0].x,
                        links[links.count - 1].pts[links[links.count - 1].pts.count - 1].y - links[0].pts[0].y
                    )) <= 0.85

                    var guardBwd = 0
                    while !fwdClosed && guardBwd < 24 {
                        guardBwd += 1
                        let cur = links[0]
                        guard cur.pts.count >= 2, cur.zs.count == cur.pts.count else { break }
                        let pFirst = cur.pts[0], pNext = cur.pts[1]
                        let dl = Float(hypot(pFirst.x - pNext.x, pFirst.y - pNext.y))
                        guard dl > 1e-3 else { break }
                        guard let hit = findBestNeighbor(
                            endPt: pFirst, endZ: cur.zs[0],
                            dirX: Float(pFirst.x - pNext.x) / dl, dirY: Float(pFirst.y - pNext.y) / dl,
                            isElev: seed.isElevated, isRbMode: isRbMode, isTwoWayMode: isTwoWayMode, prefName: cur.seg.roadName, prefLanes: cur.lanes
                        ) else { break }
                        used.insert(hit.seg.segIdx)
                        let np = hit.rev ? hit.seg.points : Array(hit.seg.points.reversed())
                        let nz = hit.rev ? hit.seg.zValues : Array(hit.seg.zValues.reversed())
                        links.insert((hit.seg, np, nz, hit.seg.lanes), at: 0)
                    }

                    let linkLens = links.map { SHJunction3DMath.cumulativeArcLengths($0.pts).last ?? 0.0 }
                    if links.count >= 3 {
                        for i in 1..<(links.count - 1) {
                            if linkLens[i] <= 28.0 && links[i].lanes < links[i - 1].lanes && links[i].lanes < links[i + 1].lanes {
                                links[i].lanes = min(links[i - 1].lanes, links[i + 1].lanes)
                            }
                        }
                    }
                    // Promote short (<= 26m) narrow terminal junction-mouth stubs so cross-streets NEVER form a narrow-to-wide vase
                    if links.count >= 2 {
                        let l0 = links[0], l1 = links[1]
                        let same01 = (l0.seg.roadName != nil && !l0.seg.roadName!.isEmpty && l0.seg.roadName == l1.seg.roadName)
                        if !l0.seg.isRamp && linkLens[0] <= 26.0 && l0.lanes < l1.lanes && (l1.lanes - l0.lanes <= 2 || same01) {
                            if Float(hypot(l0.pts[0].x - forkAnchor.x, l0.pts[0].y - forkAnchor.y)) <= 30.0 {
                                links[0].lanes = l1.lanes
                            }
                        }
                        let lastIdx = links.count - 1
                        let lkLast = links[lastIdx], lkPrev = links[lastIdx - 1]
                        let lastEnd = lkLast.pts[lkLast.pts.count - 1]
                        let sameLast = (lkLast.seg.roadName != nil && !lkLast.seg.roadName!.isEmpty && lkLast.seg.roadName == lkPrev.seg.roadName)
                        if !lkLast.seg.isRamp && linkLens[lastIdx] <= 26.0 && lkLast.lanes < lkPrev.lanes && (lkPrev.lanes - lkLast.lanes <= 2 || sameLast) {
                            if Float(hypot(lastEnd.x - forkAnchor.x, lastEnd.y - forkAnchor.y)) <= 30.0 {
                                links[lastIdx].lanes = lkPrev.lanes
                            }
                        }
                    }

                    var cPts: [CGPoint] = []
                    var cZ: [Float] = []
                    var intervals: [ChainInterval] = []
                    var accLen: Float = 0.0
                    for (idx, lk) in links.enumerated() {
                        let startS = accLen
                        let startK = idx == 0 ? 0 : 1
                        let nLk = min(lk.pts.count, lk.zs.count)
                        if startK < nLk {
                            for k in startK..<nLk {
                                if let prevPt = cPts.last {
                                    accLen += Float(hypot(lk.pts[k].x - prevPt.x, lk.pts[k].y - prevPt.y))
                                }
                                cPts.append(lk.pts[k])
                                cZ.append(lk.zs[k])
                            }
                        }
                        intervals.append(ChainInterval(s0: startS, s1: accLen, lanes: lk.lanes, explicitLanes: lk.seg.explicitLanes, frc: lk.seg.frc, roadForm: lk.seg.roadForm))
                    }
                    guard cPts.count >= 2, cPts.count == cZ.count else { continue }

                    let isClosedLoop = isRbMode && cPts.count >= 4 && Float(hypot(cPts[cPts.count - 1].x - cPts[0].x, cPts[cPts.count - 1].y - cPts[0].y)) <= 0.85
                    if isClosedLoop {
                        cPts[cPts.count - 1] = cPts[0]
                        cZ[cZ.count - 1] = cZ[0]
                    }
                    let fil = SHJunction3DMath.filletPolyline3D(
                        points: cPts,
                        zValues: cZ,
                        minRadius: isClosedLoop ? 18.0 : 6.5,
                        maxAngleStepDeg: isClosedLoop ? 4.0 : 9.0
                    )
                    let rsRaw = Self.resamplePolyline3D(points: fil.points, zValues: fil.zValues, maxStepMeters: 2.5)
                    var rsPts = rsRaw.points
                    let rsZ = rsRaw.zValues
                    // 10-pass radial-preserving periodic Laplacian smoothing for closed roundabout loops
                    if isClosedLoop && rsPts.count >= 6 {
                        let nLoop = rsPts.count - 1
                        var cx: Double = 0.0, cy: Double = 0.0
                        for i in 0..<nLoop { cx += Double(rsPts[i].x); cy += Double(rsPts[i].y) }
                        cx /= Double(nLoop); cy /= Double(nLoop)
                        var rOrig: Double = 0.0
                        for i in 0..<nLoop { rOrig += hypot(Double(rsPts[i].x) - cx, Double(rsPts[i].y) - cy) }
                        rOrig /= Double(nLoop)
                        for _ in 0..<10 {
                            var nextPts = rsPts
                            for i in 0..<nLoop {
                                let pPrev = rsPts[(i + nLoop - 1) % nLoop]
                                let pCur = rsPts[i]
                                let pNext = rsPts[(i + 1) % nLoop]
                                nextPts[i] = CGPoint(
                                    x: 0.28 * pPrev.x + 0.44 * pCur.x + 0.28 * pNext.x,
                                    y: 0.28 * pPrev.y + 0.44 * pCur.y + 0.28 * pNext.y
                                )
                            }
                            var rNew: Double = 0.0
                            for i in 0..<nLoop { rNew += hypot(Double(nextPts[i].x) - cx, Double(nextPts[i].y) - cy) }
                            rNew /= Double(nLoop)
                            if rNew > 1e-3 && rOrig > 1e-3 {
                                let ratio = rOrig / rNew
                                for i in 0..<nLoop {
                                    nextPts[i] = CGPoint(
                                        x: CGFloat(cx + (Double(nextPts[i].x) - cx) * ratio),
                                        y: CGFloat(cy + (Double(nextPts[i].y) - cy) * ratio)
                                    )
                                }
                            }
                            nextPts[nLoop] = nextPts[0]
                            rsPts = nextPts
                        }
                    }
                    let rs = (points: rsPts, zValues: rsZ)
                    let fCum = SHJunction3DMath.cumulativeArcLengths(rs.points)
                    let fTot = max(Float(1e-3), fCum.last ?? 1.0)
                    let scaleS: Float = accLen > 1e-3 ? (accLen / fTot) : 1.0
                    var laneWeightMap: [Int: Float] = [:]
                    var explicitLaneWeightMap: [Int: Float] = [:]
                    var explicitWeightTotal: Float = 0.0
                    var totalIntervalWeight: Float = 0.0
                    for iv in intervals {
                        let w = max(Float(1.0), iv.s1 - iv.s0)
                        laneWeightMap[iv.lanes, default: 0.0] += w
                        totalIntervalWeight += w
                        if iv.explicitLanes > 0 {
                            explicitLaneWeightMap[iv.explicitLanes, default: 0.0] += w
                            explicitWeightTotal += w
                        }
                    }
                    let dominantLanes = laneWeightMap.max(by: { $0.value < $1.value })?.key ?? (intervals.first?.lanes ?? 2)
                    let dominantExplicitLanes: Int = (explicitWeightTotal >= totalIntervalWeight * 0.5)
                        ? (explicitLaneWeightMap.max(by: { $0.value < $1.value })?.key ?? 0)
                        : 0

                    let isAllRampChain = links.allSatisfy { $0.seg.isRamp }
                    let minChainFrc = links.map { $0.seg.frc }.min() ?? seed.frc
                    let maxChainWidthDm = links.map { $0.seg.widthDecimeters }.max() ?? seed.widthDecimeters
                    let isChainSharedAlley = isTwoWayMode && (links.allSatisfy { $0.seg.isSharedAlley } || (minChainFrc >= 7 && maxChainWidthDm <= 1 && dominantLanes <= 1))
                    let chainTwoWaySpec: SHJunction3DMath.UndividedTwoWayLayout? = isTwoWayMode
                        ? SHJunction3DMath.resolveUndividedTwoWayLayout(dirLanesIn: dominantLanes, isSharedAlley: isChainSharedAlley, allowThreeFwdTurnBays: false)
                        : nil
                    let chainLaneW: Float = chainTwoWaySpec.map { Float($0.laneWidth) } ?? (dominantLanes >= 4 ? Float(3.28) : SHJunction3DMath.standardLaneWidthMeters)
                    let uniformW: Float = chainTwoWaySpec.map { Float($0.deckWidth) } ?? (Float(dominantLanes) * chainLaneW)
                    let widths: [Float] = isAllRampChain
                        ? fCum.map { s in
                            let rsVal = s * scaleS
                            for i in 0..<intervals.count {
                                if rsVal <= intervals[i].s1 || i == intervals.count - 1 {
                                    return Float(intervals[i].lanes) * SHJunction3DMath.standardLaneWidthMeters
                                }
                            }
                            return uniformW
                        }
                        : Array(repeating: uniformW, count: fCum.count)
                    let maxW = widths.max() ?? uniformW
                    chains.append(
                        StitchedChain(
                            id: seed.segIdx,
                            points: rs.points,
                            zValues: isClosedLoop ? rs.zValues : SHJunction3DMath.smoothVerticalProfile(rs.zValues, passes: 2),
                            cum: fCum,
                            widths: widths,
                            maxWidth: maxW,
                            intervals: intervals,
                            scaleS: scaleS,
                            isElevated: seed.isElevated,
                            isAllRamp: isAllRampChain,
                            minFrc: minChainFrc,
                            isRoundabout: isRbMode,
                            isClosedLoop: isClosedLoop,
                            dominantLanes: dominantLanes,
                            dominantExplicitLanes: dominantExplicitLanes,
                            laneW: chainLaneW,
                            isTwoWay: isTwoWayMode,
                            twoWaySpec: chainTwoWaySpec,
                            pinnedSide: 0.0,
                            pinRank: 0
                        )
                    )
                }

                // Acute merge/diverge tip taper: ONLY for genuine highway slip-ramps (isAllRamp) merging into an INTERIOR
                // station of a non-turning highway mainline (> 14m away from forkAnchor) — NEVER pinch planar cross-streets!
                let cosMerge: Float = cos(34.0 * .pi / 180.0)
                for chIdx in 0..<chains.count {
                    guard chains[chIdx].isAllRamp else { continue }
                    let tot = chains[chIdx].cum.last ?? 0.0
                    guard tot >= 10.0, chains[chIdx].points.count >= 3 else { continue }
                    for isStart in [true, false] {
                        let pts = chains[chIdx].points
                        let tip = isStart ? pts[0] : pts[pts.count - 1]
                        if Float(hypot(tip.x - forkAnchor.x, tip.y - forkAnchor.y)) <= 14.0 { continue }
                        let adj = isStart ? pts[1] : pts[pts.count - 2]
                        let dl = Float(hypot(adj.x - tip.x, adj.y - tip.y))
                        guard dl > 1e-3 else { continue }
                        let tx = Float(adj.x - tip.x) / dl
                        let ty = Float(adj.y - tip.y) / dl
                        var touchesWiderParent = false
                        for parent in chains where parent.id != chains[chIdx].id && parent.isElevated == chains[chIdx].isElevated && parent.minFrc <= 2 && parent.maxWidth > chains[chIdx].maxWidth {
                            let pTot = parent.cum.last ?? 0.0
                            let pr = SHJunction3DMath.projectPointOntoPolyline(tip, polyline: parent.points, cumulativeLengths: parent.cum)
                            if pr.arcMeters > 6.0 && pr.arcMeters < pTot - 6.0 && pr.distanceMeters <= parent.maxWidth * 0.5 + 0.8 {
                                let ps = SHJunction3DMath.samplePolyline3D(points: parent.points, zValues: parent.zValues, cumulativeLengths: parent.cum, atArcMeters: pr.arcMeters)
                                if Swift.abs(ps.tx * tx + ps.ty * ty) >= cosMerge { touchesWiderParent = true; break }
                            }
                        }
                        if !touchesWiderParent && rawTurnAngleDeg < 22.0 && (routeElevated || chains[chIdx].isElevated) && fullPts.count >= 2 {
                            let aTot = fullCum.last ?? 0.0
                            let prAct = SHJunction3DMath.projectPointOntoPolyline(tip, polyline: fullPts, cumulativeLengths: fullCum)
                            if prAct.arcMeters > 6.0 && prAct.arcMeters < aTot - 6.0 && prAct.distanceMeters <= max(layout.approachWidth, trueExitWidth) * 0.5 + 0.8 {
                                let ps = SHJunction3DMath.samplePolyline3D(points: fullPts, zValues: fullZ, cumulativeLengths: fullCum, atArcMeters: prAct.arcMeters)
                                if Swift.abs(ps.tx * tx + ps.ty * ty) >= cosMerge { touchesWiderParent = true }
                            }
                        }
                        if touchesWiderParent {
                            let taperLen = min(Float(10.0), tot * 0.45)
                            for k in 0..<chains[chIdx].points.count {
                                let d = isStart ? chains[chIdx].cum[k] : (tot - chains[chIdx].cum[k])
                                if d < taperLen {
                                    let u = min(Float(1.0), max(Float(0.0), d / taperLen))
                                    let s = u * u * (3.0 - 2.0 * u)
                                    chains[chIdx].widths[k] = 0.80 + (chains[chIdx].widths[k] - 0.80) * s
                                }
                            }
                        }
                    }
                }
                return chains
            }

            var otherLayerEndpoints: [CGPoint] = []
            for os in unconsumedCtx where os.isOtherVerticalLayer && os.points.count >= 2 {
                otherLayerEndpoints.append(os.points[0])
                otherLayerEndpoints.append(os.points[os.points.count - 1])
            }
            var stitchedChains = buildStitchedConnectedChains(connRawList).filter { ch in
                if ch.isRoundabout || ch.isClosedLoop || ch.points.count < 2 { return true }
                let chLen = ch.cum.last ?? 0.0
                if chLen >= 22.0 || otherLayerEndpoints.isEmpty { return true }
                let p0 = ch.points[0]
                let p1 = ch.points[ch.points.count - 1]
                let touchesExcludedLayer = otherLayerEndpoints.contains { ep in
                    Float(hypot(p0.x - ep.x, p0.y - ep.y)) <= 1.25 || Float(hypot(p1.x - ep.x, p1.y - ep.y)) <= 1.25
                }
                return !touchesExcludedLayer
            }

            // Align collinear cross-intersection chain pairs (< 20° across forkAnchor) to the same maximum width
            let cosCrossAlign: Float = cos(20.0 * .pi / 180.0)
            for i in 0..<stitchedChains.count {
                let a = stitchedChains[i]
                if a.isElevated || a.isRoundabout || a.isAllRamp || a.points.count < 2 { continue }
                let da0 = Float(hypot(a.points[0].x - forkAnchor.x, a.points[0].y - forkAnchor.y))
                let da1 = Float(hypot(a.points[a.points.count - 1].x - forkAnchor.x, a.points[a.points.count - 1].y - forkAnchor.y))
                if min(da0, da1) > 24.0 { continue }
                let aAtStart = da0 <= da1
                let aP0 = aAtStart ? a.points[0] : a.points[a.points.count - 1]
                let aP1 = aAtStart ? a.points[min(a.points.count - 1, 3)] : a.points[max(0, a.points.count - 4)]
                let al = Float(hypot(aP1.x - aP0.x, aP1.y - aP0.y))
                if al < 0.5 { continue }
                let atx = Float(aP1.x - aP0.x) / al
                let aty = Float(aP1.y - aP0.y) / al

                for k in (i + 1)..<stitchedChains.count {
                    let b = stitchedChains[k]
                    if b.isElevated || b.isRoundabout || b.isAllRamp || b.points.count < 2 { continue }
                    let db0 = Float(hypot(b.points[0].x - forkAnchor.x, b.points[0].y - forkAnchor.y))
                    let db1 = Float(hypot(b.points[b.points.count - 1].x - forkAnchor.x, b.points[b.points.count - 1].y - forkAnchor.y))
                    if min(db0, db1) > 24.0 { continue }
                    let bAtStart = db0 <= db1
                    let bP0 = bAtStart ? b.points[0] : b.points[b.points.count - 1]
                    let bP1 = bAtStart ? b.points[min(b.points.count - 1, 3)] : b.points[max(0, b.points.count - 4)]
                    let bl = Float(hypot(bP1.x - bP0.x, bP1.y - bP0.y))
                    if bl < 0.5 { continue }
                    let btx = Float(bP1.x - bP0.x) / bl
                    let bty = Float(bP1.y - bP0.y) / bl
                    if (atx * btx + aty * bty) <= -cosCrossAlign && a.isTwoWay == b.isTwoWay {
                        let perp = Swift.abs(Float(bP0.x - aP0.x) * aty - Float(bP0.y - aP0.y) * atx)
                        if perp <= 6.5 && abs(a.dominantLanes - b.dominantLanes) <= 2 {
                            let sharedLanes = max(a.dominantLanes, b.dominantLanes)
                            if a.isTwoWay, let aTw = a.twoWaySpec, let bTw = b.twoWaySpec {
                                let sp = SHJunction3DMath.resolveUndividedTwoWayLayout(
                                    dirLanesIn: sharedLanes,
                                    isSharedAlley: !aTw.isDividedCenter && !bTw.isDividedCenter,
                                    allowThreeFwdTurnBays: false
                                )
                                let spW = Float(sp.deckWidth)
                                stitchedChains[i].dominantLanes = sharedLanes
                                stitchedChains[k].dominantLanes = sharedLanes
                                stitchedChains[i].twoWaySpec = sp
                                stitchedChains[k].twoWaySpec = sp
                                stitchedChains[i].laneW = Float(sp.laneWidth)
                                stitchedChains[k].laneW = Float(sp.laneWidth)
                                stitchedChains[i].maxWidth = spW
                                stitchedChains[k].maxWidth = spW
                                stitchedChains[i].widths = Array(repeating: spW, count: stitchedChains[i].widths.count)
                                stitchedChains[k].widths = Array(repeating: spW, count: stitchedChains[k].widths.count)
                            } else {
                                let lw: Float = sharedLanes >= 4 ? 3.28 : SHJunction3DMath.standardLaneWidthMeters
                                let sharedW = Float(sharedLanes) * lw
                                stitchedChains[i].dominantLanes = sharedLanes
                                stitchedChains[k].dominantLanes = sharedLanes
                                stitchedChains[i].laneW = lw
                                stitchedChains[k].laneW = lw
                                stitchedChains[i].maxWidth = sharedW
                                stitchedChains[k].maxWidth = sharedW
                                stitchedChains[i].widths = Array(repeating: sharedW, count: stitchedChains[i].widths.count)
                                stitchedChains[k].widths = Array(repeating: sharedW, count: stitchedChains[k].widths.count)
                            }
                        }
                    }
                }
            }

            // 2C. Pre-compute C¹ Hermite-aligned Active Route & Competing Fork decks FIRST
            var splitAppPts: [CGPoint] = []
            var splitAppZ: [Float] = []
            var splitAppNorms: [(rx: Float, ry: Float)] = []
            var splitExPts: [CGPoint] = []
            var splitExZ: [Float] = []
            var splitExWArr: [Float] = []
            var splitExNorms: [(rx: Float, ry: Float)] = []
            var splitExMaxLanes: Int = layout.exitLanes
            var splitExMaxHasExplicitLanes: Bool = false
            var renderRoutePts = fullPts
            var renderRouteZ = fullZ
            var renderRouteCum = fullCum
            var renderSFork = sFork

            if isTrueSplitDeck {
                splitAppPts = Array(fullPts[0...splitIdx])
                splitAppZ = Array(fullZ[0...splitIdx])
                splitAppNorms = Array(fullNormals[0...splitIdx])
                let fPos = splitAppPts[splitAppPts.count - 1]
                let fZ = splitAppZ[splitAppZ.count - 1]
                let rF = splitAppNorms[splitAppNorms.count - 1]
                let exitSideSign: Float = primaryCompeting.map { -$0.sideSign } ?? (layout.exitCenterOffset >= 0.0 ? 1.0 : -1.0)
                let baseExPts = rawPostForkPts ?? Array(fullPts[splitIdx..<fullPts.count])
                let baseExZ = rawPostForkZ ?? Array(fullZ[splitIdx..<fullZ.count])
                let hermEx = SHJunction3DMath.buildHermiteAlignedBranch(
                    basePoints: baseExPts,
                    baseZ: baseExZ,
                    forkPos: fPos,
                    forkZ: fZ,
                    rFork: rF,
                    startLat: layout.exitCenterOffset,
                    sideSign: exitSideSign,
                    blendCap: 28.0,
                    skipResidual: false
                )
                splitExPts = hermEx.points
                splitExZ = hermEx.zValues
                splitExNorms = Self.computeMiteredNormals(splitExPts)
                if !splitExNorms.isEmpty { splitExNorms[0] = rF }

                let exCumTmp = SHJunction3DMath.cumulativeArcLengths(splitExPts)
                var dsTargetW = layout.exitWidth
                var dsMergeD: Float = .infinity
                for dm in downstreamMerges {
                    if dm.lanes > layout.exitLanes && dm.dAfterFork < dsMergeD {
                        dsMergeD = dm.dAfterFork
                        dsTargetW = Float(dm.lanes) * SHJunction3DMath.standardLaneWidthMeters
                        splitExMaxLanes = max(splitExMaxLanes, dm.lanes)
                        if dm.hasExplicitLanes {
                            splitExMaxHasExplicitLanes = true
                        }
                    }
                }
                splitExWArr = exCumTmp.map { d in
                    if !dsMergeD.isFinite || dsTargetW <= layout.exitWidth + 0.05 { return layout.exitWidth }
                    if d <= dsMergeD - 8.0 { return layout.exitWidth }
                    if d >= dsMergeD + 8.0 { return dsTargetW }
                    let u = min(Float(1.0), max(Float(0.0), (d - (dsMergeD - 8.0)) / 16.0))
                    return layout.exitWidth + (dsTargetW - layout.exitWidth) * (u * u * (3.0 - 2.0 * u))
                }

                renderRoutePts = splitAppPts + Array(splitExPts.dropFirst())
                renderRouteZ = splitAppZ + Array(splitExZ.dropFirst())
                renderRouteCum = SHJunction3DMath.cumulativeArcLengths(renderRoutePts)
                renderSFork = (splitAppPts.count - 1 < renderRouteCum.count) ? renderRouteCum[splitAppPts.count - 1] : sFork
            }

            struct BuiltCompetingDeck {
                let id: String
                let points: [CGPoint]
                let zValues: [Float]
                let widths: [Float]
                let nominalWidth: Float
                let normals: [(rx: Float, ry: Float)]
                let compSide: Float
                let compLanes: Int
                let isExp: Bool
                let cand: ForwardCompetingCandidate
            }
            var primaryCompetingBuilt: BuiltCompetingDeck? = nil
            var builtCompList: [BuiltCompetingDeck] = []
            var renderedCompetingSides: Set<Int> = []
            for (idx, cand) in forwardCompetingCandidates.enumerated() {
                let sideKey = cand.sideSign >= 0.0 ? 1 : -1
                if !canSplitDeck || renderedCompetingSides.contains(sideKey) { continue }
                renderedCompetingSides.insert(sideKey)
                let isPrimary = (idx == 0)
                let compLanes = isPrimary ? layout.competingLanes : cand.inferredLanes
                let isOneLaneExp = isPrimary ? (layout.approachLanes == 1) : true
                let compStartLat: Float = (isPrimary && layout.isSplit)
                    ? layout.competingStartOffset
                    : cand.sideSign * (layout.approachWidth * 0.5 - 0.15)
                let fPos = fullPts[splitIdx]
                let fZ = fullZ[splitIdx]
                let rF = fullNormals[splitIdx]
                let actExP = isTrueSplitDeck ? splitExPts : Array(fullPts[splitIdx..<fullPts.count])
                let actExZ = isTrueSplitDeck ? splitExZ : Array(fullZ[splitIdx..<fullZ.count])
                let actExW: [Float]? = isTrueSplitDeck ? splitExWArr : nil
                guard let built = Self.buildSeamlessCompetingFork(
                    rawPoints: cand.points,
                    rawZ: cand.zValues,
                    activeExitPts: actExP,
                    activeExitZ: actExZ,
                    activeExitWidths: actExW,
                    forkPos: fPos,
                    forkZ: fZ,
                    rFork: rF,
                    rawRoutePts: activeRoutePts,
                    rawRouteCum: rawRouteCum,
                    rawSFork: rawSFork,
                    compSide: cand.sideSign,
                    compLanes: compLanes,
                    exitLanes: layout.exitLanes,
                    compStartLat: compStartLat,
                    exitWidth: layout.exitWidth,
                    isOneLaneExpansion: isOneLaneExp,
                    isRoundaboutBranch: cand.roadForm == 1
                ) else { continue }
                var cNorms = Self.computeMiteredNormals(built.points)
                if !cNorms.isEmpty { cNorms[0] = rF }
                let entry = BuiltCompetingDeck(
                    id: "comp_\(idx)",
                    points: built.points,
                    zValues: built.zValues,
                    widths: built.widths,
                    nominalWidth: built.nominalWidth,
                    normals: cNorms,
                    compSide: cand.sideSign,
                    compLanes: compLanes,
                    isExp: isOneLaneExp,
                    cand: cand
                )
                builtCompList.append(entry)
                if isPrimary { primaryCompetingBuilt = entry }
            }

            // Active continuous width helper
            let renderTotalLen = renderRouteCum.last ?? totalRouteLen
            let isTurnShrink = (rawTurnAngleDeg >= 35.0 || isExplicitTurn) && (layout.approachWidth > trueExitWidth + 0.1)
            let transLo = max(Float(0.0), isTurnShrink ? (renderSFork - 1.5) : (renderSFork - 9.0))
            let transHi = min(renderTotalLen, isTurnShrink ? (renderSFork + 11.0) : (renderSFork + 9.0))
            func contWidthAtArc(_ s: Float) -> Float {
                if Swift.abs(trueExitWidth - layout.approachWidth) < 0.05 { return layout.approachWidth }
                if s <= transLo { return layout.approachWidth }
                if s >= transHi { return trueExitWidth }
                let u = min(Float(1.0), max(Float(0.0), (s - transLo) / max(Float(1.0), transHi - transLo)))
                return layout.approachWidth + (trueExitWidth - layout.approachWidth) * (u * u * (3.0 - 2.0 * u))
            }
            let renderActiveWidths: [Float] = isTrueSplitDeck
                ? (Array(repeating: layout.approachWidth, count: splitAppPts.count) + Array(splitExWArr.dropFirst()))
                : renderRouteCum.map { contWidthAtArc($0) }

            func interpArray(_ vals: [Float], cum: [Float], atArc s: Float, fallback: Float) -> Float {
                guard vals.count == cum.count, cum.count >= 2 else { return fallback }
                for i in 0..<(cum.count - 1) {
                    if s <= cum[i + 1] || i == cum.count - 2 {
                        let sp = cum[i + 1] - cum[i]
                        let t: Float = sp > 1e-4 ? min(1.0, max(0.0, (s - cum[i]) / sp)) : 0.0
                        return vals[i] + (vals[i + 1] - vals[i]) * t
                    }
                }
                return vals.last ?? fallback
            }

            // Module 4C: Divided Dual-Carriageway Anti-Fusion & Divided U-Turn Median Split (runs BEFORE collar extensions & solidPlaza)
            var uTurnAppLeg: (pts: [CGPoint], zs: [Float], cum: [Float], normals: [(rx: Float, ry: Float)])? = nil
            var uTurnOppLeg: (pts: [CGPoint], zs: [Float], cum: [Float], normals: [(rx: Float, ry: Float)], shiftM: Float, sideSign: Float)? = nil
            if hasActiveRoute && rbSys == nil && !isTrueSplitDeck && appTwoWaySpec == nil && (approachLaneCount >= 2 || trueExitLanes >= 2) && rawTotalRouteLen > rawSFork + 6.0 {
                let uAppRef = SHJunction3DMath.samplePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: max(0.0, rawSFork - 14.0))
                let uForkRef = SHJunction3DMath.samplePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: rawSFork)
                let uNax = uAppRef.ty
                let uNay = -uAppRef.tx
                var sOppUt: Float? = nil
                var oppSignedLat: Float = 0.0
                var sp = rawSFork + 3.0
                let spMax = min(rawTotalRouteLen, rawSFork + 24.0)
                while sp <= spMax {
                    let sm = SHJunction3DMath.samplePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: sp)
                    let dot = uAppRef.tx * sm.tx + uAppRef.ty * sm.ty
                    let dx = sm.x - uForkRef.x
                    let dy = sm.y - uForkRef.y
                    let along = dx * uAppRef.tx + dy * uAppRef.ty
                    let sLat = dx * uNax + dy * uNay
                    if dot <= -0.90 && Swift.abs(sLat) >= 3.5 && Swift.abs(sLat) <= 26.0 && along <= 12.0 {
                        sOppUt = sp
                        oppSignedLat = sLat
                        break
                    }
                    sp += 1.5
                }
                if let oppS = sOppUt {
                    let rawA = Self.slicePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, startS: 0.0, endS: rawSFork)
                    let rawO = Self.slicePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, startS: oppS, endS: rawTotalRouteLen)
                    if rawA.points.count >= 2 && rawO.points.count >= 2 {
                        let aCumU = SHJunction3DMath.cumulativeArcLengths(rawA.points)
                        var oBasePts = rawO.points
                        var oBaseZ = rawO.zValues
                        var oCumU = SHJunction3DMath.cumulativeArcLengths(oBasePts)
                        let oCurLen = oCumU.last ?? 0.0
                        if oCurLen < 52.0 && oBasePts.count >= 2 {
                            let pLast = oBasePts[oBasePts.count - 1]
                            let pPrev = oBasePts[oBasePts.count - 2]
                            let dl = Float(hypot(pLast.x - pPrev.x, pLast.y - pPrev.y))
                            let tx = dl > 0.2 ? Float(pLast.x - pPrev.x) / dl : -uAppRef.tx
                            let ty = dl > 0.2 ? Float(pLast.y - pPrev.y) / dl : -uAppRef.ty
                            let addM = 54.0 - oCurLen
                            let extEnd = CGPoint(x: pLast.x + CGFloat(tx * addM), y: pLast.y + CGFloat(ty * addM))
                            let lastZ = oBaseZ.last ?? forkZ
                            let extRes = Self.resamplePolyline3D(points: [pLast, extEnd], zValues: [lastZ, lastZ], maxStepMeters: 2.5)
                            oBasePts.append(contentsOf: extRes.points.dropFirst())
                            oBaseZ.append(contentsOf: extRes.zValues.dropFirst())
                            oCumU = SHJunction3DMath.cumulativeArcLengths(oBasePts)
                        }
                        let pAm = SHJunction3DMath.samplePolyline3D(points: rawA.points, zValues: rawA.zValues, cumulativeLengths: aCumU, atArcMeters: max(0.0, (aCumU.last ?? 0.0) - 16.0))
                        let pOm = SHJunction3DMath.samplePolyline3D(points: oBasePts, zValues: oBaseZ, cumulativeLengths: oCumU, atArcMeters: min(oCumU.last ?? 0.0, 16.0))
                        let curSep = Swift.abs((pOm.x - pAm.x) * uNax + (pOm.y - pAm.y) * uNay)
                        let reqSep = layout.approachWidth * 0.5 + trueExitWidth * 0.5 + 1.70
                        let sideSign: Float = oppSignedLat >= 0.0 ? 1.0 : -1.0
                        let uShift: Float = curSep < reqSep ? min(Float(13.5), max(Float(0.0), reqSep - curSep)) : 0.0
                        let unshiftedHead = rawO.points[0]
                        let unshiftedTail = rawO.points[rawO.points.count - 1]
                        let oPts: [CGPoint] = uShift > 0.05
                            ? oBasePts.map { CGPoint(x: $0.x + CGFloat(uNax * sideSign * uShift), y: $0.y + CGFloat(uNay * sideSign * uShift)) }
                            : oBasePts
                        uTurnAppLeg = (pts: rawA.points, zs: SHJunction3DMath.smoothVerticalProfile(rawA.zValues), cum: aCumU, normals: Self.computeMiteredNormals(rawA.points))
                        uTurnOppLeg = (pts: oPts, zs: SHJunction3DMath.smoothVerticalProfile(oBaseZ), cum: SHJunction3DMath.cumulativeArcLengths(oPts), normals: Self.computeMiteredNormals(oPts), shiftM: uShift, sideSign: sideSign)
                        let appTip = rawA.points[rawA.points.count - 1]
                        for chIdx in 0..<stitchedChains.count {
                            if stitchedChains[chIdx].isElevated != routeElevated || stitchedChains[chIdx].isRoundabout || stitchedChains[chIdx].isClosedLoop || stitchedChains[chIdx].points.count < 2 { continue }
                            let c0 = stitchedChains[chIdx].points[0]
                            let c1 = stitchedChains[chIdx].points[stitchedChains[chIdx].points.count - 1]
                            let cl = max(Float(1e-3), Float(hypot(c1.x - c0.x, c1.y - c0.y)))
                            if Swift.abs((Float(c1.x - c0.x) / cl) * uAppRef.tx + (Float(c1.y - c0.y) / cl) * uAppRef.ty) < 0.88 { continue }
                            let d0Head = Float(hypot(c0.x - unshiftedHead.x, c0.y - unshiftedHead.y))
                            let d1Head = Float(hypot(c1.x - unshiftedHead.x, c1.y - unshiftedHead.y))
                            let d0 = min(d0Head, Float(hypot(c0.x - unshiftedTail.x, c0.y - unshiftedTail.y)))
                            let d1 = min(d1Head, Float(hypot(c1.x - unshiftedTail.x, c1.y - unshiftedTail.y)))
                            if min(d0, d1) <= 2.8 {
                                if uShift > 0.05 {
                                    stitchedChains[chIdx].points = stitchedChains[chIdx].points.map {
                                        CGPoint(x: $0.x + CGFloat(uNax * sideSign * uShift), y: $0.y + CGFloat(uNay * sideSign * uShift))
                                    }
                                }
                                if d1Head <= 2.8 && oPts.count >= 2 && !oBaseZ.isEmpty {
                                    stitchedChains[chIdx].points.append(CGPoint(x: oPts[0].x - CGFloat(uAppRef.tx * 1.6), y: oPts[0].y - CGFloat(uAppRef.ty * 1.6)))
                                    stitchedChains[chIdx].zValues.append(oBaseZ[0])
                                    stitchedChains[chIdx].widths.append(trueExitWidth)
                                } else if d0Head <= 2.8 && oPts.count >= 2 && !oBaseZ.isEmpty {
                                    stitchedChains[chIdx].points.insert(CGPoint(x: oPts[0].x - CGFloat(uAppRef.tx * 1.6), y: oPts[0].y - CGFloat(uAppRef.ty * 1.6)), at: 0)
                                    stitchedChains[chIdx].zValues.insert(oBaseZ[0], at: 0)
                                    stitchedChains[chIdx].widths.insert(trueExitWidth, at: 0)
                                }
                                stitchedChains[chIdx].cum = SHJunction3DMath.cumulativeArcLengths(stitchedChains[chIdx].points)
                                stitchedChains[chIdx].dominantLanes = trueExitLanes
                                stitchedChains[chIdx].laneW = trueExitWidth / Float(max(1, trueExitLanes))
                                stitchedChains[chIdx].maxWidth = trueExitWidth
                                stitchedChains[chIdx].widths = Array(repeating: trueExitWidth, count: stitchedChains[chIdx].points.count)
                                stitchedChains[chIdx].pinnedSide = sideSign
                                stitchedChains[chIdx].pinRank = 3
                                continue
                            }
                            if min(Float(hypot(c0.x - appTip.x, c0.y - appTip.y)), Float(hypot(c1.x - appTip.x, c1.y - appTip.y))) <= 2.5 {
                                stitchedChains[chIdx].dominantLanes = layout.approachLanes
                                stitchedChains[chIdx].laneW = layout.approachWidth / Float(max(1, layout.approachLanes))
                                stitchedChains[chIdx].maxWidth = layout.approachWidth
                                stitchedChains[chIdx].widths = Array(repeating: layout.approachWidth, count: stitchedChains[chIdx].points.count)
                                stitchedChains[chIdx].pinnedSide = -sideSign
                                stitchedChains[chIdx].pinRank = 3
                            }
                        }
                    }
                }
            }

            // De-overlap parallel divided carriageways (anti-fusion: minGap = 2.55m for opposing meanDot < 0, pinRank 3 > 2 > 1 > 0)
            do {
                let cosPar: Float = cos(24.0 * .pi / 180.0)
                struct ActiveRefLeg {
                    let pts: [CGPoint]
                    let zs: [Float]
                    let cum: [Float]
                    let halfW: Float
                }
                var activeRefLegs: [ActiveRefLeg] = []
                if let uA = uTurnAppLeg, let uO = uTurnOppLeg {
                    activeRefLegs.append(ActiveRefLeg(pts: uA.pts, zs: uA.zs, cum: uA.cum, halfW: layout.approachWidth * 0.5))
                    activeRefLegs.append(ActiveRefLeg(pts: uO.pts, zs: uO.zs, cum: uO.cum, halfW: trueExitWidth * 0.5))
                } else if isTrueSplitDeck {
                    activeRefLegs.append(ActiveRefLeg(pts: splitAppPts, zs: splitAppZ, cum: SHJunction3DMath.cumulativeArcLengths(splitAppPts), halfW: layout.approachWidth * 0.5))
                    activeRefLegs.append(ActiveRefLeg(pts: splitExPts, zs: splitExZ, cum: SHJunction3DMath.cumulativeArcLengths(splitExPts), halfW: layout.exitWidth * 0.5))
                } else if rawTurnAngleDeg < 25.0 && renderRoutePts.count >= 2 {
                    activeRefLegs.append(ActiveRefLeg(pts: renderRoutePts, zs: renderRouteZ, cum: renderRouteCum, halfW: max(layout.approachWidth, trueExitWidth) * 0.5))
                } else if hasActiveRoute {
                    let preSl = Self.slicePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, startS: 0.0, endS: rawSFork)
                    if preSl.points.count >= 2 {
                        activeRefLegs.append(ActiveRefLeg(pts: preSl.points, zs: preSl.zValues, cum: SHJunction3DMath.cumulativeArcLengths(preSl.points), halfW: layout.approachWidth * 0.5))
                    }
                    let postSl = Self.slicePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, startS: rawSFork, endS: rawTotalRouteLen)
                    if postSl.points.count >= 2 {
                        activeRefLegs.append(ActiveRefLeg(pts: postSl.points, zs: postSl.zValues, cum: SHJunction3DMath.cumulativeArcLengths(postSl.points), halfW: trueExitWidth * 0.5))
                    }
                }
                for bc in builtCompList where bc.points.count >= 2 {
                    activeRefLegs.append(ActiveRefLeg(pts: bc.points, zs: bc.zValues, cum: SHJunction3DMath.cumulativeArcLengths(bc.points), halfW: bc.nominalWidth * 0.5))
                }

                // Lock collinear mainline continuations & topologically-joined merging ramps at forkAnchor (pinRank = 3)
                if hasActiveRoute && rbSys == nil && !(uTurnAppLeg != nil && uTurnOppLeg != nil) && rawTotalRouteLen > 4.0 {
                    let rawForkSample = SHJunction3DMath.samplePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: rawSFork)
                    let rawAppSample = SHJunction3DMath.samplePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: max(0.0, rawSFork - 6.0))
                    let rawExSample = SHJunction3DMath.samplePolyline3D(points: activeRoutePts, zValues: rawRouteZ, cumulativeLengths: rawRouteCum, atArcMeters: min(rawTotalRouteLen, rawSFork + 10.0))
                    let cosCol: Float = cos(22.0 * .pi / 180.0)
                    for chIdx in 0..<stitchedChains.count {
                        if stitchedChains[chIdx].isRoundabout || stitchedChains[chIdx].isClosedLoop || stitchedChains[chIdx].pinnedSide != 0.0 || stitchedChains[chIdx].points.count < 2 || stitchedChains[chIdx].zValues.count != stitchedChains[chIdx].points.count { continue }
                        let p0 = stitchedChains[chIdx].points[0]
                        let p1 = stitchedChains[chIdx].points[stitchedChains[chIdx].points.count - 1]
                        let d0 = Float(hypot(p0.x - CGFloat(rawForkSample.x), p0.y - CGFloat(rawForkSample.y)))
                        let d1 = Float(hypot(p1.x - CGFloat(rawForkSample.x), p1.y - CGFloat(rawForkSample.y)))
                        if min(d0, d1) > 2.4 { continue }
                        let atEnd = d1 <= d0
                        let zTip = atEnd ? stitchedChains[chIdx].zValues[stitchedChains[chIdx].zValues.count - 1] : stitchedChains[chIdx].zValues[0]
                        if Swift.abs(zTip - forkZ) > 1.5 { continue }
                        let qNear = atEnd ? p1 : p0
                        let qAdj = atEnd ? stitchedChains[chIdx].points[max(0, stitchedChains[chIdx].points.count - 3)] : stitchedChains[chIdx].points[min(stitchedChains[chIdx].points.count - 1, 2)]
                        let ql = Float(hypot(qNear.x - qAdj.x, qNear.y - qAdj.y))
                        if ql < 0.4 { continue }
                        let inTx = Float(qNear.x - qAdj.x) / ql
                        let inTy = Float(qNear.y - qAdj.y) / ql
                        let flowTx = atEnd ? inTx : -inTx
                        let flowTy = atEnd ? inTy : -inTy

                        if !stitchedChains[chIdx].isAllRamp && rawTurnAngleDeg >= 24.0 && (flowTx * rawExSample.tx + flowTy * rawExSample.ty) >= cosCol && stitchedChains[chIdx].isTwoWay == (exitTwoWaySpec != nil) {
                            stitchedChains[chIdx].pinnedSide = 99.0
                            stitchedChains[chIdx].pinRank = 3
                            if let twEx = exitTwoWaySpec {
                                stitchedChains[chIdx].twoWaySpec = twEx
                                stitchedChains[chIdx].dominantLanes = twEx.fwdLanes
                                stitchedChains[chIdx].laneW = Float(twEx.laneWidth)
                            } else {
                                stitchedChains[chIdx].dominantLanes = trueExitLanes
                                stitchedChains[chIdx].laneW = trueExitWidth / Float(max(1, trueExitLanes))
                            }
                            stitchedChains[chIdx].maxWidth = trueExitWidth
                            stitchedChains[chIdx].widths = Array(repeating: trueExitWidth, count: stitchedChains[chIdx].points.count)
                        } else if !stitchedChains[chIdx].isAllRamp && rawTurnAngleDeg >= 24.0 && (flowTx * rawAppSample.tx + flowTy * rawAppSample.ty) >= cosCol && stitchedChains[chIdx].isTwoWay == (appTwoWaySpec != nil) {
                            stitchedChains[chIdx].pinnedSide = 99.0
                            stitchedChains[chIdx].pinRank = 3
                            if let twApp = appTwoWaySpec {
                                stitchedChains[chIdx].twoWaySpec = twApp
                                stitchedChains[chIdx].dominantLanes = twApp.fwdLanes
                                stitchedChains[chIdx].laneW = Float(twApp.laneWidth)
                            } else {
                                stitchedChains[chIdx].dominantLanes = layout.approachLanes
                                stitchedChains[chIdx].laneW = layout.approachWidth / Float(max(1, layout.approachLanes))
                            }
                            stitchedChains[chIdx].maxWidth = layout.approachWidth
                            stitchedChains[chIdx].widths = Array(repeating: layout.approachWidth, count: stitchedChains[chIdx].points.count)
                        } else if (flowTx * rawAppSample.tx + flowTy * rawAppSample.ty) >= 0.70 || (flowTx * rawExSample.tx + flowTy * rawExSample.ty) >= 0.70 {
                            stitchedChains[chIdx].pinnedSide = 99.0
                            stitchedChains[chIdx].pinRank = 3
                        }
                    }
                }

                func compactChainIfTight(_ idx: Int, dSep: Float) {
                    if stitchedChains[idx].isTwoWay || stitchedChains[idx].isAllRamp || stitchedChains[idx].isRoundabout || stitchedChains[idx].pinnedSide == 99.0 { return }
                    if dSep < 6.5 && stitchedChains[idx].minFrc >= 3 && stitchedChains[idx].dominantLanes > 3 {
                        stitchedChains[idx].dominantLanes = 3
                    }
                    let newLW: Float = stitchedChains[idx].dominantLanes >= 3 ? 3.02 : 3.15
                    if newLW < stitchedChains[idx].laneW - 0.01 {
                        stitchedChains[idx].laneW = newLW
                        let nw = Float(stitchedChains[idx].dominantLanes) * newLW
                        stitchedChains[idx].maxWidth = nw
                        stitchedChains[idx].widths = Array(repeating: nw, count: stitchedChains[idx].points.count)
                    }
                }

                func measureParallelPair(
                    ptsA: [CGPoint], zsA: [Float], cumA: [Float],
                    ptsB: [CGPoint], zsB: [Float], cumB: [Float]
                ) -> (signedLat: Float, dSep: Float, meanDot: Float, rx: Float, ry: Float)? {
                    let totA = cumA.last ?? 0.0
                    let totB = cumB.last ?? 0.0
                    guard totA >= 6.5, totB >= 6.5 else { return nil }
                    var nearLats: [Float] = []
                    var allLats: [Float] = []
                    var dotSum: Float = 0.0
                    var rxSum: Float = 0.0
                    var rySum: Float = 0.0
                    var sMinA: Float = .greatestFiniteMagnitude
                    var sMaxA: Float = -.greatestFiniteMagnitude
                    var sb: Float = 0.8
                    while sb <= totB - 0.8 {
                        let mb = SHJunction3DMath.samplePolyline3D(points: ptsB, zValues: zsB, cumulativeLengths: cumB, atArcMeters: sb)
                        let pr = SHJunction3DMath.projectPointOntoPolyline(CGPoint(x: CGFloat(mb.x), y: CGFloat(mb.y)), polyline: ptsA, cumulativeLengths: cumA)
                        if pr.arcMeters >= 0.6 && pr.arcMeters <= totA - 0.6 && pr.distanceMeters >= 0.5 && pr.distanceMeters <= 26.0 {
                            let ma = SHJunction3DMath.samplePolyline3D(points: ptsA, zValues: zsA, cumulativeLengths: cumA, atArcMeters: pr.arcMeters)
                            if Swift.abs(ma.z - mb.z) <= 1.5 {
                                let dot = ma.tx * mb.tx + ma.ty * mb.ty
                                if Swift.abs(dot) >= cosPar {
                                    let rx = ma.ty
                                    let ry = -ma.tx
                                    let sLat = (mb.x - ma.x) * rx + (mb.y - ma.y) * ry
                                    if sLat.isFinite {
                                        allLats.append(sLat)
                                        if Float(hypot(CGFloat(mb.x) - forkAnchor.x, CGFloat(mb.y) - forkAnchor.y)) <= 92.0 {
                                            nearLats.append(sLat)
                                        }
                                        dotSum += dot
                                        rxSum += rx
                                        rySum += ry
                                        sMinA = min(sMinA, pr.arcMeters)
                                        sMaxA = max(sMaxA, pr.arcMeters)
                                    }
                                }
                            }
                        }
                        sb += 2.0
                    }
                    var lats = nearLats.count >= 3 ? nearLats : allLats
                    guard lats.count >= 3, (sMaxA - sMinA) >= 5.5 else { return nil }
                    lats.sort()
                    let medLat = lats[lats.count / 2]
                    let absLats = lats.map { Swift.abs($0) }.sorted()
                    let tightSep = absLats[0]
                    let rl = hypot(rxSum, rySum)
                    guard rl >= 1e-3, tightSep >= 0.4 else { return nil }
                    return (
                        signedLat: medLat >= 0.0 ? tightSep : -tightSep,
                        dSep: tightSep,
                        meanDot: dotSum / Float(max(1, allLats.count)),
                        rx: rxSum / rl,
                        ry: rySum / rl
                    )
                }

                for chIdx in 0..<stitchedChains.count {
                    if stitchedChains[chIdx].isRoundabout || stitchedChains[chIdx].isClosedLoop || stitchedChains[chIdx].pinRank >= 3 || stitchedChains[chIdx].points.count < 2 { continue }
                    for al in activeRefLegs {
                        guard let mp = measureParallelPair(ptsA: al.pts, zsA: al.zs, cumA: al.cum, ptsB: stitchedChains[chIdx].points, zsB: stitchedChains[chIdx].zValues, cumB: stitchedChains[chIdx].cum) else { continue }
                        let minGap: Float = mp.meanDot < 0.0 ? 2.55 : 1.30
                        if mp.dSep < al.halfW + stitchedChains[chIdx].maxWidth * 0.5 + minGap {
                            compactChainIfTight(chIdx, dSep: mp.dSep)
                            let push = (al.halfW + stitchedChains[chIdx].maxWidth * 0.5 + minGap) - mp.dSep
                            if push > 0.05 {
                                let sgn: Float = mp.signedLat >= 0.0 ? 1.0 : -1.0
                                let d = min(push, Float(15.5))
                                stitchedChains[chIdx].points = stitchedChains[chIdx].points.map {
                                    CGPoint(x: $0.x + CGFloat(mp.rx * sgn * d), y: $0.y + CGFloat(mp.ry * sgn * d))
                                }
                                stitchedChains[chIdx].cum = SHJunction3DMath.cumulativeArcLengths(stitchedChains[chIdx].points)
                                stitchedChains[chIdx].pinnedSide = sgn
                                stitchedChains[chIdx].pinRank = 2
                                break
                            }
                        }
                    }
                }

                for _ in 0..<2 {
                    for i in 0..<stitchedChains.count {
                        if stitchedChains[i].isRoundabout || stitchedChains[i].isClosedLoop || stitchedChains[i].points.count < 2 { continue }
                        for k in (i + 1)..<stitchedChains.count {
                            if stitchedChains[k].isRoundabout || stitchedChains[k].isClosedLoop || stitchedChains[i].isElevated != stitchedChains[k].isElevated || stitchedChains[k].points.count < 2 { continue }
                            guard let mp = measureParallelPair(ptsA: stitchedChains[i].points, zsA: stitchedChains[i].zValues, cumA: stitchedChains[i].cum, ptsB: stitchedChains[k].points, zsB: stitchedChains[k].zValues, cumB: stitchedChains[k].cum) else { continue }
                            let minGap: Float = mp.meanDot < 0.0 ? 2.55 : 1.25
                            if mp.dSep < stitchedChains[i].maxWidth * 0.5 + stitchedChains[k].maxWidth * 0.5 + minGap {
                                let rankA = stitchedChains[i].pinRank
                                let rankB = stitchedChains[k].pinRank
                                if rankA < 3 { compactChainIfTight(i, dSep: mp.dSep) }
                                if rankB < 3 { compactChainIfTight(k, dSep: mp.dSep) }
                                let deficit = (stitchedChains[i].maxWidth * 0.5 + stitchedChains[k].maxWidth * 0.5 + minGap) - mp.dSep
                                if deficit > 0.05 {
                                    let sgn: Float = mp.signedLat >= 0.0 ? 1.0 : -1.0
                                    let d = min(deficit, Float(15.5))
                                    if rankA >= 3 && rankB >= 3 {
                                        continue
                                    } else if rankA > rankB {
                                        stitchedChains[k].points = stitchedChains[k].points.map {
                                            CGPoint(x: $0.x + CGFloat(mp.rx * sgn * d), y: $0.y + CGFloat(mp.ry * sgn * d))
                                        }
                                        stitchedChains[k].cum = SHJunction3DMath.cumulativeArcLengths(stitchedChains[k].points)
                                        stitchedChains[k].pinnedSide = sgn
                                        stitchedChains[k].pinRank = max(rankB, max(1, rankA - 1))
                                    } else if rankB > rankA {
                                        stitchedChains[i].points = stitchedChains[i].points.map {
                                            CGPoint(x: $0.x - CGFloat(mp.rx * sgn * d), y: $0.y - CGFloat(mp.ry * sgn * d))
                                        }
                                        stitchedChains[i].cum = SHJunction3DMath.cumulativeArcLengths(stitchedChains[i].points)
                                        stitchedChains[i].pinnedSide = -sgn
                                        stitchedChains[i].pinRank = max(rankA, max(1, rankB - 1))
                                    } else if rankA > 0 {
                                        let dFA = SHJunction3DMath.minDistanceToPolyline2D(forkAnchor, polyline: stitchedChains[i].points)
                                        let dFB = SHJunction3DMath.minDistanceToPolyline2D(forkAnchor, polyline: stitchedChains[k].points)
                                        if dFA <= dFB {
                                            stitchedChains[k].points = stitchedChains[k].points.map {
                                                CGPoint(x: $0.x + CGFloat(mp.rx * sgn * d), y: $0.y + CGFloat(mp.ry * sgn * d))
                                            }
                                            stitchedChains[k].cum = SHJunction3DMath.cumulativeArcLengths(stitchedChains[k].points)
                                        } else {
                                            stitchedChains[i].points = stitchedChains[i].points.map {
                                                CGPoint(x: $0.x - CGFloat(mp.rx * sgn * d), y: $0.y - CGFloat(mp.ry * sgn * d))
                                            }
                                            stitchedChains[i].cum = SHJunction3DMath.cumulativeArcLengths(stitchedChains[i].points)
                                        }
                                    } else {
                                        let hd = 0.5 * d
                                        stitchedChains[i].points = stitchedChains[i].points.map {
                                            CGPoint(x: $0.x - CGFloat(mp.rx * sgn * hd), y: $0.y - CGFloat(mp.ry * sgn * hd))
                                        }
                                        stitchedChains[k].points = stitchedChains[k].points.map {
                                            CGPoint(x: $0.x + CGFloat(mp.rx * sgn * hd), y: $0.y + CGFloat(mp.ry * sgn * hd))
                                        }
                                        stitchedChains[i].cum = SHJunction3DMath.cumulativeArcLengths(stitchedChains[i].points)
                                        stitchedChains[k].cum = SHJunction3DMath.cumulativeArcLengths(stitchedChains[k].points)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 2D. Branch-End Collar Extensions (fills V-wedges cleanly without protruding circular disks)
            struct CollarParentDeck {
                let id: String
                let points: [CGPoint]
                let zValues: [Float]
                let cum: [Float]
                let widths: [Float]
                let maxW: Float
                let interiorOnly: Bool
            }
            var parentDecksForCollar: [CollarParentDeck] = []
            if let uA = uTurnAppLeg, let uO = uTurnOppLeg {
                parentDecksForCollar.append(
                    CollarParentDeck(id: "u_app", points: uA.pts, zValues: uA.zs, cum: uA.cum, widths: Array(repeating: layout.approachWidth, count: uA.pts.count), maxW: layout.approachWidth, interiorOnly: false)
                )
                parentDecksForCollar.append(
                    CollarParentDeck(id: "u_opp", points: uO.pts, zValues: uO.zs, cum: uO.cum, widths: Array(repeating: trueExitWidth, count: uO.pts.count), maxW: trueExitWidth, interiorOnly: false)
                )
            } else if renderRoutePts.count >= 2 {
                parentDecksForCollar.append(
                    CollarParentDeck(
                        id: "active",
                        points: renderRoutePts,
                        zValues: renderRouteZ,
                        cum: renderRouteCum,
                        widths: renderActiveWidths,
                        maxW: max(layout.approachWidth, trueExitWidth),
                        interiorOnly: false
                    )
                )
            }
            for bc in builtCompList {
                parentDecksForCollar.append(
                    CollarParentDeck(
                        id: bc.id,
                        points: bc.points,
                        zValues: bc.zValues,
                        cum: SHJunction3DMath.cumulativeArcLengths(bc.points),
                        widths: bc.widths,
                        maxW: bc.nominalWidth,
                        interiorOnly: false
                    )
                )
            }
            for ch in stitchedChains {
                parentDecksForCollar.append(
                    CollarParentDeck(
                        id: "ch_\(ch.id)",
                        points: ch.points,
                        zValues: ch.zValues,
                        cum: ch.cum,
                        widths: ch.widths,
                        maxW: ch.maxWidth,
                        interiorOnly: true
                    )
                )
            }

            for chIdx in 0..<stitchedChains.count {
                guard stitchedChains[chIdx].points.count >= 2 else { continue }
                let selfKey = "ch_\(stitchedChains[chIdx].id)"
                for isStart in [true, false] {
                    let pts = stitchedChains[chIdx].points
                    let zs = stitchedChains[chIdx].zValues
                    let ws = stitchedChains[chIdx].widths
                    let tip = isStart ? pts[0] : pts[pts.count - 1]
                    let adj = isStart ? pts[1] : pts[pts.count - 2]
                    let tipZ = isStart ? zs[0] : zs[zs.count - 1]
                    let tipW = isStart ? ws[0] : ws[ws.count - 1]
                    let dl = Float(hypot(tip.x - adj.x, tip.y - adj.y))
                    guard dl > 1e-3 else { continue }
                    let outTx = Float(tip.x - adj.x) / dl
                    let outTy = Float(tip.y - adj.y) / dl

                    var bestHit: (ps: (x: Float, y: Float, z: Float, tx: Float, ty: Float), hP: Float)? = nil
                    var bestDist: Float = .greatestFiniteMagnitude
                    for pd in parentDecksForCollar {
                        if pd.id == selfKey || pd.points.count < 2 { continue }
                        let pTot = pd.cum.last ?? 0.0
                        let pr = SHJunction3DMath.projectPointOntoPolyline(tip, polyline: pd.points, cumulativeLengths: pd.cum)
                        if pd.interiorOnly && (pr.arcMeters < 1.8 || pr.arcMeters > pTot - 1.8) && pd.maxW < tipW { continue }
                        let pW = interpArray(pd.widths, cum: pd.cum, atArc: pr.arcMeters, fallback: pd.maxW)
                        let hP = pW * 0.5
                        if pr.distanceMeters > hP + 1.8 { continue }
                        let ps = SHJunction3DMath.samplePolyline3D(points: pd.points, zValues: pd.zValues, cumulativeLengths: pd.cum, atArcMeters: pr.arcMeters)
                        if Swift.abs(ps.z - tipZ) > 1.5 { continue }
                        let sinT = Swift.abs(outTx * ps.ty - outTy * ps.tx)
                        if sinT < 0.32 { continue }
                        if pr.distanceMeters < bestDist {
                            bestDist = pr.distanceMeters
                            bestHit = (ps, hP)
                        }
                    }
                    guard let hit = bestHit else { continue }
                    let ps = hit.ps
                    let hP = hit.hP
                    let nPx = ps.ty, nPy = -ps.tx
                    let nBx = outTy, nBy = -outTx
                    let dTip = (Float(tip.x) - ps.x) * nPx + (Float(tip.y) - ps.y) * nPy
                    let stepN = outTx * nPx + outTy * nPy
                    var extDist: Float = Swift.abs(stepN) > 0.20 ? (-dTip / stepN) : 1.0
                    if extDist < 0.35 { continue }
                    extDist = min(hP * 1.45, max(Float(0.45), extDist))
                    let extPt = CGPoint(x: tip.x + CGFloat(outTx * extDist), y: tip.y + CGFloat(outTy * extDist))
                    let dSigned = (Float(extPt.x) - ps.x) * nPx + (Float(extPt.y) - ps.y) * nPy
                    let projFactor = Swift.abs(nBx * nPx + nBy * nPy)
                    let availHalf = max(Float(0.25), hP - borderW - 0.18 - Swift.abs(dSigned))
                    let safeMaxHalfW = projFactor > 0.08 ? (availHalf / projFactor) : (tipW * 0.5)
                    let extW = min(tipW, max(Float(0.50), min(tipW, safeMaxHalfW * 2.0)))
                    let curbEntryDist: Float = Swift.abs(stepN) > 0.20
                        ? max(Float(0.0), (Swift.abs(dTip) - max(Float(0.4), hP - borderW - 0.35)) / Swift.abs(stepN))
                        : 0.0
                    if isStart && !stitchedChains[chIdx].zValues.isEmpty {
                        stitchedChains[chIdx].zValues[0] = ps.z
                        if extW < tipW - 0.08 && curbEntryDist > 0.25 && curbEntryDist < extDist - 0.25 {
                            let midPt = CGPoint(x: tip.x + CGFloat(outTx * curbEntryDist), y: tip.y + CGFloat(outTy * curbEntryDist))
                            stitchedChains[chIdx].points.insert(midPt, at: 0)
                            stitchedChains[chIdx].zValues.insert(ps.z, at: 0)
                            stitchedChains[chIdx].widths.insert(tipW, at: 0)
                        }
                        stitchedChains[chIdx].points.insert(extPt, at: 0)
                        stitchedChains[chIdx].zValues.insert(ps.z, at: 0)
                        stitchedChains[chIdx].widths.insert(extW, at: 0)
                    } else if !isStart && !stitchedChains[chIdx].zValues.isEmpty {
                        stitchedChains[chIdx].zValues[stitchedChains[chIdx].zValues.count - 1] = ps.z
                        if extW < tipW - 0.08 && curbEntryDist > 0.25 && curbEntryDist < extDist - 0.25 {
                            let midPt = CGPoint(x: tip.x + CGFloat(outTx * curbEntryDist), y: tip.y + CGFloat(outTy * curbEntryDist))
                            stitchedChains[chIdx].points.append(midPt)
                            stitchedChains[chIdx].zValues.append(ps.z)
                            stitchedChains[chIdx].widths.append(tipW)
                        }
                        stitchedChains[chIdx].points.append(extPt)
                        stitchedChains[chIdx].zValues.append(ps.z)
                        stitchedChains[chIdx].widths.append(extW)
                    }
                    stitchedChains[chIdx].cum = SHJunction3DMath.cumulativeArcLengths(stitchedChains[chIdx].points)
                }
            }

            // 2E. Overpass Grade Separation (>= 5.8m clearance) + Z-Elevation Welding
            var primaryDecks: [SHJunction3DMath.PrimaryDeckProfile] = []
            if renderRoutePts.count >= 2 {
                primaryDecks.append(
                    SHJunction3DMath.PrimaryDeckProfile(
                        id: "active",
                        points: renderRoutePts,
                        zValues: renderRouteZ,
                        cum: renderRouteCum,
                        widths: renderActiveWidths,
                        maxW: max(layout.approachWidth, trueExitWidth)
                    )
                )
            }
            for bc in builtCompList {
                primaryDecks.append(
                    SHJunction3DMath.PrimaryDeckProfile(
                        id: bc.id,
                        points: bc.points,
                        zValues: bc.zValues,
                        cum: SHJunction3DMath.cumulativeArcLengths(bc.points),
                        widths: bc.widths,
                        maxW: bc.nominalWidth
                    )
                )
            }

            var liftedChainIds: Set<Int> = []
            for chIdx in 0..<stitchedChains.count {
                if stitchedChains[chIdx].isElevated || (stitchedChains[chIdx].zValues.max() ?? 0.0) >= 1.8 {
                    if SHJunction3DMath.applyOverpassGradeSeparation(
                        points: stitchedChains[chIdx].points,
                        zValues: &stitchedChains[chIdx].zValues,
                        cumulativeLengths: stitchedChains[chIdx].cum,
                        widths: stitchedChains[chIdx].widths,
                        maxWidth: stitchedChains[chIdx].maxWidth,
                        primaryDecks: primaryDecks,
                        isConnectedChain: true
                    ) {
                        liftedChainIds.insert(stitchedChains[chIdx].id)
                    }
                }
            }

            var weldTargets = primaryDecks
            let sortedWeldIndices = (0..<stitchedChains.count).sorted { a, b in
                let ca = stitchedChains[a], cb = stitchedChains[b]
                if ca.minFrc != cb.minFrc { return ca.minFrc < cb.minFrc }
                let wa = ca.maxWidth.isFinite ? ca.maxWidth : 0.0
                let wb = cb.maxWidth.isFinite ? cb.maxWidth : 0.0
                return wa > wb
            }
            for chIdx in sortedWeldIndices {
                if liftedChainIds.contains(stitchedChains[chIdx].id) { continue }
                guard stitchedChains[chIdx].widths.count == stitchedChains[chIdx].points.count,
                      stitchedChains[chIdx].zValues.count == stitchedChains[chIdx].points.count else { continue }
                for k in 0..<stitchedChains[chIdx].points.count {
                    for wt in weldTargets {
                        let pr = SHJunction3DMath.projectPointOntoPolyline(stitchedChains[chIdx].points[k], polyline: wt.points, cumulativeLengths: wt.cum)
                        let wT = interpArray(wt.widths, cum: wt.cum, atArc: pr.arcMeters, fallback: wt.maxW)
                        let dClear = wT * 0.5 + stitchedChains[chIdx].widths[k] * 0.5
                        if pr.distanceMeters <= dClear + 6.0 {
                            let tz = SHJunction3DMath.samplePolyline3D(points: wt.points, zValues: wt.zValues, cumulativeLengths: wt.cum, atArcMeters: pr.arcMeters).z
                            if Swift.abs(stitchedChains[chIdx].zValues[k] - tz) < 1.6 {
                                if pr.distanceMeters <= dClear + 0.5 {
                                    stitchedChains[chIdx].zValues[k] = tz
                                } else {
                                    let u = min(Float(1.0), max(Float(0.0), (pr.distanceMeters - (dClear + 0.5)) / 5.5))
                                    let s = u * u * (3.0 - 2.0 * u)
                                    stitchedChains[chIdx].zValues[k] = tz + (stitchedChains[chIdx].zValues[k] - tz) * s
                                }
                                break
                            }
                        }
                    }
                }
                weldTargets.append(
                    SHJunction3DMath.PrimaryDeckProfile(
                        id: "ch_\(stitchedChains[chIdx].id)",
                        points: stitchedChains[chIdx].points,
                        zValues: stitchedChains[chIdx].zValues,
                        cum: stitchedChains[chIdx].cum,
                        widths: stitchedChains[chIdx].widths,
                        maxW: stitchedChains[chIdx].maxWidth
                    )
                )
            }

            // 2E-2. Self-Judging Solid Compound Intersection Plaza
            let solidPlaza: SHJunction3DMath.CompoundSolidPlazaSpec? = {
                guard hasActiveRoute, renderRoutePts.count >= 2 else { return nil }
                let nearForkNodes = geometry.forkPoints.filter {
                    $0.x.isFinite && $0.y.isFinite && Float(hypot($0.x - forkAnchor.x, $0.y - forkAnchor.y)) <= 32.0
                }
                var refX = Float(forkAnchor.x), refY = Float(forkAnchor.y)
                if nearForkNodes.count >= 2 {
                    refX = Float(nearForkNodes.reduce(CGFloat(0)) { $0 + $1.x }) / Float(nearForkNodes.count)
                    refY = Float(nearForkNodes.reduce(CGFloat(0)) { $0 + $1.y }) / Float(nearForkNodes.count)
                }
                let refPt = CGPoint(x: CGFloat(refX), y: CGFloat(refY))
                let searchR = min(Float(38.0), 25.0 + Float(hypot(CGFloat(refX) - forkAnchor.x, CGFloat(refY) - forkAnchor.y)))
                var plazaRibbons: [SHJunction3DMath.CompoundSolidPlazaRibbon] = []
                for (segIdx, seg) in geometry.segments.enumerated() {
                    if !seg.isOnActiveRoute || seg.isOtherVerticalLayer || seg.isElevated || seg.baseTier != 0 || seg.isTunnel || seg.roadForm == 1 || seg.points.count < 2 {
                        continue
                    }
                    let sc = SHJunction3DMath.cumulativeArcLengths(seg.points)
                    let pr = SHJunction3DMath.projectPointOntoPolyline(refPt, polyline: seg.points, cumulativeLengths: sc)
                    let prF = SHJunction3DMath.projectPointOntoPolyline(forkAnchor, polyline: seg.points, cumulativeLengths: sc)
                    if min(pr.distanceMeters, prF.distanceMeters) > searchR { continue }
                    let segZ = SHJunction3DMath.resolvedZ(for: seg)
                    let nz = SHJunction3DMath.samplePolyline3D(points: seg.points, zValues: segZ, cumulativeLengths: sc, atArcMeters: pr.arcMeters).z
                    if Swift.abs(nz - forkZ) > 1.35 { continue }
                    let sMid = SHJunction3DMath.projectPointOntoPolyline(seg.points[seg.points.count / 2], polyline: activeRoutePts, cumulativeLengths: rawRouteCum).arcMeters
                    let sl = Float(Self.resolvedSegmentLaneCount(seg)) * SHJunction3DMath.standardLaneWidthMeters
                    let w: Float = sMid < rawSFork - 1.0 ? layout.approachWidth : (sMid > rawSFork + 6.0 && rawTurnAngleDeg >= 25.0 ? max(sl, trueExitWidth) : sl)
                    plazaRibbons.append(
                        SHJunction3DMath.CompoundSolidPlazaRibbon(
                            id: "aseg_\(segIdx)",
                            points: seg.points,
                            zValues: segZ,
                            cum: sc,
                            widths: nil,
                            maxW: w,
                            isAct: true
                        )
                    )
                }
                for ch in stitchedChains where !ch.isElevated && !ch.isRoundabout && ch.points.count >= 2 {
                    let pr = SHJunction3DMath.projectPointOntoPolyline(refPt, polyline: ch.points, cumulativeLengths: ch.cum)
                    let prF = SHJunction3DMath.projectPointOntoPolyline(forkAnchor, polyline: ch.points, cumulativeLengths: ch.cum)
                    if min(pr.distanceMeters, prF.distanceMeters) > searchR { continue }
                    let nz = SHJunction3DMath.samplePolyline3D(points: ch.points, zValues: ch.zValues, cumulativeLengths: ch.cum, atArcMeters: pr.arcMeters).z
                    if Swift.abs(nz - forkZ) > 1.35 { continue }
                    plazaRibbons.append(
                        SHJunction3DMath.CompoundSolidPlazaRibbon(
                            id: "ch_\(ch.id)",
                            points: ch.points,
                            zValues: ch.zValues,
                            cum: ch.cum,
                            widths: ch.widths,
                            maxW: ch.maxWidth,
                            isAct: false
                        )
                    )
                }
                return SHJunction3DMath.buildCompoundSolidPlaza(
                    forkPoints: geometry.forkPoints,
                    forkAnchor: forkAnchor,
                    forkZ: forkZ,
                    isForkLocallyElevated: isForkLocallyElevated,
                    canSplit: canSplitDeck,
                    isSplit: layout.isSplit,
                    isRoundaboutManeuver: isRoundaboutManeuver,
                    rawTurnDeg: rawTurnAngleDeg,
                    maneuver: payload.maneuver,
                    rawRoutePts: activeRoutePts,
                    rawRouteZ: rawRouteZ,
                    rawRouteCum: rawRouteCum,
                    rawSFork: rawSFork,
                    renderRoutePts: renderRoutePts,
                    renderRouteZ: renderRouteZ,
                    renderRouteCum: renderRouteCum,
                    renderSFork: renderSFork,
                    renderActiveWidths: renderActiveWidths,
                    approachWidth: layout.approachWidth,
                    ribbons: plazaRibbons,
                    camXY: camXY
                )
            }()

            var plazaDeckPts = fullPts
            var plazaDeckZ = fullZ
            var plazaDeckCum = fullCum
            var plazaDeckNormals = fullNormals
            var plazaDeckSFork = sFork
            if let plaza = solidPlaza {
                let simTight = SHJunction3DMath.simplifyMicroZigzag(points: activeRoutePts, zValues: rawRouteZ)
                let filTight = SHJunction3DMath.filletPolyline3D(points: simTight.points, zValues: simTight.zValues, minRadius: 3.6, maxAngleStepDeg: 9.0)
                let tc = SHJunction3DMath.cumulativeArcLengths(filTight.points)
                let tsf = SHJunction3DMath.projectPointOntoPolyline(forkAnchor, polyline: filTight.points, cumulativeLengths: tc).arcMeters
                let spTight = Self.buildForkSplitPolyline3D(points: filTight.points, zValues: filTight.zValues, splitArcMeters: tsf, maxStepMeters: 2.0)
                plazaDeckPts = spTight.points
                plazaDeckZ = SHJunction3DMath.smoothVerticalProfile(spTight.zValues)
                plazaDeckCum = spTight.cumulativeLengths
                plazaDeckSFork = (spTight.splitIndex < plazaDeckCum.count) ? plazaDeckCum[spTight.splitIndex] : tsf
                plazaDeckNormals = Self.computeMiteredNormals(plazaDeckPts)
                SHJunction3DMath.weldSurfacePolylineToSolidPlaza(points: plazaDeckPts, zValues: &plazaDeckZ, plaza: plaza)
                SHJunction3DMath.weldSurfacePolylineToSolidPlaza(points: fullPts, zValues: &fullZ, plaza: plaza)
                SHJunction3DMath.weldSurfacePolylineToSolidPlaza(points: renderRoutePts, zValues: &renderRouteZ, plaza: plaza)
                for chIdx in 0..<stitchedChains.count where !stitchedChains[chIdx].isElevated {
                    SHJunction3DMath.weldSurfacePolylineToSolidPlaza(points: stitchedChains[chIdx].points, zValues: &stitchedChains[chIdx].zValues, plaza: plaza)
                }
            }
            let plazaExclQuad: [CGPoint]? = solidPlaza?.quad

            // 2F. Registry of all elevated decks for cross-deck guardrail clipping (#057)
            var allElevDecks: [ElevatedDeckGuardrailExclusion] = []
            if routeElevated && renderRoutePts.count >= 2 {
                if isTrueSplitDeck {
                    allElevDecks.append(ElevatedDeckGuardrailExclusion(id: "act_app", points: splitAppPts, zValues: splitAppZ, cumLen: SHJunction3DMath.cumulativeArcLengths(splitAppPts), widths: nil, halfW: layout.approachWidth * 0.5))
                    allElevDecks.append(ElevatedDeckGuardrailExclusion(id: "act_ex", points: splitExPts, zValues: splitExZ, cumLen: SHJunction3DMath.cumulativeArcLengths(splitExPts), widths: splitExWArr, halfW: layout.exitWidth * 0.5))
                } else {
                    allElevDecks.append(ElevatedDeckGuardrailExclusion(id: "act_full", points: renderRoutePts, zValues: renderRouteZ, cumLen: renderRouteCum, widths: renderActiveWidths, halfW: layout.approachWidth * 0.5))
                }
            }
            for bc in builtCompList {
                if bc.cand.isElevated || (bc.zValues.max() ?? 0.0) >= 1.5 {
                    allElevDecks.append(ElevatedDeckGuardrailExclusion(id: bc.id, points: bc.points, zValues: bc.zValues, cumLen: SHJunction3DMath.cumulativeArcLengths(bc.points), widths: bc.widths, halfW: bc.nominalWidth * 0.5))
                }
            }
            for ch in stitchedChains {
                if ch.isElevated || (ch.zValues.max() ?? 0.0) >= 1.5 {
                    allElevDecks.append(ElevatedDeckGuardrailExclusion(id: "ch_\(ch.id)", points: ch.points, zValues: ch.zValues, cumLen: ch.cum, widths: ch.widths, halfW: ch.maxWidth * 0.5))
                }
            }

            let activeRouteCorridor: DashExclusionCorridor? = renderRoutePts.count >= 2
                ? DashExclusionCorridor(
                    id: -1,
                    points: renderRoutePts,
                    zValues: renderRouteZ,
                    cumLen: renderRouteCum,
                    halfWidth: max(layout.approachWidth, trueExitWidth) * 0.5 + 0.9,
                    requireCrossAngle: false
                )
                : nil
            let connectedCrossCorridors: [DashExclusionCorridor] = stitchedChains.map { ch in
                DashExclusionCorridor(
                    id: ch.id,
                    points: ch.points,
                    zValues: ch.zValues,
                    cumLen: ch.cum,
                    halfWidth: ch.maxWidth * 0.5 + 0.9,
                    requireCrossAngle: true
                )
            }

            materials["overheadFade"] = PreparedMaterialSpec(
                diffuse: .solid(hexToRGBA(isDark ? "#1E2F4A" : "#CAD8E8", alpha: isDark ? 0.30 : 0.34)),
                lightingModel: .lambert,
                isDoubleSided: false,
                writesToDepthBuffer: false,
                readsFromDepthBuffer: true,
                usesAlphaBlend: true
            )

            // 3A-1. Stitch, grade-separate (+6.0m over active/competing decks), and render non-connected / overhead context roads
            var disconnChains = buildStitchedConnectedChains(disconnRawList)
            let actTotForOv = renderRouteCum.last ?? 0.0
            let sCamOnRender: Float = renderRoutePts.count >= 2
                ? SHJunction3DMath.projectPointOntoPolyline(camXY, polyline: renderRoutePts, cumulativeLengths: renderRouteCum).arcMeters
                : 0.0
            for dcIdx in 0..<disconnChains.count {
                let dcLen = disconnChains[dcIdx].cum.last ?? 0.0
                if dcLen < 18.0 { continue }
                if isForkLocallyElevated && !disconnChains[dcIdx].isElevated && dcLen < 55.0 { continue }
                var wasDcLifted = false
                if disconnChains[dcIdx].isElevated || (disconnChains[dcIdx].zValues.max() ?? 0.0) >= 1.8 {
                    if dcLen < 38.0 { continue }
                    wasDcLifted = SHJunction3DMath.applyOverpassGradeSeparation(
                        points: disconnChains[dcIdx].points,
                        zValues: &disconnChains[dcIdx].zValues,
                        cumulativeLengths: disconnChains[dcIdx].cum,
                        widths: disconnChains[dcIdx].widths,
                        maxWidth: disconnChains[dcIdx].maxWidth,
                        primaryDecks: primaryDecks,
                        isConnectedChain: false
                    )
                }
                let dc = disconnChains[dcIdx]
                var blocks = wasDcLifted
                if !blocks && (dc.isElevated || (dc.zValues.max() ?? 0.0) >= 1.8) && renderRoutePts.count >= 2 {
                    for k in 0..<min(dc.points.count, dc.zValues.count) where !blocks {
                        let pt = dc.points[k], zk = dc.zValues[k]
                        let prA = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: renderRoutePts, cumulativeLengths: renderRouteCum)
                        if prA.arcMeters >= max(0.0, sCamOnRender - 4.0) && prA.arcMeters <= min(actTotForOv, renderSFork + 95.0) {
                            let az = SHJunction3DMath.samplePolyline3D(points: renderRoutePts, zValues: renderRouteZ, cumulativeLengths: renderRouteCum, atArcMeters: prA.arcMeters).z
                            let aw = interpArray(renderActiveWidths, cum: renderRouteCum, atArc: prA.arcMeters, fallback: layout.approachWidth)
                            if zk > az + 2.0 && prA.distanceMeters <= aw * 0.5 + 32.0 { blocks = true; break }
                        }
                        for bc in builtCompList where bc.points.count >= 2 && bc.zValues.count == bc.points.count {
                            let bcCum = SHJunction3DMath.cumulativeArcLengths(bc.points)
                            let prC = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: bc.points, cumulativeLengths: bcCum)
                            if prC.arcMeters <= min(bcCum.last ?? 0.0, 52.0) {
                                let cz = SHJunction3DMath.samplePolyline3D(points: bc.points, zValues: bc.zValues, cumulativeLengths: bcCum, atArcMeters: prC.arcMeters).z
                                if zk > cz + 2.2 && prC.distanceMeters <= bc.nominalWidth * 0.5 + 10.5 { blocks = true; break }
                            }
                        }
                    }
                }
                if blocks {
                    if let topData = Self.makeRibbonData(points: dc.points, zValues: dc.zValues, zOffset: 0.00, width: dc.maxWidth, uvRepeatMeters: 16.0, widths: dc.widths) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(topData), materialKey: "overheadFade", renderingOrder: 70))
                    }
                } else {
                    if let topData = Self.makeRibbonData(points: dc.points, zValues: dc.zValues, zOffset: 0.00, width: dc.maxWidth, uvRepeatMeters: 16.0, widths: dc.widths) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(topData), materialKey: "context", renderingOrder: 0))
                    }
                    if dc.isElevated {
                        if let slabData = Self.makeDeckSideSkirtData(points: dc.points, zValues: dc.zValues, zOffset: 0.00, width: dc.maxWidth, thickness: 0.65, widths: dc.widths, otherElevatedDecks: allElevDecks, selfDeckId: "dc_\(dc.id)") {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(slabData), materialKey: "girder", renderingOrder: 0))
                        }
                        if let railData = Self.makeDualGuardrailData(points: dc.points, zValues: dc.zValues, zOffset: 0.00, roadWidth: dc.maxWidth, railHeight: 0.70, railWidth: 0.18, widths: dc.widths, otherElevatedDecks: allElevDecks, selfDeckId: "dc_\(dc.id)") {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(railData), materialKey: "guardrail", renderingOrder: 0))
                        }
                        if let shadowData = Self.makeElevatedShadowRibbonData(points: dc.points, zValues: dc.zValues, yHeight: -0.15, width: dc.maxWidth * 1.06, widths: dc.widths.map { $0 * 1.06 }) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(shadowData), materialKey: "shadow", renderingOrder: -5))
                        }
                        addSafeBridgePierItems(to: &renderItems, points: dc.points, zValues: dc.zValues, allProfiles: allProfiles, pierMaterialKey: "pier")
                    }
                }
            }

            // 3A-2. Render stitched, smoothly tapered connected road chains + piecewise 3D lane dashes + elevated structures
            for ch in stitchedChains {
                if liftedChainIds.contains(ch.id) {
                    if let m = Self.makeRibbonData(points: ch.points, zValues: ch.zValues, zOffset: 0.00, width: ch.maxWidth, uvRepeatMeters: 16.0, widths: ch.widths) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(m), materialKey: "overheadFade", renderingOrder: 70))
                    }
                    continue
                }
                Self.addPass1BorderItems(
                    to: &renderItems,
                    points: ch.points,
                    zValues: ch.zValues,
                    width: ch.maxWidth,
                    isDark: isDark,
                    camXY: camXY,
                    pass1MaterialKey: pass1BorderMatKey,
                    widths: ch.widths,
                    roundStartCap: false,
                    roundEndCap: false
                )
                if let m2 = Self.makeRibbonData(
                    points: ch.points,
                    zValues: ch.zValues,
                    zOffset: 0.115,
                    width: ch.maxWidth,
                    uvRepeatMeters: 16.0,
                    widths: ch.widths,
                    insetLeft: borderW,
                    insetRight: borderW,
                    minEffectiveWidth: 0.20,
                    roundStartCap: false,
                    roundEndCap: false
                ) {
                    renderItems.append(PreparedRoadRenderItem(geometry: .mesh(m2), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                }
                if ch.minFrc <= 6 && !ch.isRoundabout {
                    let otherCorridors = (activeRouteCorridor.map { [$0] } ?? []) + connectedCrossCorridors.filter { $0.id != ch.id }
                    let chTot = ch.cum.last ?? 0.0
                    if let tw = ch.twoWaySpec, tw.isDividedCenter, let yLat = tw.yellowCenterLat {
                        Self.addDoubleYellowDividerItems(
                            to: &renderItems,
                            materials: &materials,
                            points: ch.points,
                            zValues: ch.zValues,
                            centerLat: Float(yLat),
                            startArc: 0.5,
                            endArc: max(0.6, chTot - 0.5),
                            isDark: isDark,
                            camXY: camXY,
                            exclusionQuad: plazaExclQuad,
                            exclusionCorridors: otherCorridors,
                            ignoreParallelCorridors: true
                        )
                        if ch.dominantExplicitLanes >= 2 && tw.totalLanes >= 3 {
                            Self.addLaneDividerDashItems(
                                to: &renderItems,
                                materials: &materials,
                                points: ch.points,
                                zValues: ch.zValues,
                                lanes: tw.totalLanes,
                                startArc: 0.5,
                                endArc: max(0.6, chTot - 0.5),
                                isDark: isDark,
                                camXY: camXY,
                                exclusionQuad: plazaExclQuad,
                                exclusionQuadMargin: 1.2,
                                exclusionCorridors: otherCorridors,
                                skipDivIdx: tw.oppLanes,
                                laneWidthOverride: Float(tw.laneWidth),
                                ignoreParallelCorridors: true
                            )
                        }
                    } else if ch.minFrc <= 4 {
                        for iv in ch.intervals where iv.explicitLanes >= 2 && iv.lanes >= 2 && iv.frc <= 4 && iv.roadForm != 1 {
                            let sA = iv.s0 / ch.scaleS
                            let sB = iv.s1 / ch.scaleS
                            Self.addLaneDividerDashItems(
                                to: &renderItems,
                                materials: &materials,
                                points: ch.points,
                                zValues: ch.zValues,
                                lanes: iv.lanes,
                                startArc: sA + 0.5,
                                endArc: max(sA + 0.6, sB - 0.5),
                                isDark: isDark,
                                camXY: camXY,
                                exclusionQuad: plazaExclQuad,
                                exclusionQuadMargin: 1.2,
                                exclusionCorridors: otherCorridors,
                                laneWidthOverride: ch.laneW
                            )
                        }
                    }
                }
                if ch.isElevated || (ch.zValues.max() ?? 0.0) >= 1.5 {
                    if let slabData = Self.makeDeckSideSkirtData(points: ch.points, zValues: ch.zValues, zOffset: pass1StructureZOffset, width: ch.maxWidth, thickness: 0.65, widths: ch.widths, otherElevatedDecks: allElevDecks, selfDeckId: "ch_\(ch.id)") {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(slabData), materialKey: "girder", renderingOrder: 0))
                    }
                    if let railData = Self.makeDualGuardrailData(
                        points: ch.points,
                        zValues: ch.zValues,
                        zOffset: pass1StructureZOffset,
                        roadWidth: ch.maxWidth,
                        railHeight: 0.70,
                        railWidth: 0.18,
                        widths: ch.widths,
                        otherElevatedDecks: allElevDecks,
                        selfDeckId: "ch_\(ch.id)"
                    ) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(railData), materialKey: "guardrail", renderingOrder: 0))
                    }
                    if let shadowData = Self.makeElevatedShadowRibbonData(points: ch.points, zValues: ch.zValues, yHeight: -0.15, width: ch.maxWidth * 1.06, widths: ch.widths.map { $0 * 1.06 }) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(shadowData), materialKey: "shadow", renderingOrder: -5))
                    }
                    addSafeBridgePierItems(to: &renderItems, points: ch.points, zValues: ch.zValues, allProfiles: allProfiles, pierMaterialKey: "pier")
                }
            }

            // 3B. Render pre-built C¹ Hermite competing forks
            for built in builtCompList {
                let cand = built.cand
                let compLanes = built.compLanes
                let isOneLaneExpansion = built.isExp
                let compNormals = built.normals
                let compBuiltCum = SHJunction3DMath.cumulativeArcLengths(built.points)
                var compPass2InsetsL: [Float] = []
                var compPass2InsetsR: [Float] = []
                var compPass1bInsetsL: [Float] = []
                var compPass1bInsetsR: [Float] = []
                compPass2InsetsL.reserveCapacity(built.points.count)
                compPass2InsetsR.reserveCapacity(built.points.count)
                compPass1bInsetsL.reserveCapacity(built.points.count)
                compPass1bInsetsR.reserveCapacity(built.points.count)

                for k in 0..<built.points.count {
                    let d = k < compBuiltCum.count ? compBuiltCum[k] : 0.0
                    let wK = k < built.widths.count ? built.widths[k] : built.nominalWidth
                    if isOneLaneExpansion {
                        let resolved2 = SHJunction3DMath.resolvePass2RibbonInsets(
                            roadWidth: wK,
                            requestedLeftInset: borderW,
                            requestedRightInset: borderW,
                            isOneLaneExpansion: true,
                            expansionSideSign: cand.sideSign,
                            distanceFromForkMeters: d,
                            borderWidth: borderW,
                            minPass2Width: 0.20
                        )
                        compPass2InsetsL.append(resolved2.insetLeft)
                        compPass2InsetsR.append(resolved2.insetRight)
                        let resolved1b = SHJunction3DMath.resolvePass2RibbonInsets(
                            roadWidth: wK,
                            requestedLeftInset: SHJunction3DMath.lightOuterCasingInsetMeters,
                            requestedRightInset: SHJunction3DMath.lightOuterCasingInsetMeters,
                            isOneLaneExpansion: true,
                            expansionSideSign: cand.sideSign,
                            distanceFromForkMeters: d,
                            borderWidth: SHJunction3DMath.lightOuterCasingInsetMeters,
                            minPass2Width: 0.20
                        )
                        compPass1bInsetsL.append(resolved1b.insetLeft)
                        compPass1bInsetsR.append(resolved1b.insetRight)
                    } else {
                        let innerPass2 = SHJunction3DMath.forkInnerPass2Inset(distanceFromForkMeters: d, borderWidth: borderW)
                        let innerPass1b = min(SHJunction3DMath.lightOuterCasingInsetMeters, innerPass2 * 0.5)
                        let req2L: Float = cand.sideSign >= 0.0 ? innerPass2 : borderW
                        let req2R: Float = cand.sideSign >= 0.0 ? borderW : innerPass2
                        let resolved2 = SHJunction3DMath.resolvePass2RibbonInsets(
                            roadWidth: wK,
                            requestedLeftInset: req2L,
                            requestedRightInset: req2R,
                            borderWidth: borderW,
                            minPass2Width: 0.20
                        )
                        compPass2InsetsL.append(resolved2.insetLeft)
                        compPass2InsetsR.append(resolved2.insetRight)
                        let outer1b = SHJunction3DMath.lightOuterCasingInsetMeters
                        compPass1bInsetsL.append(cand.sideSign >= 0.0 ? innerPass1b : outer1b)
                        compPass1bInsetsR.append(cand.sideSign >= 0.0 ? outer1b : innerPass1b)
                    }
                }

                Self.addPass1BorderItems(
                    to: &renderItems,
                    points: built.points,
                    zValues: built.zValues,
                    width: built.nominalWidth,
                    isDark: isDark,
                    camXY: camXY,
                    pass1MaterialKey: pass1BorderMatKey,
                    widths: built.widths,
                    normalsOverride: compNormals,
                    roundStartCap: false,
                    roundEndCap: false,
                    isOneLaneExpansion: isOneLaneExpansion,
                    lightInnerInsetsLeft: compPass1bInsetsL,
                    lightInnerInsetsRight: compPass1bInsetsR
                )
                let compZOffset: Float = isOneLaneExpansion ? 0.118 : 0.120
                if let compDeck = Self.makeRibbonData(
                    points: built.points,
                    zValues: built.zValues,
                    zOffset: compZOffset,
                    width: built.nominalWidth,
                    uvRepeatMeters: 18.0,
                    uvVOffsetMeters: sFork,
                    widths: built.widths,
                    normalsOverride: compNormals,
                    insetsLeft: compPass2InsetsL,
                    insetsRight: compPass2InsetsR,
                    minEffectiveWidth: 0.20,
                    roundStartCap: false,
                    roundEndCap: false
                ) {
                    renderItems.append(PreparedRoadRenderItem(geometry: .mesh(compDeck), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                }
                if cand.explicitLanes >= 2 && compLanes >= 2 && !isOneLaneExpansion && cand.roadForm != 1 {
                    Self.addLaneDividerDashItems(
                        to: &renderItems,
                        materials: &materials,
                        points: built.points,
                        zValues: built.zValues,
                        lanes: compLanes,
                        startArc: 1.5,
                        isDark: isDark,
                        camXY: camXY,
                        normalsOverride: compNormals
                    )
                }
                if cand.isElevated || (built.zValues.max() ?? 0.0) >= 1.5 {
                    let compStructureZ: Float = isOneLaneExpansion ? (isDark ? 0.088 : 0.080) : pass1StructureZOffset
                    if let slabData = Self.makeDeckSideSkirtData(points: built.points, zValues: built.zValues, zOffset: compStructureZ, width: built.nominalWidth, thickness: 0.65, widths: built.widths, skipSideSign: -cand.sideSign, skipWithinStartMeters: 2.5, otherElevatedDecks: allElevDecks, selfDeckId: built.id) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(slabData), materialKey: "girder", renderingOrder: 0))
                    }
                    if let railData = Self.makeDualGuardrailData(
                        points: built.points,
                        zValues: built.zValues,
                        zOffset: compStructureZ,
                        roadWidth: built.nominalWidth,
                        railHeight: 0.70,
                        railWidth: 0.18,
                        widths: built.widths,
                        skipSideSign: -cand.sideSign,
                        skipWithinStartMeters: 2.5,
                        otherElevatedDecks: allElevDecks,
                        selfDeckId: built.id
                    ) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(railData), materialKey: "guardrail", renderingOrder: 0))
                    }
                    if let shadowData = Self.makeElevatedShadowRibbonData(points: built.points, zValues: built.zValues, yHeight: -0.15, width: built.nominalWidth * 1.06, widths: built.widths.map { $0 * 1.06 }) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(shadowData), materialKey: "shadow", renderingOrder: -5))
                    }
                    addSafeBridgePierItems(to: &renderItems, points: built.points, zValues: built.zValues, allProfiles: allProfiles, pierMaterialKey: "pier")
                }
            }

            // 4. Active Route Pavement & Unified Guidance Spec
            var guidanceSpec: GuidanceBuildSpec? = nil
            if fullPts.count >= 2 {
                let effectiveApproachRecMask: UInt8 = {
                    guard hasKnownLaneData && payload.recommendedLaneMask != 0 else { return 0 }
                    if layout.isSplit {
                        var recBits = 0
                        for idx in 0..<layout.approachLanes {
                            if (Int(payload.recommendedLaneMask) & (1 << idx)) != 0 { recBits += 1 }
                        }
                        return (recBits > 0 && recBits < layout.approachLanes) ? payload.recommendedLaneMask : 0
                    }
                    return payload.recommendedLaneMask
                }()

                let shouldDrawPavementArrows = hasKnownLaneData && !payload.laneArrowMasks.isEmpty
                if let plaza = solidPlaza {
                    Self.addCompoundSolidPlazaItems(
                        to: &renderItems,
                        plaza: plaza,
                        isDark: isDark,
                        camXY: camXY,
                        pass1MaterialKey: pass1BorderMatKey,
                        pureAsphaltMaterialKey: pureAsphaltMatKey
                    )
                }

                if isTrueSplitDeck {
                    Self.addPass1BorderItems(
                        to: &renderItems,
                        points: splitAppPts,
                        zValues: splitAppZ,
                        width: layout.approachWidth,
                        isDark: isDark,
                        camXY: camXY,
                        pass1MaterialKey: pass1BorderMatKey,
                        normalsOverride: splitAppNorms,
                        roundStartCap: false,
                        roundEndCap: false
                    )
                    if let appDeck = Self.makeRibbonData(
                        points: splitAppPts,
                        zValues: splitAppZ,
                        zOffset: 0.120,
                        width: layout.approachWidth,
                        uvRepeatMeters: 18.0,
                        uvVOffsetMeters: 0.0,
                        normalsOverride: splitAppNorms,
                        insetLeft: borderW,
                        insetRight: borderW,
                        minEffectiveWidth: 0.20,
                        roundStartCap: false,
                        roundEndCap: false
                    ) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(appDeck), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                    }
                    if hasKnownLaneData && layout.approachLanes >= 2 {
                        Self.addLaneDividerDashItems(
                            to: &renderItems,
                            materials: &materials,
                            points: splitAppPts,
                            zValues: splitAppZ,
                            lanes: layout.approachLanes,
                            startArc: 0.0,
                            endArc: sFork,
                            isDark: isDark,
                            camXY: camXY,
                            normalsOverride: splitAppNorms,
                            exclusionQuad: plazaExclQuad,
                            exclusionQuadMargin: 1.2,
                            exclusionCorridors: connectedCrossCorridors
                        )
                    }
                    // Compute single-physical-lane C¹ guidance trajectory BEFORE pavement arrows so arrows under the cyan ribbon are suppressed
                    let splitGuideTraj = Self.computeGuidanceTrajectory(
                        isSplit: true,
                        splitAppPts: splitAppPts,
                        splitAppZ: splitAppZ,
                        splitAppNorms: splitAppNorms,
                        splitExPts: splitExPts,
                        splitExZ: splitExZ,
                        splitExWArr: splitExWArr,
                        fullPts: fullPts,
                        fullZ: fullZ,
                        fullCum: fullCum,
                        sFork: sFork,
                        totalRouteLen: totalRouteLen,
                        mainTurnAngleDeg: mainTurnAngleDeg,
                        layout: layout,
                        trueExitLanes: layout.exitLanes,
                        trueExitWidth: layout.exitWidth,
                        laneCount: payload.laneCount,
                        recommendedLaneMask: payload.recommendedLaneMask,
                        arrowMasks: payload.laneArrowMasks,
                        maneuver: payload.maneuver,
                        rbSys: rbSys,
                        innerCurbFillet: nil,
                        turnAppLeg: nil,
                        turnExLeg: nil,
                        rawPts: activeRoutePts,
                        rawZ: rawRouteZ,
                        rawCum: rawRouteCum,
                        rawSFork: rawSFork,
                        camXY: camXY,
                        appTwoWaySpec: appTwoWaySpec,
                        exitTwoWaySpec: exitTwoWaySpec,
                        uTurnAppLeg: nil,
                        uTurnOppLeg: nil,
                        solidPlaza: solidPlaza
                    )
                    if shouldDrawPavementArrows && rbSys == nil {
                        Self.addPavementLaneArrowItems(
                            to: &renderItems,
                            materials: &materials,
                            points: splitAppPts,
                            zValues: splitAppZ,
                            lanes: layout.approachLanes,
                            twoWaySpec: appTwoWaySpec,
                            recommendedLaneMask: effectiveApproachRecMask,
                            arrowMasks: payload.laneArrowMasks,
                            sCam: max(0.0, sFork - 30.0),
                            stopS: max(4.0, sFork - 4.0),
                            isDark: isDark,
                            camXY: camXY,
                            normalsOverride: splitAppNorms,
                            exclusionQuad: plazaExclQuad,
                            exclusionCorridors: connectedCrossCorridors,
                            guidanceBandPts: splitGuideTraj.bandPts,
                            guidanceHalfClear: splitGuideTraj.baseBandW * 0.5 + 0.58
                        )
                    }

                    let exMaxW = splitExWArr.max() ?? layout.exitWidth
                    let exCum = SHJunction3DMath.cumulativeArcLengths(splitExPts)
                    var exPass2InsetsL: [Float]? = nil
                    var exPass2InsetsR: [Float]? = nil
                    var exPass1bInsetsL: [Float]? = nil
                    var exPass1bInsetsR: [Float]? = nil
                    if let compSide = primaryCompeting?.sideSign {
                        var p2L: [Float] = [], p2R: [Float] = [], p1bL: [Float] = [], p1bR: [Float] = []
                        let outer1b = SHJunction3DMath.lightOuterCasingInsetMeters
                        for k in 0..<splitExPts.count {
                            let d = k < exCum.count ? exCum[k] : 0.0
                            let inner2 = SHJunction3DMath.forkInnerPass2Inset(distanceFromForkMeters: d, borderWidth: borderW)
                            let inner1b = min(outer1b, inner2 * 0.5)
                            let resolved2 = SHJunction3DMath.resolvePass2RibbonInsets(
                                roadWidth: splitExWArr[k],
                                requestedLeftInset: compSide >= 0.0 ? borderW : inner2,
                                requestedRightInset: compSide >= 0.0 ? inner2 : borderW,
                                borderWidth: borderW,
                                minPass2Width: 0.20
                            )
                            p2L.append(resolved2.insetLeft)
                            p2R.append(resolved2.insetRight)
                            p1bL.append(compSide >= 0.0 ? outer1b : inner1b)
                            p1bR.append(compSide >= 0.0 ? inner1b : outer1b)
                        }
                        exPass2InsetsL = p2L; exPass2InsetsR = p2R; exPass1bInsetsL = p1bL; exPass1bInsetsR = p1bR
                    }

                    Self.addPass1BorderItems(
                        to: &renderItems,
                        points: splitExPts,
                        zValues: splitExZ,
                        width: exMaxW,
                        isDark: isDark,
                        camXY: camXY,
                        pass1MaterialKey: pass1BorderMatKey,
                        widths: splitExWArr,
                        normalsOverride: splitExNorms,
                        roundStartCap: false,
                        roundEndCap: false,
                        lightInnerInsetsLeft: exPass1bInsetsL,
                        lightInnerInsetsRight: exPass1bInsetsR
                    )
                    if let exDeck = Self.makeRibbonData(
                        points: splitExPts,
                        zValues: splitExZ,
                        zOffset: 0.120,
                        width: exMaxW,
                        uvRepeatMeters: 18.0,
                        uvVOffsetMeters: sFork,
                        widths: splitExWArr,
                        normalsOverride: splitExNorms,
                        insetLeft: exPass2InsetsL == nil ? borderW : 0.0,
                        insetRight: exPass2InsetsR == nil ? borderW : 0.0,
                        insetsLeft: exPass2InsetsL,
                        insetsRight: exPass2InsetsR,
                        minEffectiveWidth: 0.20,
                        roundStartCap: false,
                        roundEndCap: false
                    ) {
                        renderItems.append(PreparedRoadRenderItem(geometry: .mesh(exDeck), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                    }
                    if explicitExitSegLanes >= 2 && layout.exitLanes >= 2 {
                        let widenIdx = splitExWArr.firstIndex(where: { $0 > layout.exitWidth + 0.2 })
                        let endInitDash: Float? = (splitExMaxLanes > layout.exitLanes)
                            ? widenIdx.map { max(Float(2.0), exCum[$0] - 1.0) }
                            : nil
                        Self.addLaneDividerDashItems(
                            to: &renderItems,
                            materials: &materials,
                            points: splitExPts,
                            zValues: splitExZ,
                            lanes: layout.exitLanes,
                            centerOffset: 0.0,
                            startArc: 0.0,
                            endArc: endInitDash,
                            isDark: isDark,
                            camXY: camXY,
                            normalsOverride: splitExNorms,
                            exclusionCorridors: connectedCrossCorridors
                        )
                    }
                    if splitExMaxHasExplicitLanes && splitExMaxLanes > layout.exitLanes && splitExMaxLanes >= 2,
                       let wideIdx = splitExWArr.firstIndex(where: { $0 >= Float(splitExMaxLanes) * SHJunction3DMath.standardLaneWidthMeters - 0.15 }),
                       wideIdx < exCum.count {
                        Self.addLaneDividerDashItems(
                            to: &renderItems,
                            materials: &materials,
                            points: splitExPts,
                            zValues: splitExZ,
                            lanes: splitExMaxLanes,
                            centerOffset: 0.0,
                            startArc: exCum[wideIdx] + 1.0,
                            isDark: isDark,
                            camXY: camXY,
                            normalsOverride: splitExNorms,
                            exclusionCorridors: connectedCrossCorridors
                        )
                    }
                    // Add subtle 3D directional flow arrows on split exit, competing forks & context roads ONLY when real lane data exists (D-10 / F-1)
                    if shouldDrawPavementArrows {
                        Self.addDirectionalFlowArrowItems(
                            to: &renderItems,
                            materials: &materials,
                            points: splitExPts,
                            zValues: splitExZ,
                            totalLanes: layout.exitLanes,
                            oppLanes: 0,
                            roadWidth: layout.exitWidth,
                            startArc: 4.0,
                            isDark: isDark,
                            camXY: camXY,
                            exclusionQuad: plazaExclQuad,
                            exclusionCorridors: connectedCrossCorridors,
                            guidanceBandPts: splitGuideTraj.bandPts,
                            guidanceHalfClear: splitGuideTraj.baseBandW * 0.5 + 0.58,
                            arrowTip: splitGuideTraj.bandPts.last
                        )
                        for compBuilt in builtCompList {
                            Self.addDirectionalFlowArrowItems(
                                to: &renderItems,
                                materials: &materials,
                                points: compBuilt.points,
                                zValues: compBuilt.zValues,
                                totalLanes: compBuilt.compLanes,
                                oppLanes: 0,
                                roadWidth: compBuilt.nominalWidth,
                                startArc: 5.0,
                                isDark: isDark,
                                camXY: camXY,
                                exclusionQuad: plazaExclQuad,
                                exclusionCorridors: connectedCrossCorridors,
                                guidanceBandPts: splitGuideTraj.bandPts,
                                guidanceHalfClear: splitGuideTraj.baseBandW * 0.5 + 0.58,
                                arrowTip: splitGuideTraj.bandPts.last
                            )
                        }
                        for ch in stitchedChains where !liftedChainIds.contains(ch.id) && ch.points.count >= 2 && ch.dominantLanes >= 1 {
                            let dividedTw = ch.twoWaySpec.flatMap { $0.isDividedCenter ? $0 : nil }
                            let effLanes = dividedTw?.totalLanes ?? ch.dominantLanes
                            let effOpp = dividedTw?.oppLanes ?? 0
                            Self.addDirectionalFlowArrowItems(
                                to: &renderItems,
                                materials: &materials,
                                points: ch.points,
                                zValues: ch.zValues,
                                totalLanes: effLanes,
                                oppLanes: effOpp,
                                roadWidth: ch.maxWidth,
                                startArc: 9.0,
                                endArc: max(10.0, (ch.cum.last ?? 0.0) - 5.0),
                                isDark: isDark,
                                camXY: camXY,
                                maxCamDist: ch.isRoundabout ? 162.0 : 92.0,
                                exclusionQuad: plazaExclQuad,
                                guidanceBandPts: splitGuideTraj.bandPts,
                                guidanceHalfClear: splitGuideTraj.baseBandW * 0.5 + 0.70,
                                arrowTip: splitGuideTraj.bandPts.last
                            )
                        }
                    }
                    if let compBuilt = primaryCompetingBuilt,
                       let exFirstPt = splitExPts.first,
                       let exFirstZ = splitExZ.first,
                       let fNorm = splitAppNorms.last {
                        Self.addGoreZoneItems(
                            to: &renderItems,
                            materials: &materials,
                            exPts: splitExPts,
                            exZ: splitExZ,
                            exNormals: splitExNorms,
                            exCenterOffset: 0.0,
                            exWidth: layout.exitWidth,
                            compPts: compBuilt.points,
                            compZ: compBuilt.zValues,
                            compWidths: compBuilt.widths,
                            compNominalWidth: compBuilt.nominalWidth,
                            compNormals: compBuilt.normals,
                            compSide: compBuilt.compSide,
                            forkPos: exFirstPt,
                            forkZ: exFirstZ,
                            forkNormal: fNorm,
                            isDark: isDark
                        )
                    }
                    if routeElevated {
                        if let slabData = Self.makeDeckSideSkirtData(points: splitAppPts, zValues: splitAppZ, zOffset: pass1StructureZOffset, width: layout.approachWidth, thickness: 0.65, otherElevatedDecks: allElevDecks, selfDeckId: "act_app") {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(slabData), materialKey: "girder", renderingOrder: 0))
                        }
                        if let railData = Self.makeDualGuardrailData(points: splitAppPts, zValues: splitAppZ, zOffset: pass1StructureZOffset, roadWidth: layout.approachWidth, railHeight: 0.70, railWidth: 0.18, otherElevatedDecks: allElevDecks, selfDeckId: "act_app") {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(railData), materialKey: "guardrail", renderingOrder: 0))
                        }
                        if let shadowData = Self.makeElevatedShadowRibbonData(points: splitAppPts, zValues: splitAppZ, yHeight: -0.15, width: layout.approachWidth * 1.08) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(shadowData), materialKey: "shadow", renderingOrder: -5))
                        }
                        if let slabData = Self.makeDeckSideSkirtData(points: splitExPts, zValues: splitExZ, zOffset: pass1StructureZOffset, width: exMaxW, thickness: 0.65, widths: splitExWArr, skipSideSign: primaryCompeting?.sideSign, skipWithinStartMeters: primaryCompeting != nil ? 2.5 : 0.0, otherElevatedDecks: allElevDecks, selfDeckId: "act_ex") {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(slabData), materialKey: "girder", renderingOrder: 0))
                        }
                        if let railData = Self.makeDualGuardrailData(
                            points: splitExPts,
                            zValues: splitExZ,
                            zOffset: pass1StructureZOffset,
                            roadWidth: exMaxW,
                            railHeight: 0.70,
                            railWidth: 0.18,
                            widths: splitExWArr,
                            skipSideSign: primaryCompeting?.sideSign,
                            skipWithinStartMeters: primaryCompeting != nil ? 2.5 : 0.0,
                            otherElevatedDecks: allElevDecks,
                            selfDeckId: "act_ex"
                        ) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(railData), materialKey: "guardrail", renderingOrder: 0))
                        }
                        if let shadowData = Self.makeElevatedShadowRibbonData(points: splitExPts, zValues: splitExZ, yHeight: -0.15, width: exMaxW * 1.08, widths: splitExWArr.map { $0 * 1.08 }) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(shadowData), materialKey: "shadow", renderingOrder: -5))
                        }
                        addSafeBridgePierItems(to: &renderItems, points: renderRoutePts, zValues: renderRouteZ, allProfiles: allProfiles, pierMaterialKey: "pier")
                    }

                    // Build single C¹ guidance path across splitAppPts -> splitExPts (zero jump at splitIdx)
                    let hasMask = payload.laneCount > 0 && payload.recommendedLaneMask != 0
                    let appRecC = hasMask
                        ? SHJunction3DMath.guidanceCenterOffset(
                            laneCount: payload.laneCount,
                            recommendedLaneMask: payload.recommendedLaneMask,
                            roadWidth: layout.approachWidth,
                            preferredSideSign: layout.exitCenterOffset >= 0.0 ? 1.0 : -1.0
                        )
                        : layout.exitCenterOffset
                    let gAppCum = SHJunction3DMath.cumulativeArcLengths(splitAppPts)
                    let gAppLen = gAppCum.last ?? 0.0
                    var gPts: [CGPoint] = []
                    var gZ: [Float] = []
                    var gWidths: [Float] = []
                    gPts.reserveCapacity(splitAppPts.count + splitExPts.count)
                    gZ.reserveCapacity(splitAppPts.count + splitExPts.count)
                    gWidths.reserveCapacity(splitAppPts.count + splitExPts.count)
                    for i in 0..<splitAppPts.count where i < gAppCum.count && i < splitAppNorms.count && i < splitAppZ.count {
                        let s = gAppCum[i]
                        let ts = max(Float(0.0), gAppLen - 16.0)
                        let u: Float = s <= ts ? 0.0 : min(1.0, max(0.0, (s - ts) / max(1.0, gAppLen - ts)))
                        let lat = appRecC + (layout.exitCenterOffset - appRecC) * (u * u * (3.0 - 2.0 * u))
                        let r = splitAppNorms[i]
                        gPts.append(CGPoint(x: splitAppPts[i].x + CGFloat(r.rx * lat), y: splitAppPts[i].y + CGFloat(r.ry * lat)))
                        gZ.append(splitAppZ[i])
                        gWidths.append(layout.exitWidth)
                    }
                    for i in 1..<splitExPts.count where i < splitExZ.count && i < splitExWArr.count {
                        gPts.append(splitExPts[i])
                        gZ.append(splitExZ[i])
                        gWidths.append(splitExWArr[i])
                    }
                    let gCum = SHJunction3DMath.cumulativeArcLengths(gPts)
                    let gForkS = (splitAppPts.count - 1 < gCum.count) ? gCum[splitAppPts.count - 1] : gAppLen
                    let splitGuideLayout = SHJunctionForkLaneLayout(
                        approachLanes: layout.approachLanes,
                        exitLanes: layout.exitLanes,
                        competingLanes: layout.competingLanes,
                        isSplit: false,
                        approachWidth: layout.approachWidth,
                        exitWidth: layout.exitWidth,
                        competingWidth: layout.competingWidth,
                        exitCenterOffset: 0.0,
                        competingStartOffset: 0.0
                    )
                    guidanceSpec = GuidanceBuildSpec(
                        fullPts: gPts,
                        fullZ: gZ,
                        fullCum: gCum,
                        sFork: gForkS,
                        totalRouteLen: gCum.last ?? 0.0,
                        mainTurnAngleDeg: mainTurnAngleDeg,
                        layout: splitGuideLayout,
                        laneCount: 0,
                        recommendedLaneMask: 0,
                        isDark: isDark,
                        routeGlowHex: routeGlowHex,
                        roadWidths: gWidths,
                        precomputedBandPts: splitGuideTraj.bandPts,
                        precomputedBandZ: splitGuideTraj.bandZ,
                        precomputedBaseBandW: splitGuideTraj.baseBandW,
                        precomputedExitRoadWidth: splitGuideTraj.exitRoadWidth,
                        precomputedChevPeriod: splitGuideTraj.chevPeriod,
                        precomputedSCamOnBand: splitGuideTraj.sCamOnBand
                    )
                } else {
                    let deckTot = plazaDeckCum.last ?? 0.0
                    let deckTransLo = max(Float(0.0), isTurnShrink ? (plazaDeckSFork - 1.5) : (plazaDeckSFork - 9.0))
                    let deckTransHi = min(deckTot, isTurnShrink ? (plazaDeckSFork + 11.0) : (plazaDeckSFork + 9.0))
                    let deckWidthAtArc: (Float) -> Float = { s in
                        if Swift.abs(trueExitWidth - layout.approachWidth) < 0.05 { return layout.approachWidth }
                        if s <= deckTransLo { return layout.approachWidth }
                        if s >= deckTransHi { return trueExitWidth }
                        let u = min(Float(1.0), max(Float(0.0), (s - deckTransLo) / max(Float(1.0), deckTransHi - deckTransLo)))
                        return layout.approachWidth + (trueExitWidth - layout.approachWidth) * (u * u * (3.0 - 2.0 * u))
                    }
                    let deckWidths = plazaDeckCum.map { deckWidthAtArc($0) }

                    // Helper to slice a 3D polyline over [startS, endS] (used for hollow roundabout center island)
                    func slicePolyline3D(points: [CGPoint], zValues: [Float], cum: [Float], startS: Float, endS: Float) -> (pts: [CGPoint], zs: [Float]) {
                        guard points.count >= 2,
                              zValues.count == points.count,
                              cum.count == points.count,
                              startS.isFinite,
                              endS.isFinite,
                              endS > startS + 0.5 else { return ([], []) }
                        var outPts: [CGPoint] = []
                        var outZ: [Float] = []
                        let pS = SHJunction3DMath.samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: startS)
                        outPts.append(CGPoint(x: CGFloat(pS.x), y: CGFloat(pS.y)))
                        outZ.append(pS.z)
                        for i in 0..<points.count where cum[i].isFinite && cum[i] > startS + 0.05 && cum[i] < endS - 0.05 {
                            outPts.append(points[i])
                            outZ.append(zValues[i])
                        }
                        let pE = SHJunction3DMath.samplePolyline3D(points: points, zValues: zValues, cumulativeLengths: cum, atArcMeters: endS)
                        outPts.append(CGPoint(x: CGFloat(pE.x), y: CGFloat(pE.y)))
                        outZ.append(pE.z)
                        return (outPts, outZ)
                    }

                    let useTurnLegs = (rbSys == nil) && (solidPlaza != nil || (rawTurnAngleDeg >= 28.0 && rawTurnAngleDeg <= 142.0 && payload.maneuver != .uTurn))
                    var turnAppLeg: (pts: [CGPoint], zs: [Float], cum: [Float])? = nil
                    var turnExLeg: (pts: [CGPoint], zs: [Float], cum: [Float])? = nil
                    var innerCurbFillet: InnerTurnCurbFilletResult? = nil

                    if useTurnLegs && activeRoutePts.count >= 2 {
                        let rawCut = Self.buildForkSplitPolyline3D(
                            points: activeRoutePts,
                            zValues: rawRouteZ,
                            splitArcMeters: rawSFork,
                            maxStepMeters: 2.0
                        )
                        let sp = rawCut.splitIndex
                        if sp > 0 && sp < rawCut.points.count - 1 && rawCut.zValues.count == rawCut.points.count {
                            let appSim = SHJunction3DMath.simplifyMicroZigzag(points: Array(rawCut.points[0...sp]), zValues: Array(rawCut.zValues[0...sp]))
                            let appFil = SHJunction3DMath.filletPolyline3D(points: appSim.points, zValues: appSim.zValues, minRadius: filletMinRadius, maxAngleStepDeg: 9.0)
                            let appRs = Self.resamplePolyline3D(points: appFil.points, zValues: appFil.zValues, maxStepMeters: 2.0)
                            var appZ = SHJunction3DMath.smoothVerticalProfile(appRs.zValues)
                            if let plaza = solidPlaza {
                                SHJunction3DMath.weldSurfacePolylineToSolidPlaza(points: appRs.points, zValues: &appZ, plaza: plaza)
                            }
                            let appCum = SHJunction3DMath.cumulativeArcLengths(appRs.points)
                            turnAppLeg = (pts: appRs.points, zs: appZ, cum: appCum)

                            let exSim = SHJunction3DMath.simplifyMicroZigzag(points: Array(rawCut.points[sp..<rawCut.points.count]), zValues: Array(rawCut.zValues[sp..<rawCut.zValues.count]))
                            let exFil = SHJunction3DMath.filletPolyline3D(points: exSim.points, zValues: exSim.zValues, minRadius: filletMinRadius, maxAngleStepDeg: 9.0)
                            let exRs = Self.resamplePolyline3D(points: exFil.points, zValues: exFil.zValues, maxStepMeters: 2.0)
                            var exZ = SHJunction3DMath.smoothVerticalProfile(exRs.zValues)
                            if let plaza = solidPlaza {
                                SHJunction3DMath.weldSurfacePolylineToSolidPlaza(points: exRs.points, zValues: &exZ, plaza: plaza)
                            }
                            let exCum = SHJunction3DMath.cumulativeArcLengths(exRs.points)
                            turnExLeg = (pts: exRs.points, zs: exZ, cum: exCum)
                        }
                    }

                    let rbHasClosedLoop = stitchedChains.contains { $0.isRoundabout && $0.isClosedLoop }
                    if let appLeg = turnAppLeg, let exLeg = turnExLeg {
                        // Draw straight-cut approach & exit legs cleanly at uniform widths
                        Self.addPass1BorderItems(
                            to: &renderItems, points: appLeg.pts, zValues: appLeg.zs, width: layout.approachWidth,
                            isDark: isDark, camXY: camXY, pass1MaterialKey: pass1BorderMatKey, roundStartCap: false, roundEndCap: false
                        )
                        if let appDeck = Self.makeRibbonData(
                            points: appLeg.pts, zValues: appLeg.zs, zOffset: 0.120, width: layout.approachWidth,
                            uvRepeatMeters: 18.0, uvVOffsetMeters: 0.0, insetLeft: borderW, insetRight: borderW,
                            minEffectiveWidth: 0.20, roundStartCap: false, roundEndCap: false
                        ) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(appDeck), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                        }
                        Self.addPass1BorderItems(
                            to: &renderItems, points: exLeg.pts, zValues: exLeg.zs, width: trueExitWidth,
                            isDark: isDark, camXY: camXY, pass1MaterialKey: pass1BorderMatKey, roundStartCap: false, roundEndCap: false
                        )
                        if let exDeck = Self.makeRibbonData(
                            points: exLeg.pts, zValues: exLeg.zs, zOffset: 0.120, width: trueExitWidth,
                            uvRepeatMeters: 18.0, uvVOffsetMeters: 0.0, insetLeft: borderW, insetRight: borderW,
                            minEffectiveWidth: 0.20, roundStartCap: false, roundEndCap: false
                        ) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(exDeck), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                        }

                        if !isForkLocallyElevated && Swift.abs(forkZ) < 1.25 && payload.maneuver != .uTurn && rawTurnAngleDeg >= 28.0 && rawTurnAngleDeg <= 142.0 {
                            let signedTurnDeg = SHJunction3DMath.signedTurnDegreesAtFork(points: activeRoutePts, cumulativeLengths: rawRouteCum, sFork: rawSFork)
                            let chainCorridors = stitchedChains.map { (points: $0.points, cum: $0.cum, maxWidth: $0.maxWidth, isElevated: $0.isElevated) }
                            innerCurbFillet = Self.computeAndAddInnerTurnCurbFillet(
                                to: &renderItems,
                                appPts: appLeg.pts,
                                appZ: appLeg.zs,
                                appCum: appLeg.cum,
                                exPts: exLeg.pts,
                                exZ: exLeg.zs,
                                exCum: exLeg.cum,
                                appW: layout.approachWidth,
                                exW: trueExitWidth,
                                signedTurnDeg: signedTurnDeg,
                                solidPlaza: solidPlaza,
                                chainCorridors: chainCorridors,
                                isDark: isDark,
                                camXY: camXY,
                                pass1MaterialKey: pass1BorderMatKey,
                                pureAsphaltMaterialKey: pureAsphaltMatKey,
                                evalZFn: { _, _ in forkZ }
                            )
                        }
                    } else if let rb = rbSys, rbHasClosedLoop {
                        // Hollow roundabout center island: draw pre-ring approach & post-ring exit separately so NO deck cuts across the island
                        let preSlice = slicePolyline3D(points: plazaDeckPts, zValues: plazaDeckZ, cum: plazaDeckCum, startS: 0.0, endS: min(deckTot, rb.sInnerEntry + 3.0))
                        if preSlice.pts.count >= 2 {
                            Self.addPass1BorderItems(
                                to: &renderItems, points: preSlice.pts, zValues: preSlice.zs, width: layout.approachWidth,
                                isDark: isDark, camXY: camXY, pass1MaterialKey: pass1BorderMatKey, roundStartCap: false, roundEndCap: false
                            )
                            if let preDeck = Self.makeRibbonData(
                                points: preSlice.pts, zValues: preSlice.zs, zOffset: 0.120, width: layout.approachWidth,
                                uvRepeatMeters: 18.0, uvVOffsetMeters: 0.0, insetLeft: borderW, insetRight: borderW,
                                minEffectiveWidth: 0.20, roundStartCap: false, roundEndCap: false
                            ) {
                                renderItems.append(PreparedRoadRenderItem(geometry: .mesh(preDeck), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                            }
                        }
                        let postSlice = slicePolyline3D(points: plazaDeckPts, zValues: plazaDeckZ, cum: plazaDeckCum, startS: max(0.0, rb.sInnerExit - 3.0), endS: deckTot)
                        if postSlice.pts.count >= 2 {
                            Self.addPass1BorderItems(
                                to: &renderItems, points: postSlice.pts, zValues: postSlice.zs, width: trueExitWidth,
                                isDark: isDark, camXY: camXY, pass1MaterialKey: pass1BorderMatKey, roundStartCap: false, roundEndCap: false
                            )
                            if let postDeck = Self.makeRibbonData(
                                points: postSlice.pts, zValues: postSlice.zs, zOffset: 0.120, width: trueExitWidth,
                                uvRepeatMeters: 18.0, uvVOffsetMeters: 0.0, insetLeft: borderW, insetRight: borderW,
                                minEffectiveWidth: 0.20, roundStartCap: false, roundEndCap: false
                            ) {
                                renderItems.append(PreparedRoadRenderItem(geometry: .mesh(postDeck), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                            }
                        }
                    } else {
                        Self.addPass1BorderItems(
                            to: &renderItems,
                            points: plazaDeckPts,
                            zValues: plazaDeckZ,
                            width: layout.approachWidth,
                            isDark: isDark,
                            camXY: camXY,
                            pass1MaterialKey: pass1BorderMatKey,
                            widths: deckWidths,
                            normalsOverride: plazaDeckNormals,
                            roundStartCap: false,
                            roundEndCap: false
                        )
                        if let activeDeck = Self.makeRibbonData(
                            points: plazaDeckPts, zValues: plazaDeckZ, zOffset: 0.120,
                            width: layout.approachWidth, uvRepeatMeters: 18.0, uvVOffsetMeters: 0.0,
                            widths: deckWidths, normalsOverride: plazaDeckNormals,
                            insetLeft: borderW, insetRight: borderW, minEffectiveWidth: 0.20,
                            roundStartCap: false, roundEndCap: false
                        ) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(activeDeck), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                        }
                    }

                    // Divided Boulevard U-Turn override: render two distinct parallel carriageways separated by central median
                    if let uA = uTurnAppLeg, let uO = uTurnOppLeg {
                        Self.addPass1BorderItems(
                            to: &renderItems, points: uA.pts, zValues: uA.zs, width: layout.approachWidth,
                            isDark: isDark, camXY: camXY, pass1MaterialKey: pass1BorderMatKey, normalsOverride: uA.normals,
                            roundStartCap: false, roundEndCap: false
                        )
                        if let mUA = Self.makeRibbonData(
                            points: uA.pts, zValues: uA.zs, zOffset: 0.122, width: layout.approachWidth,
                            uvRepeatMeters: 18.0, uvVOffsetMeters: 0.0, normalsOverride: uA.normals,
                            insetLeft: borderW, insetRight: borderW, minEffectiveWidth: 0.20,
                            roundStartCap: false, roundEndCap: false
                        ) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(mUA), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                        }
                        Self.addPass1BorderItems(
                            to: &renderItems, points: uO.pts, zValues: uO.zs, width: trueExitWidth,
                            isDark: isDark, camXY: camXY, pass1MaterialKey: pass1BorderMatKey, normalsOverride: uO.normals,
                            roundStartCap: false, roundEndCap: false
                        )
                        if let mUO = Self.makeRibbonData(
                            points: uO.pts, zValues: uO.zs, zOffset: 0.122, width: trueExitWidth,
                            uvRepeatMeters: 18.0, uvVOffsetMeters: 0.0, normalsOverride: uO.normals,
                            insetLeft: borderW, insetRight: borderW, minEffectiveWidth: 0.20,
                            roundStartCap: false, roundEndCap: false
                        ) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(mUO), materialKey: pureAsphaltMatKey, renderingOrder: 2))
                        }
                    }

                    // Compute single-physical-lane guidance trajectory BEFORE pavement arrows so arrows under the cyan ribbon are suppressed
                    let contGuideTraj = Self.computeGuidanceTrajectory(
                        isSplit: false,
                        splitAppPts: [],
                        splitAppZ: [],
                        splitAppNorms: [],
                        splitExPts: [],
                        splitExZ: [],
                        splitExWArr: [],
                        fullPts: fullPts,
                        fullZ: fullZ,
                        fullCum: fullCum,
                        sFork: sFork,
                        totalRouteLen: totalRouteLen,
                        mainTurnAngleDeg: mainTurnAngleDeg,
                        layout: layout,
                        trueExitLanes: trueExitLanes,
                        trueExitWidth: trueExitWidth,
                        laneCount: payload.laneCount,
                        recommendedLaneMask: payload.recommendedLaneMask,
                        arrowMasks: payload.laneArrowMasks,
                        maneuver: payload.maneuver,
                        rbSys: rbSys,
                        innerCurbFillet: innerCurbFillet,
                        turnAppLeg: turnAppLeg,
                        turnExLeg: turnExLeg,
                        rawPts: activeRoutePts,
                        rawZ: rawRouteZ,
                        rawCum: rawRouteCum,
                        rawSFork: rawSFork,
                        camXY: camXY,
                        appTwoWaySpec: appTwoWaySpec,
                        exitTwoWaySpec: exitTwoWaySpec,
                        uTurnAppLeg: uTurnAppLeg.map { ($0.pts, $0.zs, $0.cum) },
                        uTurnOppLeg: uTurnOppLeg.map { ($0.pts, $0.zs, $0.cum) },
                        solidPlaza: solidPlaza
                    )

                    func addActiveLegMarkingsAndFlow(
                        legPts: [CGPoint],
                        legZ: [Float],
                        legNorms: [(rx: Float, ry: Float)]?,
                        sStart: Float,
                        sEnd: Float,
                        dirLanes: Int,
                        roadW: Float,
                        twSpec: SHJunction3DMath.UndividedTwoWayLayout?,
                        isApproachLeg: Bool,
                        hasKnownLanes: Bool,
                        explicitArrowsDone: Bool
                    ) {
                        guard sEnd > sStart + 1.5 else { return }
                        if let tw = twSpec, tw.isDividedCenter, let yLat = tw.yellowCenterLat {
                            Self.addDoubleYellowDividerItems(
                                to: &renderItems,
                                materials: &materials,
                                points: legPts,
                                zValues: legZ,
                                centerLat: Float(yLat),
                                startArc: sStart,
                                endArc: sEnd,
                                isDark: isDark,
                                camXY: camXY,
                                normalsOverride: legNorms,
                                exclusionQuad: plazaExclQuad,
                                exclusionCorridors: connectedCrossCorridors,
                                ignoreParallelCorridors: true
                            )
                            if hasKnownLanes && tw.totalLanes >= 3 {
                                Self.addLaneDividerDashItems(
                                    to: &renderItems,
                                    materials: &materials,
                                    points: legPts,
                                    zValues: legZ,
                                    lanes: tw.totalLanes,
                                    startArc: sStart,
                                    endArc: sEnd,
                                    isDark: isDark,
                                    camXY: camXY,
                                    normalsOverride: legNorms,
                                    exclusionQuad: plazaExclQuad,
                                    exclusionQuadMargin: 1.3,
                                    exclusionCorridors: connectedCrossCorridors,
                                    skipDivIdx: tw.oppLanes,
                                    laneWidthOverride: Float(tw.laneWidth),
                                    ignoreParallelCorridors: true
                                )
                            }
                            if shouldDrawPavementArrows {
                                Self.addDirectionalFlowArrowItems(
                                    to: &renderItems,
                                    materials: &materials,
                                    points: legPts,
                                    zValues: legZ,
                                    totalLanes: tw.totalLanes,
                                    oppLanes: tw.oppLanes,
                                    roadWidth: Float(tw.deckWidth),
                                    startArc: isApproachLeg ? (sStart + 3.0) : (sStart + 5.5),
                                    endArc: max(sStart + 4.0, sEnd - 2.5),
                                    isDark: isDark,
                                    camXY: camXY,
                                    exclusionQuad: plazaExclQuad,
                                    exclusionCorridors: connectedCrossCorridors,
                                    guidanceBandPts: contGuideTraj.bandPts,
                                    guidanceHalfClear: contGuideTraj.baseBandW * 0.5 + 0.65,
                                    arrowTip: contGuideTraj.bandPts.last,
                                    skipForwardLanes: explicitArrowsDone
                                )
                            }
                        } else {
                            let effLanes = twSpec?.totalLanes ?? dirLanes
                            let effLW = roadW / Float(max(1, effLanes))
                            if hasKnownLanes && effLanes >= 2 && sEnd > sStart + 2.5 {
                                Self.addLaneDividerDashItems(
                                    to: &renderItems,
                                    materials: &materials,
                                    points: legPts,
                                    zValues: legZ,
                                    lanes: effLanes,
                                    startArc: sStart,
                                    endArc: sEnd,
                                    isDark: isDark,
                                    camXY: camXY,
                                    normalsOverride: legNorms,
                                    exclusionQuad: plazaExclQuad,
                                    exclusionQuadMargin: 1.3,
                                    exclusionCorridors: connectedCrossCorridors,
                                    laneWidthOverride: effLW,
                                    ignoreParallelCorridors: true
                                )
                            }
                            if shouldDrawPavementArrows && !explicitArrowsDone {
                                Self.addDirectionalFlowArrowItems(
                                    to: &renderItems,
                                    materials: &materials,
                                    points: legPts,
                                    zValues: legZ,
                                    totalLanes: effLanes,
                                    oppLanes: 0,
                                    roadWidth: roadW,
                                    startArc: isApproachLeg ? (sStart + 3.0) : (sStart + 6.0),
                                    endArc: max(sStart + 4.0, sEnd - 2.5),
                                    isDark: isDark,
                                    camXY: camXY,
                                    exclusionQuad: plazaExclQuad,
                                    exclusionCorridors: connectedCrossCorridors,
                                    guidanceBandPts: contGuideTraj.bandPts,
                                    guidanceHalfClear: contGuideTraj.baseBandW * 0.5 + 0.65,
                                    arrowTip: contGuideTraj.bandPts.last
                                )
                            }
                        }
                    }

                    let hasKnownAppDashLanes = hasKnownLaneData && layout.approachLanes >= 2
                    let hasKnownExitDashLanes = explicitExitSegLanes >= 2
                    var arrowStopS = max(Float(0.0), min(plazaDeckSFork - 3.5, deckTransLo - 1.0))
                    if let quad = plazaExclQuad {
                        var sc = max(Float(0.0), plazaDeckSFork - 36.0)
                        while sc <= plazaDeckSFork {
                            let sm = SHJunction3DMath.samplePolyline3D(points: plazaDeckPts, zValues: plazaDeckZ, cumulativeLengths: plazaDeckCum, atArcMeters: sc)
                            if SHJunction3DMath.pointInOrNearConvexQuad(CGPoint(x: CGFloat(sm.x), y: CGFloat(sm.y)), quad: quad, margin: 0.8) {
                                arrowStopS = min(arrowStopS, max(Float(0.0), sc - 0.8))
                                break
                            }
                            sc += 1.0
                        }
                    }
                    if let tA = turnAppLeg, let tE = turnExLeg {
                        let aTot = tA.cum.last ?? 0.0
                        let tArrowStopS = max(Float(0.0), aTot - max(Float(4.0), trueExitWidth * 0.5 + 1.5))
                        if shouldDrawPavementArrows && rbSys == nil {
                            Self.addPavementLaneArrowItems(
                                to: &renderItems, materials: &materials, points: tA.pts, zValues: tA.zs,
                                lanes: layout.approachLanes, twoWaySpec: appTwoWaySpec,
                                recommendedLaneMask: effectiveApproachRecMask, arrowMasks: payload.laneArrowMasks,
                                sCam: max(0.0, aTot - 30.0), stopS: tArrowStopS, isDark: isDark, camXY: camXY,
                                roadWidthAtS: { _ in layout.approachWidth },
                                exclusionQuad: plazaExclQuad, exclusionCorridors: connectedCrossCorridors,
                                guidanceBandPts: contGuideTraj.bandPts, guidanceHalfClear: contGuideTraj.baseBandW * 0.5 + 0.58
                            )
                        }
                        let preDashEnd = max(Float(0.0), aTot - max(Float(3.5), trueExitWidth * 0.5 + 1.2))
                        addActiveLegMarkingsAndFlow(legPts: tA.pts, legZ: tA.zs, legNorms: nil, sStart: 0.0, sEnd: preDashEnd, dirLanes: layout.approachLanes, roadW: layout.approachWidth, twSpec: appTwoWaySpec, isApproachLeg: true, hasKnownLanes: hasKnownAppDashLanes, explicitArrowsDone: shouldDrawPavementArrows && rbSys == nil)
                        let eTot = tE.cum.last ?? 0.0
                        let postDashStart = max(Float(4.5), layout.approachWidth * 0.5 + 1.5)
                        addActiveLegMarkingsAndFlow(legPts: tE.pts, legZ: tE.zs, legNorms: nil, sStart: postDashStart, sEnd: eTot, dirLanes: trueExitLanes, roadW: trueExitWidth, twSpec: exitTwoWaySpec, isApproachLeg: false, hasKnownLanes: hasKnownExitDashLanes, explicitArrowsDone: false)
                    } else if let uA = uTurnAppLeg, let uO = uTurnOppLeg {
                        let aTot = uA.cum.last ?? 0.0
                        let uArrowStopS = max(Float(0.0), aTot - 3.5)
                        if shouldDrawPavementArrows && rbSys == nil {
                            Self.addPavementLaneArrowItems(
                                to: &renderItems, materials: &materials, points: uA.pts, zValues: uA.zs,
                                lanes: layout.approachLanes,
                                recommendedLaneMask: effectiveApproachRecMask, arrowMasks: payload.laneArrowMasks,
                                sCam: max(0.0, aTot - 30.0), stopS: uArrowStopS, isDark: isDark, camXY: camXY,
                                normalsOverride: uA.normals, roadWidthAtS: { _ in layout.approachWidth },
                                exclusionQuad: plazaExclQuad, exclusionCorridors: connectedCrossCorridors,
                                guidanceBandPts: contGuideTraj.bandPts, guidanceHalfClear: contGuideTraj.baseBandW * 0.5 + 0.58
                            )
                        }
                        addActiveLegMarkingsAndFlow(legPts: uA.pts, legZ: uA.zs, legNorms: uA.normals, sStart: 0.0, sEnd: uArrowStopS, dirLanes: layout.approachLanes, roadW: layout.approachWidth, twSpec: nil, isApproachLeg: true, hasKnownLanes: hasKnownAppDashLanes, explicitArrowsDone: shouldDrawPavementArrows && rbSys == nil)
                        let oTot = uO.cum.last ?? 0.0
                        addActiveLegMarkingsAndFlow(legPts: uO.pts, legZ: uO.zs, legNorms: uO.normals, sStart: 3.0, sEnd: oTot, dirLanes: trueExitLanes, roadW: trueExitWidth, twSpec: nil, isApproachLeg: false, hasKnownLanes: hasKnownExitDashLanes, explicitArrowsDone: false)
                    } else {
                        if shouldDrawPavementArrows && rbSys == nil {
                            Self.addPavementLaneArrowItems(
                                to: &renderItems,
                                materials: &materials,
                                points: plazaDeckPts,
                                zValues: plazaDeckZ,
                                lanes: layout.approachLanes,
                                twoWaySpec: appTwoWaySpec,
                                recommendedLaneMask: effectiveApproachRecMask,
                                arrowMasks: payload.laneArrowMasks,
                                sCam: max(0.0, plazaDeckSFork - 30.0),
                                stopS: arrowStopS,
                                isDark: isDark,
                                camXY: camXY,
                                normalsOverride: plazaDeckNormals,
                                roadWidthAtS: deckWidthAtArc,
                                exclusionQuad: plazaExclQuad,
                                exclusionCorridors: connectedCrossCorridors,
                                guidanceBandPts: contGuideTraj.bandPts,
                                guidanceHalfClear: contGuideTraj.baseBandW * 0.5 + 0.58
                            )
                        }
                        let pauseAtCenter = (solidPlaza != nil) || (rbSys != nil) || !connectedCrossCorridors.isEmpty || rawTurnAngleDeg >= 25.0 || Swift.abs(trueExitWidth - layout.approachWidth) > 0.1 || ((appTwoWaySpec != nil) != (exitTwoWaySpec != nil))
                        let preDashEnd: Float = rbSys.map { max(0.0, $0.sInnerEntry - 3.0) } ?? (pauseAtCenter ? max(0.0, deckTransLo - 2.0) : deckTot)
                        addActiveLegMarkingsAndFlow(legPts: plazaDeckPts, legZ: plazaDeckZ, legNorms: plazaDeckNormals, sStart: 0.0, sEnd: preDashEnd, dirLanes: layout.approachLanes, roadW: layout.approachWidth, twSpec: appTwoWaySpec, isApproachLeg: true, hasKnownLanes: hasKnownAppDashLanes, explicitArrowsDone: shouldDrawPavementArrows && rbSys == nil)
                        let postDashStart: Float = rbSys.map { min(deckTot, $0.sInnerExit + 3.0) } ?? min(deckTot, deckTransHi + 1.5)
                        if pauseAtCenter && deckTot > postDashStart + 2.0 {
                            addActiveLegMarkingsAndFlow(legPts: plazaDeckPts, legZ: plazaDeckZ, legNorms: plazaDeckNormals, sStart: postDashStart, sEnd: deckTot, dirLanes: trueExitLanes, roadW: trueExitWidth, twSpec: exitTwoWaySpec, isApproachLeg: false, hasKnownLanes: hasKnownExitDashLanes, explicitArrowsDone: false)
                        }
                    }
                    if shouldDrawPavementArrows {
                        for ch in stitchedChains where !liftedChainIds.contains(ch.id) && ch.points.count >= 2 && ch.dominantLanes >= 1 {
                            let dividedTw = ch.twoWaySpec.flatMap { $0.isDividedCenter ? $0 : nil }
                            let effLanes = dividedTw?.totalLanes ?? ch.dominantLanes
                            let effOpp = dividedTw?.oppLanes ?? 0
                            Self.addDirectionalFlowArrowItems(
                                to: &renderItems,
                                materials: &materials,
                                points: ch.points,
                                zValues: ch.zValues,
                                totalLanes: effLanes,
                                oppLanes: effOpp,
                                roadWidth: ch.maxWidth,
                                startArc: 9.0,
                                endArc: max(10.0, (ch.cum.last ?? 0.0) - 5.0),
                                isDark: isDark,
                                camXY: camXY,
                                maxCamDist: ch.isRoundabout ? 162.0 : 92.0,
                                exclusionQuad: plazaExclQuad,
                                guidanceBandPts: contGuideTraj.bandPts,
                                guidanceHalfClear: contGuideTraj.baseBandW * 0.5 + 0.70,
                                arrowTip: contGuideTraj.bandPts.last
                            )
                        }
                    }
                    if routeElevated {
                        if let slabData = Self.makeDeckSideSkirtData(points: plazaDeckPts, zValues: plazaDeckZ, zOffset: pass1StructureZOffset, width: layout.approachWidth, thickness: 0.65, widths: deckWidths, otherElevatedDecks: allElevDecks, selfDeckId: "act_full") {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(slabData), materialKey: "girder", renderingOrder: 0))
                        }
                        if let railData = Self.makeDualGuardrailData(
                            points: plazaDeckPts, zValues: plazaDeckZ, zOffset: pass1StructureZOffset,
                            roadWidth: layout.approachWidth, railHeight: 0.70, railWidth: 0.18,
                            widths: deckWidths, otherElevatedDecks: allElevDecks, selfDeckId: "act_full"
                        ) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(railData), materialKey: "guardrail", renderingOrder: 0))
                        }
                        if let shadowData = Self.makeElevatedShadowRibbonData(points: plazaDeckPts, zValues: plazaDeckZ, yHeight: -0.15, width: layout.approachWidth * 1.08, widths: deckWidths.map { $0 * 1.08 }) {
                            renderItems.append(PreparedRoadRenderItem(geometry: .mesh(shadowData), materialKey: "shadow", renderingOrder: -5))
                        }
                        addSafeBridgePierItems(to: &renderItems, points: plazaDeckPts, zValues: plazaDeckZ, allProfiles: allProfiles, pierMaterialKey: "pier")
                    }

                    let contLayout = SHJunctionForkLaneLayout(
                        approachLanes: layout.approachLanes,
                        exitLanes: trueExitLanes,
                        competingLanes: layout.competingLanes,
                        isSplit: false,
                        approachWidth: layout.approachWidth,
                        exitWidth: trueExitWidth,
                        competingWidth: layout.competingWidth,
                        exitCenterOffset: 0.0,
                        competingStartOffset: 0.0
                    )
                    guidanceSpec = GuidanceBuildSpec(
                        fullPts: fullPts,
                        fullZ: fullZ,
                        fullCum: fullCum,
                        sFork: sFork,
                        totalRouteLen: totalRouteLen,
                        mainTurnAngleDeg: mainTurnAngleDeg,
                        layout: contLayout,
                        laneCount: payload.laneCount,
                        recommendedLaneMask: payload.recommendedLaneMask,
                        isDark: isDark,
                        routeGlowHex: routeGlowHex,
                        roadWidths: fullCum.map { contWidthAtArc($0) },
                        precomputedBandPts: contGuideTraj.bandPts,
                        precomputedBandZ: contGuideTraj.bandZ,
                        precomputedBaseBandW: contGuideTraj.baseBandW,
                        precomputedExitRoadWidth: contGuideTraj.exitRoadWidth,
                        precomputedChevPeriod: contGuideTraj.chevPeriod,
                        precomputedSCamOnBand: contGuideTraj.sCamOnBand
                    )
                }
            }
            guard !Task.isCancelled else {
                return nil
            }
            return PreparedRoadScenePlan(
                generation: generation,
                roadSignature: roadSignature,
                pose: pose,
                groundY: groundY,
                materials: materials,
                items: renderItems,
                skyImage: SendableImageBox(image: skyImage),
                guidanceSpec: guidanceSpec,
                isRoundabout: (rbSys != nil) || isRoundaboutManeuver
            )
        }

        /// Builds a C¹ tangent-continuous competing fork anchored seamlessly at `sFork` with zero step/gap,
        /// Builds a C¹ Cubic Hermite lane-aligned competing fork anchored seamlessly at `sFork` with zero step/gap,
        /// avoiding double-shifting and applying smooth monotonic V-separation (`minDesiredGap = 1.6m`) against `activeExitPts`.
        private static func buildSeamlessCompetingFork(
            rawPoints: [CGPoint],
            rawZ: [Float],
            activeExitPts: [CGPoint],
            activeExitZ: [Float],
            activeExitWidths: [Float]?,
            forkPos: CGPoint,
            forkZ: Float,
            rFork: (rx: Float, ry: Float),
            rawRoutePts: [CGPoint],
            rawRouteCum: [Float],
            rawSFork: Float,
            compSide: Float,
            compLanes: Int,
            exitLanes: Int,
            compStartLat: Float,
            exitWidth: Float,
            isOneLaneExpansion: Bool,
            isRoundaboutBranch: Bool = false
        ) -> (points: [CGPoint], zValues: [Float], widths: [Float], nominalWidth: Float)? {
            guard rawPoints.count >= 2, rawZ.count == rawPoints.count,
                  activeExitPts.count >= 2, rawRoutePts.count >= 2, rawRouteCum.count == rawRoutePts.count,
                  rawSFork.isFinite else {
                return nil
            }

            // 1. Trim away any portion behind rawSFork so competing branch never stabs back into approach
            var projS: [Float] = []
            projS.reserveCapacity(rawPoints.count)
            for pt in rawPoints {
                projS.append(SHJunction3DMath.projectPointOntoPolyline(pt, polyline: rawRoutePts, cumulativeLengths: rawRouteCum).arcMeters)
            }

            var trimmedPts: [CGPoint] = []
            var trimmedZ: [Float] = []
            var crossedFork = false
            for i in 0..<rawPoints.count {
                if !crossedFork {
                    if projS[i] >= rawSFork {
                        if i > 0 && projS[i - 1] < rawSFork {
                            let denom = projS[i] - projS[i - 1]
                            let t: Float = denom > 1e-4 ? min(1.0, max(0.0, (rawSFork - projS[i - 1]) / denom)) : 0.0
                            let px = rawPoints[i - 1].x + (rawPoints[i].x - rawPoints[i - 1].x) * CGFloat(t)
                            let py = rawPoints[i - 1].y + (rawPoints[i].y - rawPoints[i - 1].y) * CGFloat(t)
                            let pz = rawZ[i - 1] + (rawZ[i] - rawZ[i - 1]) * t
                            trimmedPts.append(CGPoint(x: px, y: py))
                            trimmedZ.append(pz)
                        }
                        trimmedPts.append(rawPoints[i])
                        trimmedZ.append(rawZ[i])
                        crossedFork = true
                    }
                } else {
                    trimmedPts.append(rawPoints[i])
                    trimmedZ.append(rawZ[i])
                }
            }
            guard trimmedPts.count >= 2 else { return nil }

            let compW = Float(max(1, min(6, compLanes))) * SHJunction3DMath.standardLaneWidthMeters
            // Collapse short (< 18m) diverging stub kinks (#040 忠孝橋)
            var cleanTrimPts: [CGPoint] = [trimmedPts[0]]
            var cleanTrimZ: [Float] = [trimmedZ[0]]
            if trimmedPts.count >= 3 {
                for i in 1..<(trimmedPts.count - 1) {
                    let prev = cleanTrimPts[cleanTrimPts.count - 1]
                    let curr = trimmedPts[i]
                    let next = trimmedPts[i + 1]
                    let l0 = Float(hypot(curr.x - prev.x, curr.y - prev.y))
                    let l1 = Float(hypot(next.x - curr.x, next.y - curr.y))
                    let chx = Float(next.x - prev.x), chy = Float(next.y - prev.y)
                    let chL = hypot(chx, chy)
                    let perpDev: Float = chL > 0.5 ? Swift.abs(Float(curr.x - prev.x) * (-chy / chL) + Float(curr.y - prev.y) * (chx / chL)) : 0.0
                    if l0 < 18.0 && l1 > 12.0 && perpDev < 2.2 { continue }
                    cleanTrimPts.append(curr)
                    cleanTrimZ.append(trimmedZ[i])
                }
            }
            cleanTrimPts.append(trimmedPts[trimmedPts.count - 1])
            cleanTrimZ.append(trimmedZ[trimmedZ.count - 1])
            let simTrim = SHJunction3DMath.simplifyMicroZigzag(points: cleanTrimPts, zValues: cleanTrimZ)
            let filleted = SHJunction3DMath.filletPolyline3D(
                points: simTrim.points,
                zValues: simTrim.zValues,
                minRadius: max(12.0, compW * 0.5 + 4.5),
                maxAngleStepDeg: 6.5,
                adaptiveGentle: true
            )
            let resampled = resamplePolyline3D(points: filleted.points, zValues: filleted.zValues, maxStepMeters: 2.0)
            let basePts = resampled.points
            let baseZ = resampled.zValues
            let baseCum = SHJunction3DMath.cumulativeArcLengths(basePts)
            guard basePts.count >= 2, let branchLen = baseCum.last, branchLen >= 4.0 else {
                return nil
            }

            let rForkLen = max(Float(1e-4), hypot(rFork.rx, rFork.ry))
            let forkTx = -rFork.ry / rForkLen
            let forkTy = rFork.rx / rForkLen
            let blendCap: Float = isRoundaboutBranch ? min(10.0, max(4.0, branchLen * 0.35)) : 28.0
            let aligned = SHJunction3DMath.buildHermiteAlignedBranch(
                basePoints: basePts,
                baseZ: baseZ,
                forkPos: forkPos,
                forkZ: forkZ,
                rFork: rFork,
                startLat: compStartLat,
                sideSign: compSide,
                blendCap: blendCap,
                skipResidual: isOneLaneExpansion || isRoundaboutBranch
            )

            var blendedPts = aligned.points
            var blendedZ = aligned.zValues
            var widths: [Float] = []
            widths.reserveCapacity(blendedPts.count)
            let alignedCum = SHJunction3DMath.cumulativeArcLengths(blendedPts)
            for k in 0..<blendedPts.count {
                let d = alignedCum[k]
                let wK: Float
                if isOneLaneExpansion {
                    let uExp = min(Float(1.0), max(Float(0.0), d / 12.0))
                    let smoothExp = uExp * uExp * (3.0 - 2.0 * uExp)
                    wK = 0.30 + (compW - 0.30) * smoothExp
                    let extraOut = (wK - 0.30) * 0.5
                    blendedPts[k] = CGPoint(
                        x: blendedPts[k].x + CGFloat(rFork.rx * compSide * extraOut),
                        y: blendedPts[k].y + CGFloat(rFork.ry * compSide * extraOut)
                    )
                } else {
                    wK = compW
                }
                widths.append(wK)
            }

            // 4. Measure clear edge-to-edge gap against Hermite-aligned activeExitPts (exitCenterOffset == 0)
            let exCum = SHJunction3DMath.cumulativeArcLengths(activeExitPts)
            let blendedCum = SHJunction3DMath.cumulativeArcLengths(blendedPts)
            let blendedLen = blendedCum.last ?? branchLen
            let dProbe = min(blendedLen, 34.0)

            var clearGaps: [Float] = []
            var actRights: [(rx: Float, ry: Float)] = []
            clearGaps.reserveCapacity(blendedPts.count)
            actRights.reserveCapacity(blendedPts.count)

            var naturalGap34: Float = 0.0
            var bestProbeDelta: Float = .greatestFiniteMagnitude

            for k in 0..<blendedPts.count {
                let pt = blendedPts[k]
                let proj = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: activeExitPts, cumulativeLengths: exCum)
                let actSample = SHJunction3DMath.samplePolyline3D(
                    points: activeExitPts,
                    zValues: activeExitZ,
                    cumulativeLengths: exCum,
                    atArcMeters: proj.arcMeters
                )
                let rx = actSample.ty
                let ry = -actSample.tx
                var exWk = exitWidth
                if let exWArr = activeExitWidths, exWArr.count == exCum.count, exCum.count >= 2 {
                    for j in 0..<(exCum.count - 1) {
                        if proj.arcMeters <= exCum[j + 1] || j == exCum.count - 2 {
                            let sp = exCum[j + 1] - exCum[j]
                            let t: Float = sp > 1e-4 ? min(1.0, max(0.0, (proj.arcMeters - exCum[j]) / sp)) : 0.0
                            exWk = exWArr[j] + (exWArr[j + 1] - exWArr[j]) * t
                            break
                        }
                    }
                }
                let signedDist = ((Float(pt.x) - actSample.x) * rx + (Float(pt.y) - actSample.y) * ry) * compSide
                let clearGap = signedDist - (exWk * 0.5 + widths[k] * 0.5)
                clearGaps.append(clearGap)
                actRights.append((rx, ry))

                let probeDelta = Swift.abs(blendedCum[k] - dProbe)
                if probeDelta < bestProbeDelta {
                    bestProbeDelta = probeDelta
                    naturalGap34 = clearGap
                }
            }

            let minDesiredGap: Float = 1.6
            let rawTargetMinGap: Float = max(0.0, minDesiredGap - max(0.0, naturalGap34))
            let targetMinGap: Float = isRoundaboutBranch ? min(rawTargetMinGap, 1.4) : rawTargetMinGap

            for k in 1..<blendedPts.count {
                let d = blendedCum[k]
                let uSep = min(Float(1.0), max(Float(0.0), d / 36.0))
                let smoothSep = uSep * uSep * (3.0 - 2.0 * uSep)
                let tuckAllowance: Float = {
                    guard isOneLaneExpansion else { return 0.0 }
                    let uExp = min(Float(1.0), max(Float(0.0), d / 12.0))
                    let smoothExp = uExp * uExp * (3.0 - 2.0 * uExp)
                    return 0.30 * (1.0 - smoothExp)
                }()
                let rawAntiOverlap = max(0.0, -(clearGaps[k] + tuckAllowance))
                let antiOverlapPush: Float = isRoundaboutBranch ? min(2.6, rawAntiOverlap) : rawAntiOverlap
                let push = antiOverlapPush + targetMinGap * smoothSep
                if push > 1e-4 {
                    let r = actRights[k]
                    blendedPts[k] = CGPoint(
                        x: blendedPts[k].x + CGFloat(r.rx * compSide * push),
                        y: blendedPts[k].y + CGFloat(r.ry * compSide * push)
                    )
                }
            }

            // 4B. Trim rollback tails (> 85° for general ramps/forks; 128° + >= 18m arc guard for roundabout rings).
            let trimCount = SHJunction3DMath.trimCompetingForkRollbackCount(
                points: blendedPts,
                forkTangentX: forkTx,
                forkTangentY: forkTy,
                isRoundaboutBranch: isRoundaboutBranch
            )
            if trimCount < blendedPts.count {
                blendedPts = Array(blendedPts.prefix(trimCount))
                blendedZ = Array(blendedZ.prefix(trimCount))
                widths = Array(widths.prefix(trimCount))
            }

            // 5. 3-pass 3-point XY smoothing on interior vertices k = 2 ..< count - 1
            if blendedPts.count >= 4 {
                for _ in 0..<3 {
                    var nextPts = blendedPts
                    for k in 2..<(blendedPts.count - 1) {
                        let prev = blendedPts[k - 1]
                        let curr = blendedPts[k]
                        let next = blendedPts[k + 1]
                        nextPts[k] = CGPoint(
                            x: 0.25 * prev.x + 0.50 * curr.x + 0.25 * next.x,
                            y: 0.25 * prev.y + 0.50 * curr.y + 0.25 * next.y
                        )
                    }
                    blendedPts = nextPts
                }
            }

            return (blendedPts, blendedZ, widths, compW)
        }

        private struct ComputedGuidanceTrajectory: Sendable {
            let bandPts: [CGPoint]
            let bandZ: [Float]
            let baseBandW: Float
            let exitRoadWidth: Float
            let chevPeriod: Float
            let sCamOnBand: Float
        }

        private static func computeGuidanceTrajectory(
            isSplit: Bool,
            splitAppPts: [CGPoint],
            splitAppZ: [Float],
            splitAppNorms: [(rx: Float, ry: Float)],
            splitExPts: [CGPoint],
            splitExZ: [Float],
            splitExWArr: [Float],
            fullPts: [CGPoint],
            fullZ: [Float],
            fullCum: [Float],
            sFork: Float,
            totalRouteLen: Float,
            mainTurnAngleDeg: Float,
            layout: SHJunctionForkLaneLayout,
            trueExitLanes: Int,
            trueExitWidth: Float,
            laneCount: UInt8,
            recommendedLaneMask: UInt8,
            arrowMasks: [UInt16]?,
            maneuver: SHManeuverKind,
            rbSys: SHJunction3DMath.RoundaboutSystemSpec?,
            innerCurbFillet: InnerTurnCurbFilletResult?,
            turnAppLeg: (pts: [CGPoint], zs: [Float], cum: [Float])?,
            turnExLeg: (pts: [CGPoint], zs: [Float], cum: [Float])?,
            rawPts: [CGPoint],
            rawZ: [Float],
            rawCum: [Float],
            rawSFork: Float,
            camXY: CGPoint,
            appTwoWaySpec: SHJunction3DMath.UndividedTwoWayLayout? = nil,
            exitTwoWaySpec: SHJunction3DMath.UndividedTwoWayLayout? = nil,
            uTurnAppLeg: (pts: [CGPoint], zs: [Float], cum: [Float])? = nil,
            uTurnOppLeg: (pts: [CGPoint], zs: [Float], cum: [Float])? = nil,
            solidPlaza: SHJunction3DMath.CompoundSolidPlazaSpec? = nil
        ) -> ComputedGuidanceTrajectory {
            let baseBandW = SHJunction3DMath.narrowGuidanceRibbonWidth(
                laneWidth: SHJunction3DMath.standardLaneWidthMeters,
                recommendedLaneCount: 1,
                exitWidth: trueExitWidth
            )
            let chevPeriod: Float = (rbSys != nil) ? 12.0 : 9.0
            let signedTurn = fullPts.count >= 2
                ? SHJunction3DMath.signedTurnDegreesAtFork(points: fullPts, cumulativeLengths: fullCum, sFork: sFork)
                : 0.0
            let turnSideSign: Float = {
                switch maneuver {
                case .slightRight, .turnRight, .sharpRight, .enterRamp:
                    return 1.0
                case .slightLeft, .turnLeft, .sharpLeft, .enterRampLeft, .uTurn, .twoStageLeftTurn:
                    return -1.0
                default:
                    if Swift.abs(signedTurn) >= 12.0 {
                        return signedTurn > 0.0 ? 1.0 : -1.0
                    }
                    return 0.0
                }
            }()

            let hasKnownLaneData = SHJunction3DMath.shouldDrawLaneDividers(payloadLaneCount: laneCount)
            let hasExplicitLaneGuidance = hasKnownLaneData || recommendedLaneMask != 0 || !(arrowMasks?.isEmpty ?? true)

            // 1. Split Y-Fork: single physical lane on approach -> single physical lane on exit
            //    When real lane data is absent (D-10 / Gate 1 C3), center on the forward carriageway
            //    (NEVER on double-yellow centerline) and widen the smooth transition window to 28m.
            if isSplit && splitAppPts.count >= 2 && splitExPts.count >= 2 {
                let appLat: Float
                let exLat: Float
                if hasExplicitLaneGuidance {
                    let appSideSign: Float = layout.exitCenterOffset >= 0.0 ? 1.0 : -1.0
                    let appLaneIdx = SHJunction3DMath.pickSinglePhysicalLaneIndex(
                        laneCount: layout.approachLanes,
                        recommendedLaneMask: recommendedLaneMask,
                        arrowMasks: arrowMasks,
                        turnBiasSign: appSideSign
                    )
                    appLat = SHJunction3DMath.singlePhysicalLaneOffset(
                        laneCount: layout.approachLanes,
                        laneIdx: appLaneIdx,
                        roadWidth: layout.approachWidth
                    )
                    let exLanes = max(1, layout.exitLanes)
                    let exLaneIdx: Int = {
                        if exLanes <= 1 { return 0 }
                        let exLaneW = layout.exitWidth / Float(exLanes)
                        guard exLaneW > 0.1 else { return 0 }
                        let relLat = appLat - layout.exitCenterOffset
                        let ratio = relLat / exLaneW + Float(exLanes) * 0.5 - 0.5
                        guard ratio.isFinite else { return 0 }
                        let clampedRatio = max(Float(0.0), min(Float(exLanes - 1), ratio))
                        return Int(round(clampedRatio))
                    }()
                    exLat = SHJunction3DMath.singlePhysicalLaneOffset(
                        laneCount: exLanes,
                        laneIdx: exLaneIdx,
                        roadWidth: layout.exitWidth
                    )
                } else {
                    appLat = SHJunction3DMath.forwardCarriagewayCenterOffset(
                        deckWidth: layout.approachWidth,
                        twoWaySpec: appTwoWaySpec
                    )
                    exLat = SHJunction3DMath.forwardCarriagewayCenterOffset(
                        deckWidth: layout.exitWidth,
                        twoWaySpec: exitTwoWaySpec
                    )
                }
                let appCum = SHJunction3DMath.cumulativeArcLengths(splitAppPts)
                let appLen = appCum.last ?? 0.0
                var pts: [CGPoint] = []
                var zs: [Float] = []
                let targetAppEndLat = layout.exitCenterOffset + exLat
                let transitionWindow: Float = hasExplicitLaneGuidance ? 16.0 : 28.0
                for i in 0..<splitAppPts.count where i < appCum.count && i < splitAppZ.count {
                    let s = appCum[i]
                    let ts = max(Float(0.0), appLen - transitionWindow)
                    let u: Float = s <= ts ? 0.0 : min(1.0, max(0.0, (s - ts) / max(1.0, appLen - ts)))
                    let lat = appLat + (targetAppEndLat - appLat) * (u * u * (3.0 - 2.0 * u))
                    let n = i < splitAppNorms.count ? splitAppNorms[i] : (rx: Float(1.0), ry: Float(0.0))
                    pts.append(CGPoint(x: splitAppPts[i].x + CGFloat(n.rx * lat), y: splitAppPts[i].y + CGFloat(n.ry * lat)))
                    zs.append(splitAppZ[i])
                }
                let exNorms = Self.computeMiteredNormals(splitExPts)
                let exCum = SHJunction3DMath.cumulativeArcLengths(splitExPts)
                let maxExS = min(exCum.last ?? 0.0, 28.0)
                for i in 1..<splitExPts.count where i < splitExZ.count {
                    if i < exCum.count && exCum[i] > maxExS { break }
                    let n = i < exNorms.count ? exNorms[i] : (rx: Float(1.0), ry: Float(0.0))
                    pts.append(CGPoint(x: splitExPts[i].x + CGFloat(n.rx * exLat), y: splitExPts[i].y + CGFloat(n.ry * exLat)))
                    zs.append(splitExZ[i])
                }
                let bCum = SHJunction3DMath.cumulativeArcLengths(pts)
                let sCamBand = pts.count >= 2
                    ? SHJunction3DMath.projectPointOntoPolyline(camXY, polyline: pts, cumulativeLengths: bCum).arcMeters
                    : 0.0
                return ComputedGuidanceTrajectory(
                    bandPts: pts,
                    bandZ: zs,
                    baseBandW: baseBandW,
                    exitRoadWidth: layout.exitWidth,
                    chevPeriod: chevPeriod,
                    sCamOnBand: sCamBand
                )
            }

            guard fullPts.count >= 2, totalRouteLen >= 6.0 else {
                return ComputedGuidanceTrajectory(
                    bandPts: [],
                    bandZ: [],
                    baseBandW: baseBandW,
                    exitRoadWidth: trueExitWidth,
                    chevPeriod: chevPeriod,
                    sCamOnBand: 0.0
                )
            }

            let appLat: Float
            let exLat: Float
            if hasExplicitLaneGuidance {
                let appLaneIdx = SHJunction3DMath.pickSinglePhysicalLaneIndex(
                    laneCount: max(1, layout.approachLanes),
                    recommendedLaneMask: recommendedLaneMask,
                    arrowMasks: arrowMasks,
                    turnBiasSign: turnSideSign
                )
                appLat = Float(SHJunction3DMath.forwardPhysicalLaneCenterOnDeck(
                    fwdLaneIdx: appLaneIdx,
                    fwdLanes: max(1, layout.approachLanes),
                    deckWidth: CGFloat(layout.approachWidth),
                    twoWaySpec: appTwoWaySpec
                ))
                let isUTurnExit = (maneuver == .uTurn || Swift.abs(signedTurn) >= 138.0)
                let exLaneIdx: Int = {
                    let exN = max(1, trueExitLanes)
                    if exN <= 1 { return 0 }
                    if isUTurnExit {
                        return SHJunction3DMath.pickSinglePhysicalLaneIndex(
                            laneCount: exN,
                            recommendedLaneMask: 0,
                            arrowMasks: nil,
                            turnBiasSign: -turnSideSign
                        )
                    }
                    if Swift.abs(signedTurn) < 12.0 && turnSideSign == 0.0 {
                        if exN == max(1, layout.approachLanes) {
                            return max(0, min(exN - 1, appLaneIdx))
                        }
                        let laneW = trueExitWidth / Float(exN)
                        if laneW > 0.1 {
                            let ratio = appLat / laneW + Float(exN) * 0.5 - 0.5
                            if ratio.isFinite {
                                let clampedRatio = max(Float(0.0), min(Float(exN - 1), ratio))
                                return Int(round(clampedRatio))
                            }
                        }
                    }
                    return SHJunction3DMath.pickSinglePhysicalLaneIndex(
                        laneCount: exN,
                        recommendedLaneMask: 0,
                        arrowMasks: nil,
                        turnBiasSign: turnSideSign
                    )
                }()
                exLat = Float(SHJunction3DMath.forwardPhysicalLaneCenterOnDeck(
                    fwdLaneIdx: exLaneIdx,
                    fwdLanes: max(1, trueExitLanes),
                    deckWidth: CGFloat(trueExitWidth),
                    twoWaySpec: exitTwoWaySpec
                ))
            } else {
                appLat = SHJunction3DMath.forwardCarriagewayCenterOffset(
                    deckWidth: layout.approachWidth,
                    twoWaySpec: appTwoWaySpec
                )
                exLat = SHJunction3DMath.forwardCarriagewayCenterOffset(
                    deckWidth: trueExitWidth,
                    twoWaySpec: exitTwoWaySpec
                )
            }

            // 2. Strict-window median U-turn horseshoe semicircle (`rSemi = max(1.6, halfSpan)`, zero bulb)
            if rbSys == nil && Swift.abs(signedTurn) >= 28.0 && rawPts.count >= 2, let rTot = rawCum.last, rTot > rawSFork + 4.0 {
                let appRef = SHJunction3DMath.samplePolyline3D(points: rawPts, zValues: rawZ, cumulativeLengths: rawCum, atArcMeters: max(0.0, rawSFork - 4.0))
                let appR = (rx: appRef.ty, ry: -appRef.tx)
                var sOppFound: Float? = nil
                var sc = rawSFork + 3.0
                let scMax = min(rTot, rawSFork + 30.0)
                while sc <= scMax {
                    let sm = SHJunction3DMath.samplePolyline3D(points: rawPts, zValues: rawZ, cumulativeLengths: rawCum, atArcMeters: sc)
                    let dot = sm.tx * appRef.tx + sm.ty * appRef.ty
                    let dx = sm.x - appRef.x
                    let dy = sm.y - appRef.y
                    let along = dx * appRef.tx + dy * appRef.ty
                    let latD = Swift.abs(dx * appR.rx + dy * appR.ry)
                    if dot <= -0.88 && latD <= 26.0 && along <= 12.0 {
                        sOppFound = sc
                        break
                    }
                    sc += 1.5
                }
                if maneuver == .uTurn || Swift.abs(signedTurn) >= 138.0 || sOppFound != nil {
                    let oppS = sOppFound ?? min(rTot, rawSFork + 12.0)
                    let p0 = SHJunction3DMath.samplePolyline3D(points: rawPts, zValues: rawZ, cumulativeLengths: rawCum, atArcMeters: max(0.0, rawSFork - 2.0))
                    let p1 = SHJunction3DMath.samplePolyline3D(points: rawPts, zValues: rawZ, cumulativeLengths: rawCum, atArcMeters: oppS)
                    let r0 = (rx: p0.ty, ry: -p0.tx)
                    let r1 = (rx: p1.ty, ry: -p1.tx)
                    var pArc0 = CGPoint(x: CGFloat(p0.x + r0.rx * appLat), y: CGFloat(p0.y + r0.ry * appLat))
                    var pArc1 = CGPoint(x: CGFloat(p1.x + r1.rx * exLat), y: CGFloat(p1.y + r1.ry * exLat))
                    if Float(hypot(pArc1.x - pArc0.x, pArc1.y - pArc0.y)) < 4.2 {
                        let backS = max(0.0, rawSFork - 6.0)
                        let fwdS = min(rTot, oppS + 6.0)
                        let pb = SHJunction3DMath.samplePolyline3D(points: rawPts, zValues: rawZ, cumulativeLengths: rawCum, atArcMeters: backS)
                        let pf = SHJunction3DMath.samplePolyline3D(points: rawPts, zValues: rawZ, cumulativeLengths: rawCum, atArcMeters: fwdS)
                        pArc0 = CGPoint(x: CGFloat(pb.x + pb.ty * appLat), y: CGFloat(pb.y - pb.tx * appLat))
                        pArc1 = CGPoint(x: CGFloat(pf.x + pf.ty * exLat), y: CGFloat(pf.y - pf.tx * exLat))
                    }
                    let cx = Float(0.5 * (pArc0.x + pArc1.x))
                    let cy = Float(0.5 * (pArc0.y + pArc1.y))
                    let vx = Float(pArc0.x) - cx
                    let vy = Float(pArc0.y) - cy
                    let halfSpan = hypot(vx, vy)
                    let rSemi = max(Float(1.6), halfSpan)
                    let ux = halfSpan > 1e-3 ? vx / halfSpan : 1.0
                    let uy = halfSpan > 1e-3 ? vy / halfSpan : 0.0
                    let fx = appRef.tx, fy = appRef.ty
                    var uPts: [CGPoint] = []
                    var uZ: [Float] = []
                    var sPre = max(0.0, rawSFork - 32.0)
                    while sPre < max(0.0, rawSFork - 2.5) {
                        let sm = SHJunction3DMath.samplePolyline3D(points: rawPts, zValues: rawZ, cumulativeLengths: rawCum, atArcMeters: sPre)
                        uPts.append(CGPoint(x: CGFloat(sm.x + sm.ty * appLat), y: CGFloat(sm.y - sm.tx * appLat)))
                        uZ.append(sm.z)
                        sPre += 2.0
                    }
                    let steps = 24
                    for k in 0...steps {
                        let ang = Float(k) / Float(steps) * Float.pi
                        let px = cx + ux * cos(ang) * rSemi + fx * sin(ang) * rSemi
                        let py = cy + uy * cos(ang) * rSemi + fy * sin(ang) * rSemi
                        uPts.append(CGPoint(x: CGFloat(px), y: CGFloat(py)))
                        uZ.append(p0.z + (p1.z - p0.z) * (Float(k) / Float(steps)))
                    }
                    var sPost = min(rTot, oppS + 2.0)
                    let sPostEnd = min(rTot, oppS + 18.0)
                    while sPost <= sPostEnd {
                        let sm = SHJunction3DMath.samplePolyline3D(points: rawPts, zValues: rawZ, cumulativeLengths: rawCum, atArcMeters: sPost)
                        uPts.append(CGPoint(x: CGFloat(sm.x + sm.ty * exLat), y: CGFloat(sm.y - sm.tx * exLat)))
                        uZ.append(sm.z)
                        sPost += 2.0
                    }
                    let rsU = Self.resamplePolyline3D(points: uPts, zValues: uZ, maxStepMeters: 1.2)
                    let bCum = SHJunction3DMath.cumulativeArcLengths(rsU.points)
                    let sCamBand = rsU.points.count >= 2
                        ? SHJunction3DMath.projectPointOntoPolyline(camXY, polyline: rsU.points, cumulativeLengths: bCum).arcMeters
                        : 0.0
                    return ComputedGuidanceTrajectory(
                        bandPts: rsU.points,
                        bandZ: rsU.zValues,
                        baseBandW: baseBandW,
                        exitRoadWidth: trueExitWidth,
                        chevPeriod: chevPeriod,
                        sCamOnBand: sCamBand
                    )
                }
            }

            // 3. Concentric corner turn along turnAppLeg + appLat -> corner -> turnExLeg + exLat locked to innerCurbFillet
            if let appLeg = turnAppLeg, let exLeg = turnExLeg, rbSys == nil,
               appLeg.cum.count == appLeg.pts.count, exLeg.cum.count == exLeg.pts.count,
               let aTot = appLeg.cum.last, let eTot = exLeg.cum.last, aTot.isFinite, eTot.isFinite, aTot >= 4.0, eTot >= 4.0 {
                let sA = SHJunction3DMath.samplePolyline3D(points: appLeg.pts, zValues: appLeg.zs, cumulativeLengths: appLeg.cum, atArcMeters: max(0.0, aTot - 2.0))
                let sE = SHJunction3DMath.samplePolyline3D(points: exLeg.pts, zValues: exLeg.zs, cumulativeLengths: exLeg.cum, atArcMeters: min(eTot, 2.0))
                let pAx = sA.x + sA.ty * appLat, pAy = sA.y - sA.tx * appLat
                let pEx = sE.x + sE.ty * exLat, pEy = sE.y - sE.tx * exLat
                let det = sA.tx * sE.ty - sA.ty * sE.tx
                var cornerPt = CGPoint(x: CGFloat(0.5 * (pAx + pEx)), y: CGFloat(0.5 * (pAy + pEy)))
                if Swift.abs(det) >= 0.15 {
                    let t0 = ((pEx - pAx) * sE.ty - (pEy - pAy) * sE.tx) / det
                    if Swift.abs(t0) <= 32.0 {
                        cornerPt = CGPoint(x: CGFloat(pAx + sA.tx * t0), y: CGFloat(pAy + sA.ty * t0))
                    }
                }
                let cMin = max(Float(1.2), min(layout.approachWidth, trueExitWidth) * 0.25)
                let safeMaxR = innerCurbFillet.map { $0.radius + cMin - 0.05 } ?? max(Float(3.5), cMin + 2.0)
                let turnR = min(Float(12.5), max(Float(2.4), safeMaxR))
                var rawTurnPts: [CGPoint] = []
                var rawTurnZ: [Float] = []
                var sc: Float = max(0.0, aTot - 34.0)
                while sc < max(0.0, aTot - 3.0) {
                    let sm = SHJunction3DMath.samplePolyline3D(points: appLeg.pts, zValues: appLeg.zs, cumulativeLengths: appLeg.cum, atArcMeters: sc)
                    rawTurnPts.append(CGPoint(x: CGFloat(sm.x + sm.ty * appLat), y: CGFloat(sm.y - sm.tx * appLat)))
                    rawTurnZ.append(sm.z)
                    sc += 2.0
                }
                rawTurnPts.append(cornerPt)
                rawTurnZ.append(sA.z)
                sc = min(eTot, 3.0)
                let exEnd = min(eTot, 20.0)
                while sc <= exEnd {
                    let sm = SHJunction3DMath.samplePolyline3D(points: exLeg.pts, zValues: exLeg.zs, cumulativeLengths: exLeg.cum, atArcMeters: sc)
                    rawTurnPts.append(CGPoint(x: CGFloat(sm.x + sm.ty * exLat), y: CGFloat(sm.y - sm.tx * exLat)))
                    rawTurnZ.append(sm.z)
                    sc += 2.0
                }
                let fil = SHJunction3DMath.filletPolyline3D(
                    points: rawTurnPts,
                    zValues: rawTurnZ,
                    minRadius: turnR,
                    maxAngleStepDeg: 3.5,
                    adaptiveGentle: false
                )
                let rsT = Self.resamplePolyline3D(points: fil.points, zValues: fil.zValues, maxStepMeters: 1.2)
                let bCum = SHJunction3DMath.cumulativeArcLengths(rsT.points)
                let sCamBand = rsT.points.count >= 2
                    ? SHJunction3DMath.projectPointOntoPolyline(camXY, polyline: rsT.points, cumulativeLengths: bCum).arcMeters
                    : 0.0
                return ComputedGuidanceTrajectory(
                    bandPts: rsT.points,
                    bandZ: rsT.zValues,
                    baseBandW: baseBandW,
                    exitRoadWidth: trueExitWidth,
                    chevPeriod: chevPeriod,
                    sCamOnBand: sCamBand
                )
            }

            // 4. Default continuous / roundabout tangent single-lane offset trajectory
            let isSharp = mainTurnAngleDeg >= 50.0
            let sArrowMax = max(Float(4.0), totalRouteLen - 4.2)
            let desiredAfterFork: Float = rbSys.map { max(22.0, ($0.sLastRingExit - sFork) + 16.0) } ?? (isSharp ? 16.0 : 28.0)
            let bandEndS = max(Float(4.0), min(totalRouteLen, min(sArrowMax, max(min(sArrowMax, sFork + 8.0), sFork + desiredAfterFork))))
            let fullNorms = Self.computeMiteredNormals(fullPts)
            let rbRingLat: Float = rbSys.map { rb in
                let ratio = rb.innerRingWidth / SHJunction3DMath.standardLaneWidthMeters
                let rbLanes = ratio.isFinite ? Int(round(max(Float(1.0), min(Float(6.0), ratio)))) : 1
                return SHJunction3DMath.singlePhysicalLaneOffset(laneCount: rbLanes, laneIdx: max(0, rbLanes - 2), roadWidth: Float(rbLanes) * SHJunction3DMath.standardLaneWidthMeters)
            } ?? 0.0
            var pts: [CGPoint] = []
            var zs: [Float] = []
            var sCursor: Float = 0.0
            while sCursor <= bandEndS + 0.05 {
                let cs = min(bandEndS, sCursor)
                let sm = SHJunction3DMath.samplePolyline3D(points: fullPts, zValues: fullZ, cumulativeLengths: fullCum, atArcMeters: cs)
                var rx = sm.ty
                var ry = -sm.tx
                if fullNorms.count == fullCum.count, fullCum.count >= 2 {
                    for i in 0..<(fullCum.count - 1) {
                        if cs <= fullCum[i + 1] || i == fullCum.count - 2 {
                            let sp = fullCum[i + 1] - fullCum[i]
                            let t: Float = sp > 1e-4 ? min(1.0, max(0.0, (cs - fullCum[i]) / sp)) : 0.0
                            let nrx = fullNorms[i].rx + (fullNorms[i + 1].rx - fullNorms[i].rx) * t
                            let nry = fullNorms[i].ry + (fullNorms[i + 1].ry - fullNorms[i].ry) * t
                            let nl = hypot(nrx, nry)
                            if nl > 1e-4 { rx = nrx / nl; ry = nry / nl }
                            break
                        }
                    }
                }
                let rawLat: Float
                if let rb = rbSys {
                    if cs <= rb.sInnerEntry - 10.0 {
                        rawLat = appLat
                    } else if cs <= rb.sInnerEntry + 10.0 {
                        let u = min(Float(1.0), max(Float(0.0), (cs - (rb.sInnerEntry - 10.0)) / 20.0))
                        rawLat = appLat + (rbRingLat - appLat) * (u * u * (3.0 - 2.0 * u))
                    } else if cs <= rb.sInnerExit - 10.0 {
                        rawLat = rbRingLat
                    } else if cs <= rb.sInnerExit + 10.0 {
                        let u = min(Float(1.0), max(Float(0.0), (cs - (rb.sInnerExit - 10.0)) / 20.0))
                        rawLat = rbRingLat + (exLat - rbRingLat) * (u * u * (3.0 - 2.0 * u))
                    } else {
                        rawLat = exLat
                    }
                } else {
                    let tStart = max(Float(0.0), sFork - 12.0)
                    let tEnd = min(totalRouteLen, sFork + 12.0)
                    let u = min(Float(1.0), max(Float(0.0), (cs - tStart) / max(Float(1.0), tEnd - tStart)))
                    rawLat = appLat + (exLat - appLat) * (u * u * (3.0 - 2.0 * u))
                }
                let deckW = cs < sFork ? layout.approachWidth : trueExitWidth
                let maxHalf = max(Float(0.0), deckW * 0.5 - baseBandW * 0.5 - 0.30)
                let lat = min(maxHalf, max(-maxHalf, rawLat))
                pts.append(CGPoint(x: CGFloat(sm.x + rx * lat), y: CGFloat(sm.y + ry * lat)))
                zs.append(sm.z)
                if sCursor >= bandEndS { break }
                sCursor += 1.5
            }
            if rbSys != nil && pts.count >= 5 {
                for _ in 0..<6 {
                    var smPts = pts
                    for i in 1..<(pts.count - 1) {
                        smPts[i] = CGPoint(
                            x: 0.25 * pts[i - 1].x + 0.50 * pts[i].x + 0.25 * pts[i + 1].x,
                            y: 0.25 * pts[i - 1].y + 0.50 * pts[i].y + 0.25 * pts[i + 1].y
                        )
                    }
                    pts = smPts
                }
            }
            if let plaza = solidPlaza {
                for i in 0..<min(pts.count, zs.count) {
                    let pt = pts[i]
                    if SHJunction3DMath.pointInOrNearConvexQuad(pt, quad: plaza.quad, margin: 1.5) {
                        zs[i] = max(zs[i], plaza.evalZ(x: Float(pt.x), y: Float(pt.y)))
                    }
                }
            }
            let bCum = SHJunction3DMath.cumulativeArcLengths(pts)
            let sCamBand = pts.count >= 2
                ? SHJunction3DMath.projectPointOntoPolyline(camXY, polyline: pts, cumulativeLengths: bCum).arcMeters
                : 0.0
            return ComputedGuidanceTrajectory(
                bandPts: pts,
                bandZ: zs,
                baseBandW: baseBandW,
                exitRoadWidth: trueExitWidth,
                chevPeriod: chevPeriod,
                sCamOnBand: sCamBand
            )
        }

        @MainActor
        static func addPure3DVectorGuidance(
            to root: SCNNode,
            spec: GuidanceBuildSpec
        ) {
            addPure3DVectorGuidance(
                to: root,
                fullPts: spec.fullPts,
                fullZ: spec.fullZ,
                fullCum: spec.fullCum,
                sFork: spec.sFork,
                totalRouteLen: spec.totalRouteLen,
                mainTurnAngleDeg: spec.mainTurnAngleDeg,
                layout: spec.layout,
                laneCount: spec.laneCount,
                recommendedLaneMask: spec.recommendedLaneMask,
                isDark: spec.isDark,
                routeGlowHex: spec.routeGlowHex,
                roadWidths: spec.roadWidths,
                precomputedBandPts: spec.precomputedBandPts,
                precomputedBandZ: spec.precomputedBandZ,
                precomputedBaseBandW: spec.precomputedBaseBandW,
                precomputedExitRoadWidth: spec.precomputedExitRoadWidth,
                precomputedChevPeriod: spec.precomputedChevPeriod,
                precomputedSCamOnBand: spec.precomputedSCamOnBand
            )
        }

        @MainActor
        private static func addPure3DVectorGuidance(
            to root: SCNNode,
            fullPts: [CGPoint],
            fullZ: [Float],
            fullCum: [Float],
            sFork: Float,
            totalRouteLen: Float,
            mainTurnAngleDeg: Float,
            layout: SHJunctionForkLaneLayout,
            laneCount: UInt8,
            recommendedLaneMask: UInt8,
            isDark: Bool,
            routeGlowHex: String,
            roadWidths: [Float]? = nil,
            precomputedBandPts: [CGPoint]? = nil,
            precomputedBandZ: [Float]? = nil,
            precomputedBaseBandW: Float? = nil,
            precomputedExitRoadWidth: Float? = nil,
            precomputedChevPeriod: Float? = nil,
            precomputedSCamOnBand: Float? = nil
        ) {
            guard fullPts.count >= 2, totalRouteLen >= 6.0 else { return }

            let hasExplicitLaneMask = laneCount > 0 && recommendedLaneMask != 0
            let safeApproachCenter = SHJunction3DMath.guidanceCenterOffset(
                laneCount: laneCount,
                recommendedLaneMask: recommendedLaneMask,
                roadWidth: layout.approachWidth,
                preferredSideSign: layout.isSplit ? (layout.exitCenterOffset >= 0.0 ? 1.0 : -1.0) : 0.0
            )
            var explicitRecCount = 0
            if hasExplicitLaneMask {
                let n = max(1, min(6, Int(laneCount)))
                for idx in 0..<n {
                    if (Int(recommendedLaneMask) & (1 << idx)) != 0 {
                        explicitRecCount += 1
                    }
                }
            }
            let effectiveRecLaneCount = explicitRecCount > 0
                ? explicitRecCount
                : (layout.isSplit ? layout.exitLanes : 1)

            let isSharpTurn = mainTurnAngleDeg >= 50.0
            let baseBandW = SHJunction3DMath.narrowGuidanceRibbonWidth(
                laneWidth: SHJunction3DMath.standardLaneWidthMeters,
                recommendedLaneCount: effectiveRecLaneCount,
                exitWidth: layout.exitWidth
            )

            // Keep recommended lane straight on dead-straight same-lane-count roads (#079);
            // center smoothly before turns ([sFork - 18 .. sFork - 2]) or over 28m on straight lane-count changes (#080).
            let keepStraightLane = !layout.isSplit && mainTurnAngleDeg < 22.0 && layout.exitLanes == layout.approachLanes && hasExplicitLaneMask
            func rawGuideLatAt(_ arcS: Float) -> Float {
                if layout.isSplit {
                    if hasExplicitLaneMask && Swift.abs(safeApproachCenter - layout.exitCenterOffset) > 0.05 {
                        if arcS >= sFork { return layout.exitCenterOffset }
                        let transStart = max(Float(0.0), sFork - 14.0)
                        if arcS <= transStart { return safeApproachCenter }
                        let t = min(Float(1.0), max(Float(0.0), (arcS - transStart) / max(Float(1.0), sFork - transStart)))
                        let smooth = t * t * (3.0 - 2.0 * t)
                        return safeApproachCenter + (layout.exitCenterOffset - safeApproachCenter) * smooth
                    }
                    return layout.exitCenterOffset
                }
                guard hasExplicitLaneMask, Swift.abs(safeApproachCenter) > 1e-3 else { return 0.0 }
                if keepStraightLane { return safeApproachCenter }
                let isGentleStraight = mainTurnAngleDeg < 22.0
                let tStart = max(Float(0.0), sFork - (isGentleStraight ? 24.0 : 18.0))
                let tEnd = max(tStart + 2.0, sFork + (isGentleStraight ? 4.0 : -2.0))
                if arcS <= tStart { return safeApproachCenter }
                if arcS >= tEnd { return 0.0 }
                let t = min(Float(1.0), max(Float(0.0), (arcS - tStart) / max(Float(1.0), tEnd - tStart)))
                return safeApproachCenter * (1.0 - t * t * (3.0 - 2.0 * t))
            }

            func roadWidthAtArc(_ arcS: Float) -> Float {
                if let ws = roadWidths, ws.count == fullCum.count, fullCum.count >= 2 {
                    for i in 0..<(fullCum.count - 1) {
                        if arcS <= fullCum[i + 1] || i == fullCum.count - 2 {
                            let sp = fullCum[i + 1] - fullCum[i]
                            let t: Float = sp > 1e-4 ? min(1.0, max(0.0, (arcS - fullCum[i]) / sp)) : 0.0
                            return ws[i] + (ws[i + 1] - ws[i]) * t
                        }
                    }
                    return ws.last ?? layout.exitWidth
                }
                return arcS < sFork ? layout.approachWidth : layout.exitWidth
            }

            // Iron-clad lateral clamp: NEVER allow the guidance ribbon to cross outside pavement white borders!
            func clampedGuideLatAt(_ arcS: Float) -> Float {
                let rawLat = rawGuideLatAt(arcS)
                let deckC: Float = arcS < sFork ? 0.0 : layout.exitCenterOffset
                let deckW = roadWidthAtArc(arcS)
                let maxHalf = max(Float(0.0), deckW * 0.5 - baseBandW * 0.5 - 0.30)
                return min(deckC + maxHalf, max(deckC - maxHalf, rawLat))
            }

            let sArrowMax = max(Float(4.0), totalRouteLen - 4.2)
            let desiredAfterFork: Float = isSharpTurn ? 16.0 : 28.0
            let sArrowTarget = min(sArrowMax, max(min(sArrowMax, sFork + 8.0), sFork + desiredAfterFork))
            let bandEndS = max(Float(4.0), min(totalRouteLen, sArrowTarget))

            // Build unified offset centerline `bandCenterPts` FIRST (every 1.5m) so both cyan ribbon AND every 3D white chevron
            // lie 100.0% on the exact same in-lane trajectory (eliminates floating chevrons on 180° U-turns!).
            let fullNorms = Self.computeMiteredNormals(fullPts)
            func sampleOffsetCenter(_ s: Float) -> (x: Float, y: Float, z: Float) {
                let cs = min(totalRouteLen, max(Float(0.0), s))
                let sm = SHJunction3DMath.samplePolyline3D(points: fullPts, zValues: fullZ, cumulativeLengths: fullCum, atArcMeters: cs)
                var rx = sm.ty
                var ry = -sm.tx
                if fullNorms.count == fullCum.count, fullCum.count >= 2 {
                    for i in 0..<(fullCum.count - 1) {
                        if cs <= fullCum[i + 1] || i == fullCum.count - 2 {
                            let sp = fullCum[i + 1] - fullCum[i]
                            let t: Float = sp > 1e-4 ? min(1.0, max(0.0, (cs - fullCum[i]) / sp)) : 0.0
                            let nrx = fullNorms[i].rx + (fullNorms[i + 1].rx - fullNorms[i].rx) * t
                            let nry = fullNorms[i].ry + (fullNorms[i + 1].ry - fullNorms[i].ry) * t
                            let nl = hypot(nrx, nry)
                            if nl > 1e-4 { rx = nrx / nl; ry = nry / nl }
                            break
                        }
                    }
                }
                let lat = clampedGuideLatAt(cs)
                return (x: sm.x + rx * lat, y: sm.y + ry * lat, z: sm.z)
            }

            var bandCenterPts: [CGPoint] = []
            var bandCenterZ: [Float] = []
            if let prePts = precomputedBandPts, let preZ = precomputedBandZ, prePts.count >= 2, prePts.count == preZ.count {
                bandCenterPts = prePts
                bandCenterZ = preZ
            } else {
                var sCursor: Float = 0.0
                let stepS: Float = 1.5
                while sCursor < bandEndS - 0.1 {
                    let pt = sampleOffsetCenter(sCursor)
                    bandCenterPts.append(CGPoint(x: CGFloat(pt.x), y: CGFloat(pt.y)))
                    bandCenterZ.append(pt.z)
                    sCursor += stepS
                }
                let endPt = sampleOffsetCenter(bandEndS)
                bandCenterPts.append(CGPoint(x: CGFloat(endPt.x), y: CGFloat(endPt.y)))
                bandCenterZ.append(endPt.z)
            }
            let effectiveBandW = precomputedBaseBandW ?? baseBandW
            let effectiveChevPeriod = precomputedChevPeriod ?? 9.0
            let effectiveExitRoadW = precomputedExitRoadWidth ?? layout.exitWidth

            let accent = UIColor(shioriHex: routeGlowHex)

            // 1. Sleek, borderless narrow guidance band along `bandCenterPts` (`lateralOffsets: nil`)
            let bandMat = SCNMaterial()
            bandMat.diffuse.contents = accent.withAlphaComponent(isDark ? 0.82 : 0.80)
            bandMat.lightingModel = .constant
            bandMat.blendMode = .alpha
            bandMat.transparencyMode = .aOne
            bandMat.isDoubleSided = true
            bandMat.readsFromDepthBuffer = true
            bandMat.writesToDepthBuffer = false

            if let bandData = Self.makeRibbonData(
                points: bandCenterPts,
                zValues: bandCenterZ,
                zOffset: 0.22,
                width: effectiveBandW,
                uvRepeatMeters: 10.0,
                lateralOffsets: nil
            ), let bandGeom = makeSCNGeometry(from: bandData) {
                bandGeom.materials = [bandMat]
                let bandNode = SCNNode(geometry: bandGeom)
                bandNode.renderingOrder = 40
                root.addChildNode(bandNode)
            }

            let bandCenterCum = SHJunction3DMath.cumulativeArcLengths(bandCenterPts)
            guard let bandTotal = bandCenterCum.last, bandTotal >= 4.0 else { return }

            // 2. Band-width-adaptive Pure 3D Rigid-Frame Vector Chevrons + Terminal Solid 3D Arrow on exact `bandCenterPts`
            let sCamApprox = precomputedSCamOnBand ?? max(Float(0.0), sFork - 30.0)
            var chevronCenters: [Float] = []
            var sChev = max(Float(3.5), sCamApprox + 5.5)
            while sChev <= bandTotal - 6.0 {
                chevronCenters.append(sChev)
                sChev += effectiveChevPeriod
            }

            let chevW = effectiveBandW * 0.72
            let chevL = chevW * 0.78
            let chevArm = max(0.28, chevW * 0.26)
            let maxSafeHeadW = max(Float(1.75), min(Float(2.65), effectiveExitRoadW - 2.0 * SHJunction3DMath.borderWidthMeters - 0.55))
            let headW = min(max(effectiveBandW * 1.42, 2.20), maxSafeHeadW)
            let headL = headW * 0.90
            let stemW = baseBandW * 0.54
            let stemL = headL * 0.58

            // Crisp dark-navy contrast border underlay (localZ + 0.26m, renderingOrder = 50)
            let outlineMat = SCNMaterial()
            outlineMat.diffuse.contents = isDark
                ? UIColor(shioriHex: "#08172E").withAlphaComponent(0.70)
                : UIColor(shioriHex: "#0B2545").withAlphaComponent(0.48)
            outlineMat.lightingModel = .constant
            outlineMat.blendMode = .alpha
            outlineMat.transparencyMode = .aOne
            outlineMat.isDoubleSided = true
            outlineMat.readsFromDepthBuffer = true
            outlineMat.writesToDepthBuffer = false

            if let outlineGeom = Self.makeCrisp3DChevronMesh(
                points: bandCenterPts,
                zValues: bandCenterZ,
                cumulativeLengths: bandCenterCum,
                lateralOffsetAtArc: { _ in 0.0 },
                chevronArcPositions: chevronCenters,
                chevronWidth: chevW + 0.16,
                chevronLength: chevL + 0.14,
                chevronArmWidth: chevArm + 0.10,
                terminalArrowArc: bandTotal,
                terminalHeadWidth: headW + 0.16,
                terminalHeadLength: headL + 0.14,
                terminalStemWidth: stemW + 0.14,
                terminalStemLength: stemL + 0.10,
                zOffset: 0.26
            ) {
                outlineGeom.materials = [outlineMat]
                let oNode = SCNNode(geometry: outlineGeom)
                oNode.renderingOrder = 50
                root.addChildNode(oNode)
            }

            // Razor-sharp pure-white 3D vector chevrons & terminal arrow (localZ + 0.29m, renderingOrder = 60, writesToDepthBuffer = true)
            let whiteArrowMat = SCNMaterial()
            whiteArrowMat.diffuse.contents = UIColor.white
            whiteArrowMat.lightingModel = .constant
            whiteArrowMat.blendMode = .alpha
            whiteArrowMat.transparencyMode = .aOne
            whiteArrowMat.isDoubleSided = true
            whiteArrowMat.readsFromDepthBuffer = true
            whiteArrowMat.writesToDepthBuffer = true

            if let arrowGeom = Self.makeCrisp3DChevronMesh(
                points: bandCenterPts,
                zValues: bandCenterZ,
                cumulativeLengths: bandCenterCum,
                lateralOffsetAtArc: { _ in 0.0 },
                chevronArcPositions: chevronCenters,
                chevronWidth: chevW,
                chevronLength: chevL,
                chevronArmWidth: chevArm,
                terminalArrowArc: bandTotal,
                terminalHeadWidth: headW,
                terminalHeadLength: headL,
                terminalStemWidth: stemW,
                terminalStemLength: stemL,
                zOffset: 0.29
            ) {
                arrowGeom.materials = [whiteArrowMat]
                let aNode = SCNNode(geometry: arrowGeom)
                aNode.renderingOrder = 60
                root.addChildNode(aNode)
            }
        }

        private static func addSafeBridgePierItems(
            to items: inout [PreparedRoadRenderItem],
            points: [CGPoint],
            zValues: [Float],
            allProfiles: [SHJunction3DSegmentElevationProfile],
            pierMaterialKey: String,
            lateralOffsets: [Float]? = nil
        ) {
            let cum = SHJunction3DMath.cumulativeArcLengths(points)
            guard let totalLen = cum.last, totalLen >= 16.0 else { return }
            var s: Float = 12.0
            while s < totalLen - 6.0 {
                let sample = SHJunction3DMath.samplePolyline3D(
                    points: points,
                    zValues: zValues,
                    cumulativeLengths: cum,
                    atArcMeters: s
                )
                let latOff: Float = lateralOffsets.map {
                    Self.interpolatedScalar($0, cumulativeLengths: cum, atArcMeters: s)
                } ?? 0.0
                let rx = sample.ty
                let ry = -sample.tx
                let px = sample.x + rx * latOff
                let py = sample.y + ry * latOff
                let xy = CGPoint(x: CGFloat(px), y: CGFloat(py))
                if SHJunction3DMath.isBridgePierSafe(atXY: xy, deckZ: sample.z, allSegments: allProfiles) {
                    let pierH = max(2.0, sample.z - 0.50)
                    let scnPos = SHJunction3DMath.localToSceneKit(x: px, y: py, z: pierH * 0.5 - 0.25)
                    items.append(
                        PreparedRoadRenderItem(
                            geometry: .cylinderPier(
                                radius: 0.65,
                                height: pierH,
                                radialSegmentCount: 10,
                                position: PreparedVec3(x: scnPos.x, y: scnPos.y, z: scnPos.z)
                            ),
                            materialKey: pierMaterialKey,
                            renderingOrder: 0
                        )
                    )

                    let capPos = SHJunction3DMath.localToSceneKit(x: px, y: py, z: sample.z - 0.65)
                    items.append(
                        PreparedRoadRenderItem(
                            geometry: .boxPierCap(
                                width: 2.6,
                                height: 0.45,
                                length: 1.5,
                                chamferRadius: 0.08,
                                position: PreparedVec3(x: capPos.x, y: capPos.y, z: capPos.z),
                                yawRadians: atan2(-sample.tx, sample.ty)
                            ),
                            materialKey: pierMaterialKey,
                            renderingOrder: 0
                        )
                    )
                }
                s += 24.0
            }
        }

        // MARK: - Semi-Transparent 3D OSM Buildings Pure Value-Type Plan Builder

        static func prepareBuildingsPlan(
            generation: UInt64,
            roadSignature: String,
            buildings: [SHJunctionLocalBuilding],
            geometry: SHJunctionLocalGeometry,
            isDark: Bool,
            payload: SHJunctionFallbackPayload? = nil
        ) -> PreparedBuildingsPlan? {
            guard !Task.isCancelled else { return nil }
            guard !buildings.isEmpty else {
                return PreparedBuildingsPlan(
                    generation: generation,
                    roadSignature: roadSignature,
                    isDark: isDark,
                    items: []
                )
            }

            let cutInPt = payload.flatMap { SHJunction3DMath.cutInLocalPoint(payload: $0, geometry: geometry) }
            let maneuver = payload?.maneuver ?? .straight
            let pose = SHJunction3DMath.computeFirstPersonCameraPose(
                geometry: geometry,
                userLocalPoint: nil,
                cutInLocalPoint: cutInPt,
                isExplicitTurnManeuver: payload.map { SHJunction3DMath.isExplicitTurnManeuver($0.maneuver) } ?? false,
                maneuver: maneuver
            )
            let cameraLocalXY = CGPoint(x: CGFloat(pose.eyeX), y: CGFloat(pose.eyeY))
            let forkXY = SHJunction3DMath.primaryForkPoint(in: geometry.forkPoints)
            let rawRouteZ = SHJunction3DMath.resolvedActiveRouteZ(for: geometry)
            let hasNearbyRb = (maneuver == .enterRoundabout) || geometry.segments.contains {
                !$0.isOtherVerticalLayer && $0.roadForm == 1 && SHJunction3DMath.minDistanceToPolyline2D(forkXY, polyline: $0.points) <= 28.0
            }
            let winRoute = SHJunction3DMath.extractLocalManeuverWindow(
                rawPts: geometry.activeRoutePoints,
                rawZ: rawRouteZ,
                forkAnchor: forkXY,
                hasNearbyRoundabout: hasNearbyRb
            )
            let routePts = winRoute.points
            let roadClearCorridors: [(points: [CGPoint], halfWidth: Float)] = geometry.segments.compactMap { seg in
                guard !seg.isOtherVerticalLayer, seg.frc <= 6, seg.points.count >= 2 else { return nil }
                let lanes = resolvedSegmentLaneCount(seg)
                return (points: seg.points, halfWidth: Float(lanes) * SHJunction3DMath.standardLaneWidthMeters * 0.5)
            }
            let exitLocalXY: CGPoint? = {
                guard routePts.count >= 2 else { return nil }
                let routeZ = winRoute.zValues
                let routeCum = SHJunction3DMath.cumulativeArcLengths(routePts)
                guard let totalLen = routeCum.last, totalLen.isFinite, totalLen > 1.0 else { return nil }
                let sFork = SHJunction3DMath.projectPointOntoPolyline(forkXY, polyline: routePts, cumulativeLengths: routeCum).arcMeters
                let sExit = min(totalLen, sFork + 36.0)
                let exS = SHJunction3DMath.samplePolyline3D(points: routePts, zValues: routeZ, cumulativeLengths: routeCum, atArcMeters: sExit)
                return (exS.x.isFinite && exS.y.isFinite) ? CGPoint(x: CGFloat(exS.x), y: CGFloat(exS.y)) : nil
            }()

            var extrusions: [PreparedBuildingExtrusion] = []
            extrusions.reserveCapacity(buildings.count)

            for b in buildings {
                if Task.isCancelled {
                    return nil
                }
                guard b.footprint.count >= 3 else { continue }
                let vis = SHJunction3DMath.evaluateBuildingVisibility(
                    building: b,
                    activeRoutePoints: routePts,
                    cameraLocalXY: cameraLocalXY,
                    forkLocalXY: forkXY,
                    isDark: isDark,
                    exitLocalXY: exitLocalXY,
                    roadClearCorridors: roadClearCorridors
                )
                let alpha: Float
                switch vis {
                case .culled:
                    continue
                case .faded(let a):
                    alpha = a
                case .visible(let a):
                    alpha = a
                }

                let extrudeH = max(2.0, b.heightMeters - b.minHeightMeters)
                guard extrudeH.isFinite, b.minHeightMeters.isFinite else { continue }

                var cleanRing: [CGPoint] = []
                cleanRing.reserveCapacity(b.footprint.count)
                for pt in b.footprint {
                    guard pt.x.isFinite, pt.y.isFinite else { continue }
                    if let prev = cleanRing.last, hypot(pt.x - prev.x, pt.y - prev.y) < 0.05 {
                        continue
                    }
                    cleanRing.append(pt)
                }
                if cleanRing.count >= 2,
                   let first = cleanRing.first,
                   let last = cleanRing.last,
                   hypot(last.x - first.x, last.y - first.y) < 0.05 {
                    cleanRing.removeLast()
                }
                guard cleanRing.count >= 3 else { continue }

                var twiceSignedArea: Double = 0.0
                for idx in 0..<cleanRing.count {
                    let p0 = cleanRing[idx]
                    let p1 = cleanRing[(idx + 1) % cleanRing.count]
                    twiceSignedArea += Double(p0.x) * Double(p1.y) - Double(p1.x) * Double(p0.y)
                }
                let absArea = Swift.abs(twiceSignedArea) * 0.5
                guard absArea.isFinite, absArea >= 1.0 else { continue }

                extrusions.append(
                    PreparedBuildingExtrusion(
                        cleanRing: cleanRing,
                        extrudeHeight: extrudeH,
                        minHeightMeters: b.minHeightMeters,
                        alpha: alpha
                    )
                )
            }

            guard !Task.isCancelled else {
                return nil
            }
            return PreparedBuildingsPlan(
                generation: generation,
                roadSignature: roadSignature,
                isDark: isDark,
                items: extrusions
            )
        }

        // MARK: - Geometry Builders (Verified CCW +Y Outward Winding)

        private static func resamplePolyline3D(
            points: [CGPoint],
            zValues: [Float],
            maxStepMeters: Float
        ) -> (points: [CGPoint], zValues: [Float]) {
            guard !points.isEmpty else { return ([], []) }
            let alignedZ: [Float]
            if zValues.count == points.count {
                alignedZ = zValues.allSatisfy(\.isFinite) ? zValues : zValues.map { $0.isFinite ? $0 : 0.0 }
            } else {
                alignedZ = Array(repeating: Float(0.0), count: points.count)
            }
            let safePts: [CGPoint]
            let safeZ: [Float]
            if points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) {
                safePts = points
                safeZ = alignedZ
            } else {
                var fPts: [CGPoint] = []
                var fZ: [Float] = []
                fPts.reserveCapacity(points.count)
                fZ.reserveCapacity(points.count)
                for i in 0..<points.count where points[i].x.isFinite && points[i].y.isFinite {
                    fPts.append(points[i])
                    fZ.append(alignedZ[i])
                }
                safePts = fPts
                safeZ = fZ
            }
            guard safePts.count >= 2, maxStepMeters.isFinite, maxStepMeters > 0.5 else {
                return (safePts, safeZ)
            }
            var outPts: [CGPoint] = [safePts[0]]
            var outZ: [Float] = [safeZ[0]]
            for i in 0..<(safePts.count - 1) {
                let a = safePts[i]
                let b = safePts[i + 1]
                let z0 = safeZ[i]
                let z1 = safeZ[i + 1]
                let segLen = Float(hypot(b.x - a.x, b.y - a.y))
                let steps: Int
                if segLen.isFinite && segLen > 0.0 {
                    let rawRatio = min(segLen / maxStepMeters, 256.0)
                    steps = rawRatio.isFinite ? min(256, max(1, Int(ceil(rawRatio)))) : 1
                } else {
                    steps = 1
                }
                for step in 1...steps {
                    let t = Float(step) / Float(steps)
                    let px = a.x + (b.x - a.x) * CGFloat(t)
                    let py = a.y + (b.y - a.y) * CGFloat(t)
                    let pz = z0 + (z1 - z0) * t
                    outPts.append(CGPoint(
                        x: px.isFinite ? px : b.x,
                        y: py.isFinite ? py : b.y
                    ))
                    outZ.append(pz.isFinite ? pz : z1)
                }
            }
            return (outPts, outZ)
        }

        private static func computeMiteredNormals(_ points: [CGPoint]) -> [(rx: Float, ry: Float)] {
            let n = points.count
            guard n >= 2 else { return [] }
            var segNormals: [(Float, Float)] = []
            segNormals.reserveCapacity(n - 1)
            for i in 0..<(n - 1) {
                let dx = Float(points[i + 1].x - points[i].x)
                let dy = Float(points[i + 1].y - points[i].y)
                let len = hypot(dx, dy)
                if len.isFinite && len > 1e-4 {
                    // Right perpendicular in local (+X right, +Y forward) is (dy/len, -dx/len)
                    segNormals.append((dy / len, -dx / len))
                } else {
                    segNormals.append((1.0, 0.0))
                }
            }

            var out: [(rx: Float, ry: Float)] = []
            out.reserveCapacity(n)
            for i in 0..<n {
                if i == 0 {
                    out.append(segNormals[0])
                } else if i == n - 1 {
                    out.append(segNormals[n - 2])
                } else {
                    let n0 = segNormals[i - 1]
                    let n1 = segNormals[i]
                    let mx = n0.0 + n1.0
                    let my = n0.1 + n1.1
                    let mLen = hypot(mx, my)
                    if !mLen.isFinite || mLen < 1e-3 {
                        out.append(n1)
                    } else {
                        let ux = mx / mLen
                        let uy = my / mLen
                        let rawDot = ux * n1.0 + uy * n1.1
                        let dot = rawDot.isFinite ? max(0.85, rawDot) : 1.0
                        let miter = min(1.18, 1.0 / dot)
                        let rx = ux * miter
                        let ry = uy * miter
                        out.append((rx.isFinite && ry.isFinite) ? (rx, ry) : n1)
                    }
                }
            }
            return out
        }

        private static func buildForkSplitPolyline3D(
            points: [CGPoint],
            zValues: [Float],
            splitArcMeters: Float,
            maxStepMeters: Float
        ) -> (points: [CGPoint], zValues: [Float], cumulativeLengths: [Float], splitIndex: Int) {
            let resampled = resamplePolyline3D(points: points, zValues: zValues, maxStepMeters: maxStepMeters)
            let alignedCount = min(resampled.points.count, resampled.zValues.count)
            guard alignedCount >= 2 else {
                let pts = Array(resampled.points.prefix(alignedCount))
                let zs = Array(resampled.zValues.prefix(alignedCount))
                return (pts, zs, SHJunction3DMath.cumulativeArcLengths(pts), 0)
            }
            let pts = (resampled.points.count == alignedCount) ? resampled.points : Array(resampled.points.prefix(alignedCount))
            let zs = (resampled.zValues.count == alignedCount) ? resampled.zValues : Array(resampled.zValues.prefix(alignedCount))
            let cum = SHJunction3DMath.cumulativeArcLengths(pts)
            let total = cum.last ?? 0.0
            let clampedSplit: Float = (splitArcMeters.isFinite && total.isFinite && total > 0.0)
                ? min(max(splitArcMeters, 0.0), total)
                : 0.0

            // If split is near an existing vertex, snap to it; otherwise insert exact vertex at clampedSplit
            var outPts: [CGPoint] = []
            var outZ: [Float] = []
            outPts.reserveCapacity(alignedCount + 1)
            outZ.reserveCapacity(alignedCount + 1)

            var splitIdx = 0
            var inserted = false
            for i in 0..<alignedCount {
                if !inserted && cum[i] >= clampedSplit - 0.15 {
                    if Swift.abs(cum[i] - clampedSplit) <= 0.15 || i == 0 {
                        splitIdx = outPts.count
                        outPts.append(pts[i])
                        outZ.append(zs[i])
                        inserted = true
                        continue
                    } else {
                        let sample = SHJunction3DMath.samplePolyline3D(
                            points: pts,
                            zValues: zs,
                            cumulativeLengths: cum,
                            atArcMeters: clampedSplit
                        )
                        splitIdx = outPts.count
                        outPts.append(CGPoint(x: CGFloat(sample.x), y: CGFloat(sample.y)))
                        outZ.append(sample.z)
                        inserted = true
                    }
                }
                outPts.append(pts[i])
                outZ.append(zs[i])
            }
            if !inserted {
                splitIdx = max(0, outPts.count - 1)
            }
            let outCum = SHJunction3DMath.cumulativeArcLengths(outPts)
            let safeSplitIdx = outPts.isEmpty ? 0 : max(0, min(splitIdx, outPts.count - 1))
            return (outPts, outZ, outCum, safeSplitIdx)
        }

        private static func interpolatedScalar(
            _ values: [Float],
            cumulativeLengths: [Float],
            atArcMeters s: Float
        ) -> Float {
            guard !values.isEmpty else { return 0.0 }
            let firstSafe = values[0].isFinite ? values[0] : 0.0
            guard values.count == cumulativeLengths.count else { return firstSafe }
            if values.count == 1 { return firstSafe }
            let total = cumulativeLengths.last ?? 0.0
            let clampedS: Float = (s.isFinite && total.isFinite && total > 0.0) ? min(max(s, 0.0), total) : 0.0
            for i in 0..<(values.count - 1) {
                let s0 = cumulativeLengths[i].isFinite ? cumulativeLengths[i] : 0.0
                let s1 = cumulativeLengths[i + 1].isFinite ? cumulativeLengths[i + 1] : s0
                if clampedS <= s1 || i == values.count - 2 {
                    let segLen = s1 - s0
                    let t: Float
                    if segLen.isFinite && segLen > 1e-4 {
                        let rawT = (clampedS - s0) / segLen
                        t = rawT.isFinite ? min(max(rawT, 0.0), 1.0) : 0.0
                    } else {
                        t = 0.0
                    }
                    let v0 = values[i].isFinite ? values[i] : 0.0
                    let v1 = values[i + 1].isFinite ? values[i + 1] : v0
                    let out = v0 + (v1 - v0) * t
                    return out.isFinite ? out : v0
                }
            }
            let lastVal = values.last ?? 0.0
            return lastVal.isFinite ? lastVal : 0.0
        }

        private static func appendUpwardCCWTriangle(
            _ a: (x: Float, y: Float, z: Float),
            _ b: (x: Float, y: Float, z: Float),
            _ c: (x: Float, y: Float, z: Float),
            vertices: inout [PreparedVec3],
            normals: inout [PreparedVec3],
            indices: inout [UInt32]
        ) {
            // In local (+X right, +Y forward), positive 2D cross product guarantees CCW +Y up in SceneKit
            let cross2D = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            guard Swift.abs(cross2D) > 1e-6 else { return }
            let p0 = a
            let p1 = cross2D > 0 ? b : c
            let p2 = cross2D > 0 ? c : b

            let s0 = SHJunction3DMath.localToSceneKit(x: p0.x, y: p0.y, z: p0.z)
            let s1 = SHJunction3DMath.localToSceneKit(x: p1.x, y: p1.y, z: p1.z)
            let s2 = SHJunction3DMath.localToSceneKit(x: p2.x, y: p2.y, z: p2.z)

            let base = UInt32(vertices.count)
            vertices.append(PreparedVec3(x: s0.x, y: s0.y, z: s0.z))
            vertices.append(PreparedVec3(x: s1.x, y: s1.y, z: s1.z))
            vertices.append(PreparedVec3(x: s2.x, y: s2.y, z: s2.z))
            let up = PreparedVec3(x: 0, y: 1, z: 0)
            normals.append(contentsOf: [up, up, up])
            indices.append(contentsOf: [base, base + 1, base + 2])
        }

        private static func slicePolyline3D(
            points: [CGPoint],
            zValues: [Float],
            cumulativeLengths: [Float],
            startS: Float,
            endS: Float
        ) -> (points: [CGPoint], zValues: [Float]) {
            guard points.count >= 2,
                  zValues.count == points.count,
                  cumulativeLengths.count == points.count,
                  startS.isFinite,
                  endS.isFinite,
                  let totalLen = cumulativeLengths.last,
                  totalLen.isFinite,
                  totalLen > 0.1 else {
                return ([], [])
            }
            let s0 = min(max(startS, 0.0), totalLen)
            let s1 = min(max(endS, 0.0), totalLen)
            guard s1 > s0 + 0.25 else { return ([], []) }

            let startSample = SHJunction3DMath.samplePolyline3D(
                points: points,
                zValues: zValues,
                cumulativeLengths: cumulativeLengths,
                atArcMeters: s0
            )
            var outPts: [CGPoint] = [CGPoint(x: CGFloat(startSample.x), y: CGFloat(startSample.y))]
            var outZ: [Float] = [startSample.z]

            for i in 0..<points.count {
                let s = cumulativeLengths[i]
                if s > s0 + 0.05 && s < s1 - 0.05 {
                    outPts.append(points[i])
                    outZ.append(zValues[i])
                }
            }

            let endSample = SHJunction3DMath.samplePolyline3D(
                points: points,
                zValues: zValues,
                cumulativeLengths: cumulativeLengths,
                atArcMeters: s1
            )
            outPts.append(CGPoint(x: CGFloat(endSample.x), y: CGFloat(endSample.y)))
            outZ.append(endSample.z)

            return resamplePolyline3D(points: outPts, zValues: outZ, maxStepMeters: 2.0)
        }

        /// Builds a 2×2 subdivided CCW `+Y`-upward mesh for the clean urban intersection plaza
        /// using the exact local slope-plane elevations (`cornerDeckZ = z(x, y) + 0.132m`).
        private static func makeCleanPlazaData(
            spec: SHJunctionCleanIntersectionBoxSpec
        ) -> PreparedMeshData? {
            guard spec.cornerXY.count == 4, spec.cornerDeckZ.count == 4 else { return nil }
            let bl = spec.cornerXY[0]
            let br = spec.cornerXY[1]
            let fr = spec.cornerXY[2]
            let fl = spec.cornerXY[3]
            let cross2D = Float((br.x - bl.x) * (fl.y - bl.y) - (br.y - bl.y) * (fl.x - bl.x))
            guard cross2D.isFinite && cross2D > 1e-4 else { return nil }

            let zBL = spec.cornerDeckZ[0]
            let zBR = spec.cornerDeckZ[1]
            let zFR = spec.cornerDeckZ[2]
            let zFL = spec.cornerDeckZ[3]

            var vertices: [PreparedVec3] = []
            var normals: [PreparedVec3] = []
            var texCoords: [CGPoint] = []
            var indices: [UInt32] = []
            vertices.reserveCapacity(9)
            normals.reserveCapacity(9)
            texCoords.reserveCapacity(9)
            indices.reserveCapacity(24)

            let up = PreparedVec3(x: 0, y: 1, z: 0)
            for iv in 0...2 {
                let v = Float(iv) * 0.5
                let omv = 1.0 - v
                for iu in 0...2 {
                    let u = Float(iu) * 0.5
                    let omu = 1.0 - u
                    let wBL = omu * omv
                    let wBR = u * omv
                    let wFR = u * v
                    let wFL = omu * v

                    let px = wBL * Float(bl.x) + wBR * Float(br.x) + wFR * Float(fr.x) + wFL * Float(fl.x)
                    let py = wBL * Float(bl.y) + wBR * Float(br.y) + wFR * Float(fr.y) + wFL * Float(fl.y)
                    let pz = wBL * zBL + wBR * zBR + wFR * zFR + wFL * zFL
                    let scn = SHJunction3DMath.localToSceneKit(x: px, y: py, z: pz)
                    vertices.append(PreparedVec3(x: scn.x, y: scn.y, z: scn.z))
                    normals.append(up)
                    texCoords.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
                }
            }

            for iv in 0..<2 {
                for iu in 0..<2 {
                    let i00 = UInt32(iv * 3 + iu)
                    let i10 = i00 + 1
                    let i01 = i00 + 3
                    let i11 = i01 + 1
                    // CCW winding facing +Y up
                    indices.append(contentsOf: [i00, i10, i01, i10, i11, i01])
                }
            }

            return PreparedMeshData(vertices: vertices, normals: normals, texCoords: texCoords, colorData: nil, indices: indices)
        }

        /// Draws continuous outer curb/edge striping along closed sides of a clean intersection plaza
        /// (e.g. top bar of a T-junction) at `z(x, y) + 0.137m`, `renderingOrder = 3`, `writesToDepthBuffer = true`.
        private static func addCleanPlazaClosedEdgeItems(
            to items: inout [PreparedRoadRenderItem],
            materials: inout [String: PreparedMaterialSpec],
            edges: [SHJunctionCleanBoxEdgeSegment],
            isDark: Bool
        ) {
            guard !edges.isEmpty else { return }

            func buildStripData(insetOuter: Float, insetInner: Float) -> PreparedMeshData? {
                var vertices: [PreparedVec3] = []
                var normals: [PreparedVec3] = []
                var indices: [UInt32] = []
                let zOff = SHJunction3DMath.cleanPlazaEdgeZOffsetMeters

                for edge in edges {
                    let inNx = -Float(edge.outwardNormal.x)
                    let inNy = -Float(edge.outwardNormal.y)
                    let ax = Float(edge.start.x)
                    let ay = Float(edge.start.y)
                    let bx = Float(edge.end.x)
                    let by = Float(edge.end.y)
                    let za = edge.startZ + zOff
                    let zb = edge.endZ + zOff

                    let p0 = (x: ax + inNx * insetOuter, y: ay + inNy * insetOuter, z: za)
                    let p1 = (x: bx + inNx * insetOuter, y: by + inNy * insetOuter, z: zb)
                    let p2 = (x: bx + inNx * insetInner, y: by + inNy * insetInner, z: zb)
                    let p3 = (x: ax + inNx * insetInner, y: ay + inNy * insetInner, z: za)

                    appendUpwardCCWTriangle(p0, p1, p2, vertices: &vertices, normals: &normals, indices: &indices)
                    appendUpwardCCWTriangle(p0, p2, p3, vertices: &vertices, normals: &normals, indices: &indices)
                }

                guard !vertices.isEmpty else { return nil }
                return PreparedMeshData(vertices: vertices, normals: normals, texCoords: nil, colorData: nil, indices: indices)
            }

            if isDark {
                if let stripeData = buildStripData(insetOuter: 0.00, insetInner: SHJunction3DMath.borderWidthMeters) {
                    materials["plazaEdgeDark"] = PreparedMaterialSpec(
                        diffuse: .solid(hexToRGBA("#DCE6F4")),
                        lightingModel: .lambert,
                        isDoubleSided: false,
                        writesToDepthBuffer: true,
                        readsFromDepthBuffer: true,
                        usesAlphaBlend: false
                    )
                    items.append(PreparedRoadRenderItem(geometry: .mesh(stripeData), materialKey: "plazaEdgeDark", renderingOrder: 3))
                }
            } else {
                // Light Mode: exact match to Pass 1a/1b — outer blue-gray casing (#748CA8, 0.00...0.12m) + inner white (#F8FBFF, 0.12...0.24m)
                let midInset = SHJunction3DMath.lightOuterCasingInsetMeters
                let fullInset = SHJunction3DMath.borderWidthMeters
                if let casingData = buildStripData(insetOuter: 0.00, insetInner: midInset) {
                    materials["plazaEdgeCasing"] = PreparedMaterialSpec(
                        diffuse: .solid(hexToRGBA("#748CA8")),
                        lightingModel: .lambert,
                        isDoubleSided: false,
                        writesToDepthBuffer: true,
                        readsFromDepthBuffer: true,
                        usesAlphaBlend: false
                    )
                    items.append(PreparedRoadRenderItem(geometry: .mesh(casingData), materialKey: "plazaEdgeCasing", renderingOrder: 3))
                }
                if let whiteData = buildStripData(insetOuter: midInset, insetInner: fullInset) {
                    materials["plazaEdgeWhite"] = PreparedMaterialSpec(
                        diffuse: .solid(hexToRGBA("#F8FBFF")),
                        lightingModel: .lambert,
                        isDoubleSided: false,
                        writesToDepthBuffer: true,
                        readsFromDepthBuffer: true,
                        usesAlphaBlend: false
                    )
                    items.append(PreparedRoadRenderItem(geometry: .mesh(whiteData), materialKey: "plazaEdgeWhite", renderingOrder: 3))
                }
            }
        }

        private static func makeRibbonData(
            points: [CGPoint],
            zValues: [Float],
            zOffset: Float,
            width: Float,
            uvRepeatMeters: Float,
            uvVOffsetMeters: Float = 0.0,
            lateralOffsets: [Float]? = nil,
            widths: [Float]? = nil,
            normalsOverride: [(rx: Float, ry: Float)]? = nil,
            insetLeft: Float = 0.0,
            insetRight: Float = 0.0,
            insetsLeft: [Float]? = nil,
            insetsRight: [Float]? = nil,
            minEffectiveWidth: Float = 0.20,
            roundStartCap: Bool = false,
            roundEndCap: Bool = false,
            vertexColorFade: VertexColorFadeSpec? = nil
        ) -> PreparedMeshData? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = (normalsOverride?.count == n) ? normalsOverride! : computeMiteredNormals(points)
            let cum = SHJunction3DMath.cumulativeArcLengths(points)
            let useOffsets = (lateralOffsets?.count == n)
            let useWidths = (widths?.count == n)
            let useInsetsL = (insetsLeft?.count == n)
            let useInsetsR = (insetsRight?.count == n)
            let capSegments = 8
            let extraCapVerts = (roundStartCap ? (capSegments + 2) : 0) + (roundEndCap ? (capSegments + 2) : 0)

            var vertices: [PreparedVec3] = []
            var normals: [PreparedVec3] = []
            var texCoords: [CGPoint] = []
            var colorFloats: [Float] = []
            var indices: [UInt32] = []
            vertices.reserveCapacity(n * 2 + extraCapVerts)
            normals.reserveCapacity(n * 2 + extraCapVerts)
            texCoords.reserveCapacity(n * 2 + extraCapVerts)
            if vertexColorFade != nil {
                colorFloats.reserveCapacity((n * 2 + extraCapVerts) * 4)
            }
            indices.reserveCapacity((n - 1) * 6 + ((roundStartCap ? capSegments : 0) + (roundEndCap ? capSegments : 0)) * 3)

            func appendVertexColorIfNeeded(localX: Float, localY: Float) {
                guard let fade = vertexColorFade else { return }
                let dist = hypot(Double(localX) - Double(fade.camXY.x), Double(localY) - Double(fade.camXY.y))
                let f = Float(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: dist))
                let r = fade.nearLinear.r + (fade.farLinear.r - fade.nearLinear.r) * f
                let g = fade.nearLinear.g + (fade.farLinear.g - fade.nearLinear.g) * f
                let b = fade.nearLinear.b + (fade.farLinear.b - fade.nearLinear.b) * f
                colorFloats.append(r)
                colorFloats.append(g)
                colorFloats.append(b)
                colorFloats.append(1.0)
            }

            var prevLx: Float = 0.0
            var prevLy: Float = 0.0
            var prevRx: Float = 0.0
            var prevRy: Float = 0.0
            var firstEdge: (lx: Float, ly: Float, rx: Float, ry: Float, z: Float, vCoord: CGFloat) = (0, 0, 0, 0, 0, 0)
            var lastEdge: (lx: Float, ly: Float, rx: Float, ry: Float, z: Float, vCoord: CGFloat) = (0, 0, 0, 0, 0, 0)

            for i in 0..<n {
                let latOff: Float = (useOffsets && lateralOffsets![i].isFinite) ? lateralOffsets![i] : 0.0
                let rawW: Float = useWidths ? widths![i] : width
                let wK: Float = (rawW.isFinite && rawW > 0.0) ? rawW : minEffectiveWidth
                let rawInL: Float = useInsetsL ? insetsLeft![i] : insetLeft
                let rawInR: Float = useInsetsR ? insetsRight![i] : insetRight
                let inL: Float = rawInL.isFinite ? rawInL : 0.0
                let inR: Float = rawInR.isFinite ? rawInR : 0.0
                let rawR = normals2D[i]
                let r: (rx: Float, ry: Float) = (rawR.rx.isFinite && rawR.ry.isFinite) ? rawR : (1.0, 0.0)
                let baseX: Float
                let baseY: Float
                if points[i].x.isFinite && points[i].y.isFinite {
                    baseX = Float(points[i].x)
                    baseY = Float(points[i].y)
                } else if i > 0 {
                    baseX = (prevLx + prevRx) * 0.5
                    baseY = (prevLy + prevRy) * 0.5
                } else {
                    return nil
                }
                let baseZ: Float = zValues[i].isFinite ? zValues[i] : 0.0
                let px = baseX + r.rx * latOff
                let py = baseY + r.ry * latOff
                let pz = baseZ + (zOffset.isFinite ? zOffset : 0.0)

                let leftEdgeOff: Float
                let rightEdgeOff: Float
                if inL != 0.0 || inR != 0.0 {
                    let resolved = SHJunction3DMath.resolvePass2RibbonInsets(
                        roadWidth: wK,
                        requestedLeftInset: inL,
                        requestedRightInset: inR,
                        minPass2Width: minEffectiveWidth
                    )
                    let centerShift = (resolved.insetLeft - resolved.insetRight) * 0.5
                    let halfEff = resolved.effectiveWidth * 0.5
                    leftEdgeOff = centerShift - halfEff
                    rightEdgeOff = centerShift + halfEff
                } else {
                    let halfW = max(minEffectiveWidth, wK) * 0.5
                    leftEdgeOff = -halfW
                    rightEdgeOff = halfW
                }

                var lx = px + r.rx * leftEdgeOff
                var ly = py + r.ry * leftEdgeOff
                var rx = px + r.rx * rightEdgeOff
                var ry = py + r.ry * rightEdgeOff
                if !px.isFinite || !py.isFinite || !pz.isFinite ||
                   !lx.isFinite || !ly.isFinite || !rx.isFinite || !ry.isFinite {
                    if i > 0 {
                        lx = prevLx
                        ly = prevLy
                        rx = prevRx
                        ry = prevRy
                    } else {
                        return nil
                    }
                }
                let safePz = pz.isFinite ? pz : (i > 0 ? lastEdge.z : 0.0)

                // Universal inner-edge anti-foldback guard: prevent sharp bends or short segments
                // from folding left/right edges backward into bowtie knots.
                if i > 0 {
                    let fdx = Float(points[i].x - points[i - 1].x)
                    let fdy = Float(points[i].y - points[i - 1].y)
                    let fLen = hypot(fdx, fdy)
                    if fLen.isFinite && fLen > 1e-4 {
                        let ftx = fdx / fLen
                        let fty = fdy / fLen
                        if (lx - prevLx) * ftx + (ly - prevLy) * fty < 0.0 {
                            lx = prevLx
                            ly = prevLy
                        }
                        if (rx - prevRx) * ftx + (ry - prevRy) * fty < 0.0 {
                            rx = prevRx
                            ry = prevRy
                        }
                    }
                }
                prevLx = lx
                prevLy = ly
                prevRx = rx
                prevRy = ry

                let vCoord = CGFloat((uvVOffsetMeters + cum[i]) / max(1.0, uvRepeatMeters))
                if i == 0 {
                    firstEdge = (lx, ly, rx, ry, safePz, vCoord)
                }
                if i == n - 1 {
                    lastEdge = (lx, ly, rx, ry, safePz, vCoord)
                }

                let scnL = SHJunction3DMath.localToSceneKit(x: lx, y: ly, z: safePz)
                let scnR = SHJunction3DMath.localToSceneKit(x: rx, y: ry, z: safePz)

                vertices.append(PreparedVec3(x: scnL.x, y: scnL.y, z: scnL.z))
                vertices.append(PreparedVec3(x: scnR.x, y: scnR.y, z: scnR.z))
                normals.append(PreparedVec3(x: 0, y: 1, z: 0))
                normals.append(PreparedVec3(x: 0, y: 1, z: 0))
                texCoords.append(CGPoint(x: 0.0, y: vCoord))
                texCoords.append(CGPoint(x: 1.0, y: vCoord))
                appendVertexColorIfNeeded(localX: lx, localY: ly)
                appendVertexColorIfNeeded(localX: rx, localY: ry)
            }

            for i in 0..<(n - 1) {
                let l0 = UInt32(i * 2)
                let r0 = l0 + 1
                let l1 = l0 + 2
                let r1 = l0 + 3
                // CCW winding facing +Y up
                indices.append(contentsOf: [l0, r0, l1, r0, r1, l1])
            }

            func appendSemicircleCap(
                edge: (lx: Float, ly: Float, rx: Float, ry: Float, z: Float, vCoord: CGFloat),
                isStartCap: Bool
            ) {
                let cx = (edge.lx + edge.rx) * 0.5
                let cy = (edge.ly + edge.ry) * 0.5
                let vx = (edge.rx - edge.lx) * 0.5
                let vy = (edge.ry - edge.ly) * 0.5
                let rad = hypot(vx, vy)
                guard rad.isFinite, rad > 0.05 else { return }

                let ux = vx / rad
                let uy = vy / rad
                // Forward tangent T = (-uy, ux); start cap extends backward -T = (uy, -ux), end cap extends +T = (-uy, ux)
                let dirX: Float = isStartCap ? uy : -uy
                let dirY: Float = isStartCap ? -ux : ux

                let centerIdx = UInt32(vertices.count)
                let scnC = SHJunction3DMath.localToSceneKit(x: cx, y: cy, z: edge.z)
                vertices.append(PreparedVec3(x: scnC.x, y: scnC.y, z: scnC.z))
                normals.append(PreparedVec3(x: 0, y: 1, z: 0))
                texCoords.append(CGPoint(x: 0.5, y: edge.vCoord))
                appendVertexColorIfNeeded(localX: cx, localY: cy)

                let rimBaseIdx = UInt32(vertices.count)
                for s in 0...capSegments {
                    let theta = Float(s) / Float(capSegments) * Float.pi
                    let c = cos(theta)
                    let sn = sin(theta)
                    let px = cx + (ux * c + dirX * sn) * rad
                    let py = cy + (uy * c + dirY * sn) * rad
                    let scnP = SHJunction3DMath.localToSceneKit(x: px, y: py, z: edge.z)
                    vertices.append(PreparedVec3(x: scnP.x, y: scnP.y, z: scnP.z))
                    normals.append(PreparedVec3(x: 0, y: 1, z: 0))
                    texCoords.append(CGPoint(x: 0.5, y: edge.vCoord))
                    appendVertexColorIfNeeded(localX: px, localY: py)
                }

                for s in 0..<capSegments {
                    let i0 = rimBaseIdx + UInt32(s)
                    let i1 = rimBaseIdx + UInt32(s + 1)
                    if isStartCap {
                        indices.append(contentsOf: [centerIdx, i1, i0])
                    } else {
                        indices.append(contentsOf: [centerIdx, i0, i1])
                    }
                }
            }

            if roundStartCap {
                appendSemicircleCap(edge: firstEdge, isStartCap: true)
            }
            if roundEndCap {
                appendSemicircleCap(edge: lastEdge, isStartCap: false)
            }

            let colorData: Data? = (vertexColorFade != nil && colorFloats.count == vertices.count * 4)
                ? colorFloats.withUnsafeBufferPointer { Data(buffer: $0) }
                : nil
            return PreparedMeshData(
                vertices: vertices,
                normals: normals,
                texCoords: texCoords,
                colorData: colorData,
                indices: indices
            )
        }

        private static func makeElevatedShadowRibbonData(
            points: [CGPoint],
            zValues: [Float],
            yHeight: Float,
            width: Float,
            lateralOffsets: [Float]? = nil,
            widths: [Float]? = nil
        ) -> PreparedMeshData? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let useOffsets = (lateralOffsets?.count == n)
            let useWidths = (widths?.count == n)

            var vertices: [PreparedVec3] = []
            var normals: [PreparedVec3] = []
            var indices: [UInt32] = []

            for i in 0..<(n - 1) {
                guard max(zValues[i], zValues[i + 1]) >= 1.5 else { continue }
                let lat0: Float = useOffsets ? lateralOffsets![i] : 0.0
                let lat1: Float = useOffsets ? lateralOffsets![i + 1] : 0.0
                let halfW0: Float = (useWidths ? widths![i] : width) * 0.5
                let halfW1: Float = (useWidths ? widths![i + 1] : width) * 0.5
                let r0 = normals2D[i]
                let r1 = normals2D[i + 1]

                let p0x = Float(points[i].x) + r0.rx * lat0
                let p0y = Float(points[i].y) + r0.ry * lat0
                let p1x = Float(points[i + 1].x) + r1.rx * lat1
                let p1y = Float(points[i + 1].y) + r1.ry * lat1

                let l0 = (x: p0x - r0.rx * halfW0, y: p0y - r0.ry * halfW0, z: yHeight)
                let r0Pt = (x: p0x + r0.rx * halfW0, y: p0y + r0.ry * halfW0, z: yHeight)
                let l1 = (x: p1x - r1.rx * halfW1, y: p1y - r1.ry * halfW1, z: yHeight)
                let r1Pt = (x: p1x + r1.rx * halfW1, y: p1y + r1.ry * halfW1, z: yHeight)

                appendUpwardCCWTriangle(l0, r0Pt, l1, vertices: &vertices, normals: &normals, indices: &indices)
                appendUpwardCCWTriangle(r0Pt, r1Pt, l1, vertices: &vertices, normals: &normals, indices: &indices)
            }

            guard !vertices.isEmpty else { return nil }
            return PreparedMeshData(vertices: vertices, normals: normals, texCoords: nil, colorData: nil, indices: indices)
        }

        private static func makeDeckSideSkirtData(
            points: [CGPoint],
            zValues: [Float],
            zOffset: Float,
            width: Float,
            thickness: Float,
            lateralOffsets: [Float]? = nil,
            widths: [Float]? = nil,
            skipSideSign: Float? = nil,
            skipWithinStartMeters: Float = 0.0,
            otherElevatedDecks: [ElevatedDeckGuardrailExclusion] = [],
            selfDeckId: String? = nil
        ) -> PreparedMeshData? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let useOffsets = (lateralOffsets?.count == n)
            let useWidths = (widths?.count == n)
            let cum: [Float] = (skipSideSign != nil && skipWithinStartMeters > 0.0)
                ? SHJunction3DMath.cumulativeArcLengths(points)
                : []

            func interpDeckHalfW(_ dk: ElevatedDeckGuardrailExclusion, atArc s: Float) -> Float {
                guard let ws = dk.widths, ws.count == dk.cumLen.count, dk.cumLen.count >= 2 else { return dk.halfW }
                for j in 0..<(dk.cumLen.count - 1) {
                    if s <= dk.cumLen[j + 1] || j == dk.cumLen.count - 2 {
                        let sp = dk.cumLen[j + 1] - dk.cumLen[j]
                        let t: Float = sp > 1e-4 ? min(1.0, max(0.0, (s - dk.cumLen[j]) / sp)) : 0.0
                        return (ws[j] + (ws[j + 1] - ws[j]) * t) * 0.5
                    }
                }
                return dk.halfW
            }

            func isInsideOtherElevatedDeck(mx: Float, my: Float, mz: Float) -> Bool {
                guard !otherElevatedDecks.isEmpty else { return false }
                let pt = CGPoint(x: CGFloat(mx), y: CGFloat(my))
                for dk in otherElevatedDecks {
                    if let sid = selfDeckId, dk.id == sid { continue }
                    guard dk.points.count >= 2, dk.cumLen.count == dk.points.count, dk.zValues.count == dk.points.count else { continue }
                    let dkTot = dk.cumLen.last ?? 0.0
                    let pr = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: dk.points, cumulativeLengths: dk.cumLen)
                    if pr.arcMeters <= 0.05 {
                        let s0 = SHJunction3DMath.samplePolyline3D(points: dk.points, zValues: dk.zValues, cumulativeLengths: dk.cumLen, atArcMeters: 0.0)
                        if (mx - s0.x) * s0.tx + (my - s0.y) * s0.ty < -0.20 { continue }
                    }
                    if pr.arcMeters >= dkTot - 0.05 {
                        let s1 = SHJunction3DMath.samplePolyline3D(points: dk.points, zValues: dk.zValues, cumulativeLengths: dk.cumLen, atArcMeters: dkTot)
                        if (mx - s1.x) * s1.tx + (my - s1.y) * s1.ty > 0.20 { continue }
                    }
                    let hw = interpDeckHalfW(dk, atArc: pr.arcMeters)
                    if pr.distanceMeters <= hw + 0.24 {
                        let oz = SHJunction3DMath.samplePolyline3D(points: dk.points, zValues: dk.zValues, cumulativeLengths: dk.cumLen, atArcMeters: pr.arcMeters).z + zOffset
                        if Swift.abs(mz - oz) < 1.65 { return true }
                    }
                }
                return false
            }

            var vertices: [PreparedVec3] = []
            var normals: [PreparedVec3] = []
            var indices: [UInt32] = []
            vertices.reserveCapacity((n - 1) * 12)
            normals.reserveCapacity((n - 1) * 12)
            indices.reserveCapacity((n - 1) * 18)

            func appendQuad(_ a: PreparedVec3, _ b: PreparedVec3, _ c: PreparedVec3, _ d: PreparedVec3, normal: PreparedVec3) {
                let base = UInt32(vertices.count)
                vertices.append(contentsOf: [a, b, c, d])
                normals.append(contentsOf: [normal, normal, normal, normal])
                indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
            }

            for i in 0..<(n - 1) {
                // Only emit elevated bridge girders where genuinely elevated off the ground (max(z0, z1) >= 1.5m)
                guard max(zValues[i], zValues[i + 1]) >= 1.5 else { continue }
                let lat0: Float = useOffsets ? lateralOffsets![i] : 0.0
                let lat1: Float = useOffsets ? lateralOffsets![i + 1] : 0.0
                let halfW0: Float = (useWidths ? widths![i] : width) * 0.5
                let halfW1: Float = (useWidths ? widths![i + 1] : width) * 0.5
                let r0 = normals2D[i], r1 = normals2D[i + 1]

                let p0x = Float(points[i].x) + r0.rx * lat0
                let p0y = Float(points[i].y) + r0.ry * lat0
                let z0 = zValues[i] + zOffset
                let p1x = Float(points[i + 1].x) + r1.rx * lat1
                let p1y = Float(points[i + 1].y) + r1.ry * lat1
                let z1 = zValues[i + 1] + zOffset

                let l0Top = SHJunction3DMath.localToSceneKit(x: p0x - r0.rx * halfW0, y: p0y - r0.ry * halfW0, z: z0)
                let l0Bot = SHJunction3DMath.localToSceneKit(x: p0x - r0.rx * halfW0, y: p0y - r0.ry * halfW0, z: z0 - thickness)
                let l1Top = SHJunction3DMath.localToSceneKit(x: p1x - r1.rx * halfW1, y: p1y - r1.ry * halfW1, z: z1)
                let l1Bot = SHJunction3DMath.localToSceneKit(x: p1x - r1.rx * halfW1, y: p1y - r1.ry * halfW1, z: z1 - thickness)

                let r0Top = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * halfW0, y: p0y + r0.ry * halfW0, z: z0)
                let r0Bot = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * halfW0, y: p0y + r0.ry * halfW0, z: z0 - thickness)
                let r1Top = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * halfW1, y: p1y + r1.ry * halfW1, z: z1)
                let r1Bot = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * halfW1, y: p1y + r1.ry * halfW1, z: z1 - thickness)

                let nRight = SHJunction3DMath.localToSceneKit(x: r0.rx, y: r0.ry, z: 0)
                let nLeft = SHJunction3DMath.localToSceneKit(x: -r0.rx, y: -r0.ry, z: 0)

                let mz = 0.5 * (z0 + z1)
                let mxL = 0.5 * ((p0x - r0.rx * halfW0) + (p1x - r1.rx * halfW1))
                let myL = 0.5 * ((p0y - r0.ry * halfW0) + (p1y - r1.ry * halfW1))
                let mxR = 0.5 * ((p0x + r0.rx * halfW0) + (p1x + r1.rx * halfW1))
                let myR = 0.5 * ((p0y + r0.ry * halfW0) + (p1y + r1.ry * halfW1))
                let skipStartL = (skipSideSign != nil && skipWithinStartMeters > 0.0 && skipSideSign! < 0.0 && i < cum.count && cum[i] < skipWithinStartMeters)
                let skipStartR = (skipSideSign != nil && skipWithinStartMeters > 0.0 && skipSideSign! > 0.0 && i < cum.count && cum[i] < skipWithinStartMeters)
                let clipL = skipStartL || isInsideOtherElevatedDeck(mx: mxL, my: myL, mz: mz)
                let clipR = skipStartR || isInsideOtherElevatedDeck(mx: mxR, my: myR, mz: mz)

                // Left girder outer wall (CCW outward normal -X)
                if !clipL {
                    appendQuad(
                        PreparedVec3(x: l0Top.x, y: l0Top.y, z: l0Top.z),
                        PreparedVec3(x: l1Top.x, y: l1Top.y, z: l1Top.z),
                        PreparedVec3(x: l1Bot.x, y: l1Bot.y, z: l1Bot.z),
                        PreparedVec3(x: l0Bot.x, y: l0Bot.y, z: l0Bot.z),
                        normal: PreparedVec3(x: nLeft.x, y: nLeft.y, z: nLeft.z)
                    )
                }
                // Right girder outer wall (CCW outward normal +X)
                if !clipR {
                    appendQuad(
                        PreparedVec3(x: r1Top.x, y: r1Top.y, z: r1Top.z),
                        PreparedVec3(x: r0Top.x, y: r0Top.y, z: r0Top.z),
                        PreparedVec3(x: r0Bot.x, y: r0Bot.y, z: r0Bot.z),
                        PreparedVec3(x: r1Bot.x, y: r1Bot.y, z: r1Bot.z),
                        normal: PreparedVec3(x: nRight.x, y: nRight.y, z: nRight.z)
                    )
                }
                // Underside soffit (visible when driving below viaduct)
                if !(clipL && clipR) {
                    appendQuad(
                        PreparedVec3(x: l0Bot.x, y: l0Bot.y, z: l0Bot.z),
                        PreparedVec3(x: l1Bot.x, y: l1Bot.y, z: l1Bot.z),
                        PreparedVec3(x: r1Bot.x, y: r1Bot.y, z: r1Bot.z),
                        PreparedVec3(x: r0Bot.x, y: r0Bot.y, z: r0Bot.z),
                        normal: PreparedVec3(x: 0, y: -1, z: 0)
                    )
                }
            }

            guard !vertices.isEmpty else { return nil }
            return PreparedMeshData(vertices: vertices, normals: normals, texCoords: nil, colorData: nil, indices: indices)
        }

        private struct ElevatedDeckGuardrailExclusion {
            let id: String
            let points: [CGPoint]
            let zValues: [Float]
            let cumLen: [Float]
            let widths: [Float]?
            let halfW: Float
        }

        private static func makeDualGuardrailData(
            points: [CGPoint],
            zValues: [Float],
            zOffset: Float,
            roadWidth: Float,
            railHeight: Float,
            railWidth: Float,
            lateralOffsets: [Float]? = nil,
            widths: [Float]? = nil,
            skipSideSign: Float? = nil,
            skipWithinStartMeters: Float = 0.0,
            otherElevatedDecks: [ElevatedDeckGuardrailExclusion] = [],
            selfDeckId: String? = nil
        ) -> PreparedMeshData? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let useOffsets = (lateralOffsets?.count == n)
            let useWidths = (widths?.count == n)
            let cum: [Float] = (skipSideSign != nil && skipWithinStartMeters > 0.0)
                ? SHJunction3DMath.cumulativeArcLengths(points)
                : []

            func interpDeckHalfW(_ dk: ElevatedDeckGuardrailExclusion, atArc s: Float) -> Float {
                guard let ws = dk.widths, ws.count == dk.cumLen.count, dk.cumLen.count >= 2 else {
                    return dk.halfW
                }
                for j in 0..<(dk.cumLen.count - 1) {
                    if s <= dk.cumLen[j + 1] || j == dk.cumLen.count - 2 {
                        let sp = dk.cumLen[j + 1] - dk.cumLen[j]
                        let t: Float = sp > 1e-4 ? min(1.0, max(0.0, (s - dk.cumLen[j]) / sp)) : 0.0
                        return (ws[j] + (ws[j + 1] - ws[j]) * t) * 0.5
                    }
                }
                return dk.halfW
            }

            func isInsideOtherElevatedDeck(mx: Float, my: Float, mz: Float) -> Bool {
                guard !otherElevatedDecks.isEmpty else { return false }
                let pt = CGPoint(x: CGFloat(mx), y: CGFloat(my))
                for dk in otherElevatedDecks {
                    if let sid = selfDeckId, dk.id == sid { continue }
                    guard dk.points.count >= 2, dk.cumLen.count == dk.points.count, dk.zValues.count == dk.points.count else { continue }
                    let dkTot = dk.cumLen.last ?? 0.0
                    let pr = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: dk.points, cumulativeLengths: dk.cumLen)
                    // Exclude longitudinal end-to-end continuation beyond dk's start/end cap so fork outer rails stay 100% continuous
                    if pr.arcMeters <= 0.05 {
                        let s0 = SHJunction3DMath.samplePolyline3D(points: dk.points, zValues: dk.zValues, cumulativeLengths: dk.cumLen, atArcMeters: 0.0)
                        if (mx - s0.x) * s0.tx + (my - s0.y) * s0.ty < -0.20 { continue }
                    }
                    if pr.arcMeters >= dkTot - 0.05 {
                        let s1 = SHJunction3DMath.samplePolyline3D(points: dk.points, zValues: dk.zValues, cumulativeLengths: dk.cumLen, atArcMeters: dkTot)
                        if (mx - s1.x) * s1.tx + (my - s1.y) * s1.ty > 0.20 { continue }
                    }
                    let hw = interpDeckHalfW(dk, atArc: pr.arcMeters)
                    if pr.distanceMeters <= hw + 0.24 {
                        let oz = SHJunction3DMath.samplePolyline3D(points: dk.points, zValues: dk.zValues, cumulativeLengths: dk.cumLen, atArcMeters: pr.arcMeters).z + zOffset
                        if Swift.abs(mz - oz) < 1.65 { return true }
                    }
                }
                return false
            }

            var vertices: [PreparedVec3] = []
            var normals: [PreparedVec3] = []
            var indices: [UInt32] = []

            func appendQuad(_ a: PreparedVec3, _ b: PreparedVec3, _ c: PreparedVec3, _ d: PreparedVec3, normal: PreparedVec3) {
                let base = UInt32(vertices.count)
                vertices.append(contentsOf: [a, b, c, d])
                normals.append(contentsOf: [normal, normal, normal, normal])
                indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
            }

            for sideSign: Float in [-1.0, 1.0] {
                for i in 0..<(n - 1) {
                    // Never build concrete guardrail walls at flat ground-level approach or surface fork!
                    guard max(zValues[i], zValues[i + 1]) >= 1.5 else { continue }
                    // Skip Y-fork inner guardrail for the first `skipWithinStartMeters` (e.g. 2.5m) past sFork
                    if let skipSide = skipSideSign,
                       skipWithinStartMeters > 0.0,
                       skipSide * sideSign > 0.0,
                       i < cum.count,
                       cum[i] < skipWithinStartMeters {
                        continue
                    }
                    let lat0: Float = useOffsets ? lateralOffsets![i] : 0.0
                    let lat1: Float = useOffsets ? lateralOffsets![i + 1] : 0.0
                    let halfW0: Float = (useWidths ? widths![i] : roadWidth) * 0.5
                    let halfW1: Float = (useWidths ? widths![i + 1] : roadWidth) * 0.5
                    // Mount guardrails outside [halfW, halfW + railWidth] so Pass 1 outer white borders stay fully visible
                    let innerOff0 = sideSign * halfW0
                    let outerOff0 = sideSign * (halfW0 + railWidth)
                    let innerOff1 = sideSign * halfW1
                    let outerOff1 = sideSign * (halfW1 + railWidth)
                    let r0 = normals2D[i], r1 = normals2D[i + 1]

                    let p0x = Float(points[i].x) + r0.rx * lat0
                    let p0y = Float(points[i].y) + r0.ry * lat0
                    let z0 = zValues[i] + zOffset
                    let p1x = Float(points[i + 1].x) + r1.rx * lat1
                    let p1y = Float(points[i + 1].y) + r1.ry * lat1
                    let z1 = zValues[i + 1] + zOffset

                    let mx = 0.5 * ((p0x + r0.rx * innerOff0) + (p1x + r1.rx * innerOff1))
                    let my = 0.5 * ((p0y + r0.ry * innerOff0) + (p1y + r1.ry * innerOff1))
                    let mz = 0.5 * (z0 + z1)
                    if isInsideOtherElevatedDeck(mx: mx, my: my, mz: mz) {
                        continue
                    }

                    let in0B = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * innerOff0, y: p0y + r0.ry * innerOff0, z: z0)
                    let in0T = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * innerOff0, y: p0y + r0.ry * innerOff0, z: z0 + railHeight)
                    let in1B = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * innerOff1, y: p1y + r1.ry * innerOff1, z: z1)
                    let in1T = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * innerOff1, y: p1y + r1.ry * innerOff1, z: z1 + railHeight)

                    let out0B = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * outerOff0, y: p0y + r0.ry * outerOff0, z: z0)
                    let out0T = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * outerOff0, y: p0y + r0.ry * outerOff0, z: z0 + railHeight)
                    let out1B = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * outerOff1, y: p1y + r1.ry * outerOff1, z: z1)
                    let out1T = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * outerOff1, y: p1y + r1.ry * outerOff1, z: z1 + railHeight)

                    let inwardNormal = SHJunction3DMath.localToSceneKit(x: -sideSign * r0.rx, y: -sideSign * r0.ry, z: 0)
                    let outwardNormal = SHJunction3DMath.localToSceneKit(x: sideSign * r0.rx, y: sideSign * r0.ry, z: 0)
                    // Top cap + inward & outward walls
                    if sideSign > 0 {
                        appendQuad(
                            PreparedVec3(x: in0T.x, y: in0T.y, z: in0T.z),
                            PreparedVec3(x: out0T.x, y: out0T.y, z: out0T.z),
                            PreparedVec3(x: out1T.x, y: out1T.y, z: out1T.z),
                            PreparedVec3(x: in1T.x, y: in1T.y, z: in1T.z),
                            normal: PreparedVec3(x: 0, y: 1, z: 0)
                        )
                        // Right guardrail inward-facing wall (facing driver, CCW normal -X)
                        appendQuad(
                            PreparedVec3(x: in0T.x, y: in0T.y, z: in0T.z),
                            PreparedVec3(x: in1T.x, y: in1T.y, z: in1T.z),
                            PreparedVec3(x: in1B.x, y: in1B.y, z: in1B.z),
                            PreparedVec3(x: in0B.x, y: in0B.y, z: in0B.z),
                            normal: PreparedVec3(x: inwardNormal.x, y: inwardNormal.y, z: inwardNormal.z)
                        )
                        // Right guardrail outward-facing wall (CCW normal +X)
                        appendQuad(
                            PreparedVec3(x: out1T.x, y: out1T.y, z: out1T.z),
                            PreparedVec3(x: out0T.x, y: out0T.y, z: out0T.z),
                            PreparedVec3(x: out0B.x, y: out0B.y, z: out0B.z),
                            PreparedVec3(x: out1B.x, y: out1B.y, z: out1B.z),
                            normal: PreparedVec3(x: outwardNormal.x, y: outwardNormal.y, z: outwardNormal.z)
                        )
                    } else {
                        appendQuad(
                            PreparedVec3(x: out0T.x, y: out0T.y, z: out0T.z),
                            PreparedVec3(x: in0T.x, y: in0T.y, z: in0T.z),
                            PreparedVec3(x: in1T.x, y: in1T.y, z: in1T.z),
                            PreparedVec3(x: out1T.x, y: out1T.y, z: out1T.z),
                            normal: PreparedVec3(x: 0, y: 1, z: 0)
                        )
                        // Left guardrail inward-facing wall (facing driver, CCW normal +X)
                        appendQuad(
                            PreparedVec3(x: in1T.x, y: in1T.y, z: in1T.z),
                            PreparedVec3(x: in0T.x, y: in0T.y, z: in0T.z),
                            PreparedVec3(x: in0B.x, y: in0B.y, z: in0B.z),
                            PreparedVec3(x: in1B.x, y: in1B.y, z: in1B.z),
                            normal: PreparedVec3(x: inwardNormal.x, y: inwardNormal.y, z: inwardNormal.z)
                        )
                        // Left guardrail outward-facing wall (CCW normal -X)
                        appendQuad(
                            PreparedVec3(x: out0T.x, y: out0T.y, z: out0T.z),
                            PreparedVec3(x: out1T.x, y: out1T.y, z: out1T.z),
                            PreparedVec3(x: out1B.x, y: out1B.y, z: out1B.z),
                            PreparedVec3(x: out0B.x, y: out0B.y, z: out0B.z),
                            normal: PreparedVec3(x: outwardNormal.x, y: outwardNormal.y, z: outwardNormal.z)
                        )
                    }
                }
            }

            guard !vertices.isEmpty else { return nil }
            return PreparedMeshData(vertices: vertices, normals: normals, texCoords: nil, colorData: nil, indices: indices)
        }

        /// Builds razor-sharp pure-3D vector polygon geometry for repeated V-chevrons and a prominent
        /// solid terminal exit arrowhead using a rigid local tangent frame `(cx, cy, tx, ty, rx, ry)` per symbol
        /// (zero bowtie distortion across 90° bends, elevation `z` still sampled along the roadway slope).
        @MainActor
        private static func makeCrisp3DChevronMesh(
            points: [CGPoint],
            zValues: [Float],
            cumulativeLengths: [Float],
            lateralOffsetAtArc: (Float) -> Float,
            chevronArcPositions: [Float],
            chevronWidth: Float,
            chevronLength: Float,
            chevronArmWidth: Float,
            terminalArrowArc: Float,
            terminalHeadWidth: Float,
            terminalHeadLength: Float,
            terminalStemWidth: Float,
            terminalStemLength: Float,
            zOffset: Float
        ) -> SCNGeometry? {
            guard points.count >= 2, cumulativeLengths.count == points.count, let totalLen = cumulativeLengths.last, totalLen.isFinite, totalLen >= 4.0 else {
                return nil
            }

            var vertices: [PreparedVec3] = []
            var normals: [PreparedVec3] = []
            var indices: [UInt32] = []

            func localRigidFrame(atArc sCenter: Float) -> (cx: Float, cy: Float, tx: Float, ty: Float, rx: Float, ry: Float, s: Float) {
                let clampedS = min(max(sCenter, 0.0), totalLen)
                let centerSample = SHJunction3DMath.samplePolyline3D(
                    points: points,
                    zValues: zValues,
                    cumulativeLengths: cumulativeLengths,
                    atArcMeters: clampedS
                )
                let sBack = max(0.0, clampedS - 1.5)
                let sFwd = min(totalLen, clampedS + 1.5)
                let pBack = SHJunction3DMath.samplePolyline3D(
                    points: points,
                    zValues: zValues,
                    cumulativeLengths: cumulativeLengths,
                    atArcMeters: sBack
                )
                let pFwd = SHJunction3DMath.samplePolyline3D(
                    points: points,
                    zValues: zValues,
                    cumulativeLengths: cumulativeLengths,
                    atArcMeters: sFwd
                )
                let dx = pFwd.x - pBack.x
                let dy = pFwd.y - pBack.y
                let dLen = hypot(dx, dy)
                let tx: Float = dLen > 1e-3 ? dx / dLen : centerSample.tx
                let ty: Float = dLen > 1e-3 ? dy / dLen : centerSample.ty
                let rx = ty
                let ry = -tx
                let baseLat = lateralOffsetAtArc(clampedS)
                let cx = centerSample.x + rx * baseLat
                let cy = centerSample.y + ry * baseLat
                return (cx, cy, tx, ty, rx, ry, clampedS)
            }

            func evalRigidPoint(
                frame: (cx: Float, cy: Float, tx: Float, ty: Float, rx: Float, ry: Float, s: Float),
                fwd: Float,
                lat: Float
            ) -> (x: Float, y: Float, z: Float) {
                let px = frame.cx + frame.tx * fwd + frame.rx * lat
                let py = frame.cy + frame.ty * fwd + frame.ry * lat
                let zS = min(max(frame.s + fwd, 0.0), totalLen)
                let pz = SHJunction3DMath.samplePolyline3D(
                    points: points,
                    zValues: zValues,
                    cumulativeLengths: cumulativeLengths,
                    atArcMeters: zS
                ).z + zOffset
                return (x: px, y: py, z: pz)
            }

            // 1. Crisp V-shaped pure-3D vector chevrons in rigid local tangent frames
            let halfW = chevronWidth * 0.5
            let halfL = chevronLength * 0.5
            let armW = min(halfW * 0.82, chevronArmWidth)
            let tipThick = min(chevronLength * 0.62, chevronArmWidth * 1.25)

            for sCenter in chevronArcPositions {
                let f = localRigidFrame(atArc: sCenter)
                let tip = evalRigidPoint(frame: f, fwd: halfL, lat: 0.0)
                let innerApex = evalRigidPoint(frame: f, fwd: halfL - tipThick, lat: 0.0)
                let leftOuter = evalRigidPoint(frame: f, fwd: -halfL, lat: -halfW)
                let leftInner = evalRigidPoint(frame: f, fwd: -halfL, lat: -halfW + armW)
                let rightInner = evalRigidPoint(frame: f, fwd: -halfL, lat: halfW - armW)
                let rightOuter = evalRigidPoint(frame: f, fwd: -halfL, lat: halfW)

                // Left arm (2 triangles)
                appendUpwardCCWTriangle(tip, leftOuter, leftInner, vertices: &vertices, normals: &normals, indices: &indices)
                appendUpwardCCWTriangle(tip, leftInner, innerApex, vertices: &vertices, normals: &normals, indices: &indices)
                // Right arm (2 triangles)
                appendUpwardCCWTriangle(tip, innerApex, rightInner, vertices: &vertices, normals: &normals, indices: &indices)
                appendUpwardCCWTriangle(tip, rightInner, rightOuter, vertices: &vertices, normals: &normals, indices: &indices)
            }

            // 2. Prominent solid 3D vector terminal exit arrow in a single rigid local tangent frame
            let termFrame = localRigidFrame(atArc: terminalArrowArc)
            let headHalfW = terminalHeadWidth * 0.5
            let stemHalfW = terminalStemWidth * 0.5
            let arrowTip = evalRigidPoint(frame: termFrame, fwd: terminalHeadLength, lat: 0.0)
            let headLeft = evalRigidPoint(frame: termFrame, fwd: 0.0, lat: -headHalfW)
            let headRight = evalRigidPoint(frame: termFrame, fwd: 0.0, lat: headHalfW)

            let stemTopL = evalRigidPoint(frame: termFrame, fwd: 0.15, lat: -stemHalfW)
            let stemTopR = evalRigidPoint(frame: termFrame, fwd: 0.15, lat: stemHalfW)
            let stemBotL = evalRigidPoint(frame: termFrame, fwd: -terminalStemLength, lat: -stemHalfW)
            let stemBotR = evalRigidPoint(frame: termFrame, fwd: -terminalStemLength, lat: stemHalfW)

            // Arrowhead triangle
            appendUpwardCCWTriangle(arrowTip, headLeft, headRight, vertices: &vertices, normals: &normals, indices: &indices)
            // Arrow stem quad (2 triangles)
            appendUpwardCCWTriangle(stemTopL, stemBotL, stemBotR, vertices: &vertices, normals: &normals, indices: &indices)
            appendUpwardCCWTriangle(stemTopL, stemBotR, stemTopR, vertices: &vertices, normals: &normals, indices: &indices)

            guard !vertices.isEmpty else { return nil }
            return makeSCNGeometry(
                from: PreparedMeshData(vertices: vertices, normals: normals, texCoords: nil, colorData: nil, indices: indices)
            )
        }

        // MARK: - Thread-Safe Pure CoreGraphics Procedural Textures (scale = 1.0 + 16x Anisotropic)

        private static func renderRGBAImage(
            width: Int,
            height: Int,
            opaque: Bool = true,
            draw: (CGContext) -> Void
        ) -> UIImage {
            guard width > 0, height > 0 else { return UIImage() }
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let alphaInfo = opaque
                ? CGImageAlphaInfo.noneSkipLast.rawValue
                : CGImageAlphaInfo.premultipliedLast.rawValue
            guard let cg = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: alphaInfo
            ) else {
                return UIImage()
            }
            // Match UIKit UIGraphicsImageRenderer coordinate space (top-left origin, +Y down) before drawing.
            cg.translateBy(x: 0, y: CGFloat(height))
            cg.scaleBy(x: 1, y: -1)
            draw(cg)
            guard let cgImg = cg.makeImage() else { return UIImage() }
            return UIImage(cgImage: cgImg, scale: 1.0, orientation: .up)
        }

        static func makeSkyGradientImage(isDark: Bool) -> UIImage {
            let width = 4
            let height = 128
            return renderRGBAImage(width: width, height: height, opaque: true) { cg in
                let colors: [CGColor] = isDark
                    ? [
                        hexToRGBA("#101E38").makeCGColor(),
                        hexToRGBA("#172A49").makeCGColor(),
                        hexToRGBA("#1E355A").makeCGColor()
                    ]
                    : [
                        hexToRGBA("#BFD8F2").makeCGColor(),
                        hexToRGBA("#DCEAF8").makeCGColor(),
                        hexToRGBA("#EDF1F6").makeCGColor()
                    ]
                let locations: [CGFloat] = [0.0, 0.52, 1.0]
                if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) {
                    cg.drawLinearGradient(
                        grad,
                        start: CGPoint(x: 0, y: 0),
                        end: CGPoint(x: 0, y: CGFloat(height)),
                        options: []
                    )
                }
            }
        }

        /// Compact 16×16 pixel-exact uniform asphalt texture for clean urban intersection plazas.
        /// Matches `makeMultiLaneAsphaltTexture`'s exact renderer & `#2C3F5A` / `#B4C9E2` fill for ΔRGB = 0 seamless joins.
        static func makeCleanPlazaTexture(isDark: Bool) -> UIImage {
            let sizePx = 16
            return renderRGBAImage(width: sizePx, height: sizePx, opaque: true) { cg in
                let bg = hexToRGBA(isDark ? "#2C3F5A" : "#B4C9E2")
                cg.setFillColor(bg.makeCGColor())
                cg.fill(CGRect(x: 0, y: 0, width: sizePx, height: sizePx))
            }
        }

        /// Compact 16×16 pixel-exact pure asphalt Pass 2 texture for roads directly connected to the current junction
        /// (cross-streets, roundabout rings, adjacent branches): borders are now rendered exclusively by Pass 1,
        /// and `#2C3F5A` / `#B4C9E2` guarantees ΔRGB = 0 seamless joins with `makeCleanPlazaTexture` & active decks.
        static func makeConnectedContextRoadTexture(isDark: Bool) -> UIImage {
            makeCleanPlazaTexture(isDark: isDark)
        }

        /// Unified 1024×1024 pure-asphalt Pass 2 texture shared identically by approach, exit, and competing branches:
        /// - Outer white/casing edges are rendered exclusively by Pass 1 (zero baked outer edge lines!)
        /// - Identical asphalt base (`#2C3F5A` dark / `#B4C9E2` light) for ΔRGB = 0 continuity across `sFork` & plazas
        /// - Exact `(N - 1)` dashed lane dividers calibrated onto the inset Pass 2 width `(roadWidth - 2 * borderW)`
        private static func makeMultiLaneAsphaltTexture(
            laneCount: Int,
            recommendedLaneMask: UInt8,
            laneArrowMasks: [UInt16],
            showLaneDividers: Bool = true,
            isDark: Bool,
            routeAccentHex: String
        ) -> UIImage {
            _ = routeAccentHex
            let clampedLanes = max(1, min(6, laneCount))
            let sizePx = 1024
            let width = CGFloat(sizePx)
            let height = CGFloat(sizePx)

            let physicalRoadW = Float(clampedLanes) * SHJunction3DMath.standardLaneWidthMeters
            let physicalInnerW = max(0.20, physicalRoadW - 2.0 * SHJunction3DMath.borderWidthMeters)
            let divPx = max(8.0, round(width * CGFloat(0.14 / physicalInnerW)))
            let calibratedLanePx = width * CGFloat(SHJunction3DMath.standardLaneWidthMeters / physicalInnerW)

            return renderRGBAImage(width: sizePx, height: sizePx, opaque: true) { cg in
                let bg = hexToRGBA(isDark ? "#2C3F5A" : "#B4C9E2")
                cg.setFillColor(bg.makeCGColor())
                cg.fill(CGRect(x: 0, y: 0, width: width, height: height))

                // 1. Exact (N - 1) dashed lane dividers calibrated onto Pass 2 inset width `(roadWidth - 2 * borderW)`
                //    (NEVER drawn for 1-lane roads OR when showLaneDividers == false / payload.laneCount == 0!)
                if showLaneDividers && clampedLanes > 1 {
                    let dashH: CGFloat = 304.0
                    if !isDark {
                        let softDivPx = divPx + 4.0
                        cg.setFillColor(hexToRGBA("#5B7391", alpha: 0.34).makeCGColor())
                        for divIdx in 1..<clampedLanes {
                            let u = SHJunction3DMath.calibratedPass2LaneDividerU(
                                dividerIndex: divIdx,
                                laneCount: clampedLanes
                            )
                            let cx = CGFloat(u) * width
                            cg.fill(CGRect(x: cx - softDivPx * 0.5, y: 66.0, width: softDivPx, height: dashH + 4.0))
                            cg.fill(CGRect(x: cx - softDivPx * 0.5, y: 578.0, width: softDivPx, height: dashH + 4.0))
                        }
                    }
                    let dashColor = isDark
                        ? PreparedRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 0.84)
                        : hexToRGBA("#F8FBFF", alpha: 0.96)
                    cg.setFillColor(dashColor.makeCGColor())
                    for divIdx in 1..<clampedLanes {
                        let u = SHJunction3DMath.calibratedPass2LaneDividerU(
                            dividerIndex: divIdx,
                            laneCount: clampedLanes
                        )
                        let cx = CGFloat(u) * width
                        cg.fill(CGRect(x: cx - divPx * 0.5, y: 68.0, width: divPx, height: dashH))
                        cg.fill(CGRect(x: cx - divPx * 0.5, y: 580.0, width: divPx, height: dashH))
                    }
                }

                // 2. Crisp 1024x1024 pavement lane arrow markings aligned to calibrated Pass 2 lane centers
                //    (drawn whenever laneArrowMasks is non-empty, independent of baked vs pure-3D vector dividers)
                if !laneArrowMasks.isEmpty {
                    for laneIdx in 0..<clampedLanes {
                        let mask: UInt16 = laneIdx < laneArrowMasks.count ? laneArrowMasks[laneIdx] : 0
                        guard mask != 0 else { continue }
                        let isRec = recommendedLaneMask == 0 || ((Int(recommendedLaneMask) & (1 << laneIdx)) != 0)
                        let arrowColor: PreparedRGBAColor
                        if isDark {
                            arrowColor = isRec
                                ? PreparedRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 0.96)
                                : PreparedRGBAColor(r: 1.0, g: 1.0, b: 1.0, a: 0.44)
                        } else {
                            arrowColor = isRec
                                ? hexToRGBA("#2C476B", alpha: 0.90)
                                : hexToRGBA("#536D8E", alpha: 0.50)
                        }
                        let uCenter = SHJunction3DMath.calibratedPass2LaneCenterU(
                            laneIndex: laneIdx,
                            laneCount: clampedLanes
                        )
                        let cx = CGFloat(uCenter) * width
                        drawPavementLaneArrow(
                            in: cg,
                            mask: mask,
                            centerX: cx,
                            centerY: height * 0.50,
                            laneWidth: calibratedLanePx,
                            textureHeight: height,
                            color: arrowColor
                        )
                    }
                }
            }
        }

        private static func drawPavementLaneArrow(
            in cg: CGContext,
            mask: UInt16,
            centerX: CGFloat,
            centerY: CGFloat,
            laneWidth: CGFloat,
            textureHeight: CGFloat,
            color: PreparedRGBAColor
        ) {
            let hasStraight = (mask & 0x02) != 0 || (mask & 0x40) != 0
            let hasRight = (mask & 0x08) != 0
            let hasLeft = (mask & 0x20) != 0
            let hasUTurn = (mask & 0x80) != 0

            let scaleFactor = textureHeight / 512.0
            let scaleX = min(laneWidth * 0.62, 108.0 * scaleFactor)
            let halfH: CGFloat = 108.0 * scaleFactor
            let strokeW = max(7.0 * scaleFactor, min(14.0 * scaleFactor, laneWidth * 0.115))
            let headLen = max(20.0 * scaleFactor, strokeW * 2.4)
            let headHalfW = max(14.0 * scaleFactor, strokeW * 1.55)

            // Forward along route is +Y in UIKit texture space (tail at centerY - halfH, tip at centerY + halfH)
            let tailY = centerY - halfH
            let midY = centerY + halfH * 0.08
            let straightTipY = centerY + halfH

            let arrowCGColor = color.makeCGColor()
            cg.saveGState()
            cg.setStrokeColor(arrowCGColor)
            cg.setFillColor(arrowCGColor)
            cg.setLineWidth(strokeW)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)

            func drawArrowhead(tip: CGPoint, dirX: CGFloat, dirY: CGFloat) {
                let len = max(1e-3, hypot(dirX, dirY))
                let ux = dirX / len
                let uy = dirY / len
                let px = -uy
                let py = ux
                let baseX = tip.x - ux * headLen
                let baseY = tip.y - uy * headLen
                cg.beginPath()
                cg.move(to: tip)
                cg.addLine(to: CGPoint(x: baseX + px * headHalfW, y: baseY + py * headHalfW))
                cg.addLine(to: CGPoint(x: baseX - px * headHalfW, y: baseY - py * headHalfW))
                cg.closePath()
                cg.fillPath()
            }

            let drawDefaultStraight = !hasStraight && !hasLeft && !hasRight && !hasUTurn

            // Shared vertical trunk from tail to junction fork point
            let trunkEndY = (hasStraight || drawDefaultStraight) ? (straightTipY - headLen * 0.72) : midY
            cg.beginPath()
            cg.move(to: CGPoint(x: centerX, y: tailY))
            cg.addLine(to: CGPoint(x: centerX, y: trunkEndY))
            cg.strokePath()

            if hasStraight || drawDefaultStraight {
                drawArrowhead(tip: CGPoint(x: centerX, y: straightTipY), dirX: 0, dirY: 1)
            }

            if hasLeft {
                let branchTip = CGPoint(x: centerX - scaleX * 0.56, y: centerY + halfH * 0.44)
                let ctrl = CGPoint(x: centerX, y: centerY + halfH * 0.36)
                let dx = branchTip.x - ctrl.x
                let dy = branchTip.y - ctrl.y
                let dLen = max(1e-3, hypot(dx, dy))
                let stemEnd = CGPoint(
                    x: branchTip.x - (dx / dLen) * headLen * 0.72,
                    y: branchTip.y - (dy / dLen) * headLen * 0.72
                )
                cg.beginPath()
                cg.move(to: CGPoint(x: centerX, y: midY))
                cg.addQuadCurve(to: stemEnd, control: ctrl)
                cg.strokePath()
                drawArrowhead(tip: branchTip, dirX: dx, dirY: dy)
            }

            if hasRight {
                let branchTip = CGPoint(x: centerX + scaleX * 0.56, y: centerY + halfH * 0.44)
                let ctrl = CGPoint(x: centerX, y: centerY + halfH * 0.36)
                let dx = branchTip.x - ctrl.x
                let dy = branchTip.y - ctrl.y
                let dLen = max(1e-3, hypot(dx, dy))
                let stemEnd = CGPoint(
                    x: branchTip.x - (dx / dLen) * headLen * 0.72,
                    y: branchTip.y - (dy / dLen) * headLen * 0.72
                )
                cg.beginPath()
                cg.move(to: CGPoint(x: centerX, y: midY))
                cg.addQuadCurve(to: stemEnd, control: ctrl)
                cg.strokePath()
                drawArrowhead(tip: branchTip, dirX: dx, dirY: dy)
            }

            if hasUTurn {
                let loopRadius = min(scaleX * 0.36, 30.0 * scaleFactor)
                let arcCenter = CGPoint(x: centerX - loopRadius, y: centerY + halfH * 0.36)
                let endTip = CGPoint(x: centerX - loopRadius * 2.0, y: centerY - halfH * 0.10)
                cg.beginPath()
                cg.move(to: CGPoint(x: centerX, y: midY))
                cg.addLine(to: CGPoint(x: centerX, y: arcCenter.y))
                cg.addArc(center: arcCenter, radius: loopRadius, startAngle: 0, endAngle: .pi, clockwise: false)
                cg.addLine(to: CGPoint(x: endTip.x, y: endTip.y + headLen * 0.72))
                cg.strokePath()
                drawArrowhead(tip: endTip, dirX: 0, dirY: -1)
            }

            cg.restoreGState()
        }

        // MARK: - Deterministic GPU Resource Cleanup

        @MainActor
        static func purgeChildren(of parent: SCNNode) {
            let children = parent.childNodes
            for child in children {
                if child.parent != nil {
                    child.removeFromParentNode()
                }
                stripDetachedSubtreeResources(child)
            }
        }

        @MainActor
        static func purgeSubtree(_ node: SCNNode) {
            if node.parent != nil {
                node.removeFromParentNode()
            }
            stripDetachedSubtreeResources(node)
        }

        @MainActor
        private static func stripDetachedSubtreeResources(_ node: SCNNode) {
            let children = node.childNodes
            for child in children {
                stripDetachedSubtreeResources(child)
            }
            node.removeAllActions()
            node.removeAllAnimations()
            if let geom = node.geometry {
                for mat in geom.materials {
                    mat.diffuse.removeAllAnimations()
                    mat.emission.removeAllAnimations()
                    mat.diffuse.contents = nil
                    mat.emission.contents = nil
                }
                geom.materials = []
                node.geometry = nil
            }
            node.light = nil
            node.camera = nil
            node.constraints = nil
        }
}

private extension UIColor {
    convenience init(shioriHex: String) {
        let cleaned = shioriHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&rgb)
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: 1.0)
    }
}
#endif
