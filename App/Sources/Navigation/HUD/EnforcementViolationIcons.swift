import SwiftUI

/// Minimalist visual taxonomy for Taiwan AI traffic enforcement violation items.
/// Replaces scrolling marquee text with instantly scannable geometric vector badges.
public enum SHEnforcementViolationKind: String, Hashable, Sendable, Identifiable {
    case redLight
    case pedestrianYield
    case doubleWhiteLine
    case doubleYellowLine
    case channelization
    case twoStageLeftTurn
    case scooterWaitingBox
    case intersectionClear
    case illegalUTurn
    case improperTurn
    case noise
    case signsAndMarkings
    case illegalParking
    case wrongWay
    case speeding
    case generic

    public var id: String { rawValue }

    public static func classify(_ rawItem: String) -> SHEnforcementViolationKind {
        let s = rawItem.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.contains("闖紅燈") { return .redLight }
        if s.contains("行人") || s.contains("禮讓") { return .pedestrianYield }
        if s.contains("雙白") { return .doubleWhiteLine }
        if s.contains("雙黃") { return .doubleYellowLine }
        if s.contains("槽化") { return .channelization }
        if s.contains("兩段式") || s.contains("待轉") { return .twoStageLeftTurn }
        if s.contains("停等區") { return .scooterWaitingBox }
        if s.contains("淨空") { return .intersectionClear }
        if s.contains("迴轉") { return .illegalUTurn }
        if s.contains("轉彎") || s.contains("左轉") || s.contains("右轉") { return .improperTurn }
        if s.contains("噪音") { return .noise }
        if s.contains("違停") || s.contains("停車") || s.contains("臨停") { return .illegalParking }
        if s.contains("逆向") { return .wrongWay }
        if s.contains("超速") { return .speeding }
        if s.contains("標誌") || s.contains("標線") || s.contains("號誌") { return .signsAndMarkings }
        return .generic
    }

    public var accentColor: Color {
        switch self {
        case .redLight, .wrongWay, .illegalUTurn, .illegalParking:
            return Color(red: 1.0, green: 0.36, blue: 0.36)
        case .pedestrianYield, .doubleYellowLine, .intersectionClear, .channelization:
            return Color(red: 1.0, green: 0.78, blue: 0.24)
        case .twoStageLeftTurn, .scooterWaitingBox:
            return Color(red: 0.38, green: 0.80, blue: 1.0)
        case .noise:
            return Color(red: 0.78, green: 0.56, blue: 1.0)
        case .doubleWhiteLine, .improperTurn, .signsAndMarkings, .speeding, .generic:
            return Color(red: 1.0, green: 0.62, blue: 0.24)
        }
    }
}

/// Compact horizontal row of minimalist AI enforcement violation icons (deduplicated, glanceable at driving speed).
public struct SHEnforcementViolationIconRow: View {
    public let items: [String]
    public let size: CGFloat
    public let maxVisible: Int
    public let onDarkSurface: Bool

    public init(items: [String], size: CGFloat = 22, maxVisible: Int = 6, onDarkSurface: Bool = true) {
        self.items = items
        self.size = size
        self.maxVisible = maxVisible
        self.onDarkSurface = onDarkSurface
    }

    private var orderedKinds: [SHEnforcementViolationKind] {
        var seen = Set<SHEnforcementViolationKind>()
        var result: [SHEnforcementViolationKind] = []
        for raw in items {
            let kind = SHEnforcementViolationKind.classify(raw)
            if seen.insert(kind).inserted {
                result.append(kind)
            }
        }
        return result
    }

