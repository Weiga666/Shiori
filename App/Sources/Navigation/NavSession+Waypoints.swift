import Foundation
import CoreLocation
import ShioriMapCoreSwift

// MARK: - Req #50 & #82–#84 (v1.0.40): Google Maps-Style Multi-Stop Waypoints (`中途點`) & Route Extension (`延長導航路線`)

extension NavSessionController {
    private var canEditRouteStops: Bool {
        (driveMode == .activeNavigation || driveMode == .routePreview) && destinationCoordinate != nil
    }

    /// Req #112 (v1.0.62): Unified ordered stop chain (`waypoints + [finalDestination]`) so intermediate stops
    /// and the final destination live in ONE freely-draggable list (last element is always the final destination).
    public var orderedStops: [SHRouteWaypoint] {
        guard let dest = destinationCoordinate else { return waypoints }
        let destTitle = destinationName.isEmpty
            ? String(format: "%.4f, %.4f", dest.latitude, dest.longitude)
            : destinationName
        let finalStop = SHRouteWaypoint(
            name: destTitle,
            address: previewDestinationAddress,
            coordinate: dest,
            destinationHint: destinationHint
        )
        return waypoints + [finalStop]
    }

    /// Req #112 (v1.0.62): Applies a freely reordered/edited stop list (`stops.dropLast()` = intermediate stops,
    /// `stops.last` = final destination), live-recalculates the multi-leg route, and fits the live map overview!
    public func applyOrderedStops(_ stops: [SHRouteWaypoint]) async {
        guard canEditRouteStops, let newFinal = stops.last else { return }
        waypoints = Array(stops.dropLast())
        destinationName = newFinal.name
        destinationCoordinate = newFinal.coordinate
        previewDestinationAddress = newFinal.address
        destinationHint = newFinal.effectiveDestinationHint
        await recalculateCurrentModeRouteWithWaypoints()
        previewFocusCoordinate = nil
        previewFitBoundsTrigger &+= 1
        if !isLiveStopsEditingActive {
            await refreshDestinationEtaWeather(for: newFinal.coordinate)
        }
    }

    public func addWaypoint(
        title: String,
        address: String = "",
        coordinate: CLLocationCoordinate2D,
        destinationHint: SHDestinationHint? = nil
    ) async {
        guard canEditRouteStops else { return }
        let resolvedHint = destinationHint ?? SHDestinationHint.parse(fromAddress: address, preferRightSide: true)
        waypoints.append(SHRouteWaypoint(
            name: title,
            address: address,
            coordinate: coordinate,
            destinationHint: resolvedHint
        ))
        await recalculateCurrentModeRouteWithWaypoints()
    }

    /// Req #82 (v1.0.40): Google Maps-style Route Extension (`延長導航路線`):
    /// Demotes the current final destination into the last intermediate stop and sets the new point as the new final destination!
    public func extendRoute(
        to title: String,
        address: String = "",
        coordinate: CLLocationCoordinate2D,
        destinationHint: SHDestinationHint? = nil
    ) async {
        guard canEditRouteStops, let oldDest = destinationCoordinate else { return }
        let oldTitle = destinationName.isEmpty
            ? String(format: "%.4f, %.4f", oldDest.latitude, oldDest.longitude)
            : destinationName
        let oldHint = self.destinationHint ?? SHDestinationHint.parse(fromAddress: previewDestinationAddress, preferRightSide: true)
        waypoints.append(SHRouteWaypoint(
            name: oldTitle,
            address: previewDestinationAddress,
            coordinate: oldDest,
            destinationHint: oldHint
        ))
        destinationName = title
        destinationCoordinate = coordinate
        previewDestinationAddress = address
        self.destinationHint = destinationHint ?? SHDestinationHint.parse(fromAddress: address, preferRightSide: true)
        await recalculateCurrentModeRouteWithWaypoints()
        if !isLiveStopsEditingActive {
            await refreshDestinationEtaWeather(for: coordinate)
        }
    }

