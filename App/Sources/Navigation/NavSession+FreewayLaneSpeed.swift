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

    /// Eagerly warms `cachedFreewayVDSnapshot` during Route Preview / Navigation Start / Simulation Start
    /// whenever the route passes through ANY VD-equipped freeway tunnel so live internal tunnel lane speeds
    /// are ALREADY in RAM long before the driver reaches `D_preview(v)` ahead of the entrance portal!
    func prewarmFreewayTunnelCacheIfNeeded(for route: SHCalculatedRoute?) {
        guard themeManager.enableFreewayLaneSpeedAdvisory, let route else { return }
        let hasCatalogTunnel = route.steps.contains(where: {
            ($0.maneuver == .enterTunnel || $0.voiceKey == "enter_tunnel") &&
            LiveFreewayLaneSpeedService.matchTunnelSpec(byName: $0.roadName) != nil
        })
        guard hasCatalogTunnel else { return }
        if let cached = cachedFreewayVDSnapshot,
           Date().timeIntervalSince(cached.observedAt) < LiveFreewayLaneSpeedService.cacheTTLSeconds {
            return
        }
        guard freewayLaneRefreshTask == nil else { return }
        freewayLaneRefreshTask = Task { @MainActor [weak self] in
            defer { self?.freewayLaneRefreshTask = nil }
            if let snapshot = await LiveFreewayLaneSpeedService.shared.latestSnapshot() {
                self?.cachedFreewayVDSnapshot = snapshot
            }
        }
    }

    /// Exact P3 maneuver-preview display distance synchronized with `NavSessionActor`'s voice lead compensation:
    /// `D_preview(v) + voiceLagPredictM + 30m` (~600–800m at 85–110 km/h) so BOTH the Top Banner strip AND the
    /// P3 existing-slot voice preview (`「600 公尺後，請行駛右側車道，進入隧道」`) fire BEFORE entering the tunnel!
    private func tunnelPreviewDisplayDistanceMeters() -> Double {
        let effectiveSpeedMps = Swift.max(
            Swift.max(0.0, currentSpeedKmh / 3.6),
            voiceGuidanceEngine.smoothedSpeedMps
        )
        let dPreview = NavVoiceGuidanceEngine.dPreview(speedMps: effectiveSpeedMps)
        let voiceLeadM = Swift.max(
            currentVoiceLagPredictMeters(),
            effectiveSpeedMps >= (8.0 / 3.6) ? (effectiveSpeedMps * 3.0) : 0.0
        )
        return Swift.min(950.0, dPreview + voiceLeadM + 30.0)
    }

    /// Returns true if the cache should be kept warm in the background (without displaying anything yet):
    /// - Active Navigation: ANY catalog VD tunnel within 5 km ahead (scanning past intervening non-VD tunnels like 烏塗隧道!), OR
    /// - Cruise Radar: vehicle is currently driving on any freeway that has catalog VD tunnels (`N3`/`N3A`/`N4`/`N5`/`N6`).
    private func shouldKeepFreewayTunnelCacheWarm() -> Bool {
        if driveMode == .activeNavigation,
           let route = activeRoute,
           currentStepIndex < route.steps.count {
            let startIdx = Swift.max(0, currentStepIndex - 1)
            let peekEnd = Swift.min(route.steps.count - 1, currentStepIndex + 8)
            for sIdx in startIdx...peekEnd {
                let st = route.steps[sIdx]
                guard (st.maneuver == .enterTunnel || st.voiceKey == "enter_tunnel"),
                      LiveFreewayLaneSpeedService.matchTunnelSpec(byName: st.roadName) != nil else {
                    continue
                }
                let vtx = Swift.min(st.polylineVertexIndex, Swift.max(0, cumulativeRemainingMeters.count - 1))
                let rawDistM: Double = (vtx < cumulativeRemainingMeters.count)
                    ? (remainingDistanceMeters - cumulativeRemainingMeters[vtx])
                    : Self.planarApproxDistanceMeters(currentCoordinate, st.coordinate)
                if rawDistM > -25.0 && rawDistM <= 5_000.0 {
                    return true
                }
            }
        }
        return LiveFreewayLaneSpeedService.highwayCode(routeNumber: currentRouteNumber, roadName: currentRoadName) != nil
    }

    /// Evaluates exact tunnel state (`inside` / `approaching <= D_preview(v) + voiceLead` / `none`) on every tick:
    /// - Exiting a tunnel (`isInTunnel` flips `true -> false`) IMMEDIATELY clears `freewayLaneSpeedAdvisory = nil`!
    /// - Inside a tunnel (`isInTunnel == true`): shows ONLY the exact current tunnel's internal speeds (or `nil` if non-VD tunnel).
    /// - Outside a tunnel (`isInTunnel == false`): displays the tunnel's internal speeds starting at P3 preview distance
    ///   BEFORE the entrance portal so the driver can pick the faster lane before double white lines!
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

        // 1. Evaluate ACTUAL display state (`inside` OR strictly approaching portal within `D_preview(v) + voiceLead`)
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

        // 2. Keep cache silently warm when approaching (<= 5 km) or cruising on a VD-tunnel freeway
        let needsWarmCache = (displayQuery != nil) || shouldKeepFreewayTunnelCacheWarm()
        guard needsWarmCache else { return }

        let needsInitialFetch = (cachedFreewayVDSnapshot == nil)
        guard needsInitialFetch || lastFreewayLaneEvalTimestamp == 0 || (sampleTimestamp - lastFreewayLaneEvalTimestamp) >= 2.0 else {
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
    ///   (from active route's immediate next `enter_tunnel` step, or exact portal GPS geometry in Cruise Radar).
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
        // B1. Active Navigation: inspect the IMMEDIATE next `enter_tunnel` step strictly ahead (`rawDistM > -25m`
        //     to prevent a 1-tick portal-boundary flicker right as `currentStepIndex` advances into the tunnel!).
        if driveMode == .activeNavigation,
           let route = activeRoute,
           currentStepIndex < route.steps.count {
            let startIdx = Swift.max(0, currentStepIndex - 1)
            let peekEnd = Swift.min(route.steps.count - 1, currentStepIndex + 4)
            for sIdx in startIdx...peekEnd {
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
                // Ignore any enter_tunnel step already behind the vehicle (keep -25m seamless portal handoff!)
                guard rawDistM > -25.0 else { continue }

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
                return (.approaching(spec: spec, portalDistanceMeters: Swift.max(0.0, rawDistM)), dir.code, dir.label)
            }
            return nil
        }

        // B2. Cruise Radar (free-drive without route): exact GPS entrance-portal matching (sub-10m precision,
        //     immune to 1-km quantized or missing mileage markers on short approach links!).
        if let hw = LiveFreewayLaneSpeedService.highwayCode(routeNumber: currentRouteNumber, roadName: currentRoadName) {
            if let hit = LiveFreewayLaneSpeedService.matchApproachingTunnelForCruiseByCoordinate(
                highwayCode: hw,
                coordinate: currentCoordinate,
                headingDegrees: currentHeading,
                maxApproachMeters: maxApproachMeters
            ) {
                if hit.spec.name == recentlyExitedTunnelName,
                   (sampleTimestamp - recentlyExitedTunnelTimestamp) >= 0.0,
                   (sampleTimestamp - recentlyExitedTunnelTimestamp) < 15.0 {
                    return nil
                }
                return (.approaching(spec: hit.spec, portalDistanceMeters: hit.portalDistanceMeters), hit.directionCode, hit.directionLabel)
            }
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