    public var body: some View {
        let kinds = orderedKinds
        if !kinds.isEmpty {
            let visible = Array(kinds.prefix(maxVisible))
            let overflow = max(0, kinds.count - visible.count)
            HStack(spacing: 5) {
                ForEach(visible) { kind in
                    SHEnforcementViolationBadgeView(kind: kind, size: size, onDarkSurface: onDarkSurface)
                }
                if overflow > 0 {
                    Text("+\(overflow)")
                        .font(.system(size: max(9, size * 0.44), weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 5)
                        .frame(height: size)
                        .background(
                            onDarkSurface ? Color.white.opacity(0.14) : Color(red: 0.14, green: 0.16, blue: 0.21),
                            in: RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                        )
                }
            }
        }
    }
}

/// Single minimalist vector badge representing one AI traffic enforcement violation type.
public struct SHEnforcementViolationBadgeView: View {
    public let kind: SHEnforcementViolationKind
    public let size: CGFloat
    public let onDarkSurface: Bool

    public init(kind: SHEnforcementViolationKind, size: CGFloat = 22, onDarkSurface: Bool = true) {
        self.kind = kind
        self.size = size
        self.onDarkSurface = onDarkSurface
    }

    public var body: some View {
        let radius = size * 0.30
        ZStack {
            if onDarkSurface {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(kind.accentColor.opacity(0.18))
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(kind.accentColor.opacity(0.55), lineWidth: 0.9)
            } else {
                // High-contrast dark charcoal emblem badge on light surfaces so white + accent vector glyphs stay WCAG AAA legible!
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(red: 0.12, green: 0.14, blue: 0.19))
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(kind.accentColor.opacity(0.88), lineWidth: 1.1)
            }
            glyph
                .frame(width: size * 0.68, height: size * 0.68)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var glyph: some View {
        switch kind {
        case .redLight:
            // Minimalist 3-lens vertical traffic signal with lit red top lamp
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let bodyW = w * 0.48
                let rect = CGRect(x: (w - bodyW) * 0.5, y: h * 0.04, width: bodyW, height: h * 0.92)
                ctx.stroke(
                    Path(roundedRect: rect, cornerRadius: bodyW * 0.42),
                    with: .color(.white.opacity(0.88)),
                    lineWidth: max(1.1, w * 0.085)
                )
                let dotD = bodyW * 0.48
                let cx = w * 0.5
                let ys: [CGFloat] = [h * 0.25, h * 0.50, h * 0.75]
                let colors: [Color] = [
                    Color(red: 1.0, green: 0.28, blue: 0.28),
                    Color.white.opacity(0.32),
                    Color.white.opacity(0.24)
                ]
                for (y, col) in zip(ys, colors) {
                    let dot = CGRect(x: cx - dotD * 0.5, y: y - dotD * 0.5, width: dotD, height: dotD)
                    ctx.fill(Path(ellipseIn: dot), with: .color(col))
                }
            }

        case .pedestrianYield:
            // Minimalist pedestrian figure above 3 crosswalk bars
            VStack(spacing: 1) {
                Image(systemName: "figure.walk")
                    .font(.system(size: size * 0.44, weight: .bold))
                    .foregroundStyle(.white)
                HStack(spacing: 1.5) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule()
                            .fill(kind.accentColor)
                            .frame(width: size * 0.14, height: max(1.3, size * 0.075))
                    }
                }
            }

        case .doubleWhiteLine:
            doubleLineCrossingGlyph(lineColor: .white, arrowColor: kind.accentColor)

        case .doubleYellowLine:
            doubleLineCrossingGlyph(lineColor: Color(red: 1.0, green: 0.84, blue: 0.22), arrowColor: .white)

        case .channelization:
            // Diagonal hatched zebra channelization wedge
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let lw = max(1.1, w * 0.095)
                var tri = Path()
                tri.move(to: CGPoint(x: w * 0.50, y: h * 0.10))
                tri.addLine(to: CGPoint(x: w * 0.90, y: h * 0.88))
                tri.addLine(to: CGPoint(x: w * 0.10, y: h * 0.88))
                tri.closeSubpath()
                ctx.stroke(tri, with: .color(.white.opacity(0.92)), style: StrokeStyle(lineWidth: lw, lineJoin: .round))