    /// Req #84 (v1.0.40): Replaces the final destination in-place while staying in Active Navigation or Route Preview!
    public func replaceDestination(
        title: String,
        address: String = "",
        coordinate: CLLocationCoordinate2D,
        clearWaypoints: Bool = false,
        destinationHint: SHDestinationHint? = nil
    ) async {
        guard canEditRouteStops else { return }
        if clearWaypoints {
            waypoints = []
        }
        destinationName = title
        destinationCoordinate = coordinate
        previewDestinationAddress = address
        self.destinationHint = destinationHint ?? SHDestinationHint.parse(fromAddress: address, preferRightSide: true)
        await recalculateCurrentModeRouteWithWaypoints()
        if !isLiveStopsEditingActive {
            await refreshDestinationEtaWeather(for: coordinate)
        }
    }

    /// Swaps the last intermediate stop with the final destination (1-tap Google Maps-style itinerary swap).
    public func swapLastWaypointAndDestination() async {
        guard canEditRouteStops, let oldDest = destinationCoordinate, let lastWP = waypoints.popLast() else { return }
        let oldTitle = destinationName.isEmpty
            ? String(format: "%.4f, %.4f", oldDest.latitude, oldDest.longitude)
            : destinationName
        let oldHint = self.destinationHint ?? SHDestinationHint.parse(fromAddress: previewDestinationAddress, preferRightSide: true)
        waypoints.append(SHRouteWaypoint(
            name: oldTitle,
            address: previewDestinationAddress,
            coordinate: oldDest,
            destinationHint: oldHint
        ))
        destinationName = lastWP.name
        destinationCoordinate = lastWP.coordinate
        previewDestinationAddress = lastWP.address
        self.destinationHint = lastWP.effectiveDestinationHint
        await recalculateCurrentModeRouteWithWaypoints()
        if !isLiveStopsEditingActive {
            await refreshDestinationEtaWeather(for: lastWP.coordinate)
        }
    }

    /// Removes the final destination and promotes the last intermediate stop to become the new final destination.
    public func removeDestinationAndPromoteLastWaypoint() async {
        guard canEditRouteStops, let promoted = waypoints.popLast() else { return }
        destinationName = promoted.name
        destinationCoordinate = promoted.coordinate
        previewDestinationAddress = promoted.address
        destinationHint = promoted.effectiveDestinationHint
        await recalculateCurrentModeRouteWithWaypoints()
        if !isLiveStopsEditingActive {
            await refreshDestinationEtaWeather(for: promoted.coordinate)
        }
    }

    public func removeWaypoint(id: UUID) async {
        guard let idx = waypoints.firstIndex(where: { $0.id == id }) else { return }
        waypoints.remove(at: idx)
        await recalculateCurrentModeRouteWithWaypoints()
    }

    public func moveWaypoint(from source: IndexSet, to destination: Int) async {
        guard !waypoints.isEmpty else { return }
        var reordered = waypoints
        let moving = source.sorted().map { reordered[$0] }
        for idx in source.sorted(by: >) {
            reordered.remove(at: idx)
        }
        let target = min(reordered.count, max(0, destination - source.filter { $0 < destination }.count))
        reordered.insert(contentsOf: moving, at: target)
        waypoints = reordered
        await recalculateCurrentModeRouteWithWaypoints()
    }

    public func clearWaypoints() async {
        guard !waypoints.isEmpty else { return }
        waypoints = []
        await recalculateCurrentModeRouteWithWaypoints()
    }

    // MARK: - Live Stop & Preferred Route Editing Lifecycle (Both Route Preview & Active Navigation)

    /// Enters live multi-stop & preferred-route editing mode.
    /// During `.activeNavigation`, captures a full rollback snapshot (pausing simulation cleanly without
    /// restoring real GPS) and calculates multi-stop alternative routes for live comparison on the map.
    public func beginLiveStopsEditing(recalculateAlternatives: Bool = true) async {
        guard canEditRouteStops else { return }
        if isLiveStopsEditingActive {
            if recalculateAlternatives && previewRoutes.isEmpty {
                await recalculateLiveStopsRouteAlternatives()
            }
            return
        }
        isLiveStopsEditingActive = true
        if driveMode == .activeNavigation {
            let wasSim = isSimulating
            let simMul = simulationSpeedMultiplier
            liveStopsEditSnapshot = LiveStopsEditSnapshot(
                activeRoute: activeRoute,
                waypoints: waypoints,
                destinationCoordinate: destinationCoordinate,
                destinationName: destinationName,
                previewDestinationAddress: previewDestinationAddress,
                destinationHint: destinationHint,
                preferences: preferences,
                wasSimulating: wasSim,
                simMultiplier: simMul
            )
            if wasSim {
                stopSimulation(restoreRealLocation: false, playEndPrompt: false, stopAudio: false)
            }
        } else {
            liveStopsEditSnapshot = nil
        }
        if recalculateAlternatives && (driveMode == .activeNavigation || previewRoutes.isEmpty) {
            await recalculateLiveStopsRouteAlternatives()
        }
    }

