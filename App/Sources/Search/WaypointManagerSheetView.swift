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

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var editableStops: [SHRouteWaypoint] = []
    @State private var isUpdatingRoute: Bool = false
    @State private var showingAddStopSheet: Bool = false
    @State private var addStopSheetDetent: PresentationDetent = .medium
    @State private var pendingRecalcTask: Task<Void, Never>?

    public init(
        nav: NavSessionController,
        theme: ThemeManager,
        onDone: @escaping () -> Void
    ) {
        self.nav = nav
        self.theme = theme
        self.onDone = onDone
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
        let durSec = nav.activeRoute?.expectedTravelTimeSeconds ?? nav.remainingDurationSeconds
        let distM = nav.activeRoute?.totalDistanceMeters ?? nav.remainingDistanceMeters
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
        let distStr = distM >= 1000.0
            ? String(format: "%.1f km", distM / 1000.0)
            : "\(max(10, Int((distM / 10.0).rounded() * 10))) m"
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
            let hMargin = SHLayout.hudHorizontalMargin(isLandscape: isLandscape, viewportWidth: geo.size.width)
            let topMargin = SHLayout.hudTopMargin(isLandscape: isLandscape)
            let bottomMargin = SHLayout.hudBottomMargin(isLandscape: isLandscape, bottomSafeInset: geo.safeAreaInsets.bottom)

            if isLandscape {
                let usableW = max(320, geo.size.width - hMargin * 2)
                let sidebarWidth = SHLayout.landscapePreviewSidebarWidth(usableWidth: usableW)
                let maxCardH = max(220, geo.size.height - 16)
                let maxListH = max(56, maxCardH - 210)
                HStack(alignment: .bottom, spacing: 10) {
                    topItineraryCard(compact: true, maxListHeight: maxListH, maxCardHeight: maxCardH)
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
                let portraitMaxW: CGFloat = SHLayout.isRegularCanvas(viewport: geo.size, horizontalSizeClass: horizontalSizeClass)
                    ? SHLayout.portraitMaxFloatingWidth
                    : .infinity
                let maxCardH = max(260, geo.size.height - topMargin - bottomMargin - 76)
                let maxListH = max(72, min(240, maxCardH - 240))
                VStack(spacing: 0) {
                    topItineraryCard(compact: false, maxListHeight: maxListH, maxCardHeight: maxCardH)
                        .frame(maxWidth: portraitMaxW, maxHeight: maxCardH, alignment: .top)
                        .padding(.horizontal, hMargin)
                        .padding(.top, topMargin)

                    Spacer(minLength: 24)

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
        .onAppear {
            syncEditableStopsFromNav()
            nav.fitEntirePreviewRoute(allowDuringActiveNav: true)
        }
        .onChange(of: stopSyncFingerprint) { _, _ in
            if !isUpdatingRoute {
                syncEditableStopsFromNav()
            }
        }
        .onDisappear {
            pendingRecalcTask?.cancel()
        }
        .sheet(isPresented: $showingAddStopSheet) {
            AddRouteStopPickerSheet(
                nav: nav,
                theme: theme,
                searchCenter: searchAnchorCoordinate(),
                selectedDetent: $addStopSheetDetent,
                onSelectStop: { title, address, coord in
                    showingAddStopSheet = false
                    insertNewStop(title: title, address: address, coordinate: coord)
                }
            )
            .presentationDetents([.medium, .large], selection: $addStopSheetDetent)
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Floating Top Apple Maps Liquid Glass Itinerary Card

    private func topItineraryCard(compact: Bool, maxListHeight: CGFloat, maxCardHeight: CGFloat) -> some View {
        let estimatedRowHeight: CGFloat = compact ? 52 : 58
        let listHeight: CGFloat = min(CGFloat(max(1, editableStops.count)) * estimatedRowHeight + 6, maxListHeight)
        let outerRadius = SHLayout.primaryCardRadius(compact: compact)
        let hPad: CGFloat = compact ? 12 : 14
        let innerRadius = SHLayout.concentricRadius(outer: outerRadius, padding: hPad, minRadius: 10)

        return VStack(spacing: compact ? 7 : 10) {
            // 1. Minimal Header Bar
            HStack(spacing: 8) {
                Button {
                    onDone()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 34, height: 34)
                        .background(Color.secondary.opacity(0.14), in: Circle())
                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("返回", "Back", "戻る"))

                Text(theme.tr("編輯停靠點與順序", "Edit Stops", "経由地・ルート編集"))
                    .font(.headline)
                    .foregroundStyle(.primary)

                Spacer()

                if editableStops.count > 1 {
                    Button {
                        clearIntermediateStops()
                    } label: {
                        Text(theme.tr("僅留終點", "Clear Stops", "経由地削除"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr(
                        "清除中途停靠點，僅留終點",
                        "Clear intermediate stops and keep destination only",
                        "経由地を削除して目的地のみ残す"
                    ))
                }
            }

            // 2. Locked Origin Row
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.blue.opacity(0.20))
                        .frame(width: 24, height: 24)
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                }
                Text(originLabel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(theme.tr("起點", "Start", "出発"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: innerRadius, style: .continuous))

            // 3. Unified Freely-Draggable Stop + Final Destination List (Google Maps Style!)
            List {
                ForEach(Array(editableStops.enumerated()), id: \.element.id) { idx, stop in
                    let isFinalDest = (idx == editableStops.count - 1)
                    HStack(spacing: 10) {
                        stopBadge(index: idx, isFinalDestination: isFinalDest)

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(stop.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if isFinalDest {
                                    Text(theme.tr("終點", "Dest", "目的地"))
                                        .font(.system(size: SHLayout.minReadableFontPt, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.red.opacity(0.15), in: Capsule())
                                        .foregroundStyle(Color.red)
                                }
                            }
                            if !stop.address.isEmpty && stop.address != stop.name {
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
                                    .font(.system(size: 18))
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 6)
                            .accessibilityLabel(theme.tr("移除 \(stop.name)", "Remove \(stop.name)", "\(stop.name) を削除"))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: innerRadius, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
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
                HStack(spacing: 10) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.blue)
                    Text(theme.tr("新增停靠點", "Add Stop", "経由地を追加"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.blue)
                    Spacer()
                    Text(theme.tr("可拖曳 ≡ 調整順序", "Drag ≡ to reorder", "≡ で順番変更"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: SHLayout.minTouchTarget)
                .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: innerRadius, style: .continuous))
            }
            .buttonStyle(.plain)

            // 5. Bottom Summary + Done CTA (Google Maps Footer)
            HStack(spacing: 10) {
                if isUpdatingRoute || nav.isRecalculatingPreview {
                    ProgressView()
                        .scaleEffect(0.75)
                }
                Text(totalSummaryText)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 6)

                Button {
                    onDone()
                } label: {
                    Text(theme.tr("完成", "Done", "完了"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .background(Color.blue, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, hPad)
        .padding(.vertical, compact ? 10 : 13)
        .frame(maxHeight: maxCardHeight, alignment: .top)
        .shAppleMapsSheetGlass(theme, cornerRadius: outerRadius)
    }

    @ViewBuilder
    private func stopBadge(index: Int, isFinalDestination: Bool) -> some View {
        let letters = ["A", "B", "C", "D", "E", "F", "G", "H", "I", "J"]
        let label = index < letters.count ? letters[index] : "\(index + 1)"
        ZStack {
            Circle()
                .fill(isFinalDestination ? Color.red : Color.primary.opacity(0.14))
                .frame(width: 24, height: 24)
            Text(label)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(isFinalDestination ? Color.white : Color.primary)
        }
    }

    // MARK: - Stop Mutations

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

    private func insertNewStop(title: String, address: String, coordinate: CLLocationCoordinate2D) {
        let newStop = SHRouteWaypoint(name: title, address: address, coordinate: coordinate)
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
            isUpdatingRoute = false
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
}

// MARK: - Compact Half-Sheet Stop Picker (Unified Search + Quick Categories + 1-Tap Favorites)

public struct AddRouteStopPickerSheet: View {
    public let nav: NavSessionController
    public let theme: ThemeManager
    public let searchCenter: CLLocationCoordinate2D
    public var selectedDetent: Binding<PresentationDetent>?
    public var onSelectStop: (_ title: String, _ address: String, _ coordinate: CLLocationCoordinate2D) -> Void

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
        onSelectStop: @escaping (_ title: String, _ address: String, _ coordinate: CLLocationCoordinate2D) -> Void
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
                            onSelectStop(title, addr, coord)
                        }
                    )
                    .padding(.horizontal, 12)
                } else {
                // Clean Apple Maps search field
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
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickCategories, id: \.zhTitle) { cat in
                            let isSelected = (selectedQuickCategory == cat.zhTitle)
                            Button {
                                selectedQuickCategory = cat.zhTitle
                                queryText = cat.keyword
                                selectedDetent?.wrappedValue = .large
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
                                    coordinate: poi.coordinate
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
                                    coordinate: addr.coordinate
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
                                    coordinate: CLLocationCoordinate2D(latitude: fav.latitude, longitude: fav.longitude)
                                )
                            }
                        }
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
                    Button(theme.tr("取消", "Cancel", "キャンセル")) { dismiss() }
                }
            }
            .onChange(of: searchEngine) { _, newEngine in
                if newEngine == .googleMaps {
                    isSearchFieldFocused = false
                    selectedDetent?.wrappedValue = .large
                }
            }
            .onChange(of: isSearchFieldFocused) { _, focused in
                if focused {
                    selectedDetent?.wrappedValue = .large
                }
            }
            .task(id: queryText) {
                await performDebouncedSearch(queryText)
            }
        }
    }

    @ViewBuilder
    private func stopCandidateRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String,
        distanceMeters: Double?,
        coordinate: CLLocationCoordinate2D
    ) -> some View {
        Button {
            onSelectStop(title, subtitle, coordinate)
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

    private func resolveLink(_ raw: String) {
        linkResolveError = nil
        Task {
            if let res = await GoogleMapsLinkParser.resolveSharedInput(raw) {
                let addr = String(format: "%.5f, %.5f", res.coordinate.latitude, res.coordinate.longitude)
                onSelectStop(res.title, addr, res.coordinate)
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
        public let onRouteChanged: () async -> Void

        public init(
            waypoints: Binding<[SHRouteWaypoint]>,
            destinationTitle: Binding<String>,
            destinationAddress: Binding<String>,
            destinationCoordinate: Binding<CLLocationCoordinate2D>,
            onRouteChanged: @escaping () async -> Void
        ) {
            self.waypoints = waypoints
            self.destinationTitle = destinationTitle
            self.destinationAddress = destinationAddress
            self.destinationCoordinate = destinationCoordinate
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
                    onSelectStop: { title, address, coord in
                        showingAddStopSheet = false
                        let wp = SHRouteWaypoint(name: title, address: address, coordinate: coord)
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
    }

    private func loadInitialStops() {
        if let d = draft {
            let finalStop = SHRouteWaypoint(
                name: d.destinationTitle.wrappedValue,
                address: d.destinationAddress.wrappedValue,
                coordinate: d.destinationCoordinate.wrappedValue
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
