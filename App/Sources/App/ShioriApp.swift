import SwiftUI
import SwiftData
import UIKit
import CoreLocation
import UniformTypeIdentifiers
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
        let routing: any ShioriMapRoutingClient = inMemoryPreview ? SHPreviewMapRoutingClient() : ShioriMapEngine.shared
        let telemetry: any SHTelemetryProviding = inMemoryPreview ? SHPreviewTelemetryService() : SensorFusionService()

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
                nav: dependencies.navSession
            )
            .environment(dependencies.themeManager)
            .environment(dependencies.audioManager)
            .environment(dependencies.backupManager)
            .environment(dependencies.tripRecorder)
            .environment(dependencies.navSession)
        }
        .modelContainer(dependencies.modelContainer)
    }
}

// MARK: - Observation-Isolated Map Canvas Container (v1.0.21 Thermal Optimization)

private struct ShioriMapCanvasContainerView: View {
    let nav: NavSessionController
    let mapManager: ShioriMapVault
    let theme: ThemeManager
    let isSceneActive: Bool
    let isLiveRouteOverviewActive: Bool
    @Binding var isFollowingMapCamera: Bool
    @Binding var isNorthUpCamera: Bool
    let onLongPressCoordinate: (CLLocationCoordinate2D) -> Void
    let onSelectEnforcement: (SHEnforcementDetailItem) -> Void
    let onMapTappedBackground: () -> Void