    /// Recomputes multi-stop alternative route candidates for BOTH `.routePreview` and `.activeNavigation`
    /// while live stop editing is active, updating map overlays, summary metrics, and camera framing.
    public func recalculateLiveStopsRouteAlternatives() async {
        guard (driveMode == .routePreview || driveMode == .activeNavigation),
              let dest = destinationCoordinate else { return }
        liveStopsRecalcGeneration &+= 1
        let generation = liveStopsRecalcGeneration
        isRecalculatingPreview = true
        defer {
            if liveStopsRecalcGeneration == generation {
                isRecalculatingPreview = false
            }
        }

        let previousSelectedStrategy = previewRoutes.first(where: { $0.id == selectedPreviewRouteID })?.strategyLabel
        let computed = await calculateMultiStopRouteAlternatives(
            waypoints: waypoints,
            to: dest,
            destinationHint: destinationHint
        )
        guard liveStopsRecalcGeneration == generation,
              (driveMode == .routePreview || driveMode == .activeNavigation),
              destinationCoordinate != nil else { return }
        if driveMode == .activeNavigation && !isLiveStopsEditingActive {
            return
        }

        previewRoutes = computed
        if let chosen = previousSelectedStrategy.flatMap({ label in computed.first(where: { $0.strategyLabel == label }) }) ?? computed.first {
            selectedPreviewRouteID = chosen.id
            activeRoute = chosen
            remainingDistanceMeters = chosen.totalDistanceMeters
            remainingDurationSeconds = chosen.expectedTravelTimeSeconds
            prewarmFreewayTunnelCacheIfNeeded(for: chosen)
        } else {
            selectedPreviewRouteID = nil
            if driveMode == .routePreview {
                activeRoute = nil
            }
        }
        focusedStepID = nil
        previewFocusCoordinate = nil
        previewFitBoundsTrigger &+= 1
    }

    /// Commits the user's edited stops and chosen preferred route.
    /// - During `.activeNavigation`: applies the selected route via `applyNewActiveRoute(_:)`, resumes simulation
    ///   if it was previously running, clears preview overlays/snapshot, and refreshes destination ETA weather.
    /// - During `.routePreview`: exits live stop editing cleanly and fits the preview route.
    public func commitLiveStopsEditing() async {
        liveStopsRecalcGeneration &+= 1
        isRecalculatingPreview = false

        if driveMode == .activeNavigation {
            let chosen = previewRoutes.first(where: { $0.id == selectedPreviewRouteID })
                ?? previewRoutes.first
                ?? activeRoute
            let snapshot = liveStopsEditSnapshot
            let dest = destinationCoordinate
            liveStopsEditSnapshot = nil
            previewRoutes = []
            selectedPreviewRouteID = nil
            isLiveStopsEditingActive = false

            if let chosen {
                applyNewActiveRoute(chosen)
            }
            if snapshot?.wasSimulating == true {
                startSimulation(multiplier: snapshot?.simMultiplier ?? simulationSpeedMultiplier)
            }
            if let dest {
                Task { @MainActor [weak self] in
                    await self?.refreshDestinationEtaWeather(for: dest)
                }
            }
        } else if driveMode == .routePreview {
            let dest = destinationCoordinate
            liveStopsEditSnapshot = nil
            isLiveStopsEditingActive = false
            fitEntirePreviewRoute()
            if let dest {
                Task { @MainActor [weak self] in
                    await self?.refreshDestinationEtaWeather(for: dest)
                }
            }
        } else {
            liveStopsEditSnapshot = nil
            isLiveStopsEditingActive = false
        }
    }

