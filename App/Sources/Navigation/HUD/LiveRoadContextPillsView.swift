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
        let hasShoulder = nav.openShoulderActive
        let hasRoadkill = nav.roadkillHazardAhead && nav.roadkillDistanceMeters > 0
        let hasHeight = nav.currentHeightLimitMeters > 0
        let hasFacility = !suppressSecondaryFacilityPill &&
            !nav.nextHighwayFacilityName.isEmpty &&
            nav.nextHighwayFacilityDistMeters > 0

        if hasShoulder || hasRoadkill || hasHeight || hasFacility {
            VStack(alignment: .leading, spacing: 6) {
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
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                        if !nav.openShoulderHours.isEmpty {
                            Text(nav.openShoulderHours)
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .shAppleMapsCapsuleGlass(theme)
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
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .shAppleMapsCapsuleGlass(theme)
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
                        .lineLimit(1)
                        .minimumScaleFactor(0.80)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .shAppleMapsCapsuleGlass(theme)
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
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .shAppleMapsCapsuleGlass(theme)
                }
            }
        }
    }
}
