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
    public static let defaultCameraFovDegrees: CGFloat = 56.0
    public static let defaultCameraZNear: Double = 0.8
    public static let defaultCameraZFar: Double = 260.0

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

    /// Computes first-person camera eye & look-at pose with overhead viaduct anti-clipping clearance clamp.
    public static func computeFirstPersonCameraPose(
        activeRoutePoints: [CGPoint],
        activeRouteZ: [Float],
        forkPoints: [CGPoint],
        userLocalPoint: CGPoint?,
        overheadCandidates: [SHJunction3DSegmentElevationProfile]
    ) -> SHJunction3DCameraPose {
        guard activeRoutePoints.count >= 2 else {
            let eye = localToSceneKit(x: 0, y: -14, z: 3.2)
            let look = localToSceneKit(x: 0, y: 24, z: 1.6)
            return SHJunction3DCameraPose(
                eyeX: 0, eyeY: -14, eyeZ: 3.2,
                lookAtX: 0, lookAtY: 24, lookAtZ: 1.6,
                sceneEyeX: eye.x, sceneEyeY: eye.y, sceneEyeZ: eye.z,
                sceneLookAtX: look.x, sceneLookAtY: look.y, sceneLookAtZ: look.z,
                userProgressMeters: 0,
                userX: 0, userY: -8, userZ: 0,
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

        let minUserS = max(0.0, sFork - 95.0)
        let maxUserS = min(totalLen, sFork + 15.0)
        let rawUserS: Float
        if let uPt = userLocalPoint {
            rawUserS = projectPointOntoPolyline(uPt, polyline: activeRoutePoints, cumulativeLengths: cumLen).arcMeters
        } else {
            rawUserS = max(0.0, sFork - 34.0)
        }
        let sUser = min(max(rawUserS, min(minUserS, maxUserS)), max(minUserS, maxUserS))

        let sCam = max(0.0, sUser - 6.0)
        let sLook = min(totalLen, sUser + 38.0)

        let camSample = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: sCam)
        let userSample = samplePolyline3D(points: activeRoutePoints, zValues: safeRouteZ, cumulativeLengths: cumLen, atArcMeters: sUser)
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
        var eyeZ = deckZ + 3.2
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

        let lookZ = lookSample.z + 1.6
        let sceneEye = localToSceneKit(x: camSample.x, y: camSample.y, z: eyeZ)
        let sceneLook = localToSceneKit(x: lookSample.x, y: lookSample.y, z: lookZ)
        let headingRad = atan2(userSample.tx, userSample.ty)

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
            userProgressMeters: sUser,
            userX: userSample.x,
            userY: userSample.y,
            userZ: userSample.z,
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
    /// - Renders surrounding context buildings semi-transparently (`0.42` dark / `0.36` light)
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

        return .visible(alpha: isDark ? 0.42 : 0.36)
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

// MARK: - SceneKit UIViewRepresentable & Metal-Safe Coordinator

#if canImport(SceneKit) && canImport(UIKit)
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
        let scnView = SCNView(frame: .zero)
        scnView.backgroundColor = isDark
            ? UIColor(shioriHex: "#091322")
            : UIColor(shioriHex: "#CFE3F7")
        scnView.preferredFramesPerSecond = 30
        scnView.antialiasingMode = .multisampling2X
        scnView.allowsCameraControl = false
        scnView.autoenablesDefaultLighting = false
        scnView.rendersContinuously = false
        scnView.isUserInteractionEnabled = false

        context.coordinator.attach(scnView: scnView)
        context.coordinator.sync(
            on: scnView,
            payload: payload,
            geometry: geometry,
            buildings: buildings,
            isDark: isDark,
            routeGlowHex: routeGlowHex,
            userCoordinate: userCoordinate,
            userHeadingDegrees: userHeadingDegrees
        )
        return scnView
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.sync(
            on: uiView,
            payload: payload,
            geometry: geometry,
            buildings: buildings,
            isDark: isDark,
            routeGlowHex: routeGlowHex,
            userCoordinate: userCoordinate,
            userHeadingDegrees: userHeadingDegrees
        )
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) {
        coordinator.teardown(scnView: uiView)
    }

    @MainActor
    final class Coordinator: NSObject {
        private weak var scnViewRef: SCNView?
        private var scene: SCNScene?
        private var roadRootNode: SCNNode?
        private var buildingsRootNode: SCNNode?
        private var cameraNode: SCNNode?
        private var egoMarkerNode: SCNNode?
        private var groundNode: SCNNode?
        private var ambientLightNode: SCNNode?
        private var directionalLightNode: SCNNode?

        private var lastJunctionKey: String?
        private var lastIsDark: Bool?
        private var lastRouteGlowHex: String?
        private var lastBuildings: [SHJunctionLocalBuilding] = []
        private var hasAppliedInitialCamera: Bool = false
        private var isPausedForLifecycle: Bool = false

        private var cachedSignboardImage: UIImage?
        private var cachedSignboardKey: String?
        private var cachedAsphaltImage: UIImage?
        private var cachedAsphaltDark: Bool?
        private var cachedChevronImage: UIImage?
        private var cachedChevronHex: String?
        private var cachedSkyImage: UIImage?
        private var cachedSkyDark: Bool?

        private var lifecycleObservers: [NSObjectProtocol] = []

        func attach(scnView: SCNView) {
            scnViewRef = scnView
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

            let ego = Self.buildEgoVehicleMarkerNode()
            newScene.rootNode.addChildNode(ego)
            egoMarkerNode = ego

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

            let plane = SCNPlane(width: 420, height: 420)
            let gNode = SCNNode(geometry: plane)
            gNode.name = "ShioriGroundPlane"
            gNode.eulerAngles.x = -.pi * 0.5
            gNode.position = SCNVector3(0, -0.25, 0)
            gNode.renderingOrder = -10
            newScene.rootNode.addChildNode(gNode)
            groundNode = gNode

            scnView.scene = newScene
            scnView.pointOfView = camNode

            installLifecycleObservers()
            if UIApplication.shared.applicationState == .active {
                isPausedForLifecycle = false
                newScene.isPaused = false
                scnView.isPlaying = true
            } else {
                isPausedForLifecycle = true
                newScene.isPaused = true
                scnView.isPlaying = false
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
            scene?.isPaused = false
            scnViewRef?.isPlaying = true
        }

        func teardown(scnView: SCNView) {
            removeLifecycleObservers()
            isPausedForLifecycle = true
            scnView.isPlaying = false
            scnView.delegate = nil
            if let root = scene?.rootNode {
                Self.purgeSubtree(root)
            }
            scene?.isPaused = true
            scene?.background.contents = nil
            scnView.scene = nil
            scene = nil
            roadRootNode = nil
            buildingsRootNode = nil
            cameraNode = nil
            egoMarkerNode = nil
            groundNode = nil
            ambientLightNode = nil
            directionalLightNode = nil
            scnViewRef = nil
            cachedSignboardImage = nil
            cachedSignboardKey = nil
            cachedAsphaltImage = nil
            cachedAsphaltDark = nil
            cachedChevronImage = nil
            cachedChevronHex = nil
            cachedSkyImage = nil
            cachedSkyDark = nil
            lastBuildings = []
            lastJunctionKey = nil
        }

        func sync(
            on scnView: SCNView,
            payload: SHJunctionFallbackPayload,
            geometry: SHJunctionLocalGeometry,
            buildings: [SHJunctionLocalBuilding],
            isDark: Bool,
            routeGlowHex: String,
            userCoordinate: CLLocationCoordinate2D?,
            userHeadingDegrees: Double
        ) {
            // Strict P0 Metal safety: never mutate or animate while app is backgrounded/inactive
            guard UIApplication.shared.applicationState == .active, !isPausedForLifecycle else {
                scnView.isPlaying = false
                scene?.isPaused = true
                return
            }
            guard let scene else { return }

            let needsAtmosphereRebuild = (lastIsDark != isDark)
            let needsRoadRebuild = (lastJunctionKey != payload.junctionKey)
                || (lastIsDark != isDark)
                || (lastRouteGlowHex != routeGlowHex)
            let needsBuildingsRebuild = needsRoadRebuild || (lastBuildings != buildings)

            let userLocal: CGPoint? = {
                guard let coord = userCoordinate,
                      CLLocationCoordinate2DIsValid(coord),
                      (Swift.abs(geometry.centerLatitude) > 0.1 || Swift.abs(geometry.centerLongitude) > 0.1) else {
                    return nil
                }
                return SHJunction3DMath.projectToLocalMeters(
                    coordinate: coord,
                    centerLat: geometry.centerLatitude,
                    centerLon: geometry.centerLongitude,
                    approachHeadingDeg: geometry.approachHeadingDegrees
                )
            }()

            let pose = SHJunction3DMath.computeFirstPersonCameraPose(
                geometry: geometry,
                userLocalPoint: userLocal
            )

            if needsAtmosphereRebuild {
                configureAtmosphere(on: scene, scnView: scnView, isDark: isDark)
            }

            if needsRoadRebuild {
                lastJunctionKey = payload.junctionKey
                lastIsDark = isDark
                lastRouteGlowHex = routeGlowHex
                hasAppliedInitialCamera = false
                rebuildRoadScene(
                    payload: payload,
                    geometry: geometry,
                    isDark: isDark,
                    routeGlowHex: routeGlowHex
                )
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

            // High-frequency GPS tick path: ONLY updates camera & ego marker transforms (0 mesh allocation!)
            applyCameraAndEgoTransform(pose: pose, userHeadingDegrees: userHeadingDegrees, geometry: geometry)
            if !scnView.isPlaying {
                scene.isPaused = false
                scnView.isPlaying = true
            }
        }

        // MARK: - Atmosphere & Fog

        private func configureAtmosphere(on scene: SCNScene, scnView: SCNView, isDark: Bool) {
            let fogColor = isDark ? UIColor(shioriHex: "#0C182C") : UIColor(shioriHex: "#C7DFF6")
            scnView.backgroundColor = fogColor
            scene.fogColor = fogColor
            scene.fogStartDistance = 75.0
            scene.fogEndDistance = 155.0
            scene.fogDensityExponent = 1.35

            if cachedSkyDark != isDark || cachedSkyImage == nil {
                cachedSkyDark = isDark
                cachedSkyImage = Self.makeSkyGradientImage(isDark: isDark)
            }
            scene.background.contents = cachedSkyImage

            if let amb = ambientLightNode?.light {
                amb.color = isDark ? UIColor(shioriHex: "#7A95BD") : UIColor(shioriHex: "#E8EFF8")
                amb.intensity = isDark ? 620 : 900
            }
            if let dir = directionalLightNode?.light {
                dir.color = isDark ? UIColor(shioriHex: "#B8D0F5") : UIColor(shioriHex: "#FFFDF7")
                dir.intensity = isDark ? 680 : 920
            }
            if let gMat = groundNode?.geometry?.firstMaterial {
                gMat.diffuse.contents = isDark ? UIColor(shioriHex: "#0B1526") : UIColor(shioriHex: "#D5E1EC")
                gMat.lightingModel = .constant
                gMat.writesToDepthBuffer = true
            }
        }

        // MARK: - Road Network, Piers & Gantry Rebuild (Only on Junction / Theme Change)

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
            contextMat.diffuse.contents = isDark ? UIColor(shioriHex: "#1F2E46") : UIColor(shioriHex: "#B5C3D4")
            contextMat.lightingModel = .lambert
            contextMat.isDoubleSided = false

            let competingMat = SCNMaterial()
            competingMat.diffuse.contents = isDark ? UIColor(shioriHex: "#2E4363") : UIColor(shioriHex: "#8EA4C0")
            competingMat.lightingModel = .lambert
            competingMat.isDoubleSided = false

            let girderMat = SCNMaterial()
            girderMat.diffuse.contents = isDark ? UIColor(shioriHex: "#243145") : UIColor(shioriHex: "#9AA7B6")
            girderMat.lightingModel = .lambert

            let guardrailMat = SCNMaterial()
            guardrailMat.diffuse.contents = isDark ? UIColor(shioriHex: "#556A87") : UIColor(shioriHex: "#D4DDE8")
            guardrailMat.lightingModel = .lambert

            let shadowMat = SCNMaterial()
            shadowMat.diffuse.contents = UIColor.black.withAlphaComponent(isDark ? 0.42 : 0.20)
            shadowMat.lightingModel = .constant
            shadowMat.writesToDepthBuffer = false

            let pierMat = SCNMaterial()
            pierMat.diffuse.contents = isDark ? UIColor(shioriHex: "#314159") : UIColor(shioriHex: "#A6B2C0")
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

            // 2. Seamless Active Route Pavement (`localZ + 0.12m`), elevated slab (`-0.65m`), guardrails (`+0.70m`)
            if geometry.activeRoutePoints.count >= 2 {
                let routePts = geometry.activeRoutePoints
                let routeZ = SHJunction3DMath.resolvedActiveRouteZ(for: geometry)
                let routeElevated = activeHasElevated || (routeZ.max() ?? 0.0) >= 2.6

                if cachedAsphaltDark != isDark || cachedAsphaltImage == nil {
                    cachedAsphaltDark = isDark
                    cachedAsphaltImage = Self.makeAsphaltLaneTexture(isDark: isDark)
                }
                let asphaltMat = SCNMaterial()
                asphaltMat.diffuse.contents = cachedAsphaltImage
                asphaltMat.diffuse.wrapS = .clamp
                asphaltMat.diffuse.wrapT = .repeat
                asphaltMat.lightingModel = .lambert
                asphaltMat.isDoubleSided = false

                if let activeDeck = Self.makeRibbonGeometry(
                    points: routePts,
                    zValues: routeZ,
                    zOffset: 0.12,
                    width: activeRoadWidth,
                    uvRepeatMeters: 14.0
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

                // 3. Glowing Guidance Strip + GPU UV-Scrolled Flowing Chevrons (`localZ + 0.22m`, 55% road width)
                if cachedChevronHex != routeGlowHex || cachedChevronImage == nil {
                    cachedChevronHex = routeGlowHex
                    cachedChevronImage = Self.makeFlowingChevronTexture(accentHex: routeGlowHex)
                }
                let guideMat = SCNMaterial()
                guideMat.diffuse.contents = cachedChevronImage
                guideMat.diffuse.wrapS = .clamp
                guideMat.diffuse.wrapT = .repeat
                guideMat.emission.contents = cachedChevronImage
                guideMat.emission.wrapS = .clamp
                guideMat.emission.wrapT = .repeat
                guideMat.lightingModel = .constant
                guideMat.writesToDepthBuffer = false
                guideMat.isDoubleSided = false

                // Pure GPU UV-scroll animation (zero CPU bitmap redraws; pauses automatically with scene!)
                let scrollAnim = CABasicAnimation(keyPath: "contentsTransform")
                scrollAnim.fromValue = NSValue(scnMatrix4: SCNMatrix4Identity)
                scrollAnim.toValue = NSValue(scnMatrix4: SCNMatrix4MakeTranslation(0, -1, 0))
                scrollAnim.duration = 0.85
                scrollAnim.repeatCount = .infinity
                guideMat.diffuse.addAnimation(scrollAnim, forKey: "shioriChevronScroll")
                guideMat.emission.addAnimation(scrollAnim, forKey: "shioriChevronScroll")

                if let guideGeom = Self.makeRibbonGeometry(
                    points: routePts,
                    zValues: routeZ,
                    zOffset: 0.22,
                    width: activeRoadWidth * 0.55,
                    uvRepeatMeters: 9.5
                ) {
                    guideGeom.materials = [guideMat]
                    let guideNode = SCNNode(geometry: guideGeom)
                    guideNode.renderingOrder = 3
                    roadRoot.addChildNode(guideNode)
                }

                // 4. 3D Overhead Gantry Signboard (18 - 28m before primary fork, +5.4m vertical clearance)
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

            // Place 18-28m ahead of the primary fork (default 22m before fork; safely clamped within route)
            let desiredS: Float
            if sFork >= 28.0 {
                desiredS = sFork - 22.0
            } else if sFork >= 18.0 {
                desiredS = max(8.0, sFork - 18.0)
            } else {
                desiredS = min(totalLen - 6.0, max(12.0, sFork + 10.0))
            }
            let sample = SHJunction3DMath.samplePolyline3D(
                points: routePts,
                zValues: routeZ,
                cumulativeLengths: cum,
                atArcMeters: desiredS
            )

            let boardW = CGFloat(min(max(roadWidth * 0.94, 6.8), 10.6))
            let boardH: CGFloat = 2.15
            let spanW = CGFloat(roadWidth + 2.2)
            let clearanceY: Float = 5.4 // Clear above camera eye (+3.2m)
            let beamY: Float = clearanceY + Float(boardH) * 0.5

            let gantryNode = SCNNode()
            let basePos = SHJunction3DMath.localToSceneKit(x: sample.x, y: sample.y, z: sample.z)
            gantryNode.position = SCNVector3(basePos.x, basePos.y, basePos.z)
            // Face approaching driver cleanly: local +Z aligns with (-tx, 0, +ty)
            gantryNode.eulerAngles = SCNVector3(0, atan2(-sample.tx, sample.ty), 0)

            let steelMat = SCNMaterial()
            steelMat.diffuse.contents = isDark ? UIColor(shioriHex: "#5C6E85") : UIColor(shioriHex: "#8C9AA8")
            steelMat.lightingModel = .lambert

            let pillarH = CGFloat(beamY + 0.8)
            for sideSign: Float in [-1.0, 1.0] {
                let pillar = SCNCylinder(radius: 0.20, height: pillarH)
                pillar.radialSegmentCount = 8
                pillar.materials = [steelMat]
                let pNode = SCNNode(geometry: pillar)
                pNode.position = SCNVector3(sideSign * Float(spanW) * 0.5, Float(pillarH) * 0.5 - 0.5, 0)
                gantryNode.addChildNode(pNode)
            }

            let crossBeam = SCNBox(width: spanW + 0.4, height: 0.28, length: 0.28, chamferRadius: 0.04)
            crossBeam.materials = [steelMat]
            let beamNode = SCNNode(geometry: crossBeam)
            beamNode.position = SCNVector3(0, beamY, -0.14)
            gantryNode.addChildNode(beamNode)

            let signKey = "\(payload.junctionKey)_\(payload.signpostBoardStyle)_\(payload.signpostText ?? payload.roadName)"
            if cachedSignboardKey != signKey || cachedSignboardImage == nil {
                cachedSignboardKey = signKey
                cachedSignboardImage = Self.makeGantrySignboardTexture(payload: payload)
            }

            let frontMat = SCNMaterial()
            frontMat.diffuse.contents = cachedSignboardImage
            frontMat.emission.contents = cachedSignboardImage
            frontMat.emission.intensity = isDark ? 0.55 : 0.25
            frontMat.lightingModel = .constant

            let backMat = SCNMaterial()
            backMat.diffuse.contents = isDark ? UIColor(shioriHex: "#2C394B") : UIColor(shioriHex: "#6D7B8A")
            backMat.lightingModel = .lambert

            let panel = SCNBox(width: boardW, height: boardH, length: 0.16, chamferRadius: 0.08)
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

            let wallColor = isDark ? UIColor(shioriHex: "#263B59") : UIColor(shioriHex: "#AEBFD4")
            let roofColor = isDark ? UIColor(shioriHex: "#39567E") : UIColor(shioriHex: "#D2DFEE")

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

        // MARK: - High-Frequency Camera & Ego Marker Update (Zero Mesh Allocation)

        private func applyCameraAndEgoTransform(
            pose: SHJunction3DCameraPose,
            userHeadingDegrees: Double,
            geometry: SHJunctionLocalGeometry
        ) {
            guard let camNode = cameraNode, let egoNode = egoMarkerNode else { return }
            let targetEye = SCNVector3(pose.sceneEyeX, pose.sceneEyeY, pose.sceneEyeZ)
            let targetLook = SCNVector3(pose.sceneLookAtX, pose.sceneLookAtY, pose.sceneLookAtZ)
            let egoScn = SHJunction3DMath.localToSceneKit(x: pose.userX, y: pose.userY, z: pose.userZ + 0.34)
            let relYaw: Float = {
                if userHeadingDegrees.isFinite {
                    let delta = (userHeadingDegrees - geometry.approachHeadingDegrees) * .pi / 180.0
                    let routeYaw = -pose.userHeadingRad
                    let gpsYaw = -Float(delta)
                    // Blend gently toward route tangent so noisy low-speed compass doesn't jitter
                    var diff = gpsYaw - routeYaw
                    while diff > .pi { diff -= 2 * .pi }
                    while diff < -.pi { diff += 2 * .pi }
                    return Swift.abs(diff) < 0.45 ? (routeYaw + diff * 0.35) : routeYaw
                }
                return -pose.userHeadingRad
            }()

            SCNTransaction.begin()
            if hasAppliedInitialCamera {
                SCNTransaction.animationDuration = 0.24
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeOut)
            } else {
                SCNTransaction.animationDuration = 0.0
                hasAppliedInitialCamera = true
            }
            camNode.position = targetEye
            camNode.look(at: targetLook, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            egoNode.position = SCNVector3(egoScn.x, egoScn.y, egoScn.z)
            egoNode.eulerAngles = SCNVector3(0, relYaw, 0)
            SCNTransaction.commit()
        }

        // MARK: - Geometry Builders (Verified CCW +Y Outward Winding)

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
            uvRepeatMeters: Float
        ) -> SCNGeometry? {
            let n = points.count
            guard n >= 2, zValues.count == n else { return nil }
            let normals2D = computeMiteredNormals(points)
            let cum = SHJunction3DMath.cumulativeArcLengths(points)
            let halfW = width * 0.5

            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var texCoords: [CGPoint] = []
            var indices: [UInt32] = []
            vertices.reserveCapacity(n * 2)
            normals.reserveCapacity(n * 2)
            texCoords.reserveCapacity(n * 2)
            indices.reserveCapacity((n - 1) * 6)

            for i in 0..<n {
                let px = Float(points[i].x)
                let py = Float(points[i].y)
                let pz = zValues[i] + zOffset
                let r = normals2D[i]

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

        private static func buildEgoVehicleMarkerNode() -> SCNNode {
            let root = SCNNode()
            root.name = "ShioriEgoMarker"

            let path = UIBezierPath()
            path.move(to: CGPoint(x: 0.0, y: 1.45))
            path.addLine(to: CGPoint(x: -1.05, y: -1.05))
            path.addLine(to: CGPoint(x: 0.0, y: -0.52))
            path.addLine(to: CGPoint(x: 1.05, y: -1.05))
            path.close()

            let shape = SCNShape(path: path, extrusionDepth: 0.24)
            let mat = SCNMaterial()
            mat.diffuse.contents = UIColor(shioriHex: "#FFFFFF")
            mat.emission.contents = UIColor(shioriHex: "#38DFFF")
            mat.emission.intensity = 0.55
            mat.lightingModel = .constant
            shape.materials = [mat]

            let arrow = SCNNode(geometry: shape)
            arrow.eulerAngles.x = -.pi * 0.5
            arrow.renderingOrder = 8
            root.addChildNode(arrow)
            return root
        }

        // MARK: - Procedural Cached Textures

        private static func makeSkyGradientImage(isDark: Bool) -> UIImage {
            let size = CGSize(width: 4, height: 128)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { ctx in
                let colors: [CGColor] = isDark
                    ? [UIColor(shioriHex: "#050B16").cgColor, UIColor(shioriHex: "#0D1C34").cgColor, UIColor(shioriHex: "#152B49").cgColor]
                    : [UIColor(shioriHex: "#5B9CE6").cgColor, UIColor(shioriHex: "#9DC8F5").cgColor, UIColor(shioriHex: "#D3E6FA").cgColor]
                let locations: [CGFloat] = [0.0, 0.55, 1.0]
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

        private static func makeAsphaltLaneTexture(isDark: Bool) -> UIImage {
            let size = CGSize(width: 128, height: 256)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                let bg = isDark ? UIColor(shioriHex: "#27374F") : UIColor(shioriHex: "#4D5D73")
                cg.setFillColor(bg.cgColor)
                cg.fill(CGRect(origin: .zero, size: size))

                // Crisp solid white edge lines
                cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.78 : 0.88).cgColor)
                cg.fill(CGRect(x: 4, y: 0, width: 4, height: size.height))
                cg.fill(CGRect(x: size.width - 8, y: 0, width: 4, height: size.height))

                // Dashed white lane dividers
                cg.setFillColor(UIColor.white.withAlphaComponent(isDark ? 0.58 : 0.72).cgColor)
                let dashH: CGFloat = 96
                let dashY: CGFloat = 28
                cg.fill(CGRect(x: size.width * 0.34 - 1.5, y: dashY, width: 3, height: dashH))
                cg.fill(CGRect(x: size.width * 0.66 - 1.5, y: dashY, width: 3, height: dashH))
            }
        }

        private static func makeFlowingChevronTexture(accentHex: String) -> UIImage {
            let size = CGSize(width: 128, height: 256)
            let renderer = UIGraphicsImageRenderer(size: size)
            let accent = UIColor(shioriHex: accentHex)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                cg.clear(CGRect(origin: .zero, size: size))

                // Soft glowing corridor ribbon
                let gradColors = [
                    accent.withAlphaComponent(0.0).cgColor,
                    accent.withAlphaComponent(0.55).cgColor,
                    accent.withAlphaComponent(0.72).cgColor,
                    accent.withAlphaComponent(0.55).cgColor,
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

                // Bright white forward chevron pointing toward increasing V (bottom -> top in UIKit coords -> wait:
                // SceneKit flips UIImage V so y=0 at top maps to v=0 or v=1; let's orient tip toward +V!)
                // In SceneKit, UIImage top (y=0) maps to v=0 and bottom (y=height) maps to v=1.
                // Since our mesh V increases forward along the route, tip pointing toward y=height points FORWARD!
                cg.setStrokeColor(UIColor.white.withAlphaComponent(0.95).cgColor)
                cg.setLineWidth(14.0)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.beginPath()
                cg.move(to: CGPoint(x: 24, y: 92))
                cg.addLine(to: CGPoint(x: 64, y: 164))
                cg.addLine(to: CGPoint(x: 104, y: 92))
                cg.strokePath()
            }
        }

        private static func makeGantrySignboardTexture(payload: SHJunctionFallbackPayload) -> UIImage {
            let size = CGSize(width: 512, height: 160)
            let renderer = UIGraphicsImageRenderer(size: size)
            let bgColor: UIColor = {
                switch payload.signpostBoardStyle {
                case 1: return UIColor(shioriHex: "#0D7A47") // Taiwan Freeway Green
                case 2: return UIColor(shioriHex: "#1554A8") // Taiwan Expressway Blue
                default: return UIColor(shioriHex: "#1B3A63") // General arterial deep slate-blue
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
                let insetRect = rect.insetBy(dx: 8, dy: 8)
                let borderPath = UIBezierPath(roundedRect: insetRect, cornerRadius: 16)
                cg.setStrokeColor(UIColor.white.cgColor)
                cg.setLineWidth(5.5)
                cg.addPath(borderPath.cgPath)
                cg.strokePath()

                // Maneuver direction arrow icon on left
                let symConfig = UIImage.SymbolConfiguration(pointSize: 56, weight: .heavy)
                if let sym = UIImage(systemName: payload.maneuver.sfSymbolName, withConfiguration: symConfig)?
                    .withTintColor(.white, renderingMode: .alwaysOriginal) {
                    let symSize = sym.size
                    let maxDim: CGFloat = 76
                    let scale = min(1.0, maxDim / max(1, max(symSize.width, symSize.height)))
                    let drawW = symSize.width * scale
                    let drawH = symSize.height * scale
                    let iconRect = CGRect(
                        x: 28 + (maxDim - drawW) * 0.5,
                        y: (size.height - drawH) * 0.5,
                        width: drawW,
                        height: drawH
                    )
                    sym.draw(in: iconRect)
                }

                // High-contrast destination / road text
                let para = NSMutableParagraphStyle()
                para.alignment = .left
                para.lineBreakMode = .byTruncatingTail
                let fontSize: CGFloat = titleText.count > 10 ? 38 : (titleText.count > 7 ? 44 : 52)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: fontSize, weight: .heavy),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: para
                ]
                let textRect = CGRect(x: 118, y: (size.height - fontSize * 1.25) * 0.5, width: size.width - 138, height: fontSize * 1.35)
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
