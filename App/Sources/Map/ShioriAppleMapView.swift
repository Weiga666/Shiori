import Foundation
import SwiftUI
import CoreLocation
import ShioriMapCoreSwift
#if canImport(MapKit)
import MapKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Native Apple MapKit (iOS 18+ Realistic 3D Elevation & Live Traffic) navigation canvas
/// fused with Shiori's Taiwan 3-vehicle routing polylines, section-speed corridors,
/// directional speed/AI enforcement camera pins, and custom 3D `.glb` top-down vehicle puck.
public struct ShioriAppleMapView: View {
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
        #if canImport(MapKit) && canImport(UIKit)
        ShioriAppleMapRepresentable(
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
            isDarkMap: theme.effectiveDarkMapMode,
            routeGlowHex: theme.effectiveRouteHex,
            highContrast: theme.isSunlightHighContrast,
            showTrafficOverlay: theme.showOfflineTrafficOverlay,
            mapDisplayMode: theme.mapDisplayMode,
            enable3DBuildings: performanceSettings.enable3DBuildings,
            customPuckFileName: theme.activeCustomPuckFileName,
            customPuckVersion: theme.customPuckVersionStamp,
            mapVersionTag: mapVersionTag,
            onLongPressCoordinate: onLongPressCoordinate,
            onSelectEnforcement: onSelectEnforcement,
            onMapTappedBackground: onMapTappedBackground
        )
        .ignoresSafeArea()
        #else
        ZStack {
            (theme.effectiveDarkMapMode ? Color(hex: "#0B111E") : Color(hex: "#EEF2F6"))
                .ignoresSafeArea()
            Text("Apple MapKit Navigation Canvas")
        }
        #endif
    }
}

#if canImport(MapKit) && canImport(UIKit)

// MARK: - Typed Overlays & Annotations

private final class SHAlternativeRoutePolyline: MKPolyline {}
private final class SHTraveledRoutePolyline: MKPolyline {}
private final class SHActiveRouteCasingPolyline: MKPolyline {}
private final class SHActiveRouteCorePolyline: MKPolyline {}

private final class SHSectionCorridorPolyline: MKPolyline {
    var startCameraID: Int32 = 0
    var isActiveZone: Bool = false
}

private final class SHVehiclePuckAnnotation: NSObject, MKAnnotation, @unchecked Sendable {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var headingDegrees: Double = 0.0

    init(coordinate: CLLocationCoordinate2D, headingDegrees: Double) {
        self.coordinate = coordinate
        self.headingDegrees = headingDegrees
        super.init()
    }
}

private final class SHDestinationAnnotation: NSObject, MKAnnotation, @unchecked Sendable {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var title: String?

    init(coordinate: CLLocationCoordinate2D, title: String?) {
        self.coordinate = coordinate
        self.title = title
        super.init()
    }
}

private final class SHWaypointAnnotation: NSObject, MKAnnotation, @unchecked Sendable {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    let index: Int

    init(coordinate: CLLocationCoordinate2D, index: Int) {
        self.coordinate = coordinate
        self.index = index
        super.init()
    }
}

private final class SHEnforcementAnnotation: NSObject, MKAnnotation, @unchecked Sendable {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    let item: SHEnforcementDetailItem
    let isApproaching: Bool

    init(item: SHEnforcementDetailItem, isApproaching: Bool) {
        self.coordinate = item.coordinate
        self.item = item
        self.isApproaching = isApproaching
        super.init()
    }
}

private final class SHTrafficLightAnnotation: NSObject, MKAnnotation, @unchecked Sendable {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    let lightID: UInt32

    init(lightID: UInt32, coordinate: CLLocationCoordinate2D) {
        self.lightID = lightID
        self.coordinate = coordinate
        super.init()
    }
}

// MARK: - Vehicle Puck Annotation View (Default Crisp Arrow or Custom 3D .glb Top-Down Car)

private final class SHVehiclePuckAnnotationView: MKAnnotationView {
    static let reuseID = "SHVehiclePuckAnnotationView"

    private let iconImageView = UIImageView()
    private var currentPuckKey: String = ""

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        displayPriority = .required
        zPriority = .max
        collisionMode = .none
        bounds = CGRect(x: 0, y: 0, width: 54, height: 54)
        iconImageView.frame = bounds
        iconImageView.contentMode = .scaleAspectFit
        addSubview(iconImageView)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        accentHex: String,
        customPuckFileName: String?,
        customPuckVersion: Int,
        vehicleHeading: Double,
        mapCameraHeading: Double
    ) {
        let key = "\(accentHex)|\(customPuckFileName ?? "")|\(customPuckVersion)"
        if key != currentPuckKey {
            currentPuckKey = key
            if let fileName = customPuckFileName,
               let customImg = SHVehicleModelStore.loadPuckImage(fileName: fileName) {
                bounds = CGRect(x: 0, y: 0, width: 58, height: 58)
                iconImageView.frame = bounds
                iconImageView.image = customImg
            } else {
                bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
                iconImageView.frame = bounds
                iconImageView.image = Self.makeDefaultNavigationArrowImage(accentHex: accentHex)
            }
        }
        applyRotation(vehicleHeading: vehicleHeading, mapCameraHeading: mapCameraHeading)
    }

    func applyRotation(vehicleHeading: Double, mapCameraHeading: Double) {
        let relDeg = vehicleHeading - mapCameraHeading
        let rad = CGFloat(relDeg * .pi / 180.0)
        iconImageView.transform = CGAffineTransform(rotationAngle: rad)
    }

    private static func makeDefaultNavigationArrowImage(accentHex: String) -> UIImage {
        let size = CGSize(width: 44, height: 44)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: UIColor.black.withAlphaComponent(0.45).cgColor)

            let arrow = UIBezierPath()
            arrow.move(to: CGPoint(x: 22, y: 4))
            arrow.addLine(to: CGPoint(x: 37, y: 36))
            arrow.addLine(to: CGPoint(x: 22, y: 29))
            arrow.addLine(to: CGPoint(x: 7, y: 36))
            arrow.close()

            UIColor(shHex: accentHex).setFill()
            arrow.fill()

            UIColor.white.setStroke()
            arrow.lineWidth = 2.6
            arrow.lineJoinStyle = .round
            arrow.stroke()
        }
    }
}

// MARK: - Cached Badge Renderers for Cameras, Waypoints & Destination

@MainActor
private enum SHAppleMapBadgeCache {
    private static let cache = NSCache<NSString, UIImage>()

