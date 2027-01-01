import SwiftUI
import SwiftData
import CoreLocation
import UIKit
import ShioriMapCoreSwift

/// Preserves `DualSearchSheetView` search session state across forward transitions
/// (e.g., Search -> Route Preview / Parking -> Back) without triggering parent SwiftUI re-renders.
public struct SHSearchSessionSnapshot: Equatable, Sendable {
    public var activeTab: DualSearchSheetView.SearchTab
    public var subMode: DualSearchSheetView.OfflineSubMode
    public var queryText: String
    public var crossRoadA: String
    public var crossRoadB: String
    public var selectedFolderFilter: String
    public var lastGoogleSubmittedQuery: String
    public var lastGoogleSubmittedURL: URL?
    public var googleTabInitialLatitude: Double?
    public var googleTabInitialLongitude: Double?

    public var googleTabInitialCenter: CLLocationCoordinate2D? {
        guard let lat = googleTabInitialLatitude, let lon = googleTabInitialLongitude else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    public var prefersLargeDetentOnRestore: Bool {
        if activeTab == .embeddedGoogle { return true }
        if subMode == .intersection { return true }
        if !queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if !crossRoadA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if !crossRoadB.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    public init(
        activeTab: DualSearchSheetView.SearchTab = .offlineTaiwan,
        subMode: DualSearchSheetView.OfflineSubMode = .all,
        queryText: String = "",
        crossRoadA: String = "",
        crossRoadB: String = "",
        selectedFolderFilter: String = "全部",
        lastGoogleSubmittedQuery: String = "",
        lastGoogleSubmittedURL: URL? = nil,
        googleTabInitialCenter: CLLocationCoordinate2D? = nil
    ) {
        self.activeTab = activeTab
        self.subMode = subMode
        self.queryText = queryText
        self.crossRoadA = crossRoadA
        self.crossRoadB = crossRoadB
        self.selectedFolderFilter = selectedFolderFilter
        self.lastGoogleSubmittedQuery = lastGoogleSubmittedQuery
        self.lastGoogleSubmittedURL = lastGoogleSubmittedURL
        self.googleTabInitialLatitude = googleTabInitialCenter?.latitude
        self.googleTabInitialLongitude = googleTabInitialCenter?.longitude
    }
}

/// Non-reactive reference box so `DualSearchSheetView` continuously publishes its latest
/// `SHSearchSessionSnapshot` to `RootNavigationShellView` with zero parent body re-evaluation.
@MainActor
public final class SHSearchSessionBox {
    public var snapshot: SHSearchSessionSnapshot

    public init(snapshot: SHSearchSessionSnapshot = SHSearchSessionSnapshot()) {
        self.snapshot = snapshot
    }
}

/// New Req #4: Address-First Dual-Engine Place Search, Recent Search History,
/// Folder-Organized & Renamable Favorites (preserving original address), Built-In Vehicle Switcher,
/// and Compact Minimized Link-Paste Action.
public struct DualSearchSheetView: View {
    public enum SearchTab: String, CaseIterable, Identifiable, Equatable, Sendable {
        case offlineTaiwan = "離線搜尋"
        case embeddedGoogle = "Google 地圖"
        public var id: String { rawValue }
        public func localizedTitle(_ lang: SHAppLanguage) -> String {
            switch lang {
            case .traditionalChinese: return rawValue
            case .english:
                switch self {
                case .offlineTaiwan: return "Offline"
                case .embeddedGoogle: return "Google Maps"
                }
            case .japanese:
                switch self {
                case .offlineTaiwan: return "オフライン"
                case .embeddedGoogle: return "Google マップ"
                }
            }
        }
    }

    /// Req #113 (v1.0.62): Unified Apple Maps search structure — Address & POI combined into one instant `all` search!
    public enum OfflineSubMode: String, CaseIterable, Identifiable, Equatable, Sendable {
        case all = "搜尋"
        case favorites = "常用收藏"
        case intersection = "交叉路口"
        public var id: String { rawValue }
        public func localizedTitle(_ lang: SHAppLanguage) -> String {
            switch lang {
            case .traditionalChinese: return rawValue
            case .english:
                switch self {
                case .all: return "Search"
                case .favorites: return "Saved"
                case .intersection: return "Crossroad"
                }
            case .japanese:
                switch self {
                case .all: return "検索"
                case .favorites: return "保存済"
                case .intersection: return "交差点"
                }
            }
        }
    }

    private struct OfflineQueryTrigger: Equatable {
        let activeTab: SearchTab
        let subMode: OfflineSubMode
        let queryText: String
        let crossRoadA: String
        let crossRoadB: String
    }

    @Bindable public var nav: NavSessionController
    public let theme: ThemeManager
    public let backup: BackupManager
    public var onOpenLiveStopEditor: (() -> Void)?
    public var onSelectPlaceDuringActiveNav: ((_ title: String, _ address: String, _ coordinate: CLLocationCoordinate2D, _ destinationHint: SHDestinationHint?) -> Void)?
    public var isParkingLayerVisible: Bool = false
    public var onOpenParking: (() -> Void)?
    public var onToggleParkingLayer: (() -> Void)?
    public var onRequestDismiss: (() -> Void)?
    public var onRequestCloseAll: (() -> Void)?
    public var onBack: (() -> Void)?
    public var onWillEnterRoutePreview: (() -> Void)?
    public var onOpenParkingNearPlace: ((_ title: String, _ coordinate: CLLocationCoordinate2D) -> Void)?
    public var onExpandDrawer: (() -> Void)?
    public var sessionBox: SHSearchSessionBox?

    private enum SearchFieldFocus: Hashable {
        case mainQuery
        case crossRoadA
        case crossRoadB
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.shInsideGlassDrawer) private var insideGlassDrawer
    @Environment(\.shRequestGlassDrawerDetent) private var requestGlassDrawerDetent
    @FocusState private var focusedField: SearchFieldFocus?

    @Query(
        sort: [SortDescriptor(\SHFavoritePlaceModel.createdAt, order: .reverse)],
        animation: .default
    )
    private var favoriteModels: [SHFavoritePlaceModel]

    @Query(
        sort: [SortDescriptor(\SHFavoriteFolderModel.createdAt, order: .forward)],
        animation: .default
    )
    private var folderModels: [SHFavoriteFolderModel]

    @Query(
        sort: [SortDescriptor(\SHRecentSearchModel.searchedAt, order: .reverse)],
        animation: .default
    )
    private var recentSearches: [SHRecentSearchModel]

    @State private var activeTab: SearchTab = .offlineTaiwan
    @State private var subMode: OfflineSubMode = .all
    @State private var queryText: String = ""
    @State private var crossRoadA: String = ""
    @State private var crossRoadB: String = ""
    @State private var lastGoogleSubmittedQuery: String = ""
    @State private var lastGoogleSubmittedURL: URL?
    @State private var googleTabInitialCenter: CLLocationCoordinate2D?

    // Minimized Link Paste Alert
    @State private var showingLinkPasteAlert: Bool = false
    @State private var sharedLinkInput: String = ""
    @State private var linkErrorBanner: String?

    @State private var addressResults: [SHAddressItem] = []
    @State private var poiResults: [SHPoiItem] = []
    @State private var intersectionResults: [SHIntersectionItem] = []
    @State private var isSearchingOffline: Bool = false

    // Favorites Folder & Rename State
    @State private var selectedFolderFilter: String = "全部"
    @State private var showingNewFolderAlert: Bool = false
    @State private var newFolderName: String = ""
    @State private var renamingFavorite: SHFavoritePlaceModel?
    @State private var renameDraftTitle: String = ""
    @State private var movingFavorite: SHFavoritePlaceModel?

    // Save-to-Favorite Sheet from Route Preview or Current Location (Req #61)
    @State private var showingSaveFavoriteSheet: Bool = false
    @State private var saveFavCustomName: String = ""
    @State private var saveFavFolder: String = "預設收藏"
    @State private var saveFavTargetAddress: String = ""
    @State private var saveFavTargetCoord: CLLocationCoordinate2D?

    // Multi-route comparison & ETA Weather preview
    @State private var selectedTitle: String?
    @State private var selectedAddress: String = ""
    @State private var selectedCoord: CLLocationCoordinate2D?
    @State private var selectedHint: SHDestinationHint?
    @State private var draftWaypoints: [SHRouteWaypoint] = []
    @State private var showingDraftStopsSheet: Bool = false
    @State private var routeAlternatives: [SHCalculatedRoute] = []
    @State private var previewWeather: SHDestinationWeatherSummary?
    @State private var isCalculatingRoutes: Bool = false
    @State private var isStartingNavigation: Bool = false

    public init(
        nav: NavSessionController,
        theme: ThemeManager,
        backup: BackupManager,
        initialSnapshot: SHSearchSessionSnapshot? = nil,
        sessionBox: SHSearchSessionBox? = nil,
        onOpenLiveStopEditor: (() -> Void)? = nil,
        onSelectPlaceDuringActiveNav: ((_ title: String, _ address: String, _ coordinate: CLLocationCoordinate2D, _ destinationHint: SHDestinationHint?) -> Void)? = nil,
        isParkingLayerVisible: Bool = false,
        onOpenParking: (() -> Void)? = nil,
        onToggleParkingLayer: (() -> Void)? = nil,
        onRequestDismiss: (() -> Void)? = nil,
        onRequestCloseAll: (() -> Void)? = nil,
        onBack: (() -> Void)? = nil,
        onWillEnterRoutePreview: (() -> Void)? = nil,
        onOpenParkingNearPlace: ((_ title: String, _ coordinate: CLLocationCoordinate2D) -> Void)? = nil,
        onExpandDrawer: (() -> Void)? = nil
    ) {
        self.nav = nav
        self.theme = theme
        self.backup = backup
        self.sessionBox = sessionBox
        self.onOpenLiveStopEditor = onOpenLiveStopEditor
        self.onSelectPlaceDuringActiveNav = onSelectPlaceDuringActiveNav
        self.isParkingLayerVisible = isParkingLayerVisible
        self.onOpenParking = onOpenParking
        self.onToggleParkingLayer = onToggleParkingLayer
        self.onRequestDismiss = onRequestDismiss
        self.onRequestCloseAll = onRequestCloseAll
        self.onBack = onBack
        self.onWillEnterRoutePreview = onWillEnterRoutePreview
        self.onOpenParkingNearPlace = onOpenParkingNearPlace
        self.onExpandDrawer = onExpandDrawer
        if let snap = initialSnapshot {
            self._activeTab = State(initialValue: snap.activeTab)
            self._subMode = State(initialValue: snap.subMode)
            self._queryText = State(initialValue: snap.queryText)
            self._crossRoadA = State(initialValue: snap.crossRoadA)
            self._crossRoadB = State(initialValue: snap.crossRoadB)
            self._selectedFolderFilter = State(initialValue: snap.selectedFolderFilter)
            self._lastGoogleSubmittedQuery = State(initialValue: snap.lastGoogleSubmittedQuery)
            self._lastGoogleSubmittedURL = State(initialValue: snap.lastGoogleSubmittedURL)
            self._googleTabInitialCenter = State(initialValue: snap.googleTabInitialCenter)
        }
    }

    @MainActor
    private static var activeWindowViewportSize: CGSize {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        if let windowSize = activeScene?.windows.first(where: { $0.isKeyWindow })?.bounds.size
            ?? activeScene?.windows.first?.bounds.size,
           windowSize.width > 0, windowSize.height > 0 {
            return windowSize
        }
        return activeScene?.screen.bounds.size ?? CGSize(width: 393, height: 852)
    }

    private func expandContainingDrawerIfNeeded() {
        if insideGlassDrawer {
            requestGlassDrawerDetent(.large)
        } else if let onExpandDrawer {
            onExpandDrawer()
        } else {
            requestGlassDrawerDetent(.large)
        }
    }

    private func dismissKeyboard() {
        focusedField = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func currentSessionSnapshot() -> SHSearchSessionSnapshot {
        SHSearchSessionSnapshot(
            activeTab: activeTab,
            subMode: subMode,
            queryText: queryText,
            crossRoadA: crossRoadA,
            crossRoadB: crossRoadB,
            selectedFolderFilter: selectedFolderFilter,
            lastGoogleSubmittedQuery: lastGoogleSubmittedQuery,
            lastGoogleSubmittedURL: lastGoogleSubmittedURL,
            googleTabInitialCenter: googleTabInitialCenter
        )
    }

    private func syncSessionBox() {
        sessionBox?.snapshot = currentSessionSnapshot()
    }

    private func closeSheet() {
        dismissKeyboard()
        if let onRequestDismiss {
            onRequestDismiss()
        } else {
            dismiss()
        }
    }

    private func closeAllFromToolbar() {
        dismissKeyboard()
        if let onRequestCloseAll {
            onRequestCloseAll()
        } else {
            closeSheet()
        }
    }

    private var currentQueryTrigger: OfflineQueryTrigger {
        OfflineQueryTrigger(
            activeTab: activeTab,
            subMode: subMode,
            queryText: queryText,
            crossRoadA: crossRoadA,
            crossRoadB: crossRoadB
        )
    }

    private var activeTabBinding: Binding<SearchTab> {
        Binding(
            get: { activeTab },
            set: { newTab in
                if newTab == .embeddedGoogle {
                    prepareSwitchToEmbeddedGoogle()
                }
                activeTab = newTab
            }
        )
    }

    private func syncIntersectionQueryToGoogleIfNeeded() {
        guard subMode == .intersection else { return }
        let roadA = crossRoadA.trimmingCharacters(in: .whitespacesAndNewlines)
        let roadB = crossRoadB.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [roadA, roadB].filter { !$0.isEmpty }.joined(separator: " ")
        if !combined.isEmpty {
            queryText = combined
        }
    }

    private func prepareSwitchToEmbeddedGoogle() {
        if googleTabInitialCenter == nil {
            googleTabInitialCenter = nav.currentCoordinate
        }
        syncIntersectionQueryToGoogleIfNeeded()
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == lastGoogleSubmittedQuery, lastGoogleSubmittedURL != nil {
            return
        }
        if GoogleMapsLinkParser.containsGoogleMapsLink(trimmed) ||
           GoogleMapsLinkParser.looksLikeCoordinatePair(trimmed) {
            // Let EmbeddedGoogleMapSearchView resolve links/coordinates via GoogleMapsLinkParser
            // without flashing a stale previous search URL in WKWebView.
            if lastGoogleSubmittedURL != nil {
                lastGoogleSubmittedURL = nil
            }
            return
        }
        if let searchURL = EmbeddedGoogleMapSearchView.makeSearchURL(
            query: trimmed,
            near: nav.currentCoordinate,
            languageCode: theme.appLanguage.googleMapsHlCode
        ) {
            lastGoogleSubmittedQuery = trimmed
            lastGoogleSubmittedURL = searchURL
        }
    }

    private func switchToEmbeddedGoogle() {
        dismissKeyboard()
        prepareSwitchToEmbeddedGoogle()
        activeTab = .embeddedGoogle
    }

    private func resolvePastedLinkAndPreview(_ raw: String) {
        linkErrorBanner = nil
        Task {
            if let res = await GoogleMapsLinkParser.resolveSharedInput(raw) {
                linkErrorBanner = nil
                sharedLinkInput = ""
                queryText = ""
                lastGoogleSubmittedQuery = ""
                lastGoogleSubmittedURL = nil
                await prepareRoutePreview(
                    title: res.title,
                    address: String(format: "%.5f, %.5f", res.coordinate.latitude, res.coordinate.longitude),
                    coordinate: res.coordinate,
                    destinationHint: SHDestinationHint.parse(fromAddress: res.title, preferRightSide: true)
                )
            } else {
                linkErrorBanner = theme.tr(
                    "無法從此連結解析座標，請確認網路連線正常並貼上完整的 Google 地圖連結或座標。",
                    "Could not resolve coordinates. Check your connection and paste a full Google Maps link or lat, lon."
                )
            }
        }
    }

    private var allFolderNames: [String] {
        var names = ["預設收藏"]
        for f in folderModels where !names.contains(f.name) {
            names.append(f.name)
        }
        for fav in favoriteModels where !fav.categoryTag.isEmpty && !names.contains(fav.categoryTag) {
            names.append(fav.categoryTag)
        }
        return names
    }

    private var filteredFavorites: [SHFavoritePlaceModel] {
        if selectedFolderFilter == "全部" {
            return favoriteModels
        }
        return favoriteModels.filter { fav in
            let folder = fav.categoryTag.isEmpty || fav.categoryTag == "收藏" ? "預設收藏" : fav.categoryTag
            return folder == selectedFolderFilter || fav.categoryTag == selectedFolderFilter
        }
    }

    public var body: some View {
        // Structural branch depends ONLY on keyboard-invariant metrics (`verticalSizeClass` and
        // window viewport bounds) — NO `GeometryReader` inside `NavigationStack` so iOS 26
        // `UINavigationBar` safe-area layout can never collapse or overlap the search field.
        let isLandscapeCompact = (verticalSizeClass == .compact)
        let windowViewport = Self.activeWindowViewportSize
        let isUltraShortPortrait = !isLandscapeCompact && SHLayout.isUltraShortPortrait(viewport: windowViewport)
        let foldHeaderIntoList = isLandscapeCompact || isUltraShortPortrait
        let compactChrome = foldHeaderIntoList || SHLayout.isShortPortrait(viewport: windowViewport)

        NavigationStack {
            Group {
                if let destTitle = selectedTitle, let destCoord = selectedCoord {
                    routeComparisonPanel(
                        title: destTitle,
                        address: selectedAddress,
                        destination: destCoord,
                        isCompactHeight: compactChrome
                    )
                } else if foldHeaderIntoList && activeTab == .offlineTaiwan {
                    // Landscape side drawer or ultra-short outer display: fold the entire header (engine picker,
                    // search field, sub-mode pills, parking strip) INTO the List so the full drawer scrolls smoothly!
                    offlineSearchContent(foldHeaderIntoList: true, compactChrome: true)
                } else {
                    VStack(spacing: compactChrome ? 5 : 10) {
                        searchEngineSegmentedPicker(compact: compactChrome)

                        switch activeTab {
                        case .offlineTaiwan:
                            offlineSearchContent(foldHeaderIntoList: false, compactChrome: compactChrome)
                        case .embeddedGoogle:
                            EmbeddedGoogleMapSearchView(
                                initialCenter: googleTabInitialCenter ?? CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468),
                                theme: theme,
                                searchInput: $queryText,
                                lastSubmittedQuery: $lastGoogleSubmittedQuery,
                                lastSubmittedURL: $lastGoogleSubmittedURL,
                                confirmButtonTitle: (nav.driveMode == .activeNavigation || nav.driveMode == .routePreview)
                                    ? theme.tr("選擇此地點", "Select Place", "この地点を選択")
                                    : nil,
                                onSelectDestination: { title, coord in
                                    Task {
                                        await prepareRoutePreview(
                                            title: title,
                                            address: String(format: "%.5f, %.5f", coord.latitude, coord.longitude),
                                            coordinate: coord,
                                            destinationHint: SHDestinationHint.parse(fromAddress: title, preferRightSide: true)
                                        )
                                    }
                                }
                            )
                            .padding(.horizontal, compactChrome ? 10 : 16)
                            .padding(.bottom, compactChrome ? 6 : 0)
                        }
                    }
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .shDrawerNavigationBackground(managesScrollBottomInset: true)
            .navigationTitle(selectedCoord == nil
                ? theme.tr("搜尋", "Search", "検索")
                : theme.tr("規劃路線", "Directions", "ルート"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selectedCoord != nil {
                        Button {
                            selectedCoord = nil
                            selectedTitle = nil
                            selectedAddress = ""
                            selectedHint = nil
                            draftWaypoints = []
                            routeAlternatives = []
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                    .font(.subheadline.weight(.semibold))
                                Text(theme.tr("返回", "Back", "戻る"))
                            }
                        }
                    } else if let onBack {
                        Button {
                            dismissKeyboard()
                            onBack()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                    .font(.subheadline.weight(.semibold))
                                Text(theme.tr("返回", "Back", "戻る"))
                            }
                        }
                    } else {
                        Button(theme.tr("關閉", "Done", "閉じる")) {
                            closeAllFromToolbar()
                        }
                        .bold()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    // Req #113 (v1.0.62): Compact 1-tap Apple-style Vehicle Switcher right in the navigation bar
                    // (frees 48pt of vertical chrome above the search field while remaining always reachable!)
                    Menu {
                        ForEach(SHVehicleMode.allCases) { mode in
                            Button {
                                nav.setVehicleMode(mode)
                                if let t = selectedTitle, let c = selectedCoord {
                                    Task {
                                        await prepareRoutePreview(
                                            title: t,
                                            address: selectedAddress,
                                            coordinate: c,
                                            recordHistory: false,
                                            preserveDraftWaypoints: true,
                                            destinationHint: selectedHint
                                        )
                                    }
                                }
                            } label: {
                                Label(
                                    mode.localizedName(theme.appLanguage),
                                    systemImage: nav.preferences.vehicle == mode ? "checkmark" : mode.sfSymbolName
                                )
                            }
                        }
                    } label: {
                        #if compiler(>=6.2)
                        if #available(iOS 26.0, *) {
                            // iOS 26 toolbar items already sit inside a native Liquid Glass capsule — avoid double nesting!
                            HStack(spacing: 4) {
                                Image(systemName: nav.preferences.vehicle.sfSymbolName)
                                    .font(.caption.weight(.semibold))
                                Text(nav.preferences.vehicle.localizedName(theme.appLanguage))
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 4)
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: nav.preferences.vehicle.sfSymbolName)
                                    .font(.caption.weight(.semibold))
                                Text(nav.preferences.vehicle.localizedName(theme.appLanguage))
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                        }
                        #else
                        HStack(spacing: 4) {
                            Image(systemName: nav.preferences.vehicle.sfSymbolName)
                                .font(.caption.weight(.semibold))
                            Text(nav.preferences.vehicle.localizedName(theme.appLanguage))
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        #endif
                    }
                    .accessibilityLabel(theme.tr(
                        "切換車種：\(nav.preferences.vehicle.localizedName(theme.appLanguage))",
                        "Vehicle Mode: \(nav.preferences.vehicle.localizedName(theme.appLanguage))",
                        "車種を切替：\(nav.preferences.vehicle.localizedName(theme.appLanguage))"
                    ))
                }
            }
            .onChange(of: focusedField) { _, newFocus in
                if newFocus != nil {
                    expandContainingDrawerIfNeeded()
                }
            }
            .onChange(of: subMode) { _, newMode in
                if newMode == .favorites {
                    dismissKeyboard()
                }
            }
            .onChange(of: activeTab) { _, newTab in
                if newTab == .embeddedGoogle {
                    prepareSwitchToEmbeddedGoogle()
                    expandContainingDrawerIfNeeded()
                }
            }
            .onChange(of: queryText) { oldVal, newVal in
                if oldVal.isEmpty && !newVal.isEmpty {
                    expandContainingDrawerIfNeeded()
                }
            }
            .onChange(of: crossRoadA) { oldVal, newVal in
                if oldVal.isEmpty && !newVal.isEmpty {
                    expandContainingDrawerIfNeeded()
                }
            }
            .onChange(of: crossRoadB) { oldVal, newVal in
                if oldVal.isEmpty && !newVal.isEmpty {
                    expandContainingDrawerIfNeeded()
                }
            }
            .onAppear {
                syncSessionBox()
            }
            .onChange(of: currentSessionSnapshot()) { _, newSnap in
                sessionBox?.snapshot = newSnap
            }
            .task(id: currentQueryTrigger) {
                await performDebouncedOfflineQuery(trigger: currentQueryTrigger)
            }
            .alert(theme.tr("貼上 Google Maps／LINE 連結", "Paste Google Maps / LINE Link"), isPresented: $showingLinkPasteAlert) {
                TextField("https://maps.app.goo.gl/...", text: $sharedLinkInput)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .writingToolsBehavior(.disabled)
                Button(theme.tr("解析導航", "Resolve")) {
                    let raw = sharedLinkInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !raw.isEmpty else { return }
                    resolvePastedLinkAndPreview(raw)
                }
                Button(theme.tr("取消", "Cancel"), role: .cancel) {}
            } message: {
                Text(theme.tr("支援 Google 地圖分享短網址、座標或 LINE 位置連結。", "Supports Google Maps share links, coordinates, or LINE location links."))
            }
            .alert(theme.tr("新增收藏資料夾", "New Folder"), isPresented: $showingNewFolderAlert) {
                TextField(theme.tr("資料夾名稱（如：美食、車聚點、客戶）", "Folder name (e.g. Food, Work, Rides)"), text: $newFolderName)
                    .writingToolsBehavior(.disabled)
                Button(theme.tr("建立", "Create")) {
                    let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty && !folderModels.contains(where: { $0.name == trimmed }) {
                        modelContext.insert(SHFavoriteFolderModel(name: trimmed))
                        try? modelContext.save()
                        selectedFolderFilter = trimmed
                    }
                    newFolderName = ""
                }
                Button(theme.tr("取消", "Cancel"), role: .cancel) { newFolderName = "" }
            }
            .alert(theme.tr("重新命名收藏地點", "Rename Saved Place"), isPresented: Binding(
                get: { renamingFavorite != nil },
                set: { if !$0 { renamingFavorite = nil } }
            )) {
                TextField(theme.tr("輸入自訂名稱", "Enter custom name"), text: $renameDraftTitle)
                    .writingToolsBehavior(.disabled)
                Button(theme.tr("儲存", "Save")) {
                    let trimmed = renameDraftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let fav = renamingFavorite, !trimmed.isEmpty {
                        // Original address (`fav.subtitle`) remains strictly unchanged!
                        fav.title = trimmed
                        try? modelContext.save()
                    }
                    renamingFavorite = nil
                }
                Button(theme.tr("取消", "Cancel"), role: .cancel) { renamingFavorite = nil }
            } message: {
                if let fav = renamingFavorite {
                    Text(theme.tr(
                        "原始地址保留不變：\(fav.subtitle)",
                        "Original address preserved: \(fav.subtitle)",
                        "元の住所は保持されます：\(fav.subtitle)"
                    ))
                }
            }
            .confirmationDialog(
                theme.tr("移動至資料夾", "Move to Folder"),
                isPresented: Binding(
                    get: { movingFavorite != nil },
                    set: { if !$0 { movingFavorite = nil } }
                ),
                titleVisibility: .visible
            ) {
                ForEach(allFolderNames, id: \.self) { folder in
                    Button(folder == "預設收藏" ? theme.tr("預設收藏", "Default") : folder) {
                        if let fav = movingFavorite {
                            fav.categoryTag = folder
                            try? modelContext.save()
                        }
                        movingFavorite = nil
                    }
                }
                Button(theme.tr("取消", "Cancel"), role: .cancel) { movingFavorite = nil }
            }
            .sheet(isPresented: $showingSaveFavoriteSheet) {
                saveFavoriteSheet
                    .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
                    .preferredColorScheme(theme.effectiveDarkMapMode ? .dark : .light)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: - Unified Apple Maps Offline Search (Address + Places Together) + Quick Favorites + Crossroad

    private func searchEngineSegmentedPicker(compact: Bool) -> some View {
        Picker(theme.tr("搜尋引擎", "Search Engine"), selection: activeTabBinding) {
            ForEach(SearchTab.allCases) { tab in
                Text(tab.localizedTitle(theme.appLanguage)).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, compact ? 12 : 16)
    }

    @ViewBuilder
    private func offlineSearchHeaderChrome(compact: Bool, includeEnginePicker: Bool) -> some View {
        let hPad: CGFloat = compact ? 12 : 16
        VStack(spacing: compact ? 5 : 10) {
            if includeEnginePicker {
                searchEngineSegmentedPicker(compact: true)
            }

            if subMode == .all {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(
                            theme.tr("搜尋地址、地標或貼上 Google 地圖連結", "Search address, place or map link", "住所・スポット検索またはリンク貼付"),
                            text: $queryText
                        )
                        .focused($focusedField, equals: .mainQuery)
                        .autocorrectionDisabled()
                        .writingToolsBehavior(.disabled)
                        .submitLabel(.search)
                        .onSubmit {
                            let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
                            if GoogleMapsLinkParser.containsGoogleMapsLink(trimmed) ||
                               GoogleMapsLinkParser.looksLikeCoordinatePair(trimmed) {
                                dismissKeyboard()
                                resolvePastedLinkAndPreview(trimmed)
                            } else {
                                dismissKeyboard()
                            }
                        }
                        if !queryText.isEmpty {
                            Button {
                                queryText = ""
                                lastGoogleSubmittedQuery = ""
                                lastGoogleSubmittedURL = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .shMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.tr("清除搜尋字詞", "Clear Search", "クリア"))
                        } else {
                            Button {
                                dismissKeyboard()
                                if let pb = UIPasteboard.general.string, GoogleMapsLinkParser.containsGoogleMapsLink(pb) {
                                    sharedLinkInput = pb
                                }
                                showingLinkPasteAlert = true
                            } label: {
                                Image(systemName: "link")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.blue)
                                    .shMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.tr("貼上地圖連結搜尋", "Paste Map Link", "マップリンクを貼り付け"))
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 2)
                    .frame(minHeight: SHLayout.minTouchTarget)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                focusedField == .mainQuery ? Color.blue.opacity(0.55) : Color.primary.opacity(0.08),
                                lineWidth: focusedField == .mainQuery ? 1.2 : 0.6
                            )
                    )

                    if focusedField == .mainQuery {
                        Button {
                            dismissKeyboard()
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
                .padding(.horizontal, hPad)

                let trimmedQueryForBanner = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedQueryForBanner.isEmpty &&
                    (GoogleMapsLinkParser.containsGoogleMapsLink(trimmedQueryForBanner) ||
                     GoogleMapsLinkParser.looksLikeCoordinatePair(trimmedQueryForBanner)) {
                    Button {
                        resolvePastedLinkAndPreview(trimmedQueryForBanner)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "link.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr("解析 Google 地圖連結／座標", "Resolve Google Maps Link / Coordinates"))
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                Text(theme.tr("點此立即定位目標位置", "Tap to locate destination"))
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, compact ? 8 : 10)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, hPad)
                }

                if let err = linkErrorBanner {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, hPad)
                }
            }

            // Compact 3-pill Apple Maps filter strip: Search | Saved | Crossroad
            HStack(spacing: compact ? 6 : 8) {
                ForEach(OfflineSubMode.allCases) { m in
                    let active = (subMode == m)
                    Button {
                        subMode = m
                    } label: {
                        let icon: String = {
                            switch m {
                            case .all: return "magnifyingglass"
                            case .favorites: return "star.fill"
                            case .intersection: return "point.topleft.down.to.point.bottomright.curvepath"
                            }
                        }()
                        HStack(spacing: 5) {
                            Image(systemName: icon)
                                .font(.caption2.weight(.semibold))
                            Text(m.localizedTitle(theme.appLanguage))
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, compact ? 6 : 7)
                        .background(active ? Color.blue.opacity(0.16) : Color.secondary.opacity(0.10), in: Capsule())
                        .foregroundStyle(active ? Color.blue : Color.primary)
                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(m.localizedTitle(theme.appLanguage))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, hPad)

            // v3.3 Req #2: Prominent Parking Finder entry + Map P-Marker toggle integrated directly into Search (`all` mode only)
            if subMode == .all && (onOpenParking != nil || onToggleParkingLayer != nil) {
                HStack(spacing: compact ? 6 : 8) {
                    if let onOpenParking {
                        Button {
                            syncSessionBox()
                            dismissKeyboard()
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onOpenParking()
                        } label: {
                            HStack(spacing: compact ? 6 : 8) {
                                Image(systemName: "parkingsign.circle.fill")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 24, height: 24)
                                    .background(Color.blue.gradient, in: Circle())
                                Text(nav.destinationCoordinate != nil
                                     ? theme.tr("找目的地／附近停車場", "Find Destination / Nearby Parking", "目的地・周辺の駐車場を探す")
                                     : theme.tr("找附近停車場", "Find Nearby Parking", "周辺の駐車場を探す"))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, compact ? 8 : 10)
                            .frame(minWidth: SHLayout.minTouchTarget, maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                            .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(nav.destinationCoordinate != nil
                            ? theme.tr("找目的地或附近停車場", "Find Destination or Nearby Parking", "目的地・周辺の駐車場を探す")
                            : theme.tr("找附近停車場", "Find Nearby Parking", "周辺の駐車場を探す"))
                    }

                    if let onToggleParkingLayer {
                        Button {
                            onToggleParkingLayer()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "parkingsign.circle.fill")
                                    .font(.caption.weight(.bold))
                                Text(theme.tr("地圖 P", "Map P", "地図 P"))
                                    .font(.caption.weight(.bold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(isParkingLayerVisible ? .white : .secondary)
                            .padding(.horizontal, compact ? 10 : 12)
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .background(
                                isParkingLayerVisible ? Color.blue : Color.secondary.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isParkingLayerVisible
                            ? theme.tr("隱藏地圖停車場 P 標記", "Hide Map Parking P Markers", "駐車場Pマークを非表示")
                            : theme.tr("顯示地圖停車場 P 標記", "Show Map Parking P Markers", "駐車場Pマークを表示"))
                    }
                }
                .padding(.horizontal, hPad)
            }

            switch subMode {
            case .all:
                EmptyView()

            case .intersection:
                HStack(spacing: 8) {
                    TextField(theme.tr("道路 A (如：信義路五段)", "Road A (e.g. Xinyi Rd Sec 5)", "道路A（例：信義路五段）"), text: $crossRoadA)
                        .focused($focusedField, equals: .crossRoadA)
                        .autocorrectionDisabled()
                        .writingToolsBehavior(.disabled)
                        .submitLabel(.next)
                        .onSubmit {
                            focusedField = .crossRoadB
                        }
                        .padding(compact ? 8 : 10)
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    focusedField == .crossRoadA ? Color.blue.opacity(0.55) : Color.primary.opacity(0.08),
                                    lineWidth: focusedField == .crossRoadA ? 1.2 : 0.6
                                )
                        )
                    Text("×").font(.headline).foregroundStyle(.secondary)
                    TextField(theme.tr("道路 B (如：松仁路)", "Road B (e.g. Songren Rd)", "道路B（例：松仁路）"), text: $crossRoadB)
                        .focused($focusedField, equals: .crossRoadB)
                        .autocorrectionDisabled()
                        .writingToolsBehavior(.disabled)
                        .submitLabel(.search)
                        .onSubmit {
                            dismissKeyboard()
                        }
                        .padding(compact ? 8 : 10)
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    focusedField == .crossRoadB ? Color.blue.opacity(0.55) : Color.primary.opacity(0.08),
                                    lineWidth: focusedField == .crossRoadB ? 1.2 : 0.6
                                )
                        )
                }
                .padding(.horizontal, hPad)

            case .favorites:
                favoritesFolderBar
            }
        }
    }

    private func offlineSearchContent(foldHeaderIntoList: Bool, compactChrome: Bool) -> some View {
        VStack(spacing: foldHeaderIntoList ? 0 : (compactChrome ? 4 : 10)) {
            if !foldHeaderIntoList {
                offlineSearchHeaderChrome(compact: compactChrome, includeEnginePicker: false)
            }

            List {
                if foldHeaderIntoList {
                    Section {
                        offlineSearchHeaderChrome(compact: true, includeEnginePicker: true)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }

                switch subMode {
                case .all:
                    if queryText.trimmingCharacters(in: .whitespaces).isEmpty {
                        // Apple Maps-style 1-tap Quick Favorites Strip right above Recents!
                        if !favoriteModels.isEmpty {
                            Section(theme.tr("常用收藏", "Favorites", "お気に入り")) {
                                ScrollView(.horizontal) {
                                    HStack(spacing: compactChrome ? 10 : 12) {
                                        ForEach(favoriteModels.prefix(8)) { fav in
                                            Button {
                                                Task {
                                                    await prepareRoutePreview(
                                                        title: fav.title,
                                                        address: fav.subtitle,
                                                        coordinate: fav.coordinate,
                                                        destinationHint: SHDestinationHint.parse(fromAddress: fav.subtitle, preferRightSide: true)
                                                    )
                                                }
                                            } label: {
                                                VStack(spacing: compactChrome ? 4 : 6) {
                                                    Image(systemName: fav.title.contains("家") || fav.title.lowercased().contains("home") ? "house.fill" : (fav.title.contains("公司") || fav.title.lowercased().contains("work") ? "briefcase.fill" : "star.fill"))
                                                        .font(.system(size: compactChrome ? 15 : 17, weight: .semibold))
                                                        .foregroundStyle(.white)
                                                        .frame(width: compactChrome ? 40 : 46, height: compactChrome ? 40 : 46)
                                                        .background(Color.blue.gradient, in: Circle())
                                                    Text(fav.title)
                                                        .font(.caption.weight(.medium))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                        .frame(width: compactChrome ? 58 : 64)
                                                }
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .contextMenu {
                                                if let onOpenParkingNearPlace {
                                                    Button {
                                                        syncSessionBox()
                                                        dismissKeyboard()
                                                        onOpenParkingNearPlace(fav.title, fav.coordinate)
                                                    } label: {
                                                        Label(theme.tr("找附近停車場", "Find Nearby Parking", "周辺の駐車場を探す"), systemImage: "parkingsign.circle.fill")
                                                    }
                                                }
                                            }
                                            .accessibilityLabel(theme.tr(
                                                "規劃路線至常用收藏 \(fav.title)",
                                                "Directions to favorite \(fav.title)",
                                                "お気に入り \(fav.title) へのルート"
                                            ))
                                        }
                                    }
                                    .padding(.vertical, compactChrome ? 2 : 4)
                                }
                                .scrollIndicators(.hidden)
                                .listRowInsets(EdgeInsets(top: compactChrome ? 2 : 4, leading: 16, bottom: compactChrome ? 2 : 4, trailing: 16))
                                .listRowBackground(Color.clear)
                            }
                        }
                        recentSearchHistorySection
                    } else {
                        let trimmedQ = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let isLinkInput = GoogleMapsLinkParser.containsGoogleMapsLink(trimmedQ) ||
                            GoogleMapsLinkParser.looksLikeCoordinatePair(trimmedQ)
                        if isSearchingOffline && addressResults.isEmpty && poiResults.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(theme.tr("搜尋離線圖資中...", "Searching offline map...", "オフライン地図を検索中..."))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        } else if !isSearchingOffline && !isLinkInput && addressResults.isEmpty && poiResults.isEmpty {
                            ContentUnavailableView {
                                Label(
                                    theme.tr("離線圖資查無相符地點", "No Offline Matches Found", "オフライン検索で見つかりません"),
                                    systemImage: "magnifyingglass"
                                )
                            } description: {
                                Text(theme.tr(
                                    "若搜尋新開幕店家或景點，可一鍵切換至 Google 地圖。",
                                    "Switch to Google Maps to search for businesses, reviews, or new places.",
                                    "店舗や最新スポットは Google マップに切り替えて検索できます。"
                                ))
                            } actions: {
                                Button(theme.tr("切換至 Google 地圖搜尋", "Search on Google Maps", "Google マップで検索")) {
                                    switchToEmbeddedGoogle()
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                        if !addressResults.isEmpty {
                            Section(theme.tr("門牌地址", "Addresses", "住所")) {
                                ForEach(addressResults) { item in
                                    Button {
                                        Task {
                                            await prepareRoutePreview(
                                                title: item.fullAddress,
                                                address: item.fullAddress,
                                                coordinate: item.coordinate,
                                                destinationHint: item.destinationHint
                                            )
                                        }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "mappin.circle.fill")
                                                .font(.title3)
                                                .foregroundStyle(.red)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.fullAddress)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                Text("\(item.county) • \(item.town)")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .frame(minHeight: SHLayout.minTouchTarget)
                                        .contentShape(Rectangle())
                                    }
                                    .accessibilityLabel(item.fullAddress)
                                    .contextMenu {
                                        if let onOpenParkingNearPlace {
                                            Button {
                                                syncSessionBox()
                                                dismissKeyboard()
                                                onOpenParkingNearPlace(item.fullAddress, item.coordinate)
                                            } label: {
                                                Label(theme.tr("找附近停車場", "Find Nearby Parking", "周辺の駐車場を探す"), systemImage: "parkingsign.circle.fill")
                                            }
                                        }
                                    }
                                    .listRowBackground(Color.clear)
                                }
                            }
                        }
                        if !poiResults.isEmpty {
                            Section(theme.tr("地標與店家", "Places", "スポット")) {
                                ForEach(poiResults) { poi in
                                    poiRow(poi)
                                        .listRowBackground(Color.clear)
                                }
                            }
                        }
                    }

                case .intersection:
                    if isSearchingOffline && intersectionResults.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(theme.tr("搜尋交叉路口中...", "Searching intersections...", "交差点を検索中..."))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else if !crossRoadA.isEmpty && !crossRoadB.isEmpty && intersectionResults.isEmpty {
                        ContentUnavailableView {
                            Label(
                                theme.tr("查無此交叉路口", "No Matching Crossroad", "交差点が見つかりません"),
                                systemImage: "point.topleft.down.to.point.bottomright.curvepath"
                            )
                        } description: {
                            Text(theme.tr(
                                "請確認兩條路名拼寫（例如：信義路五段 × 松仁路），或一鍵切換至 Google 地圖搜尋。",
                                "Check both road names and try again, or switch to Google Maps.",
                                "2つの道路名を確認するか、Google マップに切り替えて検索できます。"
                            ))
                        } actions: {
                            Button(theme.tr("切換至 Google 地圖搜尋", "Search on Google Maps", "Google マップで検索")) {
                                switchToEmbeddedGoogle()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else {
                        ForEach(intersectionResults) { inter in
                            Button {
                                Task {
                                    await prepareRoutePreview(
                                        title: inter.description,
                                        address: inter.description,
                                        coordinate: inter.coordinate,
                                        destinationHint: inter.destinationHint
                                    )
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                                        .foregroundStyle(.blue)
                                    Text(inter.description)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                }
                                .frame(minHeight: SHLayout.minTouchTarget)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.clear)
                        }
                    }

                case .favorites:
                    if filteredFavorites.isEmpty {
                        ContentUnavailableView(
                            selectedFolderFilter == "全部"
                                ? theme.tr("尚無常用收藏地點", "No Saved Places Yet", "保存済みの場所がありません")
                                : theme.tr(
                                    "「\(selectedFolderFilter)」資料夾尚無地點",
                                    "No places in \"\(selectedFolderFilter == "預設收藏" ? "Default" : selectedFolderFilter)\"",
                                    "「\(selectedFolderFilter == "預設收藏" ? "デフォルト" : selectedFolderFilter)」フォルダは空です"
                                ),
                            systemImage: "folder.badge.questionmark",
                            description: Text(theme.tr(
                                "搜尋目的地並點選「收藏」，即可歸類至自訂資料夾並重新命名。",
                                "Search a place and tap Save to organize and rename your favorites.",
                                "目的地を検索して「保存」を押すと、フォルダ整理や名前変更ができます。"
                            ))
                        )
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else {
                        ForEach(filteredFavorites) { fav in
                            HStack(spacing: 10) {
                                Button {
                                    Task {
                                        await prepareRoutePreview(
                                            title: fav.title,
                                            address: fav.subtitle,
                                            coordinate: fav.coordinate,
                                            destinationHint: SHDestinationHint.parse(fromAddress: fav.subtitle, preferRightSide: true)
                                        )
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "mappin.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(theme.routeGlowColor)
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(fav.title)
                                                    .font(.headline)
                                                    .foregroundStyle(.primary)
                                                Text(fav.categoryTag.isEmpty || fav.categoryTag == "收藏" || fav.categoryTag == "預設收藏"
                                                    ? theme.tr("預設收藏", "Default")
                                                    : fav.categoryTag)
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(theme.routeGlowColor.opacity(0.22), in: Capsule())
                                                    .foregroundStyle(.primary)
                                            }
                                            Text(fav.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                    }
                                    .frame(minHeight: SHLayout.minTouchTarget)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(fav.subtitle.isEmpty ? fav.title : "\(fav.title), \(fav.subtitle)")

                                // Req #61 (v1.0.27): Direct, always-visible Rename button right on each favorite row!
                                Button {
                                    renameDraftTitle = fav.title
                                    renamingFavorite = fav
                                } label: {
                                    Image(systemName: "pencil.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(theme.routeGlowColor)
                                        .padding(4)
                                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(theme.tr("重新命名 \(fav.title)", "Rename \(fav.title)", "\(fav.title) の名前を変更"))
                            }
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button {
                                    renameDraftTitle = fav.title
                                    renamingFavorite = fav
                                } label: {
                                    Label(theme.tr("改名", "Rename"), systemImage: "pencil")
                                }
                                .tint(.blue)

                                Button {
                                    movingFavorite = fav
                                } label: {
                                    Label(theme.tr("資料夾", "Folder"), systemImage: "folder")
                                }
                                .tint(.orange)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    modelContext.delete(fav)
                                    try? modelContext.save()
                                } label: {
                                    Label(theme.tr("刪除", "Delete"), systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                if let onOpenParkingNearPlace {
                                    Button {
                                        syncSessionBox()
                                        dismissKeyboard()
                                        onOpenParkingNearPlace(fav.title, fav.coordinate)
                                    } label: {
                                        Label(theme.tr("找附近停車場", "Find Nearby Parking", "周辺の駐車場を探す"), systemImage: "parkingsign.circle.fill")
                                    }
                                }
                                Button {
                                    renameDraftTitle = fav.title
                                    renamingFavorite = fav
                                } label: {
                                    Label(theme.tr("重新命名（保留原地址）", "Rename (Keep Address)"), systemImage: "pencil")
                                }
                                Button {
                                    movingFavorite = fav
                                } label: {
                                    Label(theme.tr("移動至其他資料夾", "Move to Folder"), systemImage: "folder")
                                }
                                Button(role: .destructive) {
                                    modelContext.delete(fav)
                                    try? modelContext.save()
                                } label: {
                                    Label(theme.tr("刪除收藏", "Delete Saved Place"), systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .shDrawerScrollBottomInset()
        }
    }

    private var favoritesFolderBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                folderChip(name: "全部", isCustom: false)
                ForEach(allFolderNames, id: \.self) { folder in
                    let isCustom = folderModels.contains(where: { $0.name == folder })
                    folderChip(name: folder, isCustom: isCustom)
                }
                Button {
                    let curAddr: String = {
                        let parts = [nav.currentAdminDistrict, nav.currentRoadName, nav.currentNearbyDoorplate]
                            .filter { !$0.isEmpty }
                        if !parts.isEmpty { return parts.joined(separator: " ") }
                        return String(format: "%.5f, %.5f", nav.currentCoordinate.latitude, nav.currentCoordinate.longitude)
                    }()
                    saveFavCustomName = ""
                    saveFavTargetAddress = curAddr
                    saveFavTargetCoord = nav.currentCoordinate
                    saveFavFolder = (selectedFolderFilter != "全部") ? selectedFolderFilter : "預設收藏"
                    showingSaveFavoriteSheet = true
                } label: {
                    Label(theme.tr("收藏目前位置", "Save Here"), systemImage: "star.circle.fill")
                        .font(.caption.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.routeGlowColor.opacity(0.20), in: Capsule())
                        .foregroundStyle(theme.routeGlowColor)
                        .shMinimumTouchTarget()
                }
                .buttonStyle(.plain)

                Button {
                    newFolderName = ""
                    showingNewFolderAlert = true
                } label: {
                    Label(theme.tr("新增資料夾", "New Folder"), systemImage: "folder.badge.plus")
                        .font(.caption.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .shMinimumTouchTarget()
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal)
        }
        .scrollIndicators(.hidden)
    }

    private func folderChip(name: String, isCustom: Bool) -> some View {
        let active = (selectedFolderFilter == name)
        let displayName: String = {
            if name == "全部" { return theme.tr("全部", "All") }
            if name == "預設收藏" { return theme.tr("預設收藏", "Default") }
            return name
        }()
        return Button {
            selectedFolderFilter = name
        } label: {
            HStack(spacing: 4) {
                Image(systemName: name == "全部" ? "tray.full.fill" : "folder.fill")
                    .font(.caption2)
                Text(displayName)
                    .font(.caption.bold())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(active ? theme.routeGlowColor : Color.secondary.opacity(0.14), in: Capsule())
            .foregroundStyle(active ? theme.routeGlowForegroundColor : Color.primary)
            .shMinimumTouchTarget()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .contextMenu {
            if isCustom {
                Button(role: .destructive) {
                    deleteCustomFolder(named: name)
                } label: {
                    Label(theme.tr("刪除「\(name)」資料夾", "Delete Folder \"\(name)\"", "「\(name)」フォルダを削除"), systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private var recentSearchHistorySection: some View {
        if recentSearches.isEmpty {
            ContentUnavailableView(
                theme.tr("輸入門牌地址開始搜尋", "Search Taiwan Addresses & Places", "住所やスポットを入力して検索"),
                systemImage: "clock.arrow.circlepath",
                description: Text(theme.tr(
                    "搜尋並選取過的地點會自動儲存在「最近搜尋紀錄」中。",
                    "Places you search and select will appear here automatically.",
                    "検索して選択した場所は履歴に自動保存されます。"
                ))
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else {
            Section {
                let visibleRecents = Array(recentSearches.prefix(20))
                ForEach(visibleRecents) { rec in
                    Button {
                        Task {
                            let recAddr = rec.address.isEmpty ? rec.title : rec.address
                            await prepareRoutePreview(
                                title: rec.title,
                                address: recAddr,
                                coordinate: rec.coordinate,
                                destinationHint: SHDestinationHint.parse(fromAddress: recAddr, preferRightSide: true)
                            )
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if !rec.address.isEmpty && rec.address != rec.title {
                                    Text(rec.address)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if let onOpenParkingNearPlace {
                            Button {
                                syncSessionBox()
                                dismissKeyboard()
                                onOpenParkingNearPlace(rec.title, rec.coordinate)
                            } label: {
                                Label(theme.tr("找附近停車場", "Find Nearby Parking", "周辺の駐車場を探す"), systemImage: "parkingsign.circle.fill")
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                .onDelete { idxSet in
                    let items = Array(recentSearches.prefix(20))
                    for idx in idxSet {
                        modelContext.delete(items[idx])
                    }
                    try? modelContext.save()
                }
            } header: {
                HStack {
                    Text(theme.tr("最近搜尋紀錄", "Recent Searches", "最近の検索履歴"))
                    Spacer()
                    Button(theme.tr("清除全部", "Clear All", "すべて消去")) {
                        for rec in recentSearches {
                            modelContext.delete(rec)
                        }
                        try? modelContext.save()
                    }
                    .font(.caption.bold())
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    private func poiRow(_ poi: SHPoiItem) -> some View {
        Button {
            let fullTitle = poi.branchName.isEmpty ? poi.name : "\(poi.name) (\(poi.branchName))"
            let addr = poi.address.isEmpty ? fullTitle : poi.address
            Task {
                await prepareRoutePreview(
                    title: fullTitle,
                    address: addr,
                    coordinate: poi.coordinate,
                    destinationHint: poi.destinationHint
                )
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "storefront.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(poi.branchName.isEmpty ? poi.name : "\(poi.name)・\(poi.branchName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(poi.address)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(String(format: "%.1f km", poi.distanceMeters / 1000.0))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: SHLayout.minTouchTarget)
            .contentShape(Rectangle())
        }
        .contextMenu {
            if let onOpenParkingNearPlace {
                let fullTitle = poi.branchName.isEmpty ? poi.name : "\(poi.name) (\(poi.branchName))"
                Button {
                    syncSessionBox()
                    dismissKeyboard()
                    onOpenParkingNearPlace(fullTitle, poi.coordinate)
                } label: {
                    Label(theme.tr("找附近停車場", "Find Nearby Parking", "周辺の駐車場を探す"), systemImage: "parkingsign.circle.fill")
                }
            }
        }
    }

    private var saveFavoriteSheet: some View {
        let effectiveAddr = !saveFavTargetAddress.isEmpty
            ? saveFavTargetAddress
            : (selectedAddress.isEmpty ? (selectedTitle ?? "") : selectedAddress)
        let effectiveCoord = saveFavTargetCoord ?? selectedCoord
        let quickNames: [String] = {
            switch theme.appLanguage {
            case .english: return ["Home", "Work", "Shop", "Meetup", "Frequent"]
            case .japanese: return ["自宅", "職場", "バイク店", "集合場所", "よく行く場所"]
            case .traditionalChinese: return ["住家", "公司", "車行", "車聚點", "常去地點"]
            }
        }()

        return NavigationStack {
            Form {
                Section(theme.tr("自訂地點名稱（原始地址保留不變）", "Custom Name (original address preserved)")) {
                    HStack(spacing: 8) {
                        TextField(theme.tr("輸入自訂名稱（如：家、公司、車行）", "Enter custom name (e.g. Home, Work)"), text: $saveFavCustomName)
                            .writingToolsBehavior(.disabled)
                        if !saveFavCustomName.isEmpty {
                            Button {
                                saveFavCustomName = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.tr("清除自訂名稱", "Clear Custom Name", "カスタム名をクリア"))
                        }
                    }

                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(quickNames, id: \.self) { preset in
                                Button(preset) {
                                    saveFavCustomName = preset
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(saveFavCustomName == preset ? theme.routeGlowColor : .secondary)
                                .font(.caption2.bold())
                                .frame(minHeight: 34)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)

                    LabeledContent(theme.tr("原始地址", "Original Address"), value: effectiveAddr)
                        .font(.caption)
                }
                Section(theme.tr("歸類至資料夾", "Folder")) {
                    Picker(theme.tr("收藏資料夾", "Save to Folder"), selection: $saveFavFolder) {
                        ForEach(allFolderNames, id: \.self) { f in
                            Text(f == "預設收藏" ? theme.tr("預設收藏", "Default") : f).tag(f)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(theme.tr("收藏並命名地點", "Save & Name Place"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("取消", "Cancel")) { showingSaveFavoriteSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("儲存", "Save")) {
                        if let coord = effectiveCoord {
                            let displayName = saveFavCustomName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let fallbackTitle = !effectiveAddr.isEmpty ? effectiveAddr : (selectedTitle ?? "收藏地點")
                            let finalTitle = displayName.isEmpty ? fallbackTitle : displayName
                            let immutableAddr = effectiveAddr.isEmpty
                                ? String(format: "%.5f, %.5f", coord.latitude, coord.longitude)
                                : effectiveAddr
                            let newFav = SHFavoritePlaceModel(
                                title: finalTitle,
                                subtitle: immutableAddr,
                                categoryTag: saveFavFolder,
                                latitude: coord.latitude,
                                longitude: coord.longitude
                            )
                            modelContext.insert(newFav)
                            try? modelContext.save()
                        }
                        showingSaveFavoriteSheet = false
                    }
                }
            }
        }
    }

    // MARK: - Multi-Route Strategy Comparison + Destination ETA Weather

    private func routeComparisonPanel(
        title: String,
        address: String,
        destination: CLLocationCoordinate2D,
        isCompactHeight: Bool = false
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompactHeight ? 10 : 14) {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.title3.bold())
                            .fixedSize(horizontal: false, vertical: true)
                        if !address.isEmpty && address != title {
                            Text(address)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(theme.tr(
                            "目前車種：\(nav.preferences.vehicle.displayName)",
                            "Vehicle: \(nav.preferences.vehicle.localizedName(.english))",
                            "車種：\(nav.preferences.vehicle.localizedName(.japanese))"
                        ))
                        .font(.caption.bold())
                        .foregroundStyle(theme.routeGlowColor)
                    }

                    HStack(spacing: 8) {
                        Button {
                            if let openLive = onOpenLiveStopEditor {
                                syncSessionBox()
                                dismissKeyboard()
                                if let onWillEnterRoutePreview {
                                    onWillEnterRoutePreview()
                                } else {
                                    closeSheet()
                                }
                                nav.enterRoutePreview(
                                    destination: destination,
                                    title: title,
                                    address: address,
                                    routes: routeAlternatives,
                                    selectedRouteID: routeAlternatives.first?.id,
                                    weather: previewWeather,
                                    initialWaypoints: draftWaypoints,
                                    destinationHint: selectedHint
                                )
                                openLive()
                            } else {
                                showingDraftStopsSheet = true
                            }
                        } label: {
                            Label(
                                draftWaypoints.isEmpty
                                    ? theme.tr("停靠點", "Stops", "経由地")
                                    : theme.tr("停靠點 (\(draftWaypoints.count))", "Stops (\(draftWaypoints.count))", "経由 (\(draftWaypoints.count))"),
                                systemImage: "plus.circle.fill"
                            )
                            .font(.caption.bold())
                            .lineLimit(1)
                            .frame(minHeight: 34)
                        }
                        .buttonStyle(.bordered)
                        .tint(.blue)

                        Button {
                            saveFavCustomName = title
                            saveFavTargetAddress = address.isEmpty ? title : address
                            saveFavTargetCoord = destination
                            saveFavFolder = (selectedFolderFilter != "全部") ? selectedFolderFilter : "預設收藏"
                            showingSaveFavoriteSheet = true
                        } label: {
                            Label(theme.tr("收藏", "Save", "保存"), systemImage: "star.fill")
                                .font(.caption.bold())
                                .lineLimit(1)
                                .frame(minHeight: 34)
                        }
                        .buttonStyle(.bordered)

                        Spacer(minLength: 0)
                    }
                }

                // Req #83 (v1.0.40): Live multi-stop chain summary inside Search Route Preview
                if !draftWaypoints.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(draftWaypoints.enumerated()), id: \.element.id) { idx, wp in
                            HStack(spacing: 8) {
                                Text("\(idx + 1)")
                                    .font(.caption2.weight(.black).monospacedDigit())
                                    .foregroundStyle(.black)
                                    .frame(width: 18, height: 18)
                                    .background(Color.orange, in: Circle())
                                Text(wp.name)
                                    .font(.caption.bold())
                                    .lineLimit(1)
                                Spacer()
                            }
                        }
                        HStack(spacing: 8) {
                            Image(systemName: "flag.checkered.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                            Text(title)
                                .font(.caption.bold())
                                .lineLimit(1)
                            Spacer()
                            Button(theme.tr("編輯行程", "Edit Stops", "編集")) {
                                showingDraftStopsSheet = true
                            }
                            .font(.caption2.bold())
                            .foregroundStyle(.orange)
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                        }
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        Toggle(theme.tr("離線路況", "Offline Traffic", "オフライン渋滞"), isOn: $nav.preferences.useOfflineTraffic)
                            .toggleStyle(.button)
                        Toggle(theme.tr("少紅綠燈優先", "Fewer Lights", "信号少なめ"), isOn: $nav.preferences.fewerTrafficLights)
                            .toggleStyle(.button)
                        Toggle(theme.tr("避開極窄小巷", "Avoid Alleys", "細道回避"), isOn: $nav.preferences.avoidNarrowAlleys)
                            .toggleStyle(.button)
                        if nav.preferences.vehicle == .car {
                            Toggle(theme.tr("避開收費國道", "Avoid Tolls", "有料回避"), isOn: $nav.preferences.avoidTolls)
                                .toggleStyle(.button)
                        }
                        if nav.preferences.vehicle == .bigBike {
                            Toggle(theme.tr("重機國道解鎖", "Freeway Unlock", "高速解禁"), isOn: $nav.preferences.unlockBigBikeFreeway)
                                .toggleStyle(.button)
                                .tint(.orange)
                        }
                    }
                    .onChange(of: nav.preferences) { _, _ in
                        Task {
                            await prepareRoutePreview(
                                title: title,
                                address: address,
                                coordinate: destination,
                                recordHistory: false,
                                preserveDraftWaypoints: true,
                                destinationHint: selectedHint
                            )
                        }
                    }
                }
                .scrollIndicators(.hidden)

                if let w = previewWeather {
                    HStack(spacing: 12) {
                        Image(systemName: w.sfSymbolName)
                            .font(.title2)
                            .foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            let cond = SHAppLocalizer.weatherCondition(w.conditionText, lang: theme.appLanguage)
                            Text(theme.tr(
                                "預計抵達時目的地天氣：\(cond) \(Int(w.temperatureCelsius.rounded()))°C",
                                "ETA Weather: \(cond) \(Int(w.temperatureCelsius.rounded()))°C",
                                "到着時の天気予報：\(cond) \(Int(w.temperatureCelsius.rounded()))°C"
                            ))
                                .font(.subheadline.bold())
                            Text(theme.tr(
                                "降雨機率 \(w.precipitationProbabilityPercent)% • 風速 \(Int(w.windSpeedKmh.rounded())) km/h",
                                "Rain \(w.precipitationProbabilityPercent)% • Wind \(Int(w.windSpeedKmh.rounded())) km/h",
                                "降水確率 \(w.precipitationProbabilityPercent)% • 風速 \(Int(w.windSpeedKmh.rounded())) km/h"
                            ))
                                .font(.caption)
                                .foregroundStyle(w.precipitationProbabilityPercent >= 60 ? Color.orange : Color.secondary)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                }

                if isCalculatingRoutes {
                    ProgressView(theme.tr(
                        "正在依 \(nav.preferences.vehicle.displayName) 路權規劃多方案路線...",
                        "Calculating \(nav.preferences.vehicle.localizedName(.english)) routes...",
                        "\(nav.preferences.vehicle.localizedName(.japanese))ルートを検索中..."
                    ))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else if routeAlternatives.isEmpty {
                    ContentUnavailableView {
                        Label(
                            theme.tr("無法規劃可行路線", "No Route Available", "ルートを探索できません"),
                            systemImage: "exclamationmark.triangle"
                        )
                    } description: {
                        Text(theme.tr(
                            "請確認起終點皆位於台灣本島／聯通道路，或嘗試調整車種與避開選項。",
                            "Check that origin and destination are on connected roads, or adjust route preferences.",
                            "出発地・目的地または車種設定を確認して再試行してください。"
                        ))
                    } actions: {
                        Button(theme.tr("重新規劃", "Retry", "再計算")) {
                            Task {
                                await prepareRoutePreview(
                                    title: title,
                                    address: address,
                                    coordinate: destination,
                                    recordHistory: false,
                                    preserveDraftWaypoints: true,
                                    destinationHint: selectedHint
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 16)
                } else {
                    ForEach(routeAlternatives) { route in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(SHAppLocalizer.routeStrategyLabel(route.strategyLabel, lang: theme.appLanguage))
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(theme.routeGlowColor, in: Capsule())
                                    .foregroundStyle(theme.routeGlowForegroundColor)
                                let mins = max(1, Int(route.expectedTravelTimeSeconds / 60))
                                Text(theme.tr("\(mins) 分鐘", "\(mins) min", "\(mins) 分"))
                                    .font(.title3.bold())
                                Text(String(format: "• %.1f km", route.totalDistanceMeters / 1000.0))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if nav.isDeveloperDebugMode {
                                    Text(String(format: "%.0f ms", route.computeTimeMs))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }

                            HStack(spacing: 14) {
                                Label(theme.tr("紅綠燈 \(route.trafficLightCount) 處", "\(route.trafficLightCount) lights", "信号 \(route.trafficLightCount)箇所"), systemImage: "light.beacon.max")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if route.vehicle == .scooter {
                                    Label(theme.tr("兩段式待轉 \(route.twoStageLeftTurnCount) 處", "\(route.twoStageLeftTurnCount) 2-stage", "二段階左折 \(route.twoStageLeftTurnCount)箇所"), systemImage: "2.square")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                            }

                            HStack(spacing: 10) {
                                // Req #32 & #83: Left = Hollow 「開始導航」, Right = Solid 「預覽路線」 (two-row card prevents 375pt crowding)
                                Button {
                                    guard !isStartingNavigation else { return }
                                    isStartingNavigation = true
                                    Task {
                                        await nav.startNavigation(
                                            to: destination,
                                            title: title,
                                            precomputedRoute: route,
                                            initialWaypoints: draftWaypoints,
                                            destinationHint: selectedHint
                                        )
                                        isStartingNavigation = false
                                        closeAllFromToolbar()
                                    }
                                } label: {
                                    Text(theme.tr("開始導航", "Start", "ナビ開始"))
                                        .font(.subheadline.bold())
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                                        .foregroundStyle(Color.green)
                                        .background(Color.green.opacity(0.08), in: Capsule())
                                        .overlay(Capsule().strokeBorder(Color.green, lineWidth: 1.8))
                                }
                                .buttonStyle(.plain)
                                .disabled(isStartingNavigation)

                                Button {
                                    syncSessionBox()
                                    dismissKeyboard()
                                    if let onWillEnterRoutePreview {
                                        onWillEnterRoutePreview()
                                    } else {
                                        closeSheet()
                                    }
                                    nav.enterRoutePreview(
                                        destination: destination,
                                        title: title,
                                        address: address,
                                        routes: routeAlternatives,
                                        selectedRouteID: route.id,
                                        weather: previewWeather,
                                        initialWaypoints: draftWaypoints,
                                        destinationHint: selectedHint
                                    )
                                } label: {
                                    Text(theme.tr("預覽路線", "Preview", "プレビュー"))
                                        .font(.subheadline.bold())
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                                        .background(theme.routeGlowColor, in: Capsule())
                                        .foregroundStyle(theme.routeGlowForegroundColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(14)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
                    }
                }
            }
            .padding()
        }
        .shDrawerScrollBottomInset()
        .sheet(isPresented: $showingDraftStopsSheet) {
            if let coord = selectedCoord {
                WaypointManagerSheetView(
                    nav: nav,
                    theme: theme,
                    draft: WaypointManagerSheetView.DraftBindings(
                        waypoints: $draftWaypoints,
                        destinationTitle: Binding(
                            get: { selectedTitle ?? title },
                            set: { selectedTitle = $0 }
                        ),
                        destinationAddress: $selectedAddress,
                        destinationCoordinate: Binding(
                            get: { selectedCoord ?? coord },
                            set: { selectedCoord = $0 }
                        ),
                        destinationHint: $selectedHint,
                        onRouteChanged: {
                            if let updatedCoord = selectedCoord {
                                await prepareRoutePreview(
                                    title: selectedTitle ?? title,
                                    address: selectedAddress,
                                    coordinate: updatedCoord,
                                    recordHistory: false,
                                    preserveDraftWaypoints: true,
                                    destinationHint: selectedHint
                                )
                            }
                        }
                    )
                )
                .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
                .preferredColorScheme(theme.effectiveDarkMapMode ? .dark : .light)
                .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: - Helpers

    private func deleteCustomFolder(named name: String) {
        for fav in favoriteModels where fav.categoryTag == name {
            fav.categoryTag = "預設收藏"
        }
        for f in folderModels where f.name == name {
            modelContext.delete(f)
        }
        if selectedFolderFilter == name {
            selectedFolderFilter = "全部"
        }
        try? modelContext.save()
    }

    private func recordRecentSearch(title: String, address: String, coordinate: CLLocationCoordinate2D) {
        if let existing = recentSearches.first(where: { $0.title == title && $0.address == address }) {
            existing.searchedAt = .now
        } else {
            let entry = SHRecentSearchModel(
                queryText: queryText.isEmpty ? title : queryText,
                title: title,
                address: address,
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                searchedAt: .now
            )
            modelContext.insert(entry)
        }
        if recentSearches.count > 25 {
            for old in recentSearches.dropFirst(25) {
                modelContext.delete(old)
            }
        }
        try? modelContext.save()
    }

    private func performDebouncedOfflineQuery(trigger: OfflineQueryTrigger) async {
        guard activeTab == .offlineTaiwan, trigger.activeTab == .offlineTaiwan else {
            isSearchingOffline = false
            return
        }
        switch trigger.subMode {
        case .all:
            let trimmed = trigger.queryText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !GoogleMapsLinkParser.containsGoogleMapsLink(trimmed),
                  !GoogleMapsLinkParser.looksLikeCoordinatePair(trimmed) else {
                addressResults = []
                poiResults = []
                isSearchingOffline = false
                return
            }
            isSearchingOffline = true
            do {
                try await Task.sleep(for: .milliseconds(140))
            } catch {
                return
            }
            guard activeTab == .offlineTaiwan, !Task.isCancelled else { return }
            let addrRes: [SHAddressItem]
            let poiRes: [SHPoiItem]
            if trimmed.count >= 2 {
                async let addrs = ShioriMapEngine.shared.searchAddress(trimmed, limit: 20)
                async let pois = ShioriMapEngine.shared.searchPoi(
                    keyword: trimmed,
                    near: nav.currentCoordinate,
                    radiusMeters: 45_000,
                    limit: 25
                )
                (addrRes, poiRes) = await (addrs, pois)
            } else {
                addrRes = []
                poiRes = await ShioriMapEngine.shared.searchPoi(
                    keyword: trimmed,
                    near: nav.currentCoordinate,
                    radiusMeters: 45_000,
                    limit: 25
                )
            }
            guard activeTab == .offlineTaiwan, !Task.isCancelled else { return }
            addressResults = addrRes
            poiResults = poiRes
            isSearchingOffline = false

        case .intersection:
            guard !trigger.crossRoadA.isEmpty, !trigger.crossRoadB.isEmpty else {
                intersectionResults = []
                isSearchingOffline = false
                return
            }
            isSearchingOffline = true
            do {
                try await Task.sleep(for: .milliseconds(180))
            } catch {
                return
            }
            guard activeTab == .offlineTaiwan, !Task.isCancelled else { return }
            let results = await ShioriMapEngine.shared.searchIntersection(
                roadA: trigger.crossRoadA,
                roadB: trigger.crossRoadB
            )
            guard activeTab == .offlineTaiwan, !Task.isCancelled else { return }
            intersectionResults = results
            isSearchingOffline = false

        case .favorites:
            isSearchingOffline = false
        }
    }

    private func prepareRoutePreview(
        title: String,
        address: String,
        coordinate: CLLocationCoordinate2D,
        recordHistory: Bool = true,
        preserveDraftWaypoints: Bool = false,
        destinationHint: SHDestinationHint? = nil
    ) async {
        let resolvedHint = destinationHint ?? SHDestinationHint.parse(fromAddress: address, preferRightSide: true)
        // Case 1: Active Navigation or Live Route Preview — dismiss Search and pin the place right on the
        // live map with the unified Place Action Card (Add Waypoint / Extend Destination / Replace / Parking).
        if (nav.driveMode == .activeNavigation || nav.driveMode == .routePreview),
           let onSelectPlaceDuringActiveNav {
            if recordHistory {
                recordRecentSearch(title: title, address: address, coordinate: coordinate)
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            syncSessionBox()
            dismissKeyboard()
            if onWillEnterRoutePreview == nil {
                closeSheet()
            }
            onSelectPlaceDuringActiveNav(title, address, coordinate, resolvedHint)
            return
        }

        // Case 2: Cruise Radar (or standalone search selection) — immediately close the Search drawer and
        // enter the live interactive Map Route Preview so users see selectable route polylines, preferences,
        // stop chain, destination parking, and 1-tap Go right on the map without an extra in-drawer step.
        if !preserveDraftWaypoints {
            if recordHistory {
                recordRecentSearch(title: title, address: address, coordinate: coordinate)
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            syncSessionBox()
            dismissKeyboard()
            if let onWillEnterRoutePreview {
                onWillEnterRoutePreview()
            } else {
                closeSheet()
            }
            nav.enterRoutePreview(
                destination: coordinate,
                title: title,
                address: address,
                destinationHint: resolvedHint
            )
            return
        }

        selectedTitle = title
        selectedAddress = address
        selectedCoord = coordinate
        selectedHint = resolvedHint
        if recordHistory {
            recordRecentSearch(title: title, address: address, coordinate: coordinate)
        }
        isCalculatingRoutes = true
        previewWeather = nil

        let alts: [SHCalculatedRoute]
        if draftWaypoints.isEmpty {
            alts = await nav.routingClient.calculateRouteAlternatives(
                from: nav.currentCoordinate,
                to: coordinate,
                originHeadingDegrees: nav.currentSpeedKmh > 5.0 ? nav.currentHeading : nil,
                basePreferences: nav.preferences,
                destinationHint: resolvedHint
            )
        } else {
            alts = await nav.calculateMultiStopRouteAlternatives(
                waypoints: draftWaypoints,
                to: coordinate,
                destinationHint: resolvedHint
            )
        }
        routeAlternatives = alts
        isCalculatingRoutes = false

        if let first = alts.first {
            let eta = Date().addingTimeInterval(first.expectedTravelTimeSeconds)
            previewWeather = await nav.liveClient.fetchEtaWeather(at: coordinate, arrivalTime: eta)
        }
    }
}

#Preview("Dual-Engine Search & SwiftData Favorites") {
    let deps = SHAppDependencies(inMemoryPreview: true)
    DualSearchSheetView(
        nav: deps.navSession,
        theme: deps.themeManager,
        backup: deps.backupManager
    )
    .modelContainer(deps.modelContainer)
}
