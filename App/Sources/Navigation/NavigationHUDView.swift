import SwiftUI
import SwiftData
import UIKit
import ShioriMapCoreSwift

/// Portrait & Landscape Adaptive iOS 26 Liquid Glass Navigation & Cruise HUD.
/// Modularized (Audit #9, v1.0.25) with subcomponents in `HUD/`:
/// - `TopBannerCardView.swift` (with Audit #2 isolated `TopSpeedAndLimitClusterView`)
/// - `LiveRoadContextPillsView.swift` (with Audit #10 HUD density budget)
/// - `BottomControlBarView.swift`
/// - `RoadFooterStripView.swift`
public struct NavigationHUDView: View {
    public let nav: NavSessionController
    public let theme: ThemeManager
    @Binding public var isFollowingMapCamera: Bool
    @Binding public var isNorthUpCamera: Bool
    public let isHudControlsVisible: Bool
    @Binding public var isBottomControlsExpanded: Bool
    public let suppressBottomBar: Bool
    public var onHudInteraction: () -> Void
    public var onOpenSearch: () -> Void
    public var onOpenCctvNearMe: () -> Void
    public var onOpenSettings: () -> Void
    public var onLongPressSettings: () -> Void
    public var onOpenDeveloperDebug: () -> Void
    public var onOpenWaypoints: () -> Void
    public var onInspectEnforcement: ((SHEnforcementDetailItem) -> Void)?
    public var onLongPressSpeedometer: () -> Void
    public var onLongPressVehicle: () -> Void
    public var onLongPressCompass: () -> Void
    public var onLongPressRoadFooter: () -> Void
    public var onTripleTapRoadFooter: () -> Void
    public var onToggleVoiceMute: ((Bool) -> Void)?

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var isTopStepsExpanded: Bool = false

    private func isLandscapeViewport(_ size: CGSize) -> Bool {
        SHLayout.isLandscape(
            viewport: size,
            verticalSizeClass: verticalSizeClass,
            horizontalSizeClass: horizontalSizeClass
        )
    }

    public init(
        nav: NavSessionController,
        theme: ThemeManager,
        isFollowingMapCamera: Binding<Bool>,
        isNorthUpCamera: Binding<Bool> = .constant(false),
        isHudControlsVisible: Bool = true,
        isBottomControlsExpanded: Binding<Bool> = .constant(false),
        suppressBottomBar: Bool = false,
        onHudInteraction: @escaping () -> Void = {},
        onOpenSearch: @escaping () -> Void,
        onOpenCctvNearMe: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onLongPressSettings: @escaping () -> Void = {},
        onOpenDeveloperDebug: @escaping () -> Void = {},
        onOpenWaypoints: @escaping () -> Void = {},
        onInspectEnforcement: ((SHEnforcementDetailItem) -> Void)? = nil,
        onLongPressSpeedometer: @escaping () -> Void = {},
        onLongPressVehicle: @escaping () -> Void = {},
        onLongPressCompass: @escaping () -> Void = {},
        onLongPressRoadFooter: @escaping () -> Void = {},
        onTripleTapRoadFooter: @escaping () -> Void = {},
        onToggleVoiceMute: ((Bool) -> Void)? = nil
    ) {
        self.nav = nav
        self.theme = theme
        self._isFollowingMapCamera = isFollowingMapCamera
        self._isNorthUpCamera = isNorthUpCamera
        self.isHudControlsVisible = isHudControlsVisible
        self._isBottomControlsExpanded = isBottomControlsExpanded
        self.suppressBottomBar = suppressBottomBar
        self.onHudInteraction = onHudInteraction
        self.onOpenSearch = onOpenSearch
        self.onOpenCctvNearMe = onOpenCctvNearMe
        self.onOpenSettings = onOpenSettings
        self.onLongPressSettings = onLongPressSettings
        self.onOpenDeveloperDebug = onOpenDeveloperDebug
        self.onOpenWaypoints = onOpenWaypoints
        self.onInspectEnforcement = onInspectEnforcement
        self.onLongPressSpeedometer = onLongPressSpeedometer
        self.onLongPressVehicle = onLongPressVehicle
        self.onLongPressCompass = onLongPressCompass
        self.onLongPressRoadFooter = onLongPressRoadFooter
        self.onTripleTapRoadFooter = onTripleTapRoadFooter
        self.onToggleVoiceMute = onToggleVoiceMute
    }

