import Foundation
import CoreLocation
import ShioriMapCoreSwift

/// Controls which classes of junctions automatically trigger the independent junction real-view track.
public enum SHJunctionTriggerScope: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Freeways, expressways, ramps, roundabouts, official junction views & complex multi-lane surface splits.
    case highwaysAndComplex = "highways_and_complex"
    /// Includes all major urban turns (left / right / U-turn / two-stage) in addition to highways & complex splits.
    case allMajorJunctions = "all_major_junctions"

    public var id: String { rawValue }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.highwaysAndComplex, .traditionalChinese): return "高快速與複雜分叉（推薦）"
        case (.highwaysAndComplex, .english):            return "Highways & Complex Forks"
        case (.highwaysAndComplex, .japanese):           return "高速・複雑な分岐（推奨）"
        case (.allMajorJunctions, .traditionalChinese):  return "全部重要路口（含市區轉彎）"
        case (.allMajorJunctions, .english):             return "All Major Junctions"
        case (.allMajorJunctions, .japanese):            return "すべての主要交差点"
        }
    }
}

/// Speed-adaptive lead-time multiplier for the independent junction real-view track.
public enum SHJunctionTriggerTiming: String, CaseIterable, Codable, Sendable, Identifiable {
    case standard = "standard"
    case early = "early"
    case compact = "compact"

    public var id: String { rawValue }

    public var leadMultiplier: Double {
        switch self {
        case .standard: return 1.0
        case .early:    return 1.30
        case .compact:  return 0.72
        }
    }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.standard, .traditionalChinese): return "標準（隨車速動態調整）"
        case (.standard, .english):            return "Standard (Speed-Adaptive)"
        case (.standard, .japanese):           return "標準（速度連動）"
        case (.early, .traditionalChinese):    return "提早預警（+30% 距離）"
        case (.early, .english):               return "Early (+30% Distance)"
        case (.early, .japanese):              return "早め（+30% 距離）"
        case (.compact, .traditionalChinese):  return "精簡（靠近才顯示）"
        case (.compact, .english):             return "Compact (Closer Only)"
        case (.compact, .japanese):            return "直前のみ表示"
        }
    }
}

/// Output snapshot produced by `SHJunctionViewCoordinator` on each GPS tick.
public struct SHJunctionViewDecision: Sendable, Equatable {
    public let key: String
    public let event: SHRouteJunctionEvent
    public let distanceToAnchorMeters: Double
    public let explicitAssetKey: String?
    public let queryRadiusMeters: Double
}

/// Independent, TBT-decoupled Junction Real-View Trigger Coordinator.
/// Driven strictly by monotonic route mileage (`traveledMeters`) and vehicle speed (`speedMps`),
/// with speed-adaptive time-to-junction lead windows, anti-flicker hysteresis, and seamless compound handoff.
public struct SHJunctionViewCoordinator: Sendable {
    public private(set) var activeKey: String? = nil
    public private(set) var activeEventID: UInt32? = nil
    public private(set) var dismissedKeys: Set<String> = []
    public private(set) var retiredEventIDs: Set<UInt32> = []

    /// Anti-flicker hysteresis margin (meters) applied once an event is already active.
    public static let hysteresisMeters: Double = 18.0
    /// Distance past `anchorRouteMeters` after which an upcoming next event may seamlessly take over.
    public static let handoffPastAnchorMeters: Double = 12.0
    /// Distance past `exitRouteMeters` at which an active event cleanly retires.
    public static let exitRetireMeters: Double = 16.0

    public init() {}

    public mutating func reset() {
        activeKey = nil
        activeEventID = nil
        dismissedKeys.removeAll()
        retiredEventIDs.removeAll()
    }

    public mutating func dismissActive() {
        if let key = activeKey {
            dismissedKeys.insert(key)
        }
        if let eid = activeEventID {
            retiredEventIDs.insert(eid)
        }
        activeKey = nil
        activeEventID = nil
    }

    /// Computes dynamic speed-adaptive trigger distance (meters) before `event.anchorRouteMeters`.
    public static func leadDistanceMeters(
        for event: SHRouteJunctionEvent,
        speedMps: Double,
        timing: SHJunctionTriggerTiming
    ) -> Double {
        let safeSpeed = speedMps.isFinite ? max(0.0, min(speedMps, 45.0)) : 0.0
        let baseRaw: Double
        let minDist: Double
        let maxDist: Double
        switch event.kind {
        case .freewayExitOrSplit:
            // 17s lookahead: ~470m at 100 km/h, clamps gracefully to 300m in congestion and 550m at high speed.
            baseRaw = safeSpeed * 17.0
            minDist = 300.0
            maxDist = 550.0
        case .complexRampOrMerge:
            // 13s lookahead for viaduct/ramp splits & merge cut-ins.
            baseRaw = safeSpeed * 13.0
            minDist = 180.0
            maxDist = 320.0
        case .roundabout:
            baseRaw = safeSpeed * 11.0
            minDist = 130.0
            maxDist = 230.0
        case .complexSurface:
            baseRaw = safeSpeed * 11.0
            minDist = 115.0
            maxDist = 220.0
        }
        let clamped = min(maxDist, max(minDist, baseRaw))
        return max(80.0, clamped * timing.leadMultiplier)
    }

