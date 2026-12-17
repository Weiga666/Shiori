import ActivityKit
import SwiftUI
import WidgetKit
import ShioriLiveActivityShared

@main
struct ShioriLiveActivityWidgetBundle: WidgetBundle {
    var body: some Widget {
        ShioriLiveActivityWidget()
    }
}

struct ShioriLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ShioriActivityAttributes.self) { context in
            ShioriLockScreenLiveBanner(
                destination: context.attributes.destinationName,
                state: context.state,
                isStale: context.isStale
            )
            .activityBackgroundTint(Color(red: 0.05, green: 0.09, blue: 0.16, opacity: 0.92))
            .activitySystemActionForegroundColor(.cyan)
        } dynamicIsland: { context in
            let state = context.state
            let isStale = context.isStale
            let isOverspeed = !isStale && state.speedLimitKmh > 0 && state.speedKmh > state.speedLimitKmh
            let hasCamera = !isStale && (state.cameraAlertText != nil)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Image(systemName: hasCamera ? "camera.metering.spot" : state.maneuverSymbol)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(hasCamera ? .red : .cyan)
                        Text(Self.formatDistance(state.distanceMeters))
                            .font(.headline.monospacedDigit().bold())
                            .foregroundStyle(.white)
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(state.speedKmh)")
                                .font(.title2.bold().monospacedDigit())
                                .foregroundStyle(isOverspeed ? .orange : .white)
                            Text("km/h")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if state.speedLimitKmh > 0 {
                            Text("限速 \(state.speedLimitKmh)")
                                .font(.caption2.bold().monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background((hasCamera && isOverspeed) ? Color.orange : Color.white.opacity(0.18), in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        if let camText = state.cameraAlertText {
                            Text(camText)
                                .font(.caption.bold())
                                .foregroundStyle(.red)
                                .lineLimit(1)
                        }
                        Text(state.nextRoad)
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label(context.attributes.destinationName, systemImage: "flag.checkered")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        if state.etaMinutes > 0 {
                            Text("剩餘約 \(state.etaMinutes) 分")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.cyan)
                        } else {
                            Text(state.modeLabel)
                                .font(.caption2.bold())
                                .foregroundStyle(.green)
                        }
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: isStale ? "location.slash" : (hasCamera ? "camera.metering.spot" : state.maneuverSymbol))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(isStale ? Color.gray : (hasCamera ? Color.red : Color.cyan))
            } compactTrailing: {
                if isStale {
                    Text("已結束")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                } else if state.etaMinutes > 0 && state.distanceMeters > 0 {
                    Text(Self.formatDistance(state.distanceMeters))
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(isOverspeed ? .orange : .white)
                } else {
                    Text("\(state.speedKmh) km/h")
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(isOverspeed ? .orange : .cyan)
                }
            } minimal: {
                Image(systemName: isStale ? "location.slash" : (hasCamera ? "camera.metering.spot" : state.maneuverSymbol))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(isStale ? Color.gray : (hasCamera ? Color.red : Color.cyan))
            }
        }
    }

    static func formatDistance(_ meters: Int) -> String {
        if meters >= 1000 {
            return String(format: "%.1fkm", Double(meters) / 1000.0)
        }
        return "\(max(10, (meters / 10) * 10))m"
    }
}

private struct ShioriLockScreenLiveBanner: View {
    let destination: String
    let state: ShioriActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        let isOverspeed = !isStale && state.speedLimitKmh > 0 && state.speedKmh > state.speedLimitKmh
        let hasCamera = !isStale && (state.cameraAlertText != nil)

        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill((isStale ? Color.gray : (hasCamera ? Color.red : Color.cyan)).opacity(0.22))
                    .frame(width: 48, height: 48)
                Image(systemName: isStale ? "location.slash" : (hasCamera ? "camera.metering.spot" : state.maneuverSymbol))
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(isStale ? Color.gray : (hasCamera ? Color.red : Color.cyan))
            }

            VStack(alignment: .leading, spacing: 3) {
                if isStale {
                    Text("Shiori 導航已結束")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white.opacity(0.75))
                    Text("可左滑清除此即時動態")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                } else {
                    HStack(spacing: 6) {
                        if state.distanceMeters > 0 {
                            Text(ShioriLiveActivityWidget.formatDistance(state.distanceMeters))
                                .font(.headline.bold().monospacedDigit())
                                .foregroundStyle(.white)
                        }
                        Text(state.cameraAlertText ?? state.nextRoad)
                            .font(.subheadline.bold())
                            .foregroundStyle(hasCamera ? .red : .white)
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        Text(destination)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                        if state.etaMinutes > 0 {
                            Text("• 約 \(state.etaMinutes) 分鐘")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.cyan)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 2) {
                Text("\(state.speedKmh)")
                    .font(.system(size: 24, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(isOverspeed ? .orange : .white)
                if state.speedLimitKmh > 0 {
                    Text("限 \(state.speedLimitKmh)")
                        .font(.caption2.bold().monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((hasCamera && isOverspeed) ? Color.orange : Color.white.opacity(0.18), in: Capsule())
                        .foregroundStyle(.white)
                } else {
                    Text("km/h")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
