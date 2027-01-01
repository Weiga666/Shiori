import SwiftUI
import SwiftData
import CoreLocation
import UIKit
import ShioriMapCoreSwift

// MARK: - Req #112 (v1.0.62): Google Maps-Flow + Apple Maps Liquid Glass Live-Map Draggable Stop Editor

/// Floating top itinerary card rendered DIRECTLY OVER the live interactive map so the user can
/// watch the route redraw in real time while freely dragging ANY intermediate stop OR the final destination
/// into any order (the last item in the chain is always the final destination — zero need to split
/// "Add Stop" vs "Extend Route"!).
public struct LiveRouteStopsOverlayView: View {
    @Bindable public var nav: NavSessionController
    public let theme: ThemeManager
    public var onDone: () -> Void
    public var onCancel: (() -> Void)?

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var editableStops: [SHRouteWaypoint] = []
    @State private var isUpdatingRoute: Bool = false
    @State private var showingAddStopSheet: Bool = false
    @State private var addStopSheetDetent: PresentationDetent = .medium
    @State private var showPreferenceStrip: Bool = false
    @State private var didFinishSession: Bool = false
    @State private var pendingRecalcTask: Task<Void, Never>?

    public init(
        nav: NavSessionController,
        theme: ThemeManager,
        onDone: @escaping () -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.nav = nav
        self.theme = theme
        self.onDone = onDone
        self.onCancel = onCancel
    }

    private var selectedRoute: SHCalculatedRoute? {
        nav.previewRoutes.first(where: { $0.id == nav.selectedPreviewRouteID }) ?? nav.activeRoute
    }

