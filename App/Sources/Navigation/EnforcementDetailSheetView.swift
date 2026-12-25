import SwiftUI
import CoreLocation
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

/// Req #20: Detailed Speed Camera, Section Speed & Tech Enforcement information sheet.
/// Opened by tapping any enforcement icon on MapLibre or the HUD enforcement bar / section speed card.
public struct EnforcementDetailSheetView: View {
    public let item: SHEnforcementDetailItem
    public let activeSectionZone: SHSectionSpeedZoneState?
    public let theme: ThemeManager
    public var nav: NavSessionController? = nil
    public var mapVault: ShioriMapVault? = nil
    public var reportService: SHFeedbackReportService? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var showWrongLimitEditor: Bool = false
    @State private var correctedSpeedLimit: Int = 50
    @State private var reportNote: String = ""
    @State private var submittedPayload: SHFeedbackReportPayload?
    @State private var submissionOutcome: SHFeedbackSubmissionOutcome?
    @State private var copiedFallback: Bool = false

    private let speedLimitChoices: [Int] = [30, 40, 50, 60, 70, 80, 90, 100, 110]

    public init(
        item: SHEnforcementDetailItem,
        activeSectionZone: SHSectionSpeedZoneState? = nil,
        theme: ThemeManager,
        nav: NavSessionController? = nil,
        mapVault: ShioriMapVault? = nil,
        reportService: SHFeedbackReportService? = nil
    ) {
        self.item = item
        self.activeSectionZone = activeSectionZone
        self.theme = theme
        self.nav = nav
        self.mapVault = mapVault
        self.reportService = reportService
    }

    private var iconName: String {
        switch item.cameraType {
        case .sectionStart, .sectionEnd: return "gauge.with.dots.needle.67percent"
        case .redLight, .redLightSpeed, .aiEnforcement: return "exclamationmark.triangle.fill"
        case .mobileSpeed: return "car.side.and.exclamationmark"
        case .fixedSpeed: return item.speedLimitKmh > 0 ? "camera.metering.spot" : "exclamationmark.triangle.fill"
        }
    }

    private var accentColor: Color {
        switch item.cameraType {
        case .sectionStart, .sectionEnd: return .purple
        case .redLight, .redLightSpeed, .aiEnforcement: return .orange
        case .mobileSpeed: return .yellow
        case .fixedSpeed: return .red
        }
    }