                var stripes = Path()
                stripes.move(to: CGPoint(x: w * 0.36, y: h * 0.48))
                stripes.addLine(to: CGPoint(x: w * 0.64, y: h * 0.48))
                stripes.move(to: CGPoint(x: w * 0.25, y: h * 0.70))
                stripes.addLine(to: CGPoint(x: w * 0.75, y: h * 0.70))
                ctx.stroke(stripes, with: .color(kind.accentColor), style: StrokeStyle(lineWidth: lw, lineCap: .round))
            }

        case .twoStageLeftTurn:
            // Taiwan iconic two-stage hook-turn box + L-turn arrow
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let lw = max(1.2, w * 0.10)
                // Dashed waiting box at top-right corner
                let box = CGRect(x: w * 0.56, y: h * 0.10, width: w * 0.34, height: h * 0.30)
                ctx.stroke(
                    Path(roundedRect: box, cornerRadius: 1.8),
                    with: .color(kind.accentColor),
                    style: StrokeStyle(lineWidth: lw * 0.9, dash: [2.2, 1.4])
                )
                // Up-then-left hook path
                var arrow = Path()
                arrow.move(to: CGPoint(x: w * 0.72, y: h * 0.88))
                arrow.addLine(to: CGPoint(x: w * 0.72, y: h * 0.52))
                arrow.addQuadCurve(to: CGPoint(x: w * 0.52, y: h * 0.32), control: CGPoint(x: w * 0.72, y: h * 0.32))
                arrow.addLine(to: CGPoint(x: w * 0.16, y: h * 0.32))
                ctx.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

                var head = Path()
                head.move(to: CGPoint(x: w * 0.31, y: h * 0.18))
                head.addLine(to: CGPoint(x: w * 0.14, y: h * 0.32))
                head.addLine(to: CGPoint(x: w * 0.31, y: h * 0.46))
                ctx.stroke(head, with: .color(.white), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
            }

