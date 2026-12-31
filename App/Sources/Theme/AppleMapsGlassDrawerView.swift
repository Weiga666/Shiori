import SwiftUI
import UIKit

/// Environment action allowing any child view inside `SHAppleMapsGlassDrawerContainer`
/// (e.g. search fields, filter bars) to request a detent transition such as expanding to `.large`
/// when keyboard input begins, without coupling through `ShioriApp`.
public struct SHGlassDrawerDetentRequestAction: @unchecked Sendable {
    private let handler: @MainActor (SHGlassDrawerDetent) -> Void

    public init(_ handler: @escaping @MainActor (SHGlassDrawerDetent) -> Void) {
        self.handler = handler
    }

    @MainActor
    public func callAsFunction(_ detent: SHGlassDrawerDetent) {
        handler(detent)
    }
}

/// Shared environment key & unified navigation surface modifier so every page inside
/// `SHAppleMapsGlassDrawerContainer` stays pixel-matched with the top grabber bar in both stages:
/// - Stage 1 (霧面透明): transparent navigation container over the unified frosted glass backdrop.
/// - Stage 2 (不透): 100% solid `UIColor.systemGroupedBackground` matching the grabber bar with zero seam.
extension EnvironmentValues {
    @Entry public var shDrawerIsOpaque: Bool = true
    @Entry public var shRequestGlassDrawerDetent: SHGlassDrawerDetentRequestAction = SHGlassDrawerDetentRequestAction { _ in }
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

/// Shared detent states for `SHAppleMapsGlassDrawerContainer` across portrait iPhone, iPhone Duo, and iPad.
public enum SHGlassDrawerDetent: Equatable, Sendable {
    case compact
    case medium
    case large
}

/// High-Performance Apple Maps 2-Stage Glass Drawer:
/// - **Stage 1 (霧面透明)**: Frosted `Material` translucent glass when at `.medium`, dragging below the switch point, or closing.
/// - **Stage 2 (不透)**: 100% solid `systemGroupedBackground` matching the top grabber bar and inner `NavigationStack` seamlessly.
/// - Silky 0.24s crossfade between the two stages with constant frame height (GPU `.offset(y:)` only, 120 FPS).
public struct SHAppleMapsGlassDrawerContainer<Content: View>: View {
    public typealias Detent = SHGlassDrawerDetent

    public let theme: ThemeManager
    public let initialDetent: Detent
    public let allowsMapInteraction: Bool
    public let requestedDetent: Detent?
    public let requestedDetentTrigger: Int
    public let isDismissingExternally: Bool
    public let onDetentChanged: ((Detent) -> Void)?
    public let onOcclusionChanged: ((_ bottomPortraitOcclusion: CGFloat, _ leftLandscapeOcclusion: CGFloat) -> Void)?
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
    @State private var keyboardHeight: CGFloat = 0
    @State private var isClosing: Bool = false
    @State private var lastReportedPortraitOcclusion: CGFloat = -1
    @State private var lastReportedLandscapeOcclusion: CGFloat = -1

    public init(
        theme: ThemeManager,
        initialDetent: Detent = .large,
        allowsMapInteraction: Bool = false,
        requestedDetent: Detent? = nil,
        requestedDetentTrigger: Int = 0,
        isDismissingExternally: Bool = false,
        onDetentChanged: ((Detent) -> Void)? = nil,
        onOcclusionChanged: ((_ bottomPortraitOcclusion: CGFloat, _ leftLandscapeOcclusion: CGFloat) -> Void)? = nil,
        onDismissCompleted: @escaping () -> Void,
        @ViewBuilder content: @escaping (_ requestDismiss: @escaping () -> Void) -> Content
    ) {
        self.theme = theme
        self.initialDetent = initialDetent
        self.allowsMapInteraction = allowsMapInteraction
        self.requestedDetent = requestedDetent
        self.requestedDetentTrigger = requestedDetentTrigger
        self.isDismissingExternally = isDismissingExternally
        self.onDetentChanged = onDetentChanged
        self.onOcclusionChanged = onOcclusionChanged
        self.onDismissCompleted = onDismissCompleted
        self.content = content
        self._currentDetent = State(initialValue: initialDetent)
    }

    private func reportOcclusion(portrait: CGFloat, landscape: CGFloat) {
        if Swift.abs(portrait - lastReportedPortraitOcclusion) > 2.0 ||
           Swift.abs(landscape - lastReportedLandscapeOcclusion) > 2.0 {
            lastReportedPortraitOcclusion = portrait
            lastReportedLandscapeOcclusion = landscape
            onOcclusionChanged?(portrait, landscape)
        }
    }

