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

/// Lightweight overhead deck descriptor used by pure math camera clearance & bridge pier checks.
public struct SHJunction3DSegmentElevationProfile: Sendable, Equatable {
    public let points: [CGPoint]
    public let zValues: [Float]
    public let isElevated: Bool
    public let isOnActiveRoute: Bool

    public init(
        points: [CGPoint],
        zValues: [Float],
        isElevated: Bool,
        isOnActiveRoute: Bool
    ) {
        self.points = points
        self.zValues = zValues
        self.isElevated = isElevated
        self.isOnActiveRoute = isOnActiveRoute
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

    /// Computes static golden-angle 3D camera eye & look-at pose anchored to the primary fork
    /// (completely independent of live GPS movement) with overhead viaduct anti-clipping clearance clamp.
    public static func computeFirstPersonCameraPose(
        activeRoutePoints: [CGPoint],
        activeRouteZ: [Float],
        forkPoints: [CGPoint],
        userLocalPoint: CGPoint?,
        overheadCandidates: [SHJunction3DSegmentElevationProfile]
    ) -> SHJunction3DCameraPose {
        _ = userLocalPoint // Static fork framing: ignore live GPS position for camera placement
        guard activeRoutePoints.count >= 2 else {
            let eye = localToSceneKit(x: 0, y: -34, z: 6.4)
            let look = localToSceneKit(x: 0, y: 28, z: 1.4)
            return SHJunction3DCameraPose(
                eyeX: 0, eyeY: -34, eyeZ: 6.4,
                lookAtX: 0, lookAtY: 28, lookAtZ: 1.4,
                sceneEyeX: eye.x, sceneEyeY: eye.y, sceneEyeZ: eye.z,
                sceneLookAtX: look.x, sceneLookAtY: look.y, sceneLookAtZ: look.z,
                userProgressMeters: 0,
                userX: 0, userY: -34, userZ: 0,
                userHeadingRad: 0,
                wasOverheadClamped: false
            )
        }

        let safeRouteZ = resolvedActiveRouteZ(pointsCount: activeRoutePoints.count, activeRouteZ: activeRouteZ)
        let cumLen = cumulativeArcLengths(activeRoutePoints)
        let totalLen = cumLen.last ?? 0.0

        let forkAnchor = forkPoints.first ?? .zero
        let forkProj = projectPointOntoPolyline(forkAnchor, polyline: activeRoutePoints, cumulativeLengths: cumLen)
        let sFork = forkProj.arcMeters

        // Golden static viewpoint: 34m ahead of primary fork looking 28m past the fork
        let sCam = max(0.0, sFork - 34.0)
        let sLook = min(totalLen, sFork + 28.0)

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

        let deckZ = camSample.z
        var eyeZ = deckZ + 6.4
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

        let lookZ = lookSample.z + 1.4
        let sceneEye = localToSceneKit(x: camSample.x, y: camSample.y, z: eyeZ)
        let sceneLook = localToSceneKit(x: lookSample.x, y: lookSample.y, z: lookZ)
        let headingRad = atan2(camSample.tx, camSample.ty)

        return SHJunction3DCameraPose(
            eyeX: camSample.x,
            eyeY: camSample.y,
            eyeZ: eyeZ,
            lookAtX: lookSample.x,
            lookAtY: lookSample.y,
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
                isOnActiveRoute: seg.isOnActiveRoute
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
        private var cachedCompetingRoadImage: UIImage?
        private var cachedCompetingRoadDark: Bool?
        private var cachedChevronImage: UIImage?
        private var cachedChevronHex: String?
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
            cachedCompetingRoadImage = nil
            cachedCompetingRoadDark = nil
            cachedChevronImage = nil
            cachedChevronHex = nil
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

        // MARK: - Road Network, Multi-Lane Pavement, Piers & Gantry Rebuild (Only on Static Junction Change)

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
                    isOnActiveRoute: seg.isOnActiveRoute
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
            competingMat.diffuse.wrapS = .clamp
            competingMat.diffuse.wrapT = .repeat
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

            // 1. Context & competing road ribbons (strict Z offsets: +0.00 context, +0.06 competing)
            var activeRoadWidth: Float = 9.0
            var activeHasElevated: Bool = false

            for seg in geometry.segments where seg.points.count >= 2 {
                let zVals = SHJunction3DMath.resolvedZ(for: seg)
                let widthM = SHJunction3DMath.roadWidthMeters(
                    frc: seg.frc,
                    widthLevel: seg.widthDecimeters,
                    isRamp: seg.isRamp,
                    roadForm: seg.roadForm
                )
                let segIsElevated = seg.isElevated || seg.baseTier > 0 || (zVals.max() ?? 0.0) >= 2.6

                if seg.isOnActiveRoute {
                    activeRoadWidth = max(activeRoadWidth, widthM)
                    if segIsElevated { activeHasElevated = true }
                    // Active route pavement is rendered as one seamless fused deck below (eliminating link seams)
                    continue
                }

                let zOffset: Float = seg.isCompetingFork ? 0.06 : 0.00
                let mat = seg.isCompetingFork ? competingMat : contextMat
                if let topGeom = Self.makeRibbonGeometry(
                    points: seg.points,
                    zValues: zVals,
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
                        points: seg.points,
                        zValues: zVals,
                        zOffset: zOffset,
                        width: widthM,
                        thickness: 0.65
                    ) {
                        slabGeom.materials = [girderMat]
                        roadRoot.addChildNode(SCNNode(geometry: slabGeom))
                    }
                    if let shadowGeom = Self.makeFlatShadowRibbonGeometry(
                        points: seg.points,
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
                        points: seg.points,
                        zValues: zVals,
                        allProfiles: allProfiles,
                        pierMat: pierMat
                    )
                }
            }

            // Expand mainline deck width to honor true physical lane count (3.55m/lane)
            let effectiveLaneCount = max(1, min(6, Int(payload.laneCount)))
            if payload.laneCount > 0 {
                activeRoadWidth = max(activeRoadWidth, Float(effectiveLaneCount) * 3.55)
            }

            // 2. Seamless Multi-Lane Active Route Pavement (`localZ + 0.12m`), elevated slab (`-0.65m`), guardrails (`+0.70m`)
            if geometry.activeRoutePoints.count >= 2 {
                let routePts = geometry.activeRoutePoints
                let routeZ = SHJunction3DMath.resolvedActiveRouteZ(for: geometry)
                let routeElevated = activeHasElevated || (routeZ.max() ?? 0.0) >= 2.6

                let textureLaneCount = payload.laneCount > 0
                    ? effectiveLaneCount
                    : (activeRoadWidth >= 7.0 ? 2 : 1)
                let arrowKeyPart = payload.laneArrowMasks.map(String.init).joined(separator: ",")
                let asphaltKey = "\(textureLaneCount)|\(payload.recommendedLaneMask)|\(arrowKeyPart)|\(isDark)|\(routeGlowHex)"
                if cachedMultiLaneAsphaltKey != asphaltKey || cachedMultiLaneAsphaltImage == nil {
                    cachedMultiLaneAsphaltKey = asphaltKey
                    cachedMultiLaneAsphaltImage = Self.makeMultiLaneAsphaltTexture(
                        laneCount: textureLaneCount,
                        recommendedLaneMask: payload.recommendedLaneMask,
                        laneArrowMasks: payload.laneArrowMasks,
                        isDark: isDark,
                        routeAccentHex: routeGlowHex
                    )
                }
                let asphaltMat = SCNMaterial()
                asphaltMat.diffuse.contents = cachedMultiLaneAsphaltImage
                asphaltMat.diffuse.wrapS = .clamp
                asphaltMat.diffuse.wrapT = .repeat
                asphaltMat.lightingModel = .lambert
                asphaltMat.isDoubleSided = false

                if let activeDeck = Self.makeRibbonGeometry(
                    points: routePts,
                    zValues: routeZ,
                    zOffset: 0.12,
                    width: activeRoadWidth,
                    uvRepeatMeters: 18.0
                ) {
                    activeDeck.materials = [asphaltMat]
                    let deckNode = SCNNode(geometry: activeDeck)
                    deckNode.renderingOrder = 2
                    roadRoot.addChildNode(deckNode)
                }

                if routeElevated {
                    if let slabGeom = Self.makeDeckSideSkirtGeometry(
                        points: routePts,
                        zValues: routeZ,
                        zOffset: 0.12,
                        width: activeRoadWidth,
                        thickness: 0.65
                    ) {
                        slabGeom.materials = [girderMat]
                        roadRoot.addChildNode(SCNNode(geometry: slabGeom))
                    }
                    if let railGeom = Self.makeDualGuardrailGeometry(
                        points: routePts,
                        zValues: routeZ,
                        zOffset: 0.12,
                        roadWidth: activeRoadWidth,
                        railHeight: 0.70,
                        railWidth: 0.24
                    ) {
                        railGeom.materials = [guardrailMat]
                        roadRoot.addChildNode(SCNNode(geometry: railGeom))
                    }
                    if let shadowGeom = Self.makeFlatShadowRibbonGeometry(
                        points: routePts,
                        yHeight: -0.15,
                        width: activeRoadWidth * 1.08
                    ) {
                        shadowGeom.materials = [shadowMat]
                        let sNode = SCNNode(geometry: shadowGeom)
                        sNode.renderingOrder = -5
                        roadRoot.addChildNode(sNode)
                    }
                    addSafeBridgePiers(
                        to: roadRoot,
                        points: routePts,
                        zValues: routeZ,
                        allProfiles: allProfiles,
                        pierMat: pierMat
                    )
                }

                // 3. Static High-Contrast Glowing Guidance Arrow Strip (aligned strictly to recommended lane center!)
                if cachedChevronHex != routeGlowHex || cachedChevronImage == nil {
                    cachedChevronHex = routeGlowHex
                    cachedChevronImage = Self.makeStaticGuidanceArrowTexture(accentHex: routeGlowHex)
                }
                let guideMat = SCNMaterial()
                guideMat.diffuse.contents = cachedChevronImage
                guideMat.diffuse.wrapS = .clamp
                guideMat.diffuse.wrapT = .repeat
                guideMat.emission.contents = cachedChevronImage
                guideMat.emission.wrapS = .clamp
                guideMat.emission.wrapT = .repeat
                guideMat.emission.intensity = isDark ? 0.55 : 0.32
                guideMat.lightingModel = .constant
                guideMat.writesToDepthBuffer = false
                guideMat.isDoubleSided = false

                let recLane = SHJunction3DMath.recommendedLaneLateralOffset(
                    laneCount: payload.laneCount,
                    recommendedLaneMask: payload.recommendedLaneMask,
                    roadWidth: activeRoadWidth
                )
                let resampledGuide = Self.resamplePolyline3D(points: routePts, zValues: routeZ, maxStepMeters: 4.0)
                let guideCum = SHJunction3DMath.cumulativeArcLengths(resampledGuide.points)
                let forkAnchor = geometry.forkPoints.first ?? .zero
                let sForkGuide = SHJunction3DMath.projectPointOntoPolyline(
                    forkAnchor,
                    polyline: resampledGuide.points,
                    cumulativeLengths: guideCum
                ).arcMeters

                let guideOffsets: [Float] = guideCum.map { arcS in
                    guard Swift.abs(recLane.centerOffset) > 1e-3 else { return 0.0 }
                    if arcS <= sForkGuide {
                        return recLane.centerOffset
                    }
                    let convergeDist: Float = 22.0
                    let t = min(1.0, max(0.0, (arcS - sForkGuide) / convergeDist))
                    let smooth = t * t * (3.0 - 2.0 * t)
                    return recLane.centerOffset * (1.0 - smooth)
                }

                if let guideGeom = Self.makeRibbonGeometry(
                    points: resampledGuide.points,
                    zValues: resampledGuide.zValues,
                    zOffset: 0.22,
                    width: recLane.ribbonWidth,
                    uvRepeatMeters: 10.5,
                    lateralOffsets: guideOffsets
                ) {
                    guideGeom.materials = [guideMat]
                    let guideNode = SCNNode(geometry: guideGeom)
                    guideNode.renderingOrder = 3
                    roadRoot.addChildNode(guideNode)
                }

                // 4. Prominent 3D Overhead Gantry Signboard (~6m before primary fork, ~28m ahead of static camera)
                addOverheadGantrySignboard(
                    to: roadRoot,
                    payload: payload,
                    routePts: routePts,
                    routeZ: routeZ,
                    forkPoints: geometry.forkPoints,
                    roadWidth: activeRoadWidth,
                    isDark: isDark
                )
            }
        }

        private func addSafeBridgePiers(
            to root: SCNNode,
            points: [CGPoint],
            zValues: [Float],
            allProfiles: [SHJunction3DSegmentElevationProfile],
            pierMat: SCNMaterial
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
                let xy = CGPoint(x: CGFloat(sample.x), y: CGFloat(sample.y))
                if SHJunction3DMath.isBridgePierSafe(atXY: xy, deckZ: sample.z, allSegments: allProfiles) {
                    let pierH = max(2.0, sample.z - 0.50)
                    let cyl = SCNCylinder(radius: 0.65, height: CGFloat(pierH))
                    cyl.radialSegmentCount = 10
                    cyl.materials = [pierMat]
                    let pNode = SCNNode(geometry: cyl)
                    let scnPos = SHJunction3DMath.localToSceneKit(x: sample.x, y: sample.y, z: pierH * 0.5 - 0.25)
                    pNode.position = SCNVector3(scnPos.x, scnPos.y, scnPos.z)
                    root.addChildNode(pNode)

                    let cap = SCNBox(width: 2.6, height: 0.45, length: 1.5, chamferRadius: 0.08)
                    cap.materials = [pierMat]
                    let capNode = SCNNode(geometry: cap)
                    let capPos = SHJunction3DMath.localToSceneKit(x: sample.x, y: sample.y, z: sample.z - 0.65)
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
            isDark: Bool
        ) {
            let cum = SHJunction3DMath.cumulativeArcLengths(routePts)
            guard let totalLen = cum.last, totalLen >= 18.0 else { return }
            let forkAnchor = forkPoints.first ?? .zero
            let sFork = SHJunction3DMath.projectPointOntoPolyline(forkAnchor, polyline: routePts, cumulativeLengths: cum).arcMeters

            // Place gantry prominently at sFork - 6m (~28m directly ahead of static camera at sFork - 34m)
            let desiredS: Float
            if sFork >= 12.0 {
                desiredS = min(totalLen - 4.0, sFork - 6.0)
            } else {
                desiredS = min(totalLen - 4.0, max(8.0, sFork))
            }
            let sample = SHJunction3DMath.samplePolyline3D(
                points: routePts,
                zValues: routeZ,
                cumulativeLengths: cum,
                atArcMeters: desiredS
            )

            let boardW = CGFloat(min(max(roadWidth * 1.12, 8.2), 13.0))
            let boardH: CGFloat = 2.65
            let spanW = CGFloat(max(Float(boardW) + 1.6, roadWidth + 2.4))
            let clearanceY: Float = 5.4
            let beamY: Float = clearanceY + Float(boardH) * 0.5

            let gantryNode = SCNNode()
            let basePos = SHJunction3DMath.localToSceneKit(x: sample.x, y: sample.y, z: sample.z)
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
            frontMat.emission.contents = cachedSignboardImage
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
            panelNode.renderingOrder = 6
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

            let forkXY = geometry.forkPoints.first ?? .zero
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
                let steps = max(1, Int(ceil(segLen / maxStepMeters)))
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

        private static func makeRibbonGeometry(
            points: [CGPoint],
            zValues: [Float],
            zOffset: Float,
            width: Float,
            uvRepeatMeters: Float,
            lateralOffsets: [Float]? = nil
        ) -> SCNGeometry? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let cum = SHJunction3DMath.cumulativeArcLengths(points)
            let halfW = width * 0.5
            let useOffsets = (lateralOffsets?.count == n)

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

        private static func makeFlatShadowRibbonGeometry(
            points: [CGPoint],
            yHeight: Float,
            width: Float
        ) -> SCNGeometry? {
            let flatZ = Array(repeating: yHeight, count: points.count)
            return makeRibbonGeometry(points: points, zValues: flatZ, zOffset: 0.0, width: width, uvRepeatMeters: 20.0)
        }

        private static func makeDeckSideSkirtGeometry(
            points: [CGPoint],
            zValues: [Float],
            zOffset: Float,
            width: Float,
            thickness: Float
        ) -> SCNGeometry? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let halfW = width * 0.5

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
                let p0x = Float(points[i].x), p0y = Float(points[i].y), z0 = zValues[i] + zOffset
                let p1x = Float(points[i + 1].x), p1y = Float(points[i + 1].y), z1 = zValues[i + 1] + zOffset
                let r0 = normals2D[i], r1 = normals2D[i + 1]

                let l0Top = SHJunction3DMath.localToSceneKit(x: p0x - r0.rx * halfW, y: p0y - r0.ry * halfW, z: z0)
                let l0Bot = SHJunction3DMath.localToSceneKit(x: p0x - r0.rx * halfW, y: p0y - r0.ry * halfW, z: z0 - thickness)
                let l1Top = SHJunction3DMath.localToSceneKit(x: p1x - r1.rx * halfW, y: p1y - r1.ry * halfW, z: z1)
                let l1Bot = SHJunction3DMath.localToSceneKit(x: p1x - r1.rx * halfW, y: p1y - r1.ry * halfW, z: z1 - thickness)

                let r0Top = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * halfW, y: p0y + r0.ry * halfW, z: z0)
                let r0Bot = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * halfW, y: p0y + r0.ry * halfW, z: z0 - thickness)
                let r1Top = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * halfW, y: p1y + r1.ry * halfW, z: z1)
                let r1Bot = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * halfW, y: p1y + r1.ry * halfW, z: z1 - thickness)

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
            railWidth: Float
        ) -> SCNGeometry? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let halfW = roadWidth * 0.5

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
                let innerOff = sideSign * (halfW - railWidth)
                let outerOff = sideSign * halfW
                for i in 0..<(n - 1) {
                    let p0x = Float(points[i].x), p0y = Float(points[i].y), z0 = zValues[i] + zOffset
                    let p1x = Float(points[i + 1].x), p1y = Float(points[i + 1].y), z1 = zValues[i + 1] + zOffset
                    let r0 = normals2D[i], r1 = normals2D[i + 1]

                    let in0B = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * innerOff, y: p0y + r0.ry * innerOff, z: z0)
                    let in0T = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * innerOff, y: p0y + r0.ry * innerOff, z: z0 + railHeight)
                    let in1B = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * innerOff, y: p1y + r1.ry * innerOff, z: z1)
                    let in1T = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * innerOff, y: p1y + r1.ry * innerOff, z: z1 + railHeight)

                    let out0T = SHJunction3DMath.localToSceneKit(x: p0x + r0.rx * outerOff, y: p0y + r0.ry * outerOff, z: z0 + railHeight)
                    let out1T = SHJunction3DMath.localToSceneKit(x: p1x + r1.rx * outerOff, y: p1y + r1.ry * outerOff, z: z1 + railHeight)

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

            let vSrc = SCNGeometrySource(vertices: vertices)
            let nSrc = SCNGeometrySource(normals: normals)
            let elem = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            return SCNGeometry(sources: [vSrc, nSrc], elements: [elem])
        }

        // MARK: - Procedural Cached Textures

        private static func makeSkyGradientImage(isDark: Bool) -> UIImage {
            let size = CGSize(width: 4, height: 128)
            let renderer = UIGraphicsImageRenderer(size: size)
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
            let size = CGSize(width: 128, height: 256)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                let bg = isDark ? UIColor(shioriHex: "#41597A") : UIColor(shioriHex: "#92A8C4")
                cg.setFillColor(bg.cgColor)
                cg.fill(CGRect(origin: .zero, size: size))

                // Crisp white outer lane borders so competing branches clearly read as alternative roadways
                cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.72 : 0.85).cgColor)
                cg.fill(CGRect(x: 4, y: 0, width: 4.5, height: size.height))
                cg.fill(CGRect(x: size.width - 8.5, y: 0, width: 4.5, height: size.height))

                // Subtle center dashed divider
                cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.34 : 0.48).cgColor)
                cg.fill(CGRect(x: size.width * 0.5 - 1.5, y: 24, width: 3.0, height: 86))
                cg.fill(CGRect(x: size.width * 0.5 - 1.5, y: 152, width: 3.0, height: 86))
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
            let size = CGSize(width: 512, height: 512)
            let renderer = UIGraphicsImageRenderer(size: size)
            let accent = UIColor(shioriHex: routeAccentHex)

            return renderer.image { ctx in
                let cg = ctx.cgContext
                let bg = isDark ? UIColor(shioriHex: "#2B3D58") : UIColor(shioriHex: "#4E5F76")
                cg.setFillColor(bg.cgColor)
                cg.fill(CGRect(origin: .zero, size: size))

                let edgeInset: CGFloat = 18.0
                let innerW = size.width - edgeInset * 2.0
                let laneW = innerW / CGFloat(clampedLanes)

                // 1. Recommended-lane exclusive cyan-blue glowing floor band
                if recommendedLaneMask != 0 {
                    for laneIdx in 0..<clampedLanes {
                        let isRec = (Int(recommendedLaneMask) & (1 << laneIdx)) != 0
                        guard isRec else { continue }
                        let lx = edgeInset + CGFloat(laneIdx) * laneW
                        let bandRect = CGRect(x: lx + 3.0, y: 0, width: max(4.0, laneW - 6.0), height: size.height)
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

                // 2. Solid white outer road edge lines
                cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.90 : 0.94).cgColor)
                cg.fill(CGRect(x: 8, y: 0, width: 10, height: size.height))
                cg.fill(CGRect(x: size.width - 18, y: 0, width: 10, height: size.height))

                // 3. True N-lane white dashed dividers (N-1 dividers for N lanes)
                if clampedLanes > 1 {
                    cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.78 : 0.88).cgColor)
                    let divW: CGFloat = 6.5
                    let dashH: CGFloat = 152.0
                    for divIdx in 1..<clampedLanes {
                        let cx = edgeInset + CGFloat(divIdx) * laneW
                        cg.fill(CGRect(x: cx - divW * 0.5, y: 34.0, width: divW, height: dashH))
                        cg.fill(CGRect(x: cx - divW * 0.5, y: 290.0, width: divW, height: dashH))
                    }
                }

                // 4. Pavement lane arrow markings (bitmask matches SnetRoadGraph / SHLaneArrowSymbolView:
                //    0x02|0x40 = straight, 0x08 = right, 0x20 = left, 0x80 = U-turn).
                //    In SceneKit, UIImage y=height corresponds to +V (forward along the route).
                if !laneArrowMasks.isEmpty {
                    for laneIdx in 0..<clampedLanes {
                        let mask: UInt16 = laneIdx < laneArrowMasks.count ? laneArrowMasks[laneIdx] : 0
                        guard mask != 0 else { continue }
                        let isRec = recommendedLaneMask == 0 || ((Int(recommendedLaneMask) & (1 << laneIdx)) != 0)
                        let arrowColor: UIColor = isRec
                            ? UIColor.white.withAlphaComponent(0.96)
                            : UIColor.white.withAlphaComponent(isDark ? 0.42 : 0.50)
                        let cx = edgeInset + (CGFloat(laneIdx) + 0.5) * laneW
                        drawPavementLaneArrow(
                            in: cg,
                            mask: mask,
                            centerX: cx,
                            centerY: size.height * 0.50,
                            laneWidth: laneW,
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
            color: UIColor
        ) {
            let hasStraight = (mask & 0x02) != 0 || (mask & 0x40) != 0
            let hasRight = (mask & 0x08) != 0
            let hasLeft = (mask & 0x20) != 0
            let hasUTurn = (mask & 0x80) != 0

            let scaleX = min(laneWidth * 0.62, 108.0)
            let halfH: CGFloat = 108.0
            let strokeW = max(7.0, min(14.0, laneWidth * 0.115))
            let headLen = max(20.0, strokeW * 2.4)
            let headHalfW = max(14.0, strokeW * 1.55)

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
                let loopRadius = min(scaleX * 0.36, 30.0)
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

        private static func makeStaticGuidanceArrowTexture(accentHex: String) -> UIImage {
            let size = CGSize(width: 256, height: 256)
            let renderer = UIGraphicsImageRenderer(size: size)
            let accent = UIColor(shioriHex: accentHex)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                cg.clear(CGRect(origin: .zero, size: size))

                // Sleek high-contrast glowing corridor (avoids washed-out white fog)
                let gradColors = [
                    accent.withAlphaComponent(0.0).cgColor,
                    accent.withAlphaComponent(0.36).cgColor,
                    accent.withAlphaComponent(0.52).cgColor,
                    accent.withAlphaComponent(0.36).cgColor,
                    accent.withAlphaComponent(0.0).cgColor
                ] as CFArray
                let locs: [CGFloat] = [0.0, 0.16, 0.50, 0.84, 1.0]
                if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradColors, locations: locs) {
                    cg.drawLinearGradient(
                        grad,
                        start: CGPoint(x: 0, y: 0),
                        end: CGPoint(x: size.width, y: 0),
                        options: []
                    )
                }

                // Crisp accent side rails
                cg.setFillColor(accent.withAlphaComponent(0.76).cgColor)
                cg.fill(CGRect(x: size.width * 0.12, y: 0, width: 6.0, height: size.height))
                cg.fill(CGRect(x: size.width * 0.88 - 6.0, y: 0, width: 6.0, height: size.height))

                // Bold static forward arrow marker pointing toward +V (y = height)
                let arrowPath = UIBezierPath()
                arrowPath.move(to: CGPoint(x: 128, y: 204))
                arrowPath.addLine(to: CGPoint(x: 204, y: 112))
                arrowPath.addLine(to: CGPoint(x: 168, y: 112))
                arrowPath.addLine(to: CGPoint(x: 128, y: 158))
                arrowPath.addLine(to: CGPoint(x: 88, y: 112))
                arrowPath.addLine(to: CGPoint(x: 52, y: 112))
                arrowPath.close()

                // Subtle dark outline so white chevron pops crisply against both light and dark scenes
                cg.setStrokeColor(UIColor(shioriHex: "#09182E").withAlphaComponent(0.60).cgColor)
                cg.setLineWidth(8.0)
                cg.setLineJoin(.round)
                cg.addPath(arrowPath.cgPath)
                cg.strokePath()

                cg.setFillColor(UIColor.white.withAlphaComponent(0.96).cgColor)
                cg.addPath(arrowPath.cgPath)
                cg.fillPath()
            }
        }

        private static func makeGantrySignboardTexture(payload: SHJunctionFallbackPayload) -> UIImage {
            let size = CGSize(width: 768, height: 224)
            let renderer = UIGraphicsImageRenderer(size: size)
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
                let insetRect = rect.insetBy(dx: 10, dy: 10)
                let borderPath = UIBezierPath(roundedRect: insetRect, cornerRadius: 20)
                cg.setStrokeColor(UIColor.white.cgColor)
                cg.setLineWidth(7.5)
                cg.addPath(borderPath.cgPath)
                cg.strokePath()

                // Maneuver direction arrow icon on left
                let symConfig = UIImage.SymbolConfiguration(pointSize: 78, weight: .heavy)
                if let sym = UIImage(systemName: payload.maneuver.sfSymbolName, withConfiguration: symConfig)?
                    .withTintColor(.white, renderingMode: .alwaysOriginal) {
                    let symSize = sym.size
                    let maxDim: CGFloat = 112
                    let scale = min(1.0, maxDim / max(1, max(symSize.width, symSize.height)))
                    let drawW = symSize.width * scale
                    let drawH = symSize.height * scale
                    let iconRect = CGRect(
                        x: 34 + (maxDim - drawW) * 0.5,
                        y: (size.height - drawH) * 0.5,
                        width: drawW,
                        height: drawH
                    )
                    sym.draw(in: iconRect)
                }

                // Sharp, enlarged destination / road text
                let para = NSMutableParagraphStyle()
                para.alignment = .left
                para.lineBreakMode = .byTruncatingTail
                let fontSize: CGFloat = titleText.count > 12 ? 50 : (titleText.count > 8 ? 58 : (titleText.count > 5 ? 66 : 74))
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: fontSize, weight: .heavy),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: para
                ]
                let textH = fontSize * 1.32
                let textRect = CGRect(x: 162, y: (size.height - textH) * 0.5, width: size.width - 190, height: textH)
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
