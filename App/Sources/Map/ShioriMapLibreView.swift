import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
import QuartzCore
#endif
import CoreLocation
import ShioriMapCoreSwift
#if canImport(MapLibre)
import MapLibre
#endif

/// Coloured segment for `TripBlackBox` post-drive speed-gradient route visualization.
public struct SHSpeedColoredSegment: Identifiable, Sendable {
    public let id = UUID()
    public let start: CLLocationCoordinate2D
    public let end: CLLocationCoordinate2D
    public let speedKmh: Double
}

/// 120Hz ProMotion MapLibre Native (Metal Backend) 3D navigation canvas.
/// Stage 4 Hardening:
/// - DEF-10a Fix: Detects user pan/pinch/rotate gestures to pause 3D camera lock (`isFollowingUser = false`),
///   with optional 8-second idle auto-recenter and instant manual `[回到目前位置]` button support!
/// - DEF-10b Fix: Updates `MLNShapeSource.shape` ONLY when `activeRouteID` or camera IDs change (zero per-second layer rebuilds)!
/// - DEF-12b Fix: Automatically throttles frame rate (`120Hz -> 60Hz -> 30Hz`) under `.serious`/`.critical` summer thermal load!
public struct ShioriMapLibreView: View {
    public let userCoordinate: CLLocationCoordinate2D
    public let userHeading: Double
    public let speedKmh: Double
    public let isSceneActive: Bool
    @Binding public var isFollowingUser: Bool
    @Binding public var isNorthUp: Bool
    public let autoRecenterAfterPan: Bool
    public let distanceToNextManeuverMeters: Double?
    public let activeRouteID: UUID?
    public let activeRouteCoordinates: [CLLocationCoordinate2D]
    public let activeRouteSteps: [SHRouteStep]
    public let activeRouteCurrentStepIndex: Int
    public let activeRouteSegmentIndex: Int
    public let activeRouteSegmentFraction: Double
    public let destinationCoordinate: CLLocationCoordinate2D?
    public let snappedDestinationCoordinate: CLLocationCoordinate2D?
    public let destinationTitle: String?
    public let waypointCoordinates: [CLLocationCoordinate2D]
    public let approachingCameras: [SHSpeedCameraAlert]
    public let activeSectionStartCameraID: Int32?
    public let isInTunnel: Bool
    public let isActiveNavigation: Bool
    public let isRoutePreviewMode: Bool
    public let isLiveStopEditorMode: Bool
    public let alternativeRoutePolylines: [SHAlternativeRouteOverlay]
    public let previewFitBoundsTrigger: Int
    public let previewFocusCoordinate: CLLocationCoordinate2D?
    public let focusedStepID: UUID?
    public let focusedStepTrigger: Int
    public let previewBottomOcclusionHeight: CGFloat
    public let theme: ThemeManager
    public let mapVersionTag: String
    public let performanceSettings: SHPerformanceSettings
    public let visibleParkingLots: [SHParkingLotItem]
    public let parkingExploreState: SHMapParkingExploreState?
    public let pendingPlacePinCoordinate: CLLocationCoordinate2D?
    public let pendingPlacePinTitle: String?
    public let bottomHudOcclusionHeight: CGFloat
    public let isMusicExpanded: Bool
    public let junctionBuildingQuery: SHJunctionBuildingQueryRequest?
    public var onJunctionBuildingsExtracted: (@MainActor (String, [SHJunctionLocalBuilding]) -> Void)?
    public var onLongPressCoordinate: ((CLLocationCoordinate2D) -> Void)?
    public var onSelectEnforcement: ((SHEnforcementDetailItem) -> Void)?
    public var onSelectParkingLot: ((SHParkingLotItem) -> Void)?
    public var onSelectRouteStep: (@MainActor (UUID) -> Void)?
    public var onSelectAlternativeRoute: (@MainActor (UUID) -> Void)?
    public var onMapTappedBackground: (() -> Void)?

    public init(
        userCoordinate: CLLocationCoordinate2D,
        userHeading: Double,
        speedKmh: Double,
        isSceneActive: Bool = true,
        isFollowingUser: Binding<Bool>,
        isNorthUp: Binding<Bool> = .constant(false),
        autoRecenterAfterPan: Bool = true,
        distanceToNextManeuverMeters: Double? = nil,
        activeRouteID: UUID? = nil,
        activeRouteCoordinates: [CLLocationCoordinate2D] = [],
        activeRouteSteps: [SHRouteStep] = [],
        activeRouteCurrentStepIndex: Int = 0,
        activeRouteSegmentIndex: Int = 0,
        activeRouteSegmentFraction: Double = 0.0,
        destinationCoordinate: CLLocationCoordinate2D? = nil,
        snappedDestinationCoordinate: CLLocationCoordinate2D? = nil,
        destinationTitle: String? = nil,
        waypointCoordinates: [CLLocationCoordinate2D] = [],
        approachingCameras: [SHSpeedCameraAlert] = [],
        activeSectionStartCameraID: Int32? = nil,
        isInTunnel: Bool = false,
        isActiveNavigation: Bool = false,
        isRoutePreviewMode: Bool = false,
        isLiveStopEditorMode: Bool = false,
        alternativeRoutePolylines: [SHAlternativeRouteOverlay] = [],
        previewFitBoundsTrigger: Int = 0,
        previewFocusCoordinate: CLLocationCoordinate2D? = nil,
        focusedStepID: UUID? = nil,
        focusedStepTrigger: Int = 0,
        previewBottomOcclusionHeight: CGFloat = 0.0,
        theme: ThemeManager,
        mapVersionTag: String = "1",
        performanceSettings: SHPerformanceSettings = SHPerformanceSettings(),
        visibleParkingLots: [SHParkingLotItem] = [],
        parkingExploreState: SHMapParkingExploreState? = nil,
        pendingPlacePinCoordinate: CLLocationCoordinate2D? = nil,
        pendingPlacePinTitle: String? = nil,
        bottomHudOcclusionHeight: CGFloat = 0.0,
        isMusicExpanded: Bool = false,
        junctionBuildingQuery: SHJunctionBuildingQueryRequest? = nil,
        onJunctionBuildingsExtracted: (@MainActor (String, [SHJunctionLocalBuilding]) -> Void)? = nil,
        onLongPressCoordinate: ((CLLocationCoordinate2D) -> Void)? = nil,
        onSelectEnforcement: ((SHEnforcementDetailItem) -> Void)? = nil,
        onSelectParkingLot: ((SHParkingLotItem) -> Void)? = nil,
        onSelectRouteStep: (@MainActor (UUID) -> Void)? = nil,
        onSelectAlternativeRoute: (@MainActor (UUID) -> Void)? = nil,
        onMapTappedBackground: (() -> Void)? = nil
    ) {
        self.userCoordinate = userCoordinate
        self.userHeading = userHeading
        self.speedKmh = speedKmh
        self.isSceneActive = isSceneActive
        self._isFollowingUser = isFollowingUser
        self._isNorthUp = isNorthUp
        self.autoRecenterAfterPan = autoRecenterAfterPan
        self.distanceToNextManeuverMeters = distanceToNextManeuverMeters
        self.activeRouteID = activeRouteID
        self.activeRouteCoordinates = activeRouteCoordinates
        self.activeRouteSteps = activeRouteSteps
        self.activeRouteCurrentStepIndex = activeRouteCurrentStepIndex
        self.activeRouteSegmentIndex = activeRouteSegmentIndex
        self.activeRouteSegmentFraction = activeRouteSegmentFraction
        self.destinationCoordinate = destinationCoordinate
        self.snappedDestinationCoordinate = snappedDestinationCoordinate
        self.destinationTitle = destinationTitle
        self.waypointCoordinates = waypointCoordinates
        self.approachingCameras = approachingCameras
        self.activeSectionStartCameraID = activeSectionStartCameraID
        self.isInTunnel = isInTunnel
        self.isActiveNavigation = isActiveNavigation
        self.isRoutePreviewMode = isRoutePreviewMode
        self.isLiveStopEditorMode = isLiveStopEditorMode
        self.alternativeRoutePolylines = alternativeRoutePolylines
        self.previewFitBoundsTrigger = previewFitBoundsTrigger
        self.previewFocusCoordinate = previewFocusCoordinate
        self.focusedStepID = focusedStepID
        self.focusedStepTrigger = focusedStepTrigger
        self.previewBottomOcclusionHeight = previewBottomOcclusionHeight
        self.theme = theme
        self.mapVersionTag = mapVersionTag
        self.performanceSettings = performanceSettings
        self.visibleParkingLots = visibleParkingLots
        self.parkingExploreState = parkingExploreState
        self.pendingPlacePinCoordinate = pendingPlacePinCoordinate
        self.pendingPlacePinTitle = pendingPlacePinTitle
        self.bottomHudOcclusionHeight = bottomHudOcclusionHeight
        self.isMusicExpanded = isMusicExpanded
        self.junctionBuildingQuery = junctionBuildingQuery
        self.onJunctionBuildingsExtracted = onJunctionBuildingsExtracted
        self.onLongPressCoordinate = onLongPressCoordinate
        self.onSelectEnforcement = onSelectEnforcement
        self.onSelectParkingLot = onSelectParkingLot
        self.onSelectRouteStep = onSelectRouteStep
        self.onSelectAlternativeRoute = onSelectAlternativeRoute
        self.onMapTappedBackground = onMapTappedBackground
    }