    /// Cancels live stop editing.
    /// - During `.activeNavigation`: restores the pre-edit route, waypoints, destination, preferences,
    ///   and simulation state from the snapshot, clearing preview overlays.
    /// - During `.routePreview`: exits live stop editing mode cleanly.
    public func cancelLiveStopsEditing() {
        liveStopsRecalcGeneration &+= 1
        isRecalculatingPreview = false

        if driveMode == .activeNavigation {
            let snapshot = liveStopsEditSnapshot
            liveStopsEditSnapshot = nil
            previewRoutes = []
            selectedPreviewRouteID = nil
            isLiveStopsEditingActive = false

            if let snapshot {
                waypoints = snapshot.waypoints
                destinationCoordinate = snapshot.destinationCoordinate
                destinationName = snapshot.destinationName
                previewDestinationAddress = snapshot.previewDestinationAddress
                destinationHint = snapshot.destinationHint
                preferences = snapshot.preferences
                if let originalRoute = snapshot.activeRoute {
                    applyNewActiveRoute(originalRoute)
                } else {
                    activeRoute = nil
                }
                if snapshot.wasSimulating {
                    startSimulation(multiplier: snapshot.simMultiplier)
                }
            }
        } else {
            liveStopsEditSnapshot = nil
            isLiveStopsEditingActive = false
        }
    }

    private func recalculateCurrentModeRouteWithWaypoints() async {
        if isLiveStopsEditingActive {
            await recalculateLiveStopsRouteAlternatives()
        } else if driveMode == .routePreview {
            await recalculatePreviewRoutes()
        } else if driveMode == .activeNavigation {
            await recalculateActiveRouteWithWaypoints()
        }
    }

    private func refreshDestinationEtaWeather(for dest: CLLocationCoordinate2D) async {
        let etaSec = activeRoute?.expectedTravelTimeSeconds ?? 900
        let etaDate = Date().addingTimeInterval(etaSec)
        if let route = activeRoute, driveMode == .activeNavigation {
            let samples = await liveClient.fetchRouteWeatherSamples(
                coordinates: route.coordinates,
                totalDistanceMeters: route.totalDistanceMeters
            )
            if driveMode == .activeNavigation {
                routeWeatherSamples = samples
                if let w = samples.last?.summary(at: etaDate) {
                    destinationEtaWeather = w
                    return
                }
            }
        }
        if let w = await liveClient.fetchEtaWeather(at: dest, arrivalTime: etaDate),
           (driveMode == .activeNavigation || driveMode == .routePreview) {
            destinationEtaWeather = w
        }
    }

