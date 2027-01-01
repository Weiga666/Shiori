import SwiftUI
import CoreLocation
@preconcurrency import MapKit
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

/// Preserves `ParkingSearchDrawerView` anchor, landmark, vehicle filter, keyword, and focus state
/// across forward transitions (e.g., Parking -> Parking Detail -> Route Preview -> Back).
public struct SHParkingSessionSnapshot: Equatable, Sendable {
    public var searchAnchor: SHParkingSearchAnchor
    public var anchorDestinationLatitude: Double?
    public var anchorDestinationLongitude: Double?
    public var anchorDestinationTitle: String
    public var customLandmarkID: String?
    public var customLandmarkTitle: String?
    public var customLandmarkSubtitle: String
    public var customLandmarkLatitude: Double?
    public var customLandmarkLongitude: Double?
    public var customLandmarkSystemImage: String
    public var filter: SHParkingFilterOptions
    public var keyword: String
    public var focusedLotID: Int64?

    public var anchorDestinationCoordinate: CLLocationCoordinate2D? {
        guard let lat = anchorDestinationLatitude, let lon = anchorDestinationLongitude else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    public var customLandmarkCoordinate: CLLocationCoordinate2D? {
        guard let lat = customLandmarkLatitude, let lon = customLandmarkLongitude else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    public init(
        searchAnchor: SHParkingSearchAnchor = .nearbyMe,
        anchorDestinationCoordinate: CLLocationCoordinate2D? = nil,
        anchorDestinationTitle: String = "",
        customLandmarkID: String? = nil,
        customLandmarkTitle: String? = nil,
        customLandmarkSubtitle: String = "",
        customLandmarkCoordinate: CLLocationCoordinate2D? = nil,
        customLandmarkSystemImage: String = "mappin.and.ellipse",
        filter: SHParkingFilterOptions = SHParkingFilterOptions(),
        keyword: String = "",
        focusedLotID: Int64? = nil
    ) {
        self.searchAnchor = searchAnchor
        self.anchorDestinationLatitude = anchorDestinationCoordinate?.latitude
        self.anchorDestinationLongitude = anchorDestinationCoordinate?.longitude
        self.anchorDestinationTitle = anchorDestinationTitle
        self.customLandmarkID = customLandmarkID
        self.customLandmarkTitle = customLandmarkTitle
        self.customLandmarkSubtitle = customLandmarkSubtitle
        self.customLandmarkLatitude = customLandmarkCoordinate?.latitude
        self.customLandmarkLongitude = customLandmarkCoordinate?.longitude
        self.customLandmarkSystemImage = customLandmarkSystemImage
        self.filter = filter
        self.keyword = keyword
        self.focusedLotID = focusedLotID
    }
}

/// Non-reactive reference box so `ParkingSearchDrawerView` publishes its latest snapshot
/// to `RootNavigationShellView` with zero parent body re-evaluation.
@MainActor
public final class SHParkingSessionBox {
    public var snapshot: SHParkingSessionSnapshot

    public init(snapshot: SHParkingSessionSnapshot = SHParkingSessionSnapshot()) {
        self.snapshot = snapshot
    }
}

/// Three-Vehicle Offline + Keyless Live Parking Search Drawer.
/// Designed to sit seamlessly inside `SHAppleMapsGlassDrawerContainer` (via `.shDrawerNavigationBackground()`)
/// or as a standalone `.sheet`. Supports Near-Me, Near-Destination & Custom Landmark anchors, Car / BigBike / Scooter switching,
/// mechanical/height/EV/free/live-space filters, and 1-tap Navigate or Add-as-Waypoint actions.
public struct ParkingSearchDrawerView: View {
    private struct LandmarkAnchor: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let subtitle: String
        let coordinate: CLLocationCoordinate2D
        let systemImage: String

        static func == (lhs: LandmarkAnchor, rhs: LandmarkAnchor) -> Bool {
            lhs.id == rhs.id &&
            lhs.title == rhs.title &&
            lhs.coordinate.latitude == rhs.coordinate.latitude &&
            lhs.coordinate.longitude == rhs.coordinate.longitude
        }
    }

    private struct QueryKey: Equatable {
        let anchor: SHParkingSearchAnchor
        let customLandmarkID: String?
        let vehicleMode: SHVehicleMode
        let radiusMeters: Double
        let keyword: String
    }

    private enum PendingSheetAction {
        case navigate(SHParkingLotItem)
        case addWaypoint(SHParkingLotItem)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.shRequestGlassDrawerDetent) private var requestGlassDrawerDetent
    @FocusState private var isSearchFieldFocused: Bool

    public let userCoordinate: CLLocationCoordinate2D
    public let destinationCoordinate: CLLocationCoordinate2D?
    public let destinationTitle: String
    public let vehicleHeightMeters: Double
    public let theme: ThemeManager
    public let repository: any SHParkingRepository
    public let liveService: SHParkingLiveAvailabilityService
    public var nav: NavSessionController? = nil
    public var mapVault: ShioriMapVault? = nil
    public var reportService: SHFeedbackReportService? = nil
    public var externalFocusedLotID: Int64? = nil
    public var externalFocusedLotTapTrigger: Int = 0
    public let onExploreStateChanged: ((SHMapParkingExploreState) -> Void)?
    public let onRevealMap: (() -> Void)?
    public let onNavigateToLot: ((SHParkingLotItem) -> Void)?
    public let onNavigateFromDetail: ((SHParkingLotItem) -> Void)?
    public let onAddAsWaypoint: ((SHParkingLotItem) -> Void)?
    public let onBack: (() -> Void)?
    public let onCloseAll: (() -> Void)?
    public let onRequestDismiss: (() -> Void)?
    public let sessionBox: SHParkingSessionBox?

    @State private var searchAnchor: SHParkingSearchAnchor
    @State private var customLandmark: LandmarkAnchor? = nil
    @State private var landmarkSuggestions: [LandmarkAnchor] = []
    @State private var isSearchingLandmarks: Bool = false
    @State private var filter: SHParkingFilterOptions
    @State private var keyword: String = ""
    @State private var rawLots: [SHParkingLotItem] = []
    @State private var availabilities: [String: SHParkingAvailabilitySnapshot] = [:]
    @State private var isLoadingOffline: Bool = false
    @State private var isLoadingLive: Bool = false
    @State private var focusedLotID: Int64? = nil
    @State private var cameraFitMode: SHMapParkingExploreState.CameraFitMode = .overviewAll
    @State private var cameraFitTrigger: Int = 0
    @State private var selectedLotForDetail: SHParkingLotItem?
    @State private var pendingSheetAction: PendingSheetAction?

    private var hasActiveFilters: Bool {
        filter.onlyWithLiveAvailability
            || filter.onlyFree
            || filter.onlyEVCharging
            || filter.onlyHeavyMotoFriendlyOrDedicated
            || filter.excludeMechanical
            || (filter.minHeightMeters ?? 0) > 0.1
    }

    private var activeAnchorCoordinate: CLLocationCoordinate2D {
        if let customLandmark {
            return customLandmark.coordinate
        }
        if searchAnchor == .nearDestination, let dest = destinationCoordinate {
            return dest
        }
        return userCoordinate
    }

    private var queryKey: QueryKey {
        QueryKey(
            anchor: searchAnchor,
            customLandmarkID: customLandmark?.id,
            vehicleMode: filter.vehicleMode,
            radiusMeters: filter.radiusMeters,
            keyword: keyword
        )
    }

    private var displayedLots: [SHParkingLotItem] {
        let filtered = rawLots.filter { lot in
            filter.matches(lot, availability: availabilities[lot.liveLookupKey])
        }
        return filter.sort(filtered, availabilities: availabilities)
    }

    public init(
        userCoordinate: CLLocationCoordinate2D,
        destinationCoordinate: CLLocationCoordinate2D? = nil,
        destinationTitle: String = "",
        initialLandmarkTitle: String? = nil,
        initialLandmarkCoordinate: CLLocationCoordinate2D? = nil,
        initialVehicleMode: SHVehicleMode = .car,
        vehicleHeightMeters: Double = 0.0,
        initialSnapshot: SHParkingSessionSnapshot? = nil,
        sessionBox: SHParkingSessionBox? = nil,
        theme: ThemeManager,
        repository: any SHParkingRepository,
        liveService: SHParkingLiveAvailabilityService = .shared,
        nav: NavSessionController? = nil,
        mapVault: ShioriMapVault? = nil,
        reportService: SHFeedbackReportService? = nil,
        externalFocusedLotID: Int64? = nil,
        externalFocusedLotTapTrigger: Int = 0,
        onExploreStateChanged: ((SHMapParkingExploreState) -> Void)? = nil,
        onRevealMap: (() -> Void)? = nil,
        onNavigateToLot: ((SHParkingLotItem) -> Void)? = nil,
        onNavigateFromDetail: ((SHParkingLotItem) -> Void)? = nil,
        onAddAsWaypoint: ((SHParkingLotItem) -> Void)? = nil,
        onBack: (() -> Void)? = nil,
        onCloseAll: (() -> Void)? = nil,
        onRequestDismiss: (() -> Void)? = nil
    ) {
        self.userCoordinate = userCoordinate
        self.destinationCoordinate = destinationCoordinate ?? initialSnapshot?.anchorDestinationCoordinate
        self.destinationTitle = !destinationTitle.isEmpty ? destinationTitle : (initialSnapshot?.anchorDestinationTitle ?? "")
        self.vehicleHeightMeters = vehicleHeightMeters
        self.theme = theme
        self.repository = repository
        self.liveService = liveService
        self.nav = nav
        self.mapVault = mapVault
        self.reportService = reportService
        self.externalFocusedLotID = externalFocusedLotID
        self.externalFocusedLotTapTrigger = externalFocusedLotTapTrigger
        self.onExploreStateChanged = onExploreStateChanged
        self.onRevealMap = onRevealMap
        self.onNavigateToLot = onNavigateToLot
        self.onNavigateFromDetail = onNavigateFromDetail
        self.onAddAsWaypoint = onAddAsWaypoint
        self.onBack = onBack
        self.onCloseAll = onCloseAll
        self.onRequestDismiss = onRequestDismiss
        self.sessionBox = sessionBox

        if let snap = initialSnapshot {
            self._searchAnchor = State(initialValue: snap.searchAnchor)
            if let lmTitle = snap.customLandmarkTitle,
               let lmCoord = snap.customLandmarkCoordinate,
               CLLocationCoordinate2DIsValid(lmCoord) {
                self._customLandmark = State(initialValue: LandmarkAnchor(
                    id: snap.customLandmarkID ?? "restored_\(lmTitle)_\(Int(lmCoord.latitude * 10000))_\(Int(lmCoord.longitude * 10000))",
                    title: lmTitle,
                    subtitle: snap.customLandmarkSubtitle,
                    coordinate: lmCoord,
                    systemImage: snap.customLandmarkSystemImage
                ))
            } else {
                self._customLandmark = State(initialValue: nil)
            }
            self._filter = State(initialValue: snap.filter)
            self._keyword = State(initialValue: snap.keyword)
            self._focusedLotID = State(initialValue: snap.focusedLotID)
        } else {
            let startAnchor: SHParkingSearchAnchor = (destinationCoordinate != nil) ? .nearDestination : .nearbyMe
            self._searchAnchor = State(initialValue: startAnchor)
            if let lmTitle = initialLandmarkTitle,
               let lmCoord = initialLandmarkCoordinate,
               CLLocationCoordinate2DIsValid(lmCoord) {
                self._customLandmark = State(initialValue: LandmarkAnchor(
                    id: "init_\(lmTitle)_\(Int(lmCoord.latitude * 10000))_\(Int(lmCoord.longitude * 10000))",
                    title: lmTitle,
                    subtitle: "",
                    coordinate: lmCoord,
                    systemImage: "mappin.and.ellipse"
                ))
            } else {
                self._customLandmark = State(initialValue: nil)
            }
            self._filter = State(initialValue: SHParkingFilterOptions(
                vehicleMode: initialVehicleMode,
                radiusMeters: 1500,
                excludeMechanical: initialVehicleMode == .bigBike,
                minHeightMeters: vehicleHeightMeters > 0.1 ? vehicleHeightMeters : nil,
                sortOrder: initialVehicleMode == .bigBike ? .heavyMotoPriority : .distance
            ))
        }
    }

    @MainActor
    private static var activeWindowViewportSize: CGSize {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        if let windowSize = activeScene?.windows.first(where: { $0.isKeyWindow })?.bounds.size
            ?? activeScene?.windows.first?.bounds.size,
           windowSize.width > 0, windowSize.height > 0 {
            return windowSize
        }
        return activeScene?.screen.bounds.size ?? CGSize(width: 393, height: 852)
        #else
        return CGSize(width: 393, height: 852)
        #endif
    }

    private func currentSessionSnapshot() -> SHParkingSessionSnapshot {
        SHParkingSessionSnapshot(
            searchAnchor: searchAnchor,
            anchorDestinationCoordinate: destinationCoordinate,
            anchorDestinationTitle: destinationTitle,
            customLandmarkID: customLandmark?.id,
            customLandmarkTitle: customLandmark?.title,
            customLandmarkSubtitle: customLandmark?.subtitle ?? "",
            customLandmarkCoordinate: customLandmark?.coordinate,
            customLandmarkSystemImage: customLandmark?.systemImage ?? "mappin.and.ellipse",
            filter: filter,
            keyword: keyword,
            focusedLotID: focusedLotID
        )
    }

    private func syncSessionBox() {
        sessionBox?.snapshot = currentSessionSnapshot()
    }

    private func dismissKeyboard() {
        isSearchFieldFocused = false
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    public var body: some View {
        // Structural branch depends ONLY on keyboard-invariant metrics (`verticalSizeClass` and
        // window viewport bounds) — NO `GeometryReader` inside `NavigationStack` so iOS 26
        // `UINavigationBar` safe-area layout stays strictly above the controls.
        let isLandscapeCompact = (verticalSizeClass == .compact)
        let windowViewport = Self.activeWindowViewportSize
        let isUltraShortPortrait = !isLandscapeCompact && SHLayout.isUltraShortPortrait(viewport: windowViewport)
        let foldHeaderIntoScroll = isLandscapeCompact || isUltraShortPortrait
        let compactChrome = foldHeaderIntoScroll || SHLayout.isShortPortrait(viewport: windowViewport)
        let lots = displayedLots

        NavigationStack {
            Group {
                if foldHeaderIntoScroll {
                    // Landscape side drawer or ultra-short outer display:
                    // fold all top filter controls into the unified ScrollView so cards stay generously visible!
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                topFilterControls(compact: true)

                                resultsBodyItems(lots: lots, compact: true)
                            }
                            .padding(.top, 4)
                            .padding(.bottom, 20)
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .shDrawerScrollBottomInset()
                        .refreshable {
                            await performQuery(forceLiveRefresh: true)
                        }
                        .onChange(of: focusedLotID) { _, newID in
                            guard let newID else { return }
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                } else {
                    VStack(spacing: compactChrome ? 6 : 8) {
                        topFilterControls(compact: compactChrome)

                        resultsContent(lots: lots)
                    }
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .shDrawerNavigationBackground(managesScrollBottomInset: true)
            .navigationTitle(theme.tr("找停車場", "Find Parking", "駐車場検索"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if let onBack {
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
                        .accessibilityLabel(theme.tr("返回上一頁", "Back to Previous Page", "前の画面に戻る"))
                    }
                    sortMenuButton
                    if onBack == nil {
                        Button {
                            dismissKeyboard()
                            #if canImport(UIKit)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            #endif
                            cameraFitMode = .overviewAll
                            cameraFitTrigger &+= 1
                            emitExploreState()
                            onRevealMap?()
                        } label: {
                            Image(systemName: "viewfinder")
                                .font(.body.weight(.semibold))
                        }
                        .accessibilityLabel(theme.tr("在地圖全覽全部停車場", "Fit All Parking on Map", "地図で駐車場全体を表示"))
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if onBack != nil {
                        Button {
                            dismissKeyboard()
                            #if canImport(UIKit)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            #endif
                            cameraFitMode = .overviewAll
                            cameraFitTrigger &+= 1
                            emitExploreState()
                            onRevealMap?()
                        } label: {
                            Image(systemName: "viewfinder")
                                .font(.body.weight(.semibold))
                        }
                        .accessibilityLabel(theme.tr("在地圖全覽全部停車場", "Fit All Parking on Map", "地図で駐車場全体を表示"))
                    }
                    Button(theme.tr("關閉", "Close", "閉じる")) {
                        dismissKeyboard()
                        if let onCloseAll {
                            onCloseAll()
                        } else {
                            closeDrawer()
                        }
                    }
                    .bold()
                }
            }
        }
        .onChange(of: isSearchFieldFocused) { _, focused in
            if focused {
                requestGlassDrawerDetent(.large)
            }
        }
        .sheet(item: $selectedLotForDetail, onDismiss: {
            executePendingSheetActionIfNeeded()
        }) { lot in
            ParkingDetailSheetView(
                lot: lot,
                vehicleMode: filter.vehicleMode,
                vehicleHeightMeters: vehicleHeightMeters,
                theme: theme,
                initialAvailability: availabilities[lot.liveLookupKey],
                liveService: liveService,
                nav: nav,
                mapVault: mapVault,
                reportService: reportService,
                showsBackButton: true,
                onNavigateToLot: (onNavigateFromDetail != nil || onNavigateToLot != nil) ? { chosen in
                    pendingSheetAction = .navigate(chosen)
                } : nil,
                onAddAsWaypoint: onAddAsWaypoint.map { _ in
                    { chosen in
                        pendingSheetAction = .addWaypoint(chosen)
                    }
                }
            )
            .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
            .preferredColorScheme(theme.effectiveDarkMapMode ? .dark : .light)
            .presentationDragIndicator(.visible)
        }
        .onChange(of: searchAnchor) { _, _ in
            if customLandmark != nil {
                customLandmark = nil
            }
            cameraFitMode = .overviewAll
            cameraFitTrigger &+= 1
            emitExploreState()
        }
        .onChange(of: filter) { _, _ in
            if let fid = focusedLotID, !displayedLots.contains(where: { $0.id == fid }) {
                focusedLotID = displayedLots.first?.id
            }
            emitExploreState()
        }
        .onChange(of: externalFocusedLotTapTrigger) { _, _ in
            guard let tappedID = externalFocusedLotID,
                  let tappedLot = displayedLots.first(where: { $0.id == tappedID }) else { return }
            #if canImport(UIKit)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            if focusedLotID == tappedID {
                selectedLotForDetail = tappedLot
            } else {
                focusedLotID = tappedID
                cameraFitMode = .focusAnchorAndSelectedLot
                cameraFitTrigger &+= 1
                emitExploreState()
            }
        }
        .onAppear {
            syncSessionBox()
            emitExploreState()
        }
        .onChange(of: currentSessionSnapshot()) { _, newSnap in
            sessionBox?.snapshot = newSnap
        }
        .task(id: queryKey) {
            await performQuery(forceLiveRefresh: false)
        }
    }

    // MARK: - Top Controls

    @ViewBuilder
    private func topFilterControls(compact: Bool) -> some View {
        let hPad: CGFloat = compact ? 12 : 16
        VStack(spacing: compact ? 6 : 10) {
            if destinationCoordinate != nil {
                anchorPicker(horizontalPadding: hPad)
            }

            if let pinned = customLandmark {
                pinnedLandmarkBanner(pinned, horizontalPadding: hPad)
            }

            vehicleModePicker(horizontalPadding: hPad)

            searchBarRow(horizontalPadding: hPad)

            filterChipsBar(horizontalPadding: hPad)
        }
    }

    private func pinnedLandmarkBanner(_ landmark: LandmarkAnchor, horizontalPadding: CGFloat = 16) -> some View {
        HStack(spacing: 8) {
            Image(systemName: landmark.systemImage)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Color.blue.gradient, in: Circle())

            VStack(alignment: .leading, spacing: 1) {
                Text(theme.tr(
                    "「\(landmark.title)」周邊停車場",
                    "Parking near \(landmark.title)",
                    "\(landmark.title) 周辺の駐車場"
                ))
                .font(.caption.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)

                if !landmark.subtitle.isEmpty {
                    Text(landmark.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Button {
                #if canImport(UIKit)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                #endif
                withAnimation(.spring(duration: 0.24)) {
                    customLandmark = nil
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .shMinimumTouchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(theme.tr("清除地標基準", "Clear Landmark Anchor", "目印をクリア"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.blue.opacity(0.32), lineWidth: 0.8)
        )
        .padding(.horizontal, horizontalPadding)
    }

    private func anchorPicker(horizontalPadding: CGFloat = 16) -> some View {
        Picker(theme.tr("搜尋範圍基準", "Search Around", "検索基準"), selection: $searchAnchor) {
            Text(SHParkingSearchAnchor.nearbyMe.localizedTitle(theme.appLanguage))
                .tag(SHParkingSearchAnchor.nearbyMe)
            Text(destinationTitle.isEmpty
                 ? SHParkingSearchAnchor.nearDestination.localizedTitle(theme.appLanguage)
                 : theme.tr("終點・\(destinationTitle)", "Dest · \(destinationTitle)", "目的地・\(destinationTitle)"))
                .tag(SHParkingSearchAnchor.nearDestination)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, horizontalPadding)
    }

    private func vehicleModePicker(horizontalPadding: CGFloat = 16) -> some View {
        HStack(spacing: 8) {
            ForEach(SHVehicleMode.allCases) { mode in
                let isSelected = (filter.vehicleMode == mode)
                Button {
                    #if canImport(UIKit)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                    withAnimation(.spring(duration: 0.24)) {
                        filter.vehicleMode = mode
                        if mode == .bigBike && filter.sortOrder == .distance {
                            filter.excludeMechanical = true
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.sfSymbolName)
                            .font(.caption.bold())
                        Text(localizedVehicleLabel(mode))
                            .font(.caption.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .padding(.horizontal, 6)
                    .foregroundStyle(isSelected ? .white : .primary)
                    .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                    .background(
                        isSelected ? vehicleAccent(mode) : Color.primary.opacity(0.08),
                        in: Capsule(style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, horizontalPadding)
    }

    private func searchBarRow(horizontalPadding: CGFloat = 16) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    theme.tr("搜尋停車場、地標或地址…", "Search parking, landmark, or address…", "駐車場・施設・住所を検索…"),
                    text: $keyword
                )
                .focused($isSearchFieldFocused)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .writingToolsBehavior(.disabled)
                .submitLabel(.search)
                .onSubmit {
                    dismissKeyboard()
                }
                if !keyword.isEmpty {
                    Button {
                        keyword = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .shMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("清除關鍵字", "Clear Search", "クリア"))
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, keyword.isEmpty ? 12 : 2)
            .frame(minHeight: SHLayout.minTouchTarget)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSearchFieldFocused ? Color.blue.opacity(0.55) : Color.primary.opacity(0.08),
                        lineWidth: isSearchFieldFocused ? 1.2 : 0.6
                    )
            )

            if isSearchFieldFocused {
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
            } else {
                Menu {
                    ForEach([500.0, 1000.0, 1500.0, 3000.0, 5000.0], id: \.self) { radius in
                        Button {
                            filter.radiusMeters = radius
                        } label: {
                            HStack {
                                Text(radius >= 1000
                                     ? (radius.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(radius / 1000)) km" : String(format: "%.1f km", radius / 1000.0))
                                     : "\(Int(radius)) m")
                                if filter.radiusMeters == radius {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(filter.radiusMeters >= 1000
                             ? String(format: "%.1fkm", filter.radiusMeters / 1000.0)
                             : "\(Int(filter.radiusMeters))m")
                            .font(.caption.bold().monospacedDigit())
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
                    )
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(
                    filter.radiusMeters >= 1000
                        ? theme.tr(
                            "搜尋半徑：\(String(format: "%.1f", filter.radiusMeters / 1000.0)) 公里",
                            "Search radius: \(String(format: "%.1f", filter.radiusMeters / 1000.0)) km",
                            "検索半径：\(String(format: "%.1f", filter.radiusMeters / 1000.0)) km"
                        )
                        : theme.tr(
                            "搜尋半徑：\(Int(filter.radiusMeters)) 公尺",
                            "Search radius: \(Int(filter.radiusMeters)) m",
                            "検索半径：\(Int(filter.radiusMeters)) m"
                        )
                )
            }
        }
        .padding(.horizontal, horizontalPadding)
    }

    private func filterChipsBar(horizontalPadding: CGFloat = 16) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                filterChip(
                    title: theme.tr("僅看空位", "Open Now", "空車のみ"),
                    systemImage: "dot.radiowaves.left.and.right",
                    isOn: $filter.onlyWithLiveAvailability,
                    tint: .green
                )

                if filter.vehicleMode == .bigBike {
                    filterChip(
                        title: theme.tr("重機專用／友善", "BigBike Friendly", "大型二輪推奨"),
                        systemImage: "checkmark.seal.fill",
                        isOn: $filter.onlyHeavyMotoFriendlyOrDedicated,
                        tint: .teal
                    )
                }

                filterChip(
                    title: theme.tr("排除機械車位", "No Mechanical", "機械式除外"),
                    systemImage: "exclamationmark.triangle",
                    isOn: $filter.excludeMechanical,
                    tint: .orange
                )

                filterChip(
                    title: theme.tr("免費停車", "Free", "無料"),
                    systemImage: "sparkles",
                    isOn: $filter.onlyFree,
                    tint: .mint
                )

                filterChip(
                    title: theme.tr("充電樁", "EV Charge", "EV充電"),
                    systemImage: "bolt.car.fill",
                    isOn: $filter.onlyEVCharging,
                    tint: .cyan
                )
            }
            .padding(.horizontal, horizontalPadding)
        }
        .scrollIndicators(.hidden)
    }

    private var sortMenuButton: some View {
        Menu {
            ForEach(SHParkingSortOrder.allCases) { order in
                Button {
                    filter.sortOrder = order
                } label: {
                    HStack {
                        Text(order.localizedTitle(theme.appLanguage))
                        if filter.sortOrder == order {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            Divider()
            Button {
                Task { await performQuery(forceLiveRefresh: true) }
            } label: {
                Label(theme.tr("重新整理即時空位", "Refresh Live Spaces", "空き状況を更新"), systemImage: "arrow.clockwise")
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down.circle")
                .font(.body.weight(.semibold))
        }
        .accessibilityLabel(theme.tr(
            "排序：\(filter.sortOrder.localizedTitle(theme.appLanguage))",
            "Sort: \(filter.sortOrder.localizedTitle(theme.appLanguage))",
            "並び替え：\(filter.sortOrder.localizedTitle(theme.appLanguage))"
        ))
    }

    // MARK: - Results List

    @ViewBuilder
    private func landmarkSuggestionsSection(horizontalPadding: CGFloat) -> some View {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && (!landmarkSuggestions.isEmpty || isSearchingLandmarks) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.blue)
                    Text(theme.tr("以地標為中心找附近停車場", "Find Parking Around Landmark", "施設周辺の駐車場を探す"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isSearchingLandmarks {
                        ProgressView().controlSize(.mini)
                    }
                }
                .padding(.horizontal, 2)

                ForEach(landmarkSuggestions) { item in
                    Button {
                        selectLandmarkAnchor(item)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.systemImage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.blue)
                                .frame(width: 28, height: 28)
                                .background(Color.blue.opacity(0.12), in: Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 6)

                            Text(theme.tr("找附近停車", "Nearby P", "周辺駐車"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.blue)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.blue.opacity(0.14), in: Capsule())
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .shContentCardSurface(theme, cornerRadius: 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder
    private func resultsBodyItems(lots: [SHParkingLotItem], compact: Bool) -> some View {
        let hPad: CGFloat = compact ? 12 : 16
        landmarkSuggestionsSection(horizontalPadding: hPad)

        if isLoadingOffline && rawLots.isEmpty && landmarkSuggestions.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text(theme.tr("正在搜尋離線停車場…", "Searching offline parking…", "オフライン駐車場を検索中…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else if lots.isEmpty {
            if landmarkSuggestions.isEmpty {
                ContentUnavailableView {
                    Label(
                        theme.tr("附近查無符合條件的停車場", "No Matching Parking Found", "条件に合う駐車場がありません"),
                        systemImage: "parkingsign.circle"
                    )
                } description: {
                    Text(theme.tr(
                        "試著放寬篩選條件、擴大搜尋半徑、切換其他車種，或直接輸入地標名稱查詢附近停車場。",
                        "Try clearing filters, expanding search radius, switching vehicle mode, or searching a landmark.",
                        "条件を緩めるか、施設名を入力して周辺の駐車場を検索してみてください。"
                    ))
                } actions: {
                    if hasActiveFilters {
                        Button(theme.tr("重設篩選條件", "Reset Filters", "条件をリセット")) {
                            filter.onlyWithLiveAvailability = false
                            filter.onlyFree = false
                            filter.onlyEVCharging = false
                            filter.onlyHeavyMotoFriendlyOrDedicated = false
                            filter.excludeMechanical = false
                            filter.minHeightMeters = nil
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.vertical, 12)
            }
        } else {
            summaryHeaderRow(count: lots.count)
                .padding(.horizontal, hPad)

            ForEach(lots) { lot in
                let isFocused = (focusedLotID == lot.id)
                ParkingLotRowCard(
                    lot: lot,
                    vehicleMode: filter.vehicleMode,
                    vehicleHeightMeters: vehicleHeightMeters,
                    availability: availabilities[lot.liveLookupKey],
                    isFocusedOnMap: isFocused,
                    theme: theme,
                    onTapCard: {
                        dismissKeyboard()
                        #if canImport(UIKit)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        #endif
                        if isFocused {
                            selectedLotForDetail = lot
                        } else {
                            focusedLotID = lot.id
                            cameraFitMode = .focusAnchorAndSelectedLot
                            cameraFitTrigger &+= 1
                            emitExploreState()
                            onRevealMap?()
                        }
                    },
                    onOpenDetail: {
                        dismissKeyboard()
                        focusedLotID = lot.id
                        emitExploreState()
                        selectedLotForDetail = lot
                    },
                    onQuickNavigate: onNavigateToLot.map { cb in
                        {
                            focusedLotID = lot.id
                            syncSessionBox()
                            dismissKeyboard()
                            cb(lot)
                            if sessionBox == nil {
                                closeDrawer()
                            }
                        }
                    },
                    onQuickWaypoint: onAddAsWaypoint.map { cb in
                        {
                            focusedLotID = lot.id
                            syncSessionBox()
                            dismissKeyboard()
                            cb(lot)
                            if sessionBox == nil {
                                closeDrawer()
                            }
                        }
                    }
                )
                .id(lot.id)
                .padding(.horizontal, hPad)
            }
        }
    }

    @ViewBuilder
    private func resultsContent(lots: [SHParkingLotItem]) -> some View {
        if isLoadingOffline && rawLots.isEmpty && landmarkSuggestions.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text(theme.tr("正在搜尋離線停車場…", "Searching offline parking…", "オフライン駐車場を検索中…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 40)
        } else if lots.isEmpty && landmarkSuggestions.isEmpty {
            ScrollView {
                ContentUnavailableView {
                    Label(
                        theme.tr("附近查無符合條件的停車場", "No Matching Parking Found", "条件に合う駐車場がありません"),
                        systemImage: "parkingsign.circle"
                    )
                } description: {
                    Text(theme.tr(
                        "試著放寬篩選條件、擴大搜尋半徑、切換其他車種，或直接輸入地標名稱查詢附近停車場。",
                        "Try clearing filters, expanding search radius, switching vehicle mode, or searching a landmark.",
                        "条件を緩めるか、施設名を入力して周辺の駐車場を検索してみてください。"
                    ))
                } actions: {
                    if hasActiveFilters {
                        Button(theme.tr("重設篩選條件", "Reset Filters", "条件をリセット")) {
                            filter.onlyWithLiveAvailability = false
                            filter.onlyFree = false
                            filter.onlyEVCharging = false
                            filter.onlyHeavyMotoFriendlyOrDedicated = false
                            filter.excludeMechanical = false
                            filter.minHeightMeters = nil
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.vertical, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .shDrawerScrollBottomInset()
            .refreshable {
                await performQuery(forceLiveRefresh: true)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        resultsBodyItems(lots: lots, compact: false)
                    }
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .shDrawerScrollBottomInset()
                .refreshable {
                    await performQuery(forceLiveRefresh: true)
                }
                .onChange(of: focusedLotID) { _, newID in
                    guard let newID else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
    }

    private func summaryHeaderRow(count: Int) -> some View {
        HStack {
            Text({
                if let customLandmark {
                    return theme.tr(
                        "「\(customLandmark.title)」周邊 \(count) 處停車場",
                        "\(count) lots near \(customLandmark.title)",
                        "\(customLandmark.title) 周辺 \(count) 件"
                    )
                }
                if searchAnchor == .nearDestination && destinationCoordinate != nil {
                    return theme.tr(
                        "終點周邊找到 \(count) 處停車場",
                        "\(count) lots near destination",
                        "目的地周辺 \(count) 件"
                    )
                }
                return theme.tr(
                    "找到 \(count) 處停車場",
                    "\(count) parking lots found",
                    "\(count) 件の駐車場"
                )
            }())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

            Spacer()

            if isLoadingLive {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text(theme.tr("更新空位中", "Updating live…", "空き取得中"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Helpers & Async Orchestration

    private func filterChip(
        title: String,
        systemImage: String,
        isOn: Binding<Bool>,
        tint: Color
    ) -> some View {
        Button {
            withAnimation(.spring(duration: 0.22)) {
                isOn.wrappedValue.toggle()
            }
        } label: {
            Label(title, systemImage: systemImage)
                .font(.caption.bold())
                .foregroundStyle(isOn.wrappedValue ? .white : .primary)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(
                    isOn.wrappedValue ? tint : Color.primary.opacity(0.08),
                    in: Capsule(style: .continuous)
                )
                .shMinimumTouchTarget(minWidth: 44, minHeight: SHLayout.minTouchTarget)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private func vehicleAccent(_ mode: SHVehicleMode) -> Color {
        switch mode {
        case .car:     return .blue
        case .bigBike: return .orange
        case .scooter: return .purple
        }
    }

    private func localizedVehicleLabel(_ mode: SHVehicleMode) -> String {
        switch (mode, theme.appLanguage) {
        case (.car, .traditionalChinese):     return "汽車"
        case (.car, .english):                return "Car"
        case (.car, .japanese):               return "自動車"
        case (.bigBike, .traditionalChinese): return "大型重機"
        case (.bigBike, .english):            return "BigBike"
        case (.bigBike, .japanese):           return "大型二輪"
        case (.scooter, .traditionalChinese): return "白牌機車"
        case (.scooter, .english):            return "Scooter"
        case (.scooter, .japanese):           return "原付・小型"
        }
    }

    private func executePendingSheetActionIfNeeded() {
        guard let action = pendingSheetAction else { return }
        pendingSheetAction = nil
        switch action {
        case .navigate(let lot):
            focusedLotID = lot.id
            syncSessionBox()
            dismissKeyboard()
            if let onNavigateFromDetail {
                onNavigateFromDetail(lot)
            } else {
                onNavigateToLot?(lot)
                if sessionBox == nil {
                    closeDrawer()
                }
            }
        case .addWaypoint(let lot):
            focusedLotID = lot.id
            syncSessionBox()
            dismissKeyboard()
            onAddAsWaypoint?(lot)
            if sessionBox == nil {
                closeDrawer()
            }
        }
    }

    private func closeDrawer() {
        if let onRequestDismiss {
            onRequestDismiss()
        } else {
            dismiss()
        }
    }

    private func selectLandmarkAnchor(_ landmark: LandmarkAnchor) {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        withAnimation(.spring(duration: 0.24)) {
            customLandmark = landmark
            landmarkSuggestions = []
            keyword = ""
            focusedLotID = nil
            cameraFitMode = .overviewAll
            cameraFitTrigger &+= 1
        }
        emitExploreState()
        onRevealMap?()
    }

    private func emitExploreState() {
        guard let onExploreStateChanged else { return }
        let lots = displayedLots
        let kind: SHMapParkingExploreState.AnchorKind
        let title: String
        if let lm = customLandmark {
            kind = .landmark
            title = lm.title
        } else if searchAnchor == .nearDestination, destinationCoordinate != nil {
            kind = .destination
            title = destinationTitle.isEmpty ? theme.tr("目的地", "Destination", "目的地") : destinationTitle
        } else {
            kind = .user
            title = theme.tr("目前位置", "My Location", "現在地")
        }
        let focusedLot = focusedLotID.flatMap { id in lots.first(where: { $0.id == id }) }
        let distText: String = {
            guard let lot = focusedLot else { return "" }
            return SHParkingLotItem.formatDistanceWithWalk(lot.distanceMeters, lang: theme.appLanguage)
        }()
        onExploreStateChanged(SHMapParkingExploreState(
            isActive: true,
            anchorCoordinate: activeAnchorCoordinate,
            anchorTitle: title,
            anchorKind: kind,
            searchRadiusMeters: filter.radiusMeters,
            lots: lots,
            focusedLotID: focusedLot?.id,
            focusedLotDistanceText: distText,
            cameraFitMode: cameraFitMode,
            cameraFitTrigger: cameraFitTrigger
        ))
    }

    private func searchLandmarks(keyword trimmed: String, near anchor: CLLocationCoordinate2D) async -> [LandmarkAnchor] {
        guard trimmed.count >= 2 else { return [] }
        async let poisTask = ShioriMapEngine.shared.searchPoi(
            keyword: trimmed,
            near: anchor,
            radiusMeters: 150_000,
            limit: 6
        )
        async let addrsTask = ShioriMapEngine.shared.searchAddress(trimmed, limit: 4)

        // Optional crossroad detection (e.g. "仁愛路 敦化南路" / "忠孝東路x敦化南路")
        let crossParts = trimmed
            .replacingOccurrences(of: "×", with: " ")
            .replacingOccurrences(of: "與", with: " ")
            .replacingOccurrences(of: "/", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        let intersections: [SHIntersectionItem]
        if crossParts.count == 2 && crossParts[0].count >= 2 && crossParts[1].count >= 2 {
            intersections = await ShioriMapEngine.shared.searchIntersection(roadA: crossParts[0], roadB: crossParts[1])
        } else {
            intersections = []
        }

        let (pois, addrs) = await (poisTask, addrsTask)
        guard !Task.isCancelled else { return [] }

        var candidates: [LandmarkAnchor] = []
        func appendDedup(_ item: LandmarkAnchor) {
            guard candidates.count < 5 else { return }
            let dup = candidates.contains { existing in
                SHParkingLotItem.haversineMeters(existing.coordinate, item.coordinate) < 40.0 &&
                existing.title.caseInsensitiveCompare(item.title) == .orderedSame
            }
            if !dup { candidates.append(item) }
        }

        for ix in intersections.prefix(2) {
            appendDedup(LandmarkAnchor(
                id: "ix_\(ix.roadA)_\(ix.roadB)_\(Int(ix.coordinate.latitude * 10000))",
                title: ix.description.isEmpty ? "\(ix.roadA) × \(ix.roadB)" : ix.description,
                subtitle: theme.tr("交叉路口", "Intersection", "交差点"),
                coordinate: ix.coordinate,
                systemImage: "arrow.triangle.branch"
            ))
        }
        for poi in pois {
            let fullTitle = poi.branchName.isEmpty ? poi.name : "\(poi.name)（\(poi.branchName)）"
            appendDedup(LandmarkAnchor(
                id: "poi_\(poi.id)",
                title: fullTitle,
                subtitle: poi.address,
                coordinate: poi.coordinate,
                systemImage: "mappin.and.ellipse"
            ))
        }
        for addr in addrs {
            appendDedup(LandmarkAnchor(
                id: "addr_\(addr.fullAddress)",
                title: addr.fullAddress,
                subtitle: "\(addr.county)\(addr.town)",
                coordinate: addr.coordinate,
                systemImage: "house.fill"
            ))
        }

        // Online MapKit fallback when offline index returns < 3 hits (e.g., new stores or English landmark names)
        if candidates.count < 3 && !Task.isCancelled {
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = trimmed
            req.region = MKCoordinateRegion(
                center: anchor,
                latitudinalMeters: 80_000,
                longitudinalMeters: 80_000
            )
            if let resp = try? await MKLocalSearch(request: req).start(), !Task.isCancelled {
                for mapItem in resp.mapItems.prefix(4) {
                    let coord = mapItem.placemark.coordinate
                    guard coord.latitude.isFinite, coord.longitude.isFinite else { continue }
                    let name = mapItem.name ?? trimmed
                    let sub = [
                        mapItem.placemark.administrativeArea,
                        mapItem.placemark.locality,
                        mapItem.placemark.thoroughfare,
                        mapItem.placemark.subThoroughfare
                    ].compactMap { $0 }.joined()
                    appendDedup(LandmarkAnchor(
                        id: "mk_\(name)_\(Int(coord.latitude * 10000))_\(Int(coord.longitude * 10000))",
                        title: name,
                        subtitle: sub,
                        coordinate: coord,
                        systemImage: "mappin.circle.fill"
                    ))
                }
            }
        }
        return Array(candidates.prefix(4))
    }

    private func performQuery(forceLiveRefresh: Bool) async {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKeyword.isEmpty && !forceLiveRefresh {
            do {
                try await Task.sleep(for: .milliseconds(180))
            } catch {
                return
            }
        }
        guard !Task.isCancelled else { return }
        isLoadingOffline = true
        let anchor = activeAnchorCoordinate
        let results: [SHParkingLotItem]
        if trimmedKeyword.isEmpty {
            landmarkSuggestions = []
            isSearchingLandmarks = false
            results = await repository.nearbyParkingLots(
                center: anchor,
                radiusMeters: filter.radiusMeters,
                vehicleMode: filter.vehicleMode,
                limit: 80
            )
        } else {
            isSearchingLandmarks = true
            async let lotsTask = repository.searchParkingLots(
                keyword: trimmedKeyword,
                center: anchor,
                radiusMeters: max(filter.radiusMeters, 15_000),
                vehicleMode: filter.vehicleMode,
                limit: 60
            )
            async let lmTask = searchLandmarks(keyword: trimmedKeyword, near: anchor)
            let (lotsRes, lmRes) = await (lotsTask, lmTask)
            guard !Task.isCancelled else { return }
            results = lotsRes
            landmarkSuggestions = lmRes
            isSearchingLandmarks = false
        }
        guard !Task.isCancelled else { return }
        rawLots = results
        isLoadingOffline = false
        let currentVisible = displayedLots
        if let currentFocus = focusedLotID, currentVisible.contains(where: { $0.id == currentFocus }) {
            // Keep existing focused lot
        } else {
            focusedLotID = currentVisible.first?.id
        }
        cameraFitMode = .overviewAll
        cameraFitTrigger &+= 1
        emitExploreState()

        let liveEligible = results.filter(\.supportsLiveAvailability)
        guard !liveEligible.isEmpty else { return }
        isLoadingLive = true
        let fetched = await liveService.availabilities(for: liveEligible, forceRefresh: forceLiveRefresh)
        guard !Task.isCancelled else { return }
        for (k, v) in fetched {
            availabilities[k] = v
        }
        isLoadingLive = false
    }
}

// MARK: - Extracted Row Card Subview

private struct ParkingLotRowCard: View {
    let lot: SHParkingLotItem
    let vehicleMode: SHVehicleMode
    let vehicleHeightMeters: Double
    let availability: SHParkingAvailabilitySnapshot?
    let isFocusedOnMap: Bool
    let theme: ThemeManager
    let onTapCard: () -> Void
    let onOpenDetail: () -> Void
    let onQuickNavigate: (() -> Void)?
    let onQuickWaypoint: (() -> Void)?

    private var liveBadge: (text: String, background: Color, foreground: Color)? {
        guard let snap = availability else { return nil }
        let level = snap.effectiveCongestion(for: vehicleMode, totalCapacity: lot.totalSpaces(for: vehicleMode))
        let fg: Color = (level == .moderate) ? .black : .white
        if let n = snap.availableSpaces(for: vehicleMode) {
            return (theme.tr("餘 \(n)", "\(n) open", "空 \(n)"), level.color, fg)
        }
        if level != .unknown {
            return (level.localizedLabel(theme.appLanguage), level.color, fg)
        }
        return nil
    }

    private var detailAccessibilityLabel: String {
        let distanceText = SHParkingLotItem.formatDistance(lot.distanceMeters, lang: theme.appLanguage)
        if let badge = liveBadge {
            return theme.tr(
                "查看 \(lot.name) 停車場詳情，距離 \(distanceText)，\(badge.text)",
                "View parking details for \(lot.name), \(distanceText) away, \(badge.text)",
                "\(lot.name) の駐車場詳細を表示、距離 \(distanceText)、\(badge.text)"
            )
        }
        return theme.tr(
            "查看 \(lot.name) 停車場詳情，距離 \(distanceText)",
            "View parking details for \(lot.name), \(distanceText) away",
            "\(lot.name) の駐車場詳細を表示、距離 \(distanceText)"
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(lot.name)
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        if !lot.displayAddress.isEmpty {
                            Text(lot.displayAddress)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 4) {
                        Text(SHParkingLotItem.formatDistanceWithWalk(lot.distanceMeters, lang: theme.appLanguage))
                            .font(.caption.weight(.heavy).monospacedDigit())
                            .foregroundStyle(isFocusedOnMap ? Color.blue : theme.routeGlowColor)
                            .lineLimit(1)

                        if let badge = liveBadge {
                            Text(badge.text)
                                .font(.caption2.weight(.black).monospacedDigit())
                                .foregroundStyle(badge.foreground)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(badge.background, in: Capsule())
                        }
                    }
                }

                // Metadata & 3-vehicle badges (horizontally scrollable to prevent 375pt wrapping/overflow)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        Text(lot.structureType.localizedLabel(theme.appLanguage))
                            .font(.caption2.bold())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.08), in: Capsule())

                        if lot.carSpaces > 0 {
                            Label("\(lot.carSpaces)", systemImage: "car.fill")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.blue)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if lot.scooterSpaces > 0 {
                            Label("\(lot.scooterSpaces)", systemImage: "moped.fill")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.purple)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if vehicleMode == .bigBike || lot.heavyMotoTier == .dedicated || lot.isMechanical {
                            Label(lot.heavyMotoTier.shortBadge(theme.appLanguage), systemImage: lot.heavyMotoTier.sfSymbolName)
                                .font(.caption2.bold())
                                .foregroundStyle(lot.heavyMotoTier.tintColor)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if lot.evSpaces > 0 {
                            Image(systemName: "bolt.car.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                                .accessibilityLabel(theme.tr(
                                    "附設充電樁（\(lot.evSpaces) 格）",
                                    "EV Charging (\(lot.evSpaces) spaces)",
                                    "EV充電あり（\(lot.evSpaces)台）"
                                ))
                        }
                        if lot.exceedsHeightLimit(vehicleHeightMeters: vehicleHeightMeters) {
                            Label(String(format: "%.1fm", lot.maxHeightMeters), systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.bold())
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .scrollIndicators(.hidden)

                if !lot.feeSummary.isEmpty {
                    Text(lot.feeSummary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapCard)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(detailAccessibilityLabel)

            if onQuickNavigate != nil || onQuickWaypoint != nil {
                HStack(spacing: 6) {
                    if let onQuickNavigate {
                        Button(action: onQuickNavigate) {
                            Label(
                                lot.hasDedicatedEntrance
                                    ? theme.tr("導航至入口", "Go to Entrance", "入口へナビ")
                                    : theme.tr("導航", "Navigate", "ナビ"),
                                systemImage: "arrow.triangle.turn.up.right.diamond.fill"
                            )
                            .font(.caption.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 38)
                            .background(Color.blue.gradient, in: Capsule())
                            .shMinimumTouchTarget(minHeight: SHLayout.minTouchTarget)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            lot.hasDedicatedEntrance
                                ? theme.tr("導航至 \(lot.name) 入口", "Navigate to \(lot.name) entrance", "\(lot.name) の入口へナビ")
                                : theme.tr("導航至 \(lot.name)", "Navigate to \(lot.name)", "\(lot.name) へナビ")
                        )
                    }

                    if let onQuickWaypoint {
                        Button(action: onQuickWaypoint) {
                            Label(theme.tr("中途點", "Add Stop", "経由地"), systemImage: "plus.circle")
                                .font(.caption.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 38)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                                .shMinimumTouchTarget(minHeight: SHLayout.minTouchTarget)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("將 \(lot.name) 加入中途點", "Add \(lot.name) as stop", "\(lot.name) を経由地に追加"))
                    }

                    Spacer(minLength: 4)

                    Button(action: onOpenDetail) {
                        Text(theme.tr("詳情 ›", "Details ›", "詳細 ›"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        theme.tr(
                            "查看 \(lot.name) 詳情",
                            "View details for \(lot.name)",
                            "\(lot.name) の詳細を見る"
                        )
                    )
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shContentCardSurface(theme, cornerRadius: 18)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(isFocusedOnMap ? Color.blue.opacity(0.92) : Color.clear, lineWidth: isFocusedOnMap ? 2.0 : 0)
        )
    }
}

// MARK: - Isolated Previews

#Preview("找停車場抽屜・三車種") {
    let theme = ThemeManager()
    ParkingSearchDrawerView(
        userCoordinate: CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468),
        destinationCoordinate: CLLocationCoordinate2D(latitude: 25.03752, longitude: 121.56442),
        destinationTitle: "台北 101",
        initialVehicleMode: .bigBike,
        vehicleHeightMeters: 1.9,
        theme: theme,
        repository: SHPreviewParkingRepository(),
        onNavigateToLot: { _ in },
        onAddAsWaypoint: { _ in }
    )
}
