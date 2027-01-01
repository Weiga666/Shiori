import SwiftUI
import SwiftData
import UIKit
import CoreLocation
import UniformTypeIdentifiers
#if canImport(MediaPlayer)
import MediaPlayer
#endif
import ShioriMapCoreSwift

/// Single root dependency graph wired at `init()` time (`ARCH-01` Fix: guarantees cold-start `onOpenURL` deep links
/// immediately have live `audioManager`, `tripRecorder`, and local SwiftData `ModelContainer` without `.task` race).
@MainActor
public final class SHAppDependencies {
    public let modelContainer: ModelContainer
    public let mapManager: ShioriMapVault
    public let themeManager: ThemeManager
    public let audioManager: AudioPromptManager
    public let trackStore: TripTrackStoreActor
    public let tripRecorder: TripRecorder
    public let backupManager: BackupManager
    public let appUpdateService: SHAppUpdateService
    public let feedbackReportService: SHFeedbackReportService
    public let musicControl: SHMusicControlManager
    public let parkingStore: SHParkingOfflineSQLiteStore
    public let navSession: NavSessionController

    public init(inMemoryPreview: Bool = false) {
        let container: ModelContainer
        if inMemoryPreview {
            container = ShioriDataContainerFactory.makePreviewContainer()
        } else if let diskContainer = try? ShioriDataContainerFactory.makeContainer(inMemory: false) {
            container = diskContainer
        } else {
            container = (try? ShioriDataContainerFactory.makeContainer(inMemory: true))
                ?? ShioriDataContainerFactory.makePreviewContainer()
        }

        let map = ShioriMapVault()
        let theme = ThemeManager()
        let audio = AudioPromptManager()
        let tracks = TripTrackStoreActor()
        let recorder = TripRecorder(modelContainer: container, trackStore: tracks)
        let backup = BackupManager(modelContainer: container, trackStore: tracks)
        let appUpdate = SHAppUpdateService()
        let reports = SHFeedbackReportService(mapVault: map)
        let music = SHMusicControlManager(startMonitoring: !inMemoryPreview)
        let parking = SHParkingOfflineSQLiteStore()
        let routing: any ShioriMapRoutingClient = inMemoryPreview ? SHPreviewMapRoutingClient() : ShioriMapEngine.shared
        let telemetry: any SHTelemetryProviding = inMemoryPreview ? SHPreviewTelemetryService() : SensorFusionService()

        // Zero-extra-quota manifest piggybacking (Contract A & Contract B)
        map.onRemoteManifestResolved = { [weak appUpdate, weak reports] manifest in
            appUpdate?.ingestManifestUpdate(manifest.latest_app, triggerPromptIfEligible: true)
            reports?.ingestManifestReportsConfig(manifest.reports)
        }
        // Req #5 + #8: Audio session ducking / focus coordination between Nav voice and Music player
        audio.onAudioFocusStateChanged = { [weak music] isNavSpeaking in
            music?.handleNavigationAudioFocusChanged(isNavSpeaking: isNavSpeaking)
        }

        let nav = NavSessionController(
            routingClient: routing,
            sensorFusion: telemetry,
            themeManager: theme,
            audioManager: audio,
            tripRecorder: recorder
        )

        self.modelContainer = container
        self.mapManager = map
        self.themeManager = theme
        self.audioManager = audio
        self.trackStore = tracks
        self.tripRecorder = recorder
        self.backupManager = backup
        self.appUpdateService = appUpdate
        self.feedbackReportService = reports
        self.musicControl = music
        self.parkingStore = parking
        self.navSession = nav
    }
}

/// Bug #9 Fix: UIApplicationDelegate hook ensuring Dynamic Island & Lock Screen Live Activities
/// are immediately dismissed when the user swipes the app closed (`applicationWillTerminate`)
/// or purged on cold launch after an abrupt OS Jetsam termination.
@MainActor
public final class ShioriAppDelegate: NSObject, UIApplicationDelegate {
    public func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        NavLiveActivityController.shared.end()
        return true
    }

    public func applicationWillTerminate(_ application: UIApplication) {
        NavLiveActivityController.shared.endSynchronouslyForTermination()
    }
}

@main
public struct ShioriApp: App {
    @UIApplicationDelegateAdaptor(ShioriAppDelegate.self) private var appDelegate
    @State private var dependencies: SHAppDependencies

    public init() {
        ShioriTileURLProtocol.registerProtocol()
        _dependencies = State(initialValue: SHAppDependencies(inMemoryPreview: false))
    }

    public var body: some Scene {
        WindowGroup {
            RootNavigationShellView(
                modelContainer: dependencies.modelContainer,
                mapManager: dependencies.mapManager,
                theme: dependencies.themeManager,
                audio: dependencies.audioManager,
                backup: dependencies.backupManager,
                recorder: dependencies.tripRecorder,
                nav: dependencies.navSession,
                appUpdate: dependencies.appUpdateService,
                reportService: dependencies.feedbackReportService,
                music: dependencies.musicControl,
                parkingStore: dependencies.parkingStore
            )
            .environment(dependencies.themeManager)
            .environment(dependencies.audioManager)
            .environment(dependencies.backupManager)
            .environment(dependencies.tripRecorder)
            .environment(dependencies.navSession)
            .environment(dependencies.appUpdateService)
            .environment(dependencies.feedbackReportService)
            .environment(dependencies.musicControl)
        }
        .modelContainer(dependencies.modelContainer)
    }
}

// MARK: - Observation-Isolated Map Canvas Container (v1.0.21 Thermal Optimization)

private struct ShioriMapCanvasContainerView: View {
    let nav: NavSessionController
    let mapManager: ShioriMapVault
    let theme: ThemeManager
    let music: SHMusicControlManager
    let isSceneActive: Bool
    let isLiveRouteOverviewActive: Bool
    let isBottomControlsExpanded: Bool
    let isFooterWheelPickerExpanded: Bool
    let isPlaceActionCardVisible: Bool
    let previewBottomOcclusionHeight: CGFloat
    @Binding var isFollowingMapCamera: Bool
    @Binding var isNorthUpCamera: Bool
    let visibleParkingLots: [SHParkingLotItem]
    let parkingExploreState: SHMapParkingExploreState?
    let pendingPlacePinCoordinate: CLLocationCoordinate2D?
    let pendingPlacePinTitle: String?
    let onLongPressCoordinate: (CLLocationCoordinate2D) -> Void
    let onSelectEnforcement: (SHEnforcementDetailItem) -> Void
    let onSelectParkingLot: (SHParkingLotItem) -> Void
    let onSelectRouteStep: @MainActor (UUID) -> Void
    let onSelectAlternativeRoute: @MainActor (UUID) -> Void
    let onMapTappedBackground: () -> Void

    var body: some View {
        let isActiveNav = (nav.driveMode == .activeNavigation)
        let baseOcclusion = ShioriMapLibreView.portraitBottomHudClearance(
            isActiveNavigation: isActiveNav,
            isBottomControlsExpanded: isBottomControlsExpanded,
            isMusicExpanded: false,
            isPlaceActionCardVisible: isPlaceActionCardVisible,
            uiScale: theme.effectiveUiScale
        )
        let musicScale = min(1.22, max(0.92, theme.effectiveUiScale))
        // v3.4.6 Calibration: Because MapLibre `contentInset.bottom` lifts camera center by `0.5 * inset`,
        // expanding the slimmed music bar (~52pt external capsule / ~94pt Apple Music 2-row card) requires
        // ~2x its height in bottom inset (`116pt` / `188pt`) to hold a constant ~31–37pt gap above the card!
        // Landscape music lives in the left sidebar so central map needs 0 lift.
        let musicLift: CGFloat = (music.isExpanded && !isPlaceActionCardVisible)
            ? (music.isControllingAppleMusic ? 188.0 : 116.0) * musicScale
            : 0.0
        let bottomOcclusion = baseOcclusion + musicLift + (isFooterWheelPickerExpanded ? 165.0 : 0.0)
        let activeJunctionBuildingQuery: SHJunctionBuildingQueryRequest? = {
            guard theme.junctionFallbackMode == .firstPerson3D,
                  theme.enable3DBuildings,
                  let fallback = nav.activeJunctionFallback,
                  let geom = fallback.geometry,
                  (Swift.abs(geom.centerLatitude) > 0.1 || Swift.abs(geom.centerLongitude) > 0.1) else {
                return nil
            }
            return SHJunctionBuildingQueryRequest(
                junctionKey: fallback.junctionKey,
                centerLatitude: geom.centerLatitude,
                centerLongitude: geom.centerLongitude,
                approachHeadingDegrees: geom.approachHeadingDegrees,
                radiusMeters: geom.radiusMeters
            )
        }()
        ShioriMapLibreView(
            userCoordinate: nav.currentCoordinate,
            userHeading: nav.currentHeading,
            speedKmh: nav.currentSpeedKmh,
            isSceneActive: isSceneActive,
            isFollowingUser: $isFollowingMapCamera,
            isNorthUp: $isNorthUpCamera,
            autoRecenterAfterPan: theme.autoRecenterMapAfterPan,
            distanceToNextManeuverMeters: isActiveNav ? nav.distanceToNextManeuverMeters : nil,
            activeRouteID: nav.activeRoute?.id,
            activeRouteCoordinates: nav.activeRoute?.coordinates ?? [],
            activeRouteSteps: nav.activeRoute?.steps ?? [],
            activeRouteCurrentStepIndex: nav.currentStepIndex,
            activeRouteSegmentIndex: nav.activePolylineSegmentIndex,
            activeRouteSegmentFraction: nav.activePolylineSegmentFraction,
            destinationCoordinate: nav.destinationCoordinate,
            snappedDestinationCoordinate: nav.activeRoute?.snappedDestinationCoordinate,
            destinationTitle: nav.destinationName,
            waypointCoordinates: nav.waypoints.map(\.coordinate),
            approachingCameras: nav.approachingCameras,
            activeSectionStartCameraID: nav.activeSectionSpeedZone?.startCameraID,
            isInTunnel: nav.isInTunnel || nav.isDeadReckoningInTunnel,
            isActiveNavigation: isActiveNav,
            isRoutePreviewMode: nav.driveMode == .routePreview || isLiveRouteOverviewActive,
            isLiveStopEditorMode: isLiveRouteOverviewActive,
            alternativeRoutePolylines: nav.alternativePreviewRoutePolylines,
            previewFitBoundsTrigger: nav.previewFitBoundsTrigger,
            previewFocusCoordinate: nav.previewFocusCoordinate,
            focusedStepID: nav.focusedStepID,
            focusedStepTrigger: nav.focusedStepTrigger,
            previewBottomOcclusionHeight: nav.driveMode == .routePreview ? previewBottomOcclusionHeight : 0.0,
            theme: theme,
            mapVersionTag: mapManager.tileVersionStamp,
            performanceSettings: theme.performanceSettings,
            visibleParkingLots: visibleParkingLots,
            parkingExploreState: parkingExploreState,
            pendingPlacePinCoordinate: pendingPlacePinCoordinate,
            pendingPlacePinTitle: pendingPlacePinTitle,
            bottomHudOcclusionHeight: bottomOcclusion,
            isMusicExpanded: false,
            junctionBuildingQuery: activeJunctionBuildingQuery,
            onJunctionBuildingsExtracted: { key, buildings in
                nav.updateActiveJunctionBuildings(forKey: key, buildings: buildings)
            },
            onLongPressCoordinate: onLongPressCoordinate,
            onSelectEnforcement: onSelectEnforcement,
            onSelectParkingLot: onSelectParkingLot,
            onSelectRouteStep: onSelectRouteStep,
            onSelectAlternativeRoute: onSelectAlternativeRoute,
            onMapTappedBackground: onMapTappedBackground
        )
    }
}

/// v3.4.0 Thermal Isolation Leaf: Observes 1–10Hz `nav.currentCoordinate.latitude` ONLY inside a zero-UI leaf view
/// so `RootNavigationShellView.body` & `NavigationHUDView` NEVER re-evaluate on GPS ticks!
private struct ParkingProximityObserverView: View {
    let nav: NavSessionController
    let showParkingMapLayer: Bool
    let lastParkingQueryCoord: CLLocationCoordinate2D
    let onThresholdReached: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: nav.currentCoordinate.latitude) { _, _ in
                guard showParkingMapLayer else { return }
                if !CLLocationCoordinate2DIsValid(lastParkingQueryCoord) ||
                   SHParkingLotItem.haversineMeters(lastParkingQueryCoord, nav.currentCoordinate) >= 450.0 {
                    onThresholdReached()
                }
            }
    }
}

/// Top-level root view handling New Req #1 clean Welcome Intro screen (no import wall!),
/// 120Hz MapLibre + Minimalist Liquid Glass HUD, categorized Settings Hub, and deep links.
public struct RootNavigationShellView: View {
    public let modelContainer: ModelContainer
    public let mapManager: ShioriMapVault
    public let theme: ThemeManager
    public let audio: AudioPromptManager
    public let backup: BackupManager
    public let recorder: TripRecorder
    public let nav: NavSessionController
    public let appUpdate: SHAppUpdateService
    public let reportService: SHFeedbackReportService
    public let music: SHMusicControlManager
    public let parkingStore: SHParkingOfflineSQLiteStore

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage("shiori.hasCompletedWelcomeIntro") private var hasCompletedWelcomeIntro: Bool = false