    private func resignKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func requestDetentTransition(to detent: Detent, animated: Bool = true) {
        guard !isClosing else { return }
        let resolved: Detent = (!allowsMapInteraction && detent == .compact) ? .medium : detent
        guard resolved != currentDetent || liveDragTranslation != 0 else { return }
        let anim: Animation = reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(response: 0.34, dampingFraction: 0.88)
        if animated {
            withAnimation(anim) {
                currentDetent = resolved
                liveDragTranslation = 0
            }
        } else {
            currentDetent = resolved
            liveDragTranslation = 0
        }
        onDetentChanged?(resolved)
    }

    private func resolvedKeyboardOverlapHeight(from notification: Notification) -> CGFloat {
        guard let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return 0
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let windowBounds = activeScene?.windows.first(where: { $0.isKeyWindow })?.bounds
            ?? activeScene?.windows.first?.bounds
            ?? activeScene?.screen.bounds
            ?? CGRect(x: 0, y: 0, width: 393, height: 852)
        // Floating iPad keyboard does not dock to the bottom edge — avoid creating a phantom inset.
        if endFrame.width < windowBounds.width * 0.75 && endFrame.maxY < windowBounds.maxY - 20 {
            return 0
        }
        let overlap = max(0, windowBounds.maxY - endFrame.minY)
        return min(overlap, windowBounds.height * 0.65)
    }

    private func handleKeyboardWillShowOrChange(_ notification: Notification, isLandscape: Bool) {
        guard !isClosing else { return }
        let overlap = resolvedKeyboardOverlapHeight(from: notification)
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let anim: Animation = reduceMotion
            ? .easeOut(duration: 0.14)
            : .spring(response: max(0.24, min(0.36, duration)), dampingFraction: 0.88)
        let shouldExpandToLarge = (overlap > 40 && !isLandscape && currentDetent != .large)

        withAnimation(anim) {
            keyboardHeight = overlap
            if shouldExpandToLarge {
                currentDetent = .large
                liveDragTranslation = 0
            }
        }
        if shouldExpandToLarge {
            onDetentChanged?(.large)
        }
    }

