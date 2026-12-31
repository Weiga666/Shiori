import Foundation
import CoreLocation
import ShioriMapCoreSwift

// MARK: - Realistic Arc-Length Simulation Mode (Bug #21 Fix: 1x / 2x Real-World Speed + GPS Snap-Back)

extension NavSessionController {
    public func startSimulation(multiplier: Double = 1.0) {
        guard let route = activeRoute, route.coordinates.count >= 2 else { return }
        simulationSpeedMultiplier = max(0.5, min(3.0, multiplier))
        isSimulating = true
        simDistanceAlongRouteMeters = 0.0
        simClockTimestamp = Date().timeIntervalSince1970
        if cumulativeRemainingMeters.isEmpty {
            cumulativeRemainingMeters = Self.buildCumulativeRemainingTable(for: route.coordinates)
        }
        simTotalPolylineLengthMeters = cumulativeRemainingMeters.first ?? route.totalDistanceMeters
        currentStepIndex = (route.steps.count > 1 && route.steps[0].maneuver == .depart) ? 1 : 0
        activePolylineSegmentIndex = 0
        activePolylineSegmentFraction = 0.0
        activeRouteLinkIndex = 0
        let simVoiceSteps = NavVoiceGuidanceEngine.buildSteps(
            from: route,
            cumulativeRemainingMeters: cumulativeRemainingMeters,
            destinationCoordinate: destinationCoordinate
        )
        voiceGuidanceEngine.reset(steps: simVoiceSteps, initialSpeedKmh: 50.0)
        hasCompletedArrivalForActiveRoute = false
        lastSpokenRouteStepIndex = nil
        lastFreewayLaneEvalTimestamp = 0
        freewayLaneSpeedAdvisory = nil
        wasInTunnelForLaneAdvisory = false
        recentlyExitedTunnelName = ""
        recentlyExitedTunnelTimestamp = 0
        prewarmFreewayTunnelCacheIfNeeded(for: route)
        announcedCameraCoords.removeAll()
        activeSectionSpeedZone = nil
        pendingSectionStartCam = nil
        sectionStartTimestamp = 0
        sectionTraveledMeters = 0
        sectionLastCoord = nil
        lastSectionOverspeedVoiceTimestamp = 0
        lastSectionTargetSpeedKmh = nil
        tripRecorder.syncActiveSectionZoneAverage(nil)
        lastSnappedLinkID = nil
        lastCommittedSnap = nil
        pendingSwitchLinkID = nil
        pendingSwitchCount = 0
        lastReliableTravelHeadingDeg = nil

        // v1.0.21 Thermal Fix: Pause hardware GPS/IMU/Compass while simulating to save battery & heat!
        sensorFusion.stop()
        // v1.0.21 Voice Fix: Clear any stale utterance cleanly before starting simulation voice
        audioManager.stopAllPlayback()
        if themeManager.canSpeakTurnGuidance {
            audioManager.enqueuePrompt(slotID: "sim_start") // 「導航模擬開始」
        }
        let waitedForSimStart = themeManager.canSpeakTurnGuidance && audioManager.isBusySpeaking
        simTask?.cancel()
        simTask = Task { @MainActor [weak self] in
            // Let "導航模擬開始" finish cleanly before the first INIT_CHECK telemetry tick
            try? await Task.sleep(for: .milliseconds(1200))
            guard let self, !Task.isCancelled, self.isSimulating else { return }
            if waitedForSimStart {
                var extraWaitedMs = 0
                while !Task.isCancelled, extraWaitedMs < 1800,
                      self.isSimulating, self.audioManager.isBusySpeaking {
                    try? await Task.sleep(for: .milliseconds(100))
                    extraWaitedMs += 100
                }
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, self.isSimulating else { break }
                await self.stepSimulation(dtSeconds: 0.1)
            }
        }
    }

    public func setSimulationSpeedMultiplier(_ multiplier: Double) {
        simulationSpeedMultiplier = max(0.5, min(3.0, multiplier))
    }

    /// Bug #93 (v1.0.27): Set live simulated navigation target speed (nil = auto road speed limit, or fixed 10...140 km/h).
    public func setSimulationCustomSpeed(enabled: Bool, kmh: Double? = nil) {
        simulationUseCustomSpeed = enabled
        if let k = kmh {
            let clamped = max(10.0, min(140.0, k))
            simulationCustomSpeedKmh = clamped
            if isDeveloperDebugMode {
                developerMockSpeedKmh = clamped
            }
        }
    }

