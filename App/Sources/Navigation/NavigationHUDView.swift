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

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isTopStepsExpanded: Bool = false

    private func isLandscapeViewport(_ size: CGSize) -> Bool {
        verticalSizeClass == .compact || size.width > size.height * 1.12
    }

    public init(
        nav: NavSessionController,
        theme: ThemeManager,
        isFollowingMapCamera: Binding<Bool>,
        isNorthUpCamera: Binding<Bool> = .constant(false),
        isHudControlsVisible: Bool = true,
        isBottomControlsExpanded: Binding<Bool> = .constant(false),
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
        onTripleTapRoadFooter: @escaping () -> Void = {}
    ) {
        self.nav = nav
        self.theme = theme
        self._isFollowingMapCamera = isFollowingMapCamera
        self._isNorthUpCamera = isNorthUpCamera
        self.isHudControlsVisible = isHudControlsVisible
        self._isBottomControlsExpanded = isBottomControlsExpanded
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
    }

    public var body: some View {
        GeometryReader { geo in
            let landscape = isLandscapeViewport(geo.size)
            Group {
                if landscape {
                    landscapeHUDLayout(viewportSize: geo.size)
                } else {
                    portraitHUDLayout
                }
            }
            .padding(.horizontal, landscape ? 10 : 12)
            .padding(.vertical, landscape ? 6 : 8)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
        .onChange(of: nav.driveMode) { _, newMode in
            if newMode != .activeNavigation {
                isTopStepsExpanded = false
                isBottomControlsExpanded = false
            }
        }
    }

    private var portraitHUDLayout: some View {
        let showControls = isHudControlsVisible || !theme.autoHideHudControls
        return VStack(spacing: 10) {
            if nav.driveMode == .activeNavigation {
                TopUnifiedNavAndSpeedBannerCard(
                    nav: nav,
                    theme: theme,
                    compact: false,
                    isStepsExpanded: $isTopStepsExpanded,
                    onInspectEnforcement: onInspectEnforcement,
                    onLongPressSpeedometer: onLongPressSpeedometer,
                    onUserInteraction: onHudInteraction
                )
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
                        compact: false,
                        isStepsExpanded: .constant(false),
                        onInspectEnforcement: onInspectEnforcement,
                        onLongPressSpeedometer: onLongPressSpeedometer,
                        onUserInteraction: onHudInteraction
                    )
                }
            }

            // Row 2: Developer Debug Pill / Context Pills / Junction Real View on Left + Auto-Hideable Right Circular Orb Rail
            HStack(alignment: .top, spacing: 10) {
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
                        JunctionRealViewCard(nav: nav, theme: theme, isLandscape: false)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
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
                        onLongPressCompass: onLongPressCompass
                    )
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }

            Spacer(minLength: 10)

            if !isFollowingMapCamera {
                RecenterCameraButtonView(theme: theme, isFollowingMapCamera: $isFollowingMapCamera)
            }

            // Req #115 & #116 (v1.0.63):
            // - During Active Navigation: Road Footer is integrated at the bottom of the 3-column ETA card,
            //   and per-step Weather (icon + %) is integrated directly inside the Top Banner & its pulled-down drawer!
            // - During Cruise Radar (no bottom ETA card): keep the standalone floating road-name pill at bottom.
            if nav.driveMode == .activeNavigation {
                BottomNavigationControlBarView(
                    nav: nav,
                    theme: theme,
                    isExpanded: $isBottomControlsExpanded,
                    onOpenWaypoints: {
                        onHudInteraction()
                        onOpenWaypoints()
                    },
                    onUserInteraction: onHudInteraction,
                    onLongPressRoadFooter: onLongPressRoadFooter,
                    onTripleTapRoadFooter: onTripleTapRoadFooter
                )
            } else {
                CurrentRoadFooterStripView(
                    nav: nav,
                    theme: theme,
                    onLongPressEmergencyCard: onLongPressRoadFooter,
                    onTripleTapParkedFinder: onTripleTapRoadFooter
                )
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.85), value: showControls)
    }

    /// Apple Maps / CarPlay-style Split-Column Landscape HUD:
    /// - Active Navigation: Left fixed-width telemetry column (Turn/Speed Banner -> Junction -> Compact ETA/Road Footer)
    ///   leaving the ENTIRE right 58-60% of the screen 100% open top-to-bottom for unobstructed road view.
    /// - Cruise / Free-Drive: Compact floating Top-Left speed/camera cluster & Bottom-Left road pill.
    /// - Trailing Controls: Single sleek HORIZONTAL orb rail in the top-right corner (never overflows vertically!)
    ///   with the Recenter button cleanly tucked in the bottom-right corner.
    private func landscapeHUDLayout(viewportSize: CGSize) -> some View {
        let showControls = isHudControlsVisible || !theme.autoHideHudControls
        let usableWidth = max(320, viewportSize.width - 20)
        let leftColumnWidth = min(334, max(276, usableWidth * 0.41))
        let hasJunctionCard = nav.activeJunctionImage != nil ||
            (nav.activeJunctionFallback != nil && theme.junctionFallbackMode != .customImagesOnly)
        let showJunctionInSidebar = hasJunctionCard && !isTopStepsExpanded && !isBottomControlsExpanded

        return HStack(alignment: .top, spacing: 10) {
            // LEFT COLUMN: Primary Navigation / Cruise Telemetry
            VStack(alignment: .leading, spacing: 6) {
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
                        JunctionRealViewCard(nav: nav, theme: theme, isLandscape: true)
                            .frame(maxWidth: leftColumnWidth, alignment: .topLeading)
                    }
                }

                Spacer(minLength: 2)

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
                    .frame(maxWidth: leftColumnWidth + 40, alignment: .leading)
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
                        onLongPressCompass: onLongPressCompass
                    )
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                Spacer(minLength: 0)

                if !isFollowingMapCamera {
                    RecenterCameraButtonView(theme: theme, isFollowingMapCamera: $isFollowingMapCamera)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.85), value: showControls)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: isTopStepsExpanded)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: isBottomControlsExpanded)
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
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else {
                Button(action: onOpenDebugSheet) {
                    HStack(spacing: 6) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.orange)
                        Text(nav.isDeveloperAutoDriving
                             ? theme.tr("DEV 虛擬巡航中", "DEV Virtual Cruise")
                             : theme.tr("DEV 調試中", "DEV Debug"))
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .shAppleMapsSheetGlass(theme, cornerRadius: 100)
    }
}

