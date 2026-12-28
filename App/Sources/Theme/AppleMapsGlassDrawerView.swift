import SwiftUI
import UIKit

/// Shared environment key & unified navigation surface modifier so every page inside
/// `SHAppleMapsGlassDrawerContainer` stays pixel-matched with the top grabber bar in both stages:
/// - Stage 1 (霧面透明): transparent navigation container over the unified frosted glass backdrop.
/// - Stage 2 (不透): 100% solid `UIColor.systemGroupedBackground` matching the grabber bar with zero seam.
extension EnvironmentValues {
    @Entry public var shDrawerIsOpaque: Bool = true
}

public enum SHAppleMapsGlassDrawerStyle {
    public static var opaqueSurfaceColor: Color {
        Color(uiColor: .systemGroupedBackground)
    }
}

private struct SHDrawerNavigationBackgroundModifier: ViewModifier {
    @Environment(\.shDrawerIsOpaque) private var isOpaque
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let solid = reduceTransparency || isOpaque
        content
            .containerBackground(
                SHAppleMapsGlassDrawerStyle.opaqueSurfaceColor.opacity(solid ? 1.0 : 0.0),
                for: .navigation
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: solid)
    }
}

public extension View {
    /// Aligns a `NavigationStack` page's background seamlessly with `SHAppleMapsGlassDrawerContainer`'s
    /// top grabber bar across both the frosted translucent stage and the opaque solid stage.
    func shDrawerNavigationBackground() -> some View {
        modifier(SHDrawerNavigationBackgroundModifier())
    }
}

/// High-Performance Apple Maps 2-Stage Glass Drawer:
/// - **Stage 1 (霧面透明)**: Frosted `Material` translucent glass when at `.medium`, dragging below the switch point, or closing.
/// - **Stage 2 (不透)**: 100% solid `systemGroupedBackground` matching the top grabber bar and inner `NavigationStack` seamlessly.
/// - Silky 0.24s crossfade between the two stages with constant frame height (GPU `.offset(y:)` only, 120 FPS).
public struct SHAppleMapsGlassDrawerContainer<Content: View>: View {
    public enum Detent {
        case large
        case medium
    }

    public let theme: ThemeManager
    public let initialDetent: Detent
    public let isDismissingExternally: Bool
    public let onDismissCompleted: () -> Void
    @ViewBuilder public let content: (_ requestDismiss: @escaping () -> Void) -> Content

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var currentDetent: Detent
    @State private var isPresented: Bool = false
    @State private var liveDragTranslation: CGFloat = 0
    @State private var liveHorizontalDragTranslation: CGFloat = 0
    @State private var isClosing: Bool = false

    public init(
        theme: ThemeManager,
        initialDetent: Detent = .large,
        isDismissingExternally: Bool = false,
        onDismissCompleted: @escaping () -> Void,
        @ViewBuilder content: @escaping (_ requestDismiss: @escaping () -> Void) -> Content
    ) {
        self.theme = theme
        self.initialDetent = initialDetent
        self.isDismissingExternally = isDismissingExternally
        self.onDismissCompleted = onDismissCompleted
        self.content = content
        self._currentDetent = State(initialValue: initialDetent)
    }