    public var body: some View {
        GeometryReader { geo in
            let landscape = isLandscapeViewport(geo.size)
            let hMargin = SHLayout.hudHorizontalMargin(isLandscape: landscape, viewportWidth: geo.size.width)
            let topMargin = SHLayout.hudTopMargin(isLandscape: landscape)
            let bottomMargin = SHLayout.hudBottomMargin(isLandscape: landscape, bottomSafeInset: geo.safeAreaInsets.bottom)
            Group {
                if landscape {
                    landscapeHUDLayout(viewportSize: geo.size, horizontalMargin: hMargin)
                } else {
                    portraitHUDLayout(viewportSize: geo.size)
                }
            }
            .padding(.horizontal, hMargin)
            .padding(.top, topMargin)
            .padding(.bottom, bottomMargin)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .dynamicTypeSize(theme.effectiveDynamicTypeSize)
        .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
        .onChange(of: nav.driveMode) { _, newMode in
            if newMode != .activeNavigation {
                isTopStepsExpanded = false
                isBottomControlsExpanded = false
            }
        }
    }

    private func portraitHUDLayout(viewportSize: CGSize) -> some View {
        let showControls = isHudControlsVisible || !theme.autoHideHudControls
        let isNarrow = SHLayout.isNarrowViewport(viewportSize.width)
        let cardMaxW: CGFloat = SHLayout.isRegularCanvas(viewport: viewportSize, horizontalSizeClass: horizontalSizeClass)
            ? SHLayout.portraitMaxFloatingWidth
            : .infinity
        return VStack(spacing: isNarrow ? 8 : 10) {
            if nav.driveMode == .activeNavigation {
                TopUnifiedNavAndSpeedBannerCard(
                    nav: nav,
                    theme: theme,
                    compact: isNarrow,
                    isStepsExpanded: $isTopStepsExpanded,
                    onInspectEnforcement: onInspectEnforcement,
                    onLongPressSpeedometer: onLongPressSpeedometer,
                    onUserInteraction: onHudInteraction
                )
                .frame(maxWidth: cardMaxW)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    if nav.isDeveloperDebugMode && (showControls || nav.isPickingDebugOriginOnMap) {
                        DeveloperDebugStatusPillView(
                            nav: nav,
                            theme: theme,
                            onOpenDebugSheet: {
                                onHudInteraction()
                                onOpenDeveloperDebug()
                            }
                        )
                        .transition(.opacity)
                    }
                    Spacer(minLength: 0)
                    TopUnifiedNavAndSpeedBannerCard(
                        nav: nav,
                        theme: theme,
                        compact: isNarrow,
                        isStepsExpanded: .constant(false),
                        onInspectEnforcement: onInspectEnforcement,
                        onLongPressSpeedometer: onLongPressSpeedometer,
                        onUserInteraction: onHudInteraction
                    )
                }
                .frame(maxWidth: cardMaxW)
            }

            // Row 2: Developer Debug Pill / Context Pills / Junction Real View on Left + Auto-Hideable Right Circular Orb Rail
            HStack(alignment: .top, spacing: isNarrow ? 8 : 10) {
                VStack(alignment: .leading, spacing: 8) {
                    if nav.driveMode == .activeNavigation && nav.isDeveloperDebugMode && (showControls || nav.isPickingDebugOriginOnMap) {
                        DeveloperDebugStatusPillView(
                            nav: nav,
                            theme: theme,
                            onOpenDebugSheet: {
                                onHudInteraction()
                                onOpenDeveloperDebug()
                            }
                        )
                        .transition(.opacity)
                    }
                    // Audit #10 (v1.0.25): Hide secondary "Next Exit" pill while Junction Real-View photo is shown
                    LiveRoadContextPillsView(
                        nav: nav,
                        theme: theme,
                        suppressSecondaryFacilityPill: nav.activeJunctionImage != nil || (nav.activeJunctionFallback != nil && theme.junctionFallbackMode != .customImagesOnly)
                    )
                    if nav.activeJunctionImage != nil || (nav.activeJunctionFallback != nil && theme.junctionFallbackMode != .customImagesOnly) {
                        JunctionRealViewCard(nav: nav, theme: theme, isLandscape: false, isShortViewport: viewportSize.height < 700)
                            .frame(maxWidth: cardMaxW, alignment: .topLeading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                if showControls {
                    EdgeActionIconRailView(
                        nav: nav,
                        theme: theme,
                        isFollowingMapCamera: $isFollowingMapCamera,
                        isNorthUpCamera: $isNorthUpCamera,
                        compactForLandscape: false,
                        onHudInteraction: onHudInteraction,
                        onOpenSearch: onOpenSearch,
                        onOpenCctvNearMe: onOpenCctvNearMe,
                        onOpenSettings: onOpenSettings,
                        onLongPressSettings: onLongPressSettings,
                        onLongPressVehicle: onLongPressVehicle,
                        onLongPressCompass: onLongPressCompass,
                        onToggleVoiceMute: onToggleVoiceMute
                    )
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }

            Spacer(minLength: 8)

            if !isFollowingMapCamera && !suppressBottomBar {
                RecenterCameraButtonView(theme: theme, isFollowingMapCamera: $isFollowingMapCamera)
            }

            // Suppress bottom HUD cards cleanly while the unified active-nav place action card is presented,
            // preventing double-stacked glass layers over the bottom of the screen.
            if !suppressBottomBar {
                if nav.driveMode == .activeNavigation {
                    BottomNavigationControlBarView(
                        nav: nav,
                        theme: theme,
                        isExpanded: $isBottomControlsExpanded,
                        compact: isNarrow,
                        onOpenWaypoints: {
                            onHudInteraction()
                            onOpenWaypoints()
                        },
                        onUserInteraction: onHudInteraction,
                        onLongPressRoadFooter: onLongPressRoadFooter,
                        onTripleTapRoadFooter: onTripleTapRoadFooter
                    )
                    .frame(maxWidth: cardMaxW)
                } else {
                    CurrentRoadFooterStripView(
                        nav: nav,
                        theme: theme,
                        compact: isNarrow,
                        onLongPressEmergencyCard: onLongPressRoadFooter,
                        onTripleTapParkedFinder: onTripleTapRoadFooter
                    )
                    .frame(maxWidth: cardMaxW)
                }
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.85), value: showControls)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: suppressBottomBar)
    }

    /// Apple Maps / CarPlay-style Split-Column Landscape HUD:
    /// - Active Navigation: Left adaptive telemetry column (`SHLayout.landscapeHudSidebarWidth`, synced with MapLibre insets)
    ///   leaving the ENTIRE right ~60% of the screen open top-to-bottom for unobstructed road view.
    /// - Cruise / Free-Drive: Compact floating Top-Left speed/camera cluster & Bottom-Left road pill cleanly bounded within left column.
    /// - Trailing Controls: Single sleek HORIZONTAL 44pt-target orb rail in the top-right corner with Recenter button in bottom-right.
    private func landscapeHUDLayout(viewportSize: CGSize, horizontalMargin: CGFloat) -> some View {
        let showControls = isHudControlsVisible || !theme.autoHideHudControls
        let usableWidth = max(320, viewportSize.width - horizontalMargin * 2)
        let leftColumnWidth = SHLayout.landscapeHudSidebarWidth(usableWidth: usableWidth, uiScale: theme.effectiveUiScale)
        let isShort = SHLayout.isShortLandscape(viewportSize.height)
        let hasJunctionCard = nav.activeJunctionImage != nil ||
            (nav.activeJunctionFallback != nil && theme.junctionFallbackMode != .customImagesOnly)
        let showJunctionInSidebar = hasJunctionCard && !isTopStepsExpanded && !isBottomControlsExpanded && !suppressBottomBar

        return HStack(alignment: .top, spacing: 10) {
            // LEFT COLUMN: Primary Navigation / Cruise Telemetry
            VStack(alignment: .leading, spacing: isShort ? 5 : 6) {
                TopUnifiedNavAndSpeedBannerCard(
                    nav: nav,
                    theme: theme,
                    compact: true,
                    isStepsExpanded: nav.driveMode == .activeNavigation ? $isTopStepsExpanded : .constant(false),
                    onInspectEnforcement: onInspectEnforcement,
                    onLongPressSpeedometer: onLongPressSpeedometer,
                    onUserInteraction: onHudInteraction
                )
                .frame(maxWidth: leftColumnWidth, alignment: .leading)

                if !isTopStepsExpanded {
                    if nav.isDeveloperDebugMode && (showControls || nav.isPickingDebugOriginOnMap) {
                        DeveloperDebugStatusPillView(
                            nav: nav,
                            theme: theme,
                            onOpenDebugSheet: {
                                onHudInteraction()
                                onOpenDeveloperDebug()
                            }
                        )
                        .transition(.opacity)
                    }

                    LiveRoadContextPillsView(
                        nav: nav,
                        theme: theme,
                        suppressSecondaryFacilityPill: true
                    )

                    if showJunctionInSidebar {
                        JunctionRealViewCard(nav: nav, theme: theme, isLandscape: true, isShortViewport: isShort)
                            .frame(maxWidth: leftColumnWidth, alignment: .topLeading)
                    }
                }

                Spacer(minLength: 2)

                if !suppressBottomBar {
                    if nav.driveMode == .activeNavigation {
                        BottomNavigationControlBarView(
                            nav: nav,
                            theme: theme,
                            isExpanded: $isBottomControlsExpanded,
                            compact: true,
                            onOpenWaypoints: {
                                onHudInteraction()
                                onOpenWaypoints()
                            },
                            onUserInteraction: onHudInteraction,
                            onLongPressRoadFooter: onLongPressRoadFooter,
                            onTripleTapRoadFooter: onTripleTapRoadFooter
                        )
                        .frame(maxWidth: leftColumnWidth, alignment: .leading)
                    } else {
                        CurrentRoadFooterStripView(
                            nav: nav,
                            theme: theme,
                            compact: true,
                            onLongPressEmergencyCard: onLongPressRoadFooter,
                            onTripleTapParkedFinder: onTripleTapRoadFooter
                        )
                        .frame(maxWidth: leftColumnWidth, alignment: .leading)
                    }
                }
            }
            .frame(width: leftColumnWidth, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .topLeading)

            // RIGHT OPEN MAP VIEWPORT: Horizontal Top-Right Orb Rail + Bottom-Right Recenter Button
            VStack(alignment: .trailing, spacing: 8) {
                if showControls {
                    EdgeActionIconRailView(
                        nav: nav,
                        theme: theme,
                        isFollowingMapCamera: $isFollowingMapCamera,
                        isNorthUpCamera: $isNorthUpCamera,
                        compactForLandscape: true,
                        onHudInteraction: onHudInteraction,
                        onOpenSearch: onOpenSearch,
                        onOpenCctvNearMe: onOpenCctvNearMe,
                        onOpenSettings: onOpenSettings,
                        onLongPressSettings: onLongPressSettings,
                        onLongPressVehicle: onLongPressVehicle,
                        onLongPressCompass: onLongPressCompass,
                        onToggleVoiceMute: onToggleVoiceMute
                    )
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                Spacer(minLength: 0)

                if !isFollowingMapCamera && !suppressBottomBar {
                    RecenterCameraButtonView(theme: theme, isFollowingMapCamera: $isFollowingMapCamera)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.85), value: showControls)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: isTopStepsExpanded)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: isBottomControlsExpanded)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: suppressBottomBar)
    }

    static func formatDistance(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        return "\(max(10, Int((meters / 10.0).rounded() * 10))) m"
    }
}

// MARK: - Compact HUD Supporting Subviews

private struct DeveloperDebugStatusPillView: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let onOpenDebugSheet: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if nav.isPickingDebugOriginOnMap {
                Image(systemName: "mappin.and.ellipse")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
                Text(theme.tr("長按地圖設定虛擬起點", "Long-press map to set virtual origin"))
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
                Button {
                    nav.isPickingDebugOriginOnMap = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .shMinimumTouchTarget(minWidth: 36, minHeight: 36)
                }
                .buttonStyle(.plain)
            } else {
                Button(action: onOpenDebugSheet) {
                    HStack(spacing: 6) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                        Text(nav.isDeveloperAutoDriving
                             ? theme.tr("DEV 虛擬巡航中", "DEV Virtual Cruise")
                             : theme.tr("DEV 調試中", "DEV Debug"))
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                    }
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: 38)
        .shAppleMapsCapsuleGlass(theme, interactive: true)
    }
}