    private var matchingLiveSection: SHSectionSpeedZoneState? {
        guard let z = activeSectionZone else { return nil }
        if z.startCameraID == item.cameraID || z.endCameraID == item.cameraID || item.cameraType.isSection {
            return z
        }
        return nil
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Header Banner
                    HStack(spacing: 14) {
                        Image(systemName: iconName)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 54, height: 54)
                            .background(accentColor.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.localizedTitle(theme.appLanguage))
                                .font(.title3.bold())
                            Text(item.roadName.isEmpty ? theme.tr("台灣道路執法監測點", "Taiwan Traffic Enforcement Point") : item.roadName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if item.speedLimitKmh > 0 {
                            Text("\(item.speedLimitKmh)")
                                .font(.system(size: 20, weight: .black, design: .rounded))
                                .foregroundStyle(.black)
                                .frame(width: 48, height: 48)
                                .background(Circle().fill(.white))
                                .overlay(Circle().strokeBorder(Color.red, lineWidth: 4.5))
                                .accessibilityLabel(theme.tr(
                                    "速限 \(item.speedLimitKmh) 公里",
                                    "Speed limit \(item.speedLimitKmh) km/h",
                                    "制限速度 \(item.speedLimitKmh) km/h"
                                ))
                        }
                    }
                    .padding(16)
                    .shLiquidGlass(theme, cornerRadius: 22, prominent: true)

                    // Bug #61 Fix: Exact AI Tech Enforcement violation items decoded from alerts.sqlite!
                    if !item.enforcementItems.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(theme.tr(
                                "本點位取締項目（共 \(item.enforcementItems.count) 項）",
                                "Enforced Violations (\(item.enforcementItems.count))",
                                "取締り対象項目（計 \(item.enforcementItems.count) 件）"
                            ), systemImage: "checklist")
                                .font(.subheadline.bold())
                                .foregroundStyle(.orange)

                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(item.enforcementItems, id: \.self) { violation in
                                    let kind = SHEnforcementViolationKind.classify(violation)
                                    HStack(spacing: 10) {
                                        SHEnforcementViolationBadgeView(kind: kind, size: 26)
                                        Text(SHAppLocalizer.techViolation(violation, lang: theme.appLanguage))
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(.primary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(kind.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .shLiquidGlass(theme, cornerRadius: 20, prominent: true)
                    }

                    // Enforcement Description
                    VStack(alignment: .leading, spacing: 8) {
                        Label(theme.tr("執法說明", "Enforcement Details"), systemImage: "info.circle.fill")
                            .font(.subheadline.bold())
                            .foregroundStyle(theme.routeGlowColor)

                        Text(item.localizedDescription(theme.appLanguage))
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .shLiquidGlass(theme, cornerRadius: 20)

                    // Live Section Speed Readout if active
                    if let zone = matchingLiveSection {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(theme.tr("目前區間測速即時統計", "Live Average Speed Zone"), systemImage: "timer")
                                .font(.subheadline.bold())
                                .foregroundStyle(.purple)

                            HStack(spacing: 12) {
                                statTile(
                                    label: theme.tr("平均車速", "Avg Speed"),
                                    value: String(format: "%.1f km/h", zone.averageSpeedKmh),
                                    tint: zone.speedLimitKmh > 0 && Int(zone.averageSpeedKmh.rounded()) > zone.speedLimitKmh ? .orange : .green
                                )
                                statTile(
                                    label: theme.tr("剩餘距離", "Remaining"),
                                    value: "\(max(0, Int(zone.remainingMeters.rounded()))) m",
                                    tint: theme.routeGlowColor
                                )
                                statTile(
                                    label: theme.tr("已耗時間", "Elapsed"),
                                    value: formatElapsed(zone.elapsedSeconds),
                                    tint: .cyan
                                )
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .shLiquidGlass(theme, cornerRadius: 20, prominent: true)
                    }

                    // Metadata Details
                    VStack(spacing: 10) {
                        if let dist = item.distanceMeters, dist > 0 {
                            detailRow(title: theme.tr("前方距離", "Distance Ahead"), value: dist >= 1000 ? String(format: "%.1f km", dist / 1000.0) : "\(max(10, Int((dist / 10.0).rounded() * 10))) m")
                        }
                        if item.sectionLengthMeters > 0 {
                            detailRow(title: theme.tr("區間執法長度", "Zone Length"), value: theme.tr("\(item.sectionLengthMeters) 公尺", "\(item.sectionLengthMeters) m", "\(item.sectionLengthMeters) m"))
                        }
                        detailRow(
                            title: theme.tr("執法類型", "Enforcement Type", "取締り種別"),
                            value: item.cameraType.key
                        )
                        detailRow(
                            title: theme.tr("點位座標", "Coordinates"),
                            value: String(format: "%.5f, %.5f", item.latitude, item.longitude)
                        )
                    }
                    .padding(16)
                    .shLiquidGlass(theme, cornerRadius: 20)

                    // Req #3 (v3.2.0): 1-Tap Field Verification & Error Report Card (Contract B)
                    if let reportService {
                        quickCameraVerificationCard(reportService: reportService)
                    }
                }
                .padding(16)
            }
            .onAppear {
                if item.speedLimitKmh >= 30 && item.speedLimitKmh <= 110 {
                    correctedSpeedLimit = item.speedLimitKmh
                }
            }
            .navigationTitle(theme.tr("測速・科技執法詳情", "Camera & Enforcement"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(theme.tr("關閉", "Close")) { dismiss() }
                        .bold()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func detailRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
        }
    }

    private func statTile(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.heavy).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func formatElapsed(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    @ViewBuilder
    private func quickCameraVerificationCard(reportService: SHFeedbackReportService) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(
                theme.tr("快速回報此點位狀態", "Quick Camera Verification", "取締りポイントの状態を報告"),
                systemImage: "checkmark.bubble.fill"
            )
            .font(.subheadline.bold())
            .foregroundStyle(theme.routeGlowColor)

            HStack(spacing: 8) {
                quickActionButton(
                    title: theme.tr("測速存在 ✓", "Exists ✓", "存在 ✓"),
                    tint: .green,
                    disabled: reportService.isSubmitting
                ) {
                    showWrongLimitEditor = false
                    Task { await submitQuickCameraReport(category: .cameraExists, speedLimit: nil, via: reportService) }
                }

                quickActionButton(
                    title: theme.tr("已消失拆除 ✕", "Gone ✕", "撤去済 ✕"),
                    tint: .red,
                    disabled: reportService.isSubmitting
                ) {
                    showWrongLimitEditor = false
                    Task { await submitQuickCameraReport(category: .cameraGone, speedLimit: nil, via: reportService) }
                }

                quickActionButton(
                    title: theme.tr("速限錯誤", "Wrong Limit", "速度誤り"),
                    tint: .orange,
                    disabled: reportService.isSubmitting
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showWrongLimitEditor.toggle()
                    }
                }
            }

            if showWrongLimitEditor {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(theme.tr("正確速限：", "Correct Limit:", "正しい制限速度："))
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker(theme.tr("正確速限", "Correct Limit", "正しい制限速度"), selection: $correctedSpeedLimit) {
                            ForEach(speedLimitChoices, id: \.self) { spd in
                                Text("\(spd) km/h").tag(spd)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    TextField(
                        theme.tr("選填補充（例如：限速牌已改為 60）", "Optional note", "メモ（任意）"),
                        text: $reportNote
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)

                    Button {
                        Task {
                            await submitQuickCameraReport(
                                category: .cameraWrongLimit,
                                speedLimit: correctedSpeedLimit,
                                via: reportService
                            )
                            showWrongLimitEditor = false
                        }
                    } label: {
                        Label(
                            theme.tr("送出速限更正（\(correctedSpeedLimit) km/h）", "Submit \(correctedSpeedLimit) km/h", "\(correctedSpeedLimit) km/h を送信"),
                            systemImage: "paperplane.fill"
                        )
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(reportService.isSubmitting)
                }
                .padding(10)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let outcome = submissionOutcome, let payload = submittedPayload {
                VStack(alignment: .leading, spacing: 6) {
                    switch outcome {
                    case .sent(let rid, _):
                        Label(
                            theme.tr("已送出回報 ✓（#\(rid.prefix(6))）", "Report sent ✓ (#\(rid.prefix(6)))", "送信完了 ✓（#\(rid.prefix(6))）"),
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                    case .queuedEndpointUnavailable(_, _, let reason),
                         .queuedOffline(_, let reason):
                        Label(reason, systemImage: "tray.and.arrow.up.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                    }

                    HStack(spacing: 8) {
                        Button {
                            reportService.copyToClipboard(payload)
                            copiedFallback = true
                        } label: {
                            Label(
                                copiedFallback ? theme.tr("已複製", "Copied", "コピー済") : theme.tr("複製回報", "Copy", "コピー"),
                                systemImage: copiedFallback ? "checkmark" : "doc.on.doc"
                            )
                            .font(.caption2.bold())
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        ShareLink(item: payload.shareSummaryText()) {
                            Label(theme.tr("分享備援", "Share", "共有"), systemImage: "square.and.arrow.up")
                                .font(.caption2.bold())
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shLiquidGlass(theme, cornerRadius: 20, prominent: true)
    }

    private func quickActionButton(
        title: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                .padding(.horizontal, 6)
                .background(tint.opacity(0.90), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func submitQuickCameraReport(
        category: SHFeedbackReportCategory,
        speedLimit: Int?,
        via reportService: SHFeedbackReportService
    ) async {
        copiedFallback = false
        let mapVer: String = {
            if let mapVault {
                if case .ready(let info) = mapVault.state { return info.mapVersion }
                return mapVault.activeReleaseVersion ?? "uninstalled"
            }
            return "unknown"
        }()
        let payload = SHFeedbackReportPayload.make(
            category: category,
            cameraID: item.cameraID != 0 ? Int(item.cameraID) : nil,
            cameraType: SHReportCameraType.from(item.cameraType),
            reportedSpeedLimitKmh: speedLimit ?? (item.speedLimitKmh > 0 ? item.speedLimitKmh : nil),
            coordinate: CLLocationCoordinate2D(latitude: item.latitude, longitude: item.longitude),
            headingDegrees: nav?.currentHeading ?? 0.0,
            linkID: nav?.currentSnappedLinkID,
            roadName: item.roadName.isEmpty ? (nav?.currentRoadName ?? "") : item.roadName,
            vehicleMode: nav?.preferences.vehicle ?? .car,
            mapVersion: mapVer,
            reporterKeyID: mapVault?.mapFeedKeyID ?? "",
            note: reportNote
        )
        submittedPayload = payload
        submissionOutcome = await reportService.submit(payload)
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(submissionOutcome?.isSent == true ? .success : .warning)
        #endif
    }
}
