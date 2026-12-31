import Foundation
import CoreLocation
import ShioriMapCoreSwift

// MARK: - Section Speed Enforcement Zone Monitor (Bug #43/#44, Req #53, Audit #5 & #8)

extension NavSessionController {
    func cancelActiveSectionSpeedZone() {
        activeSectionSpeedZone = nil
        pendingSectionStartCam = nil
        sectionLastCoord = nil
        sawSectionEndGateAhead = false
        announcedSectionEndApproaching = false
        sectionStartedIsElevated = false
        sectionStartedIsTunnel = false
        sectionStartedRoadName = ""
        sectionOffCorridorSamples = 0
        lastSectionOverspeedVoiceTimestamp = 0
        lastSectionTargetSpeedKmh = nil
        sectionBaselineLocked = false
        sectionLastEndCamDistanceMeters = nil
        sectionLastEndCamCoordinate = nil
        sectionEndCamMissingSamples = 0
        tripRecorder.syncActiveSectionZoneAverage(nil)
    }

    func updateSectionSpeedZoneMonitor(
        rawCams: [SHSpeedCameraAlert],
        gateEvents: [SHVirtualGateEvent],
        snap: SHRoadSnapInfo?,
        corridorFix: SHSectionCorridorFix? = nil,
        timestamp: TimeInterval,
        isPredictedSubTick: Bool = false
    ) {
        guard driveMode != .idle else {
            cancelActiveSectionSpeedZone()
            return
        }

        // Bug #39 + #43/#44 Fix: Track ONLY verified alerts.sqlite Section Speed START gates (section_start with a paired end camera)
        if activeSectionSpeedZone == nil,
           let startCandidate = rawCams.first(where: {
               $0.cameraType == .sectionStart && $0.pairedCameraID > 0 && $0.sectionLengthMeters > 0 && $0.distanceMeters <= 120.0
           }) {
            pendingSectionStartCam = startCandidate
        }

        // Bug #43 & #44 Fix: Strictly stay active from Start Gate until paired section_end gate is crossed,
        // OR cleanly cancel if the vehicle genuinely left the section corridor.
        if var zone = activeSectionSpeedZone {
            let endCam = rawCams.first(where: { $0.id == zone.endCameraID })

            // Lock the corridor baseline from the first committed NON-ramp snap (start gates frequently sit at an
            // on-ramp merge, e.g. 台64 新店端: surface ramp `elv=0` -> elevated mainline `elv=1`).
            if !sectionBaselineLocked, !isPredictedSubTick, let s = snap, !s.isRamp {
                sectionStartedIsElevated = s.isElevated
                sectionStartedIsTunnel = s.isTunnel
                sectionStartedRoadName = s.roadName
                sectionBaselineLocked = true
            }

            if let endC = endCam {
                // Primary corridor proof: the paired END gate is reachable ahead along the road / active route topology.
                sawSectionEndGateAhead = true
                sectionLastEndCamDistanceMeters = endC.distanceMeters
                sectionLastEndCamCoordinate = endC.coordinate
                sectionOffCorridorSamples = 0
                sectionEndCamMissingSamples = 0
            } else if !isPredictedSubTick {
                // Vertical-layer exit (e.g. leaving the 64 viaduct for the surface road directly underneath, which the
                // horizontal corridor distance alone cannot tell apart). Baseline is locked from a non-ramp snap.
                let layerExited: Bool = {
                    guard sectionBaselineLocked, let s = snap else { return false }
                    return (sectionStartedIsElevated && !s.isElevated && !s.isRamp && s.distanceMeters <= 16.0) ||
                        (sectionStartedIsTunnel && !s.isTunnel && !isDeadReckoningInTunnel && s.distanceMeters <= 14.0) ||
                        (!sectionStartedIsElevated && !sectionStartedIsTunnel && s.isElevated && !s.isRamp && s.distanceMeters <= 16.0)
                }()
                if let fix = corridorFix {
                    // Secondary corridor proof: stay within the official zone corridor polyline (alerts.sqlite)
                    // while travelling in its direction. Robust on mountain roads / tunnels / forks where the
                    // cruise topology follower may not reach the END gate.
                    let headingDiff = abs(fmod(currentHeading - fix.corridorHeadingDegrees + 540.0, 360.0) - 180.0)
                    let headingOK = currentSpeedKmh < 8.0 || headingDiff <= 60.0
                    let lateralOK = fix.lateralMeters <= 40.0 && headingOK
                    if layerExited || !lateralOK {
                        sectionOffCorridorSamples += 1
                        if sectionOffCorridorSamples >= (layerExited ? 3 : 4) {
                            cancelActiveSectionSpeedZone()
                            return
                        }
                    } else {
                        sectionOffCorridorSamples = 0
                    }
                } else if sawSectionEndGateAhead {
                    // No corridor polyline: the END gate was being tracked but vanished while still far away ->
                    // the vehicle exited at an intermediate interchange. Cancel silently (no "區間測速結束" / no record).
                    let lastEndDist = sectionLastEndCamDistanceMeters ?? 0.0
                    let distToEndGate = sectionLastEndCamCoordinate.map {
                        Self.planarApproxDistanceMeters(currentCoordinate, $0)
                    } ?? 0.0
                    if lastEndDist > 150.0 && distToEndGate > 150.0 {
                        sectionEndCamMissingSamples += 1
                        if sectionEndCamMissingSamples >= 4 {
                            cancelActiveSectionSpeedZone()
                            return
                        }
                    }
                } else if let s = snap {
                    // Last-resort fallback (no corridor polyline AND END gate never resolved along topology).
                    let roadNameDiverged: Bool = {
                        guard sectionBaselineLocked, sectionTraveledMeters >= 80.0, !s.isRamp else { return false }
                        guard !s.roadName.isEmpty, !sectionStartedRoadName.isEmpty else { return false }
                        return s.roadName != sectionStartedRoadName &&
                            !s.roadName.contains(sectionStartedRoadName) &&
                            !sectionStartedRoadName.contains(s.roadName)
                    }()
                    let openSkyNoEndGateAhead = !isDeadReckoningInTunnel &&
                        !s.isTunnel &&
                        sectionTraveledMeters >= 280.0
                    if layerExited || roadNameDiverged || openSkyNoEndGateAhead {
                        sectionOffCorridorSamples += 1
                        let cancelThreshold = layerExited ? 3 : 4
                        if sectionOffCorridorSamples >= cancelThreshold {
                            cancelActiveSectionSpeedZone()
                            return
                        }
                    } else {
                        sectionOffCorridorSamples = 0
                    }
                }
            }
            // User Request #7 (v1.0.26): Do NOT announce "前方即將通過區間測速終點" before the end gate.

            let crossedEndGate = zone.endCameraID > 0 && gateEvents.contains(where: { $0.cameraID == zone.endCameraID })
            let nearEndGateCam = (endCam?.distanceMeters ?? 9999.0) <= 15.0
            // Corridor along/remaining is trusted only when it agrees with the distance actually driven (guards against
            // mis-paired zones whose corridor loops back onto itself, where the projection is ambiguous).
            let consistentFix: SHSectionCorridorFix? = corridorFix.flatMap { fix in
                let expectedRemaining = Double(zone.zoneLengthMeters) - sectionTraveledMeters
                let tolerance = max(300.0, Double(zone.zoneLengthMeters) * 0.25)
                return (fix.lateralMeters <= 40.0 && abs(expectedRemaining - fix.remainingMeters) <= tolerance) ? fix : nil
            }
            // Only treat the END gate as passed when it was last seen right in front of the vehicle (<= 150m) and the
            // corridor projection (when available) agrees we reached its end, never when it merely disappeared because
            // the vehicle exited the corridor far before it or the topology follower briefly lost it.
            let corridorConfirmsEnd = consistentFix.map { $0.remainingMeters <= 40.0 } ?? true
            let passedEndGate = sawSectionEndGateAhead && endCam == nil &&
                (sectionLastEndCamDistanceMeters ?? .infinity) <= 150.0 &&
                corridorConfirmsEnd &&
                (currentSpeedKmh >= 5.0 || isSimulating)
            // END reached along the official corridor polyline (covers zones whose END gate the topology follower misses).
            let corridorEndReached: Bool = {
                guard endCam == nil, let fix = consistentFix else { return false }
                return fix.remainingMeters <= 20.0 &&
                    sectionTraveledMeters >= Double(zone.zoneLengthMeters) * 0.6 &&
                    (currentSpeedKmh >= 5.0 || isSimulating)
            }()
            let corridorTimeout = sectionTraveledMeters >= Double(zone.zoneLengthMeters) + 500.0
            if crossedEndGate || nearEndGateCam || passedEndGate || corridorEndReached || corridorTimeout {
                let verifiedEndPass = crossedEndGate || nearEndGateCam || passedEndGate || corridorEndReached
                if verifiedEndPass {
                    let finalElapsed = max(0.5, timestamp - sectionStartTimestamp)
                    let finalAvgKmh = (sectionTraveledMeters > 20.0)
                        ? ((sectionTraveledMeters / finalElapsed) * 3.6)
                        : zone.averageSpeedKmh
                    // Audit #5 (v1.0.25): Single authoritative Section Speed completion event sent to TripBlackBox!
                    tripRecorder.recordCompletedSectionZone(
                        startCameraID: zone.startCameraID,
                        coordinate: currentCoordinate,
                        timestamp: timestamp,
                        averageSpeedKmh: finalAvgKmh,
                        speedLimitKmh: zone.speedLimitKmh,
                        zoneLengthMeters: zone.zoneLengthMeters
                    )
                    if themeManager.canSpeakSectionSpeed {
                        // Bug #54 Fix: Yield to imminent P2 navigation turn (<= 150m); otherwise protect end-gate speech.
                        let nearNextNavTurn = (driveMode == .activeNavigation) && (activeRoute != nil) && (distanceToNextManeuverMeters <= 150.0)
                        let vLang = audioManager.voiceLanguage
                        audioManager.enqueueSafetyTokens(
                            [SHVoiceToken(slotID: "section_ended", text: SHVoiceSlotCatalog.defaultText(for: "section_ended", language: vLang), pauseAfter: false)],
                            priority: .p2PreManeuver,
                            protected: !nearNextNavTurn,
                            deferBehindActiveNavigation: true,
                            expiresAfterSeconds: 4.0,
                            cameraID: nil
                        )
                        // Req #76: Playful Safe-Pass Easter Egg (egg_camera_passed) if cleared section zone within legal limit!
                        if themeManager.canSpeakEasterEgg && zone.speedLimitKmh > 0 && finalAvgKmh <= Double(zone.speedLimitKmh + themeManager.overspeedToleranceKmh) {
                            audioManager.enqueueEasterEggPrompt(slotID: "egg_camera_passed", cooldownSeconds: 90.0, allowQueueIfBusy: true)
                        }
                    }
                } else {
                    tripRecorder.syncActiveSectionZoneAverage(nil)
                }
                cancelActiveSectionSpeedZone()
                return
            }

            if let prevC = sectionLastCoord {
                let delta = min(150.0, Self.planarApproxDistanceMeters(prevC, currentCoordinate))
                sectionTraveledMeters += delta
            }
            sectionLastCoord = currentCoordinate
            let elapsed = max(0.5, timestamp - sectionStartTimestamp)
            zone.traveledMeters = sectionTraveledMeters
            zone.elapsedSeconds = elapsed
            zone.averageSpeedKmh = (sectionTraveledMeters / elapsed) * 3.6
            if let endC = endCam {
                zone.remainingMeters = max(0.0, endC.distanceMeters)
            } else if let fix = consistentFix {
                zone.remainingMeters = max(0.0, fix.remainingMeters)
            } else {
                zone.remainingMeters = max(0.0, Double(zone.zoneLengthMeters) - sectionTraveledMeters)
            }
            tripRecorder.syncActiveSectionZoneAverage(zone.averageSpeedKmh)

            // Req #53 (v1.0.24) + Req #68/#69 (v1.0.30) + Req #71 (v1.0.31): Section Speed Recommended Recovery Speed
            // - Upper cap is `speedLimitKmh + overspeedToleranceKmh` (e.g. 速限 + 10 km/h grace tolerance!).
            // - Exact integer recommended speed is ALWAYS computed for HUD `均速/建議`.
            // - Overspeed voice TTS (`slotID: section_overspeed_prefix`) continues to floor to multiples of 10 km/h ("可報低不可報高"),
            //   capped at `speedLimitKmh + overspeedToleranceKmh`.
            let tol = Double(themeManager.overspeedToleranceKmh)
            let graceLimitKmh = zone.speedLimitKmh + themeManager.overspeedToleranceKmh
            let rawTargetKmh: Double
            if zone.speedLimitKmh > 0 {
                let remM = max(1.0, zone.remainingMeters)
                let totalEffM = zone.traveledMeters + remM
                let minLegalTimeSec = totalEffM / (Double(zone.speedLimitKmh) / 3.6)
                let remTimeBudgetSec = minLegalTimeSec - elapsed
                rawTargetKmh = (remTimeBudgetSec > 1.0) ? ((remM / remTimeBudgetSec) * 3.6) : 10.0
                if zone.traveledMeters >= 20.0 {
                    zone.recommendedExactSpeedKmh = min(graceLimitKmh, max(10, Int(floor(rawTargetKmh))))
                } else {
                    zone.recommendedExactSpeedKmh = graceLimitKmh
                }
            } else {
                rawTargetKmh = 0.0
                zone.recommendedExactSpeedKmh = nil
            }

            let isAvgOverGrace = themeManager.enableOverspeedWarning &&
                zone.speedLimitKmh > 0 &&
                zone.traveledMeters >= 120.0 &&
                elapsed >= 5.0 &&
                zone.averageSpeedKmh > (Double(zone.speedLimitKmh) + tol)

            if isAvgOverGrace {
                let floored10 = max(10, Int(floor(rawTargetKmh / 10.0)) * 10)
                let targetKmh = min(graceLimitKmh, floored10)
                zone.recommendedTargetSpeedKmh = targetKmh

                // Adaptive cadence: repeat every 35s while overspeeding, or earlier after 20s if target drops another >=10 km/h
                let sinceLast = timestamp - lastSectionOverspeedVoiceTimestamp
                let tierDropped = lastSectionTargetSpeedKmh.map { targetKmh <= ($0 - 10) } ?? false
                let shouldSpeakNow = (lastSectionOverspeedVoiceTimestamp == 0) ||
                    (sinceLast >= 35.0) ||
                    (tierDropped && sinceLast >= 20.0)
                if shouldSpeakNow && themeManager.canSpeakSectionSpeed && themeManager.canSpeakOverspeedAlert {
                    lastSectionOverspeedVoiceTimestamp = timestamp
                    lastSectionTargetSpeedKmh = targetKmh
                    let vLang = audioManager.voiceLanguage
                    let targetSpeedPhrase: String = {
                        switch vLang {
                        case .english: return "\(targetKmh) kilometers per hour"
                        case .japanese: return "時速\(targetKmh)キロです"
                        case .traditionalChinese: return " \(targetKmh) 公里"
                        }
                    }()
                    let targetSpeedSlotID = SHVoiceSlotCatalog.sectionRecommendedSpeedSlotID(forKmh: targetKmh)
                    let tokens: [SHVoiceToken] = [
                        SHVoiceToken(slotID: "section_overspeed_prefix", text: SHVoiceSlotCatalog.defaultText(for: "section_overspeed_prefix", language: vLang), pauseAfter: false),
                        SHVoiceToken(
                            slotID: targetSpeedSlotID,
                            text: targetSpeedPhrase,
                            pauseAfter: false
                        )
                    ]
                    let nearNextNavTurn = (driveMode == .activeNavigation) && (activeRoute != nil) && (distanceToNextManeuverMeters <= 150.0)
                    audioManager.enqueueSafetyTokens(
                        tokens,
                        priority: .p2PreManeuver,
                        protected: !nearNextNavTurn,
                        deferBehindActiveNavigation: true,
                        expiresAfterSeconds: 4.0,
                        cameraID: zone.endCameraID > 0 ? zone.endCameraID : zone.startCameraID
                    )
                }
            } else {
                zone.recommendedTargetSpeedKmh = nil
            }

            activeSectionSpeedZone = zone
            return
        }

        // Bug #39 Fix: Require a verified pending section_start Section Speed Start Gate before entering!
        guard let pending = pendingSectionStartCam,
              pending.cameraType == .sectionStart,
              pending.pairedCameraID > 0,
              pending.sectionLengthMeters > 0 else {
            return
        }

        // Entry trigger 1: Exact Virtual Gate crossing for THIS verified pending Section Speed Start Gate
        // (strictly match `ev.cameraID == pending.id` so a cross-layer camera 20m overhead can NEVER falsely start!).
        if gateEvents.contains(where: { ev in
            ev.cameraID == pending.id &&
            Self.planarApproxDistanceMeters(
                pending.coordinate,
                CLLocationCoordinate2D(latitude: ev.latitude, longitude: ev.longitude)
            ) <= 45.0
        }) {
            startSectionSpeedZone(
                startCameraID: pending.id,
                endCameraID: pending.pairedCameraID,
                speedLimitKmh: pending.speedLimitKmh > 0 ? pending.speedLimitKmh : (snap?.speedLimitKmh ?? 0),
                zoneLengthMeters: pending.sectionLengthMeters,
                roadName: pending.roadName.isEmpty ? currentRoadName : pending.roadName,
                coordinate: pending.coordinate,
                timestamp: timestamp,
                snap: snap
            )
            pendingSectionStartCam = nil
            return
        }

        // Entry trigger 2: Pending start gate crossed closely (<= 15m or just dropped behind vehicle)
        let stillAhead = rawCams.contains(where: { $0.id == pending.id })
        let distFromPending = Self.planarApproxDistanceMeters(currentCoordinate, pending.coordinate)
        if !stillAhead && distFromPending > 250.0 {
            // Driver turned off onto another road before reaching the start gate -> clear stale pending gate!
            pendingSectionStartCam = nil
            return
        }
        let veryClose = pending.distanceMeters <= 15.0
        let justPassed = !stillAhead && distFromPending <= 85.0 && (currentSpeedKmh >= 5.0 || isSimulating)
        if veryClose || justPassed {
            startSectionSpeedZone(
                startCameraID: pending.id,
                endCameraID: pending.pairedCameraID,
                speedLimitKmh: pending.speedLimitKmh > 0 ? pending.speedLimitKmh : (snap?.speedLimitKmh ?? 0),
                zoneLengthMeters: pending.sectionLengthMeters,
                roadName: pending.roadName.isEmpty ? currentRoadName : pending.roadName,
                coordinate: pending.coordinate,
                timestamp: timestamp,
                snap: snap
            )
            pendingSectionStartCam = nil
        }
    }

