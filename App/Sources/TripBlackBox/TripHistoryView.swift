import SwiftUI
import SwiftData
import CoreLocation
import ShioriMapCoreSwift
#if canImport(UIKit)
import UIKit
#endif
#if canImport(MapLibre)
import MapLibre
#endif

/// Post-drive `TripBlackBox` Battle Report UI (`DATA-02` Option B & `ARCH-02` Hardened):
/// - Uses SwiftData `@Query` (`SHTripRecordModel` + `.cascade` `cameraPasses`) with `$tripRecords.fetchError` handling!
/// - Loads 1Hz trajectory points & generates `.gpx` XML asynchronously off `@MainActor` via `.task(id: selectedTrip?.id)`!
public struct TripHistoryView: View {
    public let recorder: TripRecorder
    public let theme: ThemeManager
    public let embeddedInNavigationStack: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @Query(
        sort: [SortDescriptor(\SHTripRecordModel.startTime, order: .reverse)],
        animation: .default
    )
    private var tripRecords: [SHTripRecordModel]
    @State private var pendingDeleteRecord: SHTripRecordModel? = nil
    @State private var deleteErrorMessage: String? = nil

    public init(recorder: TripRecorder, theme: ThemeManager, embeddedInNavigationStack: Bool = false) {
        self.recorder = recorder
        self.theme = theme
        self.embeddedInNavigationStack = embeddedInNavigationStack
    }

    public var body: some View {
        if embeddedInNavigationStack {
            historyContent
        } else {
            NavigationStack {
                historyContent
            }
        }
    }

