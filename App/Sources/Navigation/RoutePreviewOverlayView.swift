import SwiftUI
import SwiftData
import CoreLocation
import ShioriMapCoreSwift

/// Req #32 & #113 (v1.0.62): Apple Maps iOS 26 Minimalist Liquid Glass Route Preview overlay
/// displayed directly on the live map. Tapping the itinerary card opens the live-map draggable stop editor in place!
public struct RoutePreviewOverlayView: View {
    @Bindable public var nav: NavSessionController
    public let theme: ThemeManager
    public var onExitPreview: () -> Void
    public var onStartNavigation: () -> Void
    public var onStartSimulation: () -> Void
    public var onOpenWaypoints: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query(
        sort: [SortDescriptor(\SHFavoriteFolderModel.createdAt, order: .forward)],
        animation: .default
    )
    private var folderModels: [SHFavoriteFolderModel]
    @Query(
        sort: [SortDescriptor(\SHFavoritePlaceModel.createdAt, order: .reverse)],
        animation: .default
    )
    private var favoriteModels: [SHFavoritePlaceModel]

    @State private var showStepsDrawer: Bool = false
    @State private var showOptionsRow: Bool = false
    @State private var showSaveFavoriteSheet: Bool = false
    @State private var favoriteDraftName: String = ""
    @State private var favoriteDraftFolder: String = "預設收藏"

    public init(
        nav: NavSessionController,
        theme: ThemeManager,
        onExitPreview: @escaping () -> Void,
        onStartNavigation: @escaping () -> Void,
        onStartSimulation: @escaping () -> Void,
        onOpenWaypoints: @escaping () -> Void = {}
    ) {
        self.nav = nav
        self.theme = theme
        self.onExitPreview = onExitPreview
        self.onStartNavigation = onStartNavigation
        self.onStartSimulation = onStartSimulation
        self.onOpenWaypoints = onOpenWaypoints
    }

    private var selectedRoute: SHCalculatedRoute? {
        nav.previewRoutes.first(where: { $0.id == nav.selectedPreviewRouteID }) ?? nav.activeRoute
    }

    private var originLabel: String {
        if nav.isDeveloperDebugMode && !nav.developerVirtualOriginLabel.isEmpty {
            return theme.tr(
                "虛擬起點：\(nav.developerVirtualOriginLabel)",
                "Virtual Origin: \(nav.developerVirtualOriginLabel)",
                "仮想出発地：\(nav.developerVirtualOriginLabel)"
            )
        }
        return nav.currentRoadName.isEmpty
            ? theme.tr("你的位置", "My Location", "現在地")
            : theme.tr(
                "你的位置（\(nav.currentRoadName)）",
                "My Location (\(nav.currentRoadName))",
                "現在地（\(nav.currentRoadName)）"
            )
    }

    private var actionableSteps: [SHRouteStep] {
        guard let r = selectedRoute else { return [] }
        return r.steps.filter { $0.maneuver != .depart && ($0.maneuver == .arrive || $0.voiceKey != "go_straight") }
    }

    private var allFolderNames: [String] {
        var names = ["預設收藏"]
        for f in folderModels where !names.contains(f.name) {
            names.append(f.name)
        }
        return names
    }