    private func handleKeyboardWillHide(_ notification: Notification) {
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.22
        let anim: Animation = reduceMotion
            ? .easeOut(duration: 0.14)
            : .easeOut(duration: max(0.16, min(0.30, duration)))
        withAnimation(anim) {
            keyboardHeight = 0
        }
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
            keyboardHeight = 0
        }
        let dismissDelayMs = reduceMotion ? 160 : 320
        reportOcclusion(portrait: 0, landscape: 0)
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
            .onChange(of: requestedDetentTrigger) { _, _ in
                guard let req = requestedDetent else { return }
                requestDetentTransition(to: req)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                handleKeyboardWillShowOrChange(note, isLandscape: isLandscape)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                handleKeyboardWillShowOrChange(note, isLandscape: isLandscape)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
                handleKeyboardWillHide(note)
            }
            .onDisappear {
                keyboardHeight = 0
                onOcclusionChanged?(0, 0)
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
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

        let leadingMargin = SHLayout.hudHorizontalMargin(isLandscape: true, viewportWidth: geo.size.width)
        let settledLeftOcclusion = panelWidth + leadingMargin + 12

        return ZStack(alignment: .leading) {
            if !allowsMapInteraction {
                Color.black
                    .opacity(Double(openProgress) * (isDark ? 0.30 : 0.16))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        performAnimatedDismiss()
                    }
                    .accessibilityLabel(theme.tr("關閉面板", "Dismiss panel", "パネルを閉じる"))
                    .accessibilityAddTraits(.isButton)
            }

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
                    .padding(.bottom, max(0, keyboardHeight - geo.safeAreaInsets.bottom - 4))
                    .environment(\.shDrawerIsOpaque, isOpaqueStage)
                    .environment(\.shRequestGlassDrawerDetent, SHGlassDrawerDetentRequestAction { detent in
                        requestDetentTransition(to: detent)
                    })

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
            reportOcclusion(portrait: 0, landscape: settledLeftOcclusion)
            withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.36, dampingFraction: 0.88)) {
                isPresented = true
            }
        }
        .onChange(of: settledLeftOcclusion) { _, newWidth in
            if isPresented && !isClosing {
                reportOcclusion(portrait: 0, landscape: newWidth)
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
        let shape = RoundedRectangle(cornerRadius: SHLayout.drawerSideRadius, style: .continuous)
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
            let isUltraShort = SHLayout.isUltraShortPortrait(viewport: geo.size)
            let isRegularPortrait = SHLayout.isRegularCanvas(viewport: geo.size, horizontalSizeClass: horizontalSizeClass)
            let sheetWidth = isRegularPortrait ? min(geo.size.width - 32, 540) : geo.size.width
            let largeTopY: CGFloat = isUltraShort ? 4 : 6
            let largeH = max(360, fullH - largeTopY)
            let mediumH: CGFloat = isUltraShort
                ? min(largeH - 180, max(248, fullH * 0.50))
                : min(largeH - 220, max(320, fullH * 0.52))
            let compactH: CGFloat = isUltraShort
                ? max(168, fullH * 0.30)
                : max(206, fullH * 0.28)
            let targetH: CGFloat = {
                switch currentDetent {
                case .large: return largeH
                case .medium: return mediumH
                case .compact: return allowsMapInteraction ? compactH : mediumH
                }
            }()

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

            // Continuous progress: 1.0 = full height, ~0.50 = medium, ~0.28 = compact, 0.0 = closed
            let visibleHeight = max(0, fullH - rawTopOffset)
            let openProgress = reduceMotion
                ? (isPresented ? min(1.0, max(0.0, visibleHeight / max(1.0, largeH))) : 0.0)
                : min(1.0, max(0.0, visibleHeight / max(1.0, largeH)))

            // 2-Stage Glass switch:
            // - Stage 2 (不透): openProgress >= 0.72 and not closing (or forced when Reduce Transparency is ON)
            // - Stage 1 (霧面透明): openProgress < 0.72 or closing
            let isOpaqueStage = reduceTransparency || (isPresented && !isClosing && openProgress >= 0.72)
            let increasedContrast = (colorSchemeContrast == .increased)
            let shouldBlockMapScrim = !allowsMapInteraction || openProgress >= 0.78
            let settledPortraitOcclusion = max(0, targetH - bottomSafe)
            let offscreenTailPad = max(0, largeH - targetH)

            return ZStack(alignment: .top) {
                // Dimmed scrim over exposed live map — completely omitted in map-interactive `.compact`/`.medium`
                // so users can freely pan, zoom, and tap map markers directly above the drawer!
                if shouldBlockMapScrim {
                    Color.black
                        .opacity(Double(openProgress) * (isDark ? 0.34 : 0.18))
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            resignKeyboard()
                            if allowsMapInteraction && currentDetent == .large {
                                requestDetentTransition(to: .medium)
                            } else {
                                performAnimatedDismiss()
                            }
                        }
                        .accessibilityLabel(theme.tr("關閉面板", "Dismiss panel", "パネルを閉じる"))
                        .accessibilityAddTraits(.isButton)
                }

                // Main 2-Stage Frosted Glass <-> Solid Sheet (constant height, GPU offset only!)
                VStack(spacing: 0) {
                    // Centered top grabber handle sharing the exact unified sheet backdrop (generous drag target)
                    VStack(spacing: 0) {
                        Capsule()
                            .fill(isDark ? Color.white.opacity(0.36) : Color.primary.opacity(0.26))
                            .frame(width: 40, height: 4.5)
                            .padding(.top, isUltraShort ? 7 : 10)
                            .padding(.bottom, isUltraShort ? 7 : 10)
                    }
                    .frame(maxWidth: .infinity, minHeight: isUltraShort ? 24 : 32)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard allowsMapInteraction else { return }
                        resignKeyboard()
                        let nextDetent: Detent = {
                            switch currentDetent {
                            case .compact: return .medium
                            case .medium: return .large
                            case .large: return .medium
                            }
                        }()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        requestDetentTransition(to: nextDetent)
                    }
                    .gesture(drawerDragGesture(largeH: largeH, mediumH: mediumH, compactH: compactH))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(theme.tr("調整面板高度", "Resize panel", "パネルの高さを調整"))
                    .accessibilityAddTraits(allowsMapInteraction ? .isButton : [])

                    // Sheet content synchronized to the exact same 2-stage glass/opaque state
                    ZStack(alignment: .top) {
                        content {
                            performAnimatedDismiss()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .safeAreaPadding(.bottom, keyboardHeight > 0 ? 0 : bottomSafe)
                        .environment(\.shDrawerIsOpaque, isOpaqueStage)
                        .environment(\.shRequestGlassDrawerDetent, SHGlassDrawerDetentRequestAction { detent in
                            requestDetentTransition(to: detent)
                        })

                        // Narrow centered drag strip over navigation title only (guaranteed clear of leading/trailing toolbar buttons on 375pt iPhones)
                        let safeDragWidth = max(84, min(132, sheetWidth - 230))
                        Color.clear
                            .frame(width: safeDragWidth, height: 34)
                            .contentShape(Rectangle())
                            .gesture(drawerDragGesture(largeH: largeH, mediumH: mediumH, compactH: compactH))
                    }
                    .opacity(isClosing ? 0.55 : 1.0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isClosing)
                }
                .padding(.bottom, 36 + max(offscreenTailPad, keyboardHeight))
                .frame(width: sheetWidth, height: largeH + 36, alignment: .top)
                .background {
                    twoStageGlassBackdrop(
                        isDark: isDark,
                        isOpaqueStage: isOpaqueStage
                    )
                }
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: SHLayout.drawerTopRadius,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: SHLayout.drawerTopRadius,
                    style: .continuous
                ))
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(
                        topLeadingRadius: SHLayout.drawerTopRadius,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: SHLayout.drawerTopRadius,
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
                .shadow(color: .black.opacity(isDark ? 0.36 : 0.14), radius: 18, x: 0, y: -4)
                .offset(y: rawTopOffset)
                .opacity(reduceMotion ? (isPresented ? 1.0 : 0.0) : 1.0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(edges: .bottom)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .onAppear {
                reportOcclusion(portrait: settledPortraitOcclusion, landscape: 0)
                withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.38, dampingFraction: 0.88)) {
                    isPresented = true
                }
            }
            .onChange(of: settledPortraitOcclusion) { _, newOcc in
                if isPresented && !isClosing {
                    reportOcclusion(portrait: newOcc, landscape: 0)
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
            topLeadingRadius: SHLayout.drawerTopRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: SHLayout.drawerTopRadius,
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

    private func drawerDragGesture(largeH: CGFloat, mediumH: CGFloat, compactH: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                if liveDragTranslation == 0 {
                    guard Swift.abs(value.translation.height) >= Swift.abs(value.translation.width) * 0.75 else { return }
                    if Swift.abs(value.translation.height) > 8 {
                        resignKeyboard()
                    }
                }
                liveDragTranslation = value.translation.height
            }
            .onEnded { value in
                guard liveDragTranslation != 0 || Swift.abs(value.translation.height) >= 6 else { return }
                let targetH: CGFloat = {
                    switch currentDetent {
                    case .large: return largeH
                    case .medium: return mediumH
                    case .compact: return allowsMapInteraction ? compactH : mediumH
                    }
                }()
                let projectedVisible = targetH - value.predictedEndTranslation.height
                let actualVisible = targetH - value.translation.height
                let velocityDown = value.predictedEndTranslation.height - value.translation.height

                if allowsMapInteraction {
                    // 3-Detent map-visible mode: never accidentally dismiss from `.large` on a quick pull down;
                    // dismiss only when pulled below `.compact` or flicked down from `.compact`/`.medium`.
                    let dismissBelowProjected = compactH * 0.68
                    let dismissBelowActual = compactH * 0.58
                    let shouldDismissFromLarge = (currentDetent == .large && actualVisible < mediumH * 0.62)
                    let shouldDismissFromLower = (currentDetent != .large) && (
                        (currentDetent == .compact && velocityDown > 180) ||
                        projectedVisible < dismissBelowProjected ||
                        actualVisible < dismissBelowActual
                    )
                    if shouldDismissFromLarge || shouldDismissFromLower {
                        performAnimatedDismiss()
                        return
                    }

                    let candidates: [(Detent, CGFloat)] = [
                        (.compact, compactH),
                        (.medium, mediumH),
                        (.large, largeH)
                    ]
                    var nextDetent = candidates.min(by: {
                        Swift.abs($0.1 - projectedVisible) < Swift.abs($1.1 - projectedVisible)
                    })?.0 ?? .medium
                    // Stepping down from `.large` via a quick flick stops at `.medium` unless dragged deeply past midpoint.
                    if currentDetent == .large && nextDetent == .compact && actualVisible > mediumH * 0.90 {
                        nextDetent = .medium
                    }
                    requestDetentTransition(to: nextDetent)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } else {
                    // Classic 2-Detent modal drawer (Settings / CCTV): quick downward flick from `.large` steps to `.medium` first.
                    let shouldDismiss: Bool = {
                        if currentDetent == .large {
                            return actualVisible < mediumH * 0.72 || (velocityDown > 420 && actualVisible < largeH * 0.66)
                        }
                        return velocityDown > 200 || projectedVisible < mediumH * 0.68 || actualVisible < mediumH * 0.55
                    }()
                    if shouldDismiss {
                        performAnimatedDismiss()
                        return
                    }
                    let midpoint = (largeH + mediumH) * 0.5
                    let nextDetent: Detent = (projectedVisible >= midpoint) ? .large : .medium
                    requestDetentTransition(to: nextDetent)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            }
    }
}