    private var historyContent: some View {
        tripList
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle(theme.tr("路線紀錄與黑盒子", "Trip History & BlackBox", "走行履歴・ブラックボックス"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embeddedInNavigationStack {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(theme.tr("關閉", "Close", "閉じる")) { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
            }
            .alert(
                theme.tr("確定要刪除此行車紀錄？", "Delete this trip record?", "この走行履歴を削除しますか？"),
                isPresented: Binding(
                    get: { pendingDeleteRecord != nil },
                    set: { if !$0 { pendingDeleteRecord = nil } }
                ),
                presenting: pendingDeleteRecord
            ) { rec in
                Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {
                    pendingDeleteRecord = nil
                }
                Button(theme.tr("刪除", "Delete", "削除"), role: .destructive) {
                    pendingDeleteRecord = nil
                    let tid = rec.tripID
                    modelContext.delete(rec)
                    do {
                        try modelContext.save()
                        Task {
                            await recorder.trackStore.deleteTrackPoints(forTrip: tid)
                        }
                    } catch {
                        modelContext.rollback()
                        deleteErrorMessage = theme.tr(
                            "刪除行程失敗：\(error.localizedDescription)",
                            "Failed to delete trip: \(error.localizedDescription)",
                            "走行履歴の削除に失敗しました：\(error.localizedDescription)"
                        )
                    }
                }
            } message: { rec in
                Text(theme.tr(
                    "刪除「\(rec.destinationTitle ?? theme.tr("自由巡航行程", "Free Cruise Trip", "フリークルーズ走行"))」將永久移除軌跡與測速紀錄。",
                    "Deleting this trip permanently removes its 1 Hz track and camera logs.",
                    "この走行の軌跡・オービス記録が完全に削除されます。"
                ))
            }
            .alert(
                theme.tr("操作失敗", "Action Failed", "操作エラー"),
                isPresented: Binding(
                    get: { deleteErrorMessage != nil },
                    set: { if !$0 { deleteErrorMessage = nil } }
                )
            ) {
                Button(theme.tr("確定", "OK", "OK"), role: .cancel) {
                    deleteErrorMessage = nil
                }
            } message: {
                Text(deleteErrorMessage ?? "")
            }
    }

    private var tripList: some View {
        List {
            if tripRecords.isEmpty {
                ContentUnavailableView(
                    theme.tr("尚無行車紀錄", "No Recorded Trips", "走行履歴はまだありません"),
                    systemImage: "car.rear.road.lane.dashed",
                    description: Text(theme.tr(
                        "啟動「正式導航」或「純巡航測速」後，系統將自動以 1Hz 記錄車速與通過每支測速桿的瞬間時速。",
                        "Active navigation and cruise drives are automatically recorded at 1 Hz along with speed camera pass speeds.",
                        "ナビまたはクルーズ走行中、1Hzで速度軌跡と各オービス通過速度を自動記録します。"
                    ))
                )
            } else {
                ForEach(tripRecords) { record in
                    let summary = record.toSummary()
                    let initialPasses = record.cameraPasses
                        .sorted { $0.timestamp < $1.timestamp }
                        .map { $0.toSnapshot() }
                    NavigationLink {
                        TripDetailReportView(
                            trip: summary,
                            initialCameraPasses: initialPasses,
                            recorder: recorder,
                            theme: theme
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Label(summary.modeLabel, systemImage: summary.vehicle.sfSymbolName)
                                    .font(.caption.bold())
                                    .foregroundStyle(theme.routeGlowColor)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Spacer(minLength: 4)
                                Text(summary.startTime, style: .date)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            Text(summary.destinationTitle ?? theme.tr("自由巡航行程", "Free Cruise Trip", "フリークルーズ走行"))
                                .font(.headline)
                                .lineLimit(2)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 10) {
                                    Text(String(format: "%.1f km", summary.totalDistanceMeters / 1000.0))
                                        .lineLimit(1).fixedSize()
                                    Text(String(format: theme.tr("極速 %.0f km/h", "Max %.0f km/h", "最高 %.0f km/h"), summary.maxSpeedKmh))
                                        .lineLimit(1).fixedSize()
                                    Text(theme.tr("經過測速 \(summary.cameraPassCount) 支", "\(summary.cameraPassCount) cams", "オービス \(summary.cameraPassCount)件"))
                                        .lineLimit(1).fixedSize()
                                    if summary.overspeedCount > 0 {
                                        Text(theme.tr("超速 \(summary.overspeedCount) 次", "\(summary.overspeedCount) over", "超過 \(summary.overspeedCount)回"))
                                            .foregroundStyle(.red)
                                            .bold()
                                            .lineLimit(1).fixedSize()
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 10) {
                                        Text(String(format: "%.1f km", summary.totalDistanceMeters / 1000.0))
                                            .lineLimit(1)
                                        Text(String(format: theme.tr("極速 %.0f km/h", "Max %.0f km/h", "最高 %.0f km/h"), summary.maxSpeedKmh))
                                            .lineLimit(1)
                                    }
                                    HStack(spacing: 10) {
                                        Text(theme.tr("經過測速 \(summary.cameraPassCount) 支", "\(summary.cameraPassCount) cams", "オービス \(summary.cameraPassCount)件"))
                                            .lineLimit(1)
                                        if summary.overspeedCount > 0 {
                                            Text(theme.tr("超速 \(summary.overspeedCount) 次", "\(summary.overspeedCount) over", "超過 \(summary.overspeedCount)回"))
                                                .foregroundStyle(.red)
                                                .bold()
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDeleteRecord = record
                        } label: {
                            Label(theme.tr("刪除", "Delete", "削除"), systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}

private struct TripDetailReportView: View {
    let trip: SHTripSummary
    let initialCameraPasses: [SHRecordedCameraPass]
    let recorder: TripRecorder
    let theme: ThemeManager

    @State private var selectedPoints: [SHTripTrackPoint] = []
    @State private var selectedCameraPasses: [SHRecordedCameraPass] = []
    @State private var exportedGpxURL: URL?
    @State private var isLoadingTripDetails: Bool = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if isLoadingTripDetails {
                    ProgressView(theme.tr("正在載入 1Hz 軌跡與組裝 GPX 檔案...", "Loading 1 Hz track & building GPX...", "1Hz軌跡を読み込み・GPX生成中..."))
                        .frame(maxWidth: .infinity)
                        .frame(height: 270)
                } else {
                    SHTripTrajectoryMapView(
                        points: selectedPoints,
                        cameraPasses: selectedCameraPasses,
                        theme: theme
                    )
                    .frame(height: 270)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                }

                let distTile = StatTile(title: theme.tr("總里程", "Distance", "総距離"), value: String(format: "%.2f km", trip.totalDistanceMeters / 1000.0))
                let maxTile = StatTile(title: theme.tr("最高時速", "Max Speed", "最高速度"), value: String(format: "%.1f km/h", trip.maxSpeedKmh))
                let camTile = StatTile(title: theme.tr("測速通過", "Cameras", "取締通過"), value: theme.tr("\(selectedCameraPasses.count) 處", "\(selectedCameraPasses.count)", "\(selectedCameraPasses.count)件"))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        distTile
                        maxTile
                        camTile
                    }
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            distTile
                            maxTile
                        }
                        camTile
                    }
                }

                if let gpxURL = exportedGpxURL {
                    ShareLink(item: gpxURL) {
                        Label(theme.tr("匯出標準 .gpx 軌跡與測速點檔", "Export .gpx Track & Cameras", ".gpx 軌跡・オービス記録を書き出し"), systemImage: "square.and.arrow.up")
                            .font(.subheadline.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                            .background(theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(theme.routeGlowForegroundColor)
                    }
                } else if !isLoadingTripDetails && !selectedPoints.isEmpty {
                    Label(
                        theme.tr("暫時無法產生 .gpx 檔案", "GPX export unavailable for this trip", "GPXファイルを生成できませんでした"),
                        systemImage: "exclamationmark.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Text(theme.tr("經過測速桿瞬間時速明細（Virtual Gate 線性內插）", "Speed Camera Pass Log (Virtual Gate)", "オービス通過時の瞬間速度ログ（Virtual Gate）"))
                    .font(.headline)

                if selectedCameraPasses.isEmpty {
                    Text(theme.tr("本趟行程未經過固定測速或區間測速門檻。", "No speed cameras or average-speed zones passed on this trip.", "この走行では固定・区間オービスを通過しませんでした。"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(selectedCameraPasses) { pass in
                            let isOver = pass.speedDeltaKmh > 0
                            let leftInfo = VStack(alignment: .leading, spacing: 3) {
                                Text(pass.isSectionAverage
                                    ? theme.tr("區間測速終點 #\(pass.cameraID)", "Avg Speed End #\(pass.cameraID)", "区間取締り終点 #\(pass.cameraID)")
                                    : theme.tr("測速桿 #\(pass.cameraID)", "Camera #\(pass.cameraID)", "オービス #\(pass.cameraID)"))
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Text(pass.timestamp, style: .time)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            let rightSpeed = VStack(alignment: .trailing, spacing: 2) {
                                Text(String(format: theme.tr("通過 %.1f km/h", "%.1f km/h", "通過 %.1f km/h"), pass.passSpeedKmh))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(isOver ? .red : .green)
                                    .lineLimit(1)
                                    .fixedSize()
                                Text(
                                    isOver
                                    ? String(
                                        format: theme.tr("限速 %d (超速 +%.1f)", "Limit %d (Over +%.1f)", "制限 %d (超過 +%.1f)"),
                                        pass.speedLimitKmh,
                                        pass.speedDeltaKmh
                                    )
                                    : theme.tr("限速 \(pass.speedLimitKmh) km/h (安全)", "Limit \(pass.speedLimitKmh) km/h (OK)", "制限 \(pass.speedLimitKmh) km/h (安全)")
                                )
                                .font(.caption2.bold())
                                .foregroundStyle(isOver ? .red : .secondary)
                                .lineLimit(1)
                                .fixedSize()
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    leftInfo
                                    Spacer(minLength: 4)
                                    rightSpeed
                                }
                                VStack(alignment: .leading, spacing: 6) {
                                    leftInfo
                                    rightSpeed
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(
                                (isOver ? Color.red : Color.green).opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                        }
                    }
                }
            }
            .padding()
        }
        .contentMargins(.bottom, 24, for: .scrollContent)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("行程測速戰報", "Trip Speed Report", "走行・オービスレポート"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: trip.id) {
            await loadTripDetailsOffMain()
        }
    }

    private func loadTripDetailsOffMain() async {
        isLoadingTripDetails = true
        let pts = await recorder.trackStore.fetchTrackPoints(forTrip: trip.id)
        let passes: [SHRecordedCameraPass]
        if initialCameraPasses.isEmpty {
            passes = await recorder.persistenceActor.fetchCameraPasses(forTrip: trip.id)
        } else {
            passes = initialCameraPasses
        }
        let gpxURL = try? await recorder.trackStore.exportTripToGPX(trip: trip, cameraPasses: passes)
        guard !Task.isCancelled else { return }

        selectedPoints = pts
        selectedCameraPasses = passes
        exportedGpxURL = gpxURL
        isLoadingTripDetails = false
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Offline MapLibre trajectory view for `TripDetailReportView` (with `#else` fallback to `SpeedGradientTrajectoryCanvas`).
/// Renders real offline PMTiles basemap via `ShioriTileURLProtocol` + `MapStyleGenerator` using a dedicated temporary style file
/// (`shiori_trip_detail_style.json`) so it never touches the main navigation map's `shiori_active_style.json`.
private struct SHTripTrajectoryMapView: View {
    let points: [SHTripTrackPoint]
    let cameraPasses: [SHRecordedCameraPass]
    let theme: ThemeManager

    @State private var fitBoundsTrigger: Int = 0

    var body: some View {
        #if canImport(MapLibre) && canImport(UIKit)
        ZStack {
            SHTripTrajectoryMapRepresentable(
                points: points,
                cameraPasses: cameraPasses,
                isDarkMap: theme.effectiveDarkMapMode,
                routeGlowHex: theme.effectiveRouteHex,
                highContrast: theme.isSunlightHighContrast,
                fitBoundsTrigger: fitBoundsTrigger
            )

            if points.count < 2 {
                VStack(spacing: 8) {
                    Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                        .font(.title2)
                        .foregroundStyle(Color.white.opacity(0.92))
                    Text(theme.tr(
                        "本次行程無足夠 GPS 軌跡點",
                        "Not enough GPS track points to plot",
                        "軌跡を描画するためのGPS地点が不足しています"
                    ))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 20)
                .allowsHitTesting(false)
            }

            VStack {
                HStack {
                    Spacer()
                    if points.count >= 2 || !cameraPasses.isEmpty {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            fitBoundsTrigger &+= 1
                        } label: {
                            Image(systemName: "viewfinder")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.black.opacity(0.56), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("置中檢視完整軌跡", "Center Full Trajectory", "軌跡全体を表示"))
                    }
                }
                .padding(.top, 6)
                .padding(.trailing, 6)

                Spacer(minLength: 0)

                HStack(spacing: 10) {
                    legendDot(color: .green, label: "<40")
                    legendDot(color: .cyan, label: "40–70")
                    legendDot(color: .orange, label: "70–95")
                    legendDot(color: .red, label: "95+ km/h")
                }
                .font(.caption2.monospacedDigit().weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .foregroundStyle(Color.white.opacity(0.92))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.56), in: Capsule())
                .padding(.bottom, 8)
                .allowsHitTesting(false)
            }
        }
        #else
        SpeedGradientTrajectoryCanvas(
            points: points,
            cameraPasses: cameraPasses,
            theme: theme
        )
        #endif
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }
}

#if canImport(MapLibre) && canImport(UIKit)
private struct SHTripTrajectoryMapRepresentable: UIViewRepresentable {
    let points: [SHTripTrackPoint]
    let cameraPasses: [SHRecordedCameraPass]
    let isDarkMap: Bool
    let routeGlowHex: String
    let highContrast: Bool
    let fitBoundsTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> MLNMapView {
        ShioriTileURLProtocol.registerProtocol()
        let styleURL = context.coordinator.writeTripStyleFile(
            isDark: isDarkMap,
            accentHex: routeGlowHex,
            highContrast: highContrast
        )
        let mapView = MLNMapView(frame: CGRect(x: 0, y: 0, width: 360, height: 270), styleURL: styleURL)
        mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mapView.delegate = context.coordinator
        mapView.minimumZoomLevel = 5.5
        mapView.maximumZoomLevel = 18.2
        mapView.preferredFramesPerSecond = .default
        mapView.allowsScrolling = true
        mapView.allowsZooming = true
        mapView.allowsRotating = false
        mapView.allowsTilting = false
        mapView.automaticallyAdjustsContentInset = false
        mapView.compassView.isHidden = true
        mapView.logoView.isHidden = true
        mapView.attributionButton.isHidden = true
        mapView.showsUserLocation = false
        mapView.showsUserHeadingIndicator = false
        context.coordinator.applyInitialCenter(on: mapView)
        return mapView
    }

    func updateUIView(_ mapView: MLNMapView, context: Context) {
        context.coordinator.parent = self

        let styleChanged = context.coordinator.lastDark != isDarkMap
            || context.coordinator.lastAccentHex != routeGlowHex
            || context.coordinator.lastHighContrast != highContrast
        if styleChanged {
            let url = context.coordinator.writeTripStyleFile(
                isDark: isDarkMap,
                accentHex: routeGlowHex,
                highContrast: highContrast
            )
            context.coordinator.invalidateOverlayState()
            mapView.styleURL = url
        } else {
            context.coordinator.syncTrajectoryLayersIfNeeded(on: mapView, force: false)
        }

        if context.coordinator.lastHandledFitTrigger != fitBoundsTrigger {
            context.coordinator.lastHandledFitTrigger = fitBoundsTrigger
            context.coordinator.fitTrajectoryBounds(on: mapView, animated: true)
        } else if !context.coordinator.hasPerformedInitialFit,
                  mapView.bounds.width > 40,
                  mapView.bounds.height > 40 {
            context.coordinator.fitTrajectoryBounds(on: mapView, animated: false)
        }
    }

    static func dismantleUIView(_ uiView: MLNMapView, coordinator: Coordinator) {
        uiView.delegate = nil
        uiView.preferredFramesPerSecond = .default
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, MLNMapViewDelegate {
        var parent: SHTripTrajectoryMapRepresentable
        var lastDark: Bool?
        var lastAccentHex: String?
        var lastHighContrast: Bool?
        var lastHandledFitTrigger: Int = 0
        var hasPerformedInitialFit: Bool = false

        private var lastRenderedSignature: Int?

        init(parent: SHTripTrajectoryMapRepresentable) {
            self.parent = parent
            self.lastHandledFitTrigger = parent.fitBoundsTrigger
        }

        func teardown() {
            lastRenderedSignature = nil
        }

        func invalidateOverlayState() {
            lastRenderedSignature = nil
        }

        func writeTripStyleFile(isDark: Bool, accentHex: String, highContrast: Bool) -> URL {
            lastDark = isDark
            lastAccentHex = accentHex
            lastHighContrast = highContrast
            let data = MapStyleGenerator.makeStyleJSONData(
                isDark: isDark,
                accentHex: accentHex,
                highContrast: highContrast,
                showTrafficOverlay: false,
                mapVersionTag: "trip_history"
            )
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("shiori_trip_detail_style.json")
            try? data.write(to: url, options: .atomic)
            return url
        }

        nonisolated func mapView(_ mapView: MLNMapView, didFinishLoading _: MLNStyle) {
            MainActor.assumeIsolated {
                self.syncTrajectoryLayersIfNeeded(on: mapView, force: true)
                if !self.hasPerformedInitialFit {
                    self.fitTrajectoryBounds(on: mapView, animated: false)
                }
            }
        }

        private static func speedBucket(for speedKmh: Double) -> Int {
            if speedKmh < 40.0 { return 0 }
            if speedKmh < 70.0 { return 1 }
            if speedKmh < 95.0 { return 2 }
            return 3
        }

        private static func bucketColor(for bucket: Int) -> UIColor {
            switch bucket {
            case 0: return UIColor(red: 0.133, green: 0.773, blue: 0.369, alpha: 1.0) // emerald <40
            case 1: return UIColor(red: 0.024, green: 0.714, blue: 0.831, alpha: 1.0) // cyan 40..<70
            case 2: return UIColor(red: 0.976, green: 0.451, blue: 0.086, alpha: 1.0) // orange 70..<95
            default: return UIColor(red: 0.937, green: 0.267, blue: 0.267, alpha: 1.0) // crimson >=95
            }
        }

        private func validTrackPoints() -> [SHTripTrackPoint] {
            parent.points.filter {
                CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude))
            }
        }

        private func validCameraPasses() -> [SHRecordedCameraPass] {
            parent.cameraPasses.filter {
                CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude))
            }
        }

        private func computeDataSignature() -> Int {
            var hasher = Hasher()
            hasher.combine(parent.points.count)
            hasher.combine(parent.points.first?.timestamp ?? 0)
            hasher.combine(parent.points.last?.timestamp ?? 0)
            hasher.combine(parent.cameraPasses.count)
            hasher.combine(parent.cameraPasses.first?.id ?? "")
            hasher.combine(parent.cameraPasses.last?.id ?? "")
            hasher.combine(parent.isDarkMap)
            return hasher.finalize()
        }

        func applyInitialCenter(on mapView: MLNMapView) {
            let coords = collectAllValidCoordinates()
            if let first = coords.first {
                let avgLat = coords.reduce(0.0) { $0 + $1.latitude } / Double(coords.count)
                let avgLon = coords.reduce(0.0) { $0 + $1.longitude } / Double(coords.count)
                let center = CLLocationCoordinate2D(latitude: avgLat, longitude: avgLon)
                mapView.setCenter(CLLocationCoordinate2DIsValid(center) ? center : first, zoomLevel: 13.0, direction: 0, animated: false)
            } else {
                mapView.setCenter(CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468), zoomLevel: 12.0, direction: 0, animated: false)
            }
        }

        private func collectAllValidCoordinates() -> [CLLocationCoordinate2D] {
            var coords: [CLLocationCoordinate2D] = []
            coords.reserveCapacity(parent.points.count + parent.cameraPasses.count)
            for p in parent.points {
                let c = CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude)
                if CLLocationCoordinate2DIsValid(c) {
                    coords.append(c)
                }
            }
            for cam in parent.cameraPasses {
                let c = CLLocationCoordinate2D(latitude: cam.latitude, longitude: cam.longitude)
                if CLLocationCoordinate2DIsValid(c) {
                    coords.append(c)
                }
            }
            return coords
        }

        func fitTrajectoryBounds(on mapView: MLNMapView, animated: Bool) {
            guard mapView.bounds.width > 40, mapView.bounds.height > 40 else { return }
            let coords = collectAllValidCoordinates()
            guard !coords.isEmpty else {
                hasPerformedInitialFit = true
                return
            }

            var minLat = Double.greatestFiniteMagnitude
            var maxLat = -Double.greatestFiniteMagnitude
            var minLon = Double.greatestFiniteMagnitude
            var maxLon = -Double.greatestFiniteMagnitude
            for c in coords {
                minLat = min(minLat, c.latitude)
                maxLat = max(maxLat, c.latitude)
                minLon = min(minLon, c.longitude)
                maxLon = max(maxLon, c.longitude)
            }
            guard minLat <= maxLat, minLon <= maxLon else { return }

            hasPerformedInitialFit = true
            let latSpan = maxLat - minLat
            let lonSpan = maxLon - minLon
            if latSpan < 0.0004 && lonSpan < 0.0004 {
                let center = CLLocationCoordinate2D(
                    latitude: (minLat + maxLat) * 0.5,
                    longitude: (minLon + maxLon) * 0.5
                )
                mapView.setCenter(center, zoomLevel: 15.5, direction: 0, animated: animated)
            } else {
                let bounds = MLNCoordinateBounds(
                    sw: CLLocationCoordinate2D(latitude: minLat, longitude: minLon),
                    ne: CLLocationCoordinate2D(latitude: maxLat, longitude: maxLon)
                )
                let insets = UIEdgeInsets(top: 26, left: 26, bottom: 44, right: 26)
                mapView.setVisibleCoordinateBounds(bounds, edgePadding: insets, animated: animated, completionHandler: nil)
            }
        }

        func syncTrajectoryLayersIfNeeded(on mapView: MLNMapView, force: Bool) {
            guard let style = mapView.style else { return }
            let signature = computeDataSignature()
            guard force || lastRenderedSignature != signature else { return }
            lastRenderedSignature = signature

            let validPts = validTrackPoints()
            let validCams = validCameraPasses()

            // 1. Base contrast casing polyline covering the full trajectory
            var fullCoords = validPts.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            let casingShape: MLNShape
            if fullCoords.count >= 2 {
                casingShape = MLNPolylineFeature(coordinates: &fullCoords, count: UInt(fullCoords.count))
            } else {
                casingShape = MLNShapeCollectionFeature(shapes: [])
            }
            upsertLineLayer(
                in: style,
                sourceID: "shiori-trip-casing-src",
                layerID: "shiori-trip-casing-layer",
                shape: casingShape,
                color: parent.isDarkMap
                    ? UIColor(red: 0.035, green: 0.059, blue: 0.102, alpha: 0.85)
                    : UIColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 0.62),
                width: 8.5
            )

            // 2. Merge consecutive same-speed-bucket segments into 4 clean polyline layers
            var bucketRuns: [[[CLLocationCoordinate2D]]] = [[], [], [], []]
            if validPts.count >= 2 {
                var currentBucket = Self.speedBucket(for: validPts[0].speedKmh)
                var currentRun: [CLLocationCoordinate2D] = [
                    CLLocationCoordinate2D(latitude: validPts[0].latitude, longitude: validPts[0].longitude),
                    CLLocationCoordinate2D(latitude: validPts[1].latitude, longitude: validPts[1].longitude)
                ]
                for i in 1..<(validPts.count - 1) {
                    let b = Self.speedBucket(for: validPts[i].speedKmh)
                    let nextCoord = CLLocationCoordinate2D(latitude: validPts[i + 1].latitude, longitude: validPts[i + 1].longitude)
                    if b == currentBucket {
                        currentRun.append(nextCoord)
                    } else {
                        bucketRuns[currentBucket].append(currentRun)
                        let pivotCoord = CLLocationCoordinate2D(latitude: validPts[i].latitude, longitude: validPts[i].longitude)
                        currentBucket = b
                        currentRun = [pivotCoord, nextCoord]
                    }
                }
                bucketRuns[currentBucket].append(currentRun)
            }

            for bucket in 0..<4 {
                let features: [MLNPolylineFeature] = bucketRuns[bucket].compactMap { run in
                    guard run.count >= 2 else { return nil }
                    var coords = run
                    return MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
                }
                let collection = MLNShapeCollectionFeature(shapes: features)
                upsertLineLayer(
                    in: style,
                    sourceID: "shiori-trip-speed-\(bucket)-src",
                    layerID: "shiori-trip-speed-\(bucket)-layer",
                    shape: collection,
                    color: Self.bucketColor(for: bucket),
                    width: 5.0
                )
            }

            // 3. Start (blue) & End (red) endpoint markers with crisp white stroke
            let startShapes: [MLNPointFeature] = validPts.first.map { p in
                let f = MLNPointFeature()
                f.coordinate = CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude)
                return [f]
            } ?? []
            upsertCircleLayer(
                in: style,
                sourceID: "shiori-trip-start-src",
                layerID: "shiori-trip-start-layer",
                shapes: startShapes,
                radius: 6.5,
                fillColor: UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1.0),
                strokeColor: UIColor.white,
                strokeWidth: 2.5
            )

            let endShapes: [MLNPointFeature] = (validPts.count >= 2 ? validPts.last : nil).map { p in
                let f = MLNPointFeature()
                f.coordinate = CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude)
                return [f]
            } ?? []
            upsertCircleLayer(
                in: style,
                sourceID: "shiori-trip-end-src",
                layerID: "shiori-trip-end-layer",
                shapes: endShapes,
                radius: 6.5,
                fillColor: UIColor(red: 0.937, green: 0.267, blue: 0.267, alpha: 1.0),
                strokeColor: UIColor.white,
                strokeWidth: 2.5
            )

            // 4. Passed speed camera markers (safe yellow underneath overspeed red)
            let safeCamShapes: [MLNPointFeature] = validCams.filter { $0.speedDeltaKmh <= 0 }.map { cam in
                let f = MLNPointFeature()
                f.coordinate = CLLocationCoordinate2D(latitude: cam.latitude, longitude: cam.longitude)
                return f
            }
            upsertCircleLayer(
                in: style,
                sourceID: "shiori-trip-cam-safe-src",
                layerID: "shiori-trip-cam-safe-layer",
                shapes: safeCamShapes,
                radius: 6.0,
                fillColor: UIColor(red: 0.980, green: 0.800, blue: 0.082, alpha: 1.0),
                strokeColor: UIColor.white,
                strokeWidth: 2.0
            )

            let overCamShapes: [MLNPointFeature] = validCams.filter { $0.speedDeltaKmh > 0 }.map { cam in
                let f = MLNPointFeature()
                f.coordinate = CLLocationCoordinate2D(latitude: cam.latitude, longitude: cam.longitude)
                return f
            }
            upsertCircleLayer(
                in: style,
                sourceID: "shiori-trip-cam-over-src",
                layerID: "shiori-trip-cam-over-layer",
                shapes: overCamShapes,
                radius: 6.5,
                fillColor: UIColor(red: 0.937, green: 0.267, blue: 0.267, alpha: 1.0),
                strokeColor: UIColor.white,
                strokeWidth: 2.2
            )
        }

        private func upsertLineLayer(
            in style: MLNStyle,
            sourceID: String,
            layerID: String,
            shape: MLNShape,
            color: UIColor,
            width: Double
        ) {
            if let existingSrc = style.source(withIdentifier: sourceID) as? MLNShapeSource {
                existingSrc.shape = shape
                if let existingLayer = style.layer(withIdentifier: layerID) as? MLNLineStyleLayer {
                    existingLayer.lineColor = NSExpression(forConstantValue: color)
                    existingLayer.lineWidth = NSExpression(forConstantValue: NSNumber(value: width))
                }
            } else {
                let src = MLNShapeSource(identifier: sourceID, shape: shape, options: nil)
                style.addSource(src)
                let layer = MLNLineStyleLayer(identifier: layerID, source: src)
                layer.lineColor = NSExpression(forConstantValue: color)
                layer.lineWidth = NSExpression(forConstantValue: NSNumber(value: width))
                layer.lineCap = NSExpression(forConstantValue: "round")
                layer.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(layer)
            }
        }

        private func upsertCircleLayer(
            in style: MLNStyle,
            sourceID: String,
            layerID: String,
            shapes: [MLNPointFeature],
            radius: Double,
            fillColor: UIColor,
            strokeColor: UIColor,
            strokeWidth: Double
        ) {
            let collection = MLNShapeCollectionFeature(shapes: shapes)
            if let existingSrc = style.source(withIdentifier: sourceID) as? MLNShapeSource {
                existingSrc.shape = collection
            } else {
                let src = MLNShapeSource(identifier: sourceID, shape: collection, options: nil)
                style.addSource(src)
                let layer = MLNCircleStyleLayer(identifier: layerID, source: src)
                layer.circleRadius = NSExpression(forConstantValue: NSNumber(value: radius))
                layer.circleColor = NSExpression(forConstantValue: fillColor)
                layer.circleStrokeColor = NSExpression(forConstantValue: strokeColor)
                layer.circleStrokeWidth = NSExpression(forConstantValue: NSNumber(value: strokeWidth))
                layer.circlePitchAlignment = NSExpression(forConstantValue: "map")
                style.addLayer(layer)
            }
        }
    }
}
#endif

/// Fallback trajectory canvas used when `MapLibre` is unavailable (e.g. non-iOS SwiftUI previews / tests).
/// Renders the recorded trajectory colored by instantaneous speed (`<40` emerald -> `40..70` cyan -> `70..95` amber -> `>=95` crimson).
private struct SpeedGradientTrajectoryCanvas: View {
    let points: [SHTripTrackPoint]
    let cameraPasses: [SHRecordedCameraPass]
    let theme: ThemeManager

    var body: some View {
        ZStack(alignment: .bottom) {
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: "#0B111E")))
                guard points.count >= 2 else { return }

                let lats = points.map(\.latitude)
                let lons = points.map(\.longitude)
                let minLat = lats.min()!, maxLat = lats.max()!
                let minLon = lons.min()!, maxLon = lons.max()!
                let spanLat = max(maxLat - minLat, 0.001)
                let spanLon = max(maxLon - minLon, 0.001)
                let padTop: CGFloat = 22
                let padBottom: CGFloat = 34
                let padX: CGFloat = 22
                let drawH = max(20, size.height - padTop - padBottom)
                let drawW = max(20, size.width - padX * 2)

                func project(_ lat: Double, _ lon: Double) -> CGPoint {
                    let x = padX + CGFloat((lon - minLon) / spanLon) * drawW
                    let y = (size.height - padBottom) - CGFloat((lat - minLat) / spanLat) * drawH
                    return CGPoint(x: x, y: y)
                }

                for i in 0..<(points.count - 1) {
                    var seg = Path()
                    seg.move(to: project(points[i].latitude, points[i].longitude))
                    seg.addLine(to: project(points[i + 1].latitude, points[i + 1].longitude))
                    let spd = points[i].speedKmh
                    let col: Color = spd < 40 ? .green : (spd < 70 ? .cyan : (spd < 95 ? .orange : .red))
                    ctx.stroke(seg, with: .color(col), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                }

                for cam in cameraPasses {
                    let pt = project(cam.latitude, cam.longitude)
                    let rect = CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12)
                    ctx.fill(Path(ellipseIn: rect), with: .color(cam.speedDeltaKmh > 0 ? .red : .yellow))
                }
            }

            if points.count < 2 {
                VStack(spacing: 8) {
                    Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                        .font(.title2)
                        .foregroundStyle(Color.white.opacity(0.65))
                    Text(theme.tr(
                        "本次行程無足夠 GPS 軌跡點",
                        "Not enough GPS track points to plot",
                        "軌跡を描画するためのGPS地点が不足しています"
                    ))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack(spacing: 10) {
                legendDot(color: .green, label: "<40")
                legendDot(color: .cyan, label: "40–70")
                legendDot(color: .orange, label: "70–95")
                legendDot(color: .red, label: "95+ km/h")
            }
            .font(.caption2.monospacedDigit().weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.78)
            .foregroundStyle(Color.white.opacity(0.85))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.48), in: Capsule())
            .padding(.bottom, 8)
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }
}

#Preview("TripBlackBox SwiftData Battle Report") {
    let deps = SHAppDependencies(inMemoryPreview: true)
    TripHistoryView(recorder: deps.tripRecorder, theme: deps.themeManager)
        .modelContainer(deps.modelContainer)
}