    private var hasActiveRoutePreferences: Bool {
        nav.preferences.useOfflineTraffic ||
        nav.preferences.fewerTrafficLights ||
        nav.preferences.avoidNarrowAlleys ||
        (nav.preferences.vehicle == .car && nav.preferences.avoidTolls) ||
        (nav.preferences.vehicle == .bigBike && nav.preferences.unlockBigBikeFreeway)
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

    private var stopSyncFingerprint: String {
        let wpPart = nav.waypoints.map {
            "\($0.id.uuidString)|\(Int(($0.coordinate.latitude * 100_000).rounded()))|\(Int(($0.coordinate.longitude * 100_000).rounded()))"
        }.joined(separator: ";")
        let destPart: String = {
            guard let d = nav.destinationCoordinate else { return "none" }
            return "\(nav.destinationName)|\(Int((d.latitude * 100_000).rounded()))|\(Int((d.longitude * 100_000).rounded()))"
        }()
        return "\(wpPart)#\(destPart)"
    }

    private var totalSummaryText: String {
        let durSec = selectedRoute?.expectedTravelTimeSeconds ?? nav.remainingDurationSeconds
        let distM = selectedRoute?.totalDistanceMeters ?? nav.remainingDistanceMeters
        guard durSec > 0 || distM > 0 else {
            return theme.tr("規劃中...", "Calculating...", "計算中...")
        }
        let mins = max(1, Int((durSec / 60.0).rounded()))
        let timeStr: String
        if mins >= 60 {
            let h = mins / 60
            let m = mins % 60
            timeStr = m == 0
                ? theme.tr("\(h) 小時", "\(h) hr", "\(h) 時間")
                : theme.tr("\(h) 小時 \(m) 分鐘", "\(h) hr \(m) min", "\(h) 時間 \(m) 分")
        } else {
            timeStr = theme.tr("\(mins) 分鐘", "\(mins) min", "\(mins) 分")
        }
        let distStr = formatMeters(distM)
        return theme.tr(
            "總行程：\(timeStr) • \(distStr)",
            "Total: \(timeStr) • \(distStr)",
            "合計：\(timeStr) • \(distStr)"
        )
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = SHLayout.isLandscape(
                viewport: geo.size,
                verticalSizeClass: verticalSizeClass,
                horizontalSizeClass: horizontalSizeClass
            )
            let isUltraShort = !isLandscape && SHLayout.isUltraShortPortrait(viewport: geo.size)
            let isRegularCanvas = SHLayout.isRegularCanvas(viewport: geo.size, horizontalSizeClass: horizontalSizeClass)
            let hMargin = SHLayout.hudHorizontalMargin(isLandscape: isLandscape, viewportWidth: geo.size.width)
            let topMargin = SHLayout.hudTopMargin(isLandscape: isLandscape, isUltraShortPortrait: isUltraShort)
            let bottomMargin = SHLayout.hudBottomMargin(
                isLandscape: isLandscape,
                bottomSafeInset: geo.safeAreaInsets.bottom,
                isUltraShortPortrait: isUltraShort
            )

            if isLandscape {
                let usableW = max(320, geo.size.width - hMargin * 2)
                let sidebarWidth = SHLayout.landscapePreviewSidebarWidth(usableWidth: usableW)
                let maxCardH = max(230, geo.size.height - 16)
                let prefChrome: CGFloat = showPreferenceStrip ? 44 : 0
                let routeChrome: CGFloat = nav.previewRoutes.isEmpty ? 0 : 88
                let reservedChrome: CGFloat = 196 + prefChrome + routeChrome
                let maxListH = max(52, min(220, maxCardH - reservedChrome))
                HStack(alignment: .bottom, spacing: 10) {
                    topItineraryCard(
                        compact: true,
                        isUltraShort: false,
                        maxListHeight: maxListH,
                        maxCardHeight: maxCardH
                    )
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: maxCardH, alignment: .top)
                    .padding(.leading, hMargin)
                    .padding(.vertical, 8)

                    Spacer(minLength: 0)

                    Button {
                        nav.fitEntirePreviewRoute(allowDuringActiveNav: true)
                    } label: {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: SHLayout.minTouchTarget, height: SHLayout.minTouchTarget)
                            .shAppleMapsOrbGlass(theme)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("全覽完整路線", "Fit Entire Route", "全体ルートを表示"))
                    .padding(.trailing, hMargin)
                    .padding(.bottom, bottomMargin)
                }
            } else {
                let portraitMaxW: CGFloat = isRegularCanvas ? SHLayout.portraitMaxFloatingWidth : .infinity
                let mapRevealFloor: CGFloat = isUltraShort ? 104 : 92
                let maxCardH: CGFloat = isUltraShort
                    ? min(geo.size.height * 0.68, max(230, geo.size.height - topMargin - bottomMargin - mapRevealFloor))
                    : min(geo.size.height * 0.72, max(280, geo.size.height - topMargin - bottomMargin - mapRevealFloor))
                let prefChrome: CGFloat = showPreferenceStrip ? (isUltraShort ? 36 : 44) : 0
                let routeChrome: CGFloat = nav.previewRoutes.isEmpty ? 0 : (isUltraShort ? 74 : 98)
                let baseChrome: CGFloat = isUltraShort ? 172 : 216
                let maxListH: CGFloat = isUltraShort
                    ? max(54, min(showPreferenceStrip ? 96 : 112, maxCardH - baseChrome - prefChrome - routeChrome))
                    : max(68, min(210, maxCardH - baseChrome - prefChrome - routeChrome))
                VStack(spacing: 0) {
                    topItineraryCard(
                        compact: isUltraShort,
                        isUltraShort: isUltraShort,
                        maxListHeight: maxListH,
                        maxCardHeight: maxCardH
                    )
                    .frame(maxWidth: portraitMaxW, maxHeight: maxCardH, alignment: .top)
                    .padding(.horizontal, hMargin)
                    .padding(.top, topMargin)

                    Spacer(minLength: isUltraShort ? 12 : 24)

                    // Bottom-right floating map recenter orb aligned cleanly with the unified horizontal margin
                    HStack {
                        Spacer()
                        Button {
                            nav.fitEntirePreviewRoute(allowDuringActiveNav: true)
                        } label: {
                            Image(systemName: "viewfinder")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 46, height: 46)
                                .shAppleMapsOrbGlass(theme)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("全覽完整路線", "Fit Entire Route", "全体ルートを表示"))
                    }
                    .padding(.horizontal, hMargin)
                    .padding(.bottom, bottomMargin)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .dynamicTypeSize(.xSmall ... .xxLarge)
        .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: showPreferenceStrip)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: nav.previewRoutes.count)
        .onAppear {
            didFinishSession = false
            syncEditableStopsFromNav()
            nav.fitEntirePreviewRoute(allowDuringActiveNav: true)
        }
        .task {
            if !nav.isLiveStopsEditingActive {
                await nav.beginLiveStopsEditing()
            }
        }
        .onChange(of: stopSyncFingerprint) { _, _ in
            if !isUpdatingRoute {
                syncEditableStopsFromNav()
            }
        }
        .onDisappear {
            pendingRecalcTask?.cancel()
            if !didFinishSession && nav.isLiveStopsEditingActive {
                nav.cancelLiveStopsEditing()
            }
        }
        .sheet(isPresented: $showingAddStopSheet) {
            AddRouteStopPickerSheet(
                nav: nav,
                theme: theme,
                searchCenter: searchAnchorCoordinate(),
                selectedDetent: $addStopSheetDetent,
                onSelectStop: { title, address, coord, hint in
                    showingAddStopSheet = false
                    insertNewStop(title: title, address: address, coordinate: coord, destinationHint: hint)
                }
            )
            .presentationDetents([.medium, .large], selection: $addStopSheetDetent)
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Floating Top Apple Maps Liquid Glass Itinerary + Preferred Route Card

    private func topItineraryCard(
        compact: Bool,
        isUltraShort: Bool,
        maxListHeight: CGFloat,
        maxCardHeight: CGFloat
    ) -> some View {
        let estimatedRowHeight: CGFloat = isUltraShort ? 46 : (compact ? 50 : 58)
        let listHeight: CGFloat = min(CGFloat(max(1, editableStops.count)) * estimatedRowHeight + 6, maxListHeight)
        let outerRadius = SHLayout.primaryCardRadius(compact: compact || isUltraShort)
        let hPad: CGFloat = isUltraShort ? 10 : (compact ? 12 : 14)
        let innerRadius = SHLayout.concentricRadius(outer: outerRadius, padding: hPad, minRadius: 10)
        let verticalSpacing: CGFloat = isUltraShort ? 5 : (compact ? 6 : 9)
        let isActiveNav = (nav.driveMode == .activeNavigation)

        return VStack(spacing: verticalSpacing) {
            // 1. Header Bar (Back/Cancel + Title + Clear Stops + Preference Toggle)
            HStack(spacing: isUltraShort ? 5 : 8) {
                Button {
                    handleBackOrCancel()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: isUltraShort ? 14 : 15, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: isUltraShort ? 30 : 34, height: isUltraShort ? 30 : 34)
                        .background(Color.secondary.opacity(0.14), in: Circle())
                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isActiveNav
                    ? theme.tr("取消編輯並返回導航", "Cancel and return to navigation", "キャンセルして案内に戻る")
                    : theme.tr("返回", "Back", "戻る"))

                Text(theme.tr("編輯停靠點與順序", "Edit Stops", "経由地・ルート編集"))
                    .font(isUltraShort ? .subheadline.weight(.bold) : .headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .layoutPriority(1)

                Spacer(minLength: 4)

                if editableStops.count > 1 {
                    Button {
                        clearIntermediateStops()
                    } label: {
                        Text(theme.tr("僅留終點", "Clear", "経由地削除"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .frame(minHeight: SHLayout.minTouchTarget)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr(
                        "清除中途停靠點，僅留終點",
                        "Clear intermediate stops and keep destination only",
                        "経由地を削除して目的地のみ残す"
                    ))
                }

                // Compact Preference Toggle Button (with active indicator dot)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        showPreferenceStrip.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: isUltraShort ? 12 : 13, weight: .semibold))
                        if !isUltraShort && !compact {
                            Text(theme.tr("偏好", "Prefs", "条件"))
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(showPreferenceStrip ? Color.white : (hasActiveRoutePreferences ? Color.blue : Color.primary))
                    .padding(.horizontal, (isUltraShort || compact) ? 9 : 10)
                    .frame(height: isUltraShort ? 30 : 34)
                    .background(
                        showPreferenceStrip
                            ? Color.blue
                            : (hasActiveRoutePreferences ? Color.blue.opacity(0.14) : Color.secondary.opacity(0.14)),
                        in: Capsule()
                    )
                    .overlay(alignment: .topTrailing) {
                        if hasActiveRoutePreferences && !showPreferenceStrip {
                            Circle()
                                .fill(Color.blue)
                                .frame(width: 7, height: 7)
                                .offset(x: 1, y: -1)
                        }
                    }
                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("路線偏好選項", "Route Preferences", "ルート設定オプション"))
                .accessibilityAddTraits(showPreferenceStrip ? .isSelected : [])
            }

            // 1b. Expandable Route Preferences Chip Strip
            if showPreferenceStrip {
                ScrollView(.horizontal) {
                    HStack(spacing: isUltraShort ? 5 : 7) {
                        preferenceChip(
                            theme.tr("離線路況", "Offline Traffic", "渋滞考慮"),
                            isOn: $nav.preferences.useOfflineTraffic,
                            compact: compact || isUltraShort
                        )
                        preferenceChip(
                            theme.tr("少紅綠燈", "Fewer Lights", "信号少なめ"),
                            isOn: $nav.preferences.fewerTrafficLights,
                            compact: compact || isUltraShort
                        )
                        preferenceChip(
                            theme.tr("避開小巷", "Avoid Alleys", "細道回避"),
                            isOn: $nav.preferences.avoidNarrowAlleys,
                            compact: compact || isUltraShort
                        )
                        if nav.preferences.vehicle == .car {
                            preferenceChip(
                                theme.tr("避開收費國道", "Avoid Tolls", "有料回避"),
                                isOn: $nav.preferences.avoidTolls,
                                compact: compact || isUltraShort
                            )
                        }
                        if nav.preferences.vehicle == .bigBike {
                            preferenceChip(
                                theme.tr("重機國道解鎖", "Freeway Unlock", "大型高速解禁"),
                                isOn: $nav.preferences.unlockBigBikeFreeway,
                                compact: compact || isUltraShort
                            )
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.hidden)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // 2. Locked Origin Row
            HStack(spacing: isUltraShort ? 8 : 10) {
                ZStack {
                    Circle()
                        .fill(Color.blue.opacity(0.20))
                        .frame(width: isUltraShort ? 20 : 24, height: isUltraShort ? 20 : 24)
                    Circle()
                        .fill(Color.blue)
                        .frame(width: isUltraShort ? 8 : 10, height: isUltraShort ? 8 : 10)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                }
                Text(originLabel)
                    .font((isUltraShort ? Font.caption : Font.subheadline).weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(theme.tr("起點", "Start", "出発"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, isUltraShort ? 10 : 12)
            .padding(.vertical, isUltraShort ? 6 : 8)
            .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: innerRadius, style: .continuous))

            // 3. Unified Freely-Draggable Stop + Final Destination List (Google Maps Style!)
            List {
                ForEach(Array(editableStops.enumerated()), id: \.element.id) { idx, stop in
                    let isFinalDest = (idx == editableStops.count - 1)
                    HStack(spacing: isUltraShort ? 8 : 10) {
                        stopBadge(index: idx, isFinalDestination: isFinalDest, compact: isUltraShort)

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(stop.name)
                                    .font((isUltraShort ? Font.caption : Font.subheadline).weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if isFinalDest {
                                    Text(theme.tr("終點", "Dest", "目的地"))
                                        .font(.system(size: SHLayout.minReadableFontPt, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Color.red.opacity(0.15), in: Capsule())
                                        .foregroundStyle(Color.red)
                                }
                            }
                            if !isUltraShort && !stop.address.isEmpty && stop.address != stop.name {
                                Text(stop.address)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)

                        if editableStops.count > 1 {
                            Button {
                                removeStop(id: stop.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: isUltraShort ? 16 : 18))
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: isUltraShort ? 40 : SHLayout.minTouchTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 4)
                            .accessibilityLabel(theme.tr("移除 \(stop.name)", "Remove \(stop.name)", "\(stop.name) を削除"))
                        }
                    }
                    .padding(.horizontal, isUltraShort ? 8 : 10)
                    .padding(.vertical, isUltraShort ? 3 : 5)
                    .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: innerRadius, style: .continuous))
                    .listRowInsets(EdgeInsets(top: isUltraShort ? 2 : 3, leading: 0, bottom: isUltraShort ? 2 : 3, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .deleteDisabled(true)
                }
                .onMove { source, destination in
                    moveStops(from: source, to: destination)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
            .frame(minHeight: min(estimatedRowHeight, maxListHeight), maxHeight: listHeight)
            .layoutPriority(1)

            // 4. Unified "+ Add Stop" Action Button
            Button {
                addStopSheetDetent = .medium
                showingAddStopSheet = true
            } label: {
                HStack(spacing: isUltraShort ? 7 : 10) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: isUltraShort ? 16 : 18))
                        .foregroundStyle(Color.blue)
                    Text(theme.tr("新增停靠點", "Add Stop", "経由地を追加"))
                        .font((isUltraShort ? Font.caption : Font.subheadline).weight(.semibold))
                        .foregroundStyle(Color.blue)
                    Spacer()
                    Text(theme.tr("可拖曳 ≡ 調整順序", "Drag ≡ to reorder", "≡ で順番変更"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, isUltraShort ? 10 : 12)
                .frame(minHeight: SHLayout.minTouchTarget)
                .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: innerRadius, style: .continuous))
            }
            .buttonStyle(.plain)

            // 5. Horizontal Preferred Route Alternatives Selector (Synced with Map Polylines!)
            if !nav.previewRoutes.isEmpty {
                VStack(alignment: .leading, spacing: isUltraShort ? 3 : 5) {
                    if !isUltraShort && nav.previewRoutes.count > 1 {
                        HStack(spacing: 5) {
                            Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.blue)
                            Text(theme.tr(
                                "選擇偏好路線（\(nav.previewRoutes.count) 種方案 • 點擊地圖灰線亦可切換）",
                                "Preferred Routes (\(nav.previewRoutes.count) • Tap card or map line)",
                                "希望ルート選択（\(nav.previewRoutes.count)案・地図タップ可）"
                            ))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                        }
                    }

                    ScrollView(.horizontal) {
                        HStack(spacing: isUltraShort ? 6 : 8) {
                            ForEach(nav.previewRoutes) { route in
                                let isSelected = (route.id == nav.selectedPreviewRouteID)
                                    || (nav.selectedPreviewRouteID == nil && route.id == selectedRoute?.id)
                                preferredRouteAlternativeCard(
                                    route: route,
                                    isSelected: isSelected,
                                    compact: compact,
                                    isUltraShort: isUltraShort
                                )
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .scrollIndicators(.hidden)
                }
            } else if !isUpdatingRoute && !nav.isRecalculatingPreview && nav.isLiveStopsEditingActive {
                Text(theme.tr(
                    "找不到符合目前偏好條件的多點路線，請調整停靠點或偏好選項。",
                    "No route found for these stops/preferences. Try adjusting options.",
                    "条件に合うルートが見つかりません。経由地や条件を調整してください。"
                ))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }

            // 6. Bottom Summary + Primary CTA (Google Maps Footer)
            HStack(spacing: isUltraShort ? 8 : 10) {
                if isUpdatingRoute || nav.isRecalculatingPreview {
                    ProgressView()
                        .scaleEffect(0.75)
                }
                Text(totalSummaryText)
                    .font((isUltraShort ? Font.caption : Font.subheadline).weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)

                Spacer(minLength: 4)

                Button {
                    handleCommitAndDone()
                } label: {
                    Text(isActiveNav
                        ? theme.tr("套用並導航", "Apply & Go", "適用して案内")
                        : theme.tr("完成", "Done", "完了"))
                        .font((isUltraShort ? Font.caption : Font.subheadline).weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, isUltraShort ? 14 : 18)
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .background(
                            (isUpdatingRoute || nav.isRecalculatingPreview || (isActiveNav && selectedRoute == nil))
                                ? Color.blue.opacity(0.45)
                                : Color.blue,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(isUpdatingRoute || nav.isRecalculatingPreview || (isActiveNav && selectedRoute == nil))
            }
            .padding(.top, isUltraShort ? 1 : 2)
        }
        .padding(.horizontal, hPad)
        .padding(.vertical, isUltraShort ? 8 : (compact ? 10 : 12))
        .frame(maxHeight: maxCardHeight, alignment: .top)
        .shAppleMapsSheetGlass(theme, cornerRadius: outerRadius)
    }

    private func preferenceChip(_ title: String, isOn: Binding<Bool>, compact: Bool) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            isOn.wrappedValue.toggle()
            triggerLiveAlternativesRecalculation()
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, compact ? 9 : 11)
                .padding(.vertical, compact ? 5 : 6)
                .background(
                    isOn.wrappedValue ? Color.blue.opacity(0.18) : Color.primary.opacity(0.07),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(isOn.wrappedValue ? Color.blue.opacity(0.70) : Color.clear, lineWidth: 1.0)
                )
                .foregroundStyle(isOn.wrappedValue ? Color.blue : Color.primary)
                .shMinimumTouchTarget(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private func preferredRouteAlternativeCard(
        route: SHCalculatedRoute,
        isSelected: Bool,
        compact: Bool,
        isUltraShort: Bool
    ) -> some View {
        let cardMinWidth: CGFloat = isUltraShort ? 148 : (compact ? 156 : 170)
        let cardCorner: CGFloat = isUltraShort ? 13 : (compact ? 14 : 16)
        let etaClock = formattedArrivalTime(secondsFromNow: route.expectedTravelTimeSeconds)
        let mins = max(1, Int((route.expectedTravelTimeSeconds / 60.0).rounded()))
        let durationLabel: String = {
            if mins >= 60 {
                let h = mins / 60
                let m = mins % 60
                return m == 0
                    ? theme.tr("\(h) 小時", "\(h)h", "\(h)時間")
                    : theme.tr("\(h)時\(m)分", "\(h)h \(m)m", "\(h)時間\(m)分")
            }
            return theme.tr("\(mins) 分鐘", "\(mins) min", "\(mins) 分")
        }()

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            nav.selectPreviewRoute(route.id)
        } label: {
            VStack(alignment: .leading, spacing: isUltraShort ? 2.5 : 4) {
                HStack(spacing: 4) {
                    Text(SHAppLocalizer.routeStrategyLabel(route.strategyLabel, lang: theme.appLanguage))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isSelected ? Color.blue : Color.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(theme.tr("\(etaClock) 抵達", "\(etaClock) ETA", "\(etaClock) 着"))
                        .font(.system(size: SHLayout.minReadableFontPt, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(durationLabel)
                        .font((isUltraShort ? Font.subheadline : Font.headline).weight(.bold).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.blue : Color.primary)
                        .lineLimit(1)
                    Text(formatMeters(route.totalDistanceMeters))
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: isUltraShort ? 6 : 8) {
                    Label("\(route.trafficLightCount)", systemImage: "light.beacon.max")
                        .font(.system(size: SHLayout.minReadableFontPt, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)

                    if route.usedOfflineTraffic {
                        let delayMins = Int((route.trafficDelaySeconds / 60.0).rounded())
                        if delayMins >= 1 {
                            Label(theme.tr("+\(delayMins)分", "+\(delayMins)m", "+\(delayMins)分"), systemImage: "car.2.fill")
                                .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold).monospacedDigit())
                                .foregroundStyle(delayMins >= 5 ? Color.red : Color.orange)
                        } else {
                            Label(theme.tr("順暢", "Clear", "順調"), systemImage: "checkmark.circle.fill")
                                .font(.system(size: SHLayout.minReadableFontPt, weight: .medium))
                                .foregroundStyle(.mint)
                        }
                    }

                    if route.vehicle == .scooter && route.twoStageLeftTurnCount > 0 {
                        Label(
                            theme.tr("待轉 \(route.twoStageLeftTurnCount)", "2-Stg \(route.twoStageLeftTurnCount)", "二段階 \(route.twoStageLeftTurnCount)"),
                            systemImage: "2.square"
                        )
                        .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.orange)
                    }
                }
            }
            .padding(.horizontal, isUltraShort ? 9 : 11)
            .padding(.vertical, isUltraShort ? 6 : 8)
            .frame(minWidth: cardMinWidth, alignment: .leading)
            .background(
                isSelected ? Color.blue.opacity(0.16) : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: cardCorner, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cardCorner, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.blue.opacity(0.90) : Color.primary.opacity(0.10),
                        lineWidth: isSelected ? 1.7 : 0.7
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func stopBadge(index: Int, isFinalDestination: Bool, compact: Bool = false) -> some View {
        let letters = ["A", "B", "C", "D", "E", "F", "G", "H", "I", "J"]
        let label = index < letters.count ? letters[index] : "\(index + 1)"
        let size: CGFloat = compact ? 20 : 24
        ZStack {
            Circle()
                .fill(isFinalDestination ? Color.red : Color.primary.opacity(0.14))
                .frame(width: size, height: size)
            Text(label)
                .font((compact ? Font.caption2 : Font.caption).weight(.bold).monospacedDigit())
                .foregroundStyle(isFinalDestination ? Color.white : Color.primary)
        }
    }

    // MARK: - Session Completion & Stop Mutations

    private func handleBackOrCancel() {
        didFinishSession = true
        pendingRecalcTask?.cancel()
        if nav.driveMode == .activeNavigation {
            nav.cancelLiveStopsEditing()
            (onCancel ?? onDone)()
        } else {
            Task { @MainActor in
                await nav.commitLiveStopsEditing()
                (onCancel ?? onDone)()
            }
        }
    }

    private func handleCommitAndDone() {
        didFinishSession = true
        pendingRecalcTask?.cancel()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { @MainActor in
            await nav.commitLiveStopsEditing()
            onDone()
        }
    }

    private func triggerLiveAlternativesRecalculation() {
        pendingRecalcTask?.cancel()
        pendingRecalcTask = Task { @MainActor in
            isUpdatingRoute = true
            await nav.recalculateLiveStopsRouteAlternatives()
            if !Task.isCancelled {
                isUpdatingRoute = false
            }
        }
    }

    private func syncEditableStopsFromNav() {
        editableStops = nav.orderedStops
    }

    private func moveStops(from source: IndexSet, to destination: Int) {
        editableStops.move(fromOffsets: source, toOffset: destination)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        commitEditableStopsToNav()
    }

    private func removeStop(id: UUID) {
        guard editableStops.count > 1 else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            editableStops.removeAll(where: { $0.id == id })
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        commitEditableStopsToNav()
    }

    private func clearIntermediateStops() {
        guard let last = editableStops.last, editableStops.count > 1 else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            editableStops = [last]
        }
        commitEditableStopsToNav()
    }

    private func insertNewStop(
        title: String,
        address: String,
        coordinate: CLLocationCoordinate2D,
        destinationHint: SHDestinationHint? = nil
    ) {
        let resolvedHint = destinationHint ?? SHDestinationHint.parse(fromAddress: address, preferRightSide: true)
        let newStop = SHRouteWaypoint(
            name: title,
            address: address,
            coordinate: coordinate,
            destinationHint: resolvedHint
        )
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            if editableStops.isEmpty {
                editableStops.append(newStop)
            } else {
                // Insert directly before the final destination (and user can freely drag it below to make it the new destination!)
                editableStops.insert(newStop, at: editableStops.count - 1)
            }
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        commitEditableStopsToNav()
    }

    private func commitEditableStopsToNav() {
        let snapshot = editableStops
        guard !snapshot.isEmpty else { return }
        pendingRecalcTask?.cancel()
        pendingRecalcTask = Task { @MainActor in
            isUpdatingRoute = true
            await nav.applyOrderedStops(snapshot)
            if !Task.isCancelled {
                isUpdatingRoute = false
            }
        }
    }

    private func searchAnchorCoordinate() -> CLLocationCoordinate2D {
        if let dest = editableStops.last?.coordinate {
            return CLLocationCoordinate2D(
                latitude: (nav.currentCoordinate.latitude + dest.latitude) * 0.5,
                longitude: (nav.currentCoordinate.longitude + dest.longitude) * 0.5
            )
        }
        return nav.currentCoordinate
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

// MARK: - Compact Half-Sheet Stop Picker (Unified Search + Quick Categories + 1-Tap Favorites)

public struct AddRouteStopPickerSheet: View {
    public let nav: NavSessionController
    public let theme: ThemeManager
    public let searchCenter: CLLocationCoordinate2D
    public var selectedDetent: Binding<PresentationDetent>?
    public var onSelectStop: (_ title: String, _ address: String, _ coordinate: CLLocationCoordinate2D, _ destinationHint: SHDestinationHint?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Query(
        sort: [SortDescriptor(\SHFavoritePlaceModel.createdAt, order: .reverse)],
        animation: .default
    )
    private var favoriteModels: [SHFavoritePlaceModel]

    public enum StopSearchEngine: String, CaseIterable, Identifiable {
        case offline = "離線搜尋"
        case googleMaps = "Google 地圖"
        public var id: String { rawValue }
        public func localizedTitle(_ lang: SHAppLanguage) -> String {
            switch (self, lang) {
            case (.offline, .traditionalChinese): return "離線搜尋"
            case (.offline, .english): return "Offline"
            case (.offline, .japanese): return "オフライン"
            case (.googleMaps, .traditionalChinese): return "Google 地圖"
            case (.googleMaps, .english): return "Google Maps"
            case (.googleMaps, .japanese): return "Google マップ"
            }
        }
    }

    @State private var searchEngine: StopSearchEngine = .offline
    @State private var queryText: String = ""
    @State private var selectedQuickCategory: String?
    @State private var addressResults: [SHAddressItem] = []
    @State private var poiResults: [SHPoiItem] = []
    @State private var isSearching: Bool = false
    @State private var linkResolveError: String?
    @FocusState private var isSearchFieldFocused: Bool

    private let quickCategories: [(zhTitle: String, enTitle: String, jaTitle: String, keyword: String, symbol: String, color: Color)] = [
        ("加油站", "Gas", "ガソリン", "加油站", "fuelpump.fill", .orange),
        ("7-ELEVEN", "7-ELEVEN", "7-ELEVEN", "7-ELEVEN", "storefront.fill", .green),
        ("全家", "FamilyMart", "ファミマ", "全家", "bag.fill", .blue),
        ("停車場", "Parking", "駐車場", "停車場", "parkingsign.circle.fill", .cyan),
        ("休息站", "Rest Area", "SA・PA", "服務區", "cup.and.saucer.fill", .purple)
    ]

    public init(
        nav: NavSessionController,
        theme: ThemeManager,
        searchCenter: CLLocationCoordinate2D,
        selectedDetent: Binding<PresentationDetent>? = nil,
        onSelectStop: @escaping (_ title: String, _ address: String, _ coordinate: CLLocationCoordinate2D, _ destinationHint: SHDestinationHint?) -> Void
    ) {
        self.nav = nav
        self.theme = theme
        self.searchCenter = searchCenter
        self.selectedDetent = selectedDetent
        self.onSelectStop = onSelectStop
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker(theme.tr("搜尋方式", "Search Engine", "検索方法"), selection: $searchEngine) {
                    ForEach(StopSearchEngine.allCases) { eng in
                        Text(eng.localizedTitle(theme.appLanguage)).tag(eng)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if searchEngine == .googleMaps {
                    EmbeddedGoogleMapSearchView(
                        initialCenter: searchCenter,
                        theme: theme,
                        confirmButtonTitle: theme.tr("加入停靠點", "Add Stop", "経由地に追加"),
                        onSelectDestination: { title, coord in
                            let addr = String(format: "%.5f, %.5f", coord.latitude, coord.longitude)
                            let hint = SHDestinationHint.parse(fromAddress: title, preferRightSide: true)
                            onSelectStop(title, addr, coord, hint)
                        }
                    )
                    .environment(\.shRequestGlassDrawerDetent, SHGlassDrawerDetentRequestAction { detent in
                        if detent == .large {
                            expandSheetToLargeIfNeeded()
                        }
                    })
                    .padding(.horizontal, 12)
                } else {
                // Clean Apple Maps search field
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(
                            theme.tr("搜尋地址、地標或貼上 Google 地圖連結", "Search address, place or paste map link", "住所・スポット検索またはリンク貼付"),
                            text: $queryText
                        )
                        .focused($isSearchFieldFocused)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .writingToolsBehavior(.disabled)
                        .submitLabel(.search)
                        .onSubmit {
                            let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
                            isSearchFieldFocused = false
                            if GoogleMapsLinkParser.containsGoogleMapsLink(trimmed) ||
                               GoogleMapsLinkParser.looksLikeCoordinatePair(trimmed) {
                                resolveLink(trimmed)
                            }
                        }

                        if !queryText.isEmpty {
                            Button {
                                queryText = ""
                                selectedQuickCategory = nil
                                addressResults = []
                                poiResults = []
                                linkResolveError = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .shMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.tr("清除搜尋字詞", "Clear Search", "クリア"))
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, queryText.isEmpty ? 12 : 2)
                    .frame(minHeight: SHLayout.minTouchTarget)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isSearchFieldFocused ? Color.blue.opacity(0.55) : Color.primary.opacity(0.08),
                                lineWidth: isSearchFieldFocused ? 1.2 : 0.6
                            )
                    )

                    if isSearchFieldFocused {
                        Button {
                            isSearchFieldFocused = false
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        } label: {
                            Text(theme.tr("取消", "Cancel", "完了"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color.blue)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(minHeight: SHLayout.minTouchTarget)
                                .padding(.horizontal, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("收起鍵盤", "Dismiss Keyboard", "キーボードを閉じる"))
                    }
                }
                .padding(.horizontal)

                if GoogleMapsLinkParser.containsGoogleMapsLink(queryText) ||
                   GoogleMapsLinkParser.looksLikeCoordinatePair(queryText) {
                    Button {
                        resolveLink(queryText.trimmingCharacters(in: .whitespacesAndNewlines))
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "link.circle.fill")
                            Text(theme.tr("解析地圖連結並加入停靠點", "Resolve Map Link & Add Stop", "リンクを解析して追加"))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                }

                if let err = linkResolveError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }

                // 1-Tap Quick Category Chips
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(quickCategories, id: \.zhTitle) { cat in
                            let isSelected = (selectedQuickCategory == cat.zhTitle)
                            Button {
                                isSearchFieldFocused = false
                                selectedQuickCategory = cat.zhTitle
                                queryText = cat.keyword
                                expandSheetToLargeIfNeeded()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: cat.symbol)
                                        .font(.caption.bold())
                                        .foregroundStyle(isSelected ? Color.white : cat.color)
                                    Text(theme.tr(cat.zhTitle, cat.enTitle, cat.jaTitle))
                                        .font(.caption.weight(.semibold))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    isSelected ? cat.color : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal)
                }
                .scrollIndicators(.hidden)

                List {
                    if isSearching {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(theme.tr("搜尋離線圖資中...", "Searching offline map...", "オフライン地図を検索中..."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !poiResults.isEmpty {
                        Section(theme.tr("沿途與附近地標", "Nearby Places", "周辺スポット")) {
                            ForEach(poiResults) { poi in
                                let displayTitle = poi.branchName.isEmpty ? poi.name : "\(poi.name)（\(poi.branchName)）"
                                stopCandidateRow(
                                    icon: "mappin.circle.fill",
                                    iconColor: .orange,
                                    title: displayTitle,
                                    subtitle: poi.address,
                                    distanceMeters: poi.distanceMeters,
                                    coordinate: poi.coordinate,
                                    destinationHint: poi.destinationHint
                                )
                            }
                        }
                    }

                    if !addressResults.isEmpty {
                        Section(theme.tr("台灣門牌地址", "Taiwan Addresses", "住所")) {
                            ForEach(addressResults) { addr in
                                stopCandidateRow(
                                    icon: "building.2.fill",
                                    iconColor: .blue,
                                    title: addr.fullAddress,
                                    subtitle: "\(addr.county)\(addr.town) \(addr.road)",
                                    distanceMeters: nil,
                                    coordinate: addr.coordinate,
                                    destinationHint: addr.destinationHint
                                )
                            }
                        }
                    }

                    let trimmedQuery = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isLinkInput = GoogleMapsLinkParser.containsGoogleMapsLink(trimmedQuery) ||
                        GoogleMapsLinkParser.looksLikeCoordinatePair(trimmedQuery)
                    if !trimmedQuery.isEmpty && !isSearching && !isLinkInput && poiResults.isEmpty && addressResults.isEmpty {
                        ContentUnavailableView {
                            Label(
                                theme.tr("離線圖資查無相符停靠點", "No Offline Matches Found", "一致する経由地が見つかりません"),
                                systemImage: "magnifyingglass"
                            )
                        } description: {
                            Text(theme.tr(
                                "可改試路名關鍵字，或切換至 Google 地圖搜尋店家。",
                                "Try a road name or switch to Google Maps search.",
                                "キーワードを変えるか Google マップで検索してください。"
                            ))
                        } actions: {
                            Button(theme.tr("改用 Google 地圖搜尋", "Search on Google Maps", "Google マップで検索")) {
                                isSearchFieldFocused = false
                                searchEngine = .googleMaps
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    if trimmedQuery.isEmpty && !favoriteModels.isEmpty {
                        Section(theme.tr("常用收藏", "Saved Places", "お気に入り")) {
                            ForEach(favoriteModels.prefix(12)) { fav in
                                stopCandidateRow(
                                    icon: "star.fill",
                                    iconColor: .yellow,
                                    title: fav.title,
                                    subtitle: fav.subtitle,
                                    distanceMeters: nil,
                                    coordinate: CLLocationCoordinate2D(latitude: fav.latitude, longitude: fav.longitude),
                                    destinationHint: SHDestinationHint.parse(fromAddress: fav.subtitle, preferRightSide: true)
                                )
                            }
                        }
                    } else if trimmedQuery.isEmpty && favoriteModels.isEmpty {
                        ContentUnavailableView(
                            theme.tr("搜尋或挑選沿途停靠點", "Search or Pick a Stop", "経由地を検索または選択"),
                            systemImage: "plus.circle.dashed",
                            description: Text(theme.tr(
                                "輸入地址、店名、貼上 Google 地圖連結，或直接點選上方快捷分類。",
                                "Enter an address, place, map link, or tap a quick category above.",
                                "住所・スポット・リンクを入力するか、上のカテゴリを選択してください。"
                            ))
                        )
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.interactively)
                }
            }
            .padding(.top, 8)
            .navigationTitle(theme.tr("新增停靠點", "Add Stop", "経由地を追加"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        isSearchFieldFocused = false
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        dismiss()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.subheadline.weight(.semibold))
                            Text(theme.tr("返回", "Back", "戻る"))
                        }
                    }
                    .accessibilityLabel(theme.tr("返回編輯停靠點", "Back to Edit Stops", "経由地編集に戻る"))
                }
            }
            .onChange(of: searchEngine) { _, newEngine in
                if newEngine == .googleMaps {
                    isSearchFieldFocused = false
                    expandSheetToLargeIfNeeded()
                }
            }
            .onChange(of: isSearchFieldFocused) { _, focused in
                if focused {
                    expandSheetToLargeIfNeeded()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                if searchEngine == .googleMaps {
                    expandSheetToLargeIfNeeded()
                }
            }
            .task(id: queryText) {
                await performDebouncedSearch(queryText)
            }
        }
        .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
        .preferredColorScheme(theme.effectiveDarkMapMode ? .dark : .light)
    }

    @ViewBuilder
    private func stopCandidateRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String,
        distanceMeters: Double?,
        coordinate: CLLocationCoordinate2D,
        destinationHint: SHDestinationHint? = nil
    ) -> some View {
        Button {
            onSelectStop(title, subtitle, coordinate, destinationHint)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(iconColor)
                    .frame(width: 28, height: 28)
                    .background(iconColor.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let d = distanceMeters {
                    Text(formatMeters(d))
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "plus.circle.fill")
                    .font(.body)
                    .foregroundStyle(Color.blue)
            }
            .frame(minHeight: SHLayout.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.tr("加入停靠點：\(title)", "Add stop: \(title)", "経由地に追加：\(title)"))
    }

    private func expandSheetToLargeIfNeeded() {
        guard let binding = selectedDetent, binding.wrappedValue != .large else { return }
        binding.wrappedValue = .large
    }

    private func resolveLink(_ raw: String) {
        linkResolveError = nil
        Task {
            if let res = await GoogleMapsLinkParser.resolveSharedInput(raw) {
                let addr = String(format: "%.5f, %.5f", res.coordinate.latitude, res.coordinate.longitude)
                let hint = SHDestinationHint.parse(fromAddress: res.title, preferRightSide: true)
                onSelectStop(res.title, addr, res.coordinate, hint)
            } else {
                linkResolveError = theme.tr(
                    "無法解析連結座標，請確認網路連線或貼上完整座標。",
                    "Could not resolve coordinates from this link.",
                    "リンクから座標を取得できませんでした。"
                )
            }
        }
    }

    private func performDebouncedSearch(_ raw: String) async {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !GoogleMapsLinkParser.containsGoogleMapsLink(trimmed),
              !GoogleMapsLinkParser.looksLikeCoordinatePair(trimmed) else {
            addressResults = []
            poiResults = []
            isSearching = false
            return
        }
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        isSearching = true
        async let pois = ShioriMapEngine.shared.searchPoi(keyword: trimmed, near: searchCenter, radiusMeters: 15_000, limit: 15)
        async let addrs = ShioriMapEngine.shared.searchAddress(trimmed, limit: 10)
        let (pRes, aRes) = await (pois, addrs)
        guard !Task.isCancelled else { return }
        poiResults = pRes
        addressResults = aRes
        isSearching = false
    }

    private func formatMeters(_ m: Double) -> String {
        if m >= 1000.0 {
            return String(format: "%.1f km", m / 1000.0)
        }
        return "\(Int(m.rounded())) m"
    }
}

// MARK: - Unified Standalone Draft/Sheet Fallback (Zero "Add Stop vs Extend Route" Split)

public struct WaypointManagerSheetView: View {
    public struct DraftBindings {
        public let waypoints: Binding<[SHRouteWaypoint]>
        public let destinationTitle: Binding<String>
        public let destinationAddress: Binding<String>
        public let destinationCoordinate: Binding<CLLocationCoordinate2D>
        public let destinationHint: Binding<SHDestinationHint?>?
        public let onRouteChanged: () async -> Void

        public init(
            waypoints: Binding<[SHRouteWaypoint]>,
            destinationTitle: Binding<String>,
            destinationAddress: Binding<String>,
            destinationCoordinate: Binding<CLLocationCoordinate2D>,
            destinationHint: Binding<SHDestinationHint?>? = nil,
            onRouteChanged: @escaping () async -> Void
        ) {
            self.waypoints = waypoints
            self.destinationTitle = destinationTitle
            self.destinationAddress = destinationAddress
            self.destinationCoordinate = destinationCoordinate
            self.destinationHint = destinationHint
            self.onRouteChanged = onRouteChanged
        }
    }

    @Bindable public var nav: NavSessionController
    public let theme: ThemeManager
    private let draft: DraftBindings?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var editableStops: [SHRouteWaypoint] = []
    @State private var showingAddStopSheet: Bool = false
    @State private var addStopSheetDetent: PresentationDetent = .medium
    @State private var isUpdatingRoute: Bool = false
    @State private var pendingCommitTask: Task<Void, Never>?

    public init(nav: NavSessionController, theme: ThemeManager, draft: DraftBindings? = nil) {
        self.nav = nav
        self.theme = theme
        self.draft = draft
    }

    public var body: some View {
        NavigationStack {
            List {
                // Dedicated locked Origin section so draggable stops can NEVER move above Origin
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "location.circle.fill")
                            .foregroundStyle(Color.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.tr("你的位置", "My Location", "現在地"))
                                .font(.subheadline.weight(.semibold))
                            Text(nav.currentRoadName.isEmpty ? theme.tr("定位中...", "Locating...", "測位中...") : nav.currentRoadName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .deleteDisabled(true)
                    .moveDisabled(true)
                } header: {
                    Text(theme.tr("起點", "Start", "出発地"))
                }

                Section {
                    ForEach(Array(editableStops.enumerated()), id: \.element.id) { idx, stop in
                        let isFinal = (idx == editableStops.count - 1)
                        let letters = ["A", "B", "C", "D", "E", "F", "G", "H", "I", "J"]
                        let label = idx < letters.count ? letters[idx] : "\(idx + 1)"
                        HStack(spacing: 10) {
                            Text(label)
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(isFinal ? Color.white : Color.primary)
                                .frame(width: 24, height: 24)
                                .background(isFinal ? Color.red : Color.secondary.opacity(0.18), in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(stop.name)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    if isFinal {
                                        Text(theme.tr("終點", "Dest", "目的地"))
                                            .font(.caption2.bold())
                                            .foregroundStyle(.red)
                                    }
                                }
                                if !stop.address.isEmpty && stop.address != stop.name {
                                    Text(stop.address)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if editableStops.count > 1 {
                                Button {
                                    editableStops.removeAll(where: { $0.id == stop.id })
                                    commitStops()
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 18))
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.trailing, 8)
                                .accessibilityLabel(theme.tr("移除 \(stop.name)", "Remove \(stop.name)", "\(stop.name) を削除"))
                            }
                        }
                        .deleteDisabled(true)
                    }
                    .onMove { src, dst in
                        editableStops.move(fromOffsets: src, toOffset: dst)
                        commitStops()
                    }
                } header: {
                    HStack {
                        Text(theme.tr("拖曳 ≡ 自由調整中途點與終點順序", "Drag ≡ to reorder stops & destination", "≡ をドラッグして順番を変更"))
                        Spacer()
                        if isUpdatingRoute {
                            ProgressView().scaleEffect(0.75)
                        }
                    }
                }

                Section {
                    Button {
                        addStopSheetDetent = .medium
                        showingAddStopSheet = true
                    } label: {
                        Label(theme.tr("新增停靠點", "Add Stop", "経由地を追加"), systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(theme.tr("編輯停靠點", "Edit Stops", "経由地を編集"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("完成", "Done", "完了")) { dismiss() }
                }
            }
            .onAppear {
                loadInitialStops()
            }
            .onDisappear {
                pendingCommitTask?.cancel()
            }
            .sheet(isPresented: $showingAddStopSheet) {
                AddRouteStopPickerSheet(
                    nav: nav,
                    theme: theme,
                    searchCenter: editableStops.last?.coordinate ?? nav.currentCoordinate,
                    selectedDetent: $addStopSheetDetent,
                    onSelectStop: { title, address, coord, hint in
                        showingAddStopSheet = false
                        let resolvedHint = hint ?? SHDestinationHint.parse(fromAddress: address, preferRightSide: true)
                        let wp = SHRouteWaypoint(
                            name: title,
                            address: address,
                            coordinate: coord,
                            destinationHint: resolvedHint
                        )
                        if editableStops.isEmpty {
                            editableStops.append(wp)
                        } else {
                            editableStops.insert(wp, at: editableStops.count - 1)
                        }
                        commitStops()
                    }
                )
                .presentationDetents([.medium, .large], selection: $addStopSheetDetent)
                .presentationDragIndicator(.visible)
            }
        }
        .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
        .preferredColorScheme(theme.effectiveDarkMapMode ? .dark : .light)
    }

    private func loadInitialStops() {
        if let d = draft {
            let finalStop = SHRouteWaypoint(
                name: d.destinationTitle.wrappedValue,
                address: d.destinationAddress.wrappedValue,
                coordinate: d.destinationCoordinate.wrappedValue,
                destinationHint: d.destinationHint?.wrappedValue
            )
            editableStops = d.waypoints.wrappedValue + [finalStop]
        } else {
            editableStops = nav.orderedStops
        }
    }

    private func commitStops() {
        let snapshot = editableStops
        guard let last = snapshot.last else { return }
        pendingCommitTask?.cancel()
        pendingCommitTask = Task { @MainActor in
            isUpdatingRoute = true
            if let d = draft {
                d.waypoints.wrappedValue = Array(snapshot.dropLast())
                d.destinationTitle.wrappedValue = last.name
                d.destinationAddress.wrappedValue = last.address
                d.destinationCoordinate.wrappedValue = last.coordinate
                d.destinationHint?.wrappedValue = last.effectiveDestinationHint
                await d.onRouteChanged()
            } else {
                await nav.applyOrderedStops(snapshot)
            }
            if !Task.isCancelled {
                isUpdatingRoute = false
            }
        }
    }
}
