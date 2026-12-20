import Foundation
import CoreLocation
import ShioriMapCoreSwift

// MARK: - Taiwan Freeway Tunnel Live Per-Lane Speed Advisory (HUD + Existing-Slot P3 Tunnel Preview)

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

    /// Evaluates whether the vehicle is approaching or inside a VD-equipped Taiwan freeway tunnel,
    /// refreshes Freeway Bureau `VDLive.xml` (with `tw.live` N5 JSON fallback), and updates the HUD card.
    /// Automatically hides the card (`nil`) on open non-tunnel roads.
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

        guard let context = resolveActiveOrApproachingTunnelContext(),
              LiveFreewayLaneSpeedService.matchActiveOrApproachingTunnel(context: context) != nil else {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            return
        }

        // Trigger non-blocking background refresh (60s TTL cache inside LiveFreewayLaneSpeedService)
        guard freewayLaneRefreshTask == nil else { return }
        freewayLaneRefreshTask = Task { @MainActor [weak self] in
            defer { self?.freewayLaneRefreshTask = nil }
            let snapshot = await LiveFreewayLaneSpeedService.shared.latestSnapshot()
            guard let self, let snapshot else { return }
            guard self.themeManager.enableFreewayLaneSpeedAdvisory,
                  self.driveMode != .idle,
                  self.driveMode != .routePreview,
                  let freshCtx = self.resolveActiveOrApproachingTunnelContext() else {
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
        }
    }

    /// Resolves tunnel freeway context from either current road telemetry OR an upcoming `enter_tunnel` route step.
    private func resolveActiveOrApproachingTunnelContext() -> LiveFreewayLaneSpeedService.FreewayContext? {
        // 1. Check upcoming route steps first during active navigation so even while still on a ramp or
        //    interchange approaching a tunnel (e.g. 國3南港系統 -> 國5雪山隧道), the HUD card loads immediately!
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
                let distM: Double
                if vtx < cumulativeRemainingMeters.count {
                    distM = Swift.max(0.0, remainingDistanceMeters - cumulativeRemainingMeters[vtx])
                } else {
                    distM = Self.planarApproxDistanceMeters(currentCoordinate, st.coordinate)
                }
                let maxLookaheadM = tunnelSpec.approachWindowKm * 1000.0
                guard distM <= maxLookaheadM else { continue }

                let outgoingHdg = Self.outgoingStepBearing(polyline: route.coordinates, vertexIndex: st.polylineVertexIndex) ?? currentHeading
                return LiveFreewayLaneSpeedService.identifyFreewayContext(
                    routeNumber: currentRouteNumber,
                    roadName: st.roadName,
                    routeDirection: currentRouteDirection,
                    mileageKm: currentRouteMileageKm,
                    headingDegrees: outgoingHdg,
                    coordinate: currentCoordinate,
                    explicitTunnel: tunnelSpec,
                    explicitPortalDistanceMeters: distM
                )
            }
        }

        // 2. Fall back to live map-matched freeway telemetry (works in both Cruise Radar & Active Navigation)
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
