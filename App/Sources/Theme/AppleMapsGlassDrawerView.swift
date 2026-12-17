import SwiftUI
import UIKit

/// Req #117 (v1.0.63) & Bug #136 (v1.0.64): High-Performance iOS 26 Apple Maps Progressive Liquid Glass Drawer.
/// - Hugs right beneath the status bar / Dynamic Island when expanded (`topSafe + 4pt`).
/// - **120 FPS GPU Performance**: Uses a constant fixed frame height driven purely by GPU `.offset(y:)` (zero layout
///   passes during drag!) and switches to a **100% opaque solid surface** (disabling live backdrop blur) whenever
///   expanded past halfway (`openProgress >= 0.52`) so scrolling Settings / Search / CCTV is silky-smooth with zero lag!
/// - When dragging below halfway / closing, smoothly crossfades from opaque solid into progressive translucent frosted
///   Liquid Glass so the live map gently re-emerges through the rounded glass sheet as it closes!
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

    @State private var currentDetent: Detent
    @State private var isPresented: Bool = false
    @State private var liveDragTranslation: CGFloat = 0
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
        withAnimation(.spring(response: 0.36, dampingFraction: 0.90)) {
            isPresented = false
            liveDragTranslation = 0
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            onDismissCompleted()
        }
    }

    public var body: some View {
        GeometryReader { geo in
            // `geo` sits inside top safe area (y = 0 is right underneath Status Bar / Dynamic Island!).
            // Adding `bottomSafe` reaches the physical bottom edge of the screen cleanly without double-subtracting `topSafe`!
            let bottomSafe = geo.safeAreaInsets.bottom
            let fullH = geo.size.height + bottomSafe
            let largeTopY: CGFloat = 6
            let largeH = max(360, fullH - largeTopY)
            let mediumH = max(290, fullH * 0.48)
            let targetH = (currentDetent == .large) ? largeH : mediumH

            let restingTopOffset = fullH - targetH
            let closedTopOffset = fullH + 36
            let rawTopOffset: CGFloat = {
                if !isPresented { return closedTopOffset }
                let dragged = restingTopOffset + liveDragTranslation
                if dragged < largeTopY {
                    return largeTopY - (largeTopY - dragged) * 0.18
                }
                return dragged
            }()

            // Continuous progress: 1.0 = full height (6pt below Dynamic Island), 0.50 = halfway, 0.0 = closed
            let visibleHeight = max(0, fullH - rawTopOffset)
            let openProgress = min(1.0, max(0.0, visibleHeight / max(1.0, largeH)))

            // Bug #136: Turn 100% opaque past halfway (`openProgress >= 0.50`) so live Material blur stops immediately
            // and never competes with the 120Hz Metal map underneath!
            // Smooth crossfade band: `0.38 ... 0.52` transitions from translucent frosted glass -> 100% solid opaque.
            let solidProgress = min(1.0, max(0.0, (openProgress - 0.38) / 0.14))
            let isFullyOpaque = (solidProgress >= 0.995)

            // Below halfway (closing): smoothly fade page content as glass dissolves cleanly
            let closeFadeProgress = min(1.0, max(0.0, (openProgress - 0.10) / 0.38))
            let isDark = theme.effectiveDarkMapMode

            ZStack(alignment: .top) {
                // Dimmed scrim over exposed live map (tapping closes cleanly)
                Color.black
                    .opacity(Double(openProgress) * (isDark ? 0.34 : 0.18))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        performAnimatedDismiss()
                    }

                // Main Apple Maps Progressive Frosted Glass -> Solid Sheet (constant height, GPU offset only!)
                VStack(spacing: 0) {
                    // Centered Apple Maps top grabber handle
                    VStack(spacing: 0) {
                        Capsule()
                            .fill(isDark ? Color.white.opacity(0.36) : Color.primary.opacity(0.26))
                            .frame(width: 40, height: 4.5)
                            .padding(.top, 9)
                            .padding(.bottom, 7)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .gesture(drawerDragGesture(largeH: largeH, mediumH: mediumH))

                    // Sheet content (NO expensive full-hierarchy .blur() — stays locked at 120 FPS!)
                    ZStack(alignment: .top) {
                        content {
                            performAnimatedDismiss()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        // Centered transparent drag strip over navigation title (keeps left/right toolbar buttons free)
                        Color.clear
                            .frame(width: 170, height: 40)
                            .contentShape(Rectangle())
                            .gesture(drawerDragGesture(largeH: largeH, mediumH: mediumH))
                    }
                    .opacity(Double(0.22 + 0.78 * closeFadeProgress))
                }
                .padding(.bottom, 36)
                .frame(width: geo.size.width, height: largeH + 36, alignment: .top)
                .background {
                    progressiveGlassBackdrop(
                        isDark: isDark,
                        solidProgress: Double(solidProgress),
                        isFullyOpaque: isFullyOpaque,
                        openProgress: Double(openProgress)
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
                            colors: [
                                Color.white.opacity(isDark ? (0.30 * Double(openProgress) + 0.08) : (0.78 * Double(openProgress))),
                                Color.white.opacity(isDark ? 0.06 : 0.18),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 0.85
                    )
                    .allowsHitTesting(false)
                }
                .offset(y: rawTopOffset)
            }
            .ignoresSafeArea(edges: .bottom)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .onAppear {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) {
                    isPresented = true
                }
            }
            .onChange(of: isDismissingExternally) { _, shouldDismiss in
                if shouldDismiss {
                    performAnimatedDismiss()
                }
            }
        }
    }

    /// Bug #136 (v1.0.64):
    /// - Expanded past halfway (`isFullyOpaque == true`): renders ONLY a pure 100% opaque surface (zero live GPU blur!).
    /// - Dragged below halfway / closing: seamlessly peels into translucent frosted `Material` glass revealing the live map!
    @ViewBuilder
    private func progressiveGlassBackdrop(
        isDark: Bool,
        solidProgress: Double,
        isFullyOpaque: Bool,
        openProgress: Double
    ) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 34,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 34,
            style: .continuous
        )
        let solidColor = isDark
            ? Color(red: 0.09, green: 0.10, blue: 0.12)
            : Color(uiColor: .systemGroupedBackground)

        if isFullyOpaque {
            shape.fill(solidColor)
        } else {
            let glassMaterialOpacity = min(1.0, max(0.0, (0.25 + 0.75 * (openProgress / 0.52))))
            let glassTintAlpha = 0.14 + 0.86 * solidProgress
            ZStack {
                shape
                    .fill(isDark ? Material.ultraThinMaterial : Material.regularMaterial)
                    .opacity(glassMaterialOpacity)
                shape
                    .fill(solidColor.opacity(glassTintAlpha))
            }
        }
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

                // Fast downward flick or pulled below lower dismiss threshold -> progressive glass close!
                if velocityDown > 200 || projectedVisible < mediumH * 0.68 || actualVisible < mediumH * 0.55 {
                    performAnimatedDismiss()
                    return
                }

                // Snap cleanly between Full-height (opaque, 120 FPS) and Half-height (translucent glass over map)
                let midpoint = (largeH + mediumH) * 0.5
                let nextDetent: Detent = (projectedVisible >= midpoint) ? .large : .medium
                withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                    currentDetent = nextDetent
                    liveDragTranslation = 0
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }
}
