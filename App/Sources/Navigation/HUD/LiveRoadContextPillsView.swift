import SwiftUI
import ShioriMapCoreSwift

/// v1.0.22 & Audit #10 (v1.0.25): Live offline road-context pills backed by `highway facility metadata` (Open Shoulder),
/// `hazard metadata` (Wildlife Hazard), `net.extra` (Overhead Height Limit), and `net.highway` (Next Exit/Service Area).
/// Renders zero views when none are active. Automatically hides the non-critical "Next Highway Facility" pill
/// whenever a Junction Real-View photo is visible or in landscape mode to protect map viewport space.
struct LiveRoadContextPillsView: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let suppressSecondaryFacilityPill: Bool

    var body: some View {
        let hasFreewayLaneSpeed = theme.enableFreewayLaneSpeedAdvisory && nav.freewayLaneSpeedAdvisory != nil
        let hasShoulder = nav.openShoulderActive
        let hasRoadkill = nav.roadkillHazardAhead && nav.roadkillDistanceMeters > 0
        let hasHeight = nav.currentHeightLimitMeters > 0
        let hasFacility = !suppressSecondaryFacilityPill &&
            !nav.nextHighwayFacilityName.isEmpty &&
            nav.nextHighwayFacilityDistMeters > 0

        if hasFreewayLaneSpeed || hasShoulder || hasRoadkill || hasHeight || hasFacility {
            VStack(alignment: .leading, spacing: 6) {
                if hasFreewayLaneSpeed, let advisory = nav.freewayLaneSpeedAdvisory {
                    FreewayLaneSpeedPillView(
                        advisory: advisory,
                        theme: theme,
                        compact: suppressSecondaryFacilityPill
                    )
                }

                if hasShoulder {
                    HStack(spacing: 6) {
                        Image(systemName: "road.lanes.curved.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                        Text(theme.tr(
                            "開放路肩 限速 \(nav.openShoulderSpeedKmh > 0 ? nav.openShoulderSpeedKmh : 60)",
                            "Open Shoulder \(nav.openShoulderSpeedKmh > 0 ? nav.openShoulderSpeedKmh : 60) km/h",
                            "路肩開放 制限 \(nav.openShoulderSpeedKmh > 0 ? nav.openShoulderSpeedKmh : 60) km/h"
                        ))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        if !nav.openShoulderHours.isEmpty {
                            Text(nav.openShoulderHours)
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .shAppleMapsSheetGlass(theme, cornerRadius: 100)
                }

                if hasRoadkill {
                    HStack(spacing: 6) {
                        Image(systemName: "pawprint.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text(theme.tr(
                            "注意動物出沒 • \(NavigationHUDView.formatDistance(nav.roadkillDistanceMeters))",
                            "Wildlife Ahead • \(NavigationHUDView.formatDistance(nav.roadkillDistanceMeters))",
                            "動物飛び出し注意 • \(NavigationHUDView.formatDistance(nav.roadkillDistanceMeters))"
                        ))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .shAppleMapsSheetGlass(theme, cornerRadius: 100)
                }

                if hasHeight {
                    let vehH = nav.activeVehicleHeightMeters
                    let isHeightRisk = (vehH > 0 && vehH >= Double(nav.currentHeightLimitMeters) - 0.10)
                    HStack(spacing: 5) {
                        Image(systemName: isHeightRisk ? "exclamationmark.triangle.fill" : "arrow.up.and.down.square.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isHeightRisk ? .red : .orange)
                        Text(
                            isHeightRisk
                                ? String(format: theme.tr("限高 %.1f m（車高 %.1f m）", "Height %.1f m (Yours %.1f m)"), nav.currentHeightLimitMeters, vehH)
                                : String(format: theme.tr("限高 %.1f m", "Height %.1f m"), nav.currentHeightLimitMeters)
                        )
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isHeightRisk ? .red : .primary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .shAppleMapsSheetGlass(theme, cornerRadius: 100)
                }

                if hasFacility {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                        Text(nav.nextHighwayFacilityName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(NavigationHUDView.formatDistance(nav.nextHighwayFacilityDistMeters))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .shAppleMapsSheetGlass(theme, cornerRadius: 100)
                }
            }
        }
    }
}

/// Compact iOS 26 Liquid Glass live per-lane speed advisory card backed by official Taiwan Freeway Bureau
/// TISVCloud `VDLive.xml` (all national freeways + dedicated Hsuehshan Tunnel pre-entry guidance).
private struct FreewayLaneSpeedPillView: View {
    let advisory: SHFreewayLaneSpeedAdvisory
    let theme: ThemeManager
    let compact: Bool

    private func speedColor(_ kmh: Int?) -> Color {
        guard let v = kmh else { return .secondary }
        if v < 40 { return .red }
        if v < 70 { return .orange }
        return .primary
    }

    private var badgeTint: Color {
        if advisory.isInsideNoLaneChangeTunnel { return .orange }
        switch advisory.recommendedLane {
        case .inner: return .cyan
        case .middle: return .teal
        case .outer: return .green
        case .balanced: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 6) {
            HStack(spacing: 6) {
                Image(systemName: advisory.isHsuehshanTunnelApproach || advisory.isInsideNoLaneChangeTunnel ? "car.rear.road.lane.dashed" : "road.lanes")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(advisory.isHsuehshanTunnelApproach ? .cyan : .green)
                Text(advisory.sectionTitle)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(advisory.recommendationBadgeText(language: theme.appLanguage))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(advisory.recommendedLane == .balanced && !advisory.isInsideNoLaneChangeTunnel ? .secondary : badgeTint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(badgeTint.opacity(0.16), in: Capsule())
                    .fixedSize()
            }

            HStack(spacing: 5) {
                laneCell(
                    title: theme.tr("內側", "Inner", "内側"),
                    speed: advisory.innerSpeedKmh,
                    isRecommended: advisory.recommendedLane == .inner
                )
                if let mid = advisory.middleSpeedKmh {
                    laneCell(
                        title: theme.tr("中線", "Mid", "中央"),
                        speed: mid,
                        isRecommended: advisory.recommendedLane == .middle
                    )
                }
                laneCell(
                    title: theme.tr("外側", "Outer", "外側"),
                    speed: advisory.outerSpeedKmh,
                    isRecommended: advisory.recommendedLane == .outer
                )
            }

            if !compact {
                HStack(spacing: 6) {
                    if let portalM = advisory.distanceToTunnelPortalMeters, portalM >= 50 {
                        Text(theme.tr(
                            "距洞口 \(NavigationHUDView.formatDistance(portalM))",
                            "Portal \(NavigationHUDView.formatDistance(portalM))",
                            "入口まで \(NavigationHUDView.formatDistance(portalM))"
                        ))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    if advisory.recommendedLane != .balanced && advisory.speedDeltaKmh >= 4 {
                        Text(theme.tr("速差 +\(advisory.speedDeltaKmh) km/h", "+\(advisory.speedDeltaKmh) km/h", "+\(advisory.speedDeltaKmh) km/h"))
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(badgeTint)
                    }
                    Spacer(minLength: 0)
                    Text(advisory.observedTimeShortText)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 7 : 8)
        .frame(maxWidth: compact ? 215 : 238, alignment: .leading)
        .shAppleMapsSheetGlass(theme, cornerRadius: 16)
    }

    @ViewBuilder
    private func laneCell(title: String, speed: Int?, isRecommended: Bool) -> some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.system(size: 10, weight: isRecommended ? .bold : .medium))
                .foregroundStyle(isRecommended ? badgeTint : .secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(speed.map { "\($0)" } ?? "--")
                    .font(.system(size: compact ? 14 : 15, weight: .bold).monospacedDigit())
                    .foregroundStyle(isRecommended ? badgeTint : speedColor(speed))
                if !compact {
                    Text("km/h")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, compact ? 4 : 5)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isRecommended ? badgeTint.opacity(0.16) : Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isRecommended ? badgeTint.opacity(0.55) : Color.clear, lineWidth: 1)
        )
    }
}
