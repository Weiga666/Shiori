import SwiftUI
import CoreLocation
import ShioriMapCoreSwift
#if canImport(UIKit)
import UIKit
#endif

/// Req #3 (v3.2.0): Fast in-app tester report sheet for missing speed cameras, lane/turn errors,
/// road errors, and offline report queue management (strictly conforming to Contract B).
public struct QuickFeedbackReportSheetView: View {
    public let nav: NavSessionController
    public let mapVault: ShioriMapVault
    public let reportService: SHFeedbackReportService
    public let theme: ThemeManager
    public var initialCategory: SHFeedbackReportCategory = .cameraMissing

    @Environment(\.dismiss) private var dismiss
    @State private var selectedCategory: SHFeedbackReportCategory = .cameraMissing
    @State private var selectedCameraType: SHReportCameraType = .fixed
    @State private var reportedSpeedLimit: Int = 50
    @State private var includeSpeedLimit: Bool = true
    @State private var noteText: String = ""
    @State private var customEndpointDraft: String = ""
    @State private var lastSubmittedPayload: SHFeedbackReportPayload?
    @State private var lastOutcome: SHFeedbackSubmissionOutcome?
    @State private var copiedNotice: Bool = false

    private let speedLimitChoices: [Int] = [30, 40, 50, 60, 70, 80, 90, 100, 110]

    public init(
        nav: NavSessionController,
        mapVault: ShioriMapVault,
        reportService: SHFeedbackReportService,
        theme: ThemeManager,
        initialCategory: SHFeedbackReportCategory = .cameraMissing
    ) {
        self.nav = nav
        self.mapVault = mapVault
        self.reportService = reportService
        self.theme = theme
        self.initialCategory = initialCategory
        self._selectedCategory = State(initialValue: initialCategory)
    }

    private var activeMapVersion: String {
        if case .ready(let info) = mapVault.state {
            return info.mapVersion
        }
        return mapVault.activeReleaseVersion ?? "uninstalled"
    }

