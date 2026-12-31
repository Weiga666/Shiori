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
    public var music: SHMusicControlManager?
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
    public var onOpenMusicLibraryPicker: (() -> Void)?
    public var isParkingLayerVisible: Bool
    public var onOpenParking: (() -> Void)?
    public var onToggleParkingLayer: (() -> Void)?
    public var onInspectEnforcement: ((SHEnforcementDetailItem) -> Void)?
    public var onLongPressSpeedometer: () -> Void
    public var onLongPressVehicle: () -> Void
    public var onLongPressCompass: () -> Void
    public var onLongPressRoadFooter: () -> Void
    public var onTripleTapRoadFooter: () -> Void
    public var onToggleVoiceMute: ((Bool) -> Void)?
    public var onFooterWheelPickerVisibilityChanged: ((Bool) -> Void)?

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
        music: SHMusicControlManager? = nil,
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
        onOpenMusicLibraryPicker: (() -> Void)? = nil,
        isParkingLayerVisible: Bool = false,
        onOpenParking: (() -> Void)? = nil,
        onToggleParkingLayer: (() -> Void)? = nil,
        onInspectEnforcement: ((SHEnforcementDetailItem) -> Void)? = nil,
        onLongPressSpeedometer: @escaping () -> Void = {},
        onLongPressVehicle: @escaping () -> Void = {},
        onLongPressCompass: @escaping () -> Void = {},
        onLongPressRoadFooter: @escaping () -> Void = {},
        onTripleTapRoadFooter: @escaping () -> Void = {},
        onToggleVoiceMute: ((Bool) -> Void)? = nil,
        onFooterWheelPickerVisibilityChanged: ((Bool) -> Void)? = nil
    ) {
        self.nav = nav
        self.theme = theme
        self.music = music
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
        self.onOpenMusicLibraryPicker = onOpenMusicLibraryPicker
        self.isParkingLayerVisible = isParkingLayerVisible
        self.onOpenParking = onOpenParking
        self.onToggleParkingLayer = onToggleParkingLayer
        self.onInspectEnforcement = onInspectEnforcement
        self.onLongPressSpeedometer = onLongPressSpeedometer
        self.onLongPressVehicle = onLongPressVehicle
        self.onLongPressCompass = onLongPressCompass
        self.onLongPressRoadFooter = onLongPressRoadFooter
        self.onTripleTapRoadFooter = onTripleTapRoadFooter
        self.onToggleVoiceMute = onToggleVoiceMute
        self.onFooterWheelPickerVisibilityChanged = onFooterWheelPickerVisibilityChanged
    }

    /// v3.3 Req #2: Last 500m dynamic destination-parking HUD visibility policy.
    /// Shows ONLY during active navigation when remaining distance is strictly within (0, 500m].
    public static func shouldShowLast500mParkingDock(
        isActiveNavigation: Bool,
        remainingDistanceMeters: Double,
        hasParkingAction: Bool
    ) -> Bool {
        isActiveNavigation &&
        remainingDistanceMeters > 0.0 &&
        remainingDistanceMeters <= 500.0 &&
        hasParkingAction
    }

    public var body: some View {
        GeometryReader { geo in
            let landscape = isLandscapeViewport(geo.size)
            let isUltraShort = !landscape && SHLayout.isUltraShortPortrait(viewport: geo.size)
            let hMargin = SHLayout.hudHorizontalMargin(isLandscape: landscape, viewportWidth: geo.size.width)
            let topMargin = SHLayout.hudTopMargin(isLandscape: landscape, isUltraShortPortrait: isUltraShort)
            let bottomMargin = SHLayout.hudBottomMargin(
                isLandscape: landscape,
                bottomSafeInset: geo.safeAreaInsets.bottom,
                isUltraShortPortrait: isUltraShort
            )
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
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .shAdaptiveDynamicType(theme, maxHudSize: .accessibility2)
        .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
        .onChange(of: nav.driveMode, initial: true) { _, newMode in
            if newMode != .activeNavigation {
                isTopStepsExpanded = false
                isBottomControlsExpanded = false
            } else if theme.junctionFallbackMode == .firstPerson3D {
                #if canImport(SceneKit) && canImport(UIKit)
                if UIApplication.shared.applicationState == .active {
                    SHJunction3DViewPool.shared.prewarmIfNeeded()
                }
                #endif
            }
        }
        .onChange(of: music?.isExpanded ?? false) { _, expanded in
            if expanded && isBottomControlsExpanded {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                    isBottomControlsExpanded = false
                }
            }
        }
        .onChange(of: isBottomControlsExpanded) { _, expanded in
            if expanded, let music, music.isExpanded {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    music.isExpanded = false
                }
            }
        }
        .onChange(of: isTopStepsExpanded) { _, expanded in
            if expanded {
                if isBottomControlsExpanded {
                    isBottomControlsExpanded = false
                }
                if let music, music.isExpanded {
                    music.isExpanded = false
                }
            }
        }
    }

    private func portraitHUDLayout(viewportSize: CGSize) -> some View {
        let showControls = isHudControlsVisible || !theme.autoHideHudControls
        let isNarrow = SHLayout.isNarrowViewport(viewportSize.width)
        let isShortPortrait = SHLayout.isShortPortrait(viewport: viewportSize)
        let isUltraShort = SHLayout.isUltraShortPortrait(viewport: viewportSize)
        let compactCard = isNarrow || isShortPortrait
        let cardMaxW: CGFloat = SHLayout.isRegularCanvas(viewport: viewportSize, horizontalSizeClass: horizontalSizeClass)
            ? SHLayout.portraitMaxFloatingWidth
            : .infinity
        let showDevPill = nav.isDeveloperDebugMode &&
            !isTopStepsExpanded &&
            (showControls || nav.isPickingDebugOriginOnMap)
        let showMusicOnHUD = (music?.shouldShowOnHUD == true) && !suppressBottomBar && !isTopStepsExpanded
        let musicExpanded = (music?.isExpanded == true) && showMusicOnHUD
        let hasJunctionCard = (nav.activeJunctionImage != nil ||
            (nav.activeJunctionFallback != nil && theme.junctionFallbackMode != .customImagesOnly)) &&
            !(isShortPortrait && (musicExpanded || isBottomControlsExpanded))
        let allowLast500mParkingDock = (onOpenParking != nil) && !suppressBottomBar && !isTopStepsExpanded

        let compactRailVertical = isBottomControlsExpanded || isShortPortrait

        // v3.4.3 Fix: Decoupled dual-layer ZStack(alignment: .top) so expanding bottom controls / music /
        // Recenter NEVER pushes Row 1 (`TopUnifiedNavAndSpeedBannerCard`) upward across the Dynamic Island!
        // Both layers leave the central map area 100% transparent without opaque backgrounds or full-frame contentShape.
        return ZStack(alignment: .top) {
            // Top-Anchored Layer: Row 1 (Top Banner) + Row 2 (Left Status Stack & Right Circular Orb Rail)
            VStack(spacing: isUltraShort ? 5 : (isNarrow ? 8 : 10)) {
                // Row 1 (Req #4 Fix): TopUnifiedNavAndSpeedBannerCard ALWAYS owns Row 1 exclusively in both
                // Cruise and Active Navigation so expanding camera/lane/section alerts NEVER collides with Dev pill!
                if nav.driveMode == .activeNavigation {
                    TopUnifiedNavAndSpeedBannerCard(
                        nav: nav,
                        theme: theme,
                        compact: compactCard,
                        isStepsExpanded: $isTopStepsExpanded,
                        onInspectEnforcement: onInspectEnforcement,
                        onLongPressSpeedometer: onLongPressSpeedometer,
                        onUserInteraction: onHudInteraction,
                        onSelectStep: { step in
                            isFollowingMapCamera = false
                            nav.focusRouteStep(step)
                        },
                        ultraCompact: isUltraShort,
                        suppressNextStepForCompactBudget: isUltraShort && hasJunctionCard
                    )
                    .frame(maxWidth: cardMaxW)
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        Spacer(minLength: 0)
                        TopUnifiedNavAndSpeedBannerCard(
                            nav: nav,
                            theme: theme,
                            compact: compactCard,
                            isStepsExpanded: .constant(false),
                            onInspectEnforcement: onInspectEnforcement,
                            onLongPressSpeedometer: onLongPressSpeedometer,
                            onUserInteraction: onHudInteraction,
                            ultraCompact: isUltraShort
                        )
                    }
                    .frame(maxWidth: cardMaxW)
                }

                // Row 2: Dedicated non-overlapping Left Status Stack (Dev Pill -> Context Pills -> Junction View)
                // alongside Auto-Hideable Right Circular Orb Rail
                HStack(alignment: .top, spacing: isUltraShort ? 5 : (isNarrow ? 8 : 10)) {
                    VStack(alignment: .leading, spacing: isUltraShort ? 5 : (isNarrow ? 6 : 8)) {
                        if showDevPill {
                            DeveloperDebugStatusPillView(
                                nav: nav,
                                theme: theme,
                                compact: isNarrow,
                                onOpenDebugSheet: {
                                    onHudInteraction()
                                    onOpenDeveloperDebug()
                                }
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        if !isTopStepsExpanded {
                            // Audit #10 (v1.0.25): Hide secondary "Next Exit" pill while Junction Real-View photo is shown
                            LiveRoadContextPillsView(
                                nav: nav,
                                theme: theme,
                                suppressSecondaryFacilityPill: hasJunctionCard
                            )
                            if hasJunctionCard {
                                JunctionRealViewCard(
                                    nav: nav,
                                    theme: theme,
                                    isLandscape: false,
                                    isShortViewport: isShortPortrait,
                                    isUltraShortViewport: isUltraShort
                                )
                                .frame(maxWidth: cardMaxW, alignment: .topLeading)
                            }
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
                            compactVerticalSpacing: compactRailVertical,
                            overflowCompactMode: isUltraShort,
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

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .zIndex(isTopStepsExpanded ? 2 : 0)

            // Bottom-Anchored Layer: Row 3 (Recenter + Music/Parking Dock) + Row 4 (Bottom Control Bar / Road Footer)
            VStack(spacing: isUltraShort ? 5 : (isNarrow ? 8 : 10)) {
                Spacer(minLength: 0)

                // Row 3 (v3.4.2): Dead-Center Recenter Camera Button + Slim Music / Last 500m Parking Dock.
                // `RecenterCameraButtonView` is ALWAYS locked strictly to horizontal screen center regardless of
                // whether the music orb is collapsed, expanded, or the 500m parking pill is shown!
                if !suppressBottomBar {
                    if musicExpanded, let music {
                        VStack(alignment: .center, spacing: 8) {
                            if allowLast500mParkingDock || !isFollowingMapCamera {
                                ZStack(alignment: .bottom) {
                                    if allowLast500mParkingDock {
                                        Last500mDestinationParkingOrbButton(
                                            nav: nav,
                                            theme: theme,
                                            isParkingLayerVisible: isParkingLayerVisible,
                                            compact: isNarrow,
                                            onTap: {
                                                onHudInteraction()
                                                onOpenParking?()
                                            },
                                            onLongPress: {
                                                onHudInteraction()
                                                onToggleParkingLayer?()
                                            }
                                        )
                                        .frame(maxWidth: .infinity, alignment: .bottomLeading)
                                    }
                                    if !isFollowingMapCamera {
                                        RecenterCameraButtonView(
                                            theme: theme,
                                            isFollowingMapCamera: $isFollowingMapCamera,
                                            onHudInteraction: onHudInteraction,
                                            onRecenter: { nav.clearFocusedStep() }
                                        )
                                        .frame(maxWidth: .infinity, alignment: .center)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                            }

                            HUDMusicExpandedMiniPlayerCard(
                                music: music,
                                theme: theme,
                                compact: isNarrow,
                                maxExpandedWidth: min(336, SHLayout.isRegularCanvas(viewport: viewportSize, horizontalSizeClass: horizontalSizeClass)
                                    ? SHLayout.portraitMaxFloatingWidth
                                    : viewportSize.width - 24),
                                onUserInteraction: onHudInteraction,
                                onOpenMediaLibraryPicker: { onOpenMusicLibraryPicker?() }
                            )
                            .transition(.scale(scale: 0.92, anchor: .bottom).combined(with: .opacity))
                        }
                        .frame(maxWidth: cardMaxW)
                    } else if allowLast500mParkingDock || showMusicOnHUD || !isFollowingMapCamera {
                        ZStack(alignment: .bottom) {
                            if allowLast500mParkingDock || showMusicOnHUD {
                                VStack(alignment: .leading, spacing: 8) {
                                    if allowLast500mParkingDock {
                                        Last500mDestinationParkingOrbButton(
                                            nav: nav,
                                            theme: theme,
                                            isParkingLayerVisible: isParkingLayerVisible,
                                            compact: isNarrow,
                                            onTap: {
                                                onHudInteraction()
                                                onOpenParking?()
                                            },
                                            onLongPress: {
                                                onHudInteraction()
                                                onToggleParkingLayer?()
                                            }
                                        )
                                    }
                                    if showMusicOnHUD, let music {
                                        HUDMusicCollapsedOrbButton(
                                            music: music,
                                            theme: theme,
                                            compact: isNarrow,
                                            onUserInteraction: onHudInteraction
                                        )
                                        .transition(.scale(scale: 0.88).combined(with: .opacity))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .bottomLeading)
                            }

                            if !isFollowingMapCamera {
                                RecenterCameraButtonView(
                                    theme: theme,
                                    isFollowingMapCamera: $isFollowingMapCamera,
                                    onHudInteraction: onHudInteraction,
                                    onRecenter: { nav.clearFocusedStep() }
                                )
                                .frame(maxWidth: .infinity, alignment: .bottom)
                            }
                        }
                        .frame(maxWidth: cardMaxW)
                    }
                }

                // Suppress bottom HUD cards cleanly while the unified active-nav place action card is presented,
                // preventing double-stacked glass layers over the bottom of the screen.
                if !suppressBottomBar {
                    if nav.driveMode == .activeNavigation {
                        BottomNavigationControlBarView(
                            nav: nav,
                            theme: theme,
                            isExpanded: $isBottomControlsExpanded,
                            compact: compactCard,
                            ultraCompact: isUltraShort,
                            onOpenWaypoints: {
                                onHudInteraction()
                                onOpenWaypoints()
                            },
                            onUserInteraction: onHudInteraction,
                            onLongPressRoadFooter: onLongPressRoadFooter,
                            onTripleTapRoadFooter: onTripleTapRoadFooter,
                            onWheelPickerVisibilityChanged: onFooterWheelPickerVisibilityChanged
                        )
                        .frame(maxWidth: cardMaxW)
                    } else {
                        CurrentRoadFooterStripView(
                            nav: nav,
                            theme: theme,
                            compact: compactCard,
                            ultraCompact: isUltraShort,
                            onLongPressEmergencyCard: onLongPressRoadFooter,
                            onTripleTapParkedFinder: onTripleTapRoadFooter,
                            onWheelPickerVisibilityChanged: onFooterWheelPickerVisibilityChanged
                        )
                        .frame(maxWidth: cardMaxW)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .zIndex(isBottomControlsExpanded ? 2 : 1)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.85), value: showControls)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: suppressBottomBar)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: musicExpanded)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: isBottomControlsExpanded)
    }

    /// Apple Maps / CarPlay-style Split-Column Landscape HUD (v3.4.2 Zero-Puck-Overlap + Dead-Center Recenter):
    /// - Left Telemetry Column: Top Banner + Context/Junction + Slim Music & Last 500m Parking Dock tucked cleanly
    ///   above the bottom bar (`maxExpandedWidth: leftColumnWidth`) so the central vehicle arrow stays 100% unobstructed!
    /// - Open Right Viewport: Top-Right horizontal 6-orb rail + Dev Debug Pill; bottom completely clear.
    /// - Outer `ZStack(alignment: .bottom)`: `RecenterCameraButtonView` locked strictly to horizontal screen center!
    private func landscapeHUDLayout(viewportSize: CGSize, horizontalMargin: CGFloat) -> some View {
        let showControls = isHudControlsVisible || !theme.autoHideHudControls
        let usableWidth = max(320, viewportSize.width - horizontalMargin * 2)
        let leftColumnWidth = SHLayout.landscapeHudSidebarWidth(usableWidth: usableWidth, uiScale: theme.effectiveUiScale)
        let isShort = SHLayout.isShortLandscape(viewportSize.height)
        let showMusicInSidebar = (music?.shouldShowOnHUD == true) && !suppressBottomBar && !isTopStepsExpanded
        let musicExpanded = (music?.isExpanded == true) && showMusicInSidebar && !(isShort && isBottomControlsExpanded)
        let hasJunctionCard = nav.activeJunctionImage != nil ||
            (nav.activeJunctionFallback != nil && theme.junctionFallbackMode != .customImagesOnly)
        // On short 375-430pt landscape displays, keep expanded music mutually exclusive with JunctionRealViewCard
        // and suppress context pills when music/junction/bottom drawer expands so left column NEVER overflows vertically!
        let showJunctionInSidebar = hasJunctionCard && !isTopStepsExpanded && !isBottomControlsExpanded && !suppressBottomBar && !(isShort && musicExpanded)
        let showContextPillsInSidebar = !isTopStepsExpanded &&
            !(isShort && (showJunctionInSidebar || isBottomControlsExpanded || musicExpanded))
        let showBottomInSidebar = !suppressBottomBar && !(isShort && isTopStepsExpanded)
        let showDockInSidebar = !(isShort && isBottomControlsExpanded)
        let landscapeExpandedStepsMaxH = max(76, viewportSize.height - (showBottomInSidebar ? 236 : 164))
        let showDevPillInRightCanvas = nav.isDeveloperDebugMode && (showControls || nav.isPickingDebugOriginOnMap)
        let allowLast500mParkingDock = (onOpenParking != nil) && !suppressBottomBar && !isTopStepsExpanded

        return ZStack(alignment: .bottom) {
            HStack(alignment: .top, spacing: 10) {
                // LEFT COLUMN: Primary Navigation / Cruise Telemetry + Bottom-Docked Slim Music & Parking
                VStack(alignment: .leading, spacing: isShort ? 5 : 6) {
                    TopUnifiedNavAndSpeedBannerCard(
                        nav: nav,
                        theme: theme,
                        compact: true,
                        isStepsExpanded: nav.driveMode == .activeNavigation ? $isTopStepsExpanded : .constant(false),
                        onInspectEnforcement: onInspectEnforcement,
                        onLongPressSpeedometer: onLongPressSpeedometer,
                        onUserInteraction: onHudInteraction,
                        onSelectStep: { step in
                            isFollowingMapCamera = false
                            nav.focusRouteStep(step)
                        },
                        maxExpandedStepsHeight: landscapeExpandedStepsMaxH
                    )
                    .frame(maxWidth: leftColumnWidth, alignment: .leading)

                    if showContextPillsInSidebar {
                        LiveRoadContextPillsView(
                            nav: nav,
                            theme: theme,
                            suppressSecondaryFacilityPill: true
                        )
                    }

                    if showJunctionInSidebar {
                        JunctionRealViewCard(nav: nav, theme: theme, isLandscape: true, isShortViewport: isShort)
                            .frame(maxWidth: leftColumnWidth, alignment: .topLeading)
                    }

                    Spacer(minLength: 2)

                    if showBottomInSidebar {
                        if showDockInSidebar, musicExpanded, let music {
                            VStack(alignment: .leading, spacing: 5) {
                                if allowLast500mParkingDock {
                                    Last500mDestinationParkingOrbButton(
                                        nav: nav,
                                        theme: theme,
                                        isParkingLayerVisible: isParkingLayerVisible,
                                        compact: true,
                                        onTap: {
                                            onHudInteraction()
                                            onOpenParking?()
                                        },
                                        onLongPress: {
                                            onHudInteraction()
                                            onToggleParkingLayer?()
                                        }
                                    )
                                }
                                HUDMusicExpandedMiniPlayerCard(
                                    music: music,
                                    theme: theme,
                                    compact: true,
                                    maxExpandedWidth: leftColumnWidth,
                                    onUserInteraction: onHudInteraction,
                                    onOpenMediaLibraryPicker: { onOpenMusicLibraryPicker?() }
                                )
                                .transition(.scale(scale: 0.92, anchor: .bottomLeading).combined(with: .opacity))
                            }
                            .frame(maxWidth: leftColumnWidth, alignment: .leading)
                        } else if showDockInSidebar && (showMusicInSidebar || allowLast500mParkingDock) {
                            HStack(alignment: .bottom, spacing: 8) {
                                if showMusicInSidebar, let music {
                                    HUDMusicCollapsedOrbButton(
                                        music: music,
                                        theme: theme,
                                        compact: true,
                                        onUserInteraction: onHudInteraction
                                    )
                                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                                }
                                if allowLast500mParkingDock {
                                    Last500mDestinationParkingOrbButton(
                                        nav: nav,
                                        theme: theme,
                                        isParkingLayerVisible: isParkingLayerVisible,
                                        compact: true,
                                        onTap: {
                                            onHudInteraction()
                                            onOpenParking?()
                                        },
                                        onLongPress: {
                                            onHudInteraction()
                                            onToggleParkingLayer?()
                                        }
                                    )
                                }
                            }
                            .frame(maxWidth: leftColumnWidth, alignment: .leading)
                        }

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
                                onTripleTapRoadFooter: onTripleTapRoadFooter,
                                onWheelPickerVisibilityChanged: onFooterWheelPickerVisibilityChanged
                            )
                            .frame(maxWidth: leftColumnWidth, alignment: .leading)
                        } else {
                            CurrentRoadFooterStripView(
                                nav: nav,
                                theme: theme,
                                compact: true,
                                onLongPressEmergencyCard: onLongPressRoadFooter,
                                onTripleTapParkedFinder: onTripleTapRoadFooter,
                                onWheelPickerVisibilityChanged: onFooterWheelPickerVisibilityChanged
                            )
                            .frame(maxWidth: leftColumnWidth, alignment: .leading)
                        }
                    }
                }
                .frame(width: leftColumnWidth, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .topLeading)

                // RIGHT OPEN MAP VIEWPORT: Top-Right Horizontal 6-Orb Rail + Dev Status Pill (Bottom 100% clear for map & centered Recenter!)
                VStack(alignment: .trailing, spacing: isShort ? 5 : 7) {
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

                    // Req #4 Fix: Dev Debug Pill lives cleanly in the spacious right viewport below the orb rail,
                    // guaranteeing zero collision with the left navigation/cruise telemetry column even at 375pt height!
                    if showDevPillInRightCanvas {
                        DeveloperDebugStatusPillView(
                            nav: nav,
                            theme: theme,
                            compact: true,
                            onOpenDebugSheet: {
                                onHudInteraction()
                                onOpenDeveloperDebug()
                            }
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }

            if !suppressBottomBar && !isFollowingMapCamera {
                RecenterCameraButtonView(
                    theme: theme,
                    isFollowingMapCamera: $isFollowingMapCamera,
                    compact: true,
                    onHudInteraction: onHudInteraction,
                    onRecenter: { nav.clearFocusedStep() }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                .frame(maxWidth: .infinity, alignment: .bottom)
                .padding(.leading, leftColumnWidth + 10)
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.85), value: showControls)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: isTopStepsExpanded)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: isBottomControlsExpanded)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: suppressBottomBar)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: musicExpanded)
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
    var compact: Bool = false
    let onOpenDebugSheet: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            if nav.isPickingDebugOriginOnMap {
                Image(systemName: "mappin.and.ellipse")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
                Text(theme.tr("長按地圖設虛擬起點", "Long-press map for virtual origin"))
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Button {
                    nav.isPickingDebugOriginOnMap = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr(
                    "取消地圖選取虛擬起點",
                    "Cancel map origin selection",
                    "仮想出発地の地図選択をキャンセル"
                ))
            } else {
                Button(action: onOpenDebugSheet) {
                    HStack(spacing: 5) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                        Text(nav.isDeveloperAutoDriving
                             ? theme.tr("DEV 虛擬巡航中", "DEV Virtual Cruise", "DEV 仮想走行中")
                             : theme.tr("DEV 調試中", "DEV Debug", "DEV デバッグ中"))
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr(
                    "開啟開發者調試面板",
                    "Open Developer Debug Panel",
                    "開発者デバッグパネルを開く"
                ))
            }
        }
        .padding(.horizontal, compact ? 10 : 12)
        .frame(minHeight: SHLayout.minTouchTarget)
        .shAppleMapsCapsuleGlass(theme, interactive: true)
    }
}

/// v3.3 Req #2 & v3.4.0 Perf Fix: Observation-isolated Last 500m Destination Parking Orb.
/// Reads `nav.remainingDistanceMeters` ONLY inside this leaf view so 1Hz navigation ticks NEVER redraw the entire HUD!
private struct Last500mDestinationParkingOrbButton: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let isParkingLayerVisible: Bool
    let compact: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void

    var body: some View {
        let rem = nav.remainingDistanceMeters
        let visible = NavigationHUDView.shouldShowLast500mParkingDock(
            isActiveNavigation: nav.driveMode == .activeNavigation,
            remainingDistanceMeters: rem,
            hasParkingAction: true
        )
        if visible {
            let rounded = max(10, Int((rem / 10.0).rounded() * 10))
            let orbSize: CGFloat = compact ? SHLayout.minTouchTarget : 46
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(Color.blue.gradient)
                        .frame(width: 28, height: 28)
                    Text("P")
                        .font(.system(size: 16, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 0.5) {
                    Text(theme.tr("車位", "Park", "駐車"))
                        .font(.system(size: SHLayout.minReadableFontPt, weight: .bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(rounded)m")
                        .font(.system(size: SHLayout.minReadableFontPt, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.blue)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 11)
            .frame(minWidth: SHLayout.minTouchTarget, minHeight: orbSize)
            .shAppleMapsCapsuleGlass(theme, interactive: true)
            .overlay(
                Capsule()
                    .strokeBorder(isParkingLayerVisible ? Color.blue.opacity(0.65) : Color.clear, lineWidth: 1.4)
                    .allowsHitTesting(false)
            )
            .contentShape(Capsule())
            .onTapGesture(perform: onTap)
            .highPriorityGesture(
                LongPressGesture(minimumDuration: 0.55).onEnded { _ in
                    onLongPress()
                }
            )
            .accessibilityLabel(theme.tr(
                "即將抵達，點擊搜尋目的地附近停車場，長按切換地圖 P 標記",
                "Arriving soon — tap to find destination parking, long-press to toggle P layer",
                "まもなく到着・タップで周辺駐車場を検索、長押しでP表示切替"
            ))
            .accessibilityAddTraits(.isButton)
            .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }
}

private struct JunctionRealViewCard: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let isLandscape: Bool
    var isShortViewport: Bool = false
    var isUltraShortViewport: Bool = false

    var body: some View {
        let radius = SHLayout.junctionCardRadius(compact: isLandscape)
        let photoHeight: CGFloat = SHLayout.junctionPhotoHeight(
            isLandscape: isLandscape,
            isShortViewport: isShortViewport,
            isUltraShortViewport: isUltraShortViewport
        )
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
                .accessibilityLabel(theme.tr("關閉路口實景圖", "Dismiss Junction Photo", "交差点画像を閉じる"))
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
                isShortViewport: isShortViewport,
                isUltraShortViewport: isUltraShortViewport,
                userCoordinate: nav.currentCoordinate,
                userHeadingDegrees: nav.currentHeading,
                buildings: nav.activeJunctionBuildings,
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
    var compact: Bool = false
    var onHudInteraction: (() -> Void)? = nil
    var onRecenter: (() -> Void)? = nil

    private var btnScale: CGFloat {
        compact ? min(1.06, max(0.90, theme.effectiveUiScale)) : theme.effectiveUiScale
    }

    var body: some View {
        Button {
            onHudInteraction?()
            onRecenter?()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(duration: 0.35)) {
                isFollowingMapCamera = true
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "location.fill")
                Text(theme.tr("回到目前位置", "Recenter"))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .font((compact ? Font.footnote : Font.subheadline).weight(.semibold))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, (compact ? 12 : 16) * btnScale)
            .frame(minWidth: SHLayout.minTouchTarget, minHeight: max(SHLayout.minTouchTarget, SHLayout.minTouchTarget * (compact ? 1.0 : btnScale)))
            .shAppleMapsCapsuleGlass(theme, interactive: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(SHOrbPressButtonStyle(onPressDown: onHudInteraction))
        .accessibilityLabel(theme.tr("回到目前位置", "Recenter on current location", "現在地に戻る"))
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
    var compactVerticalSpacing: Bool = false
    var overflowCompactMode: Bool = false
    let onHudInteraction: () -> Void
    let onOpenSearch: () -> Void
    let onOpenCctvNearMe: () -> Void
    let onOpenSettings: () -> Void
    let onLongPressSettings: () -> Void
    let onLongPressVehicle: () -> Void
    let onLongPressCompass: () -> Void
    let onToggleVoiceMute: ((Bool) -> Void)?

    @State private var isVehicleDrawerExpanded: Bool = false
    @State private var isOverflowDrawerExpanded: Bool = false
    @State private var suppressNextSettingsTap: Bool = false
    @State private var suppressNextVehicleTap: Bool = false
    @State private var suppressNextCompassTap: Bool = false

    private var btnScale: CGFloat {
        if overflowCompactMode && !compactForLandscape {
            return 1.0
        }
        let base: CGFloat = compactForLandscape ? 0.94 : 1.0
        let scaled = base * theme.effectiveUiScale
        return compactForLandscape ? min(1.08, max(0.88, scaled)) : min(1.26, max(0.88, scaled))
    }
    /// Apple HIG strictly requires >= 44x44 pt touch targets even in landscape or compact portrait expansion.
    private var orbSize: CGFloat {
        if overflowCompactMode && !compactForLandscape {
            return SHLayout.minTouchTarget
        }
        if compactForLandscape {
            return min(48, max(SHLayout.minTouchTarget, 44 * btnScale))
        }
        if compactVerticalSpacing {
            return min(46, max(SHLayout.minTouchTarget, 44 * btnScale))
        }
        return max(SHLayout.minTouchTarget, 46 * btnScale)
    }

    private var isVoiceMuted: Bool {
        !theme.enableVoiceGuidance || (!theme.enableEnforcementVoiceGroup && !theme.enableNavigationVoiceGroup)
    }

    private var otherVehicleModes: [SHVehicleMode] {
        SHVehicleMode.allCases.filter { $0 != nav.preferences.vehicle }
    }

    var body: some View {
        Group {
            if compactForLandscape {
                HStack(alignment: .center, spacing: 6) {
                    settingsOrb
                    voiceMuteOrb
                    cctvOrb
                    searchOrb
                    vehicleOrbButton
                    compassOrb
                }
                .overlay(alignment: .topTrailing) {
                    if isVehicleDrawerExpanded {
                        vehicleDrawerOptions
                            .offset(y: orbSize + 6)
                    }
                }
                .zIndex(isVehicleDrawerExpanded ? 20 : 0)
            } else if overflowCompactMode {
                VStack(alignment: .trailing, spacing: 4) {
                    voiceMuteOrb
                    searchOrb
                    compassOrb
                    overflowMoreOrb
                        .overlay(alignment: .trailing) {
                            if isOverflowDrawerExpanded {
                                overflowDrawerPill
                                    .offset(x: -(orbSize + 8))
                            }
                        }
                        .zIndex(isOverflowDrawerExpanded ? 25 : 0)
                }
            } else {
                VStack(alignment: .trailing, spacing: compactVerticalSpacing ? 6 : 10) {
                    settingsOrb
                    voiceMuteOrb
                    cctvOrb
                    searchOrb
                    vehicleOrbButton
                        .overlay(alignment: .topTrailing) {
                            if isVehicleDrawerExpanded {
                                vehicleDrawerOptions
                                    .offset(x: -(orbSize + 8))
                            }
                        }
                        .zIndex(isVehicleDrawerExpanded ? 20 : 0)
                    compassOrb
                }
            }
        }
        // v3.4.5 Fix: Absorb slight gap taps inside `.background` so they never fall through to the map,
        // while touch-down auto-hide renewal & long-press flag reset run natively via `SHOrbPressButtonStyle`
        // (zero competing outer `DragGesture`!).
        .padding(overflowCompactMode && !compactForLandscape ? 2 : 4)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    onHudInteraction()
                }
                .accessibilityHidden(true)
        }
        .onDisappear {
            isVehicleDrawerExpanded = false
            isOverflowDrawerExpanded = false
        }
    }

    private var overflowMoreOrb: some View {
        Button {
            onHudInteraction()
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                isOverflowDrawerExpanded.toggle()
                if !isOverflowDrawerExpanded {
                    isVehicleDrawerExpanded = false
                }
            }
        } label: {
            Image(systemName: isOverflowDrawerExpanded ? "xmark" : "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: orbSize, height: orbSize)
                .shAppleMapsOrbGlass(theme, highlightedTint: isOverflowDrawerExpanded ? .blue : nil)
                .contentShape(Rectangle())
        }
        .buttonStyle(SHOrbPressButtonStyle(onPressDown: { handleOrbPressDown() }))
        .accessibilityLabel(isOverflowDrawerExpanded
            ? theme.tr("收合更多工具", "Close more tools", "その他のツールを閉じる")
            : theme.tr("更多工具：設定、路況與車種", "More tools: settings, CCTV & vehicle", "その他のツール：設定・カメラ・車種"))
    }

    private var overflowDrawerPill: some View {
        HStack(spacing: 6) {
            settingsOrb
            cctvOrb
            vehicleOrbButton
        }
        .padding(4)
        .fixedSize()
        .shAppleMapsCapsuleGlass(theme, interactive: false)
        .overlay(alignment: .topTrailing) {
            if isVehicleDrawerExpanded {
                vehicleDrawerOptions
                    .offset(y: orbSize + 14)
            }
        }
        .zIndex(isVehicleDrawerExpanded ? 26 : 0)
        .transition(AnyTransition.asymmetric(
            insertion: AnyTransition.move(edge: .trailing)
                .combined(with: AnyTransition.scale(scale: 0.88, anchor: .trailing))
                .combined(with: AnyTransition.opacity),
            removal: AnyTransition.move(edge: .trailing)
                .combined(with: AnyTransition.scale(scale: 0.90, anchor: .trailing))
                .combined(with: AnyTransition.opacity)
        ))
    }

    private func handleOrbPressDown() {
        if suppressNextSettingsTap { suppressNextSettingsTap = false }
        if suppressNextVehicleTap { suppressNextVehicleTap = false }
        if suppressNextCompassTap { suppressNextCompassTap = false }
        onHudInteraction()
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
                .contentShape(Rectangle())
        }
        .buttonStyle(SHOrbPressButtonStyle(onPressDown: { handleOrbPressDown() }))
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: muted)
        .accessibilityLabel(muted
            ? theme.tr("語音已靜音（點擊開啟語音播報）", "Voice muted (tap to unmute)", "音声ミュート中（タップで解除）")
            : theme.tr("語音播報中（點擊快速靜音）", "Voice on (tap to mute)", "音声案内オン（タップでミュート）"))
    }

    private var settingsOrb: some View {
        Button {
            if suppressNextSettingsTap {
                suppressNextSettingsTap = false
                return
            }
            onHudInteraction()
            collapseVehicleDrawerIfNeeded()
            onOpenSettings()
        } label: {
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
            .contentShape(Rectangle())
        }
        .buttonStyle(SHOrbPressButtonStyle(onPressDown: { handleOrbPressDown() }))
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.65).onEnded { _ in
                suppressNextSettingsTap = true
                onHudInteraction()
                collapseVehicleDrawerIfNeeded()
                onLongPressSettings()
            }
        )
        .accessibilityLabel(nav.isDeveloperDebugMode
            ? theme.tr("設定（開發者調試中，長按退出並還原定位）", "Settings (Dev Debug active, long-press to exit)", "設定（開発者デバッグ中、長押しで終了）")
            : theme.tr("設定（長按進入開發者調試）", "Settings (long-press for Dev Debug)", "設定（長押しで開発者デバッグ）"))
    }

    private var cctvOrb: some View {
        hudOrbButton(
            symbol: "video.fill",
            label: theme.tr("即時路況影像", "Live Traffic CCTV", "周辺ライブカメラ"),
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
            label: theme.tr("搜尋地點與地址", "Search Places & Addresses", "場所・住所を検索"),
            action: {
                onHudInteraction()
                collapseVehicleDrawerIfNeeded()
                onOpenSearch()
            }
        )
    }

    private var vehicleOrbButton: some View {
        Button {
            if suppressNextVehicleTap {
                suppressNextVehicleTap = false
                return
            }
            onHudInteraction()
            withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                isVehicleDrawerExpanded.toggle()
            }
        } label: {
            Image(systemName: nav.preferences.vehicle.sfSymbolName)
                .font(.system(size: 19 * btnScale, weight: .medium))
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: orbSize, height: orbSize)
                .shAppleMapsOrbGlass(theme, highlightedTint: isVehicleDrawerExpanded ? .blue : nil)
                .contentShape(Rectangle())
        }
        .buttonStyle(SHOrbPressButtonStyle(onPressDown: { handleOrbPressDown() }))
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.65).onEnded { _ in
                suppressNextVehicleTap = true
                onHudInteraction()
                collapseVehicleDrawerIfNeeded()
                onLongPressVehicle()
            }
        )
        .accessibilityLabel(theme.tr(
            "改變模式：目前 \(nav.preferences.vehicle.displayName)（長按進入車輛管理）",
            "Switch mode: currently \(nav.preferences.vehicle.localizedName(.english)) (long-press for vehicle manager)",
            "車種切替：現在 \(nav.preferences.vehicle.localizedName(.japanese))（長押しで車両管理）"
        ))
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
                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: max(SHLayout.minTouchTarget, 44 * btnScale))
                    .shAppleMapsCapsuleGlass(theme, interactive: false)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SHOrbPressButtonStyle(onPressDown: onHudInteraction))
                .accessibilityLabel(theme.tr(
                    "切換至 \(mode.displayName) 模式",
                    "Switch to \(mode.localizedName(.english)) mode",
                    "\(mode.localizedName(.japanese))モードに切替"
                ))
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
        Button {
            if suppressNextCompassTap {
                suppressNextCompassTap = false
                return
            }
            onHudInteraction()
            collapseVehicleDrawerIfNeeded()
            isNorthUpCamera.toggle()
            isFollowingMapCamera = true
            nav.clearFocusedStep()
        } label: {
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
            .contentShape(Rectangle())
        }
        .buttonStyle(SHOrbPressButtonStyle(onPressDown: { handleOrbPressDown() }))
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.65).onEnded { _ in
                suppressNextCompassTap = true
                onHudInteraction()
                collapseVehicleDrawerIfNeeded()
                onLongPressCompass()
            }
        )
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: isNorthUpCamera)
        .accessibilityLabel(isNorthUpCamera
            ? theme.tr("指北針：正北朝上（長按開啟找車雷達）", "Compass: North-Up (long-press for Parked Vehicle Finder)", "コンパス：北上固定（長押しで駐車位置検索）")
            : theme.tr("指北針：朝向前進方向（長按開啟找車雷達）", "Compass: Heading-Up (long-press for Parked Vehicle Finder)", "コンパス：進行方向上（長押しで駐車位置検索）"))
    }

    private func collapseVehicleDrawerIfNeeded() {
        if isVehicleDrawerExpanded || isOverflowDrawerExpanded {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                isVehicleDrawerExpanded = false
                isOverflowDrawerExpanded = false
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
                .contentShape(Rectangle())
        }
        .buttonStyle(SHOrbPressButtonStyle(onPressDown: { handleOrbPressDown() }))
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
