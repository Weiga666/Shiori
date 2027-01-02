import Foundation
import CoreLocation
import ShioriMapCoreSwift

/// Broad maneuver classification (Spec Section 1 & 2) so non-intersection events (ramps, expressways,
/// tunnels, roundabouts) NEVER erroneously speak 「路口」.
public enum SHManeuverCategory: Sendable, Equatable {
    case intersectionTurn
    case rampOrHighway
    case facilityOrSpecial
    case destination
}

/// Destination lateral side relative to final approach vector (Spec Section 5.4 / S12 / S13).
public enum SHDestinationSide: Sendable, Equatable {
    case left
    case right
    case ahead
}

/// Strict monotonic voice guidance state machine (Spec Section 3).
public enum SHVoiceGuidanceState: Sendable, Equatable {
    case initCheck
    case preview
    case preManeuver
    case waitComplete
    case postManeuver
    case arrived
}

/// Output command emitted by `NavVoiceGuidanceEngine` for `AudioPromptManager` (P1–P4 priority arbitration).
public struct SHVoiceGuidanceEmission: Sendable, Equatable {
    public let priority: SHVoicePriority
    public let tokens: [SHVoiceToken]
    public let isPostManeuverEntry: Bool

    public init(
        priority: SHVoicePriority,
        tokens: [SHVoiceToken],
        isPostManeuverEntry: Bool = false
    ) {
        self.priority = priority
        self.tokens = tokens
        self.isPostManeuverEntry = isPostManeuverEntry
    }

    public var renderedDefaultText: String {
        var out = ""
        for (idx, part) in tokens.enumerated() {
            let clean = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            out.append(clean)
            if part.pauseAfter && idx < tokens.count - 1 && !clean.hasSuffix("，") {
                out.append("，")
            }
        }
        return out.replacingOccurrences(of: "，，", with: "，")
    }
}

/// Req #22 + Req #99: Traffic-light & unsignalized cross-street geometry ahead of the active turning step.
public struct SHSignalAheadContext: Sendable, Equatable {
    public let countAhead: Int
    /// Distance (meters) from vehicle to the FIRST upcoming traffic light before the turn.
    public let distToFirstLightMeters: Double
    /// Spacing (meters) between the second-to-last and final (turn) traffic light.
    public let spacingBetweenLastTwoLightsMeters: Double
    /// Req #99 (v1.0.54 — Option A): Count of legally turnable same-side unsignalized cross-streets strictly
    /// between the vehicle and an unsignalized target turn intersection.
    public let interveningSameSideUnsigIntersectionCount: Int

    public init(
        countAhead: Int,
        distToFirstLightMeters: Double = 9999.0,
        spacingBetweenLastTwoLightsMeters: Double = 9999.0,
        interveningSameSideUnsigIntersectionCount: Int = 0
    ) {
        self.countAhead = countAhead
        self.distToFirstLightMeters = distToFirstLightMeters
        self.spacingBetweenLastTwoLightsMeters = spacingBetweenLastTwoLightsMeters
        self.interveningSameSideUnsigIntersectionCount = interveningSameSideUnsigIntersectionCount
    }
}

/// Effective actionable maneuver step with static segment length & irreversible announcement flags (Spec Section 2).
public struct SHVoiceGuidanceStep: Sendable, Equatable {
    public let routeStepIndex: Int
    public let polylineVertexIndex: Int
    /// Static distance (meters) from previous effective maneuver (or origin) to THIS maneuver point.
    public let distanceFromPrevMeters: Double
    public let category: SHManeuverCategory
    public let isDestination: Bool
    public let destinationSide: SHDestinationSide
    public let isLowConfidenceArrival: Bool
    public let atSignal: Bool
    public let isFirstIntersectionAfterSignal: Bool
    public let roundaboutExitNumber: UInt8
    public let isRoundaboutExit: Bool
    public let roadFRC: UInt8
    public let actionSlotID: String
    public let actionText: String
    public let laneSlotID: String?
    public let laneText: String?
    public let laneEntrySlotID: String?
    public let laneEntryText: String?
    /// Bug #94 (v1.0.30): Straight-through intersection where an excluded lane is turn-only (left/right trap lane).
    public let isStraightLaneKeep: Bool

    /// Tunnel / underpass entry maneuver: skips P4 post-maneuver; skips P3 preview unless a live tunnel lane speed slot is injected.
    public var isTunnelOrUnderpassEntry: Bool {
        actionSlotID == "enter_tunnel" || actionSlotID == "enter_underpass"
    }

    /// Returns a copy with an existing `SHVoiceSlotCatalog` lane slot (`lane_left` / `lane_middle` / `lane_right`) injected.
    public func withLaneOverride(slotID: String, text: String) -> SHVoiceGuidanceStep {
        var copy = SHVoiceGuidanceStep(
            routeStepIndex: routeStepIndex,
            polylineVertexIndex: polylineVertexIndex,
            distanceFromPrevMeters: distanceFromPrevMeters,
            category: category,
            isDestination: isDestination,
            destinationSide: destinationSide,
            isLowConfidenceArrival: isLowConfidenceArrival,
            atSignal: atSignal,
            isFirstIntersectionAfterSignal: isFirstIntersectionAfterSignal,
            roundaboutExitNumber: roundaboutExitNumber,
            isRoundaboutExit: isRoundaboutExit,
            roadFRC: roadFRC,
            actionSlotID: actionSlotID,
            actionText: actionText,
            laneSlotID: slotID,
            laneText: text,
            laneEntrySlotID: laneEntrySlotID,
            laneEntryText: laneEntryText,
            isStraightLaneKeep: isStraightLaneKeep
        )
        copy.previewAnnounced = previewAnnounced
        copy.dualSignalPreAnnounced = dualSignalPreAnnounced
        copy.preAnnounced = preAnnounced
        copy.postAnnounced = postAnnounced
        return copy
    }

    /// Returns a copy with spoken lane & fast/slow lane-entry advisories stripped (used when user disables lane voice prompts).
    public func strippingLaneGuidance() -> SHVoiceGuidanceStep {
        var copy = SHVoiceGuidanceStep(
            routeStepIndex: routeStepIndex,
            polylineVertexIndex: polylineVertexIndex,
            distanceFromPrevMeters: distanceFromPrevMeters,
            category: category,
            isDestination: isDestination,
            destinationSide: destinationSide,
            isLowConfidenceArrival: isLowConfidenceArrival,
            atSignal: atSignal,
            isFirstIntersectionAfterSignal: isFirstIntersectionAfterSignal,
            roundaboutExitNumber: roundaboutExitNumber,
            isRoundaboutExit: isRoundaboutExit,
            roadFRC: roadFRC,
            actionSlotID: actionSlotID,
            actionText: actionText,
            laneSlotID: nil,
            laneText: nil,
            laneEntrySlotID: nil,
            laneEntryText: nil,
            isStraightLaneKeep: isStraightLaneKeep
        )
        copy.previewAnnounced = previewAnnounced
        copy.dualSignalPreAnnounced = dualSignalPreAnnounced
        copy.preAnnounced = preAnnounced
        copy.postAnnounced = postAnnounced
        return copy
    }

    // Irreversible monotonic flags (only reset upon route creation / reroute)
    public var previewAnnounced: Bool = false
    public var dualSignalPreAnnounced: Bool = false
    public var preAnnounced: Bool = false
    public var postAnnounced: Bool = false

    public init(
        routeStepIndex: Int,
        polylineVertexIndex: Int,
        distanceFromPrevMeters: Double,
        category: SHManeuverCategory,
        isDestination: Bool,
        destinationSide: SHDestinationSide,
        isLowConfidenceArrival: Bool = false,
        atSignal: Bool,
        isFirstIntersectionAfterSignal: Bool,
        roundaboutExitNumber: UInt8,
        isRoundaboutExit: Bool,
        roadFRC: UInt8,
        actionSlotID: String,
        actionText: String,
        laneSlotID: String?,
        laneText: String?,
        laneEntrySlotID: String?,
        laneEntryText: String?,
        isStraightLaneKeep: Bool = false
    ) {
        self.routeStepIndex = routeStepIndex
        self.polylineVertexIndex = polylineVertexIndex
        self.distanceFromPrevMeters = distanceFromPrevMeters
        self.category = category
        self.isDestination = isDestination
        self.destinationSide = destinationSide
        self.isLowConfidenceArrival = isLowConfidenceArrival
        self.atSignal = atSignal
        self.isFirstIntersectionAfterSignal = isFirstIntersectionAfterSignal
        self.roundaboutExitNumber = roundaboutExitNumber
        self.isRoundaboutExit = isRoundaboutExit
        self.roadFRC = roadFRC
        self.actionSlotID = actionSlotID
        self.actionText = actionText
        self.laneSlotID = laneSlotID
        self.laneText = laneText
        self.laneEntrySlotID = laneEntrySlotID
        self.laneEntryText = laneEntryText
        self.isStraightLaneKeep = isStraightLaneKeep
    }
}

/// Spec-faithful Navigation Voice Guidance State Machine:
/// - Dynamic speed-based thresholds (`D_close`, `D_pre`, `D_preview`, `D_buffer`) using 3-second EMA smoothed speed
/// - Strict monotonic guards preventing step re-entry or duplicate announcements
/// - Tokenized slot output (default native zh-TW TTS with per-slot custom voice pack override)
/// - Bounded consecutive maneuver chaining (`depth <= 1`)
/// - P1 > P2 > P3 > P4 priority outputs
public struct NavVoiceGuidanceEngine: Sendable {
    public static let defaultBufferMeters: Double = 150.0
    /// Bug #138 (v1.0.65): Tightened arrival radius centered on the road-snapped route endpoint (15m vs 30m)
    /// so active navigation never ends prematurely 35–40m before reaching the destination.
    public static let arrivalTriggerRadiusMeters: Double = 15.0

    public private(set) var steps: [SHVoiceGuidanceStep] = []
    public private(set) var activeIndex: Int = 0
    public private(set) var state: SHVoiceGuidanceState = .initCheck
    /// Req #74 (v1.0.32): Independent spoken voice guidance language (`zh-TW` / `en-US`), dynamically hot-switchable!
    public var language: SHVoiceLanguage = .traditionalChinese
    /// Granular voice toggle: when `false`, strips recommended lane & fast/slow entry clauses and suppresses straight lane-keep & tunnel-lane P3 chatter.
    public var includeLaneGuidance: Bool = true

    // 3-second EMA smoothed speed (m/s)
    public private(set) var smoothedSpeedMps: Double = 0.0
    /// Read-only alias exposed for cross-module pre-lead calculations.
    public var currentSmoothedSpeedMps: Double { smoothedSpeedMps }
    private var lastSpeedTimestamp: TimeInterval?

    // Same-step minimum time protection state (cleared on `reset`)
    private var lastEmissionTimestamp: TimeInterval?
    private var lastEmissionStepIndex: Int?
    private var lastEmissionPriority: SHVoicePriority?
    private var lastEmissionWasSegmentEntry: Bool = false
    private var lastEmissionEstimatedDurationSec: Double = 0.0
    /// T-20270101-19: Fork step (e.g. 「靠右行駛」) that was marked passed WITHOUT its P2 ever being spoken
    /// (GNSS re-acquisition jump after a tunnel/underpass) while the new active step pulls the opposite way.
    /// The next segment-entry emission speaks them merged instead of a standalone opposite-side prompt.
    private var pendingForkCatchUpStep: SHVoiceGuidanceStep?

