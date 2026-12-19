import Foundation
import SwiftUI
import CoreLocation
import ShioriMapCoreSwift

/// Coloured segment for `TripBlackBox` post-drive speed-gradient route visualization.
public struct SHSpeedColoredSegment: Identifiable, Sendable {
    public let id = UUID()
    public let start: CLLocationCoordinate2D
    public let end: CLLocationCoordinate2D
    public let speedKmh: Double
}

/// Drop-in Apple MapKit navigation canvas facade preserving the exact view signature used across `ShioriApp`.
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
    public let activeRouteSegmentIndex: Int
    public let activeRouteSegmentFraction: Double
    public let destinationCoordinate: CLLocationCoordinate2D?
    public let destinationTitle: String?
    public let waypointCoordinates: [CLLocationCoordinate2D]
    public let approachingCameras: [SHSpeedCameraAlert]
    public let activeSectionStartCameraID: Int32?
    public let isRoutePreviewMode: Bool
    public let isLiveStopEditorMode: Bool
    public let alternativeRoutePolylines: [[CLLocationCoordinate2D]]
    public let previewFitBoundsTrigger: Int
    public let previewFocusCoordinate: CLLocationCoordinate2D?
    public let theme: ThemeManager
    public let mapVersionTag: String
    public let performanceSettings: SHPerformanceSettings
    public var onLongPressCoordinate: ((CLLocationCoordinate2D) -> Void)?
    public var onSelectEnforcement: ((SHEnforcementDetailItem) -> Void)?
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
        activeRouteSegmentIndex: Int = 0,
        activeRouteSegmentFraction: Double = 0.0,
        destinationCoordinate: CLLocationCoordinate2D? = nil,
        destinationTitle: String? = nil,
        waypointCoordinates: [CLLocationCoordinate2D] = [],
        approachingCameras: [SHSpeedCameraAlert] = [],
        activeSectionStartCameraID: Int32? = nil,
        isRoutePreviewMode: Bool = false,
        isLiveStopEditorMode: Bool = false,
        alternativeRoutePolylines: [[CLLocationCoordinate2D]] = [],
        previewFitBoundsTrigger: Int = 0,
        previewFocusCoordinate: CLLocationCoordinate2D? = nil,
        theme: ThemeManager,
        mapVersionTag: String = "1",
        performanceSettings: SHPerformanceSettings = SHPerformanceSettings(),
        onLongPressCoordinate: ((CLLocationCoordinate2D) -> Void)? = nil,
        onSelectEnforcement: ((SHEnforcementDetailItem) -> Void)? = nil,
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
        self.activeRouteSegmentIndex = activeRouteSegmentIndex
        self.activeRouteSegmentFraction = activeRouteSegmentFraction
        self.destinationCoordinate = destinationCoordinate
        self.destinationTitle = destinationTitle
        self.waypointCoordinates = waypointCoordinates
        self.approachingCameras = approachingCameras
        self.activeSectionStartCameraID = activeSectionStartCameraID
        self.isRoutePreviewMode = isRoutePreviewMode
        self.isLiveStopEditorMode = isLiveStopEditorMode
        self.alternativeRoutePolylines = alternativeRoutePolylines
        self.previewFitBoundsTrigger = previewFitBoundsTrigger
        self.previewFocusCoordinate = previewFocusCoordinate
        self.theme = theme
        self.mapVersionTag = mapVersionTag
        self.performanceSettings = performanceSettings
        self.onLongPressCoordinate = onLongPressCoordinate
        self.onSelectEnforcement = onSelectEnforcement
        self.onMapTappedBackground = onMapTappedBackground
    }

    public var body: some View {
        ShioriAppleMapView(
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
            activeRouteSegmentIndex: activeRouteSegmentIndex,
            activeRouteSegmentFraction: activeRouteSegmentFraction,
            destinationCoordinate: destinationCoordinate,
            destinationTitle: destinationTitle,
            waypointCoordinates: waypointCoordinates,
            approachingCameras: approachingCameras,
            activeSectionStartCameraID: activeSectionStartCameraID,
            isRoutePreviewMode: isRoutePreviewMode,
            isLiveStopEditorMode: isLiveStopEditorMode,
            alternativeRoutePolylines: alternativeRoutePolylines,
            previewFitBoundsTrigger: previewFitBoundsTrigger,
            previewFocusCoordinate: previewFocusCoordinate,
            theme: theme,
            mapVersionTag: mapVersionTag,
            performanceSettings: performanceSettings,
            onLongPressCoordinate: onLongPressCoordinate,
            onSelectEnforcement: onSelectEnforcement,
            onMapTappedBackground: onMapTappedBackground
        )
    }

    /// Smooth C^1 continuous altitude curve with flat urban baseline [0..50 km/h].
    public static func adaptiveCamera(
        forSpeedKmh speed: Double,
        maneuverDistanceMeters: Double? = nil
    ) -> (acrossDistance: CLLocationDistance, zoom: Double, pitch: CGFloat) {
        let clampedSpeed = max(0.0, speed)
        let speedT = min(1.0, max(0.0, (clampedSpeed - 52.0) / 53.0))
        let smoothSpeedT = speedT * speedT * (3.0 - 2.0 * speedT)
        var across = 760.0 + smoothSpeedT * 740.0
        var pitch: CGFloat = 46.0 + CGFloat(smoothSpeedT) * 8.0
        var zoom = 15.65 - smoothSpeedT * 1.15

        if let mDist = maneuverDistanceMeters, mDist >= 0.0, mDist <= 140.0, clampedSpeed < 62.0 {
            let turnT = min(1.0, max(0.0, (140.0 - mDist) / 100.0))
            let smoothTurnT = turnT * turnT * (3.0 - 2.0 * turnT)
            across = max(630.0, across - smoothTurnT * 130.0)
            pitch = max(43.0, pitch - CGFloat(smoothTurnT) * 2.5)
            zoom += smoothTurnT * 0.20
        }
        return (across, zoom, pitch)
    }
}