    /// Req #83 (v1.0.40): Computes multi-leg strategy route alternatives supporting arbitrary intermediate stops
    /// for BOTH Map Route Preview (`RoutePreviewOverlayView`) and Search Preview (`DualSearchSheetView`).
    public func calculateMultiStopRouteAlternatives(
        waypoints wps: [SHRouteWaypoint],
        to destination: CLLocationCoordinate2D,
        destinationHint: SHDestinationHint? = nil
    ) async -> [SHCalculatedRoute] {
        let matchesCurrentDest = destinationCoordinate.map {
            Self.planarApproxDistanceMeters($0, destination) <= 5.0
        } ?? false
        let resolvedDestHint: SHDestinationHint? = destinationHint
            ?? (matchesCurrentDest ? self.destinationHint : nil)
            ?? (matchesCurrentDest ? SHDestinationHint.parse(fromAddress: previewDestinationAddress, preferRightSide: true) : nil)
        // v3.4.1 Task 2: Use unified start-route heading resolution (honors live orientation-corrected compass
        // even at 0 km/h) AND pin local `pinnedOriginLinkID` so preview routes strictly forward along current road!
        let hdgHint = Self.resolveStartRouteHeading(
            speedKmh: currentSpeedKmh,
            isDeveloperDebugMode: isDeveloperDebugMode,
            currentHeading: currentHeading,
            lastReliableTravelHeadingDeg: lastReliableTravelHeadingDeg,
            hasValidCompassHeading: sensorFusion.hasValidCompassHeading,
            snappedRoadHeadingDeg: lastCommittedSnap?.roadHeadingDegrees
        )
        var startPrefs = preferences
        if startPrefs.startLayer == .automatic, let snap = lastCommittedSnap {
            if snap.isElevated {
                startPrefs.startLayer = .elevatedOnly
            } else if snap.laneLabel == "快車道" {
                startPrefs.startLayer = .fastLaneOnly
            }
        }
        if let snap = lastCommittedSnap, snap.distanceMeters <= 16.0 {
            startPrefs.pinnedOriginLinkID = snap.globalLinkID
        }

        var variants: [(String, SHRoutePreferences)] = [
            (wps.isEmpty ? "推薦路線" : "推薦多點路線", startPrefs)
        ]
        var fewerLights = startPrefs
        fewerLights.fewerTrafficLights = !startPrefs.fewerTrafficLights
        variants.append((fewerLights.fewerTrafficLights ? "少紅綠燈優先" : "標準幹道", fewerLights))
        if startPrefs.vehicle == .car {
            if !startPrefs.avoidTolls {
                var noTolls = startPrefs
                noTolls.avoidTolls = true
                variants.append(("避開收費國道", noTolls))
            } else {
                var allowTolls = startPrefs
                allowTolls.avoidTolls = false
                variants.append(("允許國道", allowTolls))
            }
        }
        if !startPrefs.avoidNarrowAlleys {
            var noAlleys = startPrefs
            noAlleys.avoidNarrowAlleys = true
            variants.append(("避開小巷", noAlleys))
        }

        var computed: [SHCalculatedRoute] = []
        for (label, pref) in variants {
            var resolvedRoute = await computeMultiLegRoute(
                from: currentCoordinate,
                waypoints: wps,
                to: destination,
                originHeadingDegrees: hdgHint,
                preferences: pref,
                strategyLabel: label,
                isReroute: false,
                rerouteBufferMeters: 0.0,
                destinationHint: resolvedDestHint
            )
            if resolvedRoute == nil && pref.pinnedOriginLinkID != nil {
                var unpinned = pref
                unpinned.pinnedOriginLinkID = nil
                resolvedRoute = await computeMultiLegRoute(
                    from: currentCoordinate,
                    waypoints: wps,
                    to: destination,
                    originHeadingDegrees: hdgHint,
                    preferences: unpinned,
                    strategyLabel: label,
                    isReroute: false,
                    rerouteBufferMeters: 0.0,
                    destinationHint: resolvedDestHint
                )
            }
            if let r = resolvedRoute {
                let isDup = computed.contains { existing in
                    Swift.abs(existing.totalDistanceMeters - r.totalDistanceMeters) < 40.0 &&
                    existing.trafficLightCount == r.trafficLightCount
                }
                if !isDup {
                    computed.append(r)
                }
            }
        }
        return computed
    }

    func recalculateActiveRouteWithWaypoints() async {
        guard driveMode == .activeNavigation, let dest = destinationCoordinate else { return }
        let wasSimulating = isSimulating
        let simMul = simulationSpeedMultiplier
        if wasSimulating {
            stopSimulation(restoreRealLocation: false, playEndPrompt: false)
        }
        let hdgHint: Double? = (currentSpeedKmh >= 4.5 || isDeveloperDebugMode) ? currentHeading : lastReliableTravelHeadingDeg
        var legPrefs = preferences
        if legPrefs.startLayer == .automatic, let snap = lastCommittedSnap {
            if snap.isElevated { legPrefs.startLayer = .elevatedOnly }
            else if snap.laneLabel == "快車道" { legPrefs.startLayer = .fastLaneOnly }
        }
        if let merged = await computeMultiLegRoute(
            from: currentCoordinate,
            waypoints: waypoints,
            to: dest,
            originHeadingDegrees: hdgHint,
            preferences: legPrefs,
            strategyLabel: waypoints.isEmpty ? "推薦路線" : "含中途點路線",
            isReroute: false,
            rerouteBufferMeters: 0.0,
            destinationHint: destinationHint
        ) {
            applyNewActiveRoute(merged)
            if wasSimulating {
                startSimulation(multiplier: simMul)
            }
            Task { @MainActor [weak self] in
                await self?.refreshDestinationEtaWeather(for: dest)
            }
        }
    }