private struct JunctionRealViewCard: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let isLandscape: Bool
    var isShortViewport: Bool = false

    var body: some View {
        let radius = SHLayout.junctionCardRadius(compact: isLandscape)
        let photoHeight: CGFloat = isLandscape ? (isShortViewport ? 98 : 114) : (isShortViewport ? 142 : 162)
        if let uiImage = nav.activeJunctionImage {
            ZStack(alignment: .topTrailing) {
                Image(uiImage: uiImage)
                    .resizable()
                    .frame(maxWidth: .infinity)
                    .frame(height: photoHeight)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7)
                    )
                    .shadow(color: .black.opacity(0.22), radius: 14, x: 0, y: 6)

                Button {
                    nav.dismissActiveJunctionImage()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.65))
                        .shMinimumTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("關閉路口實景圖")
            }
            .transition(AnyTransition.move(edge: .top).combined(with: .opacity))
        } else if let fallback = nav.activeJunctionFallback,
                  theme.junctionFallbackMode != .customImagesOnly {
            JunctionFallbackSchematicView(
                payload: fallback,
                distanceMeters: nav.activeJunctionFallbackDistanceMeters,
                mode: theme.junctionFallbackMode,
                theme: theme,
                isLandscape: isLandscape,
                userCoordinate: nav.currentCoordinate,
                userHeadingDegrees: nav.currentHeading,
                onDismiss: {
                    nav.dismissActiveJunctionImage()
                }
            )
        }
    }
}