    public init() {}

    // MARK: - Dynamic Speed Thresholds (Spec Section 4, v1.0.28)

    public static func dClose(speedMps v: Double) -> Double {
        min(180.0, max(50.0, v * 5.0))
    }

    public static func dPre(speedMps v: Double) -> Double {
        min(250.0, max(60.0, v * 7.0))
    }

    /// Threshold below which a newly entered segment immediately speaks P2 (instead of early P3).
    /// Capped at 130m (and always `<= dPostP4Min - 20m`) so 130–250m segments emit distance-prefixed early P3
    /// right after turning and preserve the formal P2 cue before the intersection.
    public static func dPostClose(speedMps v: Double) -> Double {
        let raw = min(130.0, max(75.0, dPre(speedMps: v) + max(15.0, v * 1.2)))
        return min(raw, dPostP4Min(speedMps: v) - 20.0)
    }

    /// Dynamic Band 3/4 separation buffer replacing the fixed 150m margin.
    public static func dBuffer(speedMps v: Double) -> Double {
        max(180.0, v * 8.0)
    }

    /// Req #62 & #86 (v1.0.43): Minimum remaining distance required after a turn/start to emit P4 ("繼續行駛 X 後…").
    /// Segments in `[D_postClose(v), D_postP4Min(v))` immediately emit an early P3 preview (with distance, lane & turn)
    /// so drivers ALWAYS get instant guidance right after turning without waiting in silence!
    public static func dPostP4Min(speedMps v: Double) -> Double {
        min(500.0, max(250.0, v * 18.0))
    }

    public static func dPreview(speedMps v: Double) -> Double {
        min(800.0, max(300.0, v * 22.0))
    }

    /// Effective P2 pre-maneuver trigger distance:
    /// - Straight lane-keep: early single lane-change window (`130m..260m`)
    /// - Highway/expressway (`roadFRC <= 1`): raised cap up to `min(320m, max(dPre, v * 8.5))`
    /// - Long sentence (real lane guidance or chained follow-up): +~1.4s lead (capped at `dPreview - 40m`)
    public static func effectivePreTriggerMeters(
        step: SHVoiceGuidanceStep,
        nextStep: SHVoiceGuidanceStep?,
        speedMps v: Double,
        dPreVal: Double,
        dPreviewVal: Double,
        dChainCloseVal: Double
    ) -> Double {
        if step.isStraightLaneKeep {
            return min(260.0, max(130.0, dPreVal * 1.6))
        }
        var trigger: Double
        if step.roadFRC <= 1 && !step.isDestination && !step.isTunnelOrUnderpassEntry {
            trigger = min(320.0, max(dPreVal, v * 8.5))
        } else {
            trigger = dPreVal
        }
        let hasLongSentence = (step.laneSlotID != nil) ||
            canChainNextStep(from: step, to: nextStep, dCloseMeters: dChainCloseVal)
        if hasLongSentence && !step.isDestination && !step.isTunnelOrUnderpassEntry {
            let extraLead = max(15.0, v * 1.4)
            trigger = min(max(trigger, dPreviewVal - 40.0), trigger + extraLead)
        }
        return trigger
    }

    public mutating func updateSmoothedSpeed(speedKmh: Double, timestamp: TimeInterval) {
        let rawMps = max(0.0, speedKmh / 3.6)
        guard let prevT = lastSpeedTimestamp else {
            smoothedSpeedMps = rawMps
            lastSpeedTimestamp = timestamp
            return
        }
        let dt = max(0.0, min(5.0, timestamp - prevT))
        lastSpeedTimestamp = timestamp
        if dt <= 0.001 {
            return
        }
        // Bug #131 (v1.0.60): Asymmetric EMA — fast ramp-up (tau = 1.2s) when accelerating out of stops/turns
        // so D_pre(v) raises promptly, while calm decay (tau = 3.0s) when decelerating prevents late P2 triggers!
        let tau = (rawMps > smoothedSpeedMps) ? 1.2 : 3.0
        let alpha = 1.0 - exp(-dt / tau)
        smoothedSpeedMps = smoothedSpeedMps + alpha * (rawMps - smoothedSpeedMps)
    }

    /// Bug #133 (v1.0.60) + T-20270103-01: Genuine dual-signal intersections must be two tightly spaced DISTINCT
    /// traffic lights (`40m..110m` apart, excluding wide divided single intersections and distant blocks)
    /// with the vehicle already within `120m` of the first light.
    private static func isValidDualSignalSpacing(_ ctx: SHSignalAheadContext) -> Bool {
        ctx.spacingBetweenLastTwoLightsMeters >= 40.0 &&
        ctx.spacingBetweenLastTwoLightsMeters <= 110.0 &&
        ctx.distToFirstLightMeters <= 120.0
    }

    /// Directly sets smoothed speed (useful for deterministic unit tests & instant simulation start).
    public mutating func setSmoothedSpeedKmh(_ kmh: Double) {
        smoothedSpeedMps = max(0.0, kmh / 3.6)
    }

    // MARK: - Route Reset & Effective Step Extraction

    public mutating func reset(steps newSteps: [SHVoiceGuidanceStep], initialSpeedKmh: Double = 0.0) {
        self.steps = newSteps
        self.activeIndex = 0
        self.state = newSteps.isEmpty ? .arrived : .initCheck
        self.smoothedSpeedMps = max(0.0, initialSpeedKmh / 3.6)
        self.lastSpeedTimestamp = nil
        self.lastEmissionTimestamp = nil
        self.lastEmissionStepIndex = nil
        self.lastEmissionPriority = nil
        self.lastEmissionWasSegmentEntry = false
        self.lastEmissionEstimatedDurationSec = 0.0
        self.pendingForkCatchUpStep = nil
    }

    /// T-20270101-19: Holds a STANDALONE opposite-side pull (e.g. 「請行駛左側兩車道」 / 「靠左行駛」) right after a
    /// keep-right/keep-left fork until the vehicle has physically cleared the first gore. The route step vertex sits at
    /// the OSM split node (start of the painted gore), so "passed" fires while the driver is still pulling right;
    /// speaking 「靠左」 there sounds like 「還沒過靠右分岔就叫我靠左」. Released by the urgent floor so it can never be lost.
    private func shouldHoldOppositePullAfterFork(
        step: SHVoiceGuidanceStep,
        remainingMeters rem: Double,
        currentRouteStepIndex: Int,
        speedMps v: Double
    ) -> Bool {
        guard !step.isDestination,
              activeIndex > 0,
              activeIndex < steps.count,
              currentRouteStepIndex <= step.routeStepIndex else {
            return false
        }
        let prev = steps[activeIndex - 1]
        guard Self.isOppositeForkPullPair(from: prev, to: step) else { return false }
        let urgentFloor = max(60.0, v * 3.0)
        guard rem > urgentFloor else { return false }
        // `rem` already has stop-line offset + voice lead subtracted, so `traveledEst` over-reads by ~v*0.85s (+14m);
        // `max(90m, 5s)` still leaves >= ~50m of real travel past the split node at 60-80 km/h.
        let clearance = max(90.0, v * 5.0)
        let traveledEst = step.distanceFromPrevMeters - rem
        if traveledEst < clearance { return true }
        // Let a merged catch-up prompt for this very step finish before the standalone reminder.
        if lastEmissionStepIndex == step.routeStepIndex,
           let nowTs = lastSpeedTimestamp,
           let lastTs = lastEmissionTimestamp {
            let elapsed = nowTs - lastTs
            if elapsed >= 0.0 && elapsed < lastEmissionEstimatedDurationSec + 0.5 {
                return true
            }
        }
        return false
    }

    private static func estimateEmissionDurationSeconds(
        tokens: [SHVoiceToken],
        language: SHVoiceLanguage
    ) -> Double {
        let charCount = tokens.reduce(0) { total, tok in
            total + tok.text.trimmingCharacters(in: .whitespacesAndNewlines).count
        }
        let pauseCount = tokens.dropLast().filter(\.pauseAfter).count
        let perCharSec: Double = (language == .english) ? 0.065 : 0.18
        return max(1.6, Double(charCount) * perCharSec + Double(pauseCount) * 0.25)
    }

    private mutating func recordEmission(
        _ emission: SHVoiceGuidanceEmission,
        stepIndex: Int
    ) -> SHVoiceGuidanceEmission {
        lastEmissionTimestamp = lastSpeedTimestamp
        lastEmissionStepIndex = stepIndex
        lastEmissionPriority = emission.priority
        lastEmissionWasSegmentEntry = emission.isPostManeuverEntry
        lastEmissionEstimatedDurationSec = Self.estimateEmissionDurationSeconds(
            tokens: emission.tokens,
            language: language
        )
        return emission
    }

    private func shouldDeferP2ForSameStepSegmentEntry(
        stepRouteIndex: Int,
        remainingMeters rem: Double,
        speedMps v: Double
    ) -> Bool {
        guard lastEmissionStepIndex == stepRouteIndex,
              lastEmissionWasSegmentEntry || lastEmissionPriority == .p4PostManeuver,
              lastEmissionPriority == .p3Preview || lastEmissionPriority == .p4PostManeuver,
              let nowTs = lastSpeedTimestamp,
              let lastTs = lastEmissionTimestamp else {
            return false
        }
        let urgentRemFloor = max(35.0, v * 2.5)
        let minGapSec = max(4.0, lastEmissionEstimatedDurationSec + 1.0)
        let elapsed = nowTs - lastTs
        return rem > urgentRemFloor && elapsed >= 0.0 && elapsed < minGapSec
    }