    static func enforcementBadge(for item: SHEnforcementDetailItem, isApproaching: Bool) -> UIImage {
        let key = "enfV2|\(item.cameraType.rawValue)|\(item.speedLimitKmh)|\(item.enforcementTagCount)|\(isApproaching ? 1 : 0)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }

        let scale: CGFloat = isApproaching ? 1.24 : 1.0
        let canvasSide: CGFloat = isApproaching ? 52 : 40
        let center = CGPoint(x: canvasSide / 2, y: canvasSide / 2)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: canvasSide, height: canvasSide))
        let img = renderer.image { ctx in
            let cg = ctx.cgContext

            // Outer glowing radar halo when actively approaching
            if isApproaching {
                let haloColor: UIColor = {
                    switch item.cameraType {
                    case .aiEnforcement: return UIColor(red: 0.22, green: 0.56, blue: 1.0, alpha: 0.34)
                    case .sectionStart, .sectionEnd: return UIColor(red: 0.65, green: 0.45, blue: 0.98, alpha: 0.34)
                    case .mobileSpeed: return UIColor(red: 0.98, green: 0.62, blue: 0.10, alpha: 0.34)
                    default: return UIColor(red: 0.96, green: 0.20, blue: 0.26, alpha: 0.34)
                    }
                }()
                haloColor.setFill()
                UIBezierPath(ovalIn: CGRect(x: 2, y: 2, width: canvasSide - 4, height: canvasSide - 4)).fill()
            }

            switch item.cameraType {
            case .aiEnforcement:
                // Distinct sleek AI Tech Enforcement shield/squircle badge (indigo-cyan gradient + smart dome camera + multi-item count pip)
                let boxSide: CGFloat = 28 * scale
                let boxRect = CGRect(x: center.x - boxSide / 2, y: center.y - boxSide / 2, width: boxSide, height: boxSide)
                let squircle = UIBezierPath(roundedRect: boxRect, cornerRadius: 8.5 * scale)

                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1.8), blur: 4.0, color: UIColor.black.withAlphaComponent(0.42).cgColor)
                UIColor(red: 0.14, green: 0.30, blue: 0.78, alpha: 1.0).setFill()
                squircle.fill()
                cg.restoreGState()

                cg.saveGState()
                squircle.addClip()
                let colors = [
                    UIColor(red: 0.05, green: 0.56, blue: 0.94, alpha: 1.0).cgColor,
                    UIColor(red: 0.31, green: 0.24, blue: 0.85, alpha: 1.0).cgColor
                ] as CFArray
                if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
                    cg.drawLinearGradient(
                        grad,
                        start: CGPoint(x: boxRect.minX, y: boxRect.minY),
                        end: CGPoint(x: boxRect.maxX, y: boxRect.maxY),
                        options: []
                    )
                }
                cg.restoreGState()

                UIColor.white.setStroke()
                squircle.lineWidth = isApproaching ? 2.3 : 1.9
                squircle.stroke()

                // Inner smart-camera viewfinder glyph
                let symCfg = UIImage.SymbolConfiguration(pointSize: 12.5 * scale, weight: .bold)
                if let sym = UIImage(systemName: "camera.viewfinder", withConfiguration: symCfg)?
                    .withTintColor(.white, renderingMode: .alwaysOriginal) {
                    let s = sym.size
                    sym.draw(in: CGRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height))
                }

                // Multi-violation count pip (e.g. 2 / 3 / 4) in top-right corner
                if item.enforcementTagCount >= 2 {
                    let pipD: CGFloat = 13.5 * scale
                    let pipRect = CGRect(
                        x: boxRect.maxX - pipD * 0.62,
                        y: boxRect.minY - pipD * 0.32,
                        width: pipD,
                        height: pipD
                    )
                    UIColor(red: 1.0, green: 0.62, blue: 0.04, alpha: 1.0).setFill()
                    let pipPath = UIBezierPath(ovalIn: pipRect)
                    pipPath.fill()
                    UIColor.white.setStroke()
                    pipPath.lineWidth = 1.4
                    pipPath.stroke()

                    let cntText = "\(min(9, Int(item.enforcementTagCount)))" as NSString
                    let cntAttrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: 8.5 * scale, weight: .black),
                        .foregroundColor: UIColor.white
                    ]
                    let cs = cntText.size(withAttributes: cntAttrs)
                    cntText.draw(
                        at: CGPoint(x: pipRect.midX - cs.width / 2, y: pipRect.midY - cs.height / 2),
                        withAttributes: cntAttrs
                    )
                }

            case .fixedSpeed:
                let d: CGFloat = 28 * scale
                let rect = CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
                let circle = UIBezierPath(ovalIn: rect)
                if item.speedLimitKmh > 0 {
                    // Classic high-contrast Taiwan red-ring speed sign
                    cg.saveGState()
                    cg.setShadow(offset: CGSize(width: 0, height: 1.8), blur: 3.8, color: UIColor.black.withAlphaComponent(0.40).cgColor)
                    UIColor.white.setFill()
                    circle.fill()
                    cg.restoreGState()

                    UIColor(red: 0.90, green: 0.14, blue: 0.20, alpha: 1.0).setStroke()
                    circle.lineWidth = 3.2 * scale
                    circle.stroke()

                    let text = "\(item.speedLimitKmh)" as NSString
                    let fontSize: CGFloat = (item.speedLimitKmh >= 100 ? 9.5 : 11.5) * scale
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .black),
                        .foregroundColor: UIColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 1.0)
                    ]
                    let ts = text.size(withAttributes: attrs)
                    text.draw(at: CGPoint(x: center.x - ts.width / 2, y: center.y - ts.height / 2), withAttributes: attrs)
                } else {
                    cg.saveGState()
                    cg.setShadow(offset: CGSize(width: 0, height: 1.6), blur: 3.5, color: UIColor.black.withAlphaComponent(0.38).cgColor)
                    UIColor(red: 0.88, green: 0.16, blue: 0.22, alpha: 1.0).setFill()
                    circle.fill()
                    cg.restoreGState()
                    UIColor.white.setStroke()
                    circle.lineWidth = 1.9
                    circle.stroke()
                    let cfg = UIImage.SymbolConfiguration(pointSize: 11 * scale, weight: .bold)
                    if let sym = UIImage(systemName: "camera.fill", withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                        let s = sym.size
                        sym.draw(in: CGRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height))
                    }
                }

            case .mobileSpeed:
                let d: CGFloat = 27 * scale
                let rect = CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
                let circle = UIBezierPath(ovalIn: rect)
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1.6), blur: 3.5, color: UIColor.black.withAlphaComponent(0.38).cgColor)
                UIColor(red: 0.96, green: 0.54, blue: 0.06, alpha: 1.0).setFill()
                circle.fill()
                cg.restoreGState()
                UIColor.white.setStroke()
                circle.lineWidth = 1.9
                circle.stroke()
                let cfg = UIImage.SymbolConfiguration(pointSize: 11.5 * scale, weight: .bold)
                if let sym = UIImage(systemName: "camera.fill", withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                    let s = sym.size
                    sym.draw(in: CGRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height))
                }

            case .redLight, .redLightSpeed:
                // Sleek traffic-light housing with glowing R/Y/G dots (+ speed pill if redLightSpeed)
                let w: CGFloat = 20 * scale
                let h: CGFloat = 29 * scale
                let pillRect = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
                let pill = UIBezierPath(roundedRect: pillRect, cornerRadius: w * 0.45)
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1.6), blur: 3.6, color: UIColor.black.withAlphaComponent(0.42).cgColor)
                UIColor(red: 0.11, green: 0.13, blue: 0.18, alpha: 1.0).setFill()
                pill.fill()
                cg.restoreGState()

                UIColor(red: 0.96, green: 0.28, blue: 0.16, alpha: 1.0).setStroke()
                pill.lineWidth = 2.0 * scale
                pill.stroke()

                let dotD: CGFloat = 5.4 * scale
                let lights: [(CGFloat, UIColor)] = [
                    (pillRect.minY + h * 0.24, UIColor(red: 1.0, green: 0.24, blue: 0.22, alpha: 1.0)),
                    (pillRect.midY, UIColor(red: 1.0, green: 0.78, blue: 0.14, alpha: 1.0)),
                    (pillRect.maxY - h * 0.24, UIColor(red: 0.18, green: 0.86, blue: 0.46, alpha: 1.0))
                ]
                for (cy, col) in lights {
                    col.setFill()
                    UIBezierPath(ovalIn: CGRect(x: center.x - dotD / 2, y: cy - dotD / 2, width: dotD, height: dotD)).fill()
                }

                if item.cameraType == .redLightSpeed && item.speedLimitKmh > 0 {
                    let badgeW: CGFloat = 22 * scale
                    let badgeH: CGFloat = 12 * scale
                    let bRect = CGRect(x: center.x - badgeW / 2, y: pillRect.maxY - badgeH * 0.42, width: badgeW, height: badgeH)
                    let bPath = UIBezierPath(roundedRect: bRect, cornerRadius: badgeH / 2)
                    UIColor(red: 0.88, green: 0.14, blue: 0.22, alpha: 1.0).setFill()
                    bPath.fill()
                    UIColor.white.setStroke()
                    bPath.lineWidth = 1.2
                    bPath.stroke()
                    let t = "\(item.speedLimitKmh)" as NSString
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: 8.0 * scale, weight: .black),
                        .foregroundColor: UIColor.white
                    ]
                    let ts = t.size(withAttributes: attrs)
                    t.draw(at: CGPoint(x: bRect.midX - ts.width / 2, y: bRect.midY - ts.height / 2), withAttributes: attrs)
                }

            case .sectionStart, .sectionEnd:
                let d: CGFloat = 28 * scale
                let rect = CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
                let circle = UIBezierPath(ovalIn: rect)
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1.6), blur: 3.6, color: UIColor.black.withAlphaComponent(0.38).cgColor)
                UIColor(red: 0.56, green: 0.34, blue: 0.94, alpha: 1.0).setFill()
                circle.fill()
                cg.restoreGState()
                UIColor.white.setStroke()
                circle.lineWidth = 2.0
                circle.stroke()

                if item.cameraType == .sectionStart && item.speedLimitKmh > 0 {
                    let t = "\(item.speedLimitKmh)" as NSString
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: (item.speedLimitKmh >= 100 ? 9.2 : 11.0) * scale, weight: .black),
                        .foregroundColor: UIColor.white
                    ]
                    let ts = t.size(withAttributes: attrs)
                    t.draw(at: CGPoint(x: center.x - ts.width / 2, y: center.y - ts.height / 2), withAttributes: attrs)
                } else {
                    let lbl = (item.cameraType == .sectionStart ? "起" : "終") as NSString
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 11.5 * scale, weight: .black),
                        .foregroundColor: UIColor.white
                    ]
                    let ts = lbl.size(withAttributes: attrs)
                    lbl.draw(at: CGPoint(x: center.x - ts.width / 2, y: center.y - ts.height / 2), withAttributes: attrs)
                }
            }
        }
        cache.setObject(img, forKey: key)
        return img
    }

    static func trafficLightBadge() -> UIImage {
        let key = "tl|v1" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let size = CGSize(width: 17, height: 26)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2.0, dy: 2.0)
            let housing = UIBezierPath(roundedRect: rect, cornerRadius: 4.8)

            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1.2), blur: 2.5, color: UIColor.black.withAlphaComponent(0.38).cgColor)
            UIColor(white: 0.11, alpha: 0.96).setFill()
            housing.fill()
            cg.restoreGState()

            UIColor.white.withAlphaComponent(0.88).setStroke()
            housing.lineWidth = 1.25
            housing.stroke()

            let colors: [UIColor] = [
                UIColor(red: 1.0, green: 0.25, blue: 0.23, alpha: 1.0),
                UIColor(red: 1.0, green: 0.80, blue: 0.14, alpha: 1.0),
                UIColor(red: 0.18, green: 0.86, blue: 0.45, alpha: 1.0)
            ]
            for (i, c) in colors.enumerated() {
                let cy = 6.3 + CGFloat(i) * 6.7
                let dot = CGRect(x: size.width / 2 - 2.35, y: cy - 2.35, width: 4.7, height: 4.7)
                c.setFill()
                UIBezierPath(ovalIn: dot).fill()
            }
        }
        cache.setObject(img, forKey: key)
        return img
    }

    static func waypointBadge(index: Int) -> UIImage {
        let letters = ["A", "B", "C", "D", "E", "F", "G", "H", "I", "J"]
        let label = index < letters.count ? letters[index] : "\(index + 1)"
        let key = "wp|\(label)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let size = CGSize(width: 30, height: 30)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            let rect = CGRect(x: 3, y: 3, width: 24, height: 24)
            UIColor.systemOrange.setFill()
            let path = UIBezierPath(ovalIn: rect)
            path.fill()
            UIColor.white.setStroke()
            path.lineWidth = 2.0
            path.stroke()
            ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)

            let ns = label as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 12, weight: .black),
                .foregroundColor: UIColor.white
            ]
            let ts = ns.size(withAttributes: attrs)
            ns.draw(at: CGPoint(x: 15 - ts.width / 2, y: 15 - ts.height / 2), withAttributes: attrs)
        }
        cache.setObject(img, forKey: key)
        return img
    }

    static func destinationBadge() -> UIImage {
        let key = "dest|pin" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let size = CGSize(width: 36, height: 42)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: UIColor.black.withAlphaComponent(0.42).cgColor)
            let head = UIBezierPath(ovalIn: CGRect(x: 4, y: 2, width: 28, height: 28))
            UIColor.systemRed.setFill()
            head.fill()
            UIColor.white.setStroke()
            head.lineWidth = 2.2
            head.stroke()

            let tip = UIBezierPath()
            tip.move(to: CGPoint(x: 12, y: 27))
            tip.addLine(to: CGPoint(x: 24, y: 27))
            tip.addLine(to: CGPoint(x: 18, y: 39))
            tip.close()
            UIColor.systemRed.setFill()
            tip.fill()
            ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)

            let cfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
            if let flag = UIImage(systemName: "flag.checkered", withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                let fs = flag.size
                flag.draw(in: CGRect(x: 18 - fs.width / 2, y: 16 - fs.height / 2, width: fs.width, height: fs.height))
            }
        }
        cache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - MKMapView UIViewRepresentable