    private enum ActiveSheet: Identifiable {
        case search
        case parking
        case voiceStudio
        case cctvNearMe
        case settings
        case developerDebug
        case vehicleManager
        case waypoints
        case parkedFinder
        case emergencyCard
        case easterEggGuide
        case musicLibraryPicker
        case appUpdateAvailable
        case enforcementDetail(SHEnforcementDetailItem)
        case parkingDetail(SHParkingLotItem)

        var id: String {
            switch self {
            case .search: return "search"
            case .parking: return "parking"
            case .voiceStudio: return "voiceStudio"
            case .cctvNearMe: return "cctvNearMe"
            case .settings: return "settings"
            case .developerDebug: return "developerDebug"
            case .vehicleManager: return "vehicleManager"
            case .waypoints: return "waypoints"
            case .parkedFinder: return "parkedFinder"
            case .emergencyCard: return "emergencyCard"
            case .easterEggGuide: return "easterEggGuide"
            case .musicLibraryPicker: return "musicLibraryPicker"
            case .appUpdateAvailable: return "appUpdateAvailable"
            case .enforcementDetail(let item): return "enforcement-\(item.id)"
            case .parkingDetail(let lot): return "parking-\(lot.id)"
            }
        }
    }

    private enum ActiveGlassDrawer: String, Identifiable {
        case search
        case parking
        case cctvNearMe
        case settings

        var id: String { rawValue }
    }

    private struct RoutePreviewRestoreSnapshot {
        let destination: CLLocationCoordinate2D
        let title: String
        let address: String
        let routes: [SHCalculatedRoute]
        let selectedRouteID: UUID?
        let weather: SHDestinationWeatherSummary?
        let waypoints: [SHRouteWaypoint]
        let destinationHint: SHDestinationHint?
    }

    private enum NavigationReturnStep {
        case search(SHSearchSessionSnapshot)
        case parking(SHParkingSessionSnapshot)
        case parkingDetail(SHParkingLotItem, vehicleMode: SHVehicleMode)
        case routePreview(RoutePreviewRestoreSnapshot)
        case routePreviewOverlay
        case placeActionCard(PendingLongPressPin)
        case sheet(ActiveSheet)
    }

    private struct PendingLongPressPin: Identifiable {
        let id = UUID()
        let coordinate: CLLocationCoordinate2D
        let title: String
        let address: String
        let destinationHint: SHDestinationHint?

        init(
            coordinate: CLLocationCoordinate2D,
            title: String,
            address: String,
            destinationHint: SHDestinationHint? = nil
        ) {
            self.coordinate = coordinate
            self.title = title
            self.address = address
            self.destinationHint = destinationHint
        }
    }

    /// v3.4.5 Non-reactive reference box for HUD touch-down timestamps & auto-hide timer task so
    /// orb press-down (`wakeHudControls` / `scheduleHudAutoHide`) NEVER triggers a `@State`-driven
    /// `RootNavigationShellView.body` re-render mid-touch!
    @MainActor
    private final class HUDInteractionClock {
        var lastTime: TimeInterval = 0
        var autoHideTask: Task<Void, Never>?
    }

