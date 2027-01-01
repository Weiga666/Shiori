import SwiftUI
import SwiftData
import UIKit
import CoreLocation
import ShioriMapCoreSwift

/// Req #32, #80 & #113: Apple Maps iOS 26 Minimalist Liquid Glass Route Preview overlay
/// with 3-detent draggable sheet (`.compact`, `.medium`, `.expanded`), immediate scrollable
/// turn-by-turn steps preview, floating step-through rehearsal bar, and two-way map marker linkage.
public struct RoutePreviewOverlayView: View {
    private enum PreviewSheetDetent: Equatable {
        case compact
        case medium
        case expanded
    }

    @Bindable public var nav: NavSessionController
    public let theme: ThemeManager
    public var onExitPreview: () -> Void
    public var onStartNavigation: () -> Void
    public var onStartSimulation: () -> Void
    public var onOpenWaypoints: () -> Void
    public var onOpenParking: (() -> Void)?
    public var canReturnToPreviousPage: Bool = false
    public var onBottomOcclusionHeightChanged: ((CGFloat) -> Void)?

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

    @State private var sheetDetent: PreviewSheetDetent = .compact
    @State private var dragTranslationY: CGFloat = 0
    @State private var isDraggingSheet: Bool = false
    @State private var isLandscapeFullSteps: Bool = false
    @State private var showOptionsRow: Bool = false
    @State private var showSaveFavoriteSheet: Bool = false
    @State private var favoriteDraftName: String = ""
    @State private var favoriteDraftFolder: String = "預設收藏"
    @State private var lastReportedOcclusionHeight: CGFloat = -1

    public init(
        nav: NavSessionController,
        theme: ThemeManager,
        onExitPreview: @escaping () -> Void,
        onStartNavigation: @escaping () -> Void,
        onStartSimulation: @escaping () -> Void,
        onOpenWaypoints: @escaping () -> Void = {},
        onOpenParking: (() -> Void)? = nil,
        canReturnToPreviousPage: Bool = false,
        onBottomOcclusionHeightChanged: ((CGFloat) -> Void)? = nil
    ) {
        self.nav = nav
        self.theme = theme
        self.onExitPreview = onExitPreview
        self.onStartNavigation = onStartNavigation
        self.onStartSimulation = onStartSimulation
        self.onOpenWaypoints = onOpenWaypoints
        self.onOpenParking = onOpenParking
        self.canReturnToPreviousPage = canReturnToPreviousPage
        self.onBottomOcclusionHeightChanged = onBottomOcclusionHeightChanged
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

    private var activePreferenceLabels: [String] {
        var labels: [String] = []
        if !nav.preferences.useOfflineTraffic {
            labels.append(theme.tr("關閉路況", "Traffic Off", "渋滞OFF"))
        }
        if nav.preferences.fewerTrafficLights {
            labels.append(theme.tr("少紅綠燈", "Fewer Lights", "信号少なめ"))
        }
        if nav.preferences.avoidNarrowAlleys {
            labels.append(theme.tr("避開小巷", "Avoid Alleys", "狭い道回避"))
        }
        if nav.preferences.vehicle == .car && nav.preferences.avoidTolls {
            labels.append(theme.tr("避開收費國道", "Avoid Tolls", "有料回避"))
        }
        if nav.preferences.vehicle == .bigBike && nav.preferences.unlockBigBikeFreeway {
            labels.append(theme.tr("重機國道解鎖", "Freeway Unlock", "高速解禁"))
        }
        return labels
    }

    private var hasNonDefaultRoutePreferences: Bool {
        !activePreferenceLabels.isEmpty
    }

    private var waypointChainSummaryText: String {
        let count = nav.waypoints.count
        guard count > 0 else { return "" }
        let rawFirst = nav.waypoints[0].name.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstName = rawFirst.isEmpty ? theme.tr("停靠點", "Stop", "経由地") : rawFirst
        if count == 1 {
            return theme.tr(
                "途經：\(firstName) • 編輯停靠點",
                "Via: \(firstName) • Edit stops",
                "経由：\(firstName) • 編集"
            )
        }
        return theme.tr(
            "途經：\(firstName) 等 \(count) 處 • 編輯停靠點",
            "Via: \(firstName) +\(count - 1) more • Edit",
            "経由：\(firstName) 他\(count - 1)件 • 編集"
        )
    }

    private static let collapsedPreviewStepLimit: Int = 2

    private var actionableSteps: [SHRouteStep] {
        NavSessionController.actionableSteps(for: selectedRoute)
    }

    private var focusedStepIndex: Int? {
        guard let focusedID = nav.focusedStepID else { return nil }
        return actionableSteps.firstIndex(where: { $0.id == focusedID })
    }

    private func compactPreviewStepsHeight(isUltraShort: Bool) -> CGFloat {
        let visibleCount = min(Self.collapsedPreviewStepLimit, actionableSteps.count)
        guard visibleCount > 0 else { return 0 }
        let rowHeight: CGFloat = isUltraShort ? 44 : 48
        let rowSpacing: CGFloat = isUltraShort ? 4 : 5
        let rowsTotal = CGFloat(visibleCount) * rowHeight + CGFloat(max(0, visibleCount - 1)) * rowSpacing
        let expandRowH: CGFloat = actionableSteps.count > Self.collapsedPreviewStepLimit ? (SHLayout.minTouchTarget + 4) : 0
        return rowsTotal + expandRowH
    }

    private func stepsViewportHeight(
        for detent: PreviewSheetDetent,
        viewportHeight: CGFloat,
        isUltraShort: Bool = false
    ) -> CGFloat {
        if detent == .compact {
            return compactPreviewStepsHeight(isUltraShort: isUltraShort)
        }
        if isUltraShort {
            switch detent {
            case .compact:
                return compactPreviewStepsHeight(isUltraShort: true)
            case .medium:
                return min(136, max(96, viewportHeight * 0.23))
            case .expanded:
                return min(196, max(128, viewportHeight * 0.34))
            }
        }
        switch detent {
        case .compact:
            return compactPreviewStepsHeight(isUltraShort: false)
        case .medium:
            return min(240, max(180, viewportHeight * 0.40 - 208))
        case .expanded:
            return max(220, viewportHeight * 0.56 - 216)
        }
    }

    private func estimatedBottomOcclusionHeight(
        for detent: PreviewSheetDetent,
        viewportHeight: CGFloat,
        bottomMargin: CGFloat,
        isUltraShort: Bool = false
    ) -> CGFloat {
        let hasSteps = !actionableSteps.isEmpty && !nav.isRecalculatingPreview
        let weatherH: CGFloat = (nav.destinationEtaWeather != nil && detent != .expanded) ? (isUltraShort ? 28 : 34) : 0
        let fixedChrome: CGFloat = (isUltraShort ? 40 : 44) + weatherH + (isUltraShort ? 74 : 86) + (isUltraShort ? 52 : 62) + (isUltraShort ? 20 : 28) + bottomMargin
        if !hasSteps {
            return min(viewportHeight * 0.45, fixedChrome)
        }
        let stepsBlockH = stepsViewportHeight(for: detent, viewportHeight: viewportHeight, isUltraShort: isUltraShort) + (isUltraShort ? 12 : 16)
        return min(viewportHeight * (isUltraShort ? 0.62 : 0.68), fixedChrome + stepsBlockH)
    }

    private func reportSettledOcclusionHeight(_ height: CGFloat) {
        guard !isDraggingSheet && dragTranslationY == 0 else { return }
        if Swift.abs(height - lastReportedOcclusionHeight) > 3.0 {
            lastReportedOcclusionHeight = height
            onBottomOcclusionHeightChanged?(height)
        }
    }

    private func handleSelectStep(
        _ step: SHRouteStep,
        isLandscape: Bool,
        viewportHeight: CGFloat,
        bottomMargin: CGFloat,
        isUltraShort: Bool = false
    ) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !isLandscape && sheetDetent == .expanded {
            let compactEst = estimatedBottomOcclusionHeight(
                for: .compact,
                viewportHeight: viewportHeight,
                bottomMargin: bottomMargin,
                isUltraShort: isUltraShort
            )
            dragTranslationY = 0
            lastReportedOcclusionHeight = compactEst
            onBottomOcclusionHeightChanged?(compactEst)
            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                sheetDetent = .compact
            }
        }
        nav.focusRouteStep(step)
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
            let isUltraShort = !isLandscape && SHLayout.isUltraShortPortrait(viewport: geo.size)
            let hMargin = SHLayout.hudHorizontalMargin(isLandscape: isLandscape, viewportWidth: geo.size.width)
            let topMargin = SHLayout.hudTopMargin(isLandscape: isLandscape, isUltraShortPortrait: isUltraShort)
            let bottomMargin = SHLayout.hudBottomMargin(
                isLandscape: isLandscape,
                bottomSafeInset: geo.safeAreaInsets.bottom,
                isUltraShortPortrait: isUltraShort
            )
            let portraitMaxW: CGFloat = SHLayout.isRegularCanvas(viewport: geo.size, horizontalSizeClass: horizontalSizeClass)
                ? SHLayout.portraitMaxFloatingWidth
                : .infinity

