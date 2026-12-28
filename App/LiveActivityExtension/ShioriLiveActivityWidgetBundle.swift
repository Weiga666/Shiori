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
            let isCruiseMode = Self.isCruiseMode(state: state, isStale: isStale)
            let cruiseSpeedColor = Self.cruiseSpeedTint(isOverspeed: isOverspeed, hasCamera: hasCamera)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Image(systemName: isStale ? "location.slash" : (hasCamera ? "camera.metering.spot" : (isCruiseMode ? "speedometer" : state.maneuverSymbol)))
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(isStale ? Color.gray : (hasCamera ? Color.red : Color.cyan))
                        if !isStale && state.distanceMeters > 0 {
                            Text(Self.formatDistance(state.distanceMeters))
                                .font(.headline.monospacedDigit().bold())
                                .foregroundStyle(.white)
                                .contentTransition(.numericText())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(state.speedKmh)")
                                .font(.title2.bold().monospacedDigit())
                                .foregroundStyle(isOverspeed ? .orange : .white)
                                .contentTransition(.numericText())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text("km/h")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if !isStale && state.speedLimitKmh > 0 {
                            Text("限速 \(state.speedLimitKmh)")
                                .font(.caption2.bold().monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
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
                        if isStale {
                            Text("Shiori 導航已結束")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        } else {
                            if let camText = state.cameraAlertText {
                                Text(camText)
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 1.5)
                                    .background(Color.red, in: Capsule())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            Text(state.nextRoad)
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label(context.attributes.destinationName, systemImage: "flag.checkered")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Spacer()
                        if isStale {
                            Text("可左滑清除")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        } else if state.etaMinutes > 0 {
                            Text("剩餘約 \(state.etaMinutes) 分")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.cyan)
                                .contentTransition(.numericText())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        } else {
                            Text(state.modeLabel)
                                .font(.caption2.bold())
                                .foregroundStyle(.green)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                if isCruiseMode {
                    Text("\(state.speedKmh)")
                        .font(.system(size: Self.cruiseSpeedFontSize(speedKmh: state.speedKmh), weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(cruiseSpeedColor)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                } else {
                    Image(systemName: isStale ? "location.slash" : (hasCamera ? "camera.metering.spot" : state.maneuverSymbol))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(isStale ? Color.gray : (hasCamera ? Color.red : Color.cyan))
                }
            } compactTrailing: {
                if isStale {
                    Text("已結束")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else if isCruiseMode {
                    if hasCamera && state.distanceMeters > 0 {
                        Text(Self.formatDistance(state.distanceMeters))
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(.red)
                            .contentTransition(.numericText())
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    } else if state.speedLimitKmh > 0 {
                        Text("限\(state.speedLimitKmh)")
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(isOverspeed ? .orange : .white.opacity(0.88))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    } else {
                        Text("km/h")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                } else if state.etaMinutes > 0 && state.distanceMeters > 0 {
                    Text(Self.formatDistance(state.distanceMeters))
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(isOverspeed ? .orange : .white)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text("\(state.speedKmh)")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(isOverspeed ? .orange : .cyan)
                            .contentTransition(.numericText())
                        if state.speedKmh < 100 {
                            Text("km/h")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                }
            } minimal: {
                if isCruiseMode {
                    Text("\(state.speedKmh)")
                        .font(.system(size: Self.cruiseSpeedFontSize(speedKmh: state.speedKmh), weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(cruiseSpeedColor)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                } else {
                    Image(systemName: isStale ? "location.slash" : (hasCamera ? "camera.metering.spot" : state.maneuverSymbol))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(isStale ? Color.gray : (hasCamera ? Color.red : Color.cyan))
                }
            }
            .keylineTint(isStale ? .gray : (hasCamera ? .red : (isOverspeed ? .orange : .cyan)))
        }
    }

    static func isCruiseMode(state: ShioriActivityAttributes.ContentState, isStale: Bool) -> Bool {
        !isStale && state.etaMinutes <= 0 && state.maneuverSymbol == "shield.checkered"
    }

    static func cruiseSpeedFontSize(speedKmh: Int) -> CGFloat {
        speedKmh >= 100 ? 12 : 14
    }

    static func cruiseSpeedTint(isOverspeed: Bool, hasCamera: Bool) -> Color {
        if isOverspeed { return .orange }
        if hasCamera { return .red }
        return .cyan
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
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("可左滑清除此即時動態")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                    if let camText = state.cameraAlertText {
                        Text(camText)
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.red, in: Capsule())
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    HStack(spacing: 6) {
                        if state.distanceMeters > 0 {
                            Text(ShioriLiveActivityWidget.formatDistance(state.distanceMeters))
                                .font(.headline.bold().monospacedDigit())
                                .foregroundStyle(.white)
                                .contentTransition(.numericText())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        Text(state.nextRoad)
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    HStack(spacing: 8) {
                        Text(destination)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        if state.etaMinutes > 0 {
                            Text("• 約 \(state.etaMinutes) 分鐘")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.cyan)
                                .contentTransition(.numericText())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 2) {
                Text("\(state.speedKmh)")
                    .font(.system(size: 24, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(isOverspeed ? .orange : .white)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if state.speedLimitKmh > 0 {
                    Text("限 \(state.speedLimitKmh)")
                        .font(.caption2.bold().monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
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
        .accessibilityElement(children: .combine)
        .accessibilityLabel(bannerAccessibilitySummary)
    }

    private var bannerAccessibilitySummary: String {
        if isStale {
            return "Shiori 導航已結束，可左滑清除此即時動態"
        }
        var parts: [String] = []
        if let camText = state.cameraAlertText {
            parts.append(camText)
        }
        if state.distanceMeters > 0 {
            parts.append("\(ShioriLiveActivityWidget.formatDistance(state.distanceMeters)) \(state.nextRoad)")
        } else if !state.nextRoad.isEmpty {
            parts.append(state.nextRoad)
        }
        if !destination.isEmpty {
            parts.append("目的地 \(destination)")
        }
        if state.etaMinutes > 0 {
            parts.append("剩餘約 \(state.etaMinutes) 分鐘")
        }
        parts.append("時速 \(state.speedKmh) 公里")
        if state.speedLimitKmh > 0 {
            parts.append("速限 \(state.speedLimitKmh)")
        }
        return parts.joined(separator: "，")
    }
}
