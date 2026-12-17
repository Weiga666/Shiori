import SwiftUI
import CoreLocation
#if canImport(UIKit)
import UIKit
#endif
import Observation
import ShioriMapCoreSwift

/// Bug #99 (v1.0.31) Fix: Native Live Taiwan Freeway / Expressway MJPEG CCTV Player!
/// Replaces the broken 404 web URL (`1968.freeway.gov.tw/ftraffic/cctv/<4char>`) with Taiwan Freeway Bureau's
/// live official `tisvcloud.freeway.gov.tw/history/motc20/CCTV.xml` catalog (~1,900+ cameras) and a real-time
/// native `URLSessionDataDelegate` MJPEG frame decoder (`0xFF 0xD8 ... 0xFF 0xD9 -> UIImage`)!
public struct CctvPlayerSheet: View {
    public let centerCoordinate: CLLocationCoordinate2D
    public let theme: ThemeManager
    public var onRequestDismiss: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var stations: [SHLiveCctvStation] = []
    @State private var activeStation: SHLiveCctvStation?
    @State private var isLoadingCatalog: Bool = true
    @State private var catalogErrorMessage: String?
    @State private var searchFilter: String = ""
    @State private var streamController = LiveMjpegStreamController()

    public init(
        centerCoordinate: CLLocationCoordinate2D,
        theme: ThemeManager,
        onRequestDismiss: (() -> Void)? = nil
    ) {
        self.centerCoordinate = centerCoordinate
        self.theme = theme
        self.onRequestDismiss = onRequestDismiss
    }

