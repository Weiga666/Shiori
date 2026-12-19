import SwiftUI
import CoreLocation
import ShioriMapCoreSwift

/// Req #20: Detailed Speed Camera, Section Speed & Tech Enforcement information sheet.
/// Opened by tapping any enforcement icon on MapLibre or the HUD enforcement bar / section speed card.
public struct EnforcementDetailSheetView: View {
    public let item: SHEnforcementDetailItem
    public let activeSectionZone: SHSectionSpeedZoneState?
    public let theme: ThemeManager

    @Environment(\.dismiss) private var dismiss
    @State private var lookAroundTarget: SHLookAroundTarget?

    public init(
        item: SHEnforcementDetailItem,
        activeSectionZone: SHSectionSpeedZoneState? = nil,
        theme: ThemeManager
    ) {
        self.item = item
        self.activeSectionZone = activeSectionZone
        self.theme = theme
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
                                    HStack(spacing: 8) {
                                        Image(systemName: "exclamationmark.circle.fill")
                                            .font(.caption.bold())
                                            .foregroundStyle(.orange)
                                        Text(SHAppLocalizer.techViolation(violation, lang: theme.appLanguage))
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(.primary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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

                    // Apple Look Around 360° street view right at the enforcement point
                    Button {
                        lookAroundTarget = SHLookAroundTarget(
                            title: item.localizedTitle(theme.appLanguage),
                            subtitle: item.roadName,
                            coordinate: item.coordinate
                        )
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "binoculars.fill")
                                .font(.subheadline.bold())
                            Text(theme.tr("查看路口 360° 實景街景 (Look Around)", "Inspect Intersection in Look Around", "交差点の Look Around を見る"))
                                .font(.subheadline.bold())
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .background(Color.blue.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)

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
                }
                .padding(16)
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
        .sheet(item: $lookAroundTarget) { target in
            AppleLookAroundSheetView(target: target, theme: theme)
                .presentationDetents([.medium, .large])
        }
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
}