    /// Extracts effective actionable maneuver steps from `SHCalculatedRoute`, filtering out `.depart`
    /// and silent name-change `Continue` (`go_straight`) steps while computing exact static inter-step distances.
    public static func buildSteps(
        from route: SHCalculatedRoute,
        cumulativeRemainingMeters: [Double],
        destinationCoordinate: CLLocationCoordinate2D?
    ) -> [SHVoiceGuidanceStep] {
        guard !route.steps.isEmpty else { return [] }
        let totalLen = cumulativeRemainingMeters.first ?? route.totalDistanceMeters
        let snappedDest = route.snappedDestinationCoordinate ?? route.coordinates.last
        let snapOffsetMeters: Double = {
            guard let rawDest = destinationCoordinate, CLLocationCoordinate2DIsValid(rawDest),
                  let snapped = snappedDest, CLLocationCoordinate2DIsValid(snapped) else {
                return 0.0
            }
            let cosLat = cos(rawDest.latitude * .pi / 180.0)
            let dx = (rawDest.longitude - snapped.longitude) * 111_320.0 * cosLat
            let dy = (rawDest.latitude - snapped.latitude) * 111_132.0
            return hypot(dx, dy)
        }()
        let isLowConfidenceArrival = (!route.destinationRoadMatched && snapOffsetMeters > 25.0)
        let destSide: SHDestinationSide = {
            if isLowConfidenceArrival {
                return .ahead
            }
            switch route.destinationArrivalSide {
            case .left:
                return .left
            case .right:
                return .right
            case .ahead:
                return .ahead
            case .unknown:
                let lastTurnVertexIdx = route.steps.last(where: {
                    $0.maneuver != .arrive && $0.maneuver != .depart && $0.voiceKey != "go_straight"
                })?.polylineVertexIndex ?? 0
                let finalRoadFRC = route.steps.last?.roadFRC ?? 5
                return computeDestinationSide(
                    polyline: route.coordinates,
                    destination: destinationCoordinate,
                    minBacktrackVertexIndex: lastTurnVertexIdx,
                    roadFRC: finalRoadFRC
                )
            }
        }()

        var result: [SHVoiceGuidanceStep] = []
        var prevCumDistFromStart: Double = 0.0

        for (idx, st) in route.steps.enumerated() {
            if st.maneuver == .depart { continue }
            let laneInfo = (st.maneuver == .arrive) ? nil : laneTokenInfo(laneCount: st.laneCount, mask: st.recommendedLaneMask)
            // Bug #94 (v1.0.30): Retain straight Continue steps carrying genuine turn-only trap lane guidance!
            let isStraightLaneKeep = (st.maneuver == .straight && st.voiceKey == "go_straight" && laneInfo != nil)
            if st.maneuver != .arrive && st.voiceKey == "go_straight" && !isStraightLaneKeep { continue }

            let vtx = min(max(0, st.polylineVertexIndex), max(0, cumulativeRemainingMeters.count - 1))
            let distFromStart: Double
            if vtx < cumulativeRemainingMeters.count {
                distFromStart = max(0.0, totalLen - cumulativeRemainingMeters[vtx])
            } else {
                distFromStart = prevCumDistFromStart + max(0.0, st.distanceMeters)
            }
            let segFromPrev = max(0.0, distFromStart - prevCumDistFromStart)
            prevCumDistFromStart = distFromStart

            let category: SHManeuverCategory = isStraightLaneKeep
                ? .rampOrHighway
                : classifyCategory(maneuver: st.maneuver, voiceCode: st.voiceKey)
            let isDest = (category == .destination)
            // Item #7 (v1.0.20) Fix: Trust C++ `st.hasTrafficLight` directly (which checks ACTUAL incoming link `prev_cl`,
            // NOT `route.steps[idx - 1]` which could be a viaduct exit 500m ago!) so surface signals NEVER drop "在紅綠燈"!
            let atSignal = !isDest && !isStraightLaneKeep && st.hasTrafficLight && category != .facilityOrSpecial

            let (actionSlot, actionText) = isStraightLaneKeep
                ? ("go_straight", "繼續行駛")
                : actionTokenInfo(for: st)
            let laneEntry: (String, String)? = {
                if st.entersFastLane { return ("enter_fast_lane", "進入快車道") }
                if st.entersSlowLane { return ("enter_slow_lane", "進入慢車道") }
                return nil
            }()

            result.append(SHVoiceGuidanceStep(
                routeStepIndex: idx,
                polylineVertexIndex: st.polylineVertexIndex,
                distanceFromPrevMeters: segFromPrev,
                category: category,
                isDestination: isDest,
                destinationSide: isDest ? destSide : .ahead,
                isLowConfidenceArrival: isDest ? isLowConfidenceArrival : false,
                atSignal: atSignal,
                isFirstIntersectionAfterSignal: !atSignal && !isStraightLaneKeep && st.isFirstIntersectionAfterSignal && category == .intersectionTurn,
                roundaboutExitNumber: st.roundaboutExitNumber,
                isRoundaboutExit: st.isRoundaboutExit,
                roadFRC: st.roadFRC,
                actionSlotID: actionSlot,
                actionText: actionText,
                laneSlotID: laneInfo?.0,
                laneText: laneInfo?.1,
                laneEntrySlotID: laneEntry?.0,
                laneEntryText: laneEntry?.1,
                isStraightLaneKeep: isStraightLaneKeep
            ))
        }
        return result
    }

    // MARK: - State Machine Tick (Spec Section 3)

    /// Evaluates one telemetry tick and returns zero or one prioritized voice emission (P1–P4).
    /// - Parameters:
    ///   - remainingDistanceToStep: Closure returning live remaining distance (meters) from vehicle to `steps[k]`.
    ///   - currentRouteStepIndex: Current active step index in `route.steps` (already advanced past completed turns via Bug #42).
    ///   - trafficLightsAheadCount: Number of traffic lights between vehicle and current effective step (for S2 two-signal check).
    ///   - speedKmh: Current vehicle speed (km/h).
    ///   - timestamp: Current sample timestamp (seconds).
    public mutating func evaluateTick(
        remainingDistanceToStep: (SHVoiceGuidanceStep) -> Double,
        currentRouteStepIndex: Int,
        signalContextForStep: (SHVoiceGuidanceStep) -> SHSignalAheadContext,
        tunnelLaneOverrideForStep: (SHVoiceGuidanceStep) -> (slotID: String, text: String)? = { _ in nil },
        speedKmh: Double,
        timestamp: TimeInterval
    ) -> SHVoiceGuidanceEmission? {
        updateSmoothedSpeed(speedKmh: speedKmh, timestamp: timestamp)
        return evaluateWithCurrentSpeed(
            remainingDistanceToStep: remainingDistanceToStep,
            currentRouteStepIndex: currentRouteStepIndex,
            signalContextForStep: signalContextForStep,
            tunnelLaneOverrideForStep: tunnelLaneOverrideForStep
        )
    }

    /// Backwards-compatible overload for simple unit tests passing only traffic-light count.
    public mutating func evaluateWithCurrentSpeed(
        remainingDistanceToStep: (SHVoiceGuidanceStep) -> Double,
        currentRouteStepIndex: Int,
        trafficLightsAheadCount: (SHVoiceGuidanceStep) -> Int,
        tunnelLaneOverrideForStep: (SHVoiceGuidanceStep) -> (slotID: String, text: String)? = { _ in nil }
    ) -> SHVoiceGuidanceEmission? {
        evaluateWithCurrentSpeed(
            remainingDistanceToStep: remainingDistanceToStep,
            currentRouteStepIndex: currentRouteStepIndex,
            signalContextForStep: { st in
                let c = trafficLightsAheadCount(st)
                return SHSignalAheadContext(
                    countAhead: c,
                    distToFirstLightMeters: (c == 2) ? 90.0 : 9999.0,
                    spacingBetweenLastTwoLightsMeters: (c == 2) ? 80.0 : 9999.0
                )
            },
            tunnelLaneOverrideForStep: tunnelLaneOverrideForStep
        )
    }