    private var filteredStations: [SHLiveCctvStation] {
        let q = searchFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return stations }
        return stations.filter {
            $0.roadName.localizedCaseInsensitiveContains(q) ||
            $0.locationMile.localizedCaseInsensitiveContains(q) ||
            $0.descriptionText.localizedCaseInsensitiveContains(q)
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let st = activeStation {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(st.displayTitle)
                                    .font(.headline)
                                    .lineLimit(2)
                                Text(String(
                                    format: theme.tr("距目前位置 %.1f km • %@", "%.1f km away • %@", "現在地から %.1f km • %@"),
                                    st.distanceMeters / 1000.0,
                                    st.id
                                ))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                streamController.start(url: st.streamURL)
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.subheadline.bold())
                                    .padding(8)
                                    .background(Color.secondary.opacity(0.15), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.tr("重新連線影像", "Reconnect Stream"))
                        }

                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.black)

                            #if canImport(UIKit)
                            if let frame = streamController.currentFrame {
                                Image(uiImage: frame)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                            #endif

                            if streamController.isConnecting && streamController.currentFrame == nil {
                                VStack(spacing: 8) {
                                    ProgressView()
                                        .tint(.white)
                                    Text(theme.tr("連線高公局即時影像串流中...", "Connecting to live CCTV stream..."))
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.85))
                                }
                            } else if let err = streamController.errorMessage, streamController.currentFrame == nil {
                                VStack(spacing: 8) {
                                    Image(systemName: "video.slash.fill")
                                        .font(.title2)
                                        .foregroundStyle(.orange)
                                    Text(err)
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.85))
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal)
                                    Button(theme.tr("重試連線", "Retry")) {
                                        streamController.start(url: st.streamURL)
                                    }
                                    .font(.caption.bold())
                                    .buttonStyle(.borderedProminent)
                                }
                            }

                            // Top-left LIVE indicator pill
                            VStack {
                                HStack {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(streamController.currentFrame != nil ? Color.red : Color.orange)
                                            .frame(width: 7, height: 7)
                                        Text(streamController.currentFrame != nil ? "LIVE • #\(streamController.frameCount)" : theme.tr("連線中", "Connecting"))
                                            .font(.caption2.weight(.black).monospacedDigit())
                                            .foregroundStyle(.white)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.black.opacity(0.65), in: Capsule())
                                    Spacer()
                                }
                                Spacer()
                            }
                            .padding(10)
                        }
                        .frame(height: 225)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .padding(.horizontal)
                }

                if isLoadingCatalog {
                    Spacer()
                    ProgressView(theme.tr("正在載入周邊高公局即時 CCTV 監視器...", "Loading nearby live highway CCTV cameras..."))
                        .font(.subheadline)
                    Spacer()
                } else if let err = catalogErrorMessage, stations.isEmpty {
                    Spacer()
                    ContentUnavailableView {
                        Label(theme.tr("無法載入 CCTV 清單", "Unable to Load CCTV List"), systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(err)
                    } actions: {
                        Button(theme.tr("重新載入", "Reload")) {
                            Task { await loadNearbyStations(forceRefresh: true) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(theme.tr("篩選國道、快速道路或交流道名稱", "Filter highway, expressway, or interchange"), text: $searchFilter)
                            .autocorrectionDisabled()
                            .writingToolsBehavior(.disabled)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)

                    List(filteredStations) { st in
                        Button {
                            activeStation = st
                            streamController.start(url: st.streamURL)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: activeStation?.id == st.id ? "video.circle.fill" : "video.fill")
                                    .font(.title3)
                                    .foregroundStyle(activeStation?.id == st.id ? Color.orange : Color.cyan)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(st.displayTitle)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(String(
                                        format: theme.tr("距 %.1f km • %@", "%.1f km • %@", "約 %.1f km • %@"),
                                        st.distanceMeters / 1000.0,
                                        st.id
                                    ))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if activeStation?.id == st.id {
                                    Text(theme.tr("播放中", "Live"))
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.orange.opacity(0.22), in: Capsule())
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .containerBackground(Color.clear, for: .navigation)
            .navigationTitle(theme.tr("周邊國道／快速即時 CCTV", "Nearby Live Highway CCTV"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await loadNearbyStations(forceRefresh: true) }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityLabel(theme.tr("重新整理監視器清單", "Refresh Camera List"))
                }
            }
            .task {
                await loadNearbyStations(forceRefresh: false)
            }
            .onDisappear {
                streamController.stop()
            }
        }
        .background(Color.clear)
    }

    private func loadNearbyStations(forceRefresh: Bool) async {
        isLoadingCatalog = true
        catalogErrorMessage = nil
        if forceRefresh {
            await LiveFreewayCctvCatalog.shared.invalidateCache()
        }
        do {
            let list = try await LiveFreewayCctvCatalog.shared.nearbyStations(near: centerCoordinate, radiusMeters: 25_000, limit: 35)
            stations = list
            if let first = list.first {
                activeStation = first
                streamController.start(url: first.streamURL)
            } else {
                catalogErrorMessage = theme.tr(
                    "周邊 25 公里內找不到高公局 CCTV 監視器。",
                    "No highway CCTV cameras found within 25 km."
                )
            }
        } catch {
            catalogErrorMessage = theme.tr(
                "無法連線至高公局 CCTV 開放資料：\(error.localizedDescription)",
                "Failed to load CCTV open data: \(error.localizedDescription)",
                "高速道路CCTVデータの読み込みに失敗しました：\(error.localizedDescription)"
            )
        }
        isLoadingCatalog = false
    }
}

// MARK: - Native Real-Time MJPEG Stream Player (SOI 0xFF 0xD8 .. EOI 0xFF 0xD9)

@MainActor
@Observable
final class LiveMjpegStreamController {
    #if canImport(UIKit)
    var currentFrame: UIImage?
    #endif
    var frameCount: Int = 0
    var isConnecting: Bool = false
    var errorMessage: String?

    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var task: URLSessionDataTask?
    @ObservationIgnored private var delegate: MjpegDelegate?
    @ObservationIgnored private var activeToken: UInt64 = 0

    func start(url: URL) {
        stop()
        activeToken &+= 1
        let token = activeToken
        isConnecting = true
        errorMessage = nil
        frameCount = 0
        #if canImport(UIKit)
        currentFrame = nil
        #endif

        let del = MjpegDelegate(
            onFrameData: { [weak self] jpegData in
                #if canImport(UIKit)
                guard let image = UIImage(data: jpegData) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeToken == token else { return }
                    self.currentFrame = image
                    self.frameCount += 1
                    self.isConnecting = false
                    self.errorMessage = nil
                }
                #endif
            },
            onError: { [weak self] msg in
                Task { @MainActor [weak self] in
                    guard let self, self.activeToken == token else { return }
                    self.isConnecting = false
                    if self.frameCount == 0 {
                        self.errorMessage = msg
                    }
                }
            }
        )
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15.0
        config.timeoutIntervalForResource = 600.0
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let sess = URLSession(configuration: config, delegate: del, delegateQueue: queue)

        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        req.setValue("image/jpeg,multipart/x-mixed-replace,*/*", forHTTPHeaderField: "Accept")
        let dataTask = sess.dataTask(with: req)
        self.delegate = del
        self.session = sess
        self.task = dataTask
        dataTask.resume()
    }

    func stop() {
        activeToken &+= 1
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        delegate = nil
        isConnecting = false
    }

    private final class MjpegDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let onFrameData: @Sendable (Data) -> Void
        private let onError: @Sendable (String) -> Void
        private var buffer = Data()
        private let soi = Data([0xFF, 0xD8])
        private let eoi = Data([0xFF, 0xD9])

        init(
            onFrameData: @escaping @Sendable (Data) -> Void,
            onError: @escaping @Sendable (String) -> Void
        ) {
            self.onFrameData = onFrameData
            self.onError = onError
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                onError("攝影機暫時無法連線（HTTP \(http.statusCode)），可能維護中。")
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            buffer.append(data)
            // Guard memory ceiling (2 MB) if stream sends malformed headers
            if buffer.count > 2_097_152 {
                buffer.removeFirst(buffer.count - 524_288)
            }
            while true {
                guard let startRange = buffer.range(of: soi) else {
                    if buffer.count > 4096 {
                        buffer.removeFirst(buffer.count - 16)
                    }
                    break
                }
                if startRange.lowerBound > buffer.startIndex {
                    buffer.removeSubrange(buffer.startIndex..<startRange.lowerBound)
                }
                let searchFrom = buffer.index(buffer.startIndex, offsetBy: 2, limitedBy: buffer.endIndex) ?? buffer.endIndex
                guard let endRange = buffer.range(of: eoi, options: [], in: searchFrom..<buffer.endIndex) else {
                    break
                }
                let frameData = Data(buffer[buffer.startIndex..<endRange.upperBound])
                buffer.removeSubrange(buffer.startIndex..<endRange.upperBound)
                if frameData.count > 512 {
                    onFrameData(frameData)
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let nsErr = error as NSError?, nsErr.code == NSURLErrorCancelled {
                return
            }
            if let error {
                onError("影像串流中斷：\(error.localizedDescription)")
            } else {
                onError("此攝影機目前未提供即時畫面，請切換鄰近鏡頭。")
            }
        }
    }
}

#Preview("Nearby Freeway CCTV") {
    CctvPlayerSheet(
        centerCoordinate: CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468),
        theme: ThemeManager()
    )
}