        case .scooterWaitingBox:
            // Minimalist rectangular scooter waiting zone box with stop line & indicator
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let lw = max(1.15, w * 0.095)
                let box = CGRect(x: w * 0.10, y: h * 0.24, width: w * 0.80, height: h * 0.64)
                ctx.stroke(
                    Path(roundedRect: box, cornerRadius: 2.2),
                    with: .color(.white.opacity(0.92)),
                    lineWidth: lw
                )
                // Stop line above box
                var stopLine = Path()
                stopLine.move(to: CGPoint(x: w * 0.10, y: h * 0.10))
                stopLine.addLine(to: CGPoint(x: w * 0.90, y: h * 0.10))
                ctx.stroke(stopLine, with: .color(kind.accentColor), style: StrokeStyle(lineWidth: lw * 1.1, lineCap: .round))
                // Two wheels + handlebar minimalist silhouette inside box
                let r = w * 0.11
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.26 - r, y: h * 0.64 - r, width: r * 2, height: r * 2)), with: .color(kind.accentColor))
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.74 - r, y: h * 0.64 - r, width: r * 2, height: r * 2)), with: .color(kind.accentColor))
                var frame = Path()
                frame.move(to: CGPoint(x: w * 0.32, y: h * 0.60))
                frame.addLine(to: CGPoint(x: w * 0.56, y: h * 0.60))
                frame.addLine(to: CGPoint(x: w * 0.66, y: h * 0.38))
                ctx.stroke(frame, with: .color(.white), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
            }

        case .intersectionClear:
            // Taiwan yellow box-junction criss-cross grid (網狀線)
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let lw = max(1.1, w * 0.09)
                let box = CGRect(x: w * 0.10, y: h * 0.10, width: w * 0.80, height: h * 0.80)
                ctx.stroke(Path(roundedRect: box, cornerRadius: 2.0), with: .color(kind.accentColor), lineWidth: lw)
                var grid = Path()
                grid.move(to: CGPoint(x: w * 0.12, y: h * 0.12))
                grid.addLine(to: CGPoint(x: w * 0.88, y: h * 0.88))
                grid.move(to: CGPoint(x: w * 0.88, y: h * 0.12))
                grid.addLine(to: CGPoint(x: w * 0.12, y: h * 0.88))
                ctx.stroke(grid, with: .color(.white.opacity(0.92)), style: StrokeStyle(lineWidth: lw * 0.9, lineCap: .round))
            }

        case .illegalUTurn:
            ZStack {
                Image(systemName: "arrow.uturn.down")
                    .font(.system(size: size * 0.50, weight: .bold))
                    .foregroundStyle(.white)
                prohibitionSlash(color: kind.accentColor)
            }

        case .improperTurn:
            Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                .font(.system(size: size * 0.56, weight: .semibold))
                .foregroundStyle(.white)

        case .noise:
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)

        case .signsAndMarkings:
            Image(systemName: "signpost.right.and.left.fill")
                .font(.system(size: size * 0.50, weight: .semibold))
                .foregroundStyle(.white)

        case .illegalParking:
            ZStack {
                Text("P")
                    .font(.system(size: size * 0.52, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                prohibitionSlash(color: kind.accentColor)
            }

        case .wrongWay:
            Image(systemName: "minus.circle.fill")
                .font(.system(size: size * 0.56, weight: .bold))
                .foregroundStyle(kind.accentColor)

        case .speeding:
            Image(systemName: "gauge.with.needle.fill")
                .font(.system(size: size * 0.52, weight: .semibold))
                .foregroundStyle(.white)

        case .generic:
            Image(systemName: "viewfinder")
                .font(.system(size: size * 0.52, weight: .bold))
                .foregroundStyle(.white)
        }
    }

    private func doubleLineCrossingGlyph(lineColor: Color, arrowColor: Color) -> some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let lw = max(1.15, w * 0.095)
            // Two parallel solid lane lines
            var lines = Path()
            lines.move(to: CGPoint(x: w * 0.42, y: h * 0.08))
            lines.addLine(to: CGPoint(x: w * 0.42, y: h * 0.92))
            lines.move(to: CGPoint(x: w * 0.58, y: h * 0.08))
            lines.addLine(to: CGPoint(x: w * 0.58, y: h * 0.92))
            ctx.stroke(lines, with: .color(lineColor), style: StrokeStyle(lineWidth: lw, lineCap: .round))

            // Diagonal curved weave arrow crossing the double solid line
            var cross = Path()
            cross.move(to: CGPoint(x: w * 0.14, y: h * 0.78))
            cross.addCurve(
                to: CGPoint(x: w * 0.86, y: h * 0.24),
                control1: CGPoint(x: w * 0.34, y: h * 0.62),
                control2: CGPoint(x: w * 0.66, y: h * 0.40)
            )
            ctx.stroke(cross, with: .color(arrowColor), style: StrokeStyle(lineWidth: lw * 1.15, lineCap: .round))

            var head = Path()
            head.move(to: CGPoint(x: w * 0.68, y: h * 0.20))
            head.addLine(to: CGPoint(x: w * 0.87, y: h * 0.23))
            head.addLine(to: CGPoint(x: w * 0.82, y: h * 0.42))
            ctx.stroke(head, with: .color(arrowColor), style: StrokeStyle(lineWidth: lw * 1.05, lineCap: .round, lineJoin: .round))
        }
    }

    private func prohibitionSlash(color: Color) -> some View {
        Canvas { ctx, sz in
            var slash = Path()
            slash.move(to: CGPoint(x: sz.width * 0.12, y: sz.height * 0.88))
            slash.addLine(to: CGPoint(x: sz.width * 0.88, y: sz.height * 0.12))
            ctx.stroke(slash, with: .color(color), style: StrokeStyle(lineWidth: max(1.5, sz.width * 0.12), lineCap: .round))
        }
    }
}