    /// Core deterministic state-machine step using current `smoothedSpeedMps`.
    public mutating func evaluateWithCurrentSpeed(
        remainingDistanceToStep: (SHVoiceGuidanceStep) -> Double,
        currentRouteStepIndex: Int,
        signalContextForStep: (SHVoiceGuidanceStep) -> SHSignalAheadContext,
        tunnelLaneOverrideForStep: (SHVoiceGuidanceStep) -> (slotID: String, text: String)? = { _ in nil }
    ) -> SHVoiceGuidanceEmission? {
        guard !steps.isEmpty, activeIndex < steps.count, state != .arrived else { return nil }

        let v = smoothedSpeedMps
        let dCloseVal = Self.dClose(speedMps: v)
        let dPreVal = Self.dPre(speedMps: v)
        let dPostP4MinVal = Self.dPostP4Min(speedMps: v)
        let dPreviewVal = Self.dPreview(speedMps: v)
        let dBufferVal = Self.dBuffer(speedMps: v)
        // Item #2 Fix: Keep consecutive-maneuver chaining threshold generous (>= 110m in city, up to 180m on highway)
        // so consecutive urban turns (typically 50m–105m apart) ALWAYS chain with 「然後...」 even when slowing down!
        let dChainCloseVal = max(110.0, min(180.0, dCloseVal))
        let dPostCloseVal = Self.dPostClose(speedMps: v)

        // 1. Check if the vehicle has physically completed the active maneuver step (index advancement)
        if state != .postManeuver && state != .arrived {
            let activeStep = steps[activeIndex]
            let passedActive = !activeStep.isDestination && (currentRouteStepIndex > activeStep.routeStepIndex)
            if passedActive {
                let completedWasTunnel = activeStep.isTunnelOrUnderpassEntry
                let activeWasPreAnnounced = activeStep.preAnnounced
                steps[activeIndex].previewAnnounced = true
                steps[activeIndex].preAnnounced = true
                var nextIdx = activeIndex + 1
                while nextIdx + 1 < steps.count &&
                      !steps[nextIdx].isDestination &&
                      currentRouteStepIndex > steps[nextIdx].routeStepIndex {
                    steps[nextIdx].previewAnnounced = true
                    steps[nextIdx].preAnnounced = true
                    steps[nextIdx].postAnnounced = true
                    nextIdx += 1
                }
                if nextIdx < steps.count {
                    // T-20270101-19: Detect a fork that was skipped without ever being spoken (its own P2, or as the
                    // chained tail of the previous P2) right before an opposite-side pull -> speak them merged.
                    let predIdx = nextIdx - 1
                    let predStep = steps[predIdx]
                    let predWasSpoken: Bool = (predIdx == activeIndex)
                        ? activeWasPreAnnounced
                        : (activeWasPreAnnounced && predIdx == activeIndex + 1 &&
                           Self.canChainNextStep(from: activeStep, to: predStep, dCloseMeters: dChainCloseVal))
                    let forkCatchUp: SHVoiceGuidanceStep? = (!predWasSpoken &&
                        Self.isOppositeForkPullPair(from: predStep, to: steps[nextIdx]) &&
                        Self.canChainNextStep(from: predStep, to: steps[nextIdx], dCloseMeters: dChainCloseVal))
                        ? predStep
                        : nil
                    pendingForkCatchUpStep = forkCatchUp
                    activeIndex = nextIdx
                    if completedWasTunnel && forkCatchUp == nil {
                        // Tunnels/underpasses suppress P4 post-maneuver speech right upon entry unless the next turn is critically close.
                        let nextRem = max(0.0, remainingDistanceToStep(steps[nextIdx]))
                        if nextRem >= dPostCloseVal {
                            steps[nextIdx].postAnnounced = true
                            if steps[nextIdx].isStraightLaneKeep {
                                steps[nextIdx].previewAnnounced = true
                                state = .preManeuver
                            } else if steps[nextIdx].isTunnelOrUnderpassEntry {
                                state = .preview
                            } else if nextRem >= dPreviewVal + dBufferVal ||
                                      (includeLaneGuidance && steps[nextIdx].laneSlotID != nil) ||
                                      nextRem >= dPreviewVal + 60.0 {
                                state = .preview
                            } else {
                                steps[nextIdx].previewAnnounced = true
                                state = .preManeuver
                            }
                        } else {
                            state = .postManeuver
                        }
                    } else {
                        state = .postManeuver
                    }
                } else {
                    state = .arrived
                    return nil
                }
            }
        }

        // 2. Run bounded state transitions within this tick (max 4 transitions to prevent loops)
        for _ in 0..<4 {
            guard activeIndex < steps.count else {
                state = .arrived
                return nil
            }
            let step = steps[activeIndex]
            let nextStep: SHVoiceGuidanceStep? = (activeIndex + 1 < steps.count) ? steps[activeIndex + 1] : nil
            let spokenStep = includeLaneGuidance ? step : step.strippingLaneGuidance()
            let spokenNextStep = nextStep.map { includeLaneGuidance ? $0 : $0.strippingLaneGuidance() }
            let rem = max(0.0, remainingDistanceToStep(step))

            switch state {
            case .initCheck:
                // Straight lane-keep skips P4 & P3; tunnels skip P4 and wait in `.preview` so a live tunnel lane speed slot
                // (e.g. existing `lane_left` / `lane_right`) can optionally fire at P3 while normal tunnels silently advance to P2!
                if step.isStraightLaneKeep {
                    steps[activeIndex].postAnnounced = true
                    steps[activeIndex].previewAnnounced = true
                    state = .preManeuver
                    continue
                }
                if step.isTunnelOrUnderpassEntry {
                    steps[activeIndex].postAnnounced = true
                    state = .preview
                    continue
                }
                // Req #86 (v1.0.43): Unified zero-silence 4-band segment-entry guidance (shared with POST_MANEUVER):
                // - `< D_postClose(v)` (or dest `< D_close(v)`): immediate P2 (or P1) -> WAIT_COMPLETE
                // - `[D_postClose(v), D_postP4Min(v))`: immediate early P3 (distance + lane + turn) -> PRE_MANEUVER -> P2
                // - `[D_postP4Min(v), D_preview(v) + D_buffer)`: immediate P4 (skip P3) -> PRE_MANEUVER -> P2
                // - `>= D_preview(v) + D_buffer`: immediate P4 -> PREVIEW -> P3 -> P2
                steps[activeIndex].postAnnounced = true
                let initEm = emitImmediateSegmentEntryGuidance(
                    step: spokenStep,
                    nextStep: spokenNextStep,
                    rem: rem,
                    dCloseVal: dCloseVal,
                    dPostCloseVal: dPostCloseVal,
                    dPostP4MinVal: dPostP4MinVal,
                    dPreviewVal: dPreviewVal,
                    dBufferVal: dBufferVal,
                    dChainCloseVal: dChainCloseVal,
                    signalContextForStep: signalContextForStep
                )
                return recordEmission(initEm, stepIndex: step.routeStepIndex)

            case .preview:
                if step.isTunnelOrUnderpassEntry {
                    if step.previewAnnounced || step.preAnnounced || rem <= dPreVal {
                        steps[activeIndex].previewAnnounced = true
                        state = .preManeuver
                        continue
                    }
                    if rem <= dPreviewVal {
                        steps[activeIndex].previewAnnounced = true
                        state = .preManeuver
                        if includeLaneGuidance, let dynLane = tunnelLaneOverrideForStep(step) {
                            let previewStep = step.withLaneOverride(slotID: dynLane.slotID, text: dynLane.text)
                            let tokens = Self.buildPreviewAnnouncement(
                                step: previewStep,
                                nextStep: nil,
                                remainingMeters: rem,
                                nearPreviousSignal: false,
                                dCloseMeters: dChainCloseVal,
                                depth: 0,
                                language: language
                            )
                            return recordEmission(
                                SHVoiceGuidanceEmission(priority: .p3Preview, tokens: tokens),
                                stepIndex: step.routeStepIndex
                            )
                        }
                        continue
                    }
                    return nil
                }
                if step.previewAnnounced || step.preAnnounced {
                    steps[activeIndex].previewAnnounced = true
                    state = .preManeuver
                    continue
                }
                let effectivePreTrigger = Self.effectivePreTriggerMeters(
                    step: spokenStep,
                    nextStep: spokenNextStep,
                    speedMps: v,
                    dPreVal: dPreVal,
                    dPreviewVal: dPreviewVal,
                    dChainCloseVal: dChainCloseVal
                )
                // Condition A (Staleness Skip): already inside effective P2 trigger -> drop P3 and transition to PRE_MANEUVER
                if rem <= effectivePreTrigger {
                    steps[activeIndex].previewAnnounced = true
                    state = .preManeuver
                    continue
                }
                // Condition B (Normal Trigger): effectivePreTrigger < rem <= D_preview(v)
                if rem <= dPreviewVal {
                    // Same-step P4 -> P3 minimum time guard: wait in `.preview` while safe distance remains so
                    // lane-guided or Band 3 previews are never silently discarded right after P4.
                    if lastEmissionStepIndex == step.routeStepIndex,
                       lastEmissionPriority == .p4PostManeuver,
                       let nowTs = lastSpeedTimestamp,
                       let lastTs = lastEmissionTimestamp {
                        let elapsed = nowTs - lastTs
                        let minGapSec = max(6.0, lastEmissionEstimatedDurationSec + 2.0)
                        if elapsed >= 0.0 && elapsed < minGapSec {
                            if spokenStep.laneSlotID != nil || rem > effectivePreTrigger + max(25.0, v * 2.0) {
                                return nil
                            }
                            steps[activeIndex].previewAnnounced = true
                            state = .preManeuver
                            return nil
                        }
                    }
                    steps[activeIndex].previewAnnounced = true
                    state = .preManeuver
                    let sigCtx = signalContextForStep(step)
                    // Req #22 + Bug #133 + T-20270103-01: Require genuine close two-intersection spacing (`40m..110m`)
                    // AND `35m <= distToFirstLightMeters <= 120m` before using dual-signal wording.
                    let validDualSpacing = Self.isValidDualSignalSpacing(sigCtx)
                    let nearPrevSignal = step.atSignal &&
                        sigCtx.countAhead == 2 &&
                        validDualSpacing &&
                        sigCtx.distToFirstLightMeters >= 35.0
                    if nearPrevSignal {
                        steps[activeIndex].dualSignalPreAnnounced = true
                    }
                    let tokens = Self.buildPreviewAnnouncement(
                        step: spokenStep,
                        nextStep: spokenNextStep,
                        remainingMeters: rem,
                        nearPreviousSignal: nearPrevSignal,
                        dCloseMeters: dChainCloseVal,
                        depth: 0,
                        language: language
                    )
                    return recordEmission(
                        SHVoiceGuidanceEmission(priority: .p3Preview, tokens: tokens),
                        stepIndex: step.routeStepIndex
                    )
                }
                return nil

            case .preManeuver:
                if step.preAnnounced {
                    state = .waitComplete
                    continue
                }
                let effectivePreTrigger = Self.effectivePreTriggerMeters(
                    step: spokenStep,
                    nextStep: spokenNextStep,
                    speedMps: v,
                    dPreVal: dPreVal,
                    dPreviewVal: dPreviewVal,
                    dChainCloseVal: dChainCloseVal
                )
                let antiEarlyTurnFloor = max(35.0, v * 2.5)
                if rem <= effectivePreTrigger {
                    if shouldHoldOppositePullAfterFork(
                        step: step,
                        remainingMeters: rem,
                        currentRouteStepIndex: currentRouteStepIndex,
                        speedMps: v
                    ) {
                        return nil
                    }
                    if step.isDestination {
                        if rem <= Self.arrivalTriggerRadiusMeters {
                            steps[activeIndex].previewAnnounced = true
                            steps[activeIndex].preAnnounced = true
                            steps[activeIndex].postAnnounced = true
                            state = .arrived
                            return recordEmission(
                                SHVoiceGuidanceEmission(
                                    priority: .p1Arrival,
                                    tokens: Self.buildArrivalAnnouncement(
                                        side: step.destinationSide,
                                        isLowConfidence: step.isLowConfidenceArrival,
                                        language: language
                                    )
                                ),
                                stepIndex: step.routeStepIndex
                            )
                        }
                        let prio: SHVoicePriority = (rem < dCloseVal) ? .p1Arrival : .p2PreManeuver
                        if prio == .p2PreManeuver && shouldDeferP2ForSameStepSegmentEntry(
                            stepRouteIndex: step.routeStepIndex,
                            remainingMeters: rem,
                            speedMps: v
                        ) {
                            return nil
                        }
                        steps[activeIndex].previewAnnounced = true
                        steps[activeIndex].preAnnounced = true
                        state = .waitComplete
                        let tokens = Self.buildDestinationApproachingAnnouncement(
                            side: step.destinationSide,
                            isLowConfidence: step.isLowConfidenceArrival,
                            language: language
                        )
                        return recordEmission(
                            SHVoiceGuidanceEmission(priority: prio, tokens: tokens),
                            stepIndex: step.routeStepIndex
                        )
                    } else if step.isStraightLaneKeep {
                        // Req #99 (v1.0.54 — Option A) + T-20270103-01: Dense unsignalized intersection anti-early-turn guard
                        // with raised `max(35.0, v * 2.5)` safety floor.
                        if !step.atSignal && step.category == .intersectionTurn && rem > antiEarlyTurnFloor {
                            let sigCtx = signalContextForStep(step)
                            if sigCtx.interveningSameSideUnsigIntersectionCount > 0 {
                                return nil
                            }
                        }

                        steps[activeIndex].previewAnnounced = true
                        steps[activeIndex].preAnnounced = true
                        state = .waitComplete
                        guard includeLaneGuidance else { return nil }
                        let tokens = Self.buildPreAnnouncement(
                            step: spokenStep,
                            nextStep: nil,
                            dCloseMeters: dChainCloseVal,
                            depth: 0,
                            language: language
                        )
                        return recordEmission(
                            SHVoiceGuidanceEmission(priority: .p3Preview, tokens: tokens),
                            stepIndex: step.routeStepIndex
                        )
                    } else {
                        // Same-step early-P3 / P4 -> P2 non-urgent minimum time guard: wait until speech finishes or urgent distance is reached.
                        if shouldDeferP2ForSameStepSegmentEntry(
                            stepRouteIndex: step.routeStepIndex,
                            remainingMeters: rem,
                            speedMps: v
                        ) {
                            return nil
                        }

                        // Bug #121 / Req #95 / Bug #133 / T-20270103-01: Dense traffic-light anti-early-turn guard!
                        // Hold P2 only while an intervening signal is still ahead (`countAhead >= 2`) and `rem > max(35, v*2.5)`.
                        // If two tight signals (`40m..110m`) sit ahead with `20m <= distToFirstLight <= 120m` and dual-signal
                        // was not yet spoken, emit clear dual-signal P2 immediately.
                        if step.atSignal && rem > antiEarlyTurnFloor {
                            let sigCtx = signalContextForStep(step)
                            if sigCtx.countAhead >= 2 &&
                               !(sigCtx.countAhead == 2 && sigCtx.spacingBetweenLastTwoLightsMeters < 40.0) {
                                if sigCtx.countAhead == 2 &&
                                   !steps[activeIndex].dualSignalPreAnnounced &&
                                   Self.isValidDualSignalSpacing(sigCtx) &&
                                   sigCtx.distToFirstLightMeters >= 20.0 {
                                    // P3 didn't use dual-signal wording (e.g. 3 lights were ahead at 300m) ->
                                    // emit clear "過下個紅綠燈後，在第二個紅綠燈..." at P2 and finish!
                                    steps[activeIndex].previewAnnounced = true
                                    steps[activeIndex].dualSignalPreAnnounced = true
                                    steps[activeIndex].preAnnounced = true
                                    state = .waitComplete
                                    let tokens = Self.buildPreviewAnnouncement(
                                        step: spokenStep,
                                        nextStep: spokenNextStep,
                                        remainingMeters: rem,
                                        nearPreviousSignal: true,
                                        dCloseMeters: dChainCloseVal,
                                        depth: 0,
                                        language: language
                                    )
                                    return recordEmission(
                                        SHVoiceGuidanceEmission(priority: .p2PreManeuver, tokens: tokens),
                                        stepIndex: step.routeStepIndex
                                    )
                                }
                                // Otherwise (P3 already announced dual-signal, or < 20m to intervening light, or >= 3 lights):
                                // hold P2 until the vehicle passes the intervening light (`countAhead <= 1`)!
                                return nil
                            }
                        }

                        // Req #99 (v1.0.54 — Option A) + T-20270103-01: Dense unsignalized intersection anti-early-turn guard
                        // with raised `max(35.0, v * 2.5)` safety floor so P2 is never pinned down to 22m!
                        if !step.atSignal && step.category == .intersectionTurn && rem > antiEarlyTurnFloor {
                            let sigCtx = signalContextForStep(step)
                            if sigCtx.interveningSameSideUnsigIntersectionCount > 0 {
                                return nil
                            }
                        }

                        steps[activeIndex].previewAnnounced = true
                        steps[activeIndex].preAnnounced = true
                        state = .waitComplete
                        let tokens = Self.buildPreAnnouncement(
                            step: spokenStep,
                            nextStep: spokenNextStep,
                            dCloseMeters: dChainCloseVal,
                            depth: 0,
                            language: language
                        )
                        return recordEmission(
                            SHVoiceGuidanceEmission(priority: .p2PreManeuver, tokens: tokens),
                            stepIndex: step.routeStepIndex
                        )
                    }
                }
                return nil

            case .waitComplete:
                if step.isDestination && rem <= Self.arrivalTriggerRadiusMeters {
                    steps[activeIndex].postAnnounced = true
                    state = .arrived
                    // Avoid repeating "目的地就在右側/左側" if approaching prompt (`preAnnounced`) already announced the side moments earlier!
                    return recordEmission(
                        SHVoiceGuidanceEmission(
                            priority: .p1Arrival,
                            tokens: Self.buildArrivalAnnouncement(
                                side: step.destinationSide,
                                includeSide: !step.preAnnounced,
                                isLowConfidence: step.isLowConfidenceArrival,
                                language: language
                            )
                        ),
                        stepIndex: step.routeStepIndex
                    )
                }
                return nil

            case .postManeuver:
                if step.postAnnounced {
                    if rem >= dPreviewVal + dBufferVal {
                        state = .preview
                    } else {
                        // Req #99 (v1.0.54 — Option A) + T-20270103-01: Dense unsignalized intersection anti-early-turn guard
                        // with raised `max(35.0, v * 2.5)` safety floor.
                        let antiEarlyTurnFloor = max(35.0, v * 2.5)
                        if !step.atSignal && step.category == .intersectionTurn && rem > antiEarlyTurnFloor {
                            let sigCtx = signalContextForStep(step)
                            if sigCtx.interveningSameSideUnsigIntersectionCount > 0 {
                                return nil
                            }
                        }

                        steps[activeIndex].previewAnnounced = true
                        state = .preManeuver
                    }
                    continue
                }
                // T-20270101-19: The skipped fork was never spoken -> merged 「前方靠右行駛，然後請行駛左側兩車道…」
                // instead of a standalone opposite-side prompt that would mislead a driver still before the gore.
                if let catchUp = pendingForkCatchUpStep {
                    pendingForkCatchUpStep = nil
                    steps[activeIndex].postAnnounced = true
                    steps[activeIndex].previewAnnounced = true
                    state = .preManeuver
                    let spokenCatchUp = includeLaneGuidance ? catchUp : catchUp.strippingLaneGuidance()
                    let tokens = Self.buildPreAnnouncement(
                        step: spokenCatchUp,
                        nextStep: spokenStep,
                        dCloseMeters: dChainCloseVal,
                        depth: 0,
                        language: language
                    )
                    return recordEmission(
                        SHVoiceGuidanceEmission(priority: .p2PreManeuver, tokens: tokens, isPostManeuverEntry: true),
                        stepIndex: step.routeStepIndex
                    )
                }
                // T-20270101-19: Never speak a standalone opposite-side pull until the first gore is cleared.
                if shouldHoldOppositePullAfterFork(
                    step: step,
                    remainingMeters: rem,
                    currentRouteStepIndex: currentRouteStepIndex,
                    speedMps: v
                ) {
                    return nil
                }
                steps[activeIndex].postAnnounced = true

                // Straight lane-keep skips P4 & P3; tunnels skip P4 and wait in `.preview` for optional live tunnel lane P3!
                if step.isStraightLaneKeep {
                    steps[activeIndex].previewAnnounced = true
                    state = .preManeuver
                    continue
                }
                if step.isTunnelOrUnderpassEntry {
                    state = .preview
                    continue
                }

                // Req #86 (v1.0.43): Every turn completion ALWAYS delivers immediate next-step guidance
                // via the unified 4-band ladder (P1/P2 for very close, early P3 for short-medium, P4 for medium/long)!
                let postEm = emitImmediateSegmentEntryGuidance(
                    step: spokenStep,
                    nextStep: spokenNextStep,
                    rem: rem,
                    dCloseVal: dCloseVal,
                    dPostCloseVal: dPostCloseVal,
                    dPostP4MinVal: dPostP4MinVal,
                    dPreviewVal: dPreviewVal,
                    dBufferVal: dBufferVal,
                    dChainCloseVal: dChainCloseVal,
                    signalContextForStep: signalContextForStep
                )
                return recordEmission(postEm, stepIndex: step.routeStepIndex)

            case .arrived:
                return nil
            }
        }
        return nil
    }