private struct ShioriAppleMapRepresentable: UIViewRepresentable {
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
    let activeRouteSegmentIndex: Int
    let activeRouteSegmentFraction: Double
    let destinationCoordinate: CLLocationCoordinate2D?
    let destinationTitle: String?
    let waypointCoordinates: [CLLocationCoordinate2D]
    let approachingCameras: [SHSpeedCameraAlert]
    let activeSectionStartCameraID: Int32?
    let isRoutePreviewMode: Bool
    let isLiveStopEditorMode: Bool
    let alternativeRoutePolylines: [[CLLocationCoordinate2D]]
    let previewFitBoundsTrigger: Int
    let previewFocusCoordinate: CLLocationCoordinate2D?
    let isDarkMap: Bool
    let routeGlowHex: String
    let highContrast: Bool
    let showTrafficOverlay: Bool
    let mapDisplayMode: SHAppleMapDisplayMode
    let enable3DBuildings: Bool
    let customPuckFileName: String?
    let customPuckVersion: Int
    let mapVersionTag: String
    var onLongPressCoordinate: ((CLLocationCoordinate2D) -> Void)?
    var onSelectEnforcement: ((SHEnforcementDetailItem) -> Void)?
    var onMapTappedBackground: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView(frame: UIScreen.main.bounds)
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = false
        mapView.showsCompass = false
        mapView.showsScale = false
        mapView.isPitchEnabled = true
        mapView.isRotateEnabled = true
        mapView.isZoomEnabled = true
        mapView.isScrollEnabled = true
        mapView.selectableMapFeatures = []

