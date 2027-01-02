import SwiftUI
import Combine
import CoreLocation
import ShioriMapCoreSwift
#if canImport(UIKit)
import UIKit
#endif

/// User-configurable display mode for complex junctions (ramps, forks, elevated interchanges).
public enum SHJunctionFallbackMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case firstPerson3D = "firstPerson3D"
    case topDownTactical = "topDownTactical"
    case signboardAndLaneCard = "signboardAndLaneCard"
    case customImagesOnly = "customImagesOnly"

    public var id: String { rawValue }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch self {
        case .firstPerson3D:
            switch lang {
            case .traditionalChinese: return "3D 第一人稱實景路口（推薦）"
            case .english: return "3D First-Person Junction View (Recommended)"
            case .japanese: return "3D 一人称交差点ビュー（推奨）"
            }
        case .topDownTactical:
            switch lang {
            case .traditionalChinese: return "即時互動路口俯視圖"
            case .english: return "Live Tactical Top-Down Map"
            case .japanese: return "リアルタイム交差点俯瞰マップ"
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
    public let physicalLaneCount: UInt8
    public let preMergeCutInCoordinate: CLLocationCoordinate2D?

    public init(
        junctionKey: String,
        maneuver: SHManeuverKind,
        roadName: String,
        signpostText: String?,
        signpostBoardStyle: UInt8,
        laneCount: UInt8,
        recommendedLaneMask: UInt8,
        laneArrowMasks: [UInt16],
        geometry: SHJunctionLocalGeometry?,
        physicalLaneCount: UInt8 = 0,
        preMergeCutInCoordinate: CLLocationCoordinate2D? = nil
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
        self.physicalLaneCount = physicalLaneCount
        self.preMergeCutInCoordinate = preMergeCutInCoordinate
    }

    public static func == (lhs: SHJunctionFallbackPayload, rhs: SHJunctionFallbackPayload) -> Bool {
        let sameCutIn: Bool
        switch (lhs.preMergeCutInCoordinate, rhs.preMergeCutInCoordinate) {
        case (nil, nil):
            sameCutIn = true
        case let (a?, b?):
            sameCutIn = a.latitude == b.latitude && a.longitude == b.longitude
        default:
            sameCutIn = false
        }
        return lhs.junctionKey == rhs.junctionKey
            && lhs.maneuver == rhs.maneuver
            && lhs.roadName == rhs.roadName
            && lhs.signpostText == rhs.signpostText
            && lhs.signpostBoardStyle == rhs.signpostBoardStyle
            && lhs.laneCount == rhs.laneCount
            && lhs.recommendedLaneMask == rhs.recommendedLaneMask
            && lhs.laneArrowMasks == rhs.laneArrowMasks
            && lhs.geometry == rhs.geometry
            && lhs.physicalLaneCount == rhs.physicalLaneCount
            && sameCutIn
    }
}

/// Pure, unit-testable height sizing & clamping policy for resizable junction preview cards
/// (supports both 3D First-Person and 2D Tactical Top-Down modes across portrait/landscape).
public enum SHJunctionCardSizing: Sendable {
    public static let appStorageKeyPortrait = "shiori.junctionCardHeightPortrait"
    public static let appStorageKeyLandscape = "shiori.junctionCardHeightLandscape"

    public static func heightBounds(
        isLandscape: Bool,
        isShortViewport: Bool,
        isUltraShortViewport: Bool = false
    ) -> ClosedRange<CGFloat> {
        if isLandscape {
            return 88.0...(isShortViewport ? 160.0 : 220.0)
        }
        if isUltraShortViewport {
            return 84.0...168.0
        }
        return 120.0...(isShortViewport ? 280.0 : 380.0)
    }

    public static func defaultHeight(
        isLandscape: Bool,
        isShortViewport: Bool,
        isUltraShortViewport: Bool = false
    ) -> CGFloat {
        if isLandscape {
            return isShortViewport ? 98.0 : 126.0
        }
        if isUltraShortViewport {
            return 102.0
        }
        return isShortViewport ? 148.0 : 184.0
    }

    public static func expandedHeight(
        isLandscape: Bool,
        isShortViewport: Bool,
        isUltraShortViewport: Bool = false
    ) -> CGFloat {
        if isLandscape {
            return isShortViewport ? 148.0 : 196.0
        }
        if isUltraShortViewport {
            return 148.0
        }
        return isShortViewport ? 240.0 : 300.0
    }

    public static func clampedHeight(
        _ proposed: CGFloat,
        isLandscape: Bool,
        isShortViewport: Bool,
        isUltraShortViewport: Bool = false
    ) -> CGFloat {
        let bounds = heightBounds(
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
        guard proposed.isFinite else {
            return defaultHeight(
                isLandscape: isLandscape,
                isShortViewport: isShortViewport,
                isUltraShortViewport: isUltraShortViewport
            )
        }
        return min(max(proposed, bounds.lowerBound), bounds.upperBound)
    }

    /// Resolves persisted `@AppStorage` height (`0` / non-positive / non-finite -> system default)
    /// and clamps strictly within the active orientation's safe height bounds.
    public static func resolvedStoredHeight(
        storedValue: Double,
        isLandscape: Bool,
        isShortViewport: Bool,
        isUltraShortViewport: Bool = false
    ) -> CGFloat {
        guard storedValue.isFinite, storedValue > 0 else {
            return defaultHeight(
                isLandscape: isLandscape,
                isShortViewport: isShortViewport,
                isUltraShortViewport: isUltraShortViewport
            )
        }
        return clampedHeight(
            CGFloat(storedValue),
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
    }

    public static func isCurrentlyExpanded(
        height: CGFloat,
        isLandscape: Bool,
        isShortViewport: Bool,
        isUltraShortViewport: Bool = false
    ) -> Bool {
        let defH = defaultHeight(
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
        let expH = expandedHeight(
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
        return height >= (defH + expH) * 0.5
    }

    public static func toggledPresetHeight(
        currentHeight: CGFloat,
        isLandscape: Bool,
        isShortViewport: Bool,
        isUltraShortViewport: Bool = false
    ) -> CGFloat {
        if isCurrentlyExpanded(
            height: currentHeight,
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        ) {
            return defaultHeight(
                isLandscape: isLandscape,
                isShortViewport: isShortViewport,
                isUltraShortViewport: isUltraShortViewport
            )
        }
        return expandedHeight(
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
    }
}

/// High-clarity live tactical top-down junction view (v3.0.7):
/// - Tight junction framing focused squarely on the upcoming maneuver/fork (zero spaghetti clutter).
/// - Active route splits at the live directional user puck: already-passed tail behind the puck is calmly dimmed,
///   while ONLY the upcoming forward path ahead of the puck glows brightly with smooth, well-spaced flowing chevrons
///   and a bold viewport-clipped exit arrowhead.
/// - Clean vertical-layer isolation: overlapping roads on other levels (viaducts / underpasses / grade-separated
///   freeways) are rendered as ultra-faint solid translucent ribbons underneath (zero dashed clutter).
/// - Competing fork branches stand out crisply with outward direction arrows and strictly non-colliding road pills.
public struct JunctionFallbackSchematicView: View {
    public let payload: SHJunctionFallbackPayload
    public let distanceMeters: Double
    public let mode: SHJunctionFallbackMode
    public let theme: ThemeManager
    public let isLandscape: Bool
    public let isShortViewport: Bool
    public let isUltraShortViewport: Bool
    public let userCoordinate: CLLocationCoordinate2D?
    public let userHeadingDegrees: Double
    public let buildings: [SHJunctionLocalBuilding]
    public let onDismiss: () -> Void

    @AppStorage(SHJunctionCardSizing.appStorageKeyPortrait) private var storedPortraitHeight: Double = 0
    @AppStorage(SHJunctionCardSizing.appStorageKeyLandscape) private var storedLandscapeHeight: Double = 0
    @GestureState private var isDraggingResizeHandle: Bool = false
    @State private var isResizing: Bool = false
    @State private var resizeStartHeight: CGFloat? = nil
    @State private var liveResizeHeight: CGFloat? = nil
    @State private var dragOffsetX: CGFloat = 0
    @State private var isThermallyThrottled: Bool = Self.isThermalSeriousOrCritical()

    public init(
        payload: SHJunctionFallbackPayload,
        distanceMeters: Double,
        mode: SHJunctionFallbackMode,
        theme: ThemeManager,
        isLandscape: Bool,
        isShortViewport: Bool = false,
        isUltraShortViewport: Bool = false,
        userCoordinate: CLLocationCoordinate2D? = nil,
        userHeadingDegrees: Double = 0.0,
        buildings: [SHJunctionLocalBuilding] = [],
        onDismiss: @escaping () -> Void
    ) {
        self.payload = payload
        self.distanceMeters = distanceMeters
        self.mode = mode
        self.theme = theme
        self.isLandscape = isLandscape
        self.isShortViewport = isShortViewport
        self.isUltraShortViewport = isUltraShortViewport
        self.userCoordinate = userCoordinate
        self.userHeadingDegrees = userHeadingDegrees
        self.buildings = buildings
        self.onDismiss = onDismiss
    }

    private static func isThermalSeriousOrCritical() -> Bool {
        let state = ProcessInfo.processInfo.thermalState
        return state == .serious || state == .critical
    }

    private var isShowing3DScene: Bool {
        mode == .firstPerson3D && !isThermallyThrottled && (payload.geometry?.segments.isEmpty == false)
    }

    private var isShowingTopDownCanvas: Bool {
        !isShowing3DScene && (mode == .topDownTactical || mode == .firstPerson3D) && (payload.geometry?.segments.isEmpty == false)
    }

    private var isResizableCard: Bool {
        isShowing3DScene || isShowingTopDownCanvas
    }

    private var useLightHudChrome: Bool {
        isShowing3DScene && !theme.effectiveDarkMapMode
    }

    private var persistedCardHeight: CGFloat {
        let raw = isLandscape ? storedLandscapeHeight : storedPortraitHeight
        return SHJunctionCardSizing.resolvedStoredHeight(
            storedValue: raw,
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
    }

    private var cardHeight: CGFloat {
        guard isResizableCard else {
            return SHJunctionCardSizing.defaultHeight(
                isLandscape: isLandscape,
                isShortViewport: isShortViewport,
                isUltraShortViewport: isUltraShortViewport
            )
        }
        if let live = liveResizeHeight {
            return SHJunctionCardSizing.clampedHeight(
                live,
                isLandscape: isLandscape,
                isShortViewport: isShortViewport,
                isUltraShortViewport: isUltraShortViewport
            )
        }
        return persistedCardHeight
    }

    private var isExpandedPreset: Bool {
        SHJunctionCardSizing.isCurrentlyExpanded(
            height: cardHeight,
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
    }

    private func persistCardHeight(_ height: CGFloat) {
        let clamped = SHJunctionCardSizing.clampedHeight(
            height,
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
        if isLandscape {
            storedLandscapeHeight = Double(clamped)
        } else {
            storedPortraitHeight = Double(clamped)
        }
    }

    private func cancelActiveResize(commitLiveHeight: Bool = false) {
        if commitLiveHeight, let live = liveResizeHeight {
            persistCardHeight(live)
        }
        isResizing = false
        resizeStartHeight = nil
        liveResizeHeight = nil
        dragOffsetX = 0
    }

    private func togglePresetHeight() {
        guard isResizableCard, !isResizing else { return }
        let nextHeight = SHJunctionCardSizing.toggledPresetHeight(
            currentHeight: cardHeight,
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
            persistCardHeight(nextHeight)
        }
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    public var body: some View {
        let radius = SHLayout.junctionCardRadius(compact: isLandscape)
        ZStack(alignment: .topTrailing) {
            Group {
                if mode == .firstPerson3D, !isThermallyThrottled, let geom = payload.geometry, !geom.segments.isEmpty {
                    firstPerson3DCard(geom: geom)
                } else if (mode == .topDownTactical || mode == .firstPerson3D), let geom = payload.geometry, !geom.segments.isEmpty {
                    topDownTacticalCanvas(geom: geom)
                } else {
                    signboardAndLaneCard
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: cardHeight)
            .overlay(alignment: .bottom) {
                if isResizableCard {
                    resizeHandleOverlay
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        useLightHudChrome
                            ? Color(hex: "#0F172A").opacity(isResizing ? 0.28 : 0.14)
                            : Color.white.opacity(isResizing ? 0.48 : (isShowing3DScene ? 0.30 : 0.24)),
                        lineWidth: isResizing ? 1.2 : (isShowing3DScene ? 0.95 : 0.8)
                    )
            )
            .shadow(color: useLightHudChrome ? Color(hex: "#0F172A").opacity(0.14) : Color.black.opacity(0.28), radius: 14, x: 0, y: 6)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onTapGesture(count: 2) {
                togglePresetHeight()
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(theme.tr("點兩下切換路口圖大小", "Double-tap to resize junction view", "ダブルタップで分岐図のサイズを切替"))

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(
                        Color.white,
                        useLightHudChrome ? Color(hex: "#334155").opacity(0.80) : Color.black.opacity(0.68)
                    )
                    .shMinimumTouchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(theme.tr("關閉路口實景圖", "Dismiss Junction View", "交差点ビューを閉じる"))
        }
        .offset(x: dragOffsetX)
        .opacity(max(0.25, 1.0 - Double(Swift.abs(dragOffsetX)) / 180.0))
        .simultaneousGesture(
            DragGesture(minimumDistance: 16)
                .onChanged { value in
                    guard !isResizing else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if Swift.abs(dx) > Swift.abs(dy) * 1.2 {
                        dragOffsetX = dx
                    }
                }
                .onEnded { value in
                    guard !isResizing else {
                        dragOffsetX = 0
                        return
                    }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if Swift.abs(dx) > 68 && Swift.abs(dx) > Swift.abs(dy) * 1.5 {
                        onDismiss()
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            dragOffsetX = 0
                        }
                    }
                }
        )
        .onChange(of: isDraggingResizeHandle) { _, dragging in
            if !dragging && isResizing {
                cancelActiveResize(commitLiveHeight: true)
            }
        }
        .onChange(of: isResizableCard) { _, resizable in
            if !resizable {
                cancelActiveResize()
            }
        }
        .onChange(of: payload.junctionKey) { _, _ in
            cancelActiveResize()
        }
        .onChange(of: isLandscape) { _, _ in
            cancelActiveResize()
        }
        .onDisappear {
            cancelActiveResize()
        }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            cancelActiveResize()
        }
        #endif
        .onReceive(
            NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
                .receive(on: DispatchQueue.main)
        ) { _ in
            isThermallyThrottled = Self.isThermalSeriousOrCritical()
        }
        .transition(AnyTransition.move(edge: .top).combined(with: .opacity))
    }

    private var expandCollapseButton: some View {
        Button(action: togglePresetHeight) {
            Image(systemName: isExpandedPreset ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: isLandscape ? 9.5 : 10.5, weight: .semibold))
                .foregroundStyle(useLightHudChrome ? Color(hex: "#0F172A").opacity(0.84) : Color.white.opacity(0.86))
                .frame(width: isLandscape ? 24 : 26, height: isLandscape ? 24 : 26)
                .background(.ultraThinMaterial, in: Circle())
                .background(
                    useLightHudChrome ? Color.white.opacity(0.84) : Color.black.opacity(0.42),
                    in: Circle()
                )
                .overlay(
                    Circle().strokeBorder(
                        useLightHudChrome ? Color(hex: "#0F172A").opacity(0.14) : Color.white.opacity(0.24),
                        lineWidth: 0.65
                    )
                )
                .shMinimumTouchTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            isExpandedPreset
                ? theme.tr("縮小路口視窗", "Compact Junction View", "交差点ビューを縮小")
                : theme.tr("放大路口視窗", "Expand Junction View", "交差点ビューを拡大")
        )
    }

    private var resizeHandleOverlay: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(
                        useLightHudChrome
                            ? Color(hex: "#0F172A").opacity(isResizing ? 0.78 : 0.48)
                            : Color.white.opacity(isResizing ? 0.95 : 0.65)
                    )
                Capsule(style: .continuous)
                    .fill(
                        useLightHudChrome
                            ? Color(hex: "#0F172A").opacity(isResizing ? 0.72 : 0.55)
                            : Color.white.opacity(isResizing ? 0.96 : 0.84)
                    )
                    .frame(width: 38, height: 4.5)
                    .shadow(color: useLightHudChrome ? Color.clear : Color.black.opacity(0.35), radius: 1.5, x: 0, y: 0.5)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(
                        useLightHudChrome
                            ? Color(hex: "#0F172A").opacity(isResizing ? 0.78 : 0.48)
                            : Color.white.opacity(isResizing ? 0.95 : 0.65)
                    )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())
            .background(
                useLightHudChrome
                    ? Color.white.opacity(isResizing ? 0.92 : 0.84)
                    : Color.black.opacity(isResizing ? 0.45 : 0.28),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        useLightHudChrome
                            ? Color(hex: "#0F172A").opacity(isResizing ? 0.28 : 0.14)
                            : Color.white.opacity(isResizing ? 0.55 : 0.26),
                        lineWidth: isResizing ? 1.0 : 0.65
                    )
            )
            .scaleEffect(isResizing ? 1.06 : 1.0)
            .padding(.bottom, 3)
        }
        .frame(width: 124, height: 30, alignment: .bottom)
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .updating($isDraggingResizeHandle) { _, state, _ in
                    state = true
                }
                .onChanged { value in
                    if !isResizing {
                        isResizing = true
                        dragOffsetX = 0
                        resizeStartHeight = cardHeight
                    }
                    let baseHeight = resizeStartHeight ?? cardHeight
                    liveResizeHeight = SHJunctionCardSizing.clampedHeight(
                        baseHeight + value.translation.height,
                        isLandscape: isLandscape,
                        isShortViewport: isShortViewport,
                        isUltraShortViewport: isUltraShortViewport
                    )
                }
                .onEnded { value in
                    if let startHeight = resizeStartHeight {
                        let finalHeight = SHJunctionCardSizing.clampedHeight(
                            startHeight + value.translation.height,
                            isLandscape: isLandscape,
                            isShortViewport: isShortViewport,
                            isUltraShortViewport: isUltraShortViewport
                        )
                        persistCardHeight(finalHeight)
                    }
                    liveResizeHeight = nil
                    resizeStartHeight = nil
                    isResizing = false
                    #if canImport(UIKit)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                }
        )
        .accessibilityLabel(theme.tr("拖曳調整路口視窗大小", "Drag to Resize Junction View", "ドラッグして交差点ビューのサイズを変更"))
    }

    // MARK: - Mode 0: Static Golden-Angle SceneKit 3D Fork & Multi-Lane Junction View

    private func firstPerson3DCard(geom: SHJunctionLocalGeometry) -> some View {
        let isDark = theme.effectiveDarkMapMode
        let hasOtherLayer = geom.segments.contains { $0.isOtherVerticalLayer }
        let hasLaneArrows = payload.laneCount > 0 && !payload.laneArrowMasks.isEmpty
        let hasBottomLeftBadge = hasLaneArrows || hasOtherLayer
        return ZStack {
            // Static fork camera: omit live GPS props so high-frequency ticks only update SwiftUI distance badge
            JunctionFirstPerson3DView(
                payload: payload,
                geometry: geom,
                buildings: buildings,
                isDark: isDark,
                routeGlowHex: theme.effectiveRouteHex,
                isResizing: isResizing
            )

            // Subtle non-occluding road-name overlay projected from 3D road edges (fades out cleanly while resizing)
            GeometryReader { proxy in
                let labels = SHJunction3DMath.computeProjectedRoadLabels(
                    payload: payload,
                    geometry: geom,
                    viewSize: proxy.size,
                    isLandscape: isLandscape,
                    hasBottomLeftBadge: hasBottomLeftBadge,
                    laneCount: hasLaneArrows ? payload.laneCount : 0
                )
                ZStack {
                    ForEach(labels) { label in
                        projectedRoadLabelPill(label: label, isDark: isDark)
                            .position(label.position)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .opacity(isResizing ? 0 : 1)
                .animation(.easeOut(duration: 0.16), value: isResizing)
            }
            .allowsHitTesting(false)

            // Minimalist HUD overlay: Top-left maneuver + distance badge; bottom lane strip; unobstructed 3D viewport
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 2) {
                    HStack(spacing: 5) {
                        Image(systemName: payload.maneuver.sfSymbolName)
                            .font(.system(size: isLandscape ? 12 : 14, weight: .bold))
                            .foregroundStyle(isDark ? Color(hex: "#4CE0FF") : Color(hex: "#007AFF"))
                        Text(formatDist(distanceMeters))
                            .font(.system(size: isLandscape ? 12 : 13.5, weight: .heavy, design: .rounded).monospacedDigit())
                            .foregroundStyle(isDark ? Color.white : Color(hex: "#0F172A"))
                    }
                    .padding(.horizontal, isLandscape ? 8 : 10)
                    .padding(.vertical, isLandscape ? 4 : 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(isDark ? Color.black.opacity(0.45) : Color.white.opacity(0.84), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            isDark ? Color.white.opacity(0.24) : Color(hex: "#0F172A").opacity(0.14),
                            lineWidth: 0.7
                        )
                    )

                    expandCollapseButton

                    Spacer(minLength: 42)
                }
                .padding(.horizontal, 10)
                .padding(.top, isLandscape ? 0 : 2)

                Spacer(minLength: 0)

                if hasBottomLeftBadge {
                    HStack(alignment: .center, spacing: 8) {
                        if hasLaneArrows {
                            compactLaneStrip(lightGlass: !isDark)
                        } else if hasOtherLayer && !isUltraShortViewport {
                            HStack(spacing: 4) {
                                Image(systemName: "cube.transparent.fill")
                                    .font(.system(size: SHLayout.minReadableFontPt, weight: .bold))
                                    .foregroundStyle(isDark ? Color(hex: "#5CE6FF") : Color(hex: "#007AFF"))
                                Text(theme.tr("3D 立體實景", "3D Multi-Level", "3D 立体表示"))
                                    .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                                    .foregroundStyle(isDark ? Color.white.opacity(0.88) : Color(hex: "#0F172A").opacity(0.88))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(.ultraThinMaterial, in: Capsule())
                            .background(isDark ? Color.black.opacity(0.52) : Color.white.opacity(0.84), in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(
                                    isDark ? Color.white.opacity(0.16) : Color(hex: "#0F172A").opacity(0.14),
                                    lineWidth: 0.65
                                )
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, isLandscape ? 14 : 22)
                }
            }
        }
    }

    private func projectedRoadLabelPill(label: SHJunction3DRoadLabel, isDark: Bool) -> some View {
        HStack(spacing: 4) {
            if label.isPrimaryRoute {
                Circle()
                    .fill(theme.routeGlowColor)
                    .frame(width: 4.5, height: 4.5)
            }
            Text(label.text)
                .font(.system(size: isLandscape ? 9.5 : 10.0, weight: .semibold))
                .foregroundStyle(
                    isDark
                        ? Color(hex: "#E6F0FC").opacity(0.92)
                        : Color(hex: "#1E324C").opacity(0.92)
                )
                .lineLimit(1)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .background(
            isDark
                ? Color(hex: "#0D1A2E").opacity(0.56)
                : Color.white.opacity(0.68),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    isDark
                        ? Color.white.opacity(0.16)
                        : Color(hex: "#748CA8").opacity(0.32),
                    lineWidth: 0.6
                )
        )
    }

    // MARK: - Mode A: Clean Live Heading-Up Tactical Top-Down Junction Map

    private func topDownTacticalCanvas(geom: SHJunctionLocalGeometry) -> some View {
        let isDark = theme.effectiveDarkMapMode
        let bgTop = isDark ? Color(hex: "#0A1220") : Color(hex: "#E8F0F8")
        let bgBottom = isDark ? Color(hex: "#101D33") : Color(hex: "#D9E6F4")
        let routeAccent = theme.routeGlowColor
        let hasOtherLayer = geom.segments.contains { $0.isOtherVerticalLayer }
        let chosenRoadName = payload.roadName
        let thermal = ProcessInfo.processInfo.thermalState
        let animationInterval: TimeInterval = (thermal == .serious || thermal == .critical)
            ? (1.0 / 10.0)
            : (1.0 / 20.0)

        return ZStack {
            LinearGradient(colors: [bgTop, bgBottom], startPoint: .top, endPoint: .bottom)

            TimelineView(.animation(minimumInterval: animationInterval)) { timeline in
                let elapsed: TimeInterval = timeline.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    Self.renderTacticalCanvas(
                        ctx: &ctx,
                        size: size,
                        elapsed: elapsed,
                        geom: geom,
                        isDark: isDark,
                        isLandscape: isLandscape,
                        routeAccent: routeAccent,
                        chosenRoadName: chosenRoadName,
                        userCoordinate: userCoordinate,
                        userHeadingDegrees: userHeadingDegrees
                    )
                }
            }

            // Compact HUD overlays: Top-left Signboard/Road badge + expand button + Bottom tactical bar
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 2) {
                    signboardBadgePill
                    expandCollapseButton
                    Spacer(minLength: 36)
                }
                .padding(.horizontal, 10)
                .padding(.top, isLandscape ? 0 : 2)

                Spacer(minLength: 0)

                HStack(alignment: .center, spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: payload.maneuver.sfSymbolName)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(isDark ? Color(hex: "#4CE0FF") : Color(hex: "#007AFF"))
                        Text(formatDist(distanceMeters))
                            .font(.system(size: 12.5, weight: .heavy, design: .rounded).monospacedDigit())
                            .foregroundStyle(isDark ? Color.white : Color(hex: "#0F172A"))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(isDark ? Color.black.opacity(0.58) : Color.white.opacity(0.82), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            isDark ? Color.white.opacity(0.18) : Color(hex: "#0F172A").opacity(0.14),
                            lineWidth: 0.65
                        )
                    )

                    Spacer(minLength: 0)

                    if payload.laneCount > 0 && !payload.laneArrowMasks.isEmpty {
                        compactLaneStrip()
                    } else if hasOtherLayer {
                        HStack(spacing: 4) {
                            Image(systemName: "square.stack.3d.up.fill")
                                .font(.system(size: SHLayout.minReadableFontPt, weight: .bold))
                                .foregroundStyle(isDark ? Color(hex: "#5CE6FF") : Color(hex: "#007AFF"))
                            Text(theme.tr("立體圖層隔離", "Layer Isolated", "立体分離"))
                                .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                                .foregroundStyle(isDark ? Color.white.opacity(0.88) : Color(hex: "#0F172A").opacity(0.88))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .background(isDark ? Color.black.opacity(0.52) : Color.white.opacity(0.82), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                isDark ? Color.white.opacity(0.16) : Color(hex: "#0F172A").opacity(0.14),
                                lineWidth: 0.65
                            )
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, isLandscape ? 14 : 22)
            }
        }
    }

    // MARK: - Tactical Canvas Renderer (Zero Clutter, Split Active Route, Clean Layer Isolation)

    private static func renderTacticalCanvas(
        ctx: inout GraphicsContext,
        size: CGSize,
        elapsed: TimeInterval,
        geom: SHJunctionLocalGeometry,
        isDark: Bool,
        isLandscape: Bool,
        routeAccent: Color,
        chosenRoadName: String,
        userCoordinate: CLLocationCoordinate2D?,
        userHeadingDegrees: Double
    ) {
        let radius: Double = max(48.0, geom.radiusMeters)
        // v3.4.0 P0 Fix: Reserve explicit top & bottom HUD safe bands so the live directional user puck
        // and exit arrowhead NEVER collide with the top signboard/close button or bottom distance/lane pills!
        let topHudInset: CGFloat = isLandscape ? 30.0 : 38.0
        let bottomHudInset: CGFloat = isLandscape ? 38.0 : 50.0
        let safeHeight: CGFloat = max(24.0, size.height - topHudInset - bottomHudInset)
        // Tight tactical zoom (~2.5-3.6 pt/m) so parallel forks & slip ramps (5-7m apart)
        // always render with a clear dark gap between roadways instead of merging into one bar!
        let scale: CGFloat = min(size.width, safeHeight + 24.0) / CGFloat(radius * 0.96)
        let centerX: CGFloat = size.width * 0.50
        let centerY: CGFloat = topHudInset + safeHeight * 0.44

        func mapPt(_ pt: CGPoint) -> CGPoint {
            CGPoint(x: centerX + pt.x * scale, y: centerY - pt.y * scale)
        }

        // Precompute active route polyline & live user screen coordinate
        let mappedRoute: [CGPoint] = geom.activeRoutePoints.map(mapPt)
        var rawUserScreenPt: CGPoint? = nil
        var userScreenPt: CGPoint? = nil
        var userIsClampedApproach: Bool = false
        let relHdgRad: Double = (userHeadingDegrees - geom.approachHeadingDegrees) * .pi / 180.0
        let puckSafeBox = CGRect(
            x: 16,
            y: topHudInset + 4,
            width: max(20, size.width - 32),
            height: max(20, size.height - topHudInset - bottomHudInset - 4)
        )

        if let userCoord = userCoordinate,
           (Swift.abs(geom.centerLatitude) > 0.1 || Swift.abs(geom.centerLongitude) > 0.1) {
            let localUser = projectUserToLocalMeters(
                user: userCoord,
                centerLat: geom.centerLatitude,
                centerLon: geom.centerLongitude,
                approachHeadingDeg: geom.approachHeadingDegrees
            )
            let rawPx = mapPt(localUser)
            rawUserScreenPt = rawPx
            if puckSafeBox.contains(rawPx) {
                // Softly snap onto active route centerline when within 10pt so puck glides smoothly down the lane
                if let snapped = closestPointOnPolyline(mappedRoute, to: rawPx), snapped.distance <= 10.0 {
                    userScreenPt = snapped.point
                } else {
                    userScreenPt = rawPx
                }
                userIsClampedApproach = false
            } else if rawPx.y > puckSafeBox.maxY && Double(localUser.y) > -(radius * 3.0) {
                // Still approaching from further back than the card bottom:
                // Only clamp onto the bottom edge when genuinely aligned within 48pt of the approach route crossing
                // (never float a detached puck in empty background space when the vehicle is on an off-route slip lane!).
                if let nearX = nearestRouteCrossingX(mappedRoute, atY: puckSafeBox.maxY, nearX: rawPx.x, maxDeltaX: 48.0) {
                    let clampedX = min(max(puckSafeBox.minX + 10, nearX), puckSafeBox.maxX - 10)
                    userScreenPt = CGPoint(x: clampedX, y: puckSafeBox.maxY)
                    userIsClampedApproach = true
                }
            }
        }

        // Precompute mapped paths for same-layer roads so we can render in TRUE TWO-PASS vector order
        // (ALL dark casings FIRST -> ALL asphalt fills SECOND), eliminating every semicircular seam at link joints!
        struct RoadStrokeItem {
            let mapped: [CGPoint]
            let path: Path
            let width: CGFloat
            let seg: SHJunctionLocalSegment
        }
        var contextItems: [RoadStrokeItem] = []
        var competingItems: [RoadStrokeItem] = []
        var activeMaxRoadW: CGFloat = 9.2

        for seg in geom.segments where !seg.isOtherVerticalLayer && seg.points.count >= 2 {
            let mapped = seg.points.map(mapPt)
            if seg.isOnActiveRoute {
                activeMaxRoadW = max(activeMaxRoadW, roadWidth(frc: seg.frc, isRamp: seg.isRamp))
            } else if seg.isCompetingFork {
                let w = max(8.2, roadWidth(frc: seg.frc, isRamp: seg.isRamp))
                competingItems.append(RoadStrokeItem(mapped: mapped, path: polylinePath(mapped), width: w, seg: seg))
            } else {
                let w = roadWidth(frc: seg.frc, isRamp: seg.isRamp) * 0.86
                contextItems.append(RoadStrokeItem(mapped: mapped, path: polylinePath(mapped), width: w, seg: seg))
            }
        }
        let activeRouteFullPath: Path? = mappedRoute.count >= 2 ? polylinePath(mappedRoute) : nil

        // 1. LAYER 1 — Other Vertical Layer (overlapping elevated viaducts / surface roads / grade-separated freeways)
        // Clean ultra-faint SOLID translucent ribbons underneath (NO dashes, NO casing, major roads only).
        let ghostColor = isDark ? Color(hex: "#8AA8D4").opacity(0.10) : Color(hex: "#465D7E").opacity(0.13)
        for seg in geom.segments where seg.isOtherVerticalLayer && !seg.isOnActiveRoute && seg.frc <= 4 && seg.points.count >= 2 {
            let mapped = seg.points.map(mapPt)
            let path = polylinePath(mapped)
            let baseW = roadWidth(frc: seg.frc, isRamp: seg.isRamp) * 0.72
            ctx.stroke(
                path,
                with: .color(ghostColor),
                style: StrokeStyle(lineWidth: baseW, lineCap: .round, lineJoin: .round)
            )
        }

        // 2A. PASS A — ALL Same-Layer Road Casings FIRST (zero dark semicircular borders cutting across joints!)
        let contextCasing = isDark ? Color(hex: "#060B14").opacity(0.76) : Color.black.opacity(0.18)
        let primaryCasing = isDark ? Color(hex: "#040812").opacity(0.94) : Color.black.opacity(0.30)

        for item in contextItems {
            ctx.stroke(item.path, with: .color(contextCasing), style: StrokeStyle(lineWidth: item.width + 2.0, lineCap: .round, lineJoin: .round))
        }
        for item in competingItems {
            ctx.stroke(item.path, with: .color(primaryCasing), style: StrokeStyle(lineWidth: item.width + 2.2, lineCap: .round, lineJoin: .round))
        }
        if let activePath = activeRouteFullPath {
            ctx.stroke(activePath, with: .color(primaryCasing), style: StrokeStyle(lineWidth: activeMaxRoadW + 2.2, lineCap: .round, lineJoin: .round))
        }

        // 2B. PASS B — ALL Same-Layer Road Asphalt Fills SECOND (fuses every link & intersection seamlessly!)
        let contextCore = isDark ? Color(hex: "#21314B") : Color(hex: "#C5D4E8")
        let branchCore = isDark ? Color(hex: "#3A5278") : Color(hex: "#9AB4D6")
        let activeRoadCore = isDark ? Color(hex: "#324A70") : Color(hex: "#E6EFFA")

        for item in contextItems {
            ctx.stroke(item.path, with: .color(contextCore), style: StrokeStyle(lineWidth: item.width, lineCap: .round, lineJoin: .round))
        }
        for item in competingItems {
            ctx.stroke(item.path, with: .color(branchCore), style: StrokeStyle(lineWidth: item.width, lineCap: .round, lineJoin: .round))
        }
        if let activePath = activeRouteFullPath {
            ctx.stroke(activePath, with: .color(activeRoadCore), style: StrokeStyle(lineWidth: activeMaxRoadW, lineCap: .round, lineJoin: .round))
        }

        // 3. Directional Ticks on Context One-Way Roads & Competing Fork Branches
        let viewInset = CGRect(origin: .zero, size: size).insetBy(dx: 14, dy: 18)
        for item in contextItems {
            let seg = item.seg
            if (seg.onewayFlags == 1 || seg.onewayFlags == 2) && seg.frc <= 4 {
                let oriented = (seg.onewayFlags == 2) ? Array(item.mapped.reversed()) : item.mapped
                if polylineLength(oriented) >= 34.0,
                   let sample = samplePolyline(oriented, atFraction: 0.55),
                   viewInset.contains(sample.point),
                   minDistanceToPolyline(sample.point, mappedRoute) >= 18.0 {
                    drawChevron(
                        in: &ctx,
                        at: sample.point,
                        angle: sample.angle,
                        size: 3.6,
                        color: isDark ? Color.white.opacity(0.26) : Color(hex: "#2B4366").opacity(0.30),
                        lineWidth: 1.3
                    )
                }
            }
        }

        struct PendingBranchLabel {
            let text: String
            let anchor: CGPoint
        }
        var pendingLabels: [PendingBranchLabel] = []
        for item in competingItems {
            let clippedBranch = clipPolylinePrefix(item.mapped, to: viewInset)
            let branchLen = polylineLength(clippedBranch)
            if branchLen >= 26.0 {
                let arrowD = min(branchLen - 12.0, max(22.0, branchLen * 0.58))
                if let sample = samplePolyline(clippedBranch, atDistance: arrowD),
                   minDistanceToPolyline(sample.point, mappedRoute) >= 15.0 {
                    drawChevron(
                        in: &ctx,
                        at: sample.point,
                        angle: sample.angle,
                        size: 4.8,
                        color: isDark ? Color.white.opacity(0.66) : Color.white.opacity(0.92),
                        lineWidth: 1.9
                    )
                }
            }

            let bName = item.seg.roadName.trimmingCharacters(in: .whitespacesAndNewlines)
            if bName.count >= 2, bName != chosenRoadName, branchLen >= 34.0,
               let anchor = samplePolyline(clippedBranch, atFraction: 0.68) {
                pendingLabels.append(PendingBranchLabel(text: bName, anchor: anchor.point))
            }
        }

        // 4. LAYER 4 — Slimmer Inset Active Route Ribbon (TUCKED CLEANLY INSIDE THE ROAD PAVEMENT!)
        // Split at user's REAL live position: calm muted thin trail behind; crisp slim glowing line + chevrons ahead!
        if mappedRoute.count >= 2 {
            let splitResult: (passed: [CGPoint], upcoming: [CGPoint]) = {
                if let splitTarget = rawUserScreenPt ?? userScreenPt {
                    return splitPolylineAtClosestPoint(mappedRoute, to: splitTarget, maxSnapDist: 110.0)
                }
                return ([], mappedRoute)
            }()

            // 4a. Already-passed tail behind user puck (slim, calm, zero chevrons)
            if splitResult.passed.count >= 2 {
                let passedPath = polylinePath(splitResult.passed)
                ctx.stroke(
                    passedPath,
                    with: .color(routeAccent.opacity(0.34)),
                    style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
                )
            }

            // 4b. Upcoming forward path AHEAD of user puck (slimmer than road pavement so road edges stay crisp!)
            let activeForward = splitResult.upcoming.count >= 2 ? splitResult.upcoming : mappedRoute
            let forwardPath = polylinePath(activeForward)
            let fwdStart = activeForward.first ?? CGPoint(x: centerX, y: size.height)
            let fwdEnd = activeForward.last ?? CGPoint(x: centerX, y: 0)
            let forwardGrad = Gradient(colors: [
                routeAccent,
                Color(hex: "#38DFFF")
            ])

            // Tight soft glow (stays inside road pavement) + slim dark separator + crisp 4.0pt core
            ctx.stroke(forwardPath, with: .color(routeAccent.opacity(0.24)), style: StrokeStyle(lineWidth: 8.2, lineCap: .round, lineJoin: .round))
            ctx.stroke(forwardPath, with: .color(Color.black.opacity(isDark ? 0.65 : 0.28)), style: StrokeStyle(lineWidth: 5.6, lineCap: .round, lineJoin: .round))
            ctx.stroke(
                forwardPath,
                with: .linearGradient(forwardGrad, startPoint: fwdStart, endPoint: fwdEnd),
                style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round)
            )

            // Collect ALL continuous visible runs inside padded HUD-safe viewport (never aborts on an intermediate dip!)
            let visibleRouteRect = CGRect(
                x: 18,
                y: topHudInset + 2,
                width: max(20, size.width - 36),
                height: max(20, size.height - topHudInset - bottomHudInset - 2)
            )
            let visibleRuns = clipPolylineVisibleRuns(activeForward, to: visibleRouteRect)

            // Sleek slim animated chevrons marching smoothly along EVERY visible forward run
            let spacing: CGFloat = 30.0
            let phase = CGFloat((elapsed * 22.0).truncatingRemainder(dividingBy: Double(spacing)))
            for (runIdx, runPts) in visibleRuns.enumerated() {
                let runLen = polylineLength(runPts)
                let isFinalRun = (runIdx == visibleRuns.count - 1)
                let minChevronD: CGFloat = 14.0
                let maxChevronD: CGFloat = max(minChevronD, runLen - (isFinalRun ? 18.0 : 8.0))
                guard runLen >= 26.0 else { continue }
                var d: CGFloat = phase
                while d < maxChevronD {
                    if d >= minChevronD, let s = samplePolyline(runPts, atDistance: d) {
                        // Skip chevron if right on top of the live user puck
                        if let uPt = userScreenPt, hypot(s.point.x - uPt.x, s.point.y - uPt.y) < 15.0 {
                            d += spacing
                            continue
                        }
                        let fadeIn: Double = min(1.0, Double(d - minChevronD) / 10.0)
                        let fadeOut: Double = min(1.0, Double(maxChevronD - d) / 12.0)
                        let alpha: Double = 0.94 * max(0.22, min(fadeIn, fadeOut))
                        drawChevron(
                            in: &ctx,
                            at: s.point,
                            angle: s.angle,
                            size: 3.3,
                            color: Color.white.opacity(alpha),
                            lineWidth: 1.65
                        )
                    }
                    d += spacing
                }
            }

            // Crisp proportional exit arrowhead at the TRUE final exit tip of the last visible run!
            if let lastRun = visibleRuns.last, lastRun.count >= 2, let tip = lastRun.last {
                let lastLen = polylineLength(lastRun)
                let tipSample = samplePolyline(lastRun, atDistance: max(0.0, lastLen - 2.0))
                let angle: CGFloat = tipSample?.angle ?? {
                    let prev = lastRun[lastRun.count - 2]
                    return atan2(tip.y - prev.y, tip.x - prev.x)
                }()
                drawExitArrowhead(in: &ctx, tip: tip, angle: angle, accent: routeAccent)
            }
        }

        // 5. LAYER 5 — Non-Overlapping Competing Branch Labels (strict clearance from active route, puck & HUD pills)
        let labelSafeRect = CGRect(
            x: 16,
            y: topHudInset + 4,
            width: max(20, size.width - 54),
            height: max(20, size.height - topHudInset - bottomHudInset - 6)
        )
        var placedLabelRects: [CGRect] = []
        var placedNames: Set<String> = []
        for item in pendingLabels {
            if placedLabelRects.count >= 2 { break }
            if placedNames.contains(item.text) { continue }
            guard labelSafeRect.contains(item.anchor) else { continue }
            let shortName = item.text.count > 7 ? String(item.text.prefix(7)) + "…" : item.text
            let estW = CGFloat(shortName.count) * 10.5 + 14.0
            let estH: CGFloat = 20.0
            let pillRect = CGRect(
                x: min(max(labelSafeRect.minX, item.anchor.x - estW * 0.5), labelSafeRect.maxX - estW),
                y: min(max(labelSafeRect.minY, item.anchor.y - estH * 0.5), labelSafeRect.maxY - estH),
                width: estW,
                height: estH
            )
            let pillCenter = CGPoint(x: pillRect.midX, y: pillRect.midY)
            // Strict clearance: NEVER overlap the active route or the user puck!
            if minDistanceToPolyline(pillCenter, mappedRoute) < 24.0 { continue }
            if let uPt = userScreenPt, hypot(pillCenter.x - uPt.x, pillCenter.y - uPt.y) < 26.0 { continue }
            if placedLabelRects.contains(where: { $0.insetBy(dx: -6, dy: -4).intersects(pillRect) }) { continue }

            placedLabelRects.append(pillRect)
            placedNames.insert(item.text)
            let pillPath = Path(roundedRect: pillRect, cornerRadius: 5.5)
            ctx.fill(pillPath, with: .color(isDark ? Color(hex: "#0A1426").opacity(0.88) : Color.white.opacity(0.92)))
            ctx.stroke(pillPath, with: .color(isDark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)), lineWidth: 0.7)
            let txt = Text(shortName)
                .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                .foregroundStyle(isDark ? Color.white.opacity(0.84) : Color(hex: "#1F324F"))
            ctx.draw(txt, at: pillCenter, anchor: .center)
        }

        // 6. LAYER 6 — Live Directional User Location Puck (drawn crisp on top of everything)
        if let uPt = userScreenPt {
            let pulse01: Double = 0.5 + 0.5 * sin(elapsed * 4.0)
            drawDirectionalUserPuck(
                in: &ctx,
                at: uPt,
                relHeadingRad: relHdgRad,
                pulse01: pulse01,
                isClampedApproach: userIsClampedApproach,
                accent: routeAccent
            )
        }
    }

    // MARK: - Geometry & Drawing Helpers

    private static func roadWidth(frc: UInt8, isRamp: Bool) -> CGFloat {
        if frc == 0 { return 11.2 }
        if frc == 1 || isRamp { return 10.0 }
        if frc <= 3 { return 9.4 }
        if frc <= 5 { return 8.4 }
        return 7.4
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

    private static func minDistanceToPolyline(_ pt: CGPoint, _ poly: [CGPoint]) -> CGFloat {
        guard poly.count >= 2 else {
            if let first = poly.first { return hypot(pt.x - first.x, pt.y - first.y) }
            return 9999.0
        }
        var best: CGFloat = 9999.0
        for i in 0..<(poly.count - 1) {
            let a = poly[i]
            let b = poly[i + 1]
            let vx = b.x - a.x
            let vy = b.y - a.y
            let l2 = vx * vx + vy * vy
            let t: CGFloat = l2 > 1e-5 ? min(max(((pt.x - a.x) * vx + (pt.y - a.y) * vy) / l2, 0), 1) : 0
            let proj = CGPoint(x: a.x + vx * t, y: a.y + vy * t)
            let d = hypot(pt.x - proj.x, pt.y - proj.y)
            if d < best { best = d }
        }
        return best
    }

    private static func closestPointOnPolyline(_ poly: [CGPoint], to target: CGPoint) -> (point: CGPoint, distance: CGFloat)? {
        guard poly.count >= 2 else { return nil }
        var bestD2: CGFloat = .greatestFiniteMagnitude
        var bestPt: CGPoint = poly[0]
        for i in 0..<(poly.count - 1) {
            let a = poly[i]
            let b = poly[i + 1]
            let vx = b.x - a.x
            let vy = b.y - a.y
            let l2 = vx * vx + vy * vy
            let t: CGFloat = l2 > 1e-5 ? min(max(((target.x - a.x) * vx + (target.y - a.y) * vy) / l2, 0), 1) : 0
            let px = a.x + vx * t
            let py = a.y + vy * t
            let d2 = (target.x - px) * (target.x - px) + (target.y - py) * (target.y - py)
            if d2 < bestD2 {
                bestD2 = d2
                bestPt = CGPoint(x: px, y: py)
            }
        }
        return (bestPt, sqrt(bestD2))
    }

    /// Splits `poly` at the exact closest projected point to `target` into `(passedBehind, upcomingAhead)`.
    private static func splitPolylineAtClosestPoint(_ poly: [CGPoint], to target: CGPoint, maxSnapDist: CGFloat = 55.0) -> (passed: [CGPoint], upcoming: [CGPoint]) {
        guard poly.count >= 2 else { return ([], poly) }
        var bestIdx: Int = 0
        var bestT: CGFloat = 0
        var bestD2: CGFloat = .greatestFiniteMagnitude
        var bestProj: CGPoint = poly[0]

        for i in 0..<(poly.count - 1) {
            let a = poly[i]
            let b = poly[i + 1]
            let vx = b.x - a.x
            let vy = b.y - a.y
            let l2 = vx * vx + vy * vy
            let t: CGFloat = l2 > 1e-5 ? min(max(((target.x - a.x) * vx + (target.y - a.y) * vy) / l2, 0), 1) : 0
            let px = a.x + vx * t
            let py = a.y + vy * t
            let d2 = (target.x - px) * (target.x - px) + (target.y - py) * (target.y - py)
            if d2 < bestD2 {
                bestD2 = d2
                bestIdx = i
                bestT = t
                bestProj = CGPoint(x: px, y: py)
            }
        }

        if bestD2 > maxSnapDist * maxSnapDist {
            return ([], poly)
        }

        var passed: [CGPoint] = Array(poly[0...bestIdx])
        if bestT > 0.01 {
            passed.append(bestProj)
        }
        var upcoming: [CGPoint] = [bestProj]
        if bestIdx + 1 < poly.count {
            for j in (bestIdx + 1)..<poly.count {
                let p = poly[j]
                if hypot(p.x - (upcoming.last?.x ?? p.x), p.y - (upcoming.last?.y ?? p.y)) > 0.5 {
                    upcoming.append(p)
                }
            }
        }
        return (passed, upcoming)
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
            if Swift.abs(p) < 1e-9 {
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

    /// Clips the active route polyline into ALL continuous visible runs inside `rect`.
    /// Unlike single-run clipping, an intermediate corner dipping out of `rect` will never truncate the exit leg!
    private static func clipPolylineVisibleRuns(_ pts: [CGPoint], to rect: CGRect) -> [[CGPoint]] {
        guard pts.count >= 2 else { return [] }
        var runs: [[CGPoint]] = []
        var current: [CGPoint] = []
        for i in 0..<(pts.count - 1) {
            let a = pts[i]
            let b = pts[i + 1]
            if let (t0, t1) = clipSegmentParams(a, b, to: rect) {
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if let last = current.last {
                    if hypot(last.x - p0.x, last.y - p0.y) > 1.5 {
                        if current.count >= 2 { runs.append(current) }
                        current = [p0]
                    }
                } else {
                    current.append(p0)
                }
                if hypot(p1.x - (current.last?.x ?? p0.x), p1.y - (current.last?.y ?? p0.y)) > 0.5 {
                    current.append(p1)
                }
                if t1 < 0.999 {
                    if current.count >= 2 { runs.append(current) }
                    current = []
                }
            } else if !current.isEmpty {
                if current.count >= 2 { runs.append(current) }
                current = []
            }
        }
        if current.count >= 2 {
            runs.append(current)
        }
        return runs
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
        let headLen: CGFloat = 12.8
        let wingAngle: CGFloat = 0.56
        var arrow = Path()
        arrow.move(to: tip)
        arrow.addLine(to: CGPoint(x: tip.x - headLen * cos(angle - wingAngle), y: tip.y - headLen * sin(angle - wingAngle)))
        arrow.addLine(to: CGPoint(x: tip.x - headLen * 0.50 * cos(angle), y: tip.y - headLen * 0.50 * sin(angle)))
        arrow.addLine(to: CGPoint(x: tip.x - headLen * cos(angle + wingAngle), y: tip.y - headLen * sin(angle + wingAngle)))
        arrow.closeSubpath()

        ctx.stroke(arrow, with: .color(Color.black.opacity(0.60)), style: StrokeStyle(lineWidth: 3.2, lineJoin: .round))
        ctx.fill(arrow, with: .color(.white))
        ctx.stroke(arrow, with: .color(accent), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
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

    /// Finds the horizontal X where `mappedRoute` crosses `targetY` that is CLOSEST to `nearX`
    /// (prevents jumping onto an earlier curved leg when clamping an approaching puck to the bottom edge).
    private static func nearestRouteCrossingX(_ mappedRoute: [CGPoint], atY targetY: CGFloat, nearX: CGFloat, maxDeltaX: CGFloat) -> CGFloat? {
        guard mappedRoute.count >= 2 else { return nil }
        var bestX: CGFloat? = nil
        var bestDx: CGFloat = maxDeltaX
        for i in 0..<(mappedRoute.count - 1) {
            let a = mappedRoute[i]
            let b = mappedRoute[i + 1]
            if (a.y >= targetY && b.y <= targetY) || (a.y <= targetY && b.y >= targetY) {
                let dy = b.y - a.y
                if Swift.abs(dy) > 1e-3 {
                    let t = (targetY - a.y) / dy
                    let cx = a.x + (b.x - a.x) * t
                    let dx = Swift.abs(cx - nearX)
                    if dx < bestDx {
                        bestDx = dx
                        bestX = cx
                    }
                }
            }
        }
        return bestX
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
        let screenAngle = CGFloat(relHeadingRad) - (.pi * 0.5)
        let coneLen: CGFloat = isClampedApproach ? 24.0 : 32.0
        let halfFov: CGFloat = 0.42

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

        let auraR: CGFloat = (isClampedApproach ? 10.5 : 12.2) + CGFloat(pulse01) * 4.2
        let auraRect = CGRect(x: pt.x - auraR, y: pt.y - auraR, width: auraR * 2, height: auraR * 2)
        ctx.fill(
            Path(ellipseIn: auraRect),
            with: .color(accent.opacity(0.28 - pulse01 * 0.16))
        )

        let baseR: CGFloat = isClampedApproach ? 8.4 : 9.6
        let shadowRect = CGRect(x: pt.x - (baseR + 1.8), y: pt.y - (baseR + 1.8), width: (baseR + 1.8) * 2, height: (baseR + 1.8) * 2)
        ctx.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(0.58)))

        let rimRect = CGRect(x: pt.x - baseR, y: pt.y - baseR, width: baseR * 2, height: baseR * 2)
        ctx.fill(Path(ellipseIn: rimRect), with: .color(.white))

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
                    if payload.laneCount > 0 && !payload.laneArrowMasks.isEmpty {
                        compactLaneStrip()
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
                    .minimumScaleFactor(0.85)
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

    private func compactLaneStrip(lightGlass: Bool = false) -> some View {
        let count = min(Int(payload.laneCount), min(payload.laneArrowMasks.count, 8))
        let isDense = count >= 6
        let boxW: CGFloat = isDense ? 17 : 20
        let boxH: CGFloat = isDense ? 20 : 22
        return HStack(spacing: isDense ? 2.5 : 4) {
            ForEach(0..<count, id: \.self) { idx in
                let isRec = ((payload.recommendedLaneMask >> idx) & 1) != 0
                let mask: UInt16 = payload.laneArrowMasks[idx]
                SHLaneArrowSymbolView(
                    mask: mask,
                    tint: isRec
                        ? theme.routeGlowForegroundColor
                        : (lightGlass ? Color(hex: "#0F172A").opacity(0.42) : Color.white.opacity(0.42)),
                    singleSize: isDense ? 10.5 : 11.5,
                    dualSize: isDense ? 8.5 : 9.5,
                    tripleSize: isDense ? 7.5 : 8.5
                )
                .frame(width: boxW, height: boxH)
                .background(
                    isRec
                        ? theme.routeGlowColor.opacity(0.92)
                        : (lightGlass ? Color(hex: "#0F172A").opacity(0.08) : Color.black.opacity(0.56)),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
            }
        }
        .padding(.horizontal, isDense ? 4 : 6)
        .padding(.vertical, 3)
        .background {
            if lightGlass {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.84))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color(hex: "#0F172A").opacity(0.14), lineWidth: 0.7)
                    )
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.42))
            }
        }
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