    @State private var activeSheet: ActiveSheet?
    @State private var activeGlassDrawer: ActiveGlassDrawer?
    @State private var isEditingRouteStops: Bool = false
    @State private var pendingLongPressPin: PendingLongPressPin?
    @State private var isFollowingMapCamera: Bool = true
    @State private var isNorthUpCamera: Bool = false
    @State private var isHudControlsVisible: Bool = true
    @State private var isBottomControlsExpanded: Bool = false
    @State private var isFooterWheelPickerExpanded: Bool = false
    @State private var previewBottomOcclusionHeight: CGFloat = 0.0
    @State private var hudInteractionClock = HUDInteractionClock()
    @State private var showWindshieldHud: Bool = false
    @State private var parkedVehicleStore = SHParkedVehicleStore()
    @State private var dismissedMapNoticeBanner: Bool = false
    @State private var clipboardResolvedLink: SHResolvedSharedDestination?
    @State private var lastCheckedClipboardChangeCount: Int = -1
    @State private var transientToastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @AppStorage("shiori.map.showParkingLayer") private var showParkingMapLayer: Bool = true
    @State private var visibleParkingLots: [SHParkingLotItem] = []
    @State private var lastParkingQueryCoord = kCLLocationCoordinate2DInvalid
    @State private var lastParkingQueryVehicle: SHVehicleMode?
    @State private var parkingExploreState: SHMapParkingExploreState?
    @State private var parkingInitialLandmark: (title: String, coordinate: CLLocationCoordinate2D)?
    @State private var parkingDrawerExternalFocusLotID: Int64?
    @State private var parkingDrawerExternalFocusTrigger: Int = 0
    @State private var drawerRequestedDetent: SHGlassDrawerDetent?
    @State private var drawerRequestedDetentTrigger: Int = 0
    @State private var nativeMapDrawerDetent: PresentationDetent = .medium
    @State private var drawerPortraitOcclusion: CGFloat = 0.0
    @State private var drawerLandscapeOcclusion: CGFloat = 0.0
    @State private var glassDrawerSnapshotCoordinate = CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468)
    @State private var hasGlassDrawerSnapshotCoordinate: Bool = false
    @State private var navigationReturnStack: [NavigationReturnStep] = []
    @State private var searchSessionBox = SHSearchSessionBox()
    @State private var parkingSessionBox = SHParkingSessionBox()
    @State private var pendingSearchRestoreSnapshot: SHSearchSessionSnapshot?
    @State private var pendingParkingRestoreSnapshot: SHParkingSessionSnapshot?
    @State private var parkingDetailVehicleModeOverride: SHVehicleMode?
    @State private var currentSheetGeneration: Int = 0
    @State private var suppressedAutoPopGeneration: Int?
    @State private var currentGlassDrawerGeneration: Int = 0
    @State private var suppressedGlassDrawerAutoPopGeneration: Int?
    @State private var lastPresentedSheetID: String?
    @State private var pendingDeferredBackPopTask: Task<Void, Never>?

    public init(
        modelContainer: ModelContainer,
        mapManager: ShioriMapVault,
        theme: ThemeManager,
        audio: AudioPromptManager,
        backup: BackupManager,
        recorder: TripRecorder,
        nav: NavSessionController,
        appUpdate: SHAppUpdateService = SHAppUpdateService(),
        reportService: SHFeedbackReportService = SHFeedbackReportService(),
        music: SHMusicControlManager = SHMusicControlManager(startMonitoring: false),
        parkingStore: SHParkingOfflineSQLiteStore = SHParkingOfflineSQLiteStore()
    ) {
        self.modelContainer = modelContainer
        self.mapManager = mapManager
        self.theme = theme
        self.audio = audio
        self.backup = backup
        self.recorder = recorder
        self.nav = nav
        self.appUpdate = appUpdate
        self.reportService = reportService
        self.music = music
        self.parkingStore = parkingStore
    }

    public var body: some View {
        rootShellWithHudObservers
            .onOpenURL { url in
                handleIncomingURL(url)
            }
            .fullScreenCover(isPresented: $showWindshieldHud, onDismiss: {
                if activeSheet == nil && activeGlassDrawer == nil && !isEditingRouteStops {
                    _ = popBackNavigation()
                }
            }) {
                WindshieldHudMirrorView(
                    nav: nav,
                    theme: theme,
                    onDismiss: { showWindshieldHud = false }
                )
                .shAdaptiveDynamicType(theme, maxHudSize: .accessibility2)
            }
            .sheet(item: $activeSheet, onDismiss: handleSheetDismissed) { sheet in
                activeSheetContainer(for: sheet)
                    .shAdaptiveDynamicType(theme)
                    .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
                    .preferredColorScheme(theme.effectiveDarkMapMode ? .dark : .light)
                    .modelContainer(modelContainer)
                    .presentationDragIndicator(.visible)
            }
    }

    private var rootShellBaseCanvas: some View {
        ZStack {
            // New Req #1: Show a clean normal-app Welcome Intro screen on first launch (never a file-import screen!),
            // then proceed straight into the main map & HUD on all subsequent launches!
            if !hasCompletedWelcomeIntro {
                appWelcomeIntroView
                    .transition(.opacity)
            } else {
                mainMapAndHUD
                ParkingProximityObserverView(
                    nav: nav,
                    showParkingMapLayer: showParkingMapLayer,
                    lastParkingQueryCoord: lastParkingQueryCoord,
                    onThresholdReached: {
                        Task { await refreshVisibleParkingLots(force: false) }
                    }
                )
            }

            if let sharedDest = clipboardResolvedLink, hasCompletedWelcomeIntro {
                dockedNonOverlappingStatusContainer(zIndex: 38, extraBottomOffset: hasActiveBottomStatusStack ? 56 : 0) {
                    ClipboardDestinationBanner(
                        destination: sharedDest,
                        vehicleDisplayName: nav.preferences.vehicle.localizedName(theme.appLanguage),
                        theme: theme,
                        onStartNavigation: {
                            let target = sharedDest
                            clipboardResolvedLink = nil
                            Task {
                                await nav.startNavigation(
                                    to: target.coordinate,
                                    title: target.title,
                                    destinationHint: SHDestinationHint.parse(fromAddress: target.title, preferRightSide: true)
                                )
                            }
                        },
                        onDismiss: {
                            clipboardResolvedLink = nil
                        }
                    )
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Req #117 (v1.0.63) + v3.5.15: Apple Maps iOS 26 Interactive Map-Visible Liquid Glass Drawers!
            // `.parking` and `.search` open at `.medium` with live map interaction pass-through above (portrait)
            // or beside (landscape / iPad) so spatial distances between landmarks & parking are always visible.
            if let drawer = activeGlassDrawer, hasCompletedWelcomeIntro {
                let isMapInteractiveDrawer = (drawer == .parking || drawer == .search)
                SHAppleMapsGlassDrawerContainer(
                    theme: theme,
                    initialDetent: isMapInteractiveDrawer ? .medium : .large,
                    allowsMapInteraction: isMapInteractiveDrawer,
                    requestedDetent: drawerRequestedDetent,
                    requestedDetentTrigger: drawerRequestedDetentTrigger,
                    onOcclusionChanged: { portraitOcc, landscapeOcc in
                        guard activeGlassDrawer == drawer else { return }
                        drawerPortraitOcclusion = portraitOcc
                        drawerLandscapeOcclusion = landscapeOcc
                        if var explore = parkingExploreState, explore.isActive {
                            explore.bottomPortraitOcclusion = portraitOcc
                            explore.leftLandscapeOcclusion = landscapeOcc
                            parkingExploreState = explore
                        }
                    },
                    onDismissCompleted: {
                        guard activeGlassDrawer == drawer else { return }
                        let dismissedGen = currentGlassDrawerGeneration
                        activeGlassDrawer = nil
                        if drawer == .parking {
                            parkingExploreState = nil
                            parkingInitialLandmark = nil
                            parkingDrawerExternalFocusLotID = nil
                        }
                        drawerPortraitOcclusion = 0.0
                        drawerLandscapeOcclusion = 0.0
                        drawerRequestedDetent = nil
                        hasGlassDrawerSnapshotCoordinate = false
                        if suppressedGlassDrawerAutoPopGeneration == dismissedGen {
                            suppressedGlassDrawerAutoPopGeneration = nil
                            return
                        }
                        if activeSheet == nil && !showWindshieldHud && !isEditingRouteStops {
                            _ = popBackNavigation()
                        }
                    }
                ) { requestDismiss in
                    activeGlassDrawerContent(for: drawer, requestDismiss: requestDismiss)
                        .modelContainer(modelContainer)
                }
                .id(drawer.id)
                .zIndex(40)
            }
            // Req #6 & #7 (v3.1.0): Unified Bottom Liquid Glass Place Action Card for Active Navigation
            // Adapts cleanly to Portrait (centered bottom) AND Landscape (bottom-leading sidebar) while
            // `NavigationHUDView(suppressBottomBar: true)` steps aside so two glass sheets NEVER stack!
            if let pin = pendingLongPressPin, hasCompletedWelcomeIntro {
                GeometryReader { geo in
                    let isLandscape = SHLayout.isLandscape(
                        viewport: geo.size,
                        verticalSizeClass: verticalSizeClass,
                        horizontalSizeClass: horizontalSizeClass
                    )
                    let isUltraShort = !isLandscape && SHLayout.isUltraShortPortrait(viewport: geo.size)
                    let hMargin = SHLayout.hudHorizontalMargin(isLandscape: isLandscape, viewportWidth: geo.size.width)
                    let bMargin = SHLayout.hudBottomMargin(
                        isLandscape: isLandscape,
                        bottomSafeInset: geo.safeAreaInsets.bottom,
                        isUltraShortPortrait: isUltraShort
                    )
                    let usableW = max(320, geo.size.width - hMargin * 2)
                    let cardWidth: CGFloat = isLandscape
                        ? SHLayout.landscapeHudSidebarWidth(usableWidth: usableW, uiScale: theme.effectiveUiScale)
                        : min(usableW, SHLayout.portraitMaxFloatingWidth)

                    VStack {
                        Spacer(minLength: 0)
                        HStack(spacing: 0) {
                            if !isLandscape { Spacer(minLength: 0) }
                            activeNavPlaceActionCard(pin: pin, compact: isLandscape)
                                .frame(width: cardWidth)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, hMargin)
                        .padding(.bottom, bMargin)
                    }
                }
                .ignoresSafeArea(.keyboard)
                .zIndex(35)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .shAdaptiveDynamicType(theme)
        .defersSystemGestures(on: .bottom)
        .task {
            audio.isMuted = !theme.enableVoiceGuidance
            nav.setSceneActive(scenePhase == .active)
            theme.evaluateScheduledThemeIfNeeded(
                latitude: nav.currentCoordinate.latitude,
                longitude: nav.currentCoordinate.longitude,
                animated: false
            )
            await mapManager.checkAndMountExistingMap()
            if case .ready(let info) = mapManager.state {
                nav.startBrowseLocationUpdates()
                await parkingStore.configure(sqlitePath: info.rootDirectory.appendingPathComponent("search.sqlite").path)
                await refreshVisibleParkingLots(force: true)
            }
            Task {
                await mapManager.checkForOnlineMapUpdate(silent: true, autoInstallIfSmall: true)
                _ = await reportService.flushPendingQueueIfNeeded()
            }
        }
    }

    private var rootShellWithMapObservers: some View {
        rootShellBaseCanvas
            .onChange(of: appUpdate.isPresentingUpdateSheet) { _, show in
                if show && hasCompletedWelcomeIntro && activeSheet == nil && activeGlassDrawer == nil {
                    if nav.driveMode == .routePreview {
                        pushReturnStep(.routePreviewOverlay)
                    } else {
                        navigationReturnStack.removeAll()
                    }
                    presentManagedSheet(.appUpdateAvailable)
                }
            }
            .onChange(of: mapManager.lastAutoUpdateBannerMessage) { _, msg in
                if let msg, !msg.isEmpty {
                    showTransientToast(msg)
                    mapManager.lastAutoUpdateBannerMessage = nil
                }
            }
            .onChange(of: mapManager.state) { _, newState in
                if case .ready(let info) = newState {
                    dismissedMapNoticeBanner = false
                    nav.startBrowseLocationUpdates()
                    Task {
                        await parkingStore.configure(sqlitePath: info.rootDirectory.appendingPathComponent("search.sqlite").path)
                        await refreshVisibleParkingLots(force: true)
                    }
                }
            }
            .onChange(of: nav.driveMode) { _, newMode in
                if newMode == .routePreview {
                    isFooterWheelPickerExpanded = false
                } else {
                    previewBottomOcclusionHeight = 0.0
                }
                if newMode != .activeNavigation && newMode != .routePreview && pendingLongPressPin != nil {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        pendingLongPressPin = nil
                    }
                }
            }
    }

    private var rootShellWithParkingObservers: some View {
        rootShellWithMapObservers
            .onChange(of: showParkingMapLayer) { _, _ in
                Task { await refreshVisibleParkingLots(force: true) }
            }
            .onChange(of: nav.preferences.vehicle) { _, _ in
                Task { await refreshVisibleParkingLots(force: true) }
            }
            .onChange(of: nav.destinationCoordinate?.latitude) { _, _ in
                Task { await refreshVisibleParkingLots(force: true) }
            }
            .onChange(of: scenePhase) { _, newPhase in
                nav.setSceneActive(newPhase == .active)
                if newPhase == .active {
                    theme.evaluateScheduledThemeIfNeeded(
                        latitude: nav.currentCoordinate.latitude,
                        longitude: nav.currentCoordinate.longitude,
                        animated: true
                    )
                    checkClipboardForSharedMapLink()
                    music.refreshNowPlayingState()
                    Task { _ = await reportService.flushPendingQueueIfNeeded() }
                }
            }
    }

    private var rootShellWithHudObservers: some View {
        rootShellWithParkingObservers
            .onChange(of: theme.performanceSettings) { _, _ in
                nav.refreshIdleTimerAndPerformanceMode()
            }
            .onChange(of: theme.enableVoiceGuidance) { _, enabled in
                audio.isMuted = !enabled
                if !enabled {
                    audio.stopAllPlayback()
                }
            }
            .onChange(of: theme.autoHideHudControls) { _, enabled in
                if enabled {
                    scheduleHudAutoHide()
                } else {
                    hudInteractionClock.autoHideTask?.cancel()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                        isHudControlsVisible = true
                    }
                }
            }
            .onChange(of: activeSheet?.id) { _, newSheet in
                if newSheet != nil {
                    hudInteractionClock.autoHideTask?.cancel()
                } else if activeGlassDrawer == nil {
                    scheduleHudAutoHide()
                }
                if !isParkingDrawerActive {
                    parkingExploreState = nil
                    parkingDrawerExternalFocusLotID = nil
                    parkingInitialLandmark = nil
                }
                if newSheet == ActiveSheet.search.id || newSheet == ActiveSheet.parking.id {
                    updateNativePortraitOcclusion()
                } else if activeGlassDrawer == nil {
                    drawerPortraitOcclusion = 0.0
                    drawerLandscapeOcclusion = 0.0
                    drawerRequestedDetent = nil
                    hasGlassDrawerSnapshotCoordinate = false
                }
            }
            .onChange(of: nativeMapDrawerDetent) { _, _ in
                updateNativePortraitOcclusion()
            }
            .onChange(of: activeGlassDrawer?.id) { _, newDrawer in
                if !isParkingDrawerActive {
                    parkingExploreState = nil
                    parkingDrawerExternalFocusLotID = nil
                    parkingInitialLandmark = nil
                }
                if newDrawer != nil {
                    hudInteractionClock.autoHideTask?.cancel()
                } else if activeSheet?.id != ActiveSheet.search.id && activeSheet?.id != ActiveSheet.parking.id {
                    drawerPortraitOcclusion = 0.0
                    drawerLandscapeOcclusion = 0.0
                    drawerRequestedDetent = nil
                    hasGlassDrawerSnapshotCoordinate = false
                    if activeSheet == nil {
                        scheduleHudAutoHide()
                    }
                }
            }
    }

    private var isParkingDrawerActive: Bool {
        activeGlassDrawer == .parking || activeSheet?.id == ActiveSheet.parking.id
    }

    private var isMainDrawerOpen: Bool {
        if activeGlassDrawer != nil { return true }
        guard let id = activeSheet?.id else { return false }
        return id == ActiveSheet.search.id
            || id == ActiveSheet.parking.id
            || id == ActiveSheet.settings.id
            || id == ActiveSheet.cctvNearMe.id
    }

    private var isFullscreenModalCoveringMap: Bool {
        guard let sheet = activeSheet else { return false }
        switch sheet {
        case .search, .parking:
            return nativeMapDrawerDetent == .large
        default:
            return true
        }
    }

    private func shouldUseSidePanel(for drawer: ActiveGlassDrawer) -> Bool {
        guard drawer == .search || drawer == .parking else { return false }
        if verticalSizeClass == .compact { return true }
        if horizontalSizeClass == .regular && verticalSizeClass == .regular { return true }
        return false
    }

    private func updateNativePortraitOcclusion() {
        guard activeSheet?.id == ActiveSheet.search.id || activeSheet?.id == ActiveSheet.parking.id else { return }
        // Skip updating background MapLibre camera occlusion when expanded fullscreen (`.large`)
        // to avoid hidden camera animations competing with keyboard presentation.
        if nativeMapDrawerDetent == .large { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let keyWindow = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first
        let screenH = keyWindow?.bounds.height ?? activeScene?.screen.bounds.height ?? 852
        let safeBottom = keyWindow?.safeAreaInsets.bottom ?? 34
        let fraction: CGFloat = (nativeMapDrawerDetent == .fraction(0.30)) ? 0.30 : 0.50
        let occ = max(0, screenH * fraction - safeBottom)
        drawerPortraitOcclusion = occ
        drawerLandscapeOcclusion = 0
        if var explore = parkingExploreState, explore.isActive {
            explore.bottomPortraitOcclusion = occ
            explore.leftLandscapeOcclusion = 0
            parkingExploreState = explore
        }
    }

    private var canReturnFromPlaceActionCard: Bool {
        guard let last = navigationReturnStack.last else { return false }
        if case .search = last { return true }
        return false
    }

    private func captureCurrentRoutePreviewSnapshot() -> RoutePreviewRestoreSnapshot? {
        guard nav.driveMode == .routePreview, let dest = nav.destinationCoordinate else {
            return nil
        }
        return RoutePreviewRestoreSnapshot(
            destination: dest,
            title: nav.destinationName,
            address: nav.previewDestinationAddress,
            routes: nav.previewRoutes,
            selectedRouteID: nav.selectedPreviewRouteID,
            weather: nav.destinationEtaWeather,
            waypoints: nav.waypoints,
            destinationHint: nav.destinationHint
        )
    }

    private func pushReturnStep(_ step: NavigationReturnStep) {
        if navigationReturnStack.count >= 16 {
            navigationReturnStack.removeFirst(navigationReturnStack.count - 15)
        }
        navigationReturnStack.append(step)
    }

    private func upgradeRoutePreviewOverlayMarkerIfNeeded() {
        guard let previewSnap = captureCurrentRoutePreviewSnapshot() else { return }
        if let overlayIdx = navigationReturnStack.lastIndex(where: {
            if case .routePreviewOverlay = $0 { return true }
            return false
        }) {
            navigationReturnStack[overlayIdx] = .routePreview(previewSnap)
        } else {
            pushReturnStep(.routePreview(previewSnap))
        }
    }

    private func presentManagedSheet(_ sheet: ActiveSheet, preferredDetent: PresentationDetent? = nil) {
        pendingDeferredBackPopTask?.cancel()
        pendingDeferredBackPopTask = nil
        if activeGlassDrawer != nil {
            suppressedGlassDrawerAutoPopGeneration = currentGlassDrawerGeneration
            activeGlassDrawer = nil
        }
        if activeSheet != nil {
            suppressedAutoPopGeneration = currentSheetGeneration
        }
        if let preferredDetent {
            nativeMapDrawerDetent = preferredDetent
        } else if sheet.id == ActiveSheet.search.id {
            if nativeMapDrawerDetent != .medium && nativeMapDrawerDetent != .large {
                nativeMapDrawerDetent = .medium
            }
        }
        currentSheetGeneration &+= 1
        lastPresentedSheetID = sheet.id
        activeSheet = sheet
    }

    private func presentManagedGlassDrawer(_ drawer: ActiveGlassDrawer, requestedDetent: SHGlassDrawerDetent? = nil) {
        pendingDeferredBackPopTask?.cancel()
        pendingDeferredBackPopTask = nil
        if activeSheet != nil {
            suppressedAutoPopGeneration = currentSheetGeneration
            activeSheet = nil
        }
        if activeGlassDrawer != nil {
            suppressedGlassDrawerAutoPopGeneration = currentGlassDrawerGeneration
        }
        drawerRequestedDetent = requestedDetent
        if requestedDetent != nil {
            drawerRequestedDetentTrigger &+= 1
        }
        currentGlassDrawerGeneration &+= 1
        activeGlassDrawer = drawer
    }

    private func dismissCurrentModalsProgrammatically() {
        pendingDeferredBackPopTask?.cancel()
        pendingDeferredBackPopTask = nil
        if activeSheet != nil {
            suppressedAutoPopGeneration = currentSheetGeneration
            activeSheet = nil
        }
        if activeGlassDrawer != nil {
            suppressedGlassDrawerAutoPopGeneration = currentGlassDrawerGeneration
            activeGlassDrawer = nil
            drawerPortraitOcclusion = 0.0
            drawerLandscapeOcclusion = 0.0
            drawerRequestedDetent = nil
            hasGlassDrawerSnapshotCoordinate = false
        }
    }

    private func dismissAllModalsToMapOrUnderlyingPreview(animatedDrawerDismiss: (() -> Void)? = nil) {
        if nav.driveMode == .routePreview,
           let overlayIdx = navigationReturnStack.lastIndex(where: {
               if case .routePreviewOverlay = $0 { return true }
               return false
           }) {
            navigationReturnStack.removeSubrange(overlayIdx..<navigationReturnStack.count)
        } else {
            navigationReturnStack.removeAll()
        }
        pendingSearchRestoreSnapshot = nil
        pendingParkingRestoreSnapshot = nil
        parkingDetailVehicleModeOverride = nil
        pendingDeferredBackPopTask?.cancel()
        pendingDeferredBackPopTask = nil
        if activeSheet != nil {
            suppressedAutoPopGeneration = currentSheetGeneration
            activeSheet = nil
        }
        if activeGlassDrawer != nil {
            suppressedGlassDrawerAutoPopGeneration = currentGlassDrawerGeneration
            if let animatedDrawerDismiss {
                animatedDrawerDismiss()
            } else {
                activeGlassDrawer = nil
                drawerPortraitOcclusion = 0.0
                drawerLandscapeOcclusion = 0.0
                drawerRequestedDetent = nil
                hasGlassDrawerSnapshotCoordinate = false
            }
        }
    }

    @discardableResult
    private func popBackNavigation() -> Bool {
        pendingDeferredBackPopTask?.cancel()
        pendingDeferredBackPopTask = nil
        guard let previous = navigationReturnStack.popLast() else {
            return false
        }
        switch previous {
        case .search(let snapshot):
            openGlassDrawer(.search, resetReturnStack: false, restoreSearch: snapshot)
            return true

        case .parking(let snapshot):
            parkingInitialLandmark = snapshot.customLandmarkCoordinate.flatMap { coord in
                snapshot.customLandmarkTitle.map { ($0, coord) }
            }
            openGlassDrawer(.parking, resetReturnStack: false, restoreParking: snapshot)
            return true

        case .parkingDetail(let lot, let vehicleMode):
            parkingDetailVehicleModeOverride = vehicleMode
            presentManagedSheet(.parkingDetail(lot))
            return true

        case .routePreview(let snap):
            dismissCurrentModalsProgrammatically()
            isFollowingMapCamera = false
            nav.enterRoutePreview(
                destination: snap.destination,
                title: snap.title,
                address: snap.address,
                routes: snap.routes,
                selectedRouteID: snap.selectedRouteID,
                weather: snap.weather,
                initialWaypoints: snap.waypoints,
                destinationHint: snap.destinationHint
            )
            return true

        case .routePreviewOverlay:
            dismissCurrentModalsProgrammatically()
            return true

        case .placeActionCard(let pin):
            dismissCurrentModalsProgrammatically()
            isFollowingMapCamera = false
            nav.focusPreviewStep(pin.coordinate)
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                pendingLongPressPin = pin
            }
            return true

        case .sheet(let sheet):
            if case .parkingDetail = sheet {
                // Keep existing vehicleMode override if any
            } else {
                parkingDetailVehicleModeOverride = nil
            }
            presentManagedSheet(sheet)
            return true
        }
    }

    private func handleSheetDismissed() {
        let dismissedGen = currentSheetGeneration
        let dismissedID = lastPresentedSheetID
        if suppressedAutoPopGeneration == dismissedGen {
            suppressedAutoPopGeneration = nil
            return
        }
        guard activeSheet == nil,
              activeGlassDrawer == nil,
              !showWindshieldHud,
              !isEditingRouteStops else {
            return
        }
        guard !navigationReturnStack.isEmpty else { return }

        // `EasterEggGuideSheetView` calls `dismiss()` before sleeping 240ms and invoking
        // `onLaunchWindshieldHud` / `onLaunchParkedFinder` / `onLaunchEmergencyCard`.
        // Defer auto-pop slightly so child launches cancel this restore cleanly.
        if dismissedID == ActiveSheet.easterEggGuide.id {
            pendingDeferredBackPopTask?.cancel()
            pendingDeferredBackPopTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled,
                      activeSheet == nil,
                      activeGlassDrawer == nil,
                      !showWindshieldHud,
                      !isEditingRouteStops else { return }
                _ = popBackNavigation()
            }
            return
        }

        _ = popBackNavigation()
    }

    private func openGlassDrawer(
        _ drawer: ActiveGlassDrawer,
        resetReturnStack: Bool = true,
        restoreSearch: SHSearchSessionSnapshot? = nil,
        restoreParking: SHParkingSessionSnapshot? = nil
    ) {
        if resetReturnStack {
            navigationReturnStack.removeAll()
            pendingSearchRestoreSnapshot = nil
            pendingParkingRestoreSnapshot = nil
            parkingDetailVehicleModeOverride = nil
            if drawer == .search {
                searchSessionBox.snapshot = SHSearchSessionSnapshot()
            } else if drawer == .parking {
                parkingSessionBox.snapshot = SHParkingSessionSnapshot()
            }
        } else {
            if drawer == .search {
                pendingSearchRestoreSnapshot = restoreSearch
                if let restoreSearch {
                    searchSessionBox.snapshot = restoreSearch
                }
            } else if drawer == .parking {
                pendingParkingRestoreSnapshot = restoreParking
                if let restoreParking {
                    parkingSessionBox.snapshot = restoreParking
                }
            }
        }
        if drawer == .parking || drawer == .cctvNearMe {
            glassDrawerSnapshotCoordinate = nav.currentCoordinate
            hasGlassDrawerSnapshotCoordinate = true
        }
        if shouldUseSidePanel(for: drawer) {
            presentManagedGlassDrawer(drawer)
            return
        }
        // Use native SwiftUI .sheet (UISheetPresentationController) for all portrait iPhone drawers
        // and for Settings / CCTV on every device: 120Hz keyboard sync, guaranteed safe areas,
        // and authentic iOS 26 Liquid Glass / elevated dark modal material.
        switch drawer {
        case .search:
            let preferredDetent: PresentationDetent = (restoreSearch?.prefersLargeDetentOnRestore == true) ? .large : .medium
            presentManagedSheet(.search, preferredDetent: preferredDetent)
        case .parking:
            presentManagedSheet(.parking, preferredDetent: .medium)
        case .cctvNearMe:
            presentManagedSheet(.cctvNearMe)
        case .settings:
            presentManagedSheet(.settings)
        }
    }

    private func makeDualSearchDrawer(requestDismiss: @escaping () -> Void, animatedDrawerDismiss: (() -> Void)? = nil) -> some View {
        let backAction: (() -> Void)? = !navigationReturnStack.isEmpty ? {
            _ = popBackNavigation()
        } : nil
        return DualSearchSheetView(
            nav: nav,
            theme: theme,
            backup: backup,
            initialSnapshot: pendingSearchRestoreSnapshot,
            sessionBox: searchSessionBox,
            onOpenLiveStopEditor: {
                openLiveRouteStopsEditor()
            },
            onSelectPlaceDuringActiveNav: { title, address, coord, hint in
                pushReturnStep(.search(searchSessionBox.snapshot))
                dismissCurrentModalsProgrammatically()
                isFollowingMapCamera = false
                nav.focusPreviewStep(coord)
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    pendingLongPressPin = PendingLongPressPin(
                        coordinate: coord,
                        title: title,
                        address: address,
                        destinationHint: hint
                    )
                }
            },
            isParkingLayerVisible: showParkingMapLayer,
            onOpenParking: {
                pushReturnStep(.search(searchSessionBox.snapshot))
                parkingInitialLandmark = nil
                openGlassDrawer(.parking, resetReturnStack: false)
            },
            onToggleParkingLayer: {
                toggleParkingMapLayerWithToast()
            },
            onRequestDismiss: requestDismiss,
            onRequestCloseAll: {
                dismissAllModalsToMapOrUnderlyingPreview(animatedDrawerDismiss: animatedDrawerDismiss)
            },
            onBack: backAction,
            onWillEnterRoutePreview: {
                upgradeRoutePreviewOverlayMarkerIfNeeded()
                pushReturnStep(.search(searchSessionBox.snapshot))
                dismissCurrentModalsProgrammatically()
            },
            onOpenParkingNearPlace: { title, coord in
                pushReturnStep(.search(searchSessionBox.snapshot))
                parkingInitialLandmark = (title, coord)
                openGlassDrawer(.parking, resetReturnStack: false)
            }
        )
    }

    @ViewBuilder
    private func activeGlassDrawerContent(
        for drawer: ActiveGlassDrawer,
        requestDismiss: @escaping () -> Void
    ) -> some View {
        switch drawer {
        case .search:
            makeDualSearchDrawer(requestDismiss: requestDismiss, animatedDrawerDismiss: requestDismiss)
        case .parking:
            makeParkingSearchDrawer(requestDismiss: requestDismiss, animatedDrawerDismiss: requestDismiss)
        case .cctvNearMe:
            CctvPlayerSheet(
                centerCoordinate: hasGlassDrawerSnapshotCoordinate
                    ? glassDrawerSnapshotCoordinate
                    : CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468),
                theme: theme,
                onBack: !navigationReturnStack.isEmpty ? { _ = popBackNavigation() } : nil,
                onRequestDismiss: {
                    dismissAllModalsToMapOrUnderlyingPreview(animatedDrawerDismiss: requestDismiss)
                }
            )
        case .settings:
            SettingsAndThemeSheetView(
                theme: theme,
                mapManager: mapManager,
                backup: backup,
                audio: audio,
                recorder: recorder,
                nav: nav,
                appUpdate: appUpdate,
                music: music,
                onOpenEasterEggGuide: {
                    pushReturnStep(.sheet(.settings))
                    presentManagedSheet(.easterEggGuide)
                },
                onRequestDismiss: requestDismiss
            )
        }
    }

    private func makeParkingSearchDrawer(
        requestDismiss: @escaping () -> Void,
        animatedDrawerDismiss: (() -> Void)? = nil
    ) -> some View {
        let canAddStop = (nav.driveMode == .activeNavigation || nav.driveMode == .routePreview)
        let addWaypointClosure: ((SHParkingLotItem) -> Void)? = canAddStop ? { lot in
            dismissAllModalsToMapOrUnderlyingPreview()
            addStopWithPreferredRouteReview(
                title: lot.name,
                address: lot.displayAddress,
                coordinate: lot.navigationCoordinate,
                mode: .addWaypoint,
                destinationHint: lot.destinationHint
            )
        } : nil
        let resolvedDestCoord = nav.destinationCoordinate ?? pendingParkingRestoreSnapshot?.anchorDestinationCoordinate
        let resolvedDestTitle = !nav.destinationName.isEmpty
            ? nav.destinationName
            : (pendingParkingRestoreSnapshot?.anchorDestinationTitle ?? "")
        let backAction: (() -> Void)? = !navigationReturnStack.isEmpty ? {
            _ = popBackNavigation()
        } : nil
        return ParkingSearchDrawerView(
            userCoordinate: hasGlassDrawerSnapshotCoordinate
                ? glassDrawerSnapshotCoordinate
                : CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468),
            destinationCoordinate: resolvedDestCoord,
            destinationTitle: resolvedDestTitle,
            initialLandmarkTitle: parkingInitialLandmark?.title,
            initialLandmarkCoordinate: parkingInitialLandmark?.coordinate,
            initialVehicleMode: nav.preferences.vehicle,
            vehicleHeightMeters: nav.activeVehicleHeightMeters,
            initialSnapshot: pendingParkingRestoreSnapshot,
            sessionBox: parkingSessionBox,
            theme: theme,
            repository: parkingStore,
            nav: nav,
            mapVault: mapManager,
            reportService: reportService,
            externalFocusedLotID: parkingDrawerExternalFocusLotID,
            externalFocusedLotTapTrigger: parkingDrawerExternalFocusTrigger,
            onExploreStateChanged: { newState in
                var merged = newState
                merged.bottomPortraitOcclusion = drawerPortraitOcclusion
                merged.leftLandscapeOcclusion = drawerLandscapeOcclusion
                isFollowingMapCamera = false
                parkingExploreState = merged
            },
            onRevealMap: {
                if activeGlassDrawer == .parking {
                    drawerRequestedDetent = .medium
                    drawerRequestedDetentTrigger &+= 1
                } else {
                    nativeMapDrawerDetent = .medium
                }
            },
            onNavigateToLot: { lot in
                upgradeRoutePreviewOverlayMarkerIfNeeded()
                var snap = parkingSessionBox.snapshot
                snap.focusedLotID = lot.id
                pushReturnStep(.parking(snap))
                parkingExploreState = nil
                parkingInitialLandmark = nil
                dismissCurrentModalsProgrammatically()
                isFollowingMapCamera = false
                nav.enterRoutePreview(
                    destination: lot.navigationCoordinate,
                    title: lot.name,
                    address: lot.displayAddress,
                    destinationHint: lot.destinationHint
                )
            },
            onNavigateFromDetail: { lot in
                upgradeRoutePreviewOverlayMarkerIfNeeded()
                var snap = parkingSessionBox.snapshot
                snap.focusedLotID = lot.id
                pushReturnStep(.parking(snap))
                pushReturnStep(.parkingDetail(lot, vehicleMode: snap.filter.vehicleMode))
                parkingExploreState = nil
                parkingInitialLandmark = nil
                dismissCurrentModalsProgrammatically()
                isFollowingMapCamera = false
                nav.enterRoutePreview(
                    destination: lot.navigationCoordinate,
                    title: lot.name,
                    address: lot.displayAddress,
                    destinationHint: lot.destinationHint
                )
            },
            onAddAsWaypoint: addWaypointClosure,
            onBack: backAction,
            onCloseAll: {
                dismissAllModalsToMapOrUnderlyingPreview(animatedDrawerDismiss: animatedDrawerDismiss)
            },
            onRequestDismiss: requestDismiss
        )
    }

    private func makeParkingDetailSheet(lot: SHParkingLotItem) -> some View {
        let canAddStop = (nav.driveMode == .activeNavigation || nav.driveMode == .routePreview)
        let resolvedVehicleMode = parkingDetailVehicleModeOverride ?? nav.preferences.vehicle
        let addWaypointClosure: ((SHParkingLotItem) -> Void)? = canAddStop ? { selected in
            dismissAllModalsToMapOrUnderlyingPreview()
            addStopWithPreferredRouteReview(
                title: selected.name,
                address: selected.displayAddress,
                coordinate: selected.navigationCoordinate,
                mode: .addWaypoint,
                destinationHint: selected.destinationHint
            )
        } : nil
        let hasParent = !navigationReturnStack.isEmpty
        return ParkingDetailSheetView(
            lot: lot,
            vehicleMode: resolvedVehicleMode,
            vehicleHeightMeters: nav.activeVehicleHeightMeters,
            theme: theme,
            nav: nav,
            mapVault: mapManager,
            reportService: reportService,
            showsBackButton: hasParent,
            onBack: hasParent ? {
                _ = popBackNavigation()
            } : nil,
            onNavigateToLot: { selected in
                upgradeRoutePreviewOverlayMarkerIfNeeded()
                pushReturnStep(.parkingDetail(selected, vehicleMode: resolvedVehicleMode))
                dismissCurrentModalsProgrammatically()
                isFollowingMapCamera = false
                nav.enterRoutePreview(
                    destination: selected.navigationCoordinate,
                    title: selected.name,
                    address: selected.displayAddress,
                    destinationHint: selected.destinationHint
                )
            },
            onAddAsWaypoint: addWaypointClosure
        )
    }

    private enum StopModificationKind {
        case addWaypoint
        case extendDestination
        case replaceDestination
    }

    /// Cohesive v3.5.15 multi-stop flow: when adding/extending/replacing stops during `.activeNavigation`,
    /// snapshots the current active route and opens `LiveRouteStopsOverlayView` with full multi-stop
    /// alternative routes & route-preference chips on the live map so the driver chooses their preferred route!
    private func addStopWithPreferredRouteReview(
        title: String,
        address: String,
        coordinate: CLLocationCoordinate2D,
        mode: StopModificationKind,
        destinationHint: SHDestinationHint? = nil
    ) {
        let wasActiveNav = (nav.driveMode == .activeNavigation)
        let resolvedHint = destinationHint ?? SHDestinationHint.parse(fromAddress: address, preferRightSide: true)
        Task {
            if wasActiveNav && !nav.isLiveStopsEditingActive {
                await nav.beginLiveStopsEditing(recalculateAlternatives: false)
            }
            switch mode {
            case .addWaypoint:
                await nav.addWaypoint(
                    title: title,
                    address: address,
                    coordinate: coordinate,
                    destinationHint: resolvedHint
                )
                showTransientToast(theme.tr(
                    "已加入中途點「\(title)」• 可選擇偏好路線",
                    "Added stop \(title) · Pick preferred route",
                    "経由地「\(title)」を追加・ルート選択可"
                ))
            case .extendDestination:
                await nav.extendRoute(
                    to: title,
                    address: address,
                    coordinate: coordinate,
                    destinationHint: resolvedHint
                )
                showTransientToast(theme.tr(
                    "已延長終點至「\(title)」• 可選擇偏好路線",
                    "Extended to \(title) · Pick preferred route",
                    "目的地を「\(title)」へ延長・ルート選択可"
                ))
            case .replaceDestination:
                await nav.replaceDestination(
                    title: title,
                    address: address,
                    coordinate: coordinate,
                    clearWaypoints: false,
                    destinationHint: resolvedHint
                )
                showTransientToast(theme.tr(
                    "已取代目的地「\(title)」• 可選擇偏好路線",
                    "Replaced destination with \(title)",
                    "目的地を「\(title)」に変更"
                ))
            }
            if wasActiveNav && nav.driveMode == .activeNavigation && nav.isLiveStopsEditingActive {
                openLiveRouteStopsEditor()
            } else if nav.driveMode == .routePreview {
                nav.fitEntirePreviewRoute()
            }
        }
    }

    @ViewBuilder
    private func activeSheetContainer(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .search:
            activeSheetContent(for: sheet)
                .environment(\.shRequestGlassDrawerDetent, SHGlassDrawerDetentRequestAction { detent in
                    let target: PresentationDetent = (detent == .large) ? .large : .medium
                    if nativeMapDrawerDetent != target {
                        nativeMapDrawerDetent = target
                    }
                })
                .presentationDetents([.medium, .large], selection: $nativeMapDrawerDetent)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationContentInteraction(.scrolls)
        case .parking:
            activeSheetContent(for: sheet)
                .environment(\.shRequestGlassDrawerDetent, SHGlassDrawerDetentRequestAction { detent in
                    let target: PresentationDetent = {
                        switch detent {
                        case .compact: return .fraction(0.30)
                        case .medium: return .medium
                        case .large: return .large
                        }
                    }()
                    if nativeMapDrawerDetent != target {
                        nativeMapDrawerDetent = target
                    }
                })
                .presentationDetents([.fraction(0.30), .medium, .large], selection: $nativeMapDrawerDetent)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationContentInteraction(.scrolls)
        default:
            activeSheetContent(for: sheet)
        }
    }

    @ViewBuilder
    private func activeSheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .search, .parking, .voiceStudio, .cctvNearMe, .settings, .developerDebug, .vehicleManager, .waypoints:
            primarySheetContent(for: sheet)
        case .parkedFinder, .emergencyCard, .easterEggGuide, .musicLibraryPicker, .appUpdateAvailable, .enforcementDetail, .parkingDetail:
            secondarySheetContent(for: sheet)
        }
    }

    @ViewBuilder
    private func primarySheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .search:
            makeDualSearchDrawer(requestDismiss: {
                activeSheet = nil
            })
        case .parking:
            makeParkingSearchDrawer(requestDismiss: {
                activeSheet = nil
            })
        case .voiceStudio:
            VoicePackStudioView(audioManager: audio, theme: theme)
        case .cctvNearMe:
            CctvPlayerSheet(
                centerCoordinate: hasGlassDrawerSnapshotCoordinate
                    ? glassDrawerSnapshotCoordinate
                    : nav.currentCoordinate,
                theme: theme,
                onBack: !navigationReturnStack.isEmpty ? { _ = popBackNavigation() } : nil,
                onRequestDismiss: {
                    dismissAllModalsToMapOrUnderlyingPreview()
                }
            )
        case .settings:
            SettingsAndThemeSheetView(
                theme: theme,
                mapManager: mapManager,
                backup: backup,
                audio: audio,
                recorder: recorder,
                nav: nav,
                appUpdate: appUpdate,
                music: music,
                onOpenEasterEggGuide: {
                    pushReturnStep(.sheet(.settings))
                    presentManagedSheet(.easterEggGuide)
                }
            )
        case .developerDebug:
            DeveloperDebugSheetView(
                nav: nav,
                theme: theme,
                onPickOriginOnMap: {
                    dismissAllModalsToMapOrUnderlyingPreview()
                    nav.isPickingDebugOriginOnMap = true
                    showTransientToast(theme.tr(
                        "請在地圖上長按任意位置以設定虛擬起點",
                        "Long-press anywhere on the map to set virtual origin"
                    ))
                },
                onExitAndRestoreRealGPS: {
                    dismissAllModalsToMapOrUnderlyingPreview()
                    nav.exitDeveloperDebugMode()
                    isFollowingMapCamera = true
                    showTransientToast(theme.tr(
                        "已退出開發者調試，回到真實定位點",
                        "Exited Developer Debug and restored real GPS"
                    ))
                }
            )
        case .vehicleManager:
            VehicleManagerSheetView(nav: nav, theme: theme)
                .modelContainer(modelContainer)
        case .waypoints:
            WaypointManagerSheetView(nav: nav, theme: theme)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func secondarySheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .parkedFinder:
            ParkedVehicleFinderSheetView(
                nav: nav,
                store: parkedVehicleStore,
                theme: theme,
                onNavigateToParkedSpot: { coord, title in
                    isFollowingMapCamera = true
                    Task { await nav.startNavigation(to: coord, title: title) }
                }
            )
        case .emergencyCard:
            EmergencyLocationCardSheetView(
                nav: nav,
                audio: audio,
                theme: theme
            )
        case .easterEggGuide:
            EasterEggGuideSheetView(
                theme: theme,
                onLaunchWindshieldHud: {
                    pendingDeferredBackPopTask?.cancel()
                    pendingDeferredBackPopTask = nil
                    pushReturnStep(.sheet(.easterEggGuide))
                    showWindshieldHud = true
                },
                onLaunchParkedFinder: {
                    pendingDeferredBackPopTask?.cancel()
                    pendingDeferredBackPopTask = nil
                    pushReturnStep(.sheet(.easterEggGuide))
                    presentManagedSheet(.parkedFinder)
                },
                onLaunchEmergencyCard: {
                    pendingDeferredBackPopTask?.cancel()
                    pendingDeferredBackPopTask = nil
                    pushReturnStep(.sheet(.easterEggGuide))
                    presentManagedSheet(.emergencyCard)
                }
            )
        case .musicLibraryPicker:
            #if canImport(MediaPlayer) && canImport(UIKit)
            SHMediaLibraryPickerSheet(
                onSelectCollection: { collection in
                    music.playSelectedMediaCollection(collection)
                    activeSheet = nil
                },
                onCancel: {
                    activeSheet = nil
                }
            )
            #else
            EmptyView()
            #endif
        case .appUpdateAvailable:
            AppUpdatePromptSheetView(
                appUpdate: appUpdate,
                theme: theme,
                onClose: {
                    appUpdate.isPresentingUpdateSheet = false
                    activeSheet = nil
                }
            )
        case .enforcementDetail(let item):
            EnforcementDetailSheetView(
                item: item,
                activeSectionZone: nav.activeSectionSpeedZone,
                theme: theme,
                nav: nav,
                mapVault: mapManager,
                reportService: reportService
            )
        case .parkingDetail(let lot):
            makeParkingDetailSheet(lot: lot)
        default:
            EmptyView()
        }
    }

    private var mainMapAndHUD: some View {
        ZStack {
            // v1.0.21 Thermal Fix: Isolate high-frequency `nav` telemetry inside ShioriMapCanvasContainerView
            // so 1-10Hz coordinate/heading updates NEVER re-evaluate RootNavigationShellView or NavigationHUDView!
            ShioriMapCanvasContainerView(
                nav: nav,
                mapManager: mapManager,
                theme: theme,
                music: music,
                isSceneActive: scenePhase == .active && !isFullscreenModalCoveringMap,
                isLiveRouteOverviewActive: isEditingRouteStops,
                isBottomControlsExpanded: isBottomControlsExpanded,
                isFooterWheelPickerExpanded: isFooterWheelPickerExpanded,
                isPlaceActionCardVisible: pendingLongPressPin != nil,
                previewBottomOcclusionHeight: previewBottomOcclusionHeight,
                isFollowingMapCamera: $isFollowingMapCamera,
                isNorthUpCamera: $isNorthUpCamera,
                visibleParkingLots: showParkingMapLayer ? visibleParkingLots : [],
                parkingExploreState: parkingExploreState,
                pendingPlacePinCoordinate: pendingLongPressPin?.coordinate,
                pendingPlacePinTitle: pendingLongPressPin?.title,
                onLongPressCoordinate: { coord in
                    Task {
                        if nav.isDeveloperDebugMode && nav.isPickingDebugOriginOnMap {
                            isFollowingMapCamera = true
                            let label = theme.tr(
                                String(format: "自訂起點 (%.4f, %.4f)", coord.latitude, coord.longitude),
                                String(format: "Custom Origin (%.4f, %.4f)", coord.latitude, coord.longitude),
                                String(format: "カスタム出発地 (%.4f, %.4f)", coord.latitude, coord.longitude)
                            )
                            await nav.setDeveloperVirtualOrigin(coord, label: label)
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            let shown = nav.currentRoadName.isEmpty ? label : nav.currentRoadName
                            showTransientToast(theme.tr(
                                "已設定虛擬起點：\(shown)",
                                "Virtual origin set: \(shown)",
                                "仮想出発地を設定：\(shown)"
                            ))
                        } else if nav.driveMode == .activeNavigation || nav.driveMode == .routePreview {
                            // Bug #108 / Req #84 (v1.0.40): NEVER exit active navigation on map long-press!
                            // Resolve nearest road name and show Google Maps-style Add Stop / Extend Route / Replace options.
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            let snap = await ShioriMapEngine.shared.snapLocation(
                                coord,
                                headingDegrees: nil,
                                vehicle: nav.preferences.vehicle,
                                layerLock: .automatic
                            )
                            let fallbackCoord = theme.tr(
                                String(format: "自選座標 (%.4f, %.4f)", coord.latitude, coord.longitude),
                                String(format: "Pinned Location (%.4f, %.4f)", coord.latitude, coord.longitude),
                                String(format: "指定地点 (%.4f, %.4f)", coord.latitude, coord.longitude)
                            )
                            let resolvedTitle = (snap?.roadName.isEmpty == false) ? snap!.roadName : fallbackCoord
                            let resolvedAddr: String = {
                                let parts = [snap?.adminDistrict ?? "", snap?.nearbyDoorplate ?? ""].filter { !$0.isEmpty }
                                return parts.joined(separator: " ")
                            }()
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                pendingLongPressPin = PendingLongPressPin(
                                    coordinate: coord,
                                    title: resolvedTitle,
                                    address: resolvedAddr
                                )
                            }
                        } else {
                            isFollowingMapCamera = false
                            let snap = await ShioriMapEngine.shared.snapLocation(
                                coord,
                                headingDegrees: nil,
                                vehicle: nav.preferences.vehicle,
                                layerLock: .automatic
                            )
                            let fallbackCoord = theme.tr(
                                String(format: "自選座標 (%.4f, %.4f)", coord.latitude, coord.longitude),
                                String(format: "Pinned Location (%.4f, %.4f)", coord.latitude, coord.longitude),
                                String(format: "指定地点 (%.4f, %.4f)", coord.latitude, coord.longitude)
                            )
                            let resolvedTitle = (snap?.roadName.isEmpty == false) ? snap!.roadName : fallbackCoord
                            let resolvedAddr: String = {
                                let parts = [snap?.adminDistrict ?? "", snap?.nearbyDoorplate ?? ""].filter { !$0.isEmpty }
                                return parts.joined(separator: " ")
                            }()
                            navigationReturnStack.removeAll()
                            pendingSearchRestoreSnapshot = nil
                            pendingParkingRestoreSnapshot = nil
                            parkingDetailVehicleModeOverride = nil
                            nav.enterRoutePreview(
                                destination: coord,
                                title: resolvedTitle,
                                address: resolvedAddr
                            )
                        }
                    }
                },
                onSelectEnforcement: { item in
                    wakeHudControls()
                    presentEnforcementDetail(item)
                },
                onSelectParkingLot: { lot in
                    if isParkingDrawerActive {
                        parkingDrawerExternalFocusLotID = lot.id
                        parkingDrawerExternalFocusTrigger &+= 1
                    } else {
                        wakeHudControls()
                        if activeSheet?.id == ActiveSheet.search.id || activeGlassDrawer == .search {
                            pushReturnStep(.search(searchSessionBox.snapshot))
                        } else if nav.driveMode == .routePreview {
                            pushReturnStep(.routePreviewOverlay)
                        }
                        parkingDetailVehicleModeOverride = nil
                        presentManagedSheet(.parkingDetail(lot))
                    }
                },
                onSelectRouteStep: { stepID in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if nav.driveMode == .activeNavigation {
                        isFollowingMapCamera = false
                    }
                    nav.focusRouteStep(id: stepID)
                },
                onSelectAlternativeRoute: { routeID in
                    guard nav.driveMode == .routePreview || nav.isLiveStopsEditingActive else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    nav.selectPreviewRoute(routeID)
                },
                onMapTappedBackground: {
                    toggleOrWakeHudControlsFromMapTap()
                }
            )

            if isEditingRouteStops && nav.destinationCoordinate != nil {
                LiveRouteStopsOverlayView(
                    nav: nav,
                    theme: theme,
                    onDone: {
                        closeLiveRouteStopsEditor()
                    },
                    onCancel: {
                        closeLiveRouteStopsEditor()
                    }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            } else if nav.driveMode == .routePreview {
                RoutePreviewOverlayView(
                    nav: nav,
                    theme: theme,
                    onExitPreview: {
                        isEditingRouteStops = false
                        previewBottomOcclusionHeight = 0.0
                        nav.exitRoutePreview()
                        if !popBackNavigation() {
                            isFollowingMapCamera = true
                            wakeHudControls()
                        }
                    },
                    onStartNavigation: {
                        isEditingRouteStops = false
                        previewBottomOcclusionHeight = 0.0
                        navigationReturnStack.removeAll()
                        pendingSearchRestoreSnapshot = nil
                        pendingParkingRestoreSnapshot = nil
                        parkingDetailVehicleModeOverride = nil
                        isFollowingMapCamera = true
                        wakeHudControls()
                        Task { await nav.startNavigationFromPreview() }
                    },
                    onStartSimulation: {
                        isEditingRouteStops = false
                        previewBottomOcclusionHeight = 0.0
                        navigationReturnStack.removeAll()
                        pendingSearchRestoreSnapshot = nil
                        pendingParkingRestoreSnapshot = nil
                        parkingDetailVehicleModeOverride = nil
                        isFollowingMapCamera = true
                        wakeHudControls()
                        Task { await nav.startSimulationFromPreview() }
                    },
                    onOpenWaypoints: {
                        openLiveRouteStopsEditor()
                    },
                    onOpenParking: {
                        isEditingRouteStops = false
                        parkingInitialLandmark = nil
                        pushReturnStep(.routePreviewOverlay)
                        openGlassDrawer(.parking, resetReturnStack: false)
                    },
                    canReturnToPreviousPage: !navigationReturnStack.isEmpty,
                    onBottomOcclusionHeightChanged: { height in
                        if Swift.abs(previewBottomOcclusionHeight - height) > 2.0 {
                            previewBottomOcclusionHeight = height
                        }
                    }
                )
                .transition(.opacity)
            } else {
                NavigationHUDView(
                    nav: nav,
                    theme: theme,
                    music: music,
                    isFollowingMapCamera: $isFollowingMapCamera,
                    isNorthUpCamera: $isNorthUpCamera,
                    isHudControlsVisible: isHudControlsVisible && !isMainDrawerOpen,
                    isBottomControlsExpanded: $isBottomControlsExpanded,
                    suppressBottomBar: pendingLongPressPin != nil || isMainDrawerOpen,
                    onHudInteraction: {
                        wakeHudControls()
                    },
                    onOpenSearch: { openGlassDrawer(.search) },
                    onOpenCctvNearMe: { openGlassDrawer(.cctvNearMe) },
                    onOpenSettings: { openGlassDrawer(.settings) },
                    onLongPressSettings: {
                        if nav.isDeveloperDebugMode {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            nav.exitDeveloperDebugMode()
                            isFollowingMapCamera = true
                            showTransientToast(theme.tr(
                                "已退出開發者調試，回到真實定位點",
                                "Exited Developer Debug and restored real GPS"
                            ))
                        } else {
                            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                            nav.enterDeveloperDebugMode()
                            navigationReturnStack.removeAll()
                            presentManagedSheet(.developerDebug)
                        }
                    },
                    onOpenDeveloperDebug: {
                        navigationReturnStack.removeAll()
                        presentManagedSheet(.developerDebug)
                    },
                    onOpenWaypoints: {
                        openLiveRouteStopsEditor()
                    },
                    onOpenMusicLibraryPicker: {
                        Task { @MainActor in
                            #if canImport(MediaPlayer)
                            let granted = await music.requestMediaLibraryPermission()
                            if granted {
                                navigationReturnStack.removeAll()
                                presentManagedSheet(.musicLibraryPicker)
                            } else {
                                showTransientToast(theme.tr("請在 iOS 設定開啟 Apple Music 媒體庫權限", "Enable Apple Music access in iOS Settings"))
                            }
                            #endif
                        }
                    },
                    isParkingLayerVisible: showParkingMapLayer,
                    onOpenParking: {
                        parkingInitialLandmark = nil
                        openGlassDrawer(.parking)
                    },
                    onToggleParkingLayer: {
                        toggleParkingMapLayerWithToast()
                    },
                    onInspectEnforcement: { item in
                        wakeHudControls()
                        presentEnforcementDetail(item)
                    },
                    onLongPressSpeedometer: {
                        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                        navigationReturnStack.removeAll()
                        showWindshieldHud = true
                    },
                    onLongPressVehicle: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        navigationReturnStack.removeAll()
                        presentManagedSheet(.vehicleManager)
                    },
                    onLongPressCompass: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        navigationReturnStack.removeAll()
                        presentManagedSheet(.parkedFinder)
                    },
                    onLongPressRoadFooter: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        navigationReturnStack.removeAll()
                        presentManagedSheet(.emergencyCard)
                    },
                    onTripleTapRoadFooter: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        navigationReturnStack.removeAll()
                        presentManagedSheet(.parkedFinder)
                    },
                    onToggleVoiceMute: { enabled in
                        showTransientToast(enabled
                            ? theme.tr("已開啟語音播報", "Voice Guidance On", "音声案内オン")
                            : theme.tr("已關閉語音播報", "Voice Muted", "音声をミュートしました"))
                    },
                    onFooterWheelPickerVisibilityChanged: { expanded in
                        isFooterWheelPickerExpanded = expanded
                    }
                )
                .onAppear {
                    scheduleHudAutoHide()
                }
            }

            // Unified bottom floating overlay stack (Toast + Map Status Pill never overlap each other or HUD!)
            bottomFloatingStatusStack
        }
        // Keep MapLibre, HUD, and background status layers strictly invariant to keyboard safe-area changes
        // so opening the keyboard inside a drawer NEVER shrinks or re-lays out the map/HUD behind it.
        .ignoresSafeArea(.keyboard)
    }

    @ViewBuilder
    private func activeNavPlaceActionCard(pin: PendingLongPressPin, compact: Bool = false) -> some View {
        let straightMeters = CLLocation(latitude: nav.currentCoordinate.latitude, longitude: nav.currentCoordinate.longitude)
            .distance(from: CLLocation(latitude: pin.coordinate.latitude, longitude: pin.coordinate.longitude))
        let distStr = straightMeters >= 1000
            ? String(format: "%.1f km", straightMeters / 1000.0)
            : "\(max(10, Int((straightMeters / 10.0).rounded() * 10))) m"
        let subline = pin.address.isEmpty
            ? String(format: "%.5f, %.5f", pin.coordinate.latitude, pin.coordinate.longitude)
            : pin.address
        let outerRadius = SHLayout.secondaryCardRadius(compact: compact)
        let innerPad: CGFloat = compact ? 12 : 14
        let innerBtnRadius = SHLayout.concentricRadius(outer: outerRadius, padding: innerPad, minRadius: 10)

        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            HStack(alignment: .top, spacing: 10) {
                if canReturnFromPlaceActionCard {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            pendingLongPressPin = nil
                        }
                        _ = popBackNavigation()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: compact ? 13 : 14, weight: .bold))
                            .foregroundStyle(.primary)
                            .frame(width: compact ? 30 : 34, height: compact ? 30 : 34)
                            .background(Color.primary.opacity(0.09), in: Circle())
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("返回搜尋結果", "Back to Search", "検索に戻る"))
                } else {
                    Image(systemName: "mappin.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                        .padding(.top, 2)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(pin.title)
                        .font(compact ? .subheadline.weight(.bold) : .headline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(theme.tr("直線距離 \(distStr)", "\(distStr) away", "直線距離 \(distStr)"))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(theme.routeGlowColor)
                        Text("•")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(subline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    let chosen = pin
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    pushReturnStep(.placeActionCard(chosen))
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        pendingLongPressPin = nil
                    }
                    parkingInitialLandmark = (chosen.title, chosen.coordinate)
                    openGlassDrawer(.parking, resetReturnStack: false)
                } label: {
                    Image(systemName: "parkingsign.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.blue)
                        .shMinimumTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("搜尋此地點附近停車場", "Find Parking Nearby", "周辺の駐車場を探す"))

                Button {
                    if canReturnFromPlaceActionCard {
                        _ = navigationReturnStack.popLast()
                    }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        pendingLongPressPin = nil
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .shMinimumTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("關閉", "Close", "閉じる"))
            }

            HStack(spacing: 8) {
                // 1. Add as Intermediate Waypoint (go here first, then original destination) — with preferred route selection!
                Button {
                    let chosen = pin
                    if canReturnFromPlaceActionCard {
                        _ = navigationReturnStack.popLast()
                    }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        pendingLongPressPin = nil
                    }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    addStopWithPreferredRouteReview(
                        title: chosen.title,
                        address: chosen.address,
                        coordinate: chosen.coordinate,
                        mode: .addWaypoint,
                        destinationHint: chosen.destinationHint
                    )
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                        Text(theme.tr("中途點", "Add Stop", "経由地"))
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .padding(.vertical, 8)
                    .background(Color.blue, in: RoundedRectangle(cornerRadius: innerBtnRadius, style: .continuous))
                    .foregroundStyle(.white)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr(
                    "加入 \(pin.title) 為中途點",
                    "Add \(pin.title) as stop",
                    "\(pin.title) を経由地に追加"
                ))

                // 2. Extend Final Destination (go to original destination first, then continue here) — with preferred route selection!
                Button {
                    let chosen = pin
                    if canReturnFromPlaceActionCard {
                        _ = navigationReturnStack.popLast()
                    }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        pendingLongPressPin = nil
                    }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    addStopWithPreferredRouteReview(
                        title: chosen.title,
                        address: chosen.address,
                        coordinate: chosen.coordinate,
                        mode: .extendDestination,
                        destinationHint: chosen.destinationHint
                    )
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "arrow.forward.to.line.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                        Text(theme.tr("延長終點", "Extend", "終点延長"))
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .padding(.vertical, 8)
                    .background(Color.teal, in: RoundedRectangle(cornerRadius: innerBtnRadius, style: .continuous))
                    .foregroundStyle(.white)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr(
                    "延長終點至 \(pin.title)",
                    "Extend destination to \(pin.title)",
                    "目的地を \(pin.title) まで延長"
                ))

                // 3. Replace Destination (reroute directly here instead) — with preferred route selection!
                Button {
                    let chosen = pin
                    if canReturnFromPlaceActionCard {
                        _ = navigationReturnStack.popLast()
                    }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        pendingLongPressPin = nil
                    }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    addStopWithPreferredRouteReview(
                        title: chosen.title,
                        address: chosen.address,
                        coordinate: chosen.coordinate,
                        mode: .replaceDestination,
                        destinationHint: chosen.destinationHint
                    )
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                        Text(theme.tr("取代目的地", "Replace", "目的地変更"))
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .padding(.vertical, 8)
                    .background(Color.orange, in: RoundedRectangle(cornerRadius: innerBtnRadius, style: .continuous))
                    .foregroundStyle(.white)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr(
                    "以 \(pin.title) 取代目的地",
                    "Replace destination with \(pin.title)",
                    "目的地を \(pin.title) に変更"
                ))
            }
        }
        .padding(innerPad)
        .shAppleMapsSheetGlass(theme, cornerRadius: outerRadius)
    }

    private func wakeHudControls() {
        hudInteractionClock.lastTime = Date().timeIntervalSinceReferenceDate
        if !isHudControlsVisible {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                isHudControlsVisible = true
            }
        }
        scheduleHudAutoHide()
    }

    private func openLiveRouteStopsEditor() {
        guard nav.destinationCoordinate != nil else { return }
        hudInteractionClock.autoHideTask?.cancel()
        isFollowingMapCamera = false
        isBottomControlsExpanded = false
        isFooterWheelPickerExpanded = false
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            isEditingRouteStops = true
        }
        nav.fitEntirePreviewRoute(allowDuringActiveNav: true)
    }

    private func closeLiveRouteStopsEditor() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            isEditingRouteStops = false
        }
        if nav.driveMode == .activeNavigation {
            isFollowingMapCamera = true
            wakeHudControls()
        } else if nav.driveMode == .routePreview {
            nav.fitEntirePreviewRoute()
        }
    }

    private func toggleParkingMapLayerWithToast() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showParkingMapLayer.toggle()
        showTransientToast(showParkingMapLayer
            ? theme.tr("已顯示地圖停車場 P 標記", "Parking Markers Shown", "駐車場Pマーク表示オン")
            : theme.tr("已隱藏地圖停車場 P 標記", "Parking Markers Hidden", "駐車場Pマーク非表示"))
    }

    private func toggleOrWakeHudControlsFromMapTap() {
        // v3.4.3 + v3.4.5 Guard: Ignore map taps arriving within 350ms of any HUD orb/rail touch-down
        // so a bumpy-ride finger slip on the right orb rail NEVER accidentally retracts the HUD!
        guard (Date().timeIntervalSinceReferenceDate - hudInteractionClock.lastTime) >= 0.35 else { return }
        if music.isExpanded {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                music.isExpanded = false
            }
        }
        guard nav.driveMode != .routePreview, !isEditingRouteStops else { return }
        if nav.driveMode == .activeNavigation {
            // Req #118 (v1.0.65): Tapping the map once expands the bottom ETA capsule;
            // tapping again collapses it cleanly (coordinated with auto-hide HUD controls).
            let nextExpanded = !isBottomControlsExpanded
            withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
                isBottomControlsExpanded = nextExpanded
                if theme.autoHideHudControls {
                    isHudControlsVisible = nextExpanded
                }
            }
            if theme.autoHideHudControls {
                if nextExpanded {
                    scheduleHudAutoHide()
                } else {
                    hudInteractionClock.autoHideTask?.cancel()
                }
            }
            return
        }
        guard theme.autoHideHudControls else { return }
        if isHudControlsVisible {
            hudInteractionClock.autoHideTask?.cancel()
            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                isHudControlsVisible = false
            }
        } else {
            wakeHudControls()
        }
    }

    private func scheduleHudAutoHide() {
        hudInteractionClock.autoHideTask?.cancel()
        guard theme.autoHideHudControls,
              activeSheet == nil,
              activeGlassDrawer == nil,
              !showWindshieldHud,
              !isEditingRouteStops,
              nav.driveMode != .routePreview else {
            return
        }
        hudInteractionClock.autoHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(7.0))
            guard !Task.isCancelled,
                  theme.autoHideHudControls,
                  activeSheet == nil,
                  activeGlassDrawer == nil,
                  !showWindshieldHud,
                  !isEditingRouteStops,
                  nav.driveMode != .routePreview else { return }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                isHudControlsVisible = false
            }
        }
    }

    private func showTransientToast(_ message: String) {
        toastDismissTask?.cancel()
        withAnimation(.spring(duration: 0.28)) {
            transientToastMessage = message
        }
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                transientToastMessage = nil
            }
        }
    }

    private var isMapStatusPillVisible: Bool {
        switch mapManager.state {
        case .ready:
            return false
        case .mounting, .extracting:
            return true
        case .notInstalled, .failed:
            return !dismissedMapNoticeBanner
        }
    }

    private var hasActiveBottomStatusStack: Bool {
        transientToastMessage != nil || isMapStatusPillVisible
    }

    @ViewBuilder
    private var bottomFloatingStatusStack: some View {
        if hasActiveBottomStatusStack {
            dockedNonOverlappingStatusContainer(zIndex: 45, extraBottomOffset: 0) {
                VStack(spacing: 8) {
                    if let toast = transientToastMessage {
                        Text(toast)
                            .font(.caption.bold())
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .shAppleMapsCapsuleGlass(theme)
                            .allowsHitTesting(false)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    mapStatusFloatingPillBody
                }
            }
        }
    }

    @ViewBuilder
    private var mapStatusFloatingPillBody: some View {
        switch mapManager.state {
        case .ready:
            EmptyView()
        case .mounting:
            HStack(spacing: 8) {
                ProgressView()
                    .tint(theme.routeGlowColor)
                Text(theme.tr("正在載入離線地圖...", "Loading offline map..."))
                    .font(.caption.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .shAppleMapsCapsuleGlass(theme)
            .allowsHitTesting(false)
        case .extracting(let progress, _):
            HStack(spacing: 8) {
                ProgressView(value: progress)
                    .frame(width: 72)
                    .tint(theme.routeGlowColor)
                Text(theme.tr(
                    "圖資匯入 \(Int(progress * 100))%",
                    "Importing Map \(Int(progress * 100))%",
                    "地図読込中 \(Int(progress * 100))%"
                ))
                    .font(.caption.bold().monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .shAppleMapsCapsuleGlass(theme)
            .allowsHitTesting(false)
        case .notInstalled, .failed:
            if !dismissedMapNoticeBanner {
                HStack(spacing: 8) {
                    Image(systemName: "map.fill")
                        .foregroundStyle(theme.routeGlowColor)
                    Text(theme.tr("尚未載入離線圖資", "Offline map not installed"))
                        .font(.caption.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Button {
                        openGlassDrawer(.settings)
                    } label: {
                        Text(theme.tr("前往設定", "Settings", "設定へ"))
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .background(theme.routeGlowColor, in: Capsule())
                            .foregroundStyle(theme.routeGlowForegroundColor)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("前往設定安裝離線地圖", "Open Settings to install offline map", "設定を開いてオフライン地図を導入"))

                    Button {
                        dismissedMapNoticeBanner = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .shMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("關閉", "Dismiss", "閉じる"))
                }
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .padding(.vertical, 4)
                .shAppleMapsCapsuleGlass(theme)
            }
        }
    }

    /// Req #4 + v3.4.0 Fix: Positions bottom floating status pills, toasts & clipboard banner safely above
    /// the bottom HUD bar in Portrait and inside the open right canvas in Landscape without overlapping!
    private func dockedNonOverlappingStatusContainer<Content: View>(
        zIndex: Double = 32,
        extraBottomOffset: CGFloat = 0,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        GeometryReader { geo in
            let isLandscape = SHLayout.isLandscape(
                viewport: geo.size,
                verticalSizeClass: verticalSizeClass,
                horizontalSizeClass: horizontalSizeClass
            )
            let isUltraShort = !isLandscape && SHLayout.isUltraShortPortrait(viewport: geo.size)
            let hMargin = SHLayout.hudHorizontalMargin(isLandscape: isLandscape, viewportWidth: geo.size.width)
            let usableW = max(320, geo.size.width - hMargin * 2)
            let leftSidebarW = SHLayout.landscapeHudSidebarWidth(usableWidth: usableW, uiScale: theme.effectiveUiScale)
            let bottomClearance = SHLayout.hudOverlayBottomClearance(
                isLandscape: isLandscape,
                isActiveNavigation: nav.driveMode == .activeNavigation,
                isBottomExpanded: isBottomControlsExpanded,
                bottomSafeInset: geo.safeAreaInsets.bottom,
                isUltraShortPortrait: isUltraShort
            )
            let wheelExtra: CGFloat = (!isLandscape && isFooterWheelPickerExpanded) ? 165.0 : 0.0
            let portraitMusicExtra: CGFloat = (!isLandscape && music.isExpanded)
                ? (music.isControllingAppleMusic ? 104.0 : 62.0)
                : 0.0
            let placeCardClearance: CGFloat = (!isLandscape && pendingLongPressPin != nil) ? 168.0 : 0.0
            let drawerClearance: CGFloat = (!isLandscape && activeGlassDrawer != nil && drawerPortraitOcclusion > 0)
                ? (drawerPortraitOcclusion + 12.0)
                : 0.0
            let resolvedPortraitBottom = max(bottomClearance + wheelExtra + portraitMusicExtra, max(placeCardClearance, drawerClearance))
            VStack {
                Spacer(minLength: 0)
                HStack {
                    if isLandscape {
                        Spacer(minLength: leftSidebarW + hMargin + 12)
                    } else {
                        Spacer(minLength: 0)
                    }
                    content()
                    Spacer(minLength: isLandscape ? 12 : 0)
                }
                .padding(.horizontal, isLandscape ? 0 : hMargin)
                .padding(.bottom, (isLandscape ? (!isFollowingMapCamera ? 64 : 18) : resolvedPortraitBottom) + extraBottomOffset)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea(.keyboard)
        .zIndex(zIndex)
    }

    /// New Req #1: Clean mainstream iOS App Welcome / Feature Introduction Screen (NO import wall!).
    private var appWelcomeIntroView: some View {
        GeometryReader { geo in
            let isLandscape = SHLayout.isLandscape(
                viewport: geo.size,
                verticalSizeClass: verticalSizeClass,
                horizontalSizeClass: horizontalSizeClass
            )
            ZStack {
                LinearGradient(
                    colors: [Color(hex: "#070D19"), Color(hex: "#101E34"), Color(hex: "#0B1424")],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                if isLandscape {
                    HStack(alignment: .center, spacing: 24) {
                        VStack(spacing: 14) {
                            Image(systemName: "location.north.circle.fill")
                                .font(.system(size: 58))
                                .foregroundStyle(theme.routeGlowColor.gradient)
                                .shadow(color: theme.routeGlowColor.opacity(0.45), radius: 16, y: 5)

                            Text(theme.tr("歡迎使用 Shiori OSM", "Welcome to Shiori OSM"))
                                .font(.title.bold())
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)

                            Text(theme.tr("OpenStreetMap 台灣強化路網 × Overture 3D 建築 × 零偏移三車種離線導航", "Enhanced Taiwan OSM Roads × Overture 3D Buildings × Zero-Offset 3-Vehicle Nav"))
                                .font(.caption)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(Color.white.opacity(0.75))

                            Button {
                                withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                                    hasCompletedWelcomeIntro = true
                                }
                                nav.startBrowseLocationUpdates()
                            } label: {
                                Text(theme.tr("開始使用", "Get Started"))
                                    .font(.headline.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    .foregroundStyle(theme.routeGlowForegroundColor)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 8)
                        }
                        .frame(maxWidth: 300)

                        ScrollView(.vertical) {
                            introFeatureCard
                        }
                        .scrollIndicators(.hidden)
                        .frame(maxWidth: 440)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                } else {
                    VStack(spacing: 0) {
                        ScrollView(.vertical) {
                            VStack(spacing: 22) {
                                VStack(spacing: 12) {
                                    Image(systemName: "location.north.circle.fill")
                                        .font(.system(size: 68))
                                        .foregroundStyle(theme.routeGlowColor.gradient)
                                        .shadow(color: theme.routeGlowColor.opacity(0.45), radius: 18, y: 6)

                                    Text(theme.tr("歡迎使用 Shiori OSM", "Welcome to Shiori OSM"))
                                        .font(.largeTitle.bold())
                                        .foregroundStyle(.white)
                                        .multilineTextAlignment(.center)

                                    Text(theme.tr("OpenStreetMap 台灣強化路網 × Overture 3D 建築 × 零偏移三車種離線導航", "Enhanced Taiwan OSM Roads × Overture 3D Buildings × Zero-Offset 3-Vehicle Nav"))
                                        .font(.subheadline)
                                        .multilineTextAlignment(.center)
                                        .foregroundStyle(Color.white.opacity(0.75))
                                        .padding(.horizontal, 20)
                                }
                                .padding(.top, 24)

                                introFeatureCard
                                    .frame(maxWidth: SHLayout.portraitMaxFloatingWidth)
                                    .padding(.horizontal, 20)
                            }
                            .padding(.bottom, 16)
                        }
                        .scrollIndicators(.hidden)

                        Button {
                            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                                hasCompletedWelcomeIntro = true
                            }
                            nav.startBrowseLocationUpdates()
                        } label: {
                            Text(theme.tr("開始使用", "Get Started"))
                                .font(.headline.bold())
                                .frame(maxWidth: SHLayout.portraitMaxFloatingWidth)
                                .frame(minHeight: 52)
                                .background(theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .foregroundStyle(theme.routeGlowForegroundColor)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                        .padding(.bottom, max(16, geo.safeAreaInsets.bottom > 0 ? 12 : 20))
                    }
                }
            }
        }
    }

    private var introFeatureCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            introFeatureRow(
                icon: "moped.fill",
                tint: .cyan,
                title: theme.tr("汽車・大型重機・白牌機車專屬路權", "Car, Big Bike & Scooter Road Rights"),
                description: theme.tr("自動區分快慢車道、高架平面與兩段式待轉，並支援禁轉時段規則。", "Smart fast/slow lanes, viaduct/surface separation & two-stage left turns.")
            )
            introFeatureRow(
                icon: "camera.metering.spot",
                tint: .orange,
                title: theme.tr("精準車道測速與科技執法預警", "Directional Speed & AI Camera Alerts"),
                description: theme.tr("辨識行駛方向與車道，整合固定測速、區間測速與科技執法提醒。", "Direction-aware fixed cameras, average speed zones & AI enforcement.")
            )
            introFeatureRow(
                icon: "map.fill",
                tint: .mint,
                title: theme.tr("全台離線 3D 地圖與完整地址地標", "Full Offline 3D Taiwan Map & Addresses"),
                description: theme.tr("零網路也能秒速搜尋台灣門牌地址、交叉路口與常用收藏資料夾。", "Instant offline search for addresses, intersections & organized favorites.")
            )
            introFeatureRow(
                icon: "sparkles",
                tint: .purple,
                title: theme.tr("Liquid Glass 極簡駕馭介面", "Minimalist Liquid Glass Driving UI"),
                description: theme.tr("動態島即時指引、行車黑盒子紀錄與可自訂語音包一次到位。", "Live Activities, Trip BlackBox recorder & custom voice studio.")
            )
        }
        .padding(18)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func introFeatureRow(icon: String, tint: Color, title: String, description: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func presentEnforcementDetail(_ item: SHEnforcementDetailItem) {
        if activeSheet?.id == ActiveSheet.search.id || activeGlassDrawer == .search {
            pushReturnStep(.search(searchSessionBox.snapshot))
        } else if isParkingDrawerActive {
            pushReturnStep(.parking(parkingSessionBox.snapshot))
        } else if nav.driveMode == .routePreview {
            pushReturnStep(.routePreviewOverlay)
        }
        presentManagedSheet(.enforcementDetail(item))
        let needsTechEnrich = item.cameraType == .aiEnforcement && item.enforcementLabel.isEmpty
        if item.cameraID != 0 && (item.roadName.isEmpty || (item.cameraType.isSection && item.sectionLengthMeters == 0) || needsTechEnrich) {
            Task {
                if let enriched = await nav.routingClient.cameraDetails(id: item.cameraID) {
                    let merged = SHEnforcementDetailItem(
                        cameraID: enriched.cameraID,
                        cameraType: enriched.cameraType,
                        speedLimitKmh: enriched.speedLimitKmh > 0 ? enriched.speedLimitKmh : item.speedLimitKmh,
                        sectionLengthMeters: enriched.sectionLengthMeters > 0 ? enriched.sectionLengthMeters : item.sectionLengthMeters,
                        roadName: !enriched.roadName.isEmpty ? enriched.roadName : item.roadName,
                        distanceMeters: item.distanceMeters,
                        coordinate: enriched.coordinate,
                        enforcementTags: enriched.enforcementTags != 0 ? enriched.enforcementTags : item.enforcementTags,
                        enforcementTagCount: enriched.enforcementTagCount > 0 ? enriched.enforcementTagCount : item.enforcementTagCount,
                        enforcementLabel: !enriched.enforcementLabel.isEmpty ? enriched.enforcementLabel : item.enforcementLabel
                    )
                    if case .enforcementDetail(let current) = activeSheet, current.cameraID == item.cameraID {
                        activeSheet = .enforcementDetail(merged)
                    }
                }
            }
        }
    }

    // MARK: - Deep Links & Smart Clipboard

    private func handleIncomingURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        let lowerName = url.lastPathComponent.lowercased()
        if ext == "skey" {
            Task {
                hasCompletedWelcomeIntro = true
                let ok = await mapManager.importEncryptedFeedKey(from: url)
                showTransientToast(ok
                    ? theme.tr("已匯入圖資更新憑證", "Map credential imported", "更新証明書を読み込みました")
                    : theme.tr("憑證匯入失敗", "Credential import failed", "証明書の読み込みに失敗しました")
                )
            }
            return
        }
        if ext == "smap" || ext == "spack" || ext == "pmtiles" || ext == "snet"
            || (ext == "sqlite" && (lowerName.contains("alert") || lowerName.contains("search"))) {
            Task {
                hasCompletedWelcomeIntro = true
                await mapManager.importFile(from: url)
                if case .ready(let info) = mapManager.state {
                    showTransientToast(theme.tr(
                        "已切換至圖資 \(info.mapVersion)",
                        "Mounted map \(info.mapVersion)",
                        "地図 \(info.mapVersion) を適用しました"
                    ))
                }
            }
            return
        }
        if ext == "svoice" {
            Task {
                _ = try? await audio.importVoicePack(from: url)
                hasCompletedWelcomeIntro = true
                navigationReturnStack.removeAll()
                presentManagedSheet(.voiceStudio)
            }
            return
        }
        if ext == "vvm" {
            Task {
                await audio.voicevox.importVvmFile(from: url)
                hasCompletedWelcomeIntro = true
                navigationReturnStack.removeAll()
                presentManagedSheet(.settings)
            }
            return
        }
        if ext == "sbak" {
            Task {
                try? await backup.restoreBackupArchive(from: url)
                theme.reloadFromUserDefaults()
                audio.reloadFromUserDefaults()
                music.reloadFromUserDefaults()
                audio.isMuted = !theme.enableVoiceGuidance
                if !theme.enableVoiceGuidance {
                    audio.stopAllPlayback()
                }
                nav.reloadPreferencesFromUserDefaults()
                audio.reloadInstalledPacks()
                await recorder.refreshTrips()
                hasCompletedWelcomeIntro = true
                navigationReturnStack.removeAll()
                presentManagedSheet(.settings)
            }
            return
        }
        if let scheme = url.scheme?.lowercased(), (scheme == "shiori-osm" || scheme == "shiori") {
            Task {
                hasCompletedWelcomeIntro = true
                if let resolved = await GoogleMapsLinkParser.resolveSharedInput(url.absoluteString) {
                    await nav.startNavigation(
                        to: resolved.coordinate,
                        title: resolved.title,
                        destinationHint: SHDestinationHint.parse(fromAddress: resolved.title, preferRightSide: true)
                    )
                }
            }
        }
    }

    /// DEF-11b + Bug #7 Fix: Evaluates `UIPasteboard.general.detectedPatterns` inside a `nonisolated` async helper
    /// (returning only `Bool` across the `@MainActor` boundary — 100% Swift 6 Sendable-safe & crash-free on resume!).
    nonisolated private static func pasteboardHasProbableWebURL() async -> Bool {
        let targetPatterns: Set<PartialKeyPath<UIPasteboard.DetectedValues>> = [\.probableWebURL]
        guard let patterns = try? await UIPasteboard.general.detectedPatterns(for: targetPatterns) else {
            return false
        }
        return patterns.contains(\.probableWebURL)
    }

    private func checkClipboardForSharedMapLink() {
        guard theme.autoDetectClipboardLinks,
              hasCompletedWelcomeIntro,
              case .ready = mapManager.state else {
            return
        }
        let pb = UIPasteboard.general
        guard pb.changeCount != lastCheckedClipboardChangeCount else { return }
        lastCheckedClipboardChangeCount = pb.changeCount

        Task { @MainActor in
            guard await Self.pasteboardHasProbableWebURL(),
                  let str = UIPasteboard.general.string,
                  GoogleMapsLinkParser.containsGoogleMapsLink(str),
                  let resolved = await GoogleMapsLinkParser.resolveSharedInput(str) else {
                return
            }
            withAnimation(.spring()) {
                clipboardResolvedLink = resolved
            }
        }
    }

    @MainActor
    private func refreshVisibleParkingLots(force: Bool = false) async {
        guard showParkingMapLayer else {
            if !visibleParkingLots.isEmpty {
                visibleParkingLots = []
            }
            return
        }
        guard case .ready(let info) = mapManager.state else {
            return
        }
        let targetCenter: CLLocationCoordinate2D = {
            if let dest = nav.destinationCoordinate,
               CLLocationCoordinate2DIsValid(dest),
               (nav.driveMode == .routePreview ||
                SHParkingLotItem.haversineMeters(nav.currentCoordinate, dest) <= 2_000.0) {
                return dest
            }
            return nav.currentCoordinate
        }()
        guard CLLocationCoordinate2DIsValid(targetCenter) else { return }

        let activeVehicle = nav.preferences.vehicle
        if !force,
           lastParkingQueryVehicle == activeVehicle,
           CLLocationCoordinate2DIsValid(lastParkingQueryCoord),
           SHParkingLotItem.haversineMeters(lastParkingQueryCoord, targetCenter) < 450.0 {
            return
        }

        lastParkingQueryCoord = targetCenter
        lastParkingQueryVehicle = activeVehicle

        await parkingStore.configure(sqlitePath: info.rootDirectory.appendingPathComponent("search.sqlite").path)
        let lots = await parkingStore.nearbyParkingLots(
            center: targetCenter,
            radiusMeters: 1_500.0,
            vehicleMode: activeVehicle,
            limit: 45
        )
        visibleParkingLots = lots
    }
}

private struct ClipboardDestinationBanner: View {
    let destination: SHResolvedSharedDestination
    let vehicleDisplayName: String
    let theme: ThemeManager
    let onStartNavigation: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "mappin.and.ellipse")
                .font(.title2)
                .foregroundStyle(theme.routeGlowColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(theme.tr(
                    "偵測到複製的地圖地點：\(destination.title)",
                    "Detected Copied Map Place: \(destination.title)",
                    "コピーした地図地点を検出：\(destination.title)"
                ))
                    .font(.subheadline.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(theme.tr(
                    "依 \(vehicleDisplayName) 路權直接導航？",
                    "Navigate using \(vehicleDisplayName) routing?",
                    "\(vehicleDisplayName)ルートで今すぐ案内しますか？"
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            Button(action: onStartNavigation) {
                Text(theme.tr("導航", "Go", "ナビ"))
                    .font(.subheadline.bold())
                    .padding(.horizontal, 14)
                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                    .background(theme.routeGlowColor, in: Capsule())
                    .foregroundStyle(theme.routeGlowForegroundColor)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(theme.tr(
                "開始導航至 \(destination.title)",
                "Start navigation to \(destination.title)",
                "\(destination.title) へナビを開始"
            ))

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .shMinimumTouchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(theme.tr("關閉", "Dismiss", "閉じる"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 10)
        .shAppleMapsSheetGlass(theme, cornerRadius: SHLayout.secondaryCardRadius(compact: false))
        .frame(maxWidth: SHLayout.portraitMaxFloatingWidth)
    }
}

private struct AppUpdatePromptSheetView: View {
    let appUpdate: SHAppUpdateService
    let theme: ThemeManager
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView(.vertical) {
                VStack(spacing: 16) {
                    Image(systemName: "arrow.down.app.fill")
                        .font(.system(size: 50))
                        .foregroundStyle(theme.routeGlowColor.gradient)
                        .padding(.top, 8)

                    if let release = appUpdate.availableUpdate {
                        VStack(spacing: 6) {
                            Text(theme.tr("發現新版 Shiori OSM", "New Shiori OSM Available", "新しいバージョンがあります"))
                                .font(.title3.bold())
                                .multilineTextAlignment(.center)
                            Text("\(release.versionBadge)\(release.releasedAt.map { " • \($0.prefix(10))" } ?? "")")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(theme.routeGlowColor)
                        }

                        Text(release.notes)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else {
                        Text(appUpdate.lastStatusMessage ?? theme.tr("目前已是最新版本", "You are up to date", "最新バージョンです"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .bottom) {
                updateActionBar
            }
            .navigationTitle(theme.tr("App 版本更新", "App Update", "アプリ更新"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(theme.tr("關閉", "Close", "閉じる"), action: onClose)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var updateActionBar: some View {
        VStack(spacing: 10) {
            if appUpdate.availableUpdate != nil {
                Button {
                    _ = appUpdate.openDownloadFolder()
                    onClose()
                } label: {
                    Label(
                        theme.tr("前往 Google Drive 下載新版 .ipa", "Open Google Drive to Download .ipa", "Google Drive で .ipa をダウンロード"),
                        systemImage: "arrow.up.right.square.fill"
                    )
                    .font(.headline.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .padding(.horizontal, 12)
                    .background(theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(theme.routeGlowForegroundColor)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 10) {
                    Button {
                        appUpdate.skipCurrentAvailableUpdate()
                        onClose()
                    } label: {
                        Text(theme.tr("略過此版", "Skip This Version", "このバージョンをスキップ"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)

                    Button {
                        onClose()
                    } label: {
                        Text(theme.tr("稍後提醒", "Remind Later", "あとで"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Button(action: onClose) {
                    Text(theme.tr("關閉", "Close", "閉じる"))
                        .font(.headline.bold())
                        .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                        .background(theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(theme.routeGlowForegroundColor)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
    }
}

#Preview("Welcome Intro Shell") {
    let deps = SHAppDependencies(inMemoryPreview: true)
    RootNavigationShellView(
        modelContainer: deps.modelContainer,
        mapManager: deps.mapManager,
        theme: deps.themeManager,
        audio: deps.audioManager,
        backup: deps.backupManager,
        recorder: deps.tripRecorder,
        nav: deps.navSession
    )
    .modelContainer(deps.modelContainer)
}