    private var existingFavoriteAtDestination: SHFavoritePlaceModel? {
        guard let dest = nav.destinationCoordinate else { return nil }
        return favoriteModels.first { fav in
            Swift.abs(fav.latitude - dest.latitude) < 0.00025 &&
            Swift.abs(fav.longitude - dest.longitude) < 0.00025
        }
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = SHLayout.isLandscape(
                viewport: geo.size,
                verticalSizeClass: verticalSizeClass,
                horizontalSizeClass: horizontalSizeClass
            )
            let hMargin = SHLayout.hudHorizontalMargin(isLandscape: isLandscape, viewportWidth: geo.size.width)
            let topMargin = SHLayout.hudTopMargin(isLandscape: isLandscape)
            let bottomMargin = SHLayout.hudBottomMargin(isLandscape: isLandscape, bottomSafeInset: geo.safeAreaInsets.bottom)
            let portraitMaxW: CGFloat = SHLayout.isRegularCanvas(viewport: geo.size, horizontalSizeClass: horizontalSizeClass)
                ? SHLayout.portraitMaxFloatingWidth
                : .infinity

            if isLandscape {
                landscapePreviewLayout(viewportSize: geo.size, horizontalMargin: hMargin)
            } else {
                VStack(spacing: 0) {
                    topRouteHeader
                        .frame(maxWidth: portraitMaxW)
                        .padding(.horizontal, hMargin)
                        .padding(.top, topMargin)

                    Spacer(minLength: 16)

                    bottomPreviewSheet
                        .frame(maxWidth: portraitMaxW)
                        .padding(.horizontal, hMargin)
                        .padding(.bottom, bottomMargin)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .dynamicTypeSize(theme.effectiveDynamicTypeSize)
        .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: showStepsDrawer)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: showOptionsRow)
        .onChange(of: nav.preferences) { _, _ in
            guard nav.driveMode == .routePreview else { return }
            Task { await nav.recalculatePreviewRoutes() }
        }
        .sheet(isPresented: $showSaveFavoriteSheet) {
            previewSaveFavoriteSheet
                .presentationDetents([.height(380)])
        }
    }

    // MARK: - Landscape Split-Sidebar Route Preview (Left Card + Right Full-Height Open Map)

    private func landscapePreviewLayout(viewportSize: CGSize, horizontalMargin: CGFloat) -> some View {
        let usableW = max(320, viewportSize.width - horizontalMargin * 2)
        let sidebarWidth = SHLayout.landscapePreviewSidebarWidth(usableWidth: usableW)
        let outerRadius = SHLayout.primaryCardRadius(compact: true)
        let innerPad: CGFloat = 12
        let nestedRadius = SHLayout.concentricRadius(outer: outerRadius, padding: innerPad, minRadius: 10)
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                // 1. Compact Header + Vehicle Selector
                topRouteHeaderContent(compact: true)

                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 0.5)

