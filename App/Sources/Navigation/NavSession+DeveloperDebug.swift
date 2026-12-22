import Foundation
import CoreLocation
import ShioriMapCoreSwift

// MARK: - Developer Debug Mode (Long-press Settings to enter / exit & restore real GPS)

extension NavSessionController {
    public var voiceEngineDebugSnapshot: SHVoiceEngineDebugSnapshot {
        let v = voiceGuidanceEngine.smoothedSpeedMps
        let stateStr: String
        switch voiceGuidanceEngine.state {
        case .initCheck:    stateStr = "INIT_CHECK"
        case .preview:      stateStr = "PREVIEW"
        case .preManeuver:  stateStr = "PRE_MANEUVER"
        case .waitComplete: stateStr = "WAIT_COMPLETE"
        case .postManeuver: stateStr = "POST_MANEUVER"
        case .arrived:      stateStr = "ARRIVED"
        }
        return SHVoiceEngineDebugSnapshot(
            stateLabel: stateStr,
            activeStepIndex: voiceGuidanceEngine.activeIndex,
            totalEffectiveSteps: voiceGuidanceEngine.steps.count,
            smoothedSpeedKmh: v * 3.6,
            dCloseMeters: NavVoiceGuidanceEngine.dClose(speedMps: v),
            dPreMeters: NavVoiceGuidanceEngine.dPre(speedMps: v),
            dPostP4MinMeters: NavVoiceGuidanceEngine.dPostP4Min(speedMps: v),
            dPreviewMeters: NavVoiceGuidanceEngine.dPreview(speedMps: v),
            snappedLinkID: lastSnappedLinkID,
            roadName: currentRoadName,
            laneLabel: currentLaneLabel,
            isElevated: isOnElevatedRoad,
            speedLimitKmh: currentSpeedLimitKmh,
            lastVoiceSummary: lastVoiceDebugSummary
        )
    }

    public func enterDeveloperDebugMode() {
        guard !isDeveloperDebugMode else { return }
        isDeveloperDebugMode = true
        isPickingDebugOriginOnMap = false
        isDeveloperAutoDriving = false
        developerVirtualOriginCoordinate = currentCoordinate
        developerVirtualOriginLabel = currentRoadName.isEmpty ? "目前位置" : currentRoadName
        developerMockHeadingDeg = currentHeading
        developerMockSpeedKmh = 0.0
        developerClockTimestamp = Date().timeIntervalSince1970
        startDeveloperDebugTicker()
        Task { @MainActor [weak self] in
            await self?.injectDeveloperTelemetryTick(dtSeconds: 0.0)
        }
    }

    public func exitDeveloperDebugMode() {
        guard isDeveloperDebugMode else { return }
        stopSimulation(restoreRealLocation: false, playEndPrompt: false)
        isDeveloperAutoDriving = false
        isPickingDebugOriginOnMap = false
        isDeveloperDebugMode = false
        developerDebugTask?.cancel()
        developerDebugTask = nil
        developerVirtualOriginCoordinate = nil
        developerVirtualOriginLabel = ""
        developerMockSpeedKmh = 0.0
        refreshIdleTimerAndPerformanceMode()

        // Clear hysteresis & immediately restore live real hardware GPS location
        resetSnapAndAlertState()
        if let realSample = lastRealHardwareSample {
            rawGPSCoordinate = realSample.coordinate
            currentCoordinate = realSample.coordinate
            currentHeading = realSample.headingDegrees
            currentSpeedKmh = realSample.speedKmh
            Task { @MainActor [weak self] in
                await self?.processTelemetrySample(realSample)
            }
        }
    }

