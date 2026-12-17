import SwiftUI
import ShioriMapCoreSwift

/// User-configurable fallback display mode when an upcoming complex junction does not yet have
/// a custom-drawn image in `junctions.spack`.
public enum SHJunctionFallbackMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case topDownTactical = "topDownTactical"
    case signboardAndLaneCard = "signboardAndLaneCard"
    case customImagesOnly = "customImagesOnly"

    public var id: String { rawValue }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch self {
        case .topDownTactical:
            switch lang {
            case .traditionalChinese: return "車頭朝上路口俯視圖（預設）"
            case .english: return "Top-Down Tactical Intersection Map (Default)"
            case .japanese: return "進行方向上・交差点俯瞰マップ（標準）"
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

/// Snapshot passed to `JunctionFallbackSchematicView` whenever an upcoming ramp/fork/complex intersection
/// has no custom artwork in `junctions.spack` yet.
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

/// High-clarity fallback junction card shown automatically for intersections not yet drawn in `junctions.spack`.
/// Supports:
/// - `.topDownTactical`: 120Hz heading-up real road geometry tactical overview with glowing route chevron,
///   competing branches, overhead highway signboard badge, live distance badge, and lane strip.
/// - `.signboardAndLaneCard`: Clean large overhead signboard + maneuver arrow + lane highlight strip.
public struct JunctionFallbackSchematicView: View {
    public let payload: SHJunctionFallbackPayload
    public let distanceMeters: Double
    public let mode: SHJunctionFallbackMode
    public let theme: ThemeManager
    public let isLandscape: Bool
    public let onDismiss: () -> Void

    public init(
        payload: SHJunctionFallbackPayload,
        distanceMeters: Double,
        mode: SHJunctionFallbackMode,
        theme: ThemeManager,
        isLandscape: Bool,
        onDismiss: @escaping () -> Void
    ) {
        self.payload = payload
        self.distanceMeters = distanceMeters
        self.mode = mode
        self.theme = theme
        self.isLandscape = isLandscape
        self.onDismiss = onDismiss
    }

    private var cardHeight: CGFloat { isLandscape ? 128 : 162 }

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
                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7)
            )
            .shadow(color: .black.opacity(0.24), radius: 14, x: 0, y: 6)

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.65))
                    .padding(7)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("關閉路口俯視圖")
        }
        .transition(AnyTransition.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Mode A: Heading-Up Real-Geometry Tactical Top-Down Map

    private func topDownTacticalCanvas(geom: SHJunctionLocalGeometry) -> some View {
        let isDark = theme.effectiveDarkMapMode
        let bgTop = isDark ? Color(hex: "#0A1324") : Color(hex: "#E6EEF8")
        let bgBottom = isDark ? Color(hex: "#12213B") : Color(hex: "#D7E4F3")
        let routeAccent = theme.routeGlowColor

        return ZStack {
            LinearGradient(colors: [bgTop, bgBottom], startPoint: .top, endPoint: .bottom)

            Canvas { ctx, size in
                let radius = max(75.0, geom.radiusMeters)
                // Map local heading-up meters (+X right, +Y ahead) into canvas pixels,
                // shifting junction center slightly above vertical midpoint so approach leg is crystal clear.
                let scale = min(size.width, size.height) / CGFloat(radius * 1.48)
                let centerX = size.width * 0.5
                let centerY = size.height * 0.50

                func mapPt(_ pt: CGPoint) -> CGPoint {
                    CGPoint(x: centerX + pt.x * scale, y: centerY - pt.y * scale)
                }

                // Subtle tactical radar distance rings (50m & 100m)
                let ringColor = isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.06)
                for ringM in [50.0, 100.0] {
                    let r = CGFloat(ringM) * scale
                    let rect = CGRect(x: centerX - r, y: centerY - r, width: r * 2, height: r * 2)
                    ctx.stroke(Path(ellipseIn: rect), with: .color(ringColor), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }

                // 1. Non-route surrounding roads & competing branches (drawn underneath active route)
                for seg in geom.segments where !seg.isOnActiveRoute && seg.points.count >= 2 {
                    var path = Path()
                    path.move(to: mapPt(seg.points[0]))
                    for p in seg.points.dropFirst() {
                        path.addLine(to: mapPt(p))
                    }
                    let baseWidth: CGFloat = seg.frc <= 1 ? 10.5 : (seg.frc <= 3 ? 8.0 : (seg.frc <= 5 ? 6.0 : 4.2))
                    let casingColor = isDark ? Color(hex: "#060C18").opacity(0.85) : Color.black.opacity(0.18)
                    let coreColor: Color = {
                        if seg.frc == 0 { return isDark ? Color(hex: "#1E5B45") : Color(hex: "#3A9471") }
                        if seg.frc == 1 || seg.isRamp { return isDark ? Color(hex: "#295185") : Color(hex: "#5E8CC7") }
                        return isDark ? Color(hex: "#344A6E") : Color.white.opacity(0.85)
                    }()
                    ctx.stroke(path, with: .color(casingColor), style: StrokeStyle(lineWidth: baseWidth + 2.4, lineCap: .round, lineJoin: .round))
                    ctx.stroke(path, with: .color(coreColor), style: StrokeStyle(lineWidth: baseWidth, lineCap: .round, lineJoin: .round))
                }

                // 2. Active route corridor (luminous glow + bold core + crisp exit arrowhead)
                if geom.activeRoutePoints.count >= 2 {
                    var routePath = Path()
                    let mapped = geom.activeRoutePoints.map(mapPt)
                    routePath.move(to: mapped[0])
                    for p in mapped.dropFirst() {
                        routePath.addLine(to: p)
                    }
                    ctx.stroke(routePath, with: .color(routeAccent.opacity(0.32)), style: StrokeStyle(lineWidth: 16.0, lineCap: .round, lineJoin: .round))
                    ctx.stroke(routePath, with: .color(Color.black.opacity(0.45)), style: StrokeStyle(lineWidth: 10.4, lineCap: .round, lineJoin: .round))
                    ctx.stroke(routePath, with: .color(routeAccent), style: StrokeStyle(lineWidth: 7.4, lineCap: .round, lineJoin: .round))

                    // Crisp white center direction line + arrowhead at end of visible active route
                    ctx.stroke(routePath, with: .color(Color.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round, dash: [6, 6]))

                    if let tip = mapped.last, mapped.count >= 2 {
                        let prev = mapped[mapped.count - 2]
                        let angle = atan2(tip.y - prev.y, tip.x - prev.x)
                        let headLen: CGFloat = 13.0
                        let wingAngle: CGFloat = 0.56
                        var arrow = Path()
                        arrow.move(to: tip)
                        arrow.addLine(to: CGPoint(x: tip.x - headLen * cos(angle - wingAngle), y: tip.y - headLen * sin(angle - wingAngle)))
                        arrow.addLine(to: CGPoint(x: tip.x - headLen * 0.55 * cos(angle), y: tip.y - headLen * 0.55 * sin(angle)))
                        arrow.addLine(to: CGPoint(x: tip.x - headLen * cos(angle + wingAngle), y: tip.y - headLen * sin(angle + wingAngle)))
                        arrow.closeSubpath()
                        ctx.fill(arrow, with: .color(.white))
                        ctx.stroke(arrow, with: .color(routeAccent), lineWidth: 1.5)
                    }
                }

                // 3. Junction center anchor dot
                let dotRect = CGRect(x: centerX - 4.5, y: centerY - 4.5, width: 9, height: 9)
                ctx.fill(Path(ellipseIn: dotRect), with: .color(.white))
                ctx.stroke(Path(ellipseIn: dotRect), with: .color(routeAccent), lineWidth: 2)
            }

            // Compact HUD overlays: Top-left Signboard/Road badge + Bottom tactical bar (distance + lanes)
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    signboardBadgePill
                    Spacer(minLength: 28)
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)

                Spacer(minLength: 0)

                HStack(alignment: .center, spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: payload.maneuver.sfSymbolName)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(routeAccent)
                        Text(formatDist(distanceMeters))
                            .font(.system(size: 12, weight: .heavy, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.62), in: Capsule())

                    Spacer(minLength: 0)

                    if payload.laneCount > 0 {
                        compactLaneStrip
                    } else {
                        Text(theme.tr("俯視預覽", "Tactical View", "俯瞰プレビュー"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.45), in: Capsule())
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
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
                : (payload.signpostBoardStyle == 2 ? Color(hex: "#1D56A8") : Color.black.opacity(0.65))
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
                        isRec ? theme.routeGlowColor.opacity(0.85) : Color.black.opacity(0.50),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        return "\(max(10, Int((meters / 10.0).rounded() * 10))) m"
    }
}
