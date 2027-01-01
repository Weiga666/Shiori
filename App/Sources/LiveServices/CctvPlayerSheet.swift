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
    public var onBack: (() -> Void)?
    public var onRequestDismiss: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var stations: [SHLiveCctvStation] = []
    @State private var activeStation: SHLiveCctvStation?
    @State private var isLoadingCatalog: Bool = true
    @State private var catalogErrorMessage: String?
    @State private var searchFilter: String = ""
    @State private var streamController = LiveMjpegStreamController()
    @FocusState private var isSearchFocused: Bool

    public init(
        centerCoordinate: CLLocationCoordinate2D,
        theme: ThemeManager,
        onBack: (() -> Void)? = nil,
        onRequestDismiss: (() -> Void)? = nil
    ) {
        self.centerCoordinate = centerCoordinate
        self.theme = theme
        self.onBack = onBack
        self.onRequestDismiss = onRequestDismiss
    }

    private var filteredStations: [SHLiveCctvStation] {
        let q = searchFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return stations }
        return stations.filter {
            $0.roadName.localizedCaseInsensitiveContains(q) ||
            $0.locationMile.localizedCaseInsensitiveContains(q) ||
            $0.descriptionText.localizedCaseInsensitiveContains(q) ||
            $0.id.localizedCaseInsensitiveContains(q)
        }
    }

    private func closeSheet() {
        isSearchFocused = false
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        streamController.stop()
        if let onRequestDismiss {
            onRequestDismiss()
        } else {
            dismiss()
        }
    }

    public var body: some View {
        NavigationStack {
            GeometryReader { geo in
                // Keyboard-invariant landscape check: on portrait iPhone (horizontalSizeClass == .compact),
                // keyboard shrinkage never flips isLandscape to true or tears down focused TextFields.
                let isLandscape = (verticalSizeClass == .compact)
                    || (horizontalSizeClass == .regular && geo.size.width > geo.size.height)
                let compactPortrait = !isLandscape && (geo.size.height < 560)
                let visibleStations = filteredStations

                Group {
                    if isLoadingCatalog {
                        VStack {
                            Spacer()
                            ProgressView(theme.tr(
                                "正在載入周邊高公局即時 CCTV 監視器...",
                                "Loading nearby live highway CCTV cameras...",
                                "周辺の高速道路ライブカメラを読み込み中..."
                            ))
                            .font(.subheadline)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let err = catalogErrorMessage, stations.isEmpty {
                        VStack {
                            Spacer()
                            ContentUnavailableView {
                                Label(
                                    theme.tr("無法載入 CCTV 清單", "Unable to Load CCTV List", "CCTV一覧を読み込めません"),
                                    systemImage: "wifi.exclamationmark"
                                )
                            } description: {
                                Text(err)
                            } actions: {
                                Button(theme.tr("重新載入", "Reload", "再読み込み")) {
                                    Task { await loadNearbyStations(forceRefresh: true) }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if isLandscape && geo.size.width >= 540, let st = activeStation {
                        // Wide landscape side-by-side layout: player on left, scrollable camera list on right
                        HStack(alignment: .top, spacing: 12) {
                            playerCard(
                                station: st,
                                videoHeight: min(215, max(128, geo.size.height - 92)),
                                compactTitle: false
                            )
                            .frame(width: min(370, max(240, geo.size.width * 0.48)))

                            VStack(spacing: 8) {
                                stationSearchField
                                refreshErrorBanner
                                stationListContent(stations: visibleStations)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                    } else if verticalSizeClass == .compact || (isLandscape && geo.size.width < 540) {
                        // Compact-height / narrow landscape side drawer (~340-390pt):
                        // Unified ScrollViewReader + ScrollView + LazyVStack so the entire drawer scrolls smoothly
                        // and tapping any station auto-scrolls smoothly back to the live video player!
                        let compactVideoH: CGFloat = min(136, max(116, geo.size.height * 0.36))
                        ScrollViewReader { scrollProxy in
                            ScrollView {
                                LazyVStack(spacing: 8) {
                                    if let st = activeStation {
                                        playerCard(
                                            station: st,
                                            videoHeight: compactVideoH,
                                            compactTitle: true
                                        )
                                        .id("cctv-player-top")
                                    }

                                    stationSearchField

                                    refreshErrorBanner

                                    if visibleStations.isEmpty {
                                        emptyFilteredStationsView
                                            .padding(.vertical, 16)
                                    } else {
                                        ForEach(visibleStations) { st in
                                            VStack(spacing: 0) {
                                                stationRowButton(st) {
                                                    withAnimation(.easeInOut(duration: 0.25)) {
                                                        scrollProxy.scrollTo("cctv-player-top", anchor: .top)
                                                    }
                                                }
                                                .padding(.vertical, 4)
                                                Divider()
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.top, 4)
                                .padding(.bottom, 16)
                            }
                            .scrollDismissesKeyboard(.interactively)
                            .shDrawerScrollBottomInset()
                        }
                    } else {
                        // Tall portrait drawer: fixed player + search above generous scrollable list
                        let videoH: CGFloat = compactPortrait
                            ? min(175, max(124, geo.size.height * 0.36))
                            : min(220, max(150, geo.size.height * 0.34))

                        VStack(spacing: 10) {
                            if let st = activeStation {
                                playerCard(station: st, videoHeight: videoH, compactTitle: false)
                                    .padding(.horizontal)
                            }

                            stationSearchField
                                .padding(.horizontal)

                            refreshErrorBanner
                                .padding(.horizontal)

                            stationListContent(stations: visibleStations)
                        }
                        .padding(.top, 4)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .shDrawerNavigationBackground(managesScrollBottomInset: true)
            .navigationTitle(theme.tr("周邊國道／快速即時 CCTV", "Nearby Highway CCTV", "周辺高速ライブカメラ"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if let onBack {
                        Button {
                            isSearchFocused = false
                            #if canImport(UIKit)
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            #endif
                            streamController.stop()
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
                    Button {
                        Task { await loadNearbyStations(forceRefresh: true) }
                    } label: {
                        if isLoadingCatalog {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(isLoadingCatalog)
                    .accessibilityLabel(theme.tr("重新整理監視器清單", "Refresh Camera List", "カメラ一覧を更新"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("關閉", "Close", "閉じる")) {
                        closeSheet()
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(theme.tr("完成", "Done", "完了")) {
                        isSearchFocused = false
                    }
                    .fontWeight(.semibold)
                }
            }
            .task {
                await loadNearbyStations(forceRefresh: false)
            }
            .onDisappear {
                streamController.stop()
            }
        }
    }

    // MARK: - Subviews

    private func playerCard(
        station st: SHLiveCctvStation,
        videoHeight: CGFloat,
        compactTitle: Bool = false
    ) -> some View {
        let streamErrText = streamController.streamError?.localizedMessage(theme.appLanguage)
        let isLiveActive = (streamController.currentFrame != nil && streamErrText == nil && !streamController.isConnecting)
        let isMidStreamLost = (streamController.currentFrame != nil && streamErrText != nil)

        return VStack(alignment: .leading, spacing: compactTitle ? 6 : 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(st.displayTitle)
                        .font(compactTitle ? .subheadline.bold() : .headline)
                        .lineLimit(compactTitle ? 1 : 2)
                        .minimumScaleFactor(0.85)
                    Text(String(
                        format: theme.tr("距目前位置 %.1f km • %@", "%.1f km away • %@", "現在地から %.1f km • %@"),
                        st.distanceMeters / 1000.0,
                        st.id
                    ))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    streamController.start(url: st.streamURL)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                        .frame(width: 34, height: 34)
                        .background(Color.secondary.opacity(0.15), in: Circle())
                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("重新連線影像", "Reconnect Stream", "ストリーム再接続"))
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
                        .opacity(isMidStreamLost ? 0.55 : 1.0)
                }
                #endif

                if streamController.isConnecting && streamController.currentFrame == nil {
                    VStack(spacing: 8) {
                        ProgressView()
                            .tint(.white)
                        Text(theme.tr("連線高公局即時影像串流中...", "Connecting to live CCTV stream...", "ライブ映像に接続中..."))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                } else if let err = streamErrText, streamController.currentFrame == nil {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.88))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button(theme.tr("重試連線", "Retry", "再試行")) {
                            streamController.start(url: st.streamURL)
                        }
                        .font(.caption.bold())
                        .buttonStyle(.borderedProminent)
                    }
                }

                // Top-left live/disconnected status pill + bottom reconnect banner if stream dropped mid-playback
                VStack {
                    HStack {
                        if isMidStreamLost {
                            Button {
                                streamController.start(url: st.streamURL)
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(Color.orange)
                                        .frame(width: 7, height: 7)
                                    Text(theme.tr("串流中斷（點此重連）", "Stream Lost · Tap to Retry", "切断・タップで再接続"))
                                        .font(.caption2.weight(.black))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.78), in: Capsule())
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget, alignment: .topLeading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.tr("串流中斷，點此重新連線", "Stream lost, tap to reconnect", "ストリーム切断、タップして再接続"))
                        } else {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(isLiveActive ? Color.red : (streamController.isConnecting ? Color.orange : Color.gray))
                                    .frame(width: 7, height: 7)
                                Text(isLiveActive
                                     ? "LIVE • #\(streamController.frameCount)"
                                     : (streamController.isConnecting
                                        ? theme.tr("連線中", "Connecting", "接続中")
                                        : theme.tr("已中斷", "Offline", "切断")))
                                    .font(.caption2.weight(.black).monospacedDigit())
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.65), in: Capsule())
                        }
                        Spacer()
                    }
                    Spacer()

                    if isMidStreamLost, let err = streamErrText {
                        Button {
                            streamController.start(url: st.streamURL)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.clockwise.circle.fill")
                                    .foregroundStyle(.orange)
                                Text(err)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Text(theme.tr("重連", "Retry", "再接続"))
                                    .font(.caption2.bold())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(.orange)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .frame(minHeight: SHLayout.minTouchTarget, alignment: .bottom)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("重新連線即時影像：\(err)", "Reconnect live stream: \(err)", "ライブ映像に再接続：\(err)"))
                    }
                }
                .padding(10)
            }
            .frame(height: videoHeight)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private var refreshErrorBanner: some View {
        if let err = catalogErrorMessage, !stations.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text(err)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    catalogErrorMessage = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .shMinimumTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("關閉錯誤提示", "Dismiss Error", "エラーを閉じる"))
            }
            .padding(.leading, 10)
            .padding(.trailing, 2)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var stationSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(
                theme.tr("篩選國道、快速道路或交流道名稱", "Filter highway, expressway, or interchange", "路線名・IC名で絞り込み"),
                text: $searchFilter
            )
            .autocorrectionDisabled()
            .writingToolsBehavior(.disabled)
            .focused($isSearchFocused)
            .submitLabel(.search)
            .onSubmit {
                isSearchFocused = false
            }

            if !searchFilter.isEmpty {
                Button {
                    searchFilter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .shMinimumTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("清除篩選", "Clear Filter", "絞り込みをクリア"))
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, searchFilter.isEmpty ? 10 : 2)
        .frame(minHeight: SHLayout.minTouchTarget)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var emptyFilteredStationsView: some View {
        ContentUnavailableView {
            Label(
                theme.tr("找不到相符監視器", "No Matching Cameras", "一致するカメラがありません"),
                systemImage: "video.slash"
            )
        } description: {
            Text(theme.tr("試著清除篩選關鍵字或改用交流道名稱。", "Try clearing the filter or searching by interchange name.", "検索語をクリアして再試行してください。"))
        } actions: {
            if !searchFilter.isEmpty {
                Button(theme.tr("清除篩選", "Clear Filter", "クリア")) {
                    searchFilter = ""
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func stationRowButton(_ st: SHLiveCctvStation, onSelected: (() -> Void)? = nil) -> some View {
        let isPlaying = (activeStation?.id == st.id)
        let distKmStr = String(format: "%.1f", st.distanceMeters / 1000.0)
        return Button {
            activeStation = st
            streamController.start(url: st.streamURL)
            onSelected?()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isPlaying ? "video.circle.fill" : "video.fill")
                    .font(.title3)
                    .foregroundStyle(isPlaying ? Color.orange : Color.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(st.displayTitle)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                    Text(String(
                        format: theme.tr("距 %.1f km • %@", "%.1f km • %@", "約 %.1f km • %@"),
                        st.distanceMeters / 1000.0,
                        st.id
                    ))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }
                Spacer(minLength: 6)
                if isPlaying {
                    Text(theme.tr("播放中", "Live", "再生中"))
                        .font(.caption2.bold())
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.22), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
            .frame(minHeight: SHLayout.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            isPlaying
                ? theme.tr("\(st.displayTitle)，播放中，距 \(distKmStr) 公里", "\(st.displayTitle), live, \(distKmStr) km away", "\(st.displayTitle)、再生中、約 \(distKmStr) km")
                : theme.tr("\(st.displayTitle)，距 \(distKmStr) 公里", "\(st.displayTitle), \(distKmStr) km away", "\(st.displayTitle)、約 \(distKmStr) km")
        )
        .accessibilityAddTraits(isPlaying ? .isSelected : [])
    }

    @ViewBuilder
    private func stationListContent(stations list: [SHLiveCctvStation]) -> some View {
        if list.isEmpty {
            emptyFilteredStationsView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(list) { st in
                stationRowButton(st)
                    .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 16, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .shDrawerScrollBottomInset()
        }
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
                    "No highway CCTV cameras found within 25 km.",
                    "周辺 25 km 以内に高速道路CCTVが見つかりません。"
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

// MARK: - Localized Stream Error & Native Real-Time MJPEG Stream Player (SOI 0xFF 0xD8 .. EOI 0xFF 0xD9)

enum CctvStreamError: Sendable, Equatable {
    case httpStatus(Int)
    case networkInterrupted(String)
    case noLiveFeed

    func localizedMessage(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.httpStatus(let code), .traditionalChinese):
            return "攝影機暫時無法連線（HTTP \(code)），可能維護中。"
        case (.httpStatus(let code), .english):
            return "Camera temporarily unavailable (HTTP \(code))."
        case (.httpStatus(let code), .japanese):
            return "カメラに接続できません（HTTP \(code)）。メンテナンス中の可能性があります。"
        case (.networkInterrupted(let detail), .traditionalChinese):
            return "影像串流中斷：\(detail)"
        case (.networkInterrupted(let detail), .english):
            return "Stream interrupted: \(detail)"
        case (.networkInterrupted(let detail), .japanese):
            return "ストリームが中断されました：\(detail)"
        case (.noLiveFeed, .traditionalChinese):
            return "此攝影機目前未提供即時畫面，請切換鄰近鏡頭。"
        case (.noLiveFeed, .english):
            return "This camera currently has no live feed. Try a nearby camera."
        case (.noLiveFeed, .japanese):
            return "このカメラは現在映像を配信していません。近くのカメラをお試しください。"
        }
    }
}

@MainActor
@Observable
final class LiveMjpegStreamController {
    #if canImport(UIKit)
    var currentFrame: UIImage?
    #endif
    var frameCount: Int = 0
    var isConnecting: Bool = false
    var streamError: CctvStreamError?

    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var task: URLSessionDataTask?
    @ObservationIgnored private var delegate: MjpegDelegate?
    @ObservationIgnored private var activeToken: UInt64 = 0

    func start(url: URL) {
        stop()
        activeToken &+= 1
        let token = activeToken
        isConnecting = true
        streamError = nil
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
                    self.streamError = nil
                }
                #endif
            },
            onError: { [weak self] err in
                Task { @MainActor [weak self] in
                    guard let self, self.activeToken == token else { return }
                    self.isConnecting = false
                    self.streamError = err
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
        private let onError: @Sendable (CctvStreamError) -> Void
        private var buffer = Data()
        private let soi = Data([0xFF, 0xD8])
        private let eoi = Data([0xFF, 0xD9])

        init(
            onFrameData: @escaping @Sendable (Data) -> Void,
            onError: @escaping @Sendable (CctvStreamError) -> Void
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
                onError(.httpStatus(http.statusCode))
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
                onError(.networkInterrupted(error.localizedDescription))
            } else {
                onError(.noLiveFeed)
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
