import SwiftUI
import CoreLocation
import ShioriMapCoreSwift

/// User-configurable display mode for complex junctions (ramps, forks, elevated interchanges).
public enum SHJunctionFallbackMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case topDownTactical = "topDownTactical"
    case signboardAndLaneCard = "signboardAndLaneCard"
    case customImagesOnly = "customImagesOnly"

    public var id: String { rawValue }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch self {
        case .topDownTactical:
            switch lang {
            case .traditionalChinese: return "即時互動路口俯視圖（預設）"
            case .english: return "Live Tactical Top-Down Map (Default)"
            case .japanese: return "リアルタイム交差点俯瞰マップ（標準）"
            }
        case .signboardAndLaneCard:
            switch lang {
            case .traditionalChinese: return "精簡路牌與車道放大卡"
            case .english: return "Signboard & Lane Card"
            case .japanese: return "看板・車線拡大カード"
            }
        case .customImagesOnly:
            switch lang {
            case .traditionalChinese: return "僅顯示已匯入的自繪路口圖"
            case .english: return "Custom Junction Images Only"
            case .japanese: return "インポート済み交差点図のみ表示"
            }
        }
    }
}

/// Snapshot passed to `JunctionFallbackSchematicView` for upcoming ramps, forks, and complex junctions.
public struct SHJunctionFallbackPayload: Sendable, Equatable {
    public let junctionKey: String
    public let maneuver: SHManeuverKind
    public let roadName: String
    public let signpostText: String?
    public let signpostBoardStyle: UInt8
    public let laneCount: UInt8
    public let recommendedLaneMask: UInt8
    public let laneArrowMasks: [UInt16]
    public let geometry: SHJunctionLocalGeometry?

    public init(
        junctionKey: String,
        maneuver: SHManeuverKind,
        roadName: String,
        signpostText: String?,
        signpostBoardStyle: UInt8,
        laneCount: UInt8,
        recommendedLaneMask: UInt8,
        laneArrowMasks: [UInt16],
        geometry: SHJunctionLocalGeometry?
    ) {
        self.junctionKey = junctionKey
        self.maneuver = maneuver
        self.roadName = roadName
        self.signpostText = signpostText
        self.signpostBoardStyle = signpostBoardStyle
        self.laneCount = laneCount
        self.recommendedLaneMask = recommendedLaneMask
        self.laneArrowMasks = laneArrowMasks
        self.geometry = geometry
    }
}

/// High-clarity live tactical top-down junction view (v3.0.6):
/// - Live directional user location puck projected into the heading-up local junction frame with heading cone.
/// - Strict vertical-layer isolation: overlapping viaducts/surface/underpass roads on other vertical levels are
///   rendered faintly semi-transparent underneath so only the active driving level stands out.
/// - Clear fork & road direction cues: competing fork branches carry directional chevrons + non-colliding road
///   name badges, fork gore apex spotlight, and subtle one-way ticks on context roads.
/// - Animated directional route guidance: glowing gradient active corridor + marching directional chevrons +
///   viewport-clipped bold exit arrowhead that is always visible inside the card.
public struct JunctionFallbackSchematicView: View {
    public let payload: SHJunctionFallbackPayload
    public let distanceMeters: Double
    public let mode: SHJunctionFallbackMode
    public let theme: ThemeManager
    public let isLandscape: Bool
    public let userCoordinate: CLLocationCoordinate2D?
    public let userHeadingDegrees: Double
    public let onDismiss: () -> Void

    public init(
        payload: SHJunctionFallbackPayload,
        distanceMeters: Double,
        mode: SHJunctionFallbackMode,
        theme: ThemeManager,
        isLandscape: Bool,
        userCoordinate: CLLocationCoordinate2D? = nil,
        userHeadingDegrees: Double = 0.0,
        onDismiss: @escaping () -> Void
    ) {
        self.payload = payload
        self.distanceMeters = distanceMeters
        self.mode = mode
        self.theme = theme
        self.isLandscape = isLandscape
        self.userCoordinate = userCoordinate
        self.userHeadingDegrees = userHeadingDegrees
        self.onDismiss = onDismiss
    }

