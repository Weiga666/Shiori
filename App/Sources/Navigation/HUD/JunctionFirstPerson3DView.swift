import SwiftUI
import CoreLocation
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

// MARK: - Pure Logic Layer (100% Unit-Testable Without SceneKit Runtime)

public enum SHJunction3DMath {
    public static let defaultCameraFovDegrees: CGFloat = 54.0
    public static let defaultCameraZNear: Double = 0.8
    public static let defaultCameraZFar: Double = 260.0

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
            acc += hypot(dx, dy)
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
            let d = Float(hypot(target.x - p.x, target.y - p.y))
            return (0.0, p, d)
        }
        let cum = (cumulativeLengths?.count == polyline.count) ? cumulativeLengths! : cumulativeArcLengths(polyline)
        var bestD2: Float = .greatestFiniteMagnitude
        var bestS: Float = 0.0
        var bestPt: CGPoint = polyline[0]
        let tx = Float(target.x)
        let ty = Float(target.y)

        for i in 0..<(polyline.count - 1) {
            let ax = Float(polyline[i].x)
            let ay = Float(polyline[i].y)
            let bx = Float(polyline[i + 1].x)
            let by = Float(polyline[i + 1].y)
            let vx = bx - ax
            let vy = by - ay
            let len2 = vx * vx + vy * vy
            let t: Float = len2 > 1e-6 ? min(max(((tx - ax) * vx + (ty - ay) * vy) / len2, 0.0), 1.0) : 0.0
            let px = ax + vx * t
            let py = ay + vy * t
            let d2 = (tx - px) * (tx - px) + (ty - py) * (ty - py)
            if d2 < bestD2 {
                bestD2 = d2
                bestS = cum[i] + sqrt(len2) * t
                bestPt = CGPoint(x: CGFloat(px), y: CGFloat(py))
            }
        }
        return (bestS, bestPt, sqrt(bestD2))
    }

    public static func samplePolyline3D(
        points: [CGPoint],
        zValues: [Float],
        cumulativeLengths: [Float],
        atArcMeters s: Float
    ) -> (x: Float, y: Float, z: Float, tx: Float, ty: Float) {
        guard points.count >= 2 else {
            let p = points.first ?? .zero
            let z = zValues.first ?? 0.0
            return (Float(p.x), Float(p.y), z, 0.0, 1.0)
        }
        let safeZ = zValues.count == points.count ? zValues : Array(repeating: Float(0.0), count: points.count)
        let total = cumulativeLengths.last ?? 0.0
        let clampedS = min(max(s, 0.0), total)

        for i in 0..<(points.count - 1) {
            let s0 = cumulativeLengths[i]
            let s1 = cumulativeLengths[i + 1]
            let segLen = s1 - s0
            if clampedS <= s1 || i == points.count - 2 {
                let t: Float = segLen > 1e-4 ? min(max((clampedS - s0) / segLen, 0.0), 1.0) : 0.0
                let ax = Float(points[i].x)
                let ay = Float(points[i].y)
                let bx = Float(points[i + 1].x)
                let by = Float(points[i + 1].y)
                let x = ax + (bx - ax) * t
                let y = ay + (by - ay) * t
                let z = safeZ[i] + (safeZ[i + 1] - safeZ[i]) * t
                let dx = bx - ax
                let dy = by - ay
                let invLen = hypot(dx, dy)
                let tx: Float = invLen > 1e-4 ? dx / invLen : 0.0
                let ty: Float = invLen > 1e-4 ? dy / invLen : 1.0
                return (x, y, z, tx, ty)
            }
        }
        let last = points.last ?? .zero
        return (Float(last.x), Float(last.y), safeZ.last ?? 0.0, 0.0, 1.0)
    }

    /// Selects the target fork apex closest to origin `(0, 0)` within `<= 35m`
    /// so distant pre-fork alleys never hijack camera/gantry/narrowing anchors.
    /// Falls back to `.zero` (the maneuver vertex emitted by `NavSessionActor`) when none qualify.
    public static func primaryForkPoint(in forkPoints: [CGPoint]) -> CGPoint {
        var bestPoint: CGPoint? = nil
        var bestDist: Double = .greatestFiniteMagnitude
        for pt in forkPoints {
            let d = hypot(Double(pt.x), Double(pt.y))
            if d.isFinite && d <= 35.0 && d < bestDist {
                bestDist = d
                bestPoint = pt
            }
        }
        return bestPoint ?? .zero
    }

    /// Computes static golden-angle elevated 3D camera eye & look-at pose anchored to the primary fork
    /// (completely independent of live GPS movement), clearing uphill overpass crests, centering dual
    /// Y-fork branches laterally, and strictly enforcing overhead viaduct anti-clipping clearance.
    public static func computeFirstPersonCameraPose(
        activeRoutePoints: [CGPoint],
        activeRouteZ: [Float],
        forkPoints: [CGPoint],
        userLocalPoint: CGPoint?,
        overheadCandidates: [SHJunction3DSegmentElevationProfile]
    ) -> SHJunction3DCameraPose {
        _ = userLocalPoint // Static fork framing: ignore live GPS position for camera placement
        guard activeRoutePoints.count >= 2 else {
            let eye = localToSceneKit(x: 0, y: -30, z: 8.5)
            let look = localToSceneKit(x: 0, y: 22, z: 0.6)
            return SHJunction3DCameraPose(
                eyeX: 0, eyeY: -30, eyeZ: 8.5,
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

        // Golden elevated static viewpoint: 30m ahead of primary fork looking 22m past the fork
        let sCam = max(0.0, sFork - 30.0)
        let sLook = min(totalLen, sFork + 22.0)

        let camSample = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: sCam)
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
        var finalLookX = lookSample.x
        var finalLookY = lookSample.y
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

        let deckZ = camSample.z
        var eyeZ = max(deckZ + 8.5, maxForkAheadZ + 5.2)
        var lowestOverheadZ: Float = .greatestFiniteMagnitude
        let camXY = CGPoint(x: CGFloat(camSample.x), y: CGFloat(camSample.y))

        for seg in overheadCandidates where !seg.isOnActiveRoute && seg.points.count >= 2 {
            let segZ = resolvedSegmentZ(pointsCount: seg.points.count, localZ: seg.zValues, isElevated: seg.isElevated, isTunnel: false)
            if let hitZ = nearestZWithinRadius(point: camXY, radius: 8.0, polyline: seg.points, zValues: segZ),
               hitZ > deckZ + 1.5 {
                if hitZ < lowestOverheadZ {
                    lowestOverheadZ = hitZ
                }
            }
        }

        var wasClamped = false
        if lowestOverheadZ < .greatestFiniteMagnitude {
            let clamped = max(deckZ + 1.8, min(eyeZ, lowestOverheadZ - 1.5))
            if clamped < eyeZ - 1e-4 {
                wasClamped = true
            }
            eyeZ = clamped
        }

        let lookZ = lookSample.z + 0.6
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
        userLocalPoint: CGPoint?
    ) -> SHJunction3DCameraPose {
        let routeZ = resolvedActiveRouteZ(for: geometry)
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
            activeRoutePoints: geometry.activeRoutePoints,
            activeRouteZ: routeZ,
            forkPoints: geometry.forkPoints,
            userLocalPoint: userLocalPoint,
            overheadCandidates: candidates
        )
    }

    /// Line-of-sight guard for 3D OSM buildings:
    /// - Culls any building within `< 6.0m` of `activeRoutePoints`
    /// - Fades buildings inside the camera-to-fork corridor (`±12m` lateral between camera and fork) to `0.10`
    /// - Renders surrounding context buildings semi-transparently (`0.62` dark / `0.36` light)
    public static func evaluateBuildingVisibility(
        building: SHJunctionLocalBuilding,
        activeRoutePoints: [CGPoint],
        cameraLocalXY: CGPoint,
        forkLocalXY: CGPoint,
        isDark: Bool
    ) -> SHJunctionBuildingVisibility {
        if activeRoutePoints.count >= 2 {
            let centroidDist = minDistanceToPolyline2D(building.centroid, polyline: activeRoutePoints)
            if centroidDist < 6.0 {
                return .culled
            }
            for vertex in building.footprint {
                if minDistanceToPolyline2D(vertex, polyline: activeRoutePoints) < 6.0 {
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

        return .visible(alpha: isDark ? 0.62 : 0.36)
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
        guard polyline.count >= 2 else {
            if let first = polyline.first {
                return Float(hypot(target.x - first.x, target.y - first.y))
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
            let vx = bx - ax
            let vy = by - ay
            let len2 = vx * vx + vy * vy
            let t: Float = len2 > 1e-6 ? min(max(((tx - ax) * vx + (ty - ay) * vy) / len2, 0.0), 1.0) : 0.0
            let px = ax + vx * t
            let py = ay + vy * t
            let d2 = (tx - px) * (tx - px) + (ty - py) * (ty - py)
            if d2 < bestD2 { bestD2 = d2 }
        }
        return sqrt(bestD2)
    }

    private static func nearestZWithinRadius(
        point: CGPoint,
        radius: Float,
        polyline: [CGPoint],
        zValues: [Float]
    ) -> Float? {
        guard polyline.count >= 2, zValues.count == polyline.count else { return nil }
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
            let vx = bx - ax
            let vy = by - ay
            let len2 = vx * vx + vy * vy
            let t: Float = len2 > 1e-6 ? min(max(((tx - ax) * vx + (ty - ay) * vy) / len2, 0.0), 1.0) : 0.0
            let px = ax + vx * t
            let py = ay + vy * t
            let d2 = (tx - px) * (tx - px) + (ty - py) * (ty - py)
            if d2 <= bestD2 {
                bestD2 = d2
                bestZ = zValues[i] + (zValues[i + 1] - zValues[i]) * t
            }
        }
        return bestZ
    }
}

// MARK: - SwiftUI Entrypoint

/// Real-time SceneKit 3D first-person junction renderer with Metal background safety,
/// incremental node updates (zero per-tick mesh allocation), overhead gantry signboards,
/// safe bridge piers, and semi-transparent OSM buildings.
public struct JunctionFirstPerson3DView: View {
    public let payload: SHJunctionFallbackPayload
    public let geometry: SHJunctionLocalGeometry
    public let buildings: [SHJunctionLocalBuilding]
    public let isDark: Bool
    public let routeGlowHex: String
    public let userCoordinate: CLLocationCoordinate2D?
    public let userHeadingDegrees: Double

    public init(
        payload: SHJunctionFallbackPayload,
        geometry: SHJunctionLocalGeometry,
        buildings: [SHJunctionLocalBuilding] = [],
        isDark: Bool,
        routeGlowHex: String,
        userCoordinate: CLLocationCoordinate2D? = nil,
        userHeadingDegrees: Double = 0.0
    ) {
        self.payload = payload
        self.geometry = geometry
        self.buildings = buildings
        self.isDark = isDark
        self.routeGlowHex = routeGlowHex
        self.userCoordinate = userCoordinate
        self.userHeadingDegrees = userHeadingDegrees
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
            userHeadingDegrees: userHeadingDegrees
        )
        #else
        Color(isDark ? .black : .gray)
        #endif
    }
}

// MARK: - SceneKit UIViewRepresentable & Metal-Safe Static Coordinator

#if canImport(SceneKit) && canImport(UIKit)
private final class StaticJunctionSCNView: SCNView {
    var onNeedsStaticRedraw: (() -> Void)?
    private var lastLaidOutSize: CGSize = .zero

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
        if dw > 0.5 || dh > 0.5 {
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
        lastLaidOutSize = bounds.size
        onNeedsStaticRedraw?()
    }
}

private struct JunctionFirstPerson3DRepresentable: UIViewRepresentable {
    let payload: SHJunctionFallbackPayload
    let geometry: SHJunctionLocalGeometry
    let buildings: [SHJunctionLocalBuilding]
    let isDark: Bool
    let routeGlowHex: String
    let userCoordinate: CLLocationCoordinate2D?
    let userHeadingDegrees: Double

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> SCNView {
        let scnView = StaticJunctionSCNView(frame: .zero)
        scnView.backgroundColor = isDark
            ? UIColor(shioriHex: "#182C4D")
            : UIColor(shioriHex: "#CFE3F7")
        scnView.preferredFramesPerSecond = 30
        scnView.antialiasingMode = .multisampling2X
        scnView.allowsCameraControl = false
        scnView.autoenablesDefaultLighting = false
        scnView.rendersContinuously = false
        scnView.isPlaying = false
        scnView.isUserInteractionEnabled = false

        context.coordinator.attach(scnView: scnView)
        context.coordinator.sync(
            on: scnView,
            payload: payload,
            geometry: geometry,
            buildings: buildings,
            isDark: isDark,
            routeGlowHex: routeGlowHex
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
            routeGlowHex: routeGlowHex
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

        private var lastRoadSignature: String?
        private var lastIsDark: Bool?
        private var lastBuildings: [SHJunctionLocalBuilding] = []
        private var isPausedForLifecycle: Bool = false
        private var pendingStaticRenderFrames: Int = 0

        private var cachedSignboardImage: UIImage?
        private var cachedSignboardKey: String?
        private var cachedMultiLaneAsphaltImage: UIImage?
        private var cachedMultiLaneAsphaltKey: String?
        private var cachedExitAsphaltImage: UIImage?
        private var cachedExitAsphaltKey: String?
        private var cachedCompetingRoadImage: UIImage?
        private var cachedCompetingRoadDark: Bool?
        private var cachedSkyImage: UIImage?
        private var cachedSkyDark: Bool?

        private var lifecycleObservers: [NSObjectProtocol] = []

        func attach(scnView: SCNView) {
            scnViewRef = scnView
            pendingStaticRenderFrames = 0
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
            cam.fieldOfView = SHJunction3DMath.defaultCameraFovDegrees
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
                staticView.onNeedsStaticRedraw = { [weak self, weak staticView] in
                    guard let self, let staticView else { return }
                    self.requestStaticFrameRender(on: staticView, frames: 2)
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

        /// Deterministic 2-frame Metal render pulse: guarantees CAMetalLayer commits & presents
        /// the updated static frame on initial attach, resize, or foreground resume, then drops
        /// immediately back to `rendersContinuously = false` (0% ongoing GPU/CPU load).
        private func requestStaticFrameRender(on scnView: SCNView, frames: Int = 2) {
            guard UIApplication.shared.applicationState == .active,
                  !isPausedForLifecycle,
                  scnView.window != nil,
                  scnView.bounds.width > 1,
                  scnView.bounds.height > 1 else {
                return
            }
            pendingStaticRenderFrames = max(pendingStaticRenderFrames, frames)
            scnView.scene?.isPaused = false
            scnView.rendersContinuously = true
            SCNTransaction.flush()
        }

        nonisolated func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
            Task { @MainActor [weak self] in
                self?.handleStaticFrameRendered()
            }
        }

        private func handleStaticFrameRendered() {
            pendingStaticRenderFrames = max(0, pendingStaticRenderFrames - 1)
            if pendingStaticRenderFrames == 0
                || isPausedForLifecycle
                || UIApplication.shared.applicationState != .active {
                pendingStaticRenderFrames = 0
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
            pendingStaticRenderFrames = 0
            scnViewRef?.rendersContinuously = false
            scnViewRef?.isPlaying = false
            scene?.isPaused = true
        }

        private func resumeFromBackground() {
            guard UIApplication.shared.applicationState == .active else { return }
            let thermal = ProcessInfo.processInfo.thermalState
            guard thermal != .serious && thermal != .critical else {
                pauseForBackground()
                return
            }
            isPausedForLifecycle = false
            if let scnView = scnViewRef {
                requestStaticFrameRender(on: scnView, frames: 2)
            }
        }

        func teardown(scnView: SCNView) {
            removeLifecycleObservers()
            isPausedForLifecycle = true
            pendingStaticRenderFrames = 0
            if let staticView = scnView as? StaticJunctionSCNView {
                staticView.onNeedsStaticRedraw = nil
            }
            scnView.rendersContinuously = false
            scnView.isPlaying = false
            scnView.delegate = nil
            if let root = scene?.rootNode {
                Self.purgeSubtree(root)
            }
            scnView.scene?.isPaused = true
            scene?.isPaused = true
            scene?.background.contents = nil
            scnView.scene = nil
            scene = nil
            roadRootNode = nil
            buildingsRootNode = nil
            cameraNode = nil
            groundNode = nil
            ambientLightNode = nil
            directionalLightNode = nil
            scnViewRef = nil
            cachedSignboardImage = nil
            cachedSignboardKey = nil
            cachedMultiLaneAsphaltImage = nil
            cachedMultiLaneAsphaltKey = nil
            cachedExitAsphaltImage = nil
            cachedExitAsphaltKey = nil
            cachedCompetingRoadImage = nil
            cachedCompetingRoadDark = nil
            cachedSkyImage = nil
            cachedSkyDark = nil
            lastBuildings = []
            lastRoadSignature = nil
            lastIsDark = nil
        }

        func sync(
            on scnView: SCNView,
            payload: SHJunctionFallbackPayload,
            geometry: SHJunctionLocalGeometry,
            buildings: [SHJunctionLocalBuilding],
            isDark: Bool,
            routeGlowHex: String
        ) {
            // Strict P0 Metal safety: never mutate or draw while app is backgrounded/inactive
            guard UIApplication.shared.applicationState == .active, !isPausedForLifecycle else {
                pendingStaticRenderFrames = 0
                scnView.isPlaying = false
                scnView.rendersContinuously = false
                scene?.isPaused = true
                return
            }
            guard let scene else { return }

            let arrowSig = payload.laneArrowMasks.map(String.init).joined(separator: ",")
            let roadSignature = "\(payload.junctionKey)|\(isDark)|\(routeGlowHex)|\(payload.laneCount)|\(payload.recommendedLaneMask)|\(arrowSig)|\(payload.signpostBoardStyle)|\(payload.signpostText ?? "")|\(payload.roadName)|\(payload.maneuver.sfSymbolName)"

            let needsAtmosphereRebuild = (lastIsDark != isDark)
            let needsRoadRebuild = (lastRoadSignature != roadSignature)
            let needsBuildingsRebuild = needsRoadRebuild || (lastBuildings != buildings)

            // Zero-cost static early-out: nothing structural changed -> 0% GPU work!
            guard needsAtmosphereRebuild || needsRoadRebuild || needsBuildingsRebuild else {
                return
            }

            let pose = SHJunction3DMath.computeFirstPersonCameraPose(
                geometry: geometry,
                userLocalPoint: nil
            )

            if needsAtmosphereRebuild {
                lastIsDark = isDark
                configureAtmosphere(on: scene, scnView: scnView, isDark: isDark)
            }

            if needsRoadRebuild {
                lastRoadSignature = roadSignature
                rebuildRoadScene(
                    payload: payload,
                    geometry: geometry,
                    isDark: isDark,
                    routeGlowHex: routeGlowHex
                )
                applyStaticCameraTransform(pose: pose)
            }

            if needsBuildingsRebuild {
                lastBuildings = buildings
                rebuildBuildingsScene(
                    buildings: buildings,
                    geometry: geometry,
                    cameraLocalXY: CGPoint(x: CGFloat(pose.eyeX), y: CGFloat(pose.eyeY)),
                    isDark: isDark
                )
            }

            requestStaticFrameRender(on: scnView, frames: 2)
        }

        // MARK: - Atmosphere & Fog

        private func configureAtmosphere(on scene: SCNScene, scnView: SCNView, isDark: Bool) {
            let fogColor = isDark ? UIColor(shioriHex: "#182C4D") : UIColor(shioriHex: "#C7DFF6")
            scnView.backgroundColor = fogColor
            scene.fogColor = fogColor
            scene.fogStartDistance = 95.0
            scene.fogEndDistance = 210.0
            scene.fogDensityExponent = 1.25

            if cachedSkyDark != isDark || cachedSkyImage == nil {
                cachedSkyDark = isDark
                cachedSkyImage = Self.makeSkyGradientImage(isDark: isDark)
            }
            scene.background.contents = cachedSkyImage

            if let amb = ambientLightNode?.light {
                amb.color = isDark ? UIColor(shioriHex: "#9EB7DC") : UIColor(shioriHex: "#EBF2FA")
                amb.intensity = isDark ? 920 : 950
            }
            if let dir = directionalLightNode?.light {
                dir.color = isDark ? UIColor(shioriHex: "#C7DCFA") : UIColor(shioriHex: "#FFFDF7")
                dir.intensity = isDark ? 780 : 940
            }
            if let gMat = groundNode?.geometry?.firstMaterial {
                gMat.diffuse.contents = isDark ? UIColor(shioriHex: "#13223B") : UIColor(shioriHex: "#D5E1EC")
                gMat.lightingModel = .constant
                gMat.writesToDepthBuffer = true
            }
        }

        // MARK: - Crisp Texture Sampler Helper

        private static func configureCrispTextureSampler(_ prop: SCNMaterialProperty, repeatT: Bool) {
            prop.maxAnisotropy = 16
            prop.minificationFilter = .linear
            prop.magnificationFilter = .linear
            prop.mipFilter = .linear
            prop.wrapS = .clamp
            prop.wrapT = repeatT ? .repeat : .clamp
        }

        // MARK: - Road Network, Fork-Split Multi-Lane Pavement, Gore Island, Vector Chevrons, Piers & Gantry Rebuild

        private struct PreparedCompetingFork {
            let points: [CGPoint]
            let zValues: [Float]
            let width: Float
            let sideSign: Float
            let startArc: Float
        }

        private func rebuildRoadScene(
            payload: SHJunctionFallbackPayload,
            geometry: SHJunctionLocalGeometry,
            isDark: Bool,
            routeGlowHex: String
        ) {
            guard let roadRoot = roadRootNode else { return }
            Self.purgeChildren(of: roadRoot)

            let allProfiles: [SHJunction3DSegmentElevationProfile] = geometry.segments.map { seg in
                SHJunction3DSegmentElevationProfile(
                    points: seg.points,
                    zValues: SHJunction3DMath.resolvedZ(for: seg),
                    isElevated: seg.isElevated || seg.baseTier > 0,
                    isOnActiveRoute: seg.isOnActiveRoute,
                    isCompetingFork: seg.isCompetingFork
                )
            }

            let contextMat = SCNMaterial()
            contextMat.diffuse.contents = isDark ? UIColor(shioriHex: "#283B57") : UIColor(shioriHex: "#B5C3D4")
            contextMat.lightingModel = .lambert
            contextMat.isDoubleSided = false

            if cachedCompetingRoadDark != isDark || cachedCompetingRoadImage == nil {
                cachedCompetingRoadDark = isDark
                cachedCompetingRoadImage = Self.makeCompetingRoadTexture(isDark: isDark)
            }
            let competingMat = SCNMaterial()
            competingMat.diffuse.contents = cachedCompetingRoadImage
            Self.configureCrispTextureSampler(competingMat.diffuse, repeatT: true)
            competingMat.lightingModel = .lambert
            competingMat.isDoubleSided = false

            let girderMat = SCNMaterial()
            girderMat.diffuse.contents = isDark ? UIColor(shioriHex: "#2E405C") : UIColor(shioriHex: "#9AA7B6")
            girderMat.lightingModel = .lambert

            let guardrailMat = SCNMaterial()
            guardrailMat.diffuse.contents = isDark ? UIColor(shioriHex: "#6A82A3") : UIColor(shioriHex: "#D4DDE8")
            guardrailMat.lightingModel = .lambert

            let shadowMat = SCNMaterial()
            shadowMat.diffuse.contents = UIColor.black.withAlphaComponent(isDark ? 0.36 : 0.20)
            shadowMat.lightingModel = .constant
            shadowMat.writesToDepthBuffer = false

            let pierMat = SCNMaterial()
            pierMat.diffuse.contents = isDark ? UIColor(shioriHex: "#3E5270") : UIColor(shioriHex: "#A6B2C0")
            pierMat.lightingModel = .lambert

            // 0. Pre-scan active route segments to resolve physical approach width and elevation flag
            var activeRoadWidth: Float = 9.0
            var activeHasElevated: Bool = false
            for seg in geometry.segments where seg.isOnActiveRoute && seg.points.count >= 2 {
                let zVals = SHJunction3DMath.resolvedZ(for: seg)
                let widthM = SHJunction3DMath.roadWidthMeters(
                    frc: seg.frc,
                    widthLevel: seg.widthDecimeters,
                    isRamp: seg.isRamp,
                    roadForm: seg.roadForm
                )
                activeRoadWidth = max(activeRoadWidth, widthM)
                if seg.isElevated || seg.baseTier > 0 || (zVals.max() ?? 0.0) >= 1.5 {
                    activeHasElevated = true
                }
            }

            // Expand mainline deck width to honor true physical lane count (3.55m/lane)
            let effectiveLaneCount = max(1, min(6, Int(payload.laneCount)))
            if payload.laneCount > 0 {
                activeRoadWidth = max(activeRoadWidth, Float(effectiveLaneCount) * 3.55)
            }

            var recLaneCount = 0
            if payload.laneCount > 0 && payload.recommendedLaneMask != 0 {
                for idx in 0..<effectiveLaneCount {
                    if (Int(payload.recommendedLaneMask) & (1 << idx)) != 0 {
                        recLaneCount += 1
                    }
                }
            }
            let shouldNarrowExit = payload.laneCount > 0
                && payload.recommendedLaneMask != 0
                && recLaneCount > 0
                && recLaneCount < effectiveLaneCount
            let exitRoadWidth: Float = shouldNarrowExit
                ? max(6.2, Float(recLaneCount) * 3.55)
                : activeRoadWidth
            let recLane = SHJunction3DMath.recommendedLaneLateralOffset(
                laneCount: payload.laneCount,
                recommendedLaneMask: payload.recommendedLaneMask,
                roadWidth: activeRoadWidth
            )

            let forkAnchor = SHJunction3DMath.primaryForkPoint(in: geometry.forkPoints)

            // Pre-build resampled active route polyline with an exact split vertex at sFork
            let hasActiveRoute = geometry.activeRoutePoints.count >= 2
            let rawRouteZ = hasActiveRoute ? SHJunction3DMath.resolvedActiveRouteZ(for: geometry) : []
            let rawRouteCum = hasActiveRoute ? SHJunction3DMath.cumulativeArcLengths(geometry.activeRoutePoints) : []
            let rawSFork: Float = hasActiveRoute
                ? SHJunction3DMath.projectPointOntoPolyline(forkAnchor, polyline: geometry.activeRoutePoints, cumulativeLengths: rawRouteCum).arcMeters
                : 0.0

            let forkSplit = hasActiveRoute
                ? Self.buildForkSplitPolyline3D(
                    points: geometry.activeRoutePoints,
                    zValues: rawRouteZ,
                    splitArcMeters: rawSFork,
                    maxStepMeters: 2.0
                )
                : (points: [CGPoint](), zValues: [Float](), cumulativeLengths: [Float](), splitIndex: 0)

            let fullPts = forkSplit.points
            let fullZ = forkSplit.zValues
            let fullCum = forkSplit.cumulativeLengths
            let splitIdx = forkSplit.splitIndex
            let sFork = (splitIdx < fullCum.count) ? fullCum[splitIdx] : rawSFork
            let totalRouteLen = fullCum.last ?? 0.0
            let fullNormals = fullPts.count >= 2 ? Self.computeMiteredNormals(fullPts) : []

            // Per-vertex width & lateral center offset along the active route:
            // - Approach (0 ... sFork): full N-lane width centered at 0
            // - Exit (sFork ... end): smoothly narrows over 10m to exitRoadWidth and shifts to recommended lane side
            var deckWidths: [Float] = []
            var deckOffsets: [Float] = []
            if !fullPts.isEmpty {
                deckWidths.reserveCapacity(fullPts.count)
                deckOffsets.reserveCapacity(fullPts.count)
                for i in 0..<fullPts.count {
                    let arcS = fullCum[i]
                    if !shouldNarrowExit || arcS <= sFork {
                        deckWidths.append(activeRoadWidth)
                        deckOffsets.append(0.0)
                    } else {
                        let t = min(1.0, max(0.0, (arcS - sFork) / 10.0))
                        let smooth = t * t * (3.0 - 2.0 * t)
                        deckWidths.append(activeRoadWidth + (exitRoadWidth - activeRoadWidth) * smooth)
                        deckOffsets.append(recLane.centerOffset * smooth)
                    }
                }
            }

            // 1. Context & high-contrast competing road ribbons (strict Z offsets: +0.00 context, +0.06 competing)
            var preparedCompetingForks: [PreparedCompetingFork] = []

            for seg in geometry.segments where !seg.isOnActiveRoute && seg.points.count >= 2 {
                var segPts = seg.points
                var segZ = SHJunction3DMath.resolvedZ(for: seg)
                let widthM = SHJunction3DMath.roadWidthMeters(
                    frc: seg.frc,
                    widthLevel: seg.widthDecimeters,
                    isRamp: seg.isRamp,
                    roadForm: seg.roadForm
                )
                let segIsElevated = seg.isElevated || seg.baseTier > 0 || (segZ.max() ?? 0.0) >= 1.5

                if seg.isCompetingFork && fullPts.count >= 2 {
                    // Orient competing branch outward away from the primary fork apex so arrows & separation align
                    if let first = segPts.first, let last = segPts.last {
                        let dFirst = hypot(first.x - forkAnchor.x, first.y - forkAnchor.y)
                        let dLast = hypot(last.x - forkAnchor.x, last.y - forkAnchor.y)
                        if dLast + 2.0 < dFirst {
                            segPts.reverse()
                            segZ.reverse()
                        }
                    }

                    let resampled = Self.resamplePolyline3D(points: segPts, zValues: segZ, maxStepMeters: 3.0)
                    var compPts = resampled.points
                    let compZ = resampled.zValues

                    // Project competing vertices onto active exit centerline to evaluate lateral proximity
                    var projSList: [Float] = []
                    var rightVecs: [(rx: Float, ry: Float)] = []
                    projSList.reserveCapacity(compPts.count)
                    rightVecs.reserveCapacity(compPts.count)

                    var signedLatSum: Float = 0.0
                    var signedLatCount: Int = 0
                    var minAheadSep: Float = .greatestFiniteMagnitude
                    var maxProjS: Float = -1e6
                    var minForkVertDist: Float = .greatestFiniteMagnitude
                    var closestForkVertIdx: Int = 0

                    for (k, pt) in compPts.enumerated() {
                        let dFork = Float(hypot(pt.x - forkAnchor.x, pt.y - forkAnchor.y))
                        if dFork < minForkVertDist {
                            minForkVertDist = dFork
                            closestForkVertIdx = k
                        }
                        let proj = SHJunction3DMath.projectPointOntoPolyline(pt, polyline: fullPts, cumulativeLengths: fullCum)
                        let s = proj.arcMeters
                        let actSample = SHJunction3DMath.samplePolyline3D(
                            points: fullPts,
                            zValues: fullZ,
                            cumulativeLengths: fullCum,
                            atArcMeters: s
                        )
                        let rx = actSample.ty
                        let ry = -actSample.tx
                        let actLatOff = Self.interpolatedScalar(deckOffsets, cumulativeLengths: fullCum, atArcMeters: s)
                        let actCx = actSample.x + rx * actLatOff
                        let actCy = actSample.y + ry * actLatOff
                        let signedLat = (Float(pt.x) - actCx) * rx + (Float(pt.y) - actCy) * ry

                        projSList.append(s)
                        rightVecs.append((rx, ry))

                        if s > maxProjS { maxProjS = s }
                        if s >= sFork + 3.0 && s <= sFork + 30.0 {
                            signedLatSum += signedLat
                            signedLatCount += 1
                            let absSep = Swift.abs(signedLat)
                            if absSep < minAheadSep {
                                minAheadSep = absSep
                            }
                        }
                    }

                    let isForwardDiverging = (minForkVertDist <= 22.0) && (maxProjS >= sFork + 6.0)
                    let compSide: Float = {
                        if signedLatCount > 0 {
                            let avgLat = signedLatSum / Float(signedLatCount)
                            if Swift.abs(avgLat) >= 0.25 {
                                return avgLat >= 0.0 ? 1.0 : -1.0
                            }
                        }
                        // Fallback to the non-recommended side of the active approach
                        if Swift.abs(recLane.centerOffset) > 0.1 {
                            return recLane.centerOffset <= 0.0 ? 1.0 : -1.0
                        }
                        return 1.0
                    }()

                    // Gentle visual separation (0m -> 2.4m) if competing branch hugs too closely within 30m after fork
                    let sepThreshold = (exitRoadWidth + widthM) * 0.45
                    if isForwardDiverging && minAheadSep < sepThreshold {
                        for k in 0..<compPts.count {
                            let dAfterFork = projSList[k] - sFork
                            guard dAfterFork > 0.0 else { continue }
                            let t = min(1.0, max(0.0, dAfterFork / 18.0))
                            let smooth = t * t * (3.0 - 2.0 * t)
                            let shift = 2.4 * smooth
                            let r = rightVecs[k]
                            compPts[k] = CGPoint(
                                x: compPts[k].x + CGFloat(r.rx * compSide * shift),
                                y: compPts[k].y + CGFloat(r.ry * compSide * shift)
                            )
                        }
                    }

                    segPts = compPts
                    segZ = compZ

                    if isForwardDiverging {
                        let compCum = SHJunction3DMath.cumulativeArcLengths(compPts)
                        let startArc = closestForkVertIdx < compCum.count ? compCum[closestForkVertIdx] : 0.0
                        preparedCompetingForks.append(
                            PreparedCompetingFork(
                                points: compPts,
                                zValues: compZ,
                                width: widthM,
                                sideSign: compSide,
                                startArc: startArc
                            )
                        )
                    }
                }

                let zOffset: Float = seg.isCompetingFork ? 0.06 : 0.00
                let mat = seg.isCompetingFork ? competingMat : contextMat
                if let topGeom = Self.makeRibbonGeometry(
                    points: segPts,
                    zValues: segZ,
                    zOffset: zOffset,
                    width: widthM,
                    uvRepeatMeters: 16.0
                ) {
                    topGeom.materials = [mat]
                    let node = SCNNode(geometry: topGeom)
                    node.renderingOrder = seg.isCompetingFork ? 1 : 0
                    roadRoot.addChildNode(node)
                }

                if segIsElevated {
                    if let slabGeom = Self.makeDeckSideSkirtGeometry(
                        points: segPts,
                        zValues: segZ,
                        zOffset: zOffset,
                        width: widthM,
                        thickness: 0.65
                    ) {
                        slabGeom.materials = [girderMat]
                        roadRoot.addChildNode(SCNNode(geometry: slabGeom))
                    }
                    if let shadowGeom = Self.makeElevatedShadowRibbonGeometry(
                        points: segPts,
                        zValues: segZ,
                        yHeight: -0.15,
                        width: widthM * 1.06
                    ) {
                        shadowGeom.materials = [shadowMat]
                        let sNode = SCNNode(geometry: shadowGeom)
                        sNode.renderingOrder = -5
                        roadRoot.addChildNode(sNode)
                    }
                    addSafeBridgePiers(
                        to: roadRoot,
                        points: segPts,
                        zValues: segZ,
                        allProfiles: allProfiles,
                        pierMat: pierMat
                    )
                }
            }

            // 2. Fork-Split Multi-Lane Active Route Pavement (`localZ + 0.12m`), conditional elevated slab & guardrails
            if fullPts.count >= 2 {
                let routeElevated = activeHasElevated || (fullZ.max() ?? 0.0) >= 1.5

                let approachLaneCount = payload.laneCount > 0
                    ? effectiveLaneCount
                    : (activeRoadWidth >= 7.0 ? 2 : 1)
                let arrowKeyPart = payload.laneArrowMasks.map(String.init).joined(separator: ",")
                let asphaltKey = "\(approachLaneCount)|\(payload.recommendedLaneMask)|\(arrowKeyPart)|\(isDark)|\(routeGlowHex)"
                if cachedMultiLaneAsphaltKey != asphaltKey || cachedMultiLaneAsphaltImage == nil {
                    cachedMultiLaneAsphaltKey = asphaltKey
                    cachedMultiLaneAsphaltImage = Self.makeMultiLaneAsphaltTexture(
                        laneCount: approachLaneCount,
                        recommendedLaneMask: payload.recommendedLaneMask,
                        laneArrowMasks: payload.laneArrowMasks,
                        isDark: isDark,
                        routeAccentHex: routeGlowHex
                    )
                }
                let asphaltMat = SCNMaterial()
                asphaltMat.diffuse.contents = cachedMultiLaneAsphaltImage
                Self.configureCrispTextureSampler(asphaltMat.diffuse, repeatT: true)
                asphaltMat.lightingModel = .lambert
                asphaltMat.isDoubleSided = false

                // Clean exit-branch asphalt texture (matching narrowed exit lane count, zero stale pre-fork turn arrows)
                let exitLaneCount = shouldNarrowExit ? max(1, recLaneCount) : approachLaneCount
                let exitMask: UInt8 = UInt8((1 << min(6, exitLaneCount)) - 1)
                let exitAsphaltKey = "exit|\(exitLaneCount)|\(exitMask)|\(isDark)|\(routeGlowHex)"
                if cachedExitAsphaltKey != exitAsphaltKey || cachedExitAsphaltImage == nil {
                    cachedExitAsphaltKey = exitAsphaltKey
                    cachedExitAsphaltImage = Self.makeMultiLaneAsphaltTexture(
                        laneCount: exitLaneCount,
                        recommendedLaneMask: exitMask,
                        laneArrowMasks: [],
                        isDark: isDark,
                        routeAccentHex: routeGlowHex
                    )
                }
                let exitAsphaltMat = SCNMaterial()
                exitAsphaltMat.diffuse.contents = cachedExitAsphaltImage
                Self.configureCrispTextureSampler(exitAsphaltMat.diffuse, repeatT: true)
                exitAsphaltMat.lightingModel = .lambert
                exitAsphaltMat.isDoubleSided = false

                let canSplitDeck = splitIdx > 0 && splitIdx < (fullPts.count - 1)
                if canSplitDeck {
                    // Approach deck (0 ... sFork): full N-lane width with lane arrows
                    let appPts = Array(fullPts[0...splitIdx])
                    let appZ = Array(fullZ[0...splitIdx])
                    let appW = Array(deckWidths[0...splitIdx])
                    let appOff = Array(deckOffsets[0...splitIdx])
                    let appNorms = Array(fullNormals[0...splitIdx])
                    if let appDeck = Self.makeRibbonGeometry(
                        points: appPts,
                        zValues: appZ,
                        zOffset: 0.12,
                        width: activeRoadWidth,
                        uvRepeatMeters: 18.0,
                        lateralOffsets: appOff,
                        widths: appW,
                        normalsOverride: appNorms
                    ) {
                        appDeck.materials = [asphaltMat]
                        let deckNode = SCNNode(geometry: appDeck)
                        deckNode.renderingOrder = 2
                        roadRoot.addChildNode(deckNode)
                    }

                    // Exit deck (sFork ... end): smoothly narrowed exit width & clean exit lane lines
                    let exPts = Array(fullPts[splitIdx..<fullPts.count])
                    let exZ = Array(fullZ[splitIdx..<fullZ.count])
                    let exW = Array(deckWidths[splitIdx..<deckWidths.count])
                    let exOff = Array(deckOffsets[splitIdx..<deckOffsets.count])
                    let exNorms = Array(fullNormals[splitIdx..<fullNormals.count])
                    if let exDeck = Self.makeRibbonGeometry(
                        points: exPts,
                        zValues: exZ,
                        zOffset: 0.12,
                        width: exitRoadWidth,
                        uvRepeatMeters: 18.0,
                        lateralOffsets: exOff,
                        widths: exW,
                        normalsOverride: exNorms
                    ) {
                        exDeck.materials = [exitAsphaltMat]
                        let exNode = SCNNode(geometry: exDeck)
                        exNode.renderingOrder = 2
                        roadRoot.addChildNode(exNode)
                    }
                } else {
                    if let activeDeck = Self.makeRibbonGeometry(
                        points: fullPts,
                        zValues: fullZ,
                        zOffset: 0.12,
                        width: activeRoadWidth,
                        uvRepeatMeters: 18.0,
                        lateralOffsets: deckOffsets,
                        widths: deckWidths,
                        normalsOverride: fullNormals
                    ) {
                        activeDeck.materials = [asphaltMat]
                        let deckNode = SCNNode(geometry: activeDeck)
                        deckNode.renderingOrder = 2
                        roadRoot.addChildNode(deckNode)
                    }
                }

                // 2B. Crisp V-Shaped White Gore Zebra Island between active exit inner edge & competing fork(s)
                var renderedSides: Set<Int> = []
                for comp in preparedCompetingForks {
                    let sideKey = comp.sideSign >= 0 ? 1 : -1
                    guard !renderedSides.contains(sideKey) else { continue }
                    renderedSides.insert(sideKey)
                    addGoreZebraIsland(
                        to: roadRoot,
                        activePts: fullPts,
                        activeZ: fullZ,
                        activeCum: fullCum,
                        deckWidths: deckWidths,
                        deckOffsets: deckOffsets,
                        sFork: sFork,
                        competing: comp,
                        isDark: isDark
                    )
                }

                // 2C. Conditional elevated side girders, guardrails, ground shadows & piers (ONLY where z >= 1.5m!)
                if routeElevated {
                    if let slabGeom = Self.makeDeckSideSkirtGeometry(
                        points: fullPts,
                        zValues: fullZ,
                        zOffset: 0.12,
                        width: activeRoadWidth,
                        thickness: 0.65,
                        lateralOffsets: deckOffsets,
                        widths: deckWidths
                    ) {
                        slabGeom.materials = [girderMat]
                        roadRoot.addChildNode(SCNNode(geometry: slabGeom))
                    }
                    if let railGeom = Self.makeDualGuardrailGeometry(
                        points: fullPts,
                        zValues: fullZ,
                        zOffset: 0.12,
                        roadWidth: activeRoadWidth,
                        railHeight: 0.70,
                        railWidth: 0.24,
                        lateralOffsets: deckOffsets,
                        widths: deckWidths
                    ) {
                        railGeom.materials = [guardrailMat]
                        roadRoot.addChildNode(SCNNode(geometry: railGeom))
                    }
                    if let shadowGeom = Self.makeElevatedShadowRibbonGeometry(
                        points: fullPts,
                        zValues: fullZ,
                        yHeight: -0.15,
                        width: activeRoadWidth * 1.08,
                        lateralOffsets: deckOffsets,
                        widths: deckWidths.map { $0 * 1.08 }
                    ) {
                        shadowGeom.materials = [shadowMat]
                        let sNode = SCNNode(geometry: shadowGeom)
                        sNode.renderingOrder = -5
                        roadRoot.addChildNode(sNode)
                    }
                    addSafeBridgePiers(
                        to: roadRoot,
                        points: fullPts,
                        zValues: fullZ,
                        allProfiles: allProfiles,
                        pierMat: pierMat,
                        lateralOffsets: deckOffsets
                    )
                }

                // 3. Razor-Sharp Pure-3D Vector Guidance Band (`+0.18m`) + Crisp 3D Vector Chevrons & Terminal Arrow (`+0.24m`)
                addPure3DVectorGuidance(
                    to: roadRoot,
                    fullPts: fullPts,
                    fullZ: fullZ,
                    fullCum: fullCum,
                    sFork: sFork,
                    totalRouteLen: totalRouteLen,
                    recLane: recLane,
                    exitRoadWidth: exitRoadWidth,
                    shouldNarrowExit: shouldNarrowExit,
                    isDark: isDark,
                    routeGlowHex: routeGlowHex
                )

                // 4. Prominent 3D Overhead Gantry Signboard at sFork + 4.0m (clearanceY = 5.8m, unobstructed gore view)
                addOverheadGantrySignboard(
                    to: roadRoot,
                    payload: payload,
                    routePts: fullPts,
                    routeZ: fullZ,
                    forkPoints: geometry.forkPoints,
                    roadWidth: exitRoadWidth,
                    lateralOffsets: deckOffsets,
                    deckWidths: deckWidths,
                    isDark: isDark
                )
            }
        }

        private func addPure3DVectorGuidance(
            to root: SCNNode,
            fullPts: [CGPoint],
            fullZ: [Float],
            fullCum: [Float],
            sFork: Float,
            totalRouteLen: Float,
            recLane: (centerOffset: Float, ribbonWidth: Float),
            exitRoadWidth: Float,
            shouldNarrowExit: Bool,
            isDark: Bool,
            routeGlowHex: String
        ) {
            guard fullPts.count >= 2, totalRouteLen >= 6.0 else { return }

            let guideLatAt: (Float) -> Float = { arcS in
                guard Swift.abs(recLane.centerOffset) > 1e-3 else { return 0.0 }
                if shouldNarrowExit {
                    // Approach recommended lanes & narrowed exit deck share the same lateral center!
                    return recLane.centerOffset
                }
                if arcS <= sFork {
                    return recLane.centerOffset
                }
                let t = min(1.0, max(0.0, (arcS - sFork) / 20.0))
                let smooth = t * t * (3.0 - 2.0 * t)
                return recLane.centerOffset * (1.0 - smooth)
            }

            let baseBandW = min(max(recLane.ribbonWidth, 2.2), max(2.4, exitRoadWidth * 0.72))

            // Prominent terminal 3D vector arrow placed clearly on the exit branch within the camera's focal zone
            let sArrowMax = max(4.0, totalRouteLen - 4.2)
            let sArrowTarget = min(sArrowMax, max(min(sArrowMax, sFork + 8.0), sFork + 28.0))
            let bandEndS = max(4.0, min(totalRouteLen, sArrowTarget))

            // Build trimmed guidance ribbon polyline (0 ... bandEndS)
            var bandPts: [CGPoint] = []
            var bandZ: [Float] = []
            var bandOffsets: [Float] = []
            var sCursor: Float = 0.0
            let stepS: Float = 2.0
            while sCursor < bandEndS - 0.1 {
                let sample = SHJunction3DMath.samplePolyline3D(
                    points: fullPts,
                    zValues: fullZ,
                    cumulativeLengths: fullCum,
                    atArcMeters: sCursor
                )
                bandPts.append(CGPoint(x: CGFloat(sample.x), y: CGFloat(sample.y)))
                bandZ.append(sample.z)
                bandOffsets.append(guideLatAt(sCursor))
                sCursor += stepS
            }
            let endSample = SHJunction3DMath.samplePolyline3D(
                points: fullPts,
                zValues: fullZ,
                cumulativeLengths: fullCum,
                atArcMeters: bandEndS
            )
            bandPts.append(CGPoint(x: CGFloat(endSample.x), y: CGFloat(endSample.y)))
            bandZ.append(endSample.z)
            bandOffsets.append(guideLatAt(bandEndS))

            let accent = UIColor(shioriHex: routeGlowHex)

            // 1. Clean semi-transparent cyan-blue guidance band (localZ + 0.18m, zero bitmap feathering)
            let bandMat = SCNMaterial()
            bandMat.diffuse.contents = accent.withAlphaComponent(isDark ? 0.50 : 0.44)
            bandMat.lightingModel = .constant
            bandMat.writesToDepthBuffer = false
            bandMat.isDoubleSided = false

            if let bandGeom = Self.makeRibbonGeometry(
                points: bandPts,
                zValues: bandZ,
                zOffset: 0.18,
                width: baseBandW,
                uvRepeatMeters: 10.0,
                lateralOffsets: bandOffsets
            ) {
                bandGeom.materials = [bandMat]
                let bandNode = SCNNode(geometry: bandGeom)
                bandNode.renderingOrder = 3
                root.addChildNode(bandNode)
            }

            // Crisp pure-3D white outer border rails along left & right edges of the guidance band (localZ + 0.195m)
            let edgeRailMat = SCNMaterial()
            edgeRailMat.diffuse.contents = UIColor.white.withAlphaComponent(isDark ? 0.90 : 0.94)
            edgeRailMat.lightingModel = .constant
            edgeRailMat.writesToDepthBuffer = false
            edgeRailMat.isDoubleSided = false

            let railWidth: Float = 0.22
            let railHalfSpan = baseBandW * 0.5 - railWidth * 0.5
            for sideSign: Float in [-1.0, 1.0] {
                let railOffsets = bandOffsets.map { $0 + sideSign * railHalfSpan }
                if let railGeom = Self.makeRibbonGeometry(
                    points: bandPts,
                    zValues: bandZ,
                    zOffset: 0.195,
                    width: railWidth,
                    uvRepeatMeters: 10.0,
                    lateralOffsets: railOffsets
                ) {
                    railGeom.materials = [edgeRailMat]
                    let rNode = SCNNode(geometry: railGeom)
                    rNode.renderingOrder = 4
                    root.addChildNode(rNode)
                }
            }

            // 2. Pure 3D Vector Chevrons every 9.0m + Giant Terminal Solid 3D Vector Arrow (width ~4.2m, length ~6.5m)
            let sCamApprox = max(0.0, sFork - 30.0)
            var chevronCenters: [Float] = []
            var sChev = max(3.5, sCamApprox + 5.5)
            while sChev <= sArrowTarget - 6.5 {
                chevronCenters.append(sChev)
                sChev += 9.0
            }

            let chevWidth = min(max(baseBandW * 0.78, 2.3), 3.6)

            // Crisp dark-navy contrast border underlay (localZ + 0.225m) so white 3D arrows pop in both light & dark modes
            let outlineMat = SCNMaterial()
            outlineMat.diffuse.contents = UIColor(shioriHex: "#08172E").withAlphaComponent(0.76)
            outlineMat.lightingModel = .constant
            outlineMat.writesToDepthBuffer = false
            outlineMat.isDoubleSided = false

            if let outlineGeom = Self.makeCrisp3DChevronMesh(
                points: fullPts,
                zValues: fullZ,
                cumulativeLengths: fullCum,
                lateralOffsetAtArc: guideLatAt,
                chevronArcPositions: chevronCenters,
                chevronWidth: chevWidth + 0.34,
                chevronLength: 3.15,
                chevronArmWidth: 1.08,
                terminalArrowArc: sArrowTarget,
                terminalHeadWidth: 4.56,
                terminalHeadLength: 4.30,
                terminalStemWidth: 2.26,
                terminalStemLength: 2.65,
                zOffset: 0.225
            ) {
                outlineGeom.materials = [outlineMat]
                let oNode = SCNNode(geometry: outlineGeom)
                oNode.renderingOrder = 5
                root.addChildNode(oNode)
            }

            // Razor-sharp pure-white 3D vector chevrons & terminal arrow (localZ + 0.245m)
            let whiteArrowMat = SCNMaterial()
            whiteArrowMat.diffuse.contents = UIColor.white
            whiteArrowMat.lightingModel = .constant
            whiteArrowMat.writesToDepthBuffer = false
            whiteArrowMat.isDoubleSided = false

            if let arrowGeom = Self.makeCrisp3DChevronMesh(
                points: fullPts,
                zValues: fullZ,
                cumulativeLengths: fullCum,
                lateralOffsetAtArc: guideLatAt,
                chevronArcPositions: chevronCenters,
                chevronWidth: chevWidth,
                chevronLength: 2.85,
                chevronArmWidth: 0.84,
                terminalArrowArc: sArrowTarget,
                terminalHeadWidth: 4.20,
                terminalHeadLength: 4.00,
                terminalStemWidth: 1.92,
                terminalStemLength: 2.50,
                zOffset: 0.245
            ) {
                arrowGeom.materials = [whiteArrowMat]
                let aNode = SCNNode(geometry: arrowGeom)
                aNode.renderingOrder = 6
                root.addChildNode(aNode)
            }
        }

        private func addGoreZebraIsland(
            to root: SCNNode,
            activePts: [CGPoint],
            activeZ: [Float],
            activeCum: [Float],
            deckWidths: [Float],
            deckOffsets: [Float],
            sFork: Float,
            competing: PreparedCompetingFork,
            isDark: Bool
        ) {
            let totalActive = activeCum.last ?? 0.0
            let compCum = SHJunction3DMath.cumulativeArcLengths(competing.points)
            let totalComp = compCum.last ?? 0.0
            let availActive = totalActive - sFork
            let availComp = totalComp - competing.startArc
            let goreLen = min(22.0, min(availActive, availComp))
            guard goreLen >= 6.5 else { return }

            let stations = 12
            // Pre-scan max vertical separation across the entire gore span so the island uses ONE
            // globally consistent C0-continuous elevation rule (zero vertical cliff on uphill ramps!)
            var maxDz: Float = 0.0
            for idx in 0...stations {
                let d = (Float(idx) / Float(stations)) * goreLen
                let actZ = SHJunction3DMath.samplePolyline3D(
                    points: activePts,
                    zValues: activeZ,
                    cumulativeLengths: activeCum,
                    atArcMeters: sFork + d
                ).z
                let compZ = SHJunction3DMath.samplePolyline3D(
                    points: competing.points,
                    zValues: competing.zValues,
                    cumulativeLengths: compCum,
                    atArcMeters: competing.startArc + d
                ).z
                maxDz = max(maxDz, Swift.abs(actZ - compZ))
            }
            let useLowerDeckElevation = (maxDz > 0.60)

            var edgeA: [(x: Float, y: Float, z: Float)] = []
            var edgeB: [(x: Float, y: Float, z: Float)] = []
            var stationD: [Float] = []
            edgeA.reserveCapacity(stations + 1)
            edgeB.reserveCapacity(stations + 1)
            stationD.reserveCapacity(stations + 1)

            for idx in 0...stations {
                let u = Float(idx) / Float(stations)
                let d = u * goreLen
                let sAct = sFork + d
                let actSample = SHJunction3DMath.samplePolyline3D(
                    points: activePts,
                    zValues: activeZ,
                    cumulativeLengths: activeCum,
                    atArcMeters: sAct
                )
                let actLat = Self.interpolatedScalar(deckOffsets, cumulativeLengths: activeCum, atArcMeters: sAct)
                let actW = Self.interpolatedScalar(deckWidths, cumulativeLengths: activeCum, atArcMeters: sAct)
                let actRx = actSample.ty
                let actRy = -actSample.tx
                let outX = competing.sideSign * actRx
                let outY = competing.sideSign * actRy

                let aX = actSample.x + actRx * (actLat + competing.sideSign * actW * 0.5)
                let aY = actSample.y + actRy * (actLat + competing.sideSign * actW * 0.5)

                let sComp = competing.startArc + d
                let compSample = SHJunction3DMath.samplePolyline3D(
                    points: competing.points,
                    zValues: competing.zValues,
                    cumulativeLengths: compCum,
                    atArcMeters: sComp
                )
                let compRx = compSample.ty
                let compRy = -compSample.tx
                let cInnerX = compSample.x + compRx * (-competing.sideSign * competing.width * 0.5)
                let cInnerY = compSample.y + compRy * (-competing.sideSign * competing.width * 0.5)

                let rawGap = (cInnerX - aX) * outX + (cInnerY - aY) * outY
                let targetGap = min(6.2, max(rawGap, 0.22 + 2.8 * u))
                let bX = aX + outX * targetGap
                let bY = aY + outY * targetGap

                let zBase: Float = useLowerDeckElevation
                    ? (min(actSample.z, compSample.z) + 0.145)
                    : (max(actSample.z, compSample.z) + 0.145)

                edgeA.append((aX, aY, zBase))
                edgeB.append((bX, bY, zBase))
                stationD.append(d)
            }

            // 1. Dark asphalt/slate V-wedge base so white zebra stripes pop crisply
            let baseMat = SCNMaterial()
            baseMat.diffuse.contents = (isDark ? UIColor(shioriHex: "#1B2C44") : UIColor(shioriHex: "#627894")).withAlphaComponent(0.92)
            baseMat.lightingModel = .constant
            baseMat.writesToDepthBuffer = false
            baseMat.isDoubleSided = false

            if let baseGeom = Self.makeGoreBaseGeometry(edgeA: edgeA, edgeB: edgeB, zDelta: -0.004) {
                baseGeom.materials = [baseMat]
                let baseNode = SCNNode(geometry: baseGeom)
                baseNode.renderingOrder = 2
                root.addChildNode(baseNode)
            }

            // 2. Razor-sharp pure-white 3D vector V-outline + diagonal zebra hatch bars
            let stripeMat = SCNMaterial()
            stripeMat.diffuse.contents = UIColor.white.withAlphaComponent(0.97)
            stripeMat.lightingModel = .constant
            stripeMat.writesToDepthBuffer = false
            stripeMat.isDoubleSided = false

            if let zebraGeom = Self.makeGoreWhiteZebraGeometry(
                edgeA: edgeA,
                edgeB: edgeB,
                stationD: stationD,
                goreLen: goreLen,
                zDelta: 0.010
            ) {
                zebraGeom.materials = [stripeMat]
                let zebraNode = SCNNode(geometry: zebraGeom)
                zebraNode.renderingOrder = 3
                root.addChildNode(zebraNode)
            }
        }

        private func addSafeBridgePiers(
            to root: SCNNode,
            points: [CGPoint],
            zValues: [Float],
            allProfiles: [SHJunction3DSegmentElevationProfile],
            pierMat: SCNMaterial,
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
                    let cyl = SCNCylinder(radius: 0.65, height: CGFloat(pierH))
                    cyl.radialSegmentCount = 10
                    cyl.materials = [pierMat]
                    let pNode = SCNNode(geometry: cyl)
                    let scnPos = SHJunction3DMath.localToSceneKit(x: px, y: py, z: pierH * 0.5 - 0.25)
                    pNode.position = SCNVector3(scnPos.x, scnPos.y, scnPos.z)
                    root.addChildNode(pNode)

                    let cap = SCNBox(width: 2.6, height: 0.45, length: 1.5, chamferRadius: 0.08)
                    cap.materials = [pierMat]
                    let capNode = SCNNode(geometry: cap)
                    let capPos = SHJunction3DMath.localToSceneKit(x: px, y: py, z: sample.z - 0.65)
                    capNode.position = SCNVector3(capPos.x, capPos.y, capPos.z)
                    capNode.eulerAngles = SCNVector3(0, atan2(-sample.tx, sample.ty), 0)
                    root.addChildNode(capNode)
                }
                s += 24.0
            }
        }

        private func addOverheadGantrySignboard(
            to root: SCNNode,
            payload: SHJunctionFallbackPayload,
            routePts: [CGPoint],
            routeZ: [Float],
            forkPoints: [CGPoint],
            roadWidth: Float,
            lateralOffsets: [Float]? = nil,
            deckWidths: [Float]? = nil,
            isDark: Bool
        ) {
            let cum = SHJunction3DMath.cumulativeArcLengths(routePts)
            guard let totalLen = cum.last, totalLen >= 18.0 else { return }
            let forkAnchor = SHJunction3DMath.primaryForkPoint(in: forkPoints)
            let sFork = SHJunction3DMath.projectPointOntoPolyline(forkAnchor, polyline: routePts, cumulativeLengths: cum).arcMeters

            // Place gantry at sFork + 4.0m (~34m ahead of static camera, directly above exit without blocking V-gore)
            let desiredS = min(totalLen - 4.0, max(6.0, sFork + 4.0))
            let sample = SHJunction3DMath.samplePolyline3D(
                points: routePts,
                zValues: routeZ,
                cumulativeLengths: cum,
                atArcMeters: desiredS
            )
            let latOff: Float = lateralOffsets.map {
                Self.interpolatedScalar($0, cumulativeLengths: cum, atArcMeters: desiredS)
            } ?? 0.0
            let rx = sample.ty
            let ry = -sample.tx
            let gx = sample.x + rx * latOff
            let gy = sample.y + ry * latOff

            let actualRoadW: Float = deckWidths.map {
                Self.interpolatedScalar($0, cumulativeLengths: cum, atArcMeters: desiredS)
            } ?? roadWidth
            let boardW = CGFloat(min(max(roadWidth * 1.15, 8.6), 13.0))
            let boardH: CGFloat = 2.6
            let spanW = CGFloat(max(Float(boardW) + 1.6, actualRoadW + 2.6))
            let clearanceY: Float = 5.8
            let beamY: Float = clearanceY + Float(boardH) * 0.5

            let gantryNode = SCNNode()
            let basePos = SHJunction3DMath.localToSceneKit(x: gx, y: gy, z: sample.z)
            gantryNode.position = SCNVector3(basePos.x, basePos.y, basePos.z)
            // Face approaching driver cleanly: local +Z aligns with (-tx, 0, +ty)
            gantryNode.eulerAngles = SCNVector3(0, atan2(-sample.tx, sample.ty), 0)

            let steelMat = SCNMaterial()
            steelMat.diffuse.contents = isDark ? UIColor(shioriHex: "#6D83A1") : UIColor(shioriHex: "#8C9AA8")
            steelMat.lightingModel = .lambert

            let pillarH = CGFloat(beamY + 0.9)
            for sideSign: Float in [-1.0, 1.0] {
                let pillar = SCNCylinder(radius: 0.22, height: pillarH)
                pillar.radialSegmentCount = 8
                pillar.materials = [steelMat]
                let pNode = SCNNode(geometry: pillar)
                pNode.position = SCNVector3(sideSign * Float(spanW) * 0.5, Float(pillarH) * 0.5 - 0.5, 0)
                gantryNode.addChildNode(pNode)
            }

            let crossBeam = SCNBox(width: spanW + 0.4, height: 0.30, length: 0.30, chamferRadius: 0.04)
            crossBeam.materials = [steelMat]
            let beamNode = SCNNode(geometry: crossBeam)
            beamNode.position = SCNVector3(0, beamY, -0.15)
            gantryNode.addChildNode(beamNode)

            let signKey = "\(payload.junctionKey)_\(payload.signpostBoardStyle)_\(payload.signpostText ?? payload.roadName)_\(payload.maneuver.sfSymbolName)"
            if cachedSignboardKey != signKey || cachedSignboardImage == nil {
                cachedSignboardKey = signKey
                cachedSignboardImage = Self.makeGantrySignboardTexture(payload: payload)
            }

            let frontMat = SCNMaterial()
            frontMat.diffuse.contents = cachedSignboardImage
            Self.configureCrispTextureSampler(frontMat.diffuse, repeatT: false)
            frontMat.emission.contents = cachedSignboardImage
            Self.configureCrispTextureSampler(frontMat.emission, repeatT: false)
            frontMat.emission.intensity = isDark ? 0.65 : 0.28
            frontMat.lightingModel = .constant

            let backMat = SCNMaterial()
            backMat.diffuse.contents = isDark ? UIColor(shioriHex: "#314563") : UIColor(shioriHex: "#6D7B8A")
            backMat.lightingModel = .lambert

            let panel = SCNBox(width: boardW, height: boardH, length: 0.18, chamferRadius: 0.09)
            // SCNBox face order: [+Z front, +X right, -Z back, -X left, +Y top, -Y bottom]
            panel.materials = [frontMat, backMat, backMat, backMat, backMat, backMat]
            let panelNode = SCNNode(geometry: panel)
            panelNode.position = SCNVector3(0, beamY, 0.02)
            panelNode.renderingOrder = 7
            gantryNode.addChildNode(panelNode)

            root.addChildNode(gantryNode)
        }

        // MARK: - Semi-Transparent 3D OSM Buildings Rebuild

        private func rebuildBuildingsScene(
            buildings: [SHJunctionLocalBuilding],
            geometry: SHJunctionLocalGeometry,
            cameraLocalXY: CGPoint,
            isDark: Bool
        ) {
            guard let bldRoot = buildingsRootNode else { return }
            Self.purgeChildren(of: bldRoot)
            guard !buildings.isEmpty else { return }

            let forkXY = SHJunction3DMath.primaryForkPoint(in: geometry.forkPoints)
            let routePts = geometry.activeRoutePoints

            let wallColor = isDark ? UIColor(shioriHex: "#324E78") : UIColor(shioriHex: "#AEBFD4")
            let roofColor = isDark ? UIColor(shioriHex: "#4E74AB") : UIColor(shioriHex: "#D2DFEE")

            for b in buildings {
                guard b.footprint.count >= 3 else { continue }
                let vis = SHJunction3DMath.evaluateBuildingVisibility(
                    building: b,
                    activeRoutePoints: routePts,
                    cameraLocalXY: cameraLocalXY,
                    forkLocalXY: forkXY,
                    isDark: isDark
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
                let path = UIBezierPath()
                path.move(to: b.footprint[0])
                for pt in b.footprint.dropFirst() {
                    path.addLine(to: pt)
                }
                path.close()

                let shape = SCNShape(path: path, extrusionDepth: CGFloat(extrudeH))
                shape.chamferRadius = 0.0

                let roofMat = SCNMaterial()
                roofMat.diffuse.contents = roofColor.withAlphaComponent(CGFloat(alpha))
                roofMat.lightingModel = .lambert
                roofMat.writesToDepthBuffer = false

                let sideMat = SCNMaterial()
                sideMat.diffuse.contents = wallColor.withAlphaComponent(CGFloat(alpha))
                sideMat.lightingModel = .lambert
                sideMat.writesToDepthBuffer = false

                // SCNShape materials order: [front (+Z -> roof after -90° X rot), back (-Z -> floor), side]
                shape.materials = [roofMat, sideMat, sideMat]

                let node = SCNNode(geometry: shape)
                // Rotate -90° around X: (x, y, z) -> (x, +z, -y) == exact localToSceneKit(x, y, z)!
                node.eulerAngles.x = -.pi * 0.5
                node.position = SCNVector3(0, b.minHeightMeters + extrudeH * 0.5, 0)
                node.renderingOrder = 5
                bldRoot.addChildNode(node)
            }
        }

        // MARK: - Static Camera Transform (Set Once Per Junction)

        private func applyStaticCameraTransform(pose: SHJunction3DCameraPose) {
            guard let camNode = cameraNode else { return }
            let targetEye = SCNVector3(pose.sceneEyeX, pose.sceneEyeY, pose.sceneEyeZ)
            let targetLook = SCNVector3(pose.sceneLookAtX, pose.sceneLookAtY, pose.sceneLookAtZ)

            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.0
            camNode.position = targetEye
            camNode.look(at: targetLook, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            SCNTransaction.commit()
        }

        // MARK: - Geometry Builders (Verified CCW +Y Outward Winding)

        private static func resamplePolyline3D(
            points: [CGPoint],
            zValues: [Float],
            maxStepMeters: Float
        ) -> (points: [CGPoint], zValues: [Float]) {
            guard points.count >= 2, zValues.count == points.count, maxStepMeters > 0.5 else {
                return (points, zValues)
            }
            var outPts: [CGPoint] = [points[0]]
            var outZ: [Float] = [zValues[0]]
            for i in 0..<(points.count - 1) {
                let a = points[i]
                let b = points[i + 1]
                let z0 = zValues[i]
                let z1 = zValues[i + 1]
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
                    outPts.append(CGPoint(
                        x: a.x + (b.x - a.x) * CGFloat(t),
                        y: a.y + (b.y - a.y) * CGFloat(t)
                    ))
                    outZ.append(z0 + (z1 - z0) * t)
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
                let len = max(1e-4, hypot(dx, dy))
                // Right perpendicular in local (+X right, +Y forward) is (dy/len, -dx/len)
                segNormals.append((dy / len, -dx / len))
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
                    if mLen < 1e-3 {
                        out.append(n1)
                    } else {
                        let ux = mx / mLen
                        let uy = my / mLen
                        let dot = max(0.55, ux * n1.0 + uy * n1.1)
                        let miter = min(1.65, 1.0 / dot)
                        out.append((ux * miter, uy * miter))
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
            let pts = resampled.points
            let zs = resampled.zValues
            guard pts.count >= 2 else {
                return (pts, zs, SHJunction3DMath.cumulativeArcLengths(pts), 0)
            }
            let cum = SHJunction3DMath.cumulativeArcLengths(pts)
            let total = cum.last ?? 0.0
            let clampedSplit = min(max(splitArcMeters, 0.0), total)

            // If split is near an existing vertex, snap to it; otherwise insert exact vertex at clampedSplit
            var outPts: [CGPoint] = []
            var outZ: [Float] = []
            outPts.reserveCapacity(pts.count + 1)
            outZ.reserveCapacity(pts.count + 1)

            var splitIdx = 0
            var inserted = false
            for i in 0..<pts.count {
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
            return (outPts, outZ, outCum, splitIdx)
        }

        private static func interpolatedScalar(
            _ values: [Float],
            cumulativeLengths: [Float],
            atArcMeters s: Float
        ) -> Float {
            guard !values.isEmpty, values.count == cumulativeLengths.count else { return values.first ?? 0.0 }
            if values.count == 1 { return values[0] }
            let total = cumulativeLengths.last ?? 0.0
            let clampedS = min(max(s, 0.0), total)
            for i in 0..<(values.count - 1) {
                let s0 = cumulativeLengths[i]
                let s1 = cumulativeLengths[i + 1]
                if clampedS <= s1 || i == values.count - 2 {
                    let segLen = s1 - s0
                    let t: Float = segLen > 1e-4 ? min(max((clampedS - s0) / segLen, 0.0), 1.0) : 0.0
                    return values[i] + (values[i + 1] - values[i]) * t
                }
            }
            return values.last ?? 0.0
        }

        private static func appendUpwardCCWTriangle(
            _ a: (x: Float, y: Float, z: Float),
            _ b: (x: Float, y: Float, z: Float),
            _ c: (x: Float, y: Float, z: Float),
            vertices: inout [SCNVector3],
            normals: inout [SCNVector3],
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
            vertices.append(SCNVector3(s0.x, s0.y, s0.z))
            vertices.append(SCNVector3(s1.x, s1.y, s1.z))
            vertices.append(SCNVector3(s2.x, s2.y, s2.z))
            let up = SCNVector3(0, 1, 0)
            normals.append(contentsOf: [up, up, up])
            indices.append(contentsOf: [base, base + 1, base + 2])
        }

        private static func makeRibbonGeometry(
            points: [CGPoint],
            zValues: [Float],
            zOffset: Float,
            width: Float,
            uvRepeatMeters: Float,
            lateralOffsets: [Float]? = nil,
            widths: [Float]? = nil,
            normalsOverride: [(rx: Float, ry: Float)]? = nil
        ) -> SCNGeometry? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = (normalsOverride?.count == n) ? normalsOverride! : computeMiteredNormals(points)
            let cum = SHJunction3DMath.cumulativeArcLengths(points)
            let useOffsets = (lateralOffsets?.count == n)
            let useWidths = (widths?.count == n)

            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var texCoords: [CGPoint] = []
            var indices: [UInt32] = []
            vertices.reserveCapacity(n * 2)
            normals.reserveCapacity(n * 2)
            texCoords.reserveCapacity(n * 2)
            indices.reserveCapacity((n - 1) * 6)

            for i in 0..<n {
                let latOff: Float = useOffsets ? lateralOffsets![i] : 0.0
                let halfW: Float = (useWidths ? widths![i] : width) * 0.5
                let r = normals2D[i]
                let px = Float(points[i].x) + r.rx * latOff
                let py = Float(points[i].y) + r.ry * latOff
                let pz = zValues[i] + zOffset

                let lx = px - r.rx * halfW
                let ly = py - r.ry * halfW
                let rx = px + r.rx * halfW
                let ry = py + r.ry * halfW

                let scnL = SHJunction3DMath.localToSceneKit(x: lx, y: ly, z: pz)
                let scnR = SHJunction3DMath.localToSceneKit(x: rx, y: ry, z: pz)

                vertices.append(SCNVector3(scnL.x, scnL.y, scnL.z))
                vertices.append(SCNVector3(scnR.x, scnR.y, scnR.z))
                normals.append(SCNVector3(0, 1, 0))
                normals.append(SCNVector3(0, 1, 0))

                let vCoord = CGFloat(cum[i] / max(1.0, uvRepeatMeters))
                texCoords.append(CGPoint(x: 0.0, y: vCoord))
                texCoords.append(CGPoint(x: 1.0, y: vCoord))
            }

            for i in 0..<(n - 1) {
                let l0 = UInt32(i * 2)
                let r0 = l0 + 1
                let l1 = l0 + 2
                let r1 = l0 + 3
                // CCW winding facing +Y up
                indices.append(contentsOf: [l0, r0, l1, r0, r1, l1])
            }

            let vSrc = SCNGeometrySource(vertices: vertices)
            let nSrc = SCNGeometrySource(normals: normals)
            let uvSrc = SCNGeometrySource(textureCoordinates: texCoords)
            let elem = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            return SCNGeometry(sources: [vSrc, nSrc, uvSrc], elements: [elem])
        }

        private static func makeElevatedShadowRibbonGeometry(
            points: [CGPoint],
            zValues: [Float],
            yHeight: Float,
            width: Float,
            lateralOffsets: [Float]? = nil,
            widths: [Float]? = nil
        ) -> SCNGeometry? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let useOffsets = (lateralOffsets?.count == n)
            let useWidths = (widths?.count == n)

            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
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
            let vSrc = SCNGeometrySource(vertices: vertices)
            let nSrc = SCNGeometrySource(normals: normals)
            let elem = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            return SCNGeometry(sources: [vSrc, nSrc], elements: [elem])
        }

        private static func makeDeckSideSkirtGeometry(
            points: [CGPoint],
            zValues: [Float],
            zOffset: Float,
            width: Float,
            thickness: Float,
            lateralOffsets: [Float]? = nil,
            widths: [Float]? = nil
        ) -> SCNGeometry? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let useOffsets = (lateralOffsets?.count == n)
            let useWidths = (widths?.count == n)

            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var indices: [UInt32] = []
            vertices.reserveCapacity((n - 1) * 12)
            normals.reserveCapacity((n - 1) * 12)
            indices.reserveCapacity((n - 1) * 18)

            func appendQuad(_ a: SCNVector3, _ b: SCNVector3, _ c: SCNVector3, _ d: SCNVector3, normal: SCNVector3) {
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

                // Left girder outer wall (CCW outward normal -X)
                appendQuad(
                    SCNVector3(l0Top.x, l0Top.y, l0Top.z),
                    SCNVector3(l1Top.x, l1Top.y, l1Top.z),
                    SCNVector3(l1Bot.x, l1Bot.y, l1Bot.z),
                    SCNVector3(l0Bot.x, l0Bot.y, l0Bot.z),
                    normal: SCNVector3(nLeft.x, nLeft.y, nLeft.z)
                )
                // Right girder outer wall (CCW outward normal +X)
                appendQuad(
                    SCNVector3(r1Top.x, r1Top.y, r1Top.z),
                    SCNVector3(r0Top.x, r0Top.y, r0Top.z),
                    SCNVector3(r0Bot.x, r0Bot.y, r0Bot.z),
                    SCNVector3(r1Bot.x, r1Bot.y, r1Bot.z),
                    normal: SCNVector3(nRight.x, nRight.y, nRight.z)
                )
                // Underside soffit (visible when driving below viaduct)
                appendQuad(
                    SCNVector3(l0Bot.x, l0Bot.y, l0Bot.z),
                    SCNVector3(l1Bot.x, l1Bot.y, l1Bot.z),
                    SCNVector3(r1Bot.x, r1Bot.y, r1Bot.z),
                    SCNVector3(r0Bot.x, r0Bot.y, r0Bot.z),
                    normal: SCNVector3(0, -1, 0)
                )
            }

            guard !vertices.isEmpty else { return nil }
            let vSrc = SCNGeometrySource(vertices: vertices)
            let nSrc = SCNGeometrySource(normals: normals)
            let elem = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            return SCNGeometry(sources: [vSrc, nSrc], elements: [elem])
        }

        private static func makeDualGuardrailGeometry(
            points: [CGPoint],
            zValues: [Float],
            zOffset: Float,
            roadWidth: Float,
            railHeight: Float,
            railWidth: Float,
            lateralOffsets: [Float]? = nil,
            widths: [Float]? = nil
        ) -> SCNGeometry? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let useOffsets = (lateralOffsets?.count == n)
            let useWidths = (widths?.count == n)

            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var indices: [UInt32] = []

            func appendQuad(_ a: SCNVector3, _ b: SCNVector3, _ c: SCNVector3, _ d: SCNVector3, normal: SCNVector3) {
                let base = UInt32(vertices.count)
                vertices.append(contentsOf: [a, b, c, d])
                normals.append(contentsOf: [normal, normal, normal, normal])
                indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
            }

            for sideSign: Float in [-1.0, 1.0] {
                for i in 0..<(n - 1) {
                    // Never build concrete guardrail walls at flat ground-level approach or surface fork!
                    guard max(zValues[i], zValues[i + 1]) >= 1.5 else { continue }
                    let lat0: Float = useOffsets ? lateralOffsets![i] : 0.0
                    let lat1: Float = useOffsets ? lateralOffsets![i + 1] : 0.0
                    let halfW0: Float = (useWidths ? widths![i] : roadWidth) * 0.5
                    let halfW1: Float = (useWidths ? widths![i + 1] : roadWidth) * 0.5
                    let innerOff0 = sideSign * (halfW0 - railWidth)
                    let outerOff0 = sideSign * halfW0
                    let innerOff1 = sideSign * (halfW1 - railWidth)
                    let outerOff1 = sideSign * halfW1
                    let r0 = normals2D[i], r1 = normals2D[i + 1]

                    let p0x = Float(points[i].x) + r0.rx * lat0
                    let p0y = Float(points[i].y) + r0.ry * lat0
                    let z0 = zValues[i] + zOffset
                    let p1x = Float(points[i + 1].x) + r1.rx * lat1
                    let p1y = Float(points[i + 1].y) + r1.ry * lat1
                    let z1 = zValues[i + 1] + zOffset

                    let in0B = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * innerOff0, y: p0y + r0.ry * innerOff0, z: z0)
                    let in0T = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * innerOff0, y: p0y + r0.ry * innerOff0, z: z0 + railHeight)
                    let in1B = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * innerOff1, y: p1y + r1.ry * innerOff1, z: z1)
                    let in1T = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * innerOff1, y: p1y + r1.ry * innerOff1, z: z1 + railHeight)

                    let out0T = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * outerOff0, y: p0y + r0.ry * outerOff0, z: z0 + railHeight)
                    let out1T = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * outerOff1, y: p1y + r1.ry * outerOff1, z: z1 + railHeight)

                    let inwardNormal = SHJunction3DMath.localToSceneKit(x: -sideSign * r0.rx, y: -sideSign * r0.ry, z: 0)
                    // Top cap
                    if sideSign > 0 {
                        appendQuad(
                            SCNVector3(in0T.x, in0T.y, in0T.z),
                            SCNVector3(out0T.x, out0T.y, out0T.z),
                            SCNVector3(out1T.x, out1T.y, out1T.z),
                            SCNVector3(in1T.x, in1T.y, in1T.z),
                            normal: SCNVector3(0, 1, 0)
                        )
                        // Right guardrail inward-facing wall (facing driver, CCW normal -X)
                        appendQuad(
                            SCNVector3(in0T.x, in0T.y, in0T.z),
                            SCNVector3(in1T.x, in1T.y, in1T.z),
                            SCNVector3(in1B.x, in1B.y, in1B.z),
                            SCNVector3(in0B.x, in0B.y, in0B.z),
                            normal: SCNVector3(inwardNormal.x, inwardNormal.y, inwardNormal.z)
                        )
                    } else {
                        appendQuad(
                            SCNVector3(out0T.x, out0T.y, out0T.z),
                            SCNVector3(in0T.x, in0T.y, in0T.z),
                            SCNVector3(in1T.x, in1T.y, in1T.z),
                            SCNVector3(out1T.x, out1T.y, out1T.z),
                            normal: SCNVector3(0, 1, 0)
                        )
                        // Left guardrail inward-facing wall (facing driver, CCW normal +X)
                        appendQuad(
                            SCNVector3(in1T.x, in1T.y, in1T.z),
                            SCNVector3(in0T.x, in0T.y, in0T.z),
                            SCNVector3(in0B.x, in0B.y, in0B.z),
                            SCNVector3(in1B.x, in1B.y, in1B.z),
                            normal: SCNVector3(inwardNormal.x, inwardNormal.y, inwardNormal.z)
                        )
                    }
                }
            }

            guard !vertices.isEmpty else { return nil }
            let vSrc = SCNGeometrySource(vertices: vertices)
            let nSrc = SCNGeometrySource(normals: normals)
            let elem = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            return SCNGeometry(sources: [vSrc, nSrc], elements: [elem])
        }

        /// Builds razor-sharp pure-3D vector polygon geometry for repeated V-chevrons and a prominent
        /// solid terminal exit arrowhead hugging the curved 3D roadway surface (zero bitmap blur, guaranteed CCW +Y up).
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
            guard points.count >= 2, cumulativeLengths.count == points.count, let totalLen = cumulativeLengths.last, totalLen >= 4.0 else {
                return nil
            }

            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var indices: [UInt32] = []

            func evalCurvePoint(arcS: Float, lateralU: Float) -> (x: Float, y: Float, z: Float) {
                let clampedS = min(max(arcS, 0.0), totalLen)
                let sample = SHJunction3DMath.samplePolyline3D(
                    points: points,
                    zValues: zValues,
                    cumulativeLengths: cumulativeLengths,
                    atArcMeters: clampedS
                )
                let rx = sample.ty
                let ry = -sample.tx
                let baseLat = lateralOffsetAtArc(clampedS)
                let totalLat = baseLat + lateralU
                return (
                    x: sample.x + rx * totalLat,
                    y: sample.y + ry * totalLat,
                    z: sample.z + zOffset
                )
            }

            // 1. Thick V-shaped pure-3D vector chevrons along the guidance corridor
            let halfW = chevronWidth * 0.5
            let halfL = chevronLength * 0.5
            let armW = min(halfW * 0.82, chevronArmWidth)
            let tipThick = min(chevronLength * 0.62, chevronArmWidth * 1.25)

            for sCenter in chevronArcPositions {
                let tip = evalCurvePoint(arcS: sCenter + halfL, lateralU: 0.0)
                let innerApex = evalCurvePoint(arcS: sCenter + halfL - tipThick, lateralU: 0.0)
                let leftOuter = evalCurvePoint(arcS: sCenter - halfL, lateralU: -halfW)
                let leftInner = evalCurvePoint(arcS: sCenter - halfL, lateralU: -halfW + armW)
                let rightInner = evalCurvePoint(arcS: sCenter - halfL, lateralU: halfW - armW)
                let rightOuter = evalCurvePoint(arcS: sCenter - halfL, lateralU: halfW)

                // Left arm (2 triangles)
                appendUpwardCCWTriangle(tip, leftOuter, leftInner, vertices: &vertices, normals: &normals, indices: &indices)
                appendUpwardCCWTriangle(tip, leftInner, innerApex, vertices: &vertices, normals: &normals, indices: &indices)
                // Right arm (2 triangles)
                appendUpwardCCWTriangle(tip, innerApex, rightInner, vertices: &vertices, normals: &normals, indices: &indices)
                appendUpwardCCWTriangle(tip, rightInner, rightOuter, vertices: &vertices, normals: &normals, indices: &indices)
            }

            // 2. Large prominent solid 3D vector terminal exit arrow (~4.2m wide x ~6.5m long)
            let headHalfW = terminalHeadWidth * 0.5
            let stemHalfW = terminalStemWidth * 0.5
            let arrowTip = evalCurvePoint(arcS: terminalArrowArc + terminalHeadLength, lateralU: 0.0)
            let headLeft = evalCurvePoint(arcS: terminalArrowArc, lateralU: -headHalfW)
            let headRight = evalCurvePoint(arcS: terminalArrowArc, lateralU: headHalfW)

            let stemTopL = evalCurvePoint(arcS: terminalArrowArc + 0.15, lateralU: -stemHalfW)
            let stemTopR = evalCurvePoint(arcS: terminalArrowArc + 0.15, lateralU: stemHalfW)
            let stemBotL = evalCurvePoint(arcS: terminalArrowArc - terminalStemLength, lateralU: -stemHalfW)
            let stemBotR = evalCurvePoint(arcS: terminalArrowArc - terminalStemLength, lateralU: stemHalfW)

            // Arrowhead triangle
            appendUpwardCCWTriangle(arrowTip, headLeft, headRight, vertices: &vertices, normals: &normals, indices: &indices)
            // Arrow stem quad (2 triangles)
            appendUpwardCCWTriangle(stemTopL, stemBotL, stemBotR, vertices: &vertices, normals: &normals, indices: &indices)
            appendUpwardCCWTriangle(stemTopL, stemBotR, stemTopR, vertices: &vertices, normals: &normals, indices: &indices)

            guard !vertices.isEmpty else { return nil }
            let vSrc = SCNGeometrySource(vertices: vertices)
            let nSrc = SCNGeometrySource(normals: normals)
            let elem = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            return SCNGeometry(sources: [vSrc, nSrc], elements: [elem])
        }

        private static func makeGoreBaseGeometry(
            edgeA: [(x: Float, y: Float, z: Float)],
            edgeB: [(x: Float, y: Float, z: Float)],
            zDelta: Float
        ) -> SCNGeometry? {
            let n = min(edgeA.count, edgeB.count)
            guard n >= 2 else { return nil }
            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var indices: [UInt32] = []

            for i in 0..<(n - 1) {
                let a0 = (x: edgeA[i].x, y: edgeA[i].y, z: edgeA[i].z + zDelta)
                let b0 = (x: edgeB[i].x, y: edgeB[i].y, z: edgeB[i].z + zDelta)
                let a1 = (x: edgeA[i + 1].x, y: edgeA[i + 1].y, z: edgeA[i + 1].z + zDelta)
                let b1 = (x: edgeB[i + 1].x, y: edgeB[i + 1].y, z: edgeB[i + 1].z + zDelta)
                appendUpwardCCWTriangle(a0, b0, a1, vertices: &vertices, normals: &normals, indices: &indices)
                appendUpwardCCWTriangle(b0, b1, a1, vertices: &vertices, normals: &normals, indices: &indices)
            }

            guard !vertices.isEmpty else { return nil }
            let vSrc = SCNGeometrySource(vertices: vertices)
            let nSrc = SCNGeometrySource(normals: normals)
            let elem = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            return SCNGeometry(sources: [vSrc, nSrc], elements: [elem])
        }

        private static func makeGoreWhiteZebraGeometry(
            edgeA: [(x: Float, y: Float, z: Float)],
            edgeB: [(x: Float, y: Float, z: Float)],
            stationD: [Float],
            goreLen: Float,
            zDelta: Float
        ) -> SCNGeometry? {
            let n = min(edgeA.count, edgeB.count)
            guard n >= 2, stationD.count == n, goreLen > 2.0 else { return nil }

            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var indices: [UInt32] = []

            func sampleEdge(_ edge: [(x: Float, y: Float, z: Float)], atD d: Float) -> (x: Float, y: Float, z: Float) {
                let clampedD = min(max(d, 0.0), goreLen)
                let u = clampedD / goreLen
                let fIdx = u * Float(n - 1)
                let i0 = min(n - 2, max(0, Int(floor(fIdx))))
                let t = fIdx - Float(i0)
                let p0 = edge[i0]
                let p1 = edge[i0 + 1]
                return (
                    x: p0.x + (p1.x - p0.x) * t,
                    y: p0.y + (p1.y - p0.y) * t,
                    z: p0.z + (p1.z - p0.z) * t + zDelta
                )
            }

            func lerpPt(_ a: (x: Float, y: Float, z: Float), _ b: (x: Float, y: Float, z: Float), t: Float) -> (x: Float, y: Float, z: Float) {
                (
                    x: a.x + (b.x - a.x) * t,
                    y: a.y + (b.y - a.y) * t,
                    z: a.z + (b.z - a.z) * t
                )
            }

            // 1. Crisp white V-border rails along both inner edges of the gore triangle (0.24m wide)
            let borderW: Float = 0.24
            for i in 0..<(n - 1) {
                let a0 = (x: edgeA[i].x, y: edgeA[i].y, z: edgeA[i].z + zDelta)
                let b0 = (x: edgeB[i].x, y: edgeB[i].y, z: edgeB[i].z + zDelta)
                let a1 = (x: edgeA[i + 1].x, y: edgeA[i + 1].y, z: edgeA[i + 1].z + zDelta)
                let b1 = (x: edgeB[i + 1].x, y: edgeB[i + 1].y, z: edgeB[i + 1].z + zDelta)

                let span0 = max(0.25, hypot(b0.x - a0.x, b0.y - a0.y))
                let span1 = max(0.25, hypot(b1.x - a1.x, b1.y - a1.y))
                let f0 = min(0.45, borderW / span0)
                let f1 = min(0.45, borderW / span1)

                // Edge A white rail
                let a0In = lerpPt(a0, b0, t: f0)
                let a1In = lerpPt(a1, b1, t: f1)
                appendUpwardCCWTriangle(a0, a0In, a1, vertices: &vertices, normals: &normals, indices: &indices)
                appendUpwardCCWTriangle(a0In, a1In, a1, vertices: &vertices, normals: &normals, indices: &indices)

                // Edge B white rail
                let b0In = lerpPt(b0, a0, t: f0)
                let b1In = lerpPt(b1, a1, t: f1)
                appendUpwardCCWTriangle(b0In, b0, b1In, vertices: &vertices, normals: &normals, indices: &indices)
                appendUpwardCCWTriangle(b0, b1, b1In, vertices: &vertices, normals: &normals, indices: &indices)
            }

            // 2. Bold diagonal white zebra hatch stripes spaced every 1.65m inside the V-wedge
            let stripeThickness: Float = 0.44
            let stripeSpacing: Float = 1.65
            let diagonalSkew: Float = 0.85
            var dCursor: Float = 2.0
            while dCursor <= goreLen - 0.6 {
                let dA0 = dCursor
                let dA1 = min(goreLen, dCursor + stripeThickness)
                let dB0 = max(0.4, dCursor - diagonalSkew)
                let dB1 = min(goreLen, dB0 + stripeThickness)

                let pA0 = sampleEdge(edgeA, atD: dA0)
                let pA1 = sampleEdge(edgeA, atD: dA1)
                let pB0 = sampleEdge(edgeB, atD: dB0)
                let pB1 = sampleEdge(edgeB, atD: dB1)

                // Slightly inset ends so stripes meet the V-border rails cleanly
                let s0 = lerpPt(pA0, pB0, t: 0.08)
                let s1 = lerpPt(pA1, pB1, t: 0.08)
                let e0 = lerpPt(pA0, pB0, t: 0.92)
                let e1 = lerpPt(pA1, pB1, t: 0.92)

                appendUpwardCCWTriangle(s0, e0, s1, vertices: &vertices, normals: &normals, indices: &indices)
                appendUpwardCCWTriangle(e0, e1, s1, vertices: &vertices, normals: &normals, indices: &indices)
                dCursor += stripeSpacing
            }

            guard !vertices.isEmpty else { return nil }
            let vSrc = SCNGeometrySource(vertices: vertices)
            let nSrc = SCNGeometrySource(normals: normals)
            let elem = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            return SCNGeometry(sources: [vSrc, nSrc], elements: [elem])
        }

        // MARK: - Procedural Cached High-Resolution Textures (scale = 1.0 + 16x Anisotropic)

        private static func makePixelExactRenderer(size: CGSize, opaque: Bool = true) -> UIGraphicsImageRenderer {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = opaque
            return UIGraphicsImageRenderer(size: size, format: format)
        }

        private static func makeSkyGradientImage(isDark: Bool) -> UIImage {
            let size = CGSize(width: 4, height: 128)
            let renderer = makePixelExactRenderer(size: size, opaque: true)
            return renderer.image { ctx in
                let colors: [CGColor] = isDark
                    ? [UIColor(shioriHex: "#101E38").cgColor, UIColor(shioriHex: "#172A49").cgColor, UIColor(shioriHex: "#1E355A").cgColor]
                    : [UIColor(shioriHex: "#5B9CE6").cgColor, UIColor(shioriHex: "#9DC8F5").cgColor, UIColor(shioriHex: "#D3E6FA").cgColor]
                let locations: [CGFloat] = [0.0, 0.52, 1.0]
                if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) {
                    ctx.cgContext.drawLinearGradient(
                        grad,
                        start: CGPoint(x: 0, y: 0),
                        end: CGPoint(x: 0, y: size.height),
                        options: []
                    )
                }
            }
        }

        private static func makeCompetingRoadTexture(isDark: Bool) -> UIImage {
            let size = CGSize(width: 512, height: 512)
            let renderer = makePixelExactRenderer(size: size, opaque: true)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                let bg = isDark ? UIColor(shioriHex: "#506C94") : UIColor(shioriHex: "#98AFCB")
                cg.setFillColor(bg.cgColor)
                cg.fill(CGRect(origin: .zero, size: size))

                // Crisp white outer lane borders so competing branches clearly read as alternative roadways
                cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.86 : 0.94).cgColor)
                cg.fill(CGRect(x: 12, y: 0, width: 16, height: size.height))
                cg.fill(CGRect(x: size.width - 28, y: 0, width: 16, height: size.height))

                // Clean center dashed divider
                cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.44 : 0.60).cgColor)
                cg.fill(CGRect(x: size.width * 0.5 - 5.0, y: 36, width: 10.0, height: 170))
                cg.fill(CGRect(x: size.width * 0.5 - 5.0, y: 292, width: 10.0, height: 170))

                // Subtle muted forward direction arrows (pointing toward +V / +Y) clearly subordinate to active route
                let mutedArrow = isDark
                    ? UIColor(shioriHex: "#B8CBE0").withAlphaComponent(0.42)
                    : UIColor(shioriHex: "#516680").withAlphaComponent(0.38)
                for cx in [size.width * 0.27, size.width * 0.73] {
                    drawPavementLaneArrow(
                        in: cg,
                        mask: 0x02,
                        centerX: cx,
                        centerY: size.height * 0.50,
                        laneWidth: size.width * 0.44,
                        textureHeight: size.height,
                        color: mutedArrow
                    )
                }
            }
        }

        private static func makeMultiLaneAsphaltTexture(
            laneCount: Int,
            recommendedLaneMask: UInt8,
            laneArrowMasks: [UInt16],
            isDark: Bool,
            routeAccentHex: String
        ) -> UIImage {
            let clampedLanes = max(1, min(6, laneCount))
            let size = CGSize(width: 1024, height: 1024)
            let renderer = makePixelExactRenderer(size: size, opaque: true)
            let accent = UIColor(shioriHex: routeAccentHex)

            return renderer.image { ctx in
                let cg = ctx.cgContext
                let bg = isDark ? UIColor(shioriHex: "#2B3D58") : UIColor(shioriHex: "#4E5F76")
                cg.setFillColor(bg.cgColor)
                cg.fill(CGRect(origin: .zero, size: size))

                let edgeInset: CGFloat = 36.0
                let innerW = size.width - edgeInset * 2.0
                let laneW = innerW / CGFloat(clampedLanes)

                // 1. Recommended-lane exclusive cyan-blue glowing floor band
                if recommendedLaneMask != 0 {
                    for laneIdx in 0..<clampedLanes {
                        let isRec = (Int(recommendedLaneMask) & (1 << laneIdx)) != 0
                        guard isRec else { continue }
                        let lx = edgeInset + CGFloat(laneIdx) * laneW
                        let bandRect = CGRect(x: lx + 6.0, y: 0, width: max(8.0, laneW - 12.0), height: size.height)
                        let edgeAlpha: CGFloat = isDark ? 0.24 : 0.22
                        let midAlpha: CGFloat = isDark ? 0.44 : 0.38
                        let gradColors = [
                            accent.withAlphaComponent(edgeAlpha).cgColor,
                            accent.withAlphaComponent(midAlpha).cgColor,
                            accent.withAlphaComponent(edgeAlpha).cgColor
                        ] as CFArray
                        let locs: [CGFloat] = [0.0, 0.5, 1.0]
                        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradColors, locations: locs) {
                            cg.saveGState()
                            cg.clip(to: bandRect)
                            cg.drawLinearGradient(
                                grad,
                                start: CGPoint(x: bandRect.minX, y: 0),
                                end: CGPoint(x: bandRect.maxX, y: 0),
                                options: []
                            )
                            cg.restoreGState()
                        }
                    }
                }

                // 2. Solid white outer road edge lines (4x sharper at 1024x1024)
                cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.92 : 0.96).cgColor)
                cg.fill(CGRect(x: 16, y: 0, width: 20, height: size.height))
                cg.fill(CGRect(x: size.width - 36, y: 0, width: 20, height: size.height))

                // 3. True N-lane white dashed dividers (N-1 dividers for N lanes)
                if clampedLanes > 1 {
                    cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.82 : 0.90).cgColor)
                    let divW: CGFloat = 13.0
                    let dashH: CGFloat = 304.0
                    for divIdx in 1..<clampedLanes {
                        let cx = edgeInset + CGFloat(divIdx) * laneW
                        cg.fill(CGRect(x: cx - divW * 0.5, y: 68.0, width: divW, height: dashH))
                        cg.fill(CGRect(x: cx - divW * 0.5, y: 580.0, width: divW, height: dashH))
                    }
                }

                // 4. Crisp 1024x1024 pavement lane arrow markings (bitmask matches SnetRoadGraph / SHLaneArrowSymbolView:
                //    0x02|0x40 = straight, 0x08 = right, 0x20 = left, 0x80 = U-turn).
                //    In SceneKit, UIImage y=height corresponds to +V (forward along the route).
                if !laneArrowMasks.isEmpty {
                    for laneIdx in 0..<clampedLanes {
                        let mask: UInt16 = laneIdx < laneArrowMasks.count ? laneArrowMasks[laneIdx] : 0
                        guard mask != 0 else { continue }
                        let isRec = recommendedLaneMask == 0 || ((Int(recommendedLaneMask) & (1 << laneIdx)) != 0)
                        let arrowColor: UIColor = isRec
                            ? UIColor.white.withAlphaComponent(0.96)
                            : UIColor.white.withAlphaComponent(isDark ? 0.44 : 0.52)
                        let cx = edgeInset + (CGFloat(laneIdx) + 0.5) * laneW
                        drawPavementLaneArrow(
                            in: cg,
                            mask: mask,
                            centerX: cx,
                            centerY: size.height * 0.50,
                            laneWidth: laneW,
                            textureHeight: size.height,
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
            color: UIColor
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

            cg.saveGState()
            cg.setStrokeColor(color.cgColor)
            cg.setFillColor(color.cgColor)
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

        private static func makeGantrySignboardTexture(payload: SHJunctionFallbackPayload) -> UIImage {
            let size = CGSize(width: 1024, height: 300)
            let renderer = makePixelExactRenderer(size: size, opaque: true)
            let bgColor: UIColor = {
                switch payload.signpostBoardStyle {
                case 1: return UIColor(shioriHex: "#0E854E") // Taiwan Freeway Green
                case 2: return UIColor(shioriHex: "#175EC0") // Taiwan Expressway Blue
                default: return UIColor(shioriHex: "#1E4273") // General arterial deep slate-blue
                }
            }()

            let titleText: String = {
                if let sp = payload.signpostText?.trimmingCharacters(in: .whitespacesAndNewlines), !sp.isEmpty {
                    return sp
                }
                let rn = payload.roadName.trimmingCharacters(in: .whitespacesAndNewlines)
                return rn.isEmpty ? "前方出口" : rn
            }()

            return renderer.image { ctx in
                let cg = ctx.cgContext
                let rect = CGRect(origin: .zero, size: size)
                cg.setFillColor(bgColor.cgColor)
                cg.fill(rect)

                // Crisp white highway signboard border
                let insetRect = rect.insetBy(dx: 14, dy: 14)
                let borderPath = UIBezierPath(roundedRect: insetRect, cornerRadius: 26)
                cg.setStrokeColor(UIColor.white.cgColor)
                cg.setLineWidth(10.0)
                cg.addPath(borderPath.cgPath)
                cg.strokePath()

                // Maneuver direction arrow icon on left
                let symConfig = UIImage.SymbolConfiguration(pointSize: 104, weight: .heavy)
                if let sym = UIImage(systemName: payload.maneuver.sfSymbolName, withConfiguration: symConfig)?
                    .withTintColor(.white, renderingMode: .alwaysOriginal) {
                    let symSize = sym.size
                    let maxDim: CGFloat = 150
                    let scale = min(1.0, maxDim / max(1, max(symSize.width, symSize.height)))
                    let drawW = symSize.width * scale
                    let drawH = symSize.height * scale
                    let iconRect = CGRect(
                        x: 44 + (maxDim - drawW) * 0.5,
                        y: (size.height - drawH) * 0.5,
                        width: drawW,
                        height: drawH
                    )
                    sym.draw(in: iconRect)
                }

                // Sharp, enlarged destination / road text at 1024x300
                let para = NSMutableParagraphStyle()
                para.alignment = .left
                para.lineBreakMode = .byTruncatingTail
                let fontSize: CGFloat = titleText.count > 12 ? 66 : (titleText.count > 8 ? 78 : (titleText.count > 5 ? 88 : 98))
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: fontSize, weight: .heavy),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: para
                ]
                let textH = fontSize * 1.32
                let textRect = CGRect(x: 216, y: (size.height - textH) * 0.5, width: size.width - 252, height: textH)
                (titleText as NSString).draw(in: textRect, withAttributes: attrs)
            }
        }

        // MARK: - Deterministic GPU Resource Cleanup

        private static func purgeChildren(of node: SCNNode) {
            for child in node.childNodes {
                purgeSubtree(child)
            }
        }

        private static func purgeSubtree(_ node: SCNNode) {
            for child in node.childNodes {
                purgeSubtree(child)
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
            node.removeFromParentNode()
        }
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