private struct RecenterCameraButtonView: View {
    let theme: ThemeManager
    @Binding var isFollowingMapCamera: Bool

    private var btnScale: CGFloat { theme.effectiveUiScale }

    var body: some View {
        Button {
            withAnimation(.spring(duration: 0.35)) {
                isFollowingMapCamera = true
            }
        } label: {
            Label(theme.tr("回到目前位置", "Recenter"), systemImage: "location.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 16 * btnScale)
                .frame(minHeight: SHLayout.minTouchTarget * btnScale)
                .shAppleMapsCapsuleGlass(theme, interactive: true)
        }
        .buttonStyle(.plain)
    }
}

/// Req #109 (v1.0.61): Authentic iOS 26 Apple Maps Trailing-Edge Floating Circular Liquid Glass Orbs.
/// Preserves ALL 6 controls:
/// 1. 設定 (長按切換開發者調試)  2. 語音靜音／開啟  3. CCTV  4. 搜尋  5. 改變模式 (downward drawer)  6. 指北針 (正北 / 車頭，長按找車雷達)
private struct EdgeActionIconRailView: View {
    let nav: NavSessionController
    let theme: ThemeManager
    @Binding var isFollowingMapCamera: Bool
    @Binding var isNorthUpCamera: Bool
    let compactForLandscape: Bool
    let onHudInteraction: () -> Void
    let onOpenSearch: () -> Void
    let onOpenCctvNearMe: () -> Void
    let onOpenSettings: () -> Void
    let onLongPressSettings: () -> Void
    let onLongPressVehicle: () -> Void
    let onLongPressCompass: () -> Void
    let onToggleVoiceMute: ((Bool) -> Void)?