    /// Req #86 (v1.0.43): Unified zero-silence 4-band guidance emitted immediately on entering a new segment
    /// (both right after completing a turn in `POST_MANEUVER` and at route start / reroute in `INIT_CHECK`):
    /// 1. Destination close (`rem < D_close(v)`) -> immediate P1 arrival/approaching -> `WAIT_COMPLETE`/`ARRIVED`
    /// 2. Turn very close (`rem < D_postClose(v)`, `max(95, D_pre + max(65, v*5))`) -> immediate P2 -> `WAIT_COMPLETE` (1 prompt total)
    /// 3. Short-medium (`D_postClose(v) <= rem < D_postP4Min(v)`) -> immediate **early P3** (distance + lane + turn!)
    ///    with `previewAnnounced = true`, `isPostManeuverEntry = true` -> `PRE_MANEUVER` -> P2 at `D_pre(v)` (2 prompts total, `>= 65m / 5s` apart)
    /// 4. Medium/Long (`rem >= D_postP4Min(v)`) -> immediate P4 (`isPostManeuverEntry = true`):
    ///    - `rem < D_preview(v) + D_buffer(v)` -> skip P3 -> `PRE_MANEUVER` -> P2 (2 prompts total)
    ///    - `rem >= D_preview(v) + D_buffer(v)` -> `PREVIEW` -> P3 -> P2 (3 prompts total)
    private mutating func emitImmediateSegmentEntryGuidance(
        step: SHVoiceGuidanceStep,
        nextStep: SHVoiceGuidanceStep?,
        rem: Double,
        dCloseVal: Double,
        dPostCloseVal: Double,
        dPostP4MinVal: Double,
        dPreviewVal: Double,
        dBufferVal: Double,
        dChainCloseVal: Double,
        signalContextForStep: (SHVoiceGuidanceStep) -> SHSignalAheadContext
    ) -> SHVoiceGuidanceEmission {
        // Band 1a: Destination close (P1)
        if step.isDestination && rem < dCloseVal {
            steps[activeIndex].previewAnnounced = true
            steps[activeIndex].preAnnounced = true
            if rem <= Self.arrivalTriggerRadiusMeters {
                state = .arrived
                return SHVoiceGuidanceEmission(
                    priority: .p1Arrival,
                    tokens: Self.buildArrivalAnnouncement(
                        side: step.destinationSide,
                        isLowConfidence: step.isLowConfidenceArrival,
                        language: language
                    )
                )
            } else {
                state = .waitComplete
                return SHVoiceGuidanceEmission(
                    priority: .p1Arrival,
                    tokens: Self.buildDestinationApproachingAnnouncement(
                        side: step.destinationSide,
                        isLowConfidence: step.isLowConfidenceArrival,
                        language: language
                    )
                )
            }
        }

        // Band 1b: Next maneuver very close (`rem < D_postClose(v)`) -> immediate P2, no redundant preview!
        // Bug #121 (v1.0.49): If 2 signals are still ahead on a short block (e.g. 50m + 50m), use dual-signal wording!
        if !step.isDestination && rem < dPostCloseVal {
            steps[activeIndex].previewAnnounced = true
            steps[activeIndex].preAnnounced = true
            state = .waitComplete
            let sigCtx = signalContextForStep(step)
            if step.atSignal &&
               sigCtx.countAhead == 2 &&
               Self.isValidDualSignalSpacing(sigCtx) &&
               sigCtx.distToFirstLightMeters >= 20.0 {
                steps[activeIndex].dualSignalPreAnnounced = true
                let tokens = Self.buildPreviewAnnouncement(
                    step: step,
                    nextStep: nextStep,
                    remainingMeters: rem,
                    nearPreviousSignal: true,
                    dCloseMeters: dChainCloseVal,
                    depth: 0,
                    language: language
                )
                return SHVoiceGuidanceEmission(priority: .p2PreManeuver, tokens: tokens)
            }
            let tokens = Self.buildPreAnnouncement(
                step: step,
                nextStep: nextStep,
                dCloseMeters: dChainCloseVal,
                depth: 0,
                language: language
            )
            return SHVoiceGuidanceEmission(priority: .p2PreManeuver, tokens: tokens)
        }

        // Band 2: Short-medium segment (`D_postClose(v) <= rem < D_postP4Min(v)`) -> immediate EARLY P3!
        // Gives the driver instant distance + lane guidance + signal/turn awareness right after turning,
        // then awaits final P2 at `D_pre(v)` (guaranteed >= 35m later, zero double-talk!).
        if rem < dPostP4MinVal {
            steps[activeIndex].previewAnnounced = true
            state = .preManeuver
            let sigCtx = signalContextForStep(step)
            let nearPrevSignal = step.atSignal &&
                sigCtx.countAhead == 2 &&
                Self.isValidDualSignalSpacing(sigCtx) &&
                sigCtx.distToFirstLightMeters >= 35.0
            if nearPrevSignal {
                steps[activeIndex].dualSignalPreAnnounced = true
            }
            let tokens = Self.buildPreviewAnnouncement(
                step: step,
                nextStep: nextStep,
                remainingMeters: rem,
                nearPreviousSignal: nearPrevSignal,
                dCloseMeters: dChainCloseVal,
                depth: 0,
                language: language
            )
            return SHVoiceGuidanceEmission(priority: .p3Preview, tokens: tokens, isPostManeuverEntry: true)
        }

        // Band 3 & 4 (`rem >= D_postP4Min(v)`): Emit P4 ("繼續行駛 {距離} 後，{下一動作}") then route:
        // - `rem >= D_preview(v) + D_buffer(v)` OR real lane guidance (`step.laneSlotID != nil`, D-10) OR `rem >= D_preview(v) + 60m`
        //   -> PREVIEW (P4 -> P3 -> P2) so lane guidance is announced well ahead of P2!
        // - Otherwise -> skip P3 (`previewAnnounced = true`) -> PRE_MANEUVER (P4 -> P2)
        if rem >= dPreviewVal + dBufferVal ||
           step.laneSlotID != nil ||
           rem >= dPreviewVal + 60.0 {
            state = .preview
        } else {
            steps[activeIndex].previewAnnounced = true
            state = .preManeuver
        }
        let tokens = Self.buildPostDistanceAnnouncement(step: step, remainingMeters: rem, language: language)
        return SHVoiceGuidanceEmission(priority: .p4PostManeuver, tokens: tokens, isPostManeuverEntry: true)
    }

    // MARK: - Section 5 Phrase Builders (Tokenized for TTS-First + Custom Voice Pack Override)