    public func setDeveloperVirtualOrigin(
        _ coordinate: CLLocationCoordinate2D,
        label: String,
        headingDegrees: Double? = nil,
        speedKmh: Double? = nil
    ) async {
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }
        if !isDeveloperDebugMode {
            enterDeveloperDebugMode()
        }
        stopSimulation(restoreRealLocation: false, playEndPrompt: false)
        isPickingDebugOriginOnMap = false
        developerVirtualOriginCoordinate = coordinate
        developerVirtualOriginLabel = label
        if let hdg = headingDegrees {
            developerMockHeadingDeg = fmod(hdg + 360.0, 360.0)
        }
        if let spd = speedKmh {
            developerMockSpeedKmh = max(0.0, min(140.0, spd))
        }
        developerClockTimestamp = Date().timeIntervalSince1970
        resetSnapAndAlertState()
        currentCoordinate = coordinate
        rawGPSCoordinate = coordinate
        currentHeading = developerMockHeadingDeg
        currentSpeedKmh = developerMockSpeedKmh
        await injectDeveloperTelemetryTick(dtSeconds: 0.0)
    }

    public func applyDeveloperMockKinematics(headingDegrees: Double, speedKmh: Double) {
        developerMockHeadingDeg = fmod(headingDegrees + 360.0, 360.0)
        developerMockSpeedKmh = max(0.0, min(140.0, speedKmh))
        // Bug #93 (v1.0.27): Adjusting speed slider while simulating immediately applies as custom simulation speed!
        if isSimulating && developerMockSpeedKmh >= 10.0 {
            simulationUseCustomSpeed = true
            simulationCustomSpeedKmh = developerMockSpeedKmh
        }
        guard isDeveloperDebugMode, !isSimulating else { return }
        Task { @MainActor [weak self] in
            await self?.injectDeveloperTelemetryTick(dtSeconds: 0.0)
        }
    }

    public func setDeveloperAutoDriving(_ enabled: Bool) {
        guard isDeveloperDebugMode else { return }
        isDeveloperAutoDriving = enabled
        if enabled && developerMockSpeedKmh < 10.0 {
            developerMockSpeedKmh = 50.0
        }
        refreshIdleTimerAndPerformanceMode()
        startDeveloperDebugTicker()
    }

    public func triggerDeveloperVoiceTest(_ kind: SHDeveloperVoiceTestKind) {
        switch kind {
        case .p3Preview:
            let tokens: [SHVoiceToken] = [
                SHVoiceToken(slotID: "dist_500m", text: "500 公尺後", pauseAfter: true),
                SHVoiceToken(slotID: "lane_left_two", text: "請行駛左側兩車道", pauseAfter: true),
                SHVoiceToken(slotID: "prefix_at_signal", text: "在紅綠燈", pauseAfter: false),
                SHVoiceToken(slotID: "turn_left", text: "左轉", pauseAfter: false)
            ]
            lastVoiceDebugSummary = "[P3] 500 公尺後，請行駛左側兩車道，在紅綠燈左轉"
            audioManager.enqueueNavigationTokens(tokens, priority: .p3Preview)
        case .p2PreManeuver:
            let tokens: [SHVoiceToken] = [
                SHVoiceToken(slotID: "prefix_at_signal", text: "在紅綠燈", pauseAfter: false),
                SHVoiceToken(slotID: "turn_right", text: "右轉", pauseAfter: true),
                SHVoiceToken(slotID: "connector_then", text: "然後", pauseAfter: true),
                SHVoiceToken(slotID: "prefix_ahead", text: "前方", pauseAfter: false),
                SHVoiceToken(slotID: "enter_expressway", text: "進入快速道路", pauseAfter: false)
            ]
            lastVoiceDebugSummary = "[P2] 在紅綠燈右轉，然後，前方進入快速道路"
            audioManager.enqueueNavigationTokens(tokens, priority: .p2PreManeuver)
        case .s10Preempt:
            let p3Tokens: [SHVoiceToken] = [
                SHVoiceToken(slotID: "dist_400m", text: "400 公尺後", pauseAfter: true),
                SHVoiceToken(slotID: "lane_right", text: "請行駛右側車道", pauseAfter: true),
                SHVoiceToken(slotID: "prefix_at_signal", text: "在紅綠燈", pauseAfter: false),
                SHVoiceToken(slotID: "turn_right", text: "右轉", pauseAfter: false)
            ]
            audioManager.enqueueNavigationTokens(p3Tokens, priority: .p3Preview)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard let self else { return }
                let p2Tokens: [SHVoiceToken] = [
                    SHVoiceToken(slotID: "lane_right", text: "請行駛右側車道", pauseAfter: true),
                    SHVoiceToken(slotID: "prefix_at_signal", text: "在紅綠燈", pauseAfter: false),
                    SHVoiceToken(slotID: "turn_right", text: "右轉", pauseAfter: false)
                ]
                self.lastVoiceDebugSummary = "[S10 P2 搶斷 P3] 請行駛右側車道，在紅綠燈右轉"
                self.audioManager.enqueueNavigationTokens(p2Tokens, priority: .p2PreManeuver)
            }
        case .p1Arrival:
            let tokens = NavVoiceGuidanceEngine.buildArrivalAnnouncement(side: .right)
            lastVoiceDebugSummary = "[P1] 已抵達目的地，位於您的右側"
            audioManager.enqueueNavigationTokens(tokens, priority: .p1Arrival)
        case .sectionSpeed:
            let tokens: [SHVoiceToken] = [
                SHVoiceToken(slotID: "section_enter", text: "進入區間測速", pauseAfter: true),
                SHVoiceToken(slotID: "limit_60", text: "限速 60 公里", pauseAfter: false)
            ]
            lastVoiceDebugSummary = "[安全 P2] 進入區間測速，限速 60 公里"
            audioManager.enqueueSafetyTokens(tokens, priority: .p2PreManeuver)
        }
    }

    func resetSnapAndAlertState() {
        lastSnappedLinkID = nil
        lastCommittedSnap = nil
        pendingSwitchLinkID = nil
        pendingSwitchCount = 0
        lastReliableTravelHeadingDeg = nil
        lastDoorplateUpdateTimestamp = 0
        announcedCameraCoords.removeAll()
        activeAnnouncedCamera = nil
        activeAnnouncedCameras.removeAll()
        activeSectionSpeedZone = nil
        pendingSectionStartCam = nil
        sectionStartTimestamp = 0
        sectionTraveledMeters = 0
        sectionLastCoord = nil
        sawSectionEndGateAhead = false
        announcedSectionEndApproaching = false
        lastSectionOverspeedVoiceTimestamp = 0
        lastSectionTargetSpeedKmh = nil
        freewayLaneSpeedAdvisory = nil
        lastFreewayLaneEvalTimestamp = 0
        wasInTunnelForLaneAdvisory = false
        recentlyExitedTunnelName = ""
        recentlyExitedTunnelTimestamp = 0
        tripRecorder.syncActiveSectionZoneAverage(nil)
    }

    func startDeveloperDebugTicker() {
        developerDebugTask?.cancel()
        guard isDeveloperDebugMode else { return }
        developerDebugTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isDeveloperDebugMode else { break }
                let intervalMs: Int = self.isDeveloperAutoDriving ? 100 : 1000
                try? await Task.sleep(for: .milliseconds(intervalMs))
                guard !Task.isCancelled, self.isDeveloperDebugMode else { break }
                if !self.isSimulating {
                    await self.injectDeveloperTelemetryTick(dtSeconds: Double(intervalMs) / 1000.0)
                }
            }
        }
    }

    func injectDeveloperTelemetryTick(dtSeconds: Double) async {
        guard isDeveloperDebugMode, var coord = developerVirtualOriginCoordinate else { return }
        if developerClockTimestamp <= 0 {
            developerClockTimestamp = Date().timeIntervalSince1970
        }
        if isDeveloperAutoDriving && dtSeconds > 0 && developerMockSpeedKmh > 0.5 {
            // Advance virtual origin along snapped road heading (or user-selected mock heading)
            let driveHeading = lastCommittedSnap?.roadHeadingDegrees ?? developerMockHeadingDeg
            developerMockHeadingDeg = driveHeading
            let moveMeters = (developerMockSpeedKmh / 3.6) * dtSeconds
            let rad = driveHeading * .pi / 180.0
            let cosLat = max(0.2, cos(coord.latitude * .pi / 180.0))
            coord = CLLocationCoordinate2D(
                latitude: coord.latitude + (cos(rad) * moveMeters) / 111_132.0,
                longitude: coord.longitude + (sin(rad) * moveMeters) / (111_320.0 * cosLat)
            )
            developerVirtualOriginCoordinate = coord
        }
        developerClockTimestamp += max(0.05, dtSeconds)
        let sample = SHFusedTelemetrySample(
            timestamp: developerClockTimestamp,
            coordinate: coord,
            altitudeMeters: 15.0,
            relativeClimb8sMeters: 0.0,
            deltaPitchDegrees: 0.0,
            speedKmh: isDeveloperAutoDriving ? developerMockSpeedKmh : developerMockSpeedKmh,
            headingDegrees: developerMockHeadingDeg,
            hasReliableMovementHeading: true,
            isDeadReckoningInTunnel: false,
            inferredLayerLock: preferences.startLayer
        )
        await processTelemetrySample(sample)
    }
}