            if isLandscape {
                landscapePreviewLayout(viewportSize: geo.size, horizontalMargin: hMargin)
                    .onAppear {
                        reportSettledOcclusionHeight(0)
                    }
            } else {
                let showFloatingRehearsalBar = (focusedStepIndex != nil) &&
                    sheetDetent != .expanded &&
                    geo.size.height >= 640
                VStack(spacing: 0) {
                    topRouteHeader(compact: isUltraShort)
                        .frame(maxWidth: portraitMaxW)
                        .padding(.horizontal, hMargin)
                        .padding(.top, topMargin)

                    if showFloatingRehearsalBar, let idx = focusedStepIndex {
                        stepRehearsalFloatingBar(currentIndex: idx, totalCount: actionableSteps.count, isLandscape: false, viewportHeight: geo.size.height, bottomMargin: bottomMargin)
                            .frame(maxWidth: portraitMaxW)
                            .padding(.horizontal, hMargin)
                            .padding(.top, 8)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    Spacer(minLength: 10)

                    bottomPreviewSheet(viewportHeight: geo.size.height, bottomMargin: bottomMargin, isUltraShort: isUltraShort)
                        .frame(maxWidth: portraitMaxW)
                        .padding(.horizontal, hMargin)
                        .padding(.bottom, bottomMargin)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .onAppear {
                    let est = estimatedBottomOcclusionHeight(
                        for: sheetDetent,
                        viewportHeight: geo.size.height,
                        bottomMargin: bottomMargin,
                        isUltraShort: isUltraShort
                    )
                    reportSettledOcclusionHeight(est)
                }
                .onChange(of: sheetDetent) { _, newDetent in
                    let est = estimatedBottomOcclusionHeight(
                        for: newDetent,
                        viewportHeight: geo.size.height,
                        bottomMargin: bottomMargin,
                        isUltraShort: isUltraShort
                    )
                    reportSettledOcclusionHeight(est)
                }
                .onChange(of: nav.focusedStepID) { _, newID in
                    if let newID, sheetDetent == .expanded {
                        let compactEst = estimatedBottomOcclusionHeight(
                            for: .compact,
                            viewportHeight: geo.size.height,
                            bottomMargin: bottomMargin,
                            isUltraShort: isUltraShort
                        )
                        dragTranslationY = 0
                        lastReportedOcclusionHeight = compactEst
                        onBottomOcclusionHeightChanged?(compactEst)
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            sheetDetent = .compact
                        }
                        Task { @MainActor in
                            await Task.yield()
                            if nav.focusedStepID == newID {
                                nav.focusRouteStep(id: newID)
                            }
                        }
                    }
                }
            }
        }
        .shAdaptiveDynamicType(theme, maxHudSize: .accessibility2)
        .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: sheetDetent)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: isLandscapeFullSteps)
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: showOptionsRow)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: nav.focusedStepID)
        .onChange(of: nav.preferences) { _, _ in
            guard nav.driveMode == .routePreview else { return }
            Task { await nav.recalculatePreviewRoutes() }
        }
        .onDisappear {
            onBottomOcclusionHeightChanged?(0)
        }
        .sheet(isPresented: $showSaveFavoriteSheet) {
            previewSaveFavoriteSheet
                .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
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

                // 2. Weather + Route Strategy Cards (collapsible when in full-height steps mode) + Always-Scrollable Steps List
                if let weather = nav.destinationEtaWeather, !isLandscapeFullSteps {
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

                if nav.isRecalculatingPreview {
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 16)
                } else if nav.previewRoutes.isEmpty {
                    Text(theme.tr(
                        "找不到符合目前車種條件的路線，請切換車種或路線選項。",
                        "No route found for this vehicle mode. Try switching vehicle or options.",
                        "この車種条件に合うルートが見つかりません。車種やオプションを切り替えてください。"
                    ))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.vertical, 8)
                } else {
                    if !isLandscapeFullSteps {
                        ScrollView(.horizontal) {
                            HStack(spacing: 7) {
                                ForEach(nav.previewRoutes) { route in
                                    routeStrategyCard(route: route, isSelected: route.id == selectedRoute?.id, fullWidth: false)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }

                    if !actionableSteps.isEmpty {
                        let hasMoreSteps = actionableSteps.count > Self.collapsedPreviewStepLimit
                        let visibleLandscapeSteps = isLandscapeFullSteps
                            ? actionableSteps
                            : Array(actionableSteps.prefix(Self.collapsedPreviewStepLimit))

                        HStack(spacing: 6) {
                            Text(
                                (!isLandscapeFullSteps && hasMoreSteps)
                                    ? theme.tr(
                                        "前 \(Self.collapsedPreviewStepLimit) / \(actionableSteps.count) 個轉向 • 點擊檢視路口",
                                        "First \(Self.collapsedPreviewStepLimit) of \(actionableSteps.count) turns • Tap to inspect",
                                        "先頭\(Self.collapsedPreviewStepLimit)/\(actionableSteps.count)件 • タップで確認"
                                    )
                                    : theme.tr(
                                        "共 \(actionableSteps.count) 個轉向 • 點擊可檢視路口",
                                        "\(actionableSteps.count) turns • Tap to inspect",
                                        "全\(actionableSteps.count)案内 • タップで確認"
                                    )
                            )
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            Spacer(minLength: 0)
                        }

                        ScrollViewReader { proxy in
                            ScrollView(.vertical) {
                                LazyVStack(spacing: 5) {
                                    ForEach(Array(visibleLandscapeSteps.enumerated()), id: \.element.id) { idx, step in
                                        previewStepRow(
                                            step: step,
                                            stepNumber: idx + 1,
                                            isFocused: nav.focusedStepID == step.id,
                                            compact: true,
                                            cornerRadius: nestedRadius
                                        ) {
                                            handleSelectStep(step, isLandscape: true, viewportHeight: viewportSize.height, bottomMargin: 12)
                                        }
                                        .id(step.id)
                                    }

                                    if hasMoreSteps {
                                        stepsExpandToggleButton(
                                            isExpanded: isLandscapeFullSteps,
                                            totalCount: actionableSteps.count,
                                            cornerRadius: nestedRadius
                                        ) {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                                                isLandscapeFullSteps.toggle()
                                            }
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .scrollIndicators(isLandscapeFullSteps ? .visible : .hidden)
                            .frame(maxHeight: .infinity)
                            .onChange(of: nav.focusedStepID) { _, newID in
                                guard let newID else { return }
                                if !isLandscapeFullSteps,
                                   let focusedIdx = actionableSteps.firstIndex(where: { $0.id == newID }),
                                   focusedIdx >= Self.collapsedPreviewStepLimit {
                                    return
                                }
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    proxy.scrollTo(newID, anchor: .center)
                                }
                            }
                        }
                    } else {
                        Spacer(minLength: 0)
                    }
                }

                // 3. Pinned Bottom CTA Row (44pt Apple HIG touch targets)
                HStack(spacing: nav.isDeveloperDebugMode ? 6 : 8) {
                    Button {
                        onStartNavigation()
                    } label: {
                        Label(theme.tr("開始導航", "Go", "出発"), systemImage: "location.fill")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                            .background(selectedRoute != nil ? theme.routeGlowColor : Color.gray.opacity(0.35), in: Capsule())
                            .foregroundStyle(selectedRoute != nil ? theme.routeGlowForegroundColor : Color.white)
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(1)
                    .disabled(selectedRoute == nil || nav.isRecalculatingPreview)

                    if let onOpenParking, nav.destinationCoordinate != nil {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onOpenParking()
                        } label: {
                            Image(systemName: "parkingsign.circle.fill")
                                .font(.body.weight(.bold))
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .background(Color.blue.opacity(0.14), in: Circle())
                                .foregroundStyle(Color.blue)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("搜尋目的地附近停車場", "Search Parking Near Destination", "目的地周辺の駐車場を検索"))
                    }

                    if nav.isDeveloperDebugMode {
                        Button {
                            onStartSimulation()
                        } label: {
                            Label(theme.tr("模擬", "Sim", "模擬"), systemImage: "play.fill")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 9)
                                .frame(minHeight: SHLayout.minTouchTarget)
                                .background(Color.primary.opacity(0.10), in: Capsule())
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                        .disabled(selectedRoute == nil || nav.isRecalculatingPreview)
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        isLandscapeFullSteps.toggle()
                    } label: {
                        Label(
                            isLandscapeFullSteps ? theme.tr("並存", "Split", "両方") : theme.tr("步驟", "Steps", "手順"),
                            systemImage: isLandscapeFullSteps ? "rectangle.split.1x2" : "list.bullet"
                        )
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, nav.isDeveloperDebugMode ? 9 : 12)
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .background(
                            isLandscapeFullSteps ? Color.blue : Color.primary.opacity(0.10),
                            in: Capsule()
                        )
                        .foregroundStyle(isLandscapeFullSteps ? Color.white : Color.primary)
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

            // Right open map area: floating turn-by-turn rehearsal bar when a step is focused
            VStack {
                if let idx = focusedStepIndex {
                    stepRehearsalFloatingBar(currentIndex: idx, totalCount: actionableSteps.count, isLandscape: true, viewportHeight: viewportSize.height, bottomMargin: 12)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Top Apple Maps Directions Header (1-Tap Opens Live Draggable Stop Editor!)

    private func topRouteHeader(compact: Bool) -> some View {
        topRouteHeaderContent(compact: compact)
            .padding(.horizontal, compact ? 11 : 14)
            .padding(.vertical, compact ? 8 : 12)
            .shAppleMapsSheetGlass(theme, cornerRadius: SHLayout.primaryCardRadius(compact: compact))
    }

    private func topRouteHeaderContent(compact: Bool) -> some View {
        let outerRadius = SHLayout.primaryCardRadius(compact: compact)
        let innerBoxRadius = SHLayout.concentricRadius(outer: outerRadius, padding: compact ? 12 : 14, minRadius: 10)
        return VStack(spacing: compact ? 6 : 10) {
            HStack(spacing: compact ? 4 : 6) {
                Button {
                    onExitPreview()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: compact ? 14 : 15, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: compact ? 32 : 36, height: compact ? 32 : 36)
                        .background(Color.primary.opacity(0.09), in: Circle())
                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    canReturnToPreviousPage
                        ? theme.tr("返回上一頁", "Back to Previous Page", "前の画面に戻る")
                        : theme.tr("退出路線預覽", "Exit Route Preview", "ルートプレビューを閉じる")
                )

                // Tapping anywhere on the Origin -> Stops -> Destination chain opens the live draggable stop editor!
                Button(action: onOpenWaypoints) {
                    HStack(spacing: 8) {
                        VStack(spacing: 2) {
                            Circle()
                                .fill(Color.blue)
                                .frame(width: 7, height: 7)
                            if !nav.waypoints.isEmpty {
                                Rectangle()
                                    .fill(Color.secondary.opacity(0.35))
                                    .frame(width: 1.5, height: compact ? 6 : 8)
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                                Rectangle()
                                    .fill(Color.secondary.opacity(0.35))
                                    .frame(width: 1.5, height: compact ? 6 : 8)
                            } else {
                                Rectangle()
                                    .fill(Color.secondary.opacity(0.35))
                                    .frame(width: 1.5, height: compact ? 9 : 12)
                            }
                            Image(systemName: "mappin.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }

                        VStack(alignment: .leading, spacing: compact ? 2 : 3) {
                            Text(originLabel)
                                .font(compact ? .caption2.weight(.medium) : .caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            if !nav.waypoints.isEmpty {
                                HStack(spacing: 4) {
                                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                                        .font(.system(size: 9, weight: .bold))
                                    Text(waypointChainSummaryText)
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .foregroundStyle(Color.blue)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.12), in: Capsule())
                            }

                            Text(nav.destinationName.isEmpty ? theme.tr("目的地", "Destination", "目的地") : nav.destinationName)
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
                    .padding(.vertical, compact ? 5 : 8)
                    .frame(minHeight: SHLayout.minTouchTarget)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: innerBoxRadius, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("編輯停靠點與順序", "Edit Stops & Order", "経由地を編集"))

                // Crisp monochrome utility orbs with 44x44pt Apple HIG touch targets
                HStack(spacing: compact ? 0 : 2) {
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
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(existingFavoriteAtDestination != nil
                        ? theme.tr("編輯收藏名稱", "Edit Saved Name", "お気に入り名を編集")
                        : theme.tr("收藏並命名此地點", "Save & Name Place", "この地点をお気に入りに保存"))

                    Button {
                        nav.fitEntirePreviewRoute()
                    } label: {
                        Image(systemName: "viewfinder")
                            .font(.system(size: compact ? 14 : 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: compact ? 32 : 36, height: compact ? 32 : 36)
                            .background(Color.primary.opacity(0.09), in: Circle())
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("全覽完整路線", "Fit Entire Route", "ルート全体を表示"))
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
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showOptionsRow.toggle()
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption.weight(.semibold))
                            .frame(width: compact ? 34 : 38, height: compact ? 34 : 38)
                            .background(
                                (showOptionsRow || hasNonDefaultRoutePreferences) ? Color.blue.opacity(0.18) : Color.primary.opacity(0.08),
                                in: Circle()
                            )
                            .foregroundStyle((showOptionsRow || hasNonDefaultRoutePreferences) ? Color.blue : Color.primary)

                        if hasNonDefaultRoutePreferences {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 1.2))
                                .offset(x: -1, y: 1)
                        }
                    }
                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("路線偏好選項", "Route Preferences", "ルート設定オプション"))
                .accessibilityValue(hasNonDefaultRoutePreferences ? activePreferenceLabels.joined(separator: ", ") : "")
            }

            if showOptionsRow {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        optionChip(theme.tr("離線路況", "Offline Traffic", "オフライン渋滞"), isOn: $nav.preferences.useOfflineTraffic)
                        optionChip(theme.tr("少紅綠燈", "Fewer Lights", "信号少なめ"), isOn: $nav.preferences.fewerTrafficLights)
                        optionChip(theme.tr("避開小巷", "Avoid Alleys", "狭い道回避"), isOn: $nav.preferences.avoidNarrowAlleys)
                        if nav.preferences.vehicle == .car {
                            optionChip(theme.tr("避開收費國道", "Avoid Tolls", "有料回避"), isOn: $nav.preferences.avoidTolls)
                        }
                        if nav.preferences.vehicle == .bigBike {
                            optionChip(theme.tr("重機國道解鎖", "Freeway Unlock", "高速解禁"), isOn: $nav.preferences.unlockBigBikeFreeway)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if hasNonDefaultRoutePreferences {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showOptionsRow = true
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 6, height: 6)
                        Text(theme.tr(
                            "已啟用偏好：\(activePreferenceLabels.joined(separator: " • "))",
                            "Active: \(activePreferenceLabels.joined(separator: " • "))",
                            "適用中：\(activePreferenceLabels.joined(separator: " • "))"
                        ))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.blue)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.blue.opacity(0.8))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, compact ? 4 : 5)
                    .background(Color.blue.opacity(0.10), in: Capsule())
                    .frame(minHeight: compact ? 34 : 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transition(.opacity)
                .accessibilityLabel(theme.tr("展開目前啟用的路線偏好", "Show active route preferences", "適用中のルート設定を表示"))
            }
        }
    }

    private func optionChip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                if isOn.wrappedValue {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
            }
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

    // MARK: - Floating Turn-by-Turn Rehearsal Control Bar

    private func stepRehearsalFloatingBar(
        currentIndex: Int,
        totalCount: Int,
        isLandscape: Bool,
        viewportHeight: CGFloat,
        bottomMargin: CGFloat
    ) -> some View {
        let step = actionableSteps[currentIndex]
        let shortDesc: String = {
            let act = shortManeuverLabel(for: step)
            if step.roadName.isEmpty { return act }
            return "\(act) • \(step.roadName)"
        }()
        return HStack(spacing: 4) {
            Button {
                let steps = actionableSteps
                guard currentIndex > 0, currentIndex - 1 < steps.count else { return }
                handleSelectStep(steps[currentIndex - 1], isLandscape: isLandscape, viewportHeight: viewportHeight, bottomMargin: bottomMargin)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(currentIndex > 0 ? Color.primary : Color.secondary.opacity(0.4))
                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(currentIndex <= 0)
            .accessibilityLabel(theme.tr("上一步", "Previous step", "前の案内"))

            VStack(spacing: 1) {
                Text(theme.tr(
                    "第 \(currentIndex + 1)/\(totalCount) 步",
                    "Step \(currentIndex + 1)/\(totalCount)",
                    "\(currentIndex + 1)/\(totalCount) 番目"
                ))
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(Color.blue)
                Text(shortDesc)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)

            Button {
                let steps = actionableSteps
                guard currentIndex + 1 >= 0, currentIndex + 1 < steps.count else { return }
                handleSelectStep(steps[currentIndex + 1], isLandscape: isLandscape, viewportHeight: viewportHeight, bottomMargin: bottomMargin)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(currentIndex + 1 < totalCount ? Color.primary : Color.secondary.opacity(0.4))
                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(currentIndex + 1 >= totalCount)
            .accessibilityLabel(theme.tr("下一步", "Next step", "次の案内"))

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                nav.fitEntirePreviewRoute()
            } label: {
                Text(theme.tr("全覽", "Overview", "全体"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.blue)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .background(Color.blue.opacity(0.14), in: Capsule())
                    .shMinimumTouchTarget(minWidth: 44, minHeight: SHLayout.minTouchTarget)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(theme.tr("回到路線全覽", "Fit entire route", "ルート全体を表示"))
        }
        .padding(.horizontal, 8)
        .shAppleMapsCapsuleGlass(theme, interactive: true)
    }

    // MARK: - Bottom Apple Maps 3-Detent Draggable Route Selector + Embedded Steps Preview + Action Row

    private func bottomSheetDragGesture(viewportHeight: CGFloat, bottomMargin: CGFloat, isUltraShort: Bool = false) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .onChanged { value in
                guard Swift.abs(value.translation.height) >= Swift.abs(value.translation.width) * 0.6 else { return }
                // Local @State only — NEVER emits to RootNavigationShellView or NavSessionController mid-drag (120Hz isolation!)
                if !isDraggingSheet {
                    isDraggingSheet = true
                }
                let compactH = stepsViewportHeight(for: .compact, viewportHeight: viewportHeight, isUltraShort: isUltraShort)
                let expandedH = stepsViewportHeight(for: .expanded, viewportHeight: viewportHeight, isUltraShort: isUltraShort)
                let baseH = stepsViewportHeight(for: sheetDetent, viewportHeight: viewportHeight, isUltraShort: isUltraShort)
                let proposedH = baseH - value.translation.height
                let clampedH = min(expandedH + 28, max(compactH - 28, proposedH))
                dragTranslationY = baseH - clampedH
            }
            .onEnded { value in
                let compactH = stepsViewportHeight(for: .compact, viewportHeight: viewportHeight, isUltraShort: isUltraShort)
                let mediumH = stepsViewportHeight(for: .medium, viewportHeight: viewportHeight, isUltraShort: isUltraShort)
                let expandedH = stepsViewportHeight(for: .expanded, viewportHeight: viewportHeight, isUltraShort: isUltraShort)
                let baseH = stepsViewportHeight(for: sheetDetent, viewportHeight: viewportHeight, isUltraShort: isUltraShort)
                let predictedH = baseH - value.predictedEndTranslation.height

                let candidates: [(PreviewSheetDetent, CGFloat)] = [
                    (.compact, compactH),
                    (.medium, mediumH),
                    (.expanded, expandedH)
                ]
                let targetDetent = candidates.min(by: { Swift.abs($0.1 - predictedH) < Swift.abs($1.1 - predictedH) })?.0 ?? sheetDetent

                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                isDraggingSheet = false
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    dragTranslationY = 0
                    sheetDetent = targetDetent
                }
                let settledEst = estimatedBottomOcclusionHeight(
                    for: targetDetent,
                    viewportHeight: viewportHeight,
                    bottomMargin: bottomMargin,
                    isUltraShort: isUltraShort
                )
                reportSettledOcclusionHeight(settledEst)
            }
    }

    private func bottomPreviewSheet(viewportHeight: CGFloat, bottomMargin: CGFloat, isUltraShort: Bool = false) -> some View {
        let expandedStepsH = stepsViewportHeight(for: .expanded, viewportHeight: viewportHeight, isUltraShort: isUltraShort)
        let baseStepsH = stepsViewportHeight(for: sheetDetent, viewportHeight: viewportHeight, isUltraShort: isUltraShort)
        let liveStepsH = min(expandedStepsH + 24, max(isUltraShort ? 64 : 96, baseStepsH - dragTranslationY))
        let isShowingAllSteps = (sheetDetent != .compact) || (isDraggingSheet && dragTranslationY < -14)
        let isExpanded = (sheetDetent != .compact)
        let hasMoreSteps = actionableSteps.count > Self.collapsedPreviewStepLimit
        let stepCornerRadius: CGFloat = isUltraShort ? 10 : 12

        return VStack(alignment: .leading, spacing: isUltraShort ? 6 : 8) {
            // Dedicated 44pt HIG grabber header owns DragGesture so inner steps ScrollView NEVER fights gestures!
            VStack(spacing: isUltraShort ? 3 : 4) {
                Capsule()
                    .fill(Color.primary.opacity(0.24))
                    .frame(width: 40, height: 4.5)
                if !actionableSteps.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                        Text(
                            isExpanded
                                ? theme.tr("共 \(actionableSteps.count) 個轉向 • 下拉或點「收合」", "\(actionableSteps.count) turns • Pull down or tap Hide", "全\(actionableSteps.count)案内 • 下に引いて縮小")
                                : (hasMoreSteps
                                    ? theme.tr("顯示前 \(Self.collapsedPreviewStepLimit) / \(actionableSteps.count) 個步驟 • 上拉或展開全部", "Showing \(Self.collapsedPreviewStepLimit) of \(actionableSteps.count) steps • Pull up to expand", "\(Self.collapsedPreviewStepLimit)/\(actionableSteps.count)件表示 • 上に引いて展開")
                                    : theme.tr("共 \(actionableSteps.count) 個轉向", "\(actionableSteps.count) turns", "全\(actionableSteps.count)案内"))
                        )
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: isUltraShort ? 40 : SHLayout.minTouchTarget)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !actionableSteps.isEmpty else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let nextDetent: PreviewSheetDetent = {
                    switch sheetDetent {
                    case .compact: return .expanded
                    case .medium: return .expanded
                    case .expanded: return .compact
                    }
                }()
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    dragTranslationY = 0
                    sheetDetent = nextDetent
                }
            }
            .highPriorityGesture(bottomSheetDragGesture(viewportHeight: viewportHeight, bottomMargin: bottomMargin, isUltraShort: isUltraShort))
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(isExpanded
                ? theme.tr("收合路線轉向步驟", "Collapse route turn steps", "ルート案内手順を折りたたむ")
                : theme.tr("展開路線轉向步驟", "Expand route turn steps", "ルート案内手順を展開"))

            // Compact Weather Pill (hide in .expanded to give maximum vertical budget to steps list)
            if let weather = nav.destinationEtaWeather, sheetDetent != .expanded {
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
                .padding(.vertical, 5)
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
                ScrollView(.horizontal) {
                    HStack(spacing: isUltraShort ? 8 : 10) {
                        ForEach(nav.previewRoutes) { route in
                            routeStrategyCard(route: route, isSelected: route.id == selectedRoute?.id, compact: isUltraShort)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            } else {
                Text(theme.tr(
                    "找不到符合目前車種條件的路線，請切換車種或路線選項。",
                    "No route found for this vehicle mode. Try switching vehicle or options.",
                    "この車種条件に合うルートが見つかりません。車種やオプションを切り替えてください。"
                ))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.vertical, 8)
            }

            // Default collapsed mode shows only the first 2 steps to maximize live route visibility on the map;
            // tapping Expand (or pulling up) reveals the full scrollable turn-by-turn list.
            if !nav.isRecalculatingPreview && !actionableSteps.isEmpty {
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 0.5)

                if isShowingAllSteps {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 6) {
                                ForEach(Array(actionableSteps.enumerated()), id: \.element.id) { idx, step in
                                    previewStepRow(
                                        step: step,
                                        stepNumber: idx + 1,
                                        isFocused: nav.focusedStepID == step.id,
                                        compact: isUltraShort,
                                        cornerRadius: stepCornerRadius
                                    ) {
                                        handleSelectStep(step, isLandscape: false, viewportHeight: viewportHeight, bottomMargin: bottomMargin, isUltraShort: isUltraShort)
                                    }
                                    .id(step.id)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .scrollIndicators(.visible)
                        .frame(height: liveStepsH)
                        .onAppear {
                            if let focusedID = nav.focusedStepID {
                                proxy.scrollTo(focusedID, anchor: .center)
                            }
                        }
                        .onChange(of: nav.focusedStepID) { _, newID in
                            guard let newID else { return }
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }

                    if hasMoreSteps {
                        stepsExpandToggleButton(
                            isExpanded: true,
                            totalCount: actionableSteps.count,
                            cornerRadius: stepCornerRadius
                        ) {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                dragTranslationY = 0
                                sheetDetent = .compact
                            }
                        }
                    }
                } else {
                    VStack(spacing: isUltraShort ? 4 : 5) {
                        ForEach(Array(actionableSteps.prefix(Self.collapsedPreviewStepLimit).enumerated()), id: \.element.id) { idx, step in
                            previewStepRow(
                                step: step,
                                stepNumber: idx + 1,
                                isFocused: nav.focusedStepID == step.id,
                                compact: isUltraShort,
                                cornerRadius: stepCornerRadius
                            ) {
                                handleSelectStep(step, isLandscape: false, viewportHeight: viewportHeight, bottomMargin: bottomMargin, isUltraShort: isUltraShort)
                            }
                        }

                        if hasMoreSteps {
                            stepsExpandToggleButton(
                                isExpanded: false,
                                totalCount: actionableSteps.count,
                                cornerRadius: stepCornerRadius
                            ) {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                    dragTranslationY = 0
                                    sheetDetent = .expanded
                                }
                            }
                        }
                    }
                }
            }

            // Bottom Apple Maps CTA Row (44pt+ HIG touch targets)
            let ctaHeight: CGFloat = isUltraShort ? SHLayout.minTouchTarget : 48
            HStack(spacing: isUltraShort ? 7 : 9) {
                Button {
                    onStartNavigation()
                } label: {
                    Label(theme.tr("開始導航", "Go", "出発"), systemImage: "location.fill")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: ctaHeight)
                        .background(selectedRoute != nil ? theme.routeGlowColor : Color.gray.opacity(0.35), in: Capsule())
                        .foregroundStyle(selectedRoute != nil ? theme.routeGlowForegroundColor : Color.white)
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
                .disabled(selectedRoute == nil || nav.isRecalculatingPreview)

                if let onOpenParking, nav.destinationCoordinate != nil {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onOpenParking()
                    } label: {
                        Group {
                            if nav.isDeveloperDebugMode {
                                Image(systemName: "parkingsign.circle.fill")
                                    .font(.title3.weight(.bold))
                                    .frame(width: ctaHeight, height: ctaHeight)
                                    .background(Color.blue.opacity(0.14), in: Circle())
                            } else {
                                Label(theme.tr("停車", "Parking", "駐車"), systemImage: "parkingsign.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .padding(.horizontal, isUltraShort ? 11 : 13)
                                    .frame(minHeight: ctaHeight)
                                    .background(Color.blue.opacity(0.14), in: Capsule())
                            }
                        }
                        .foregroundStyle(Color.blue)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("搜尋目的地附近停車場", "Search Parking Near Destination", "目的地周辺の駐車場を検索"))
                }

                if nav.isDeveloperDebugMode {
                    Button {
                        onStartSimulation()
                    } label: {
                        Label(theme.tr("模擬", "Sim"), systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, isUltraShort ? 11 : 14)
                            .frame(minHeight: ctaHeight)
                            .background(Color.primary.opacity(0.10), in: Capsule())
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedRoute == nil || nav.isRecalculatingPreview)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    let target: PreviewSheetDetent = (sheetDetent != .compact) ? .compact : .expanded
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                        dragTranslationY = 0
                        sheetDetent = target
                    }
                } label: {
                    Label(
                        isExpanded ? theme.tr("收合", "Hide", "縮小") : theme.tr("步驟", "Steps", "手順"),
                        systemImage: isExpanded ? "chevron.down" : "list.bullet"
                    )
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, isUltraShort ? 11 : 14)
                    .frame(minHeight: ctaHeight)
                    .background(
                        isExpanded ? Color.blue : Color.primary.opacity(0.10),
                        in: Capsule()
                    )
                    .foregroundStyle(isExpanded ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .disabled(actionableSteps.isEmpty)
            }
        }
        .padding(.horizontal, isUltraShort ? 11 : 14)
        .padding(.top, isUltraShort ? 2 : 4)
        .padding(.bottom, isUltraShort ? 9 : 12)
        .background(
            GeometryReader { sheetGeo in
                Color.clear
                    .onAppear {
                        reportSettledOcclusionHeight(sheetGeo.size.height + bottomMargin)
                    }
                    .onChange(of: sheetGeo.size.height) { _, newHeight in
                        reportSettledOcclusionHeight(newHeight + bottomMargin)
                    }
            }
        )
        .shAppleMapsSheetGlass(theme, cornerRadius: SHLayout.primaryCardRadius(compact: isUltraShort))
    }

    private func stepsExpandToggleButton(
        isExpanded: Bool,
        totalCount: Int,
        cornerRadius: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(
                    isExpanded
                        ? theme.tr("收合步驟", "Collapse Steps", "手順を折りたたむ")
                        : theme.tr("展開全部 \(totalCount) 個步驟", "Show All \(totalCount) Steps", "全\(totalCount)件の手順を展開")
                )
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .foregroundStyle(Color.blue)
            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
            .background(Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            isExpanded
                ? theme.tr("收合路線轉向步驟", "Collapse route turn steps", "ルート案内手順を折りたたむ")
                : theme.tr("展開全部 \(totalCount) 個轉向步驟", "Show all \(totalCount) route turn steps", "全\(totalCount)件のルート案内手順を展開")
        )
    }

    private func previewStepRow(
        step: SHRouteStep,
        stepNumber: Int,
        isFocused: Bool,
        compact: Bool,
        cornerRadius: CGFloat,
        onTap: @escaping () -> Void
    ) -> some View {
        Button(action: onTap) {
            HStack(spacing: compact ? 8 : 10) {
                Text("\(stepNumber)")
                    .font(.system(size: SHLayout.minReadableFontPt, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(isFocused ? Color.white : Color.secondary)
                    .frame(minWidth: compact ? 19 : 22, minHeight: compact ? 19 : 22)
                    .background(
                        isFocused ? Color.blue : Color.primary.opacity(0.08),
                        in: Circle()
                    )

                Image(systemName: step.maneuver == .arrive ? "flag.checkered" : step.maneuver.sfSymbolName)
                    .font((compact ? Font.caption : Font.subheadline).weight(.semibold))
                    .foregroundStyle(isFocused ? Color.white : (step.maneuver == .arrive ? Color.green : Color.primary))
                    .frame(width: compact ? 24 : 28, height: compact ? 24 : 28)
                    .background(isFocused ? Color.blue : Color.primary.opacity(0.09), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(step.roadName.isEmpty ? maneuverLabel(for: step) : step.roadName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Text(maneuverLabel(for: step))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if step.hasTrafficLight {
                            stepMiniTag(theme.tr("紅綠燈", "Signal", "信号"), color: .orange)
                        }
                        if step.maneuver == .twoStageLeftTurn {
                            stepMiniTag(theme.tr("待轉", "2-Stage", "二段階"), color: .orange)
                        }
                        if step.isElevated {
                            stepMiniTag(theme.tr("高架", "Elev", "高架"), color: .cyan)
                        }
                        if step.isTunnel {
                            stepMiniTag(theme.tr("隧道", "Tunnel", "トンネル"), color: .indigo)
                        }
                    }
                }

                Spacer(minLength: 4)

                Text(formatMeters(step.distanceMeters))
                    .font((compact ? Font.caption2 : Font.caption).weight(.semibold).monospacedDigit())
                    .foregroundStyle(isFocused ? Color.blue : Color.secondary)
            }
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 6 : 7)
            .frame(minHeight: SHLayout.minTouchTarget)
            .background(
                isFocused ? Color.blue.opacity(0.14) : Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(isFocused ? Color.blue.opacity(0.92) : Color.clear, lineWidth: isFocused ? 1.8 : 0)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func stepMiniTag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
    }

    private func shortManeuverLabel(for step: SHRouteStep) -> String {
        if step.voiceKey == "ramp_exit_right" { return theme.tr("右匝道", "Exit R", "右出口") }
        if step.voiceKey == "ramp_exit_left" { return theme.tr("左匝道", "Exit L", "左出口") }
        switch step.maneuver {
        case .depart: return theme.tr("出發", "Depart", "出発")
        case .straight: return theme.tr("直行", "Straight", "直進")
        case .slightRight: return theme.tr("靠右", "Keep R", "右寄り")
        case .turnRight: return theme.tr("右轉", "Turn R", "右折")
        case .sharpRight: return theme.tr("右後轉", "Sharp R", "右後方")
        case .slightLeft: return theme.tr("靠左", "Keep L", "左寄り")
        case .turnLeft: return theme.tr("左轉", "Turn L", "左折")
        case .sharpLeft: return theme.tr("左後轉", "Sharp L", "左後方")
        case .uTurn: return theme.tr("迴轉", "U-Turn", "Uターン")
        case .twoStageLeftTurn: return theme.tr("待轉", "2-Stage", "二段階")
        case .enterRamp: return theme.tr("右上匝道", "Ramp R", "右ランプ")
        case .enterRampLeft: return theme.tr("左上匝道", "Ramp L", "左ランプ")
        case .enterRoundabout: return theme.tr("圓環", "Roundabout", "ロータリー")
        case .enterTunnel: return theme.tr("隧道", "Tunnel", "トンネル")
        case .arrive: return theme.tr("抵達", "Arrive", "到着")
        }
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
                                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.tr("清除收藏名稱", "Clear Name", "名前をクリア"))
                        }
                    }

                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(quickNames, id: \.self) { preset in
                                Button(preset) {
                                    favoriteDraftName = preset
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(favoriteDraftName == preset ? Color.blue : Color.secondary)
                                .font(.caption2.bold())
                                .frame(minHeight: 34)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)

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
            .scrollDismissesKeyboard(.interactively)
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

    private func routeStrategyCard(route: SHCalculatedRoute, isSelected: Bool, fullWidth: Bool = false, compact: Bool = false) -> some View {
        let isTight = fullWidth || compact
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            nav.selectPreviewRoute(route.id)
        } label: {
            VStack(alignment: .leading, spacing: isTight ? 4 : 5) {
                HStack(spacing: 6) {
                    Text(SHAppLocalizer.routeStrategyLabel(route.strategyLabel, lang: theme.appLanguage))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.blue : Color.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    let etaClock = formattedArrivalTime(secondsFromNow: route.expectedTravelTimeSeconds)
                    Text(theme.tr("\(etaClock) 抵達", "\(etaClock) ETA", "\(etaClock) 着"))
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    let mins = max(1, Int((route.expectedTravelTimeSeconds / 60.0).rounded()))
                    Text(theme.tr("\(mins) 分鐘", "\(mins) min", "\(mins) 分"))
                        .font((isTight ? Font.headline : Font.title3).weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text(formatMeters(route.totalDistanceMeters))
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: isTight ? 7 : 9) {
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
                            Label(theme.tr("順暢", "Clear", "順調"), systemImage: "checkmark.circle.fill")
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
            .padding(.horizontal, compact ? 10 : (fullWidth ? 11 : 13))
            .padding(.vertical, compact ? 7 : (fullWidth ? 8 : 10))
            .frame(minWidth: fullWidth ? nil : (compact ? 152 : 176), maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
            .background(
                isSelected ? Color.blue.opacity(0.13) : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: compact ? 14 : (fullWidth ? 15 : 18), style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 14 : (fullWidth ? 15 : 18), style: .continuous)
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
        case .depart: return theme.tr("出發", "Depart", "出発")
        case .straight: return theme.tr("繼續行駛", "Continue straight", "直進")
        case .slightRight: return theme.tr("靠右行駛", "Keep right", "右寄り")
        case .turnRight: return theme.tr("右轉", "Turn right", "右折")
        case .sharpRight: return theme.tr("轉右後方", "Sharp right", "右後方へ")
        case .slightLeft: return theme.tr("靠左行駛", "Keep left", "左寄り")
        case .turnLeft: return theme.tr("左轉", "Turn left", "左折")
        case .sharpLeft: return theme.tr("轉左後方", "Sharp left", "左後方へ")
        case .uTurn: return theme.tr("迴轉", "Make a U-turn", "Uターン")
        case .twoStageLeftTurn: return theme.tr("兩段式左轉", "Two-stage left turn", "二段階左折")
        case .enterRamp: return theme.tr("靠右上匝道", "Keep right onto ramp", "右ランプへ")
        case .enterRampLeft: return theme.tr("靠左上匝道", "Keep left onto ramp", "左ランプへ")
        case .enterRoundabout: return theme.tr("進入圓環", "Enter roundabout", "ロータリーへ")
        case .enterTunnel: return theme.tr("進入隧道", "Enter tunnel", "トンネルへ")
        case .arrive: return theme.tr("抵達目的地", "Arrive at destination", "目的地に到着")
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