    /// Bug #73 & Item #2 Fix: Guard against chaining bogus turns onto U-turns, roundabouts, or zero-length overlaps,
    /// while reliably chaining consecutive turns from 5m up to `dCloseMeters` (>= 110m in city driving)!
    /// T-20270101-19: Lateral side (+1 right / -1 left / 0 none) that a fork-type maneuver pulls the driver toward.
    private static func forkPullSide(of step: SHVoiceGuidanceStep) -> Int {
        if step.isStraightLaneKeep { return 0 }
        switch step.actionSlotID {
        case "keep_right", "ramp_keep_right", "exit_freeway_right", "exit_expressway_right",
             "enter_freeway_right", "enter_expressway_right":
            return 1
        case "keep_left", "ramp_keep_left", "exit_freeway_left", "exit_expressway_left",
             "enter_freeway_left", "enter_expressway_left":
            return -1
        default:
            return 0
        }
    }

    /// T-20270101-19: Lateral side the FOLLOWING step pulls toward. Straight lane-keep advisories count with every
    /// side-biased lane slot (`lane_left` / `lane_left_two` / `lane_leftmost` and right mirrors) — the real Jianguo NB
    /// tunnel-exit route emits `lane_left_two` (3 lanes, mask 0b011), which the old `== "lane_left"` check never matched.
    private static func nextPullSide(of next: SHVoiceGuidanceStep) -> Int {
        if next.isStraightLaneKeep {
            switch next.laneSlotID {
            case "lane_left", "lane_left_two", "lane_left_three", "lane_leftmost", "lane_second_from_left":
                return -1
            case "lane_right", "lane_right_two", "lane_right_three", "lane_rightmost", "lane_second_from_right":
                return 1
            default:
                return 0
            }
        }
        switch next.actionSlotID {
        case "keep_left", "ramp_keep_left", "exit_freeway_left", "exit_expressway_left":
            return -1
        case "keep_right", "ramp_keep_right", "exit_freeway_right", "exit_expressway_right":
            return 1
        default:
            return 0
        }
    }

    /// T-20270101-19: `true` when `step` is a fork pulling one way and `next` immediately pulls the opposite way
    /// (e.g. 「靠右行駛」 -> 「請行駛左側兩車道」). Such pairs must be spoken merged before the first fork.
    static func isOppositeForkPullPair(from step: SHVoiceGuidanceStep, to next: SHVoiceGuidanceStep) -> Bool {
        let first = forkPullSide(of: step)
        let second = nextPullSide(of: next)
        return first != 0 && second != 0 && first == -second
    }

    private static func canChainNextStep(from step: SHVoiceGuidanceStep, to next: SHVoiceGuidanceStep?, dCloseMeters: Double) -> Bool {
        guard let next else { return false }
        let isOppositeKeepLaneChain = isOppositeForkPullPair(from: step, to: next)
        if step.isStraightLaneKeep || (next.isStraightLaneKeep && !isOppositeKeepLaneChain) { return false } // Bug #94: Never chain straight lane-keep advisories (except opposite keep-right/keep-left expressway splits)
        if step.isTunnelOrUnderpassEntry || next.isTunnelOrUnderpassEntry { return false } // Tunnels use standalone P2 only
        if step.actionSlotID == "turn_u" { return false } // Never chain after U-turn (Bug #66)
        if step.actionSlotID == "roundabout_enter" || next.isRoundaboutExit { return false } // Roundabout speaks exit number directly (Bug #69)
        guard next.polylineVertexIndex > step.polylineVertexIndex else { return false }
        let maxChainDist = isOppositeKeepLaneChain ? max(dCloseMeters, 300.0) : dCloseMeters
        return next.distanceFromPrevMeters >= 5.0 && next.distanceFromPrevMeters < maxChainDist
    }

    private static func localizedText(slotID: String?, fallbackZh: String, language: SHVoiceLanguage) -> String {
        guard language != .traditionalChinese else { return fallbackZh }
        if let sid = slotID {
            let loc = SHVoiceSlotCatalog.defaultText(for: sid, language: language)
            if !loc.isEmpty { return loc }
        }
        return fallbackZh
    }

    private static func englishOrdinal(_ n: UInt8) -> String {
        switch n {
        case 1: return "1st"
        case 2: return "2nd"
        case 3: return "3rd"
        default: return "\(n)th"
        }
    }

    /// Bug #69 & Item #2 (v1.0.20) + Req #74/#75 (v1.0.32–v1.0.33): Appends roundabout exit number / fast-slow lane wording
    /// with natural zh-TW, en-US, or ja-JP grammar.
    private static func actionTokens(for step: SHVoiceGuidanceStep, language: SHVoiceLanguage = .traditionalChinese) -> [SHVoiceToken] {
        if step.actionSlotID == "roundabout_enter" && step.roundaboutExitNumber > 0 {
            let enterTxt = localizedText(slotID: "roundabout_enter", fallbackZh: "進入圓環", language: language)
            let exitSlotID = SHVoiceSlotCatalog.roundaboutExitSlotID(for: step.roundaboutExitNumber)
            let exitTxt: String
            switch language {
            case .english:
                exitTxt = "take the \(englishOrdinal(step.roundaboutExitNumber)) exit"
            case .japanese:
                exitTxt = "\(step.roundaboutExitNumber)つ目の出口を出ます"
            case .traditionalChinese:
                exitTxt = "在第 \(step.roundaboutExitNumber) 個出口駛離"
            }
            var toks: [SHVoiceToken] = [
                SHVoiceToken(slotID: "roundabout_enter", text: enterTxt, pauseAfter: true),
                SHVoiceToken(slotID: exitSlotID, text: exitTxt, pauseAfter: step.laneEntryText != nil)
            ]
            if let entryText = step.laneEntryText {
                let thenTxt = localizedText(slotID: "connector_then", fallbackZh: "然後", language: language)
                let locEntry = localizedText(slotID: step.laneEntrySlotID, fallbackZh: entryText, language: language)
                toks.append(SHVoiceToken(slotID: "connector_then", text: thenTxt, pauseAfter: true))
                toks.append(SHVoiceToken(slotID: step.laneEntrySlotID, text: locEntry, pauseAfter: false))
            }
            return toks
        }
        if step.isRoundaboutExit {
            let exitRbTxt = localizedText(slotID: "roundabout_exit", fallbackZh: "請離開圓環", language: language)
            var toks: [SHVoiceToken] = [
                SHVoiceToken(slotID: "roundabout_exit", text: exitRbTxt, pauseAfter: step.laneEntryText != nil)
            ]
            if let entryText = step.laneEntryText {
                let thenTxt = localizedText(slotID: "connector_then", fallbackZh: "然後", language: language)
                let locEntry = localizedText(slotID: step.laneEntrySlotID, fallbackZh: entryText, language: language)
                toks.append(SHVoiceToken(slotID: "connector_then", text: thenTxt, pauseAfter: true))
                toks.append(SHVoiceToken(slotID: step.laneEntrySlotID, text: locEntry, pauseAfter: false))
            }
            return toks
        }
        let actTxt = localizedText(slotID: step.actionSlotID, fallbackZh: step.actionText, language: language)
        return [SHVoiceToken(slotID: step.actionSlotID, text: actTxt, pauseAfter: false)]
    }

    /// Section 5.1: `buildPreviewAnnouncement(step, nextStep, depth = 0)` (P3)
    public static func buildPreviewAnnouncement(
        step: SHVoiceGuidanceStep,
        nextStep: SHVoiceGuidanceStep?,
        remainingMeters: Double,
        nearPreviousSignal: Bool,
        dCloseMeters: Double,
        depth: Int = 0,
        language: SHVoiceLanguage = .traditionalChinese
    ) -> [SHVoiceToken] {
        var tokens: [SHVoiceToken] = []

        if step.isDestination {
            tokens.append(distancePrefixToken(forMeters: remainingMeters, pauseAfter: true, language: language))
            tokens.append(SHVoiceToken(slotID: "arrive_action", text: localizedText(slotID: "arrive_action", fallbackZh: "抵達目的地", language: language), pauseAfter: false))
            return tokens
        }

        let laneTok: SHVoiceToken? = step.laneText.map {
            SHVoiceToken(slotID: step.laneSlotID, text: localizedText(slotID: step.laneSlotID, fallbackZh: $0, language: language), pauseAfter: true)
        }

        switch language {
        case .english:
            // Natural English word order: "[In X meters, ][Use ... lane, ]{action} [at the traffic light / after the next light]"
            if step.atSignal && nearPreviousSignal {
                if let laneTok { tokens.append(laneTok) }
                tokens.append(contentsOf: actionTokens(for: step, language: .english))
                tokens.append(SHVoiceToken(slotID: "prefix_second_signal", text: SHVoiceSlotCatalog.defaultText(for: "prefix_second_signal", language: .english), pauseAfter: false))
            } else if !step.atSignal && step.isFirstIntersectionAfterSignal && step.category == .intersectionTurn {
                if let laneTok { tokens.append(laneTok) }
                tokens.append(contentsOf: actionTokens(for: step, language: .english))
                tokens.append(SHVoiceToken(slotID: "prefix_after_signal_junction", text: SHVoiceSlotCatalog.defaultText(for: "prefix_after_signal_junction", language: .english), pauseAfter: false))
            } else {
                tokens.append(distancePrefixToken(forMeters: remainingMeters, pauseAfter: true, language: .english))
                if let laneTok { tokens.append(laneTok) }
                tokens.append(contentsOf: actionTokens(for: step, language: .english))
                if step.atSignal {
                    tokens.append(SHVoiceToken(slotID: "prefix_at_signal", text: SHVoiceSlotCatalog.defaultText(for: "prefix_at_signal", language: .english), pauseAfter: false))
                }
            }
        case .japanese:
            // Natural Japanese SOV word order: "[Xメートル先、][車線案内、][信号/交差点]{action}"
            if step.atSignal && nearPreviousSignal {
                if let laneTok { tokens.append(laneTok) }
                tokens.append(SHVoiceToken(slotID: "prefix_second_signal", text: SHVoiceSlotCatalog.defaultText(for: "prefix_second_signal", language: .japanese), pauseAfter: false))
                tokens.append(contentsOf: actionTokens(for: step, language: .japanese))
            } else if !step.atSignal && step.isFirstIntersectionAfterSignal && step.category == .intersectionTurn {
                if let laneTok { tokens.append(laneTok) }
                tokens.append(SHVoiceToken(slotID: "prefix_after_signal_junction", text: SHVoiceSlotCatalog.defaultText(for: "prefix_after_signal_junction", language: .japanese), pauseAfter: false))
                tokens.append(contentsOf: actionTokens(for: step, language: .japanese))
            } else {
                tokens.append(distancePrefixToken(forMeters: remainingMeters, pauseAfter: true, language: .japanese))
                if let laneTok { tokens.append(laneTok) }
                if step.atSignal {
                    tokens.append(SHVoiceToken(slotID: "prefix_at_signal", text: SHVoiceSlotCatalog.defaultText(for: "prefix_at_signal", language: .japanese), pauseAfter: false))
                }
                tokens.append(contentsOf: actionTokens(for: step, language: .japanese))
            }
        case .traditionalChinese:
            // Mutually exclusive 3-way zh-TW base body (with Bug #74 crisp clause pauses!)
            if step.atSignal && nearPreviousSignal {
                if let laneTok { tokens.append(laneTok) }
                tokens.append(SHVoiceToken(slotID: "prefix_second_signal", text: "過下個紅綠燈後，在第二個紅綠燈", pauseAfter: false))
                tokens.append(contentsOf: actionTokens(for: step, language: .traditionalChinese))
            } else if !step.atSignal && step.isFirstIntersectionAfterSignal && step.category == .intersectionTurn {
                if let laneTok { tokens.append(laneTok) }
                tokens.append(SHVoiceToken(slotID: "prefix_after_signal_junction", text: "過紅綠燈後的下個路口", pauseAfter: false))
                tokens.append(contentsOf: actionTokens(for: step, language: .traditionalChinese))
            } else {
                tokens.append(distancePrefixToken(forMeters: remainingMeters, pauseAfter: true, language: .traditionalChinese))
                if let laneTok { tokens.append(laneTok) }
                if step.atSignal {
                    tokens.append(SHVoiceToken(slotID: "prefix_at_signal", text: "在紅綠燈", pauseAfter: false))
                }
                tokens.append(contentsOf: actionTokens(for: step, language: .traditionalChinese))
            }
        }

        // Consecutive maneuver chaining (strictly depth == 0)
        if depth == 0 {
            let thenTxt = localizedText(slotID: "connector_then", fallbackZh: "然後", language: language)
            if let next = nextStep, canChainNextStep(from: step, to: next, dCloseMeters: dCloseMeters) {
                if let last = tokens.popLast() {
                    tokens.append(SHVoiceToken(slotID: last.slotID, text: last.text, pauseAfter: true))
                }
                tokens.append(SHVoiceToken(slotID: "connector_then", text: thenTxt, pauseAfter: true))
                tokens.append(contentsOf: buildPreAnnouncement(
                    step: next,
                    nextStep: nil,
                    dCloseMeters: dCloseMeters,
                    depth: depth + 1,
                    language: language
                ))
            } else if !step.isRoundaboutExit && step.actionSlotID != "roundabout_enter", let entryText = step.laneEntryText {
                if let last = tokens.popLast() {
                    tokens.append(SHVoiceToken(slotID: last.slotID, text: last.text, pauseAfter: true))
                }
                tokens.append(SHVoiceToken(slotID: "connector_then", text: thenTxt, pauseAfter: true))
                tokens.append(SHVoiceToken(
                    slotID: step.laneEntrySlotID,
                    text: localizedText(slotID: step.laneEntrySlotID, fallbackZh: entryText, language: language),
                    pauseAfter: false
                ))
            }
        }
        return tokens
    }