    public var body: some View {
        #if canImport(MapLibre)
        ShioriMapLibreRepresentable(
            userCoordinate: userCoordinate,
            userHeading: userHeading,
            speedKmh: speedKmh,
            isSceneActive: isSceneActive,
            isFollowingUser: $isFollowingUser,
            isNorthUp: $isNorthUp,
            autoRecenterAfterPan: autoRecenterAfterPan,
            distanceToNextManeuverMeters: distanceToNextManeuverMeters,
            activeRouteID: activeRouteID,
            activeRouteCoordinates: activeRouteCoordinates,
            activeRouteSteps: activeRouteSteps,
            activeRouteCurrentStepIndex: activeRouteCurrentStepIndex,
            activeRouteSegmentIndex: activeRouteSegmentIndex,
            activeRouteSegmentFraction: activeRouteSegmentFraction,
            destinationCoordinate: destinationCoordinate,
            snappedDestinationCoordinate: snappedDestinationCoordinate,
            destinationTitle: destinationTitle,
            waypointCoordinates: waypointCoordinates,
            approachingCameras: approachingCameras,
            activeSectionStartCameraID: activeSectionStartCameraID,
            isInTunnel: isInTunnel,
            isActiveNavigation: isActiveNavigation,
            isRoutePreviewMode: isRoutePreviewMode,
            isLiveStopEditorMode: isLiveStopEditorMode,
            alternativeRoutePolylines: alternativeRoutePolylines,
            previewFitBoundsTrigger: previewFitBoundsTrigger,
            previewFocusCoordinate: previewFocusCoordinate,
            focusedStepID: focusedStepID,
            focusedStepTrigger: focusedStepTrigger,
            previewBottomOcclusionHeight: previewBottomOcclusionHeight,
            isDarkMap: theme.effectiveDarkMapMode,
            appLanguage: theme.appLanguage,
            routeGlowHex: theme.effectiveRouteHex,
            highContrast: theme.isSunlightHighContrast,
            showTrafficOverlay: theme.showOfflineTrafficOverlay,
            immersive3DCamera: theme.enableImmersive3DNavCamera,
            customPuckFileName: theme.activeCustomPuckFileName,
            customPuckVersion: theme.customPuckVersionStamp,
            uiScale: theme.effectiveUiScale,
            mapVersionTag: mapVersionTag,
            performanceSettings: performanceSettings,
            visibleParkingLots: visibleParkingLots,
            parkingExploreState: parkingExploreState,
            pendingPlacePinCoordinate: pendingPlacePinCoordinate,
            pendingPlacePinTitle: pendingPlacePinTitle,
            bottomHudOcclusionHeight: bottomHudOcclusionHeight,
            isMusicExpanded: isMusicExpanded,
            junctionBuildingQuery: junctionBuildingQuery,
            onJunctionBuildingsExtracted: onJunctionBuildingsExtracted,
            onLongPressCoordinate: onLongPressCoordinate,
            onSelectEnforcement: onSelectEnforcement,
            onSelectParkingLot: onSelectParkingLot,
            onSelectRouteStep: onSelectRouteStep,
            onSelectAlternativeRoute: onSelectAlternativeRoute,
            onMapTappedBackground: onMapTappedBackground
        )
        .ignoresSafeArea()
        #else
        ZStack {
            (theme.effectiveDarkMapMode ? Color(hex: "#0B111E") : Color(hex: "#EEF2F6"))
                .ignoresSafeArea()
            VStack(spacing: 8) {
                Image(systemName: "map.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(theme.routeGlowColor)
                Text("MapLibre Metal 120Hz 3D 向量圖磚視圖")
                    .font(.headline)
                Text(String(format: "%.5f, %.5f • %.0f km/h", userCoordinate.latitude, userCoordinate.longitude, speedKmh))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        #endif
    }

    // Bug #26 Fix: Smooth, steady C^1 continuous altitude curve with flat urban baseline [0..48 km/h]
    // so stop-and-go city speeds never cause random zoom-in/zoom-out jitter!
    // Supports optional `immersive3D` close-in forward-tilted perspective to showcase 3D buildings.
    public static func adaptiveCamera(
        forSpeedKmh speed: Double,
        maneuverDistanceMeters: Double? = nil,
        immersive3D: Bool = false
    ) -> (acrossDistance: CLLocationDistance, zoom: Double, pitch: CGFloat) {
        let clampedSpeed = max(0.0, speed)
        let speedT = min(1.0, max(0.0, (clampedSpeed - 52.0) / 53.0))
        let smoothSpeedT = speedT * speedT * (3.0 - 2.0 * speedT)

        if immersive3D {
            // Close-in dramatic 3D perspective: 360m urban -> 780m highway, pitch 64° -> 68°
            var across = 360.0 + smoothSpeedT * 420.0
            var pitch: CGFloat = 64.0 + CGFloat(smoothSpeedT) * 4.0
            var zoom = 16.65 - smoothSpeedT * 1.10

            if let mDist = maneuverDistanceMeters, mDist >= 0.0, mDist <= 140.0, clampedSpeed < 62.0 {
                let turnT = min(1.0, max(0.0, (140.0 - mDist) / 100.0))
                let smoothTurnT = turnT * turnT * (3.0 - 2.0 * turnT)
                across = max(300.0, across - smoothTurnT * 60.0)
                pitch = max(58.0, pitch - CGFloat(smoothTurnT) * 5.0)
                zoom += smoothTurnT * 0.18
            }
            return (across, zoom, pitch)
        }

        // Flat baseline 760m up to 50 km/h; continuous smoothstep transition from 52 -> 105 km/h
        var across = 760.0 + smoothSpeedT * 740.0 // 760m urban -> 1500m freeway
        var pitch: CGFloat = 46.0 + CGFloat(smoothSpeedT) * 8.0
        var zoom = 15.65 - smoothSpeedT * 1.15

        // Gentle close-in framing only when actively approaching an upcoming urban maneuver (< 140m)
        if let mDist = maneuverDistanceMeters, mDist >= 0.0, mDist <= 140.0, clampedSpeed < 62.0 {
            let turnT = min(1.0, max(0.0, (140.0 - mDist) / 100.0))
            let smoothTurnT = turnT * turnT * (3.0 - 2.0 * turnT)
            across = max(630.0, across - smoothTurnT * 130.0)
            pitch = max(43.0, pitch - CGFloat(smoothTurnT) * 2.5)
            zoom += smoothTurnT * 0.20
        }
        return (across, zoom, pitch)
    }

    /// v3.3.1 + v3.4.6 Calibration: Pure calculation of portrait bottom HUD occlusion inset (above `safeAreaInsets.bottom`).
    /// Remember MapLibre shifts the camera center upward by `0.5 * bottomInset`, so expanding a bottom card by `+Δ pt`
    /// requires `~2×Δ pt` of additional inset to keep the puck hovering cleanly `~30–45 pt` above the card (never clipped
    /// and never floating ~115–210 pt too high in the middle of the screen!).
    nonisolated public static func portraitBottomHudClearance(
        isActiveNavigation: Bool,
        isBottomControlsExpanded: Bool,
        isMusicExpanded: Bool,
        isPlaceActionCardVisible: Bool = false,
        uiScale: CGFloat = 1.0
    ) -> CGFloat {
        let scale = min(1.22, max(0.92, uiScale))
        var clearance: CGFloat
        if isPlaceActionCardVisible {
            clearance = 204.0 * scale
        } else if isActiveNavigation {
            clearance = 84.0 * scale
            if isBottomControlsExpanded {
                clearance += 128.0 * scale
            }
        } else {
            clearance = 0.0
        }
        if isMusicExpanded && !isPlaceActionCardVisible {
            clearance += 116.0 * scale
        }
        return clearance
    }

    #if canImport(UIKit)
    /// v3.3.1: Computes adaptive MapLibre camera `contentInset` across Portrait and Landscape so the
    /// puck sits cleanly inside the unobstructed center-lower viewport regardless of expanded bottom HUD cards.
    nonisolated public static func adaptiveContentInset(
        viewportSize: CGSize,
        safeAreaInsets: UIEdgeInsets,
        isActiveNavigation: Bool,
        isRoutePreviewMode: Bool,
        bottomHudOcclusionHeight: CGFloat,
        isMusicExpanded: Bool,
        uiScale: CGFloat
    ) -> UIEdgeInsets {
        guard viewportSize.width > 50, viewportSize.height > 50, !isRoutePreviewMode else {
            return .zero
        }
        let isLandscape = viewportSize.width > viewportSize.height * 1.12
        if isLandscape {
            let leftPad: CGFloat
            if isActiveNavigation {
                let usableW = max(320.0, viewportSize.width - safeAreaInsets.left - safeAreaInsets.right - 24.0)
                let sidebarW = SHLayout.landscapeHudSidebarWidth(usableWidth: usableW, uiScale: uiScale)
                leftPad = min(viewportSize.width * 0.46, safeAreaInsets.left + sidebarW + 16.0)
            } else {
                leftPad = 0.0
            }
            let bottomPad: CGFloat = isMusicExpanded
                ? min(viewportSize.height * 0.28, safeAreaInsets.bottom + 88.0)
                : 0.0
            return UIEdgeInsets(top: 0, left: leftPad, bottom: bottomPad, right: 0)
        }

        let isUltraShort = SHLayout.isUltraShortPortrait(viewport: viewportSize)
        // Portrait: dynamically lift the camera viewport clear of bottom HUD cards & keep clear of Top Banner!
        let fallbackBottom = portraitBottomHudClearance(
            isActiveNavigation: isActiveNavigation,
            isBottomControlsExpanded: false,
            isMusicExpanded: isMusicExpanded,
            isPlaceActionCardVisible: false,
            uiScale: uiScale
        )
        let collapsedLiftThreshold: CGFloat = 110.0 * min(1.22, max(0.92, uiScale))
        let effectiveBottomHud: CGFloat
        if isUltraShort && isActiveNavigation && bottomHudOcclusionHeight <= collapsedLiftThreshold {
            effectiveBottomHud = 112.0
        } else {
            effectiveBottomHud = bottomHudOcclusionHeight > 1.0 ? bottomHudOcclusionHeight : fallbackBottom
        }
        let rawBottom = safeAreaInsets.bottom + effectiveBottomHud
        let maxTotalInset = viewportSize.height * 0.72
        var clampedBottom = min(viewportSize.height * 0.52, max(0.0, rawBottom))

        let rawTop: CGFloat = safeAreaInsets.top + (isUltraShort
            ? (isActiveNavigation ? 56.0 : 24.0)
            : (isActiveNavigation ? 96.0 : 40.0))
        // Guarantee at least 28% of screen height remains open between top banner and bottom cards
        let maxTopAllowed = max(0.0, maxTotalInset - clampedBottom)
        let clampedTop = min(rawTop, maxTopAllowed)
        if clampedTop + clampedBottom > maxTotalInset {
            clampedBottom = max(0.0, maxTotalInset - clampedTop)
        }
        return UIEdgeInsets(top: clampedTop, left: 0, bottom: clampedBottom, right: 0)
    }
    #endif
}

#if canImport(MapLibre)
/// Absorbs first-swipe upward gestures starting inside the bottom Home Indicator strip so
/// `.defersSystemGestures(on: .bottom)` wakes the home bar WITHOUT panning or unlocking the map!
/// Touches anywhere above the bottom Home Indicator strip fail instantaneously at `touchesBegan` (`0ms` delay).
private final class SHBottomEdgeSwipeShieldGestureRecognizer: UIPanGestureRecognizer {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        maximumNumberOfTouches = 1
        cancelsTouchesInView = true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let view, let touch = touches.first else {
            state = .failed
            return
        }
        let pt = touch.location(in: view)
        let homeZone = max(28.0, view.safeAreaInsets.bottom - 2.0)
        if pt.y < view.bounds.height - homeZone {
            state = .failed
            return
        }
        super.touchesBegan(touches, with: event)
    }
}

/// Req #103 (v1.0.54): Non-intrusive simultaneous touch observer that triggers temporary 120Hz ProMotion boost
/// the instant the user touches, drags, or pinches the map, without blocking any MapLibre gesture recognizers.
private final class SHTouchActivityGestureRecognizer: UIGestureRecognizer {
    var onTouchBeganOrMoved: (() -> Void)?
    var onTouchEnded: (() -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        onTouchBeganOrMoved?()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        onTouchBeganOrMoved?()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        onTouchEnded?()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        onTouchEnded?()
        state = .failed
    }
}

private struct ShioriMapLibreRepresentable: UIViewRepresentable {
    let userCoordinate: CLLocationCoordinate2D
    let userHeading: Double
    let speedKmh: Double
    let isSceneActive: Bool
    @Binding var isFollowingUser: Bool
    @Binding var isNorthUp: Bool
    let autoRecenterAfterPan: Bool
    let distanceToNextManeuverMeters: Double?
    let activeRouteID: UUID?
    let activeRouteCoordinates: [CLLocationCoordinate2D]
    let activeRouteSteps: [SHRouteStep]
    let activeRouteCurrentStepIndex: Int
    let activeRouteSegmentIndex: Int
    let activeRouteSegmentFraction: Double
    let destinationCoordinate: CLLocationCoordinate2D?
    let snappedDestinationCoordinate: CLLocationCoordinate2D?
    let destinationTitle: String?
    let waypointCoordinates: [CLLocationCoordinate2D]
    let approachingCameras: [SHSpeedCameraAlert]
    let activeSectionStartCameraID: Int32?
    let isInTunnel: Bool
    let isActiveNavigation: Bool
    let isRoutePreviewMode: Bool
    let isLiveStopEditorMode: Bool
    let alternativeRoutePolylines: [SHAlternativeRouteOverlay]
    let previewFitBoundsTrigger: Int
    let previewFocusCoordinate: CLLocationCoordinate2D?
    let focusedStepID: UUID?
    let focusedStepTrigger: Int
    let previewBottomOcclusionHeight: CGFloat
    let isDarkMap: Bool
    let appLanguage: SHAppLanguage
    let routeGlowHex: String
    let highContrast: Bool
    let showTrafficOverlay: Bool
    let immersive3DCamera: Bool
    let customPuckFileName: String?
    let customPuckVersion: Int
    let uiScale: CGFloat
    let mapVersionTag: String
    let performanceSettings: SHPerformanceSettings
    let visibleParkingLots: [SHParkingLotItem]
    let parkingExploreState: SHMapParkingExploreState?
    let pendingPlacePinCoordinate: CLLocationCoordinate2D?
    let pendingPlacePinTitle: String?
    let bottomHudOcclusionHeight: CGFloat
    let isMusicExpanded: Bool
    let junctionBuildingQuery: SHJunctionBuildingQueryRequest?
    var onJunctionBuildingsExtracted: (@MainActor (String, [SHJunctionLocalBuilding]) -> Void)?
    var onLongPressCoordinate: ((CLLocationCoordinate2D) -> Void)?
    var onSelectEnforcement: ((SHEnforcementDetailItem) -> Void)?
    var onSelectParkingLot: ((SHParkingLotItem) -> Void)?
    var onSelectRouteStep: (@MainActor (UUID) -> Void)?
    var onSelectAlternativeRoute: (@MainActor (UUID) -> Void)?
    var onMapTappedBackground: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> MLNMapView {
        ShioriTileURLProtocol.registerProtocol()
        let styleURL = context.coordinator.writeTemporaryStyleFile(
            isDark: isDarkMap,
            accentHex: routeGlowHex,
            highContrast: highContrast,
            showTrafficOverlay: showTrafficOverlay,
            mapVersionTag: mapVersionTag
        )
        let initialBounds = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen.bounds }
            .first ?? CGRect(x: 0, y: 0, width: 393, height: 852)
        let mapView = MLNMapView(frame: initialBounds, styleURL: styleURL)
        mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mapView.delegate = context.coordinator
        // Req #63 (v1.0.29): Google Maps-like zoom bounds & smooth gesture feel
        mapView.minimumZoomLevel = 5.5
        mapView.maximumZoomLevel = 18.2
        mapView.decelerationRate = UIScrollView.DecelerationRate.normal.rawValue
        mapView.allowsZooming = true
        mapView.allowsTilting = true
        mapView.automaticallyAdjustsContentInset = false
        context.coordinator.attachMapView(mapView)
        context.coordinator.applyThermalAwareFrameRate(to: mapView)
        context.coordinator.observeSystemLifecycle(for: mapView)

        mapView.compassView.isHidden = true
        mapView.logoView.isHidden = true
        mapView.attributionButton.isHidden = true
        // Bug #6 Fix: Disable MapLibre's raw GPS blue dot so ONLY our single road-snapped vehicle puck renders!
        mapView.showsUserLocation = false
        mapView.showsUserHeadingIndicator = false
        context.coordinator.syncAdaptiveContentInset(on: mapView)

        if CLLocationCoordinate2DIsValid(userCoordinate) {
            let (acrossDist, targetZoom, targetPitch) = ShioriMapLibreView.adaptiveCamera(
                forSpeedKmh: speedKmh,
                maneuverDistanceMeters: distanceToNextManeuverMeters,
                immersive3D: immersive3DCamera
            )
            let effectiveHeading = isNorthUp ? 0.0 : userHeading
            let effectivePitch: CGFloat = isNorthUp ? 0.0 : targetPitch
            let isInitialLandscape = initialBounds.width > initialBounds.height * 1.12
            let camCenter = isNorthUp
                ? userCoordinate
                : Coordinator.forwardOffsetCameraCenter(
                    from: userCoordinate,
                    acrossDistance: acrossDist,
                    headingDegrees: userHeading,
                    immersive3D: immersive3DCamera,
                    isLandscape: isInitialLandscape
                )
            mapView.setCenter(camCenter, zoomLevel: targetZoom, direction: effectiveHeading, animated: false)
            let cam = MLNMapCamera(
                lookingAtCenter: camCenter,
                acrossDistance: acrossDist,
                pitch: effectivePitch,
                heading: effectiveHeading
            )
            mapView.setCamera(cam, animated: false)
        }

        // Bottom Home-Indicator swipe shield: absorbs the deferred first upward swipe from the home bar
        // so waking the home indicator NEVER pans the map or breaks camera follow mode!
        let homeEdgeShield = SHBottomEdgeSwipeShieldGestureRecognizer(target: nil, action: nil)
        homeEdgeShield.delegate = context.coordinator
        for existingGR in mapView.gestureRecognizers ?? [] {
            existingGR.require(toFail: homeEdgeShield)
        }
        mapView.addGestureRecognizer(homeEdgeShield)

        let lp = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        lp.require(toFail: homeEdgeShield)
        mapView.addGestureRecognizer(lp)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleMapTap(_:)))
        tap.cancelsTouchesInView = false
        tap.require(toFail: homeEdgeShield)
        tap.require(toFail: lp)
        mapView.addGestureRecognizer(tap)
        // Req #103 (v1.0.54): Instant 120Hz ProMotion boost during touch/pan/pinch/inertial deceleration
        let touchBoostGR = SHTouchActivityGestureRecognizer(target: nil, action: nil)
        touchBoostGR.delegate = context.coordinator
        touchBoostGR.onTouchBeganOrMoved = { [weak coord = context.coordinator, weak mapView] in
            guard let coord, let mapView else { return }
            coord.beginInteractive120HzBoost(on: mapView)
        }
        touchBoostGR.onTouchEnded = { [weak coord = context.coordinator, weak mapView] in
            guard let coord, let mapView else { return }
            coord.endTouchHoldAndScheduleFpsRestore(on: mapView)
        }
        mapView.addGestureRecognizer(touchBoostGR)
        return mapView
    }

    func updateUIView(_ mapView: MLNMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attachMapView(mapView)

        // Bug #7 Fix: NEVER submit Metal GPU camera animations or style mutations while app is backgrounded/inactive!
        guard isSceneActive,
              UIApplication.shared.applicationState == .active,
              !context.coordinator.isPausedForBackground else {
            return
        }

        if context.coordinator.lastDark != isDarkMap ||
           context.coordinator.lastGlowHex != routeGlowHex ||
           context.coordinator.lastHC != highContrast ||
           context.coordinator.lastMapVersionTag != mapVersionTag {
            let url = context.coordinator.writeTemporaryStyleFile(
                isDark: isDarkMap,
                accentHex: routeGlowHex,
                highContrast: highContrast,
                showTrafficOverlay: showTrafficOverlay,
                mapVersionTag: mapVersionTag
            )
            context.coordinator.invalidateOverlayCache()
            mapView.styleURL = url
        } else {
            context.coordinator.syncTrafficLayerVisibility(on: mapView, visible: showTrafficOverlay)
            context.coordinator.syncActiveSectionZoneHighlight(on: mapView, activeStartCamID: activeSectionStartCameraID)
            context.coordinator.syncTunnelBuildingOpacity(on: mapView, inTunnel: isInTunnel)
            context.coordinator.syncCustomPuckIfNeeded(on: mapView)
            context.coordinator.syncOverlaysIfNeeded(on: mapView)
        }

        if context.coordinator.lastPerformanceSettings != performanceSettings {
            context.coordinator.lastPerformanceSettings = performanceSettings
            context.coordinator.applyThermalAwareFrameRate(to: mapView)
        }

        // Sync landscape active-navigation left-sidebar contentInset so the vehicle puck centers cleanly
        // inside the open right-hand map viewport (and resets cleanly to .zero in portrait / cruise / preview).
        context.coordinator.syncAdaptiveContentInset(on: mapView)

        let isParkingExploreActive = parkingExploreState?.isActive == true
        // New Req #8 & Mod 7m1 & Req #13 & Bug #26: Feed smooth CADisplayLink vehicle & stabilized camera interpolator!
        context.coordinator.updateTargetTelemetry(
            coordinate: userCoordinate,
            heading: userHeading,
            speedKmh: speedKmh,
            maneuverDistanceMeters: distanceToNextManeuverMeters,
            isFollowing: isFollowingUser && !isRoutePreviewMode && !isParkingExploreActive,
            isNorthUp: isNorthUp,
            on: mapView
        )
        if isParkingExploreActive {
            context.coordinator.updateParkingExploreCameraIfNeeded(on: mapView)
        } else {
            context.coordinator.resetParkingExploreCameraState()
            context.coordinator.updatePreviewCameraIfNeeded(on: mapView)
            context.coordinator.updateFocusedStepCameraIfNeeded(on: mapView)
        }
        context.coordinator.extractJunctionBuildingsIfNeeded(on: mapView)
    }

    static func dismantleUIView(_ uiView: MLNMapView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, MLNMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: ShioriMapLibreRepresentable
        var lastDark: Bool?
        var lastGlowHex: String?
        var lastHC: Bool?
        var lastMapVersionTag: String?
        var lastCustomPuckFileName: String?
        var lastCustomPuckVersion: Int = -1
        var lastPerformanceSettings: SHPerformanceSettings?
        var isPausedForBackground: Bool = false
        /// Req #103 (v1.0.54): Temporary 120Hz ProMotion boost while user touches, zooms, pans, or map decelerates.
        private var isUserTouchingMap: Bool = false
        private var isMapGestureDecelerating: Bool = false
        private var touchBoostReleaseTask: Task<Void, Never>?

        private weak var mapViewRef: MLNMapView?
        private var displayLink: CADisplayLink?
        private var hasInitialPosition: Bool = false
        private var startCoordinate = CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468)
        private var targetCoordinate = CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468)
        private var displayedCoordinate = CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468)
        private var startHeading: Double = 0.0
        private var targetHeading: Double = 0.0
        private var displayedHeading: Double = 0.0
        private var cameraSmoothedHeading: Double = 0.0
        private var interpStartTime: CFTimeInterval = 0
        private var interpDuration: CFTimeInterval = 0.95
        private var lastTargetUpdateTime: CFTimeInterval = 0
        private var lastCameraTickTime: CFTimeInterval = 0
        private var lastWasFollowingUser: Bool = true
        private var lastIsNorthUp: Bool = false
        private var lastImmersive3DCamera: Bool = false
        private var smoothedAcrossDistance: CLLocationDistance = 760.0
        private var smoothedPitch: CGFloat = 46.0
        private var recenterAnimationUntil: CFTimeInterval = 0

        private var renderedRouteID: UUID?
        private var lastTrimmedSegmentIndex: Int = -1
        private var lastTrimmedRouteCoord = kCLLocationCoordinate2DInvalid
        /// Audit #1 (v1.0.25): Cached cumulative arc-length & far-tail split index for long-route segmented rendering.
        private var cachedRouteArcRouteID: UUID?
        private var cachedRouteCumMeters: [Double] = []
        private var renderedFarTailStartIndex: Int = -1
        private var renderedDestinationLat: Double?
        private var renderedDestinationLon: Double?
        private var renderedArrivalConnectorSignature: Int = -1
        private var renderedArrivalConnectorDarkMap: Bool? = nil
        private var renderedWaypointSignature: Int = -1
        private var renderedCameraIDs: [Int32] = []
        private var lastActiveSectionStartCameraID: Int32? = nil
        private var hasSyncedActiveSectionStyle: Bool = false
        private var lastTunnelBuildingFadeActive: Bool? = nil
        private var defaultBuildingOpacityExpression: NSExpression? = nil
        private var defaultElevatedBuildingOpacityExpression: NSExpression? = nil
        private struct ManeuverBadgeCacheKey: Hashable {
            let maneuver: SHManeuverKind
            let isDark: Bool
            let isFocused: Bool
        }

        private static let allManeuverKinds: [SHManeuverKind] = [
            .depart, .straight, .slightRight, .turnRight, .sharpRight,
            .slightLeft, .turnLeft, .sharpLeft, .uTurn, .twoStageLeftTurn,
            .enterRamp, .enterTunnel, .arrive, .enterRampLeft, .enterRoundabout
        ]

        private static var maneuverBadgeCache: [ManeuverBadgeCacheKey: UIImage] = [:]

        private var renderedAltRouteSignature: Int = -1
        private var renderedParkingSignature: Int = -1
        private var renderedParkingExploreSignature: Int = -1
        private var renderedPendingPinSignature: Int = -1
        private var renderedParkingExploreWasActive: Bool = false
        private var lastAppliedParkingExploreFitTrigger: Int = -1
        private var lastAppliedParkingExploreFocusedLotID: Int64? = nil
        private var lastAppliedParkingExploreBoundsSize: CGSize = .zero
        private var lastAppliedParkingExplorePortraitOcc: CGFloat = -1
        private var lastAppliedParkingExploreLandscapeOcc: CGFloat = -1
        private var renderedWasPreviewMode: Bool = false
        private var renderedStepRouteID: UUID?
        private var renderedStepWasPreviewMode: Bool = false
        private var renderedStepWasActiveNav: Bool = false
        private var renderedStepFocusedID: UUID?
        private var renderedStepCurrentIndex: Int = -1
        private var renderedStepDarkMap: Bool?
        private var renderedStepLanguage: SHAppLanguage?
        private var renderedDisplayedManeuverSteps: [SHRouteStep] = []
        private var lastAppliedPreviewFitTrigger: Int = -1
        private var lastAppliedPreviewBoundsSize: CGSize = .zero
        private var lastAppliedContentInset: UIEdgeInsets = .zero
        private var lastAppliedFocusedStepTrigger: Int = 0
        private var lastRippleFrameTime: CFTimeInterval = 0
        private var lastRenderedPuckCoord = kCLLocationCoordinate2DInvalid
        private var lastRenderedPuckHeading: Double = .nan
        private var lastAppliedCamCoord = kCLLocationCoordinate2DInvalid
        private var lastAppliedCamHeading: Double = .nan
        private var lastAppliedCamAcross: CLLocationDistance = .nan
        private var lastAppliedCamPitch: CGFloat = .nan
        private var lastAppliedCamNorthUp: Bool?
        private var recenterTask: Task<Void, Never>?
        private var observers: [NSObjectProtocol] = []
        private var buildingFetchState = SHJunctionBuildingFetchStateMachine()

        init(parent: ShioriMapLibreRepresentable) {
            self.parent = parent
        }

        func attachMapView(_ mapView: MLNMapView) {
            mapViewRef = mapView
        }

        func teardown() {
            displayLink?.invalidate()
            displayLink = nil
            recenterTask?.cancel()
            recenterTask = nil
            touchBoostReleaseTask?.cancel()
            touchBoostReleaseTask = nil
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
            observers.removeAll()
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer is SHBottomEdgeSwipeShieldGestureRecognizer ||
                otherGestureRecognizer is SHBottomEdgeSwipeShieldGestureRecognizer {
                return false
            }
            return gestureRecognizer is SHTouchActivityGestureRecognizer || otherGestureRecognizer is SHTouchActivityGestureRecognizer
        }

        func beginInteractive120HzBoost(on mapView: MLNMapView) {
            touchBoostReleaseTask?.cancel()
            touchBoostReleaseTask = nil
            let wasBoosted = isUserTouchingMap || isMapGestureDecelerating
            isUserTouchingMap = true
            if !wasBoosted {
                applyThermalAwareFrameRate(to: mapView)
            }
        }

        func endTouchHoldAndScheduleFpsRestore(on mapView: MLNMapView, delayMs: Int = 320) {
            isUserTouchingMap = false
            touchBoostReleaseTask?.cancel()
            touchBoostReleaseTask = Task { @MainActor [weak self, weak mapView] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self, let mapView, !self.isPausedForBackground else { return }
                if !self.isUserTouchingMap && !self.isMapGestureDecelerating {
                    self.applyThermalAwareFrameRate(to: mapView)
                }
            }
        }

        func invalidateOverlayCache() {
            renderedRouteID = nil
            lastTrimmedSegmentIndex = -1
            lastTrimmedRouteCoord = kCLLocationCoordinate2DInvalid
            cachedRouteArcRouteID = nil
            cachedRouteCumMeters = []
            renderedFarTailStartIndex = -1
            renderedDestinationLat = nil
            renderedDestinationLon = nil
            renderedArrivalConnectorSignature = -1
            renderedArrivalConnectorDarkMap = nil
            renderedWaypointSignature = -1
            renderedParkingSignature = -1
            renderedParkingExploreSignature = -1
            renderedPendingPinSignature = -1
            renderedParkingExploreWasActive = false
            renderedCameraIDs = []
            lastActiveSectionStartCameraID = nil
            hasSyncedActiveSectionStyle = false
            renderedAltRouteSignature = -1
            renderedWasPreviewMode = false
            renderedStepRouteID = nil
            renderedStepFocusedID = nil
            renderedStepCurrentIndex = -1
            renderedStepDarkMap = nil
            renderedStepLanguage = nil
            renderedDisplayedManeuverSteps = []
            lastAppliedPreviewFitTrigger = -1
            lastRenderedPuckCoord = kCLLocationCoordinate2DInvalid
            lastRenderedPuckHeading = .nan
            lastAppliedCamCoord = kCLLocationCoordinate2DInvalid
            lastAppliedCamHeading = .nan
        }

        // Mod 7m1 + v3.4.6 Calibration: Shifts camera look-at target forward along travel heading so the
        // vehicle puck sits in the classic lower-third (~73% from top in portrait nav, ~75% in cruise)
        // with ~30–45pt breathing room above collapsed/expanded bottom capsules and maximum road ahead!
        static func forwardOffsetCameraCenter(
            from coord: CLLocationCoordinate2D,
            acrossDistance: CLLocationDistance,
            headingDegrees: Double,
            immersive3D: Bool = false,
            isLandscape: Bool = false
        ) -> CLLocationCoordinate2D {
            let offsetFactor: Double
            if isLandscape {
                offsetFactor = immersive3D ? 0.11 : 0.07
            } else {
                offsetFactor = immersive3D ? 0.20 : 0.15
            }
            let offsetMeters = acrossDistance * offsetFactor
            let rad = headingDegrees * .pi / 180.0
            let dNorth = cos(rad) * offsetMeters
            let dEast = sin(rad) * offsetMeters
            let cosLat = max(0.2, cos(coord.latitude * .pi / 180.0))
            return CLLocationCoordinate2D(
                latitude: coord.latitude + dNorth / 111_132.0,
                longitude: coord.longitude + dEast / (111_320.0 * cosLat)
            )
        }

        func syncAdaptiveContentInset(on mapView: MLNMapView) {
            let bounds = mapView.bounds
            guard bounds.width > 50, bounds.height > 50 else { return }
            let suppressAdaptiveInset = parent.isRoutePreviewMode || (parent.parkingExploreState?.isActive == true)
            let desiredInset = ShioriMapLibreView.adaptiveContentInset(
                viewportSize: bounds.size,
                safeAreaInsets: mapView.safeAreaInsets,
                isActiveNavigation: parent.isActiveNavigation,
                isRoutePreviewMode: suppressAdaptiveInset,
                bottomHudOcclusionHeight: parent.bottomHudOcclusionHeight,
                isMusicExpanded: parent.isMusicExpanded,
                uiScale: parent.uiScale
            )

            let changed = Swift.abs(desiredInset.left - lastAppliedContentInset.left) > 2.0 ||
                Swift.abs(desiredInset.top - lastAppliedContentInset.top) > 2.0 ||
                Swift.abs(desiredInset.bottom - lastAppliedContentInset.bottom) > 2.0 ||
                Swift.abs(desiredInset.right - lastAppliedContentInset.right) > 2.0
            if changed {
                lastAppliedContentInset = desiredInset
                mapView.setContentInset(desiredInset, animated: true, completionHandler: nil)
                // v3.3.1: Smoothly re-focus the following camera over 0.32s the instant bottom cards expand/collapse,
                // so the vehicle puck glides upward out of the way even when stationary at a red light!
                if parent.isFollowingUser && !parent.isRoutePreviewMode && !(parent.parkingExploreState?.isActive ?? false) && hasInitialPosition {
                    lastAppliedCamCoord = kCLLocationCoordinate2DInvalid
                    recenterAnimationUntil = CACurrentMediaTime() + 0.36
                    scheduleAnimatedCameraTransition(
                        on: mapView,
                        coordinate: displayedCoordinate,
                        heading: cameraSmoothedHeading,
                        acrossDistance: smoothedAcrossDistance,
                        pitch: smoothedPitch,
                        isNorthUp: parent.isNorthUp,
                        duration: 0.32
                    )
                }
            }
        }

        private static func planarDistanceMeters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            let cosLat = cos(a.latitude * .pi / 180.0)
            let dx = (b.longitude - a.longitude) * 111_320.0 * cosLat
            let dy = (b.latitude - a.latitude) * 111_132.0
            return hypot(dx, dy)
        }

        private static func shortestAngleDelta(from startDeg: Double, to endDeg: Double) -> Double {
            var d = fmod(endDeg - startDeg + 540.0, 360.0) - 180.0
            if d < -180.0 { d += 360.0 }
            return d
        }

        private func ensureDisplayLinkRunning() {
            if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(handleDisplayLinkTick(_:)))
                applyThermalFrameRateRange(to: link)
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
            displayLink?.isPaused = isPausedForBackground
        }

        private func effectiveTargetFps() -> Int {
            let perf = parent.performanceSettings
            let thermal = ProcessInfo.processInfo.thermalState
            // Req #103 (v1.0.54): Always boost to silky 120Hz ProMotion during active touch, pinch/zoom, or
            // inertial map glide (unless critically overheating), then drop cleanly back to Settings FPS when idle/navigating!
            if (isUserTouchingMap || isMapGestureDecelerating) &&
               !(perf.enableThermalFrameRateThrottle && thermal == .critical) {
                return 120
            }
            let isStationary = parent.speedKmh < 1.5
            var target = perf.mapFrameRateCap.rawValue

            if perf.enableThermalFrameRateThrottle {
                switch thermal {
                case .serious:
                    target = min(target, target >= 120 ? 60 : 30)
                case .critical:
                    target = min(target, 30)
                default:
                    break
                }
            }
            if perf.enableStationaryFrameRateDrop && isStationary {
                target = min(target, 30)
            }
            return target
        }

        private func applyThermalFrameRateRange(to link: CADisplayLink) {
            let target = effectiveTargetFps()
            if target >= 120 {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            } else if target >= 60 {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            } else {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            }
        }

        func updateTargetTelemetry(
            coordinate: CLLocationCoordinate2D,
            heading: Double,
            speedKmh: Double,
            maneuverDistanceMeters: Double?,
            isFollowing: Bool,
            isNorthUp: Bool,
            on mapView: MLNMapView
        ) {
            guard CLLocationCoordinate2DIsValid(coordinate) else { return }
            let now = CACurrentMediaTime()
            let jumpedBackToFollow = isFollowing && !lastWasFollowingUser
            let northUpChanged = (isNorthUp != lastIsNorthUp)
            let immersive3DChanged = (parent.immersive3DCamera != lastImmersive3DCamera)
            lastWasFollowingUser = isFollowing
            lastIsNorthUp = isNorthUp
            lastImmersive3DCamera = parent.immersive3DCamera

            let targetCam = ShioriMapLibreView.adaptiveCamera(
                forSpeedKmh: speedKmh,
                maneuverDistanceMeters: maneuverDistanceMeters,
                immersive3D: parent.immersive3DCamera
            )

            let jumpDist: Double = hasInitialPosition
                ? Self.planarDistanceMeters(displayedCoordinate, coordinate)
                : Double.greatestFiniteMagnitude
            if !hasInitialPosition || jumpDist > 85.0 {
                // Initial fix or large jump (e.g. ending simulation and snapping back to real GPS): teleport cleanly!
                hasInitialPosition = true
                startCoordinate = coordinate
                targetCoordinate = coordinate
                displayedCoordinate = coordinate
                startHeading = heading
                targetHeading = heading
                displayedHeading = heading
                cameraSmoothedHeading = heading
                smoothedAcrossDistance = targetCam.acrossDistance
                smoothedPitch = targetCam.pitch
                interpStartTime = now
                interpDuration = 0.2
                lastTargetUpdateTime = now
                lastCameraTickTime = now

                updatePuckOverlay(on: mapView, coordinate: displayedCoordinate, heading: displayedHeading)
                updateRouteOverlay(on: mapView, puckCoordinate: displayedCoordinate, force: true)
                if (jumpedBackToFollow || northUpChanged) && isFollowing && mapView.bounds.width > 10 {
                    recenterAnimationUntil = now + 0.50
                    scheduleAnimatedCameraTransition(
                        on: mapView,
                        coordinate: displayedCoordinate,
                        heading: cameraSmoothedHeading,
                        acrossDistance: smoothedAcrossDistance,
                        pitch: smoothedPitch,
                        isNorthUp: isNorthUp,
                        duration: 0.44
                    )
                } else if isFollowing && mapView.bounds.width > 10 && now >= recenterAnimationUntil {
                    applyFollowingCamera(
                        on: mapView,
                        coordinate: displayedCoordinate,
                        heading: cameraSmoothedHeading,
                        acrossDistance: smoothedAcrossDistance,
                        pitch: smoothedPitch,
                        isNorthUp: isNorthUp,
                        duration: 0.0
                    )
                }
                return
            }

            let targetDeltaM = Self.planarDistanceMeters(targetCoordinate, coordinate)
            let headingDeltaDeg = Swift.abs(Self.shortestAngleDelta(from: targetHeading, to: heading))
            let zoomDeltaM = Swift.abs(targetCam.acrossDistance - smoothedAcrossDistance)
            let pitchDeltaDeg = Swift.abs(targetCam.pitch - smoothedPitch)
            let minPosDelta = (speedKmh < 1.5) ? 0.15 : 0.08
            let minHdgDelta = (speedKmh < 1.5) ? 1.2 : 0.5
            if targetDeltaM >= minPosDelta || headingDeltaDeg >= minHdgDelta || zoomDeltaM > 20.0 || pitchDeltaDeg > 0.6 || immersive3DChanged {
                let elapsed = (lastTargetUpdateTime > 0) ? (now - lastTargetUpdateTime) : 0.20
                let baseDur: CFTimeInterval = min(0.32, max(0.12, elapsed * 0.85))
                interpDuration = (targetDeltaM > 35.0) ? min(baseDur, 0.22) : baseDur
                startCoordinate = displayedCoordinate
                targetCoordinate = coordinate
                startHeading = displayedHeading
                targetHeading = heading
                interpStartTime = now
                lastTargetUpdateTime = now
                ensureDisplayLinkRunning()
            }

            if (jumpedBackToFollow || (northUpChanged && isFollowing) || (immersive3DChanged && isFollowing)) && mapView.bounds.width > 10 {
                if immersive3DChanged {
                    smoothedAcrossDistance = targetCam.acrossDistance
                    smoothedPitch = targetCam.pitch
                }
                recenterAnimationUntil = now + 0.50
                scheduleAnimatedCameraTransition(
                    on: mapView,
                    coordinate: displayedCoordinate,
                    heading: cameraSmoothedHeading,
                    acrossDistance: smoothedAcrossDistance,
                    pitch: smoothedPitch,
                    isNorthUp: isNorthUp,
                    duration: 0.48
                )
            }
        }

        // Req #13 Fix: Escape SwiftUI's layout CATransaction via a yielded @MainActor Task
        // so changing Compass mode or recentering ALWAYS performs a smooth 0.44s camera transition!
        private func scheduleAnimatedCameraTransition(
            on mapView: MLNMapView,
            coordinate: CLLocationCoordinate2D,
            heading: Double,
            acrossDistance: CLLocationDistance,
            pitch: CGFloat,
            isNorthUp: Bool,
            duration: TimeInterval
        ) {
            recenterTask?.cancel()
            recenterTask = Task { @MainActor [weak self, weak mapView] in
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled,
                      let self, let mapView,
                      !self.isPausedForBackground,
                      UIApplication.shared.applicationState == .active,
                      mapView.bounds.width > 10 else { return }
                self.applyFollowingCamera(
                    on: mapView,
                    coordinate: coordinate,
                    heading: heading,
                    acrossDistance: acrossDistance,
                    pitch: pitch,
                    isNorthUp: isNorthUp,
                    duration: duration
                )
            }
        }

        private func applyFollowingCamera(
            on mapView: MLNMapView,
            coordinate: CLLocationCoordinate2D,
            heading: Double,
            acrossDistance: CLLocationDistance,
            pitch: CGFloat,
            isNorthUp: Bool,
            duration: TimeInterval
        ) {
            // v1.0.21 Thermal Fix: Skip no-op Metal camera submissions when nothing actually moved!
            if duration <= 0.01 &&
               CLLocationCoordinate2DIsValid(lastAppliedCamCoord) &&
               lastAppliedCamNorthUp == isNorthUp &&
               Self.planarDistanceMeters(lastAppliedCamCoord, coordinate) < 0.08 &&
               Swift.abs(Self.shortestAngleDelta(from: lastAppliedCamHeading, to: heading)) < 0.12 &&
               Swift.abs(lastAppliedCamAcross - acrossDistance) < 0.5 &&
               Swift.abs(lastAppliedCamPitch - pitch) < 0.08 {
                return
            }
            lastAppliedCamCoord = coordinate
            lastAppliedCamHeading = heading
            lastAppliedCamAcross = acrossDistance
            lastAppliedCamPitch = pitch
            lastAppliedCamNorthUp = isNorthUp

            let effectiveHeading = isNorthUp ? 0.0 : heading
            let effectivePitch: CGFloat = isNorthUp ? 0.0 : pitch
            let isLandscape = mapView.bounds.width > mapView.bounds.height * 1.12
            let camCenter = isNorthUp
                ? coordinate
                : Self.forwardOffsetCameraCenter(
                    from: coordinate,
                    acrossDistance: acrossDistance,
                    headingDegrees: heading,
                    immersive3D: parent.immersive3DCamera,
                    isLandscape: isLandscape
                )
            let cam = MLNMapCamera(
                lookingAtCenter: camCenter,
                acrossDistance: acrossDistance,
                pitch: effectivePitch,
                heading: effectiveHeading
            )
            if duration > 0.01 {
                let timing = CAMediaTimingFunction(name: .easeInEaseOut)
                mapView.setCamera(cam, withDuration: duration, animationTimingFunction: timing)
            } else {
                mapView.setCamera(cam, animated: false)
            }
        }

        @objc private func handleDisplayLinkTick(_ link: CADisplayLink) {
            guard !isPausedForBackground,
                  parent.isSceneActive,
                  UIApplication.shared.applicationState == .active,
                  let mapView = mapViewRef else {
                displayLink?.isPaused = true
                return
            }

            let now = CACurrentMediaTime()
            let dt = (lastCameraTickTime > 0) ? min(0.05, max(0.004, now - lastCameraTickTime)) : 0.016
            lastCameraTickTime = now

            let t = min(1.0, max(0.0, (now - interpStartTime) / max(0.05, interpDuration)))

            displayedCoordinate = CLLocationCoordinate2D(
                latitude: startCoordinate.latitude + (targetCoordinate.latitude - startCoordinate.latitude) * t,
                longitude: startCoordinate.longitude + (targetCoordinate.longitude - startCoordinate.longitude) * t
            )
            // Silky frame-rate-independent exponential angular smoothing for both puck and map camera
            // (eliminates nervous compass twitch while still tracking real turns fluidly).
            let puckTau: Double = (parent.speedKmh < 2.0) ? 0.16 : 0.11
            let puckAlpha = 1.0 - exp(-dt / puckTau)
            let puckHdgErr = Self.shortestAngleDelta(from: displayedHeading, to: targetHeading)
            if Swift.abs(puckHdgErr) < 0.12 {
                displayedHeading = targetHeading
            } else {
                displayedHeading = fmod(displayedHeading + puckHdgErr * puckAlpha + 360.0, 360.0)
            }

            let camTau: Double = (parent.speedKmh < 2.0) ? 0.25 : 0.18
            let camAlpha = 1.0 - exp(-dt / camTau)
            let camHdgErr = Self.shortestAngleDelta(from: cameraSmoothedHeading, to: displayedHeading)
            if Swift.abs(camHdgErr) < 0.12 {
                cameraSmoothedHeading = displayedHeading
            } else {
                cameraSmoothedHeading = fmod(cameraSmoothedHeading + camHdgErr * camAlpha + 360.0, 360.0)
            }
            let isHeadingSettling = Swift.abs(puckHdgErr) >= 0.20 || Swift.abs(camHdgErr) >= 0.20

            // v1.0.21 Thermal Fix: Only mutate puck GeoJSON when position/heading actually changed!
            let puckMoved = !CLLocationCoordinate2DIsValid(lastRenderedPuckCoord) ||
                Self.planarDistanceMeters(lastRenderedPuckCoord, displayedCoordinate) >= 0.06 ||
                lastRenderedPuckHeading.isNaN ||
                Swift.abs(Self.shortestAngleDelta(from: lastRenderedPuckHeading, to: displayedHeading)) >= 0.15
            if puckMoved {
                lastRenderedPuckCoord = displayedCoordinate
                lastRenderedPuckHeading = displayedHeading
                updatePuckOverlay(on: mapView, coordinate: displayedCoordinate, heading: displayedHeading)
                updateRouteOverlay(on: mapView, puckCoordinate: displayedCoordinate, force: false)
            }

            // Bug #26 Fix: Slew-rate & hysteresis-damped camera height so city driving never jumps zoom abruptly
            let desiredCam = ShioriMapLibreView.adaptiveCamera(
                forSpeedKmh: parent.speedKmh,
                maneuverDistanceMeters: parent.distanceToNextManeuverMeters,
                immersive3D: parent.immersive3DCamera
            )
            let acrossDiff = desiredCam.acrossDistance - smoothedAcrossDistance
            var isZoomSettling = false
            if Swift.abs(acrossDiff) > 20.0 {
                let maxStepM = (Swift.abs(acrossDiff) > 160.0 ? 360.0 : 105.0) * dt
                let stepM = max(-maxStepM, min(maxStepM, acrossDiff))
                smoothedAcrossDistance += stepM
                isZoomSettling = Swift.abs(desiredCam.acrossDistance - smoothedAcrossDistance) > 20.0
            }
            let pitchDiff = desiredCam.pitch - smoothedPitch
            var isPitchSettling = false
            if Swift.abs(pitchDiff) > 0.35 {
                let maxPitchStep = CGFloat((Swift.abs(pitchDiff) > 6.0 ? 22.0 : 5.0) * dt)
                smoothedPitch += max(-maxPitchStep, min(maxPitchStep, pitchDiff))
                isPitchSettling = Swift.abs(desiredCam.pitch - smoothedPitch) > 0.35
            }

            if parent.isFollowingUser && !parent.isRoutePreviewMode && !(parent.parkingExploreState?.isActive ?? false) && mapView.bounds.width > 10 && now >= recenterAnimationUntil {
                syncAdaptiveContentInset(on: mapView)
                applyFollowingCamera(
                    on: mapView,
                    coordinate: displayedCoordinate,
                    heading: cameraSmoothedHeading,
                    acrossDistance: smoothedAcrossDistance,
                    pitch: smoothedPitch,
                    isNorthUp: parent.isNorthUp,
                    duration: 0.0
                )
            }

            // v1.0.21 Thermal Fix: Run concentric water ripples at calm 20 Hz (0.050s) ONLY while moving under nominal/fair thermals;
            // when parked/stopped at a light or under .serious/.critical thermal load, draw one crisp static ring and pause CADisplayLink!
            let thermal = ProcessInfo.processInfo.thermalState
            let shouldAnimateRipples = !parent.approachingCameras.isEmpty &&
                (parent.speedKmh >= 1.5 || t < 1.0) &&
                thermal != .serious && thermal != .critical
            if shouldAnimateRipples {
                if (now - lastRippleFrameTime) >= 0.050 {
                    lastRippleFrameTime = now
                    updateCameraRippleAnimation(on: mapView, now: now)
                }
            } else if !parent.approachingCameras.isEmpty && (now - lastRippleFrameTime) >= 0.5 {
                lastRippleFrameTime = now
                applyStaticCameraRippleRing(on: mapView)
            }

            if t >= 1.0 && !isHeadingSettling && !isZoomSettling && !isPitchSettling && !shouldAnimateRipples {
                displayLink?.isPaused = true
            }
        }

        private func applyStaticCameraRippleRing(on mapView: MLNMapView) {
            guard let style = mapView.style else { return }
            let specs: [(String, Double, Double, Double)] = [
                ("shiori-ov-cam-ripple-0", 21.0, 2.0, 0.55),
                ("shiori-ov-cam-ripple-1", 30.0, 1.3, 0.25),
                ("shiori-ov-cam-ripple-2", 14.0, 1.0, 0.0)
            ]
            for (id, r, w, op) in specs {
                guard let layer = style.layer(withIdentifier: id) as? MLNCircleStyleLayer else { continue }
                layer.circleRadius = NSExpression(forConstantValue: r)
                layer.circleStrokeWidth = NSExpression(forConstantValue: w)
                layer.circleStrokeOpacity = NSExpression(forConstantValue: op)
            }
        }

        private func updateCameraRippleAnimation(on mapView: MLNMapView, now: CFTimeInterval) {
            guard let style = mapView.style else { return }
            // Calm 2.25s period with 3 staggered smooth water waves (zero backwards shrinking!)
            let basePhase = (now * 0.44).truncatingRemainder(dividingBy: 1.0)
            let layerIDs = ["shiori-ov-cam-ripple-0", "shiori-ov-cam-ripple-1", "shiori-ov-cam-ripple-2"]

            for (idx, layerID) in layerIDs.enumerated() {
                guard let layer = style.layer(withIdentifier: layerID) as? MLNCircleStyleLayer else { continue }
                let p = (basePhase + Double(idx) / 3.0).truncatingRemainder(dividingBy: 1.0)
                // Smooth cubic ease-out expansion from right behind the 30px icon edge (12pt -> 40pt)
                let easeOut = 1.0 - pow(1.0 - p, 2.3)
                let radius = 12.0 + 28.0 * easeOut
                // Organic water ripple envelope: gentle bloom-in over first 16%, silky dissipation over remaining 84%
                let fadeIn = min(1.0, p / 0.16)
                let fadeOut = pow(max(0.0, 1.0 - p), 2.0)
                let strokeOp = fadeIn * fadeOut * 0.78
                let strokeW = max(0.85, 2.5 * (1.0 - 0.62 * p))
                layer.circleRadius = NSExpression(forConstantValue: radius)
                layer.circleStrokeWidth = NSExpression(forConstantValue: strokeW)
                layer.circleStrokeOpacity = NSExpression(forConstantValue: strokeOp)
            }
        }

        private static func latToMercY(_ latDeg: Double) -> Double {
            let rad = max(-85.0, min(85.0, latDeg)) * .pi / 180.0
            return (1.0 - log(tan(rad) + 1.0 / cos(rad)) / .pi) * 0.5
        }

        private static func mercYToLat(_ my: Double) -> Double {
            let n = .pi * (1.0 - 2.0 * my)
            return atan(sinh(n)) * 180.0 / .pi
        }

        private func previewVisibleInsets(for mapView: MLNMapView, includeStepRehearsalPadding: Bool = false) -> (left: Double, right: Double, top: Double, bottom: Double) {
            let w = Double(mapView.bounds.width)
            let h = Double(mapView.bounds.height)
            let isLandscape = w > h * 1.12
            if isLandscape {
                let safeL = Double(mapView.safeAreaInsets.left)
                let safeR = Double(mapView.safeAreaInsets.right)
                let usableW = max(320.0, w - safeL - safeR - 24.0)
                let sidebarW = Double(SHLayout.landscapePreviewSidebarWidth(usableWidth: CGFloat(usableW)))
                let leftInset = min(w * 0.55, safeL + sidebarW + 24.0)
                let rightInset = safeR + 28.0
                let topInset = Double(mapView.safeAreaInsets.top) + (includeStepRehearsalPadding ? 56.0 : 22.0)
                let bottomInset = Double(mapView.safeAreaInsets.bottom) + 22.0
                return (leftInset, rightInset, topInset, bottomInset)
            } else {
                let topInset = Double(mapView.safeAreaInsets.top) + (parent.isLiveStopEditorMode ? 315.0 : (includeStepRehearsalPadding ? 196.0 : 148.0))
                let rawBottom: Double
                if parent.isLiveStopEditorMode {
                    rawBottom = Double(mapView.safeAreaInsets.bottom) + 52.0
                } else if parent.previewBottomOcclusionHeight > 40.0 {
                    rawBottom = Double(mapView.safeAreaInsets.bottom) + Double(parent.previewBottomOcclusionHeight) + 14.0
                } else {
                    rawBottom = Double(mapView.safeAreaInsets.bottom) + 320.0
                }
                let maxAllowedBottom = max(60.0, h - topInset - 120.0)
                let bottomInset = min(rawBottom, maxAllowedBottom)
                return (36.0, 36.0, topInset, bottomInset)
            }
        }

        /// Dedicated focused-step camera transition supporting BOTH `.routePreview` AND `.activeNavigation && !isFollowingUser`.
        /// Driven strictly by `focusedStepTrigger` so re-tapping the same step after panning always jumps smoothly back.
        ///
        /// Gate 1 Dual-Offset Protection:
        /// - In `.routePreview` (`adaptiveContentInset == .zero`): applies exact Web Mercator pixel offset using
        ///   `topInset` + measured `previewBottomOcclusionHeight` (or landscape `leftInset`) so the turn node and badge
        ///   land dead-center in the visible open map window.
        /// - In `.activeNavigation` (`adaptiveContentInset` already active on `mapView`): NEVER adds a second manual
        ///   Mercator offset — aims straight at `focus` so MapLibre's native `contentInset` centers it cleanly!
        func updateFocusedStepCameraIfNeeded(on mapView: MLNMapView) {
            guard mapView.bounds.width > 50, mapView.bounds.height > 100 else { return }

            let canFocus = parent.isRoutePreviewMode || (parent.isActiveNavigation && !parent.isFollowingUser)
            guard canFocus else {
                lastAppliedFocusedStepTrigger = parent.focusedStepTrigger
                return
            }

            let targetCoord: CLLocationCoordinate2D? = {
                if let fid = parent.focusedStepID,
                   let matched = parent.activeRouteSteps.first(where: { $0.id == fid }),
                   CLLocationCoordinate2DIsValid(matched.coordinate) {
                    return matched.coordinate
                }
                if let fallback = parent.previewFocusCoordinate, CLLocationCoordinate2DIsValid(fallback) {
                    return fallback
                }
                return nil
            }()

            guard let focus = targetCoord else {
                lastAppliedFocusedStepTrigger = parent.focusedStepTrigger
                return
            }

            guard lastAppliedFocusedStepTrigger != parent.focusedStepTrigger else { return }
            lastAppliedFocusedStepTrigger = parent.focusedStepTrigger

            // Cancel any pending auto-recenter timer so user can calmly inspect the selected turn!
            recenterTask?.cancel()
            recenterAnimationUntil = CACurrentMediaTime() + 0.55

            let targetZoom: Double = 16.4
            let cameraCenter: CLLocationCoordinate2D
            if parent.isRoutePreviewMode {
                let insets = previewVisibleInsets(for: mapView, includeStepRehearsalPadding: true)
                let worldPx = 512.0 * pow(2.0, targetZoom)
                let focusMx = (focus.longitude + 180.0) / 360.0
                let focusMy = Self.latToMercY(focus.latitude)
                let horizontalShiftPx = (insets.right - insets.left) * 0.5
                let verticalShiftPx = (insets.bottom - insets.top) * 0.5
                let centerMx = focusMx + horizontalShiftPx / worldPx
                let centerMy = max(0.01, min(0.99, focusMy + verticalShiftPx / worldPx))
                cameraCenter = CLLocationCoordinate2D(
                    latitude: Self.mercYToLat(centerMy),
                    longitude: centerMx * 360.0 - 180.0
                )
            } else {
                // Active navigation: `mapView.contentInset` ALREADY carries adaptiveContentInset — zero extra offset!
                cameraCenter = focus
            }

            let targetAltitude = MLNAltitudeForZoomLevel(targetZoom, 0.0, cameraCenter.latitude, mapView.bounds.size)
            let cam = MLNMapCamera(
                lookingAtCenter: cameraCenter,
                altitude: targetAltitude,
                pitch: 0.0,
                heading: 0.0
            )
            mapView.setCamera(cam, withDuration: 0.45, animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
        }

        func resetParkingExploreCameraState() {
            if lastAppliedParkingExploreFitTrigger != -1 {
                lastAppliedParkingExploreFitTrigger = -1
                lastAppliedParkingExploreFocusedLotID = nil
                lastAppliedParkingExploreBoundsSize = .zero
                lastAppliedParkingExplorePortraitOcc = -1
                lastAppliedParkingExploreLandscapeOcc = -1
            }
        }

        /// v3.5.15: Flat North-Up exact Web Mercator camera framing for Map-Visible Parking & Landmark Explore.
        /// Keeps the searched landmark/destination anchor + nearby parking `P` pins + walking-distance connector
        /// centered cleanly inside the unoccluded map viewport across iPhone, iPhone Duo, Landscape & iPad!
        func updateParkingExploreCameraIfNeeded(on mapView: MLNMapView) {
            guard let explore = parent.parkingExploreState, explore.isActive else {
                resetParkingExploreCameraState()
                return
            }
            guard mapView.bounds.width > 50, mapView.bounds.height > 100 else { return }

            let boundsChanged = Swift.abs(mapView.bounds.width - lastAppliedParkingExploreBoundsSize.width) > 36.0 ||
                Swift.abs(mapView.bounds.height - lastAppliedParkingExploreBoundsSize.height) > 36.0
            let occlusionChanged = Swift.abs(explore.bottomPortraitOcclusion - lastAppliedParkingExplorePortraitOcc) > 32.0 ||
                Swift.abs(explore.leftLandscapeOcclusion - lastAppliedParkingExploreLandscapeOcc) > 32.0
            let triggerChanged = lastAppliedParkingExploreFitTrigger != explore.cameraFitTrigger
            let focusChanged = lastAppliedParkingExploreFocusedLotID != explore.focusedLotID

            guard triggerChanged || focusChanged || boundsChanged || occlusionChanged else { return }
            lastAppliedParkingExploreFitTrigger = explore.cameraFitTrigger
            lastAppliedParkingExploreFocusedLotID = explore.focusedLotID
            lastAppliedParkingExploreBoundsSize = mapView.bounds.size
            lastAppliedParkingExplorePortraitOcc = explore.bottomPortraitOcclusion
            lastAppliedParkingExploreLandscapeOcc = explore.leftLandscapeOcclusion

            var pts: [CLLocationCoordinate2D] = []
            if CLLocationCoordinate2DIsValid(explore.anchorCoordinate) {
                pts.append(explore.anchorCoordinate)
            }
            if let focusedID = explore.focusedLotID,
               let focusedLot = explore.lots.first(where: { $0.id == focusedID }),
               CLLocationCoordinate2DIsValid(focusedLot.coordinate) {
                if explore.cameraFitMode == .focusAnchorAndSelectedLot {
                    pts.append(focusedLot.coordinate)
                } else {
                    pts.append(focusedLot.coordinate)
                    for lot in explore.lots.prefix(8) where lot.id != focusedID && CLLocationCoordinate2DIsValid(lot.coordinate) {
                        pts.append(lot.coordinate)
                    }
                }
            } else {
                for lot in explore.lots.prefix(8) where CLLocationCoordinate2DIsValid(lot.coordinate) {
                    pts.append(lot.coordinate)
                }
            }
            guard !pts.isEmpty else { return }

            let w = Double(mapView.bounds.width)
            let h = Double(mapView.bounds.height)
            let isLandscape = w > h * 1.12 || (w >= 680.0 && w >= h * 0.92)
            let leftInset: Double
            let rightInset: Double
            let topInset: Double
            let bottomInset: Double
            if isLandscape {
                let panelOcc = explore.leftLandscapeOcclusion > 40.0
                    ? Double(explore.leftLandscapeOcclusion)
                    : Double(SHLayout.landscapeDrawerWidth(viewportWidth: CGFloat(w)) + 24.0)
                leftInset = min(w * 0.56, Double(mapView.safeAreaInsets.left) + panelOcc + 16.0)
                rightInset = Double(mapView.safeAreaInsets.right) + 28.0
                topInset = Double(mapView.safeAreaInsets.top) + 32.0
                bottomInset = Double(mapView.safeAreaInsets.bottom) + 28.0
            } else {
                let rawBottom = Double(mapView.safeAreaInsets.bottom) + Double(explore.bottomPortraitOcclusion > 20.0 ? explore.bottomPortraitOcclusion : CGFloat(h * 0.50)) + 20.0
                topInset = Double(mapView.safeAreaInsets.top) + 28.0
                bottomInset = min(max(60.0, h - topInset - 140.0), rawBottom)
                leftInset = 32.0
                rightInset = 32.0
            }

            let availW = max(120.0, w - leftInset - rightInset)
            let availH = max(120.0, h - topInset - bottomInset)

            let targetZoom: Double
            let midMx: Double
            let midMy: Double
            if pts.count == 1 {
                targetZoom = 15.6
                midMx = (pts[0].longitude + 180.0) / 360.0
                midMy = Self.latToMercY(pts[0].latitude)
            } else {
                var minLat = Double.greatestFiniteMagnitude
                var maxLat = -Double.greatestFiniteMagnitude
                var minLon = Double.greatestFiniteMagnitude
                var maxLon = -Double.greatestFiniteMagnitude
                for c in pts {
                    minLat = min(minLat, c.latitude)
                    maxLat = max(maxLat, c.latitude)
                    minLon = min(minLon, c.longitude)
                    maxLon = max(maxLon, c.longitude)
                }
                let padFactor = (explore.cameraFitMode == .focusAnchorAndSelectedLot) ? 0.30 : 0.20
                let latSpanRaw = max(0.0022, maxLat - minLat)
                let lonSpanRaw = max(0.0022, maxLon - minLon)
                let minLatPad = max(-85.0, minLat - latSpanRaw * padFactor)
                let maxLatPad = min(85.0, maxLat + latSpanRaw * padFactor)
                let minLonPad = minLon - lonSpanRaw * padFactor
                let maxLonPad = maxLon + lonSpanRaw * padFactor

                let mxMin = (minLonPad + 180.0) / 360.0
                let mxMax = (maxLonPad + 180.0) / 360.0
                let myMin = Self.latToMercY(maxLatPad)
                let myMax = Self.latToMercY(minLatPad)

                let spanX = max(1e-6, mxMax - mxMin)
                let spanY = max(1e-6, myMax - myMin)
                let zoomX = log2(availW / (512.0 * spanX))
                let zoomY = log2(availH / (512.0 * spanY))
                let maxZ: Double = (explore.cameraFitMode == .focusAnchorAndSelectedLot) ? 16.6 : 16.0
                targetZoom = max(11.5, min(maxZ, min(zoomX, zoomY)))
                midMx = (mxMin + mxMax) * 0.5
                midMy = (myMin + myMax) * 0.5
            }

            let worldPx = 512.0 * pow(2.0, targetZoom)
            let horizontalShiftPx = (rightInset - leftInset) * 0.5
            let verticalShiftPx = (bottomInset - topInset) * 0.5
            let centerMx = midMx + horizontalShiftPx / worldPx
            let centerMy = max(0.01, min(0.99, midMy + verticalShiftPx / worldPx))
            let centerCoord = CLLocationCoordinate2D(
                latitude: Self.mercYToLat(centerMy),
                longitude: centerMx * 360.0 - 180.0
            )

            recenterTask?.cancel()
            recenterAnimationUntil = CACurrentMediaTime() + 0.50
            let targetAltitude = MLNAltitudeForZoomLevel(targetZoom, 0.0, centerCoord.latitude, mapView.bounds.size)
            let cam = MLNMapCamera(
                lookingAtCenter: centerCoord,
                altitude: targetAltitude,
                pitch: 0.0,
                heading: 0.0
            )
            mapView.setCamera(cam, withDuration: 0.42, animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
        }

        /// Bug #96 (v1.0.31): Exact pitch=0 North-Up Web Mercator camera fitting for Route Preview!
        /// MapLibre's `setVisibleCoordinateBounds` preserves active 3D tilt (46°) & rotated heading, which zoomed
        /// way too close and shifted routes off-center. Computing exact flat Mercator zoom + offset center guarantees
        /// the entire route + alternatives sit pixel-perfect centered in the open window between top & bottom cards!
        func updatePreviewCameraIfNeeded(on mapView: MLNMapView) {
            guard parent.isRoutePreviewMode else {
                lastAppliedPreviewFitTrigger = -1
                return
            }
            guard mapView.bounds.width > 50, mapView.bounds.height > 100 else {
                return
            }
            // When a specific maneuver step is focused, let `updateFocusedStepCameraIfNeeded` own camera framing.
            if parent.focusedStepID != nil || parent.previewFocusCoordinate != nil {
                return
            }

            let boundsChangedSignificantly = Swift.abs(mapView.bounds.width - lastAppliedPreviewBoundsSize.width) > 40.0 ||
                Swift.abs(mapView.bounds.height - lastAppliedPreviewBoundsSize.height) > 40.0
            if lastAppliedPreviewFitTrigger != parent.previewFitBoundsTrigger || boundsChangedSignificantly {
                var allPts = parent.activeRouteCoordinates
                for alt in parent.alternativeRoutePolylines {
                    allPts.append(contentsOf: alt.coordinates)
                }
                if allPts.isEmpty {
                    if CLLocationCoordinate2DIsValid(parent.userCoordinate) {
                        allPts.append(parent.userCoordinate)
                    }
                    if let d = parent.destinationCoordinate, CLLocationCoordinate2DIsValid(d) {
                        allPts.append(d)
                    }
                }
                guard allPts.count >= 2 else { return }
                lastAppliedPreviewFitTrigger = parent.previewFitBoundsTrigger
                lastAppliedPreviewBoundsSize = mapView.bounds.size

                var minLat = Double.greatestFiniteMagnitude
                var maxLat = -Double.greatestFiniteMagnitude
                var minLon = Double.greatestFiniteMagnitude
                var maxLon = -Double.greatestFiniteMagnitude
                for c in allPts where CLLocationCoordinate2DIsValid(c) {
                    minLat = min(minLat, c.latitude)
                    maxLat = max(maxLat, c.latitude)
                    minLon = min(minLon, c.longitude)
                    maxLon = max(maxLon, c.longitude)
                }
                guard minLat <= maxLat, minLon <= maxLon else { return }

                // Add generous 14% geographic margin (and minimum span for very short routes)
                let latSpanRaw = max(0.0028, maxLat - minLat)
                let lonSpanRaw = max(0.0028, maxLon - minLon)
                let minLatPad = max(-85.0, minLat - latSpanRaw * 0.14)
                let maxLatPad = min(85.0, maxLat + latSpanRaw * 0.14)
                let minLonPad = minLon - lonSpanRaw * 0.14
                let maxLonPad = maxLon + lonSpanRaw * 0.14

                let mxMin = (minLonPad + 180.0) / 360.0
                let mxMax = (maxLonPad + 180.0) / 360.0
                let myMin = Self.latToMercY(maxLatPad) // North -> smaller Mercator Y
                let myMax = Self.latToMercY(minLatPad) // South -> larger Mercator Y

                let w = Double(mapView.bounds.width)
                let h = Double(mapView.bounds.height)
                let insets = previewVisibleInsets(for: mapView, includeStepRehearsalPadding: false)

                let availW = max(120.0, w - insets.left - insets.right)
                let availH = max(140.0, h - insets.top - insets.bottom)

                let spanX = max(1e-6, mxMax - mxMin)
                let spanY = max(1e-6, myMax - myMin)
                let zoomX = log2(availW / (512.0 * spanX))
                let zoomY = log2(availH / (512.0 * spanY))
                let targetZoom = max(5.6, min(16.2, min(zoomX, zoomY)))

                // Offset camera center so the route sits dead-center in the visible open map window
                // (vertically between top & bottom cards in portrait; horizontally right of the sidebar in landscape!).
                let worldPx = 512.0 * pow(2.0, targetZoom)
                let midMx = (mxMin + mxMax) * 0.5
                let midMy = (myMin + myMax) * 0.5
                let horizontalShiftPx = (insets.right - insets.left) * 0.5
                let verticalShiftPx = (insets.bottom - insets.top) * 0.5
                let centerMx = midMx + horizontalShiftPx / worldPx
                let centerMy = max(0.01, min(0.99, midMy + verticalShiftPx / worldPx))
                let centerCoord = CLLocationCoordinate2D(
                    latitude: Self.mercYToLat(centerMy),
                    longitude: centerMx * 360.0 - 180.0
                )

                // Cancel any leftover following camera animation, then glide smoothly to flat North-Up full-route framing!
                recenterAnimationUntil = CACurrentMediaTime() + 0.55
                let targetAltitude = MLNAltitudeForZoomLevel(targetZoom, 0.0, centerCoord.latitude, mapView.bounds.size)
                let cam = MLNMapCamera(
                    lookingAtCenter: centerCoord,
                    altitude: targetAltitude,
                    pitch: 0.0,
                    heading: 0.0
                )
                mapView.setCamera(cam, withDuration: 0.45, animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
            }
        }

        // DEF-12b + Bug #7 Fix: Observe Thermal state AND App background/foreground lifecycle cleanly off ObjC blocks!
        func observeSystemLifecycle(for mapView: MLNMapView) {
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
            observers.removeAll()

            let nc = NotificationCenter.default
            observers.append(nc.addObserver(
                forName: ProcessInfo.thermalStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self, weak mapView] _ in
                Task { @MainActor [weak self, weak mapView] in
                    guard let self, let mapView, !self.isPausedForBackground else { return }
                    self.applyThermalAwareFrameRate(to: mapView)
                }
            })

            observers.append(nc.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self, weak mapView] _ in
                Task { @MainActor [weak self, weak mapView] in
                    guard let self, let mapView else { return }
                    self.isPausedForBackground = true
                    self.isUserTouchingMap = false
                    self.isMapGestureDecelerating = false
                    self.touchBoostReleaseTask?.cancel()
                    self.displayLink?.isPaused = true
                    mapView.layer.removeAllAnimations()
                    mapView.preferredFramesPerSecond = .lowPower
                }
            })

            observers.append(nc.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self, weak mapView] _ in
                Task { @MainActor [weak self, weak mapView] in
                    guard let self, let mapView else { return }
                    self.isPausedForBackground = true
                    self.displayLink?.isPaused = true
                    mapView.layer.removeAllAnimations()
                }
            })

            observers.append(nc.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self, weak mapView] _ in
                Task { @MainActor [weak self, weak mapView] in
                    guard let self, let mapView else { return }
                    self.isPausedForBackground = false
                    self.applyThermalAwareFrameRate(to: mapView)
                    if let dl = self.displayLink {
                        self.applyThermalFrameRateRange(to: dl)
                    }
                    self.syncOverlaysIfNeeded(on: mapView, force: false)
                }
            })
        }

        func applyThermalAwareFrameRate(to mapView: MLNMapView) {
            if let dl = displayLink {
                applyThermalFrameRateRange(to: dl)
            }
            let perf = parent.performanceSettings
            let thermal = ProcessInfo.processInfo.thermalState
            // Req #60 (v1.0.27): Independent 3D building visibility toggle (still sheds on severe heat if thermal protection is enabled)
            let thermalBlocks3D = perf.enableThermalFrameRateThrottle && thermal == .critical
            let show3DBuildings = perf.enable3DBuildings && !thermalBlocks3D
            for bldID in ["buildings-3d", "buildings-3d-elevated"] {
                if let bldLayer = mapView.style?.layer(withIdentifier: bldID), bldLayer.isVisible != show3DBuildings {
                    bldLayer.isVisible = show3DBuildings
                }
            }
            let target = effectiveTargetFps()
            if target >= 120 {
                mapView.preferredFramesPerSecond = .maximum
            } else if target >= 60 {
                mapView.preferredFramesPerSecond = .default
            } else {
                mapView.preferredFramesPerSecond = .lowPower
            }
        }

        func writeTemporaryStyleFile(isDark: Bool, accentHex: String, highContrast: Bool, showTrafficOverlay: Bool, mapVersionTag: String) -> URL {
            lastDark = isDark
            lastGlowHex = accentHex
            lastHC = highContrast
            lastMapVersionTag = mapVersionTag
            let data = MapStyleGenerator.makeStyleJSONData(
                isDark: isDark,
                accentHex: accentHex,
                highContrast: highContrast,
                showTrafficOverlay: showTrafficOverlay,
                mapVersionTag: mapVersionTag
            )
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("shiori_active_style.json")
            try? data.write(to: url, options: .atomic)
            return url
        }

        func syncTrafficLayerVisibility(on mapView: MLNMapView, visible: Bool) {
            guard let layer = mapView.style?.layer(withIdentifier: "traffic-condition-overlay") else { return }
            if layer.isVisible != visible {
                layer.isVisible = visible
            }
        }

        /// v1.0.30 (Req #70): Highlight the currently traversed Section Speed corridor in brighter vivid purple
        /// while keeping all other section speed corridors in subdued deep purple!
        func syncActiveSectionZoneHighlight(on mapView: MLNMapView, activeStartCamID: Int32?, force: Bool = false) {
            guard let style = mapView.style else { return }
            guard force || !hasSyncedActiveSectionStyle || lastActiveSectionStartCameraID != activeStartCamID else {
                return
            }
            hasSyncedActiveSectionStyle = true
            lastActiveSectionStartCameraID = activeStartCamID

            let isDark = parent.isDarkMap
            let baseCore = UIColor(Color(hex: isDark ? "#A78BFA" : "#8B5CF6"))
            let baseCasing = UIColor(Color(hex: isDark ? "#5B21B6" : "#6D28D9"))
            let activeCore = UIColor(Color(hex: isDark ? "#DDD6FE" : "#C4B5FD"))
            let activeCasing = UIColor(Color(hex: isDark ? "#7C3AED" : "#7C3AED"))

            if let coreLayer = style.layer(withIdentifier: "section-zones-road-color") as? MLNLineStyleLayer {
                if let activeID = activeStartCamID, activeID > 0 {
                    let pred = NSPredicate(format: "start_camera_id == %@", NSNumber(value: activeID))
                    coreLayer.lineColor = NSExpression(
                        forConditional: pred,
                        trueExpression: NSExpression(forConstantValue: activeCore),
                        falseExpression: NSExpression(forConstantValue: baseCore)
                    )
                } else {
                    coreLayer.lineColor = NSExpression(forConstantValue: baseCore)
                }
            }
            if let casingLayer = style.layer(withIdentifier: "section-zones-road-casing") as? MLNLineStyleLayer {
                if let activeID = activeStartCamID, activeID > 0 {
                    let pred = NSPredicate(format: "start_camera_id == %@", NSNumber(value: activeID))
                    casingLayer.lineColor = NSExpression(
                        forConditional: pred,
                        trueExpression: NSExpression(forConstantValue: activeCasing),
                        falseExpression: NSExpression(forConstantValue: baseCasing)
                    )
                } else {
                    casingLayer.lineColor = NSExpression(forConstantValue: baseCasing)
                }
            }
        }

        func syncTunnelBuildingOpacity(on mapView: MLNMapView, inTunnel: Bool, force: Bool = false) {
            guard let style = mapView.style,
                  let bldLayer = style.layer(withIdentifier: "buildings-3d") as? MLNFillExtrusionStyleLayer else {
                return
            }
            let elevLayer = style.layer(withIdentifier: "buildings-3d-elevated") as? MLNFillExtrusionStyleLayer
            if defaultBuildingOpacityExpression == nil {
                defaultBuildingOpacityExpression = bldLayer.fillExtrusionOpacity
            }
            if defaultElevatedBuildingOpacityExpression == nil, let elevLayer {
                defaultElevatedBuildingOpacityExpression = elevLayer.fillExtrusionOpacity
            }
            guard force || lastTunnelBuildingFadeActive != inTunnel else { return }
            lastTunnelBuildingFadeActive = inTunnel
            let fadeTransition = MLNTransition(duration: 0.45, delay: 0)
            bldLayer.fillExtrusionOpacityTransition = fadeTransition
            elevLayer?.fillExtrusionOpacityTransition = fadeTransition
            if inTunnel {
                let ghostOpacity: Double = parent.isDarkMap ? 0.16 : 0.14
                let ghostExpr = NSExpression(forConstantValue: NSNumber(value: ghostOpacity))
                bldLayer.fillExtrusionOpacity = ghostExpr
                elevLayer?.fillExtrusionOpacity = ghostExpr
            } else {
                if let defaultExpr = defaultBuildingOpacityExpression {
                    bldLayer.fillExtrusionOpacity = defaultExpr
                } else {
                    let normalOpacity: Double = parent.isDarkMap ? 0.80 : 0.68
                    bldLayer.fillExtrusionOpacity = NSExpression(forConstantValue: NSNumber(value: normalOpacity))
                }
                if let elevLayer {
                    if let defaultElevExpr = defaultElevatedBuildingOpacityExpression {
                        elevLayer.fillExtrusionOpacity = defaultElevExpr
                    } else {
                        let elevOpacity: Double = parent.isDarkMap ? 0.56 : 0.50
                        elevLayer.fillExtrusionOpacity = NSExpression(forConstantValue: NSNumber(value: elevOpacity))
                    }
                }
            }
        }

        nonisolated func mapView(_ mapView: MLNMapView, didFinishLoading _: MLNStyle) {
            MainActor.assumeIsolated {
                if let loadedStyle = mapView.style {
                    registerBuiltinMapIcons(on: loadedStyle)
                }
                defaultBuildingOpacityExpression = nil
                defaultElevatedBuildingOpacityExpression = nil
                lastTunnelBuildingFadeActive = nil
                invalidateOverlayCache()
                applyThermalAwareFrameRate(to: mapView)
                syncActiveSectionZoneHighlight(on: mapView, activeStartCamID: parent.activeSectionStartCameraID, force: true)
                syncTunnelBuildingOpacity(on: mapView, inTunnel: parent.isInTunnel, force: true)
                syncOverlaysIfNeeded(on: mapView, force: true)
                extractJunctionBuildingsIfNeeded(on: mapView)
                if parent.parkingExploreState?.isActive == true {
                    updateParkingExploreCameraIfNeeded(on: mapView)
                } else if parent.isRoutePreviewMode {
                    updatePreviewCameraIfNeeded(on: mapView)
                    updateFocusedStepCameraIfNeeded(on: mapView)
                } else if parent.isActiveNavigation && !parent.isFollowingUser && parent.focusedStepID != nil {
                    updateFocusedStepCameraIfNeeded(on: mapView)
                } else if parent.isFollowingUser && !isPausedForBackground &&
                   CLLocationCoordinate2DIsValid(parent.userCoordinate) &&
                   CACurrentMediaTime() >= recenterAnimationUntil {
                    let coord = hasInitialPosition ? displayedCoordinate : parent.userCoordinate
                    let hdg = hasInitialPosition ? displayedHeading : parent.userHeading
                    applyFollowingCamera(
                        on: mapView,
                        coordinate: coord,
                        heading: hdg,
                        acrossDistance: smoothedAcrossDistance,
                        pitch: smoothedPitch,
                        isNorthUp: parent.isNorthUp,
                        duration: 0.0
                    )
                }
            }
        }

        /// Bug #11 Fix: Registers crisp Retina vector-drawn icons directly on `MLNStyle` (100% offline, zero external assets)
        /// for `traffic signal layer` signals and `alerts.sqlite` fixed/section/red-light enforcement cameras!
        private func registerBuiltinMapIcons(on style: MLNStyle) {
            style.setImage(Self.makeTrafficLightIcon(), forName: "shiori-icon-traffic-light")
            style.setImage(Self.makeOneWayArrowIcon(isDark: true), forName: "shiori-icon-oneway-dark")
            style.setImage(Self.makeOneWayArrowIcon(isDark: false), forName: "shiori-icon-oneway-light")
            style.setImage(Self.makeCameraBadgeIcon(ringColor: .systemRed, glyph: "camera.metering.spot"), forName: "shiori-icon-camera-fixed")
            style.setImage(Self.makeCameraBadgeIcon(ringColor: .systemPurple, glyph: "gauge.with.dots.needle.67percent"), forName: "shiori-icon-camera-section")
            style.setImage(Self.makeCameraBadgeIcon(ringColor: .systemOrange, glyph: "exclamationmark.triangle.fill"), forName: "shiori-icon-camera-redlight")
            style.setImage(Self.makeDestinationPinIcon(), forName: "shiori-icon-destination")
            style.setImage(Self.makeParkingBadgeIcon(fillColor: .systemBlue, caution: false), forName: "shiori-icon-parking-car")
            style.setImage(Self.makeParkingBadgeIcon(fillColor: .systemGreen, caution: false), forName: "shiori-icon-parking-bigbike")
            style.setImage(Self.makeParkingBadgeIcon(fillColor: .systemPurple, caution: false), forName: "shiori-icon-parking-scooter")
            style.setImage(Self.makeParkingBadgeIcon(fillColor: .systemOrange, caution: true), forName: "shiori-icon-parking-caution")
            style.setImage(Self.makeSelectedParkingBadgeIcon(), forName: "shiori-icon-parking-selected")
            style.setImage(Self.makeSearchAnchorPinIcon(), forName: "shiori-icon-search-anchor")
            for idx in 1...9 {
                style.setImage(Self.makeWaypointPinIcon(number: idx), forName: "shiori-icon-waypoint-\(idx)")
            }
            registerManeuverBadgeIcons(on: style, isDark: parent.isDarkMap)
            applyUserPuckIcon(on: style)
        }

        private static func maneuverBadgeImageName(for maneuver: SHManeuverKind, isDark: Bool, isFocused: Bool) -> String {
            "shiori-step-badge-\(maneuver.rawValue)-\(isDark ? "d" : "l")-\(isFocused ? "f" : "n")"
        }

        private func registerManeuverBadgeIcons(on style: MLNStyle, isDark: Bool) {
            for kind in Self.allManeuverKinds {
                for focused in [false, true] {
                    let key = ManeuverBadgeCacheKey(maneuver: kind, isDark: isDark, isFocused: focused)
                    let image: UIImage
                    if let cached = Self.maneuverBadgeCache[key] {
                        image = cached
                    } else {
                        let rendered = Self.makeManeuverBadgeIcon(maneuver: kind, isDark: isDark, isFocused: focused)
                        Self.maneuverBadgeCache[key] = rendered
                        image = rendered
                    }
                    style.setImage(image, forName: Self.maneuverBadgeImageName(for: kind, isDark: isDark, isFocused: focused))
                }
            }
        }

        private static func makeManeuverBadgeIcon(maneuver: SHManeuverKind, isDark: Bool, isFocused: Bool) -> UIImage {
            let side: CGFloat = isFocused ? 40.0 : 28.0
            let size = CGSize(width: side, height: side)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let cx = side * 0.5
                let cy = side * 0.5

                if isFocused {
                    let haloRect = CGRect(x: 1.5, y: 1.5, width: side - 3.0, height: side - 3.0)
                    UIColor.systemBlue.withAlphaComponent(0.26).setFill()
                    UIBezierPath(ovalIn: haloRect).fill()
                }

                let inset: CGFloat = isFocused ? 4.5 : 2.5
                let circleRect = CGRect(x: inset, y: inset, width: side - inset * 2.0, height: side - inset * 2.0)
                let shadowRect = circleRect.offsetBy(dx: 0, dy: 1.2)
                UIColor.black.withAlphaComponent(isDark ? 0.36 : 0.18).setFill()
                UIBezierPath(ovalIn: shadowRect).fill()

                let circlePath = UIBezierPath(ovalIn: circleRect)
                let fillColor: UIColor
                let strokeColor: UIColor
                let glyphColor: UIColor

                if isFocused {
                    fillColor = UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1.0) // Vivid Apple Blue #2563EB
                    strokeColor = .white
                    glyphColor = .white
                } else if maneuver == .arrive {
                    fillColor = isDark ? UIColor(red: 0.08, green: 0.36, blue: 0.22, alpha: 0.96) : UIColor(red: 0.92, green: 0.99, blue: 0.95, alpha: 0.98)
                    strokeColor = UIColor.systemGreen
                    glyphColor = isDark ? .white : UIColor(red: 0.08, green: 0.45, blue: 0.24, alpha: 1.0)
                } else if maneuver == .twoStageLeftTurn {
                    fillColor = isDark ? UIColor(red: 0.38, green: 0.21, blue: 0.05, alpha: 0.96) : UIColor(red: 1.0, green: 0.96, blue: 0.90, alpha: 0.98)
                    strokeColor = UIColor.systemOrange
                    glyphColor = isDark ? UIColor.systemOrange : UIColor(red: 0.76, green: 0.32, blue: 0.02, alpha: 1.0)
                } else if isDark {
                    fillColor = UIColor(red: 0.10, green: 0.15, blue: 0.24, alpha: 0.96)
                    strokeColor = UIColor(red: 0.38, green: 0.68, blue: 0.98, alpha: 0.92)
                    glyphColor = .white
                } else {
                    fillColor = UIColor.white.withAlphaComponent(0.97)
                    strokeColor = UIColor(red: 0.15, green: 0.39, blue: 0.92, alpha: 0.88)
                    glyphColor = UIColor(red: 0.07, green: 0.12, blue: 0.22, alpha: 1.0)
                }

                fillColor.setFill()
                circlePath.fill()
                strokeColor.setStroke()
                circlePath.lineWidth = isFocused ? 2.6 : 1.8
                circlePath.stroke()

                let glyphName = (maneuver == .arrive) ? "flag.checkered" : maneuver.sfSymbolName
                let cfg = UIImage.SymbolConfiguration(pointSize: isFocused ? 15.5 : 11.5, weight: .bold)
                if let sym = UIImage(systemName: glyphName, withConfiguration: cfg)?
                    .withTintColor(glyphColor, renderingMode: .alwaysOriginal) {
                    let s = sym.size
                    sym.draw(in: CGRect(x: cx - s.width * 0.5, y: cy - s.height * 0.5, width: s.width, height: s.height))
                }
            }
        }

        private func applyUserPuckIcon(on style: MLNStyle) {
            lastCustomPuckFileName = parent.customPuckFileName
            lastCustomPuckVersion = parent.customPuckVersion
            if let customImg = SHVehicleModelStore.loadPuckImage(fileName: parent.customPuckFileName) {
                style.setImage(customImg, forName: "shiori-icon-user-puck")
                if let arrowLayer = style.layer(withIdentifier: "shiori-ov-user-puck-arrow") as? MLNSymbolStyleLayer {
                    arrowLayer.iconScale = NSExpression(forConstantValue: 1.0)
                }
            } else {
                style.setImage(
                    Self.makeDirectionalPuckIcon(accentColor: UIColor(Color(hex: parent.routeGlowHex))),
                    forName: "shiori-icon-user-puck"
                )
                if let arrowLayer = style.layer(withIdentifier: "shiori-ov-user-puck-arrow") as? MLNSymbolStyleLayer {
                    arrowLayer.iconScale = NSExpression(forConstantValue: 0.92)
                }
            }
        }

        func syncCustomPuckIfNeeded(on mapView: MLNMapView) {
            guard lastCustomPuckFileName != parent.customPuckFileName ||
                  lastCustomPuckVersion != parent.customPuckVersion,
                  let style = mapView.style else { return }
            applyUserPuckIcon(on: style)
        }

        /// Subtle thin directional arrow pointing right (+X) for MapLibre `symbol-placement: "line"` one-way streets.
        private static func makeOneWayArrowIcon(isDark: Bool) -> UIImage {
            let size = CGSize(width: 22, height: 14)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 3.0, y: 7.0))
                path.addLine(to: CGPoint(x: 18.0, y: 7.0))
                path.move(to: CGPoint(x: 13.0, y: 3.0))
                path.addLine(to: CGPoint(x: 18.0, y: 7.0))
                path.addLine(to: CGPoint(x: 13.0, y: 11.0))

                let strokeColor = isDark
                    ? UIColor(red: 0.78, green: 0.85, blue: 0.96, alpha: 1.0)
                    : UIColor(red: 0.28, green: 0.36, blue: 0.48, alpha: 1.0)
                strokeColor.setStroke()
                path.lineWidth = 1.65
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.stroke()
            }
        }

        /// New Req #14: Crisp Retina directional navigation delta/chevron icon rotated by travel heading (`0 deg = North`).
        private static func makeDirectionalPuckIcon(accentColor: UIColor) -> UIImage {
            let size = CGSize(width: 52, height: 52)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let cx: CGFloat = size.width * 0.5
                let cy: CGFloat = size.height * 0.5

                // Subtle white outer base disc for clear legibility against dark/light roads
                let shadowDisc = UIBezierPath(ovalIn: CGRect(x: cx - 18, y: cy - 17, width: 36, height: 36))
                UIColor.black.withAlphaComponent(0.24).setFill()
                shadowDisc.fill()

                // Sculpted directional chevron / navigation arrowhead pointing straight Up (0 deg)
                let arrow = UIBezierPath()
                arrow.move(to: CGPoint(x: cx, y: 6.0))                 // Sharp forward nose tip
                arrow.addLine(to: CGPoint(x: cx + 15.5, y: 40.5))     // Right wing tip
                arrow.addLine(to: CGPoint(x: cx, y: 32.5))            // Rear center notch
                arrow.addLine(to: CGPoint(x: cx - 15.5, y: 40.5))     // Left wing tip
                arrow.close()

                accentColor.setFill()
                arrow.fill()
                UIColor.white.setStroke()
                arrow.lineWidth = 3.2
                arrow.lineJoinStyle = .round
                arrow.stroke()

                // Inner bright highlight ridge along forward heading axis
                let ridge = UIBezierPath()
                ridge.move(to: CGPoint(x: cx, y: 12.5))
                ridge.addLine(to: CGPoint(x: cx, y: 29.0))
                UIColor.white.withAlphaComponent(0.65).setStroke()
                ridge.lineWidth = 2.0
                ridge.lineCapStyle = .round
                ridge.stroke()
            }
        }

        /// Wave 2 Parking Layer: Crisp Retina rounded-square `P` badge (Blue=Car, Green=BigBike, Purple=Scooter, Orange=Mechanical Caution).
        private static func makeParkingBadgeIcon(fillColor: UIColor, caution: Bool) -> UIImage {
            let size = CGSize(width: 28, height: 28)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let rect = CGRect(x: 2.5, y: 2.5, width: 23, height: 23)
                let rounded = UIBezierPath(roundedRect: rect, cornerRadius: 7.0)
                fillColor.setFill()
                rounded.fill()
                UIColor.white.setStroke()
                rounded.lineWidth = 2.0
                rounded.stroke()

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 14, weight: .black),
                    .foregroundColor: UIColor.white
                ]
                let label: NSString = "P"
                let textSize = label.size(withAttributes: attrs)
                label.draw(
                    at: CGPoint(x: (size.width - textSize.width) * 0.5, y: (size.height - textSize.height) * 0.5),
                    withAttributes: attrs
                )

                if caution {
                    let dot = UIBezierPath(ovalIn: CGRect(x: 18.5, y: 1.5, width: 8.5, height: 8.5))
                    UIColor.systemYellow.setFill()
                    dot.fill()
                    UIColor.black.setStroke()
                    dot.lineWidth = 1.0
                    dot.stroke()
                }
            }
        }

        /// v3.5.15: Highlighted enlarged Retina `P` badge for the currently focused parking lot in Map-Visible Explore.
        private static func makeSelectedParkingBadgeIcon() -> UIImage {
            let size = CGSize(width: 40, height: 40)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let shadowRect = CGRect(x: 5, y: 6, width: 30, height: 30)
                UIColor.black.withAlphaComponent(0.30).setFill()
                UIBezierPath(roundedRect: shadowRect, cornerRadius: 10.5).fill()

                let rect = CGRect(x: 4.5, y: 3.5, width: 31, height: 31)
                let rounded = UIBezierPath(roundedRect: rect, cornerRadius: 10.0)
                UIColor(red: 0.08, green: 0.44, blue: 0.98, alpha: 1.0).setFill()
                rounded.fill()
                UIColor.white.setStroke()
                rounded.lineWidth = 3.0
                rounded.stroke()

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 19, weight: .black),
                    .foregroundColor: UIColor.white
                ]
                let label: NSString = "P"
                let textSize = label.size(withAttributes: attrs)
                label.draw(
                    at: CGPoint(x: rect.midX - textSize.width * 0.5, y: rect.midY - textSize.height * 0.5),
                    withAttributes: attrs
                )
            }
        }

        /// v3.5.15: Crisp Retina indigo/blue teardrop anchor pin for searched landmarks and pinned map locations.
        private static func makeSearchAnchorPinIcon() -> UIImage {
            let size = CGSize(width: 44, height: 54)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let shadowRect = CGRect(x: 14, y: 46, width: 16, height: 6)
                UIColor.black.withAlphaComponent(0.30).setFill()
                UIBezierPath(ovalIn: shadowRect).fill()

                let pin = UIBezierPath()
                let cx: CGFloat = 22
                let cy: CGFloat = 20
                let r: CGFloat = 17
                pin.addArc(withCenter: CGPoint(x: cx, y: cy), radius: r, startAngle: .pi * 0.80, endAngle: .pi * 0.20, clockwise: true)
                pin.addLine(to: CGPoint(x: cx, y: 49))
                pin.close()

                UIColor(red: 0.31, green: 0.27, blue: 0.90, alpha: 1.0).setFill()
                pin.fill()
                UIColor.white.setStroke()
                pin.lineWidth = 3.0
                pin.stroke()

                let inner = UIBezierPath(ovalIn: CGRect(x: cx - 10.5, y: cy - 10.5, width: 21, height: 21))
                UIColor.white.setFill()
                inner.fill()

                let cfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
                if let sym = UIImage(systemName: "mappin", withConfiguration: cfg)?
                    .withTintColor(UIColor(red: 0.31, green: 0.27, blue: 0.90, alpha: 1.0), renderingMode: .alwaysOriginal) {
                    let fs = sym.size
                    sym.draw(in: CGRect(x: cx - fs.width / 2, y: cy - fs.height / 2, width: fs.width, height: fs.height))
                }
            }
        }

        /// New Req #2: Crisp Retina destination teardrop pin + checkered flag icon for active navigation!
        private static func makeDestinationPinIcon() -> UIImage {
            let size = CGSize(width: 44, height: 54)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                // Drop shadow ellipse at pin tip
                let shadowRect = CGRect(x: 14, y: 46, width: 16, height: 6)
                UIColor.black.withAlphaComponent(0.32).setFill()
                UIBezierPath(ovalIn: shadowRect).fill()

                // Teardrop pin path
                let pin = UIBezierPath()
                let cx: CGFloat = 22
                let cy: CGFloat = 20
                let r: CGFloat = 17
                pin.addArc(withCenter: CGPoint(x: cx, y: cy), radius: r, startAngle: .pi * 0.80, endAngle: .pi * 0.20, clockwise: true)
                pin.addLine(to: CGPoint(x: cx, y: 49))
                pin.close()

                UIColor(red: 0.94, green: 0.22, blue: 0.26, alpha: 1.0).setFill()
                pin.fill()
                UIColor.white.setStroke()
                pin.lineWidth = 3.0
                pin.stroke()

                // Inner white circle + checkered flag glyph
                let inner = UIBezierPath(ovalIn: CGRect(x: cx - 10.5, y: cy - 10.5, width: 21, height: 21))
                UIColor.white.setFill()
                inner.fill()

                let cfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
                if let flag = UIImage(systemName: "flag.checkered", withConfiguration: cfg)?
                    .withTintColor(UIColor(red: 0.86, green: 0.14, blue: 0.18, alpha: 1.0), renderingMode: .alwaysOriginal) {
                    let fs = flag.size
                    flag.draw(in: CGRect(x: cx - fs.width / 2, y: cy - fs.height / 2, width: fs.width, height: fs.height))
                }
            }
        }

        /// Req #50 (v1.0.24): Numbered orange waypoint teardrop pin (1..9) distinct from red destination flag!
        private static func makeWaypointPinIcon(number: Int) -> UIImage {
            let size = CGSize(width: 38, height: 48)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let shadowRect = CGRect(x: 11, y: 41, width: 16, height: 5)
                UIColor.black.withAlphaComponent(0.30).setFill()
                UIBezierPath(ovalIn: shadowRect).fill()

                let pin = UIBezierPath()
                let cx: CGFloat = 19
                let cy: CGFloat = 17
                let r: CGFloat = 14.5
                pin.addArc(withCenter: CGPoint(x: cx, y: cy), radius: r, startAngle: .pi * 0.80, endAngle: .pi * 0.20, clockwise: true)
                pin.addLine(to: CGPoint(x: cx, y: 44))
                pin.close()

                UIColor.systemOrange.setFill()
                pin.fill()
                UIColor.white.setStroke()
                pin.lineWidth = 2.6
                pin.stroke()

                let inner = UIBezierPath(ovalIn: CGRect(x: cx - 9, y: cy - 9, width: 18, height: 18))
                UIColor.white.setFill()
                inner.fill()

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 12, weight: .black),
                    .foregroundColor: UIColor(red: 0.85, green: 0.35, blue: 0.0, alpha: 1.0)
                ]
                let str = "\(number)" as NSString
                let sz = str.size(withAttributes: attrs)
                str.draw(at: CGPoint(x: cx - sz.width / 2, y: cy - sz.height / 2), withAttributes: attrs)
            }
        }

        private static func makeTrafficLightIcon() -> UIImage {
            let size = CGSize(width: 22, height: 34)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { ctx in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
                let housing = UIBezierPath(roundedRect: rect, cornerRadius: 6)
                UIColor(white: 0.10, alpha: 0.96).setFill()
                housing.fill()
                UIColor.white.withAlphaComponent(0.85).setStroke()
                housing.lineWidth = 1.6
                housing.stroke()

                let colors: [UIColor] = [.systemRed, .systemYellow, .systemGreen]
                for (i, c) in colors.enumerated() {
                    let cy = 7.5 + CGFloat(i) * 9.0
                    let dot = CGRect(x: size.width / 2 - 3.3, y: cy - 3.3, width: 6.6, height: 6.6)
                    c.setFill()
                    UIBezierPath(ovalIn: dot).fill()
                }
            }
        }

        private static func makeCameraBadgeIcon(ringColor: UIColor, glyph: String) -> UIImage {
            let size = CGSize(width: 30, height: 30)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let outer = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
                let circle = UIBezierPath(ovalIn: outer)
                UIColor.white.setFill()
                circle.fill()
                ringColor.setStroke()
                circle.lineWidth = 3.2
                circle.stroke()

                let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
                if let sym = UIImage(systemName: glyph, withConfiguration: cfg)?
                    .withTintColor(ringColor, renderingMode: .alwaysOriginal) {
                    let s = sym.size
                    sym.draw(in: CGRect(
                        x: (size.width - s.width) / 2,
                        y: (size.height - s.height) / 2,
                        width: s.width,
                        height: s.height
                    ))
                }
            }
        }

        // Req #63 (v1.0.29): Google Maps-like progressive pitch flattening when the user pinches/zooms out!
        // Prevents staying awkwardly tilted at 48° while viewing an entire city or island.
        nonisolated func mapViewRegionIsChanging(_ mapView: MLNMapView) {
            MainActor.assumeIsolated {
                guard !parent.isFollowingUser else { return }
                let z = mapView.zoomLevel
                guard z < 14.5 else { return }
                let maxPitch: CGFloat = {
                    if z <= 11.2 { return 0.0 }
                    let t = (z - 11.2) / (14.5 - 11.2)
                    let smooth = t * t * (3.0 - 2.0 * t)
                    return CGFloat(smooth * 48.0)
                }()
                if mapView.camera.pitch > maxPitch + 0.8 {
                    let adjusted = mapView.camera
                    adjusted.pitch = maxPitch
                    mapView.setCamera(adjusted, animated: false)
                }
            }
        }

        // DEF-10a + Req #103 (v1.0.54) Fix: Detect genuine human touch gestures on MLNMapView -> pause auto-follow & boost to 120Hz!
        nonisolated func mapView(_ mapView: MLNMapView, regionWillChangeAnimated animated: Bool) {
            MainActor.assumeIsolated {
                let userTouched = mapView.gestureRecognizers?.contains(where: {
                    !($0 is SHTouchActivityGestureRecognizer) &&
                    !($0 is SHBottomEdgeSwipeShieldGestureRecognizer) &&
                    ($0.state == .began || $0.state == .changed)
                }) ?? false
                guard userTouched else { return }

                isMapGestureDecelerating = true
                beginInteractive120HzBoost(on: mapView)

                if parent.isFollowingUser {
                    parent.isFollowingUser = false
                }
                recenterTask?.cancel()
                if parent.autoRecenterAfterPan && !parent.isRoutePreviewMode && !(parent.parkingExploreState?.isActive ?? false) {
                    recenterTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(8))
                        guard !Task.isCancelled else { return }
                        self?.parent.isFollowingUser = true
                    }
                }
            }
        }

        // Req #103 (v1.0.54): Once pan/pinch/inertial deceleration finishes, restore configured Settings FPS!
        // v3.5.7: Also passively retry 3D junction building extraction (throttled >= 1.0s, zero timers) as camera moves/zooms >= 14.8.
        nonisolated func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            MainActor.assumeIsolated {
                if isMapGestureDecelerating {
                    isMapGestureDecelerating = false
                    endTouchHoldAndScheduleFpsRestore(on: mapView, delayMs: 240)
                }
                extractJunctionBuildingsIfNeeded(on: mapView)
            }
        }

        // Bug #18 + #52 Fix: Dynamically trims traveled polyline behind the moving vehicle puck,
        // throttled to >= 6m intervals to avoid rebuilding & uploading GeoJSON to Metal every frame!
        func updateRouteOverlay(on mapView: MLNMapView, puckCoordinate: CLLocationCoordinate2D, force: Bool) {
            guard let style = mapView.style else { return }
            let routeChanged = (renderedRouteID != parent.activeRouteID) || (renderedWasPreviewMode != parent.isRoutePreviewMode)
            let segChanged = (lastTrimmedSegmentIndex != parent.activeRouteSegmentIndex)
            let movedEnough = !CLLocationCoordinate2DIsValid(lastTrimmedRouteCoord) ||
                Self.planarDistanceMeters(lastTrimmedRouteCoord, puckCoordinate) >= 6.0

            // Render Google Maps-style muted alternative routes during Route Preview Mode (with `route_id` for tap-to-switch)!
            let altSig = parent.alternativeRoutePolylines.reduce(parent.isRoutePreviewMode ? 1 : 0) { acc, overlay in
                let pts = overlay.coordinates
                let firstLat = pts.first.flatMap { CLLocationCoordinate2DIsValid($0) ? $0.latitude : nil } ?? 0.0
                let lastLon = pts.last.flatMap { CLLocationCoordinate2DIsValid($0) ? $0.longitude : nil } ?? 0.0
                let latKey = (firstLat.isFinite && Swift.abs(firstLat) <= 90.0) ? Int((firstLat * 10000.0).rounded()) : 0
                let lonKey = (lastLon.isFinite && Swift.abs(lastLon) <= 180.0) ? Int((lastLon * 10000.0).rounded()) : 0
                return acc &* 31 &+ overlay.routeID.hashValue &+ pts.count &+ latKey &+ lonKey
            }
            if force || altSig != renderedAltRouteSignature {
                renderedAltRouteSignature = altSig
                let altShapes: [MLNPolylineFeature] = parent.isRoutePreviewMode
                    ? parent.alternativeRoutePolylines.compactMap { overlay in
                        var copy = overlay.coordinates.filter { CLLocationCoordinate2DIsValid($0) }
                        guard copy.count >= 2 else { return nil }
                        let feature = MLNPolylineFeature(coordinates: &copy, count: UInt(copy.count))
                        feature.attributes = ["route_id": overlay.routeID.uuidString]
                        return feature
                    }
                    : []
                let altCollection = MLNShapeCollectionFeature(shapes: altShapes)
                if let existingAlt = style.source(withIdentifier: "shiori-ov-alt-routes-src") as? MLNShapeSource {
                    existingAlt.shape = altCollection
                    enforceOverlayZOrder(in: style)
                } else if !altShapes.isEmpty {
                    let altSrc = MLNShapeSource(identifier: "shiori-ov-alt-routes-src", shape: altCollection, options: nil)
                    style.addSource(altSrc)

                    let altCasing = MLNLineStyleLayer(identifier: "shiori-ov-alt-routes-casing", source: altSrc)
                    altCasing.lineColor = NSExpression(forConstantValue: UIColor(Color(hex: "#334155")).withAlphaComponent(0.55))
                    altCasing.lineWidth = NSExpression(forConstantValue: 9.0)
                    altCasing.lineCap = NSExpression(forConstantValue: "round")
                    altCasing.lineJoin = NSExpression(forConstantValue: "round")
                    style.addLayer(altCasing)

                    let altCore = MLNLineStyleLayer(identifier: "shiori-ov-alt-routes-core", source: altSrc)
                    altCore.lineColor = NSExpression(forConstantValue: UIColor(Color(hex: "#94A3B8")).withAlphaComponent(0.75))
                    altCore.lineWidth = NSExpression(forConstantValue: 5.5)
                    altCore.lineCap = NSExpression(forConstantValue: "round")
                    altCore.lineJoin = NSExpression(forConstantValue: "round")
                    style.addLayer(altCore)
                    enforceOverlayZOrder(in: style)
                }
            }

            guard force || routeChanged || (!parent.isRoutePreviewMode && parent.activeRouteID != nil && (segChanged || movedEnough)) else {
                return
            }

            renderedRouteID = parent.activeRouteID
            renderedWasPreviewMode = parent.isRoutePreviewMode
            lastTrimmedSegmentIndex = parent.activeRouteSegmentIndex
            lastTrimmedRouteCoord = puckCoordinate

            let fullCoords = parent.activeRouteCoordinates
            // Rebuild cumulative arc-length table ONCE per route (O(N) once vs O(N) every 6m!)
            if cachedRouteArcRouteID != parent.activeRouteID || cachedRouteCumMeters.count != fullCoords.count {
                cachedRouteArcRouteID = parent.activeRouteID
                renderedFarTailStartIndex = -1
                if fullCoords.count >= 2 {
                    var cum = [Double](repeating: 0.0, count: fullCoords.count)
                    for i in 1..<fullCoords.count {
                        cum[i] = cum[i - 1] + Self.planarDistanceMeters(fullCoords[i - 1], fullCoords[i])
                    }
                    cachedRouteCumMeters = cum
                } else {
                    cachedRouteCumMeters = []
                }
            }

            let nearShape: MLNShape?
            var farShapeToUpload: MLNShape? = nil
            var shouldUpdateFarSource: Bool = false

            if fullCoords.count >= 2 {
                if parent.isRoutePreviewMode {
                    // Route Preview Mode: Render the FULL untrimmed route polyline (simplified slightly if > 1200 pts)
                    let validFullCoords = fullCoords.filter { CLLocationCoordinate2DIsValid($0) }
                    var copy = (validFullCoords.count > 1200)
                        ? Self.decimatePolyline(validFullCoords, startIndex: 0, minSpacingMeters: 15.0)
                        : validFullCoords
                    nearShape = (copy.count >= 2)
                        ? MLNPolylineFeature(coordinates: &copy, count: UInt(copy.count))
                        : nil
                    if force || renderedFarTailStartIndex != -1 {
                        renderedFarTailStartIndex = -1
                        shouldUpdateFarSource = true
                        farShapeToUpload = nil
                    }
                } else {
                    let segIdx = min(max(0, parent.activeRouteSegmentIndex), fullCoords.count - 2)
                    let tailStart = segIdx + 1
                    let anchorCoord: CLLocationCoordinate2D? = {
                        guard CLLocationCoordinate2DIsValid(puckCoordinate),
                              parent.activeRouteSegmentIndex < fullCoords.count - 1 else {
                            return nil
                        }
                        // Bug #27 Fix: Project `puckCoordinate` orthogonally onto segment [segIdx, segIdx+1]
                        let a = fullCoords[segIdx]
                        let b = fullCoords[segIdx + 1]
                        let cosLat = cos(a.latitude * .pi / 180.0)
                        let vx = (b.longitude - a.longitude) * cosLat
                        let vy = (b.latitude - a.latitude)
                        let len2 = vx * vx + vy * vy
                        let px = (puckCoordinate.longitude - a.longitude) * cosLat
                        let py = (puckCoordinate.latitude - a.latitude)
                        let rawT = (len2 > 1e-12) ? ((px * vx + py * vy) / len2) : 0.0
                        let t = min(1.0, max(0.0, rawT))
                        return CLLocationCoordinate2D(
                            latitude: a.latitude + (b.latitude - a.latitude) * t,
                            longitude: a.longitude + (b.longitude - a.longitude) * t
                        )
                    }()

                    // Audit #1 (v1.0.25): Long-route segmented rendering!
                    // For routes > 320 vertices, update ONLY the near high-precision 3 km window (< 260 pts) every 6m,
                    // while keeping the distant tail in a static simplified source rebuilt only every ~1.2 km!
                    let remainingVerts = fullCoords.count - tailStart
                    if remainingVerts > 320, cachedRouteCumMeters.count == fullCoords.count {
                        let startArc = cachedRouteCumMeters[tailStart]
                        let nearHorizonArc = startArc + 3_000.0
                        let maxNearIdx = min(fullCoords.count - 1, tailStart + 250)
                        var nearEndIdx = tailStart
                        while nearEndIdx < maxNearIdx && cachedRouteCumMeters[nearEndIdx] < nearHorizonArc {
                            nearEndIdx += 1
                        }
                        nearEndIdx = max(nearEndIdx, min(fullCoords.count - 1, tailStart + 1))

                        // Align near window end seamlessly onto current far-tail start when within 1.2 km
                        let needFarRebuild: Bool = {
                            if force || routeChanged || renderedFarTailStartIndex < 0 { return true }
                            if renderedFarTailStartIndex >= fullCoords.count { return true }
                            if tailStart >= renderedFarTailStartIndex { return true }
                            let farArc = cachedRouteCumMeters[renderedFarTailStartIndex]
                            return (farArc - startArc) < 1_800.0 || (farArc - startArc) > 4_800.0
                        }()

                        let activeJoinIdx: Int
                        if needFarRebuild {
                            // Choose join index ~3.2 km ahead so far tail stays static for ~1.4 km of driving!
                            let farTargetArc = startArc + 3_200.0
                            let maxFarJoin = min(fullCoords.count - 1, tailStart + 260)
                            var joinIdx = nearEndIdx
                            while joinIdx < maxFarJoin && cachedRouteCumMeters[joinIdx] < farTargetArc {
                                joinIdx += 1
                            }
                            activeJoinIdx = joinIdx
                            renderedFarTailStartIndex = activeJoinIdx
                            shouldUpdateFarSource = true
                            if activeJoinIdx < fullCoords.count - 1 {
                                var farCoords = Self.decimatePolyline(fullCoords, startIndex: activeJoinIdx, minSpacingMeters: 18.0)
                                    .filter { CLLocationCoordinate2DIsValid($0) }
                                farShapeToUpload = (farCoords.count >= 2)
                                    ? MLNPolylineFeature(coordinates: &farCoords, count: UInt(farCoords.count))
                                    : nil
                            } else {
                                farShapeToUpload = nil
                            }
                        } else {
                            activeJoinIdx = renderedFarTailStartIndex
                        }

                        var nearCoords: [CLLocationCoordinate2D] = []
                        nearCoords.reserveCapacity((activeJoinIdx - segIdx) + 3)
                        if let anchor = anchorCoord {
                            nearCoords.append(anchor)
                            nearCoords.append(contentsOf: fullCoords[tailStart...activeJoinIdx])
                        } else {
                            nearCoords.append(contentsOf: fullCoords[segIdx...activeJoinIdx])
                        }
                        nearCoords.removeAll { !CLLocationCoordinate2DIsValid($0) }
                        nearShape = (nearCoords.count >= 2)
                            ? MLNPolylineFeature(coordinates: &nearCoords, count: UInt(nearCoords.count))
                            : nil
                    } else {
                        // Short / urban route (<= 320 vertices): single high-precision slice, clear far tail
                        var remaining: [CLLocationCoordinate2D] = []
                        remaining.reserveCapacity(remainingVerts + 2)
                        if let anchor = anchorCoord {
                            remaining.append(anchor)
                            remaining.append(contentsOf: fullCoords[tailStart...])
                        } else {
                            remaining = Array(fullCoords[segIdx...])
                        }
                        remaining.removeAll { !CLLocationCoordinate2DIsValid($0) }
                        nearShape = (remaining.count >= 2)
                            ? MLNPolylineFeature(coordinates: &remaining, count: UInt(remaining.count))
                            : nil
                        if force || routeChanged || renderedFarTailStartIndex != -1 {
                            renderedFarTailStartIndex = -1
                            shouldUpdateFarSource = true
                            farShapeToUpload = nil
                        }
                    }
                }
            } else {
                nearShape = nil
                if force || renderedFarTailStartIndex != -1 {
                    renderedFarTailStartIndex = -1
                    shouldUpdateFarSource = true
                    farShapeToUpload = nil
                }
            }

            if shouldUpdateFarSource {
                if let existingFarSrc = style.source(withIdentifier: "shiori-ov-route-far-src") as? MLNShapeSource {
                    existingFarSrc.shape = farShapeToUpload
                } else if let fShape = farShapeToUpload {
                    let farSrc = MLNShapeSource(identifier: "shiori-ov-route-far-src", shape: fShape, options: nil)
                    style.addSource(farSrc)

                    // Req #72 (v1.0.31): Replace distracting 15pt translucent outer glow halo with a crisp slim 1.25pt dark edge casing!
                    let farGlow = MLNLineStyleLayer(identifier: "shiori-ov-route-far-glow", source: farSrc)
                    farGlow.lineColor = NSExpression(forConstantValue: UIColor(Color(hex: parent.isDarkMap ? "#090F1A" : "#334155")).withAlphaComponent(0.78))
                    farGlow.lineWidth = NSExpression(forConstantValue: 9.0)
                    farGlow.lineCap = NSExpression(forConstantValue: "round")
                    farGlow.lineJoin = NSExpression(forConstantValue: "round")
                    style.addLayer(farGlow)

                    let farCore = MLNLineStyleLayer(identifier: "shiori-ov-route-far-core", source: farSrc)
                    farCore.lineColor = NSExpression(forConstantValue: UIColor(Color(hex: parent.routeGlowHex)))
                    farCore.lineWidth = NSExpression(forConstantValue: 6.5)
                    farCore.lineCap = NSExpression(forConstantValue: "round")
                    farCore.lineJoin = NSExpression(forConstantValue: "round")
                    style.addLayer(farCore)
                    enforceOverlayZOrder(in: style)
                }
            }

            if let existingSrc = style.source(withIdentifier: "shiori-ov-route-src") as? MLNShapeSource {
                existingSrc.shape = nearShape
                if routeChanged {
                    enforceOverlayZOrder(in: style)
                }
            } else if let shape = nearShape {
                let src = MLNShapeSource(identifier: "shiori-ov-route-src", shape: shape, options: nil)
                style.addSource(src)

                // Req #72 (v1.0.31): Crisp slim edge casing instead of blurry outer halo so surrounding lanes remain 100% legible!
                let glow = MLNLineStyleLayer(identifier: "shiori-ov-route-glow", source: src)
                glow.lineColor = NSExpression(forConstantValue: UIColor(Color(hex: parent.isDarkMap ? "#090F1A" : "#334155")).withAlphaComponent(0.78))
                glow.lineWidth = NSExpression(forConstantValue: 9.0)
                glow.lineCap = NSExpression(forConstantValue: "round")
                glow.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(glow)

                let core = MLNLineStyleLayer(identifier: "shiori-ov-route-core", source: src)
                core.lineColor = NSExpression(forConstantValue: UIColor(Color(hex: parent.routeGlowHex)))
                core.lineWidth = NSExpression(forConstantValue: 6.5)
                core.lineCap = NSExpression(forConstantValue: "round")
                core.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(core)
                enforceOverlayZOrder(in: style)
            }
        }

        /// Audit #1 Helper: Lightweight O(N) radial-distance polyline simplification preserving exact start & end vertices.
        private static func decimatePolyline(
            _ coords: [CLLocationCoordinate2D],
            startIndex: Int,
            minSpacingMeters: Double
        ) -> [CLLocationCoordinate2D] {
            guard startIndex < coords.count - 1 else { return [] }
            var out: [CLLocationCoordinate2D] = []
            out.reserveCapacity(max(16, (coords.count - startIndex) / 6))
            var lastKept = coords[startIndex]
            out.append(lastKept)
            let lastIdx = coords.count - 1
            for i in (startIndex + 1)..<lastIdx {
                let c = coords[i]
                if planarDistanceMeters(lastKept, c) >= minSpacingMeters {
                    out.append(c)
                    lastKept = c
                }
            }
            out.append(coords[lastIdx])
            return out
        }

        func updatePuckOverlay(on mapView: MLNMapView, coordinate: CLLocationCoordinate2D, heading: Double) {
            guard let style = mapView.style, CLLocationCoordinate2DIsValid(coordinate) else { return }
            let puckFeature = MLNPointFeature()
            puckFeature.coordinate = coordinate
            puckFeature.attributes = ["heading": heading]

            if let existingPuckSrc = style.source(withIdentifier: "shiori-ov-user-puck-src") as? MLNShapeSource {
                existingPuckSrc.shape = puckFeature
            } else {
                let puckSrc = MLNShapeSource(identifier: "shiori-ov-user-puck-src", shape: puckFeature, options: nil)
                style.addSource(puckSrc)

                let halo = MLNCircleStyleLayer(identifier: "shiori-ov-user-puck-halo", source: puckSrc)
                halo.circleRadius = NSExpression(forConstantValue: 11)
                halo.circleColor = NSExpression(forConstantValue: UIColor(Color(hex: parent.routeGlowHex)).withAlphaComponent(0.14))
                style.addLayer(halo)

                // New Req #14: Directional navigation arrowhead aligned strictly on geographic map plane
                let arrowLayer = MLNSymbolStyleLayer(identifier: "shiori-ov-user-puck-arrow", source: puckSrc)
                arrowLayer.iconImageName = NSExpression(forConstantValue: "shiori-icon-user-puck")
                arrowLayer.iconRotation = NSExpression(forKeyPath: "heading")
                arrowLayer.iconRotationAlignment = NSExpression(forConstantValue: "map")
                arrowLayer.iconPitchAlignment = NSExpression(forConstantValue: "map")
                arrowLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
                arrowLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
                let hasCustomPuck = SHVehicleModelStore.loadPuckImage(fileName: parent.customPuckFileName) != nil
                arrowLayer.iconScale = NSExpression(forConstantValue: hasCustomPuck ? 1.0 : 0.92)
                style.addLayer(arrowLayer)
                enforceOverlayZOrder(in: style)
            }
        }

        /// Bug #35 Strict Z-order (top -> bottom):
        /// 定位點 > 測速/科技執法/目的地 > 紅綠燈 > 路名 > 區間測速半透層 > 導航路徑 > 3D建築/道路
        private func enforceOverlayZOrder(in style: MLNStyle) {
            func moveLayer(_ layerID: String, below anchorID: String) {
                guard let layer = style.layer(withIdentifier: layerID),
                      let anchor = style.layer(withIdentifier: anchorID) else { return }
                let layers = style.layers
                if let li = layers.firstIndex(where: { $0.identifier == layerID }),
                   let ai = layers.firstIndex(where: { $0.identifier == anchorID }),
                   li < ai {
                    return
                }
                style.removeLayer(layer)
                style.insertLayer(layer, below: anchor)
            }

            func moveLayer(_ layerID: String, above anchorID: String) {
                guard let layer = style.layer(withIdentifier: layerID),
                      let anchor = style.layer(withIdentifier: anchorID) else { return }
                let layers = style.layers
                if let li = layers.firstIndex(where: { $0.identifier == layerID }),
                   let ai = layers.firstIndex(where: { $0.identifier == anchorID }),
                   li > ai {
                    return
                }
                style.removeLayer(layer)
                style.insertLayer(layer, above: anchor)
            }

            func bringToTop(_ layerID: String) {
                guard let layer = style.layer(withIdentifier: layerID) else { return }
                if style.layers.last?.identifier == layerID { return }
                style.removeLayer(layer)
                style.addLayer(layer)
            }

            /// Bug #107 (v1.0.40): Strictly orders an array of bottom-to-top sibling layers immediately BELOW `anchorID`.
            /// Guarantees unselected gray alternative routes (`shiori-ov-alt-routes-*`) NEVER render above the selected route (`shiori-ov-route-*`)!
            func placeLayerChain(_ layerIDs: [String], below anchorID: String) {
                guard let anchor = style.layer(withIdentifier: anchorID) else { return }
                let existing = layerIDs.compactMap { style.layer(withIdentifier: $0) }
                guard !existing.isEmpty else { return }

                // Check if already in strict ascending index order AND all strictly below anchor
                let layers = style.layers
                if let anchorIdx = layers.firstIndex(where: { $0.identifier == anchorID }) {
                    var prevIdx = -1
                    var alreadyOrdered = true
                    for layer in existing {
                        guard let idx = layers.firstIndex(where: { $0.identifier == layer.identifier }),
                              idx > prevIdx, idx < anchorIdx else {
                            alreadyOrdered = false
                            break
                        }
                        prevIdx = idx
                    }
                    if alreadyOrdered { return }
                }

                for layer in existing {
                    style.removeLayer(layer)
                }
                style.insertLayer(existing[0], below: anchor)
                for i in 1..<existing.count {
                    style.insertLayer(existing[i], above: existing[i - 1])
                }
            }

            // Route sits ABOVE roads/3D buildings, BELOW direct section speed road-color & road labels,
            // with unselected gray alternatives strictly BELOW the selected active route, and focused leg / turn nodes right above route core!
            let sectionOrLabelAnchor: String? = ["section-zones-road-casing", "section-zones-road-color", "road-labels", "traffic-lights-symbol"]
                .first(where: { style.layer(withIdentifier: $0) != nil })
            if let anchor = sectionOrLabelAnchor {
                placeLayerChain([
                    "shiori-ov-alt-routes-casing",
                    "shiori-ov-alt-routes-core",
                    "shiori-ov-route-far-glow",
                    "shiori-ov-route-far-core",
                    "shiori-ov-route-glow",
                    "shiori-ov-route-core",
                    "shiori-ov-step-focus-leg-casing",
                    "shiori-ov-step-focus-leg",
                    "shiori-ov-step-nodes-layer"
                ], below: anchor)
            }

            // Item #5 (v1.0.20): Concentric 3-wave water ripples + pixel-aligned active camera icon ABOVE speed-cameras-symbol!
            let enforcementTopAnchor: String? = ["speed-cameras-symbol", "traffic-lights-symbol", "road-labels"]
                .first(where: { style.layer(withIdentifier: $0) != nil })
            if let anchor = enforcementTopAnchor {
                moveLayer("shiori-ov-parking-connector-line", above: anchor)
                let afterConnector = style.layer(withIdentifier: "shiori-ov-parking-connector-line") != nil
                    ? "shiori-ov-parking-connector-line"
                    : anchor
                moveLayer("shiori-ov-parking-layer", above: afterConnector)
                moveLayer("shiori-ov-cam-ripple-2", above: style.layer(withIdentifier: "shiori-ov-parking-layer") != nil ? "shiori-ov-parking-layer" : afterConnector)
                moveLayer("shiori-ov-cam-ripple-1", above: "shiori-ov-cam-ripple-2")
                moveLayer("shiori-ov-cam-ripple-0", above: "shiori-ov-cam-ripple-1")
                moveLayer("shiori-ov-cam-active-icon", above: "shiori-ov-cam-ripple-0")
                moveLayer("shiori-ov-waypoints-layer", above: "shiori-ov-cam-active-icon")
                moveLayer("shiori-ov-arrival-connector-line", above: style.layer(withIdentifier: "shiori-ov-waypoints-layer") != nil ? "shiori-ov-waypoints-layer" : "shiori-ov-cam-active-icon")
                let destBaseAnchor = style.layer(withIdentifier: "shiori-ov-arrival-connector-line") != nil
                    ? "shiori-ov-arrival-connector-line"
                    : "shiori-ov-waypoints-layer"
                moveLayer("shiori-ov-dest-layer", above: destBaseAnchor)
                let pinTopAnchor = style.layer(withIdentifier: "shiori-ov-dest-layer") != nil
                    ? "shiori-ov-dest-layer"
                    : (style.layer(withIdentifier: "shiori-ov-waypoints-layer") != nil ? "shiori-ov-waypoints-layer" : afterConnector)
                moveLayer("shiori-ov-search-anchor-halo", above: pinTopAnchor)
                moveLayer("shiori-ov-search-anchor-layer", above: style.layer(withIdentifier: "shiori-ov-search-anchor-halo") != nil ? "shiori-ov-search-anchor-halo" : pinTopAnchor)
                let focusedBase = style.layer(withIdentifier: "shiori-ov-search-anchor-layer") != nil ? "shiori-ov-search-anchor-layer" : pinTopAnchor
                moveLayer("shiori-ov-parking-focused-halo", above: focusedBase)
                moveLayer("shiori-ov-parking-focused-layer", above: style.layer(withIdentifier: "shiori-ov-parking-focused-halo") != nil ? "shiori-ov-parking-focused-halo" : focusedBase)
                moveLayer("shiori-ov-parking-connector-label-layer", above: style.layer(withIdentifier: "shiori-ov-parking-focused-layer") != nil ? "shiori-ov-parking-focused-layer" : focusedBase)
            }

            // Req #80 Turn-by-Turn roadside badges + focused maneuver badge:
            // Strictly ABOVE route & road labels, strictly BELOW speed cameras and vehicle puck!
            let stepBadgeCeilingAnchor: String? = [
                "speed-cameras-symbol",
                "shiori-ov-cam-ripple-2",
                "shiori-ov-cam-active-icon",
                "shiori-ov-user-puck-halo"
            ].first(where: { style.layer(withIdentifier: $0) != nil })
            if let ceiling = stepBadgeCeilingAnchor {
                placeLayerChain([
                    "shiori-ov-step-badges-layer",
                    "shiori-ov-step-focused-halo",
                    "shiori-ov-step-focused-layer"
                ], below: ceiling)
            }

            // Vehicle location puck ALWAYS renders topmost on the map!
            bringToTop("shiori-ov-user-puck-halo")
            bringToTop("shiori-ov-user-puck-arrow")
        }

        private static func shortFocusedStepLabel(for step: SHRouteStep, language: SHAppLanguage) -> String {
            let action: String = {
                if step.voiceKey == "ramp_exit_right" {
                    switch language {
                    case .traditionalChinese: return "靠右下匝道"
                    case .english: return "Exit Right"
                    case .japanese: return "右出口"
                    }
                }
                if step.voiceKey == "ramp_exit_left" {
                    switch language {
                    case .traditionalChinese: return "靠左下匝道"
                    case .english: return "Exit Left"
                    case .japanese: return "左出口"
                    }
                }
                switch (step.maneuver, language) {
                case (.turnLeft, .traditionalChinese): return "左轉"
                case (.turnLeft, .english): return "Turn Left"
                case (.turnLeft, .japanese): return "左折"
                case (.slightLeft, .traditionalChinese): return "靠左"
                case (.slightLeft, .english): return "Keep Left"
                case (.slightLeft, .japanese): return "左寄り"
                case (.sharpLeft, .traditionalChinese): return "左後轉"
                case (.sharpLeft, .english): return "Sharp Left"
                case (.sharpLeft, .japanese): return "左後方"
                case (.turnRight, .traditionalChinese): return "右轉"
                case (.turnRight, .english): return "Turn Right"
                case (.turnRight, .japanese): return "右折"
                case (.slightRight, .traditionalChinese): return "靠右"
                case (.slightRight, .english): return "Keep Right"
                case (.slightRight, .japanese): return "右寄り"
                case (.sharpRight, .traditionalChinese): return "右後轉"
                case (.sharpRight, .english): return "Sharp Right"
                case (.sharpRight, .japanese): return "右後方"
                case (.uTurn, .traditionalChinese): return "迴轉"
                case (.uTurn, .english): return "U-Turn"
                case (.uTurn, .japanese): return "Uターン"
                case (.twoStageLeftTurn, .traditionalChinese): return "兩段式左轉"
                case (.twoStageLeftTurn, .english): return "2-Stage Left"
                case (.twoStageLeftTurn, .japanese): return "二段階左折"
                case (.enterRamp, .traditionalChinese): return "靠右上匝道"
                case (.enterRamp, .english): return "Ramp Right"
                case (.enterRamp, .japanese): return "右ランプ"
                case (.enterRampLeft, .traditionalChinese): return "靠左上匝道"
                case (.enterRampLeft, .english): return "Ramp Left"
                case (.enterRampLeft, .japanese): return "左ランプ"
                case (.enterRoundabout, .traditionalChinese): return "進入圓環"
                case (.enterRoundabout, .english): return "Roundabout"
                case (.enterRoundabout, .japanese): return "ロータリー"
                case (.enterTunnel, .traditionalChinese): return "進入隧道"
                case (.enterTunnel, .english): return "Tunnel"
                case (.enterTunnel, .japanese): return "トンネル"
                case (.arrive, .traditionalChinese): return "抵達目的地"
                case (.arrive, .english): return "Arrive"
                case (.arrive, .japanese): return "到着"
                case (_, .traditionalChinese): return "繼續直行"
                case (_, .english): return "Continue"
                case (_, .japanese): return "直進"
                }
            }()
            let road = step.roadName.trimmingCharacters(in: .whitespacesAndNewlines)
            if road.isEmpty {
                return action
            }
            let clippedRoad = road.count > 12 ? String(road.prefix(12)) + "…" : road
            return "\(action) • \(clippedRoad)"
        }

        private static func extractFocusedLegCoordinates(
            for step: SHRouteStep,
            from coords: [CLLocationCoordinate2D]
        ) -> [CLLocationCoordinate2D] {
            guard coords.count >= 2 else { return [] }
            let clampedCenter = min(max(0, step.polylineVertexIndex), coords.count - 1)

            var startIdx = clampedCenter
            var backDist = 0.0
            var backSteps = 0
            while startIdx > 0 && backDist < 95.0 && backSteps < 24 {
                backDist += planarDistanceMeters(coords[startIdx - 1], coords[startIdx])
                startIdx -= 1
                backSteps += 1
            }

            var endIdx = clampedCenter
            var fwdDist = 0.0
            var fwdSteps = 0
            while endIdx < coords.count - 1 && fwdDist < 120.0 && fwdSteps < 28 {
                fwdDist += planarDistanceMeters(coords[endIdx], coords[endIdx + 1])
                endIdx += 1
                fwdSteps += 1
            }

            if startIdx == endIdx {
                if endIdx < coords.count - 1 {
                    endIdx += 1
                } else if startIdx > 0 {
                    startIdx -= 1
                }
            }
            guard startIdx >= 0, endIdx < coords.count, startIdx < endIdx else { return [] }
            return Array(coords[startIdx...endIdx])
        }

        /// Native MapLibre GPU overlays for turn-by-turn maneuver nodes, roadside badges, and focused step highlight.
        /// Updates strictly on `activeRouteID`, `isRoutePreviewMode`, `isActiveNavigation`, `focusedStepID`, `isDarkMap`,
        /// `appLanguage`, or (in active navigation) `activeRouteCurrentStepIndex` changes — zero per-frame churn!
        private func updateRouteStepOverlays(on mapView: MLNMapView, force: Bool) {
            guard let style = mapView.style else { return }
            let relevantStepIdx = parent.isActiveNavigation && !parent.isRoutePreviewMode ? parent.activeRouteCurrentStepIndex : -1
            let needsUpdate = force ||
                renderedStepRouteID != parent.activeRouteID ||
                renderedStepWasPreviewMode != parent.isRoutePreviewMode ||
                renderedStepWasActiveNav != parent.isActiveNavigation ||
                renderedStepFocusedID != parent.focusedStepID ||
                renderedStepCurrentIndex != relevantStepIdx ||
                renderedStepDarkMap != parent.isDarkMap ||
                renderedStepLanguage != parent.appLanguage
            guard needsUpdate else { return }

            renderedStepRouteID = parent.activeRouteID
            renderedStepWasPreviewMode = parent.isRoutePreviewMode
            renderedStepWasActiveNav = parent.isActiveNavigation
            renderedStepFocusedID = parent.focusedStepID
            renderedStepCurrentIndex = relevantStepIdx
            renderedStepDarkMap = parent.isDarkMap
            renderedStepLanguage = parent.appLanguage

            let showSteps = (parent.activeRouteID != nil) && (parent.isRoutePreviewMode || parent.isActiveNavigation)
            let allSteps = showSteps ? parent.activeRouteSteps : []

            // Filter actionable steps using the EXACT shared rule `SHCalculatedRoute.isActionableManeuverStep(_:)`!
            var visibleSteps: [SHRouteStep] = []
            if showSteps && !allSteps.isEmpty {
                if parent.isRoutePreviewMode {
                    visibleSteps = allSteps.filter { SHCalculatedRoute.isActionableManeuverStep($0) }
                } else {
                    let startIdx = min(max(0, parent.activeRouteCurrentStepIndex), allSteps.count)
                    if startIdx < allSteps.count {
                        for idx in startIdx..<allSteps.count {
                            let s = allSteps[idx]
                            if SHCalculatedRoute.isActionableManeuverStep(s) {
                                visibleSteps.append(s)
                                if visibleSteps.count >= 12 { break }
                            }
                        }
                    }
                }
            }

            let focusedStep: SHRouteStep? = {
                guard showSteps, let fid = parent.focusedStepID else { return nil }
                return allSteps.first(where: { $0.id == fid })
            }()

            if let fs = focusedStep, !visibleSteps.contains(where: { $0.id == fs.id }) {
                visibleSteps.append(fs)
            }
            renderedDisplayedManeuverSteps = visibleSteps

            // 1. Focused Step Local Route Leg Highlight (`shiori-ov-step-focus-leg`)
            let focusLegShape: MLNShape? = {
                guard let fs = focusedStep else { return nil }
                var segCoords = Self.extractFocusedLegCoordinates(for: fs, from: parent.activeRouteCoordinates)
                    .filter { CLLocationCoordinate2DIsValid($0) }
                guard segCoords.count >= 2 else { return nil }
                return MLNPolylineFeature(coordinates: &segCoords, count: UInt(segCoords.count))
            }()
            var addedNewLayer = false
            if let existingLegSrc = style.source(withIdentifier: "shiori-ov-step-focus-leg-src") as? MLNShapeSource {
                existingLegSrc.shape = focusLegShape
            } else if let legShape = focusLegShape {
                let legSrc = MLNShapeSource(identifier: "shiori-ov-step-focus-leg-src", shape: legShape, options: nil)
                style.addSource(legSrc)

                let legCasing = MLNLineStyleLayer(identifier: "shiori-ov-step-focus-leg-casing", source: legSrc)
                legCasing.lineColor = NSExpression(forConstantValue: UIColor.white.withAlphaComponent(0.95))
                legCasing.lineWidth = NSExpression(forConstantValue: NSNumber(value: 12.0))
                legCasing.lineCap = NSExpression(forConstantValue: "round")
                legCasing.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(legCasing)

                let legCore = MLNLineStyleLayer(identifier: "shiori-ov-step-focus-leg", source: legSrc)
                legCore.lineColor = NSExpression(forConstantValue: UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1.0))
                legCore.lineWidth = NSExpression(forConstantValue: NSNumber(value: 7.5))
                legCore.lineCap = NSExpression(forConstantValue: "round")
                legCore.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(legCore)
                addedNewLayer = true
            }

            // 2. Junction Node Dots (`shiori-ov-step-nodes-layer`)
            let nodeFeatures: [MLNPointFeature] = visibleSteps.compactMap { step in
                guard CLLocationCoordinate2DIsValid(step.coordinate) else { return nil }
                let f = MLNPointFeature()
                f.coordinate = step.coordinate
                f.attributes = ["step_id": step.id.uuidString]
                return f
            }
            let nodeCollection = MLNShapeCollectionFeature(shapes: nodeFeatures)
            if let existingNodesSrc = style.source(withIdentifier: "shiori-ov-step-nodes-src") as? MLNShapeSource {
                existingNodesSrc.shape = nodeCollection
            } else if !nodeFeatures.isEmpty {
                let nodesSrc = MLNShapeSource(identifier: "shiori-ov-step-nodes-src", shape: nodeCollection, options: nil)
                style.addSource(nodesSrc)

                let nodesLayer = MLNCircleStyleLayer(identifier: "shiori-ov-step-nodes-layer", source: nodesSrc)
                nodesLayer.circleRadius = NSExpression(forConstantValue: NSNumber(value: 4.5))
                nodesLayer.circleColor = NSExpression(forConstantValue: UIColor.white)
                nodesLayer.circleStrokeColor = NSExpression(forConstantValue: UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 0.95))
                nodesLayer.circleStrokeWidth = NSExpression(forConstantValue: NSNumber(value: 2.0))
                nodesLayer.circlePitchAlignment = NSExpression(forConstantValue: "map")
                style.addLayer(nodesLayer)
                addedNewLayer = true
            }

            // 3. Roadside Maneuver Badges (`shiori-ov-step-badges-layer`) — non-focused steps, auto collision avoidance!
            let badgeFeatures: [MLNPointFeature] = visibleSteps.compactMap { step in
                guard step.id != focusedStep?.id, CLLocationCoordinate2DIsValid(step.coordinate) else { return nil }
                let f = MLNPointFeature()
                f.coordinate = step.coordinate
                f.attributes = [
                    "step_id": step.id.uuidString,
                    "icon_name": Self.maneuverBadgeImageName(for: step.maneuver, isDark: parent.isDarkMap, isFocused: false)
                ]
                return f
            }
            let badgeCollection = MLNShapeCollectionFeature(shapes: badgeFeatures)
            if let existingBadgeSrc = style.source(withIdentifier: "shiori-ov-step-badges-src") as? MLNShapeSource {
                existingBadgeSrc.shape = badgeCollection
            } else if !badgeFeatures.isEmpty {
                let badgeSrc = MLNShapeSource(identifier: "shiori-ov-step-badges-src", shape: badgeCollection, options: nil)
                style.addSource(badgeSrc)

                let badgeLayer = MLNSymbolStyleLayer(identifier: "shiori-ov-step-badges-layer", source: badgeSrc)
                badgeLayer.iconImageName = NSExpression(forKeyPath: "icon_name")
                badgeLayer.iconAnchor = NSExpression(forConstantValue: "center")
                badgeLayer.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 18, dy: -16)))
                badgeLayer.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
                badgeLayer.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
                badgeLayer.iconScale = NSExpression(forConstantValue: NSNumber(value: 0.92))
                badgeLayer.iconAllowsOverlap = NSExpression(forConstantValue: NSNumber(value: false))
                badgeLayer.iconIgnoresPlacement = NSExpression(forConstantValue: NSNumber(value: false))
                style.addLayer(badgeLayer)
                addedNewLayer = true
            }

            // 4. Dedicated Top-Level Focused Step Highlight (`shiori-ov-step-focused-halo` + `shiori-ov-step-focused-layer`)
            let focusedFeatures: [MLNPointFeature] = {
                guard let fs = focusedStep, CLLocationCoordinate2DIsValid(fs.coordinate) else { return [] }
                let f = MLNPointFeature()
                f.coordinate = fs.coordinate
                f.attributes = [
                    "step_id": fs.id.uuidString,
                    "icon_name": Self.maneuverBadgeImageName(for: fs.maneuver, isDark: parent.isDarkMap, isFocused: true),
                    "label": Self.shortFocusedStepLabel(for: fs, language: parent.appLanguage)
                ]
                return [f]
            }()
            let focusedCollection = MLNShapeCollectionFeature(shapes: focusedFeatures)
            if let existingFocusedSrc = style.source(withIdentifier: "shiori-ov-step-focused-src") as? MLNShapeSource {
                existingFocusedSrc.shape = focusedCollection
            } else if !focusedFeatures.isEmpty {
                let focusedSrc = MLNShapeSource(identifier: "shiori-ov-step-focused-src", shape: focusedCollection, options: nil)
                style.addSource(focusedSrc)

                let focusedHalo = MLNCircleStyleLayer(identifier: "shiori-ov-step-focused-halo", source: focusedSrc)
                focusedHalo.circleRadius = NSExpression(forConstantValue: NSNumber(value: 13.0))
                focusedHalo.circleColor = NSExpression(forConstantValue: UIColor.systemBlue.withAlphaComponent(0.22))
                focusedHalo.circleStrokeColor = NSExpression(forConstantValue: UIColor.systemBlue.withAlphaComponent(0.90))
                focusedHalo.circleStrokeWidth = NSExpression(forConstantValue: NSNumber(value: 2.2))
                focusedHalo.circlePitchAlignment = NSExpression(forConstantValue: "viewport")
                style.addLayer(focusedHalo)

                let focusedLayer = MLNSymbolStyleLayer(identifier: "shiori-ov-step-focused-layer", source: focusedSrc)
                focusedLayer.iconImageName = NSExpression(forKeyPath: "icon_name")
                focusedLayer.iconAnchor = NSExpression(forConstantValue: "center")
                focusedLayer.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -22)))
                focusedLayer.iconScale = NSExpression(forConstantValue: NSNumber(value: 1.0))
                focusedLayer.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
                focusedLayer.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
                focusedLayer.iconAllowsOverlap = NSExpression(forConstantValue: NSNumber(value: true))
                focusedLayer.iconIgnoresPlacement = NSExpression(forConstantValue: NSNumber(value: true))
                focusedLayer.text = NSExpression(forKeyPath: "label")
                focusedLayer.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
                focusedLayer.textFontSize = NSExpression(forConstantValue: NSNumber(value: 12.5))
                focusedLayer.textAnchor = NSExpression(forConstantValue: "top")
                focusedLayer.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.55)))
                focusedLayer.maximumTextWidth = NSExpression(forConstantValue: NSNumber(value: 12.0))
                focusedLayer.textColor = NSExpression(forConstantValue: parent.isDarkMap ? UIColor.white : UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1.0))
                focusedLayer.textHaloColor = NSExpression(forConstantValue: parent.isDarkMap ? UIColor(red: 0.06, green: 0.11, blue: 0.22, alpha: 0.94) : UIColor.white.withAlphaComponent(0.96))
                focusedLayer.textHaloWidth = NSExpression(forConstantValue: NSNumber(value: 2.0))
                focusedLayer.textAllowsOverlap = NSExpression(forConstantValue: NSNumber(value: true))
                focusedLayer.textIgnoresPlacement = NSExpression(forConstantValue: NSNumber(value: true))
                style.addLayer(focusedLayer)
                addedNewLayer = true
            }

            if addedNewLayer {
                enforceOverlayZOrder(in: style)
            }
        }

        // DEF-10b + Bug #18 + New Req #8 Fix: Sync route, destination pin, cameras, & smooth vehicle puck!
        func syncOverlaysIfNeeded(on mapView: MLNMapView, force: Bool = false) {
            guard let style = mapView.style else { return }

            let activePuckCoord = hasInitialPosition ? displayedCoordinate : parent.userCoordinate
            // 1. Live Trimmed Active Route Polyline
            updateRouteOverlay(on: mapView, puckCoordinate: activePuckCoord, force: force)

            // 1a. Turn-by-Turn Roadside Maneuver Nodes, Badges & Focused Step Highlight
            updateRouteStepOverlays(on: mapView, force: force)

            // 1b. New Req #2: Navigation Destination Pin Icon on MapLibre
            let effectiveDest: CLLocationCoordinate2D? = {
                if let d = parent.destinationCoordinate, CLLocationCoordinate2DIsValid(d) {
                    return d
                }
                if parent.activeRouteID != nil, let last = parent.activeRouteCoordinates.last, CLLocationCoordinate2DIsValid(last) {
                    return last
                }
                return nil
            }()
            let destChanged = (renderedDestinationLat != effectiveDest?.latitude) ||
                              (renderedDestinationLon != effectiveDest?.longitude)
            if force || destChanged {
                renderedDestinationLat = effectiveDest?.latitude
                renderedDestinationLon = effectiveDest?.longitude

                let destShape: MLNShape? = effectiveDest.map { coord in
                    let f = MLNPointFeature()
                    f.coordinate = coord
                    if let t = parent.destinationTitle, !t.isEmpty {
                        f.attributes = ["title": t]
                    }
                    return f
                }

                if let existingDestSrc = style.source(withIdentifier: "shiori-ov-dest-src") as? MLNShapeSource {
                    existingDestSrc.shape = destShape
                } else if let shape = destShape {
                    let destSrc = MLNShapeSource(identifier: "shiori-ov-dest-src", shape: shape, options: nil)
                    style.addSource(destSrc)

                    let destLayer = MLNSymbolStyleLayer(identifier: "shiori-ov-dest-layer", source: destSrc)
                    destLayer.iconImageName = NSExpression(forConstantValue: "shiori-icon-destination")
                    destLayer.iconAnchor = NSExpression(forConstantValue: "bottom")
                    destLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
                    destLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
                    style.addLayer(destLayer)
                    enforceOverlayZOrder(in: style)
                }
            }

            // 1b-2. Final Arrival Dashed Connector (road-snapped route endpoint -> raw building destination pin)
            let arrivalConnectorEndpoints: (CLLocationCoordinate2D, CLLocationCoordinate2D)? = {
                guard parent.activeRouteID != nil,
                      (parent.isActiveNavigation || parent.isRoutePreviewMode),
                      let rawDest = parent.destinationCoordinate,
                      CLLocationCoordinate2DIsValid(rawDest) else {
                    return nil
                }
                let snapEnd: CLLocationCoordinate2D? = {
                    if let snapped = parent.snappedDestinationCoordinate, CLLocationCoordinate2DIsValid(snapped) {
                        return snapped
                    }
                    if let last = parent.activeRouteCoordinates.last, CLLocationCoordinate2DIsValid(last) {
                        return last
                    }
                    return nil
                }()
                guard let endCoord = snapEnd else { return nil }
                let gapMeters = Self.planarDistanceMeters(endCoord, rawDest)
                guard gapMeters >= 3.0 && gapMeters <= 200.0 else { return nil }
                return (endCoord, rawDest)
            }()
            let arrivalConnSig: Int = {
                var h = Hasher()
                h.combine(parent.activeRouteID)
                h.combine(parent.isDarkMap)
                if let (s, d) = arrivalConnectorEndpoints {
                    h.combine(Int((s.latitude * 1_000_000.0).rounded()))
                    h.combine(Int((s.longitude * 1_000_000.0).rounded()))
                    h.combine(Int((d.latitude * 1_000_000.0).rounded()))
                    h.combine(Int((d.longitude * 1_000_000.0).rounded()))
                } else {
                    h.combine(0)
                }
                return h.finalize()
            }()
            if force || arrivalConnSig != renderedArrivalConnectorSignature {
                let darkChanged = (renderedArrivalConnectorDarkMap != parent.isDarkMap)
                renderedArrivalConnectorSignature = arrivalConnSig
                renderedArrivalConnectorDarkMap = parent.isDarkMap
                var connShapes: [MLNPolylineFeature] = []
                if let (s, d) = arrivalConnectorEndpoints {
                    var pts = [s, d]
                    connShapes.append(MLNPolylineFeature(coordinates: &pts, count: 2))
                }
                let connCol = MLNShapeCollectionFeature(shapes: connShapes)
                if let existingConnSrc = style.source(withIdentifier: "shiori-ov-arrival-connector-src") as? MLNShapeSource {
                    existingConnSrc.shape = connCol
                    if darkChanged,
                       let lineLayer = style.layer(withIdentifier: "shiori-ov-arrival-connector-line") as? MLNLineStyleLayer {
                        lineLayer.lineColor = NSExpression(forConstantValue: parent.isDarkMap
                            ? UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.95)
                            : UIColor(red: 0.14, green: 0.39, blue: 0.92, alpha: 0.92))
                    }
                } else if !connShapes.isEmpty {
                    let connSrc = MLNShapeSource(identifier: "shiori-ov-arrival-connector-src", shape: connCol, options: nil)
                    style.addSource(connSrc)

                    let lineLayer = MLNLineStyleLayer(identifier: "shiori-ov-arrival-connector-line", source: connSrc)
                    lineLayer.lineColor = NSExpression(forConstantValue: parent.isDarkMap
                        ? UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.95)
                        : UIColor(red: 0.14, green: 0.39, blue: 0.92, alpha: 0.92))
                    lineLayer.lineWidth = NSExpression(forConstantValue: NSNumber(value: 3.4))
                    lineLayer.lineCap = NSExpression(forConstantValue: "round")
                    lineLayer.lineDashPattern = NSExpression(forConstantValue: [NSNumber(value: 2.2), NSNumber(value: 1.8)])
                    style.addLayer(lineLayer)
                    enforceOverlayZOrder(in: style)
                }
            }

            // 1c. Req #50 (v1.0.24): Numbered Waypoint Pin Icons on MapLibre
            let wpSig = parent.waypointCoordinates.reduce(parent.waypointCoordinates.count) { acc, c in
                guard CLLocationCoordinate2DIsValid(c), c.latitude.isFinite, c.longitude.isFinite else {
                    return acc &* 31
                }
                let latKey = Int((c.latitude * 100_000.0).rounded())
                let lonKey = Int((c.longitude * 100_000.0).rounded())
                return acc &* 31 &+ latKey &+ lonKey
            }
            if force || wpSig != renderedWaypointSignature {
                renderedWaypointSignature = wpSig
                let wpFeatures: [MLNPointFeature] = parent.waypointCoordinates.enumerated().map { idx, coord in
                    let f = MLNPointFeature()
                    f.coordinate = coord
                    f.attributes = ["icon_name": "shiori-icon-waypoint-\(min(9, idx + 1))"]
                    return f
                }
                let wpCollection = MLNShapeCollectionFeature(shapes: wpFeatures)
                if let existingWpSrc = style.source(withIdentifier: "shiori-ov-waypoints-src") as? MLNShapeSource {
                    existingWpSrc.shape = wpCollection
                } else if !wpFeatures.isEmpty {
                    let wpSrc = MLNShapeSource(identifier: "shiori-ov-waypoints-src", shape: wpCollection, options: nil)
                    style.addSource(wpSrc)

                    let wpLayer = MLNSymbolStyleLayer(identifier: "shiori-ov-waypoints-layer", source: wpSrc)
                    wpLayer.iconImageName = NSExpression(forKeyPath: "icon_name")
                    wpLayer.iconAnchor = NSExpression(forConstantValue: "bottom")
                    wpLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
                    wpLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
                    style.addLayer(wpLayer)
                    enforceOverlayZOrder(in: style)
                }
            }

            // 1d. Wave 2 + v3.5.15 Spatial Parking P-Badge Overlay Layer (switches seamlessly to active Explore lots!)
            let activeExplore = (parent.parkingExploreState?.isActive == true) ? parent.parkingExploreState : nil
            let effectiveParkingLots = activeExplore?.lots ?? parent.visibleParkingLots
            let exploreFocusedID = activeExplore?.focusedLotID
            let parkSig = effectiveParkingLots.reduce((activeExplore != nil ? 1 : 0) &* 31 &+ effectiveParkingLots.count) { acc, lot in
                acc &* 31 &+ Int(truncatingIfNeeded: lot.id) &+ Int(lot.heavyMotoTier.rawValue)
            } &* 31 &+ Int(truncatingIfNeeded: exploreFocusedID ?? -1)
            if force || parkSig != renderedParkingSignature || renderedParkingExploreWasActive != (activeExplore != nil) {
                renderedParkingSignature = parkSig
                renderedParkingExploreWasActive = (activeExplore != nil)
                let parkFeatures: [MLNPointFeature] = effectiveParkingLots.compactMap { lot in
                    if let fid = exploreFocusedID, lot.id == fid {
                        return nil // Rendered prominently on top in `shiori-ov-parking-focused-layer`
                    }
                    let f = MLNPointFeature()
                    f.coordinate = lot.coordinate
                    let iconImg: String = {
                        if lot.heavyMotoTier == .cautionMechanical || lot.isMechanical {
                            return "shiori-icon-parking-caution"
                        }
                        if lot.heavyMotoTier == .dedicated {
                            return "shiori-icon-parking-bigbike"
                        }
                        if lot.supports(.scooter) && !lot.supports(.car) {
                            return "shiori-icon-parking-scooter"
                        }
                        return "shiori-icon-parking-car"
                    }()
                    f.attributes = [
                        "parking_id": NSNumber(value: lot.id),
                        "icon_name": iconImg
                    ]
                    return f
                }
                let parkCollection = MLNShapeCollectionFeature(shapes: parkFeatures)
                if let existingParkSrc = style.source(withIdentifier: "shiori-ov-parking-src") as? MLNShapeSource {
                    existingParkSrc.shape = parkCollection
                    if let parkLayer = style.layer(withIdentifier: "shiori-ov-parking-layer") as? MLNSymbolStyleLayer {
                        parkLayer.minimumZoomLevel = (activeExplore != nil) ? 9.0 : 13.5
                        parkLayer.iconScale = NSExpression(forConstantValue: (activeExplore != nil) ? 0.96 : 0.90)
                        parkLayer.iconAllowsOverlap = NSExpression(forConstantValue: activeExplore != nil)
                    }
                } else if !parkFeatures.isEmpty {
                    let parkSrc = MLNShapeSource(identifier: "shiori-ov-parking-src", shape: parkCollection, options: nil)
                    style.addSource(parkSrc)

                    let parkLayer = MLNSymbolStyleLayer(identifier: "shiori-ov-parking-layer", source: parkSrc)
                    parkLayer.iconImageName = NSExpression(forKeyPath: "icon_name")
                    parkLayer.iconAnchor = NSExpression(forConstantValue: "center")
                    parkLayer.iconScale = NSExpression(forConstantValue: (activeExplore != nil) ? 0.96 : 0.90)
                    parkLayer.iconAllowsOverlap = NSExpression(forConstantValue: activeExplore != nil)
                    parkLayer.iconIgnoresPlacement = NSExpression(forConstantValue: false)
                    parkLayer.minimumZoomLevel = (activeExplore != nil) ? 9.0 : 13.5
                    style.addLayer(parkLayer)
                    enforceOverlayZOrder(in: style)
                }
            }

            // 1e. v3.5.15 Spatial Parking Explore Overlays (Landmark/Anchor Pin + Selected Parking Highlight + Dashed Distance Connector)
            let exploreOverlaySig: Int = {
                var h = Hasher()
                h.combine(activeExplore != nil)
                if let ex = activeExplore {
                    h.combine(Int((ex.anchorCoordinate.latitude * 100_000).rounded()))
                    h.combine(Int((ex.anchorCoordinate.longitude * 100_000).rounded()))
                    h.combine(ex.anchorTitle)
                    h.combine(ex.anchorKind.rawValue)
                    h.combine(ex.focusedLotID ?? -1)
                    h.combine(ex.focusedLotDistanceText)
                } else if let pending = parent.pendingPlacePinCoordinate, CLLocationCoordinate2DIsValid(pending) {
                    h.combine(Int((pending.latitude * 100_000).rounded()))
                    h.combine(Int((pending.longitude * 100_000).rounded()))
                    h.combine(parent.pendingPlacePinTitle ?? "")
                }
                h.combine(parent.isDarkMap)
                return h.finalize()
            }()
            if force || exploreOverlaySig != renderedParkingExploreSignature {
                renderedParkingExploreSignature = exploreOverlaySig
                var addedExploreLayer = false

                // A. Search Anchor Pin (Landmark in Parking Explore OR Pending Long-Press/Search Pin during nav)
                var anchorPinFeatures: [MLNPointFeature] = []
                var anchorHaloFeatures: [MLNPointFeature] = []
                if let ex = activeExplore, CLLocationCoordinate2DIsValid(ex.anchorCoordinate) {
                    let haloPt = MLNPointFeature()
                    haloPt.coordinate = ex.anchorCoordinate
                    anchorHaloFeatures.append(haloPt)
                    // Draw anchor teardrop pin + label for searched landmarks (or destination if no dest pin is already drawn)
                    let showTeardrop = (ex.anchorKind == .landmark) || (ex.anchorKind == .destination && effectiveDest == nil)
                    if showTeardrop {
                        let pinPt = MLNPointFeature()
                        pinPt.coordinate = ex.anchorCoordinate
                        let clipped = ex.anchorTitle.count > 14 ? String(ex.anchorTitle.prefix(14)) + "…" : ex.anchorTitle
                        pinPt.attributes = ["label": clipped]
                        anchorPinFeatures.append(pinPt)
                    }
                } else if let pending = parent.pendingPlacePinCoordinate, CLLocationCoordinate2DIsValid(pending) {
                    let haloPt = MLNPointFeature()
                    haloPt.coordinate = pending
                    anchorHaloFeatures.append(haloPt)
                    let pinPt = MLNPointFeature()
                    pinPt.coordinate = pending
                    let rawTitle = parent.pendingPlacePinTitle ?? ""
                    let clipped = rawTitle.count > 14 ? String(rawTitle.prefix(14)) + "…" : rawTitle
                    pinPt.attributes = ["label": clipped]
                    anchorPinFeatures.append(pinPt)
                }

                let haloCol = MLNShapeCollectionFeature(shapes: anchorHaloFeatures)
                if let src = style.source(withIdentifier: "shiori-ov-search-anchor-halo-src") as? MLNShapeSource {
                    src.shape = haloCol
                } else if !anchorHaloFeatures.isEmpty {
                    let src = MLNShapeSource(identifier: "shiori-ov-search-anchor-halo-src", shape: haloCol, options: nil)
                    style.addSource(src)
                    let haloLayer = MLNCircleStyleLayer(identifier: "shiori-ov-search-anchor-halo", source: src)
                    haloLayer.circleRadius = NSExpression(forConstantValue: NSNumber(value: 18.0))
                    haloLayer.circleColor = NSExpression(forConstantValue: UIColor(red: 0.31, green: 0.27, blue: 0.90, alpha: 0.20))
                    haloLayer.circleStrokeColor = NSExpression(forConstantValue: UIColor(red: 0.31, green: 0.27, blue: 0.90, alpha: 0.85))
                    haloLayer.circleStrokeWidth = NSExpression(forConstantValue: NSNumber(value: 2.0))
                    haloLayer.circlePitchAlignment = NSExpression(forConstantValue: "viewport")
                    style.addLayer(haloLayer)
                    addedExploreLayer = true
                }

                let anchorCol = MLNShapeCollectionFeature(shapes: anchorPinFeatures)
                if let src = style.source(withIdentifier: "shiori-ov-search-anchor-src") as? MLNShapeSource {
                    src.shape = anchorCol
                } else if !anchorPinFeatures.isEmpty {
                    let src = MLNShapeSource(identifier: "shiori-ov-search-anchor-src", shape: anchorCol, options: nil)
                    style.addSource(src)
                    let layer = MLNSymbolStyleLayer(identifier: "shiori-ov-search-anchor-layer", source: src)
                    layer.iconImageName = NSExpression(forConstantValue: "shiori-icon-search-anchor")
                    layer.iconAnchor = NSExpression(forConstantValue: "bottom")
                    layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
                    layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
                    layer.text = NSExpression(forKeyPath: "label")
                    layer.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
                    layer.textFontSize = NSExpression(forConstantValue: NSNumber(value: 12.5))
                    layer.textAnchor = NSExpression(forConstantValue: "top")
                    layer.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 0.35)))
                    layer.maximumTextWidth = NSExpression(forConstantValue: NSNumber(value: 12.0))
                    layer.textColor = NSExpression(forConstantValue: parent.isDarkMap ? UIColor.white : UIColor(red: 0.14, green: 0.10, blue: 0.42, alpha: 1.0))
                    layer.textHaloColor = NSExpression(forConstantValue: parent.isDarkMap ? UIColor(red: 0.12, green: 0.10, blue: 0.28, alpha: 0.94) : UIColor.white.withAlphaComponent(0.96))
                    layer.textHaloWidth = NSExpression(forConstantValue: NSNumber(value: 2.2))
                    layer.textAllowsOverlap = NSExpression(forConstantValue: true)
                    layer.textIgnoresPlacement = NSExpression(forConstantValue: true)
                    style.addLayer(layer)
                    addedExploreLayer = true
                }

                // B. Focused Parking Lot Highlight + Dashed Walking Connector + Midpoint Distance Pill
                let focusedLot: SHParkingLotItem? = {
                    guard let ex = activeExplore, let fid = ex.focusedLotID else { return nil }
                    return ex.lots.first(where: { $0.id == fid })
                }()

                var focusedFeatures: [MLNPointFeature] = []
                var connectorLineShapes: [MLNPolylineFeature] = []
                var connectorLabelFeatures: [MLNPointFeature] = []

                if let ex = activeExplore, let lot = focusedLot, CLLocationCoordinate2DIsValid(lot.coordinate) {
                    let fp = MLNPointFeature()
                    fp.coordinate = lot.coordinate
                    let clippedName = lot.name.count > 12 ? String(lot.name.prefix(12)) + "…" : lot.name
                    fp.attributes = [
                        "parking_id": NSNumber(value: lot.id),
                        "label": clippedName
                    ]
                    focusedFeatures.append(fp)

                    if CLLocationCoordinate2DIsValid(ex.anchorCoordinate),
                       Self.planarDistanceMeters(ex.anchorCoordinate, lot.coordinate) >= 12.0 {
                        var lineCoords = [ex.anchorCoordinate, lot.coordinate]
                        connectorLineShapes.append(MLNPolylineFeature(coordinates: &lineCoords, count: 2))

                        if !ex.focusedLotDistanceText.isEmpty {
                            let midPt = MLNPointFeature()
                            midPt.coordinate = CLLocationCoordinate2D(
                                latitude: (ex.anchorCoordinate.latitude + lot.coordinate.latitude) * 0.5,
                                longitude: (ex.anchorCoordinate.longitude + lot.coordinate.longitude) * 0.5
                            )
                            midPt.attributes = ["label": ex.focusedLotDistanceText]
                            connectorLabelFeatures.append(midPt)
                        }
                    }
                }

                let focusedCol = MLNShapeCollectionFeature(shapes: focusedFeatures)
                if let src = style.source(withIdentifier: "shiori-ov-parking-focused-src") as? MLNShapeSource {
                    src.shape = focusedCol
                } else if !focusedFeatures.isEmpty {
                    let src = MLNShapeSource(identifier: "shiori-ov-parking-focused-src", shape: focusedCol, options: nil)
                    style.addSource(src)

                    let fHalo = MLNCircleStyleLayer(identifier: "shiori-ov-parking-focused-halo", source: src)
                    fHalo.circleRadius = NSExpression(forConstantValue: NSNumber(value: 22.0))
                    fHalo.circleColor = NSExpression(forConstantValue: UIColor.systemBlue.withAlphaComponent(0.24))
                    fHalo.circleStrokeColor = NSExpression(forConstantValue: UIColor.systemBlue.withAlphaComponent(0.92))
                    fHalo.circleStrokeWidth = NSExpression(forConstantValue: NSNumber(value: 2.2))
                    fHalo.circlePitchAlignment = NSExpression(forConstantValue: "viewport")
                    style.addLayer(fHalo)

                    let fLayer = MLNSymbolStyleLayer(identifier: "shiori-ov-parking-focused-layer", source: src)
                    fLayer.iconImageName = NSExpression(forConstantValue: "shiori-icon-parking-selected")
                    fLayer.iconAnchor = NSExpression(forConstantValue: "center")
                    fLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
                    fLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
                    fLayer.text = NSExpression(forKeyPath: "label")
                    fLayer.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
                    fLayer.textFontSize = NSExpression(forConstantValue: NSNumber(value: 12.0))
                    fLayer.textAnchor = NSExpression(forConstantValue: "top")
                    fLayer.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.55)))
                    fLayer.maximumTextWidth = NSExpression(forConstantValue: NSNumber(value: 12.0))
                    fLayer.textColor = NSExpression(forConstantValue: parent.isDarkMap ? UIColor.white : UIColor(red: 0.04, green: 0.20, blue: 0.56, alpha: 1.0))
                    fLayer.textHaloColor = NSExpression(forConstantValue: parent.isDarkMap ? UIColor(red: 0.06, green: 0.14, blue: 0.30, alpha: 0.94) : UIColor.white.withAlphaComponent(0.96))
                    fLayer.textHaloWidth = NSExpression(forConstantValue: NSNumber(value: 2.2))
                    fLayer.textAllowsOverlap = NSExpression(forConstantValue: true)
                    fLayer.textIgnoresPlacement = NSExpression(forConstantValue: true)
                    style.addLayer(fLayer)
                    addedExploreLayer = true
                }

                let connCol = MLNShapeCollectionFeature(shapes: connectorLineShapes)
                if let src = style.source(withIdentifier: "shiori-ov-parking-connector-src") as? MLNShapeSource {
                    src.shape = connCol
                } else if !connectorLineShapes.isEmpty {
                    let src = MLNShapeSource(identifier: "shiori-ov-parking-connector-src", shape: connCol, options: nil)
                    style.addSource(src)

                    let lineLayer = MLNLineStyleLayer(identifier: "shiori-ov-parking-connector-line", source: src)
                    lineLayer.lineColor = NSExpression(forConstantValue: parent.isDarkMap
                        ? UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.95)
                        : UIColor(red: 0.14, green: 0.39, blue: 0.92, alpha: 0.92))
                    lineLayer.lineWidth = NSExpression(forConstantValue: NSNumber(value: 3.4))
                    lineLayer.lineCap = NSExpression(forConstantValue: "round")
                    lineLayer.lineDashPattern = NSExpression(forConstantValue: [NSNumber(value: 2.2), NSNumber(value: 1.8)])
                    style.addLayer(lineLayer)
                    addedExploreLayer = true
                }

                let connLabelCol = MLNShapeCollectionFeature(shapes: connectorLabelFeatures)
                if let src = style.source(withIdentifier: "shiori-ov-parking-connector-label-src") as? MLNShapeSource {
                    src.shape = connLabelCol
                } else if !connectorLabelFeatures.isEmpty {
                    let src = MLNShapeSource(identifier: "shiori-ov-parking-connector-label-src", shape: connLabelCol, options: nil)
                    style.addSource(src)

                    let labelLayer = MLNSymbolStyleLayer(identifier: "shiori-ov-parking-connector-label-layer", source: src)
                    labelLayer.text = NSExpression(forKeyPath: "label")
                    labelLayer.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
                    labelLayer.textFontSize = NSExpression(forConstantValue: NSNumber(value: 12.5))
                    labelLayer.textAnchor = NSExpression(forConstantValue: "center")
                    labelLayer.textColor = NSExpression(forConstantValue: parent.isDarkMap
                        ? UIColor(red: 0.75, green: 0.93, blue: 1.0, alpha: 1.0)
                        : UIColor(red: 0.08, green: 0.26, blue: 0.72, alpha: 1.0))
                    labelLayer.textHaloColor = NSExpression(forConstantValue: parent.isDarkMap
                        ? UIColor(red: 0.05, green: 0.09, blue: 0.18, alpha: 0.96)
                        : UIColor.white.withAlphaComponent(0.98))
                    labelLayer.textHaloWidth = NSExpression(forConstantValue: NSNumber(value: 2.6))
                    labelLayer.textAllowsOverlap = NSExpression(forConstantValue: true)
                    labelLayer.textIgnoresPlacement = NSExpression(forConstantValue: true)
                    style.addLayer(labelLayer)
                    addedExploreLayer = true
                }

                if addedExploreLayer {
                    enforceOverlayZOrder(in: style)
                }
            }

            // 2. Item #5 (v1.0.20): Pixel-Exact Concentric 3-Wave Water Ripples + Centered Icon on the EXACT same source!
            // Uses `alert.displayCoordinate` so merged AI enforcement markers keep ripples pixel-concentric with the single map icon.
            let camIDs = parent.approachingCameras.map(\.id)
            if force || camIDs != renderedCameraIDs {
                renderedCameraIDs = camIDs
                var seenAIDisplayCoords: [CLLocationCoordinate2D] = []
                let features: [MLNPointFeature] = parent.approachingCameras.compactMap { alert in
                    let targetCoord = alert.displayCoordinate
                    // Only dedup intersection-merged AI enforcement markers; NEVER merge or hide speed cameras!
                    if alert.cameraType == .aiEnforcement {
                        if seenAIDisplayCoords.contains(where: { Self.planarDistanceMeters($0, targetCoord) < 2.0 }) {
                            return nil
                        }
                        seenAIDisplayCoords.append(targetCoord)
                    }
                    let f = MLNPointFeature()
                    f.coordinate = targetCoord
                    let iconImg: String = {
                        switch alert.cameraType {
                        case .sectionStart, .sectionEnd: return "shiori-icon-camera-section"
                        case .redLight, .redLightSpeed, .aiEnforcement: return "shiori-icon-camera-redlight"
                        default: return "shiori-icon-camera-fixed"
                        }
                    }()
                    f.attributes = [
                        "camera_id": NSNumber(value: alert.id),
                        "camera_type": alert.cameraType.key,
                        "speed_limit": NSNumber(value: alert.speedLimitKmh),
                        "section_length": NSNumber(value: alert.sectionLengthMeters),
                        "road_name": alert.roadName,
                        "icon_name": iconImg
                    ]
                    return f
                }
                let rippleColor: UIColor = {
                    guard let first = parent.approachingCameras.first else { return .systemRed }
                    switch first.cameraType {
                    case .sectionStart, .sectionEnd: return .systemPurple
                    case .redLight, .redLightSpeed, .aiEnforcement: return .systemOrange
                    default: return .systemRed
                    }
                }()
                let collection = MLNShapeCollectionFeature(shapes: features)
                let rippleIDs = ["shiori-ov-cam-ripple-2", "shiori-ov-cam-ripple-1", "shiori-ov-cam-ripple-0"]
                if let camSrc = style.source(withIdentifier: "shiori-ov-cam-src") as? MLNShapeSource {
                    camSrc.shape = collection
                    for rid in rippleIDs {
                        if let layer = style.layer(withIdentifier: rid) as? MLNCircleStyleLayer {
                            layer.circleStrokeColor = NSExpression(forConstantValue: rippleColor)
                        }
                    }
                } else {
                    let camSrc = MLNShapeSource(identifier: "shiori-ov-cam-src", shape: collection, options: nil)
                    style.addSource(camSrc)

                    let zeroTransition = MLNTransition(duration: 0, delay: 0)
                    for rid in rippleIDs {
                        let ring = MLNCircleStyleLayer(identifier: rid, source: camSrc)
                        ring.circleRadius = NSExpression(forConstantValue: 14.0)
                        ring.circleColor = NSExpression(forConstantValue: UIColor.clear)
                        ring.circleOpacity = NSExpression(forConstantValue: 0.0)
                        ring.circleStrokeWidth = NSExpression(forConstantValue: 2.2)
                        ring.circleStrokeColor = NSExpression(forConstantValue: rippleColor)
                        ring.circleStrokeOpacity = NSExpression(forConstantValue: 0.0)
                        ring.circlePitchAlignment = NSExpression(forConstantValue: "viewport")
                        ring.circleRadiusTransition = zeroTransition
                        ring.circleStrokeWidthTransition = zeroTransition
                        ring.circleStrokeOpacityTransition = zeroTransition
                        style.addLayer(ring)
                    }

                    // Draw the approaching camera icon on the EXACT same source & coordinate above the 3 rings
                    // so the water ripples are mathematically guaranteed to be pixel-exact concentric circles!
                    let activeIcon = MLNSymbolStyleLayer(identifier: "shiori-ov-cam-active-icon", source: camSrc)
                    activeIcon.iconImageName = NSExpression(forKeyPath: "icon_name")
                    activeIcon.iconAnchor = NSExpression(forConstantValue: "center")
                    activeIcon.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
                    activeIcon.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
                    activeIcon.iconScale = NSExpression(forConstantValue: 1.0)
                    activeIcon.iconAllowsOverlap = NSExpression(forConstantValue: true)
                    activeIcon.iconIgnoresPlacement = NSExpression(forConstantValue: true)
                    style.addLayer(activeIcon)

                    enforceOverlayZOrder(in: style)
                }
                if !parent.approachingCameras.isEmpty {
                    ensureDisplayLinkRunning()
                }
            }

            // 3. Snapped Smooth Directional Vehicle Location Puck
            if force || !hasInitialPosition {
                let activePuckHdg = hasInitialPosition ? displayedHeading : parent.userHeading
                updatePuckOverlay(on: mapView, coordinate: activePuckCoord, heading: activePuckHdg)
            }
            if force {
                enforceOverlayZOrder(in: style)
            }
        }

        @objc func handleMapTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let mapView = recognizer.view as? MLNMapView else {
                return
            }
            let pt = recognizer.location(in: mapView)
            if let callback = parent.onSelectEnforcement {
                let hitRect = CGRect(x: pt.x - 16, y: pt.y - 16, width: 32, height: 32)
                let features = mapView.visibleFeatures(
                    in: hitRect,
                    styleLayerIdentifiers: Set(["shiori-ov-cam-active-icon", "speed-cameras-symbol"])
                )
                if let feature = features.first {
                    let attrs = feature.attributes
                    let camID = (attrs["camera_id"] as? NSNumber)?.int32Value ?? 0
                    let tappedType = SHCameraType(key: (attrs["camera_type"] as? String) ?? "")
                    let limit = (attrs["speed_limit"] as? NSNumber)?.intValue ?? 0
                    let zoneLen = (attrs["section_length"] as? NSNumber)?.intValue ?? 0
                    let road = (attrs["road_name"] as? String) ?? ""
                    let coord = feature.coordinate
                    let matchedAlert = parent.approachingCameras.first { alert in
                        (camID != 0 && alert.id == camID) ||
                        Self.planarDistanceMeters(alert.displayCoordinate, coord) <= 25.0 ||
                        Self.planarDistanceMeters(alert.coordinate, coord) <= 25.0
                    }
                    let item = SHEnforcementDetailItem(
                        cameraID: matchedAlert?.id ?? camID,
                        cameraType: matchedAlert?.cameraType ?? tappedType,
                        speedLimitKmh: matchedAlert?.speedLimitKmh ?? limit,
                        sectionLengthMeters: matchedAlert?.sectionLengthMeters ?? zoneLen,
                        roadName: !(matchedAlert?.roadName.isEmpty ?? true) ? (matchedAlert?.roadName ?? road) : road,
                        distanceMeters: matchedAlert?.distanceMeters,
                        coordinate: matchedAlert?.coordinate ?? coord,
                        enforcementTags: matchedAlert?.enforcementTags ?? 0,
                        enforcementTagCount: matchedAlert?.enforcementTagCount ?? 0,
                        enforcementLabel: matchedAlert?.enforcementLabel ?? ""
                    )
                    callback(item)
                    return
                }

                // Fallback screen-space hit test for approaching camera alerts
                for alert in parent.approachingCameras {
                    let screenPt = mapView.convert(alert.displayCoordinate, toPointTo: mapView)
                    if hypot(screenPt.x - pt.x, screenPt.y - pt.y) <= 24.0 {
                        let item = SHEnforcementDetailItem(
                            cameraID: alert.id,
                            cameraType: alert.cameraType,
                            speedLimitKmh: alert.speedLimitKmh,
                            sectionLengthMeters: alert.sectionLengthMeters,
                            roadName: alert.roadName,
                            distanceMeters: alert.distanceMeters,
                            coordinate: alert.coordinate,
                            enforcementTags: alert.enforcementTags,
                            enforcementTagCount: alert.enforcementTagCount,
                            enforcementLabel: alert.enforcementLabel
                        )
                        callback(item)
                        return
                    }
                }
            }
            let isExploreActive = parent.parkingExploreState?.isActive == true
            let tappableParkingLots = isExploreActive ? (parent.parkingExploreState?.lots ?? []) : parent.visibleParkingLots
            if let parkingCallback = parent.onSelectParkingLot, !tappableParkingLots.isEmpty {
                let parkHitRect = CGRect(x: pt.x - 20, y: pt.y - 20, width: 40, height: 40)
                let parkFeatures = mapView.visibleFeatures(
                    in: parkHitRect,
                    styleLayerIdentifiers: Set(["shiori-ov-parking-focused-layer", "shiori-ov-parking-layer"])
                )
                if let feature = parkFeatures.first,
                   let pid = (feature.attributes["parking_id"] as? NSNumber)?.int64Value,
                   let lot = tappableParkingLots.first(where: { $0.id == pid }) {
                    parkingCallback(lot)
                    return
                }
                if isExploreActive || mapView.zoomLevel >= 13.5 {
                    var closest: (dist: CGFloat, lot: SHParkingLotItem)?
                    for lot in tappableParkingLots {
                        let screenPt = mapView.convert(lot.coordinate, toPointTo: mapView)
                        let d = hypot(screenPt.x - pt.x, screenPt.y - pt.y)
                        if d <= 24.0, closest == nil || d < closest!.dist {
                            closest = (d, lot)
                        }
                    }
                    if let hit = closest {
                        parkingCallback(hit.lot)
                        return
                    }
                }
            }
            // Priority 3: Turn-by-Turn Maneuver Markers (44x44pt hit rect + screen-space offset fallback)
            if let stepCallback = parent.onSelectRouteStep, !renderedDisplayedManeuverSteps.isEmpty {
                let stepHitRect = CGRect(x: pt.x - 22, y: pt.y - 22, width: 44, height: 44)
                let stepFeatures = mapView.visibleFeatures(
                    in: stepHitRect,
                    styleLayerIdentifiers: Set([
                        "shiori-ov-step-focused-layer",
                        "shiori-ov-step-badges-layer",
                        "shiori-ov-step-nodes-layer"
                    ])
                )
                if let feature = stepFeatures.first,
                   let idStr = feature.attributes["step_id"] as? String,
                   let stepUUID = UUID(uuidString: idStr) {
                    stepCallback(stepUUID)
                    return
                }
                // Screen-space fallback honoring badge offsets so tapping the floating badge or node dot always hits cleanly
                var closestStep: (dist: CGFloat, id: UUID)?
                for step in renderedDisplayedManeuverSteps where CLLocationCoordinate2DIsValid(step.coordinate) {
                    let nodePt = mapView.convert(step.coordinate, toPointTo: mapView)
                    let isFocused = (step.id == parent.focusedStepID)
                    let badgePt = isFocused
                        ? CGPoint(x: nodePt.x, y: nodePt.y - 22.0)
                        : CGPoint(x: nodePt.x + 18.0, y: nodePt.y - 16.0)
                    let d = min(hypot(nodePt.x - pt.x, nodePt.y - pt.y), hypot(badgePt.x - pt.x, badgePt.y - pt.y))
                    if d <= 24.0, closestStep == nil || d < closestStep!.dist {
                        closestStep = (d, step.id)
                    }
                }
                if let hit = closestStep {
                    stepCallback(hit.id)
                    return
                }
            }
            // Priority 4: Gray Alternative Route Polylines (Route Preview Mode only) -> switch route directly!
            if parent.isRoutePreviewMode,
               let altRouteCallback = parent.onSelectAlternativeRoute,
               !parent.alternativeRoutePolylines.isEmpty {
                let selectedHitRect = CGRect(x: pt.x - 10, y: pt.y - 10, width: 20, height: 20)
                let hitSelectedTrunk = !mapView.visibleFeatures(
                    in: selectedHitRect,
                    styleLayerIdentifiers: Set(["shiori-ov-route-core", "shiori-ov-route-far-core"])
                ).isEmpty
                if !hitSelectedTrunk {
                    let altHitRect = CGRect(x: pt.x - 18, y: pt.y - 18, width: 36, height: 36)
                    let altFeatures = mapView.visibleFeatures(
                        in: altHitRect,
                        styleLayerIdentifiers: Set(["shiori-ov-alt-routes-core", "shiori-ov-alt-routes-casing"])
                    )
                    if let feature = altFeatures.first,
                       let routeIDStr = feature.attributes["route_id"] as? String,
                       let routeUUID = UUID(uuidString: routeIDStr) {
                        altRouteCallback(routeUUID)
                        return
                    }
                }
            }
            // Req #65 (v1.0.29): Tapping empty map wakes / toggles auto-hidden HUD controls!
            parent.onMapTappedBackground?()
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began,
                  let mapView = recognizer.view as? MLNMapView else { return }
            let pt = recognizer.location(in: mapView)
            let coord = mapView.convert(pt, toCoordinateFrom: mapView)
            parent.onLongPressCoordinate?(coord)
        }

        // MARK: - Throttled Passive OSM 3D Building Extraction for SceneKit Junction View

        func extractJunctionBuildingsIfNeeded(on mapView: MLNMapView) {
            guard let query = parent.junctionBuildingQuery else {
                buildingFetchState.reset()
                return
            }
            guard mapView.bounds.width > 10,
                  mapView.bounds.height > 10 else {
                return
            }
            let now = CACurrentMediaTime()
            guard buildingFetchState.shouldQuery(
                junctionKey: query.junctionKey,
                zoomLevel: mapView.zoomLevel,
                now: now,
                styleLoaded: mapView.style != nil
            ) else {
                return
            }

            let features = mapView.visibleFeatures(
                in: mapView.bounds,
                styleLayerIdentifiers: Set(["buildings-3d", "buildings-3d-elevated"])
            )
            let extracted = Self.extractLocalBuildings(from: features, request: query)
            buildingFetchState.recordResult(
                junctionKey: query.junctionKey,
                zoomLevel: mapView.zoomLevel,
                extractedCount: extracted.count,
                now: now
            )

            guard !extracted.isEmpty, let callback = parent.onJunctionBuildingsExtracted else { return }
            let key = query.junctionKey
            // Defer out of SwiftUI's updateUIView pass to avoid modifying @Observable state mid-update
            Task { @MainActor in
                callback(key, extracted)
            }
        }

        private static func numericAttribute(_ raw: Any?) -> Float? {
            if let num = raw as? NSNumber { return num.floatValue }
            if let d = raw as? Double { return Float(d) }
            if let f = raw as? Float { return f }
            if let i = raw as? Int { return Float(i) }
            if let s = raw as? String, let d = Double(s) { return Float(d) }
            return nil
        }

        private static func extractLocalBuildings(
            from features: [any MLNFeature],
            request: SHJunctionBuildingQueryRequest
        ) -> [SHJunctionLocalBuilding] {
            guard !features.isEmpty,
                  request.centerLatitude.isFinite,
                  request.centerLongitude.isFinite,
                  request.approachHeadingDegrees.isFinite,
                  request.radiusMeters.isFinite else { return [] }
            struct GridKey: Hashable {
                let gx: Int
                let gy: Int
            }
            let maxDist = request.radiusMeters + 25.0
            let maxDistSq = maxDist * maxDist
            var seenCentroids: Set<GridKey> = []
            var candidates: [(distSq: Double, building: SHJunctionLocalBuilding)] = []
            candidates.reserveCapacity(min(features.count, 96))

            for feature in features {
                let rawHeight = numericAttribute(feature.attributes["height"]) ?? 10.0
                let rawMinHeight = numericAttribute(feature.attributes["min_height"]) ?? 0.0
                guard rawHeight.isFinite, rawHeight >= 3.0 else { continue }
                let clampedHeight = min(max(rawHeight, 3.0), 220.0)
                let clampedMinHeight = rawMinHeight.isFinite
                    ? min(max(rawMinHeight, 0.0), max(0.0, clampedHeight - 1.5))
                    : 0.0

                let polygons: [MLNPolygon]
                if let poly = feature as? MLNPolygonFeature {
                    polygons = [poly]
                } else if let multi = feature as? MLNMultiPolygonFeature {
                    polygons = multi.polygons
                } else {
                    continue
                }

                for poly in polygons {
                    let rawCount = poly.pointCount
                    guard rawCount >= 3, rawCount <= 100_000 else { continue }
                    let count = Int(rawCount)
                    guard UInt(bitPattern: poly.coordinates) != 0 else { continue }
                    let coordBuf = UnsafeBufferPointer(start: poly.coordinates, count: count)
                    var ring: [CGPoint] = []
                    ring.reserveCapacity(min(count, 24))

                    var minX: CGFloat = .greatestFiniteMagnitude
                    var maxX: CGFloat = -.greatestFiniteMagnitude
                    var minY: CGFloat = .greatestFiniteMagnitude
                    var maxY: CGFloat = -.greatestFiniteMagnitude

                    for idx in 0..<count {
                        let c = coordBuf[idx]
                        guard CLLocationCoordinate2DIsValid(c) else { continue }
                        let pt = SHJunction3DMath.projectToLocalMeters(
                            coordinate: c,
                            centerLat: request.centerLatitude,
                            centerLon: request.centerLongitude,
                            approachHeadingDeg: request.approachHeadingDegrees
                        )
                        guard pt.x.isFinite, pt.y.isFinite else { continue }
                        if pt.x < minX { minX = pt.x }
                        if pt.x > maxX { maxX = pt.x }
                        if pt.y < minY { minY = pt.y }
                        if pt.y > maxY { maxY = pt.y }
                        ring.append(pt)
                    }

                    // Drop redundant closing point if identical to opening point
                    if ring.count >= 2,
                       let first = ring.first,
                       let last = ring.last,
                       hypot(last.x - first.x, last.y - first.y) < 0.05 {
                        ring.removeLast()
                    }
                    guard ring.count >= 3 else { continue }

                    // Filter < 4m clutter footprints
                    let bboxW = maxX - minX
                    let bboxH = maxY - minY
                    guard max(bboxW, bboxH) >= 4.0 else { continue }

                    // Cap single ring vertex count to 24
                    if ring.count > 24 {
                        var decimated: [CGPoint] = []
                        decimated.reserveCapacity(24)
                        let step = Double(ring.count) / 24.0
                        for k in 0..<24 {
                            let srcIdx = min(ring.count - 1, Int((Double(k) * step).rounded(.down)))
                            decimated.append(ring[srcIdx])
                        }
                        ring = decimated
                    }

                    var sumX: CGFloat = 0
                    var sumY: CGFloat = 0
                    for p in ring {
                        sumX += p.x
                        sumY += p.y
                    }
                    let invCount = 1.0 / CGFloat(ring.count)
                    let centroid = CGPoint(x: sumX * invCount, y: sumY * invCount)
                    guard centroid.x.isFinite,
                          centroid.y.isFinite,
                          Swift.abs(centroid.x) < 1e6,
                          Swift.abs(centroid.y) < 1e6 else { continue }
                    let distSq = Double(centroid.x * centroid.x + centroid.y * centroid.y)
                    guard distSq.isFinite, distSq <= maxDistSq else { continue }

                    let key = GridKey(gx: Int(centroid.x.rounded()), gy: Int(centroid.y.rounded()))
                    guard seenCentroids.insert(key).inserted else { continue }

                    let b = SHJunctionLocalBuilding(
                        footprint: ring,
                        heightMeters: clampedHeight,
                        minHeightMeters: clampedMinHeight,
                        centroid: centroid
                    )
                    candidates.append((distSq: distSq, building: b))
                }
            }

            if candidates.count > 45 {
                candidates.sort { $0.distSq < $1.distSq }
                return candidates.prefix(45).map(\.building)
            }
            return candidates.sorted { $0.distSq < $1.distSq }.map(\.building)
        }
    }
}
#endif