    private func resignKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func performAnimatedDismiss() {
        guard !isClosing else { return }
        resignKeyboard()
        isClosing = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let dismissAnimation: Animation = reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(response: 0.36, dampingFraction: 0.90)
        withAnimation(dismissAnimation) {
            isPresented = false
            liveDragTranslation = 0
            liveHorizontalDragTranslation = 0
        }
        let dismissDelayMs = reduceMotion ? 160 : 320
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(dismissDelayMs))
            onDismissCompleted()
        }
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = SHLayout.isLandscape(
                viewport: geo.size,
                verticalSizeClass: verticalSizeClass,
                horizontalSizeClass: horizontalSizeClass
            )
            let isDark = theme.effectiveDarkMapMode

            Group {
                if isLandscape {
                    landscapeSidePanelBody(geo: geo, isDark: isDark)
                } else {
                    portraitBottomDrawerBody(geo: geo, isDark: isDark)
                }
            }
            .onChange(of: isLandscape) { _, _ in
                liveDragTranslation = 0
                liveHorizontalDragTranslation = 0
            }
        }
    }

    /// Apple Maps iPad / Landscape Floating Left Panel:
    /// Keeps ~54% of the right-hand live map visible & interactive to tap-dismiss,
    /// slides smoothly from the leading edge, and supports swipe-left-to-dismiss on its header.
    private func landscapeSidePanelBody(geo: GeometryProxy, isDark: Bool) -> some View {
        let panelWidth = SHLayout.landscapeDrawerWidth(viewportWidth: geo.size.width)
        let closedX = reduceMotion ? -24 : -(panelWidth + 32)
        let rawX: CGFloat = {
            if !isPresented { return closedX }
            let dragged = liveHorizontalDragTranslation
            if dragged > 0 { return dragged * 0.16 }
            return dragged
        }()
        let openProgress = reduceMotion
            ? (isPresented ? min(1.0, max(0.0, 1.0 - Swift.abs(liveHorizontalDragTranslation) / max(1.0, panelWidth))) : 0.0)
            : min(1.0, max(0.0, 1.0 - Swift.abs(rawX) / max(1.0, panelWidth)))
        let isOpaqueStage = reduceTransparency || (isPresented && !isClosing && openProgress >= 0.72)
        let increasedContrast = (colorSchemeContrast == .increased)

        return ZStack(alignment: .leading) {
            Color.black
                .opacity(Double(openProgress) * (isDark ? 0.30 : 0.16))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    performAnimatedDismiss()
                }
                .accessibilityLabel(theme.tr("關閉面板", "Dismiss panel", "パネルを閉じる"))
                .accessibilityAddTraits(.isButton)

            let safeHeaderDragWidth = max(96, min(160, panelWidth - 180))

            VStack(spacing: 0) {
                // Dedicated compact top grabber strip for swipe-left dismiss so inner List trailing swipeActions never conflict!
                VStack(spacing: 0) {
                    Capsule()
                        .fill(isDark ? Color.white.opacity(0.32) : Color.primary.opacity(0.22))
                        .frame(width: 36, height: 4)
                        .padding(.top, 5)
                        .padding(.bottom, 3)
                }
                .frame(maxWidth: .infinity, minHeight: 16)
                .contentShape(Rectangle())
                .gesture(landscapePanelDragGesture(panelWidth: panelWidth))

                ZStack(alignment: .top) {
                    content {
                        performAnimatedDismiss()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.shDrawerIsOpaque, isOpaqueStage)

                    // Narrow centered drag strip over navigation title bar only (clear of leading/trailing buttons & List rows)
                    Color.clear
                        .frame(width: safeHeaderDragWidth, height: 34)
                        .contentShape(Rectangle())
                        .gesture(landscapePanelDragGesture(panelWidth: panelWidth))
                }
            }
            .frame(width: panelWidth, height: max(240, geo.size.height - 8), alignment: .top)
            .background {
                twoStageSidePanelBackdrop(isDark: isDark, isOpaqueStage: isOpaqueStage)
            }
            .clipShape(RoundedRectangle(cornerRadius: SHLayout.drawerSideRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SHLayout.drawerSideRadius, style: .continuous)
                    .strokeBorder(
                        increasedContrast
                            ? (isDark ? Color.white.opacity(0.58) : Color.black.opacity(0.32))
                            : Color.white.opacity(isDark ? (isOpaqueStage ? 0.16 : 0.30) : (isOpaqueStage ? 0.34 : 0.72)),
                        lineWidth: increasedContrast ? 1.35 : 0.85
                    )
                    .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(isDark ? 0.42 : 0.18), radius: 22, x: 6, y: 0)
            .padding(.leading, SHLayout.hudHorizontalMargin(isLandscape: true, viewportWidth: geo.size.width))
            .padding(.vertical, 4)
            .offset(x: rawX)
            .opacity(reduceMotion ? (isPresented ? 1.0 : 0.0) : 1.0)
        }
        .environment(\.colorScheme, isDark ? .dark : .light)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.36, dampingFraction: 0.88)) {
                isPresented = true
            }
        }
        .onChange(of: isDismissingExternally) { _, shouldDismiss in
            if shouldDismiss {
                performAnimatedDismiss()
            }
        }
    }

    @ViewBuilder
    private func twoStageSidePanelBackdrop(isDark: Bool, isOpaqueStage: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let solidColor = SHAppleMapsGlassDrawerStyle.opaqueSurfaceColor
        let frostedTintOpacity = isDark ? 0.28 : 0.34

        ZStack {
            shape
                .fill(isDark ? Material.ultraThinMaterial : Material.regularMaterial)
                .opacity(isOpaqueStage ? 0.0 : 1.0)
            shape
                .fill(solidColor)
                .opacity(isOpaqueStage ? 1.0 : frostedTintOpacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isOpaqueStage)
    }

    private func landscapePanelDragGesture(panelWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .onChanged { value in
                guard Swift.abs(value.translation.width) > Swift.abs(value.translation.height) * 1.35,
                      value.translation.width < 0 else { return }
                if liveHorizontalDragTranslation == 0 {
                    resignKeyboard()
                }
                liveHorizontalDragTranslation = value.translation.width
            }
            .onEnded { value in
                guard liveHorizontalDragTranslation < 0 else { return }
                if value.translation.width < -(panelWidth * 0.28) || value.predictedEndTranslation.width < -(panelWidth * 0.42) {
                    performAnimatedDismiss()
                } else {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.32, dampingFraction: 0.88)) {
                        liveHorizontalDragTranslation = 0
                    }
                }
            }
    }

    private func portraitBottomDrawerBody(geo: GeometryProxy, isDark: Bool) -> some View {
            let bottomSafe = geo.safeAreaInsets.bottom
            let fullH = geo.size.height + bottomSafe
            let largeTopY: CGFloat = 6
            let largeH = max(360, fullH - largeTopY)
            let mediumH = max(290, fullH * 0.48)
            let targetH = (currentDetent == .large) ? largeH : mediumH

            let restingTopOffset = fullH - targetH
            let closedTopOffset = reduceMotion ? (restingTopOffset + 24) : (fullH + 36)
            let rawTopOffset: CGFloat = {
                if !isPresented { return closedTopOffset }
                let dragged = restingTopOffset + liveDragTranslation
                if dragged < largeTopY {
                    return largeTopY - (largeTopY - dragged) * 0.18
                }
                return dragged
            }()

            // Continuous progress: 1.0 = full height, ~0.48 = medium, 0.0 = closed
            let visibleHeight = max(0, fullH - rawTopOffset)
            let openProgress = reduceMotion
                ? (isPresented ? min(1.0, max(0.0, visibleHeight / max(1.0, largeH))) : 0.0)
                : min(1.0, max(0.0, visibleHeight / max(1.0, largeH)))

            // 2-Stage Glass switch:
            // - Stage 2 (不透): openProgress >= 0.72 and not closing (or forced when Reduce Transparency is ON)
            // - Stage 1 (霧面透明): openProgress < 0.72 or closing
            let isOpaqueStage = reduceTransparency || (isPresented && !isClosing && openProgress >= 0.72)
            let increasedContrast = (colorSchemeContrast == .increased)

            return ZStack(alignment: .top) {
                // Dimmed scrim over exposed live map (tapping closes cleanly)
                Color.black
                    .opacity(Double(openProgress) * (isDark ? 0.34 : 0.18))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        performAnimatedDismiss()
                    }
                    .accessibilityLabel(theme.tr("關閉面板", "Dismiss panel", "パネルを閉じる"))
                    .accessibilityAddTraits(.isButton)

                // Main 2-Stage Frosted Glass <-> Solid Sheet (constant height, GPU offset only!)
                VStack(spacing: 0) {
                    // Centered top grabber handle sharing the exact unified sheet backdrop (generous drag target)
                    VStack(spacing: 0) {
                        Capsule()
                            .fill(isDark ? Color.white.opacity(0.36) : Color.primary.opacity(0.26))
                            .frame(width: 40, height: 4.5)
                            .padding(.top, 10)
                            .padding(.bottom, 10)
                    }
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .contentShape(Rectangle())
                    .gesture(drawerDragGesture(largeH: largeH, mediumH: mediumH))

                    // Sheet content synchronized to the exact same 2-stage glass/opaque state
                    ZStack(alignment: .top) {
                        content {
                            performAnimatedDismiss()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .environment(\.shDrawerIsOpaque, isOpaqueStage)

                        // Narrow centered drag strip over navigation title only (guaranteed clear of leading/trailing toolbar buttons on 375pt iPhones)
                        let safeDragWidth = max(84, min(132, geo.size.width - 230))
                        Color.clear
                            .frame(width: safeDragWidth, height: 34)
                            .contentShape(Rectangle())
                            .gesture(drawerDragGesture(largeH: largeH, mediumH: mediumH))
                    }
                    .opacity(isClosing ? 0.55 : 1.0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isClosing)
                }
                .padding(.bottom, 36)
                .frame(width: geo.size.width, height: largeH + 36, alignment: .top)
                .background {
                    twoStageGlassBackdrop(
                        isDark: isDark,
                        isOpaqueStage: isOpaqueStage
                    )
                }
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: 34,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 34,
                    style: .continuous
                ))
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 34,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 34,
                        style: .continuous
                    )
                    .strokeBorder(
                        LinearGradient(
                            colors: increasedContrast
                                ? [
                                    isDark ? Color.white.opacity(0.60) : Color.black.opacity(0.34),
                                    isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.14),
                                    Color.clear
                                ]
                                : [
                                    Color.white.opacity(isDark ? (isOpaqueStage ? 0.16 : 0.34) : (isOpaqueStage ? 0.32 : 0.80)),
                                    Color.white.opacity(isDark ? 0.04 : 0.14),
                                    Color.clear
                                ],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: increasedContrast ? 1.35 : 0.85
                    )
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isOpaqueStage)
                    .allowsHitTesting(false)
                }
                .offset(y: rawTopOffset)
                .opacity(reduceMotion ? (isPresented ? 1.0 : 0.0) : 1.0)
            }
            .ignoresSafeArea(edges: .bottom)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .onAppear {
                withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.38, dampingFraction: 0.88)) {
                    isPresented = true
                }
            }
            .onChange(of: isDismissingExternally) { _, shouldDismiss in
                if shouldDismiss {
                    performAnimatedDismiss()
                }
            }
    }

    /// Unified 2-Stage Backdrop (霧面透明 ↔ 不透) with silky ease-in-out crossfade.
    /// Uses `SHAppleMapsGlassDrawerStyle.opaqueSurfaceColor` (`systemGroupedBackground`) so the top grabber
    /// bar and inner page always share the exact same color with zero seam.
    @ViewBuilder
    private func twoStageGlassBackdrop(
        isDark: Bool,
        isOpaqueStage: Bool
    ) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 34,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 34,
            style: .continuous
        )
        let solidColor = SHAppleMapsGlassDrawerStyle.opaqueSurfaceColor
        let frostedTintOpacity = isDark ? 0.28 : 0.34

        ZStack {
            // Stage 1: Frosted translucent glass (zero opacity when settled in Stage 2)
            shape
                .fill(isDark ? Material.ultraThinMaterial : Material.regularMaterial)
                .opacity(isOpaqueStage ? 0.0 : 1.0)

            // Stage 2: Solid grouped page surface (silky opacity ramp from frosted tint -> 100% opaque)
            shape
                .fill(solidColor)
                .opacity(isOpaqueStage ? 1.0 : frostedTintOpacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isOpaqueStage)
    }

    private func drawerDragGesture(largeH: CGFloat, mediumH: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                if liveDragTranslation == 0 && Swift.abs(value.translation.height) > 8 {
                    resignKeyboard()
                }
                liveDragTranslation = value.translation.height
            }
            .onEnded { value in
                let targetH = (currentDetent == .large) ? largeH : mediumH
                let projectedVisible = targetH - value.predictedEndTranslation.height
                let actualVisible = targetH - value.translation.height
                let velocityDown = value.predictedEndTranslation.height - value.translation.height

                // Fast downward flick or pulled below lower dismiss threshold -> close smoothly
                if velocityDown > 200 || projectedVisible < mediumH * 0.68 || actualVisible < mediumH * 0.55 {
                    performAnimatedDismiss()
                    return
                }

                // Snap cleanly between Full-height (Stage 2: opaque) and Half-height (Stage 1: frosted translucent)
                let midpoint = (largeH + mediumH) * 0.5
                let nextDetent: Detent = (projectedVisible >= midpoint) ? .large : .medium
                withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.88)) {
                    currentDetent = nextDetent
                    liveDragTranslation = 0
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }
}