    /// Section 5.2: `buildPreAnnouncement(step, nextStep, depth = 0)` (P2)
    public static func buildPreAnnouncement(
        step: SHVoiceGuidanceStep,
        nextStep: SHVoiceGuidanceStep?,
        dCloseMeters: Double,
        depth: Int = 0,
        language: SHVoiceLanguage = .traditionalChinese
    ) -> [SHVoiceToken] {
        var tokens: [SHVoiceToken] = []

        if step.isDestination {
            if depth >= 1 {
                tokens.append(SHVoiceToken(slotID: "arrive_action", text: localizedText(slotID: "arrive_action", fallbackZh: "抵達目的地", language: language), pauseAfter: false))
            } else {
                tokens.append(contentsOf: buildDestinationApproachingAnnouncement(side: step.destinationSide, language: language))
            }
            return tokens
        }

        if step.isStraightLaneKeep {
            if let laneText = step.laneText {
                tokens.append(SHVoiceToken(
                    slotID: step.laneSlotID,
                    text: localizedText(slotID: step.laneSlotID, fallbackZh: laneText, language: language),
                    pauseAfter: true
                ))
            }
            tokens.append(SHVoiceToken(
                slotID: "go_straight",
                text: localizedText(slotID: "go_straight", fallbackZh: "繼續行駛", language: language),
                pauseAfter: false
            ))
            return tokens
        }

        let shouldSpeakChainedLane = (depth == 0) || (step.distanceFromPrevMeters >= 35.0)
        if shouldSpeakChainedLane, let laneText = step.laneText {
            tokens.append(SHVoiceToken(
                slotID: step.laneSlotID,
                text: localizedText(slotID: step.laneSlotID, fallbackZh: laneText, language: language),
                pauseAfter: true
            ))
        }

        if step.isRoundaboutExit || depth >= 1 {
            // Chained immediate follow-up maneuver (depth >= 1) after "然後 / then / そのあとすぐ":
            // Omit redundant spatial prefixes ("前方路口 / 在紅綠燈 / 前方 / at the intersection ahead / 前方の交差点を").
            tokens.append(contentsOf: actionTokens(for: step, language: language))
        } else if language == .english {
            // Natural English: "[Use ... lane, ]{action} [at the traffic light / at the intersection ahead / ahead]"
            tokens.append(contentsOf: actionTokens(for: step, language: .english))
            if step.atSignal {
                tokens.append(SHVoiceToken(slotID: "prefix_at_signal", text: SHVoiceSlotCatalog.defaultText(for: "prefix_at_signal", language: .english), pauseAfter: false))
            } else {
                switch step.category {
                case .intersectionTurn:
                    tokens.append(SHVoiceToken(slotID: "prefix_next_junction", text: SHVoiceSlotCatalog.defaultText(for: "prefix_next_junction", language: .english), pauseAfter: false))
                case .rampOrHighway, .facilityOrSpecial:
                    tokens.append(SHVoiceToken(slotID: "prefix_ahead", text: SHVoiceSlotCatalog.defaultText(for: "prefix_ahead", language: .english), pauseAfter: false))
                case .destination:
                    break
                }
            }
        } else if language == .japanese {
            if step.atSignal {
                tokens.append(SHVoiceToken(slotID: "prefix_at_signal", text: SHVoiceSlotCatalog.defaultText(for: "prefix_at_signal", language: .japanese), pauseAfter: false))
            } else {
                switch step.category {
                case .intersectionTurn:
                    tokens.append(SHVoiceToken(slotID: "prefix_next_junction", text: SHVoiceSlotCatalog.defaultText(for: "prefix_next_junction", language: .japanese), pauseAfter: false))
                case .rampOrHighway, .facilityOrSpecial:
                    tokens.append(SHVoiceToken(slotID: "prefix_ahead", text: SHVoiceSlotCatalog.defaultText(for: "prefix_ahead", language: .japanese), pauseAfter: true))
                case .destination:
                    break
                }
            }
            tokens.append(contentsOf: actionTokens(for: step, language: .japanese))
        } else {
            if step.atSignal {
                tokens.append(SHVoiceToken(slotID: "prefix_at_signal", text: "在紅綠燈", pauseAfter: false))
            } else {
                switch step.category {
                case .intersectionTurn:
                    tokens.append(SHVoiceToken(slotID: "prefix_next_junction", text: "前方路口", pauseAfter: false))
                case .rampOrHighway, .facilityOrSpecial:
                    tokens.append(SHVoiceToken(slotID: "prefix_ahead", text: "前方", pauseAfter: false))
                case .destination:
                    break
                }
            }
            tokens.append(contentsOf: actionTokens(for: step, language: .traditionalChinese))
        }

        if depth == 0 {
            let thenTxt = localizedText(slotID: "connector_then", fallbackZh: "然後", language: language)
            if let next = nextStep, canChainNextStep(from: step, to: next, dCloseMeters: dCloseMeters) {
                if let last = tokens.popLast() {
                    tokens.append(SHVoiceToken(slotID: last.slotID, text: last.text, pauseAfter: true))
                }
                tokens.append(SHVoiceToken(slotID: "connector_then", text: thenTxt, pauseAfter: true))
                tokens.append(contentsOf: buildPreAnnouncement(
                    step: next,
                    nextStep: nil,
                    dCloseMeters: dCloseMeters,
                    depth: depth + 1,
                    language: language
                ))
            } else if !step.isRoundaboutExit && step.actionSlotID != "roundabout_enter", let entryText = step.laneEntryText {
                if let last = tokens.popLast() {
                    tokens.append(SHVoiceToken(slotID: last.slotID, text: last.text, pauseAfter: true))
                }
                tokens.append(SHVoiceToken(slotID: "connector_then", text: thenTxt, pauseAfter: true))
                tokens.append(SHVoiceToken(
                    slotID: step.laneEntrySlotID,
                    text: localizedText(slotID: step.laneEntrySlotID, fallbackZh: entryText, language: language),
                    pauseAfter: false
                ))
            }
        }
        return tokens
    }

    /// Section 5.3 Branch 3: Unified P4 post-maneuver & departure announcement.
    /// Req #90 (v1.0.48): Binds distance token directly to customizable distance slots (`dist_50m`–`dist_20km`, 50m–20km)
    /// so custom recorded `.svoice` voice packs speak BOTH P3 and P4 distances using recorded audio clips!
    public static func buildPostDistanceAnnouncement(
        step: SHVoiceGuidanceStep,
        remainingMeters: Double,
        language: SHVoiceLanguage = .traditionalChinese
    ) -> [SHVoiceToken] {
        let distToken = distancePrefixToken(forMeters: remainingMeters, pauseAfter: true, language: language)
        var tokens: [SHVoiceToken] = [
            SHVoiceToken(slotID: "prefix_continue", text: localizedText(slotID: "prefix_continue", fallbackZh: "繼續行駛", language: language), pauseAfter: false),
            distToken
        ]
        if language == .english {
            tokens.append(SHVoiceToken(slotID: "connector_then", text: "then", pauseAfter: false))
        }
        if step.isDestination {
            tokens.append(SHVoiceToken(slotID: "arrive_action", text: localizedText(slotID: "arrive_action", fallbackZh: "抵達目的地", language: language), pauseAfter: false))
        } else {
            tokens.append(contentsOf: actionTokens(for: step, language: language))
        }
        return tokens
    }

    /// Section 5.3 / 5.4: Approaching destination prompt
    public static func buildDestinationApproachingAnnouncement(
        side: SHDestinationSide,
        isLowConfidence: Bool = false,
        language: SHVoiceLanguage = .traditionalChinese
    ) -> [SHVoiceToken] {
        if isLowConfidence {
            let nearTxt: String = {
                switch language {
                case .english: return "Approaching near your destination"
                case .japanese: return "目的地付近に近づいています"
                case .traditionalChinese: return "即將抵達目的地附近"
                }
            }()
            return [SHVoiceToken(slotID: nil, text: nearTxt, pauseAfter: false)]
        }
        switch side {
        case .left:
            return [SHVoiceToken(slotID: "dest_on_left", text: localizedText(slotID: "dest_on_left", fallbackZh: "目的地就在您的左側", language: language), pauseAfter: false)]
        case .right:
            return [SHVoiceToken(slotID: "dest_on_right", text: localizedText(slotID: "dest_on_right", fallbackZh: "目的地就在您的右側", language: language), pauseAfter: false)]
        case .ahead:
            return [SHVoiceToken(slotID: "dest_ahead", text: localizedText(slotID: "dest_ahead", fallbackZh: "目的地就在前方", language: language), pauseAfter: false)]
        }
    }