    func computeMultiLegRoute(
        from origin: CLLocationCoordinate2D,
        waypoints wps: [SHRouteWaypoint],
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double?,
        preferences legPrefs: SHRoutePreferences,
        strategyLabel: String,
        isReroute: Bool,
        rerouteBufferMeters: Double,
        destinationHint: SHDestinationHint? = nil
    ) async -> SHCalculatedRoute? {
        guard !wps.isEmpty else {
            return await routingClient.calculateRoute(
                from: origin,
                to: destination,
                originHeadingDegrees: originHeadingDegrees,
                preferences: legPrefs,
                strategyLabel: strategyLabel,
                isReroute: isReroute,
                rerouteBufferMeters: rerouteBufferMeters,
                destinationHint: destinationHint
            )
        }

        let stopTargets: [(coordinate: CLLocationCoordinate2D, hint: SHDestinationHint?)] =
            wps.map { ($0.coordinate, $0.effectiveDestinationHint) } + [(destination, destinationHint)]
        var legOrigin = origin
        var legHeading = originHeadingDegrees
        var totalDist = 0.0
        var totalDur = 0.0
        var totalLights: UInt32 = 0
        var totalHooks: UInt32 = 0
        var totalMs = 0.0
        var mergedLinks: [UInt32] = []
        var mergedCoords: [CLLocationCoordinate2D] = []
        var mergedSteps: [SHRouteStep] = []
        var mergedTLIndices: [Int] = []
        var mergedUnsigLeftIndices: [Int] = []
        var mergedUnsigRightIndices: [Int] = []
        var mergedJunctionEvents: [SHRouteJunctionEvent] = []
        var lastLeg: SHCalculatedRoute? = nil
        var nextEventID: UInt32 = 1

        for (legIdx, stopTarget) in stopTargets.enumerated() {
            let stopCoord = stopTarget.coordinate
            var curPrefs = legPrefs
            if legIdx > 0 {
                curPrefs.startLayer = .automatic
                curPrefs.pinnedOriginLinkID = nil
            }
            guard let leg = await routingClient.calculateRoute(
                from: legOrigin,
                to: stopCoord,
                originHeadingDegrees: legHeading,
                preferences: curPrefs,
                strategyLabel: strategyLabel,
                isReroute: (legIdx == 0) ? isReroute : false,
                rerouteBufferMeters: (legIdx == 0) ? rerouteBufferMeters : 0.0,
                destinationHint: stopTarget.hint
            ) else {
                return nil
            }
            lastLeg = leg

            let vtxOffset: Int
            if mergedCoords.isEmpty {
                vtxOffset = 0
                mergedCoords.append(contentsOf: leg.coordinates)
            } else {
                vtxOffset = max(0, mergedCoords.count - 1)
                if leg.coordinates.count > 1 {
                    mergedCoords.append(contentsOf: leg.coordinates.dropFirst())
                }
            }

            let linkOffset = mergedLinks.count
            mergedLinks.append(contentsOf: leg.linkIDs)
            for tlIdx in leg.trafficLightVertexIndices {
                mergedTLIndices.append(tlIdx + vtxOffset)
            }
            for uIdx in leg.unsignalizedLeftTurnVertexIndices {
                mergedUnsigLeftIndices.append(uIdx + vtxOffset)
            }
            for uIdx in leg.unsignalizedRightTurnVertexIndices {
                mergedUnsigRightIndices.append(uIdx + vtxOffset)
            }
            for je in leg.junctionEvents {
                mergedJunctionEvents.append(SHRouteJunctionEvent(
                    id: nextEventID,
                    kind: je.kind,
                    anchorLinkIndex: je.anchorLinkIndex + linkOffset,
                    anchorVertexIndex: je.anchorVertexIndex + vtxOffset,
                    exitVertexIndex: je.exitVertexIndex + vtxOffset,
                    anchorRouteMeters: je.anchorRouteMeters + totalDist,
                    exitRouteMeters: je.exitRouteMeters + totalDist,
                    anchorCoordinate: je.anchorCoordinate,
                    approachHeadingDegrees: je.approachHeadingDegrees,
                    maneuver: je.maneuver,
                    roadFRC: je.roadFRC,
                    laneCount: je.laneCount,
                    physicalLaneCount: je.physicalLaneCount,
                    recommendedLaneMask: je.recommendedLaneMask,
                    laneArrowMasks: je.laneArrowMasks,
                    roadName: je.roadName,
                    signpostText: je.signpostText,
                    signpostBoardStyle: je.signpostBoardStyle,
                    staticImageKey: je.staticImageKey,
                    realImageDay: je.realImageDay,
                    realImageNight: je.realImageNight,
                    preMergeCutInCoordinate: je.preMergeCutInCoordinate,
                    priority: je.priority
                ))
                nextEventID &+= 1
            }

            let isIntermediateLeg = (legIdx < wps.count)
            for st in leg.steps {
                if legIdx > 0 && st.maneuver == .depart { continue }
                if isIntermediateLeg && st.maneuver == .arrive {
                    let wp = wps[legIdx]
                    mergedSteps.append(SHRouteStep(
                        maneuver: .straight,
                        roadName: "中途點：\(wp.name)",
                        junctionImageName: nil,
                        distanceMeters: st.distanceMeters,
                        durationSeconds: st.durationSeconds,
                        coordinate: wp.coordinate,
                        polylineVertexIndex: st.polylineVertexIndex + vtxOffset,
                        voiceKey: "waypoint_reached", // 已到達中途點
                        isElevated: st.isElevated,
                        isTunnel: st.isTunnel,
                        junctionEndVertexIndex: st.junctionEndVertexIndex + vtxOffset,
                        hasTrafficLight: false,
                        roadFRC: st.roadFRC
                    ))
                } else {
                    mergedSteps.append(SHRouteStep(
                        maneuver: st.maneuver,
                        roadName: st.roadName,
                        junctionImageName: st.junctionImageName,
                        distanceMeters: st.distanceMeters,
                        durationSeconds: st.durationSeconds,
                        coordinate: st.coordinate,
                        polylineVertexIndex: st.polylineVertexIndex + vtxOffset,
                        voiceKey: st.voiceKey,
                        isElevated: st.isElevated,
                        isTunnel: st.isTunnel,
                        junctionEndVertexIndex: st.junctionEndVertexIndex + vtxOffset,
                        hasTrafficLight: st.hasTrafficLight,
                        roadFRC: st.roadFRC,
                        laneCount: st.laneCount,
                        recommendedLaneMask: st.recommendedLaneMask,
                        entersFastLane: st.entersFastLane,
                        entersSlowLane: st.entersSlowLane,
                        isFirstIntersectionAfterSignal: st.isFirstIntersectionAfterSignal,
                        roundaboutExitNumber: st.roundaboutExitNumber,
                        isRoundaboutExit: st.isRoundaboutExit,
                        signpostText: st.signpostText,
                        signpostBoardStyle: st.signpostBoardStyle,
                        realImageDay: st.realImageDay,
                        realImageNight: st.realImageNight,
                        laneArrowMasks: st.laneArrowMasks,
                        physicalLaneCount: st.physicalLaneCount
                    ))
                }
            }

            totalDist += leg.totalDistanceMeters
            totalDur += leg.expectedTravelTimeSeconds
            totalLights += leg.trafficLightCount
            totalHooks += leg.twoStageLeftTurnCount
            totalMs += leg.computeTimeMs
            legOrigin = stopCoord
            if let approachHeading = leg.destinationApproachHeadingDegrees,
               approachHeading.isFinite, approachHeading >= 0.0 {
                legHeading = approachHeading
            } else if leg.coordinates.count >= 2 {
                legHeading = Self.bearingDegrees(from: leg.coordinates[leg.coordinates.count - 2], to: leg.coordinates[leg.coordinates.count - 1])
            } else {
                legHeading = nil
            }
        }

        return SHCalculatedRoute(
            strategyLabel: strategyLabel,
            vehicle: legPrefs.vehicle,
            totalDistanceMeters: totalDist,
            expectedTravelTimeSeconds: totalDur,
            trafficLightCount: totalLights,
            twoStageLeftTurnCount: totalHooks,
            linkIDs: mergedLinks,
            coordinates: mergedCoords,
            steps: mergedSteps,
            computeTimeMs: totalMs,
            trafficLightVertexIndices: mergedTLIndices,
            unsignalizedLeftTurnVertexIndices: mergedUnsigLeftIndices,
            unsignalizedRightTurnVertexIndices: mergedUnsigRightIndices,
            junctionEvents: mergedJunctionEvents,
            snappedDestinationCoordinate: lastLeg?.snappedDestinationCoordinate,
            destinationArrivalSide: lastLeg?.destinationArrivalSide ?? .unknown,
            destinationLateralOffsetMeters: lastLeg?.destinationLateralOffsetMeters ?? 0.0,
            destinationApproachHeadingDegrees: lastLeg?.destinationApproachHeadingDegrees,
            destinationRoadMatched: lastLeg?.destinationRoadMatched ?? true
        )
    }
}