    @State private var isVehicleDrawerExpanded: Bool = false

    private var btnScale: CGFloat {
        let base: CGFloat = compactForLandscape ? 0.94 : 1.0
        let scaled = base * theme.effectiveUiScale
        return compactForLandscape ? min(1.08, max(0.88, scaled)) : min(1.26, max(0.88, scaled))
    }
    /// Apple HIG strictly requires >= 44x44 pt touch targets even in landscape (capped at 48pt in landscape so 6 orbs never crowd narrow screens).
    private var orbSize: CGFloat {
        let raw = (compactForLandscape ? 44 : 46) * btnScale
        return compactForLandscape
            ? min(48, max(SHLayout.minTouchTarget, raw))
            : max(SHLayout.minTouchTarget, raw)
    }

    private var isVoiceMuted: Bool {
        !theme.enableVoiceGuidance || (!theme.enableEnforcementVoiceGroup && !theme.enableNavigationVoiceGroup)
    }

    private var otherVehicleModes: [SHVehicleMode] {
        SHVehicleMode.allCases.filter { $0 != nav.preferences.vehicle }
    }

    var body: some View {
        if compactForLandscape {
            VStack(alignment: .trailing, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    settingsOrb
                    voiceMuteOrb
                    cctvOrb
                    searchOrb
                    vehicleOrbButton
                    compassOrb
                }

                if isVehicleDrawerExpanded {
                    vehicleDrawerOptions
                }
            }
        } else {
            VStack(alignment: .trailing, spacing: 10) {
                settingsOrb
                voiceMuteOrb
                cctvOrb
                searchOrb
                VStack(alignment: .trailing, spacing: 8) {
                    vehicleOrbButton
                    if isVehicleDrawerExpanded {
                        vehicleDrawerOptions
                    }
                }
                compassOrb
            }
        }
    }