    /// Section 5.4: Final arrival announcement (P1).
    /// Bug #122 (v1.0.50): Binds left/right side tokens directly to customizable slots `dest_on_left` / `dest_on_right`
    /// instead of `slotID: nil` so custom `.svoice` voice packs NEVER fall back to System TTS upon arrival!
    public static func buildArrivalAnnouncement(
        side: SHDestinationSide,
        includeSide: Bool = true,
        isLowConfidence: Bool = false,
        language: SHVoiceLanguage = .traditionalChinese
    ) -> [SHVoiceToken] {
        if isLowConfidence {
            let arrivedNearTxt: String = {
                switch language {
                case .english: return "You have arrived near your destination"
                case .japanese: return "目的地付近に到着しました"
                case .traditionalChinese: return "已抵達目的地附近"
                }
            }()
            return [SHVoiceToken(slotID: nil, text: arrivedNearTxt, pauseAfter: false)]
        }
        let arrivedTxt = localizedText(slotID: "arrived", fallbackZh: "已抵達目的地", language: language)
        guard includeSide else {
            return [SHVoiceToken(slotID: "arrived", text: arrivedTxt, pauseAfter: false)]
        }
        switch side {
        case .left:
            return [
                SHVoiceToken(slotID: "arrived", text: arrivedTxt, pauseAfter: true),
                SHVoiceToken(slotID: "dest_on_left", text: localizedText(slotID: "dest_on_left", fallbackZh: "目的地就在您的左側", language: language), pauseAfter: false)
            ]
        case .right:
            return [
                SHVoiceToken(slotID: "arrived", text: arrivedTxt, pauseAfter: true),
                SHVoiceToken(slotID: "dest_on_right", text: localizedText(slotID: "dest_on_right", fallbackZh: "目的地就在您的右側", language: language), pauseAfter: false)
            ]
        case .ahead:
            return [SHVoiceToken(slotID: "arrived", text: arrivedTxt, pauseAfter: false)]
        }
    }

    // MARK: - Formatting & Classification Helpers

    /// Req #90 (v1.0.48): Maps `[0m, 20.5km]` to full customizable distance slots (`dist_50m`–`dist_20km`: 50m–900m, 1–20km).
    public static func distancePrefixToken(
        forMeters meters: Double,
        pauseAfter: Bool,
        language: SHVoiceLanguage = .traditionalChinese
    ) -> SHVoiceToken {
        if let slotID = SHVoiceSlotCatalog.distanceSlotID(forMeters: meters) {
            let text = SHVoiceSlotCatalog.defaultText(for: slotID, language: language)
            return SHVoiceToken(slotID: slotID, text: text, pauseAfter: pauseAfter)
        }
        // Ultra-long highway segment (> 20.5 km): dynamic integer kilometers
        let roundedKm = max(21, Int((meters / 1000.0).rounded()))
        let text: String = {
            switch language {
            case .english: return "In \(roundedKm) kilometers"
            case .japanese: return "\(roundedKm)キロ先"
            case .traditionalChinese: return "\(roundedKm) 公里後"
            }
        }()
        return SHVoiceToken(slotID: nil, text: text, pauseAfter: pauseAfter)
    }

    public static func formatPostDistanceAfterText(
        forMeters meters: Double,
        language: SHVoiceLanguage = .traditionalChinese
    ) -> String {
        if meters >= 950.0 {
            let km = (meters / 100.0).rounded() / 10.0
            if Swift.abs(km - 1.0) < 0.05 {
                switch language {
                case .english: return "1 kilometer"
                case .japanese: return "1キロ直進し"
                case .traditionalChinese: return " 1 公里後"
                }
            }
            if km.truncatingRemainder(dividingBy: 1.0) == 0 {
                switch language {
                case .english: return "\(Int(km)) kilometers"
                case .japanese: return "\(Int(km))キロ直進し"
                case .traditionalChinese: return " \(Int(km)) 公里後"
                }
            }
            switch language {
            case .english: return String(format: "%.1f kilometers", km)
            case .japanese: return String(format: "%.1fキロ直進し", km)
            case .traditionalChinese: return String(format: " %.1f 公里後", km)
            }
        }
        let rounded100 = max(100, Int((meters / 100.0).rounded()) * 100)
        switch language {
        case .english: return "\(rounded100) meters"
        case .japanese: return "\(rounded100)メートル直進し"
        case .traditionalChinese: return " \(rounded100) 公尺後"
        }
    }

    public static func classifyCategory(maneuver: SHManeuverKind, voiceCode: String) -> SHManeuverCategory {
        if maneuver == .arrive || voiceCode == "arrived" {
            return .destination
        }
        switch voiceCode {
        case "enter_underpass", "enter_tunnel", "roundabout_enter", "roundabout_exit":
            return .facilityOrSpecial
        case "enter_viaduct", "exit_freeway", "enter_freeway", "ramp_exit_right", "ramp_exit_left", "enter_expressway", "enter_fast_lane", "enter_slow_lane",
             "ramp_keep_right", "exit_freeway_left", "exit_freeway_right", "ramp_keep_left", "ramp_turn_left", "ramp_turn_right", "enter_expressway_left", "enter_expressway_right",
             "enter_freeway_left", "enter_freeway_right", "exit_expressway", "exit_expressway_left", "exit_expressway_right", "keep_right", "keep_left":
            return .rampOrHighway
        default:
            break
        }
        switch maneuver {
        case .enterTunnel, .enterRoundabout:
            return .facilityOrSpecial
        case .enterRamp, .enterRampLeft:
            return .rampOrHighway
        default:
            return .intersectionTurn
        }
    }

    public static func actionTokenInfo(for step: SHRouteStep) -> (String, String) {
        let code = step.voiceKey
        // Req #100 (v1.0.54): Standalone same-road fast <-> slow lane shift speaks "進入快車道" / "進入慢車道"
        // as a first-class maneuver action through the full P4 -> P3 -> P2 pipeline!
        if code == "enter_fast_lane" { return ("enter_fast_lane", "進入快車道") }
        if code == "enter_slow_lane" { return ("enter_slow_lane", "進入慢車道") }
        let fromCatalog = SHVoiceSlotCatalog.defaultText(for: code)
        if !fromCatalog.isEmpty {
            return (code, fromCatalog)
        }
        switch step.maneuver {
        case .turnRight:        return ("turn_right", "右轉")
        case .turnLeft:         return ("turn_left", "左轉")
        case .slightRight:      return ("turn_slight_right", "微右轉")
        case .slightLeft:       return ("turn_slight_left", "微左轉")
        case .sharpRight:       return ("turn_sharp_right", "急右轉")
        case .sharpLeft:        return ("turn_sharp_left", "急左轉")
        case .uTurn:            return ("turn_u", "迴轉")
        case .twoStageLeftTurn: return ("turn_two_stage_left", "兩段式左轉")
        case .enterRamp:        return ("ramp_keep_right", "靠右上匝道")
        case .enterRampLeft:    return ("ramp_keep_left", "靠左上匝道")
        case .enterRoundabout:  return ("roundabout_enter", "進入圓環")
        case .enterTunnel:      return ("enter_tunnel", "進入隧道")
        case .arrive:           return ("arrive_action", "抵達目的地")
        default:                return ("go_straight", "繼續行駛")
        }
    }

    public static func laneTokenInfo(laneCount: UInt8, mask: UInt8) -> (String, String)? {
        guard laneCount >= 2, mask != 0 else { return nil }
        let total = Int(min(laneCount, 8))
        var active: [Int] = []
        active.reserveCapacity(total)
        for idx in 0..<total {
            if (mask & UInt8(1 << idx)) != 0 {
                active.append(idx)
            }
        }
        guard !active.isEmpty, active.count < total,
              let firstIdx = active.first, let lastIdx = active.last else {
            return nil
        }
        let count = active.count
        let isContiguous = (lastIdx - firstIdx + 1 == count)

        if !isContiguous {
            // Split/non-contiguous mask (e.g. 3-lane 0b101 avoiding a center bus/closed lane):
            // NEVER misclassify as "left two lanes" when outer lanes on both sides are recommended.
            if firstIdx == 0 && lastIdx == total - 1 {
                return ("lane_outer_two", "請行駛左右兩側車道")
            } else if firstIdx == 0 {
                return ("lane_left", "請行駛左側車道")
            } else if lastIdx == total - 1 {
                return ("lane_right", "請行駛右側車道")
            } else {
                return ("lane_middle", "請行駛中間車道")
            }
        }

        if firstIdx == 0 {
            switch count {
            case 1:  return total >= 3 ? ("lane_leftmost", "請行駛最左側車道") : ("lane_left", "請行駛左側車道")
            case 2:  return ("lane_left_two", "請行駛左側兩車道")
            case 3:  return ("lane_left_three", "請行駛左側三車道")
            default: return ("lane_left", "請行駛左側車道")
            }
        } else if lastIdx == total - 1 {
            switch count {
            case 1:  return total >= 3 ? ("lane_rightmost", "請行駛最右側車道") : ("lane_right", "請行駛右側車道")
            case 2:  return ("lane_right_two", "請行駛右側兩車道")
            case 3:  return ("lane_right_three", "請行駛右側三車道")
            default: return ("lane_right", "請行駛右側車道")
            }
        } else {
            switch count {
            case 1:
                if total >= 4 && firstIdx * 2 != total - 1 {
                    if firstIdx == 1 {
                        return ("lane_second_from_left", "請行駛左起第二車道")
                    }
                    if firstIdx == total - 2 {
                        return ("lane_second_from_right", "請行駛右起第二車道")
                    }
                }
                return ("lane_middle", "請行駛中間車道")
            case 2:
                return ("lane_middle_two", "請行駛中間兩車道")
            case 3:
                return ("lane_middle_three", "請行駛中間三車道")
            default:
                return ("lane_middle", "請行駛中間車道")
            }
        }
    }

    public static func computeDestinationSide(
        polyline: [CLLocationCoordinate2D],
        destination: CLLocationCoordinate2D?,
        minBacktrackVertexIndex: Int = 0,
        roadFRC: UInt8 = 5
    ) -> SHDestinationSide {
        guard let dest = destination, CLLocationCoordinate2DIsValid(dest), polyline.count >= 2 else {
            return .ahead
        }
        let endIdx = polyline.count - 1
        let floorIdx = min(max(0, minBacktrackVertexIndex), endIdx - 1)
        let end = polyline[endIdx]
        var prevIdx = endIdx - 1
        let cosLat = cos(end.latitude * .pi / 180.0)
        while prevIdx > floorIdx {
            let p = polyline[prevIdx]
            let dx = (end.longitude - p.longitude) * 111_320.0 * cosLat
            let dy = (end.latitude - p.latitude) * 111_132.0
            if hypot(dx, dy) >= 8.0 { break }
            prevIdx -= 1
        }
        let start = polyline[prevIdx]
        let vx = (end.longitude - start.longitude) * 111_320.0 * cosLat
        let vy = (end.latitude - start.latitude) * 111_132.0
        let vLen = hypot(vx, vy)
        guard vLen > 1.0 else { return .ahead }

        let dx = (dest.longitude - end.longitude) * 111_320.0 * cosLat
        let dy = (dest.latitude - end.latitude) * 111_132.0
        // 2D cross product (v x d) / |v|: positive = left of travel vector, negative = right of travel vector
        let signedLateralMeters = (vx * dy - vy * dx) / vLen
        // Narrow alleys (FRC >= 8) use ±1.8m deadzone; regular/major roads use ±2.5m.
        let deadzoneMeters: Double = (roadFRC >= 8) ? 1.8 : 2.5
        if signedLateralMeters >= deadzoneMeters {
            return .left
        } else if signedLateralMeters <= -deadzoneMeters {
            return .right
        }
        return .ahead
    }
}
