import Foundation
import CoreLocation
import ShioriMapCoreSwift

// MARK: - Nationwide Taiwan Freeway Live Per-Lane Speed Advisory & Voice Integration

extension NavSessionController {

    /// Determines whether a live faster-lane voice suffix may be safely appended onto a P3 maneuver preview.
    /// Strictly blocks exits, turns, steps that already carry mandatory turn-lane guidance, and no-lane-change tunnels.
    public static func shouldAttachLaneSpeedToPreview(
        step: SHVoiceGuidanceStep?,
        advisory: SHFreewayLaneSpeedAdvisory
    ) -> Bool {
        guard !advisory.isInsideNoLaneChangeTunnel,
              advisory.recommendedLane != .balanced,
              advisory.speedDeltaKmh >= 4 else {
            return false
        }
        guard let step else { return false }
        guard step.laneSlotID == nil, !step.isDestination else { return false }
        switch step.actionSlotID {
        case "enter_freeway", "enter_freeway_left", "enter_freeway_right",
             "enter_tunnel", "go_straight", "keep_left", "keep_right":
            return true
        default:
            return false
        }
    }

    /// Evaluates whether the vehicle is currently on OR approaching (within 3.5 km along active route)
    /// any Taiwan national freeway, refreshes official Freeway Bureau TISVCloud `VDLive.xml` (60s TTL),
    /// updates `freewayLaneSpeedAdvisory` for the HUD card, and emits non-conflicting P3 voice advisories.
    func updateFreewayLaneSpeedAdvisory(sampleTimestamp: TimeInterval) {
        guard themeManager.enableFreewayLaneSpeedAdvisory, driveMode != .idle, driveMode != .routePreview else {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            return
        }
        guard lastFreewayLaneEvalTimestamp == 0 || (sampleTimestamp - lastFreewayLaneEvalTimestamp) >= 2.0 else {
            return
        }
        lastFreewayLaneEvalTimestamp = sampleTimestamp

        guard let context = resolveActiveOrApproachingFreewayContext() else {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            if announcedHsuehshanApproachDirection != nil {
                announcedHsuehshanApproachDirection = nil
            }
            return
        }

        // Trigger non-blocking background refresh (60s cache inside LiveFreewayLaneSpeedService actor)
        guard freewayLaneRefreshTask == nil else { return }
        let evalTimestamp = sampleTimestamp
        freewayLaneRefreshTask = Task { @MainActor [weak self] in
            defer { self?.freewayLaneRefreshTask = nil }
            let snapshot = await LiveFreewayLaneSpeedService.shared.latestSnapshot()
            guard let self, let snapshot else { return }
            guard self.themeManager.enableFreewayLaneSpeedAdvisory,
                  self.driveMode != .idle,
                  self.driveMode != .routePreview,
                  let freshCtx = self.resolveActiveOrApproachingFreewayContext() else {
                self.freewayLaneSpeedAdvisory = nil
                return
            }

            let resolved = LiveFreewayLaneSpeedService.resolveAdvisory(
                snapshot: snapshot,
                context: freshCtx
            )
            if self.freewayLaneSpeedAdvisory != resolved {
                self.freewayLaneSpeedAdvisory = resolved
            }
            if let adv = resolved {
                self.maybeSpeakProactiveFreewayLaneAdvisory(adv, sampleTimestamp: evalTimestamp)
            }
        }
    }

    /// Resolves freeway context from either current map-matched road OR an imminent freeway/Hsuehshan entry step on route.
    private func resolveActiveOrApproachingFreewayContext() -> LiveFreewayLaneSpeedService.FreewayContext? {
        if let onFreeway = LiveFreewayLaneSpeedService.identifyFreewayContext(
            routeNumber: currentRouteNumber,
            roadName: currentRoadName,
            routeDirection: currentRouteDirection,
            mileageKm: currentRouteMileageKm,
            headingDegrees: currentHeading,
            coordinate: currentCoordinate
        ) {
            return onFreeway
        }

        // Active navigation pre-entry lookahead: if an upcoming step within 3.5 km enters a national freeway
        // (especially Freeway 5 / Hsuehshan Tunnel), pre-load its live lane speed advisory before merging!
        guard driveMode == .activeNavigation,
              let route = activeRoute,
              currentStepIndex < route.steps.count else {
            return nil
        }

        let peekEnd = Swift.min(route.steps.count - 1, currentStepIndex + 3)
        for sIdx in currentStepIndex...peekEnd {
            let st = route.steps[sIdx]
            let isFreewayEntry = (st.voiceKey == "enter_freeway" ||
                                  st.voiceKey == "enter_freeway_left" ||
                                  st.voiceKey == "enter_freeway_right" ||
                                  st.roadName.contains("雪山隧道") ||
                                  st.roadName.contains("國道") ||
                                  st.roadName.contains("高速公路"))
            guard isFreewayEntry else { continue }
            let vtx = Swift.min(st.polylineVertexIndex, Swift.max(0, cumulativeRemainingMeters.count - 1))
            let distM: Double
            if vtx < cumulativeRemainingMeters.count {
                distM = Swift.max(0.0, remainingDistanceMeters - cumulativeRemainingMeters[vtx])
            } else {
                distM = Self.planarApproxDistanceMeters(currentCoordinate, st.coordinate)
            }
            guard distM <= 3_500.0 else { continue }

            let outgoingHdg = Self.outgoingStepBearing(polyline: route.coordinates, vertexIndex: st.polylineVertexIndex) ?? currentHeading
            if let upcomingCtx = LiveFreewayLaneSpeedService.identifyFreewayContext(
                routeNumber: "",
                roadName: st.roadName,
                routeDirection: "",
                mileageKm: nil,
                headingDegrees: outgoingHdg,
                coordinate: st.coordinate
            ) {
                return upcomingCtx
            }
        }
        return nil
    }