    private var voiceMuteOrb: some View {
        let muted = isVoiceMuted
        return Button {
            onHudInteraction()
            collapseVehicleDrawerIfNeeded()
            let nextEnabled = muted
            theme.enableVoiceGuidance = nextEnabled
            if nextEnabled && !theme.enableEnforcementVoiceGroup && !theme.enableNavigationVoiceGroup {
                theme.enableEnforcementVoiceGroup = true
                theme.enableNavigationVoiceGroup = true
            }
            nav.audioManager.isMuted = !nextEnabled
            if !nextEnabled {
                nav.audioManager.stopAllPlayback()
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onToggleVoiceMute?(nextEnabled)
        } label: {
            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 19 * btnScale, weight: .medium))
                .foregroundStyle(muted ? Color.red : Color.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: orbSize, height: orbSize)
                .shAppleMapsOrbGlass(theme, highlightedTint: muted ? .red : nil)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: muted)
        .accessibilityLabel(muted
            ? theme.tr("語音已靜音（點擊開啟語音播報）", "Voice muted (tap to unmute)", "音声ミュート中（タップで解除）")
            : theme.tr("語音播報中（點擊快速靜音）", "Voice on (tap to mute)", "音声案内オン（タップでミュート）"))
    }

    private var settingsOrb: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 19 * btnScale, weight: .medium))
                .foregroundStyle(nav.isDeveloperDebugMode ? Color.orange : Color.primary)
                .frame(width: orbSize, height: orbSize)

            if nav.isDeveloperDebugMode {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.2))
                    .offset(x: -5, y: 5)
            }
        }
        .shAppleMapsOrbGlass(theme, highlightedTint: nav.isDeveloperDebugMode ? .orange : nil)
        .contentShape(Circle())
        .onTapGesture {
            onHudInteraction()
            collapseVehicleDrawerIfNeeded()
            onOpenSettings()
        }
        .highPriorityGesture(
            LongPressGesture(minimumDuration: 0.65).onEnded { _ in
                onHudInteraction()
                collapseVehicleDrawerIfNeeded()
                onLongPressSettings()
            }
        )
        .accessibilityLabel(nav.isDeveloperDebugMode ? "設定（開發者調試中，長按退出並還原定位）" : "設定（長按進入開發者調試）")
    }

    private var cctvOrb: some View {
        hudOrbButton(
            symbol: "video.fill",
            label: theme.tr("路況", "CCTV"),
            action: {
                onHudInteraction()
                collapseVehicleDrawerIfNeeded()
                onOpenCctvNearMe()
            }
        )
    }

    private var searchOrb: some View {
        hudOrbButton(
            symbol: "magnifyingglass",
            label: theme.tr("搜尋", "Search"),
            action: {
                onHudInteraction()
                collapseVehicleDrawerIfNeeded()
                onOpenSearch()
            }
        )
    }

    private var vehicleOrbButton: some View {
        Image(systemName: nav.preferences.vehicle.sfSymbolName)
            .font(.system(size: 19 * btnScale, weight: .medium))
            .foregroundStyle(.primary)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: orbSize, height: orbSize)
            .shAppleMapsOrbGlass(theme, highlightedTint: isVehicleDrawerExpanded ? .blue : nil)
            .contentShape(Circle())
            .onTapGesture {
                onHudInteraction()
                withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                    isVehicleDrawerExpanded.toggle()
                }
            }
            .highPriorityGesture(
                LongPressGesture(minimumDuration: 0.65).onEnded { _ in
                    onHudInteraction()
                    collapseVehicleDrawerIfNeeded()
                    onLongPressVehicle()
                }
            )
            .accessibilityLabel("改變模式：目前 \(nav.preferences.vehicle.displayName)（長按進入車輛管理）")
    }

    private var vehicleDrawerOptions: some View {
        VStack(alignment: .trailing, spacing: 7) {
            ForEach(otherVehicleModes) { mode in
                Button {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                        nav.setVehicleMode(mode)
                        isVehicleDrawerExpanded = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(mode.localizedName(theme.appLanguage))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize()
                        Image(systemName: mode.sfSymbolName)
                            .font(.system(size: 16 * btnScale, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 22 * btnScale)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: max(SHLayout.minTouchTarget, 44 * btnScale))
                    .shAppleMapsCapsuleGlass(theme, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切換至 \(mode.displayName) 模式")
            }
        }
        .transition(AnyTransition.asymmetric(
            insertion: AnyTransition.move(edge: .top)
                .combined(with: AnyTransition.scale(scale: 0.78, anchor: .topTrailing))
                .combined(with: AnyTransition.opacity),
            removal: AnyTransition.move(edge: .top)
                .combined(with: AnyTransition.scale(scale: 0.85, anchor: .topTrailing))
                .combined(with: AnyTransition.opacity)
        ))
    }

    private var compassOrb: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: isNorthUpCamera ? "location.north.fill" : "safari")
                .font(.system(size: 20 * btnScale, weight: .medium))
                .foregroundStyle(isNorthUpCamera ? Color.red : Color.primary)
                .rotationEffect(.degrees(isNorthUpCamera ? 0.0 : -nav.currentHeading))
                .frame(width: orbSize, height: orbSize)

            if isNorthUpCamera {
                Text("N")
                    .font(.system(size: SHLayout.minReadableFontPt, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Color.red, in: Circle())
                    .offset(x: -1, y: 1)
            }
        }
        .shAppleMapsOrbGlass(theme)
        .contentShape(Circle())
        .onTapGesture {
            onHudInteraction()
            collapseVehicleDrawerIfNeeded()
            isNorthUpCamera.toggle()
            isFollowingMapCamera = true
        }
        .highPriorityGesture(
            LongPressGesture(minimumDuration: 0.65).onEnded { _ in
                onHudInteraction()
                collapseVehicleDrawerIfNeeded()
                onLongPressCompass()
            }
        )
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: isNorthUpCamera)
        .accessibilityLabel(isNorthUpCamera ? "指北針：正北朝上（長按開啟找車雷達）" : "指北針：朝向前進方向（長按開啟找車雷達）")
    }

    private func collapseVehicleDrawerIfNeeded() {
        if isVehicleDrawerExpanded {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                isVehicleDrawerExpanded = false
            }
        }
    }

    private func hudOrbButton(
        symbol: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19 * btnScale, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: orbSize, height: orbSize)
                .shAppleMapsOrbGlass(theme)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

#Preview("Navigation HUD — Portrait") {
    @Previewable @State var following = true
    @Previewable @State var northUp = false
    let deps = SHAppDependencies(inMemoryPreview: true)
    ZStack {
        Color(hex: "#0B111E").ignoresSafeArea()
        NavigationHUDView(
            nav: deps.navSession,
            theme: deps.themeManager,
            isFollowingMapCamera: $following,
            isNorthUpCamera: $northUp,
            onOpenSearch: {},
            onOpenCctvNearMe: {},
            onOpenSettings: {}
        )
    }
    .modelContainer(deps.modelContainer)
}
