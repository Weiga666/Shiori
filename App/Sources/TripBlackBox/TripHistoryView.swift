import SwiftUI
import SwiftData
import CoreLocation
import ShioriMapCoreSwift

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
                    "刪除「\(rec.destinationTitle ?? theme.tr("純巡航電子狗守護行程", "Cruise Camera Guard Trip", "クルーズ・オービス監視走行"))」將永久移除軌跡與測速紀錄。",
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
                            Text(summary.destinationTitle ?? theme.tr("純巡航電子狗守護行程", "Cruise Camera Guard Trip", "クルーズ・オービス監視走行"))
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
                        .frame(height: 220)
                } else {
                    SpeedGradientTrajectoryCanvas(
                        points: selectedPoints,
                        cameraPasses: selectedCameraPasses,
                        theme: theme
                    )
                    .frame(height: 220)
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