    public func stopSimulation(restoreRealLocation: Bool = true, playEndPrompt: Bool = true, stopAudio: Bool = true) {
        let wasSimulating = isSimulating
        isSimulating = false
        simTask?.cancel()
        simTask = nil
        if wasSimulating {
            if stopAudio {
                audioManager.stopAllPlayback()
            }
            if playEndPrompt && themeManager.canSpeakTurnGuidance {
                audioManager.enqueuePrompt(slotID: "sim_end") // 「導航模擬結束」
            }
            if restoreRealLocation {
                if !isDeveloperDebugMode {
                    sensorFusion.start()
                }
                lastSnappedLinkID = nil
                lastCommittedSnap = nil
                pendingSwitchLinkID = nil
                pendingSwitchCount = 0
                lastReliableTravelHeadingDeg = nil
                if isDeveloperDebugMode {
                    Task { @MainActor [weak self] in
                        await self?.injectDeveloperTelemetryTick(dtSeconds: 0.0)
                    }
                } else if let realSample = lastRealHardwareSample {
                    rawGPSCoordinate = realSample.coordinate
                    currentCoordinate = realSample.coordinate
                    currentSpeedKmh = realSample.speedKmh
                    Task { @MainActor [weak self] in
                        await self?.processTelemetrySample(realSample)
                    }
                }
            }
        }
    }

    func stepSimulation(dtSeconds: Double) async {
        guard let route = activeRoute,
              route.coordinates.count >= 2,
              cumulativeRemainingMeters.count == route.coordinates.count else {
            stopSimulation(restoreRealLocation: true, playEndPrompt: false)
            return
        }

        if simDistanceAlongRouteMeters >= simTotalPolylineLengthMeters {
            // Bug #130 (v1.0.58): End navigation cleanly on arrival WITHOUT cutting off the arrival voice!
            completeNavigationOnArrival(emitFallbackVoiceIfNotSpoken: voiceGuidanceEngine.state != .arrived)
            return
        }

        // Bug #93 (v1.0.27): Honor user-configured custom simulation speed (10...140 km/h) when enabled;
        // otherwise use realistic Taiwan road speed profile (urban ~48 km/h, expressway/freeway ~85 km/h).
        let nextStep = (currentStepIndex < route.steps.count) ? route.steps[currentStepIndex] : nil
        var cruiseKmh: Double
        if simulationUseCustomSpeed {
            cruiseKmh = max(10.0, min(140.0, simulationCustomSpeedKmh))
        } else {
            let isHighway = (nextStep?.roadFRC ?? 5) <= 1 || isOnElevatedRoad
            cruiseKmh = isHighway ? 85.0 : Double(max(38, min(55, currentSpeedLimitKmh > 0 ? currentSpeedLimitKmh : 48)))
            if let st = nextStep,
               st.maneuver != .straight && st.maneuver != .depart && st.maneuver != .arrive,
               distanceToNextManeuverMeters < 45.0 {
                cruiseKmh = min(cruiseKmh, 28.0)
            }
        }

        let stepMeters = (cruiseKmh / 3.6) * dtSeconds * simulationSpeedMultiplier
        simDistanceAlongRouteMeters = min(simTotalPolylineLengthMeters, simDistanceAlongRouteMeters + stepMeters)
        simClockTimestamp += dtSeconds * simulationSpeedMultiplier

        let targetRemaining = max(0.0, simTotalPolylineLengthMeters - simDistanceAlongRouteMeters)
        let (coord, brg) = Self.sampleAlongRoute(
            coordinates: route.coordinates,
            cumulativeRemaining: cumulativeRemainingMeters,
            targetRemainingMeters: targetRemaining
        )

        let fakeSample = SHFusedTelemetrySample(
            timestamp: simClockTimestamp,
            coordinate: coord,
            altitudeMeters: 15.0,
            relativeClimb8sMeters: 0.0,
            deltaPitchDegrees: 0.0,
            speedKmh: cruiseKmh,
            headingDegrees: brg,
            hasReliableMovementHeading: true,
            isDeadReckoningInTunnel: false,
            inferredLayerLock: preferences.startLayer
        )
        await processTelemetrySample(fakeSample)
    }

    static func sampleAlongRoute(
        coordinates: [CLLocationCoordinate2D],
        cumulativeRemaining: [Double],
        targetRemainingMeters: Double
    ) -> (CLLocationCoordinate2D, Double) {
        guard coordinates.count >= 2 else {
            return (coordinates.first ?? CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468), 0.0)
        }
        // cumulativeRemaining is monotonically decreasing from index 0 to count-1 (0.0)
        var lo = 0
        var hi = coordinates.count - 2
        while lo < hi {
            let mid = (lo + hi) / 2
            if cumulativeRemaining[mid + 1] > targetRemainingMeters {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let segStartRem = cumulativeRemaining[lo]
        let segEndRem = cumulativeRemaining[lo + 1]
        let segLen = max(1e-4, segStartRem - segEndRem)
        let frac = max(0.0, min(1.0, (segStartRem - targetRemainingMeters) / segLen))
        let a = coordinates[lo]
        let b = coordinates[lo + 1]
        let coord = CLLocationCoordinate2D(
            latitude: a.latitude + (b.latitude - a.latitude) * frac,
            longitude: a.longitude + (b.longitude - a.longitude) * frac
        )
        let brg = bearingDegrees(from: a, to: b)
        return (coord, brg)
    }
}