    /// Speaks a non-intrusive P3 freeway lane-speed recommendation:
    /// 1. Dedicated Hsuehshan Tunnel pre-entry prompt (`350m .. 2.2km` before portal, once per approach)
    /// 2. Nationwide freeway strong-delta prompt (`>= 8 km/h` spread while cruising >= 20 km/h, 5-min cooldown),
    ///    strictly suppressed within 2 km of an upcoming exit ramp or inside double-white-line tunnels.
    private func maybeSpeakProactiveFreewayLaneAdvisory(
        _ advisory: SHFreewayLaneSpeedAdvisory,
        sampleTimestamp: TimeInterval
    ) {
        guard themeManager.enableVoiceGuidance,
              themeManager.enableFreewayLaneSpeedAdvisory,
              !advisory.isInsideNoLaneChangeTunnel,
              advisory.recommendedLane != .balanced else {
            return
        }

        // Never suggest shifting to a faster lane if we are about to exit the freeway or take a ramp within 2 km!
        if isApproachingFreewayExitWithin(meters: 2_000.0) {
            return
        }

        // Never interrupt active navigation speech or imminent safety alert
        guard !audioManager.isSpeakingNavigationPostManeuver,
              !audioManager.isSpeakingSafetyAlert else {
            return
        }

        let voiceKey = "\(advisory.highwayCode)_\(advisory.directionCode)_\(advisory.recommendedLane.rawValue)"

        // Priority A: Hsuehshan Tunnel pre-entry window (350m .. 2200m before tunnel portal)
        if advisory.isHsuehshanTunnelApproach,
           advisory.speedDeltaKmh >= 4,
           let portalDist = advisory.distanceToTunnelPortalMeters,
           portalDist >= 350.0 && portalDist <= 2_200.0,
           announcedHsuehshanApproachDirection != advisory.directionCode {
            announcedHsuehshanApproachDirection = advisory.directionCode
            lastFreewayLaneVoiceTimestamp = sampleTimestamp
            lastFreewayLaneVoiceKey = voiceKey
            let tokens = LiveFreewayLaneSpeedService.standaloneVoiceAdvisoryTokens(
                advisory: advisory,
                language: audioManager.voiceLanguage
            )
            if !tokens.isEmpty {
                audioManager.enqueueSafetyTokens(
                    tokens,
                    priority: .p3Preview,
                    deferBehindActiveNavigation: true
                )
            }
            return
        }

        // Priority B: Any Taiwan national freeway mainline with significant speed advantage (>= 8 km/h)
        guard currentSpeedKmh >= 20.0 || isSimulating,
              advisory.speedDeltaKmh >= 8 else {
            return
        }
        let elapsed = sampleTimestamp - lastFreewayLaneVoiceTimestamp
        let minCooldown: TimeInterval = (voiceKey == lastFreewayLaneVoiceKey) ? 300.0 : 90.0
        guard lastFreewayLaneVoiceTimestamp == 0 || elapsed >= minCooldown else {
            return
        }

        lastFreewayLaneVoiceTimestamp = sampleTimestamp
        lastFreewayLaneVoiceKey = voiceKey
        let tokens = LiveFreewayLaneSpeedService.standaloneVoiceAdvisoryTokens(
            advisory: advisory,
            language: audioManager.voiceLanguage
        )
        if !tokens.isEmpty {
            audioManager.enqueueSafetyTokens(
                tokens,
                priority: .p3Preview,
                deferBehindActiveNavigation: true
            )
        }
    }

    private func isApproachingFreewayExitWithin(meters limit: Double) -> Bool {
        guard driveMode == .activeNavigation,
              let route = activeRoute,
              currentStepIndex < route.steps.count else {
            return false
        }
        let step = route.steps[currentStepIndex]
        let isExitOrTurn: Bool = {
            switch step.voiceKey {
            case "exit_freeway", "exit_freeway_left", "exit_freeway_right",
                 "exit_expressway", "exit_expressway_left", "exit_expressway_right",
                 "ramp_exit_right", "ramp_keep_right", "ramp_keep_left":
                return true
            default:
                return Self.isTurningManeuver(step.maneuver)
            }
        }()
        return isExitOrTurn && distanceToNextManeuverMeters <= limit
    }
}