    private var cardHeight: CGFloat { isLandscape ? 140 : 188 }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if mode == .topDownTactical, let geom = payload.geometry, !geom.segments.isEmpty {
                    topDownTacticalCanvas(geom: geom)
                } else {
                    signboardAndLaneCard
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: cardHeight)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.26), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 6)

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.68))
                    .padding(7)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("關閉路口俯視圖")
        }
        .transition(AnyTransition.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Mode A: Live Heading-Up Tactical Top-Down Junction Map

    private func topDownTacticalCanvas(geom: SHJunctionLocalGeometry) -> some View {
        let isDark = theme.effectiveDarkMapMode
        let bgTop = isDark ? Color(hex: "#08101E") : Color(hex: "#E6EEF8")
        let bgBottom = isDark ? Color(hex: "#101E36") : Color(hex: "#D4E2F2")
        let routeAccent = theme.routeGlowColor
        let hasOtherLayer = geom.segments.contains { $0.isOtherVerticalLayer }
        let chosenRoadName = payload.roadName

        return ZStack {
            LinearGradient(colors: [bgTop, bgBottom], startPoint: .top, endPoint: .bottom)

            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                let elapsed = timeline.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    let radius = max(75.0, geom.radiusMeters)
                    // Shift junction anchor slightly above vertical midpoint so the approaching
                    // live puck below and diverging fork branches above both have generous room.
                    let scale = min(size.width, size.height) / CGFloat(radius * 1.42)
                    let centerX = size.width * 0.50
                    let centerY = size.height * 0.44

                    func mapPt(_ pt: CGPoint) -> CGPoint {
                        CGPoint(x: centerX + pt.x * scale, y: centerY - pt.y * scale)
                    }

                    // 0. Subtle tactical distance rings (50m & 100m) centered on the fork
                    let ringColor = isDark ? Color.white.opacity(0.055) : Color.black.opacity(0.06)
                    for ringM in [50.0, 100.0] {
                        let r = CGFloat(ringM) * scale
                        let rect = CGRect(x: centerX - r, y: centerY - r, width: r * 2, height: r * 2)
                        ctx.stroke(
                            Path(ellipseIn: rect),
                            with: .color(ringColor),
                            style: StrokeStyle(lineWidth: 0.9, dash: [4, 4])
                        )
                    }

                    // 1. LAYER 1 — Other Vertical Layer (overlapping elevated viaducts / surface roads / underpasses)
                    // Strictly underneath, faintly semi-transparent & dashed so it never obscures the active layer.
                    let ghostColor = isDark ? Color(hex: "#6B86B0").opacity(0.16) : Color(hex: "#4A6182").opacity(0.20)
                    for seg in geom.segments where seg.isOtherVerticalLayer && !seg.isOnActiveRoute && seg.points.count >= 2 {
                        let mapped = seg.points.map(mapPt)
                        let path = Self.polylinePath(mapped)
                        let baseW = Self.roadWidth(frc: seg.frc, isRamp: seg.isRamp) * 0.72
                        ctx.stroke(
                            path,
                            with: .color(ghostColor),
                            style: StrokeStyle(lineWidth: baseW, lineCap: .round, lineJoin: .round, dash: [5, 4])
                        )
                    }

                    // 2. LAYER 2 — Same-Layer Context Roads (non-route, non-competing) + subtle one-way ticks
                    for seg in geom.segments where !seg.isOtherVerticalLayer && !seg.isOnActiveRoute && !seg.isCompetingFork && seg.points.count >= 2 {
                        let mapped = seg.points.map(mapPt)
                        let path = Self.polylinePath(mapped)
                        let baseW = Self.roadWidth(frc: seg.frc, isRamp: seg.isRamp) * 0.86
                        let casingColor = isDark ? Color(hex: "#050A14").opacity(0.75) : Color.black.opacity(0.16)
                        let coreColor: Color = {
                            if seg.frc == 0 { return isDark ? Color(hex: "#193F35") : Color(hex: "#7EB9A0") }
                            if seg.frc == 1 || seg.isRamp { return isDark ? Color(hex: "#21395E") : Color(hex: "#9BB7DB") }
                            return isDark ? Color(hex: "#263754") : Color(hex: "#C7D5E8")
                        }()
                        ctx.stroke(path, with: .color(casingColor), style: StrokeStyle(lineWidth: baseW + 2.0, lineCap: .round, lineJoin: .round))
                        ctx.stroke(path, with: .color(coreColor), style: StrokeStyle(lineWidth: baseW, lineCap: .round, lineJoin: .round))

                        // Subtle one-way directional flow tick on one-way context roads
                        if seg.onewayFlags == 1 || seg.onewayFlags == 2 {
                            let oriented = (seg.onewayFlags == 2) ? Array(mapped.reversed()) : mapped
                            if let sample = Self.samplePolyline(oriented, atFraction: 0.50),
                               Self.polylineLength(oriented) >= 26.0,
                               CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 16).contains(sample.point) {
                                Self.drawChevron(
                                    in: &ctx,
                                    at: sample.point,
                                    angle: sample.angle,
                                    size: 3.6,
                                    color: isDark ? Color.white.opacity(0.28) : Color(hex: "#2B4366").opacity(0.32),
                                    lineWidth: 1.3
                                )
                            }
                        }
                    }

                    // 3. LAYER 3 — Competing Fork Branches (clear contrast + outward chevron + muted branch label)
                    let labelSafeRect = CGRect(x: 16, y: 36, width: max(20, size.width - 52), height: max(20, size.height - 76))
                    var placedLabelRects: [CGRect] = []
                    for seg in geom.segments where seg.isCompetingFork && !seg.isOnActiveRoute && seg.points.count >= 2 {
                        let mapped = seg.points.map(mapPt)
                        let path = Self.polylinePath(mapped)
                        let baseW = max(6.8, Self.roadWidth(frc: seg.frc, isRamp: seg.isRamp))
                        let casingColor = isDark ? Color(hex: "#040914").opacity(0.90) : Color.black.opacity(0.26)
                        let branchCore = isDark ? Color(hex: "#46638F") : Color(hex: "#8AA8CF")
                        ctx.stroke(path, with: .color(casingColor), style: StrokeStyle(lineWidth: baseW + 2.8, lineCap: .round, lineJoin: .round))
                        ctx.stroke(path, with: .color(branchCore), style: StrokeStyle(lineWidth: baseW, lineCap: .round, lineJoin: .round))

                        // Outward directional chevron along the visible portion of this competing branch
                        // (C++ guarantees `seg.points` runs outward away from the fork apex!)
                        let clippedBranch = Self.clipPolylinePrefix(mapped, to: CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 16))
                        let branchLen = Self.polylineLength(clippedBranch)
                        if branchLen >= 22.0 {
                            if let mid = Self.samplePolyline(clippedBranch, atDistance: min(branchLen * 0.52, max(18.0, branchLen - 12.0))) {
                                Self.drawChevron(
                                    in: &ctx,
                                    at: mid.point,
                                    angle: mid.angle,
                                    size: 5.0,
                                    color: isDark ? Color.white.opacity(0.62) : Color.white.opacity(0.88),
                                    lineWidth: 1.8
                                )
                            }
                        }

                        // Compact muted road-name pill for distinct competing branch
                        let bName = seg.roadName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if bName.count >= 2, bName != chosenRoadName, branchLen >= 28.0,
                           let anchor = Self.samplePolyline(clippedBranch, atFraction: 0.62),
                           labelSafeRect.contains(anchor.point) {
                            let shortName = bName.count > 8 ? String(bName.prefix(8)) + "…" : bName
                            let estW = CGFloat(shortName.count) * 9.5 + 14.0
                            let estH: CGFloat = 17.0
                            let pillRect = CGRect(
                                x: min(max(labelSafeRect.minX, anchor.point.x - estW * 0.5), labelSafeRect.maxX - estW),
                                y: min(max(labelSafeRect.minY, anchor.point.y - estH * 0.5), labelSafeRect.maxY - estH),
                                width: estW,
                                height: estH
                            )
                            let collides = placedLabelRects.contains { $0.insetBy(dx: -4, dy: -3).intersects(pillRect) }
                            if !collides {
                                placedLabelRects.append(pillRect)
                                let pillPath = Path(roundedRect: pillRect, cornerRadius: 5)
                                ctx.fill(pillPath, with: .color(isDark ? Color(hex: "#0A1426").opacity(0.82) : Color.white.opacity(0.86)))
                                ctx.stroke(pillPath, with: .color(isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.16)), lineWidth: 0.7)
                                let txt = Text(shortName)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(isDark ? Color.white.opacity(0.76) : Color(hex: "#233654"))
                                ctx.draw(txt, at: CGPoint(x: pillRect.midX, y: pillRect.midY), anchor: .center)
                            }
                        }
                    }

                    // 4. LAYER 4 — Active Route Corridor + Animated Marching Chevrons + Fork Spotlight + Clipped Exit Arrow
                    let mappedRoute = geom.activeRoutePoints.map(mapPt)
                    if mappedRoute.count >= 2 {
                        let routePath = Self.polylinePath(mappedRoute)
                        let routeStartPt = mappedRoute.first ?? CGPoint(x: centerX, y: size.height)
                        let routeEndPt = mappedRoute.last ?? CGPoint(x: centerX, y: 0)
                        let routeGradient = Gradient(colors: [
                            routeAccent,
                            Color(hex: "#38D9FF")
                        ])

                        // Wide soft outer aura + crisp dark separator casing + luminous gradient core
                        ctx.stroke(routePath, with: .color(routeAccent.opacity(0.30)), style: StrokeStyle(lineWidth: 20.0, lineCap: .round, lineJoin: .round))
                        ctx.stroke(routePath, with: .color(Color.black.opacity(isDark ? 0.72 : 0.34)), style: StrokeStyle(lineWidth: 13.4, lineCap: .round, lineJoin: .round))
                        ctx.stroke(
                            routePath,
                            with: .linearGradient(routeGradient, startPoint: routeStartPt, endPoint: routeEndPt),
                            style: StrokeStyle(lineWidth: 9.2, lineCap: .round, lineJoin: .round)
                        )

                        // Clip active route to padded viewport so animated chevrons & exit arrowhead stay 100% visible!
                        let visibleRouteRect = CGRect(origin: .zero, size: size).insetBy(dx: 18, dy: 22)
                        let visibleRoute = Self.clipPolylineVisible(mappedRoute, to: visibleRouteRect)
                        let visLen = Self.polylineLength(visibleRoute)

                        // Animated marching directional white chevrons flowing forward along the active route
                        if visLen >= 22.0 {
                            let spacing: CGFloat = 19.0
                            let phase = CGFloat((elapsed * 26.0).truncatingRemainder(dividingBy: Double(spacing)))
                            var d = phase
                            let maxChevronD = max(0.0, visLen - 16.0)
                            while d < maxChevronD {
                                if d >= 8.0, let s = Self.samplePolyline(visibleRoute, atDistance: d) {
                                    // Smooth fade near entrance & exit tip
                                    let fadeIn = min(1.0, (d - 8.0) / 14.0)
                                    let fadeOut = min(1.0, (maxChevronD - d) / 14.0)
                                    let alpha = 0.90 * max(0.15, min(fadeIn, fadeOut))
                                    Self.drawChevron(
                                        in: &ctx,
                                        at: s.point,
                                        angle: s.angle,
                                        size: 4.5,
                                        color: Color.white.opacity(alpha),
                                        lineWidth: 2.1
                                    )
                                }
                                d += spacing
                            }
                        }

                        // Fork Gore Spotlight rings at every detected diverging fork apex
                        let pulse01 = 0.5 + 0.5 * sin(elapsed * 3.4)
                        if !geom.forkPoints.isEmpty {
                            for fp in geom.forkPoints {
                                let p = mapPt(fp)
                                guard CGRect(origin: .zero, size: size).insetBy(dx: 10, dy: 14).contains(p) else { continue }
                                let haloR: CGFloat = 8.5 + CGFloat(pulse01) * 4.5
                                let haloRect = CGRect(x: p.x - haloR, y: p.y - haloR, width: haloR * 2, height: haloR * 2)
                                ctx.stroke(
                                    Path(ellipseIn: haloRect),
                                    with: .color(Color(hex: "#5CE6FF").opacity(0.42 - pulse01 * 0.22)),
                                    lineWidth: 1.6
                                )
                                let coreR: CGFloat = 3.8
                                let coreRect = CGRect(x: p.x - coreR, y: p.y - coreR, width: coreR * 2, height: coreR * 2)
                                ctx.fill(Path(ellipseIn: coreRect), with: .color(.white))
                                ctx.stroke(Path(ellipseIn: coreRect), with: .color(routeAccent), lineWidth: 1.6)
                            }
                        } else {
                            // Subtle junction anchor dot when no explicit fork node was tagged
                            let dotRect = CGRect(x: centerX - 4.0, y: centerY - 4.0, width: 8, height: 8)
                            ctx.fill(Path(ellipseIn: dotRect), with: .color(.white))
                            ctx.stroke(Path(ellipseIn: dotRect), with: .color(routeAccent), lineWidth: 1.8)
                        }

                        // Always-visible bold exit arrowhead at the exact visible exit tip of the active route
                        if visibleRoute.count >= 2, let tip = visibleRoute.last {
                            let tipSample = Self.samplePolyline(visibleRoute, atDistance: max(0.0, visLen - 1.0))
                            let angle = tipSample?.angle ?? {
                                let prev = visibleRoute[visibleRoute.count - 2]
                                return atan2(tip.y - prev.y, tip.x - prev.x)
                            }()
                            Self.drawExitArrowhead(in: &ctx, tip: tip, angle: angle, accent: routeAccent)
                        }
                    }

                    // 5. LAYER 5 — Live Directional User Location Puck (projected in real time!)
                    if let userCoord = userCoordinate,
                       (abs(geom.centerLatitude) > 0.1 || abs(geom.centerLongitude) > 0.1) {
                        let localUser = Self.projectUserToLocalMeters(
                            user: userCoord,
                            centerLat: geom.centerLatitude,
                            centerLon: geom.centerLongitude,
                            approachHeadingDeg: geom.approachHeadingDegrees
                        )
                        let rawPx = mapPt(localUser)
                        let relHdgRad = (userHeadingDegrees - geom.approachHeadingDegrees) * .pi / 180.0
                        let safeBox = CGRect(x: 18, y: 24, width: size.width - 36, height: size.height - 58)
                        let pulse01 = 0.5 + 0.5 * sin(elapsed * 4.2)

                        if safeBox.contains(rawPx) {
                            Self.drawDirectionalUserPuck(
                                in: &ctx,
                                at: rawPx,
                                relHeadingRad: relHdgRad,
                                pulse01: pulse01,
                                isClampedApproach: false,
                                accent: routeAccent
                            )
                        } else if rawPx.y > safeBox.maxY && localUser.y > -(radius * 2.4) {
                            // Driver is still approaching from upstream of the card box:
                            // pin cleanly along the bottom approach edge aligned with the route entry!
                            let approachX: CGFloat = {
                                if let entry = Self.routeEntryX(mappedRoute, atY: safeBox.maxY) {
                                    return min(max(safeBox.minX + 10, entry), safeBox.maxX - 10)
                                }
                                return min(max(safeBox.minX + 10, rawPx.x), safeBox.maxX - 10)
                            }()
                            Self.drawDirectionalUserPuck(
                                in: &ctx,
                                at: CGPoint(x: approachX, y: safeBox.maxY),
                                relHeadingRad: relHdgRad,
                                pulse01: pulse01,
                                isClampedApproach: true,
                                accent: routeAccent
                            )
                        }
                    }
                }
            }

            // Compact HUD overlays: Top-left Signboard/Road badge + Bottom tactical bar (distance + lanes/layer chip)
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    signboardBadgePill
                    Spacer(minLength: 30)
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)

                Spacer(minLength: 0)

                HStack(alignment: .center, spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: payload.maneuver.sfSymbolName)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color(hex: "#48DEFF"))
                        Text(formatDist(distanceMeters))
                            .font(.system(size: 12, weight: .heavy, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))

                    Spacer(minLength: 0)

                    if payload.laneCount > 0 {
                        compactLaneStrip
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: hasOtherLayer ? "square.stack.3d.up.fill" : "location.north.fill")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Color(hex: "#5CE6FF"))
                            Text(
                                hasOtherLayer
                                    ? theme.tr("圖層分離", "Layer Filter", "立体分離")
                                    : theme.tr("即時俯視", "Live Top-Down", "リアルタイム俯瞰")
                            )
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.84))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.black.opacity(0.54), in: Capsule())
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - Tactical Canvas Geometry & Drawing Helpers

    private static func roadWidth(frc: UInt8, isRamp: Bool) -> CGFloat {
        if frc == 0 { return 10.6 }
        if frc == 1 || isRamp { return 8.8 }
        if frc <= 3 { return 7.6 }
        if frc <= 5 { return 5.8 }
        return 4.2
    }

    private static func polylinePath(_ pts: [CGPoint]) -> Path {
        var path = Path()
        guard let first = pts.first else { return path }
        path.move(to: first)
        for p in pts.dropFirst() {
            path.addLine(to: p)
        }
        return path
    }

    private static func polylineLength(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 0..<(pts.count - 1) {
            total += hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
        }
        return total
    }

    private static func samplePolyline(_ pts: [CGPoint], atFraction frac: CGFloat) -> (point: CGPoint, angle: CGFloat)? {
        let total = polylineLength(pts)
        guard total > 1e-3 else { return nil }
        return samplePolyline(pts, atDistance: total * min(max(frac, 0), 1))
    }

    private static func samplePolyline(_ pts: [CGPoint], atDistance dist: CGFloat) -> (point: CGPoint, angle: CGFloat)? {
        guard pts.count >= 2 else { return nil }
        var acc: CGFloat = 0
        for i in 0..<(pts.count - 1) {
            let a = pts[i]
            let b = pts[i + 1]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let segLen = hypot(dx, dy)
            guard segLen > 1e-4 else { continue }
            if acc + segLen >= dist || i == pts.count - 2 {
                let t = min(max((dist - acc) / segLen, 0), 1)
                return (CGPoint(x: a.x + dx * t, y: a.y + dy * t), atan2(dy, dx))
            }
            acc += segLen
        }
        return nil
    }

    /// Liang-Barsky parametric segment clip against `rect`, returning clipped `(t0, t1)` in `[0, 1]`.
    private static func clipSegmentParams(_ a: CGPoint, _ b: CGPoint, to rect: CGRect) -> (CGFloat, CGFloat)? {
        let dx = b.x - a.x
        let dy = b.y - a.y
        var t0: CGFloat = 0
        var t1: CGFloat = 1
        let checks: [(CGFloat, CGFloat)] = [
            (-dx, a.x - rect.minX),
            (dx, rect.maxX - a.x),
            (-dy, a.y - rect.minY),
            (dy, rect.maxY - a.y)
        ]
        for (p, q) in checks {
            if abs(p) < 1e-9 {
                if q < 0 { return nil }
            } else {
                let r = q / p
                if p < 0 {
                    if r > t1 { return nil }
                    if r > t0 { t0 = r }
                } else {
                    if r < t0 { return nil }
                    if r < t1 { t1 = r }
                }
            }
        }
        return t0 <= t1 ? (t0, t1) : nil
    }

    /// Clips the active route polyline to the continuous visible sub-path inside `rect`.
    private static func clipPolylineVisible(_ pts: [CGPoint], to rect: CGRect) -> [CGPoint] {
        guard pts.count >= 2 else { return pts }
        var out: [CGPoint] = []
        for i in 0..<(pts.count - 1) {
            let a = pts[i]
            let b = pts[i + 1]
            if let (t0, t1) = clipSegmentParams(a, b, to: rect) {
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if let last = out.last {
                    if hypot(last.x - p0.x, last.y - p0.y) > 0.5 {
                        out.append(p0)
                    }
                } else {
                    out.append(p0)
                }
                if hypot(p1.x - p0.x, p1.y - p0.y) > 0.5 {
                    out.append(p1)
                }
            } else if !out.isEmpty {
                // Stop once the route cleanly exits the viewport so the exit arrow sits at the true exit edge
                break
            }
        }
        return out.count >= 2 ? out : pts
    }

    /// Clips a branch starting inside/near the fork until it leaves `rect`.
    private static func clipPolylinePrefix(_ pts: [CGPoint], to rect: CGRect) -> [CGPoint] {
        guard pts.count >= 2 else { return pts }
        var out: [CGPoint] = []
        for i in 0..<(pts.count - 1) {
            let a = pts[i]
            let b = pts[i + 1]
            if let (t0, t1) = clipSegmentParams(a, b, to: rect) {
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if out.isEmpty { out.append(p0) }
                if hypot(p1.x - (out.last?.x ?? p0.x), p1.y - (out.last?.y ?? p0.y)) > 0.5 {
                    out.append(p1)
                }
                if t1 < 0.999 { break }
            } else if !out.isEmpty {
                break
            }
        }
        return out
    }

    private static func drawChevron(
        in ctx: inout GraphicsContext,
        at pt: CGPoint,
        angle: CGFloat,
        size: CGFloat,
        color: Color,
        lineWidth: CGFloat
    ) {
        let wing: CGFloat = 0.72
        let tip = CGPoint(x: pt.x + size * 0.45 * cos(angle), y: pt.y + size * 0.45 * sin(angle))
        let left = CGPoint(x: tip.x - size * 1.35 * cos(angle - wing), y: tip.y - size * 1.35 * sin(angle - wing))
        let right = CGPoint(x: tip.x - size * 1.35 * cos(angle + wing), y: tip.y - size * 1.35 * sin(angle + wing))
        var p = Path()
        p.move(to: left)
        p.addLine(to: tip)
        p.addLine(to: right)
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
    }

    private static func drawExitArrowhead(
        in ctx: inout GraphicsContext,
        tip: CGPoint,
        angle: CGFloat,
        accent: Color
    ) {
        let headLen: CGFloat = 15.5
        let wingAngle: CGFloat = 0.58
        var arrow = Path()
        arrow.move(to: tip)
        arrow.addLine(to: CGPoint(x: tip.x - headLen * cos(angle - wingAngle), y: tip.y - headLen * sin(angle - wingAngle)))
        arrow.addLine(to: CGPoint(x: tip.x - headLen * 0.52 * cos(angle), y: tip.y - headLen * 0.52 * sin(angle)))
        arrow.addLine(to: CGPoint(x: tip.x - headLen * cos(angle + wingAngle), y: tip.y - headLen * sin(angle + wingAngle)))
        arrow.closeSubpath()

        ctx.stroke(arrow, with: .color(Color.black.opacity(0.55)), style: StrokeStyle(lineWidth: 4.0, lineJoin: .round))
        ctx.fill(arrow, with: .color(.white))
        ctx.stroke(arrow, with: .color(accent), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
    }

    /// Projects live WGS84 user location into the junction's heading-up local meters (+X right, +Y ahead).
    private static func projectUserToLocalMeters(
        user: CLLocationCoordinate2D,
        centerLat: Double,
        centerLon: Double,
        approachHeadingDeg: Double
    ) -> CGPoint {
        let cosLat = cos(centerLat * .pi / 180.0)
        let dx = (user.longitude - centerLon) * 111_320.0 * cosLat
        let dy = (user.latitude - centerLat) * 110_540.0
        let rad = approachHeadingDeg * .pi / 180.0
        let sinH = sin(rad)
        let cosH = cos(rad)
        let localX = dx * cosH - dy * sinH
        let localY = dx * sinH + dy * cosH
        return CGPoint(x: localX, y: localY)
    }

    /// Finds the horizontal X where the mapped active route crosses near `targetY` (for smooth bottom-edge clamping).
    private static func routeEntryX(_ mappedRoute: [CGPoint], atY targetY: CGFloat) -> CGFloat? {
        guard mappedRoute.count >= 2 else { return nil }
        for i in 0..<(mappedRoute.count - 1) {
            let a = mappedRoute[i]
            let b = mappedRoute[i + 1]
            if (a.y >= targetY && b.y <= targetY) || (a.y <= targetY && b.y >= targetY) {
                let dy = b.y - a.y
                if abs(dy) > 1e-3 {
                    let t = (targetY - a.y) / dy
                    return a.x + (b.x - a.x) * t
                }
            }
        }
        return mappedRoute.first?.x
    }

    /// Draws the live directional user puck: forward translucent FOV cone + pulsing GPS halo + crisp directional arrow.
    private static func drawDirectionalUserPuck(
        in ctx: inout GraphicsContext,
        at pt: CGPoint,
        relHeadingRad: Double,
        pulse01: Double,
        isClampedApproach: Bool,
        accent: Color
    ) {
        // Canvas angle where 0 rad heading = straight UP (-pi/2 in screen coords)
        let screenAngle = CGFloat(relHeadingRad) - (.pi * 0.5)
        let coneLen: CGFloat = isClampedApproach ? 24.0 : 32.0
        let halfFov: CGFloat = 0.44 // ~25 deg half-angle

        // 1. Forward directional headlight cone
        var cone = Path()
        cone.move(to: pt)
        cone.addArc(
            center: pt,
            radius: coneLen,
            startAngle: Angle(radians: Double(screenAngle - halfFov)),
            endAngle: Angle(radians: Double(screenAngle + halfFov)),
            clockwise: false
        )
        cone.closeSubpath()
        let coneTip = CGPoint(x: pt.x + coneLen * cos(screenAngle), y: pt.y + coneLen * sin(screenAngle))
        ctx.fill(
            cone,
            with: .linearGradient(
                Gradient(colors: [Color(hex: "#4CE0FF").opacity(0.42), Color(hex: "#4CE0FF").opacity(0.0)]),
                startPoint: pt,
                endPoint: coneTip
            )
        )

        // 2. Pulsing outer GPS aura
        let auraR: CGFloat = (isClampedApproach ? 10.5 : 12.0) + CGFloat(pulse01) * 4.5
        let auraRect = CGRect(x: pt.x - auraR, y: pt.y - auraR, width: auraR * 2, height: auraR * 2)
        ctx.fill(
            Path(ellipseIn: auraRect),
            with: .color(accent.opacity(0.28 - pulse01 * 0.16))
        )

        // 3. Dark drop shadow + bright white circular puck collar
        let baseR: CGFloat = isClampedApproach ? 8.2 : 9.4
        let shadowRect = CGRect(x: pt.x - (baseR + 1.6), y: pt.y - (baseR + 1.6), width: (baseR + 1.6) * 2, height: (baseR + 1.6) * 2)
        ctx.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(0.55)))

        let rimRect = CGRect(x: pt.x - baseR, y: pt.y - baseR, width: baseR * 2, height: baseR * 2)
        ctx.fill(Path(ellipseIn: rimRect), with: .color(.white))

        // 4. Inner directional navigation chevron rotated to live heading
        let tipLen: CGFloat = baseR * 0.78
        let backLen: CGFloat = baseR * 0.62
        let sideAng: CGFloat = 2.42
        let pTip = CGPoint(x: pt.x + tipLen * cos(screenAngle), y: pt.y + tipLen * sin(screenAngle))
        let pLeft = CGPoint(x: pt.x + backLen * cos(screenAngle - sideAng), y: pt.y + backLen * sin(screenAngle - sideAng))
        let pNotch = CGPoint(x: pt.x - baseR * 0.24 * cos(screenAngle), y: pt.y - baseR * 0.24 * sin(screenAngle))
        let pRight = CGPoint(x: pt.x + backLen * cos(screenAngle + sideAng), y: pt.y + backLen * sin(screenAngle + sideAng))

        var puckArrow = Path()
        puckArrow.move(to: pTip)
        puckArrow.addLine(to: pLeft)
        puckArrow.addLine(to: pNotch)
        puckArrow.addLine(to: pRight)
        puckArrow.closeSubpath()
        ctx.fill(puckArrow, with: .color(Color(hex: "#0A66FF")))
    }

    // MARK: - Mode B: Clean Overhead Signboard & Lane Card

    private var signboardAndLaneCard: some View {
        let boardBg: Color = payload.signpostBoardStyle == 1
            ? Color(hex: "#0D6E42")
            : (payload.signpostBoardStyle == 2 ? Color(hex: "#134B96") : Color(hex: "#16243D"))

        return ZStack {
            LinearGradient(
                colors: [boardBg, boardBg.opacity(0.86)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: payload.maneuver.sfSymbolName)
                        .font(.system(size: isLandscape ? 26 : 32, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(formatDist(distanceMeters))
                            .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                        Text(payload.signpostText?.isEmpty == false ? payload.signpostText! : payload.roadName)
                            .font(.system(size: isLandscape ? 16 : 18, weight: .heavy))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 26)
                }

                Spacer(minLength: 0)

                HStack {
                    if payload.laneCount > 0 {
                        compactLaneStrip
                    }
                    Spacer()
                    if payload.signpostText?.isEmpty == false && !payload.roadName.isEmpty {
                        Text(payload.roadName)
                            .font(.caption.bold())
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var signboardBadgePill: some View {
        let title = (payload.signpostText?.isEmpty == false) ? payload.signpostText! : payload.roadName
        if !title.isEmpty {
            let pillColor: Color = payload.signpostBoardStyle == 1
                ? Color(hex: "#0E7A48")
                : (payload.signpostBoardStyle == 2 ? Color(hex: "#1D56A8") : Color.black.opacity(0.68))
            HStack(spacing: 5) {
                Image(systemName: "signpost.right.fill")
                    .font(.system(size: 10, weight: .bold))
                Text(title)
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(pillColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.7)
            )
        }
    }

    private var compactLaneStrip: some View {
        let count = Int(min(payload.laneCount, 8))
        return HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { idx in
                let isRec = ((payload.recommendedLaneMask >> idx) & 1) != 0
                let mask: UInt16 = idx < payload.laneArrowMasks.count ? payload.laneArrowMasks[idx] : 1
                Image(systemName: laneSymbol(for: mask))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isRec ? Color.white : Color.white.opacity(0.42))
                    .frame(width: 20, height: 22)
                    .background(
                        isRec ? theme.routeGlowColor.opacity(0.88) : Color.black.opacity(0.54),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func laneSymbol(for mask: UInt16) -> String {
        // Lane arrow mask bits (routing.snet): straight 0x02, right 0x08, left 0x20, U-turn 0x80
        let straight = (mask & 0x02) != 0
        let right = (mask & 0x08) != 0
        let left = (mask & 0x20) != 0
        if (mask & 0x80) != 0 && !straight && !right && !left { return "arrow.uturn.down" }
        if left && !straight && !right { return "arrow.turn.up.left" }
        if right && !straight && !left { return "arrow.turn.up.right" }
        if left && straight { return "arrow.up.left" }
        if right && straight { return "arrow.up.right" }
        return "arrow.up"
    }

    private func formatDist(_ meters: Double) -> String {
        if meters < 8.0 {
            return theme.tr("即將通過", "Now", "まもなく")
        }
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        return "\(max(10, Int((meters / 10.0).rounded() * 10))) m"
    }
}
