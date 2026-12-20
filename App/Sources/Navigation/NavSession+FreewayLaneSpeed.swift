import Foundation
import CoreLocation
import ShioriMapCoreSwift

// MARK: - Taiwan Freeway Tunnel Live Per-Lane Speed Advisory (Top Banner Inline + Existing-Slot P3 Preview)

extension NavSessionController {

    /// Supplies an EXISTING `SHVoiceSlotCatalog` lane slot (`lane_left` / `lane_middle` / `lane_right`)
    /// to `NavVoiceGuidanceEngine` for an approaching tunnel P3 preview — zero new voice phrases!
    func tunnelVoiceLaneOverride(for step: SHVoiceGuidanceStep) -> (slotID: String, text: String)? {
        guard themeManager.enableFreewayLaneSpeedAdvisory,
              step.isTunnelOrUnderpassEntry,
              step.laneSlotID == nil,
              let adv = freewayLaneSpeedAdvisory else {
            return nil
        }
        return LiveFreewayLaneSpeedService.existingVoiceLaneSlot(for: adv)
    }

    /// Computes the exact P3 maneuver-preview display distance `D_preview(v)` (`min(800m, max(300m, v * 22s))`)
    /// so the inline top-banner tunnel lane speed strip appears at the exact same moment as the P3 voice preview!
    private func tunnelPreviewDisplayDistanceMeters() -> Double {
        let effectiveSpeedMps = Swift.max(
            Swift.max(0.0, currentSpeedKmh / 3.6),
            voiceGuidanceEngine.smoothedSpeedMps
        )
        return NavVoiceGuidanceEngine.dPreview(speedMps: effectiveSpeedMps)
    }

    /// Evaluates whether the vehicle is approaching (silently pre-fetching <= 3 km, displaying strictly at `D_preview(v)`)
    /// or inside a VD-equipped Taiwan freeway tunnel, and IMMEDIATELY dismisses the banner strip upon exiting the tunnel!
    /// Uses the @MainActor `cachedFreewayVDSnapshot` mirror to update `freewayLaneSpeedAdvisory` SYNCHRONOUSLY on the
    /// exact tick `D_preview(v)` is crossed so the Top Banner and P3 voice preview fire together on frame 0.
    func updateFreewayLaneSpeedAdvisory(sampleTimestamp: TimeInterval) {
        guard themeManager.enableFreewayLaneSpeedAdvisory, driveMode != .idle, driveMode != .routePreview else {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            wasInTunnelForLaneAdvisory = false
            return
        }

        // Immediate Tunnel-Exit Dismissal (zero throttle lag!):
        // As soon as map-matching exits the tunnel (`isInTunnel`: true -> false), collapse the banner immediately
        // and suppress brief exit-portal re-triggers for the tunnel we just exited.
        if wasInTunnelForLaneAdvisory && !isInTunnel {
            wasInTunnelForLaneAdvisory = false
            if let exitingName = freewayLaneSpeedAdvisory?.tunnelName {
                recentlyExitedTunnelName = exitingName
                recentlyExitedTunnelTimestamp = sampleTimestamp
            }
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            return
        }
        if isInTunnel {
            wasInTunnelForLaneAdvisory = true
        }

        let displayRadiusM = tunnelPreviewDisplayDistanceMeters()
        let prefetchRadiusM = Swift.max(3_000.0, displayRadiusM + 1_200.0)

        guard let context = resolveActiveOrApproachingTunnelContext(maxLookaheadMeters: prefetchRadiusM) else {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            return
        }

        guard let prefetchMatch = LiveFreewayLaneSpeedService.matchActiveOrApproachingTunnel(
            context: context,
            maxApproachMeters: prefetchRadiusM,
            isCurrentlyInTunnel: isInTunnel
        ) else {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            return
        }

        // Suppress brief re-flash of a tunnel we just physically exited within the last 20 seconds (same clock domain!)
        if !isInTunnel,
           prefetchMatch.spec.name == recentlyExitedTunnelName,
           (sampleTimestamp - recentlyExitedTunnelTimestamp) >= 0.0,
           (sampleTimestamp - recentlyExitedTunnelTimestamp) < 20.0 {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            return
        }

        // 1. Synchronous zero-latency resolution from @MainActor cached snapshot (keeps HUD & P3 voice in lockstep!)
        if let snap = cachedFreewayVDSnapshot {
            let syncResolved = LiveFreewayLaneSpeedService.resolveAdvisory(
                snapshot: snap,
                context: context,
                maxApproachMeters: displayRadiusM,
                isCurrentlyInTunnel: isInTunnel
            )
            if freewayLaneSpeedAdvisory != syncResolved {
                freewayLaneSpeedAdvisory = syncResolved
            }
        } else if freewayLaneSpeedAdvisory != nil {
            freewayLaneSpeedAdvisory = nil
        }

        // 2. Background refresh (actor enforces 60s TTL, throttled to check at most once per 2s)
        guard lastFreewayLaneEvalTimestamp == 0 || (sampleTimestamp - lastFreewayLaneEvalTimestamp) >= 2.0 else {
            return
        }
        lastFreewayLaneEvalTimestamp = sampleTimestamp

        guard freewayLaneRefreshTask == nil else { return }
        freewayLaneRefreshTask = Task { @MainActor [weak self] in
            defer { self?.freewayLaneRefreshTask = nil }
            let snapshot = await LiveFreewayLaneSpeedService.shared.latestSnapshot()
            guard let self, let snapshot else { return }
            self.cachedFreewayVDSnapshot = snapshot
            guard self.themeManager.enableFreewayLaneSpeedAdvisory,
                  self.driveMode != .idle,
                  self.driveMode != .routePreview else {
                self.freewayLaneSpeedAdvisory = nil
                return
            }

            let liveClock = self.isSimulating ? self.simClockTimestamp : Date().timeIntervalSince1970
            let liveDisplayRadius = self.tunnelPreviewDisplayDistanceMeters()
            guard let freshCtx = self.resolveActiveOrApproachingTunnelContext(maxLookaheadMeters: liveDisplayRadius + 500.0) else {
                self.freewayLaneSpeedAdvisory = nil
                return
            }
            let resolved = LiveFreewayLaneSpeedService.resolveAdvisory(
                snapshot: snapshot,
                context: freshCtx,
                maxApproachMeters: liveDisplayRadius,
                isCurrentlyInTunnel: self.isInTunnel
            )
            if let adv = resolved,
               !self.isInTunnel,
               adv.tunnelName == self.recentlyExitedTunnelName,
               (liveClock - self.recentlyExitedTunnelTimestamp) >= 0.0,
               (liveClock - self.recentlyExitedTunnelTimestamp) < 20.0 {
                if self.freewayLaneSpeedAdvisory != nil {
                    self.freewayLaneSpeedAdvisory = nil
                }
                return
            }
            if self.freewayLaneSpeedAdvisory != resolved {
                self.freewayLaneSpeedAdvisory = resolved
            }
        }
    }