    public var body: some View {
        NavigationStack {
            Form {
                // 1. Category Selector
                Section(theme.tr("回報類型", "Issue Category", "報告種別")) {
                    ForEach(SHFeedbackReportCategory.generalIssueCategories) { cat in
                        Button {
                            selectedCategory = cat
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: cat.sfSymbolName)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(selectedCategory == cat ? theme.routeGlowColor : .secondary)
                                    .frame(width: 26)
                                Text(cat.localizedTitle(theme.appLanguage))
                                    .font(.subheadline.weight(selectedCategory == cat ? .bold : .regular))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if selectedCategory == cat {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(theme.routeGlowColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 2. Camera Details when reporting missing camera
                if selectedCategory == .cameraMissing || selectedCategory == .cameraWrongLimit {
                    Section(theme.tr("測速／執法屬性", "Camera Details", "取締り詳細")) {
                        Picker(theme.tr("執法類型", "Camera Type", "取締り種別"), selection: $selectedCameraType) {
                            ForEach([SHReportCameraType.fixed, .mobile, .tech, .sectionStart, .sectionEnd]) { t in
                                Text(t.localizedTitle(theme.appLanguage)).tag(t)
                            }
                        }

                        Toggle(theme.tr("夾帶速限資訊", "Include Speed Limit", "制限速度を含める"), isOn: $includeSpeedLimit)

                        if includeSpeedLimit {
                            Picker(theme.tr("現場速限", "Speed Limit", "制限速度"), selection: $reportedSpeedLimit) {
                                ForEach(speedLimitChoices, id: \.self) { spd in
                                    Text("\(spd) km/h").tag(spd)
                                }
                            }
                        }
                    }
                }

                // 3. Auto-captured telemetry context (Contract B fields)
                Section(theme.tr("自動夾帶定位與圖資資訊", "Auto-Captured Context", "自動取得コンテキスト")) {
                    LabeledContent(theme.tr("目前道路", "Road", "道路名"), value: nav.currentRoadName.isEmpty ? "—" : nav.currentRoadName)
                    LabeledContent(theme.tr("座標與航向", "Coords & Heading", "座標・方位"), value: String(format: "%.5f, %.5f (%.0f°)", nav.currentCoordinate.latitude, nav.currentCoordinate.longitude, nav.currentHeading))
                    if let linkID = nav.currentSnappedLinkID {
                        LabeledContent("Link ID", value: "\(linkID)")
                    }
                    LabeledContent(theme.tr("車種 / 圖資", "Vehicle / Map", "車種・地図"), value: "\(nav.preferences.vehicle.localizedName(theme.appLanguage)) • \(activeMapVersion)")
                }

                // 4. Optional Note (500-char limit per Contract B)
                Section {
                    TextField(
                        theme.tr("選填補充說明（例如：北上車道新設固定桿、內線禁左轉）", "Optional details (max 500 chars)", "補足メモ（任意・500文字まで）"),
                        text: $noteText,
                        axis: .vertical
                    )
                    .lineLimit(3...6)
                    .onChange(of: noteText) { _, newValue in
                        if newValue.count > 500 {
                            noteText = String(newValue.prefix(500))
                        }
                    }
                } header: {
                    HStack {
                        Text(theme.tr("補充說明（選填）", "Note (Optional)", "メモ（任意）"))
                        Spacer()
                        Text("\(noteText.count)/500")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                // 5. Submit Action + Outcome / Copy-Share Fallback
                Section {
                    Button {
                        Task { await submitCurrentReport() }
                    } label: {
                        HStack {
                            Spacer()
                            if reportService.isSubmitting {
                                ProgressView()
                                    .padding(.trailing, 6)
                            }
                            Label(
                                theme.tr("立即送出回報", "Submit Report", "報告を送信"),
                                systemImage: "paperplane.fill"
                            )
                            .font(.headline.bold())
                            Spacer()
                        }
                    }
                    .disabled(reportService.isSubmitting)

                    if let outcome = lastOutcome, let payload = lastSubmittedPayload {
                        VStack(alignment: .leading, spacing: 8) {
                            switch outcome {
                            case .sent(let rid, _):
                                Label(
                                    theme.tr("回報已成功送出！編號 \(rid.prefix(8))", "Report sent! ID \(rid.prefix(8))", "送信完了！ID \(rid.prefix(8))"),
                                    systemImage: "checkmark.circle.fill"
                                )
                                .font(.subheadline.bold())
                                .foregroundStyle(.green)

                            case .queuedEndpointUnavailable(_, _, let reason),
                                 .queuedOffline(_, let reason):
                                Label(reason, systemImage: "tray.and.arrow.up.fill")
                                    .font(.caption.bold())
                                    .foregroundStyle(.orange)
                            }

                            HStack(spacing: 10) {
                                Button {
                                    reportService.copyToClipboard(payload)
                                    copiedNotice = true
                                } label: {
                                    Label(
                                        copiedNotice
                                            ? theme.tr("已複製", "Copied", "コピー済み")
                                            : theme.tr("複製回報內容", "Copy Report", "内容をコピー"),
                                        systemImage: copiedNotice ? "checkmark" : "doc.on.doc"
                                    )
                                    .font(.caption.bold())
                                }
                                .buttonStyle(.bordered)

                                ShareLink(item: payload.shareSummaryText()) {
                                    Label(theme.tr("分享備援", "Share", "共有"), systemImage: "square.and.arrow.up")
                                        .font(.caption.bold())
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                // 6. Pending Offline Queue Management
                if !reportService.pendingQueue.isEmpty {
                    Section {
                        HStack {
                            Label(
                                theme.tr("離線待傳佇列（\(reportService.pendingQueue.count) 筆）", "Pending Offline Queue (\(reportService.pendingQueue.count))", "未送信キュー（\(reportService.pendingQueue.count)件）"),
                                systemImage: "clock.arrow.circlepath"
                            )
                            .font(.subheadline.bold())
                            .foregroundStyle(.orange)
                            Spacer()
                            Button {
                                Task {
                                    _ = await reportService.flushPendingQueueIfNeeded()
                                }
                            } label: {
                                Text(reportService.isFlushingQueue
                                     ? theme.tr("傳送中...", "Sending...", "送信中...")
                                     : theme.tr("立即重送", "Retry All", "再送信"))
                                    .font(.caption.bold())
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(reportService.isFlushingQueue)
                        }

                        ForEach(reportService.pendingQueue.prefix(10)) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(item.category) • \(item.road_name.isEmpty ? String(format: "%.4f, %.4f", item.lat, item.lon) : item.road_name)")
                                    .font(.caption.bold())
                                Text("\(item.created_at) • ID \(item.report_id.prefix(8))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    reportService.removeFromQueue(reportID: item.report_id)
                                } label: {
                                    Label(theme.tr("刪除", "Delete", "削除"), systemImage: "trash")
                                }
                            }
                        }

                        HStack(spacing: 12) {
                            Button {
                                _ = reportService.copyAllPendingAsJSON()
                                copiedNotice = true
                            } label: {
                                Label(theme.tr("複製全部 JSON", "Copy All JSON", "全JSONをコピー"), systemImage: "doc.on.doc")
                                    .font(.caption.bold())
                            }
                            ShareLink(item: reportService.pendingQueue.map { $0.shareSummaryText() }.joined(separator: "\n\n---\n\n")) {
                                Label(theme.tr("分享全部", "Share All", "すべて共有"), systemImage: "square.and.arrow.up")
                                    .font(.caption.bold())
                            }
                        }
                    } header: {
                        Text(theme.tr("離線待重送紀錄", "Offline Retry Queue", "オフライン再送キュー"))
                    }
                }

                // 7. Optional Custom MapEditor Endpoint Override
                Section {
                    TextField(
                        "https://.../api/public/reports",
                        text: $customEndpointDraft
                    )
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit {
                        reportService.customEndpointURLString = customEndpointDraft
                    }
                    if customEndpointDraft != reportService.customEndpointURLString {
                        Button(theme.tr("儲存自訂端點", "Save Custom Endpoint", "エンドポイントを保存")) {
                            reportService.customEndpointURLString = customEndpointDraft
                        }
                        .font(.caption.bold())
                    }
                } header: {
                    Text(theme.tr("進階：自訂 MapEditor 回報網址（選填）", "Advanced: Custom Endpoint (Optional)", "詳細：カスタム送信先（任意）"))
                } footer: {
                    Text(theme.tr(
                        "留空時將自動採用加密圖資憑證 (.skey) 的雲端回報端點；若端點暫未啟用或無網路，回報會安全保留在離線佇列並提供複製／分享備援。",
                        "Leave empty to automatically use the cloud endpoint from your encrypted map feed. Offline or unavailable submissions are queued safely.",
                        "空欄時は暗号化地図フィードの送信先を自動使用します。オフライン時は自動でキュー保存されます。"
                    ))
                }
            }
            .navigationTitle(theme.tr("快速回報錯誤／測速", "Quick Road & Camera Report", "取締り・道路エラー報告"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(theme.tr("完成", "Done", "完了")) { dismiss() }
                        .bold()
                }
            }
            .onAppear {
                customEndpointDraft = reportService.customEndpointURLString
                if nav.currentSpeedLimitKmh > 0 {
                    reportedSpeedLimit = min(110, max(30, (nav.currentSpeedLimitKmh / 10) * 10))
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func submitCurrentReport() async {
        copiedNotice = false
        let speedLimitVal: Int? = (selectedCategory == .cameraMissing || selectedCategory == .cameraWrongLimit) && includeSpeedLimit
            ? reportedSpeedLimit
            : nil
        let camTypeVal: SHReportCameraType? = (selectedCategory == .cameraMissing || selectedCategory == .cameraWrongLimit)
            ? selectedCameraType
            : nil
        let payload = SHFeedbackReportPayload.make(
            category: selectedCategory,
            cameraID: nil,
            cameraType: camTypeVal,
            reportedSpeedLimitKmh: speedLimitVal,
            coordinate: nav.currentCoordinate,
            headingDegrees: nav.currentHeading,
            linkID: nav.currentSnappedLinkID,
            roadName: nav.currentRoadName,
            vehicleMode: nav.preferences.vehicle,
            mapVersion: activeMapVersion,
            reporterKeyID: mapVault.mapFeedKeyID,
            note: noteText
        )
        lastSubmittedPayload = payload
        lastOutcome = await reportService.submit(payload)
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(lastOutcome?.isSent == true ? .success : .warning)
        #endif
    }
}