        context.coordinator.applyMapStyle(
            to: mapView,
            isDark: isDarkMap,
            showTraffic: showTrafficOverlay,
            displayMode: mapDisplayMode,
            enable3DBuildings: enable3DBuildings,
            force: true
        )

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.55
        longPress.delegate = context.coordinator
        mapView.addGestureRecognizer(longPress)

        let bgTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleBackgroundTap(_:))
        )
        bgTap.cancelsTouchesInView = false
        bgTap.delegate = context.coordinator
        mapView.addGestureRecognizer(bgTap)

        let puck = SHVehiclePuckAnnotation(coordinate: userCoordinate, headingDegrees: userHeading)
        context.coordinator.puckAnnotation = puck
        mapView.addAnnotation(puck)

        context.coordinator.attachMapView(mapView)
        context.coordinator.applyInitialCamera(on: mapView)
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        guard isSceneActive else { return }

        coord.applyMapStyle(
            to: mapView,
            isDark: isDarkMap,
            showTraffic: showTrafficOverlay,
            displayMode: mapDisplayMode,
            enable3DBuildings: enable3DBuildings,
            force: false
        )
        coord.updatePuck(on: mapView)
        coord.updateRouteOverlays(on: mapView)
        coord.updateDestinationAndWaypoints(on: mapView)
        coord.updatePreviewAndCamera(on: mapView)
        coord.scheduleViewportEnforcementRefreshIfNeeded(on: mapView)
    }

    static func dismantleUIView(_ uiView: MKMapView, coordinator: Coordinator) {
        coordinator.cancelTasks()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: ShioriAppleMapRepresentable
        private weak var mapViewRef: MKMapView?

        var puckAnnotation: SHVehiclePuckAnnotation?
        private var destinationAnnotation: SHDestinationAnnotation?
        private var waypointAnnotations: [SHWaypointAnnotation] = []
        private var enforcementAnnotationsByID: [Int32: SHEnforcementAnnotation] = [:]
        private var trafficLightAnnotationsByID: [UInt32: SHTrafficLightAnnotation] = [:]

        private var routeOverlays: [MKOverlay] = []
        private var corridorOverlays: [SHSectionCorridorPolyline] = []

        private var lastDarkMode: Bool?
        private var lastShowTraffic: Bool?
        private var lastDisplayMode: SHAppleMapDisplayMode?
        private var lastEnable3DBuildings: Bool?
        private var lastRouteAccentHex: String = ""
        private var lastRouteFingerprint: String = ""
        private var lastSegmentSplitIndex: Int = -1
        private var lastSegmentSplitTime: TimeInterval = 0
        private var lastDestinationFingerprint: String = ""
        private var lastWaypointsFingerprint: String = ""
        private var lastPreviewFitTrigger: Int = -1
        private var lastPreviewMode: Bool = false
        private var lastPreviewFocusCoord: CLLocationCoordinate2D?
        private var lastApproachingFingerprint: String = ""
        private var lastActiveSectionID: Int32? = nil
        private var lastMapVersionTag: String = ""

        private var lastCameraUpdateTime: TimeInterval = 0
        private var lastCameraCoord: CLLocationCoordinate2D?
        private var lastCameraHeading: Double = -999
        private var lastCameraNorthUp: Bool = false
        private var isProgrammaticCameraChange: Bool = false

        private var autoRecenterTask: Task<Void, Never>?
        private var viewportQueryTask: Task<Void, Never>?

        init(parent: ShioriAppleMapRepresentable) {
            self.parent = parent
            super.init()
        }

        func attachMapView(_ mapView: MKMapView) {
            self.mapViewRef = mapView
        }

        func cancelTasks() {
            autoRecenterTask?.cancel()
            viewportQueryTask?.cancel()
        }

        // MARK: Style & Traffic

        func applyMapStyle(
            to mapView: MKMapView,
            isDark: Bool,
            showTraffic: Bool,
            displayMode: SHAppleMapDisplayMode,
            enable3DBuildings: Bool,
            force: Bool
        ) {
            if force || lastDarkMode != isDark {
                lastDarkMode = isDark
                mapView.overrideUserInterfaceStyle = isDark ? .dark : .light
            }
            if force || lastShowTraffic != showTraffic || lastDisplayMode != displayMode || lastEnable3DBuildings != enable3DBuildings {
                lastShowTraffic = showTraffic
                lastDisplayMode = displayMode
                lastEnable3DBuildings = enable3DBuildings
                let elevation: MKMapConfiguration.ElevationStyle = enable3DBuildings ? .realistic : .flat
                switch displayMode {
                case .standard3D:
                    let config = MKStandardMapConfiguration(elevationStyle: elevation, emphasisStyle: .default)
                    config.showsTraffic = showTraffic
                    config.pointOfInterestFilter = .excludingAll
                    mapView.preferredConfiguration = config
                case .hybridSatellite:
                    let config = MKHybridMapConfiguration(elevationStyle: elevation)
                    config.showsTraffic = showTraffic
                    config.pointOfInterestFilter = .excludingAll
                    mapView.preferredConfiguration = config
                }
            }
        }

        // MARK: Vehicle Puck

        func updatePuck(on mapView: MKMapView) {
            guard let puck = puckAnnotation else { return }
            let newCoord = parent.userCoordinate
            if Swift.abs(puck.coordinate.latitude - newCoord.latitude) > 1e-7 ||
               Swift.abs(puck.coordinate.longitude - newCoord.longitude) > 1e-7 {
                UIView.animate(withDuration: 0.24, delay: 0, options: [.curveLinear, .allowUserInteraction]) {
                    puck.coordinate = newCoord
                }
            }
            puck.headingDegrees = parent.userHeading
            if let view = mapView.view(for: puck) as? SHVehiclePuckAnnotationView {
                view.configure(
                    accentHex: parent.routeGlowHex,
                    customPuckFileName: parent.customPuckFileName,
                    customPuckVersion: parent.customPuckVersion,
                    vehicleHeading: parent.userHeading,
                    mapCameraHeading: mapView.camera.heading
                )
            }
        }

        // MARK: Route Polylines

        func updateRouteOverlays(on mapView: MKMapView) {
            let routeCoords = parent.activeRouteCoordinates
            let altCount = parent.alternativeRoutePolylines.count
            let altPts = parent.alternativeRoutePolylines.reduce(0) { $0 + $1.count }
            let routeFP = "\(parent.activeRouteID?.uuidString ?? "none")|\(routeCoords.count)|\(altCount)|\(altPts)|\(parent.routeGlowHex)|\(parent.isRoutePreviewMode ? 1 : 0)"

            let now = Date.timeIntervalSinceReferenceDate
            let segIdx = parent.activeRouteSegmentIndex
            let shouldSplitTrim: Bool = {
                guard !parent.isRoutePreviewMode, routeCoords.count >= 2, segIdx > 0 else { return false }
                let idxDelta = Swift.abs(segIdx - lastSegmentSplitIndex)
                return idxDelta >= 3 || (idxDelta >= 1 && (now - lastSegmentSplitTime) >= 1.2)
            }()

            guard routeFP != lastRouteFingerprint || shouldSplitTrim else { return }
            lastRouteFingerprint = routeFP
            lastRouteAccentHex = parent.routeGlowHex
            lastSegmentSplitIndex = segIdx
            lastSegmentSplitTime = now

            if !routeOverlays.isEmpty {
                mapView.removeOverlays(routeOverlays)
                routeOverlays.removeAll()
            }

            var added: [MKOverlay] = []

            // 1. Alternative preview routes underneath
            for alt in parent.alternativeRoutePolylines where alt.count >= 2 {
                let pl = SHAlternativeRoutePolyline(coordinates: alt, count: alt.count)
                added.append(pl)
            }

            // 2. Active route (trimmed into traveled + remaining during live navigation)
            if routeCoords.count >= 2 {
                if !parent.isRoutePreviewMode && segIdx > 0 && segIdx < routeCoords.count - 1 {
                    let splitPoint = interpolatedCoordinate(
                        from: routeCoords[segIdx],
                        to: routeCoords[segIdx + 1],
                        fraction: max(0.0, min(1.0, parent.activeRouteSegmentFraction))
                    )
                    var traveled = Array(routeCoords[0...segIdx])
                    traveled.append(splitPoint)
                    if traveled.count >= 2 {
                        added.append(SHTraveledRoutePolyline(coordinates: traveled, count: traveled.count))
                    }
                    var remaining: [CLLocationCoordinate2D] = [splitPoint]
                    remaining.append(contentsOf: routeCoords[(segIdx + 1)...])
                    if remaining.count >= 2 {
                        added.append(SHActiveRouteCasingPolyline(coordinates: remaining, count: remaining.count))
                        added.append(SHActiveRouteCorePolyline(coordinates: remaining, count: remaining.count))
                    }
                } else {
                    added.append(SHActiveRouteCasingPolyline(coordinates: routeCoords, count: routeCoords.count))
                    added.append(SHActiveRouteCorePolyline(coordinates: routeCoords, count: routeCoords.count))
                }
            }

            if !added.isEmpty {
                mapView.addOverlays(added, level: .aboveRoads)
                routeOverlays = added
            }
        }

        // MARK: Destination & Waypoint Annotations

        func updateDestinationAndWaypoints(on mapView: MKMapView) {
            let destFP: String = {
                guard let d = parent.destinationCoordinate else { return "none" }
                return "\(Int((d.latitude * 100_000).rounded()))|\(Int((d.longitude * 100_000).rounded()))|\(parent.destinationTitle ?? "")"
            }()
            if destFP != lastDestinationFingerprint {
                lastDestinationFingerprint = destFP
                if let old = destinationAnnotation {
                    mapView.removeAnnotation(old)
                    destinationAnnotation = nil
                }
                if let dest = parent.destinationCoordinate {
                    let ann = SHDestinationAnnotation(coordinate: dest, title: parent.destinationTitle)
                    destinationAnnotation = ann
                    mapView.addAnnotation(ann)
                }
            }

            let wpFP = parent.waypointCoordinates
                .map { "\(Int(($0.latitude * 100_000).rounded())),\(Int(($0.longitude * 100_000).rounded()))" }
                .joined(separator: ";")
            if wpFP != lastWaypointsFingerprint {
                lastWaypointsFingerprint = wpFP
                if !waypointAnnotations.isEmpty {
                    mapView.removeAnnotations(waypointAnnotations)
                    waypointAnnotations.removeAll()
                }
                let newAnns = parent.waypointCoordinates.enumerated().map { idx, c in
                    SHWaypointAnnotation(coordinate: c, index: idx)
                }
                if !newAnns.isEmpty {
                    mapView.addAnnotations(newAnns)
                    waypointAnnotations = newAnns
                }
            }
        }

        // MARK: Camera & Route Preview Framing

        func applyInitialCamera(on mapView: MKMapView) {
            let cam = buildFollowingCamera()
            isProgrammaticCameraChange = true
            mapView.setCamera(cam, animated: false)
            isProgrammaticCameraChange = false
            lastCameraCoord = parent.userCoordinate
            lastCameraHeading = parent.userHeading
            lastCameraNorthUp = parent.isNorthUp
            lastCameraUpdateTime = Date.timeIntervalSinceReferenceDate
            scheduleViewportEnforcementRefresh(on: mapView, delayMs: 80)
        }

        func updatePreviewAndCamera(on mapView: MKMapView) {
            // 1. Focus specific step coordinate during Route Preview
            if let focus = parent.previewFocusCoordinate {
                let changed: Bool = {
                    guard let prev = lastPreviewFocusCoord else { return true }
                    return Swift.abs(prev.latitude - focus.latitude) > 1e-6 || Swift.abs(prev.longitude - focus.longitude) > 1e-6
                }()
                if changed {
                    lastPreviewFocusCoord = focus
                    let cam = MKMapCamera(lookingAtCenter: focus, fromDistance: 460, pitch: 44, heading: 0)
                    isProgrammaticCameraChange = true
                    mapView.setCamera(cam, animated: true)
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(450))
                        self?.isProgrammaticCameraChange = false
                    }
                    return
                }
            } else {
                lastPreviewFocusCoord = nil
            }

            // 2. Fit full route bounds when entering Route Preview or trigger increments
            let enteredPreview = parent.isRoutePreviewMode && !lastPreviewMode
            lastPreviewMode = parent.isRoutePreviewMode
            if parent.isRoutePreviewMode && (enteredPreview || parent.previewFitBoundsTrigger != lastPreviewFitTrigger) {
                lastPreviewFitTrigger = parent.previewFitBoundsTrigger
                fitRouteBounds(on: mapView)
                return
            }

            // 3. Active 3D Navigation Follow Camera
            guard parent.isFollowingUser, !parent.isRoutePreviewMode, !parent.isLiveStopEditorMode else {
                return
            }
            let now = Date.timeIntervalSinceReferenceDate
            let northChanged = (parent.isNorthUp != lastCameraNorthUp)
            let movedEnough: Bool = {
                guard let prev = lastCameraCoord else { return true }
                let dLat = Swift.abs(prev.latitude - parent.userCoordinate.latitude)
                let dLon = Swift.abs(prev.longitude - parent.userCoordinate.longitude)
                return dLat > 0.000008 || dLon > 0.000008
            }()
            let hdgDelta = shortestAngleDelta(from: lastCameraHeading, to: parent.userHeading)

            if northChanged || ((movedEnough || Swift.abs(hdgDelta) >= 2.2) && (now - lastCameraUpdateTime) >= 0.22) {
                lastCameraUpdateTime = now
                lastCameraCoord = parent.userCoordinate
                lastCameraHeading = parent.userHeading
                lastCameraNorthUp = parent.isNorthUp
                let cam = buildFollowingCamera()
                isProgrammaticCameraChange = true
                UIView.animate(withDuration: northChanged ? 0.38 : 0.28, delay: 0, options: [.curveLinear, .allowUserInteraction, .beginFromCurrentState]) {
                    mapView.camera = cam
                } completion: { [weak self] _ in
                    self?.isProgrammaticCameraChange = false
                }
            }
        }

        private func buildFollowingCamera() -> MKMapCamera {
            let (acrossDist, _, pitch) = ShioriMapLibreView.adaptiveCamera(
                forSpeedKmh: parent.speedKmh,
                maneuverDistanceMeters: parent.distanceToNextManeuverMeters
            )
            if parent.isNorthUp {
                return MKMapCamera(
                    lookingAtCenter: parent.userCoordinate,
                    fromDistance: acrossDist * 1.18,
                    pitch: 0,
                    heading: 0
                )
            }
            let forwardShiftMeters = acrossDist * 0.20
            let center = offsetCoordinate(
                parent.userCoordinate,
                distanceMeters: forwardShiftMeters,
                bearingDegrees: parent.userHeading
            )
            return MKMapCamera(
                lookingAtCenter: center,
                fromDistance: acrossDist * 0.92,
                pitch: min(60, max(38, pitch)),
                heading: parent.userHeading
            )
        }

        private func fitRouteBounds(on mapView: MKMapView) {
            var allCoords: [CLLocationCoordinate2D] = []
            allCoords.append(contentsOf: parent.activeRouteCoordinates)
            for alt in parent.alternativeRoutePolylines {
                allCoords.append(contentsOf: alt)
            }
            if let d = parent.destinationCoordinate { allCoords.append(d) }
            allCoords.append(contentsOf: parent.waypointCoordinates)
            allCoords.append(parent.userCoordinate)

            guard !allCoords.isEmpty else { return }
            var rect = MKMapRect.null
            for c in allCoords {
                let pt = MKMapPoint(c)
                let box = MKMapRect(x: pt.x, y: pt.y, width: 0.1, height: 0.1)
                rect = rect.union(box)
            }
            guard !rect.isNull else { return }
            let padding = UIEdgeInsets(
                top: parent.isLiveStopEditorMode ? 330 : 110,
                left: 44,
                bottom: parent.isLiveStopEditorMode ? 100 : 310,
                right: 44
            )
            isProgrammaticCameraChange = true
            mapView.setVisibleMapRect(rect, edgePadding: padding, animated: true)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.isProgrammaticCameraChange = false
            }
        }

        // MARK: Viewport Enforcement Cameras & Section-Speed Corridors

        func scheduleViewportEnforcementRefreshIfNeeded(on mapView: MKMapView) {
            let appFP = parent.approachingCameras.map { "\($0.id)" }.joined(separator: ",")
            let changed = (appFP != lastApproachingFingerprint)
                || (parent.activeSectionStartCameraID != lastActiveSectionID)
                || (parent.mapVersionTag != lastMapVersionTag)
            if changed {
                lastApproachingFingerprint = appFP
                lastActiveSectionID = parent.activeSectionStartCameraID
                lastMapVersionTag = parent.mapVersionTag
                scheduleViewportEnforcementRefresh(on: mapView, delayMs: 60)
            }
        }

        private func scheduleViewportEnforcementRefresh(on mapView: MKMapView, delayMs: UInt64) {
            viewportQueryTask?.cancel()
            let region = mapView.region
            let approaching = parent.approachingCameras
            let activeSectionID = parent.activeSectionStartCameraID

            viewportQueryTask = Task { @MainActor [weak self, weak mapView] in
                if delayMs > 0 {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                }
                guard !Task.isCancelled, let self, let mapView else { return }

                let minLat = region.center.latitude - region.span.latitudeDelta * 0.65
                let maxLat = region.center.latitude + region.span.latitudeDelta * 0.65
                let minLon = region.center.longitude - region.span.longitudeDelta * 0.65
                let maxLon = region.center.longitude + region.span.longitudeDelta * 0.65

                // 1. Section-speed corridors (visible across mid-to-close zoom)
                let corridors: [SHSectionCorridorOverlay]
                if region.span.latitudeDelta <= 0.35 {
                    corridors = await ShioriMapEngine.shared.sectionCorridors(
                        minLat: minLat, minLon: minLon, maxLat: maxLat, maxLon: maxLon
                    )
                } else {
                    corridors = []
                }

                // 2. Display cameras in viewport (when zoomed in enough to avoid clutter)
                var visibleItemsByID: [Int32: (item: SHEnforcementDetailItem, isApproaching: Bool)] = [:]
                if region.span.latitudeDelta <= 0.055 {
                    let cams = await ShioriMapEngine.shared.displayCameras(
                        minLat: minLat, minLon: minLon, maxLat: maxLat, maxLon: maxLon, limit: 150
                    )
                    for c in cams {
                        visibleItemsByID[c.cameraID] = (c, false)
                    }
                }
                // Always include active approaching cameras highlighted on top
                for a in approaching {
                    let detail = SHEnforcementDetailItem(
                        cameraID: a.id,
                        cameraType: a.cameraType,
                        speedLimitKmh: a.speedLimitKmh,
                        sectionLengthMeters: a.sectionLengthMeters,
                        roadName: a.roadName,
                        distanceMeters: a.distanceMeters,
                        coordinate: a.displayCoordinate,
                        enforcementTags: a.enforcementTags,
                        enforcementTagCount: a.enforcementTagCount,
                        enforcementLabel: a.enforcementLabel
                    )
                    visibleItemsByID[a.id] = (detail, true)
                }

                // 3. Clustered Traffic Light intersections at street/navigation zoom (span <= 0.016 deg, ~z >= 15)
                var visibleTrafficLights: [UInt32: SHTrafficLightPoint] = [:]
                if region.span.latitudeDelta <= 0.016 {
                    let lights = await ShioriMapEngine.shared.trafficLights(
                        minLat: minLat, minLon: minLon, maxLat: maxLat, maxLon: maxLon, limit: 120
                    )
                    // Avoid stacking a plain traffic light icon directly under a red-light enforcement camera pin
                    let redLightCamCoords: [CLLocationCoordinate2D] = visibleItemsByID.values
                        .filter { $0.item.cameraType == .redLight || $0.item.cameraType == .redLightSpeed }
                        .map { $0.item.coordinate }
                    for tl in lights {
                        let overlapsRedLightCam = redLightCamCoords.contains { camCoord in
                            Swift.abs(camCoord.latitude - tl.coordinate.latitude) < 0.00024 &&
                            Swift.abs(camCoord.longitude - tl.coordinate.longitude) < 0.00024
                        }
                        if !overlapsRedLightCam {
                            visibleTrafficLights[tl.id] = tl
                        }
                    }
                }

                guard !Task.isCancelled else { return }
                self.syncSectionCorridors(corridors, activeSectionID: activeSectionID, on: mapView)
                self.syncEnforcementAnnotations(visibleItemsByID, on: mapView)
                self.syncTrafficLightAnnotations(visibleTrafficLights, on: mapView)
            }
        }

        private func syncSectionCorridors(
            _ corridors: [SHSectionCorridorOverlay],
            activeSectionID: Int32?,
            on mapView: MKMapView
        ) {
            if !corridorOverlays.isEmpty {
                mapView.removeOverlays(corridorOverlays)
                corridorOverlays.removeAll()
            }
            guard !corridors.isEmpty else { return }
            var newOverlays: [SHSectionCorridorPolyline] = []
            newOverlays.reserveCapacity(corridors.count)
            for cor in corridors where cor.coordinates.count >= 2 {
                let pl = SHSectionCorridorPolyline(coordinates: cor.coordinates, count: cor.coordinates.count)
                pl.startCameraID = cor.startCameraID
                pl.isActiveZone = (activeSectionID != nil && activeSectionID == cor.startCameraID)
                newOverlays.append(pl)
            }
            mapView.addOverlays(newOverlays, level: .aboveRoads)
            corridorOverlays = newOverlays
        }

        private func syncEnforcementAnnotations(
            _ desired: [Int32: (item: SHEnforcementDetailItem, isApproaching: Bool)],
            on mapView: MKMapView
        ) {
            var toRemove: [SHEnforcementAnnotation] = []
            for (cid, existing) in enforcementAnnotationsByID {
                if let target = desired[cid] {
                    if existing.isApproaching != target.isApproaching {
                        toRemove.append(existing)
                        enforcementAnnotationsByID.removeValue(forKey: cid)
                    }
                } else {
                    toRemove.append(existing)
                    enforcementAnnotationsByID.removeValue(forKey: cid)
                }
            }
            if !toRemove.isEmpty {
                mapView.removeAnnotations(toRemove)
            }

            var toAdd: [SHEnforcementAnnotation] = []
            for (cid, entry) in desired where enforcementAnnotationsByID[cid] == nil {
                let ann = SHEnforcementAnnotation(item: entry.item, isApproaching: entry.isApproaching)
                enforcementAnnotationsByID[cid] = ann
                toAdd.append(ann)
            }
            if !toAdd.isEmpty {
                mapView.addAnnotations(toAdd)
            }
        }

        private func syncTrafficLightAnnotations(
            _ desired: [UInt32: SHTrafficLightPoint],
            on mapView: MKMapView
        ) {
            var toRemove: [SHTrafficLightAnnotation] = []
            for (tid, existing) in trafficLightAnnotationsByID where desired[tid] == nil {
                toRemove.append(existing)
                trafficLightAnnotationsByID.removeValue(forKey: tid)
            }
            if !toRemove.isEmpty {
                mapView.removeAnnotations(toRemove)
            }

            var toAdd: [SHTrafficLightAnnotation] = []
            for (tid, pt) in desired where trafficLightAnnotationsByID[tid] == nil {
                let ann = SHTrafficLightAnnotation(lightID: tid, coordinate: pt.coordinate)
                trafficLightAnnotationsByID[tid] = ann
                toAdd.append(ann)
            }
            if !toAdd.isEmpty {
                mapView.addAnnotations(toAdd)
            }
        }

        // MARK: MKMapViewDelegate (nonisolated entrypoints + MainActor.assumeIsolated for Swift 6 strict safety)

        nonisolated func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            let (isDarkMap, routeGlowHex): (Bool, String) = MainActor.assumeIsolated {
                (self.parent.isDarkMap, self.parent.routeGlowHex)
            }
            if let alt = overlay as? SHAlternativeRoutePolyline {
                let r = MKPolylineRenderer(polyline: alt)
                r.strokeColor = isDarkMap
                    ? UIColor(red: 0.45, green: 0.55, blue: 0.72, alpha: 0.55)
                    : UIColor(red: 0.36, green: 0.44, blue: 0.56, alpha: 0.52)
                r.lineWidth = 6.5
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            if let traveled = overlay as? SHTraveledRoutePolyline {
                let r = MKPolylineRenderer(polyline: traveled)
                r.strokeColor = UIColor(shHex: routeGlowHex).withAlphaComponent(0.28)
                r.lineWidth = 6.0
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            if let casing = overlay as? SHActiveRouteCasingPolyline {
                let r = MKPolylineRenderer(polyline: casing)
                r.strokeColor = isDarkMap
                    ? UIColor(red: 0.04, green: 0.08, blue: 0.16, alpha: 0.90)
                    : UIColor.white.withAlphaComponent(0.95)
                r.lineWidth = 12.5
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            if let core = overlay as? SHActiveRouteCorePolyline {
                let r = MKPolylineRenderer(polyline: core)
                r.strokeColor = UIColor(shHex: routeGlowHex)
                r.lineWidth = 7.8
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            if let section = overlay as? SHSectionCorridorPolyline {
                let r = MKPolylineRenderer(polyline: section)
                r.strokeColor = section.isActiveZone
                    ? UIColor(red: 0.77, green: 0.71, blue: 0.99, alpha: 0.82)
                    : UIColor(red: 0.77, green: 0.71, blue: 0.99, alpha: 0.45)
                r.lineWidth = section.isActiveZone ? 11.5 : 8.5
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        nonisolated func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            if let puck = annotation as? SHVehiclePuckAnnotation {
                return MainActor.assumeIsolated {
                    let view = (mapView.dequeueReusableAnnotationView(withIdentifier: SHVehiclePuckAnnotationView.reuseID) as? SHVehiclePuckAnnotationView)
                        ?? SHVehiclePuckAnnotationView(annotation: puck, reuseIdentifier: SHVehiclePuckAnnotationView.reuseID)
                    view.annotation = puck
                    view.configure(
                        accentHex: parent.routeGlowHex,
                        customPuckFileName: parent.customPuckFileName,
                        customPuckVersion: parent.customPuckVersion,
                        vehicleHeading: puck.headingDegrees,
                        mapCameraHeading: mapView.camera.heading
                    )
                    return view
                }
            }

            if let dest = annotation as? SHDestinationAnnotation {
                return MainActor.assumeIsolated {
                    let id = "SHDestinationPin"
                    let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                        ?? MKAnnotationView(annotation: dest, reuseIdentifier: id)
                    view.annotation = dest
                    view.image = SHAppleMapBadgeCache.destinationBadge()
                    view.centerOffset = CGPoint(x: 0, y: -18)
                    view.displayPriority = .required
                    view.zPriority = .init(900)
                    view.canShowCallout = false
                    return view
                }
            }

            if let wp = annotation as? SHWaypointAnnotation {
                return MainActor.assumeIsolated {
                    let id = "SHWaypointPin"
                    let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                        ?? MKAnnotationView(annotation: wp, reuseIdentifier: id)
                    view.annotation = wp
                    view.image = SHAppleMapBadgeCache.waypointBadge(index: wp.index)
                    view.centerOffset = .zero
                    view.displayPriority = .required
                    view.zPriority = .init(850)
                    view.canShowCallout = false
                    return view
                }
            }

            if let enf = annotation as? SHEnforcementAnnotation {
                return MainActor.assumeIsolated {
                    let id = "SHEnforcementPin"
                    let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                        ?? MKAnnotationView(annotation: enf, reuseIdentifier: id)
                    view.annotation = enf
                    view.image = SHAppleMapBadgeCache.enforcementBadge(for: enf.item, isApproaching: enf.isApproaching)
                    view.centerOffset = .zero
                    view.displayPriority = enf.isApproaching ? .required : .defaultHigh
                    view.zPriority = enf.isApproaching ? .init(820) : .init(650)
                    view.canShowCallout = false
                    return view
                }
            }

            if let tl = annotation as? SHTrafficLightAnnotation {
                return MainActor.assumeIsolated {
                    let id = "SHTrafficLightPin"
                    let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                        ?? MKAnnotationView(annotation: tl, reuseIdentifier: id)
                    view.annotation = tl
                    view.image = SHAppleMapBadgeCache.trafficLightBadge()
                    view.centerOffset = .zero
                    view.displayPriority = .defaultHigh
                    view.zPriority = .init(400)
                    view.canShowCallout = false
                    view.isEnabled = false
                    return view
                }
            }

            return nil
        }

        nonisolated func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            MainActor.assumeIsolated {
                if let enf = view.annotation as? SHEnforcementAnnotation {
                    mapView.deselectAnnotation(enf, animated: false)
                    parent.onSelectEnforcement?(enf.item)
                }
            }
        }

        nonisolated func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            MainActor.assumeIsolated {
                // Keep vehicle puck heading crisp relative to live map rotation at 60-120fps
                if let puck = puckAnnotation,
                   let view = mapView.view(for: puck) as? SHVehiclePuckAnnotationView {
                    view.applyRotation(vehicleHeading: puck.headingDegrees, mapCameraHeading: mapView.camera.heading)
                }
            }
        }

        nonisolated func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            MainActor.assumeIsolated {
                guard !isProgrammaticCameraChange else { return }
                if mapViewHasActiveUserGesture(mapView) {
                    if parent.isFollowingUser {
                        parent.isFollowingUser = false
                    }
                    scheduleAutoRecenterIfNeeded()
                }
            }
        }

        nonisolated func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            MainActor.assumeIsolated {
                scheduleViewportEnforcementRefresh(on: mapView, delayMs: 180)
            }
        }

        private func mapViewHasActiveUserGesture(_ mapView: MKMapView) -> Bool {
            if let subview = mapView.subviews.first, let recognizers = subview.gestureRecognizers {
                for gr in recognizers {
                    if gr.state == .began || gr.state == .changed {
                        return true
                    }
                }
            }
            return false
        }

        private func scheduleAutoRecenterIfNeeded() {
            autoRecenterTask?.cancel()
            guard parent.autoRecenterAfterPan, !parent.isRoutePreviewMode, !parent.isLiveStopEditorMode else {
                return
            }
            autoRecenterTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8.0))
                guard !Task.isCancelled, let self else { return }
                if !self.parent.isRoutePreviewMode && !self.parent.isLiveStopEditorMode {
                    self.parent.isFollowingUser = true
                }
            }
        }

        // MARK: Gestures

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began,
                  let mapView = recognizer.view as? MKMapView else { return }
            let pt = recognizer.location(in: mapView)
            let coord = mapView.convert(pt, toCoordinateFrom: mapView)
            parent.onLongPressCoordinate?(coord)
        }

        @objc func handleBackgroundTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let mapView = recognizer.view as? MKMapView else { return }
            let pt = recognizer.location(in: mapView)
            if let hit = mapView.hitTest(pt, with: nil), hit is MKAnnotationView || hit.superview is MKAnnotationView {
                return
            }
            parent.onMapTappedBackground?()
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        // MARK: Geo Math

        private func offsetCoordinate(
            _ origin: CLLocationCoordinate2D,
            distanceMeters: Double,
            bearingDegrees: Double
        ) -> CLLocationCoordinate2D {
            let earthRadius = 6_371_000.0
            let angDist = distanceMeters / earthRadius
            let brng = bearingDegrees * .pi / 180.0
            let lat1 = origin.latitude * .pi / 180.0
            let lon1 = origin.longitude * .pi / 180.0

            let lat2 = asin(sin(lat1) * cos(angDist) + cos(lat1) * sin(angDist) * cos(brng))
            let lon2 = lon1 + atan2(sin(brng) * sin(angDist) * cos(lat1), cos(angDist) - sin(lat1) * sin(lat2))
            return CLLocationCoordinate2D(latitude: lat2 * 180.0 / .pi, longitude: lon2 * 180.0 / .pi)
        }

        private func interpolatedCoordinate(
            from a: CLLocationCoordinate2D,
            to b: CLLocationCoordinate2D,
            fraction t: Double
        ) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(
                latitude: a.latitude + (b.latitude - a.latitude) * t,
                longitude: a.longitude + (b.longitude - a.longitude) * t
            )
        }

        private func shortestAngleDelta(from a: Double, to b: Double) -> Double {
            var d = (b - a).truncatingRemainder(dividingBy: 360.0)
            if d > 180.0 { d -= 360.0 }
            if d < -180.0 { d += 360.0 }
            return d
        }
    }
}

private extension UIColor {
    convenience init(shHex: String) {
        var cleaned = shHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        var rgb: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&rgb)
        if cleaned.count == 6 {
            self.init(
                red: CGFloat((rgb >> 16) & 0xFF) / 255.0,
                green: CGFloat((rgb >> 8) & 0xFF) / 255.0,
                blue: CGFloat(rgb & 0xFF) / 255.0,
                alpha: 1.0
            )
        } else {
            self.init(red: 0.0, green: 0.80, blue: 1.0, alpha: 1.0)
        }
    }
}

#endif