    /// Resolves tunnel freeway context from either an upcoming `enter_tunnel` route step (strictly AHEAD of vehicle!)
    /// OR current map-matched freeway telemetry.
    private func resolveActiveOrApproachingTunnelContext(
        maxLookaheadMeters: Double
    ) -> LiveFreewayLaneSpeedService.FreewayContext? {
        // 1. Active navigation: check upcoming route steps strictly AHEAD (`rawDistM >= -30m`) within `maxLookaheadMeters`!
        if driveMode == .activeNavigation,
           let route = activeRoute,
           currentStepIndex < route.steps.count {
            let peekEnd = Swift.min(route.steps.count - 1, currentStepIndex + 5)
            for sIdx in currentStepIndex...peekEnd {
                let st = route.steps[sIdx]
                guard let tunnelSpec = LiveFreewayLaneSpeedService.matchTunnelSpec(byName: st.roadName) else {
                    continue
                }
                let vtx = Swift.min(st.polylineVertexIndex, Swift.max(0, cumulativeRemainingMeters.count - 1))
                // Signed remaining distance to tunnel portal: negative means portal is ALREADY behind us!
                let rawDistM: Double
                if vtx < cumulativeRemainingMeters.count {
                    rawDistM = remainingDistanceMeters - cumulativeRemainingMeters[vtx]
                } else {
                    rawDistM = Self.planarApproxDistanceMeters(currentCoordinate, st.coordinate)
                }
                guard rawDistM >= -30.0 && rawDistM <= maxLookaheadMeters else { continue }

                let outgoingHdg = Self.outgoingStepBearing(polyline: route.coordinates, vertexIndex: st.polylineVertexIndex) ?? currentHeading
                return LiveFreewayLaneSpeedService.identifyFreewayContext(
                    routeNumber: currentRouteNumber,
                    roadName: st.roadName,
                    routeDirection: currentRouteDirection,
                    mileageKm: currentRouteMileageKm,
                    headingDegrees: outgoingHdg,
                    coordinate: currentCoordinate,
                    explicitTunnel: tunnelSpec,
                    explicitPortalDistanceMeters: Swift.max(0.0, rawDistM)
                )
            }
        }

        // 2. Live map-matched freeway telemetry (handles being INSIDE the tunnel & Cruise Radar approach!)
        return LiveFreewayLaneSpeedService.identifyFreewayContext(
            routeNumber: currentRouteNumber,
            roadName: currentRoadName,
            routeDirection: currentRouteDirection,
            mileageKm: currentRouteMileageKm,
            headingDegrees: currentHeading,
            coordinate: currentCoordinate
        )
    }
}