    func startSectionSpeedZone(
        startCameraID: Int32,
        endCameraID: Int32,
        speedLimitKmh: Int,
        zoneLengthMeters: Int,
        roadName: String,
        coordinate: CLLocationCoordinate2D,
        timestamp: TimeInterval,
        snap: SHRoadSnapInfo? = nil
    ) {
        sectionStartTimestamp = timestamp
        sectionTraveledMeters = 0.0
        sectionLastCoord = currentCoordinate
        sawSectionEndGateAhead = false
        announcedSectionEndApproaching = false
        sectionLastEndCamDistanceMeters = nil
        sectionLastEndCamCoordinate = nil
        sectionEndCamMissingSamples = 0
        // Lock the corridor baseline right away only when already on the main carriageway; when the start gate is
        // crossed while still on an on-ramp, defer locking until the first non-ramp snap inside the zone.
        if let s = snap, !s.isRamp {
            sectionStartedIsElevated = s.isElevated
            sectionStartedIsTunnel = s.isTunnel
            sectionStartedRoadName = s.roadName.isEmpty ? roadName : s.roadName
            sectionBaselineLocked = true
        } else {
            sectionStartedIsElevated = false
            sectionStartedIsTunnel = false
            sectionStartedRoadName = ""
            sectionBaselineLocked = false
        }
        sectionOffCorridorSamples = 0
        lastSectionOverspeedVoiceTimestamp = 0
        lastSectionTargetSpeedKmh = nil
        activeSectionSpeedZone = SHSectionSpeedZoneState(
            startCameraID: startCameraID,
            endCameraID: endCameraID,
            speedLimitKmh: speedLimitKmh,
            zoneLengthMeters: zoneLengthMeters,
            roadName: roadName,
            traveledMeters: 0.0,
            elapsedSeconds: 0.5,
            averageSpeedKmh: currentSpeedKmh,
            remainingMeters: Double(zoneLengthMeters),
            recommendedExactSpeedKmh: speedLimitKmh > 0 ? (speedLimitKmh + themeManager.overspeedToleranceKmh) : nil,
            coordinate: coordinate
        )
        tripRecorder.syncActiveSectionZoneAverage(currentSpeedKmh)
        // Bug #43 + #53 Fix: Section Speed Start Gate announcement; omit speed limit if already spoken within 15s.
        if themeManager.canSpeakSectionSpeed {
            let vLang = audioManager.voiceLanguage
            let recentlySpokeStartLimit = (lastSectionStartLimitSpokenTimestamp > 0) &&
                ((timestamp - lastSectionStartLimitSpokenTimestamp) <= 15.0) &&
                (lastSectionStartLimitSpokenKmh > 0) &&
                (lastSectionStartLimitSpokenKmh == speedLimitKmh)
            let includeLimit = (speedLimitKmh > 0) && !recentlySpokeStartLimit
            var tokens: [SHVoiceToken] = [
                SHVoiceToken(slotID: "section_enter", text: SHVoiceSlotCatalog.defaultText(for: "section_enter", language: vLang), pauseAfter: includeLimit)
            ]
            if includeLimit {
                let limitSlot = Self.speedLimitVoiceSlot(forKmh: speedLimitKmh)
                let limitStr: String = {
                    switch vLang {
                    case .english: return "speed limit \(speedLimitKmh)"
                    case .japanese: return "制限速度は\(speedLimitKmh)キロです"
                    case .traditionalChinese: return "限速 \(speedLimitKmh) 公里"
                    }
                }()
                tokens.append(SHVoiceToken(slotID: limitSlot, text: limitStr, pauseAfter: false))
            }
            let nearNextNavTurn = (driveMode == .activeNavigation) && (activeRoute != nil) && (distanceToNextManeuverMeters <= 150.0)
            audioManager.enqueueSafetyTokens(
                tokens,
                priority: .p2PreManeuver,
                protected: !nearNextNavTurn,
                deferBehindActiveNavigation: true,
                expiresAfterSeconds: 4.0,
                cameraID: startCameraID
            )
        }
        // Clear pending Start Gate lock so downstream cameras inside the corridor don't stay blocked
        activeAnnouncedCameras.removeValue(forKey: startCameraID)
        if activeAnnouncedCamera?.id == startCameraID {
            activeAnnouncedCamera = nil
        }
    }
}