                // 2. Scrollable Middle: Weather + Stacked Route Cards OR Turn-by-Turn Steps
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let weather = nav.destinationEtaWeather {
                            let isRainy = weather.precipitationProbabilityPercent >= 50
                            HStack(spacing: 6) {
                                Image(systemName: weather.sfSymbolName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isRainy ? Color.orange : Color.cyan)
                                Text(theme.tr(
                                    "抵達天氣 \(Int(weather.temperatureCelsius.rounded()))°C • 降雨 \(weather.precipitationProbabilityPercent)%",
                                    "ETA \(Int(weather.temperatureCelsius.rounded()))°C • Rain \(weather.precipitationProbabilityPercent)%",
                                    "到着時 \(Int(weather.temperatureCelsius.rounded()))°C • 降水 \(weather.precipitationProbabilityPercent)%"
                                ))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }

                        if showStepsDrawer, !actionableSteps.isEmpty {
                            LazyVStack(spacing: 5) {
                                ForEach(Array(actionableSteps.enumerated()), id: \.offset) { _, step in
                                    Button {
                                        nav.focusPreviewStep(step.coordinate)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: step.maneuver.sfSymbolName)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .frame(width: 24, height: 24)
                                                .background(Color.primary.opacity(0.09), in: Circle())

                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(step.roadName.isEmpty ? maneuverLabel(for: step) : step.roadName)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                HStack(spacing: 5) {
                                                    Text(maneuverLabel(for: step))
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                    if step.hasTrafficLight {
                                                        Text(theme.tr("• 紅綠燈", "• Signal"))
                                                            .font(.caption2.weight(.semibold))
                                                            .foregroundStyle(.orange)
                                                    }
                                                }
                                            }
                                            Spacer(minLength: 4)
                                            Text(formatMeters(step.distanceMeters))
                                                .font(.caption2.weight(.semibold).monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: nestedRadius, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        } else if nav.isRecalculatingPreview {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(theme.tr(
                                    "正在規劃 \(nav.preferences.vehicle.displayName) 路線...",
                                    "Calculating \(nav.preferences.vehicle.localizedName(.english)) route...",
                                    "\(nav.preferences.vehicle.localizedName(.japanese))ルートを計算中..."
                                ))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                        } else if !nav.previewRoutes.isEmpty {
                            VStack(spacing: 7) {
                                ForEach(nav.previewRoutes) { route in
                                    routeStrategyCard(route: route, isSelected: route.id == selectedRoute?.id, fullWidth: true)
                                }
                            }
                        } else {
                            Text(theme.tr(
                                "找不到符合目前車種條件的路線，請切換車種或路線選項。",
                                "No route found for this vehicle mode. Try switching vehicle or options."
                            ))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: .infinity)

                // 3. Pinned Bottom CTA Row (44pt Apple HIG touch targets)
                HStack(spacing: 8) {
                    Button {
                        onStartNavigation()
                    } label: {
                        Label(theme.tr("開始導航", "Go", "出発"), systemImage: "location.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                            .background(selectedRoute != nil ? theme.routeGlowColor : Color.gray.opacity(0.35), in: Capsule())
                            .foregroundStyle(selectedRoute != nil ? theme.routeGlowForegroundColor : Color.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedRoute == nil || nav.isRecalculatingPreview)

                    if nav.isDeveloperDebugMode {
                        Button {
                            onStartSimulation()
                        } label: {
                            Label(theme.tr("模擬", "Sim"), systemImage: "play.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .frame(minHeight: SHLayout.minTouchTarget)
                                .background(Color.primary.opacity(0.10), in: Capsule())
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                        .disabled(selectedRoute == nil || nav.isRecalculatingPreview)
                    }

                    Button {
                        showStepsDrawer.toggle()
                    } label: {
                        Label(
                            showStepsDrawer ? theme.tr("路線", "Routes") : theme.tr("步驟", "Steps"),
                            systemImage: showStepsDrawer ? "map" : "list.bullet"
                        )
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .background(
                            showStepsDrawer ? Color.blue : Color.primary.opacity(0.10),
                            in: Capsule()
                        )
                        .foregroundStyle(showStepsDrawer ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(actionableSteps.isEmpty)
                }
            }
            .padding(.horizontal, innerPad)
            .padding(.vertical, 10)
            .frame(width: sidebarWidth)
            .frame(maxHeight: .infinity)
            .shAppleMapsSheetGlass(theme, cornerRadius: outerRadius)
            .padding(.leading, horizontalMargin)
            .padding(.vertical, 8)

            Spacer(minLength: 0)
        }
    }

    // MARK: - Top Apple Maps Directions Header (1-Tap Opens Live Draggable Stop Editor!)

    private var topRouteHeader: some View {
        topRouteHeaderContent(compact: false)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .shAppleMapsSheetGlass(theme, cornerRadius: SHLayout.primaryCardRadius(compact: false))
    }

    private func topRouteHeaderContent(compact: Bool) -> some View {
        let outerRadius = SHLayout.primaryCardRadius(compact: compact)
        let innerBoxRadius = SHLayout.concentricRadius(outer: outerRadius, padding: compact ? 12 : 14, minRadius: 10)
        return VStack(spacing: compact ? 7 : 10) {
            HStack(spacing: compact ? 4 : 6) {
                Button {
                    onExitPreview()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: compact ? 14 : 15, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: compact ? 32 : 36, height: compact ? 32 : 36)
                        .background(Color.primary.opacity(0.09), in: Circle())
                        .shMinimumTouchTarget(minWidth: 42, minHeight: SHLayout.minTouchTarget)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("退出路線預覽", "Exit Route Preview"))

                // Tapping anywhere on the Origin -> Stops -> Destination chain opens the live draggable stop editor!
                Button(action: onOpenWaypoints) {
                    HStack(spacing: 8) {
                        VStack(spacing: 2) {
                            Circle()
                                .fill(Color.blue)
                                .frame(width: 7, height: 7)
                            Rectangle()
                                .fill(Color.secondary.opacity(0.35))
                                .frame(width: 1.5, height: nav.waypoints.isEmpty ? (compact ? 9 : 12) : (compact ? 18 : 24))
                            Image(systemName: "mappin.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }

                        VStack(alignment: .leading, spacing: compact ? 1 : 3) {
                            Text(originLabel)
                                .font(compact ? .caption2.weight(.medium) : .caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            if !nav.waypoints.isEmpty {
                                Text(theme.tr(
                                    "途經 \(nav.waypoints.count) 處停靠點",
                                    "Via \(nav.waypoints.count) stop(s)",
                                    "経由地 \(nav.waypoints.count)件"
                                ))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.blue)
                                .lineLimit(1)
                            }

                            Text(nav.destinationName.isEmpty ? theme.tr("目的地", "Destination") : nav.destinationName)
                                .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: compact ? 14 : 16))
                            .foregroundStyle(Color.blue.opacity(0.85))
                    }
                    .padding(.horizontal, compact ? 8 : 10)
                    .padding(.vertical, compact ? 6 : 8)
                    .frame(minHeight: SHLayout.minTouchTarget)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: innerBoxRadius, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("編輯停靠點與順序", "Edit Stops & Order", "経由地を編集"))

                // Crisp monochrome utility orbs with 42-44pt HIG touch targets
                HStack(spacing: 2) {
                    Button {
                        if let existing = existingFavoriteAtDestination {
                            favoriteDraftName = existing.title
                            favoriteDraftFolder = existing.categoryTag.isEmpty || existing.categoryTag == "收藏" ? "預設收藏" : existing.categoryTag
                        } else {
                            let rawTitle = nav.destinationName
                            favoriteDraftName = rawTitle.hasPrefix("自選座標") ? "" : rawTitle
                            favoriteDraftFolder = "預設收藏"
                        }
                        showSaveFavoriteSheet = true
                    } label: {
                        let isSaved = (existingFavoriteAtDestination != nil)
                        Image(systemName: isSaved ? "star.fill" : "star")
                            .font(.system(size: compact ? 14 : 15, weight: .semibold))
                            .foregroundStyle(isSaved ? Color.yellow : Color.primary)
                            .frame(width: compact ? 32 : 36, height: compact ? 32 : 36)
                            .background(Color.primary.opacity(0.09), in: Circle())
                            .shMinimumTouchTarget(minWidth: 42, minHeight: SHLayout.minTouchTarget)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(existingFavoriteAtDestination != nil
                        ? theme.tr("編輯收藏名稱", "Edit Saved Name")
                        : theme.tr("收藏並命名此地點", "Save & Name Place"))

                    Button {
                        nav.fitEntirePreviewRoute()
                    } label: {
                        Image(systemName: "viewfinder")
                            .font(.system(size: compact ? 14 : 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: compact ? 32 : 36, height: compact ? 32 : 36)
                            .background(Color.primary.opacity(0.09), in: Circle())
                            .shMinimumTouchTarget(minWidth: 42, minHeight: SHLayout.minTouchTarget)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("全覽完整路線", "Fit Entire Route"))
                }
            }

            // Sleek Apple Maps Segmented Vehicle Switcher + Compact Options Trigger
            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    ForEach(SHVehicleMode.allCases) { mode in
                        let isSelected = (nav.preferences.vehicle == mode)
                        Button {
                            nav.setVehicleMode(mode)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode.sfSymbolName)
                                    .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                                Text(mode.localizedName(theme.appLanguage))
                                    .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                            .background(
                                isSelected ? Color.primary.opacity(0.14) : Color.clear,
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color.primary.opacity(0.06), in: Capsule())

                Button {
                    showOptionsRow.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .frame(width: compact ? 34 : 38, height: compact ? 34 : 38)
                        .background(
                            showOptionsRow ? Color.blue.opacity(0.18) : Color.primary.opacity(0.08),
                            in: Circle()
                        )
                        .foregroundStyle(showOptionsRow ? Color.blue : Color.primary)
                        .shMinimumTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("路線偏好選項", "Route Preferences"))
            }

            if showOptionsRow {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        optionChip(theme.tr("離線路況", "Offline Traffic"), isOn: $nav.preferences.useOfflineTraffic)
                        optionChip(theme.tr("少紅綠燈", "Fewer Lights"), isOn: $nav.preferences.fewerTrafficLights)
                        optionChip(theme.tr("避開小巷", "Avoid Alleys"), isOn: $nav.preferences.avoidNarrowAlleys)
                        if nav.preferences.vehicle == .car {
                            optionChip(theme.tr("避開收費國道", "Avoid Tolls"), isOn: $nav.preferences.avoidTolls)
                        }
                        if nav.preferences.vehicle == .bigBike {
                            optionChip(theme.tr("重機國道解鎖", "Freeway Unlock"), isOn: $nav.preferences.unlockBigBikeFreeway)
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func optionChip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(
                    isOn.wrappedValue ? Color.blue.opacity(0.18) : Color.primary.opacity(0.07),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(isOn.wrappedValue ? Color.blue.opacity(0.65) : Color.clear, lineWidth: 1.0)
                )
                .foregroundStyle(isOn.wrappedValue ? Color.blue : Color.primary)
                .frame(minHeight: SHLayout.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Apple Maps Route Selector + Steps Drawer + Action Row

    private var bottomPreviewSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Centered grabber pill
            HStack {
                Spacer()
                Capsule()
                    .fill(Color.primary.opacity(0.20))
                    .frame(width: 36, height: 4)
                Spacer()
            }
            .padding(.top, -2)

            // Compact Weather Pill (no duplicate ETA clock — arrival time lives cleanly inside each route card!)
            if let weather = nav.destinationEtaWeather {
                let isRainy = weather.precipitationProbabilityPercent >= 50
                HStack(spacing: 6) {
                    Image(systemName: weather.sfSymbolName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isRainy ? Color.orange : Color.cyan)
                    Text(theme.tr(
                        "目的地抵達天氣 \(Int(weather.temperatureCelsius.rounded()))°C • 降雨 \(weather.precipitationProbabilityPercent)%",
                        "Destination \(Int(weather.temperatureCelsius.rounded()))°C • Rain \(weather.precipitationProbabilityPercent)%",
                        "目的地到着時 \(Int(weather.temperatureCelsius.rounded()))°C • 降水 \(weather.precipitationProbabilityPercent)%"
                    ))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }

            if nav.isRecalculatingPreview {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(theme.tr(
                        "正在規劃 \(nav.preferences.vehicle.displayName) 路線...",
                        "Calculating \(nav.preferences.vehicle.localizedName(.english)) route...",
                        "\(nav.preferences.vehicle.localizedName(.japanese))ルートを計算中..."
                    ))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else if !nav.previewRoutes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(nav.previewRoutes) { route in
                            routeStrategyCard(route: route, isSelected: route.id == selectedRoute?.id)
                        }
                    }
                }
            } else {
                Text(theme.tr(
                    "找不到符合目前車種條件的路線，請切換車種或路線選項。",
                    "No route found for this vehicle mode. Try switching vehicle or options."
                ))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.vertical, 8)
            }

            // Expandable Turn-by-Turn Steps Preview (tapping any step zooms map right there!)
            if showStepsDrawer, !actionableSteps.isEmpty {
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 0.5)
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(actionableSteps.enumerated()), id: \.offset) { _, step in
                            Button {
                                nav.focusPreviewStep(step.coordinate)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: step.maneuver.sfSymbolName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .frame(width: 28, height: 28)
                                        .background(Color.primary.opacity(0.09), in: Circle())

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(step.roadName.isEmpty ? maneuverLabel(for: step) : step.roadName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            Text(maneuverLabel(for: step))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            if step.hasTrafficLight {
                                                Text(theme.tr("• 紅綠燈", "• Signal"))
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                    }

                                    Spacer()

                                    Text(formatMeters(step.distanceMeters))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 200)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Bottom Apple Maps CTA Row (44pt+ HIG touch targets)
            HStack(spacing: 10) {
                Button {
                    onStartNavigation()
                } label: {
                    Label(theme.tr("開始導航", "Go", "出発"), systemImage: "location.fill")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(selectedRoute != nil ? theme.routeGlowColor : Color.gray.opacity(0.35), in: Capsule())
                        .foregroundStyle(selectedRoute != nil ? theme.routeGlowForegroundColor : Color.white)
                }
                .buttonStyle(.plain)
                .disabled(selectedRoute == nil || nav.isRecalculatingPreview)

                if nav.isDeveloperDebugMode {
                    Button {
                        onStartSimulation()
                    } label: {
                        Label(theme.tr("模擬", "Sim"), systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 15)
                            .frame(minHeight: 48)
                            .background(Color.primary.opacity(0.10), in: Capsule())
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedRoute == nil || nav.isRecalculatingPreview)
                }

                Button {
                    showStepsDrawer.toggle()
                } label: {
                    Label(
                        showStepsDrawer ? theme.tr("收合", "Hide") : theme.tr("步驟", "Steps"),
                        systemImage: showStepsDrawer ? "chevron.down" : "list.bullet"
                    )
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 15)
                    .frame(minHeight: 48)
                    .background(
                        showStepsDrawer ? Color.blue : Color.primary.opacity(0.10),
                        in: Capsule()
                    )
                    .foregroundStyle(showStepsDrawer ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .disabled(actionableSteps.isEmpty)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .shAppleMapsSheetGlass(theme, cornerRadius: SHLayout.primaryCardRadius(compact: false))
    }

    private var previewSaveFavoriteSheet: some View {
        let destCoord = nav.destinationCoordinate
        let origAddr: String = {
            if !nav.previewDestinationAddress.isEmpty { return nav.previewDestinationAddress }
            if !nav.destinationName.isEmpty { return nav.destinationName }
            if let c = destCoord { return String(format: "%.5f, %.5f", c.latitude, c.longitude) }
            return ""
        }()
        let quickNames: [String] = {
            switch theme.appLanguage {
            case .english: return ["Home", "Work", "Shop", "Meetup", "Frequent"]
            case .japanese: return ["自宅", "職場", "バイク店", "集合場所", "よく行く場所"]
            case .traditionalChinese: return ["住家", "公司", "車行", "車聚點", "常去地點"]
            }
        }()
        let existing = existingFavoriteAtDestination

        return NavigationStack {
            Form {
                Section(theme.tr("自訂收藏名稱（原始地址保留不變）", "Custom Name (original address preserved)")) {
                    HStack(spacing: 8) {
                        TextField(theme.tr("輸入自訂名稱（如：家、公司、車行）", "Enter name (e.g. Home, Work)"), text: $favoriteDraftName)
                            .writingToolsBehavior(.disabled)
                        if !favoriteDraftName.isEmpty {
                            Button {
                                favoriteDraftName = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(quickNames, id: \.self) { preset in
                                Button(preset) {
                                    favoriteDraftName = preset
                                }
                                .buttonStyle(.bordered)
                                .tint(favoriteDraftName == preset ? Color.blue : Color.secondary)
                                .font(.caption2.bold())
                            }
                        }
                    }

                    LabeledContent(theme.tr("原始位置", "Original Address"), value: origAddr)
                        .font(.caption)
                }

                Section(theme.tr("收藏資料夾", "Folder")) {
                    Picker(theme.tr("歸類資料夾", "Save to Folder"), selection: $favoriteDraftFolder) {
                        ForEach(allFolderNames, id: \.self) { folder in
                            Text(folder == "預設收藏" ? theme.tr("預設收藏", "Default") : folder).tag(folder)
                        }
                    }
                }
            }
            .navigationTitle(existing != nil
                ? theme.tr("編輯收藏名稱", "Edit Saved Name")
                : theme.tr("收藏並命名地點", "Save & Name Place"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("取消", "Cancel")) { showSaveFavoriteSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("儲存", "Save")) {
                        let trimmed = favoriteDraftName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalTitle = trimmed.isEmpty ? (origAddr.isEmpty ? "收藏地點" : origAddr) : trimmed
                        if let existingFav = existing {
                            existingFav.title = finalTitle
                            existingFav.categoryTag = favoriteDraftFolder
                            try? modelContext.save()
                        } else if let c = destCoord {
                            let newFav = SHFavoritePlaceModel(
                                title: finalTitle,
                                subtitle: origAddr.isEmpty ? String(format: "%.5f, %.5f", c.latitude, c.longitude) : origAddr,
                                categoryTag: favoriteDraftFolder,
                                latitude: c.latitude,
                                longitude: c.longitude
                            )
                            modelContext.insert(newFav)
                            try? modelContext.save()
                        }
                        showSaveFavoriteSheet = false
                    }
                }
            }
        }
    }

    private func routeStrategyCard(route: SHCalculatedRoute, isSelected: Bool, fullWidth: Bool = false) -> some View {
        Button {
            nav.selectPreviewRoute(route.id)
        } label: {
            VStack(alignment: .leading, spacing: fullWidth ? 4 : 5) {
                HStack(spacing: 6) {
                    Text(SHAppLocalizer.routeStrategyLabel(route.strategyLabel, lang: theme.appLanguage))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.blue : Color.secondary)

                    Spacer(minLength: 4)

                    let etaClock = formattedArrivalTime(secondsFromNow: route.expectedTravelTimeSeconds)
                    Text(theme.tr("\(etaClock) 抵達", "\(etaClock) ETA", "\(etaClock) 着"))
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    let mins = max(1, Int((route.expectedTravelTimeSeconds / 60.0).rounded()))
                    Text(theme.tr("\(mins) 分鐘", "\(mins) min", "\(mins) 分"))
                        .font((fullWidth ? Font.headline : Font.title3).weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text(formatMeters(route.totalDistanceMeters))
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 9) {
                    Label("\(route.trafficLightCount)", systemImage: "light.beacon.max")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    if route.usedOfflineTraffic {
                        let delayMins = Int((route.trafficDelaySeconds / 60.0).rounded())
                        if delayMins >= 1 {
                            Label(theme.tr("+\(delayMins)分", "+\(delayMins)m", "+\(delayMins)分"), systemImage: "car.2.fill")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(delayMins >= 5 ? Color.red : Color.orange)
                        } else {
                            Label(theme.tr("順暢", "Clear"), systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.mint)
                        }
                    }
                    if route.vehicle == .scooter && route.twoStageLeftTurnCount > 0 {
                        Label(theme.tr("待轉 \(route.twoStageLeftTurnCount)", "2-Stg \(route.twoStageLeftTurnCount)", "二段階 \(route.twoStageLeftTurnCount)"), systemImage: "2.square")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.orange)
                    }
                }
            }
            .padding(.horizontal, fullWidth ? 11 : 13)
            .padding(.vertical, fullWidth ? 8 : 10)
            .frame(minWidth: fullWidth ? nil : 176, maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
            .background(
                isSelected ? Color.blue.opacity(0.13) : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: fullWidth ? 15 : 18, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: fullWidth ? 15 : 18, style: .continuous)
                    .strokeBorder(isSelected ? Color.blue.opacity(0.80) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.6 : 0.6)
            )
        }
        .buttonStyle(.plain)
    }

    private func maneuverLabel(for step: SHRouteStep) -> String {
        let lang: SHVoiceLanguage = theme.appLanguage.matchingVoiceLanguage
        let catalog = SHVoiceSlotCatalog.defaultText(for: step.voiceKey, language: lang)
        if !catalog.isEmpty {
            if theme.appLanguage == .english, let first = catalog.first {
                return first.uppercased() + catalog.dropFirst()
            }
            return catalog
        }
        switch step.maneuver {
        case .depart: return theme.tr("出發", "Depart")
        case .straight: return theme.tr("繼續行駛", "Continue straight")
        case .slightRight: return theme.tr("靠右行駛", "Keep right")
        case .turnRight: return theme.tr("右轉", "Turn right")
        case .sharpRight: return theme.tr("轉右後方", "Sharp right")
        case .slightLeft: return theme.tr("靠左行駛", "Keep left")
        case .turnLeft: return theme.tr("左轉", "Turn left")
        case .sharpLeft: return theme.tr("轉左後方", "Sharp left")
        case .uTurn: return theme.tr("迴轉", "Make a U-turn")
        case .twoStageLeftTurn: return theme.tr("兩段式左轉", "Two-stage left turn")
        case .enterRamp: return theme.tr("靠右上匝道", "Keep right onto ramp")
        case .enterRampLeft: return theme.tr("靠左上匝道", "Keep left onto ramp")
        case .enterRoundabout: return theme.tr("進入圓環", "Enter roundabout")
        case .enterTunnel: return theme.tr("進入隧道", "Enter tunnel")
        case .arrive: return theme.tr("抵達目的地", "Arrive at destination")
        }
    }

    private func formattedArrivalTime(secondsFromNow: Double) -> String {
        let etaDate = Date().addingTimeInterval(max(60, secondsFromNow))
        return etaDate.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits))
    }

    private func formatMeters(_ meters: Double) -> String {
        if meters >= 1000.0 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        return "\(max(10, Int((meters / 10.0).rounded() * 10))) m"
    }
}