    var body: some View {
        ShioriMapLibreView(
            userCoordinate: nav.currentCoordinate,
            userHeading: nav.currentHeading,
            speedKmh: nav.currentSpeedKmh,
            isSceneActive: isSceneActive,
            isFollowingUser: $isFollowingMapCamera,
            isNorthUp: $isNorthUpCamera,
            autoRecenterAfterPan: theme.autoRecenterMapAfterPan,
            distanceToNextManeuverMeters: nav.driveMode == .activeNavigation ? nav.distanceToNextManeuverMeters : nil,
            activeRouteID: nav.activeRoute?.id,
            activeRouteCoordinates: nav.activeRoute?.coordinates ?? [],
            activeRouteSegmentIndex: nav.activePolylineSegmentIndex,
            activeRouteSegmentFraction: nav.activePolylineSegmentFraction,
            destinationCoordinate: nav.destinationCoordinate,
            destinationTitle: nav.destinationName,
            waypointCoordinates: nav.waypoints.map(\.coordinate),
            approachingCameras: nav.approachingCameras,
            activeSectionStartCameraID: nav.activeSectionSpeedZone?.startCameraID,
            isRoutePreviewMode: nav.driveMode == .routePreview || isLiveRouteOverviewActive,
            isLiveStopEditorMode: isLiveRouteOverviewActive,
            alternativeRoutePolylines: nav.alternativePreviewRoutePolylines,
            previewFitBoundsTrigger: nav.previewFitBoundsTrigger,
            previewFocusCoordinate: nav.previewFocusCoordinate,
            theme: theme,
            mapVersionTag: mapManager.tileVersionStamp,
            performanceSettings: theme.performanceSettings,
            onLongPressCoordinate: onLongPressCoordinate,
            onSelectEnforcement: onSelectEnforcement,
            onMapTappedBackground: onMapTappedBackground
        )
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

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("shiori.hasCompletedWelcomeIntro") private var hasCompletedWelcomeIntro: Bool = false

    private enum ActiveSheet: Identifiable {
        case search
        case voiceStudio
        case cctvNearMe
        case settings
        case developerDebug
        case vehicleManager
        case waypoints
        case parkedFinder
        case emergencyCard
        case easterEggGuide
        case enforcementDetail(SHEnforcementDetailItem)
        case lookAround(SHLookAroundTarget)

        var id: String {
            switch self {
            case .search: return "search"
            case .voiceStudio: return "voiceStudio"
            case .cctvNearMe: return "cctvNearMe"
            case .settings: return "settings"
            case .developerDebug: return "developerDebug"
            case .vehicleManager: return "vehicleManager"
            case .waypoints: return "waypoints"
            case .parkedFinder: return "parkedFinder"
            case .emergencyCard: return "emergencyCard"
            case .easterEggGuide: return "easterEggGuide"
            case .enforcementDetail(let item): return "enforcement-\(item.id)"
            case .lookAround(let target): return "lookaround-\(target.id.uuidString)"
            }
        }
    }

    private enum ActiveGlassDrawer: String, Identifiable {
        case search
        case cctvNearMe
        case settings

        var id: String { rawValue }
    }

    private struct PendingLongPressPin: Identifiable {
        let id = UUID()
        let coordinate: CLLocationCoordinate2D
        let title: String
        let address: String
    }

    @State private var activeSheet: ActiveSheet?
    @State private var activeGlassDrawer: ActiveGlassDrawer?
    @State private var isEditingRouteStops: Bool = false
    @State private var pendingLongPressPin: PendingLongPressPin?
    @State private var isFollowingMapCamera: Bool = true
    @State private var isNorthUpCamera: Bool = false
    @State private var isHudControlsVisible: Bool = true
    @State private var isBottomControlsExpanded: Bool = false
    @State private var hudAutoHideTask: Task<Void, Never>?
    @State private var showWindshieldHud: Bool = false
    @State private var parkedVehicleStore = SHParkedVehicleStore()
    @State private var dismissedMapNoticeBanner: Bool = false
    @State private var clipboardResolvedLink: SHResolvedSharedDestination?
    @State private var lastCheckedClipboardChangeCount: Int = -1
    @State private var transientToastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?

    public init(
        modelContainer: ModelContainer,
        mapManager: ShioriMapVault,
        theme: ThemeManager,
        audio: AudioPromptManager,
        backup: BackupManager,
        recorder: TripRecorder,
        nav: NavSessionController
    ) {
        self.modelContainer = modelContainer
        self.mapManager = mapManager
        self.theme = theme
        self.audio = audio
        self.backup = backup
        self.recorder = recorder
        self.nav = nav
    }

    public var body: some View {
        ZStack {
            // New Req #1: Show a clean normal-app Welcome Intro screen on first launch (never a file-import screen!),
            // then proceed straight into the main map & HUD on all subsequent launches!
            if !hasCompletedWelcomeIntro {
                appWelcomeIntroView
                    .transition(.opacity)
            } else {
                mainMapAndHUD
            }

            if let sharedDest = clipboardResolvedLink, hasCompletedWelcomeIntro {
                ClipboardDestinationBanner(
                    destination: sharedDest,
                    vehicleDisplayName: nav.preferences.vehicle.localizedName(theme.appLanguage),
                    theme: theme,
                    onStartNavigation: {
                        let target = sharedDest
                        clipboardResolvedLink = nil
                        Task { await nav.startNavigation(to: target.coordinate, title: target.title) }
                    },
                    onDismiss: {
                        clipboardResolvedLink = nil
                    }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Req #117 (v1.0.63): Apple Maps iOS 26 Interactive Progressive Liquid Glass Drawers for Search, CCTV & Settings!
            if let drawer = activeGlassDrawer, hasCompletedWelcomeIntro {
                SHAppleMapsGlassDrawerContainer(
                    theme: theme,
                    initialDetent: .large,
                    onDismissCompleted: {
                        if activeGlassDrawer == drawer {
                            activeGlassDrawer = nil
                        }
                    }
                ) { requestDismiss in
                    Group {
                        switch drawer {
                        case .search:
                            DualSearchSheetView(
                                nav: nav,
                                theme: theme,
                                backup: backup,
                                onOpenLiveStopEditor: {
                                    openLiveRouteStopsEditor()
                                },
                                onRequestDismiss: requestDismiss
                            )
                        case .cctvNearMe:
                            CctvPlayerSheet(
                                centerCoordinate: nav.currentCoordinate,
                                theme: theme,
                                onRequestDismiss: requestDismiss
                            )
                        case .settings:
                            SettingsAndThemeSheetView(
                                theme: theme,
                                mapManager: mapManager,
                                backup: backup,
                                audio: audio,
                                recorder: recorder,
                                nav: nav,
                                onOpenEasterEggGuide: {
                                    activeSheet = .easterEggGuide
                                },
                                onRequestDismiss: requestDismiss
                            )
                        }
                    }
                    .modelContainer(modelContainer)
                }
                .id(drawer.id)
                .zIndex(40)
            }
        }
        .task {
            nav.setSceneActive(scenePhase == .active)
            await mapManager.checkAndMountExistingMap()
            if case .ready = mapManager.state {
                nav.startBrowseLocationUpdates()
            }
            Task {
                await mapManager.checkForOnlineMapUpdate(silent: true, autoInstallIfSmall: true)
            }
        }
        .onChange(of: mapManager.lastAutoUpdateBannerMessage) { _, msg in
            if let msg, !msg.isEmpty {
                showTransientToast(msg)
                mapManager.lastAutoUpdateBannerMessage = nil
            }
        }
        .onChange(of: mapManager.state) { _, newState in
            if case .ready = newState {
                dismissedMapNoticeBanner = false
                nav.startBrowseLocationUpdates()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            nav.setSceneActive(newPhase == .active)
            if newPhase == .active {
                checkClipboardForSharedMapLink()
            }
        }
        .onChange(of: theme.performanceSettings) { _, _ in
            nav.refreshIdleTimerAndPerformanceMode()
        }
        .onChange(of: theme.autoHideHudControls) { _, enabled in
            if enabled {
                scheduleHudAutoHide()
            } else {
                hudAutoHideTask?.cancel()
                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                    isHudControlsVisible = true
                }
            }
        }
        .onChange(of: activeSheet?.id) { _, newSheet in
            if newSheet != nil {
                hudAutoHideTask?.cancel()
            } else {
                scheduleHudAutoHide()
            }
        }
        .onChange(of: activeGlassDrawer?.id) { _, newDrawer in
            if newDrawer != nil {
                hudAutoHideTask?.cancel()
            } else {
                scheduleHudAutoHide()
            }
        }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
        .fullScreenCover(isPresented: $showWindshieldHud) {
            WindshieldHudMirrorView(
                nav: nav,
                theme: theme,
                onDismiss: { showWindshieldHud = false }
            )
        }
        .confirmationDialog(
            pendingLongPressPin?.title ?? theme.tr("地圖標記地點", "Pinned Map Location", "マップ上の地点"),
            isPresented: Binding(
                get: { pendingLongPressPin != nil },
                set: { if !$0 { pendingLongPressPin = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pin = pendingLongPressPin {
                Button(theme.tr("加入停靠點", "Add Stop", "経由地として追加")) {
                    let chosen = pin
                    pendingLongPressPin = nil
                    Task {
                        await nav.addWaypoint(title: chosen.title, address: chosen.address, coordinate: chosen.coordinate)
                        showTransientToast(theme.tr(
                            "已加入停靠點：\(chosen.title)",
                            "Added stop: \(chosen.title)",
                            "経由地を追加：\(chosen.title)"
                        ))
                    }
                }
                Button(theme.tr("改設為目的地", "Set as Destination", "目的地に変更")) {
                    let chosen = pin
                    pendingLongPressPin = nil
                    Task {
                        await nav.replaceDestination(title: chosen.title, address: chosen.address, coordinate: chosen.coordinate)
                        showTransientToast(theme.tr(
                            "已更新目的地：\(chosen.title)",
                            "Destination updated: \(chosen.title)",
                            "目的地を変更：\(chosen.title)"
                        ))
                    }
                }
                Button(theme.tr("查看實景街景 (Look Around)", "View Look Around", "Look Around を見る")) {
                    let chosen = pin
                    pendingLongPressPin = nil
                    activeSheet = .lookAround(SHLookAroundTarget(
                        title: chosen.title,
                        subtitle: chosen.address,
                        coordinate: chosen.coordinate
                    ))
                }
                Button(theme.tr("取消", "Cancel"), role: .cancel) {
                    pendingLongPressPin = nil
                }
            }
        } message: {
            if let pin = pendingLongPressPin {
                Text(pin.address.isEmpty
                     ? String(format: "%.5f, %.5f", pin.coordinate.latitude, pin.coordinate.longitude)
                     : pin.address)
            }
        }
        .sheet(item: $activeSheet) { sheet in
            Group {
                switch sheet {
                case .search:
                    DualSearchSheetView(
                        nav: nav,
                        theme: theme,
                        backup: backup,
                        onOpenLiveStopEditor: {
                            openLiveRouteStopsEditor()
                        }
                    )
                case .voiceStudio:
                    VoicePackStudioView(audioManager: audio, theme: theme)
                case .cctvNearMe:
                    CctvPlayerSheet(centerCoordinate: nav.currentCoordinate, theme: theme)
                case .settings:
                    SettingsAndThemeSheetView(
                        theme: theme,
                        mapManager: mapManager,
                        backup: backup,
                        audio: audio,
                        recorder: recorder,
                        nav: nav,
                        onOpenEasterEggGuide: {
                            activeSheet = .easterEggGuide
                        }
                    )
                case .developerDebug:
                    DeveloperDebugSheetView(
                        nav: nav,
                        theme: theme,
                        onPickOriginOnMap: {
                            activeSheet = nil
                            nav.isPickingDebugOriginOnMap = true
                            showTransientToast("請在地圖上長按任意位置以設定虛擬起點")
                        },
                        onExitAndRestoreRealGPS: {
                            activeSheet = nil
                            nav.exitDeveloperDebugMode()
                            isFollowingMapCamera = true
                            showTransientToast("已退出開發者調試，回到真實定位點")
                        }
                    )
                case .vehicleManager:
                    VehicleManagerSheetView(nav: nav, theme: theme)
                        .modelContainer(modelContainer)
                case .waypoints:
                    WaypointManagerSheetView(nav: nav, theme: theme)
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
                            showWindshieldHud = true
                        },
                        onLaunchParkedFinder: {
                            activeSheet = .parkedFinder
                        },
                        onLaunchEmergencyCard: {
                            activeSheet = .emergencyCard
                        }
                    )
                case .enforcementDetail(let item):
                    EnforcementDetailSheetView(
                        item: item,
                        activeSectionZone: nav.activeSectionSpeedZone,
                        theme: theme
                    )
                case .lookAround(let target):
                    AppleLookAroundSheetView(target: target, theme: theme)
                }
            }
            .modelContainer(modelContainer)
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
                isSceneActive: scenePhase == .active,
                isLiveRouteOverviewActive: isEditingRouteStops,
                isFollowingMapCamera: $isFollowingMapCamera,
                isNorthUpCamera: $isNorthUpCamera,
                onLongPressCoordinate: { coord in
                    Task {
                        if nav.isDeveloperDebugMode && nav.isPickingDebugOriginOnMap {
                            isFollowingMapCamera = true
                            let label = String(format: "自訂起點 (%.4f, %.4f)", coord.latitude, coord.longitude)
                            await nav.setDeveloperVirtualOrigin(coord, label: label)
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            showTransientToast("已設定虛擬起點：\(nav.currentRoadName.isEmpty ? label : nav.currentRoadName)")
                        } else if nav.driveMode == .activeNavigation || nav.driveMode == .routePreview {
                            // Bug #108 / Req #84 (v1.0.40): NEVER exit active navigation on map long-press!
                            // Resolve nearest road name and show Google Maps-style Add Stop / Extend Route / Replace options.
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            async let snapTask = ShioriMapEngine.shared.snapLocation(
                                coord,
                                headingDegrees: nil,
                                vehicle: nav.preferences.vehicle,
                                layerLock: .automatic
                            )
                            async let geoTask = SHAppleReverseGeocoder.shared.lookupExactAddress(at: coord)
                            let (snap, geo) = await (snapTask, geoTask)
                            let fallbackCoord = String(format: "自選座標 (%.4f, %.4f)", coord.latitude, coord.longitude)
                            let resolvedTitle: String = {
                                if let r = snap?.roadName, !r.isEmpty { return r }
                                if let gRoad = geo?.roadName, !gRoad.isEmpty { return gRoad }
                                return fallbackCoord
                            }()
                            let resolvedAddr: String = {
                                let district = (snap?.adminDistrict.isEmpty == false) ? snap!.adminDistrict : (geo?.adminDistrict ?? "")
                                let doorplate = (snap?.nearbyDoorplate.isEmpty == false) ? snap!.nearbyDoorplate : (geo?.doorplate ?? "")
                                let parts = [district, doorplate].filter { !$0.isEmpty }
                                return parts.joined(separator: " ")
                            }()
                            pendingLongPressPin = PendingLongPressPin(
                                coordinate: coord,
                                title: resolvedTitle,
                                address: resolvedAddr
                            )
                        } else {
                            isFollowingMapCamera = false
                            async let snapTask = ShioriMapEngine.shared.snapLocation(
                                coord,
                                headingDegrees: nil,
                                vehicle: nav.preferences.vehicle,
                                layerLock: .automatic
                            )
                            async let geoTask = SHAppleReverseGeocoder.shared.lookupExactAddress(at: coord)
                            let (snap, geo) = await (snapTask, geoTask)
                            let fallbackCoord = String(format: "自選座標 (%.4f, %.4f)", coord.latitude, coord.longitude)
                            let resolvedTitle: String = {
                                if let r = snap?.roadName, !r.isEmpty { return r }
                                if let gRoad = geo?.roadName, !gRoad.isEmpty { return gRoad }
                                return fallbackCoord
                            }()
                            let resolvedAddr: String = {
                                let district = (snap?.adminDistrict.isEmpty == false) ? snap!.adminDistrict : (geo?.adminDistrict ?? "")
                                let doorplate = (snap?.nearbyDoorplate.isEmpty == false) ? snap!.nearbyDoorplate : (geo?.doorplate ?? "")
                                let parts = [district, doorplate].filter { !$0.isEmpty }
                                return parts.joined(separator: " ")
                            }()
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
                    }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            } else if nav.driveMode == .routePreview {
                RoutePreviewOverlayView(
                    nav: nav,
                    theme: theme,
                    onExitPreview: {
                        isEditingRouteStops = false
                        nav.exitRoutePreview()
                        isFollowingMapCamera = true
                        wakeHudControls()
                    },
                    onStartNavigation: {
                        isEditingRouteStops = false
                        isFollowingMapCamera = true
                        wakeHudControls()
                        Task { await nav.startNavigationFromPreview() }
                    },
                    onStartSimulation: {
                        isEditingRouteStops = false
                        isFollowingMapCamera = true
                        wakeHudControls()
                        Task { await nav.startSimulationFromPreview() }
                    },
                    onOpenWaypoints: {
                        openLiveRouteStopsEditor()
                    }
                )
                .transition(.opacity)
            } else {
                NavigationHUDView(
                    nav: nav,
                    theme: theme,
                    isFollowingMapCamera: $isFollowingMapCamera,
                    isNorthUpCamera: $isNorthUpCamera,
                    isHudControlsVisible: isHudControlsVisible,
                    isBottomControlsExpanded: $isBottomControlsExpanded,
                    onHudInteraction: {
                        wakeHudControls()
                    },
                    onOpenSearch: { activeGlassDrawer = .search },
                    onOpenCctvNearMe: { activeGlassDrawer = .cctvNearMe },
                    onOpenSettings: { activeGlassDrawer = .settings },
                    onLongPressSettings: {
                        if nav.isDeveloperDebugMode {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            nav.exitDeveloperDebugMode()
                            isFollowingMapCamera = true
                            showTransientToast("已退出開發者調試，回到真實定位點")
                        } else {
                            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                            nav.enterDeveloperDebugMode()
                            activeSheet = .developerDebug
                        }
                    },
                    onOpenDeveloperDebug: {
                        activeSheet = .developerDebug
                    },
                    onOpenWaypoints: {
                        openLiveRouteStopsEditor()
                    },
                    onInspectEnforcement: { item in
                        wakeHudControls()
                        presentEnforcementDetail(item)
                    },
                    onLongPressSpeedometer: {
                        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                        showWindshieldHud = true
                    },
                    onLongPressVehicle: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        activeSheet = .vehicleManager
                    },
                    onLongPressCompass: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        activeSheet = .parkedFinder
                    },
                    onLongPressRoadFooter: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        activeSheet = .emergencyCard
                    },
                    onTripleTapRoadFooter: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        activeSheet = .parkedFinder
                    }
                )
                .onAppear {
                    scheduleHudAutoHide()
                }
            }

            if let toast = transientToastMessage {
                VStack {
                    Text(toast)
                        .font(.caption.bold())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .shLiquidGlass(theme, cornerRadius: 18, prominent: true)
                        .padding(.top, 14)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Subtle non-blocking top pill when map is still mounting / extracting / not yet configured
            mapStatusFloatingPill
        }
    }

    private func wakeHudControls() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
            isHudControlsVisible = true
        }
        scheduleHudAutoHide()
    }

    private func openLiveRouteStopsEditor() {
        guard nav.destinationCoordinate != nil else { return }
        hudAutoHideTask?.cancel()
        isFollowingMapCamera = false
        isBottomControlsExpanded = false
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

    private func toggleOrWakeHudControlsFromMapTap() {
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
                    hudAutoHideTask?.cancel()
                }
            }
            return
        }
        guard theme.autoHideHudControls else { return }
        if isHudControlsVisible {
            hudAutoHideTask?.cancel()
            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                isHudControlsVisible = false
            }
        } else {
            wakeHudControls()
        }
    }

    private func scheduleHudAutoHide() {
        hudAutoHideTask?.cancel()
        guard theme.autoHideHudControls,
              activeSheet == nil,
              activeGlassDrawer == nil,
              !showWindshieldHud,
              !isEditingRouteStops,
              nav.driveMode != .routePreview else {
            return
        }
        hudAutoHideTask = Task { @MainActor in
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

    @ViewBuilder
    private var mapStatusFloatingPill: some View {
        switch mapManager.state {
        case .ready:
            EmptyView()
        case .mounting:
            VStack {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(theme.routeGlowColor)
                    Text(theme.tr("正在載入離線地圖...", "Loading offline map..."))
                        .font(.caption.bold())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .shLiquidGlass(theme, cornerRadius: 18)
                .padding(.top, 10)
                Spacer()
            }
        case .extracting(let progress, _):
            VStack {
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
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .shLiquidGlass(theme, cornerRadius: 18)
                .padding(.top, 10)
                Spacer()
            }
        case .notInstalled, .failed:
            if !dismissedMapNoticeBanner {
                VStack {
                    HStack(spacing: 10) {
                        Image(systemName: "map.fill")
                            .foregroundStyle(theme.routeGlowColor)
                        Text(theme.tr("尚未載入離線圖資", "Offline map not installed"))
                            .font(.caption.bold())
                        Button(theme.tr("前往設定", "Settings")) {
                            activeGlassDrawer = .settings
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(theme.routeGlowColor, in: Capsule())
                        .foregroundStyle(.black)

                        Button {
                            dismissedMapNoticeBanner = true
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .shLiquidGlass(theme, cornerRadius: 18)
                    .padding(.top, 10)
                    Spacer()
                }
            }
        }
    }

    /// New Req #1: Clean mainstream iOS App Welcome / Feature Introduction Screen (NO import wall!).
    private var appWelcomeIntroView: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: "#070D19"), Color(hex: "#101E34"), Color(hex: "#0B1424")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 26) {
                Spacer(minLength: 24)

                VStack(spacing: 14) {
                    Image(systemName: "location.north.circle.fill")
                        .font(.system(size: 74))
                        .foregroundStyle(theme.routeGlowColor.gradient)
                        .shadow(color: theme.routeGlowColor.opacity(0.45), radius: 18, y: 6)

                    Text(theme.tr("歡迎使用 Shiori Map", "Welcome to Shiori Map"))
                        .font(.largeTitle.bold())
                        .foregroundStyle(.white)

                    Text(theme.tr("Apple 地圖 3D 底圖 × 台灣三車種精準路權與測速守護", "Apple Maps 3D × Taiwan 3-Vehicle Routing & Speed Camera Guard"))
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(.horizontal, 28)
                }

                VStack(alignment: .leading, spacing: 18) {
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
                        title: theme.tr("Apple 擬真 3D 地圖與即時路況搜尋", "Apple 3D Maps, Live Traffic & Search"),
                        description: theme.tr("整合 Apple 地圖 3D 建築與即時路況，並只需輕量下載路網與測速資料。", "Native Apple 3D buildings, live traffic & instant place search with compact routing data.")
                    )
                    introFeatureRow(
                        icon: "sparkles",
                        tint: .purple,
                        title: theme.tr("Liquid Glass 極簡駕馭介面", "Minimalist Liquid Glass Driving UI"),
                        description: theme.tr("動態島即時指引、行車黑盒子紀錄與可自訂語音包一次到位。", "Live Activities, Trip BlackBox recorder & custom voice studio.")
                    )
                }
                .padding(20)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
                .padding(.horizontal, 22)

                Spacer()

                Button {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                        hasCompletedWelcomeIntro = true
                    }
                    nav.startBrowseLocationUpdates()
                } label: {
                    Text(theme.tr("開始使用", "Get Started"))
                        .font(.headline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.bottom, 28)
            }
        }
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
        activeSheet = .enforcementDetail(item)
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
                activeSheet = .voiceStudio
            }
            return
        }
        if ext == "vvm" {
            Task {
                await audio.voicevox.importVvmFile(from: url)
                hasCompletedWelcomeIntro = true
                activeSheet = .settings
            }
            return
        }
        if ext == "sbak" {
            Task {
                try? await backup.restoreBackupArchive(from: url)
                theme.reloadFromUserDefaults()
                audio.reloadFromUserDefaults()
                nav.reloadPreferencesFromUserDefaults()
                audio.reloadInstalledPacks()
                await recorder.refreshTrips()
                hasCompletedWelcomeIntro = true
                activeSheet = .settings
            }
            return
        }
        if let scheme = url.scheme?.lowercased(), scheme == "shiori-am" || scheme == "shiori" {
            Task {
                hasCompletedWelcomeIntro = true
                if let resolved = await GoogleMapsLinkParser.resolveSharedInput(url.absoluteString) {
                    await nav.startNavigation(to: resolved.coordinate, title: resolved.title)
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
}

private struct ClipboardDestinationBanner: View {
    let destination: SHResolvedSharedDestination
    let vehicleDisplayName: String
    let theme: ThemeManager
    let onStartNavigation: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack {
            HStack(spacing: 12) {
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
                    Text(theme.tr(
                        "依 \(vehicleDisplayName) 路權直接導航？",
                        "Navigate using \(vehicleDisplayName) routing?",
                        "\(vehicleDisplayName)ルートで今すぐ案内しますか？"
                    ))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(theme.tr("導航", "Go"), action: onStartNavigation)
                    .font(.caption.bold())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(theme.routeGlowColor, in: Capsule())
                    .foregroundStyle(.black)

                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .shLiquidGlass(theme, cornerRadius: 22, prominent: true)
            .padding(.horizontal, 16)
            .padding(.top, 56)
            Spacer()
        }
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