    /// Returns whether an event qualifies under the user's selected trigger scope.
    public static func isEligible(
        _ event: SHRouteJunctionEvent,
        scope: SHJunctionTriggerScope
    ) -> Bool {
        switch scope {
        case .allMajorJunctions:
            return true
        case .highwaysAndComplex:
            if event.kind != .complexSurface {
                return true
            }
            // Priority >= 2 marks official junction views or multi-lane/signpost surface forks.
            return event.priority >= 2
        }
    }

    /// Resolves the stable cache/dedup key and optional static asset name for an event.
    public static func resolvedKeys(
        for event: SHRouteJunctionEvent,
        prefersNightAsset: Bool
    ) -> (key: String, explicitAssetKey: String?) {
        let explicit: String? = {
            if let sk = event.staticImageKey, !sk.isEmpty { return sk }
            let ri = prefersNightAsset ? (event.realImageNight ?? event.realImageDay) : (event.realImageDay ?? event.realImageNight)
            if let ri, !ri.isEmpty { return ri }
            return nil
        }()
        let key = explicit.map { "\($0)_\(event.anchorVertexIndex)" }
            ?? "jv_\(event.id)_\(event.anchorVertexIndex)_\(event.maneuver.rawValue)"
        return (key, explicit)
    }

    /// Fallback synthesizer for routes built without C++ `junctionEvents` (e.g. unit-test mocks).
    public static func effectiveEvents(for route: SHCalculatedRoute) -> [SHRouteJunctionEvent] {
        if !route.junctionEvents.isEmpty {
            return route.junctionEvents
        }
        guard !route.steps.isEmpty else { return [] }
        // Build cumulative distance along route.coordinates
        var cumM = Array(repeating: 0.0, count: route.coordinates.count)
        if route.coordinates.count >= 2 {
            for k in 1..<route.coordinates.count {
                let a = route.coordinates[k - 1]
                let b = route.coordinates[k]
                let cosLat = cos(a.latitude * .pi / 180.0)
                let dx = (b.longitude - a.longitude) * 111_320.0 * cosLat
                let dy = (b.latitude - a.latitude) * 110_540.0
                cumM[k] = cumM[k - 1] + hypot(dx, dy)
            }
        }
        var out: [SHRouteJunctionEvent] = []
        var nextID: UInt32 = 1
        for step in route.steps {
            if step.maneuver == .depart || step.maneuver == .arrive { continue }
            let hasAsset = (step.junctionImageName?.isEmpty == false) ||
                (step.realImageDay?.isEmpty == false) || (step.realImageNight?.isEmpty == false)
            let isRamp = (step.maneuver == .enterRamp || step.maneuver == .enterRampLeft)
            let isRb = (step.maneuver == .enterRoundabout)
            let isSlight = (step.maneuver == .slightLeft || step.maneuver == .slightRight)
            let isMajor = (step.maneuver == .turnLeft || step.maneuver == .turnRight ||
                           step.maneuver == .sharpLeft || step.maneuver == .sharpRight ||
                           step.maneuver == .uTurn || step.maneuver == .twoStageLeftTurn)
            let isComplexSlight = isSlight && (step.laneCount >= 2 || step.signpostText != nil || step.roadFRC <= 2)
            let isHwy = (step.roadFRC <= 1 && step.maneuver != .straight)
            guard hasAsset || isRamp || isRb || isComplexSlight || isHwy || isMajor else { continue }

            let aVtx = min(max(0, step.polylineVertexIndex), max(0, cumM.count - 1))
            let eVtx = min(max(aVtx, step.junctionEndVertexIndex), max(0, cumM.count - 1))
            let aM = aVtx < cumM.count ? cumM[aVtx] : 0.0
            let eM = eVtx < cumM.count ? max(aM, cumM[eVtx]) : aM
            let kind: SHJunctionEventTriggerKind
            let prio: UInt8
            if isRb {
                kind = .roundabout; prio = 3
            } else if step.roadFRC <= 1 || (isRamp && (step.isElevated || step.roadFRC <= 2)) {
                kind = .freewayExitOrSplit; prio = 4
            } else if isRamp || step.isElevated {
                kind = .complexRampOrMerge; prio = 3
            } else if hasAsset || isComplexSlight {
                kind = .complexSurface; prio = 2
            } else {
                kind = .complexSurface; prio = 1
            }

            var heading = 0.0
            if aVtx >= 1 && aVtx < route.coordinates.count {
                let p0 = route.coordinates[aVtx - 1]
                let p1 = route.coordinates[aVtx]
                let dx = (p1.longitude - p0.longitude) * cos(p1.latitude * .pi / 180.0)
                let dy = p1.latitude - p0.latitude
                if abs(dx) + abs(dy) > 1e-7 {
                    var brg = atan2(dx, dy) * 180.0 / .pi
                    if brg < 0 { brg += 360.0 }
                    heading = brg
                }
            }
            out.append(SHRouteJunctionEvent(
                id: nextID,
                kind: kind,
                anchorLinkIndex: 0,
                anchorVertexIndex: aVtx,
                exitVertexIndex: eVtx,
                anchorRouteMeters: aM,
                exitRouteMeters: eM,
                anchorCoordinate: step.coordinate,
                approachHeadingDegrees: heading,
                maneuver: step.maneuver,
                roadFRC: step.roadFRC,
                laneCount: step.laneCount,
                physicalLaneCount: max(step.laneCount, step.physicalLaneCount),
                recommendedLaneMask: step.recommendedLaneMask,
                laneArrowMasks: step.laneArrowMasks,
                roadName: step.roadName,
                signpostText: step.signpostText,
                signpostBoardStyle: step.signpostBoardStyle,
                staticImageKey: step.junctionImageName,
                realImageDay: step.realImageDay,
                realImageNight: step.realImageNight,
                preMergeCutInCoordinate: nil,
                priority: prio
            ))
            nextID &+= 1
        }
        return out
    }

