import XCTest
import AVFoundation
import CoreLocation
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift
@testable import Shiori

final class NavVoiceGuidanceEngineTests: XCTestCase {

    private func makeStep(
        routeIdx: Int,
        distFromPrev: Double,
        category: SHManeuverCategory = .intersectionTurn,
        isDestination: Bool = false,
        destSide: SHDestinationSide = .ahead,
        atSignal: Bool = false,
        firstAfterSignal: Bool = false,
        roundaboutExitNumber: UInt8 = 0,
        isRoundaboutExit: Bool = false,
        roadFRC: UInt8 = 4,
        actionSlot: String = "turn_right",
        actionText: String = "右轉",
        laneSlot: String? = nil,
        laneText: String? = nil,
        laneEntrySlot: String? = nil,
        laneEntryText: String? = nil
    ) -> SHVoiceGuidanceStep {
        SHVoiceGuidanceStep(
            routeStepIndex: routeIdx,
            polylineVertexIndex: routeIdx * 10,
            distanceFromPrevMeters: distFromPrev,
            category: category,
            isDestination: isDestination,
            destinationSide: destSide,
            atSignal: atSignal,
            isFirstIntersectionAfterSignal: firstAfterSignal,
            roundaboutExitNumber: roundaboutExitNumber,
            isRoundaboutExit: isRoundaboutExit,
            roadFRC: roadFRC,
            actionSlotID: actionSlot,
            actionText: actionText,
            laneSlotID: laneSlot,
            laneText: laneText,
            laneEntrySlotID: laneEntrySlot,
            laneEntryText: laneEntryText
        )
    }

    /// Verifies dynamic speed threshold clamping (Section 4, v1.0.28).
    func testDynamicDistanceThresholds() {
        XCTAssertEqual(NavVoiceGuidanceEngine.defaultBufferMeters, 150.0, accuracy: 0.01)

        // <= 30 km/h (8.33 m/s)
        XCTAssertEqual(NavVoiceGuidanceEngine.dClose(speedMps: 30.0 / 3.6), 50.0, accuracy: 0.1)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPre(speedMps: 30.0 / 3.6), 60.0, accuracy: 0.1)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPostP4Min(speedMps: 30.0 / 3.6), 250.0, accuracy: 0.1)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPreview(speedMps: 30.0 / 3.6), 300.0, accuracy: 0.1)

        // 40 km/h (11.11 m/s)
        XCTAssertEqual(NavVoiceGuidanceEngine.dClose(speedMps: 40.0 / 3.6), 55.56, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPre(speedMps: 40.0 / 3.6), 77.78, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPostP4Min(speedMps: 40.0 / 3.6), 250.0, accuracy: 0.1)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPreview(speedMps: 40.0 / 3.6), 300.0, accuracy: 0.1)

        // 50 km/h (13.89 m/s)
        XCTAssertEqual(NavVoiceGuidanceEngine.dClose(speedMps: 50.0 / 3.6), 69.44, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPre(speedMps: 50.0 / 3.6), 97.22, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPostP4Min(speedMps: 50.0 / 3.6), 250.0, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPreview(speedMps: 50.0 / 3.6), 305.56, accuracy: 0.2)

        // 100 km/h (27.78 m/s)
        XCTAssertEqual(NavVoiceGuidanceEngine.dClose(speedMps: 100.0 / 3.6), 138.89, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPre(speedMps: 100.0 / 3.6), 194.44, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPostP4Min(speedMps: 100.0 / 3.6), 500.0, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPreview(speedMps: 100.0 / 3.6), 611.11, accuracy: 0.2)

        // 140 km/h (38.89 m/s) upper clamps
        XCTAssertEqual(NavVoiceGuidanceEngine.dPostP4Min(speedMps: 140.0 / 3.6), 500.0, accuracy: 0.1)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPreview(speedMps: 140.0 / 3.6), 800.0, accuracy: 0.1)
    }

    /// S1, S2, S3, S5: Signalized, Dual-Signal, First-After-Signal, and Lane Guidance Previews.
    func testPreviewScenariosS1ToS5() {
        let s1 = makeStep(routeIdx: 1, distFromPrev: 800, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
        let e1 = SHVoiceGuidanceEmission(
            priority: .p3Preview,
            tokens: NavVoiceGuidanceEngine.buildPreviewAnnouncement(
                step: s1, nextStep: nil, remainingMeters: 500, nearPreviousSignal: false, dCloseMeters: 70
            )
        )
        XCTAssertEqual(e1.renderedDefaultText, "500 公尺後，在紅綠燈左轉")

        // S2: Dual signal
        let s2 = makeStep(routeIdx: 1, distFromPrev: 300, atSignal: true, actionSlot: "turn_right", actionText: "右轉")
        let e2 = SHVoiceGuidanceEmission(
            priority: .p3Preview,
            tokens: NavVoiceGuidanceEngine.buildPreviewAnnouncement(
                step: s2, nextStep: nil, remainingMeters: 220, nearPreviousSignal: true, dCloseMeters: 70
            )
        )
        XCTAssertEqual(e2.renderedDefaultText, "過下個紅綠燈後，在第二個紅綠燈右轉")

        // S3: First unsignalized intersection after signal
        let s3 = makeStep(routeIdx: 1, distFromPrev: 260, atSignal: false, firstAfterSignal: true, actionSlot: "turn_right", actionText: "右轉")
        let e3 = SHVoiceGuidanceEmission(
            priority: .p3Preview,
            tokens: NavVoiceGuidanceEngine.buildPreviewAnnouncement(
                step: s3, nextStep: nil, remainingMeters: 220, nearPreviousSignal: false, dCloseMeters: 70
            )
        )
        XCTAssertEqual(e3.renderedDefaultText, "過紅綠燈後的下個路口右轉")

        // S5: With lane guidance
        let s5 = makeStep(
            routeIdx: 1, distFromPrev: 700, atSignal: true,
            actionSlot: "turn_left", actionText: "左轉",
            laneSlot: "lane_left_two", laneText: "請行駛左側兩車道"
        )
        let e5Prev = SHVoiceGuidanceEmission(
            priority: .p3Preview,
            tokens: NavVoiceGuidanceEngine.buildPreviewAnnouncement(
                step: s5, nextStep: nil, remainingMeters: 500, nearPreviousSignal: false, dCloseMeters: 70
            )
        )
        let e5Pre = SHVoiceGuidanceEmission(
            priority: .p2PreManeuver,
            tokens: NavVoiceGuidanceEngine.buildPreAnnouncement(step: s5, nextStep: nil, dCloseMeters: 70)
        )
        XCTAssertEqual(e5Prev.renderedDefaultText, "500 公尺後，請行駛左側兩車道，在紅綠燈左轉")
        XCTAssertEqual(e5Pre.renderedDefaultText, "請行駛左側兩車道，在紅綠燈左轉")
    }

    /// S9: Triple close turns (A signal left -> 60m B unsignalized right -> 50m C signal left) enforcing depth <= 1
    /// and direct P2 substitution in POST_MANEUVER without duplicate PRE_MANEUVER!
    func testTripleCloseTurnsS9() {
        let stepA = makeStep(routeIdx: 1, distFromPrev: 500, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
        let stepB = makeStep(routeIdx: 2, distFromPrev: 60, atSignal: false, actionSlot: "turn_right", actionText: "右轉")
        let stepC = makeStep(routeIdx: 3, distFromPrev: 50, atSignal: true, actionSlot: "turn_left", actionText: "左轉")

        var engine = NavVoiceGuidanceEngine()
        engine.reset(steps: [stepA, stepB, stepC], initialSpeedKmh: 50.0) // D_close ≈ 69.4m, D_pre ≈ 97.2m, D_preview = 250m

        // At 90m before A: triggers P2 chaining A -> B only (never C!)
        let emA = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 90.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertEqual(emA?.priority, .p2PreManeuver)
        XCTAssertEqual(emA?.renderedDefaultText, "在紅綠燈左轉，然後，右轉")
        XCTAssertEqual(engine.state, .waitComplete)

        // Complete A -> advances to B (60m < D_close): POST_MANEUVER substitutes P2 chaining B -> C and skips PRE_MANEUVER!
        let emB = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 58.0 },
            currentRouteStepIndex: 2,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertEqual(emB?.priority, .p2PreManeuver)
        XCTAssertEqual(emB?.renderedDefaultText, "前方路口右轉，然後，左轉")
        XCTAssertEqual(engine.state, .waitComplete)
        XCTAssertTrue(engine.steps[1].preAnnounced)

        // Still approaching B at 20m -> must NOT re-announce B!
        let dupB = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 20.0 },
            currentRouteStepIndex: 2,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertNil(dupB)

        // Complete B -> advances to C (50m < D_close): POST_MANEUVER substitutes P2 for C alone
        let emC = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 48.0 },
            currentRouteStepIndex: 3,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertEqual(emC?.priority, .p2PreManeuver)
        XCTAssertEqual(emC?.renderedDefaultText, "在紅綠燈左轉")
        XCTAssertEqual(engine.state, .waitComplete)
    }

    /// S11: Sudden acceleration causes remaining distance to enter <= D_pre while in PREVIEW -> skips P3 and fires P2 directly.
    func testAccelerationStalenessSkipS11() {
        let stepA = makeStep(routeIdx: 1, distFromPrev: 600, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
        var engine = NavVoiceGuidanceEngine()
        engine.reset(steps: [stepA], initialSpeedKmh: 50.0)

        // First tick at 500m (>= D_preview(50) + 150m = 455.56m) -> emits departure P4 immediately, then enters PREVIEW!
        let tick1 = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 500.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertEqual(tick1?.priority, .p4PostManeuver)
        XCTAssertEqual(tick1?.renderedDefaultText, "繼續行駛500 公尺後，左轉")
        XCTAssertEqual(engine.state, .preview)

        // Accelerate to 90 km/h (D_pre = 175m) and arrive at 170m -> P3 must be skipped, P2 fires directly!
        engine.setSmoothedSpeedKmh(90.0)
        let tick2 = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 170.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertEqual(tick2?.priority, .p2PreManeuver)
        XCTAssertEqual(tick2?.renderedDefaultText, "在紅綠燈左轉")
        XCTAssertTrue(engine.steps[0].previewAnnounced)
        XCTAssertTrue(engine.steps[0].preAnnounced)
        XCTAssertEqual(engine.state, .waitComplete)
    }

    /// S14, S15, S16: Non-intersection events (ramps, expressways, tunnels) MUST omit 「路口」.
    func testNonIntersectionEventsS14ToS16() {
        // S14: Exit ramp + lane guidance
        let rampStep = makeStep(
            routeIdx: 1, distFromPrev: 1200,
            category: .rampOrHighway, atSignal: false, roadFRC: 1,
            actionSlot: "ramp_exit_right", actionText: "靠右出匝道",
            laneSlot: "lane_right", laneText: "請行駛右側車道"
        )
        let s14Pre = SHVoiceGuidanceEmission(
            priority: .p2PreManeuver,
            tokens: NavVoiceGuidanceEngine.buildPreAnnouncement(step: rampStep, nextStep: nil, dCloseMeters: 140)
        )
        XCTAssertEqual(s14Pre.renderedDefaultText, "請行駛右側車道，前方靠右出匝道")
        XCTAssertFalse(s14Pre.renderedDefaultText.contains("路口"))

        // S15: Enter expressway / tunnel
        let tunnelStep = makeStep(
            routeIdx: 2, distFromPrev: 2000,
            category: .facilityOrSpecial, atSignal: false, roadFRC: 2,
            actionSlot: "enter_tunnel", actionText: "進入隧道"
        )
        let s15Pre = SHVoiceGuidanceEmission(
            priority: .p2PreManeuver,
            tokens: NavVoiceGuidanceEngine.buildPreAnnouncement(step: tunnelStep, nextStep: nil, dCloseMeters: 100)
        )
        let s15Post = SHVoiceGuidanceEmission(
            priority: .p4PostManeuver,
            tokens: NavVoiceGuidanceEngine.buildPostDistanceAnnouncement(step: tunnelStep, remainingMeters: 2000)
        )
        XCTAssertEqual(s15Pre.renderedDefaultText, "前方進入隧道")
        XCTAssertFalse(s15Pre.renderedDefaultText.contains("路口"))
        XCTAssertEqual(s15Post.renderedDefaultText, "繼續行駛2 公里後，進入隧道")

        // S16: Signalized right turn -> 70m -> enter expressway
        let turnRight = makeStep(routeIdx: 1, distFromPrev: 500, atSignal: true, actionSlot: "turn_right", actionText: "右轉")
        let enterExpy = makeStep(
            routeIdx: 2, distFromPrev: 70,
            category: .rampOrHighway, atSignal: false, roadFRC: 1,
            actionSlot: "enter_expressway", actionText: "進入快速道路"
        )
        let s16Pre = SHVoiceGuidanceEmission(
            priority: .p2PreManeuver,
            tokens: NavVoiceGuidanceEngine.buildPreAnnouncement(step: turnRight, nextStep: enterExpy, dCloseMeters: 100)
        )
        XCTAssertEqual(s16Pre.renderedDefaultText, "在紅綠燈右轉，然後，進入快速道路")
    }

    /// S12 & S13: Destination side prompt + arrival P1.
    func testDestinationArrivalS13() {
        let turnRight = makeStep(routeIdx: 1, distFromPrev: 400, atSignal: true, actionSlot: "turn_right", actionText: "右轉")
        let destRight = makeStep(
            routeIdx: 2, distFromPrev: 45,
            category: .destination, isDestination: true, destSide: .right,
            actionSlot: "arrive_action", actionText: "抵達目的地"
        )
        var engine = NavVoiceGuidanceEngine()
        engine.reset(steps: [turnRight, destRight], initialSpeedKmh: 50.0) // D_close ≈ 69.4m

        let emTurn = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 85.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertEqual(emTurn?.renderedDefaultText, "在紅綠燈右轉，然後，抵達目的地")

        // Complete turn -> 45m to destination (< D_close, > 30m): P1 approaching side prompt
        let emApproach = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 45.0 },
            currentRouteStepIndex: 2,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertEqual(emApproach?.priority, .p1Arrival)
        XCTAssertEqual(emApproach?.renderedDefaultText, "目的地就在您的右側")

        // Bug #138 (v1.0.65): 22m is still outside the tightened 15m road-snapped arrival radius -> must NOT arrive early!
        let emStillApproaching = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 22.0 },
            currentRouteStepIndex: 2,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertNil(emStillApproaching)
        XCTAssertNotEqual(engine.state, .arrived)

        // Reach <= 15m: P1 arrival prompt -> ARRIVED
        let emArrive = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 14.0 },
            currentRouteStepIndex: 2,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertEqual(emArrive?.priority, .p1Arrival)
        XCTAssertEqual(emArrive?.renderedDefaultText, "已抵達目的地")
        XCTAssertEqual(emArrive?.tokens.map(\.slotID), ["arrived"])
        XCTAssertEqual(engine.state, .arrived)

        // Bug #130: Subsequent ticks after reaching ARRIVED must NEVER repeat the arrival announcement
        let emRepeat = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 8.0 },
            currentRouteStepIndex: 2,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertNil(emRepeat)
    }

    /// Bug #94 (v1.0.30): Straight-road turn-only trap lane step emits ONE crisp lane-keep prompt
    /// (skips P4 & P3, never speaks "繼續行駛 500 公尺後，繼續行駛", and never chains onto turns).
    func testStraightRoadTrapLaneKeepAdvisory() {
        let straightTrap = SHVoiceGuidanceStep(
            routeStepIndex: 1,
            polylineVertexIndex: 20,
            distanceFromPrevMeters: 600,
            category: .rampOrHighway,
            isDestination: false,
            destinationSide: .ahead,
            atSignal: false,
            isFirstIntersectionAfterSignal: false,
            roundaboutExitNumber: 0,
            isRoundaboutExit: false,
            roadFRC: 4,
            actionSlotID: "go_straight",
            actionText: "繼續行駛",
            laneSlotID: "lane_rightmost",
            laneText: "請行駛右側兩車道",
            laneEntrySlotID: nil,
            laneEntryText: nil,
            isStraightLaneKeep: true
        )
        let nextTurn = makeStep(routeIdx: 2, distFromPrev: 500, atSignal: true, actionSlot: "turn_right", actionText: "右轉")

        var eng = NavVoiceGuidanceEngine()
        eng.reset(steps: [straightTrap, nextTurn], initialSpeedKmh: 50.0)

        // At 500m away: must stay silent (no P4 "繼續行駛 500 公尺後，繼續行駛"!)
        let emFar = eng.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 500.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertNil(emFar)
        XCTAssertEqual(eng.state, .preManeuver)

        // At 150m away (inside 130~260m early lane-change window): emits single crisp lane advisory!
        let emTrap = eng.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 150.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertEqual(emTrap?.priority, .p3Preview)
        XCTAssertEqual(emTrap?.renderedDefaultText, "請行駛右側兩車道，繼續行駛")
        XCTAssertEqual(eng.state, .waitComplete)

        // At 60m away: must NOT repeat!
        let emDup = eng.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 60.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertNil(emDup)
    }

    /// Req #74 (v1.0.32): English voice guidance generates natural English grammar across P4/P3/P2/P1
    /// and hot-switches independently of UI language.
    func testEnglishVoiceGuidancePhrasing() {
        let stepLeft = makeStep(
            routeIdx: 1, distFromPrev: 600, atSignal: true,
            actionSlot: "turn_left", actionText: "左轉",
            laneSlot: "lane_left_two", laneText: "請行駛左側兩車道"
        )
        let prevTokens = NavVoiceGuidanceEngine.buildPreviewAnnouncement(
            step: stepLeft, nextStep: nil, remainingMeters: 500, nearPreviousSignal: false, dCloseMeters: 70, language: .english
        )
        let prevText = prevTokens.map(\.text).joined(separator: " ")
        XCTAssertTrue(prevText.contains("In 500 meters"))
        XCTAssertTrue(prevText.contains("Use the left two lanes"))
        XCTAssertTrue(prevText.contains("turn left"))
        XCTAssertTrue(prevText.contains("at the traffic light"))

        let postTokens = NavVoiceGuidanceEngine.buildPostDistanceAnnouncement(step: stepLeft, remainingMeters: 1000, language: .english)
        let postText = postTokens.map(\.text).joined(separator: " ")
        XCTAssertTrue(postText.contains("Continue straight"))
        XCTAssertTrue(postText.contains("1 kilometer"))
        XCTAssertTrue(postText.contains("turn left"))

        let arrTokens = NavVoiceGuidanceEngine.buildArrivalAnnouncement(side: .right, language: .english)
        let arrText = arrTokens.map(\.text).joined(separator: ", ")
        XCTAssertEqual(arrText, "you have arrived at your destination, your destination is on the right")
        XCTAssertEqual(arrTokens.map(\.slotID), ["arrived", "dest_on_right"])
    }

    /// Bug #69 & Req #22: Roundabout exit numbering + exit announcement & dual-signal spacing gating.
    func testRoundaboutAndDualSignalSpacingV17() {
        // Bug #69: Enter roundabout -> 2nd exit -> slow lane
        let enterRb = makeStep(
            routeIdx: 1, distFromPrev: 350,
            category: .facilityOrSpecial, atSignal: false,
            roundaboutExitNumber: 2, isRoundaboutExit: false,
            actionSlot: "roundabout_enter", actionText: "進入圓環",
            laneEntrySlot: "enter_slow_lane", laneEntryText: "進入慢車道"
        )
        let rbPreview = SHVoiceGuidanceEmission(
            priority: .p3Preview,
            tokens: NavVoiceGuidanceEngine.buildPreviewAnnouncement(
                step: enterRb, nextStep: nil, remainingMeters: 200, nearPreviousSignal: false, dCloseMeters: 70
            )
        )
        XCTAssertEqual(rbPreview.renderedDefaultText, "200 公尺後，進入圓環，在第 2 個出口駛離，然後，進入慢車道")

        // Bug #69: Approaching exit inside roundabout
        let exitRb = makeStep(
            routeIdx: 2, distFromPrev: 110,
            category: .facilityOrSpecial, atSignal: false,
            roundaboutExitNumber: 2, isRoundaboutExit: true,
            actionSlot: "roundabout_exit", actionText: "請離開圓環",
            laneEntrySlot: "enter_slow_lane", laneEntryText: "進入慢車道"
        )
        let rbExitPre = SHVoiceGuidanceEmission(
            priority: .p2PreManeuver,
            tokens: NavVoiceGuidanceEngine.buildPreAnnouncement(step: exitRb, nextStep: nil, dCloseMeters: 70)
        )
        XCTAssertEqual(rbExitPre.renderedDefaultText, "請離開圓環，然後，進入慢車道")

        // Req #22: Dual-signal when too close (< 35m) to 1st light switches to direct signal prompt
        let sigStep = makeStep(routeIdx: 1, distFromPrev: 420, atSignal: true, actionSlot: "turn_right", actionText: "右轉")
        var eng = NavVoiceGuidanceEngine()
        eng.reset(steps: [sigStep], initialSpeedKmh: 50.0) // D_preview ≈ 305.56m, D_preview + 150 ≈ 455.56m
        // First enter PREVIEW via departure P4 (>= D_preview + D_buffer = 455.56m)
        let emInit = eng.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 500.0 },
            currentRouteStepIndex: 1,
            signalContextForStep: { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 310.0, spacingBetweenLastTwoLightsMeters: 185.0)
            }
        )
        XCTAssertEqual(emInit?.priority, .p4PostManeuver)
        XCTAssertEqual(eng.state, .preview)
        // Cross into <= D_preview(50) with < 35m to 1st light -> P3 keeps distance prefix (never strips to bare P2 200m early!)
        let em = eng.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 210.0 },
            currentRouteStepIndex: 1,
            signalContextForStep: { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 22.0, spacingBetweenLastTwoLightsMeters: 185.0)
            }
        )
        XCTAssertEqual(em?.priority, .p3Preview)
        XCTAssertEqual(em?.renderedDefaultText, "200 公尺後，在紅綠燈右轉")

        // Item #2: Consecutive urban turns 85m apart while slowing to 25 km/h MUST still chain with 「然後」!
        let c1 = makeStep(routeIdx: 1, distFromPrev: 300, atSignal: true, actionSlot: "turn_right", actionText: "右轉")
        let c2 = makeStep(routeIdx: 2, distFromPrev: 85, atSignal: false, actionSlot: "turn_left", actionText: "左轉")
        var eng2 = NavVoiceGuidanceEngine()
        eng2.reset(steps: [c1, c2], initialSpeedKmh: 25.0)
        let emChain = eng2.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 55.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertEqual(emChain?.priority, .p2PreManeuver)
        XCTAssertEqual(emChain?.renderedDefaultText, "在紅綠燈右轉，然後，左轉")
    }

    /// Req #62 (v1.0.28): Verifies POST_MANEUVER 3 distance bands at urban 40 km/h
    /// (`D_postClose = 75m`, `D_pre ≈ 77.78m`, `D_postP4Min = 250m`, `D_preview = 300m`, `D_preview + D_buffer = 450m`):
    /// - 80m ~ 249m: quiet band -> skips both P4 and P3, speaks P2 only!
    /// - 250m ~ 449m: speaks P4 + P2 (skips P3)!
    /// - >= 450m: speaks full P4 + P3 + P2!
    func testPostManeuverDistanceBandsAt40Kmh() {
        // Helper: complete step A at 40 km/h and enter POST_MANEUVER for step B at `initialRemB`
        func enterPostManeuverAt40Kmh(segmentB: Double, initialRemB: Double) -> (NavVoiceGuidanceEngine, SHVoiceGuidanceEmission?) {
            let stepA = makeStep(routeIdx: 1, distFromPrev: 500, atSignal: true, actionSlot: "turn_right", actionText: "右轉")
            let stepB = makeStep(routeIdx: 2, distFromPrev: segmentB, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
            var eng = NavVoiceGuidanceEngine()
            eng.reset(steps: [stepA, stepB], initialSpeedKmh: 40.0)
            // Trigger P2 for A so we are in WAIT_COMPLETE
            _ = eng.evaluateWithCurrentSpeed(
                remainingDistanceToStep: { _ in 70.0 },
                currentRouteStepIndex: 1,
                trafficLightsAheadCount: { _ in 1 }
            )
            XCTAssertEqual(eng.state, .waitComplete)
            // Complete A -> advance to step B in POST_MANEUVER
            let em = eng.evaluateWithCurrentSpeed(
                remainingDistanceToStep: { _ in initialRemB },
                currentRouteStepIndex: 2,
                trafficLightsAheadCount: { _ in 1 }
            )
            return (eng, em)
        }

        // Band 1 (< D_postClose(40) ≈ 92.78m, e.g. 60m & 80m): Immediate P2 -> WAIT_COMPLETE (1 prompt total!)
        for remStart in [60.0, 80.0] {
            let (eng, postEm) = enterPostManeuverAt40Kmh(segmentB: remStart, initialRemB: remStart)
            XCTAssertEqual(postEm?.priority, .p2PreManeuver, "At 40 km/h with L=\(remStart)m (<92.78m), POST_MANEUVER must immediately emit P2")
            XCTAssertEqual(postEm?.renderedDefaultText, "在紅綠燈左轉")
            XCTAssertEqual(eng.state, .waitComplete)
            XCTAssertTrue(eng.steps[1].postAnnounced)
            XCTAssertTrue(eng.steps[1].previewAnnounced)
            XCTAssertTrue(eng.steps[1].preAnnounced)
        }

        // Band 2 (92.78m ~ 249m, e.g. 110m, 160m & 249m): Immediate EARLY P3 (zero silence after turn!) -> P2 at <= 77.78m (2 prompts total!)
        for remStart in [110.0, 160.0, 249.0] {
            var (eng, postEm) = enterPostManeuverAt40Kmh(segmentB: remStart, initialRemB: remStart)
            XCTAssertEqual(postEm?.priority, .p3Preview, "At 40 km/h with L=\(remStart)m, POST_MANEUVER must immediately emit early P3")
            XCTAssertEqual(eng.state, .preManeuver)
            XCTAssertTrue(eng.steps[1].postAnnounced)
            XCTAssertTrue(eng.steps[1].previewAnnounced)
            XCTAssertFalse(eng.steps[1].preAnnounced)

            // Approaching 100m stays silent (P3 already spoken early!)
            let midEm = eng.evaluateWithCurrentSpeed(
                remainingDistanceToStep: { _ in 100.0 },
                currentRouteStepIndex: 2,
                trafficLightsAheadCount: { _ in 1 }
            )
            XCTAssertNil(midEm)

            // Crossing <= D_pre(40) = 77.78m fires P2
            let preEm = eng.evaluateWithCurrentSpeed(
                remainingDistanceToStep: { _ in 75.0 },
                currentRouteStepIndex: 2,
                trafficLightsAheadCount: { _ in 1 }
            )
            XCTAssertEqual(preEm?.priority, .p2PreManeuver)
            XCTAssertEqual(preEm?.renderedDefaultText, "在紅綠燈左轉")
            XCTAssertEqual(eng.state, .waitComplete)
        }

        // Band 3 (250m ~ 359m without lane guidance, e.g. 250m & 350m): Speaks P4, skips P3 (`previewAnnounced = true`, `.preManeuver`), then speaks P2!
        for remStart in [250.0, 350.0] {
            var (eng, postEm) = enterPostManeuverAt40Kmh(segmentB: remStart, initialRemB: remStart)
            XCTAssertEqual(postEm?.priority, .p4PostManeuver, "At 40 km/h with L=\(remStart)m, POST_MANEUVER must emit P4")
            XCTAssertEqual(eng.state, .preManeuver)
            XCTAssertTrue(eng.steps[1].postAnnounced)
            XCTAssertTrue(eng.steps[1].previewAnnounced)

            // Passing through D_preview(40) = 300m -> 240m MUST stay silent (P3 skipped!)
            let midEm = eng.evaluateWithCurrentSpeed(
                remainingDistanceToStep: { _ in 240.0 },
                currentRouteStepIndex: 2,
                trafficLightsAheadCount: { _ in 1 }
            )
            XCTAssertNil(midEm, "P3 must be skipped for L=\(remStart)m (< 360m, no lane guidance)")

            // Crossing <= D_pre(40) = 77.78m fires P2
            let preEm = eng.evaluateWithCurrentSpeed(
                remainingDistanceToStep: { _ in 75.0 },
                currentRouteStepIndex: 2,
                trafficLightsAheadCount: { _ in 1 }
            )
            XCTAssertEqual(preEm?.priority, .p2PreManeuver)
            XCTAssertEqual(preEm?.renderedDefaultText, "在紅綠燈左轉")
            XCTAssertEqual(eng.state, .waitComplete)
        }

        // Band 4 (>= D_preview(40) + 60m = 360m, e.g. 449m, 500m & 600m): Full P4 -> P3 -> P2 sequence!
        for remStart in [449.0, 500.0, 600.0] {
            var (eng, postEm) = enterPostManeuverAt40Kmh(segmentB: remStart, initialRemB: remStart)
            XCTAssertEqual(postEm?.priority, .p4PostManeuver)
            XCTAssertEqual(eng.state, .preview)
            XCTAssertTrue(eng.steps[1].postAnnounced)
            XCTAssertFalse(eng.steps[1].previewAnnounced)

            // Crossing <= D_preview(40) = 300m fires P3
            let prevEm = eng.evaluateWithCurrentSpeed(
                remainingDistanceToStep: { _ in 295.0 },
                currentRouteStepIndex: 2,
                trafficLightsAheadCount: { _ in 1 }
            )
            XCTAssertEqual(prevEm?.priority, .p3Preview)
            XCTAssertEqual(prevEm?.renderedDefaultText, "300 公尺後，在紅綠燈左轉")
            XCTAssertEqual(eng.state, .preManeuver)

            // Crossing <= D_pre(40) = 77.78m fires P2
            let preEm = eng.evaluateWithCurrentSpeed(
                remainingDistanceToStep: { _ in 75.0 },
                currentRouteStepIndex: 2,
                trafficLightsAheadCount: { _ in 1 }
            )
            XCTAssertEqual(preEm?.priority, .p2PreManeuver)
            XCTAssertEqual(preEm?.renderedDefaultText, "在紅綠燈左轉")
            XCTAssertEqual(eng.state, .waitComplete)
        }
    }

    /// Req #86 (v1.0.43): Verifies unified zero-silence INIT_CHECK 4-band routing at 40 km/h
    /// (`D_pre ≈ 77.78m`, `D_postClose ≈ 142.78m`, `D_postP4Min = 250m`, `D_preview = 300m`, `D_buffer = 180m`).
    func testTightenedInitCheckBandsAt40Kmh() {
        let stepA = makeStep(routeIdx: 1, distFromPrev: 600, atSignal: true, actionSlot: "turn_left", actionText: "左轉")

        // 1. rem < D_postClose (80m < 92.78m): immediate P2 -> WAIT_COMPLETE
        var eng1 = NavVoiceGuidanceEngine()
        eng1.reset(steps: [stepA], initialSpeedKmh: 40.0)
        let em1 = eng1.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 80.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(em1?.priority, .p2PreManeuver)
        XCTAssertEqual(eng1.state, .waitComplete)

        // 2. D_postClose <= rem < D_postP4Min (150m & 200m): immediate EARLY P3 -> PRE_MANEUVER -> P2 at 75m
        var eng2 = NavVoiceGuidanceEngine()
        eng2.reset(steps: [stepA], initialSpeedKmh: 40.0)
        let em2Init = eng2.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 200.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(em2Init?.priority, .p3Preview)
        XCTAssertEqual(eng2.state, .preManeuver)
        XCTAssertTrue(eng2.steps[0].previewAnnounced)
        let em2Pre = eng2.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 75.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(em2Pre?.priority, .p2PreManeuver)

        // 3. D_postP4Min <= rem < D_preview + 60 (350m < 360m, no lane): immediate P4 (skip P3) -> PRE_MANEUVER -> P2 at 75m
        var eng3 = NavVoiceGuidanceEngine()
        eng3.reset(steps: [stepA], initialSpeedKmh: 40.0)
        let em3Init = eng3.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 350.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(em3Init?.priority, .p4PostManeuver)
        XCTAssertEqual(eng3.state, .preManeuver)
        XCTAssertTrue(eng3.steps[0].previewAnnounced)
        let em3Pre = eng3.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 75.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(em3Pre?.priority, .p2PreManeuver)

        // 4. rem >= D_preview + D_buffer (500m >= 480m): emit departure P4 -> PREVIEW -> P3 -> P2
        var eng4 = NavVoiceGuidanceEngine()
        eng4.reset(steps: [stepA], initialSpeedKmh: 40.0)
        let em4Init = eng4.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 500.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(em4Init?.priority, .p4PostManeuver)
        XCTAssertEqual(eng4.state, .preview)
        let em4Prev = eng4.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 295.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(em4Prev?.priority, .p3Preview)
        let em4Pre = eng4.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 75.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(em4Pre?.priority, .p2PreManeuver)
    }

    /// Req #75 & #76 (v1.0.33): Verifies natural Japanese navigation phrasing and Zundamon Easter Egg slot texts.
    func testJapaneseVoiceGuidancePhrasing() {
        let stepA = makeStep(
            routeIdx: 1, distFromPrev: 600, atSignal: true,
            actionSlot: "turn_left", actionText: "左轉",
            laneSlot: "lane_left_two", laneText: "請行駛左側兩車道"
        )
        let previewToks = NavVoiceGuidanceEngine.buildPreviewAnnouncement(
            step: stepA, nextStep: nil, remainingMeters: 500.0,
            nearPreviousSignal: false, dCloseMeters: 110.0, language: .japanese
        )
        XCTAssertEqual(previewToks.map(\.text), ["500メートル先", "左側2車線を走行してください", "信号で", "左折です"])

        let postToks = NavVoiceGuidanceEngine.buildPostDistanceAnnouncement(
            step: stepA, remainingMeters: 1000.0, language: .japanese
        )
        XCTAssertEqual(postToks.map(\.text), ["このまま", "1キロ先", "左折です"])
        XCTAssertEqual(postToks[1].slotID, "dist_1km")

        // Req #90 (v1.0.48): Full 50m–900m & 1–20km customizable distance slots
        XCTAssertEqual(SHVoiceSlotCatalog.distanceSlotID(forMeters: 40), "dist_50m")
        XCTAssertEqual(SHVoiceSlotCatalog.distanceSlotID(forMeters: 150), "dist_150m")
        XCTAssertEqual(SHVoiceSlotCatalog.distanceSlotID(forMeters: 900), "dist_900m")
        XCTAssertEqual(SHVoiceSlotCatalog.distanceSlotID(forMeters: 1500), "dist_1_5km")
        XCTAssertEqual(SHVoiceSlotCatalog.distanceSlotID(forMeters: 3000), "dist_3km")
        XCTAssertEqual(SHVoiceSlotCatalog.distanceSlotID(forMeters: 12000), "dist_12km")
        XCTAssertEqual(SHVoiceSlotCatalog.distanceSlotID(forMeters: 20000), "dist_20km")
        XCTAssertNil(SHVoiceSlotCatalog.distanceSlotID(forMeters: 25000))

        let arrivalToks = NavVoiceGuidanceEngine.buildArrivalAnnouncement(side: .right, language: .japanese)
        XCTAssertEqual(arrivalToks.map(\.text), ["目的地に到着しました", "目的地は右側です"])
        XCTAssertEqual(arrivalToks.map(\.slotID), ["arrived", "dest_on_right"])

        // Req #88 & #89 (v1.0.45): Neutral Japanese default catalog contains ZERO Zundamon 「なのだ」 phrasing,
        // while VOICEVOX Zundamon character presets carry dedicated 「〜なのだ！」 lines isolated from System TTS!
        XCTAssertTrue(SHVoiceSlotCatalog.isEasterEggSlot("egg_depart"))
        XCTAssertFalse(SHVoiceSlotCatalog.isEasterEggSlot("slow_down"))
        XCTAssertEqual(
            SHVoiceSlotCatalog.defaultText(for: "egg_depart", language: .japanese),
            "出発します！安全運転で行きましょう！"
        )
        XCTAssertFalse(
            SHVoiceSlotCatalog.defaultText(for: "egg_camera_passed", language: .japanese).contains("なのだ")
        )
        XCTAssertEqual(
            SHVoiceSlotCatalog.voicevoxDefaultText(for: "egg_depart", characterName: "ずんだもん", useZundamonTone: true),
            "出発するのだ！安全運転で行くのだ！"
        )
        XCTAssertEqual(
            SHVoiceSlotCatalog.voicevoxDefaultText(for: "egg_camera_passed", characterName: "ずんだもん", useZundamonTone: true),
            "オービスを安全に通過したのだ！さすがなのだ！"
        )
        XCTAssertEqual(
            SHVoiceSlotCatalog.voicevoxDefaultText(for: "turn_left", characterName: "ずんだもん", useZundamonTone: true),
            "左折なのだ"
        )
        XCTAssertEqual(
            SHVoiceSlotCatalog.voicevoxDefaultText(for: "turn_left", characterName: "四国めたん", useZundamonTone: false),
            "左折です"
        )
    }

    /// Bug #121 / Req #95 (v1.0.49 — Option A): Dense consecutive traffic lights 50m apart must NEVER prematurely
    /// announce "在紅綠燈左轉" before clearing the intervening light!
    func testDenseTrafficLights50mApartAntiEarlyTurn() {
        // Scenario 1: 3 lights 50m apart (L1 at 100m, L2 at 50m, target L3 at 0m), 40 km/h
        do {
            let target = makeStep(routeIdx: 1, distFromPrev: 600, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
            var eng = NavVoiceGuidanceEngine(steps: [target])
            eng.updateSmoothedSpeed(speedKmh: 40.0, timestamp: 1.0)
            // Initial P4 at 600m
            _ = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 600 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 3, distToFirstLightMeters: 500, spacingBetweenLastTwoLightsMeters: 50)
            }
            // P3 at 300m: 3 lights ahead -> standard distance preview (not dual-signal yet)
            let p3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 300 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 3, distToFirstLightMeters: 200, spacingBetweenLastTwoLightsMeters: 50)
            }
            XCTAssertEqual(p3?.priority, .p3Preview)
            XCTAssertEqual(p3?.renderedDefaultText, "300 公尺後，在紅綠燈左轉")

            // P2 at 78m (past L1, 28m BEFORE L2, 78m to target L3): must say dual-signal instead of bare "在紅綠燈左轉"!
            let p2 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 78 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 28, spacingBetweenLastTwoLightsMeters: 50)
            }
            XCTAssertEqual(p2?.priority, .p2PreManeuver)
            XCTAssertEqual(p2?.renderedDefaultText, "過下個紅綠燈後，在第二個紅綠燈左轉")
            XCTAssertEqual(eng.state, .waitComplete)
        }

        // Scenario 2a: 2 lights 50m apart (L1 at 50m, target L2 at 0m), 40 km/h — at 300m (`distToFirstLight = 250m > 120m`)
        // P3 uses standard distance preview (not premature dual-signal), then P2 at 78m (`distToFirstLight = 28m <= 120m`)
        // speaks clear dual-signal wording!
        do {
            let target = makeStep(routeIdx: 1, distFromPrev: 600, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
            var eng = NavVoiceGuidanceEngine(steps: [target])
            eng.updateSmoothedSpeed(speedKmh: 40.0, timestamp: 1.0)
            _ = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 600 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 550, spacingBetweenLastTwoLightsMeters: 50)
            }
            let p3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 300 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 250, spacingBetweenLastTwoLightsMeters: 50)
            }
            XCTAssertEqual(p3?.priority, .p3Preview)
            XCTAssertEqual(p3?.renderedDefaultText, "300 公尺後，在紅綠燈左轉")

            let p2 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 78 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 28, spacingBetweenLastTwoLightsMeters: 50)
            }
            XCTAssertEqual(p2?.priority, .p2PreManeuver)
            XCTAssertEqual(p2?.renderedDefaultText, "過下個紅綠燈後，在第二個紅綠燈左轉")
            XCTAssertEqual(eng.state, .waitComplete)
        }

        // Scenario 2b: 2 lights 50m apart when early-P3 at 150m (`distToFirstLight = 100m <= 120m`) already spoke dual-signal:
        // At 78m (28m BEFORE L1) MUST hold P2, then at 48m (just PASSED L1, countAhead == 1) speaks crisp "在紅綠燈左轉"!
        do {
            let target = makeStep(routeIdx: 1, distFromPrev: 150, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
            var eng = NavVoiceGuidanceEngine(steps: [target])
            eng.updateSmoothedSpeed(speedKmh: 40.0, timestamp: 1.0)
            let earlyP3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 150 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 100, spacingBetweenLastTwoLightsMeters: 50)
            }
            XCTAssertEqual(earlyP3?.priority, .p3Preview)
            XCTAssertEqual(earlyP3?.renderedDefaultText, "過下個紅綠燈後，在第二個紅綠燈左轉")

            let held = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 78 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 28, spacingBetweenLastTwoLightsMeters: 50)
            }
            XCTAssertNil(held)
            XCTAssertEqual(eng.state, .preManeuver)

            let p2 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 48 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 1, distToFirstLightMeters: 48, spacingBetweenLastTwoLightsMeters: 9999)
            }
            XCTAssertEqual(p2?.priority, .p2PreManeuver)
            XCTAssertEqual(p2?.renderedDefaultText, "在紅綠燈左轉")
            XCTAssertEqual(eng.state, .waitComplete)
        }
    }

    /// Req #99 (v1.0.54 — Option A): Dense unsignalized intersections must hold P2 ("前方路口左轉")
    /// until clearing the intervening same-side turnable cross-street (with 22m safety floor)!
    func testDenseUnsignalizedIntersectionsHoldP2UntilCleared() {
        let target = makeStep(routeIdx: 1, distFromPrev: 500, atSignal: false, actionSlot: "turn_left", actionText: "左轉")
        var eng = NavVoiceGuidanceEngine(steps: [target])
        eng.updateSmoothedSpeed(speedKmh: 40.0, timestamp: 1.0)
        // Initial P4 at 500m
        _ = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 500 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        }
        // P3 at 300m
        let p3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 300 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        }
        XCTAssertEqual(p3?.priority, .p3Preview)
        XCTAssertEqual(p3?.renderedDefaultText, "300 公尺後，左轉")

        // At 68m (inside D_pre ~78m, BEFORE passing the first unsignalized intersection 35m ahead): MUST HOLD P2!
        let held = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 68 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        }
        XCTAssertNil(held)
        XCTAssertEqual(eng.state, .preManeuver)

        // At 32m (just cleared the intervening unsignalized intersection): immediately emits P2!
        let p2 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 32 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 0)
        }
        XCTAssertEqual(p2?.priority, .p2PreManeuver)
        XCTAssertEqual(p2?.renderedDefaultText, "前方路口左轉")
        XCTAssertEqual(eng.state, .waitComplete)
    }

    /// Req #100 (v1.0.54): Same-road fast <-> slow lane switches announce "進入慢車道" / "進入快車道" as full P4->P3->P2 actions!
    func testFastSlowLaneSwitchAnnouncedAsAction() {
        let enterSlow = makeStep(
            routeIdx: 1,
            distFromPrev: 500,
            category: .rampOrHighway,
            atSignal: false,
            actionSlot: "enter_slow_lane",
            actionText: "進入慢車道"
        )
        var eng = NavVoiceGuidanceEngine(steps: [enterSlow])
        eng.updateSmoothedSpeed(speedKmh: 40.0, timestamp: 1.0)

        let p4 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 500 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 0 })
        XCTAssertEqual(p4?.priority, .p4PostManeuver)
        XCTAssertEqual(p4?.renderedDefaultText, "繼續行駛，500 公尺後，進入慢車道")

        let p3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 300 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 0 })
        XCTAssertEqual(p3?.priority, .p3Preview)
        XCTAssertEqual(p3?.renderedDefaultText, "300 公尺後，進入慢車道")

        let p2 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 75 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 0 })
        XCTAssertEqual(p2?.priority, .p2PreManeuver)
        XCTAssertEqual(p2?.renderedDefaultText, "前方進入慢車道")
    }

    /// Req #108 (v1.0.59): Full verification of ShioriTM iOS v3.5.162 AVAudioSession policy matrix:
    /// - Default: Playback + VoicePrompt + [.mixWithOthers, .duckOthers, .interruptSpokenAudioAndMixWithOthers] (0x13)
    /// - Active phone call -> forces ModeDefault
    /// - Media volume toggle + free-drive-only guard
    /// - Bluetooth HFP auto-switching ONLY when BT output is connected
    /// - CarPlay forces DuckOthers even when duck toggle is off
    func testShioriAudioSessionPolicyMatrix() {
        // 1. Factory defaults (speaker, no call)
        let defCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: true,
            interruptSpokenAudio: true,
            promptPlayAsPhoneCallOnBluetooth: false,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            isBluetoothConnected: false,
            isCarPlayConnected: false,
            supportsVoicePrompt: true
        )
        XCTAssertEqual(defCfg.category, .playback)
        XCTAssertEqual(defCfg.mode, .voicePrompt)
        XCTAssertEqual(defCfg.options, [.mixWithOthers, .duckOthers, .interruptSpokenAudioAndMixWithOthers])

        // 2. Active phone call forces ModeDefault even when VoicePrompt is supported
        let callCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: true,
            interruptSpokenAudio: true,
            promptPlayAsPhoneCallOnBluetooth: false,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: true,
            isBluetoothConnected: false,
            isCarPlayConnected: false,
            supportsVoicePrompt: true
        )
        XCTAssertEqual(callCfg.category, .playback)
        XCTAssertEqual(callCfg.mode, .default)

        // 3. Bluetooth HFP auto-switch: ON + Bluetooth connected -> PlayAndRecord + VoiceChat + AllowBluetooth
        XCTAssertTrue(SHAudioSessionPolicy.isBluetoothAudioConnected(portTypes: [.bluetoothA2DP]))
        XCTAssertTrue(SHAudioSessionPolicy.isBluetoothAudioConnected(portTypes: [.bluetoothHFP]))
        XCTAssertTrue(SHAudioSessionPolicy.isBluetoothAudioConnected(portTypes: [.bluetoothLE]))
        XCTAssertFalse(SHAudioSessionPolicy.isBluetoothAudioConnected(portTypes: [.builtInSpeaker]))

        let btHfpCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: true,
            interruptSpokenAudio: false,
            promptPlayAsPhoneCallOnBluetooth: true,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            isBluetoothConnected: true,
            isCarPlayConnected: false,
            supportsVoicePrompt: true
        )
        XCTAssertEqual(btHfpCfg.category, .playAndRecord)
        XCTAssertEqual(btHfpCfg.mode, .voiceChat)
        XCTAssertEqual(btHfpCfg.options, [.duckOthers, .allowBluetooth])

        // 4. Bluetooth HFP toggle ON, but Bluetooth disconnected -> seamlessly reverts to Playback + VoicePrompt
        let btDisconnectedCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: true,
            interruptSpokenAudio: true,
            promptPlayAsPhoneCallOnBluetooth: true,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            isBluetoothConnected: false,
            isCarPlayConnected: false,
            supportsVoicePrompt: true
        )
        XCTAssertEqual(btDisconnectedCfg.category, .playback)
        XCTAssertEqual(btDisconnectedCfg.mode, .voicePrompt)

        // 5. CarPlay forces DuckOthers even when user disables duckOtherApps
        let carPlayCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: false,
            interruptSpokenAudio: false,
            promptPlayAsPhoneCallOnBluetooth: false,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            isBluetoothConnected: false,
            isCarPlayConnected: true,
            supportsVoicePrompt: true
        )
        XCTAssertEqual(carPlayCfg.options, [.duckOthers])

        // 6. Media session toggle with onlyOnFreeDrive: Cruise -> Default; Navigating -> VoicePrompt
        let mediaFreeDrive = SHAudioSessionPolicy.resolveMode(
            useMediaSessionForPrompts: true,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: false,
            hasPhoneCall: false,
            supportsVoicePrompt: true
        )
        let mediaActiveNav = SHAudioSessionPolicy.resolveMode(
            useMediaSessionForPrompts: true,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            supportsVoicePrompt: true
        )
        let mediaAlways = SHAudioSessionPolicy.resolveMode(
            useMediaSessionForPrompts: true,
            useMediaSessionOnlyOnFreeDrive: false,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            supportsVoicePrompt: true
        )
        XCTAssertEqual(mediaFreeDrive, .default)
        XCTAssertEqual(mediaActiveNav, .voicePrompt)
        XCTAssertEqual(mediaAlways, .default)

        // 7. Non-CarPlay Bluetooth A2DP + music playback NEVER hijacks hardware volume to VoicePrompt or HFP!
        let btMusicDefaultCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: true,
            interruptSpokenAudio: true,
            promptPlayAsPhoneCallOnBluetooth: false,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            isBluetoothConnected: true,
            isCarPlayConnected: false,
            supportsVoicePrompt: true,
            isOtherMediaPlaying: true
        )
        XCTAssertEqual(btMusicDefaultCfg.category, .playback)
        XCTAssertEqual(btMusicDefaultCfg.mode, .default)
        XCTAssertFalse(btMusicDefaultCfg.options.contains(.allowBluetooth))

        // 8. Even if user enabled Bluetooth HFP toggle, active background music keeps A2DP stereo + Media volume!
        let btMusicWithHfpToggleCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: true,
            interruptSpokenAudio: true,
            promptPlayAsPhoneCallOnBluetooth: true,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            isBluetoothConnected: true,
            isCarPlayConnected: false,
            supportsVoicePrompt: true,
            isOtherMediaPlaying: true
        )
        XCTAssertEqual(btMusicWithHfpToggleCfg.category, .playback)
        XCTAssertEqual(btMusicWithHfpToggleCfg.mode, .default)
        XCTAssertFalse(btMusicWithHfpToggleCfg.options.contains(.allowBluetooth))

        // 9. Non-CarPlay Bluetooth even without detected media keeps `.default` (unified A2DP media volume).
        let btQuietCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: true,
            interruptSpokenAudio: true,
            promptPlayAsPhoneCallOnBluetooth: false,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            isBluetoothConnected: true,
            isCarPlayConnected: false,
            supportsVoicePrompt: true,
            isOtherMediaPlaying: false
        )
        XCTAssertEqual(btQuietCfg.category, .playback)
        XCTAssertEqual(btQuietCfg.mode, .default)

        // 10. CarPlay still keeps `.voicePrompt` + `.duckOthers` for dedicated CarPlay guidance channel.
        let carPlayMusicCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: true,
            interruptSpokenAudio: true,
            promptPlayAsPhoneCallOnBluetooth: true,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            isBluetoothConnected: true,
            isCarPlayConnected: true,
            supportsVoicePrompt: true,
            isOtherMediaPlaying: true
        )
        XCTAssertEqual(carPlayMusicCfg.category, .playback)
        XCTAssertEqual(carPlayMusicCfg.mode, .voicePrompt)
        XCTAssertTrue(carPlayMusicCfg.options.contains(.duckOthers))
        XCTAssertFalse(carPlayMusicCfg.options.contains(.allowBluetooth))

        // 11. Active phone call on Bluetooth never switches to HFP `.playAndRecord` / `.voiceChat`.
        let btCallCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: false,
            duckOtherApps: true,
            interruptSpokenAudio: true,
            promptPlayAsPhoneCallOnBluetooth: true,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: true,
            isBluetoothConnected: true,
            isCarPlayConnected: false,
            supportsVoicePrompt: true,
            isOtherMediaPlaying: false
        )
        XCTAssertEqual(btCallCfg.category, .playback)
        XCTAssertEqual(btCallCfg.mode, .default)
        XCTAssertFalse(btCallCfg.options.contains(.allowBluetooth))

        // 12. Speaker + active background music uses `.default` (never hijacks music volume to VoicePrompt).
        let speakerMusicCfg = SHAudioSessionPolicy.resolveSessionConfig(
            allowDuckOthers: true,
            duckOtherApps: true,
            interruptSpokenAudio: true,
            promptPlayAsPhoneCallOnBluetooth: false,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            isNavigatingOrSimulating: true,
            hasPhoneCall: false,
            isBluetoothConnected: false,
            isCarPlayConnected: false,
            supportsVoicePrompt: true,
            isOtherMediaPlaying: true
        )
        XCTAssertEqual(speakerMusicCfg.category, .playback)
        XCTAssertEqual(speakerMusicCfg.mode, .default)
    }

    /// Bug #131 & Bug #133 (v1.0.60):
    /// 1. Asymmetric speed EMA ramps up faster on acceleration (`tau = 1.2s`) than deceleration (`tau = 3.0s`).
    /// 2. Wide single divided intersection (`spacing < 40m`) or distant prior signal (`spacing > 240m`) MUST NEVER
    ///    emit false dual-signal wording ("過下個紅綠燈後，在第二個紅綠燈左轉") or prematurely fire bare P2 at P3 distance!
    func testV1060AsymmetricSpeedEMAAndSingleIntersectionNoFalseDualSignal() {
        // 1. Asymmetric EMA: accelerating from 0 -> 54 km/h (15 m/s) for 1.5s rises much faster than braking 54 -> 0 km/h
        var accelEng = NavVoiceGuidanceEngine()
        accelEng.setSmoothedSpeedKmh(0.0)
        accelEng.updateSmoothedSpeed(speedKmh: 0.0, timestamp: 0.0)
        accelEng.updateSmoothedSpeed(speedKmh: 54.0, timestamp: 1.5)

        var decelEng = NavVoiceGuidanceEngine()
        decelEng.setSmoothedSpeedKmh(54.0)
        decelEng.updateSmoothedSpeed(speedKmh: 54.0, timestamp: 0.0)
        decelEng.updateSmoothedSpeed(speedKmh: 0.0, timestamp: 1.5)

        let accelProgress = accelEng.smoothedSpeedMps / 15.0
        let decelProgress = (15.0 - decelEng.smoothedSpeedMps) / 15.0
        XCTAssertGreaterThan(accelProgress, 0.65, "Acceleration EMA (tau=1.2s) should ramp up quickly")
        XCTAssertLessThan(decelProgress, 0.45, "Deceleration EMA (tau=3.0s) should decay calmly")

        // 2. Single wide divided intersection (two TL vertices 26m apart, e.g. 師大路 × 水源路):
        //    Must NOT speak dual-signal in P3 OR P2, and must NOT stall P2 waiting for a second light!
        do {
            let target = makeStep(routeIdx: 1, distFromPrev: 500, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
            var eng = NavVoiceGuidanceEngine()
            eng.reset(steps: [target], initialSpeedKmh: 40.0)
            _ = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 500 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 474, spacingBetweenLastTwoLightsMeters: 26)
            }
            let p3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 295 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 269, spacingBetweenLastTwoLightsMeters: 26)
            }
            XCTAssertEqual(p3?.priority, .p3Preview)
            XCTAssertEqual(p3?.renderedDefaultText, "300 公尺後，在紅綠燈左轉")

            let p2 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 72 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 46, spacingBetweenLastTwoLightsMeters: 26)
            }
            XCTAssertEqual(p2?.priority, .p2PreManeuver)
            XCTAssertEqual(p2?.renderedDefaultText, "在紅綠燈左轉")
            XCTAssertEqual(eng.state, .waitComplete)
        }

        // 3. Distant prior signal (317m apart, e.g. 師大路 × 汀州路 -> 師大路 × 水源路) while passing within <35m of 1st light:
        //    P3 at 340m must still give distance preview ("350 公尺後，在紅綠燈左轉"), NEVER bare "在紅綠燈左轉" 340m early!
        do {
            let target = makeStep(routeIdx: 1, distFromPrev: 600, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
            var eng = NavVoiceGuidanceEngine()
            eng.reset(steps: [target], initialSpeedKmh: 60.0) // D_preview ≈ 366.7m
            _ = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 600 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 283, spacingBetweenLastTwoLightsMeters: 317)
            }
            let p3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 340 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 23, spacingBetweenLastTwoLightsMeters: 317)
            }
            XCTAssertEqual(p3?.priority, .p3Preview)
            XCTAssertNotEqual(p3?.renderedDefaultText, "在紅綠燈左轉")
            XCTAssertFalse(p3?.renderedDefaultText.contains("第二個紅綠燈") ?? true)
        }
    }

    /// Req #111 (v1.0.62): Verifies per-audio-output-device route classification, JSON String round-trip
    /// (safe for `.sbak` `JSONSerialization`), and automatic save/restore isolation when switching between
    /// iPhone Speaker, Bluetooth Headset A (A2DP & HFP sharing one profile), Bluetooth Headset B, Wired, and CarPlay.
    @MainActor
    func testPerAudioDeviceVoiceProfileAutoMemory() {
        // 1. Route resolver: Speaker / Receiver unify; same Bluetooth headset under A2DP vs HFP shares ONE profile key!
        let spk = SHAudioRouteResolver.resolve(outputs: [(portType: .builtInSpeaker, portName: "Speaker")])
        let rcv = SHAudioRouteResolver.resolve(outputs: [(portType: .builtInReceiver, portName: "Receiver")])
        XCTAssertEqual(spk.profileKey, SHAudioRouteResolver.builtInSpeakerProfileKey)
        XCTAssertEqual(rcv.profileKey, SHAudioRouteResolver.builtInSpeakerProfileKey)
        XCTAssertEqual(spk.category, .builtInSpeaker)

        let airpodsA2DP = SHAudioRouteResolver.resolve(outputs: [(portType: .bluetoothA2DP, portName: "AirPods Pro")])
        let airpodsHFP = SHAudioRouteResolver.resolve(outputs: [(portType: .bluetoothHFP, portName: "AirPods Pro")])
        let cardo = SHAudioRouteResolver.resolve(outputs: [(portType: .bluetoothA2DP, portName: "Cardo PACKTALK")])
        XCTAssertEqual(airpodsA2DP.profileKey, "bt:airpods pro")
        XCTAssertEqual(airpodsA2DP.profileKey, airpodsHFP.profileKey)
        XCTAssertNotEqual(airpodsA2DP.profileKey, cardo.profileKey)
        XCTAssertEqual(airpodsA2DP.category, .bluetooth)

        let carplay = SHAudioRouteResolver.resolve(outputs: [(portType: .carAudio, portName: "CarPlay")])
        XCTAssertEqual(carplay.category, .carPlay)
        XCTAssertTrue(carplay.profileKey.hasPrefix("carplay"))

        let wired = SHAudioRouteResolver.resolve(outputs: [(portType: .headphones, portName: "Headphones")])
        XCTAssertEqual(wired.profileKey, "wired_headphones")
        XCTAssertEqual(wired.category, .wired)

        // 2. JSON String round-trip produces a valid JSON string (so BackupManager JSONSerialization never drops settings!)
        let sampleProfile = SHAudioDeviceVoiceProfile(
            profileKey: "bt:airpods pro",
            displayName: "AirPods Pro",
            category: .bluetooth,
            voiceVolume: 0.75,
            mediaVoiceVolume: 0.60,
            phoneCallVoiceVolume: 0.25,
            voiceBoostLevel: .ultra,
            bluetoothLeadInSilenceMs: 260,
            duckOtherAppsDuringSpeech: true,
            interruptSpokenAudioDuringSpeech: false,
            playVoiceDuringPhoneCall: true,
            promptPlayAsPhoneCallOnBluetooth: false,
            useMediaSessionForPrompts: false,
            useMediaSessionOnlyOnFreeDrive: true,
            voiceLanguage: .japanese,
            activePackID: nil,
            japanesePackFallbackMode: .voicevox,
            enableEasterEggVoices: true,
            voicevoxSelectionKey: "0.vvm|3",
            voicevoxCharacterName: "ずんだもん",
            voicevoxStyleName: "ノーマル"
        )
        let encoded = SHAudioDeviceVoiceProfile.encodeMapToJSONString(["bt:airpods pro": sampleProfile])
        XCTAssertNotNil(encoded)
        let decoded = SHAudioDeviceVoiceProfile.decodeMapFromJSONString(encoded ?? "")
        XCTAssertEqual(decoded["bt:airpods pro"]?.voiceVolume, 0.75)
        XCTAssertEqual(decoded["bt:airpods pro"]?.mediaVoiceVolume, 0.60)
        XCTAssertEqual(decoded["bt:airpods pro"]?.phoneCallVoiceVolume, 0.25)
        XCTAssertEqual(decoded["bt:airpods pro"]?.voiceLanguage, .japanese)
        XCTAssertEqual(decoded["bt:airpods pro"]?.voicevoxSelectionKey, "0.vvm|3")

        // 3. Live AudioPromptManager switching: Speaker -> AirPods -> Speaker -> AirPods restores each device independently!
        let defaultsKey = "shiori.voice.deviceProfiles.v1"
        let backupRaw = UserDefaults.standard.string(forKey: defaultsKey)
        defer {
            if let backupRaw {
                UserDefaults.standard.set(backupRaw, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
        }
        UserDefaults.standard.removeObject(forKey: defaultsKey)

        let mgr = AudioPromptManager()
        mgr.syncActiveAudioOutputDeviceProfile(forceApplyIfSaved: false, outputsOverride: [(portType: .builtInSpeaker, portName: "Speaker")])
        mgr.voiceLanguage = .traditionalChinese
        mgr.voiceVolume = 1.0
        mgr.mediaVoiceVolume = 0.80
        mgr.phoneCallVoiceVolume = 0.20
        mgr.voiceBoostLevel = .off
        mgr.bluetoothLeadInSilenceMs = 0

        // Plug in AirPods -> customize independently
        mgr.syncActiveAudioOutputDeviceProfile(forceApplyIfSaved: false, outputsOverride: [(portType: .bluetoothA2DP, portName: "AirPods Pro")])
        mgr.voiceLanguage = .japanese
        mgr.voiceVolume = 0.65
        mgr.mediaVoiceVolume = 0.45
        mgr.phoneCallVoiceVolume = 0.0
        mgr.voiceBoostLevel = .ultra
        mgr.bluetoothLeadInSilenceMs = 240

        // Unplug back to Speaker -> must automatically restore Speaker's exact settings!
        mgr.syncActiveAudioOutputDeviceProfile(forceApplyIfSaved: false, outputsOverride: [(portType: .builtInSpeaker, portName: "Speaker")])
        XCTAssertEqual(mgr.currentAudioDeviceProfileKey, SHAudioRouteResolver.builtInSpeakerProfileKey)
        XCTAssertEqual(mgr.voiceLanguage, .traditionalChinese)
        XCTAssertEqual(mgr.voiceVolume, 1.0, accuracy: 0.001)
        XCTAssertEqual(mgr.mediaVoiceVolume, 0.80, accuracy: 0.001)
        XCTAssertEqual(mgr.phoneCallVoiceVolume, 0.20, accuracy: 0.001)
        XCTAssertEqual(mgr.voiceBoostLevel, .off)
        XCTAssertEqual(mgr.bluetoothLeadInSilenceMs, 0)

        // Reconnect AirPods (even over HFP!) -> must automatically restore AirPods' exact settings!
        mgr.syncActiveAudioOutputDeviceProfile(forceApplyIfSaved: false, outputsOverride: [(portType: .bluetoothHFP, portName: "AirPods Pro")])
        XCTAssertEqual(mgr.currentAudioDeviceProfileKey, "bt:airpods pro")
        XCTAssertEqual(mgr.voiceLanguage, .japanese)
        XCTAssertEqual(mgr.voiceVolume, 0.65, accuracy: 0.001)
        XCTAssertEqual(mgr.mediaVoiceVolume, 0.45, accuracy: 0.001)
        XCTAssertEqual(mgr.phoneCallVoiceVolume, 0.0, accuracy: 0.001)
        XCTAssertEqual(mgr.voiceBoostLevel, .ultra)
        XCTAssertEqual(mgr.bluetoothLeadInSilenceMs, 240)
    }

    /// Req #116 (v1.0.63): Verifies per-step spatial + temporal ETA weather lookup selects both the nearest
    /// geographic sample along the route AND the closest hourly forecast slot for that maneuver's arrival time.
    func testRouteStepSpatialAndTemporalWeatherBadgeLookup() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let t1 = t0.addingTimeInterval(3600)
        let taipeiSample = SHRouteWeatherSample(
            latitude: 25.033,
            longitude: 121.565,
            hourlyDates: [t0, t1],
            hourlyTemperaturesC: [26.0, 24.0],
            hourlyRainProbabilities: [15, 45],
            hourlyWeatherCodes: [1, 3],
            hourlyWindKmh: [8.0, 12.0]
        )
        let hsinchuSample = SHRouteWeatherSample(
            latitude: 24.804,
            longitude: 120.971,
            hourlyDates: [t0, t1],
            hourlyTemperaturesC: [23.0, 21.0],
            hourlyRainProbabilities: [20, 80],
            hourlyWeatherCodes: [2, 61],
            hourlyWindKmh: [15.0, 22.0]
        )

        // Near Taipei right now (t0 + 10m) -> Taipei t0 (15%, cloud.sun.fill)
        let nearStart = ServerlessLiveClient.weatherBadge(
            for: CLLocationCoordinate2D(latitude: 25.01, longitude: 121.53),
            at: t0.addingTimeInterval(600),
            samples: [taipeiSample, hsinchuSample],
            fallback: nil
        )
        XCTAssertEqual(nearStart?.precipitationProbabilityPercent, 15)
        XCTAssertEqual(nearStart?.sfSymbolName, "cloud.sun.fill")

        // Near Hsinchu 55 minutes later -> Hsinchu t1 (80%, cloud.rain.fill)
        let nearDest = ServerlessLiveClient.weatherBadge(
            for: CLLocationCoordinate2D(latitude: 24.82, longitude: 120.99),
            at: t0.addingTimeInterval(3300),
            samples: [taipeiSample, hsinchuSample],
            fallback: nil
        )
        XCTAssertEqual(nearDest?.precipitationProbabilityPercent, 80)
        XCTAssertEqual(nearDest?.sfSymbolName, "cloud.rain.fill")
    }

    /// Verifies weather symbols & labels adapt to astronomical day/night (no sun icon after sunset or before sunrise).
    func testWeatherIconSwitchesBetweenDaySunAndNightMoonBySolarElevation() {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let noonTaipei = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 4, minute: 0))!   // 12:00 TST
        let preSunset = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 9, minute: 5))!    // 17:05 TST
        let postSunset = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 9, minute: 25))!  // 17:25 TST
        let nightTaipei = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 12, minute: 55))! // 20:55 TST

        XCTAssertTrue(ServerlessLiveClient.isSolarDaytime(at: noonTaipei, latitude: 25.033, longitude: 121.565))
        XCTAssertTrue(ServerlessLiveClient.isSolarDaytime(at: preSunset, latitude: 25.033, longitude: 121.565))
        XCTAssertFalse(ServerlessLiveClient.isSolarDaytime(at: postSunset, latitude: 25.033, longitude: 121.565))
        XCTAssertFalse(ServerlessLiveClient.isSolarDaytime(at: nightTaipei, latitude: 25.033, longitude: 121.565))

        let sample = SHRouteWeatherSample(
            latitude: 25.033,
            longitude: 121.565,
            hourlyDates: [noonTaipei, nightTaipei],
            hourlyTemperaturesC: [22.0, 17.0],
            hourlyRainProbabilities: [0, 0],
            hourlyWeatherCodes: [0, 1],
            hourlyWindKmh: [6.0, 8.0]
        )

        let daySum = sample.summary(at: noonTaipei)
        XCTAssertEqual(daySum?.sfSymbolName, "sun.max.fill")
        XCTAssertEqual(daySum?.conditionText, "晴朗")

        let nightSum = sample.summary(at: nightTaipei)
        XCTAssertEqual(nightSum?.sfSymbolName, "cloud.moon.fill")
        XCTAssertEqual(nightSum?.conditionText, "多雲")

        let clearNightSample = SHRouteWeatherSample(
            latitude: 25.033,
            longitude: 121.565,
            hourlyDates: [nightTaipei],
            hourlyTemperaturesC: [16.0],
            hourlyRainProbabilities: [0],
            hourlyWeatherCodes: [0],
            hourlyWindKmh: [5.0]
        )
        XCTAssertEqual(clearNightSample.summary(at: nightTaipei)?.sfSymbolName, "moon.stars.fill")
    }

    /// Bug #137 (v1.0.65): Verifies ALL routing preferences (`avoidNarrowAlleys`, `fewerTrafficLights`,
    /// `avoidTolls`, `useOfflineTraffic`, `unlockBigBikeFreeway`) persist across launches and vehicle changes.
    @MainActor
    func testRoutePreferencesPersistenceAcrossSessions() {
        let keys = [
            NavSessionController.savedVehicleDefaultsKey,
            NavSessionController.savedAvoidTollsDefaultsKey,
            NavSessionController.savedFewerTrafficLightsDefaultsKey,
            NavSessionController.savedAvoidNarrowAlleysDefaultsKey,
            NavSessionController.savedUnlockBigBikeFreewayDefaultsKey,
            NavSessionController.savedUseOfflineTrafficDefaultsKey
        ]
        let defaults = UserDefaults.standard
        let backupValues: [String: Any?] = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for (k, v) in backupValues {
                if let val = v { defaults.set(val, forKey: k) } else { defaults.removeObject(forKey: k) }
            }
        }
        for k in keys { defaults.removeObject(forKey: k) }

        let container = ShioriDataContainerFactory.makePreviewContainer()
        let first = NavSessionController.makePreviewController(modelContainer: container)
        XCTAssertTrue(first.preferences.avoidNarrowAlleys)
        first.preferences.avoidNarrowAlleys = false
        first.preferences.fewerTrafficLights = true
        first.preferences.avoidTolls = true
        first.preferences.useOfflineTraffic = false
        first.preferences.unlockBigBikeFreeway = true

        // Cold re-instantiation must restore every single toggle without reverting `avoidNarrowAlleys` to true!
        let restored = NavSessionController.makePreviewController(modelContainer: container)
        XCTAssertFalse(restored.preferences.avoidNarrowAlleys)
        XCTAssertTrue(restored.preferences.fewerTrafficLights)
        XCTAssertTrue(restored.preferences.avoidTolls)
        XCTAssertFalse(restored.preferences.useOfflineTraffic)
        XCTAssertTrue(restored.preferences.unlockBigBikeFreeway)

        // Switching vehicle mode must preserve the user's explicit `avoidNarrowAlleys = false` choice
        restored.setVehicleMode(.car)
        XCTAssertFalse(restored.preferences.avoidNarrowAlleys)
    }

    /// Bug #140 (v1.0.65): Verifies barometer elevated latch releases on gentle exit-ramp descent,
    /// on explicit `.automatic` ("智慧自動判別") selection, and on `clearElevatedBarometerLatch()`.
    @MainActor
    func testSensorFusionClearsElevatedBarometerLatchOnAutomaticAndGentleDescent() {
        let fusion = SensorFusionService()
        XCTAssertEqual(fusion.inferEffectiveLayerLock(climbDelta8s: 0.0, deltaPitch: 0.0), .automatic)

        // Climbing viaduct latches elevated mode
        XCTAssertEqual(fusion.inferEffectiveLayerLock(climbDelta8s: 5.0, deltaPitch: 2.4), .elevatedOnly)
        XCTAssertEqual(fusion.inferEffectiveLayerLock(climbDelta8s: 0.0, deltaPitch: 0.0), .elevatedOnly)

        // Gentle exit ramp descent (-3.2m drop even with shallow pitch) releases latch back to .automatic
        XCTAssertEqual(fusion.inferEffectiveLayerLock(climbDelta8s: -3.2, deltaPitch: -0.4), .automatic)

        // Re-latch elevated, then user picks "智慧自動判別" (.automatic) -> must clear latch permanently!
        XCTAssertEqual(fusion.inferEffectiveLayerLock(climbDelta8s: 5.0, deltaPitch: 2.4), .elevatedOnly)
        fusion.setManualLayerLock(.automatic)
        XCTAssertEqual(fusion.inferEffectiveLayerLock(climbDelta8s: 0.0, deltaPitch: 0.0), .automatic)

        // Re-latch elevated, then surface-road snap clears latch via `clearElevatedBarometerLatch()`
        XCTAssertEqual(fusion.inferEffectiveLayerLock(climbDelta8s: 5.0, deltaPitch: 2.4), .elevatedOnly)
        fusion.clearElevatedBarometerLatch()
        XCTAssertEqual(fusion.inferEffectiveLayerLock(climbDelta8s: 0.0, deltaPitch: 0.0), .automatic)
    }

    /// Verifies 3-state mount-independent Barometer + IMU Pitch underpass latch:
    /// - Descending into an underpass latches `-1` regardless of pitch sign (upright vs flat car mounts)
    /// - Stays latched at bottom of underpass (dh = 0) until climbing out (+1.8m) or explicit portal exit clear
    @MainActor
    func testSensorFusionUnderpassVerticalLayerLatchIsMountIndependent() {
        let fusion = SensorFusionService()
        XCTAssertEqual(fusion.inferVerticalLayerHint(climbDelta12s: 0.0, deltaPitch: 0.0), 0)

        // Upright phone mount diving into an underpass (negative baro drop + positive deltaPitch on tilted mount)
        XCTAssertEqual(fusion.inferVerticalLayerHint(climbDelta12s: -1.8, deltaPitch: +2.2), -1)
        // Remains latched while driving level at bottom of underpass
        XCTAssertEqual(fusion.inferVerticalLayerHint(climbDelta12s: 0.0, deltaPitch: 0.0), -1)
        // Climbing out of exit portal (+1.9m) releases latch back to surface (0)
        XCTAssertEqual(fusion.inferVerticalLayerHint(climbDelta12s: +1.9, deltaPitch: -1.8), 0)

        // Re-latch via tunnel road state & clear on clean portal exit
        fusion.currentRoadIsTunnel = true
        XCTAssertEqual(fusion.inferVerticalLayerHint(climbDelta12s: 0.0, deltaPitch: 0.0), -1)
        fusion.currentRoadIsTunnel = false
        fusion.clearUnderpassBarometerLatch()
        XCTAssertEqual(fusion.inferVerticalLayerHint(climbDelta12s: 0.0, deltaPitch: 0.0), 0)
    }

    /// Verifies tunnel announcement rule (v2.0.1):
    /// - No P4 post-maneuver announcement before entering a tunnel
    /// - No P3 preview announcement before entering a tunnel
    /// - YES P2 pre-maneuver announcement when within D_pre
    /// - No P4 post-maneuver announcement right after entering the tunnel
    func testTunnelGuidanceSkipsPreviewAndPostButEmitsPreManeuver() {
        let tunnelStep = SHVoiceGuidanceStep(
            routeStepIndex: 1,
            polylineVertexIndex: 10,
            distanceFromPrevMeters: 1200,
            category: .facilityOrSpecial,
            isDestination: false,
            destinationSide: .ahead,
            atSignal: false,
            isFirstIntersectionAfterSignal: false,
            roundaboutExitNumber: 0,
            isRoundaboutExit: false,
            roadFRC: 1,
            actionSlotID: "enter_tunnel",
            actionText: "進入隧道",
            laneSlotID: nil,
            laneText: nil,
            laneEntrySlotID: nil,
            laneEntryText: nil
        )
        let afterTurnStep = SHVoiceGuidanceStep(
            routeStepIndex: 2,
            polylineVertexIndex: 20,
            distanceFromPrevMeters: 1500,
            category: .intersectionTurn,
            isDestination: false,
            destinationSide: .ahead,
            atSignal: true,
            isFirstIntersectionAfterSignal: false,
            roundaboutExitNumber: 0,
            isRoundaboutExit: false,
            roadFRC: 3,
            actionSlotID: "turn_right",
            actionText: "右轉",
            laneSlotID: nil,
            laneText: nil,
            laneEntrySlotID: nil,
            laneEntryText: nil
        )
        var engine = NavVoiceGuidanceEngine()
        engine.reset(steps: [tunnelStep, afterTurnStep], initialSpeedKmh: 60.0)

        // 1. Far from tunnel (900m) -> NO P4 and NO P3
        let farEmit = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 900.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertNil(farEmit)

        // 2. Preview distance (400m) -> still NO P3
        let midEmit = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 400.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertNil(midEmit)

        // 3. Pre-maneuver distance (100m <= D_pre) -> YES P2 ("前方進入隧道")
        let preEmit = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 100.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertNotNil(preEmit)
        XCTAssertEqual(preEmit?.priority, .p2PreManeuver)
        XCTAssertTrue(preEmit?.tokens.contains(where: { $0.slotID == "enter_tunnel" }) ?? false)

        // 4. After entering tunnel (step advances to afterTurnStep 1400m away) -> NO P4 post-maneuver!
        let postTunnelEmit = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 1400.0 },
            currentRouteStepIndex: 2,
            trafficLightsAheadCount: { _ in 1 }
        )
        XCTAssertNil(postTunnelEmit)
        XCTAssertEqual(engine.activeIndex, 1)
    }

    /// Verifies arrival voice does NOT repeat side announcement when pre-maneuver approaching prompt already spoke it.
    func testArrivalDoesNotRepeatDestinationSideAfterApproachingPrompt() {
        let destStep = SHVoiceGuidanceStep(
            routeStepIndex: 1,
            polylineVertexIndex: 10,
            distanceFromPrevMeters: 600,
            category: .destination,
            isDestination: true,
            destinationSide: .right,
            atSignal: false,
            isFirstIntersectionAfterSignal: false,
            roundaboutExitNumber: 0,
            isRoundaboutExit: false,
            roadFRC: 5,
            actionSlotID: "arrive_action",
            actionText: "抵達目的地",
            laneSlotID: nil,
            laneText: nil,
            laneEntrySlotID: nil,
            laneEntryText: nil
        )
        var engine = NavVoiceGuidanceEngine()
        engine.reset(steps: [destStep], initialSpeedKmh: 36.0)
        // Consume initCheck P4
        _ = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 600.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 0 }
        )
        // Approaching at 45m -> speaks dest_on_right
        let approachEmit = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 45.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertEqual(approachEmit?.tokens.map(\.slotID), ["dest_on_right"])

        // Final arrival at 10m -> speaks ONLY ["arrived"] without duplicating dest_on_right!
        let arrivalEmit = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 10.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 0 }
        )
        XCTAssertEqual(arrivalEmit?.tokens.map(\.slotID), ["arrived"])
    }

    // MARK: - Live Freeway Tunnel Per-Lane Speed Advisory & Existing-Slot Voice Preview Tests

    func testFreewayTunnelVDLiveAndExistingLaneSlotPreview() {
        let sampleXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <VDLiveList xmlns="http://traffic.transportdata.tw/standard/traffic/schema/">
          <UpdateTime>2026-12-21T01:20:00+08:00</UpdateTime>
          <VDLives>
            <VDLive>
              <VDID>VD-N5-S-15.478-M-LOOP</VDID>
              <Status>0</Status>
              <LinkFlows><LinkFlow><Lanes>
                <Lane>
                  <LaneID>0</LaneID><LaneType>1</LaneType><Speed>68</Speed>
                  <Vehicles>
                    <Vehicle><VehicleType>S</VehicleType><Volume>3</Volume><Speed>68</Speed></Vehicle>
                    <Vehicle><VehicleType>T</VehicleType><Volume>0</Volume><Speed>0</Speed></Vehicle>
                  </Vehicles>
                </Lane>
                <Lane>
                  <LaneID>1</LaneID><LaneType>1</LaneType><Speed>84</Speed>
                  <Vehicles>
                    <Vehicle><VehicleType>S</VehicleType><Volume>4</Volume><Speed>84</Speed></Vehicle>
                    <Vehicle><VehicleType>T</VehicleType><Volume>0</Volume><Speed>0</Speed></Vehicle>
                  </Vehicles>
                </Lane>
              </Lanes></LinkFlow></LinkFlows>
            </VDLive>
            <VDLive>
              <VDID>VD-N5-S-18.312-M-PS-LOOP</VDID>
              <Status>0</Status>
              <LinkFlows><LinkFlow><Lanes>
                <Lane><LaneID>0</LaneID><LaneType>1</LaneType><Speed>70</Speed></Lane>
                <Lane><LaneID>1</LaneID><LaneType>1</LaneType><Speed>86</Speed></Lane>
              </Lanes></LinkFlow></LinkFlows>
            </VDLive>
            <VDLive>
              <VDID>VD-N5-S-15.000-O-LOOP</VDID>
              <Status>0</Status>
              <LinkFlows><LinkFlow><Lanes>
                <Lane><LaneID>0</LaneID><LaneType>1</LaneType><Speed>25</Speed></Lane>
                <Lane><LaneID>1</LaneID><LaneType>1</LaneType><Speed>25</Speed></Lane>
              </Lanes></LinkFlow></LinkFlows>
            </VDLive>
            <VDLive>
              <VDID>VD-N3-S-22.500-M-LOOP</VDID>
              <Status>0</Status>
              <LinkFlows><LinkFlow><Lanes>
                <Lane><LaneID>0</LaneID><LaneType>1</LaneType><Speed>104</Speed></Lane>
                <Lane><LaneID>1</LaneID><LaneType>1</LaneType><Speed>88</Speed></Lane>
                <Lane><LaneID>2</LaneID><LaneType>1</LaneType><Speed>76</Speed></Lane>
              </Lanes></LinkFlow></LinkFlows>
            </VDLive>
            <VDLive>
              <VDID>VD-N3-S-23.100-M-LOOP</VDID>
              <Status>0</Status>
              <LinkFlows><LinkFlow><Lanes>
                <Lane><LaneID>0</LaneID><LaneType>1</LaneType><Speed>106</Speed></Lane>
                <Lane><LaneID>1</LaneID><LaneType>1</LaneType><Speed>90</Speed></Lane>
                <Lane><LaneID>2</LaneID><LaneType>1</LaneType><Speed>78</Speed></Lane>
              </Lanes></LinkFlow></LinkFlows>
            </VDLive>
            <VDLive>
              <VDID>VD-N1-S-120.500-M-LOOP</VDID>
              <Status>0</Status>
              <LinkFlows><LinkFlow><Lanes>
                <Lane><LaneID>0</LaneID><LaneType>1</LaneType><Speed>108</Speed></Lane>
                <Lane><LaneID>1</LaneID><LaneType>1</LaneType><Speed>96</Speed></Lane>
              </Lanes></LinkFlow></LinkFlows>
            </VDLive>
            <VDLive>
              <VDID>VD-N5-S-6.000-M-LOOP</VDID>
              <Status>0</Status>
              <LinkFlows><LinkFlow><Lanes>
                <Lane><LaneID>0</LaneID><LaneType>1</LaneType><Speed>90</Speed></Lane>
                <Lane><LaneID>1</LaneID><LaneType>1</LaneType><Speed>85</Speed></Lane>
              </Lanes></LinkFlow></LinkFlows>
            </VDLive>
          </VDLives>
        </VDLiveList>
        """
        let snap = LiveFreewayLaneSpeedService.parseVDLiveXML(data: Data(sampleXML.utf8))
        XCTAssertEqual(snap.stations.count, 4) // Off-ramp (-O-) and open-road non-tunnel VDs (N1 120.5K, N5 6.0K) fast-skipped!

        let now = snap.observedAt.addingTimeInterval(60)

        // 1. Approaching Hsuehshan Tunnel Southbound (`D_preview`) -> recommends outer (right) lane -> existing slot `lane_right`
        let hsuehshanSpec = LiveFreewayLaneSpeedService.matchTunnelSpec(byName: "雪山隧道")!
        let n5Adv = LiveFreewayLaneSpeedService.resolveAdvisory(
            snapshot: snap,
            mode: .approaching(spec: hsuehshanSpec, portalDistanceMeters: 500.0),
            directionCode: "S",
            directionLabel: "南下",
            now: now
        )
        XCTAssertNotNil(n5Adv)
        XCTAssertEqual(n5Adv?.sectionTitle, "前方雪山隧道")
        XCTAssertEqual(n5Adv?.innerSpeedKmh, 69)
        XCTAssertEqual(n5Adv?.outerSpeedKmh, 85)
        XCTAssertEqual(n5Adv?.recommendedLane, .outer)
        let slot = LiveFreewayLaneSpeedService.existingVoiceLaneSlot(for: n5Adv!)
        XCTAssertEqual(slot?.slotID, "lane_right")
        XCTAssertEqual(slot?.text, "請行駛右側車道")

        // 2. NavVoiceGuidanceEngine P3 tunnel preview uses ONLY existing slots (`dist_*` + `lane_right` + `enter_tunnel`)!
        let tunnelStep = makeStep(
            routeIdx: 1, distFromPrev: 2500, category: .facilityOrSpecial,
            roadFRC: 0, actionSlot: "enter_tunnel", actionText: "進入隧道"
        )
        var engine = NavVoiceGuidanceEngine()
        engine.reset(steps: [tunnelStep], initialSpeedKmh: 90.0)
        XCTAssertNil(engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 1200.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 0 },
            tunnelLaneOverrideForStep: { _ in slot }
        ))
        let p3Emit = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 500.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 0 },
            tunnelLaneOverrideForStep: { _ in slot }
        )
        XCTAssertEqual(p3Emit?.priority, .p3Preview)
        XCTAssertEqual(p3Emit?.tokens.map(\.slotID), ["dist_500m", "lane_right", "enter_tunnel"])
        XCTAssertEqual(p3Emit?.renderedDefaultText, "500 公尺後，請行駛右側車道，進入隧道")
        let p2Emit = engine.evaluateWithCurrentSpeed(
            remainingDistanceToStep: { _ in 150.0 },
            currentRouteStepIndex: 1,
            trafficLightsAheadCount: { _ in 0 },
            tunnelLaneOverrideForStep: { _ in slot }
        )
        XCTAssertEqual(p2Emit?.priority, .p2PreManeuver)
        XCTAssertEqual(p2Emit?.tokens.map(\.slotID), ["prefix_ahead", "enter_tunnel"])

        // 3. Physically INSIDE Hsuehshan Tunnel -> shows live speeds, sets no-lane-change flag, returns nil voice slot
        let insideAdv = LiveFreewayLaneSpeedService.resolveAdvisory(
            snapshot: snap,
            mode: .inside(spec: hsuehshanSpec),
            directionCode: "S",
            directionLabel: "南下",
            now: now
        )
        XCTAssertNotNil(insideAdv)
        XCTAssertEqual(insideAdv?.sectionTitle, "雪山隧道內")
        XCTAssertTrue(insideAdv?.isInsideNoLaneChangeTunnel ?? false)
        XCTAssertNil(LiveFreewayLaneSpeedService.existingVoiceLaneSlot(for: insideAdv!))

        // 4. Approaching Freeway 3 Muzha Tunnel -> 3-lane tunnel advisory recommending inner (`lane_left`)
        let muzhaSpec = LiveFreewayLaneSpeedService.matchTunnelSpec(byName: "木柵隧道")!
        let muzhaAdv = LiveFreewayLaneSpeedService.resolveAdvisory(
            snapshot: snap,
            mode: .approaching(spec: muzhaSpec, portalDistanceMeters: 450.0),
            directionCode: "S",
            directionLabel: "南下",
            now: now
        )
        XCTAssertEqual(muzhaAdv?.sectionTitle, "前方木柵隧道")
        XCTAssertEqual(muzhaAdv?.recommendedLane, .inner)
        XCTAssertEqual(LiveFreewayLaneSpeedService.existingVoiceLaneSlot(for: muzhaAdv!)?.slotID, "lane_left")

        // 5. Verified map-portal mileage & GPS-portal checks:
        //    - Exiting Shiding at 3.6K (outside tunnel) -> cruise lookup MUST NOT match Shiding (already behind!)
        //    - Driving open highway 5.0K..8.0K (between Shiding & Pengshan) -> MUST return nil!
        //    - Approaching Pengshan at 9.2K (430m before real map portal 9.63K <= D_preview 550m) -> matches Pengshan!
        //    - Approaching Hsuehshan at 14.8K (470m before real map portal 15.27K <= D_preview 550m) -> matches Hsuehshan!
        //    - Non-VD tunnel ("烏塗隧道") -> matchTunnelSpec MUST return nil!
        let dPreview90 = NavVoiceGuidanceEngine.dPreview(speedMps: 90.0 / 3.6) // 550m
        XCTAssertNil(LiveFreewayLaneSpeedService.matchTunnelSpec(byName: "烏塗隧道"))
        XCTAssertNil(LiveFreewayLaneSpeedService.matchApproachingTunnelForCruise(
            highwayCode: "N5", directionCode: "S", mileageKm: 3.6, maxApproachMeters: dPreview90
        ))
        XCTAssertNil(LiveFreewayLaneSpeedService.matchApproachingTunnelForCruise(
            highwayCode: "N5", directionCode: "S", mileageKm: 6.0, maxApproachMeters: dPreview90
        ))
        let pengshanCruise = LiveFreewayLaneSpeedService.matchApproachingTunnelForCruise(
            highwayCode: "N5", directionCode: "S", mileageKm: 9.2, maxApproachMeters: dPreview90
        )
        XCTAssertEqual(pengshanCruise?.spec.name, "彭山隧道")
        let hsuehshanCruiseKm = LiveFreewayLaneSpeedService.matchApproachingTunnelForCruise(
            highwayCode: "N5", directionCode: "S", mileageKm: 14.8, maxApproachMeters: dPreview90
        )
        XCTAssertEqual(hsuehshanCruiseKm?.spec.name, "雪山隧道")
        // Exiting Hsuehshan Southbound at 28.3K -> MUST return nil!
        XCTAssertNil(LiveFreewayLaneSpeedService.matchApproachingTunnelForCruise(
            highwayCode: "N5", directionCode: "S", mileageKm: 28.3, maxApproachMeters: dPreview90
        ))

        // 5b. Exact GPS portal coordinate cruise matching (immune to 1-km quantized or missing mileage posts!):
        //     - 500m north of Hsuehshan Southbound entrance (24.93848, 121.71459), heading SE (142 deg) -> matches 雪山隧道 S!
        let hsuehshanApproachHit = LiveFreewayLaneSpeedService.matchApproachingTunnelForCruiseByCoordinate(
            highwayCode: "N5",
            coordinate: CLLocationCoordinate2D(latitude: 24.9420, longitude: 121.7115),
            headingDegrees: 142.0,
            maxApproachMeters: 650.0
        )
        XCTAssertEqual(hsuehshanApproachHit?.spec.name, "雪山隧道")
        XCTAssertEqual(hsuehshanApproachHit?.directionCode, "S")

        //     - 250m south of Hsuehshan Southbound EXIT (24.84783, 121.79127), heading SE (142 deg) -> MUST return nil!
        XCTAssertNil(LiveFreewayLaneSpeedService.matchApproachingTunnelForCruiseByCoordinate(
            highwayCode: "N5",
            coordinate: CLLocationCoordinate2D(latitude: 24.8460, longitude: 121.7928),
            headingDegrees: 142.0,
            maxApproachMeters: 650.0
        ))

        //     - 450m south of Hsuehshan Northbound entrance (24.84783, 121.79127), heading NW (322 deg) -> matches 雪山隧道 N!
        let hsuehshanNorthHit = LiveFreewayLaneSpeedService.matchApproachingTunnelForCruiseByCoordinate(
            highwayCode: "N5",
            coordinate: CLLocationCoordinate2D(latitude: 24.8446, longitude: 121.7940),
            headingDegrees: 322.0,
            maxApproachMeters: 650.0
        )
        XCTAssertEqual(hsuehshanNorthHit?.spec.name, "雪山隧道")
        XCTAssertEqual(hsuehshanNorthHit?.directionCode, "N")

        //     - Curved freeway tunnels resolve direction from exact portal axis:
        //       中和隧道 Southbound runs NW (~313 deg) -> must resolve "S" (南下), NOT "N"!
        //       豐原3號隧道 Eastbound runs SW (~224 deg) -> must resolve "E" (東向), NOT "W"!
        let zhongheSpec = LiveFreewayLaneSpeedService.matchTunnelSpec(byName: "中和隧道")!
        XCTAssertEqual(LiveFreewayLaneSpeedService.resolveDirection(for: zhongheSpec, routeDirection: "", headingDegrees: 313.0).code, "S")
        XCTAssertEqual(LiveFreewayLaneSpeedService.resolveDirection(for: zhongheSpec, routeDirection: "", headingDegrees: 133.0).code, "N")
        let fengyuan3Spec = LiveFreewayLaneSpeedService.matchTunnelSpec(byName: "豐原3號隧道")!
        XCTAssertEqual(LiveFreewayLaneSpeedService.resolveDirection(for: fengyuan3Spec, routeDirection: "", headingDegrees: 224.0).code, "E")
        XCTAssertEqual(LiveFreewayLaneSpeedService.resolveDirection(for: fengyuan3Spec, routeDirection: "", headingDegrees: 44.0).code, "W")

        // 6. tw.live N5 fallback JSON parses strictly into Hsuehshan Tunnel speeds (pinglin_toucheng only!)
        let twJson = """
        {"observed_at":1797786994,"data_mode":"live","route_sections":{"pinglin_toucheng":{"S":{"avgL":72,"avgR":91},"N":{"avgL":88,"avgR":96}}}}
        """
        let twSnap = LiveFreewayLaneSpeedService.parseTwLiveN5JSON(data: Data(twJson.utf8))
        XCTAssertNotNil(twSnap)
        let twAdv = LiveFreewayLaneSpeedService.resolveAdvisory(
            snapshot: twSnap!,
            mode: .approaching(spec: hsuehshanSpec, portalDistanceMeters: 500.0),
            directionCode: "S",
            directionLabel: "南下",
            now: twSnap!.observedAt.addingTimeInterval(30)
        )
        XCTAssertEqual(twAdv?.innerSpeedKmh, 72)
        XCTAssertEqual(twAdv?.outerSpeedKmh, 91)
        XCTAssertEqual(twAdv?.recommendedLane, .outer)
    }

    // MARK: - Req #6 (v3.2.0): Unified 10s TTA Overspeed Alert Timing (Original Camera Preview Distance Unchanged)

    func testUnifiedOverspeedAlertTimingAcrossSpeedBands() {
        // 1. Original initial camera announcement distance MUST stay 100% unchanged!
        XCTAssertEqual(NavSessionController.dynamicCameraAnnouncementDistanceMeters(speedKmh: 40.0), 420.0, accuracy: 0.1)
        XCTAssertEqual(NavSessionController.dynamicCameraAnnouncementDistanceMeters(speedKmh: 60.0), (60.0 / 3.6) * 37.0, accuracy: 0.5)
        XCTAssertEqual(NavSessionController.dynamicCameraAnnouncementDistanceMeters(speedKmh: 80.0), (80.0 / 3.6) * 37.0, accuracy: 0.5)
        XCTAssertEqual(NavSessionController.dynamicCameraAnnouncementDistanceMeters(speedKmh: 100.0), (100.0 / 3.6) * 37.0, accuracy: 0.5)
        XCTAssertEqual(NavSessionController.dynamicCameraAnnouncementDistanceMeters(speedKmh: 120.0), 1200.0, accuracy: 0.1)

        // 2. Unified overspeed lead distance = max(80.0, min(dynamicCamDist, (speedKmh / 3.6) * 10.0))
        XCTAssertEqual(NavSessionController.overspeedAlertLeadDistanceMeters(speedKmh: 0.0), 80.0, accuracy: 0.01)
        XCTAssertEqual(NavSessionController.overspeedAlertLeadDistanceMeters(speedKmh: 20.0), 80.0, accuracy: 0.01)
        XCTAssertEqual(NavSessionController.overspeedAlertLeadDistanceMeters(speedKmh: 40.0), 111.11, accuracy: 0.1)
        XCTAssertEqual(NavSessionController.overspeedAlertLeadDistanceMeters(speedKmh: 50.0), 138.89, accuracy: 0.1)
        XCTAssertEqual(NavSessionController.overspeedAlertLeadDistanceMeters(speedKmh: 60.0), 166.67, accuracy: 0.1)
        XCTAssertEqual(NavSessionController.overspeedAlertLeadDistanceMeters(speedKmh: 80.0), 222.22, accuracy: 0.1)
        XCTAssertEqual(NavSessionController.overspeedAlertLeadDistanceMeters(speedKmh: 100.0), 277.78, accuracy: 0.1)
        XCTAssertEqual(NavSessionController.overspeedAlertLeadDistanceMeters(speedKmh: 120.0), 333.33, accuracy: 0.1)
        XCTAssertEqual(NavSessionController.overspeedAlertLeadDistanceMeters(speedKmh: 140.0), 388.89, accuracy: 0.1)

        // 3. Urban 60 km/h approaching a 50 km/h fixed camera (tol 0):
        //    - At 400m (TTA = 24s > 10s, camera already announced) -> NO overspeed beep/voice/red banner!
        //    - At 160m (TTA = 9.6s <= 10s) -> YES overspeed alert!
        XCTAssertFalse(NavSessionController.shouldTriggerCameraOverspeedAlert(
            cameraDistanceMeters: 400.0,
            cameraSpeedLimitKmh: 50,
            cameraType: .fixedSpeed,
            currentSpeedKmh: 60.0,
            toleranceKmh: 0,
            isCameraAnnounced: true
        ))
        XCTAssertTrue(NavSessionController.shouldTriggerCameraOverspeedAlert(
            cameraDistanceMeters: 160.0,
            cameraSpeedLimitKmh: 50,
            cameraType: .fixedSpeed,
            currentSpeedKmh: 60.0,
            toleranceKmh: 0,
            isCameraAnnounced: true
        ))

        // 4. Freeway 120 km/h approaching a 100 km/h camera (tol +10 -> 110):
        //    - At 500m (TTA = 15s) -> NO overspeed alert
        //    - At 320m (TTA = 9.6s <= 10s) -> YES overspeed alert
        XCTAssertFalse(NavSessionController.shouldTriggerCameraOverspeedAlert(
            cameraDistanceMeters: 500.0,
            cameraSpeedLimitKmh: 100,
            cameraType: .fixedSpeed,
            currentSpeedKmh: 120.0,
            toleranceKmh: 10,
            isCameraAnnounced: true
        ))
        XCTAssertTrue(NavSessionController.shouldTriggerCameraOverspeedAlert(
            cameraDistanceMeters: 320.0,
            cameraSpeedLimitKmh: 100,
            cameraType: .fixedSpeed,
            currentSpeedKmh: 120.0,
            toleranceKmh: 10,
            isCameraAnnounced: true
        ))
        // Section-start gate never triggers ordinary fixed-camera overspeed alarm
        XCTAssertFalse(NavSessionController.shouldTriggerCameraOverspeedAlert(
            cameraDistanceMeters: 100.0,
            cameraSpeedLimitKmh: 70,
            cameraType: .sectionStart,
            currentSpeedKmh: 95.0,
            toleranceKmh: 10,
            isCameraAnnounced: true
        ))

        // 5. Section-end overspeed alarm unified at TTA <= 10s (instead of old 350m / 12s):
        //    At 80 km/h (10s lead = 222.2m), 300m remaining -> NO; 200m remaining -> YES!
        XCTAssertFalse(NavSessionController.shouldTriggerSectionEndOverspeedAlert(
            remainingMeters: 300.0,
            traveledMeters: 500.0,
            averageSpeedKmh: 85.0,
            speedLimitKmh: 70,
            currentSpeedKmh: 80.0,
            toleranceKmh: 10
        ))
        XCTAssertTrue(NavSessionController.shouldTriggerSectionEndOverspeedAlert(
            remainingMeters: 200.0,
            traveledMeters: 500.0,
            averageSpeedKmh: 85.0,
            speedLimitKmh: 70,
            currentSpeedKmh: 80.0,
            toleranceKmh: 10
        ))
    }

    // MARK: - Req #5 (v3.2.0): Phone-Call Protection & Communication Channel Equal-Loudness Policy

    func testPhoneCallAndCommunicationChannelLoudnessPolicy() {
        // 1. Communication channel detection covers CallKit, .voiceChat, Bluetooth HFP, and built-in receiver
        XCTAssertTrue(SHVoiceLoudnessPolicy.isCommunicationChannel(
            sessionMode: .default,
            outputPorts: [.builtInSpeaker],
            hasActivePhoneCall: true,
            promptPlayAsPhoneCallOnBluetooth: false
        ))
        XCTAssertTrue(SHVoiceLoudnessPolicy.isCommunicationChannel(
            sessionMode: .voiceChat,
            outputPorts: [.bluetoothA2DP],
            hasActivePhoneCall: false,
            promptPlayAsPhoneCallOnBluetooth: false
        ))
        XCTAssertTrue(SHVoiceLoudnessPolicy.isCommunicationChannel(
            sessionMode: .default,
            outputPorts: [.bluetoothHFP],
            hasActivePhoneCall: false,
            promptPlayAsPhoneCallOnBluetooth: false
        ))
        XCTAssertTrue(SHVoiceLoudnessPolicy.isCommunicationChannel(
            sessionMode: .default,
            outputPorts: [.builtInReceiver],
            hasActivePhoneCall: false,
            promptPlayAsPhoneCallOnBluetooth: false
        ))
        XCTAssertFalse(SHVoiceLoudnessPolicy.isCommunicationChannel(
            sessionMode: .voicePrompt,
            outputPorts: [.bluetoothA2DP],
            hasActivePhoneCall: false,
            promptPlayAsPhoneCallOnBluetooth: false
        ))
        XCTAssertFalse(SHVoiceLoudnessPolicy.isCommunicationChannel(
            sessionMode: .default,
            outputPorts: [.bluetoothA2DP],
            hasActivePhoneCall: false,
            promptPlayAsPhoneCallOnBluetooth: true,
            isOtherMediaPlaying: true
        ))

        // 2. Boost MUST be bypassed (.off) during phone calls AND communication channels
        XCTAssertEqual(SHVoiceLoudnessPolicy.effectiveBoostLevel(
            requested: .ultra,
            hasActivePhoneCall: true,
            isCommunicationChannel: true
        ), .off)
        XCTAssertEqual(SHVoiceLoudnessPolicy.effectiveBoostLevel(
            requested: .ultra,
            hasActivePhoneCall: false,
            isCommunicationChannel: true
        ), .off)
        XCTAssertEqual(SHVoiceLoudnessPolicy.effectiveBoostLevel(
            requested: .ultra,
            hasActivePhoneCall: false,
            isCommunicationChannel: false
        ), .ultra)

        // 3. Independent 3-mode volumes: Call uses linear volume on -16 dBFS audio; Navigation & Media use pow(v, 2.2)
        let callVol20 = SHVoiceLoudnessPolicy.effectivePlayerVolume(
            context: .phoneCall,
            navigationVolume: 1.0,
            mediaVolume: 0.80,
            phoneCallVolume: 0.20,
            isCommunicationChannel: true
        )
        XCTAssertEqual(callVol20, 0.20, accuracy: 0.001)

        let callVol100 = SHVoiceLoudnessPolicy.effectivePlayerVolume(
            context: .phoneCall,
            navigationVolume: 0.0,
            mediaVolume: 0.0,
            phoneCallVolume: 1.0,
            isCommunicationChannel: true
        )
        XCTAssertEqual(callVol100, 1.0, accuracy: 0.001)

        let mutedCallVol = SHVoiceLoudnessPolicy.effectivePlayerVolume(
            context: .phoneCall,
            navigationVolume: 1.0,
            mediaVolume: 1.0,
            phoneCallVolume: 0.0,
            isCommunicationChannel: true
        )
        XCTAssertEqual(mutedCallVol, 0.0, accuracy: 0.0001)

        // 4. HFP / Receiver outside phone call applies equal-loudness trim (~0.422, -7.5 dB) on top of boost bypass
        let hfpVol = SHVoiceLoudnessPolicy.effectivePlayerVolume(
            context: .navigation,
            navigationVolume: 1.0,
            mediaVolume: 0.80,
            phoneCallVolume: 0.0,
            isCommunicationChannel: true
        )
        XCTAssertEqual(hfpVol, 0.422, accuracy: 0.005)
    }

    // MARK: - v3.4.3: Three-Mode Independent Navigation Voice Volume, Priority, Migration & Negative Safety Guards

    @MainActor
    func testV343ThreeModeVoiceVolumePolicyMigrationAndSafetyGuards() {
        // --- Positive Cases ---

        // 1. Strict priority matrix: CallKit (.phoneCall) > Media (.media) > Quiet (.navigation)
        XCTAssertEqual(SHVoiceLoudnessPolicy.resolveVolumeContext(hasActivePhoneCall: true, isMediaPlaying: true), .phoneCall)
        XCTAssertEqual(SHVoiceLoudnessPolicy.resolveVolumeContext(hasActivePhoneCall: true, isMediaPlaying: false), .phoneCall)
        XCTAssertEqual(SHVoiceLoudnessPolicy.resolveVolumeContext(hasActivePhoneCall: false, isMediaPlaying: true), .media)
        XCTAssertEqual(SHVoiceLoudnessPolicy.resolveVolumeContext(hasActivePhoneCall: false, isMediaPlaying: false), .navigation)

        // 2. Three sliders compute independently (NEVER multiply) & 0% / 0.004 mute threshold returns exact 0.0
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.effectivePlayerVolume(
                context: .navigation, navigationVolume: 0.50, mediaVolume: 0.20, phoneCallVolume: 0.10, isCommunicationChannel: false
            ),
            Float(pow(0.50, 2.2)),
            accuracy: 0.002
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.effectivePlayerVolume(
                context: .media, navigationVolume: 0.20, mediaVolume: 0.80, phoneCallVolume: 0.0, isCommunicationChannel: false
            ),
            Float(pow(0.80, 2.2)),
            accuracy: 0.002
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.effectivePlayerVolume(
                context: .phoneCall, navigationVolume: 0.10, mediaVolume: 0.10, phoneCallVolume: 0.35, isCommunicationChannel: true
            ),
            0.35,
            accuracy: 0.001
        )
        // Minimum non-zero audible floor (0.015) across all 3 contexts
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.effectivePlayerVolume(
                context: .navigation, navigationVolume: 0.05, mediaVolume: 0.80, phoneCallVolume: 0.20, isCommunicationChannel: false
            ),
            0.015,
            accuracy: 0.0005
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.effectivePlayerVolume(
                context: .phoneCall, navigationVolume: 1.0, mediaVolume: 0.80, phoneCallVolume: 0.01, isCommunicationChannel: true
            ),
            0.015,
            accuracy: 0.0005
        )
        // 0.0 and 0.004 (below 0.005 muteThreshold) MUST return exact 0.0 and isAudible == false
        for silentVal in [0.0, 0.004, 0.005] {
            XCTAssertEqual(
                SHVoiceLoudnessPolicy.effectivePlayerVolume(
                    context: .navigation, navigationVolume: silentVal, mediaVolume: 1.0, phoneCallVolume: 1.0, isCommunicationChannel: false
                ),
                0.0,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                SHVoiceLoudnessPolicy.effectivePlayerVolume(
                    context: .media, navigationVolume: 1.0, mediaVolume: silentVal, phoneCallVolume: 1.0, isCommunicationChannel: false
                ),
                0.0,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                SHVoiceLoudnessPolicy.effectivePlayerVolume(
                    context: .phoneCall, navigationVolume: 1.0, mediaVolume: 1.0, phoneCallVolume: silentVal, isCommunicationChannel: true
                ),
                0.0,
                accuracy: 0.0001
            )
            XCTAssertFalse(SHVoiceLoudnessPolicy.isAudible(for: .navigation, navigationVolume: silentVal, mediaVolume: 1.0, phoneCallVolume: 1.0))
            XCTAssertFalse(SHVoiceLoudnessPolicy.isAudible(for: .media, navigationVolume: 1.0, mediaVolume: silentVal, phoneCallVolume: 1.0))
            XCTAssertFalse(SHVoiceLoudnessPolicy.isAudible(for: .phoneCall, navigationVolume: 1.0, mediaVolume: 1.0, phoneCallVolume: silentVal))
        }

        // 3. Pure legacy migration helpers
        // Media volume: brand-new user -> 0.80; upgrading user -> inherits legacy voiceVolume; explicit saved -> honored
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.resolveMediaVoiceVolume(savedMediaVolume: nil, fallbackNavigationVolume: 1.0, hasSavedLegacyNavigationVolume: false),
            0.80,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.resolveMediaVoiceVolume(savedMediaVolume: nil, fallbackNavigationVolume: 0.65, hasSavedLegacyNavigationVolume: true),
            0.65,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.resolveMediaVoiceVolume(savedMediaVolume: 0.40, fallbackNavigationVolume: 1.0, hasSavedLegacyNavigationVolume: true),
            0.40,
            accuracy: 0.0001
        )
        // Phone call volume: legacy .muted / false -> 0.0; .softDucked / .chimeOnly / true / fresh -> 0.20; explicit saved overrides legacy
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(savedCallVolume: nil, legacyBehavior: .muted, legacyPlayDuringCall: true),
            0.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(savedCallVolume: nil, legacyBehavior: nil, legacyPlayDuringCall: false),
            0.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(savedCallVolume: nil, legacyBehavior: .softDucked, legacyPlayDuringCall: true),
            0.20,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(savedCallVolume: nil, legacyBehavior: .chimeOnly, legacyPlayDuringCall: true),
            0.20,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(savedCallVolume: nil, legacyBehavior: nil, legacyPlayDuringCall: nil),
            0.20,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(savedCallVolume: 0.45, legacyBehavior: .muted, legacyPlayDuringCall: false),
            0.45,
            accuracy: 0.0001
        )

        // 4. Legacy v3.4.2 SHAudioDeviceVoiceProfile JSON (missing mediaVoiceVolume & phoneCallVoiceVolume) decodes cleanly!
        let legacyProfileJSON = """
        {
          "bt:cardo packtalk": {
            "profileKey": "bt:cardo packtalk",
            "displayName": "Cardo PACKTALK",
            "category": "bluetooth",
            "voiceVolume": 0.70,
            "voiceBoostLevel": 2,
            "bluetoothLeadInSilenceMs": 220,
            "duckOtherAppsDuringSpeech": true,
            "interruptSpokenAudioDuringSpeech": true,
            "playVoiceDuringPhoneCall": false,
            "phoneCallVoiceBehavior": "muted",
            "promptPlayAsPhoneCallOnBluetooth": false,
            "useMediaSessionForPrompts": false,
            "useMediaSessionOnlyOnFreeDrive": true,
            "voiceLanguage": "zh-TW",
            "japanesePackFallbackMode": "systemTTS",
            "enableEasterEggVoices": true,
            "voicevoxSelectionKey": "",
            "voicevoxCharacterName": "",
            "voicevoxStyleName": "",
            "updatedAt": "2026-12-20T10:00:00Z"
          }
        }
        """
        let decodedLegacy = SHAudioDeviceVoiceProfile.decodeMapFromJSONString(legacyProfileJSON)
        XCTAssertEqual(decodedLegacy.count, 1)
        let cardoProfile = decodedLegacy["bt:cardo packtalk"]
        XCTAssertNotNil(cardoProfile)
        XCTAssertEqual(cardoProfile?.voiceVolume ?? -1, 0.70, accuracy: 0.001)
        XCTAssertNil(cardoProfile?.mediaVoiceVolume)
        XCTAssertNil(cardoProfile?.phoneCallVoiceVolume)
        let migratedMedia = SHVoiceLoudnessPolicy.resolveMediaVoiceVolume(
            savedMediaVolume: cardoProfile?.mediaVoiceVolume,
            fallbackNavigationVolume: cardoProfile?.voiceVolume ?? 1.0,
            hasSavedLegacyNavigationVolume: true
        )
        let migratedCall = SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(
            savedCallVolume: cardoProfile?.phoneCallVoiceVolume,
            legacyBehavior: cardoProfile?.phoneCallVoiceBehavior,
            legacyPlayDuringCall: cardoProfile?.playVoiceDuringPhoneCall
        )
        XCTAssertEqual(migratedMedia, 0.70, accuracy: 0.001)
        XCTAssertEqual(migratedCall, 0.0, accuracy: 0.001)

        // --- Negative / Safety Cases ---

        // 5. Navigation 0% MUST NOT silence Media 80%
        XCTAssertFalse(SHVoiceLoudnessPolicy.isAudible(for: .navigation, navigationVolume: 0.0, mediaVolume: 0.80, phoneCallVolume: 0.20))
        XCTAssertTrue(SHVoiceLoudnessPolicy.isAudible(for: .media, navigationVolume: 0.0, mediaVolume: 0.80, phoneCallVolume: 0.20))
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.effectivePlayerVolume(
                context: .media, navigationVolume: 0.0, mediaVolume: 0.80, phoneCallVolume: 0.20, isCommunicationChannel: false
            ),
            Float(pow(0.80, 2.2)),
            accuracy: 0.002
        )

        // 6. Phone Call 0% MUST NOT affect non-call Speaker OR non-call HFP (-7.5 dB = 0.422), and HFP is NEVER misclassified as .phoneCall
        let nonCallHfpContext = SHVoiceLoudnessPolicy.resolveVolumeContext(hasActivePhoneCall: false, isMediaPlaying: false)
        XCTAssertEqual(nonCallHfpContext, .navigation)
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.effectivePlayerVolume(
                context: nonCallHfpContext, navigationVolume: 1.0, mediaVolume: 0.80, phoneCallVolume: 0.0, isCommunicationChannel: false
            ),
            1.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.effectivePlayerVolume(
                context: nonCallHfpContext, navigationVolume: 1.0, mediaVolume: 0.80, phoneCallVolume: 0.0, isCommunicationChannel: true
            ),
            0.422,
            accuracy: 0.005
        )

        // 7. Phone Call 100% STILL enforces effectiveBoostLevel == .off (anti-ear-blast -16 dBFS protection!)
        XCTAssertEqual(
            SHVoiceLoudnessPolicy.effectiveBoostLevel(
                requested: .ultra,
                hasActivePhoneCall: true,
                isCommunicationChannel: true
            ),
            .off
        )

        // 8. Master HUD mute (`isMuted == true`) overrides ALL sliders even at 100%, and setting any slider to 0% NEVER mutates `isMuted`
        let mgr = AudioPromptManager()
        let savedNav = mgr.voiceVolume
        let savedMed = mgr.mediaVoiceVolume
        let savedCall = mgr.phoneCallVoiceVolume
        let savedMuted = mgr.isMuted
        defer {
            mgr.voiceVolume = savedNav
            mgr.mediaVoiceVolume = savedMed
            mgr.phoneCallVoiceVolume = savedCall
            mgr.isMuted = savedMuted
        }
        mgr.isMuted = false
        mgr.voiceVolume = 0.0
        mgr.mediaVoiceVolume = 0.0
        mgr.phoneCallVoiceVolume = 0.0
        XCTAssertFalse(mgr.isMuted, "Dragging any volume slider to 0% must NEVER mutate master isMuted!")
        XCTAssertFalse(mgr.isAudioAllowed(for: .navigation))
        XCTAssertFalse(mgr.isAudioAllowed(for: .media))
        XCTAssertFalse(mgr.isAudioAllowed(for: .phoneCall))

        mgr.voiceVolume = 1.0
        mgr.mediaVoiceVolume = 1.0
        mgr.phoneCallVoiceVolume = 1.0
        XCTAssertTrue(mgr.isAudioAllowed(for: .navigation))
        XCTAssertTrue(mgr.isAudioAllowed(for: .media))
        XCTAssertTrue(mgr.isAudioAllowed(for: .phoneCall))

        mgr.isMuted = true
        XCTAssertFalse(mgr.isAudioAllowed(for: .navigation))
        XCTAssertFalse(mgr.isAudioAllowed(for: .media))
        XCTAssertFalse(mgr.isAudioAllowed(for: .phoneCall))
    }

    // MARK: - Req #2 & #3 (v3.2.0): Contract A App Update & Contract B Feedback Report

    func testContractAAppUpdateAndEncryptedURLRoundTrip() throws {
        // 1. AES-256-GCM armored string round-trip via SHMapFeedCrypto
        let sampleURL = "https://example.invalid/shiori-test-folder"
        let armored = try SHMapFeedCrypto.encryptArmoredString(sampleURL)
        XCTAssertTrue(armored.hasPrefix(SHMapFeedCrypto.armoredStringPrefix))
        XCTAssertFalse(armored.contains("example.invalid"))
        let decrypted = try SHMapFeedCrypto.decryptArmoredString(armored)
        XCTAssertEqual(decrypted, sampleURL)

        // 2. Version & build comparison rules (Contract A)
        XCTAssertTrue(SHAppUpdateService.isRemoteNewer(remoteVersion: "3.2.0", remoteBuild: 43, currentVersion: "3.1.31", currentBuild: 42))
        XCTAssertTrue(SHAppUpdateService.isRemoteNewer(remoteVersion: "3.1.31", remoteBuild: 43, currentVersion: "3.1.31", currentBuild: 42))
        XCTAssertTrue(SHAppUpdateService.isRemoteNewer(remoteVersion: "3.2.0", remoteBuild: 42, currentVersion: "3.1.31", currentBuild: 42))
        XCTAssertFalse(SHAppUpdateService.isRemoteNewer(remoteVersion: "3.1.31", remoteBuild: 42, currentVersion: "3.1.31", currentBuild: 42))
        XCTAssertFalse(SHAppUpdateService.isRemoteNewer(remoteVersion: "3.1.30", remoteBuild: 41, currentVersion: "3.1.31", currentBuild: 42))

        // 3. Manifest piggybacking decodes optional `latest_app` & `reports` cleanly
        let manifestJSON = """
        {
          "format_version": 3,
          "pack_version": "2026.12.25-osm-v31",
          "network_epoch": "2026.12.25-osm-v31",
          "built_at": "2026-12-25T16:00:00Z",
          "latest_app": {
            "version": "3.2.0",
            "build": 43,
            "released_at": "2026-12-25T16:00:00Z",
            "notes": "修正通話爆音與統一超速提醒",
            "download_url": "https://example.invalid/folder"
          },
          "reports": {
            "endpoint_url": "https://example.invalid/osm/reports",
            "fallback_editor_url": "https://editor.example.invalid/api/public/reports"
          }
        }
        """
        let decoded = try JSONDecoder().decode(SHMapPackManifest.self, from: Data(manifestJSON.utf8))
        XCTAssertEqual(decoded.latest_app?.version, "3.2.0")
        XCTAssertEqual(decoded.latest_app?.build, 43)
        XCTAssertEqual(decoded.reports?.endpoint_url, "https://example.invalid/osm/reports")
    }

    func testContractBFeedbackReportPayloadAndEndpointResolution() throws {
        let longNote = String(repeating: "測", count: 600)
        let payload = SHFeedbackReportPayload.make(
            category: .cameraGone,
            cameraID: 6933,
            cameraType: SHReportCameraType.from(.fixedSpeed),
            reportedSpeedLimitKmh: 60,
            coordinate: CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468),
            headingDegrees: 180.5,
            linkID: 123456,
            roadName: "仁愛路四段",
            vehicleMode: .bigBike,
            appVersion: "3.2.0",
            appBuild: 43,
            mapVersion: "2026.12.25-osm-v30",
            reporterKeyID: "key_tester_01",
            note: longNote
        )

        XCTAssertEqual(payload.category, "camera_gone")
        XCTAssertEqual(payload.camera_id, 6933)
        XCTAssertEqual(payload.camera_type, "fixed")
        XCTAssertEqual(payload.reported_speed_limit_kmh, 60)
        XCTAssertEqual(payload.vehicle_mode, "heavy_moto")
        XCTAssertEqual(payload.link_id, 123456)
        XCTAssertEqual(payload.note.count, 500)

        // Verify JSON keys strictly match Contract B schema
        let jsonData = try JSONEncoder().encode(payload)
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
        XCTAssertEqual(jsonObj["category"] as? String, "camera_gone")
        XCTAssertEqual(jsonObj["vehicle_mode"] as? String, "heavy_moto")
        XCTAssertEqual(jsonObj["camera_type"] as? String, "fixed")
        XCTAssertEqual(jsonObj["reporter_key_id"] as? String, "key_tester_01")

        // Verify endpoint resolution priority & sibling `/osm/reports` derivation
        let endpoints = SHFeedbackReportService.resolveEndpointCandidates(
            customURL: "",
            manifestEndpointURL: "https://worker.example.invalid/osm/reports",
            fallbackEditorURL: "https://editor.example.invalid/api/public/reports",
            mapFeedURL: "https://worker.example.invalid/osm/manifest.json"
        )
        XCTAssertEqual(endpoints.map(\.absoluteString), [
            "https://worker.example.invalid/osm/reports",
            "https://editor.example.invalid/api/public/reports"
        ])

        let derivedOnly = SHFeedbackReportService.resolveEndpointCandidates(
            customURL: "",
            manifestEndpointURL: "",
            fallbackEditorURL: "",
            mapFeedURL: "https://worker.example.invalid/osm/manifest.json"
        )
        XCTAssertEqual(derivedOnly.map(\.absoluteString), [
            "https://worker.example.invalid/osm/reports"
        ])
    }

    // MARK: - v3.3: Minimalist Tag Report Categories, Last-500m Parking HUD Policy & Zero-Client-ID Music Guard

    func testV33ParkingAndTagReportCategories() throws {
        XCTAssertEqual(SHFeedbackReportCategory.parkingError.rawValue, "parking_error")
        XCTAssertEqual(SHFeedbackReportCategory.tagError.rawValue, "tag_error")

        let parkingPayload = SHFeedbackReportPayload.make(
            category: .parkingError,
            coordinate: CLLocationCoordinate2D(latitude: 25.0375, longitude: 121.5644),
            headingDegrees: 0.0,
            linkID: nil,
            roadName: "信義廣場地下停車場",
            vehicleMode: .bigBike,
            appVersion: "3.3.0",
            appBuild: 46,
            mapVersion: "2026.12.25-osm-v32",
            reporterKeyID: "",
            note: "parking_id=TPE0024 | reason=vehicle_rule_mismatch"
        )
        let data = try JSONEncoder().encode(parkingPayload)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["category"] as? String, "parking_error")
        XCTAssertEqual(obj["road_name"] as? String, "信義廣場地下停車場")
    }

    @MainActor
    func testV33Last500mParkingDockVisibilityPolicy() {
        XCTAssertFalse(NavigationHUDView.shouldShowLast500mParkingDock(
            isActiveNavigation: false,
            remainingDistanceMeters: 250.0,
            hasParkingAction: true
        ))
        XCTAssertFalse(NavigationHUDView.shouldShowLast500mParkingDock(
            isActiveNavigation: true,
            remainingDistanceMeters: 500.1,
            hasParkingAction: true
        ))
        XCTAssertFalse(NavigationHUDView.shouldShowLast500mParkingDock(
            isActiveNavigation: true,
            remainingDistanceMeters: 0.0,
            hasParkingAction: true
        ))
        XCTAssertFalse(NavigationHUDView.shouldShowLast500mParkingDock(
            isActiveNavigation: true,
            remainingDistanceMeters: 300.0,
            hasParkingAction: false
        ))
        XCTAssertTrue(NavigationHUDView.shouldShowLast500mParkingDock(
            isActiveNavigation: true,
            remainingDistanceMeters: 500.0,
            hasParkingAction: true
        ))
        XCTAssertTrue(NavigationHUDView.shouldShowLast500mParkingDock(
            isActiveNavigation: true,
            remainingDistanceMeters: 120.0,
            hasParkingAction: true
        ))
    }

    @MainActor
    func testV33MusicPlatformGuardNeverWakesAppleMusicForSpotifyOrYTMusic() {
        XCTAssertEqual(SHMusicAppShortcut.primarySelectableApps, [.appleMusic, .spotify, .youtubeMusic])

        // Apple Music selected -> always uses direct Apple Music transport
        XCTAssertTrue(SHMusicControlManager.shouldUseAppleMusicTransport(
            preferredApp: .appleMusic,
            isSystemMusicPlaying: false
        ))
        // Spotify or YouTube Music selected while Apple Music is idle -> MUST NOT use systemMusicPlayer transport!
        XCTAssertFalse(SHMusicControlManager.shouldUseAppleMusicTransport(
            preferredApp: .spotify,
            isSystemMusicPlaying: false
        ))
        XCTAssertFalse(SHMusicControlManager.shouldUseAppleMusicTransport(
            preferredApp: .youtubeMusic,
            isSystemMusicPlaying: false
        ))
        // If Apple Music is actually playing in the background -> allow pausing/controlling it cleanly
        XCTAssertTrue(SHMusicControlManager.shouldUseAppleMusicTransport(
            preferredApp: .spotify,
            isSystemMusicPlaying: true
        ))
    }

    // MARK: - v3.3.1: Dynamic Bottom HUD Camera Lift + Parallel Corridor & Red-Light Stationary Reroute

    func testV331PortraitBottomHudClearance() {
        let cruiseCollapsed = ShioriMapLibreView.portraitBottomHudClearance(
            isActiveNavigation: false,
            isBottomControlsExpanded: false,
            isMusicExpanded: false
        )
        let navCollapsed = ShioriMapLibreView.portraitBottomHudClearance(
            isActiveNavigation: true,
            isBottomControlsExpanded: false,
            isMusicExpanded: false
        )
        let navExpanded = ShioriMapLibreView.portraitBottomHudClearance(
            isActiveNavigation: true,
            isBottomControlsExpanded: true,
            isMusicExpanded: false
        )
        let navMusicExpanded = ShioriMapLibreView.portraitBottomHudClearance(
            isActiveNavigation: true,
            isBottomControlsExpanded: false,
            isMusicExpanded: true
        )
        let navBothExpanded = ShioriMapLibreView.portraitBottomHudClearance(
            isActiveNavigation: true,
            isBottomControlsExpanded: true,
            isMusicExpanded: true
        )

        XCTAssertEqual(cruiseCollapsed, 0.0, accuracy: 0.1)
        XCTAssertEqual(navCollapsed, 84.0, accuracy: 0.1)
        XCTAssertEqual(navExpanded, 212.0, accuracy: 0.1)
        XCTAssertEqual(navMusicExpanded, 200.0, accuracy: 0.1)
        XCTAssertEqual(navBothExpanded, 328.0, accuracy: 0.1)
        XCTAssertGreaterThan(navExpanded, navCollapsed + 120.0)
        XCTAssertGreaterThan(navMusicExpanded, navCollapsed + 110.0)

        #if canImport(UIKit)
        // Adaptive inset clamps cleanly at 52% of viewport height when both are expanded so puck never hits top banner
        let inset = ShioriMapLibreView.adaptiveContentInset(
            viewportSize: CGSize(width: 393, height: 852),
            safeAreaInsets: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0),
            isActiveNavigation: true,
            isRoutePreviewMode: false,
            bottomHudOcclusionHeight: navBothExpanded,
            isMusicExpanded: true,
            uiScale: 1.0
        )
        XCTAssertLessThanOrEqual(inset.bottom, 852.0 * 0.52 + 0.1)
        XCTAssertLessThanOrEqual(inset.top + inset.bottom, 852.0 * 0.72 + 0.1)
        XCTAssertGreaterThan(inset.bottom, 340.0)
        #endif
    }

    func testV331CorridorRoadNameNormalizationAndParallelDivergence() {
        XCTAssertEqual(NavSessionController.normalizedCorridorRoadName("環河南路三段"), "環河南路")
        XCTAssertEqual(NavSessionController.normalizedCorridorRoadName("環河快速道路"), "環河快速道路")
        XCTAssertEqual(NavSessionController.normalizedCorridorRoadName("忠孝東路四段慢車道"), "忠孝東路")
        XCTAssertEqual(NavSessionController.normalizedCorridorRoadName("雙園街"), "雙園街")

        // 1. Wanhua real test: surface 環河南路三段 (frc=5) vs surface 環河快速道路 (frc=1) at 14m -> MUST trigger!
        XCTAssertTrue(NavSessionController.evaluateParallelCorridorDiverged(
            snapDistanceMeters: 4.5,
            snapIsRamp: false,
            snapIsTunnel: false,
            routeContainsSnapLink: false,
            snapRoadFRC: 5,
            snapRoadName: "環河南路三段",
            snapLaneLabel: "",
            curLegIsTunnel: false,
            curLegRoadFRC: 1,
            curLegRoadName: "環河快速道路",
            curLegEntersFastLane: false,
            curLegEntersSlowLane: false,
            effectiveOffRouteDist: 14.0,
            isNearIntersectionTurn: false,
            isNearRampTransition: false
        ))

        // 2. Normal driving on same road (different section) 8m drift -> MUST NOT false-trigger!
        XCTAssertFalse(NavSessionController.evaluateParallelCorridorDiverged(
            snapDistanceMeters: 4.0,
            snapIsRamp: false,
            snapIsTunnel: false,
            routeContainsSnapLink: false,
            snapRoadFRC: 4,
            snapRoadName: "忠孝東路四段",
            snapLaneLabel: "",
            curLegIsTunnel: false,
            curLegRoadFRC: 4,
            curLegRoadName: "忠孝東路三段",
            curLegEntersFastLane: false,
            curLegEntersSlowLane: false,
            effectiveOffRouteDist: 8.0,
            isNearIntersectionTurn: false,
            isNearRampTransition: false
        ))

        // 3. Different parallel road near intersection turn (<25m) -> suppressed so normal turn completes cleanly
        XCTAssertFalse(NavSessionController.evaluateParallelCorridorDiverged(
            snapDistanceMeters: 5.0,
            snapIsRamp: false,
            snapIsTunnel: false,
            routeContainsSnapLink: false,
            snapRoadFRC: 5,
            snapRoadName: "雙園街",
            snapLaneLabel: "",
            curLegIsTunnel: false,
            curLegRoadFRC: 4,
            curLegRoadName: "艋舺大道",
            curLegEntersFastLane: false,
            curLegEntersSlowLane: false,
            effectiveOffRouteDist: 12.0,
            isNearIntersectionTurn: true,
            isNearRampTransition: false
        ))

        // 4. Slow lane vs route fast lane at 11.5m -> triggers parallel corridor divergence
        XCTAssertTrue(NavSessionController.evaluateParallelCorridorDiverged(
            snapDistanceMeters: 3.5,
            snapIsRamp: false,
            snapIsTunnel: false,
            routeContainsSnapLink: false,
            snapRoadFRC: 4,
            snapRoadName: "中華路一段",
            snapLaneLabel: "慢車道",
            curLegIsTunnel: false,
            curLegRoadFRC: 4,
            curLegRoadName: "中華路一段",
            curLegEntersFastLane: true,
            curLegEntersSlowLane: false,
            effectiveOffRouteDist: 11.5,
            isNearIntersectionTurn: false,
            isNearRampTransition: false
        ))
    }

    func testV331StationaryRedLightOffRouteDetection() {
        // 1. Wanhua real test: stopped at 0 km/h on 雙園街 24m off 艋舺大道 -> triggers stationary reroute!
        XCTAssertTrue(NavSessionController.evaluateStationaryClearlyOffRoute(
            speedKmh: 0.0,
            gpsTrustworthyForReroute: true,
            effectiveOffRouteDist: 24.0,
            snapDistanceMeters: 4.0,
            routeContainsSnapLink: false,
            snapRoadName: "雙園街",
            curLegRoadName: "艋舺大道"
        ))

        // 2. Normal red light stop only 12m off or on same road -> MUST NOT trigger!
        XCTAssertFalse(NavSessionController.evaluateStationaryClearlyOffRoute(
            speedKmh: 0.0,
            gpsTrustworthyForReroute: true,
            effectiveOffRouteDist: 12.0,
            snapDistanceMeters: 4.0,
            routeContainsSnapLink: false,
            snapRoadName: "雙園街",
            curLegRoadName: "艋舺大道"
        ))
        XCTAssertFalse(NavSessionController.evaluateStationaryClearlyOffRoute(
            speedKmh: 0.0,
            gpsTrustworthyForReroute: true,
            effectiveOffRouteDist: 24.0,
            snapDistanceMeters: 4.0,
            routeContainsSnapLink: false,
            snapRoadName: "艋舺大道一段",
            curLegRoadName: "艋舺大道二段"
        ))

        // 3. Moving > 6 km/h or untrustworthy GPS -> handled by moving path / suppressed
        XCTAssertFalse(NavSessionController.evaluateStationaryClearlyOffRoute(
            speedKmh: 10.0,
            gpsTrustworthyForReroute: true,
            effectiveOffRouteDist: 25.0,
            snapDistanceMeters: 4.0,
            routeContainsSnapLink: false,
            snapRoadName: "雙園街",
            curLegRoadName: "艋舺大道"
        ))
        XCTAssertFalse(NavSessionController.evaluateStationaryClearlyOffRoute(
            speedKmh: 0.0,
            gpsTrustworthyForReroute: false,
            effectiveOffRouteDist: 25.0,
            snapDistanceMeters: 4.0,
            routeContainsSnapLink: false,
            snapRoadName: "雙園街",
            curLegRoadName: "艋舺大道"
        ))
    }

    // MARK: - v3.4.1: Landscape Compass Orientation Mapping, Forward Start Heading / Stationary Projection & Camera Deduplication

    #if canImport(UIKit)
    func testV341LandscapeHeadingOrientationMapping() {
        // Apple's opposite landscape polarity: UIInterfaceOrientation.landscapeRight (top on LEFT) == CLDeviceOrientation.landscapeLeft
        XCTAssertEqual(
            SensorFusionService.clDeviceOrientation(for: .portrait, fallbackDeviceOrientation: .unknown),
            .portrait
        )
        XCTAssertEqual(
            SensorFusionService.clDeviceOrientation(for: .portraitUpsideDown, fallbackDeviceOrientation: .unknown),
            .portraitUpsideDown
        )
        XCTAssertEqual(
            SensorFusionService.clDeviceOrientation(for: .landscapeRight, fallbackDeviceOrientation: .portrait),
            .landscapeLeft
        )
        XCTAssertEqual(
            SensorFusionService.clDeviceOrientation(for: .landscapeLeft, fallbackDeviceOrientation: .portrait),
            .landscapeRight
        )
        // Unknown interface orientation falls back to UIDeviceOrientation
        XCTAssertEqual(
            SensorFusionService.clDeviceOrientation(for: .unknown, fallbackDeviceOrientation: .landscapeLeft),
            .landscapeLeft
        )
        XCTAssertEqual(
            SensorFusionService.clDeviceOrientation(for: .unknown, fallbackDeviceOrientation: .landscapeRight),
            .landscapeRight
        )
        XCTAssertEqual(
            SensorFusionService.clDeviceOrientation(for: .unknown, fallbackDeviceOrientation: .portraitUpsideDown),
            .portraitUpsideDown
        )
        XCTAssertEqual(
            SensorFusionService.clDeviceOrientation(for: .unknown, fallbackDeviceOrientation: .faceUp),
            .portrait
        )
    }
    #endif

    func testV341StartRouteHeadingAndStationaryProjectionStaysOnSegment0() {
        // 1. Priority order of `resolveStartRouteHeading`
        XCTAssertEqual(
            NavSessionController.resolveStartRouteHeading(
                speedKmh: 20.0,
                currentHeading: 120.0,
                lastReliableTravelHeadingDeg: 90.0,
                hasValidCompassHeading: true,
                snappedRoadHeadingDeg: 45.0
            ),
            120.0
        )
        XCTAssertEqual(
            NavSessionController.resolveStartRouteHeading(
                speedKmh: 0.0,
                currentHeading: 210.0,
                lastReliableTravelHeadingDeg: 95.0,
                hasValidCompassHeading: true,
                snappedRoadHeadingDeg: 45.0
            ),
            95.0
        )
        XCTAssertEqual(
            NavSessionController.resolveStartRouteHeading(
                speedKmh: 0.0,
                currentHeading: 210.0,
                lastReliableTravelHeadingDeg: nil,
                hasValidCompassHeading: true,
                snappedRoadHeadingDeg: 45.0
            ),
            210.0
        )
        XCTAssertEqual(
            NavSessionController.resolveStartRouteHeading(
                speedKmh: 0.0,
                currentHeading: 210.0,
                lastReliableTravelHeadingDeg: nil,
                hasValidCompassHeading: false,
                snappedRoadHeadingDeg: 45.0
            ),
            45.0
        )

        // 2. Stationary projection (`headingDegrees: nil`) stays on Segment 0 instead of jumping to Segment 1!
        // Simulated L-shaped corner (景新街 seg 0 going North 20m -> turn East onto 景新街230巷 seg 1 going East 40m)
        let p0 = CLLocationCoordinate2D(latitude: 24.98800, longitude: 121.51200)
        let p1 = CLLocationCoordinate2D(latitude: 24.98818, longitude: 121.51200) // ~20m North
        let p2 = CLLocationCoordinate2D(latitude: 24.98818, longitude: 121.51240) // ~40m East
        let vehicleNearStart = CLLocationCoordinate2D(latitude: 24.98803, longitude: 121.51201) // ~3m along seg 0

        // With a mismatched static compass heading (90° East, perpendicular to seg 0), old code penalized seg 0 (+18..+45m) and jumped to seg 1!
        let badWithCompass = NavSessionController.projectAlongPolyline(
            point: vehicleNearStart,
            polyline: [p0, p1, p2],
            hintIndex: 0,
            headingDegrees: 90.0
        )
        XCTAssertEqual(badWithCompass.segmentIndex, 1)

        // With v3.4.1 stationary `headingDegrees: nil`, vehicle stays cleanly on Segment 0 (zero initial blue-line gap!)
        let goodStationary = NavSessionController.projectAlongPolyline(
            point: vehicleNearStart,
            polyline: [p0, p1, p2],
            hintIndex: 0,
            headingDegrees: nil
        )
        XCTAssertEqual(goodStationary.segmentIndex, 0)
        XCTAssertLessThan(goodStationary.perpendicularDistanceMeters, 2.0)
    }

    func testV341SpeedCameraDeduplication() {
        let baseCoord = CLLocationCoordinate2D(latitude: 25.03396, longitude: 121.56446)
        let twinCoord = CLLocationCoordinate2D(latitude: 25.03406, longitude: 121.56452) // ~13m away
        let farCoord = CLLocationCoordinate2D(latitude: 25.03650, longitude: 121.56446) // ~280m away

        // 1. Co-located sibling AI cameras within 5m distance diff: prefers richer enforcementTagCount / label!
        let sparseAI = SHSpeedCameraAlert(
            id: 101,
            coordinate: baseCoord,
            distanceMeters: 200.0,
            speedLimitKmh: 50,
            cameraType: .aiEnforcement,
            enforcementTagCount: 1,
            enforcementLabel: ""
        )
        let richAI = SHSpeedCameraAlert(
            id: 102,
            coordinate: twinCoord,
            distanceMeters: 203.0,
            speedLimitKmh: 50,
            cameraType: .aiEnforcement,
            enforcementTagCount: 3,
            enforcementLabel: "闖紅燈、未禮讓行人、跨越雙白線"
        )
        let dedupAI = NavSessionController.deduplicateApproachingCameras([sparseAI, richAI])
        XCTAssertEqual(dedupAI.count, 1)
        XCTAssertEqual(dedupAI.first?.id, 102)

        // 2. Adjacent fixed speed cameras 20m apart (same limit): merges to nearer camera!
        let nearFixed = SHSpeedCameraAlert(
            id: 201,
            coordinate: baseCoord,
            distanceMeters: 180.0,
            speedLimitKmh: 60,
            cameraType: .fixedSpeed
        )
        let twinFixed = SHSpeedCameraAlert(
            id: 202,
            coordinate: twinCoord,
            distanceMeters: 200.0,
            speedLimitKmh: 60,
            cameraType: .fixedSpeed
        )
        let farFixed = SHSpeedCameraAlert(
            id: 203,
            coordinate: farCoord,
            distanceMeters: 460.0,
            speedLimitKmh: 60,
            cameraType: .fixedSpeed
        )
        let dedupFixed = NavSessionController.deduplicateApproachingCameras([nearFixed, twinFixed, farFixed])
        XCTAssertEqual(dedupFixed.map(\.id), [201, 203])

        // 3. Section start & section end gates MUST NEVER be merged even if spatially close!
        let secStart1 = SHSpeedCameraAlert(
            id: 301,
            coordinate: baseCoord,
            distanceMeters: 150.0,
            speedLimitKmh: 70,
            cameraType: .sectionStart
        )
        let secStart2 = SHSpeedCameraAlert(
            id: 302,
            coordinate: twinCoord,
            distanceMeters: 155.0,
            speedLimitKmh: 70,
            cameraType: .sectionStart
        )
        let dedupSections = NavSessionController.deduplicateApproachingCameras([secStart1, secStart2])
        XCTAssertEqual(dedupSections.map(\.id), [301, 302])
    }

    func testV341LiveActivity1HzUpdatePolicy() {
        XCTAssertEqual(NavLiveActivityController.routineUpdateIntervalSeconds, 1.0, accuracy: 0.001)
        XCTAssertEqual(NavLiveActivityController.heartbeatRefreshIntervalSeconds, 20.0, accuracy: 0.001)

        // 1. First dispatch always runs immediately.
        XCTAssertTrue(
            NavLiveActivityController.shouldDispatchUpdate(
                hasPreviousState: false,
                stateChanged: false,
                importantChanged: false,
                elapsedSeconds: 0.0
            )
        )

        // 2. Identical state (e.g., stopped at 0 km/h at red light) skips routine 1s wakeups and only sends on 20s heartbeat.
        XCTAssertFalse(
            NavLiveActivityController.shouldDispatchUpdate(
                hasPreviousState: true,
                stateChanged: false,
                importantChanged: false,
                elapsedSeconds: 5.0
            )
        )
        XCTAssertTrue(
            NavLiveActivityController.shouldDispatchUpdate(
                hasPreviousState: true,
                stateChanged: false,
                importantChanged: false,
                elapsedSeconds: 20.5
            )
        )

        // 3. Dynamic state change (speed / distance / speed limit) throttles below 1.0s and dispatches cleanly at >= 1.0s.
        XCTAssertFalse(
            NavLiveActivityController.shouldDispatchUpdate(
                hasPreviousState: true,
                stateChanged: true,
                importantChanged: false,
                elapsedSeconds: 0.5
            )
        )
        XCTAssertTrue(
            NavLiveActivityController.shouldDispatchUpdate(
                hasPreviousState: true,
                stateChanged: true,
                importantChanged: false,
                elapsedSeconds: 1.0
            )
        )

        // 4. Important metadata change (road / maneuver / ETA / camera alert) bypasses the 1.0s throttle immediately.
        XCTAssertTrue(
            NavLiveActivityController.shouldDispatchUpdate(
                hasPreviousState: true,
                stateChanged: true,
                importantChanged: true,
                elapsedSeconds: 0.1
            )
        )
    }

    // MARK: - v3.4.3: Turn Displayed Heading Alignment & Regression Guards

    func testV343TurnDisplayedHeadingAlignmentAndGuards() {
        // Positive 1: Moving 12 km/h with stale pre-turn heading (90° off, `hasFreshMovementHeading == false`)
        // and tight snap (`snapDistanceMeters = 3m`) MUST align to newly snapped road tangent!
        let staleTurnAligned = NavSessionController.resolveDisplayedHeading(
            snapRoadHeadingDegrees: 90.0,
            snapIsWrongWay: false,
            snapDistanceMeters: 3.0,
            isDeadReckoningInTunnel: false,
            speedKmh: 12.0,
            liveHeading: 0.0,
            hasFreshMovementHeading: false,
            isOnActiveRoute: false
        )
        XCTAssertEqual(staleTurnAligned ?? -1, 90.0, accuracy: 0.01)

        // Positive 2: Fresh GPS heading within widened <= 45° window (38° diff) aligns smoothly to road tangent.
        let fresh38Aligned = NavSessionController.resolveDisplayedHeading(
            snapRoadHeadingDegrees: 128.0,
            snapIsWrongWay: false,
            snapDistanceMeters: 6.0,
            isDeadReckoningInTunnel: false,
            speedKmh: 28.0,
            liveHeading: 90.0,
            hasFreshMovementHeading: true,
            isOnActiveRoute: false
        )
        XCTAssertEqual(fresh38Aligned ?? -1, 128.0, accuracy: 0.01)

        // Positive 3: Active-route turn with fresh GPS heading 65° off (<= 75°) and tight <= 10m snap aligns to road tangent.
        let activeRoute65Aligned = NavSessionController.resolveDisplayedHeading(
            snapRoadHeadingDegrees: 155.0,
            snapIsWrongWay: false,
            snapDistanceMeters: 5.0,
            isDeadReckoningInTunnel: false,
            speedKmh: 18.0,
            liveHeading: 90.0,
            hasFreshMovementHeading: true,
            isOnActiveRoute: true
        )
        XCTAssertEqual(activeRoute65Aligned ?? -1, 155.0, accuracy: 0.01)

        // Positive 4: Tunnel dead reckoning always follows snapped tunnel road tangent.
        let tunnelAligned = NavSessionController.resolveDisplayedHeading(
            snapRoadHeadingDegrees: 210.0,
            snapIsWrongWay: false,
            snapDistanceMeters: 15.0,
            isDeadReckoningInTunnel: true,
            speedKmh: 60.0,
            liveHeading: 10.0,
            hasFreshMovementHeading: true,
            isOnActiveRoute: true
        )
        XCTAssertEqual(tunnelAligned ?? -1, 210.0, accuracy: 0.01)

        // Negative 1: Wrong-way snap MUST NEVER invert the arrow — always preserve live heading!
        let wrongWayPreserved = NavSessionController.resolveDisplayedHeading(
            snapRoadHeadingDegrees: 180.0,
            snapIsWrongWay: true,
            snapDistanceMeters: 2.0,
            isDeadReckoningInTunnel: false,
            speedKmh: 35.0,
            liveHeading: 0.0,
            hasFreshMovementHeading: true,
            isOnActiveRoute: true
        )
        XCTAssertEqual(wrongWayPreserved ?? -1, 0.0, accuracy: 0.01)

        // Negative 2: Stationary / low-speed (< 4.5 km/h) MUST preserve live compass heading (v3.4.1 landscape compass guard).
        let stationaryCompass = NavSessionController.resolveDisplayedHeading(
            snapRoadHeadingDegrees: 90.0,
            snapIsWrongWay: false,
            snapDistanceMeters: 2.0,
            isDeadReckoningInTunnel: false,
            speedKmh: 1.0,
            liveHeading: 245.0,
            hasFreshMovementHeading: false,
            isOnActiveRoute: true
        )
        XCTAssertEqual(stationaryCompass ?? -1, 245.0, accuracy: 0.01)

        // Negative 3: Genuine cross-cut / U-turn with fresh GPS heading 110° (> 75°) follows live heading.
        let genuineUTurn = NavSessionController.resolveDisplayedHeading(
            snapRoadHeadingDegrees: 90.0,
            snapIsWrongWay: false,
            snapDistanceMeters: 4.0,
            isDeadReckoningInTunnel: false,
            speedKmh: 20.0,
            liveHeading: 200.0,
            hasFreshMovementHeading: true,
            isOnActiveRoute: true
        )
        XCTAssertEqual(genuineUTurn ?? -1, 200.0, accuracy: 0.01)
    }

    // MARK: - v3.4.4: Sustained Same-Name Parallel Carriageway Off-Route Detection & Guards

    func testV344SustainedSameNameParallelOffRouteDetectionAndGuards() {
        // Positive 1 (Real Zhonghe case: 環河東路五段 L1238213 vs L554971, 10.3m apart, same name, 41 km/h):
        XCTAssertTrue(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 41.0,
                horizontalAccuracyMeters: 8.0,
                snapDistanceMeters: 2.0,
                snapIsRamp: false,
                snapIsTunnel: false,
                snapIsWrongWay: false,
                curLegIsTunnel: false,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 10.3,
                rawGPSOffRouteDist: 10.3
            )
        )
        XCTAssertTrue(
            NavSessionController.shouldTriggerSustainedParallelOffRoute(
                consecutiveSamples: 4,
                accumulatedTravelMeters: 45.0
            )
        )

        // Positive 2 (Boundary: across two consecutive off-route links totaling 4 ticks & 35m):
        XCTAssertTrue(
            NavSessionController.shouldTriggerSustainedParallelOffRoute(
                consecutiveSamples: 4,
                accumulatedTravelMeters: 35.0
            )
        )

        // Negative 1 (Urban canyon poor GPS accuracy: acc = 25m > 20m):
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 41.0,
                horizontalAccuracyMeters: 25.0,
                snapDistanceMeters: 2.0,
                snapIsRamp: false,
                snapIsTunnel: false,
                snapIsWrongWay: false,
                curLegIsTunnel: false,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 10.3,
                rawGPSOffRouteDist: 10.3
            )
        )

        // Negative 2 (Ambiguous mid-carriageway drift: snapDist=5.5, rawGPSOffRoute=8.5, margin=3.0 < 4.0):
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 35.0,
                horizontalAccuracyMeters: 8.0,
                snapDistanceMeters: 5.5,
                snapIsRamp: false,
                snapIsTunnel: false,
                snapIsWrongWay: false,
                curLegIsTunnel: false,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 8.5,
                rawGPSOffRouteDist: 8.5
            )
        )

        // Negative 3 (Lateral separation < 8m OR snap distance > 7.5m):
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 40.0,
                horizontalAccuracyMeters: 8.0,
                snapDistanceMeters: 2.0,
                snapIsRamp: false,
                snapIsTunnel: false,
                snapIsWrongWay: false,
                curLegIsTunnel: false,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 7.4,
                rawGPSOffRouteDist: 7.4
            )
        )
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 40.0,
                horizontalAccuracyMeters: 8.0,
                snapDistanceMeters: 8.0,
                snapIsRamp: false,
                snapIsTunnel: false,
                snapIsWrongWay: false,
                curLegIsTunnel: false,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 13.0,
                rawGPSOffRouteDist: 13.0
            )
        )

        // Negative 4 (Brief multipath spike or short turn-pocket merge: < 4 ticks OR < 35m travel):
        XCTAssertFalse(
            NavSessionController.shouldTriggerSustainedParallelOffRoute(
                consecutiveSamples: 3,
                accumulatedTravelMeters: 40.0
            )
        )
        XCTAssertFalse(
            NavSessionController.shouldTriggerSustainedParallelOffRoute(
                consecutiveSamples: 4,
                accumulatedTravelMeters: 28.0
            )
        )

        // Negative 5 (Slow red-light creep 5 km/h, ramp, tunnel, wrong-way, curLeg tunnel, or on active route link):
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 5.0,
                horizontalAccuracyMeters: 6.0,
                snapDistanceMeters: 1.5,
                snapIsRamp: false,
                snapIsTunnel: false,
                snapIsWrongWay: false,
                curLegIsTunnel: false,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 10.5,
                rawGPSOffRouteDist: 10.5
            )
        )
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 45.0,
                horizontalAccuracyMeters: 6.0,
                snapDistanceMeters: 1.5,
                snapIsRamp: true,
                snapIsTunnel: false,
                snapIsWrongWay: false,
                curLegIsTunnel: false,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 10.5,
                rawGPSOffRouteDist: 10.5
            )
        )
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 45.0,
                horizontalAccuracyMeters: 6.0,
                snapDistanceMeters: 1.5,
                snapIsRamp: false,
                snapIsTunnel: true,
                snapIsWrongWay: false,
                curLegIsTunnel: false,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 10.5,
                rawGPSOffRouteDist: 10.5
            )
        )
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 45.0,
                horizontalAccuracyMeters: 6.0,
                snapDistanceMeters: 1.5,
                snapIsRamp: false,
                snapIsTunnel: false,
                snapIsWrongWay: true,
                curLegIsTunnel: false,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 10.5,
                rawGPSOffRouteDist: 10.5
            )
        )
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 45.0,
                horizontalAccuracyMeters: 6.0,
                snapDistanceMeters: 1.5,
                snapIsRamp: false,
                snapIsTunnel: false,
                snapIsWrongWay: false,
                curLegIsTunnel: true,
                routeContainsSnapLink: false,
                effectiveOffRouteDist: 10.5,
                rawGPSOffRouteDist: 10.5
            )
        )
        XCTAssertFalse(
            NavSessionController.isSustainedParallelOffRouteCandidate(
                speedKmh: 45.0,
                horizontalAccuracyMeters: 6.0,
                snapDistanceMeters: 1.5,
                snapIsRamp: false,
                snapIsTunnel: false,
                snapIsWrongWay: false,
                curLegIsTunnel: false,
                routeContainsSnapLink: true,
                effectiveOffRouteDist: 10.5,
                rawGPSOffRouteDist: 10.5
            )
        )
    }

    /// v3.5.0: Verifies `SHJunctionFallbackMode` rawValue & `.sbak` backward-compatibility with `.firstPerson3D` first.
    func testJunctionFallbackModeRawValuesAndSbakCompatibility() {
        XCTAssertEqual(SHJunctionFallbackMode.allCases.first, .firstPerson3D)
        XCTAssertEqual(SHJunctionFallbackMode.firstPerson3D.rawValue, "firstPerson3D")
        XCTAssertEqual(SHJunctionFallbackMode.topDownTactical.rawValue, "topDownTactical")
        XCTAssertEqual(SHJunctionFallbackMode.signboardAndLaneCard.rawValue, "signboardAndLaneCard")
        XCTAssertEqual(SHJunctionFallbackMode.customImagesOnly.rawValue, "customImagesOnly")

        XCTAssertEqual(SHJunctionFallbackMode(rawValue: "firstPerson3D"), .firstPerson3D)
        XCTAssertEqual(SHJunctionFallbackMode(rawValue: "topDownTactical"), .topDownTactical)
        XCTAssertEqual(SHJunctionFallbackMode(rawValue: "signboardAndLaneCard"), .signboardAndLaneCard)
        XCTAssertEqual(SHJunctionFallbackMode(rawValue: "customImagesOnly"), .customImagesOnly)
        XCTAssertNil(SHJunctionFallbackMode(rawValue: "legacyUnknown"))

        XCTAssertEqual(SHJunctionFallbackMode.firstPerson3D.localizedTitle(.traditionalChinese), "3D 第一人稱實景路口（推薦）")
        XCTAssertEqual(SHJunctionFallbackMode.firstPerson3D.localizedTitle(.english), "3D First-Person Junction View (Recommended)")
        XCTAssertEqual(SHJunctionFallbackMode.firstPerson3D.localizedTitle(.japanese), "3D 一人称交差点ビュー（推奨）")
    }

    /// v3.5.0: Verifies right-handed coordinate conversion `(x, y, z) -> (x, z, -y)` with zero left/right mirroring,
    /// discrete `width_level (1..5)` real-meter road width lookup, and `localZ` length-mismatch fallback guard.
    func testJunction3DMathCoordinatesWidthsAndZFallback() {
        // Right-handed conversion: +X right stays +X, +Y forward maps to -Z, +Z up maps to +Y
        let rightTurnAhead = SHJunction3DMath.localToSceneKit(x: 12.5, y: 40.0, z: 6.5)
        XCTAssertEqual(rightTurnAhead.x, 12.5, accuracy: 0.001)
        XCTAssertEqual(rightTurnAhead.y, 6.5, accuracy: 0.001)
        XCTAssertEqual(rightTurnAhead.z, -40.0, accuracy: 0.001)

        let leftBehindUnderpass = SHJunction3DMath.localToSceneKit(x: -8.0, y: -15.0, z: -5.0)
        XCTAssertEqual(leftBehindUnderpass.x, -8.0, accuracy: 0.001)
        XCTAssertEqual(leftBehindUnderpass.y, -5.0, accuracy: 0.001)
        XCTAssertEqual(leftBehindUnderpass.z, 15.0, accuracy: 0.001)

        // Discrete width_level (1..5) lookup (NEVER width_dm / 10.0!)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 0, widthLevel: 1, isRamp: false), 10.5, accuracy: 0.01)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 0, widthLevel: 5, isRamp: false), 14.5, accuracy: 0.01)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 1, widthLevel: 1, isRamp: false), 9.0, accuracy: 0.01)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 1, widthLevel: 5, isRamp: false), 12.0, accuracy: 0.01)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 2, widthLevel: 1, isRamp: false), 7.5, accuracy: 0.01)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 3, widthLevel: 5, isRamp: false), 11.5, accuracy: 0.01)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 0, widthLevel: 1, isRamp: true), 5.5, accuracy: 0.01)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 1, widthLevel: 5, isRamp: true), 7.5, accuracy: 0.01)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 5, widthLevel: 1, isRamp: false), 5.5, accuracy: 0.01)
        XCTAssertEqual(SHJunction3DMath.roadWidthMeters(frc: 5, widthLevel: 5, isRamp: false), 7.0, accuracy: 0.01)

        // Safe Z fallback when localZ count does not match points count
        XCTAssertEqual(SHJunction3DMath.resolvedSegmentZ(pointsCount: 3, localZ: [], isElevated: true, isTunnel: false), [6.5, 6.5, 6.5])
        XCTAssertEqual(SHJunction3DMath.resolvedSegmentZ(pointsCount: 2, localZ: [1.0], isElevated: false, isTunnel: true), [-5.0, -5.0])
        XCTAssertEqual(SHJunction3DMath.resolvedSegmentZ(pointsCount: 2, localZ: [], isElevated: false, isTunnel: false), [0.0, 0.0])
        XCTAssertEqual(SHJunction3DMath.resolvedSegmentZ(pointsCount: 3, localZ: [0.0, 3.2, 6.4], isElevated: true, isTunnel: false), [0.0, 3.2, 6.4])
    }

    /// v3.5.2: Verifies `primaryForkPoint` origin-proximity targeting, elevated uphill-crest-clearing golden camera
    /// (anchored at sFork - 30m, eyeZ = max(deckZ + 8.5, maxForkAheadZ + 5.2), lateral midpoint framing, invariant
    /// to GPS userLocalPoint), overhead viaduct anti-clipping clamp, recommended-lane lateral alignment,
    /// building LOS culling/corridor fading, and safe bridge pier lower-road clearance.
    func testJunction3DCameraOverheadClampBuildingLOSAndPierSafety() {
        // 0. primaryForkPoint must pick the fork apex closest to (0, 0) within <= 35m, ignoring distant pre-fork alleys
        let mixedForks: [CGPoint] = [
            CGPoint(x: 0, y: -48), // Distant pre-fork alley (> 35m) — must NOT win!
            CGPoint(x: 2, y: -26), // Closer earlier alley (26.08m)
            CGPoint(x: 1, y: 2)    // True maneuver fork apex near origin (2.24m) — MUST win!
        ]
        XCTAssertEqual(SHJunction3DMath.primaryForkPoint(in: mixedForks), CGPoint(x: 1, y: 2))
        XCTAssertEqual(
            SHJunction3DMath.primaryForkPoint(in: [CGPoint(x: 0, y: -42), CGPoint(x: 0, y: 50)]),
            .zero
        )
        XCTAssertEqual(SHJunction3DMath.primaryForkPoint(in: []), .zero)

        let routePts: [CGPoint] = [
            CGPoint(x: 0, y: -60),
            CGPoint(x: 0, y: 0),
            CGPoint(x: 15, y: 60)
        ]
        let routeZ: [Float] = [0.0, 0.0, 0.0]
        let forkPts: [CGPoint] = [CGPoint(x: 0, y: -45), CGPoint(x: 0, y: 0)]

        // 1. Open sky flat road: static camera anchors at sCam = sFork - 30m (y = -30m), eyeZ = deckZ + 9.0m,
        //    lookAtZ = 0.6m, ignores distant pre-fork alley at y = -45m, and MUST NOT drift regardless of userLocalPoint!
        let openPoseNil = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: routePts,
            activeRouteZ: routeZ,
            forkPoints: forkPts,
            userLocalPoint: nil,
            overheadCandidates: []
        )
        let openPoseFar = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: routePts,
            activeRouteZ: routeZ,
            forkPoints: forkPts,
            userLocalPoint: CGPoint(x: 0, y: -55),
            overheadCandidates: []
        )
        let openPoseNear = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: routePts,
            activeRouteZ: routeZ,
            forkPoints: forkPts,
            userLocalPoint: CGPoint(x: 3, y: -5),
            overheadCandidates: []
        )
        XCTAssertEqual(openPoseNil, openPoseFar)
        XCTAssertEqual(openPoseNil, openPoseNear)
        XCTAssertFalse(openPoseNil.wasOverheadClamped)
        XCTAssertEqual(openPoseNil.eyeY, -30.0, accuracy: 0.2)
        XCTAssertEqual(openPoseNil.eyeZ, 9.0, accuracy: 0.05)
        XCTAssertEqual(openPoseNil.sceneEyeY, 9.0, accuracy: 0.05)
        XCTAssertEqual(openPoseNil.sceneEyeZ, 30.0, accuracy: 0.2)
        XCTAssertEqual(openPoseNil.lookAtZ, 0.6, accuracy: 0.05)

        // 1B. Uphill expressway overpass ramp (e.g. Jingping Rd -> Expy 64 climbing to +6.5m within 45m past fork):
        //     eyeZ MUST rise to >= maxForkAheadZ + 5.2 = 11.7m to overlook the uphill bridge crest!
        let uphillPts: [CGPoint] = [
            CGPoint(x: 0, y: -60),
            CGPoint(x: 0, y: 0),
            CGPoint(x: -2, y: 40),
            CGPoint(x: -4, y: 80)
        ]
        let uphillZ: [Float] = [0.0, 0.0, 6.5, 6.5]
        let competingSurface = SHJunction3DSegmentElevationProfile(
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 9, y: 30), CGPoint(x: 12, y: 60)],
            zValues: [0.0, 0.0, 0.0],
            isElevated: false,
            isOnActiveRoute: false,
            isCompetingFork: true
        )
        let uphillPose = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: uphillPts,
            activeRouteZ: uphillZ,
            forkPoints: [CGPoint(x: 0, y: -45), CGPoint(x: 0, y: 0)],
            userLocalPoint: nil,
            overheadCandidates: [competingSurface]
        )
        XCTAssertFalse(uphillPose.wasOverheadClamped)
        XCTAssertGreaterThanOrEqual(uphillPose.eyeZ, 6.5 + 5.2 - 0.05)
        XCTAssertEqual(uphillPose.eyeZ, 11.7, accuracy: 0.05)
        // Lateral midpoint framing must bias lookAtX positively toward the competing fork on the right (capped within ±5.5m)
        XCTAssertGreaterThan(uphillPose.lookAtX, 0.5)
        XCTAssertLessThanOrEqual(uphillPose.lookAtX, 5.5)

        // 1C. Uphill overpass WITH a genuine overhead bridge at z = 9.0m directly above static camera (y = -30m):
        //     overhead anti-clipping clamp MUST still protect camera -> max(0 + 1.8, min(11.7, 9.0 - 1.5)) = 7.5m!
        let upperViaduct = SHJunction3DSegmentElevationProfile(
            points: [CGPoint(x: -20, y: -30), CGPoint(x: 20, y: -30)],
            zValues: [9.0, 9.0],
            isElevated: true,
            isOnActiveRoute: false
        )
        let uphillClamped = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: uphillPts,
            activeRouteZ: uphillZ,
            forkPoints: [CGPoint(x: 0, y: 0)],
            userLocalPoint: nil,
            overheadCandidates: [competingSurface, upperViaduct]
        )
        XCTAssertTrue(uphillClamped.wasOverheadClamped)
        XCTAssertEqual(uphillClamped.eyeZ, 7.5, accuracy: 0.05)

        // 2. Low overhead viaduct deck at z = 5.0m (4.2 <= clearance < 6.0) directly above flat static camera (y = -30m):
        //    eyeZ must clamp to max(deckZ + 3.2, min(9.0, 5.0 - 1.2)) = 3.8m!
        let overheadBridge = SHJunction3DSegmentElevationProfile(
            points: [CGPoint(x: -20, y: -30), CGPoint(x: 20, y: -30)],
            zValues: [5.0, 5.0],
            isElevated: true,
            isOnActiveRoute: false
        )
        let clampedPose = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: routePts,
            activeRouteZ: routeZ,
            forkPoints: forkPts,
            userLocalPoint: CGPoint(x: 0, y: -10),
            overheadCandidates: [overheadBridge]
        )
        XCTAssertTrue(clampedPose.wasOverheadClamped)
        XCTAssertEqual(clampedPose.eyeZ, 3.8, accuracy: 0.05)

        // 2B. Ultra-low overhead deck at z = 3.8m (clearance < 4.2):
        //     safeFloor = deckZ + 2.4, ceiling = 3.8 - 1.3 = 2.5 -> eyeZ = 2.5m!
        let ultraLowBridge = SHJunction3DSegmentElevationProfile(
            points: [CGPoint(x: -20, y: -30), CGPoint(x: 20, y: -30)],
            zValues: [3.8, 3.8],
            isElevated: true,
            isOnActiveRoute: false
        )
        let ultraLowPose = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: routePts,
            activeRouteZ: routeZ,
            forkPoints: forkPts,
            userLocalPoint: nil,
            overheadCandidates: [ultraLowBridge]
        )
        XCTAssertTrue(ultraLowPose.wasOverheadClamped)
        XCTAssertEqual(ultraLowPose.eyeZ, 2.5, accuracy: 0.05)

        // 3. Recommended-lane lateral offset & ribbon width alignment
        let leftTwoOfThree = SHJunction3DMath.recommendedLaneLateralOffset(
            laneCount: 3,
            recommendedLaneMask: 0b011,
            roadWidth: 12.0
        )
        XCTAssertEqual(leftTwoOfThree.centerOffset, -2.0, accuracy: 0.01) // -roadWidth / 6
        XCTAssertEqual(leftTwoOfThree.ribbonWidth, 5.6, accuracy: 0.01)   // 2 lanes * 4m * 0.70

        let rightmostOneOfThree = SHJunction3DMath.recommendedLaneLateralOffset(
            laneCount: 3,
            recommendedLaneMask: 0b100,
            roadWidth: 12.0
        )
        XCTAssertEqual(rightmostOneOfThree.centerOffset, 4.0, accuracy: 0.01) // +roadWidth / 3
        XCTAssertEqual(rightmostOneOfThree.ribbonWidth, 2.8, accuracy: 0.01)  // 1 lane * 4m * 0.70

        let allThree = SHJunction3DMath.recommendedLaneLateralOffset(
            laneCount: 3,
            recommendedLaneMask: 0b111,
            roadWidth: 12.0
        )
        XCTAssertEqual(allThree.centerOffset, 0.0, accuracy: 0.01)
        XCTAssertEqual(allThree.ribbonWidth, 8.4, accuracy: 0.01)

        let zeroLanes = SHJunction3DMath.recommendedLaneLateralOffset(
            laneCount: 0,
            recommendedLaneMask: 0b001,
            roadWidth: 10.0
        )
        XCTAssertEqual(zeroLanes.centerOffset, 0.0, accuracy: 0.01)
        XCTAssertEqual(zeroLanes.ribbonWidth, 4.8, accuracy: 0.01)

        let emptyMask = SHJunction3DMath.recommendedLaneLateralOffset(
            laneCount: 3,
            recommendedLaneMask: 0,
            roadWidth: 10.0
        )
        XCTAssertEqual(emptyMask.centerOffset, 0.0, accuracy: 0.01)
        XCTAssertEqual(emptyMask.ribbonWidth, 4.8, accuracy: 0.01)

        // 4. Building LOS guard: < 6m from route -> culled; in camera->fork ±12m corridor -> faded(0.10); else visible
        let onRoadBld = SHJunctionLocalBuilding(
            footprint: [CGPoint(x: 3, y: -12), CGPoint(x: 9, y: -12), CGPoint(x: 9, y: -6), CGPoint(x: 3, y: -6)],
            heightMeters: 18,
            centroid: CGPoint(x: 6, y: -9)
        )
        XCTAssertEqual(
            SHJunction3DMath.evaluateBuildingVisibility(
                building: onRoadBld,
                activeRoutePoints: routePts,
                cameraLocalXY: CGPoint(x: 0, y: -34),
                forkLocalXY: CGPoint(x: 0, y: 0),
                isDark: true
            ),
            .culled
        )

        let corridorBld = SHJunctionLocalBuilding(
            footprint: [CGPoint(x: 7, y: -14), CGPoint(x: 13, y: -14), CGPoint(x: 13, y: -8), CGPoint(x: 7, y: -8)],
            heightMeters: 22,
            centroid: CGPoint(x: 10, y: -11)
        )
        XCTAssertEqual(
            SHJunction3DMath.evaluateBuildingVisibility(
                building: corridorBld,
                activeRoutePoints: routePts,
                cameraLocalXY: CGPoint(x: 0, y: -34),
                forkLocalXY: CGPoint(x: 0, y: 0),
                isDark: true
            ),
            .faded(alpha: 0.10)
        )

        let sideBld = SHJunctionLocalBuilding(
            footprint: [CGPoint(x: 22, y: 10), CGPoint(x: 32, y: 10), CGPoint(x: 32, y: 20), CGPoint(x: 22, y: 20)],
            heightMeters: 28,
            centroid: CGPoint(x: 27, y: 15)
        )
        XCTAssertEqual(
            SHJunction3DMath.evaluateBuildingVisibility(
                building: sideBld,
                activeRoutePoints: routePts,
                cameraLocalXY: CGPoint(x: 0, y: -34),
                forkLocalXY: CGPoint(x: 0, y: 0),
                isDark: true
            ),
            .visible(alpha: 0.62)
        )
        XCTAssertEqual(
            SHJunction3DMath.evaluateBuildingVisibility(
                building: sideBld,
                activeRoutePoints: routePts,
                cameraLocalXY: CGPoint(x: 0, y: -34),
                forkLocalXY: CGPoint(x: 0, y: 0),
                isDark: false
            ),
            .visible(alpha: 0.56)
        )

        // 5. Bridge pier safety: reject if lower road within 4.5m or deckZ < 3.2m; accept when clear
        let surfaceRoad = SHJunction3DSegmentElevationProfile(
            points: [CGPoint(x: -30, y: 0), CGPoint(x: 30, y: 0)],
            zValues: [0.0, 0.0],
            isElevated: false,
            isOnActiveRoute: false
        )
        XCTAssertFalse(SHJunction3DMath.isBridgePierSafe(atXY: CGPoint(x: 0, y: 2.0), deckZ: 6.5, allSegments: [surfaceRoad]))
        XCTAssertFalse(SHJunction3DMath.isBridgePierSafe(atXY: CGPoint(x: 0, y: 20.0), deckZ: 2.8, allSegments: [surfaceRoad]))
        XCTAssertTrue(SHJunction3DMath.isBridgePierSafe(atXY: CGPoint(x: 0, y: 20.0), deckZ: 6.5, allSegments: [surfaceRoad]))
    }

    /// v3.5.1: Verifies one-time v350DefaultFirstPerson3D migration from legacy `topDownTactical` to `.firstPerson3D`
    /// while respecting manual rollback to 2D and preserving explicit non-default modes.
    @MainActor
    func testV351JunctionFallbackModeOneTimeMigration() {
        let suiteName = "shiori.test.v351.migration.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to allocate isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Legacy user on old default "topDownTactical" -> upgraded once to .firstPerson3D
        defaults.set(SHJunctionFallbackMode.topDownTactical.rawValue, forKey: "shiori.alert.junctionFallbackMode")
        XCTAssertEqual(ThemeManager.resolveMigratedJunctionFallbackMode(defaults: defaults), .firstPerson3D)
        XCTAssertTrue(defaults.bool(forKey: "shiori.migration.v350DefaultFirstPerson3D"))
        XCTAssertEqual(defaults.string(forKey: "shiori.alert.junctionFallbackMode"), SHJunctionFallbackMode.firstPerson3D.rawValue)

        // 2. User manually switches back to 2D -> permanently respected on next launch
        defaults.set(SHJunctionFallbackMode.topDownTactical.rawValue, forKey: "shiori.alert.junctionFallbackMode")
        XCTAssertEqual(ThemeManager.resolveMigratedJunctionFallbackMode(defaults: defaults), .topDownTactical)

        // 3. Existing user who explicitly selected .signboardAndLaneCard or .customImagesOnly -> untouched
        for preserved in [SHJunctionFallbackMode.signboardAndLaneCard, .customImagesOnly] {
            let freshSuite = "shiori.test.v351.preserved.\(UUID().uuidString)"
            guard let fresh = UserDefaults(suiteName: freshSuite) else { continue }
            defer { fresh.removePersistentDomain(forName: freshSuite) }
            fresh.set(preserved.rawValue, forKey: "shiori.alert.junctionFallbackMode")
            XCTAssertEqual(ThemeManager.resolveMigratedJunctionFallbackMode(defaults: fresh), preserved)
            XCTAssertTrue(fresh.bool(forKey: "shiori.migration.v350DefaultFirstPerson3D"))
        }
    }

    /// v3.5.3: Verifies strict lane-count inference (`inferredLaneCount`), lane-conserving Y-fork layout
    /// (`resolveForkLaneLayout` for 3→2+1, 2→1+1, 4→1+3), smooth C¹ 90° corner filleting (`filletPolyline3D`),
    /// and 90° sharp-turn camera framing (`turnAngleDegreesAtFork` & `computeFirstPersonCameraPose`).
    func testV353Junction3DLaneConservationFilletAnd90DegFraming() {
        XCTAssertEqual(SHJunction3DMath.standardLaneWidthMeters, 3.55, accuracy: 0.001)

        // 0. Lane-divider rendering policy: draw internal dashed dividers ONLY when real OSM lane metadata exists
        XCTAssertFalse(SHJunction3DMath.shouldDrawLaneDividers(payloadLaneCount: 0))
        XCTAssertTrue(SHJunction3DMath.shouldDrawLaneDividers(payloadLaneCount: 1))
        XCTAssertTrue(SHJunction3DMath.shouldDrawLaneDividers(payloadLaneCount: 3))

        // 1. inferredLaneCount across ramp, freeway, expressway, arterial (incl. frc=4), local & slowLane/turnBay clamps
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 0, widthLevel: 2, isRamp: true), 1)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 0, widthLevel: 3, isRamp: true), 2)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 0, widthLevel: 4, isRamp: true), 2)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 0, widthLevel: 5, isRamp: true), 3)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 0, widthLevel: 2, isRamp: false), 3)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 0, widthLevel: 5, isRamp: false), 4)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 1, widthLevel: 2, isRamp: false), 2)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 1, widthLevel: 4, isRamp: false), 3)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 2, widthLevel: 1, isRamp: false), 1)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 2, widthLevel: 3, isRamp: false), 2)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 3, widthLevel: 4, isRamp: false), 3)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 4, widthLevel: 1, isRamp: false), 1)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 4, widthLevel: 3, isRamp: false), 2)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 4, widthLevel: 4, isRamp: false), 3)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 5, widthLevel: 2, isRamp: false), 1)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 5, widthLevel: 3, isRamp: false), 1)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 5, widthLevel: 4, isRamp: false), 2)
        // SlowLane (4) / LaneConnector (5) / TurnBay (7) capped at <= 2 lanes
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 0, widthLevel: 5, isRamp: false, roadForm: 4), 2)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 2, widthLevel: 5, isRamp: false, roadForm: 7), 2)

        // 2. resolveForkLaneLayout: strict lane-count conservation & flush edge alignment
        // Case A: 3 -> 2 + 1 (explicit mask 0b011 left 2 lanes, competing fork on right)
        let split3 = SHJunction3DMath.resolveForkLaneLayout(
            approachLaneCount: 3,
            recommendedLaneMask: 0b011,
            hasForwardCompetingFork: true,
            competingSide: 1.0,
            competingInferredLanes: 1,
            activePostForkIsRamp: false
        )
        XCTAssertTrue(split3.isSplit)
        XCTAssertEqual(split3.exitLanes, 2)
        XCTAssertEqual(split3.competingLanes, 1)
        XCTAssertEqual(split3.exitLanes + split3.competingLanes, 3)
        XCTAssertEqual(split3.approachWidth, 10.65, accuracy: 0.01)
        XCTAssertEqual(split3.exitWidth, 7.10, accuracy: 0.01)
        XCTAssertEqual(split3.competingWidth, 3.55, accuracy: 0.01)
        // Outer edges flush with approach [-5.325, +5.325], inner edges touch exactly at +1.775
        XCTAssertEqual(split3.exitCenterOffset - split3.exitWidth * 0.5, -split3.approachWidth * 0.5, accuracy: 0.001)
        XCTAssertEqual(split3.exitCenterOffset + split3.exitWidth * 0.5, split3.competingStartOffset - split3.competingWidth * 0.5, accuracy: 0.001)
        XCTAssertEqual(split3.competingStartOffset + split3.competingWidth * 0.5, split3.approachWidth * 0.5, accuracy: 0.001)

        // Case B: 2 -> 1 + 1 (missing turn:lanes mask == 0, e.g. Xianghe Rd -> Zhong'an Bridge)
        let split2 = SHJunction3DMath.resolveForkLaneLayout(
            approachLaneCount: 2,
            recommendedLaneMask: 0,
            hasForwardCompetingFork: true,
            competingSide: 1.0,
            competingInferredLanes: 2,
            activePostForkIsRamp: true
        )
        XCTAssertTrue(split2.isSplit)
        XCTAssertEqual(split2.exitLanes, 1)
        XCTAssertEqual(split2.competingLanes, 1)
        XCTAssertEqual(split2.exitLanes + split2.competingLanes, 2)
        // Strict 1-lane physical width == 3.55m (NEVER inflated to 6.2m!)
        XCTAssertEqual(split2.exitWidth, 3.55, accuracy: 0.01)
        XCTAssertEqual(split2.competingWidth, 3.55, accuracy: 0.01)
        XCTAssertEqual(split2.exitCenterOffset, -1.775, accuracy: 0.001)
        XCTAssertEqual(split2.competingStartOffset, 1.775, accuracy: 0.001)

        // Case C: 4 -> 1 + 3 (freeway right exit ramp, competing 3-lane mainline on left)
        let split4 = SHJunction3DMath.resolveForkLaneLayout(
            approachLaneCount: 4,
            recommendedLaneMask: 0,
            hasForwardCompetingFork: true,
            competingSide: -1.0,
            competingInferredLanes: 3,
            activePostForkIsRamp: true
        )
        XCTAssertTrue(split4.isSplit)
        XCTAssertEqual(split4.exitLanes, 1)
        XCTAssertEqual(split4.competingLanes, 3)
        XCTAssertEqual(split4.exitLanes + split4.competingLanes, 4)
        XCTAssertEqual(split4.approachWidth, 14.20, accuracy: 0.01)
        XCTAssertEqual(split4.exitWidth, 3.55, accuracy: 0.01)
        XCTAssertEqual(split4.competingWidth, 10.65, accuracy: 0.01)
        XCTAssertEqual(split4.exitCenterOffset + split4.exitWidth * 0.5, split4.approachWidth * 0.5, accuracy: 0.001)
        XCTAssertEqual(split4.competingStartOffset - split4.competingWidth * 0.5, -split4.approachWidth * 0.5, accuracy: 0.001)

        // Case D: No competing fork -> stays unsplit
        let noFork = SHJunction3DMath.resolveForkLaneLayout(
            approachLaneCount: 3,
            recommendedLaneMask: 0b001,
            hasForwardCompetingFork: false,
            competingSide: 1.0,
            competingInferredLanes: 1,
            activePostForkIsRamp: false
        )
        XCTAssertFalse(noFork.isSplit)
        XCTAssertEqual(noFork.exitLanes, 3)
        XCTAssertEqual(noFork.exitCenterOffset, 0.0, accuracy: 0.001)

        // Case E: 1-lane approach 1 -> 1+1 smooth flush edge expansion (outer edge == +appW/2, zero protruding shoulder)
        let oneLaneFork = SHJunction3DMath.resolveForkLaneLayout(
            approachLaneCount: 1,
            recommendedLaneMask: 0,
            hasForwardCompetingFork: true,
            competingSide: 1.0,
            competingInferredLanes: 1,
            activePostForkIsRamp: false
        )
        XCTAssertFalse(oneLaneFork.isSplit)
        XCTAssertEqual(oneLaneFork.exitLanes, 1)
        XCTAssertEqual(oneLaneFork.exitWidth, 3.55, accuracy: 0.01)
        XCTAssertEqual(oneLaneFork.competingStartOffset, 3.55 * 0.5 - 0.15, accuracy: 0.001)

        // 3. filletPolyline3D on a sharp 90° right turn (including a collinear OSM stub vertex before the corner)
        let rawTurnPts: [CGPoint] = [
            CGPoint(x: 0, y: -50),
            CGPoint(x: 0, y: -2),
            CGPoint(x: 0, y: 0),
            CGPoint(x: 50, y: 0)
        ]
        let rawTurnZ: [Float] = [0.0, 0.0, 0.0, 2.0]
        let minR: Float = 9.0
        let filleted = SHJunction3DMath.filletPolyline3D(
            points: rawTurnPts,
            zValues: rawTurnZ,
            minRadius: minR,
            maxAngleStepDeg: 9.0
        )
        XCTAssertEqual(filleted.points.count, filleted.zValues.count)
        XCTAssertGreaterThanOrEqual(filleted.points.count, 10)
        // Must smoothly round inside the quadrant around center (9, -9) without ever hitting sharp apex (0, 0)
        let apexDist = SHJunction3DMath.minDistanceToPolyline2D(.zero, polyline: filleted.points)
        XCTAssertGreaterThan(apexDist, 3.0) // R * (sqrt(2) - 1) ≈ 3.73m
        // Every consecutive segment turn angle must be gentle (<= 11°) and strictly forward (zero fold-back)
        for i in 1..<(filleted.points.count - 1) {
            let a = filleted.points[i - 1]
            let b = filleted.points[i]
            let c = filleted.points[i + 1]
            let v0x = Float(b.x - a.x), v0y = Float(b.y - a.y)
            let v1x = Float(c.x - b.x), v1y = Float(c.y - b.y)
            let l0 = hypot(v0x, v0y), l1 = hypot(v1x, v1y)
            XCTAssertGreaterThan(l0, 0.01)
            XCTAssertGreaterThan(l1, 0.01)
            let dot = min(1.0, max(-1.0, (v0x * v1x + v0y * v1y) / (l0 * l1)))
            let segAngleDeg = acos(dot) * 180.0 / .pi
            XCTAssertLessThanOrEqual(segAngleDeg, 10.5)
        }
        // Inner offset curve at halfWidth = 5.325m (< minR = 9.0m) must remain monotonically progressive (zero self-intersection)
        for i in 1..<(filleted.points.count - 1) {
            let p = filleted.points[i]
            if p.x > 0.01 && p.y < -0.01 {
                let distToCenter = Float(hypot(p.x - 9.0, p.y + 9.0))
                XCTAssertEqual(distToCenter, minR, accuracy: 0.05)
            }
        }

        // 3B. filletPolyline3D edge cases: non-finite filtering, 2-point short polyline, and consecutive close S-bends
        let dirtyPts: [CGPoint] = [
            CGPoint(x: 0, y: -40),
            CGPoint(x: CGFloat.nan, y: -10),
            CGPoint(x: 0, y: 0),
            CGPoint(x: CGFloat.infinity, y: 5),
            CGPoint(x: 40, y: 0)
        ]
        let dirtyZ: [Float] = [0.0, Float.nan, 0.0, Float.infinity, 1.0]
        let cleaned = SHJunction3DMath.filletPolyline3D(points: dirtyPts, zValues: dirtyZ, minRadius: 8.0, maxAngleStepDeg: 9.0)
        XCTAssertEqual(cleaned.points.count, cleaned.zValues.count)
        XCTAssertGreaterThanOrEqual(cleaned.points.count, 10)
        for pt in cleaned.points {
            XCTAssertTrue(pt.x.isFinite && pt.y.isFinite)
        }
        for z in cleaned.zValues {
            XCTAssertTrue(z.isFinite)
        }

        let shortTwoPts = [CGPoint(x: 0, y: -10), CGPoint(x: 0, y: 10)]
        let shortOut = SHJunction3DMath.filletPolyline3D(points: shortTwoPts, zValues: [0.0, 2.0], minRadius: 8.0)
        XCTAssertEqual(shortOut.points, shortTwoPts)
        XCTAssertEqual(shortOut.zValues, [0.0, 2.0])

        // Double consecutive close 90° bends (12m shared middle segment < 2 * 9m -> safely clamped to 0.45 * 12m = 5.4m each)
        let chicanePts: [CGPoint] = [
            CGPoint(x: 0, y: -30),
            CGPoint(x: 0, y: 0),
            CGPoint(x: 12, y: 0),
            CGPoint(x: 12, y: 30)
        ]
        let chicaneOut = SHJunction3DMath.filletPolyline3D(
            points: chicanePts,
            zValues: [0.0, 0.0, 0.0, 0.0],
            minRadius: 9.0,
            maxAngleStepDeg: 9.0
        )
        XCTAssertEqual(chicaneOut.points.count, chicaneOut.zValues.count)
        XCTAssertGreaterThanOrEqual(chicaneOut.points.count, 18)
        // Must remain strictly monotonic in +X and +Y along the S-chicane (zero overlap / fold-back!)
        for i in 1..<chicaneOut.points.count {
            XCTAssertGreaterThanOrEqual(chicaneOut.points[i].x, chicaneOut.points[i - 1].x - 1e-4)
            XCTAssertGreaterThanOrEqual(chicaneOut.points[i].y, chicaneOut.points[i - 1].y - 1e-4)
        }

        // 4. turnAngleDegreesAtFork & 90° sharp-turn camera framing
        let lTurnPts: [CGPoint] = [
            CGPoint(x: 0, y: -60),
            CGPoint(x: 0, y: 0),
            CGPoint(x: 60, y: 0)
        ]
        let lTurnZ: [Float] = [0.0, 0.0, 0.0]
        let lTurnCum = SHJunction3DMath.cumulativeArcLengths(lTurnPts)
        let angleDeg = SHJunction3DMath.turnAngleDegreesAtFork(points: lTurnPts, cumulativeLengths: lTurnCum, sFork: 60.0)
        XCTAssertEqual(angleDeg, 90.0, accuracy: 0.1)

        let sharpPose = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: lTurnPts,
            activeRouteZ: lTurnZ,
            forkPoints: [CGPoint(x: 0, y: 0)],
            userLocalPoint: nil,
            overheadCandidates: []
        )
        // v3.5.12 dynamic pitch-yaw: 90° turn raises eyeZ = 9.0 + 7.5 * 1.0 = 16.5m,
        // lookAt = 0.52 * (0, 0) + 0.48 * (18, 0) = (8.64, 0.0), lookAtZ = forkZ + 0.5 = 0.5
        XCTAssertEqual(sharpPose.eyeX, 0.0, accuracy: 0.05)
        XCTAssertEqual(sharpPose.eyeY, -30.0, accuracy: 0.1)
        XCTAssertEqual(sharpPose.eyeZ, 16.5, accuracy: 0.05)
        XCTAssertEqual(sharpPose.lookAtX, 8.64, accuracy: 0.1)
        XCTAssertEqual(sharpPose.lookAtY, 0.0, accuracy: 0.1)
        XCTAssertEqual(sharpPose.lookAtZ, 0.5, accuracy: 0.05)
    }

    /// v3.5.4: Verifies real-SNET lane-count calibration (Zhonghe/Wugu 2-lane ramps & Muzha frc=4 arterial),
    /// dynamic subterranean ground-plane elevation (`groundPlaneElevation`), and 3-pass vertical profile smoothing
    /// (`smoothVerticalProfile`) with endpoint preservation and non-finite guards.
    func testV354RealSnetGroundPlaneAndVerticalProfileSmoothing() {
        // 1. Real Taiwan .snet lane inference calibration
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 0, widthLevel: 3, isRamp: true), 2)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 0, widthLevel: 5, isRamp: true), 3)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 4, widthLevel: 3, isRamp: false), 2)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 4, widthLevel: 1, isRamp: false), 1)
        XCTAssertEqual(SHJunction3DMath.inferredLaneCount(frc: 4, widthLevel: 4, isRamp: false), 3)

        // 2. Dynamic ground plane elevation (underpass -5.0m -> -7.0m; surface/elevated -> -0.25m)
        XCTAssertEqual(
            SHJunction3DMath.groundPlaneElevation(
                activeRouteZ: [0.0, -2.5, -5.0, -5.0],
                segmentZLists: [[0.0, 0.0], [6.5, 6.5]]
            ),
            -7.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            SHJunction3DMath.groundPlaneElevation(
                activeRouteZ: [0.0, 0.0, 0.0],
                segmentZLists: [[0.0, -5.0], [0.0, 0.0]]
            ),
            -7.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            SHJunction3DMath.groundPlaneElevation(
                activeRouteZ: [0.0, 0.0, 0.0],
                segmentZLists: [[0.0, 0.0], [6.5, 6.5]]
            ),
            -0.25,
            accuracy: 0.001
        )
        XCTAssertEqual(
            SHJunction3DMath.groundPlaneElevation(
                activeRouteZ: [Float.nan, 3.0],
                segmentZLists: [[Float.infinity, -Float.infinity, 0.0]]
            ),
            -0.25,
            accuracy: 0.001
        )

        // 3. smoothVerticalProfile: 1-pass exact check, 3-pass kink softening, linear invariance, non-finite safety
        let singlePass = SHJunction3DMath.smoothVerticalProfile([0.0, 0.0, -4.0, -4.0], passes: 1)
        XCTAssertEqual(singlePass.count, 4)
        XCTAssertEqual(singlePass[0], 0.0, accuracy: 0.001)
        XCTAssertEqual(singlePass[1], -1.0, accuracy: 0.001)
        XCTAssertEqual(singlePass[2], -3.0, accuracy: 0.001)
        XCTAssertEqual(singlePass[3], -4.0, accuracy: 0.001)

        let rawUnderpassZ: [Float] = [0.0, 0.0, 0.0, -5.0, -5.0, -5.0]
        let smoothedZ = SHJunction3DMath.smoothVerticalProfile(rawUnderpassZ)
        XCTAssertEqual(smoothedZ.count, rawUnderpassZ.count)
        XCTAssertEqual(smoothedZ.first ?? 99.0, 0.0, accuracy: 0.001)
        XCTAssertEqual(smoothedZ.last ?? 99.0, -5.0, accuracy: 0.001)
        var maxStepDelta: Float = 0.0
        for i in 1..<smoothedZ.count {
            XCTAssertLessThanOrEqual(smoothedZ[i], smoothedZ[i - 1] + 1e-4)
            maxStepDelta = max(maxStepDelta, Swift.abs(smoothedZ[i] - smoothedZ[i - 1]))
        }
        XCTAssertLessThan(maxStepDelta, 2.6)

        let linearZ: [Float] = [0.0, 1.0, 2.0, 3.0, 4.0]
        let smoothedLinear = SHJunction3DMath.smoothVerticalProfile(linearZ)
        for i in 0..<linearZ.count {
            XCTAssertEqual(smoothedLinear[i], linearZ[i], accuracy: 0.001)
        }

        let dirtyZ: [Float] = [0.0, Float.nan, -4.0, Float.infinity, -4.0]
        let safeSmoothed = SHJunction3DMath.smoothVerticalProfile(dirtyZ)
        XCTAssertEqual(safeSmoothed.count, dirtyZ.count)
        for z in safeSmoothed {
            XCTAssertTrue(z.isFinite)
        }
        XCTAssertEqual(safeSmoothed.first ?? 99.0, 0.0, accuracy: 0.001)
        XCTAssertEqual(safeSmoothed.last ?? 99.0, -4.0, accuracy: 0.001)

        XCTAssertEqual(SHJunction3DMath.smoothVerticalProfile([]), [])
        XCTAssertEqual(SHJunction3DMath.smoothVerticalProfile([0.0, -5.0]), [0.0, -5.0])
    }

    /// v3.5.5: Verifies resizable junction card height clamping (Portrait / Landscape / ShortViewport),
    /// default & persisted `@AppStorage` resolution (`0` -> default), preset expand/collapse toggle,
    /// and bounded 24-entry LRU process-wide 3D texture cache logic.
    func testV355JunctionCardResizableSizingAndTextureCacheCap() {
        // 1. AppStorage keys contract
        XCTAssertEqual(SHJunctionCardSizing.appStorageKeyPortrait, "shiori.junctionCardHeightPortrait")
        XCTAssertEqual(SHJunctionCardSizing.appStorageKeyLandscape, "shiori.junctionCardHeightLandscape")

        // 2. Portrait standard viewport: bounds [120, 380], default 184
        XCTAssertEqual(SHJunctionCardSizing.heightBounds(isLandscape: false, isShortViewport: false), 120.0...380.0)
        XCTAssertEqual(SHJunctionCardSizing.defaultHeight(isLandscape: false, isShortViewport: false), 184.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(60.0, isLandscape: false, isShortViewport: false), 120.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(260.0, isLandscape: false, isShortViewport: false), 260.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(520.0, isLandscape: false, isShortViewport: false), 380.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(.nan, isLandscape: false, isShortViewport: false), 184.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(.infinity, isLandscape: false, isShortViewport: false), 184.0, accuracy: 0.001)

        // 3. Portrait short viewport: bounds [120, 280], default 148
        XCTAssertEqual(SHJunctionCardSizing.heightBounds(isLandscape: false, isShortViewport: true), 120.0...280.0)
        XCTAssertEqual(SHJunctionCardSizing.defaultHeight(isLandscape: false, isShortViewport: true), 148.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(90.0, isLandscape: false, isShortViewport: true), 120.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(340.0, isLandscape: false, isShortViewport: true), 280.0, accuracy: 0.001)

        // 4. Landscape standard viewport: bounds [88, 220], default 126
        XCTAssertEqual(SHJunctionCardSizing.heightBounds(isLandscape: true, isShortViewport: false), 88.0...220.0)
        XCTAssertEqual(SHJunctionCardSizing.defaultHeight(isLandscape: true, isShortViewport: false), 126.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(50.0, isLandscape: true, isShortViewport: false), 88.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(175.0, isLandscape: true, isShortViewport: false), 175.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(290.0, isLandscape: true, isShortViewport: false), 220.0, accuracy: 0.001)

        // 5. Landscape short viewport: bounds [88, 160], default 98
        XCTAssertEqual(SHJunctionCardSizing.heightBounds(isLandscape: true, isShortViewport: true), 88.0...160.0)
        XCTAssertEqual(SHJunctionCardSizing.defaultHeight(isLandscape: true, isShortViewport: true), 98.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(40.0, isLandscape: true, isShortViewport: true), 88.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.clampedHeight(210.0, isLandscape: true, isShortViewport: true), 160.0, accuracy: 0.001)

        // 6. Persisted @AppStorage resolution: 0 / negative / non-finite -> default; out-of-range -> clamped
        XCTAssertEqual(SHJunctionCardSizing.resolvedStoredHeight(storedValue: 0, isLandscape: false, isShortViewport: false), 184.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.resolvedStoredHeight(storedValue: -10, isLandscape: false, isShortViewport: true), 148.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.resolvedStoredHeight(storedValue: .nan, isLandscape: true, isShortViewport: false), 126.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.resolvedStoredHeight(storedValue: 0, isLandscape: true, isShortViewport: true), 98.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.resolvedStoredHeight(storedValue: 265, isLandscape: false, isShortViewport: false), 265.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.resolvedStoredHeight(storedValue: 360, isLandscape: false, isShortViewport: true), 280.0, accuracy: 0.001)
        XCTAssertEqual(SHJunctionCardSizing.resolvedStoredHeight(storedValue: 205, isLandscape: true, isShortViewport: true), 160.0, accuracy: 0.001)

        // 7. Quick preset expand/collapse toggle symmetry (double-tap & top-left button)
        let defPortrait = SHJunctionCardSizing.defaultHeight(isLandscape: false, isShortViewport: false)
        let expPortrait = SHJunctionCardSizing.expandedHeight(isLandscape: false, isShortViewport: false)
        XCTAssertFalse(SHJunctionCardSizing.isCurrentlyExpanded(height: defPortrait, isLandscape: false, isShortViewport: false))
        XCTAssertTrue(SHJunctionCardSizing.isCurrentlyExpanded(height: expPortrait, isLandscape: false, isShortViewport: false))
        XCTAssertEqual(
            SHJunctionCardSizing.toggledPresetHeight(currentHeight: defPortrait, isLandscape: false, isShortViewport: false),
            expPortrait,
            accuracy: 0.001
        )
        XCTAssertEqual(
            SHJunctionCardSizing.toggledPresetHeight(currentHeight: expPortrait, isLandscape: false, isShortViewport: false),
            defPortrait,
            accuracy: 0.001
        )
        XCTAssertTrue(SHJunctionCardSizing.heightBounds(isLandscape: true, isShortViewport: true).contains(
            SHJunctionCardSizing.expandedHeight(isLandscape: true, isShortViewport: true)
        ))

        // 8. Pure LRU texture cache store: default cap == 24, eviction order, touch promotion & clear
        XCTAssertEqual(SHJunction3DTextureCacheStore<Int>.defaultMaxEntries, 24)
        var store = SHJunction3DTextureCacheStore<Int>()
        XCTAssertEqual(store.maxEntries, 24)
        XCTAssertTrue(store.isEmpty)

        for idx in 0..<30 {
            store.setValue(idx, forKey: "k\(idx)")
        }
        XCTAssertEqual(store.count, 24)
        for evictedIdx in 0..<6 {
            XCTAssertNil(store.value(forKey: "k\(evictedIdx)"))
        }
        // Reading k6 promotes it to MRU, so inserting k30 must evict k7 instead of k6!
        XCTAssertEqual(store.value(forKey: "k6"), 6)
        store.setValue(30, forKey: "k30")
        XCTAssertEqual(store.count, 24)
        XCTAssertEqual(store.value(forKey: "k6"), 6)
        XCTAssertNil(store.value(forKey: "k7"))
        XCTAssertEqual(store.value(forKey: "k30"), 30)

        // Overwriting an existing key preserves count and updates stored value
        store.setValue(999, forKey: "k30")
        XCTAssertEqual(store.count, 24)
        XCTAssertEqual(store.value(forKey: "k30"), 999)

        store.removeAll()
        XCTAssertEqual(store.count, 0)
        XCTAssertTrue(store.isEmpty)

        // Non-positive maxEntries safely clamps to 1
        var tiny = SHJunction3DTextureCacheStore<String>(maxEntries: 0)
        XCTAssertEqual(tiny.maxEntries, 1)
        tiny.setValue("a", forKey: "1")
        tiny.setValue("b", forKey: "2")
        XCTAssertEqual(tiny.count, 1)
        XCTAssertNil(tiny.value(forKey: "1"))
        XCTAssertEqual(tiny.value(forKey: "2"), "b")

        #if canImport(UIKit) && canImport(SceneKit)
        // 9. SHJunction3DTextureCache integration: cap 24, hit deduplication, dark/light sky & clearAll
        let cache = SHJunction3DTextureCache(maxAsphaltEntries: 24, observeMemoryWarnings: false)
        XCTAssertEqual(cache.maxAsphaltEntries, 24)
        var buildCalls = 0
        let sampleImg = UIImage()
        _ = cache.asphaltImage(forKey: "lane-3-dark") {
            buildCalls += 1
            return sampleImg
        }
        _ = cache.asphaltImage(forKey: "lane-3-dark") {
            buildCalls += 1
            return sampleImg
        }
        XCTAssertEqual(buildCalls, 1)
        XCTAssertEqual(cache.asphaltCount, 1)

        for idx in 0..<30 {
            cache.storeAsphaltImage(sampleImg, forKey: "tex-\(idx)")
        }
        XCTAssertEqual(cache.asphaltCount, 24)
        XCTAssertNil(cache.asphaltImage(forKey: "lane-3-dark"))
        XCTAssertNotNil(cache.asphaltImage(forKey: "tex-29"))

        _ = cache.skyImage(isDark: true) { sampleImg }
        _ = cache.skyImage(isDark: false) { sampleImg }
        XCTAssertEqual(cache.skyCount, 2)

        _ = cache.contextRoadImage(isDark: true) { sampleImg }
        _ = cache.contextRoadImage(isDark: false) { sampleImg }
        XCTAssertEqual(cache.contextRoadCount, 2)

        cache.clearAll()
        XCTAssertEqual(cache.asphaltCount, 0)
        XCTAssertEqual(cache.skyCount, 0)
        XCTAssertEqual(cache.contextRoadCount, 0)
        #endif

        // 10. E06 Pinglin Interchange overhead sightline-corridor anti-clipping:
        //     Cross-viaduct at y = -14m (16m ahead of camXY at y = -30m, well outside old 8m radius) with z = 6.5m
        //     MUST clamp camera eyeZ <= 5.0m (6.5 - 1.5) and flag wasOverheadClamped == true!
        let flatApproachPts: [CGPoint] = [
            CGPoint(x: 0, y: -60),
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0, y: 60)
        ]
        let flatApproachZ: [Float] = [0.0, 0.0, 0.0]
        let midCorridorViaduct = SHJunction3DSegmentElevationProfile(
            points: [CGPoint(x: -25, y: -14), CGPoint(x: 25, y: -14)],
            zValues: [6.5, 6.5],
            isElevated: true,
            isOnActiveRoute: false
        )
        let pinglinPose = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: flatApproachPts,
            activeRouteZ: flatApproachZ,
            forkPoints: [CGPoint(x: 0, y: 0)],
            userLocalPoint: nil,
            overheadCandidates: [midCorridorViaduct]
        )
        XCTAssertTrue(pinglinPose.wasOverheadClamped)
        XCTAssertLessThanOrEqual(pinglinPose.eyeZ, 5.0 + 0.01)
        XCTAssertEqual(pinglinPose.eyeZ, 5.0, accuracy: 0.05)

        // 11. Current-junction connected road white-border filter (`isSegmentConnectedToJunction`):
        //     - Same-level cross-street passing within <= 20m of fork -> connected (true)
        //     - Same-level competing fork branch -> connected (true)
        //     - Distant unrelated background road (> 20m, not competing) -> NOT connected (false)
        //     - Grade-separated overpass directly above fork (|z - forkZ| > 2.2m) -> NOT connected (false)
        let forkOrigin = CGPoint(x: 0, y: 0)
        XCTAssertTrue(
            SHJunction3DMath.isSegmentConnectedToJunction(
                segmentPoints: [CGPoint(x: -30, y: 12), CGPoint(x: 30, y: 12)],
                segmentZ: [0.0, 0.0],
                isCompetingFork: false,
                forkAnchor: forkOrigin,
                forkZ: 0.0
            )
        )
        XCTAssertTrue(
            SHJunction3DMath.isSegmentConnectedToJunction(
                segmentPoints: [CGPoint(x: 15, y: 22), CGPoint(x: 25, y: 55)],
                segmentZ: [0.5, 1.0],
                isCompetingFork: true,
                forkAnchor: forkOrigin,
                forkZ: 0.0
            )
        )
        // v3.5.12 widened same-level connected cross-street radius to 38m (35m -> true, 45m -> false)
        XCTAssertTrue(
            SHJunction3DMath.isSegmentConnectedToJunction(
                segmentPoints: [CGPoint(x: -30, y: 35), CGPoint(x: 30, y: 35)],
                segmentZ: [0.0, 0.0],
                isCompetingFork: false,
                forkAnchor: forkOrigin,
                forkZ: 0.0
            )
        )
        XCTAssertFalse(
            SHJunction3DMath.isSegmentConnectedToJunction(
                segmentPoints: [CGPoint(x: -30, y: 45), CGPoint(x: 30, y: 45)],
                segmentZ: [0.0, 0.0],
                isCompetingFork: false,
                forkAnchor: forkOrigin,
                forkZ: 0.0
            )
        )
        XCTAssertFalse(
            SHJunction3DMath.isSegmentConnectedToJunction(
                segmentPoints: [CGPoint(x: -30, y: 0), CGPoint(x: 30, y: 0)],
                segmentZ: [6.5, 6.5],
                isCompetingFork: false,
                forkAnchor: forkOrigin,
                forkZ: 0.0
            )
        )
        XCTAssertFalse(
            SHJunction3DMath.isSegmentConnectedToJunction(
                segmentPoints: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 40)],
                segmentZ: [6.5, 6.5],
                isCompetingFork: true,
                forkAnchor: forkOrigin,
                forkZ: 0.0
            )
        )
    }

    /// v3.5.6: Verifies 3D-to-2D perspective projection (`projectLocalPointToScreen`),
    /// non-occluding road-side label placement (`computeProjectedRoadLabels`),
    /// narrow guidance ribbon sizing (`narrowGuidanceRibbonWidth`), and non-contiguous lane mask center safety
    /// (`guidanceCenterOffset`).
    func testV356ProjectedRoadLabelsAndNarrowGuidanceRibbon() {
        let viewSize = CGSize(width: 360.0, height: 184.0)

        // 1. projectLocalPointToScreen: straight-ahead center, left/right/up parity, depth bounds & NaN/Inf safety
        let straightPts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 70)]
        let straightPose = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: straightPts,
            activeRouteZ: [0.0, 0.0, 0.0],
            forkPoints: [CGPoint(x: 0, y: 0)],
            userLocalPoint: nil,
            overheadCandidates: []
        )
        let centerProj = SHJunction3DMath.projectLocalPointToScreen(
            x: straightPose.lookAtX,
            y: straightPose.lookAtY,
            z: straightPose.lookAtZ,
            pose: straightPose,
            viewSize: viewSize
        )
        XCTAssertNotNil(centerProj)
        XCTAssertEqual(centerProj?.point.x ?? -1, viewSize.width * 0.5, accuracy: 0.25)
        XCTAssertEqual(centerProj?.point.y ?? -1, viewSize.height * 0.5, accuracy: 0.25)

        let rightProj = SHJunction3DMath.projectLocalPointToScreen(
            x: 8.0, y: 20.0, z: 0.0, pose: straightPose, viewSize: viewSize
        )
        let leftProj = SHJunction3DMath.projectLocalPointToScreen(
            x: -8.0, y: 20.0, z: 0.0, pose: straightPose, viewSize: viewSize
        )
        let higherProj = SHJunction3DMath.projectLocalPointToScreen(
            x: 0.0, y: 20.0, z: 4.0, pose: straightPose, viewSize: viewSize
        )
        let lowerProj = SHJunction3DMath.projectLocalPointToScreen(
            x: 0.0, y: 20.0, z: 0.0, pose: straightPose, viewSize: viewSize
        )
        XCTAssertNotNil(rightProj)
        XCTAssertNotNil(leftProj)
        XCTAssertNotNil(higherProj)
        XCTAssertNotNil(lowerProj)
        XCTAssertGreaterThan(rightProj!.point.x, viewSize.width * 0.5)
        XCTAssertLessThan(leftProj!.point.x, viewSize.width * 0.5)
        XCTAssertLessThan(higherProj!.point.y, lowerProj!.point.y)

        // Behind camera (depth < 8.0m) & far fog (depth > 125.0m) -> nil
        XCTAssertNil(SHJunction3DMath.projectLocalPointToScreen(x: 0, y: -40, z: 0, pose: straightPose, viewSize: viewSize))
        XCTAssertNil(SHJunction3DMath.projectLocalPointToScreen(x: 0, y: -26, z: 8, pose: straightPose, viewSize: viewSize))
        XCTAssertNil(SHJunction3DMath.projectLocalPointToScreen(x: 0, y: 120, z: 0, pose: straightPose, viewSize: viewSize))

        // Non-finite inputs, degenerate size & vertical-down camera -> nil
        XCTAssertNil(SHJunction3DMath.projectLocalPointToScreen(x: .nan, y: 20, z: 0, pose: straightPose, viewSize: viewSize))
        XCTAssertNil(SHJunction3DMath.projectLocalPointToScreen(x: 0, y: .infinity, z: 0, pose: straightPose, viewSize: viewSize))
        XCTAssertNil(SHJunction3DMath.projectLocalPointToScreen(x: 0, y: 20, z: 0, pose: straightPose, viewSize: .zero))
        XCTAssertNil(SHJunction3DMath.projectLocalPointToScreen(x: 0, y: 20, z: 0, pose: straightPose, viewSize: CGSize(width: CGFloat.nan, height: 184)))
        let verticalPose = SHJunction3DCameraPose(
            eyeX: 0, eyeY: 0, eyeZ: 20,
            lookAtX: 0, lookAtY: 0, lookAtZ: 0,
            sceneEyeX: 0, sceneEyeY: 20, sceneEyeZ: 0,
            sceneLookAtX: 0, sceneLookAtY: 0, sceneLookAtZ: 0,
            userProgressMeters: 0, userX: 0, userY: 0, userZ: 0, userHeadingRad: 0,
            wasOverheadClamped: false
        )
        XCTAssertNil(SHJunction3DMath.projectLocalPointToScreen(x: 0, y: 0, z: 0, pose: verticalPose, viewSize: viewSize))

        // Helper verifying all 4 HUD exclusion zones + 8pt safe perimeter + inter-label gaps
        func assertLabelsRespectHudAndMargins(
            _ labels: [SHJunction3DRoadLabel],
            size: CGSize,
            isLandscape: Bool,
            hasBottomLeftBadge: Bool,
            laneCount: UInt8
        ) {
            let safeBounds = CGRect(x: 8.0, y: 8.0, width: size.width - 16.0, height: size.height - 16.0)
            var hudZones: [CGRect] = [
                CGRect(x: 0, y: 0, width: min(size.width * 0.58, 178.0), height: isLandscape ? 36.0 : 42.0).insetBy(dx: -4, dy: -4),
                CGRect(x: size.width - 48.0, y: 0, width: 48.0, height: 48.0).insetBy(dx: -4, dy: -4),
                CGRect(x: size.width * 0.5 - 66.0, y: size.height - 32.0, width: 132.0, height: 32.0).insetBy(dx: -4, dy: -4)
            ]
            if hasBottomLeftBadge {
                let blH: CGFloat = isLandscape ? 48.0 : 58.0
                let blW: CGFloat = min(size.width * 0.65, CGFloat(max(4, Int(laneCount))) * 24.0 + 36.0)
                hudZones.append(CGRect(x: 0, y: size.height - blH, width: blW, height: blH).insetBy(dx: -4, dy: -4))
            }
            var rects: [CGRect] = []
            for label in labels {
                XCTAssertTrue(label.position.x.isFinite && label.position.y.isFinite)
                let rect = CGRect(
                    x: label.position.x - label.estimatedSize.width * 0.5,
                    y: label.position.y - label.estimatedSize.height * 0.5,
                    width: label.estimatedSize.width,
                    height: label.estimatedSize.height
                )
                XCTAssertTrue(safeBounds.contains(rect), "Label '\(label.text)' rect \(rect) violated 8pt safe bounds \(safeBounds)")
                for zone in hudZones {
                    XCTAssertFalse(zone.intersects(rect), "Label '\(label.text)' rect \(rect) intersected HUD exclusion zone \(zone)")
                }
                for prev in rects {
                    XCTAssertFalse(prev.insetBy(dx: -6.0, dy: -4.0).intersects(rect), "Labels overlapped without 6x4pt spacing")
                }
                rects.append(rect)
            }
        }

        // 2. Y-fork: primary left exit + competing right fork -> labels placed on opposite outer sides, off asphalt
        let yForkActivePts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: -18, y: 60)]
        let yForkActiveSeg = SHJunctionLocalSegment(
            id: 1, frc: 1, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "市民大道高架", points: [CGPoint(x: 0, y: 0), CGPoint(x: -18, y: 60)], localZ: [0, 0]
        )
        let yForkCompSeg = SHJunctionLocalSegment(
            id: 2, frc: 1, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: true, isOtherVerticalLayer: false,
            roadName: "建國高架道路", points: [CGPoint(x: 0, y: 0), CGPoint(x: 18, y: 60)], localZ: [0, 0]
        )
        let otherLayerOverpass = SHJunctionLocalSegment(
            id: 3, frc: 0, widthDecimeters: 4, isElevated: true, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: true,
            roadName: "上層不該出現", points: [CGPoint(x: -35, y: 10), CGPoint(x: 35, y: 10)], localZ: [6.5, 6.5]
        )
        let highDeltaUnflaggedOverpass = SHJunctionLocalSegment(
            id: 4, frc: 1, widthDecimeters: 3, isElevated: true, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "高差超標橋樑", points: [CGPoint(x: -35, y: 6), CGPoint(x: 35, y: 6)], localZ: [5.0, 5.0]
        )
        let minorAlleySeg = SHJunctionLocalSegment(
            id: 5, frc: 6, widthDecimeters: 1, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "無關細巷弄", points: [CGPoint(x: -30, y: 8), CGPoint(x: 30, y: 8)], localZ: [0, 0]
        )
        let yForkGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [yForkActiveSeg, yForkCompSeg, otherLayerOverpass, highDeltaUnflaggedOverpass, minorAlleySeg],
            activeRoutePoints: yForkActivePts,
            forkPoints: [CGPoint(x: 0, y: 0)],
            activeRouteZ: [0, 0, 0]
        )
        let yForkPayload = SHJunctionFallbackPayload(
            junctionKey: "y-fork-test",
            maneuver: .slightLeft,
            roadName: "市民大道高架",
            signpostText: nil,
            signpostBoardStyle: 0,
            laneCount: 3,
            recommendedLaneMask: 0b001,
            laneArrowMasks: [0x02, 0x02, 0x02],
            geometry: yForkGeom
        )
        let yLabels = SHJunction3DMath.computeProjectedRoadLabels(
            payload: yForkPayload,
            geometry: yForkGeom,
            viewSize: viewSize,
            isLandscape: false,
            hasBottomLeftBadge: true,
            laneCount: 3
        )
        XCTAssertEqual(yLabels.count, 2)
        let primaryLabel = yLabels.first { $0.isPrimaryRoute }
        let competingLabel = yLabels.first { !$0.isPrimaryRoute }
        XCTAssertEqual(primaryLabel?.text, "市民大道高架")
        XCTAssertEqual(competingLabel?.text, "建國高架道路")
        // Left exit label lies strictly left of center; right competing label lies strictly right of center
        XCTAssertLessThan(primaryLabel!.position.x, viewSize.width * 0.5)
        XCTAssertGreaterThan(competingLabel!.position.x, viewSize.width * 0.5)
        // Other vertical layer, >3.5m elevation delta, and frc==6 alley MUST be excluded
        XCTAssertFalse(yLabels.contains { $0.text.contains("上層") || $0.text.contains("高差") || $0.text.contains("細巷") })
        assertLabelsRespectHudAndMargins(yLabels, size: viewSize, isLandscape: false, hasBottomLeftBadge: true, laneCount: 3)

        // 3. 90-degree right turn: primary label placed on outer convex (+Y / upper) side, never inner corner
        let turnPts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0)]
        let turnActiveSeg = SHJunctionLocalSegment(
            id: 10, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "忠孝東路四段", points: [CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0)], localZ: [0, 0]
        )
        let turnGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [turnActiveSeg],
            activeRoutePoints: turnPts,
            forkPoints: [CGPoint(x: 0, y: 0)],
            activeRouteZ: [0, 0, 0]
        )
        let turnPayload = SHJunctionFallbackPayload(
            junctionKey: "turn-90-test",
            maneuver: .turnRight,
            roadName: "忠孝東路四段",
            signpostText: nil,
            signpostBoardStyle: 0,
            laneCount: 2,
            recommendedLaneMask: 0b10,
            laneArrowMasks: [0x02, 0x08],
            geometry: turnGeom
        )
        let turnLabels = SHJunction3DMath.computeProjectedRoadLabels(
            payload: turnPayload,
            geometry: turnGeom,
            viewSize: viewSize,
            isLandscape: false,
            hasBottomLeftBadge: true,
            laneCount: 2
        )
        XCTAssertEqual(turnLabels.count, 1)
        let turnPose = SHJunction3DMath.computeFirstPersonCameraPose(geometry: turnGeom, userLocalPoint: nil)
        let exitRoadProj = SHJunction3DMath.projectLocalPointToScreen(x: 14, y: 0, z: 0.12, pose: turnPose, viewSize: viewSize)!
        // Outer convex (+Y) side projects higher on screen (smaller Y) than the exit centerline
        XCTAssertLessThan(turnLabels[0].position.y, exitRoadProj.point.y)
        assertLabelsRespectHudAndMargins(turnLabels, size: viewSize, isLandscape: false, hasBottomLeftBadge: true, laneCount: 2)

        // 4. Deduplication (whitespace-normalized), CJK (>8) & ASCII (>14) truncation, invalid-name filtering
        let dupCompSeg = SHJunctionLocalSegment(
            id: 21, frc: 1, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: true, isOtherVerticalLayer: false,
            roadName: "　市民大道高架 ", points: [CGPoint(x: 0, y: 0), CGPoint(x: 18, y: 60)], localZ: [0, 0]
        )
        let dupGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [yForkActiveSeg, dupCompSeg],
            activeRoutePoints: yForkActivePts, forkPoints: [CGPoint(x: 0, y: 0)], activeRouteZ: [0, 0, 0]
        )
        let dupLabels = SHJunction3DMath.computeProjectedRoadLabels(
            payload: yForkPayload, geometry: dupGeom, viewSize: viewSize,
            isLandscape: false, hasBottomLeftBadge: true, laneCount: 3
        )
        XCTAssertEqual(dupLabels.count, 1)
        XCTAssertTrue(dupLabels[0].isPrimaryRoute)

        let longCJKSeg = SHJunctionLocalSegment(
            id: 22, frc: 1, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "新生北路高架道路南向匝道", points: [CGPoint(x: 0, y: 0), CGPoint(x: -18, y: 60)], localZ: [0, 0]
        )
        let longASCIISeg = SHJunctionLocalSegment(
            id: 23, frc: 1, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: true, isOtherVerticalLayer: false,
            roadName: "Interstate Highway 280 North", points: [CGPoint(x: 0, y: 0), CGPoint(x: 18, y: 60)], localZ: [0, 0]
        )
        let truncGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [longCJKSeg, longASCIISeg],
            activeRoutePoints: yForkActivePts, forkPoints: [CGPoint(x: 0, y: 0)], activeRouteZ: [0, 0, 0]
        )
        let truncLabels = SHJunction3DMath.computeProjectedRoadLabels(
            payload: yForkPayload, geometry: truncGeom, viewSize: viewSize,
            isLandscape: false, hasBottomLeftBadge: true, laneCount: 3
        )
        XCTAssertEqual(truncLabels.count, 2)
        XCTAssertEqual(truncLabels.first(where: \.isPrimaryRoute)?.text, "新生北路高架道…")
        XCTAssertEqual(truncLabels.first(where: { !$0.isPrimaryRoute })?.text, "Interstate Hi…")

        // Filtered invalid names ("目的地", pure digits, 1-char, empty)
        for badName in ["", " ", "A", "12345", "目的地"] {
            let badSeg = SHJunctionLocalSegment(
                id: 30, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
                isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
                roadName: badName, points: [CGPoint(x: 0, y: 0), CGPoint(x: -18, y: 60)], localZ: [0, 0]
            )
            let badGeom = SHJunctionLocalGeometry(
                radiusMeters: 90, approachHeadingDegrees: 0,
                segments: [badSeg], activeRoutePoints: yForkActivePts, forkPoints: [CGPoint(x: 0, y: 0)], activeRouteZ: [0, 0, 0]
            )
            let badPayload = SHJunctionFallbackPayload(
                junctionKey: "bad-\(badName)", maneuver: .straight, roadName: badName,
                signpostText: nil, signpostBoardStyle: 0, laneCount: 2, recommendedLaneMask: 0b01,
                laneArrowMasks: [], geometry: badGeom
            )
            let res = SHJunction3DMath.computeProjectedRoadLabels(
                payload: badPayload, geometry: badGeom, viewSize: viewSize,
                isLandscape: false, hasBottomLeftBadge: false, laneCount: 2
            )
            XCTAssertTrue(res.isEmpty, "Invalid road name '\(badName)' should never produce a label")
        }

        // 5. Short viewport height cap (88pt landscape -> <= 1 label) & NaN/Inf safety
        let shortSize = CGSize(width: 360.0, height: 88.0)
        let shortLabels = SHJunction3DMath.computeProjectedRoadLabels(
            payload: yForkPayload, geometry: yForkGeom, viewSize: shortSize,
            isLandscape: true, hasBottomLeftBadge: true, laneCount: 3
        )
        XCTAssertLessThanOrEqual(shortLabels.count, 1)
        assertLabelsRespectHudAndMargins(shortLabels, size: shortSize, isLandscape: true, hasBottomLeftBadge: true, laneCount: 3)

        XCTAssertTrue(
            SHJunction3DMath.computeProjectedRoadLabels(
                payload: yForkPayload, geometry: yForkGeom, viewSize: CGSize(width: CGFloat.nan, height: 184),
                isLandscape: false, hasBottomLeftBadge: false, laneCount: 2
            ).isEmpty
        )
        XCTAssertTrue(
            SHJunction3DMath.computeProjectedRoadLabels(
                payload: yForkPayload, geometry: yForkGeom, viewSize: CGSize(width: 360, height: CGFloat.infinity),
                isLandscape: false, hasBottomLeftBadge: false, laneCount: 2
            ).isEmpty
        )

        // 6. narrowGuidanceRibbonWidth across 1..6 lanes & multi-lane recommendations (never floods full lane)
        let laneW = SHJunction3DMath.standardLaneWidthMeters
        let singleLaneRibbon = SHJunction3DMath.narrowGuidanceRibbonWidth(
            laneWidth: laneW, recommendedLaneCount: 1, exitWidth: laneW
        )
        XCTAssertEqual(singleLaneRibbon, 1.60, accuracy: 0.05)
        XCTAssertLessThan(singleLaneRibbon, laneW * 0.50)

        for totalLanes in 1...6 {
            let exitW = Float(totalLanes) * laneW
            for recLanes in 1...totalLanes {
                let w = SHJunction3DMath.narrowGuidanceRibbonWidth(
                    laneWidth: laneW, recommendedLaneCount: recLanes, exitWidth: exitW
                )
                XCTAssertTrue(w.isFinite)
                XCTAssertGreaterThanOrEqual(w, 1.45 - 0.001)
                XCTAssertLessThanOrEqual(w, 2.05 + 0.001)
                XCTAssertLessThanOrEqual(w, exitW * 0.56 + 0.001)
                if recLanes >= 2 {
                    XCTAssertGreaterThanOrEqual(w, 1.80 - 0.001)
                }
            }
        }
        // Narrow 1-lane road (< 3.55m) must still respect exitWidth * 0.56
        let narrowExitW: Float = 2.40
        let narrowRibbon = SHJunction3DMath.narrowGuidanceRibbonWidth(
            laneWidth: 2.40, recommendedLaneCount: 1, exitWidth: narrowExitW
        )
        XCTAssertLessThanOrEqual(narrowRibbon, narrowExitW * 0.56 + 0.001)
        // Non-finite inputs recover cleanly
        let safeRibbon = SHJunction3DMath.narrowGuidanceRibbonWidth(
            laneWidth: .nan, recommendedLaneCount: 2, exitWidth: .infinity
        )
        XCTAssertTrue(safeRibbon.isFinite && safeRibbon >= 1.45 && safeRibbon <= 2.05)

        // 7. Non-contiguous mask (0b101) guidance center safety: MUST land on an actual recommended lane (NOT unrecommended middle lane 1!)
        let roadW3 = Float(3) * laneW
        let leftBiased0b101 = SHJunction3DMath.guidanceCenterOffset(
            laneCount: 3, recommendedLaneMask: 0b101, roadWidth: roadW3, preferredSideSign: -1.0
        )
        XCTAssertEqual(leftBiased0b101, -laneW, accuracy: 0.01) // Lane 0 center, NOT 0.0!

        let rightBiased0b101 = SHJunction3DMath.guidanceCenterOffset(
            laneCount: 3, recommendedLaneMask: 0b101, roadWidth: roadW3, preferredSideSign: 1.0
        )
        XCTAssertEqual(rightBiased0b101, laneW, accuracy: 0.01) // Lane 2 center, NOT 0.0!

        let neutral0b101 = SHJunction3DMath.guidanceCenterOffset(
            laneCount: 3, recommendedLaneMask: 0b101, roadWidth: roadW3, preferredSideSign: 0.0
        )
        XCTAssertNotEqual(neutral0b101, 0.0, accuracy: 0.5) // Never lands on non-recommended lane 1!

        // Longest contiguous run wins for 0b1101 (lanes 0, 2, 3 -> chooses [2, 3] center = +laneW)
        let roadW4 = Float(4) * laneW
        let run0b1101 = SHJunction3DMath.guidanceCenterOffset(
            laneCount: 4, recommendedLaneMask: 0b1101, roadWidth: roadW4, preferredSideSign: 0.0
        )
        XCTAssertEqual(run0b1101, laneW, accuracy: 0.01)

        // Contiguous mask matches recommendedLaneLateralOffset.centerOffset identically
        let contiguous = SHJunction3DMath.guidanceCenterOffset(
            laneCount: 3, recommendedLaneMask: 0b011, roadWidth: 12.0
        )
        XCTAssertEqual(
            contiguous,
            SHJunction3DMath.recommendedLaneLateralOffset(laneCount: 3, recommendedLaneMask: 0b011, roadWidth: 12.0).centerOffset,
            accuracy: 0.001
        )

        // 8. Regression (P1-1): 3->2+1 shallow Y-fork (competingStartOffset == +3.55m)
        //    Competing label MUST be placed strictly outside the shifted rendered competing lane and never overlap it.
        let shallowActivePts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: -8, y: 60)]
        let shallowActiveSeg = SHJunctionLocalSegment(
            id: 41, frc: 1, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "環河快速道路", points: [CGPoint(x: 0, y: 0), CGPoint(x: -8, y: 60)], localZ: [0, 0]
        )
        let shallowCompSeg = SHJunctionLocalSegment(
            id: 42, frc: 1, widthDecimeters: 2, isElevated: false, isRamp: true, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: true, isOtherVerticalLayer: false,
            roadName: "堤頂大道", points: [CGPoint(x: 0, y: 0), CGPoint(x: 8, y: 60)], localZ: [0, 0]
        )
        let shallowGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [shallowActiveSeg, shallowCompSeg],
            activeRoutePoints: shallowActivePts,
            forkPoints: [CGPoint(x: 0, y: 0)],
            activeRouteZ: [0, 0, 0]
        )
        let shallowPayload = SHJunctionFallbackPayload(
            junctionKey: "shallow-3-to-2plus1",
            maneuver: .slightLeft,
            roadName: "環河快速道路",
            signpostText: nil,
            signpostBoardStyle: 0,
            laneCount: 3,
            recommendedLaneMask: 0b011, // 2 exit lanes left, 1 competing lane right -> competingStartOffset == +3.55m
            laneArrowMasks: [0x02, 0x02, 0x08],
            geometry: shallowGeom
        )
        let shallowLayout = SHJunction3DMath.resolveForkLaneLayout(
            approachLaneCount: 3,
            recommendedLaneMask: 0b011,
            hasForwardCompetingFork: true,
            competingSide: 1.0,
            competingInferredLanes: 1,
            activePostForkIsRamp: false
        )
        XCTAssertEqual(shallowLayout.competingStartOffset, 3.55, accuracy: 0.01)

        let shallowLabels = SHJunction3DMath.computeProjectedRoadLabels(
            payload: shallowPayload,
            geometry: shallowGeom,
            viewSize: viewSize,
            isLandscape: false,
            hasBottomLeftBadge: true,
            laneCount: 3
        )
        XCTAssertEqual(shallowLabels.count, 2)
        let shallowCompLabel = shallowLabels.first { !$0.isPrimaryRoute }
        XCTAssertEqual(shallowCompLabel?.text, "堤頂大道")
        assertLabelsRespectHudAndMargins(shallowLabels, size: viewSize, isLandscape: false, hasBottomLeftBadge: true, laneCount: 3)

        // Verify competing label's left edge sits strictly outside the SHIFTED competing outer right curb at s = 18m
        let shallowPose = SHJunction3DMath.computeFirstPersonCameraPose(geometry: shallowGeom, userLocalPoint: nil)
        let compDirLen = hypot(Float(8.0), Float(60.0))
        let compTx = Float(8.0) / compDirLen
        let compTy = Float(60.0) / compDirLen
        let compRx = compTy
        let compRy = -compTx
        let shiftedCurbX = compTx * 18.0 + shallowLayout.competingStartOffset + compRx * (shallowLayout.competingWidth * 0.5)
        let shiftedCurbY = compTy * 18.0 + compRy * (shallowLayout.competingWidth * 0.5)
        let projShiftedCurb = SHJunction3DMath.projectLocalPointToScreen(
            x: shiftedCurbX, y: shiftedCurbY, z: 0.12, pose: shallowPose, viewSize: viewSize
        )!
        let compLabelMinX = shallowCompLabel!.position.x - shallowCompLabel!.estimatedSize.width * 0.5
        XCTAssertGreaterThan(compLabelMinX, projShiftedCurb.point.x)

        // 9. Regression (P1-2): Steep uphill elevated ramp (+6.5m) & steep downhill underpass (-5.0m)
        //    Active-route exit labels MUST NOT be suppressed by per-anchor |z - forkZ| > 3.5m filtering.
        let uphillPts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: -5, y: 12), CGPoint(x: -16, y: 60)]
        let uphillZ: [Float] = [0.0, 0.0, 4.5, 6.5]
        let uphillSeg = SHJunctionLocalSegment(
            id: 51, frc: 1, widthDecimeters: 3, isElevated: true, isRamp: true, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "國道三號高架", points: [CGPoint(x: 0, y: 0), CGPoint(x: -5, y: 12), CGPoint(x: -16, y: 60)], localZ: [0.0, 4.5, 6.5]
        )
        let uphillGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [uphillSeg],
            activeRoutePoints: uphillPts,
            forkPoints: [CGPoint(x: 0, y: 0)],
            activeRouteZ: uphillZ
        )
        let uphillPayload = SHJunctionFallbackPayload(
            junctionKey: "steep-uphill-ramp",
            maneuver: .enterRampLeft,
            roadName: "國道三號高架",
            signpostText: nil,
            signpostBoardStyle: 1,
            laneCount: 2,
            recommendedLaneMask: 0b01,
            laneArrowMasks: [0x02, 0x02],
            geometry: uphillGeom
        )
        let uphillLabels = SHJunction3DMath.computeProjectedRoadLabels(
            payload: uphillPayload,
            geometry: uphillGeom,
            viewSize: viewSize,
            isLandscape: false,
            hasBottomLeftBadge: true,
            laneCount: 2
        )
        XCTAssertEqual(uphillLabels.count, 1)
        XCTAssertTrue(uphillLabels[0].isPrimaryRoute)
        XCTAssertEqual(uphillLabels[0].text, "國道三號高架")
        assertLabelsRespectHudAndMargins(uphillLabels, size: viewSize, isLandscape: false, hasBottomLeftBadge: true, laneCount: 2)

        let downhillPts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 12), CGPoint(x: 16, y: 60)]
        let downhillZ: [Float] = [0.0, 0.0, -4.2, -5.0]
        let downhillSeg = SHJunctionLocalSegment(
            id: 52, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: true,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "新生地下道", points: [CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 12), CGPoint(x: 16, y: 60)], localZ: [0.0, -4.2, -5.0]
        )
        let downhillGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [downhillSeg],
            activeRoutePoints: downhillPts,
            forkPoints: [CGPoint(x: 0, y: 0)],
            activeRouteZ: downhillZ
        )
        let downhillPayload = SHJunctionFallbackPayload(
            junctionKey: "steep-downhill-underpass",
            maneuver: .enterTunnel,
            roadName: "新生地下道",
            signpostText: nil,
            signpostBoardStyle: 0,
            laneCount: 2,
            recommendedLaneMask: 0b10,
            laneArrowMasks: [0x02, 0x02],
            geometry: downhillGeom
        )
        let downhillLabels = SHJunction3DMath.computeProjectedRoadLabels(
            payload: downhillPayload,
            geometry: downhillGeom,
            viewSize: viewSize,
            isLandscape: false,
            hasBottomLeftBadge: true,
            laneCount: 2
        )
        XCTAssertEqual(downhillLabels.count, 1)
        XCTAssertTrue(downhillLabels[0].isPrimaryRoute)
        XCTAssertEqual(downhillLabels[0].text, "新生地下道")
        assertLabelsRespectHudAndMargins(downhillLabels, size: viewSize, isLandscape: false, hasBottomLeftBadge: true, laneCount: 2)
    }

    /// v3.5.6: Verifies clean surface urban intersection box classification, anti-bloat sizing,
    /// T-junction closed-side curb striping, oblique parallelogram anti-piercing geometry,
    /// strict exclusion of Y-forks/viaducts/roundabouts/isolated curves, 3% local slope plane accuracy,
    /// and short-route / non-finite safety.
    func testV356CleanUrbanIntersectionBoxClassificationAndGeometry() {
        let laneW = SHJunction3DMath.standardLaneWidthMeters
        let forkOrigin = CGPoint(x: 0, y: 0)

        // 1. Positive 1: Surface 90° 4-way urban intersection (modeled on 06_zhongxiao_fuxing_90deg:
        //    4-lane approach turning into 3-lane exit + west cross leg + north straight leg + 13m parallel opposite road)
        let app4W = Float(4) * laneW
        let ex3W = Float(3) * laneW
        let zfRoutePts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0)]
        let zfActiveApp = SHJunctionLocalSegment(
            id: 101, frc: 2, widthDecimeters: 5, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "忠孝東路四段", points: [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0)], localZ: [0, 0]
        )
        let zfActiveEx = SHJunctionLocalSegment(
            id: 102, frc: 2, widthDecimeters: 4, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "復興南路一段", points: [CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0)], localZ: [0, 0]
        )
        let zfWestLeg = SHJunctionLocalSegment(
            id: 103, frc: 2, widthDecimeters: 4, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "復興南路一段", points: [CGPoint(x: 0, y: 0), CGPoint(x: -60, y: 0)], localZ: [0, 0]
        )
        let zfNorthLeg = SHJunctionLocalSegment(
            id: 104, frc: 2, widthDecimeters: 5, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "忠孝東路四段", points: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)], localZ: [0, 0]
        )
        let zfParallelOpposite = SHJunctionLocalSegment(
            id: 105, frc: 2, widthDecimeters: 4, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "忠孝東路對向", points: [CGPoint(x: -13, y: 60), CGPoint(x: -13, y: -60)], localZ: [0, 0]
        )
        let zfGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [zfActiveApp, zfActiveEx, zfWestLeg, zfNorthLeg, zfParallelOpposite],
            activeRoutePoints: zfRoutePts,
            forkPoints: [forkOrigin],
            activeRouteZ: [0, 0, 0]
        )
        XCTAssertTrue(
            SHJunction3DMath.shouldUseCleanIntersectionBox(
                geometry: zfGeom,
                hasForwardCompetingFork: false,
                approachWidth: app4W,
                exitWidth: ex3W,
                filletMinRadius: max(7.5, app4W * 0.5 + 2.5)
            )
        )
        let zfBox = SHJunction3DMath.computeCleanIntersectionBox(
            geometry: zfGeom,
            hasForwardCompetingFork: false,
            approachWidth: app4W,
            exitWidth: ex3W,
            filletMinRadius: max(7.5, app4W * 0.5 + 2.5),
            safeApproachCenter: 1.5 * laneW,
            guidanceBandWidth: 1.60
        )
        XCTAssertNotNil(zfBox)
        if let box = zfBox {
            XCTAssertLessThan(box.sBoxIn, 60.0)
            XCTAssertGreaterThan(box.sBoxOut, 60.0)
            // Must NOT be bloated by 13m-offset parallel opposite carriageway
            XCTAssertLessThanOrEqual(box.boxHalfLeft, app4W * 0.5 + 0.05)
            XCTAssertLessThanOrEqual(box.boxHalfRight, app4W * 0.5 + 0.05)
            XCTAssertGreaterThanOrEqual(box.boxHalfBack, 3.8 - 0.01)
            XCTAssertLessThanOrEqual(box.boxHalfBack, 12.5 + 0.01)
            // All 4 sides open -> zero closed curb segments
            XCTAssertTrue(box.openBack && box.openFront && box.openRight && box.openLeft)
            XCTAssertTrue(box.closedEdgeSegments.isEmpty)
            XCTAssertFalse(box.isObliqueParallelogram)
            // UV alignment: v(sBoxIn) = (sBoxIn + approachUVVOffsetMeters) / 18.0 must land on an exact integer
            let vAtStopLine = (box.sBoxIn + box.approachUVVOffsetMeters) / SHJunction3DMath.asphaltTextureRepeatMeters
            XCTAssertEqual(vAtStopLine, round(vAtStopLine), accuracy: 1e-4)
            XCTAssertEqual(box.cornerXY.count, 4)
            XCTAssertEqual(box.cornerZ.count, 4)
            XCTAssertEqual(box.cornerDeckZ.count, 4)
        }

        // 2. Positive 2: Straight-through surface 90° crossroad (!isSharpTurn, frc == 2, no competing fork)
        let straightRoutePts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)]
        let straightActive = SHJunctionLocalSegment(
            id: 201, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "仁愛路四段", points: [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 60)], localZ: [0, 0]
        )
        let straightCross = SHJunctionLocalSegment(
            id: 202, frc: 3, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "敦化南路一段", points: [CGPoint(x: -50, y: 0), CGPoint(x: 50, y: 0)], localZ: [0, 0]
        )
        let straightGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [straightActive, straightCross],
            activeRoutePoints: straightRoutePts,
            forkPoints: [forkOrigin],
            activeRouteZ: [0, 0, 0]
        )
        let straightBox = SHJunction3DMath.computeCleanIntersectionBox(
            geometry: straightGeom,
            hasForwardCompetingFork: false,
            approachWidth: Float(2) * laneW,
            exitWidth: Float(2) * laneW,
            filletMinRadius: 7.5
        )
        XCTAssertNotNil(straightBox)
        XCTAssertTrue(straightBox?.openFront == true && straightBox?.openBack == true)
        XCTAssertTrue(straightBox?.closedEdgeSegments.isEmpty == true)

        // Straight-through where cross segment is a ramp -> must NOT enable clean box
        let straightRampCross = SHJunctionLocalSegment(
            id: 203, frc: 3, widthDecimeters: 2, isElevated: false, isRamp: true, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "匝道橫交", points: [CGPoint(x: -50, y: 0), CGPoint(x: 50, y: 0)], localZ: [0, 0]
        )
        let straightRampGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [straightActive, straightRampCross],
            activeRoutePoints: straightRoutePts,
            forkPoints: [forkOrigin],
            activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: straightRampGeom,
                hasForwardCompetingFork: false,
                approachWidth: Float(2) * laneW,
                exitWidth: Float(2) * laneW,
                filletMinRadius: 7.5
            )
        )

        // 3. Positive 3: Surface T-junction (north side closed, no straight continuation)
        let road2W = Float(2) * laneW
        let tApp = SHJunctionLocalSegment(
            id: 301, frc: 3, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "延吉街", points: [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0)], localZ: [0, 0]
        )
        let tEx = SHJunctionLocalSegment(
            id: 302, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "市民大道", points: [CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0)], localZ: [0, 0]
        )
        let tWest = SHJunctionLocalSegment(
            id: 303, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "市民大道", points: [CGPoint(x: 0, y: 0), CGPoint(x: -60, y: 0)], localZ: [0, 0]
        )
        let tGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [tApp, tEx, tWest],
            activeRoutePoints: zfRoutePts,
            forkPoints: [forkOrigin],
            activeRouteZ: [0, 0, 0]
        )
        let tBox = SHJunction3DMath.computeCleanIntersectionBox(
            geometry: tGeom,
            hasForwardCompetingFork: false,
            approachWidth: road2W,
            exitWidth: road2W,
            filletMinRadius: 7.5
        )
        XCTAssertNotNil(tBox)
        if let box = tBox {
            XCTAssertTrue(box.openBack)
            XCTAssertFalse(box.openFront)
            XCTAssertTrue(box.openRight)
            XCTAssertTrue(box.openLeft)
            XCTAssertEqual(box.closedEdgeSegments.count, 1)
            // Closed north side sits strictly flush to perpendicular 2-lane cross-street outer edge (3.55m, 0 extra padding)
            XCTAssertEqual(box.boxHalfFront, laneW, accuracy: 0.01)
            if let closedEdge = box.closedEdgeSegments.first {
                XCTAssertEqual(Double(closedEdge.start.y), Double(laneW), accuracy: 0.01)
                XCTAssertEqual(Double(closedEdge.end.y), Double(laneW), accuracy: 0.01)
                XCTAssertGreaterThan(closedEdge.outwardNormal.y, 0.99)
            }
        }

        // 4. Positive 4: 60° oblique asymmetric intersection (4-lane approach turning into 2-lane oblique exit)
        let cos60 = CGFloat(0.5)
        let sin60 = CGFloat(sqrt(3.0) * 0.5)
        let obRoutePts: [CGPoint] = [
            CGPoint(x: 0, y: -60),
            CGPoint(x: 0, y: 0),
            CGPoint(x: 60 * sin60, y: 60 * cos60)
        ]
        let obApp = SHJunctionLocalSegment(
            id: 401, frc: 2, widthDecimeters: 5, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "和平東路", points: [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0)], localZ: [0, 0]
        )
        let obEx = SHJunctionLocalSegment(
            id: 402, frc: 3, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "斜交支線", points: [CGPoint(x: 0, y: 0), CGPoint(x: 60 * sin60, y: 60 * cos60)], localZ: [0, 0]
        )
        let obOppCross = SHJunctionLocalSegment(
            id: 403, frc: 3, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "斜交支線", points: [CGPoint(x: 0, y: 0), CGPoint(x: -60 * sin60, y: -60 * cos60)], localZ: [0, 0]
        )
        let obNorth = SHJunctionLocalSegment(
            id: 404, frc: 2, widthDecimeters: 5, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "和平東路", points: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)], localZ: [0, 0]
        )
        let obGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [obApp, obEx, obOppCross, obNorth],
            activeRoutePoints: obRoutePts,
            forkPoints: [forkOrigin],
            activeRouteZ: [0, 0, 0]
        )
        let obBox = SHJunction3DMath.computeCleanIntersectionBox(
            geometry: obGeom,
            hasForwardCompetingFork: false,
            approachWidth: app4W,
            exitWidth: road2W,
            filletMinRadius: max(7.5, app4W * 0.5 + 2.5)
        )
        XCTAssertNotNil(obBox)
        if let box = obBox {
            XCTAssertTrue(box.isObliqueParallelogram)
            XCTAssertEqual(box.cornerXY.count, 4)
            for idx in 0..<4 {
                XCTAssertTrue(box.cornerXY[idx].x.isFinite && box.cornerXY[idx].y.isFinite)
                XCTAssertTrue(box.cornerZ[idx].isFinite && box.cornerDeckZ[idx].isFinite)
            }
            // Anti-piercing invariant: both back corners stay strictly behind forkAnchor (y < 0),
            // and both front corners stay strictly ahead (y > 0) despite wide 4-lane approach!
            XCTAssertLessThan(box.cornerXY[0].y, 0.0)
            XCTAssertLessThan(box.cornerXY[1].y, 0.0)
            XCTAssertGreaterThan(box.cornerXY[2].y, 0.0)
            XCTAssertGreaterThan(box.cornerXY[3].y, 0.0)
            XCTAssertLessThan(box.sBoxIn, 60.0)
            XCTAssertGreaterThan(box.sBoxOut, 60.0)
        }

        // 5. Negative 1: Isolated 90°/180° curve / hairpin ramp with NO cross legs (both isRamp=true & isRamp=false, z=0)
        let isolatedRampSeg = SHJunctionLocalSegment(
            id: 501, frc: 2, widthDecimeters: 2, isElevated: false, isRamp: true, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "單獨彎道匝道", points: zfRoutePts, localZ: [0, 0, 0]
        )
        let isolatedRampGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [isolatedRampSeg], activeRoutePoints: zfRoutePts, forkPoints: [forkOrigin], activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: isolatedRampGeom, hasForwardCompetingFork: false,
                approachWidth: road2W, exitWidth: road2W, filletMinRadius: 7.5
            )
        )

        let isolatedSurfaceSeg = SHJunctionLocalSegment(
            id: 502, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "無橫交孤立彎道", points: zfRoutePts, localZ: [0, 0, 0]
        )
        let isolatedSurfaceGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [isolatedSurfaceSeg], activeRoutePoints: zfRoutePts, forkPoints: [forkOrigin], activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: isolatedSurfaceGeom, hasForwardCompetingFork: false,
                approachWidth: road2W, exitWidth: road2W, filletMinRadius: 7.5
            )
        )

        // Hairpin 180° ramp
        let hairpinPts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 15, y: 0), CGPoint(x: 15, y: -60)]
        let hairpinSeg = SHJunctionLocalSegment(
            id: 503, frc: 1, widthDecimeters: 2, isElevated: false, isRamp: true, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "迴轉匝道", points: hairpinPts, localZ: [0, 0, 0, 0]
        )
        let hairpinGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [hairpinSeg], activeRoutePoints: hairpinPts, forkPoints: [forkOrigin], activeRouteZ: [0, 0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: hairpinGeom, hasForwardCompetingFork: false,
                approachWidth: road2W, exitWidth: road2W, filletMinRadius: 7.5
            )
        )

        // Ramp-to-ramp or freeway mainline approach (Hard Exclusion 4) even with a cross leg -> nil
        let freewayApp = SHJunctionLocalSegment(
            id: 504, frc: 0, widthDecimeters: 4, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "國道一號", points: [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0)], localZ: [0, 0]
        )
        let freewayGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [freewayApp, zfActiveEx, zfWestLeg],
            activeRoutePoints: zfRoutePts, forkPoints: [forkOrigin], activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: freewayGeom, hasForwardCompetingFork: false,
                approachWidth: app4W, exitWidth: ex3W, filletMinRadius: 9.5
            )
        )

        // 6. Negative 2: Highway/expressway Y-fork (`hasForwardCompetingFork == true`, 01–05) -> nil
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: zfGeom,
                hasForwardCompetingFork: true,
                approachWidth: app4W,
                exitWidth: ex3W,
                filletMinRadius: 9.6
            )
        )
        XCTAssertFalse(
            SHJunction3DMath.shouldUseCleanIntersectionBox(
                geometry: zfGeom,
                hasForwardCompetingFork: true,
                approachWidth: app4W,
                exitWidth: ex3W,
                filletMinRadius: 9.6
            )
        )

        // 7. Negative 3: Elevated / grade-separated crossing (forkZ == 6.5, or isElevated == true, or cross street z == 6.5) -> nil
        let elevatedZGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [zfActiveApp, zfActiveEx, zfWestLeg, zfNorthLeg],
            activeRoutePoints: zfRoutePts, forkPoints: [forkOrigin], activeRouteZ: [6.5, 6.5, 6.5]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: elevatedZGeom, hasForwardCompetingFork: false,
                approachWidth: app4W, exitWidth: ex3W, filletMinRadius: 9.6
            )
        )

        let elevatedFlagSeg = SHJunctionLocalSegment(
            id: 701, frc: 2, widthDecimeters: 4, isElevated: true, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "高架橋面", points: [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0)], localZ: [0, 0]
        )
        let elevatedFlagGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [elevatedFlagSeg, zfActiveEx, zfWestLeg],
            activeRoutePoints: zfRoutePts, forkPoints: [forkOrigin], activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: elevatedFlagGeom, hasForwardCompetingFork: false,
                approachWidth: app4W, exitWidth: ex3W, filletMinRadius: 9.6
            )
        )

        let overpassCrossOnly = SHJunctionLocalSegment(
            id: 702, frc: 1, widthDecimeters: 3, isElevated: true, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "上方高架橫交", points: [CGPoint(x: -50, y: 0), CGPoint(x: 50, y: 0)], localZ: [6.5, 6.5]
        )
        let gradeSepCrossGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [straightActive, overpassCrossOnly],
            activeRoutePoints: straightRoutePts, forkPoints: [forkOrigin], activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: gradeSepCrossGeom, hasForwardCompetingFork: false,
                approachWidth: road2W, exitWidth: road2W, filletMinRadius: 7.5
            )
        )

        // 8. Negative 4: Surface roundabout (same-level nearby segment with roadForm == 1) -> nil
        let roundaboutRing = SHJunctionLocalSegment(
            id: 801, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "仁愛圓環", points: [CGPoint(x: -12, y: 4), CGPoint(x: 12, y: 4)], localZ: [0, 0],
            roadForm: 1, baseTier: 0
        )
        let roundaboutGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [zfActiveApp, zfActiveEx, zfWestLeg, roundaboutRing],
            activeRoutePoints: zfRoutePts, forkPoints: [forkOrigin], activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: roundaboutGeom, hasForwardCompetingFork: false,
                approachWidth: app4W, exitWidth: ex3W, filletMinRadius: 9.6
            )
        )

        // 9. Local 3% slope plane accuracy + short-route & NaN/Inf boundary safety
        //    Plane: z(x, y) = 0.03 * y -> at (0, -60): -1.8m, at (0, 0): 0.0m, at (0, +60): +1.8m
        let slopedRouteZ: [Float] = [-1.8, 0.0, 0.0]
        let slopedApp = SHJunctionLocalSegment(
            id: 901, frc: 2, widthDecimeters: 4, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "坡道進場", points: [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0)], localZ: [-1.8, 0.0]
        )
        let slopedEx = SHJunctionLocalSegment(
            id: 902, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "橫交出口", points: [CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0)], localZ: [0.0, 0.0]
        )
        let slopedWest = SHJunctionLocalSegment(
            id: 903, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "橫交西側", points: [CGPoint(x: 0, y: 0), CGPoint(x: -60, y: 0)], localZ: [0.0, 0.0]
        )
        let slopedNorth = SHJunctionLocalSegment(
            id: 904, frc: 2, widthDecimeters: 4, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "坡道直行", points: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)], localZ: [0.0, 1.8]
        )
        let slopedGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [slopedApp, slopedEx, slopedWest, slopedNorth],
            activeRoutePoints: zfRoutePts, forkPoints: [forkOrigin], activeRouteZ: slopedRouteZ
        )
        let slopedBox = SHJunction3DMath.computeCleanIntersectionBox(
            geometry: slopedGeom,
            hasForwardCompetingFork: false,
            approachWidth: ex3W,
            exitWidth: road2W,
            filletMinRadius: 8.5
        )
        XCTAssertNotNil(slopedBox)
        if let box = slopedBox {
            XCTAssertEqual(box.slopeGradientX, 0.0, accuracy: 0.002)
            XCTAssertEqual(box.slopeGradientY, 0.03, accuracy: 0.002)
            for idx in 0..<4 {
                let expectedZLocal = 0.03 * Float(box.cornerXY[idx].y)
                XCTAssertEqual(box.cornerZ[idx], expectedZLocal, accuracy: 0.01)
                XCTAssertEqual(box.cornerDeckZ[idx], expectedZLocal + 0.132, accuracy: 0.01)
                // Strictly between roadway deck (+0.12m) and blue guidance ribbon (+0.18m)
                XCTAssertGreaterThan(box.cornerDeckZ[idx], expectedZLocal + 0.120)
                XCTAssertLessThan(box.cornerDeckZ[idx], expectedZLocal + 0.180)
            }
        }

        // Short route guard (rawSFork == 3.0m < 5.5m) -> nil
        let shortRoutePts: [CGPoint] = [CGPoint(x: 0, y: -3), CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0)]
        let shortGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [zfActiveApp, zfActiveEx, zfWestLeg],
            activeRoutePoints: shortRoutePts, forkPoints: [forkOrigin], activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: shortGeom, hasForwardCompetingFork: false,
                approachWidth: road2W, exitWidth: road2W, filletMinRadius: 7.5
            )
        )

        // NaN / Inf coordinate & scalar safety -> nil
        let nanRouteGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [zfActiveApp, zfActiveEx, zfWestLeg],
            activeRoutePoints: [CGPoint(x: 0, y: -60), CGPoint(x: .nan, y: 0), CGPoint(x: 60, y: 0)],
            forkPoints: [forkOrigin], activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: nanRouteGeom, hasForwardCompetingFork: false,
                approachWidth: road2W, exitWidth: road2W, filletMinRadius: 7.5
            )
        )
        let infZGeom = SHJunctionLocalGeometry(
            radiusMeters: 90, approachHeadingDegrees: 0,
            segments: [zfActiveApp, zfActiveEx, zfWestLeg],
            activeRoutePoints: zfRoutePts, forkPoints: [forkOrigin], activeRouteZ: [0, .infinity, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: infZGeom, hasForwardCompetingFork: false,
                approachWidth: road2W, exitWidth: road2W, filletMinRadius: 7.5
            )
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: zfGeom, hasForwardCompetingFork: false,
                approachWidth: .nan, exitWidth: road2W, filletMinRadius: 7.5
            )
        )

        // 10. Regression (P1-1, P2-1 & P2-2):
        //     (a) When `forkAnchor` sits 2.5m off `activeRoutePoints`, the plaza center MUST remain
        //         strictly anchored to `forkSample` on the active route (`(0, 0)`), never shifted by 2.5m.
        let offTurnForkGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [zfActiveApp, zfActiveEx, zfWestLeg, zfNorthLeg],
            activeRoutePoints: zfRoutePts,
            forkPoints: [CGPoint(x: -2.5, y: 0.0)],
            activeRouteZ: [0, 0, 0]
        )
        let offTurnBox = SHJunction3DMath.computeCleanIntersectionBox(
            geometry: offTurnForkGeom,
            hasForwardCompetingFork: false,
            approachWidth: app4W,
            exitWidth: ex3W,
            filletMinRadius: max(7.5, app4W * 0.5 + 2.5)
        )
        XCTAssertNotNil(offTurnBox)
        if let box = offTurnBox {
            let centerX = (box.cornerXY[0].x + box.cornerXY[1].x + box.cornerXY[2].x + box.cornerXY[3].x) * 0.25
            let centerY = (box.cornerXY[0].y + box.cornerXY[1].y + box.cornerXY[2].y + box.cornerXY[3].y) * 0.25
            XCTAssertEqual(Double(centerX), 0.0, accuracy: 0.01)
            XCTAssertEqual(Double(centerY), 0.0, accuracy: 0.01)
            XCTAssertEqual(Double(box.cornerXY[0].x), -Double(app4W * 0.5), accuracy: 0.01)
            XCTAssertEqual(Double(box.cornerXY[1].x), Double(app4W * 0.5), accuracy: 0.01)
        }

        let offStraightForkGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [straightActive, straightCross],
            activeRoutePoints: straightRoutePts,
            forkPoints: [CGPoint(x: 2.5, y: 0.0)],
            activeRouteZ: [0, 0, 0]
        )
        let offStraightBox = SHJunction3DMath.computeCleanIntersectionBox(
            geometry: offStraightForkGeom,
            hasForwardCompetingFork: false,
            approachWidth: road2W,
            exitWidth: road2W,
            filletMinRadius: 7.5
        )
        XCTAssertNotNil(offStraightBox)
        if let box = offStraightBox {
            let centerX = (box.cornerXY[0].x + box.cornerXY[1].x + box.cornerXY[2].x + box.cornerXY[3].x) * 0.25
            let centerY = (box.cornerXY[0].y + box.cornerXY[1].y + box.cornerXY[2].y + box.cornerXY[3].y) * 0.25
            XCTAssertEqual(Double(centerX), 0.0, accuracy: 0.01)
            XCTAssertEqual(Double(centerY), 0.0, accuracy: 0.01)
        }

        //     (b) Isolated 90° bend with only an unrelated parallel street 15m away (`distToFork > 8.0m`) MUST return nil.
        let distantParallelStreet = SHJunctionLocalSegment(
            id: 910, frc: 3, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "遠處平行街", points: [CGPoint(x: -15, y: -60), CGPoint(x: -15, y: 60)], localZ: [0, 0]
        )
        let isolatedWithDistantParallelGeom = SHJunctionLocalGeometry(
            radiusMeters: 90,
            approachHeadingDegrees: 0,
            segments: [zfActiveApp, zfActiveEx, distantParallelStreet],
            activeRoutePoints: zfRoutePts,
            forkPoints: [forkOrigin],
            activeRouteZ: [0, 0, 0]
        )
        XCTAssertNil(
            SHJunction3DMath.computeCleanIntersectionBox(
                geometry: isolatedWithDistantParallelGeom,
                hasForwardCompetingFork: false,
                approachWidth: app4W,
                exitWidth: ex3W,
                filletMinRadius: 9.6
            )
        )

        //     (c) Closed-side curb stripe elevation sits +5mm above plaza (+0.137m vs +0.132m).
        XCTAssertEqual(SHJunction3DMath.cleanPlazaEdgeZOffsetMeters, 0.137, accuracy: 1e-4)

        #if canImport(UIKit) && canImport(SceneKit)
        // Plaza texture cache lives independently of the 24-entry asphalt LRU and clears on clearAll()
        let plazaCache = SHJunction3DTextureCache(maxAsphaltEntries: 24, observeMemoryWarnings: false)
        let dummyImg = UIImage()
        _ = plazaCache.plazaImage(isDark: true) { dummyImg }
        _ = plazaCache.plazaImage(isDark: false) { dummyImg }
        XCTAssertEqual(plazaCache.plazaCount, 2)
        XCTAssertEqual(plazaCache.asphaltCount, 0)
        plazaCache.clearAll()
        XCTAssertEqual(plazaCache.plazaCount, 0)
        #endif
    }

    /// v3.5.6 Task A: Verifies Two-Pass asymmetric inset width & `isOneLaneExpansion` anti-negative-width guard,
    /// Pass 1 far-distance anti-dotting fade factor (`40m -> 75m`), roundabout `sRoundaboutEntry` stop-line truncation,
    /// and 3+ lane dashed divider / arrow U-coordinate calibration onto `(roadWidth - 2 * borderW)`.
    func testV356TwoPassBordersFadeRoundaboutAndLaneCalibration() {
        let laneW = SHJunction3DMath.standardLaneWidthMeters
        let borderW = SHJunction3DMath.borderWidthMeters
        XCTAssertEqual(borderW, 0.24, accuracy: 1e-4)
        XCTAssertEqual(SHJunction3DMath.lightOuterCasingInsetMeters, 0.12, accuracy: 1e-4)

        // 1. Fork inner Pass 2 inset smoothstep transition (`d = 0 -> 6m`: `0.0 -> 0.24m`)
        XCTAssertEqual(SHJunction3DMath.forkInnerPass2Inset(distanceFromForkMeters: 0.0), 0.0, accuracy: 1e-5)
        XCTAssertEqual(SHJunction3DMath.forkInnerPass2Inset(distanceFromForkMeters: 3.0), borderW * 0.5, accuracy: 1e-4)
        XCTAssertEqual(SHJunction3DMath.forkInnerPass2Inset(distanceFromForkMeters: 6.0), borderW, accuracy: 1e-5)
        XCTAssertEqual(SHJunction3DMath.forkInnerPass2Inset(distanceFromForkMeters: 15.0), borderW, accuracy: 1e-5)
        XCTAssertEqual(SHJunction3DMath.forkInnerPass2Inset(distanceFromForkMeters: .nan), 0.0, accuracy: 1e-5)

        // 2. `isOneLaneExpansion` (`wK = 0.30m -> 3.55m`) anti-negative-width & face-flip guard
        let startRightExp = SHJunction3DMath.resolvePass2RibbonInsets(
            roadWidth: 0.30,
            requestedLeftInset: borderW,
            requestedRightInset: borderW,
            isOneLaneExpansion: true,
            expansionSideSign: 1.0,
            distanceFromForkMeters: 0.0
        )
        XCTAssertEqual(startRightExp.insetLeft, 0.0, accuracy: 1e-5)
        XCTAssertEqual(startRightExp.insetRight, 0.05, accuracy: 1e-5)
        XCTAssertEqual(startRightExp.effectiveWidth, 0.25, accuracy: 1e-5)
        XCTAssertGreaterThanOrEqual(startRightExp.effectiveWidth, 0.20)

        let startLeftExp = SHJunction3DMath.resolvePass2RibbonInsets(
            roadWidth: 0.30,
            requestedLeftInset: borderW,
            requestedRightInset: borderW,
            isOneLaneExpansion: true,
            expansionSideSign: -1.0,
            distanceFromForkMeters: 0.0
        )
        XCTAssertEqual(startLeftExp.insetRight, 0.0, accuracy: 1e-5)
        XCTAssertEqual(startLeftExp.insetLeft, 0.05, accuracy: 1e-5)
        XCTAssertEqual(startLeftExp.effectiveWidth, 0.25, accuracy: 1e-5)

        let ultraNarrow = SHJunction3DMath.resolvePass2RibbonInsets(
            roadWidth: 0.10,
            requestedLeftInset: borderW,
            requestedRightInset: borderW,
            isOneLaneExpansion: true,
            expansionSideSign: 1.0,
            distanceFromForkMeters: 0.0
        )
        XCTAssertEqual(ultraNarrow.insetLeft, 0.0, accuracy: 1e-5)
        XCTAssertEqual(ultraNarrow.insetRight, 0.0, accuracy: 1e-5)
        XCTAssertEqual(ultraNarrow.effectiveWidth, 0.20, accuracy: 1e-5)

        let midExpanded = SHJunction3DMath.resolvePass2RibbonInsets(
            roadWidth: 3.55,
            requestedLeftInset: borderW,
            requestedRightInset: borderW,
            isOneLaneExpansion: true,
            expansionSideSign: 1.0,
            distanceFromForkMeters: 10.0
        )
        XCTAssertEqual(midExpanded.insetLeft, 0.0, accuracy: 1e-5)
        XCTAssertEqual(midExpanded.insetRight, borderW, accuracy: 1e-5)
        XCTAssertEqual(midExpanded.effectiveWidth, 3.55 - borderW, accuracy: 1e-4)

        let separatedExpanded = SHJunction3DMath.resolvePass2RibbonInsets(
            roadWidth: 3.55,
            requestedLeftInset: borderW,
            requestedRightInset: borderW,
            isOneLaneExpansion: true,
            expansionSideSign: 1.0,
            distanceFromForkMeters: 20.0
        )
        XCTAssertEqual(separatedExpanded.insetLeft, borderW, accuracy: 1e-5)
        XCTAssertEqual(separatedExpanded.insetRight, borderW, accuracy: 1e-5)
        XCTAssertEqual(separatedExpanded.effectiveWidth, 3.55 - 2.0 * borderW, accuracy: 1e-4)

        // Asymmetric standard split fork inset clamping guard
        let asymSplit = SHJunction3DMath.resolvePass2RibbonInsets(
            roadWidth: laneW * 2.0,
            requestedLeftInset: borderW,
            requestedRightInset: 0.0
        )
        XCTAssertEqual(asymSplit.insetLeft, borderW, accuracy: 1e-5)
        XCTAssertEqual(asymSplit.insetRight, 0.0, accuracy: 1e-5)
        XCTAssertEqual(asymSplit.effectiveWidth, laneW * 2.0 - borderW, accuracy: 1e-4)

        // 3. Pass 1 far-distance anti-dotting smoothstep fade (`<= 72m -> 0.0`, `>= 125m -> 1.0`)
        XCTAssertEqual(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: 0.0), 0.0, accuracy: 1e-6)
        XCTAssertEqual(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: 40.0), 0.0, accuracy: 1e-6)
        XCTAssertEqual(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: 72.0), 0.0, accuracy: 1e-6)
        let midFade = SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: 98.5)
        XCTAssertEqual(midFade, 0.5, accuracy: 1e-6)
        let q1Fade = SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: 85.25)
        let q3Fade = SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: 111.75)
        XCTAssertGreaterThan(q1Fade, 0.0)
        XCTAssertLessThan(q1Fade, midFade)
        XCTAssertGreaterThan(q3Fade, midFade)
        XCTAssertLessThan(q3Fade, 1.0)
        XCTAssertEqual(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: 125.0), 1.0, accuracy: 1e-6)
        XCTAssertEqual(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: 180.0), 1.0, accuracy: 1e-6)
        XCTAssertEqual(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: .infinity), 1.0, accuracy: 1e-6)
        XCTAssertEqual(SHJunction3DMath.borderDistanceFadeFactor(distanceFromCamera: .nan), 0.0, accuracy: 1e-6)

        // 4. Roundabout `sRoundaboutEntry` truncation + integer-V stop-line alignment + `< 3.0m` safety guard
        let rbRoutePts: [CGPoint] = [CGPoint(x: 0, y: -40), CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 20), CGPoint(x: 40, y: 0)]
        let rbRouteZ: [Float] = [0, 0, 0, 0]
        let rbCum = SHJunction3DMath.cumulativeArcLengths(rbRoutePts)
        let rbRingSeg = SHJunctionLocalSegment(
            id: 950, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
            isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
            roadName: "仁愛圓環",
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 20), CGPoint(x: 40, y: 0)],
            localZ: [0, 0, 0],
            roadForm: 1, baseTier: 0
        )
        let rbEntry = SHJunction3DMath.computeRoundaboutEntryArc(
            routePoints: rbRoutePts,
            routeZ: rbRouteZ,
            routeCumulativeLengths: rbCum,
            sFork: 40.0,
            forkAnchor: CGPoint(x: 0, y: 0),
            segments: [rbRingSeg]
        )
        XCTAssertNotNil(rbEntry)
        if let rb = rbEntry {
            XCTAssertGreaterThanOrEqual(rb.sEntry, 3.0)
            XCTAssertEqual(rb.sEntry, 38.5, accuracy: 0.05)
            let vStop = (rb.sEntry + rb.approachUVVOffsetMeters) / SHJunction3DMath.asphaltTextureRepeatMeters
            XCTAssertEqual(vStop, round(vStop), accuracy: 1e-4)
        }

        // Short approach (`sFork = 3.5m` -> `sEntry = 2.0m < 3.0m`) MUST safely return nil
        let shortRbPts: [CGPoint] = [CGPoint(x: 0, y: -3.5), CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 20)]
        let shortRbCum = SHJunction3DMath.cumulativeArcLengths(shortRbPts)
        XCTAssertNil(
            SHJunction3DMath.computeRoundaboutEntryArc(
                routePoints: shortRbPts,
                routeZ: [0, 0, 0],
                routeCumulativeLengths: shortRbCum,
                sFork: 3.5,
                forkAnchor: CGPoint(x: 0, y: 0),
                segments: [rbRingSeg]
            )
        )

        // Grade-separated elevated roundabout (`z = 6.5m` vs `forkZ = 0m`) MUST return nil
        let elevatedRbSeg = SHJunctionLocalSegment(
            id: 951, frc: 2, widthDecimeters: 3, isElevated: true, isRamp: false, isTunnel: false,
            isOnActiveRoute: false, isCompetingFork: false, isOtherVerticalLayer: true,
            roadName: "高架圓環",
            points: [CGPoint(x: -10, y: 0), CGPoint(x: 10, y: 0)],
            localZ: [6.5, 6.5],
            roadForm: 1, baseTier: 1
        )
        XCTAssertNil(
            SHJunction3DMath.computeRoundaboutEntryArc(
                routePoints: rbRoutePts,
                routeZ: rbRouteZ,
                routeCumulativeLengths: rbCum,
                sFork: 40.0,
                forkAnchor: CGPoint(x: 0, y: 0),
                segments: [elevatedRbSeg]
            )
        )

        // 5. 3+ lane dashed divider & lane-center U-coordinate calibration onto inset Pass 2 width `(roadW - 2 * borderW)`
        XCTAssertEqual(SHJunction3DMath.calibratedPass2LaneDividerU(dividerIndex: 1, laneCount: 2), 0.5, accuracy: 1e-5)

        for lanes in [3, 4, 5] {
            let fullRoadW = Float(lanes) * laneW
            let pass2W = fullRoadW - 2.0 * borderW
            for divIdx in 1..<lanes {
                let u = SHJunction3DMath.calibratedPass2LaneDividerU(dividerIndex: divIdx, laneCount: lanes)
                let physicalXFromLeftCurb = borderW + u * pass2W
                XCTAssertEqual(physicalXFromLeftCurb, Float(divIdx) * laneW, accuracy: 1e-4)
            }
            for laneIdx in 0..<lanes {
                let uCenter = SHJunction3DMath.calibratedPass2LaneCenterU(laneIndex: laneIdx, laneCount: lanes)
                let physicalCenterFromLeftCurb = borderW + uCenter * pass2W
                let expectedCenterFromLeftCurb = (Float(laneIdx) + 0.5) * laneW
                XCTAssertEqual(physicalCenterFromLeftCurb, expectedCenterFromLeftCurb, accuracy: 1e-4)

                // Verify exact millimeter alignment against 3D blue guidance ribbon `guidanceCenterOffset`
                let mask = UInt8(1 << laneIdx)
                let guidanceOffsetFromCenter = SHJunction3DMath.guidanceCenterOffset(
                    laneCount: UInt8(lanes),
                    recommendedLaneMask: mask,
                    roadWidth: fullRoadW
                )
                let pass2OffsetFromCenter = physicalCenterFromLeftCurb - fullRoadW * 0.5
                XCTAssertEqual(pass2OffsetFromCenter, guidanceOffsetFromCenter, accuracy: 1e-4)
            }
        }
    }

    /// v3.5.6 Task B: Verifies all 8 core scenarios of `SHSpeedSourceResolver` (pure iPhone pass-through,
    /// CarPlay 3s raw GPS displacement + ratio learning, wireless adapter bias trigger/auto-exit,
    /// hard braking & red-light launch, urban canyon 15m jump + zigzag zero-snap, tunnel seamless calibration
    /// including degraded GPS path, post-tunnel queue clear, and duplicate/backward/NaN safety).
    func testV356CarPlayRawGPSSpeedSourceResolver() {
        let baseLat = 25.033964
        let baseLon = 121.564468
        let metersPerDegLat = 6_371_000.0 * (.pi / 180.0)
        func latAt(northMeters: Double) -> Double {
            baseLat + northMeters / metersPerDegLat
        }

        // (1) Pure iPhone unbiased pass-through
        do {
            var resolver = SHSpeedSourceResolver()
            let speed60 = 60.0 / 3.6 // 16.6667 m/s
            var north = 0.0
            for t in 0...5 {
                let sample = SHRawGPSLocationSample(
                    timestamp: Double(t),
                    latitude: latAt(northMeters: north),
                    longitude: baseLon,
                    horizontalAccuracy: 5.0,
                    rawSpeedMps: speed60,
                    speedAccuracy: 0.6,
                    isProducedByAccessory: false
                )
                let out = resolver.resolve(sample: sample, inTunnel: false)
                XCTAssertEqual(out.source, .rawSystemSpeed)
                XCTAssertEqual(out.speedMps, speed60, accuracy: 1e-4)
                XCTAssertFalse(out.isWirelessBiasOverrideActive)
                north += speed60
            }
        }

        // (2) CarPlay 75 km/h true GPS vs 86 km/h head-unit steady convergence & EMA ratio learning
        do {
            var resolver = SHSpeedSourceResolver()
            let true75 = 75.0 / 3.6 // 20.8333 m/s
            let carplay86 = 86.0 / 3.6 // 23.8889 m/s
            var north = 0.0
            var lastOut: SHResolvedSpeedOutput?
            for t in 0...7 {
                let sample = SHRawGPSLocationSample(
                    timestamp: Double(t),
                    latitude: latAt(northMeters: north),
                    longitude: baseLon,
                    horizontalAccuracy: 5.0,
                    rawSpeedMps: carplay86,
                    speedAccuracy: 0.8,
                    isProducedByAccessory: true
                )
                let out = resolver.resolve(sample: sample, inTunnel: false)
                lastOut = out
                if t >= 1 {
                    XCTAssertEqual(out.source, .gpsDisplacement)
                    XCTAssertEqual(out.speedMps * 3.6, 75.0, accuracy: 0.5)
                }
                north += true75
            }
            XCTAssertNotNil(lastOut)
            XCTAssertTrue(lastOut?.isAccessoryRatioCalibrated == true)
            XCTAssertEqual(lastOut?.learnedAccessorySpeedRatio ?? 0.0, 86.0 / 75.0, accuracy: 0.02)

            // (2b) CarPlay iAP2 head unit reporting unknown `speedAccuracy == -1.0` MUST still learn ratio cleanly,
            //      and an intermittent `rawSpeedMps == 0.0` dropout during highway cruise MUST NOT corrupt EMA ratio.
            var iap2Resolver = SHSpeedSourceResolver()
            var iap2North = 0.0
            for t in 0...7 {
                let out = iap2Resolver.resolve(
                    sample: SHRawGPSLocationSample(
                        timestamp: Double(t),
                        latitude: latAt(northMeters: iap2North),
                        longitude: baseLon,
                        horizontalAccuracy: 5.0,
                        rawSpeedMps: carplay86,
                        speedAccuracy: -1.0,
                        isProducedByAccessory: true
                    ),
                    inTunnel: false
                )
                if t >= 1 {
                    XCTAssertEqual(out.source, .gpsDisplacement)
                    XCTAssertEqual(out.speedMps * 3.6, 75.0, accuracy: 0.5)
                }
                iap2North += true75
            }
            XCTAssertTrue(iap2Resolver.isAccessoryRatioCalibrated)
            let ratioBeforeDropout = iap2Resolver.learnedAccessorySpeedRatio
            XCTAssertEqual(ratioBeforeDropout, 86.0 / 75.0, accuracy: 0.02)

            // Inject a single `rawSpeedMps: 0.0` dropout while still cruising steadily at 75 km/h
            let dropoutOut = iap2Resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: 8.0,
                    latitude: latAt(northMeters: iap2North),
                    longitude: baseLon,
                    horizontalAccuracy: 5.0,
                    rawSpeedMps: 0.0,
                    speedAccuracy: -1.0,
                    isProducedByAccessory: true
                ),
                inTunnel: false
            )
            XCTAssertEqual(dropoutOut.source, .gpsDisplacement)
            XCTAssertEqual(dropoutOut.speedMps * 3.6, 75.0, accuracy: 0.5)
            XCTAssertEqual(iap2Resolver.learnedAccessorySpeedRatio, ratioBeforeDropout, accuracy: 1e-6)
        }

        // (3) Wireless CarPlay adapter high-speed bias trigger & unplug auto-exit (low speed 10 km/h must NOT false-trigger)
        do {
            var resolver = SHSpeedSourceResolver()
            var ts = 0.0
            var north = 0.0

            // Low-speed 10 km/h (`2.78 m/s`) vs biased `4.5 m/s` -> MUST NOT trigger wireless override
            let true10 = 10.0 / 3.6
            for _ in 0..<7 {
                let out = resolver.resolve(
                    sample: SHRawGPSLocationSample(
                        timestamp: ts,
                        latitude: latAt(northMeters: north),
                        longitude: baseLon,
                        horizontalAccuracy: 5.0,
                        rawSpeedMps: 4.5,
                        speedAccuracy: 0.8,
                        isProducedByAccessory: false
                    ),
                    inTunnel: false
                )
                XCTAssertFalse(out.isWirelessBiasOverrideActive)
                XCTAssertEqual(out.source, .rawSystemSpeed)
                ts += 1.0
                north += true10
            }

            // Transition to steady highway 75 km/h vs 86 km/h (+14.7% > 8%, +3.06 m/s >= 1.2 m/s) -> triggers after >= 4 steady ticks
            let true75 = 75.0 / 3.6
            let biased86 = 86.0 / 3.6
            var triggeredAtLeastOnce = false
            for _ in 0..<10 {
                let out = resolver.resolve(
                    sample: SHRawGPSLocationSample(
                        timestamp: ts,
                        latitude: latAt(northMeters: north),
                        longitude: baseLon,
                        horizontalAccuracy: 5.0,
                        rawSpeedMps: biased86,
                        speedAccuracy: 0.8,
                        isProducedByAccessory: false
                    ),
                    inTunnel: false
                )
                if out.isWirelessBiasOverrideActive {
                    triggeredAtLeastOnce = true
                    XCTAssertEqual(out.source, .gpsDisplacement)
                    XCTAssertEqual(out.speedMps * 3.6, 75.0, accuracy: 0.6)
                }
                ts += 1.0
                north += true75
            }
            XCTAssertTrue(triggeredAtLeastOnce)
            XCTAssertTrue(resolver.isWirelessBiasOverrideActive)

            // Unplug wireless adapter -> phone reports accurate 75 km/h (0% error <= 4%) for 5 steady ticks -> auto-exit & ratio reset
            var finalOut: SHResolvedSpeedOutput?
            for _ in 0..<6 {
                finalOut = resolver.resolve(
                    sample: SHRawGPSLocationSample(
                        timestamp: ts,
                        latitude: latAt(northMeters: north),
                        longitude: baseLon,
                        horizontalAccuracy: 5.0,
                        rawSpeedMps: true75,
                        speedAccuracy: 0.5,
                        isProducedByAccessory: false
                    ),
                    inTunnel: false
                )
                ts += 1.0
                north += true75
            }
            XCTAssertFalse(resolver.isWirelessBiasOverrideActive)
            XCTAssertEqual(resolver.learnedAccessorySpeedRatio, 1.0, accuracy: 1e-6)
            XCTAssertFalse(resolver.isAccessoryRatioCalibrated)
            XCTAssertEqual(finalOut?.source, .rawSystemSpeed)
        }

        // (4) Hard braking immediate zero-snap & red-light launch never stuck at 0
        do {
            var resolver = SHSpeedSourceResolver()
            let cruise = 16.0 // ~57.6 km/h
            var north = 0.0
            var ts = 0.0
            for idx in 0..<5 {
                if idx > 0 {
                    ts += 1.0
                    north += cruise
                }
                _ = resolver.resolve(
                    sample: SHRawGPSLocationSample(
                        timestamp: ts, latitude: latAt(northMeters: north), longitude: baseLon,
                        horizontalAccuracy: 5.0, rawSpeedMps: 18.5, speedAccuracy: 0.8, isProducedByAccessory: true
                    ),
                    inTunnel: false
                )
            }
            // Sudden stop: only 0.2m displacement in 1s -> MUST drop immediately to 0.0 without 3s tail lag
            ts += 1.0
            north += 0.2
            let brakeOut = resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: ts, latitude: latAt(northMeters: north), longitude: baseLon,
                    horizontalAccuracy: 5.0, rawSpeedMps: 0.0, speedAccuracy: 0.8, isProducedByAccessory: true
                ),
                inTunnel: false
            )
            XCTAssertEqual(brakeOut.speedMps, 0.0, accuracy: 1e-6)
            XCTAssertEqual(brakeOut.source, .zeroSnapped)

            // Wait stationary at red light for 4 seconds
            for _ in 0..<4 {
                ts += 1.0
                let stopOut = resolver.resolve(
                    sample: SHRawGPSLocationSample(
                        timestamp: ts, latitude: latAt(northMeters: north), longitude: baseLon,
                        horizontalAccuracy: 5.0, rawSpeedMps: 0.0, speedAccuracy: 0.8, isProducedByAccessory: true
                    ),
                    inTunnel: false
                )
                XCTAssertEqual(stopOut.speedMps, 0.0, accuracy: 1e-6)
            }

            // Green-light launch: moves 2.5m in 1s (`stepSpeed1s = 2.5 m/s`, `stepDist > max(1.2, 5*0.25)`)
            ts += 1.0
            north += 2.5
            let launchOut = resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: ts, latitude: latAt(northMeters: north), longitude: baseLon,
                    horizontalAccuracy: 5.0, rawSpeedMps: 3.0, speedAccuracy: 0.8, isProducedByAccessory: true
                ),
                inTunnel: false
            )
            XCTAssertEqual(launchOut.source, .gpsDisplacement)
            XCTAssertGreaterThan(launchOut.speedMps, 1.8)
        }

        // (5) Urban canyon 15m single-point jump & back-and-forth zigzag zero-snap
        do {
            var resolver = SHSpeedSourceResolver()
            for t in 0...2 {
                let out = resolver.resolve(
                    sample: SHRawGPSLocationSample(
                        timestamp: Double(t), latitude: latAt(northMeters: 0.0), longitude: baseLon,
                        horizontalAccuracy: 8.0, rawSpeedMps: 0.0, speedAccuracy: 1.0, isProducedByAccessory: true
                    ),
                    inTunnel: false
                )
                XCTAssertEqual(out.speedMps, 0.0, accuracy: 1e-6)
            }
            // Single-sample 15m multipath jump -> MUST be held, speed stays 0.0
            let spikeOut = resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: 3.0, latitude: latAt(northMeters: 15.0), longitude: baseLon,
                    horizontalAccuracy: 8.0, rawSpeedMps: 0.0, speedAccuracy: 1.0, isProducedByAccessory: true
                ),
                inTunnel: false
            )
            XCTAssertTrue(spikeOut.wasOutlierHeld)
            XCTAssertEqual(spikeOut.speedMps, 0.0, accuracy: 1e-6)

            // Returns to origin at t=4 -> spike discarded, speed remains 0.0
            let recoverOut = resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: 4.0, latitude: latAt(northMeters: 0.0), longitude: baseLon,
                    horizontalAccuracy: 8.0, rawSpeedMps: 0.0, speedAccuracy: 1.0, isProducedByAccessory: true
                ),
                inTunnel: false
            )
            XCTAssertFalse(recoverOut.wasOutlierHeld)
            XCTAssertEqual(recoverOut.speedMps, 0.0, accuracy: 1e-6)

            // Back-and-forth red-light zigzag (`0 -> 1.8 -> 0 -> 1.8 -> 0`, acc = 10m) -> straightness < 0.72 -> 0.0
            var zigzagResolver = SHSpeedSourceResolver()
            let zigzagOffsets: [Double] = [0.0, 1.8, 0.0, 1.8, 0.0]
            for (idx, off) in zigzagOffsets.enumerated() {
                let out = zigzagResolver.resolve(
                    sample: SHRawGPSLocationSample(
                        timestamp: Double(idx), latitude: latAt(northMeters: off), longitude: baseLon,
                        horizontalAccuracy: 10.0, rawSpeedMps: 2.0, speedAccuracy: 1.0, isProducedByAccessory: true
                    ),
                    inTunnel: false
                )
                if idx >= 2 {
                    XCTAssertEqual(out.speedMps, 0.0, accuracy: 1e-6)
                    XCTAssertEqual(out.source, .zeroSnapped)
                }
            }
        }

        // (6) Enter tunnel seamless switch to calibrated accessory speed (including degraded GPS branch)
        //     & (7) Exit tunnel clears queue with zero residual jump
        do {
            var resolver = SHSpeedSourceResolver()
            let true75 = 75.0 / 3.6
            let carplay86 = 86.0 / 3.6
            var north = 0.0
            var ts = 0.0

            // Learn 86/75 ratio in open sky
            for _ in 0..<8 {
                _ = resolver.resolve(
                    sample: SHRawGPSLocationSample(
                        timestamp: ts, latitude: latAt(northMeters: north), longitude: baseLon,
                        horizontalAccuracy: 5.0, rawSpeedMps: carplay86, speedAccuracy: 0.8, isProducedByAccessory: true
                    ),
                    inTunnel: false
                )
                ts += 1.0
                north += true75
            }
            XCTAssertTrue(resolver.isAccessoryRatioCalibrated)

            // (6a) Enter tunnel -> queue cleared, falls back to calibrated 75 km/h (NOT 86 km/h!)
            let tunnelOut = resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: ts, latitude: latAt(northMeters: north), longitude: baseLon,
                    horizontalAccuracy: 12.0, rawSpeedMps: carplay86, speedAccuracy: 1.0, isProducedByAccessory: true
                ),
                inTunnel: true
            )
            XCTAssertEqual(resolver.rawQueueCount, 0)
            XCTAssertEqual(tunnelOut.source, .calibratedAccessorySpeed)
            XCTAssertEqual(tunnelOut.speedMps * 3.6, 75.0, accuracy: 1.0)

            // (6b) Degraded tunnel GPS (`horizontalAccuracy = 35m`, `<= 50m`) -> MUST ALSO be calibrated to ~75 km/h
            let degradedTunnelSpeed = resolver.resolveDegradedTunnelSpeed(
                rawSpeedMps: carplay86,
                speedAccuracy: 1.5,
                horizontalAccuracy: 35.0,
                isProducedByAccessory: true
            )
            XCTAssertNotNil(degradedTunnelSpeed)
            XCTAssertEqual((degradedTunnelSpeed ?? 0.0) * 3.6, 75.0, accuracy: 1.0)

            // (7) Exit tunnel 10s & 208m later -> queue cleared, ZERO 200m cross-tunnel surge
            ts += 10.0
            north += true75 * 10.0
            let exit0 = resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: ts, latitude: latAt(northMeters: north), longitude: baseLon,
                    horizontalAccuracy: 6.0, rawSpeedMps: carplay86, speedAccuracy: 0.8, isProducedByAccessory: true
                ),
                inTunnel: false
            )
            XCTAssertEqual(resolver.rawQueueCount, 1)
            XCTAssertEqual(exit0.speedMps * 3.6, 75.0, accuracy: 1.0)

            // Next open-sky fix 1s later -> cold-start 1s step speed immediately outputs ~75 km/h
            ts += 1.0
            north += true75
            let exit1 = resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: ts, latitude: latAt(northMeters: north), longitude: baseLon,
                    horizontalAccuracy: 6.0, rawSpeedMps: carplay86, speedAccuracy: 0.8, isProducedByAccessory: true
                ),
                inTunnel: false
            )
            XCTAssertEqual(resolver.rawQueueCount, 2)
            XCTAssertEqual(exit1.source, .gpsDisplacement)
            XCTAssertEqual(exit1.speedMps * 3.6, 75.0, accuracy: 0.6)
        }

        // (8) Duplicate / backward timestamp & NaN / Inf safety
        do {
            var resolver = SHSpeedSourceResolver()
            let v15 = 15.0
            let s0 = SHRawGPSLocationSample(
                timestamp: 10.0, latitude: latAt(northMeters: 0.0), longitude: baseLon,
                horizontalAccuracy: 5.0, rawSpeedMps: v15, speedAccuracy: 0.5, isProducedByAccessory: true
            )
            let s1 = SHRawGPSLocationSample(
                timestamp: 11.0, latitude: latAt(northMeters: v15), longitude: baseLon,
                horizontalAccuracy: 5.0, rawSpeedMps: v15, speedAccuracy: 0.5, isProducedByAccessory: true
            )
            _ = resolver.resolve(sample: s0, inTunnel: false)
            let out1 = resolver.resolve(sample: s1, inTunnel: false)
            XCTAssertEqual(out1.speedMps, v15, accuracy: 0.2)

            // Duplicate timestamp (`dt == 0.0`) & backward timestamp (`dt == -2.0`) -> finite, no NaN, queue untouched
            let dupOut = resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: 11.0, latitude: latAt(northMeters: 50.0), longitude: baseLon,
                    horizontalAccuracy: 5.0, rawSpeedMps: v15, speedAccuracy: 0.5, isProducedByAccessory: true
                ),
                inTunnel: false
            )
            XCTAssertTrue(dupOut.speedMps.isFinite)
            XCTAssertEqual(dupOut.speedMps, v15, accuracy: 0.2)
            XCTAssertEqual(resolver.rawQueueCount, 2)

            let backOut = resolver.resolve(
                sample: SHRawGPSLocationSample(
                    timestamp: 9.0, latitude: latAt(northMeters: 0.0), longitude: baseLon,
                    horizontalAccuracy: 5.0, rawSpeedMps: v15, speedAccuracy: 0.5, isProducedByAccessory: true
                ),
                inTunnel: false
            )
            XCTAssertTrue(backOut.speedMps.isFinite)
            XCTAssertEqual(resolver.rawQueueCount, 2)

            // NaN / Inf coordinate, timestamp, speed, accuracy -> finite, non-negative, never corrupts state
            let nanSamples: [SHRawGPSLocationSample] = [
                SHRawGPSLocationSample(timestamp: .nan, latitude: baseLat, longitude: baseLon, horizontalAccuracy: 5.0, rawSpeedMps: 10.0, speedAccuracy: 0.5, isProducedByAccessory: true),
                SHRawGPSLocationSample(timestamp: 12.0, latitude: .nan, longitude: baseLon, horizontalAccuracy: 5.0, rawSpeedMps: 10.0, speedAccuracy: 0.5, isProducedByAccessory: true),
                SHRawGPSLocationSample(timestamp: 12.0, latitude: baseLat, longitude: .infinity, horizontalAccuracy: 5.0, rawSpeedMps: 10.0, speedAccuracy: 0.5, isProducedByAccessory: true),
                SHRawGPSLocationSample(timestamp: 12.0, latitude: latAt(northMeters: v15 * 2.0), longitude: baseLon, horizontalAccuracy: .nan, rawSpeedMps: .nan, speedAccuracy: .nan, isProducedByAccessory: true)
            ]
            for bad in nanSamples {
                let out = resolver.resolve(sample: bad, inTunnel: false)
                XCTAssertTrue(out.speedMps.isFinite)
                XCTAssertGreaterThanOrEqual(out.speedMps, 0.0)
                XCTAssertTrue(out.learnedAccessorySpeedRatio.isFinite)
            }
        }
    }

    // MARK: - v3.5.7 3D Junction Epoch Gate, Building Retry, Roundabout Fix & Full HUD Frosted Glass

    @MainActor
    func testV357Junction3DEpochBuildingRoundaboutAndTopBannerGlass() {
        // 1. Static 3D Render Epoch Gate (Bug 1A & 1C):
        //    Stale empty frame from epoch 1 finishing AFTER epoch 2 starts MUST NEVER decrement epoch 2 or stop rendering.
        do {
            let gate = SHJunction3DStaticRenderGate()
            let epoch1 = gate.beginRenderPulse(frames: 3)
            XCTAssertEqual(epoch1, 1)
            XCTAssertEqual(gate.remainingFrames, 3)

            // Render thread starts empty frame at epoch 1
            gate.recordWillRenderScene()
            let staleCompletedEpoch = gate.recordDidRenderScene()
            XCTAssertEqual(staleCompletedEpoch, epoch1)

            // Main thread commits real road subtree and bumps epoch to 2 BEFORE epoch 1's async callback lands
            let epoch2 = gate.beginRenderPulse(frames: 3)
            XCTAssertEqual(epoch2, 2)
            XCTAssertEqual(gate.remainingFrames, 3)

            // Stale epoch 1 callback arrives on MainActor -> MUST be ignored!
            let staleResult = gate.completeFrame(forEpoch: staleCompletedEpoch)
            XCTAssertFalse(staleResult.didDecrement)
            XCTAssertFalse(staleResult.shouldStopRendering)
            XCTAssertEqual(gate.remainingFrames, 3)

            // 3 valid epoch 2 frames decrement 3 -> 2 -> 1 -> 0 and stop rendering strictly on frame 3
            for expectedRemaining in [2, 1, 0] {
                gate.recordWillRenderScene()
                let doneEpoch = gate.recordDidRenderScene()
                XCTAssertEqual(doneEpoch, epoch2)
                let res = gate.completeFrame(forEpoch: doneEpoch)
                XCTAssertTrue(res.didDecrement)
                XCTAssertEqual(gate.remainingFrames, expectedRemaining)
                XCTAssertEqual(res.shouldStopRendering, expectedRemaining == 0)
            }

            // Bug 1C: Pending redraw when window == nil or bounds <= 1 is remembered until ready
            gate.markPendingWhenReady()
            XCTAssertTrue(gate.hasPendingRenderWhenReady)
            _ = gate.beginRenderPulse(frames: 3)
            XCTAssertFalse(gate.hasPendingRenderWhenReady)

            // Background pause mid-pulse clears remaining frames and remembers pending redraw for foreground resume
            gate.cancelActivePulse(markPendingIfNeeded: true)
            XCTAssertEqual(gate.remainingFrames, 0)
            XCTAssertTrue(gate.hasPendingRenderWhenReady)
        }

        // 2. Passive 3D Building Fetch State Machine:
        //    zoom < 14.8 skips without locking/counting; empty retries throttle >= 1.0s; locks on success or 6 empty retries at zoom >= 15.0.
        do {
            var sm = SHJunctionBuildingFetchStateMachine()
            let keyA = "junc-renai-01"

            // Below zoom 14.8 -> skip, do NOT lock, do NOT consume retries
            XCTAssertFalse(sm.shouldQuery(junctionKey: keyA, zoomLevel: 14.2, now: 10.0, styleLoaded: true))
            XCTAssertEqual(sm.attemptCountForKey, 0)
            XCTAssertNil(sm.succeededJunctionKey)

            // Style not loaded -> skip without locking
            XCTAssertFalse(sm.shouldQuery(junctionKey: keyA, zoomLevel: 15.5, now: 10.1, styleLoaded: false))
            XCTAssertEqual(sm.attemptCountForKey, 0)

            // Cross zoom 15.0 -> immediate query allowed; empty result does NOT lock
            XCTAssertTrue(sm.shouldQuery(junctionKey: keyA, zoomLevel: 15.2, now: 10.2, styleLoaded: true))
            sm.recordResult(junctionKey: keyA, zoomLevel: 15.2, extractedCount: 0, now: 10.2)
            XCTAssertNil(sm.succeededJunctionKey)
            XCTAssertEqual(sm.attemptCountForKey, 1)

            // Within 1.0s throttle window -> blocked
            XCTAssertFalse(sm.shouldQuery(junctionKey: keyA, zoomLevel: 15.2, now: 10.8, styleLoaded: true))

            // After 1.0s throttle -> allowed; non-empty buildings lock junction key
            XCTAssertTrue(sm.shouldQuery(junctionKey: keyA, zoomLevel: 15.4, now: 11.3, styleLoaded: true))
            sm.recordResult(junctionKey: keyA, zoomLevel: 15.4, extractedCount: 14, now: 11.3)
            XCTAssertEqual(sm.succeededJunctionKey, keyA)
            XCTAssertFalse(sm.shouldQuery(junctionKey: keyA, zoomLevel: 15.8, now: 15.0, styleLoaded: true))

            // New rural junction with zero buildings -> stops after maxRetries (6) at zoom >= 15.0
            let keyRural = "junc-rural-02"
            var t = 20.0
            for attempt in 1...6 {
                XCTAssertTrue(sm.shouldQuery(junctionKey: keyRural, zoomLevel: 15.5, now: t, styleLoaded: true))
                sm.recordResult(junctionKey: keyRural, zoomLevel: 15.5, extractedCount: 0, now: t)
                XCTAssertEqual(sm.attemptCountForKey, attempt)
                t += 1.1
            }
            XCTAssertEqual(sm.succeededJunctionKey, keyRural)
            XCTAssertFalse(sm.shouldQuery(junctionKey: keyRural, zoomLevel: 16.0, now: t + 5.0, styleLoaded: true))
        }

        // 3. Roundabout Step 4B rollback trim (`roadForm == 1` 128° / >= 18m guard vs general fork 85° invariance):
        do {
            // Left-curving circular arc of radius 14m starting along +Y (0, 1) over 0° -> 135° (~33m total arc)
            let radius: CGFloat = 14.0
            var arcPts: [CGPoint] = []
            for deg in stride(from: 0.0, through: 135.0, by: 9.0) {
                let rad = deg * .pi / 180.0
                let x = -radius * (1.0 - CGFloat(cos(rad)))
                let y = radius * CGFloat(sin(rad))
                arcPts.append(CGPoint(x: x, y: y))
            }

            let generalTrim = SHJunction3DMath.trimCompetingForkRollbackCount(
                points: arcPts,
                forkTangentX: 0.0,
                forkTangentY: 1.0,
                isRoundaboutBranch: false
            )
            let roundaboutTrim = SHJunction3DMath.trimCompetingForkRollbackCount(
                points: arcPts,
                forkTangentX: 0.0,
                forkTangentY: 1.0,
                isRoundaboutBranch: true
            )
            let generalCum = SHJunction3DMath.cumulativeArcLengths(Array(arcPts.prefix(generalTrim)))
            let roundaboutCum = SHJunction3DMath.cumulativeArcLengths(Array(arcPts.prefix(roundaboutTrim)))
            let generalLen = generalCum.last ?? 0.0
            let roundaboutLen = roundaboutCum.last ?? 0.0

            // Non-roundabout branch MUST still cut strictly near 85° (preserving E02/E06/E08 behavior)
            XCTAssertLessThan(generalTrim, arcPts.count)
            XCTAssertLessThan(generalLen, 22.0)
            // Roundabout ring branch MUST retain >= 18m smooth arc without collapsing into a short flat stub
            XCTAssertGreaterThan(roundaboutTrim, generalTrim)
            XCTAssertGreaterThanOrEqual(roundaboutLen, 18.0)

            // Tighter ring reaching 128° early (~12m) MUST invoke the >= 18m minimum arc protection up to 140°
            var tightArc: [CGPoint] = []
            let tightR: CGFloat = 9.0
            for deg in stride(from: 0.0, through: 138.0, by: 6.0) {
                let rad = deg * .pi / 180.0
                tightArc.append(CGPoint(x: -tightR * (1.0 - CGFloat(cos(rad))), y: tightR * CGFloat(sin(rad))))
            }
            let tightTrim = SHJunction3DMath.trimCompetingForkRollbackCount(
                points: tightArc,
                forkTangentX: 0.0,
                forkTangentY: 1.0,
                isRoundaboutBranch: true
            )
            let tightLen = SHJunction3DMath.cumulativeArcLengths(Array(tightArc.prefix(tightTrim))).last ?? 0.0
            XCTAssertGreaterThanOrEqual(tightLen, 18.0)
        }

        // 4. Roundabout label blue-dot attribution & lateral anti-reversal (Ren'ai Roundabout scenario):
        //    Active route enters short `仁愛敦南圓環` (`roadForm == 1`) then exits RIGHT onto `敦化南路一段` (`roadForm == 5`)
        //    within <= 40m; competing left branch is `仁愛敦南圓環` (`roadForm == 1`).
        //    Blue dot `●` MUST label `敦化南路一段` on the RIGHT exit side; `仁愛敦南圓環` MUST be secondary (no blue dot) on LEFT.
        do {
            let viewSize = CGSize(width: 360, height: 220)
            let activePts: [CGPoint] = [
                CGPoint(x: 0, y: -55),
                CGPoint(x: 0, y: 0),
                CGPoint(x: 3, y: 10),
                CGPoint(x: 16, y: 34),
                CGPoint(x: 30, y: 58)
            ]
            let approachSeg = SHJunctionLocalSegment(
                id: 901, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
                isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
                roadName: "仁愛路四段",
                points: [CGPoint(x: 0, y: -55), CGPoint(x: 0, y: 0)],
                localZ: [0, 0],
                roadForm: 0, baseTier: 0
            )
            let activeRingSeg = SHJunctionLocalSegment(
                id: 902, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
                isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
                roadName: "仁愛敦南圓環",
                points: [CGPoint(x: 0, y: 0), CGPoint(x: 3, y: 10)],
                localZ: [0, 0],
                roadForm: 1, baseTier: 0
            )
            let activeExitSeg = SHJunctionLocalSegment(
                id: 903, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
                isOnActiveRoute: true, isCompetingFork: false, isOtherVerticalLayer: false,
                roadName: "敦化南路一段",
                points: [CGPoint(x: 3, y: 10), CGPoint(x: 16, y: 34), CGPoint(x: 30, y: 58)],
                localZ: [0, 0, 0],
                roadForm: 5, baseTier: 0
            )
            let leftRingCompeting = SHJunctionLocalSegment(
                id: 251412, frc: 2, widthDecimeters: 3, isElevated: false, isRamp: false, isTunnel: false,
                isOnActiveRoute: false, isCompetingFork: true, isOtherVerticalLayer: false,
                roadName: "仁愛敦南圓環",
                points: [CGPoint(x: 0, y: 0), CGPoint(x: -6, y: 14), CGPoint(x: -18, y: 28), CGPoint(x: -32, y: 38)],
                localZ: [0, 0, 0, 0],
                roadForm: 1, baseTier: 0
            )
            let rightCompeting = SHJunctionLocalSegment(
                id: 14869, frc: 2, widthDecimeters: 2, isElevated: false, isRamp: false, isTunnel: false,
                isOnActiveRoute: false, isCompetingFork: true, isOtherVerticalLayer: false,
                roadName: "敦化南路一段",
                points: [CGPoint(x: 1, y: 0), CGPoint(x: 14, y: 18), CGPoint(x: 28, y: 36)],
                localZ: [0, 0, 0],
                roadForm: 5, baseTier: 0
            )
            let renaiGeom = SHJunctionLocalGeometry(
                radiusMeters: 95,
                approachHeadingDegrees: 0,
                segments: [approachSeg, activeRingSeg, activeExitSeg, leftRingCompeting, rightCompeting],
                activeRoutePoints: activePts,
                forkPoints: [CGPoint(x: 0, y: 0)],
                activeRouteZ: [0, 0, 0, 0, 0]
            )
            let renaiPayload = SHJunctionFallbackPayload(
                junctionKey: "renai-roundabout-test",
                maneuver: .enterRoundabout,
                roadName: "仁愛敦南圓環",
                signpostText: nil,
                signpostBoardStyle: 0,
                laneCount: 3,
                recommendedLaneMask: 0b100,
                laneArrowMasks: [0x02, 0x02, 0x08],
                geometry: renaiGeom
            )
            let labels = SHJunction3DMath.computeProjectedRoadLabels(
                payload: renaiPayload,
                geometry: renaiGeom,
                viewSize: viewSize,
                isLandscape: false,
                hasBottomLeftBadge: true,
                laneCount: 3
            )
            let primary = labels.first { $0.isPrimaryRoute }
            let secondary = labels.first { !$0.isPrimaryRoute }
            XCTAssertEqual(primary?.text, "敦化南路一段")
            XCTAssertNotNil(primary)
            if let primary {
                // Must lie on the right exit side, never pushed to the left roundabout stub
                XCTAssertGreaterThan(primary.position.x, viewSize.width * 0.48)
            }
            XCTAssertEqual(secondary?.text, "仁愛敦南圓環")
            if let secondary {
                XCTAssertFalse(secondary.isPrimaryRoute)
                XCTAssertLessThan(secondary.position.x, viewSize.width * 0.50)
            }
        }

        // 5. TopBannerPalette Light / Dark / Red-Overspeed contrast + 0 Hz transition-only flag on NavSessionController:
        do {
            let lightNormal = TopBannerPalette.resolve(effectiveDarkMapMode: false, isRedOverspeed: false)
            XCTAssertTrue(lightNormal.isDarkText)
            XCTAssertFalse(lightNormal.usesLightForeground)
            XCTAssertEqual(lightNormal.primaryTextHex, "#0F172A")

            let darkNormal = TopBannerPalette.resolve(effectiveDarkMapMode: true, isRedOverspeed: false)
            XCTAssertFalse(darkNormal.isDarkText)
            XCTAssertTrue(darkNormal.usesLightForeground)
            XCTAssertEqual(darkNormal.primaryTextHex, "#FFFFFF")

            // Light Glacier White + Red Overspeed MUST force crisp white foreground (NEVER dark text on red!)
            let lightRedOverspeed = TopBannerPalette.resolve(effectiveDarkMapMode: false, isRedOverspeed: true)
            XCTAssertFalse(lightRedOverspeed.isDarkText)
            XCTAssertTrue(lightRedOverspeed.usesLightForeground)
            XCTAssertEqual(lightRedOverspeed.primaryTextHex, "#FFFFFF")

            // Verify 0 Hz transition-only writes on NavSessionController.isTopBannerRedOverspeedActive
            let container = ShioriDataContainerFactory.makePreviewContainer()
            let nav = NavSessionController.makePreviewController(modelContainer: container)
            nav.themeManager.enableOverspeedWarning = true
            nav.themeManager.overspeedToleranceKmh = 10

            let cam60 = SHSpeedCameraAlert(
                id: 777,
                coordinate: CLLocationCoordinate2D(latitude: 25.0339, longitude: 121.5644),
                distanceMeters: 120.0,
                speedLimitKmh: 60,
                cameraType: .fixedSpeed
            )
            nav.approachingCameras = [cam60]
            nav.currentSpeedKmh = 55.0
            XCTAssertFalse(nav.syncTopBannerRedOverspeedState())
            XCTAssertFalse(nav.isTopBannerRedOverspeedActive)

            // Steady sub-threshold speed ticks -> 0 writes (0 Hz redraws!)
            for spd in [58.0, 62.0, 68.0, 70.0] {
                nav.currentSpeedKmh = spd
                XCTAssertFalse(nav.syncTopBannerRedOverspeedState())
                XCTAssertFalse(nav.isTopBannerRedOverspeedActive)
            }

            // Cross above 60 + 10 tolerance within TTA <= 10s -> flips ONCE to true
            nav.currentSpeedKmh = 78.0
            XCTAssertTrue(nav.syncTopBannerRedOverspeedState())
            XCTAssertTrue(nav.isTopBannerRedOverspeedActive)

            // Steady overspeed ticks -> 0 redundant writes!
            for spd in [79.0, 82.0, 85.0] {
                nav.currentSpeedKmh = spd
                XCTAssertFalse(nav.syncTopBannerRedOverspeedState())
                XCTAssertTrue(nav.isTopBannerRedOverspeedActive)
            }

            // Decelerate back within grace -> flips ONCE back to false
            nav.currentSpeedKmh = 64.0
            XCTAssertTrue(nav.syncTopBannerRedOverspeedState())
            XCTAssertFalse(nav.isTopBannerRedOverspeedActive)
            XCTAssertFalse(nav.syncTopBannerRedOverspeedState())

            // Pure helper check for Section Speed end-gate overspeed
            let hotZone = SHSectionSpeedZoneState(
                startCameraID: 9001,
                endCameraID: 9002,
                speedLimitKmh: 70,
                zoneLengthMeters: 1200,
                roadName: "自強隧道",
                traveledMeters: 1050.0,
                elapsedSeconds: 44.0,
                averageSpeedKmh: 86.0,
                remainingMeters: 150.0,
                recommendedExactSpeedKmh: 60,
                coordinate: CLLocationCoordinate2D(latitude: 25.090, longitude: 121.555)
            )
            XCTAssertTrue(
                NavSessionController.computeTopBannerRedOverspeedActive(
                    enableOverspeedWarning: true,
                    currentSpeedKmh: 80.0,
                    toleranceKmh: 10,
                    approachingCameras: [],
                    activeSectionZone: hotZone
                )
            )
            XCTAssertFalse(
                NavSessionController.computeTopBannerRedOverspeedActive(
                    enableOverspeedWarning: false,
                    currentSpeedKmh: 80.0,
                    toleranceKmh: 10,
                    approachingCameras: [],
                    activeSectionZone: hotZone
                )
            )
        }
    }

    /// v3.5.12: Regression coverage for tightened `primaryForkPoint` (`<= 12m`), multi-window `turnAngleDegreesAtFork`,
    /// `isExplicitTurnManeuver` guard, adaptive landscape vertical FOV (`effectiveVerticalFovDegrees`),
    /// and sight-triangle (`exitLocalXY`) inner-corner building culling.
    func testV3512Junction3DMultiWindowTurnAdaptiveFovSightTriangleAndExplicitManeuver() {
        // 1. primaryForkPoint <= 12m threshold
        XCTAssertEqual(SHJunction3DMath.primaryForkPoint(in: [CGPoint(x: 0, y: -15)]), .zero)
        XCTAssertEqual(SHJunction3DMath.primaryForkPoint(in: [CGPoint(x: 0, y: -10)]), CGPoint(x: 0, y: -10))

        // 2. Multi-window turnAngleDegreesAtFork catches delayed 90° turn past a 20m median crossing
        let delayedTurnPts: [CGPoint] = [
            CGPoint(x: 0, y: -40),
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0, y: 20),
            CGPoint(x: -40, y: 20)
        ]
        let delayedCum = SHJunction3DMath.cumulativeArcLengths(delayedTurnPts)
        let delayedAngle = SHJunction3DMath.turnAngleDegreesAtFork(points: delayedTurnPts, cumulativeLengths: delayedCum, sFork: 40.0)
        XCTAssertGreaterThanOrEqual(delayedAngle, 85.0)

        // 3. isExplicitTurnManeuver classification & camera framing override
        XCTAssertTrue(SHJunction3DMath.isExplicitTurnManeuver(.turnLeft))
        XCTAssertTrue(SHJunction3DMath.isExplicitTurnManeuver(.turnRight))
        XCTAssertTrue(SHJunction3DMath.isExplicitTurnManeuver(.sharpLeft))
        XCTAssertTrue(SHJunction3DMath.isExplicitTurnManeuver(.sharpRight))
        XCTAssertTrue(SHJunction3DMath.isExplicitTurnManeuver(.uTurn))
        XCTAssertTrue(SHJunction3DMath.isExplicitTurnManeuver(.twoStageLeftTurn))
        XCTAssertFalse(SHJunction3DMath.isExplicitTurnManeuver(.keepLeft))
        XCTAssertFalse(SHJunction3DMath.isExplicitTurnManeuver(.keepRight))
        XCTAssertFalse(SHJunction3DMath.isExplicitTurnManeuver(.straight))

        let straightPts: [CGPoint] = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)]
        let straightZ: [Float] = [0.0, 0.0, 0.0]
        let explicitTurnPose = SHJunction3DMath.computeFirstPersonCameraPose(
            activeRoutePoints: straightPts,
            activeRouteZ: straightZ,
            forkPoints: [CGPoint(x: 0, y: 0)],
            userLocalPoint: nil,
            overheadCandidates: [],
            isExplicitTurnManeuver: true
        )
        XCTAssertGreaterThan(explicitTurnPose.eyeZ, 12.0)

        // 4. Adaptive vertical FOV for wide landscape cards vs portrait cards
        let wideFov = SHJunction3DMath.effectiveVerticalFovDegrees(for: CGSize(width: 420, height: 180))
        XCTAssertGreaterThanOrEqual(wideFov, 30.0)
        XCTAssertLessThanOrEqual(wideFov, 54.0)
        let tallFov = SHJunction3DMath.effectiveVerticalFovDegrees(for: CGSize(width: 240, height: 260))
        XCTAssertEqual(tallFov, SHJunction3DMath.defaultCameraFovDegrees, accuracy: 1e-4)

        // 5. Sight-triangle inner-corner building culling when `exitLocalXY` is provided
        let innerCornerBuilding = SHJunctionLocalBuilding(
            id: 9901,
            footprint: [
                CGPoint(x: 12, y: -12),
                CGPoint(x: 20, y: -12),
                CGPoint(x: 20, y: -4),
                CGPoint(x: 12, y: -4)
            ],
            centroid: CGPoint(x: 16, y: -8),
            heightMeters: 18.0,
            minHeightMeters: 0.0
        )
        let visWithExit = SHJunction3DMath.evaluateBuildingVisibility(
            building: innerCornerBuilding,
            activeRoutePoints: [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0)],
            cameraLocalXY: CGPoint(x: 0, y: -30),
            forkLocalXY: CGPoint(x: 0, y: 0),
            isDark: true,
            exitLocalXY: CGPoint(x: 36, y: 0)
        )
        XCTAssertEqual(visWithExit, .culled)

        // 6. Build 66: resolveForkLaneLayout(explicitExitLanes:) splits 6 -> 3 + 3 when recMask is empty (#099 Bailing Bridge)
        let split6To3 = SHJunction3DMath.resolveForkLaneLayout(
            approachLaneCount: 6,
            recommendedLaneMask: 0,
            hasForwardCompetingFork: true,
            competingSide: 1.0,
            competingInferredLanes: 2,
            activePostForkIsRamp: false,
            explicitExitLanes: 3
        )
        XCTAssertTrue(split6To3.isSplit)
        XCTAssertEqual(split6To3.exitLanes, 3)
        XCTAssertEqual(split6To3.competingLanes, 3)
        XCTAssertEqual(split6To3.exitWidth + split6To3.competingWidth, split6To3.approachWidth, accuracy: 1e-4)

        // 7. Build 66: buildHermiteAlignedBranch glides monotonically from lane-aligned start onto downstream OSM without double-shift
        let baseBranchPts: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: -1.5, y: 12),
            CGPoint(x: -4.0, y: 24),
            CGPoint(x: -6.0, y: 40)
        ]
        let baseBranchZ: [Float] = [0.0, 0.0, 0.0, 0.0]
        let startLat: Float = -3.55
        let aligned = SHJunction3DMath.buildHermiteAlignedBranch(
            basePoints: baseBranchPts,
            baseZ: baseBranchZ,
            forkPos: CGPoint(x: 0, y: 0),
            forkZ: 0.0,
            rFork: (rx: 1.0, ry: 0.0),
            startLat: startLat,
            sideSign: -1.0,
            blendCap: 28.0,
            skipResidual: false
        )
        XCTAssertEqual(aligned.points.count, baseBranchPts.count)
        // Start point must anchor exactly at forkPos + rFork * startLat = (-3.55, 0)
        XCTAssertEqual(Double(aligned.points[0].x), Double(startLat), accuracy: 1e-3)
        XCTAssertEqual(Double(aligned.points[0].y), 0.0, accuracy: 1e-3)
        // Downstream tail (osmLatAtJoin already >= |startLat|*0.85) must have zero residual double-shift
        XCTAssertEqual(Double(aligned.points.last!.x), -6.0, accuracy: 0.15)
        // Monotonic forward Y progression
        for i in 1..<aligned.points.count {
            XCTAssertGreaterThan(aligned.points[i].y, aligned.points[i - 1].y)
        }
    }

    func testV3513Build67PavementArrowsGradeSeparationAndSolidPlaza() {
        // 1. Pure 3D vector pavement arrows: forward +Y (SceneKit -Z) and 3km+ route (sFork > 3000m)
        let longRoutePts: [CGPoint] = [
            CGPoint(x: 0, y: -3200),
            CGPoint(x: 0, y: -100),
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0, y: 80)
        ]
        let longRouteZ: [Float] = [0.0, 0.0, 0.0, 0.0]
        let builtArrows = SHJunction3DMath.buildPavementLaneArrowVertices(
            points: longRoutePts,
            zValues: longRouteZ,
            lanes: 2,
            recommendedLaneMask: 0b10,
            arrowMasks: [0x02, 0x02],
            sCam: 0.0, // stale/unfilleted sCam should be overridden by projecting camXY
            stopS: 3196.0,
            isDark: true,
            camXY: CGPoint(x: 0, y: -34)
        )
        XCTAssertGreaterThan(builtArrows.arrowCount, 0)
        XCTAssertFalse(builtArrows.vertices.isEmpty)
        XCTAssertEqual(builtArrows.colors.count, builtArrows.vertices.count * 4)
        // Arrowhead tip is at local +Y (SceneKit -Z), so min SceneKit z must be further forward than stem base
        let minSceneZ = builtArrows.vertices.map(\.z).min() ?? 0.0
        let maxSceneZ = builtArrows.vertices.map(\.z).max() ?? 0.0
        XCTAssertGreaterThan(maxSceneZ - minSceneZ, 3.0)
        // Arrow vertices must sit at pavementArrowZOffsetMeters (+0.125m)
        for v in builtArrows.vertices {
            XCTAssertEqual(v.y, SHJunction3DMath.pavementArrowZOffsetMeters, accuracy: 1e-3)
        }

        // 2. Overpass grade separation: crossing elevated bridge lifts >= +5.8m, parallel opposing bridge stays at original Z
        let primaryPts = [CGPoint(x: 0, y: -50), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 50)]
        let primaryZ: [Float] = [6.0, 6.0, 6.0]
        let primaryCum = SHJunction3DMath.cumulativeArcLengths(primaryPts)
        let primaryDeck = SHJunction3DMath.PrimaryDeckProfile(
            id: "active",
            points: primaryPts,
            zValues: primaryZ,
            cum: primaryCum,
            widths: [10.65, 10.65, 10.65],
            maxW: 10.65
        )

        let crossingPts = [CGPoint(x: -40, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)]
        var crossingZ: [Float] = [6.0, 6.0, 6.0]
        let crossingCum = SHJunction3DMath.cumulativeArcLengths(crossingPts)
        let didLiftCrossing = SHJunction3DMath.applyOverpassGradeSeparation(
            points: crossingPts,
            zValues: &crossingZ,
            cumulativeLengths: crossingCum,
            widths: [7.1, 7.1, 7.1],
            maxWidth: 7.1,
            primaryDecks: [primaryDeck],
            isConnectedChain: false
        )
        XCTAssertTrue(didLiftCrossing)
        XCTAssertGreaterThanOrEqual(crossingZ[1] - 6.0, SHJunction3DMath.minBridgeClearanceMeters)

        let parallelPts = [CGPoint(x: 12, y: -50), CGPoint(x: 12, y: 0), CGPoint(x: 12, y: 50)]
        var parallelZ: [Float] = [6.0, 6.0, 6.0]
        let parallelCum = SHJunction3DMath.cumulativeArcLengths(parallelPts)
        let didLiftParallel = SHJunction3DMath.applyOverpassGradeSeparation(
            points: parallelPts,
            zValues: &parallelZ,
            cumulativeLengths: parallelCum,
            widths: [10.65, 10.65, 10.65],
            maxWidth: 10.65,
            primaryDecks: [primaryDeck],
            isConnectedChain: true
        )
        XCTAssertFalse(didLiftParallel)
        XCTAssertEqual(parallelZ[1], 6.0, accuracy: 1e-4)

        // 3. Compound Solid Intersection Plaza: activates on divided boulevard crossroad, skipped on roundabout / Y-split / shallow ramp
        let rawPts = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)]
        let rawZ: [Float] = [0.0, 0.0, 0.0]
        let rawCum = SHJunction3DMath.cumulativeArcLengths(rawPts)
        let activeW: [Float] = [7.1, 7.1, 7.1]

        let oppBoulevardPts = [CGPoint(x: -10, y: 60), CGPoint(x: -10, y: 0), CGPoint(x: -10, y: -60)]
        let crossStreetPts = [CGPoint(x: -40, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)]
        let ribbons: [SHJunction3DMath.CompoundSolidPlazaRibbon] = [
            SHJunction3DMath.CompoundSolidPlazaRibbon(
                id: "act", points: rawPts, zValues: rawZ, cum: rawCum, widths: activeW, maxW: 7.1, isAct: true
            ),
            SHJunction3DMath.CompoundSolidPlazaRibbon(
                id: "opp", points: oppBoulevardPts, zValues: [0, 0, 0],
                cum: SHJunction3DMath.cumulativeArcLengths(oppBoulevardPts), widths: nil, maxW: 7.1, isAct: false
            ),
            SHJunction3DMath.CompoundSolidPlazaRibbon(
                id: "cross", points: crossStreetPts, zValues: [0, 0, 0],
                cum: SHJunction3DMath.cumulativeArcLengths(crossStreetPts), widths: nil, maxW: 10.65, isAct: false
            )
        ]

        let plaza = SHJunction3DMath.buildCompoundSolidPlaza(
            forkPoints: [CGPoint(x: 0, y: 0)],
            forkAnchor: CGPoint(x: 0, y: 0),
            forkZ: 0.0,
            isForkLocallyElevated: false,
            canSplit: false,
            isSplit: false,
            isRoundaboutManeuver: false,
            rawTurnDeg: 0.0,
            maneuver: .straight,
            rawRoutePts: rawPts,
            rawRouteZ: rawZ,
            rawRouteCum: rawCum,
            rawSFork: 60.0,
            renderRoutePts: rawPts,
            renderRouteZ: rawZ,
            renderRouteCum: rawCum,
            renderSFork: 60.0,
            renderActiveWidths: activeW,
            approachWidth: 7.1,
            ribbons: ribbons
        )
        XCTAssertNotNil(plaza)
        XCTAssertEqual(plaza?.quad.count, 4)

        let plazaRoundabout = SHJunction3DMath.buildCompoundSolidPlaza(
            forkPoints: [CGPoint(x: 0, y: 0)],
            forkAnchor: CGPoint(x: 0, y: 0),
            forkZ: 0.0,
            isForkLocallyElevated: false,
            canSplit: false,
            isSplit: false,
            isRoundaboutManeuver: true,
            rawTurnDeg: 45.0,
            maneuver: .enterRoundabout,
            rawRoutePts: rawPts,
            rawRouteZ: rawZ,
            rawRouteCum: rawCum,
            rawSFork: 60.0,
            renderRoutePts: rawPts,
            renderRouteZ: rawZ,
            renderRouteCum: rawCum,
            renderSFork: 60.0,
            renderActiveWidths: activeW,
            approachWidth: 7.1,
            ribbons: ribbons
        )
        XCTAssertNil(plazaRoundabout)

        let plazaSplit = SHJunction3DMath.buildCompoundSolidPlaza(
            forkPoints: [CGPoint(x: 0, y: 0)],
            forkAnchor: CGPoint(x: 0, y: 0),
            forkZ: 0.0,
            isForkLocallyElevated: false,
            canSplit: true,
            isSplit: true,
            isRoundaboutManeuver: false,
            rawTurnDeg: 15.0,
            maneuver: .enterRamp,
            rawRoutePts: rawPts,
            rawRouteZ: rawZ,
            rawRouteCum: rawCum,
            rawSFork: 60.0,
            renderRoutePts: rawPts,
            renderRouteZ: rawZ,
            renderRouteCum: rawCum,
            renderSFork: 60.0,
            renderActiveWidths: activeW,
            approachWidth: 7.1,
            ribbons: ribbons
        )
        XCTAssertNil(plazaSplit)
    }

    func testV3514NineModulesWindowRoundaboutSingleLaneAndCurbQuad() {
        // 1. Module 1: extractLocalManeuverWindow slices long 500m route around forkAnchor
        var longPts: [CGPoint] = []
        var longZ: [Float] = []
        for i in 0...50 {
            longPts.append(CGPoint(x: 0, y: CGFloat(-250 + i * 10)))
            longZ.append(0.0)
        }
        let win = SHJunction3DMath.extractLocalManeuverWindow(
            rawPts: longPts, rawZ: longZ, forkAnchor: CGPoint(x: 0, y: 0), hasNearbyRoundabout: false
        )
        XCTAssertGreaterThanOrEqual(win.points.count, 2)
        XCTAssertEqual(win.winStartS, 155.0, accuracy: 2.0)
        XCTAssertEqual(win.winEndS, 405.0, accuracy: 2.0)

        // 2. Module 6: pickSinglePhysicalLaneIndex & singlePhysicalLaneOffset never straddle even-lane center divider
        let idxStraight4 = SHJunction3DMath.pickSinglePhysicalLaneIndex(
            laneCount: 4, recommendedLaneMask: 0, arrowMasks: nil, turnBiasSign: 0.0
        )
        let off4 = SHJunction3DMath.singlePhysicalLaneOffset(laneCount: 4, laneIdx: idxStraight4, roadWidth: 14.2)
        XCTAssertGreaterThan(abs(off4), 1.5) // must be at ±1.775m, never 0.0m divider!
        let idxLeft4 = SHJunction3DMath.pickSinglePhysicalLaneIndex(
            laneCount: 4, recommendedLaneMask: 0, arrowMasks: [0x20, 0x02, 0x02, 0x08], turnBiasSign: -1.0
        )
        XCTAssertEqual(idxLeft4, 0)

        // 3. Module 5: ensureConvexCCWQuad + insetConvexCCWQuad
        let cwQuad = [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 20), CGPoint(x: 20, y: 20), CGPoint(x: 20, y: 0)]
        let ccw = SHJunction3DMath.ensureConvexCCWQuad(cwQuad)
        XCTAssertNotNil(ccw)
        let inset = ccw.flatMap { SHJunction3DMath.insetConvexCCWQuad($0, inset: 1.0) }
        XCTAssertNotNil(inset)
        XCTAssertEqual(inset?.count, 4)

        // 4. Module 7: guidanceBandPts suppresses overlapping pavement arrows directly beneath cyan ribbon
        let straightPts = [CGPoint(x: 0, y: -60), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)]
        let straightZ: [Float] = [0.0, 0.0, 0.0]
        let noBand = SHJunction3DMath.buildPavementLaneArrowVertices(
            points: straightPts, zValues: straightZ, lanes: 2, recommendedLaneMask: 0b11,
            arrowMasks: [0x02, 0x02], sCam: 30.0, stopS: 56.0, isDark: true,
            camXY: CGPoint(x: 0, y: -30), guidanceBandPts: nil
        )
        let withBand = SHJunction3DMath.buildPavementLaneArrowVertices(
            points: straightPts, zValues: straightZ, lanes: 2, recommendedLaneMask: 0b11,
            arrowMasks: [0x02, 0x02], sCam: 30.0, stopS: 56.0, isDark: true,
            camXY: CGPoint(x: 0, y: -30),
            guidanceBandPts: [CGPoint(x: 1.775, y: -60), CGPoint(x: 1.775, y: 60)],
            guidanceHalfClear: 1.25
        )
        XCTAssertGreaterThan(noBand.arrowCount, withBand.arrowCount)

        // 5. Module 8: evaluateBuildingVisibility culls buildings overlapping roadClearCorridors
        let sideBld = SHJunctionLocalBuilding(
            id: 9902,
            footprint: [CGPoint(x: 18, y: -2), CGPoint(x: 24, y: -2), CGPoint(x: 24, y: 4), CGPoint(x: 18, y: 4)],
            centroid: CGPoint(x: 21, y: 1),
            heightMeters: 15.0,
            minHeightMeters: 0.0
        )
        let visCulled = SHJunction3DMath.evaluateBuildingVisibility(
            building: sideBld,
            activeRoutePoints: straightPts,
            cameraLocalXY: CGPoint(x: 0, y: -30),
            forkLocalXY: CGPoint(x: 0, y: 0),
            isDark: true,
            exitLocalXY: nil,
            roadClearCorridors: [(points: [CGPoint(x: 20, y: -40), CGPoint(x: 20, y: 40)], halfWidth: 3.55)]
        )
        XCTAssertEqual(visCulled, .culled)
    }

    func testV3514WiredPipelinesRoundaboutTurnAnd13CharLabels() {
        // 1. Roundabout panoramic camera pose (eyeZ >= 18.0) via maneuver: .enterRoundabout
        var ringPts: [CGPoint] = []
        for i in 0...16 {
            let ang = Double(i) * (2.0 * .pi / 16.0)
            ringPts.append(CGPoint(x: 20.0 * cos(ang), y: 20.0 + 20.0 * sin(ang)))
        }
        let ringSeg = SHJunctionLocalSegment(
            points: ringPts,
            localZ: Array(repeating: 0.0, count: ringPts.count),
            frc: 3,
            roadForm: 1,
            laneCount: 2,
            widthDecimeters: 71,
            isRamp: false,
            isElevated: false,
            isTunnel: false,
            isOnActiveRoute: true,
            isCompetingFork: false,
            isOtherVerticalLayer: false,
            baseTier: 0,
            roadName: "仁愛圓環"
        )
        let rbRoutePts = [CGPoint(x: 0, y: -50), CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 20), CGPoint(x: 0, y: 40), CGPoint(x: 0, y: 90)]
        let rbGeom = SHJunctionLocalGeometry(
            activeRoutePoints: rbRoutePts,
            activeRouteZ: Array(repeating: 0.0, count: rbRoutePts.count),
            forkPoints: [CGPoint(x: 0, y: 0)],
            segments: [ringSeg]
        )
        let rbPose = SHJunction3DMath.computeFirstPersonCameraPose(
            geometry: rbGeom,
            userLocalPoint: nil,
            maneuver: .enterRoundabout
        )
        XCTAssertGreaterThanOrEqual(rbPose.eyeZ, 18.0)

        // 2. 90-degree planar turn: signedTurnDegreesAtFork & single-physical-lane offset never straddles x=0 on 4-lane road
        let turnPts = [CGPoint(x: 0, y: -40), CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)]
        let turnCum = SHJunction3DMath.cumulativeArcLengths(turnPts)
        let signedDeg = SHJunction3DMath.signedTurnDegreesAtFork(points: turnPts, cumulativeLengths: turnCum, sFork: 40.0)
        XCTAssertGreaterThan(abs(signedDeg), 45.0)
        let idx4 = SHJunction3DMath.pickSinglePhysicalLaneIndex(laneCount: 4, recommendedLaneMask: 0, arrowMasks: nil, turnBiasSign: 1.0)
        let lat4 = SHJunction3DMath.singlePhysicalLaneOffset(laneCount: 4, laneIdx: idx4, roadWidth: 4.0 * 3.55)
        XCTAssertGreaterThan(abs(lat4), 1.0)

        // 3. 13-char Taiwanese alley road label is not truncated; 14+ chars truncates to 12 + "…"
        let alley13 = "民權東路三段191巷31弄"
        let alley14 = "民權東路三段191巷31弄號"
        XCTAssertEqual(alley13.count, 13)
        XCTAssertEqual(alley14.count, 14)
        let straightGeom = SHJunctionLocalGeometry(
            activeRoutePoints: [CGPoint(x: 0, y: -50), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)],
            activeRouteZ: [0, 0, 0],
            forkPoints: [CGPoint(x: 0, y: 0)],
            segments: [
                SHJunctionLocalSegment(
                    points: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)],
                    localZ: [0, 0],
                    frc: 4,
                    roadForm: 0,
                    laneCount: 2,
                    widthDecimeters: 71,
                    isRamp: false,
                    isElevated: false,
                    isTunnel: false,
                    isOnActiveRoute: true,
                    isCompetingFork: false,
                    isOtherVerticalLayer: false,
                    baseTier: 0,
                    roadName: alley13
                )
            ]
        )
        let payload13 = SHJunctionFallbackPayload(
            maneuver: .turnRight,
            distanceMeters: 40,
            roadName: alley13,
            laneCount: 2,
            recommendedLaneMask: 0b10
        )
        let labels13 = SHJunction3DMath.computeProjectedRoadLabels(
            payload: payload13,
            geometry: straightGeom,
            viewSize: CGSize(width: 390, height: 240),
            isLandscape: false,
            hasBottomLeftBadge: false,
            laneCount: 2
        )
        if let primary = labels13.first(where: { $0.isPrimaryRoute }) {
            XCTAssertEqual(primary.text, alley13)
        }
    }

    func testV3513Build67TwoWayDoubleYellowAndDirectionalFlowArrows() {
        // 1. Undivided two-way layouts: 1+1, 2+2, and shared alley
        let two11 = SHJunction3DMath.resolveUndividedTwoWayLayout(dirLanesIn: 1, isSharedAlley: false)
        XCTAssertTrue(two11.isDividedCenter)
        XCTAssertEqual(two11.fwdLanes, 1)
        XCTAssertEqual(two11.oppLanes, 1)
        XCTAssertEqual(two11.totalLanes, 2)
        XCTAssertEqual(two11.laneW, 3.20, accuracy: 0.001)
        XCTAssertEqual(two11.yellowCenterLat ?? -99, 0.0, accuracy: 0.001)

        let two22 = SHJunction3DMath.resolveUndividedTwoWayLayout(dirLanesIn: 2, isSharedAlley: false)
        XCTAssertTrue(two22.isDividedCenter)
        XCTAssertEqual(two22.fwdLanes, 2)
        XCTAssertEqual(two22.oppLanes, 2)
        XCTAssertEqual(two22.totalLanes, 4)
        XCTAssertEqual(two22.laneW, 3.05, accuracy: 0.001)
        XCTAssertEqual(two22.yellowCenterLat ?? -99, 0.0, accuracy: 0.001)

        let alley = SHJunction3DMath.resolveUndividedTwoWayLayout(dirLanesIn: 1, isSharedAlley: true)
        XCTAssertFalse(alley.isDividedCenter)
        XCTAssertEqual(alley.totalLanes, 1)
        XCTAssertEqual(alley.totalWidth, 4.10, accuracy: 0.001)
        XCTAssertNil(alley.yellowCenterLat)

        // 2. forwardPhysicalLaneCenterOnDeck: both left-turn (lane 0) and right-turn (lane 1) stay strictly on +R side of yellowCenterLat
        let leftTurnLat = SHJunction3DMath.forwardPhysicalLaneCenterOnDeck(fwdLaneIdx: 0, fwdLanes: 2, deckWidth: two22.totalWidth, twoWaySpec: two22)
        let rightTurnLat = SHJunction3DMath.forwardPhysicalLaneCenterOnDeck(fwdLaneIdx: 1, fwdLanes: 2, deckWidth: two22.totalWidth, twoWaySpec: two22)
        XCTAssertGreaterThan(leftTurnLat, two22.yellowCenterLat ?? 0.0)
        XCTAssertGreaterThan(rightTurnLat, leftTurnLat)

        // 3. onewayFlags == 2 reverse normalization flips points & zValues and returns normalizedOneway == 1
        let rev = SHJunction3DMath.normalizeSegmentOnewayDirection(
            points: [CGPoint(x: 0, y: 10), CGPoint(x: 0, y: 0)],
            zValues: [2.0, 0.0],
            onewayFlags: 2
        )
        XCTAssertEqual(rev.normalizedOneway, 1)
        XCTAssertEqual(rev.points.first, CGPoint(x: 0, y: 0))
        XCTAssertEqual(rev.zValues.first ?? -1.0, 0.0, accuracy: 0.001)

        // 4. Forward physical lane center on 1+1 two-way road stays strictly right (+R) of yellowCenterLat (0.0)
        let fwd11 = SHJunction3DMath.forwardPhysicalLaneCenterOnDeck(fwdLaneIdx: 0, fwdLanes: 1, deckWidth: two11.totalWidth, twoWaySpec: two11)
        XCTAssertGreaterThan(fwd11, two11.yellowCenterLat ?? 0.0)
        XCTAssertEqual(fwd11, 1.60, accuracy: 0.001)
    }

    // MARK: - Tiered Camera Voice Distance, Non-Repeatable Dedup, and Cross-Type Intersection Merging

    func testCameraAlertProfilesAndVoiceStyleMetadata() {
        XCTAssertEqual(SHCameraAlertDistanceProfile.storageKey, "shiori.cameraAlertDistanceProfile")
        XCTAssertEqual(SHCameraAlertDistanceProfile.near.multiplier, 0.75, accuracy: 0.0001)
        XCTAssertEqual(SHCameraAlertDistanceProfile.standard.multiplier, 1.0, accuracy: 0.0001)
        XCTAssertEqual(SHCameraAlertDistanceProfile.far.multiplier, 1.35, accuracy: 0.0001)

        XCTAssertEqual(SHTechEnforcementVoiceStyle.storageKey, "shiori.techEnforcementVoiceStyle")
        XCTAssertEqual(SHTechEnforcementVoiceStyle.allCases, [.shortVoice, .chimeOnly, .visualOnly])

        for lang in SHAppLanguage.allCases {
            for profile in SHCameraAlertDistanceProfile.allCases {
                XCTAssertFalse(profile.localizedName(lang).isEmpty)
            }
            for style in SHTechEnforcementVoiceStyle.allCases {
                XCTAssertFalse(style.localizedName(lang).isEmpty)
            }
        }
    }

    func testVoiceCameraTriggerDistanceTiersLowSpeedAndProfiles() {
        // Baseline HUD lookahead stays unchanged at 420m @ 40 km/h
        XCTAssertEqual(NavSessionController.dynamicCameraAnnouncementDistanceMeters(speedKmh: 40.0), 420.0, accuracy: 0.1)

        // Low-speed suppression (< 5 km/h; >= 5 km/h alerts when pulling away from a red light)
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 0.0, roadFRC: 4, speedLimitKmh: 50, profile: .standard
            ),
            0.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .aiEnforcement, speedKmh: 4.9, roadFRC: 4, speedLimitKmh: 0, profile: .far
            ),
            0.0,
            accuracy: 0.001
        )
        XCTAssertGreaterThan(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .aiEnforcement, speedKmh: 5.0, roadFRC: 4, speedLimitKmh: 0, profile: .standard
            ),
            0.0
        )

        // Urban AI / red-light: clamp(v * 22, 320, 420) * mult
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .aiEnforcement, speedKmh: 50.0, roadFRC: 4, speedLimitKmh: 0, profile: .standard
            ),
            320.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .redLight, speedKmh: 60.0, roadFRC: 3, speedLimitKmh: 0, profile: .standard
            ),
            (60.0 / 3.6) * 22.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .aiEnforcement, speedKmh: 80.0, roadFRC: 2, speedLimitKmh: 0, profile: .standard
            ),
            420.0,
            accuracy: 0.1
        )

        // Fixed / mobile / redLightSpeed: 3 road/limit tiers (390..540 / 460..700 / 680..950)
        // Urban 50 km/h triggers at 390m so ~4.5-5.0s speech (~70m) finishes well BEFORE 300m (~320m)!
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 50.0, roadFRC: 4, speedLimitKmh: 50, profile: .standard
            ),
            390.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .mobileSpeed, speedKmh: 60.0, roadFRC: 3, speedLimitKmh: 50, profile: .standard
            ),
            (60.0 / 3.6) * 28.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .redLightSpeed, speedKmh: 80.0, roadFRC: 4, speedLimitKmh: 50, profile: .standard
            ),
            540.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 50.0, roadFRC: 2, speedLimitKmh: 70, profile: .standard
            ),
            460.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 70.0, roadFRC: 2, speedLimitKmh: 70, profile: .standard
            ),
            (70.0 / 3.6) * 28.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 100.0, roadFRC: 2, speedLimitKmh: 70, profile: .standard
            ),
            700.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 70.0, roadFRC: 1, speedLimitKmh: 100, profile: .standard
            ),
            680.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 100.0, roadFRC: 1, speedLimitKmh: 100, profile: .standard
            ),
            (100.0 / 3.6) * 28.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 130.0, roadFRC: 1, speedLimitKmh: 100, profile: .standard
            ),
            950.0,
            accuracy: 0.1
        )

        // Section start (450..900) & section end (0)
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .sectionStart, speedKmh: 40.0, roadFRC: 2, speedLimitKmh: 60, profile: .standard
            ),
            450.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .sectionStart, speedKmh: 100.0, roadFRC: 1, speedLimitKmh: 80, profile: .standard
            ),
            (100.0 / 3.6) * 28.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .sectionStart, speedKmh: 130.0, roadFRC: 1, speedLimitKmh: 100, profile: .standard
            ),
            900.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .sectionEnd, speedKmh: 80.0, roadFRC: 1, speedLimitKmh: 80, profile: .standard
            ),
            0.0,
            accuracy: 0.001
        )

        // Distance profile multipliers (.near = 0.75x, .far = 1.35x)
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .aiEnforcement, speedKmh: 50.0, roadFRC: 4, speedLimitKmh: 0, profile: .near
            ),
            240.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .aiEnforcement, speedKmh: 50.0, roadFRC: 4, speedLimitKmh: 0, profile: .far
            ),
            432.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 50.0, roadFRC: 4, speedLimitKmh: 50, profile: .far
            ),
            526.5,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 100.0, roadFRC: 1, speedLimitKmh: 100, profile: .near
            ),
            (100.0 / 3.6) * 28.0 * 0.75,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 100.0, roadFRC: 1, speedLimitKmh: 100, profile: .far
            ),
            1050.0,
            accuracy: 0.1
        )
        XCTAssertEqual(
            NavSessionController.voiceCameraTriggerDistanceMeters(
                cameraType: .fixedSpeed, speedKmh: 130.0, roadFRC: 1, speedLimitKmh: 100, profile: .far
            ),
            1282.5,
            accuracy: 0.1
        )
    }

    func testAnnouncedCameraRetentionPreventsDecelerationReannounce() {
        let camCoord = CLLocationCoordinate2D(latitude: 25.03666, longitude: 121.56446)
        let record = NavSessionController.AnnouncedCameraRecord(
            coordinate: camCoord,
            announcedAt: 1000.0,
            triggerDistM: 220.0,
            cameraType: .fixedSpeed
        )

        // 1. Transient link drop / deceleration while vehicle is still ~300m south (ahead) -> MUST retain!
        let south300m = CLLocationCoordinate2D(latitude: 25.03396, longitude: 121.56446)
        XCTAssertTrue(
            NavSessionController.shouldRetainAnnouncedCamera(
                record: record,
                isStillAhead: false,
                vehicleCoordinate: south300m,
                vehicleHeadingDegrees: 0.0,
                now: 1020.0
            )
        )

        // 2. Just passed camera by ~100m (dist <= 250m) -> MUST retain against jitter!
        let north100m = CLLocationCoordinate2D(latitude: 25.03756, longitude: 121.56446)
        XCTAssertTrue(
            NavSessionController.shouldRetainAnnouncedCamera(
                record: record,
                isStillAhead: false,
                vehicleCoordinate: north100m,
                vehicleHeadingDegrees: 0.0,
                now: 1030.0
            )
        )

        // 3. Confirmed behind vehicle by > 60m AND > 250m away -> prune cleanly!
        let north280m = CLLocationCoordinate2D(latitude: 25.03918, longitude: 121.56446)
        XCTAssertFalse(
            NavSessionController.shouldRetainAnnouncedCamera(
                record: record,
                isStillAhead: false,
                vehicleCoordinate: north280m,
                vehicleHeadingDegrees: 0.0,
                now: 1040.0
            )
        )

        // 4. Freeway large triggerDistM expands prune radius to max(1000, triggerDistM + 350) = 1100m
        let freewayRecord = NavSessionController.AnnouncedCameraRecord(
            coordinate: camCoord,
            announcedAt: 1000.0,
            triggerDistM: 750.0,
            cameraType: .fixedSpeed
        )
        let south1050m = CLLocationCoordinate2D(latitude: 25.02721, longitude: 121.56446)
        let south1120m = CLLocationCoordinate2D(latitude: 25.02658, longitude: 121.56446)
        XCTAssertTrue(
            NavSessionController.shouldRetainAnnouncedCamera(
                record: freewayRecord,
                isStillAhead: false,
                vehicleCoordinate: south1050m,
                vehicleHeadingDegrees: 0.0,
                now: 1040.0
            )
        )
        XCTAssertFalse(
            NavSessionController.shouldRetainAnnouncedCamera(
                record: freewayRecord,
                isStillAhead: false,
                vehicleCoordinate: south1120m,
                vehicleHeadingDegrees: 0.0,
                now: 1040.0
            )
        )

        // 5. Expired (> 180s) when no longer ahead -> prune; while still ahead -> retain!
        XCTAssertFalse(
            NavSessionController.shouldRetainAnnouncedCamera(
                record: record,
                isStillAhead: false,
                vehicleCoordinate: south300m,
                vehicleHeadingDegrees: 0.0,
                now: 1185.0
            )
        )
        XCTAssertTrue(
            NavSessionController.shouldRetainAnnouncedCamera(
                record: record,
                isStillAhead: true,
                vehicleCoordinate: south300m,
                vehicleHeadingDegrees: 0.0,
                now: 1185.0
            )
        )
    }

    func testCrossTypeIntersectionCameraVoiceMerging() {
        let base = CLLocationCoordinate2D(latitude: 25.03396, longitude: 121.56446)
        let within40m = CLLocationCoordinate2D(latitude: 25.03432, longitude: 121.56446)
        let within55m = CLLocationCoordinate2D(latitude: 25.03445, longitude: 121.56446)
        let far120m = CLLocationCoordinate2D(latitude: 25.03504, longitude: 121.56446)

        // Priority ordering check
        XCTAssertGreaterThan(
            NavSessionController.cameraVoicePriorityRank(.sectionStart),
            NavSessionController.cameraVoicePriorityRank(.redLightSpeed)
        )
        XCTAssertGreaterThan(
            NavSessionController.cameraVoicePriorityRank(.redLightSpeed),
            NavSessionController.cameraVoicePriorityRank(.fixedSpeed)
        )
        XCTAssertEqual(
            NavSessionController.cameraVoicePriorityRank(.fixedSpeed),
            NavSessionController.cameraVoicePriorityRank(.mobileSpeed)
        )
        XCTAssertGreaterThan(
            NavSessionController.cameraVoicePriorityRank(.fixedSpeed),
            NavSessionController.cameraVoicePriorityRank(.redLight)
        )
        XCTAssertGreaterThan(
            NavSessionController.cameraVoicePriorityRank(.redLight),
            NavSessionController.cameraVoicePriorityRank(.aiEnforcement)
        )

        let aiCam = SHSpeedCameraAlert(id: 1, coordinate: base, distanceMeters: 145.0, speedLimitKmh: 0, cameraType: .aiEnforcement, enforcementTagCount: 3, enforcementLabel: "闖紅燈、違規左轉")
        let redLightCam = SHSpeedCameraAlert(id: 2, coordinate: within40m, distanceMeters: 170.0, speedLimitKmh: 0, cameraType: .redLight)
        let fixedCam = SHSpeedCameraAlert(id: 3, coordinate: within55m, distanceMeters: 185.0, speedLimitKmh: 50, cameraType: .fixedSpeed)
        let redLightSpeedCam = SHSpeedCameraAlert(id: 4, coordinate: within40m, distanceMeters: 190.0, speedLimitKmh: 60, cameraType: .redLightSpeed)
        let sectionStartCam = SHSpeedCameraAlert(id: 5, coordinate: within40m, distanceMeters: 160.0, speedLimitKmh: 60, cameraType: .sectionStart)
        let farCam = SHSpeedCameraAlert(id: 6, coordinate: far120m, distanceMeters: 265.0, speedLimitKmh: 50, cameraType: .fixedSpeed)

        // 1. AI + redLight + fixedSpeed within 65m (even with different speedLimitKmh) -> fixedSpeed wins, all 3 marked!
        let g1 = NavSessionController.resolveVoiceCameraIntersectionGroup(
            anchor: aiCam,
            candidates: [aiCam, redLightCam, fixedCam, sectionStartCam, farCam]
        )
        XCTAssertEqual(g1.representative.id, fixedCam.id)
        XCTAssertEqual(Set(g1.memberIDs), Set([aiCam.id, redLightCam.id, fixedCam.id]))

        // 2. Adding redLightSpeed -> redLightSpeed outranks fixedSpeed!
        let g2 = NavSessionController.resolveVoiceCameraIntersectionGroup(
            anchor: fixedCam,
            candidates: [aiCam, redLightCam, fixedCam, redLightSpeedCam]
        )
        XCTAssertEqual(g2.representative.id, redLightSpeedCam.id)
        XCTAssertEqual(Set(g2.memberIDs), Set([aiCam.id, redLightCam.id, fixedCam.id, redLightSpeedCam.id]))

        // 3. AI + redLight only -> redLight outranks aiEnforcement!
        let g3 = NavSessionController.resolveVoiceCameraIntersectionGroup(
            anchor: aiCam,
            candidates: [aiCam, redLightCam]
        )
        XCTAssertEqual(g3.representative.id, redLightCam.id)
        XCTAssertEqual(Set(g3.memberIDs), Set([aiCam.id, redLightCam.id]))

        // 4. Section start anchor stays isolated and never absorbs point cameras!
        let g4 = NavSessionController.resolveVoiceCameraIntersectionGroup(
            anchor: sectionStartCam,
            candidates: [aiCam, fixedCam, sectionStartCam]
        )
        XCTAssertEqual(g4.representative.id, sectionStartCam.id)
        XCTAssertEqual(g4.memberIDs, [sectionStartCam.id])
    }

    func testCompoundPlazaAndInnerTurnTexCoordAndQuadGuards() {
        // 1. Systemic UV fallback guard for image-textured SceneKit Metal meshes
        XCTAssertNil(
            SHJunction3DMath.resolvedMeshTexCoords(vertexCount: 0, texCoords: nil, requiresTexCoords: true)
        )
        XCTAssertNil(
            SHJunction3DMath.resolvedMeshTexCoords(vertexCount: 6, texCoords: nil, requiresTexCoords: false)
        )
        let synthUVs = SHJunction3DMath.resolvedMeshTexCoords(
            vertexCount: 6,
            texCoords: nil,
            requiresTexCoords: true
        )
        XCTAssertEqual(synthUVs?.count, 6)
        XCTAssertEqual(synthUVs?.first, CGPoint(x: 0.5, y: 0.5))

        let mismatchedUVs = SHJunction3DMath.resolvedMeshTexCoords(
            vertexCount: 4,
            texCoords: [CGPoint(x: 0, y: 0)],
            requiresTexCoords: true
        )
        XCTAssertEqual(mismatchedUVs?.count, 4)

        let validUVs = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1)]
        XCTAssertEqual(
            SHJunction3DMath.resolvedMeshTexCoords(vertexCount: 3, texCoords: validUVs, requiresTexCoords: true),
            validUVs
        )

        let nanUVs = SHJunction3DMath.resolvedMeshTexCoords(
            vertexCount: 2,
            texCoords: [CGPoint(x: CGFloat.nan, y: 0.25), CGPoint(x: 0.75, y: CGFloat.infinity)],
            requiresTexCoords: true
        )
        XCTAssertEqual(nanUVs, [CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.75, y: 0.5)])

        // 2. Convex CCW quad validation must reject degenerate/concave/non-finite quads even when inset == 0.0
        let validCW = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0, y: 10),
            CGPoint(x: 12, y: 10),
            CGPoint(x: 12, y: 0)
        ]
        let ccw = SHJunction3DMath.ensureConvexCCWQuad(validCW)
        XCTAssertNotNil(ccw)
        XCTAssertEqual(SHJunction3DMath.insetConvexCCWQuad(validCW, inset: 0.0), ccw)
        let insetQuad = SHJunction3DMath.insetConvexCCWQuad(validCW, inset: 0.24)
        XCTAssertNotNil(insetQuad)
        if let q = insetQuad {
            let xs = q.map { Float($0.x) }
            let ys = q.map { Float($0.y) }
            XCTAssertEqual((xs.max() ?? 0) - (xs.min() ?? 0), 11.52, accuracy: 0.02)
            XCTAssertEqual((ys.max() ?? 0) - (ys.min() ?? 0), 9.52, accuracy: 0.02)
        }
        let concave = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 10, y: 0),
            CGPoint(x: 3, y: 3),
            CGPoint(x: 0, y: 10)
        ]
        XCTAssertNil(SHJunction3DMath.ensureConvexCCWQuad(concave))
        XCTAssertNil(SHJunction3DMath.insetConvexCCWQuad(concave, inset: 0.0))
        let nanQuad = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: CGFloat.nan, y: 0),
            CGPoint(x: 10, y: 10),
            CGPoint(x: 0, y: 10)
        ]
        XCTAssertNil(SHJunction3DMath.insetConvexCCWQuad(nanQuad, inset: 0.0))
        let thinStrip = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0.3, y: 0),
            CGPoint(x: 0.3, y: 10),
            CGPoint(x: 0, y: 10)
        ]
        XCTAssertNil(SHJunction3DMath.insetConvexCCWQuad(thinStrip, inset: 0.24))
        XCTAssertNil(SHJunction3DMath.insetConvexCCWQuad(validCW, inset: -0.24))

        // 3. Compound U-turn corridor plaza remains convex CCW with valid insettable interior and finite slope
        let uRoutePts = [
            CGPoint(x: 0, y: -45),
            CGPoint(x: 0, y: 0),
            CGPoint(x: -10, y: 2),
            CGPoint(x: -10, y: -45)
        ]
        let uRouteZ: [Float] = [0, 0, 0, 0]
        let uRouteCum = SHJunction3DMath.cumulativeArcLengths(uRoutePts)
        let uSFork = uRouteCum[1]
        let uRibbons = [
            SHJunction3DMath.CompoundSolidPlazaRibbon(
                id: "app",
                points: [CGPoint(x: 0, y: -45), CGPoint(x: 0, y: 30)],
                zValues: [0, 0],
                cum: [0, 75],
                widths: nil,
                maxW: 10.65,
                isAct: true
            ),
            SHJunction3DMath.CompoundSolidPlazaRibbon(
                id: "opp",
                points: [CGPoint(x: -10, y: 30), CGPoint(x: -10, y: -45)],
                zValues: [0, 0],
                cum: [0, 75],
                widths: nil,
                maxW: 7.1,
                isAct: false
            )
        ]
        let plaza = SHJunction3DMath.buildCompoundSolidPlaza(
            forkPoints: [CGPoint(x: 0, y: 0)],
            forkAnchor: CGPoint(x: 0, y: 0),
            forkZ: 0.0,
            isForkLocallyElevated: false,
            canSplit: false,
            isSplit: false,
            isRoundaboutManeuver: false,
            rawTurnDeg: 180.0,
            maneuver: .uTurn,
            rawRoutePts: uRoutePts,
            rawRouteZ: uRouteZ,
            rawRouteCum: uRouteCum,
            rawSFork: uSFork,
            renderRoutePts: uRoutePts,
            renderRouteZ: uRouteZ,
            renderRouteCum: uRouteCum,
            renderSFork: uSFork,
            renderActiveWidths: [10.65, 10.65, 7.1, 7.1],
            approachWidth: 10.65,
            ribbons: uRibbons,
            camXY: CGPoint(x: 0, y: -30)
        )
        XCTAssertNotNil(plaza)
        if let plaza {
            XCTAssertNotNil(SHJunction3DMath.ensureConvexCCWQuad(plaza.quad))
            XCTAssertNotNil(SHJunction3DMath.insetConvexCCWQuad(plaza.quad, inset: SHJunction3DMath.borderWidthMeters))
            XCTAssertTrue(plaza.gx.isFinite && plaza.gy.isFinite)
        }
    }

    // MARK: - T-20270102-36: Chained Maneuver Prefix Removal, Full Lane Bitmask Coverage & Catalog Integrity

    /// Verifies that chained follow-up maneuvers (depth >= 1 after `connector_then`) NEVER repeat
    /// spatial prefixes (`prefix_at_signal` / `prefix_next_junction` / `prefix_ahead`) across zh-TW, en-US, and ja-JP.
    func testChainedManeuverOmitsSpatialPrefixInAllLanguages() {
        let forbiddenChainedPrefixes: Set<String> = ["prefix_at_signal", "prefix_next_junction", "prefix_ahead"]

        let turnLeftAtSignal = makeStep(
            routeIdx: 1, distFromPrev: 400, atSignal: true,
            actionSlot: "turn_left", actionText: "左轉"
        )
        let slightRightUnsig = makeStep(
            routeIdx: 2, distFromPrev: 45, atSignal: false,
            actionSlot: "turn_slight_right", actionText: "微右轉"
        )
        let turnRightAtSignal = makeStep(
            routeIdx: 2, distFromPrev: 50, atSignal: true,
            actionSlot: "turn_right", actionText: "右轉"
        )
        let enterRamp = makeStep(
            routeIdx: 2, distFromPrev: 60, category: .rampOrHighway, atSignal: false,
            actionSlot: "ramp_keep_right", actionText: "靠右上匝道"
        )

        // 1. P3 Preview (zh-TW): "300 公尺後，在紅綠燈左轉，然後，微右轉" (no "前方路口"!)
        let p3Zh = NavVoiceGuidanceEngine.buildPreviewAnnouncement(
            step: turnLeftAtSignal,
            nextStep: slightRightUnsig,
            remainingMeters: 300,
            nearPreviousSignal: false,
            dCloseMeters: 110,
            language: .traditionalChinese
        )
        let emP3Zh = SHVoiceGuidanceEmission(priority: .p3Preview, tokens: p3Zh)
        XCTAssertEqual(emP3Zh.renderedDefaultText, "300 公尺後，在紅綠燈左轉，然後，微右轉")
        XCTAssertFalse(emP3Zh.renderedDefaultText.contains("前方路口"))

        // 2. P3 Preview (en-US): "In 300 meters" + "turn left" + "at the traffic light" + "then" + "bear right"
        let p3En = NavVoiceGuidanceEngine.buildPreviewAnnouncement(
            step: turnLeftAtSignal,
            nextStep: slightRightUnsig,
            remainingMeters: 300,
            nearPreviousSignal: false,
            dCloseMeters: 110,
            language: .english
        )
        XCTAssertEqual(p3En.map(\.text), ["In 300 meters", "turn left", "at the traffic light", "then", "bear right"])

        // 3. P3 Preview (ja-JP): "300メートル先" + "信号で" + "左折です" + "そのあとすぐ" + "斜め右方向です"
        let p3Ja = NavVoiceGuidanceEngine.buildPreviewAnnouncement(
            step: turnLeftAtSignal,
            nextStep: slightRightUnsig,
            remainingMeters: 300,
            nearPreviousSignal: false,
            dCloseMeters: 110,
            language: .japanese
        )
        XCTAssertEqual(p3Ja.map(\.text), ["300メートル先", "信号で", "左折です", "そのあとすぐ", "斜め右方向です"])

        // 4. Exhaustive check: after `connector_then`, ZERO spatial prefixes across all 3 languages & follow-up categories
        for lang in SHVoiceLanguage.allCases {
            for follow in [slightRightUnsig, turnRightAtSignal, enterRamp] {
                for tokens in [
                    NavVoiceGuidanceEngine.buildPreviewAnnouncement(
                        step: turnLeftAtSignal, nextStep: follow, remainingMeters: 300,
                        nearPreviousSignal: false, dCloseMeters: 110, language: lang
                    ),
                    NavVoiceGuidanceEngine.buildPreAnnouncement(
                        step: turnLeftAtSignal, nextStep: follow, dCloseMeters: 110, language: lang
                    )
                ] {
                    guard let thenIdx = tokens.firstIndex(where: { $0.slotID == "connector_then" }) else {
                        XCTFail("Expected connector_then for lang=\(lang), follow=\(follow.actionSlotID)")
                        continue
                    }
                    let tailSlots = tokens[(thenIdx + 1)...].compactMap(\.slotID)
                    for bad in forbiddenChainedPrefixes {
                        XCTAssertFalse(tailSlots.contains(bad), "Forbidden spatial prefix \(bad) appeared after connector_then in \(lang)")
                    }
                    XCTAssertTrue(tailSlots.contains(follow.actionSlotID))
                }
            }
        }

        // 5. Short (< 35m) chained follow-up suppresses redundant lane prompt; >= 35m retains it
        let shortNextWithLane = makeStep(
            routeIdx: 2, distFromPrev: 22, atSignal: false,
            actionSlot: "turn_right", actionText: "右轉",
            laneSlot: "lane_rightmost", laneText: "請行駛最右側車道"
        )
        let shortToks = NavVoiceGuidanceEngine.buildPreAnnouncement(
            step: turnLeftAtSignal, nextStep: shortNextWithLane, dCloseMeters: 110
        )
        XCTAssertEqual(SHVoiceGuidanceEmission(priority: .p2PreManeuver, tokens: shortToks).renderedDefaultText, "在紅綠燈左轉，然後，右轉")

        let wideNextWithLane = makeStep(
            routeIdx: 2, distFromPrev: 60, atSignal: false,
            actionSlot: "turn_right", actionText: "右轉",
            laneSlot: "lane_rightmost", laneText: "請行駛最右側車道"
        )
        let wideToks = NavVoiceGuidanceEngine.buildPreAnnouncement(
            step: turnLeftAtSignal, nextStep: wideNextWithLane, dCloseMeters: 110
        )
        XCTAssertEqual(SHVoiceGuidanceEmission(priority: .p2PreManeuver, tokens: wideToks).renderedDefaultText, "在紅綠燈左轉，然後，請行駛最右側車道，右轉")
    }

    /// Verifies D-10 compliance and full contiguous / non-contiguous 2..8 lane bitmask mapping
    /// across `NavVoiceGuidanceEngine.laneTokenInfo` and `NavSessionController.laneGuidanceText`.
    func testLaneTokenInfoComprehensiveBitmasks() {
        // D-10: empty / 1-lane / full-mask MUST return nil
        XCTAssertNil(NavVoiceGuidanceEngine.laneTokenInfo(laneCount: 0, mask: 0))
        XCTAssertNil(NavVoiceGuidanceEngine.laneTokenInfo(laneCount: 1, mask: 0b1))
        XCTAssertNil(NavVoiceGuidanceEngine.laneTokenInfo(laneCount: 3, mask: 0))
        XCTAssertNil(NavVoiceGuidanceEngine.laneTokenInfo(laneCount: 2, mask: 0b11))
        XCTAssertNil(NavVoiceGuidanceEngine.laneTokenInfo(laneCount: 4, mask: 0b1111))
        XCTAssertNil(NavVoiceGuidanceEngine.laneTokenInfo(laneCount: 8, mask: 0xFF))

        let expectations: [(UInt8, UInt8, String, String)] = [
            // 2-lane
            (2, 0b01, "lane_left", "請行駛左側車道"),
            (2, 0b10, "lane_right", "請行駛右側車道"),
            // 3-lane contiguous & split outer
            (3, 0b001, "lane_leftmost", "請行駛最左側車道"),
            (3, 0b010, "lane_middle", "請行駛中間車道"),
            (3, 0b100, "lane_rightmost", "請行駛最右側車道"),
            (3, 0b011, "lane_left_two", "請行駛左側兩車道"),
            (3, 0b110, "lane_right_two", "請行駛右側兩車道"),
            (3, 0b101, "lane_outer_two", "請行駛左右兩側車道"),
            // 4-lane: left/right three, second from left/right, middle two, split outer/side
            (4, 0b0001, "lane_leftmost", "請行駛最左側車道"),
            (4, 0b0010, "lane_second_from_left", "請行駛左起第二車道"),
            (4, 0b0100, "lane_second_from_right", "請行駛右起第二車道"),
            (4, 0b1000, "lane_rightmost", "請行駛最右側車道"),
            (4, 0b0110, "lane_middle_two", "請行駛中間兩車道"),
            (4, 0b0111, "lane_left_three", "請行駛左側三車道"),
            (4, 0b1110, "lane_right_three", "請行駛右側三車道"),
            (4, 0b1001, "lane_outer_two", "請行駛左右兩側車道"),
            (4, 0b0101, "lane_left", "請行駛左側車道"),
            (4, 0b1010, "lane_right", "請行駛右側車道"),
            // 5-lane: exact center, second-from-left/right, middle three, 4-lane fallback
            (5, 0b00100, "lane_middle", "請行駛中間車道"),
            (5, 0b00010, "lane_second_from_left", "請行駛左起第二車道"),
            (5, 0b01000, "lane_second_from_right", "請行駛右起第二車道"),
            (5, 0b01110, "lane_middle_three", "請行駛中間三車道"),
            (5, 0b00111, "lane_left_three", "請行駛左側三車道"),
            (5, 0b11100, "lane_right_three", "請行駛右側三車道"),
            (5, 0b01111, "lane_left", "請行駛左側車道"),
            (5, 0b11110, "lane_right", "請行駛右側車道"),
            (5, 0b01010, "lane_middle", "請行駛中間車道"),
            // 6..8 lane wide highway fallbacks
            (6, 0b000100, "lane_middle", "請行駛中間車道"),
            (6, 0b011110, "lane_middle", "請行駛中間車道"),
            (8, 0b00001111, "lane_left", "請行駛左側車道"),
            (8, 0b11110000, "lane_right", "請行駛右側車道"),
            (8, 0b10000001, "lane_outer_two", "請行駛左右兩側車道")
        ]

        for (lanes, mask, expectedSlot, expectedText) in expectations {
            let info = NavVoiceGuidanceEngine.laneTokenInfo(laneCount: lanes, mask: mask)
            XCTAssertEqual(info?.0, expectedSlot, "Mismatch slot for lanes=\(lanes) mask=0b\(String(mask, radix: 2))")
            XCTAssertEqual(info?.1, expectedText, "Mismatch text for lanes=\(lanes) mask=0b\(String(mask, radix: 2))")
            XCTAssertEqual(NavSessionController.laneGuidanceText(laneCount: lanes, mask: mask), expectedText)
            XCTAssertTrue(SHVoiceSlotCatalog.allSlotKeys.contains(expectedSlot))
        }

        // Verify side-biased opposite fork pull pairs include new 3-lane & 2nd-from-side slots
        let keepRightFork = makeStep(routeIdx: 1, distFromPrev: 300, category: .rampOrHighway, actionSlot: "keep_right", actionText: "靠右行駛")
        for leftSlot in ["lane_left_three", "lane_second_from_left"] {
            let nextKeep = SHVoiceGuidanceStep(
                routeStepIndex: 2, polylineVertexIndex: 20, distanceFromPrevMeters: 120,
                category: .rampOrHighway, isDestination: false, destinationSide: .ahead,
                atSignal: false, isFirstIntersectionAfterSignal: false,
                roundaboutExitNumber: 0, isRoundaboutExit: false, roadFRC: 1,
                actionSlotID: "go_straight", actionText: "繼續行駛",
                laneSlotID: leftSlot, laneText: SHVoiceSlotCatalog.defaultText(for: leftSlot),
                laneEntrySlotID: nil, laneEntryText: nil, isStraightLaneKeep: true
            )
            XCTAssertTrue(NavVoiceGuidanceEngine.isOppositeForkPullPair(from: keepRightFork, to: nextKeep))
        }
    }

    /// Verifies 100% alignment between `SHVoiceSlotCatalog.allSlots` and `allSlotKeys`, unique slot numbers,
    /// and non-empty zh-TW / en-US / ja-JP / VOICEVOX texts for every slot.
    func testVoiceSlotCatalogCompletenessAndLocalization() {
        let slotIDs = SHVoiceSlotCatalog.allSlots.map(\.id)
        let slotIDSet = Set(slotIDs)
        XCTAssertEqual(slotIDs.count, slotIDSet.count, "Duplicate slot ID found in SHVoiceSlotCatalog.allSlots")
        XCTAssertEqual(slotIDSet, SHVoiceSlotCatalog.allSlotKeys, "SHVoiceSlotCatalog.allSlots and allSlotKeys must match 100%")
        XCTAssertEqual(SHVoiceSlotCatalog.allSlots.count, 159)

        let slotNumbers = SHVoiceSlotCatalog.allSlots.map(\.slotNumber)
        XCTAssertEqual(slotNumbers.count, Set(slotNumbers).count, "Duplicate slotNumber found in SHVoiceSlotCatalog.allSlots")

        for slot in SHVoiceSlotCatalog.allSlots {
            XCTAssertFalse(slot.teleprompterLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh-TW for \(slot.id)")
            for lang in SHVoiceLanguage.allCases {
                let txt = SHVoiceSlotCatalog.defaultText(for: slot.id, language: lang)
                XCTAssertFalse(txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty \(lang) text for \(slot.id)")
            }
            let vvNeutral = SHVoiceSlotCatalog.voicevoxDefaultText(for: slot.id, characterName: "四国めたん", useZundamonTone: false)
            let vvZunda = SHVoiceSlotCatalog.voicevoxDefaultText(for: slot.id, characterName: "ずんだもん", useZundamonTone: true)
            XCTAssertFalse(vvNeutral.isEmpty, "Empty VOICEVOX neutral text for \(slot.id)")
            XCTAssertFalse(vvZunda.isEmpty, "Empty VOICEVOX Zundamon text for \(slot.id)")
        }

        // Verify natural Japanese connector_then & new lane slots
        XCTAssertEqual(SHVoiceSlotCatalog.defaultText(for: "connector_then", language: .japanese), "そのあとすぐ")
        XCTAssertEqual(SHVoiceSlotCatalog.defaultText(for: "lane_left_three", language: .japanese), "左側3車線を走行してください")
        XCTAssertEqual(SHVoiceSlotCatalog.defaultText(for: "lane_outer_two", language: .japanese), "両側の車線を走行してください")
        XCTAssertEqual(SHVoiceSlotCatalog.voicevoxDefaultText(for: "lane_second_from_left", characterName: "ずんだもん", useZundamonTone: true), "左から2番目の車線を走るのだ")
    }

    // MARK: - T-20270103-01: Speed Camera Lookahead Alignment, Tightened Dual-Signal, P2/P3/P4 & Step-Advance Fixes

    /// Verifies urban 50 km/h speed alerts finish speaking before 300m, outer lookahead NEVER clips `.far` profile
    /// across any speed/road/camera tier, and speed cameras always take precedence over tech-only cameras without cooldown.
    func testT20270103CameraLookaheadAlignmentAndNoCooldownBlocking() {
        // 1. Urban 50 km/h speed camera trigger >= 390m -> 5.0s speech (~69.4m) finishes at ~320.6m (> 300m!)
        let urban50Trigger = NavSessionController.voiceCameraTriggerDistanceMeters(
            cameraType: .fixedSpeed, speedKmh: 50.0, roadFRC: 3, speedLimitKmh: 50, profile: .standard
        )
        XCTAssertGreaterThanOrEqual(urban50Trigger, 390.0)
        let urban50FinishDist = urban50Trigger - (50.0 / 3.6) * 5.0
        XCTAssertGreaterThan(urban50FinishDist, 300.0)

        // 2. Exhaustive matrix: outer query lookahead & tier lookahead NEVER clip voice trigger under any profile (incl. .far)
        let speeds: [Double] = [5.0, 20.0, 40.0, 50.0, 60.0, 70.0, 80.0, 100.0, 120.0, 140.0]
        let frcs: [UInt8] = [1, 2, 3, 4]
        let limits: [Int] = [0, 40, 50, 70, 90, 110]
        let camTypes: [SHCameraType] = [.fixedSpeed, .mobileSpeed, .redLightSpeed, .sectionStart, .aiEnforcement, .redLight]
        for profile in SHCameraAlertDistanceProfile.allCases {
            for speed in speeds {
                for frc in frcs {
                    let queryCap = NavSessionController.effectiveCameraQueryLookaheadMeters(
                        speedKmh: speed, roadFRC: frc, profile: profile
                    )
                    let sectionCap = NavSessionController.effectiveSectionStartLookaheadMeters(
                        speedKmh: speed, roadFRC: frc, profile: profile
                    )
                    let dynamicCap = NavSessionController.effectiveDynamicCameraLookaheadMeters(
                        speedKmh: speed, roadFRC: frc, profile: profile
                    )
                    for camType in camTypes {
                        for limit in limits {
                            let voiceDist = NavSessionController.voiceCameraTriggerDistanceMeters(
                                cameraType: camType, speedKmh: speed, roadFRC: frc, speedLimitKmh: limit, profile: profile
                            )
                            XCTAssertGreaterThanOrEqual(
                                queryCap, voiceDist,
                                "queryLookahead clipped \(camType) at \(speed)km/h FRC=\(frc) lim=\(limit) profile=\(profile)"
                            )
                            if camType == .sectionStart {
                                XCTAssertGreaterThanOrEqual(sectionCap, voiceDist)
                            }
                            if camType == .aiEnforcement || camType == .redLight {
                                XCTAssertGreaterThanOrEqual(dynamicCap, voiceDist)
                            }
                        }
                    }
                }
            }
        }

        // Spot-check key `.far` values explicitly
        XCTAssertGreaterThanOrEqual(
            NavSessionController.effectiveDynamicCameraLookaheadMeters(speedKmh: 50.0, roadFRC: 4, profile: .far),
            526.5
        )
        XCTAssertGreaterThanOrEqual(
            NavSessionController.effectiveDynamicCameraLookaheadMeters(speedKmh: 100.0, roadFRC: 1, profile: .far),
            1050.0
        )
        XCTAssertGreaterThanOrEqual(
            NavSessionController.effectiveCameraQueryLookaheadMeters(speedKmh: 130.0, roadFRC: 1, profile: .far),
            1282.5
        )

        // 3. Priority selection: `.sectionStart` > speed cameras > tech-only cameras (AI/redLight never blocks/delays speed)
        let coordA = CLLocationCoordinate2D(latitude: 25.03396, longitude: 121.56446)
        let coordB = CLLocationCoordinate2D(latitude: 25.03580, longitude: 121.56446)
        let coordC = CLLocationCoordinate2D(latitude: 25.03760, longitude: 121.56446)
        let techCam = SHSpeedCameraAlert(id: 101, coordinate: coordA, distanceMeters: 150.0, speedLimitKmh: 0, cameraType: .aiEnforcement)
        let speedCam1 = SHSpeedCameraAlert(id: 102, coordinate: coordB, distanceMeters: 340.0, speedLimitKmh: 50, cameraType: .fixedSpeed)
        let speedCam2 = SHSpeedCameraAlert(id: 103, coordinate: coordC, distanceMeters: 380.0, speedLimitKmh: 50, cameraType: .mobileSpeed)
        let sectionCam = SHSpeedCameraAlert(id: 104, coordinate: coordC, distanceMeters: 420.0, speedLimitKmh: 60, cameraType: .sectionStart)
        let sectionEndCam = SHSpeedCameraAlert(id: 105, coordinate: coordA, distanceMeters: 100.0, speedLimitKmh: 60, cameraType: .sectionEnd)

        XCTAssertEqual(NavSessionController.selectNextVoiceCameraCandidate(from: [sectionEndCam, techCam, speedCam1, speedCam2])?.id, speedCam1.id)
        XCTAssertEqual(NavSessionController.selectNextVoiceCameraCandidate(from: [techCam, speedCam2])?.id, speedCam2.id)
        XCTAssertEqual(NavSessionController.selectNextVoiceCameraCandidate(from: [techCam, speedCam1, sectionCam])?.id, sectionCam.id)
        XCTAssertEqual(NavSessionController.selectNextVoiceCameraCandidate(from: [sectionEndCam, techCam])?.id, techCam.id)
        XCTAssertNil(NavSessionController.selectNextVoiceCameraCandidate(from: [sectionEndCam]))
    }

    /// Verifies dual-signal spacing tightened to `40m..110m` and `distToFirstLight <= 120m`:
    /// spacing 150m / 200m never triggers dual-signal; spacing 80m + distToFirstLight <= 120m triggers cleanly.
    func testT20270103DualSignalSpacingTightened110mAnd120mLookahead() {
        // 1. Spacing 150m & 200m MUST NOT trigger dual-signal in P3 or Band 2 even when distToFirstLight <= 120m
        for wideSpacing in [150.0, 200.0] {
            let step = makeStep(routeIdx: 1, distFromPrev: 500, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
            var eng = NavVoiceGuidanceEngine()
            eng.reset(steps: [step], initialSpeedKmh: 50.0)
            _ = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 500.0 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 500.0 - wideSpacing, spacingBetweenLastTwoLightsMeters: wideSpacing)
            }
            let p3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 250.0 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 250.0 - wideSpacing, spacingBetweenLastTwoLightsMeters: wideSpacing)
            }
            XCTAssertEqual(p3?.priority, .p3Preview)
            XCTAssertFalse(p3?.renderedDefaultText.contains("第二個紅綠燈") ?? true, "Spacing \(wideSpacing)m must NOT emit dual-signal")
            XCTAssertFalse(eng.steps[0].dualSignalPreAnnounced)

            // Once vehicle clears 1st light (countAhead == 1 at 90m <= D_pre(50)=97.2m), P2 releases immediately!
            let p2 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 90.0 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 1, distToFirstLightMeters: 90.0, spacingBetweenLastTwoLightsMeters: 9999.0)
            }
            XCTAssertEqual(p2?.priority, .p2PreManeuver)
            XCTAssertEqual(p2?.renderedDefaultText, "在紅綠燈左轉")
        }

        // 2. Spacing 80m with distToFirstLight = 160m (> 120m) -> standard distance P3, NOT dual-signal yet
        do {
            let step = makeStep(routeIdx: 1, distFromPrev: 500, atSignal: true, actionSlot: "turn_right", actionText: "右轉")
            var eng = NavVoiceGuidanceEngine()
            eng.reset(steps: [step], initialSpeedKmh: 40.0)
            _ = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 500.0 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 420.0, spacingBetweenLastTwoLightsMeters: 80.0)
            }
            let farP3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 240.0 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 160.0, spacingBetweenLastTwoLightsMeters: 80.0)
            }
            XCTAssertEqual(farP3?.priority, .p3Preview)
            XCTAssertEqual(farP3?.renderedDefaultText, "250 公尺後，在紅綠燈右轉")
            XCTAssertFalse(eng.steps[0].dualSignalPreAnnounced)
        }

        // 3. Spacing 80m with distToFirstLight = 90m (35...120m) -> emits dual-signal P3 cleanly
        do {
            let step = makeStep(routeIdx: 1, distFromPrev: 170, atSignal: true, actionSlot: "turn_right", actionText: "右轉")
            var eng = NavVoiceGuidanceEngine()
            eng.reset(steps: [step], initialSpeedKmh: 50.0)
            let closeEarlyP3 = eng.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 170.0 }, currentRouteStepIndex: 1) { _ in
                SHSignalAheadContext(countAhead: 2, distToFirstLightMeters: 90.0, spacingBetweenLastTwoLightsMeters: 80.0)
            }
            XCTAssertEqual(closeEarlyP3?.priority, .p3Preview)
            XCTAssertEqual(closeEarlyP3?.renderedDefaultText, "過下個紅綠燈後，在第二個紅綠燈右轉")
            XCTAssertTrue(eng.steps[0].dualSignalPreAnnounced)
        }
    }

    /// Verifies narrowed Band 1b `dPostClose`, Band 3 lane-guidance P3 retention (D-10),
    /// and highway/long-sentence P2 trigger lead.
    func testT20270103Band1bBand3HighwayAndLongSentenceTiming() {
        // 1. Narrowed `dPostClose`: <= 130m and always <= dPostP4Min - 20m
        XCTAssertEqual(NavVoiceGuidanceEngine.dPostClose(speedMps: 40.0 / 3.6), (40.0 / 3.6) * 7.0 + 15.0, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPostClose(speedMps: 50.0 / 3.6), (50.0 / 3.6) * 8.2, accuracy: 0.2)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPostClose(speedMps: 70.0 / 3.6), 130.0, accuracy: 0.1)
        XCTAssertEqual(NavVoiceGuidanceEngine.dPostClose(speedMps: 100.0 / 3.6), 130.0, accuracy: 0.1)
        for kmh in stride(from: 0.0, through: 140.0, by: 10.0) {
            let v = kmh / 3.6
            XCTAssertLessThanOrEqual(NavVoiceGuidanceEngine.dPostClose(speedMps: v), NavVoiceGuidanceEngine.dPostP4Min(speedMps: v) - 20.0)
        }

        // 2. 150m segment at 50 km/h enters Band 2 (early-P3 + formal P2) instead of Band 1b immediate P2
        let seg150 = makeStep(routeIdx: 1, distFromPrev: 150, atSignal: true, actionSlot: "turn_left", actionText: "左轉")
        var eng150 = NavVoiceGuidanceEngine()
        eng150.reset(steps: [seg150], initialSpeedKmh: 50.0)
        let emEarlyP3 = eng150.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 150.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(emEarlyP3?.priority, .p3Preview)
        XCTAssertEqual(eng150.state, .preManeuver)
        let emFormalP2 = eng150.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 90.0 }, currentRouteStepIndex: 1, trafficLightsAheadCount: { _ in 1 })
        XCTAssertEqual(emFormalP2?.priority, .p2PreManeuver)
        XCTAssertEqual(emFormalP2?.renderedDefaultText, "在紅綠燈左轉")

        // 3. Band 3 (rem = 300m at 40 km/h): real lane guidance (`laneSlotID != nil`) keeps `.preview` (does NOT skip P3),
        //    while no-lane step skips P3 (strict D-10!).
        let laneStep = makeStep(
            routeIdx: 1, distFromPrev: 320, atSignal: true,
            actionSlot: "turn_left", actionText: "左轉",
            laneSlot: "lane_left_two", laneText: "請行駛左側兩車道"
        )
        var engLane = NavVoiceGuidanceEngine()
        engLane.reset(steps: [laneStep], initialSpeedKmh: 40.0)
        let laneP4 = engLane.evaluateTick(
            remainingDistanceToStep: { _ in 320.0 },
            currentRouteStepIndex: 1,
            signalContextForStep: { _ in SHSignalAheadContext(countAhead: 1) },
            speedKmh: 40.0,
            timestamp: 0.0
        )
        XCTAssertEqual(laneP4?.priority, .p4PostManeuver)
        XCTAssertEqual(engLane.state, .preview, "Band 3 step with real lane guidance MUST keep P3 preview")
        let laneP3 = engLane.evaluateTick(
            remainingDistanceToStep: { _ in 240.0 },
            currentRouteStepIndex: 1,
            signalContextForStep: { _ in SHSignalAheadContext(countAhead: 1) },
            speedKmh: 40.0,
            timestamp: 7.5
        )
        XCTAssertEqual(laneP3?.priority, .p3Preview)
        XCTAssertTrue(laneP3?.renderedDefaultText.contains("請行駛左側兩車道") ?? false)

        // 4. Highway (`roadFRC <= 1`) & long-sentence P2 trigger lead
        let v100 = 100.0 / 3.6
        let dPre100 = NavVoiceGuidanceEngine.dPre(speedMps: v100)
        let dPrev100 = NavVoiceGuidanceEngine.dPreview(speedMps: v100)
        let hwyPlain = makeStep(routeIdx: 1, distFromPrev: 1200, category: .rampOrHighway, atSignal: false, roadFRC: 1, actionSlot: "ramp_exit_right", actionText: "靠右出匝道")
        let hwyLane = makeStep(routeIdx: 1, distFromPrev: 1200, category: .rampOrHighway, atSignal: false, roadFRC: 1, actionSlot: "ramp_exit_right", actionText: "靠右出匝道", laneSlot: "lane_right", laneText: "請行駛右側車道")
        let plainTrig = NavVoiceGuidanceEngine.effectivePreTriggerMeters(step: hwyPlain, nextStep: nil, speedMps: v100, dPreVal: dPre100, dPreviewVal: dPrev100, dChainCloseVal: 140.0)
        let laneTrig = NavVoiceGuidanceEngine.effectivePreTriggerMeters(step: hwyLane, nextStep: nil, speedMps: v100, dPreVal: dPre100, dPreviewVal: dPrev100, dChainCloseVal: 140.0)
        XCTAssertEqual(plainTrig, v100 * 8.5, accuracy: 0.2)
        XCTAssertGreaterThan(plainTrig, dPre100)
        XCTAssertEqual(laneTrig, v100 * 8.5 + v100 * 1.4, accuracy: 0.2)
        XCTAssertLessThanOrEqual(laneTrig, dPrev100 - 40.0)
    }

    /// Verifies intervening unsignalized alley filter (`12...65m`) and raised anti-early-turn safety floor (`max(35, v * 2.5)`).
    func testT20270103AntiEarlyTurnFloorAndUnsignalizedAlleyWindow() {
        // 1. `countInterveningUnsignalizedIntersections`: only alleys within 12...65m before target are counted
        // Cumulative remaining meters along vertices 0..5: [200, 150, 110, 55, 28, 20] (target at vtx 5, cumRem=20)
        // vtx 2 is 90m before target (>65m -> ignored!), vtx 3 is 35m before target (counted!), vtx 4 is 8m (<12m -> ignored!)
        let cumRem: [Double] = [200.0, 150.0, 110.0, 55.0, 28.0, 20.0]
        XCTAssertEqual(
            NavSessionController.countInterveningUnsignalizedIntersections(
                candidates: [2], currentSegIndex: 0, targetVertexIndex: 5, cumulativeRemainingMeters: cumRem
            ),
            0,
            "Alley 90m before target (> 65m) must NOT pin P2"
        )
        XCTAssertEqual(
            NavSessionController.countInterveningUnsignalizedIntersections(
                candidates: [4], currentSegIndex: 0, targetVertexIndex: 5, cumulativeRemainingMeters: cumRem
            ),
            0,
            "Alley 8m before target (< 12m) must NOT count as separate intervening alley"
        )
        XCTAssertEqual(
            NavSessionController.countInterveningUnsignalizedIntersections(
                candidates: [2, 3, 4], currentSegIndex: 0, targetVertexIndex: 5, cumulativeRemainingMeters: cumRem
            ),
            1,
            "Only alley at 35m (12...65m) before target should count"
        )

        // 2. Unsignalized & signalized anti-early-turn emergency floor >= 35m (and v * 2.5 at 60 km/h = 41.67m)
        let unsigStep = makeStep(routeIdx: 1, distFromPrev: 500, atSignal: false, actionSlot: "turn_right", actionText: "右轉")
        var eng40 = NavVoiceGuidanceEngine()
        eng40.reset(steps: [unsigStep], initialSpeedKmh: 40.0)
        _ = eng40.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 500 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        }
        _ = eng40.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 290 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        }
        // Held at 50m (> 35m), released at 34m (<= 35m safety floor — no longer pinned to 22m!)
        XCTAssertNil(eng40.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 50 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        })
        let floorRelease40 = eng40.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 34 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        }
        XCTAssertEqual(floorRelease40?.priority, .p2PreManeuver)
        XCTAssertEqual(floorRelease40?.renderedDefaultText, "前方路口右轉")

        // At 60 km/h (`v * 2.5 = 41.67m`): held at 60m, released at 40m (<= 41.67m)
        var eng60 = NavVoiceGuidanceEngine()
        eng60.reset(steps: [unsigStep], initialSpeedKmh: 60.0)
        _ = eng60.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 500 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        }
        _ = eng60.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 300 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        }
        XCTAssertNil(eng60.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 60 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        })
        let floorRelease60 = eng60.evaluateWithCurrentSpeed(remainingDistanceToStep: { _ in 40 }, currentRouteStepIndex: 1) { _ in
            SHSignalAheadContext(countAhead: 0, interveningSameSideUnsigIntersectionCount: 1)
        }
        XCTAssertEqual(floorRelease60?.priority, .p2PreManeuver)
    }

    /// Verifies 4 Hz predicted sub-ticks never advance `currentStepIndex` and mid-turn heading > 35° / micro-vertices
    /// never prematurely complete a turning step and steal P4 mid-turn.
    func testT20270103PredictedSubTickAndTightenedTurnCompletion() {
        // 1. 4 Hz DR predicted sub-tick gate
        XCTAssertFalse(NavSessionController.shouldEvaluateStepAdvancement(isPredictedSubTick: true, isSimulating: false))
        XCTAssertTrue(NavSessionController.shouldEvaluateStepAdvancement(isPredictedSubTick: false, isSimulating: false))
        XCTAssertTrue(NavSessionController.shouldEvaluateStepAdvancement(isPredictedSubTick: true, isSimulating: true))

        // 2. Mid-turn heading diff 42° (> 35°) on outgoing segment at radialDist 8m (< 15m) -> MUST NOT advance!
        XCTAssertFalse(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnLeft,
            stepVertexIndex: 10,
            projectedSegmentIndex: 11,
            projectedSegmentFraction: 0.6,
            radialDistanceMeters: 8.0,
            currentSpeedKmh: 20.0,
            isSimulating: false,
            currentHeadingDegrees: 42.0,
            outgoingBearingDegrees: 0.0
        ))

        // 3. Micro-vertex (+2 vertices inside intersection) at radialDist 5m (< 12m) with 45° heading error -> MUST NOT advance!
        XCTAssertFalse(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnRight,
            stepVertexIndex: 10,
            projectedSegmentIndex: 12,
            projectedSegmentFraction: 0.5,
            radialDistanceMeters: 5.0,
            currentSpeedKmh: 18.0,
            isSimulating: false,
            currentHeadingDegrees: 135.0,
            outgoingBearingDegrees: 90.0
        ))

        // 4a. True incoming segment (`projectedSegmentIndex == stepVertexIndex - 1`): even at radialDist 6m & aligned -> MUST NOT advance!
        XCTAssertFalse(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnLeft,
            stepVertexIndex: 10,
            projectedSegmentIndex: 9,
            projectedSegmentFraction: 0.9,
            radialDistanceMeters: 6.0,
            currentSpeedKmh: 20.0,
            isSimulating: false,
            currentHeadingDegrees: 10.0,
            outgoingBearingDegrees: 0.0
        ))

        // 4b. Just crossed onto 1st outgoing segment (`projectedSegmentIndex == stepVertexIndex`) at radialDist 2.0m (< 6m) -> MUST NOT advance!
        XCTAssertFalse(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnLeft,
            stepVertexIndex: 10,
            projectedSegmentIndex: 10,
            projectedSegmentFraction: 0.02,
            radialDistanceMeters: 2.0,
            currentSpeedKmh: 20.0,
            isSimulating: false,
            currentHeadingDegrees: 10.0,
            outgoingBearingDegrees: 0.0
        ))

        // 5a. 2-vertex straight outgoing leg (`projectedSegmentIndex == stepVertexIndex`, frac 0.08, radialDist 8m, heading 20° <= 35°) -> ADVANCES!
        XCTAssertTrue(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnLeft,
            stepVertexIndex: 10,
            projectedSegmentIndex: 10,
            projectedSegmentFraction: 0.08,
            radialDistanceMeters: 8.0,
            currentSpeedKmh: 20.0,
            isSimulating: false,
            currentHeadingDegrees: 20.0,
            outgoingBearingDegrees: 0.0
        ))

        // 5b. 2-vertex straight outgoing leg with compass lag (45° > 35°) but radialDist 16m >= 15m & frac 0.12 > 0.05 -> ADVANCES!
        XCTAssertTrue(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnLeft,
            stepVertexIndex: 10,
            projectedSegmentIndex: 10,
            projectedSegmentFraction: 0.12,
            radialDistanceMeters: 16.0,
            currentSpeedKmh: 25.0,
            isSimulating: false,
            currentHeadingDegrees: 45.0,
            outgoingBearingDegrees: 0.0
        ))

        // 5c. Final turn before destination on 2-vertex terminal segment (`stepVertexIndex == 10, projectedSegmentIndex == 10`, frac 0.5, radialDist 20m) -> ADVANCES (never deadlocks)!
        XCTAssertTrue(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnRight,
            stepVertexIndex: 10,
            projectedSegmentIndex: 10,
            projectedSegmentFraction: 0.5,
            radialDistanceMeters: 20.0,
            currentSpeedKmh: 22.0,
            isSimulating: false,
            currentHeadingDegrees: 130.0,
            outgoingBearingDegrees: 90.0
        ))

        // 5d. Sharp turn / U-turn protection: requires >= 10m exit clearance on aligned outgoing leg (7m -> false, 11m -> true)
        XCTAssertFalse(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .uTurn,
            stepVertexIndex: 10,
            projectedSegmentIndex: 10,
            projectedSegmentFraction: 0.1,
            radialDistanceMeters: 7.0,
            currentSpeedKmh: 15.0,
            isSimulating: false,
            currentHeadingDegrees: 10.0,
            outgoingBearingDegrees: 0.0
        ))
        XCTAssertFalse(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .sharpLeft,
            stepVertexIndex: 10,
            projectedSegmentIndex: 10,
            projectedSegmentFraction: 0.1,
            radialDistanceMeters: 7.0,
            currentSpeedKmh: 15.0,
            isSimulating: false,
            currentHeadingDegrees: 10.0,
            outgoingBearingDegrees: 0.0
        ))
        XCTAssertTrue(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .uTurn,
            stepVertexIndex: 10,
            projectedSegmentIndex: 10,
            projectedSegmentFraction: 0.2,
            radialDistanceMeters: 11.0,
            currentSpeedKmh: 18.0,
            isSimulating: false,
            currentHeadingDegrees: 10.0,
            outgoingBearingDegrees: 0.0
        ))
        XCTAssertTrue(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .sharpLeft,
            stepVertexIndex: 10,
            projectedSegmentIndex: 10,
            projectedSegmentFraction: 0.2,
            radialDistanceMeters: 11.0,
            currentSpeedKmh: 18.0,
            isSimulating: false,
            currentHeadingDegrees: 10.0,
            outgoingBearingDegrees: 0.0
        ))

        // 5e. Completed turn on subsequent outgoing segment (`> stepVertexIndex`) & heading aligned 25° (<= 35°) -> ADVANCES!
        XCTAssertTrue(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnLeft,
            stepVertexIndex: 10,
            projectedSegmentIndex: 11,
            projectedSegmentFraction: 0.3,
            radialDistanceMeters: 8.0,
            currentSpeedKmh: 20.0,
            isSimulating: false,
            currentHeadingDegrees: 25.0,
            outgoingBearingDegrees: 0.0
        ))

        // 6. Clearly past intersection fallback: `> stepVertexIndex` & radialDist >= 15m (or >= +2 vertices & >= 12m) -> ADVANCES!
        XCTAssertTrue(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnLeft,
            stepVertexIndex: 10,
            projectedSegmentIndex: 11,
            projectedSegmentFraction: 0.7,
            radialDistanceMeters: 16.0,
            currentSpeedKmh: 25.0,
            isSimulating: false,
            currentHeadingDegrees: 50.0,
            outgoingBearingDegrees: 0.0
        ))
        XCTAssertTrue(NavSessionController.shouldAdvanceCompletedStep(
            maneuver: .turnRight,
            stepVertexIndex: 10,
            projectedSegmentIndex: 12,
            projectedSegmentFraction: 0.2,
            radialDistanceMeters: 13.0,
            currentSpeedKmh: 25.0,
            isSimulating: false,
            currentHeadingDegrees: 140.0,
            outgoingBearingDegrees: 90.0
        ))
    }
}