private struct JunctionRealViewCard: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let isLandscape: Bool

    var body: some View {
        if let uiImage = nav.activeJunctionImage {
            ZStack(alignment: .topTrailing) {
                Image(uiImage: uiImage)
                    .resizable()
                    .frame(maxWidth: .infinity)
                    .frame(height: isLandscape ? 114 : 162)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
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
                        .padding(7)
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

    private var btnScale: CGFloat { theme.isGloveLargeButtonMode ? 1.22 : 1.0 }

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
                .padding(.vertical, 10 * btnScale)
                .shAppleMapsSheetGlass(theme, cornerRadius: 100)
        }
        .buttonStyle(.plain)
    }
}

/// Req #109 (v1.0.61): Authentic iOS 26 Apple Maps Trailing-Edge Floating Circular Liquid Glass Orbs.
/// Preserves ALL 5 controls (zero buttons removed):
/// 1. 設定 (長按切換開發者調試)  2. CCTV  3. 搜尋  4. 改變模式 (downward drawer)  5. 指北針 (正北 / 車頭，長按找車雷達)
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

    @State private var isVehicleDrawerExpanded: Bool = false

    private var btnScale: CGFloat {
        let base: CGFloat = compactForLandscape ? 0.84 : 1.0
        return theme.isGloveLargeButtonMode ? (base * 1.14) : base
    }
    private var orbSize: CGFloat { 46 * btnScale }

    private var otherVehicleModes: [SHVehicleMode] {
        SHVehicleMode.allCases.filter { $0 != nav.preferences.vehicle }
    }

    var body: some View {
        if compactForLandscape {
            VStack(alignment: .trailing, spacing: 7) {
                HStack(alignment: .center, spacing: 7) {
                    settingsOrb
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
                    .frame(height: 40 * btnScale)
                    .shAppleMapsSheetGlass(theme, cornerRadius: 100)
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
                    .font(.system(size: 7.5, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 14, height: 14)
                    .background(Color.red, in: Circle())
                    .offset(x: -2, y: 2)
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