    /// Evaluates the independent junction real-view track against live route mileage and vehicle speed.
    public mutating func evaluate(
        events: [SHRouteJunctionEvent],
        traveledMeters: Double,
        speedMps: Double,
        scope: SHJunctionTriggerScope,
        timing: SHJunctionTriggerTiming,
        prefersNightAsset: Bool,
        isFirstPerson3D: Bool
    ) -> SHJunctionViewDecision? {
        guard !events.isEmpty, traveledMeters.isFinite else {
            activeKey = nil
            activeEventID = nil
            return nil
        }

        // 1. Retire any events strictly behind the vehicle past their exit window.
        for ev in events where traveledMeters > ev.exitRouteMeters + Self.exitRetireMeters {
            retiredEventIDs.insert(ev.id)
        }

        // 2. Gather eligible, non-retired, non-dismissed candidates whose lead window contains `traveledMeters`.
        var activeCandidates: [(event: SHRouteJunctionEvent, key: String, explicitAsset: String?, distToAnchor: Double, isCurrentlyShown: Bool)] = []
        for ev in events {
            guard Self.isEligible(ev, scope: scope) else { continue }
            guard !retiredEventIDs.contains(ev.id) else { continue }
            let keys = Self.resolvedKeys(for: ev, prefersNightAsset: prefersNightAsset)
            guard !dismissedKeys.contains(keys.key) else { continue }

            let isCurrent = (activeEventID == ev.id)
            let baseLead = Self.leadDistanceMeters(for: ev, speedMps: speedMps, timing: timing)
            let effectiveLead = baseLead + (isCurrent ? Self.hysteresisMeters : 0.0)
            let distToAnchor = ev.anchorRouteMeters - traveledMeters
            let distToExit = ev.exitRouteMeters - traveledMeters

            if distToAnchor <= effectiveLead && distToExit >= -Self.exitRetireMeters {
                activeCandidates.append((ev, keys.key, keys.explicitAssetKey, distToAnchor, isCurrent))
            }
        }

        guard !activeCandidates.isEmpty else {
            activeKey = nil
            activeEventID = nil
            return nil
        }

        // 3. Pick the best active event:
        //    - Prefer the earliest upcoming event ahead of the vehicle (`distToAnchor >= -handoffPastAnchorMeters`).
        //    - If the current event's anchor has already been passed by > 12m AND a newer upcoming event is already
        //      inside its trigger window, seamlessly hand off to the newer event instead of clinging to "即將通過".
        let chosen: (event: SHRouteJunctionEvent, key: String, explicitAsset: String?, distToAnchor: Double, isCurrentlyShown: Bool)
        if let upcoming = activeCandidates.first(where: { $0.distToAnchor >= -Self.handoffPastAnchorMeters }) {
            chosen = upcoming
        } else {
            // All candidates are past their anchor but still within exit window: hold the latest one until exit retires.
            chosen = activeCandidates.last!
        }

        // Retire any earlier candidates we handed off past
        for cand in activeCandidates where cand.event.id != chosen.event.id && cand.event.anchorRouteMeters < chosen.event.anchorRouteMeters {
            retiredEventIDs.insert(cand.event.id)
        }

        activeKey = chosen.key
        activeEventID = chosen.event.id
        let radius: Double
        if isFirstPerson3D {
            radius = (chosen.event.roadFRC <= 1 || chosen.event.kind == .freewayExitOrSplit) ? 140.0 : 95.0
        } else {
            radius = (chosen.event.roadFRC <= 1 || chosen.event.kind == .freewayExitOrSplit) ? 84.0 : 56.0
        }
        return SHJunctionViewDecision(
            key: chosen.key,
            event: chosen.event,
            distanceToAnchorMeters: max(0.0, chosen.distToAnchor),
            explicitAssetKey: chosen.explicitAsset,
            queryRadiusMeters: radius
        )
    }
}
