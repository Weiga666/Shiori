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

    @State private var selectedTrip: SHTripSummary?
    @State private var selectedPoints: [SHTripTrackPoint] = []
    @State private var selectedCameraPasses: [SHRecordedCameraPass] = []
    @State private var exportedGpxURL: URL?
    @State private var isLoadingTripDetails: Bool = false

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
        Group {
            if let trip = selectedTrip {
                tripDetailReport(trip)
            } else {
                tripList
            }
        }
        .navigationTitle(selectedTrip == nil
            ? theme.tr("路線紀錄與黑盒子", "Trip History & BlackBox")
            : theme.tr("行程測速戰報", "Trip Speed Report"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if selectedTrip != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(theme.tr("返回列表", "Back")) {
                        selectedTrip = nil
                        selectedPoints = []
                        selectedCameraPasses = []
                        exportedGpxURL = nil
                    }
                }
            } else if !embeddedInNavigationStack {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("關閉", "Close")) { dismiss() }
                }
            }
        }
        .task(id: selectedTrip?.id) {
            guard let trip = selectedTrip else { return }
            await loadTripDetailsOffMain(trip: trip)
        }
    }

    private var tripList: some View {
        List {
            if tripRecords.isEmpty {
                ContentUnavailableView(
                    theme.tr("尚無行車紀錄", "No Recorded Trips"),
                    systemImage: "car.rear.road.lane.dashed",
                    description: Text(theme.tr(
                        "啟動「正式導航」或「純巡航測速」後，系統將自動以 1Hz 記錄車速與通過每支測速桿的瞬間時速。",
                        "Active navigation and cruise drives are automatically recorded at 1 Hz along with speed camera pass speeds."
                    ))
                )
            } else {
                ForEach(tripRecords) { record in
                    let summary = record.toSummary()
                    Button {
                        selectedCameraPasses = record.cameraPasses
                            .sorted { $0.timestamp < $1.timestamp }
                            .map { $0.toSnapshot() }
                        selectedTrip = summary
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(summary.modeLabel, systemImage: summary.vehicle.sfSymbolName)
                                    .font(.caption.bold())
                                    .foregroundStyle(theme.routeGlowColor)
                                Spacer()
                                Text(summary.startTime, style: .date)
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(summary.destinationTitle ?? theme.tr("純巡航電子狗守護行程", "Cruise Camera Guard Trip"))
                                .font(.headline)
                            HStack(spacing: 14) {
                                Text(String(format: "%.1f km", summary.totalDistanceMeters / 1000.0))
                                Text(String(format: theme.tr("極速 %.0f km/h", "Max %.0f km/h", "最高 %.0f km/h"), summary.maxSpeedKmh))
                                Text(theme.tr("經過測速 \(summary.cameraPassCount) 支", "\(summary.cameraPassCount) cams", "オービス \(summary.cameraPassCount)件"))
                                if summary.overspeedCount > 0 {
                                    Text(theme.tr("超速 \(summary.overspeedCount) 次", "\(summary.overspeedCount) over", "超過 \(summary.overspeedCount)回"))
                                        .foregroundStyle(.red)
                                        .bold()
                                }
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .onDelete { offsets in
                    for idx in offsets {
                        let rec = tripRecords[idx]
                        let tid = rec.tripID
                        modelContext.delete(rec)
                        Task {
                            await recorder.trackStore.deleteTrackPoints(forTrip: tid)
                        }
                    }
                    try? modelContext.save()
                }
            }
        }
    }

    private func loadTripDetailsOffMain(trip: SHTripSummary) async {
        isLoadingTripDetails = true
        let pts = await recorder.trackStore.fetchTrackPoints(forTrip: trip.id)
        let passes: [SHRecordedCameraPass]
        if selectedCameraPasses.isEmpty {
            passes = await recorder.persistenceActor.fetchCameraPasses(forTrip: trip.id)
        } else {
            passes = selectedCameraPasses
        }
        let gpxURL = try? await recorder.trackStore.exportTripToGPX(trip: trip, cameraPasses: passes)
        guard !Task.isCancelled else { return }

        selectedPoints = pts
        selectedCameraPasses = passes
        exportedGpxURL = gpxURL
        isLoadingTripDetails = false
    }

    private func tripDetailReport(_ trip: SHTripSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if isLoadingTripDetails {
                    ProgressView(theme.tr("正在載入 1Hz 軌跡與組裝 GPX 檔案...", "Loading 1 Hz track & building GPX..."))
                        .frame(maxWidth: .infinity)
                        .frame(height: 220)
                } else {
                    SpeedGradientTrajectoryCanvas(points: selectedPoints, cameraPasses: selectedCameraPasses)
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                }

                HStack {
                    StatTile(title: theme.tr("總里程", "Distance"), value: String(format: "%.2f km", trip.totalDistanceMeters / 1000.0))
                    StatTile(title: theme.tr("最高時速", "Max Speed"), value: String(format: "%.1f km/h", trip.maxSpeedKmh))
                    StatTile(title: theme.tr("測速通過", "Cameras"), value: theme.tr("\(selectedCameraPasses.count) 處", "\(selectedCameraPasses.count)", "\(selectedCameraPasses.count)件"))
                }

                if let gpxURL = exportedGpxURL {
                    ShareLink(item: gpxURL) {
                        Label(theme.tr("匯出標準 .gpx 軌跡與測速點檔", "Export .gpx Track & Cameras"), systemImage: "square.and.arrow.up")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 14))
                            .foregroundStyle(.black)
                    }
                }

                Text(theme.tr("經過測速桿瞬間時速明細（Virtual Gate 線性內插）", "Speed Camera Pass Log (Virtual Gate)"))
                    .font(.headline)

                if selectedCameraPasses.isEmpty {
                    Text(theme.tr("本趟行程未經過固定測速或區間測速門檻。", "No speed cameras or average-speed zones passed on this trip."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(selectedCameraPasses) { pass in
                        let isOver = pass.speedDeltaKmh > 0
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pass.isSectionAverage
                                    ? theme.tr("區間測速終點 #\(pass.cameraID)", "Avg Speed End #\(pass.cameraID)", "区間取締り終点 #\(pass.cameraID)")
                                    : theme.tr("測速桿 #\(pass.cameraID)", "Camera #\(pass.cameraID)", "オービス #\(pass.cameraID)"))
                                    .font(.subheadline.bold())
                                Text(pass.timestamp, style: .time)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(String(format: theme.tr("通過 %.1f km/h", "%.1f km/h", "通過 %.1f km/h"), pass.passSpeedKmh))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(isOver ? .red : .green)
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
                            }
                        }
                        .padding(12)
                        .background(
                            (isOver ? Color.red : Color.green).opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 14)
                        )
                    }
                }
            }
            .padding()
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    var body: some View {
        VStack(spacing: 4) {
            Text(value).font(.headline.monospacedDigit())
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Renders the recorded trajectory colored by instantaneous speed (`<40` emerald -> `40..70` cyan -> `70..95` amber -> `>=95` crimson).
private struct SpeedGradientTrajectoryCanvas: View {
    let points: [SHTripTrackPoint]
    let cameraPasses: [SHRecordedCameraPass]

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: "#0B111E")))
            guard points.count >= 2 else { return }

            let lats = points.map(\.latitude)
            let lons = points.map(\.longitude)
            let minLat = lats.min()!, maxLat = lats.max()!
            let minLon = lons.min()!, maxLon = lons.max()!
            let spanLat = max(maxLat - minLat, 0.001)
            let spanLon = max(maxLon - minLon, 0.001)
            let pad: CGFloat = 22

            func project(_ lat: Double, _ lon: Double) -> CGPoint {
                let x = pad + CGFloat((lon - minLon) / spanLon) * (size.width - pad * 2)
                let y = size.height - pad - CGFloat((lat - minLat) / spanLat) * (size.height - pad * 2)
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
    }
}

#Preview("TripBlackBox SwiftData Battle Report") {
    let deps = SHAppDependencies(inMemoryPreview: true)
    TripHistoryView(recorder: deps.tripRecorder, theme: deps.themeManager)
        .modelContainer(deps.modelContainer)
}
