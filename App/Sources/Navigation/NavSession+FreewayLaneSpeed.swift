import Foundation
import CoreLocation
import ShioriMapCoreSwift

// MARK: - Geometry-Driven Taiwan Freeway Tunnel Live Per-Lane Speed Advisory
// Strictly driven by map-matched `isInTunnel` + `currentRoadName` (when inside) and exact
// `route.steps` `enter_tunnel` distance `0 < rawDistM <= D_preview(v)` (when approaching).
// NEVER guesses tunnel presence from approximate mileage ranges, and ALWAYS clears immediately on exit!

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

    /// Exact P3 maneuver-preview display distance `D_preview(v)` (`min(800m, max(300m, v * 22s))`).
    private func tunnelPreviewDisplayDistanceMeters() -> Double {
        let effectiveSpeedMps = Swift.max(
            Swift.max(0.0, currentSpeedKmh / 3.6),
            voiceGuidanceEngine.smoothedSpeedMps
        )
        return NavVoiceGuidanceEngine.dPreview(speedMps: effectiveSpeedMps)
    }

    /// Evaluates exact tunnel state (`inside` / `approaching <= D_preview(v)` / `none`) on every real/sim tick:
    /// - Exiting a tunnel (`isInTunnel` flips `true -> false`) IMMEDIATELY clears `freewayLaneSpeedAdvisory = nil`!
    /// - Inside a tunnel (`isInTunnel == true`): shows ONLY the exact current tunnel's internal speeds (or `nil` if non-VD tunnel).
    /// - Outside a tunnel (`isInTunnel == false`): silently pre-fetches within 3 km of the immediate next VD tunnel,
    ///   and displays ONLY when strictly within `0 < rawDistM <= D_preview(v)` of its entrance portal!
    func updateFreewayLaneSpeedAdvisory(sampleTimestamp: TimeInterval) {
        guard themeManager.enableFreewayLaneSpeedAdvisory, driveMode != .idle, driveMode != .routePreview else {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            wasInTunnelForLaneAdvisory = false
            return
        }

        // Track physical tunnel exit immediately (zero lag!)
        if wasInTunnelForLaneAdvisory && !isInTunnel {
            wasInTunnelForLaneAdvisory = false
            if let exitingName = freewayLaneSpeedAdvisory?.tunnelName {
                recentlyExitedTunnelName = exitingName
                recentlyExitedTunnelTimestamp = sampleTimestamp
            }
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
        } else if isInTunnel {
            wasInTunnelForLaneAdvisory = true
        }

        let displayRadiusM = tunnelPreviewDisplayDistanceMeters()
        let prefetchRadiusM = Swift.max(3_000.0, displayRadiusM + 1_200.0)

        // 1. Determine if we should silently pre-fetch VDLive.xml (within 3 km ahead or inside a VD tunnel)
        guard let prefetchQuery = resolveTunnelQuery(maxApproachMeters: prefetchRadiusM, sampleTimestamp: sampleTimestamp) else {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
            return
        }

        // 2. Determine if we are inside the ACTUAL display state (`inside` OR strictly `<= D_preview(v)` before portal)
        let displayQuery = resolveTunnelQuery(maxApproachMeters: displayRadiusM, sampleTimestamp: sampleTimestamp)
        if let dq = displayQuery, let snap = cachedFreewayVDSnapshot {
            let syncResolved = LiveFreewayLaneSpeedService.resolveAdvisory(
                snapshot: snap,
                mode: dq.mode,
                directionCode: dq.dirCode,
                directionLabel: dq.dirLabel
            )
            if freewayLaneSpeedAdvisory != syncResolved {
                freewayLaneSpeedAdvisory = syncResolved
            }
        } else if displayQuery == nil {
            if freewayLaneSpeedAdvisory != nil {
                freewayLaneSpeedAdvisory = nil
            }
        }

        // 3. Background cache refresh (60s TTL inside service actor, check at most once every 2s unless cache is empty)
        let needsInitialFetch = (cachedFreewayVDSnapshot == nil)
        guard needsInitialFetch || lastFreewayLaneEvalTimestamp == 0 || (sampleTimestamp - lastFreewayLaneEvalTimestamp) >= 2.0 else {
            return
        }
        lastFreewayLaneEvalTimestamp = sampleTimestamp

        guard freewayLaneRefreshTask == nil else { return }
        _ = prefetchQuery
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
            guard let freshDisplay = self.resolveTunnelQuery(maxApproachMeters: liveDisplayRadius, sampleTimestamp: liveClock) else {
                if self.freewayLaneSpeedAdvisory != nil {
                    self.freewayLaneSpeedAdvisory = nil
                }
                return
            }
            let resolved = LiveFreewayLaneSpeedService.resolveAdvisory(
                snapshot: snapshot,
                mode: freshDisplay.mode,
                directionCode: freshDisplay.dirCode,
                directionLabel: freshDisplay.dirLabel
            )
            if self.freewayLaneSpeedAdvisory != resolved {
                self.freewayLaneSpeedAdvisory = resolved
            }
        }
    }

    /// Pure geometry-driven tunnel query resolver:
    /// - When `isInTunnel == true`: ONLY matches the EXACT tunnel the vehicle is physically inside (`currentRoadName`,
    ///   with exact-mileage fallback only for unnamed sub-links while `isInTunnel == true`). NEVER peeks ahead!
    /// - When `isInTunnel == false`: ONLY matches an upcoming tunnel strictly ahead within `maxApproachMeters`
    ///   (from active route's immediate next `enter_tunnel` step, or verified mileage in Cruise Radar).
    private func resolveTunnelQuery(
        maxApproachMeters: Double,
        sampleTimestamp: TimeInterval
    ) -> (mode: SHTunnelQueryMode, dirCode: String, dirLabel: String)? {
        // CASE A: PHYSICALLY INSIDE A TUNNEL (`snap.isTunnel == true`)
        if isInTunnel {
            let matchedSpec: SHFreewayTunnelSpec? = {
                if let byName = LiveFreewayLaneSpeedService.matchTunnelSpec(byName: currentRoadName) {
                    return byName
                }
                // Unnamed sub-link inside a known freeway tunnel (e.g. short `蔣渭水高速公路` tunnel link between 南港 & 石碇).
                // NEVER fall back if `currentRoadName` already explicitly names another tunnel (e.g. 烏塗隧道)!
                if !currentRoadName.contains("隧道"),
                   let hw = LiveFreewayLaneSpeedService.highwayCode(routeNumber: currentRouteNumber, roadName: currentRoadName),
                   let km = currentRouteMileageKm {
                    return LiveFreewayLaneSpeedService.matchInsideTunnelByMileage(highwayCode: hw, mileageKm: km)
                }
                return nil
            }()
            // Non-VD tunnels (e.g. 烏塗隧道, 自強隧道, 中崙路地下道) MUST immediately return nil!
            guard let spec = matchedSpec else { return nil }
            let dir = resolveStableDirection(for: spec, routeStepVertexIndex: nil)
            return (.inside(spec: spec), dir.code, dir.label)
        }

        // CASE B: OUTSIDE ANY TUNNEL (`snap.isTunnel == false`)
        // B1. Active Navigation: inspect the IMMEDIATE next `enter_tunnel` step strictly ahead (`rawDistM > 0`)!
        if driveMode == .activeNavigation,
           let route = activeRoute,
           currentStepIndex < route.steps.count {
            let peekEnd = Swift.min(route.steps.count - 1, currentStepIndex + 4)
            for sIdx in currentStepIndex...peekEnd {
                let st = route.steps[sIdx]
                guard st.maneuver == .enterTunnel || st.voiceKey == "enter_tunnel" else {
                    continue
                }
                let vtx = Swift.min(st.polylineVertexIndex, Swift.max(0, cumulativeRemainingMeters.count - 1))
                let rawDistM: Double
                if vtx < cumulativeRemainingMeters.count {
                    rawDistM = remainingDistanceMeters - cumulativeRemainingMeters[vtx]
                } else {
                    rawDistM = Self.planarApproxDistanceMeters(currentCoordinate, st.coordinate)
                }
                // Ignore any enter_tunnel step already behind the vehicle!
                guard rawDistM > 5.0 else { continue }

                // Stop at the VERY FIRST upcoming tunnel ahead (never skip over an intervening tunnel to show a farther one!)
                guard rawDistM <= maxApproachMeters,
                      let spec = LiveFreewayLaneSpeedService.matchTunnelSpec(byName: st.roadName) else {
                    return nil
                }
                // Never re-flash a tunnel we literally just exited within the last 15s
                if spec.name == recentlyExitedTunnelName,
                   (sampleTimestamp - recentlyExitedTunnelTimestamp) >= 0.0,
                   (sampleTimestamp - recentlyExitedTunnelTimestamp) < 15.0 {
                    return nil
                }
                let dir = resolveStableDirection(for: spec, routeStepVertexIndex: st.polylineVertexIndex)
                return (.approaching(spec: spec, portalDistanceMeters: rawDistM), dir.code, dir.label)
            }
            return nil
        }

        // B2. Cruise Radar (free-drive without route): strictly approaching portal within `0.02 km .. maxApproachMeters`
        if let hw = LiveFreewayLaneSpeedService.highwayCode(routeNumber: currentRouteNumber, roadName: currentRoadName),
           let km = currentRouteMileageKm {
            // Determine direction from routeDirection or heading
            let probeSpec = LiveFreewayLaneSpeedService.tunnelCatalog.first(where: { $0.highwayCode == hw })
            guard let probe = probeSpec else { return nil }
            let dir = LiveFreewayLaneSpeedService.resolveDirection(
                for: probe,
                routeDirection: currentRouteDirection,
                headingDegrees: currentHeading
            )
            guard let hit = LiveFreewayLaneSpeedService.matchApproachingTunnelForCruise(
                highwayCode: hw,
                directionCode: dir.code,
                mileageKm: km,
                maxApproachMeters: maxApproachMeters
            ) else {
                return nil
            }
            if hit.spec.name == recentlyExitedTunnelName,
               (sampleTimestamp - recentlyExitedTunnelTimestamp) >= 0.0,
               (sampleTimestamp - recentlyExitedTunnelTimestamp) < 15.0 {
                return nil
            }
            return (.approaching(spec: hit.spec, portalDistanceMeters: hit.portalDistanceMeters), dir.code, dir.label)
        }

        return nil
    }

    /// Determines stable freeway direction (`N`/`S` or `E`/`W`) using the macro vector along the tunnel polyline
    /// during active navigation (preventing brief S-curve headings from flipping `南下 <-> 北上`!), falling back to
    /// `currentRouteDirection` / `currentHeading`.
    private func resolveStableDirection(
        for spec: SHFreewayTunnelSpec,
        routeStepVertexIndex: Int?
    ) -> (code: String, label: String) {
        if driveMode == .activeNavigation, let route = activeRoute, route.coordinates.count >= 2 {
            let baseIdx = routeStepVertexIndex ?? activePolylineSegmentIndex
            let startIdx = Swift.max(0, Swift.min(route.coordinates.count - 2, baseIdx))
            let endIdx = Swift.min(route.coordinates.count - 1, startIdx + 12)
            if endIdx > startIdx {
                let a = route.coordinates[startIdx]
                let b = route.coordinates[endIdx]
                if Self.planarApproxDistanceMeters(a, b) >= 120.0 {
                    let macroHdg = Self.bearingDegrees(from: a, to: b)
                    return LiveFreewayLaneSpeedService.resolveDirection(
                        for: spec,
                        routeDirection: "",
                        headingDegrees: macroHdg
                    )
                }
            }
        }
        return LiveFreewayLaneSpeedService.resolveDirection(
            for: spec,
            routeDirection: currentRouteDirection,
            headingDegrees: currentHeading
        )
    }
}
