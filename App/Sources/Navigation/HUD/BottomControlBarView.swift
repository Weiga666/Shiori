import SwiftUI
import UIKit
import ShioriMapCoreSwift

/// Req #109 (v1.0.61), #114 & #115 (v1.0.63): Authentic iOS 26 Apple Maps Floating 3-Column Liquid Glass Navigation Card.
/// - Interactive top grabber pill: drag UP (or tap) to expand route actions & simulation controls; drag DOWN to collapse!
/// - Displays Arrival Clock Time (`15:49 抵達`), Remaining Minutes (`23 分`), and Distance (`8.2 km`) in equal-width columns.
/// - Integrates `CurrentRoadFooterStripView` cleanly at the very bottom of the same concentric `30pt` glass card!
struct BottomNavigationControlBarView: View {
    let nav: NavSessionController
    let theme: ThemeManager
    @Binding var isExpanded: Bool
    var compact: Bool = false
    var ultraCompact: Bool = false
    let onOpenWaypoints: () -> Void
    let onUserInteraction: () -> Void
    var onLongPressRoadFooter: (() -> Void)? = nil
    var onTripleTapRoadFooter: (() -> Void)? = nil
    var onWheelPickerVisibilityChanged: ((Bool) -> Void)? = nil

    @State private var liveDragDelta: CGFloat = 0

    private func arrivalTimeText(now: Date) -> String {
        let etaDate = now.addingTimeInterval(max(60.0, nav.remainingDurationSeconds))
        return etaDate.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits))
    }

    private var remainingTimePair: (value: String, unit: String) {
        let totalMins = max(1, Int((nav.remainingDurationSeconds / 60.0).rounded()))
        if totalMins >= 60 {
            let hrs = totalMins / 60
            let mins = totalMins % 60
            return (String(format: "%d:%02d", hrs, mins), theme.tr("時:分", "hr", "時間"))
        }
        return ("\(totalMins)", theme.tr("分", "min", "分"))
    }

    private var remainingDistancePair: (value: String, unit: String) {
        let m = max(0.0, nav.remainingDistanceMeters)
        if m >= 10_000.0 {
            return ("\(Int((m / 1000.0).rounded()))", "km")
        }
        if m >= 1000.0 {
            return (String(format: "%.1f", m / 1000.0), "km")
        }
        return ("\(max(10, Int((m / 10.0).rounded() * 10)))", "m")
    }

    private func bottomVerticalDragGesture() -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .onChanged { value in
                guard Swift.abs(value.translation.height) > Swift.abs(value.translation.width) * 0.7 else { return }
                let raw = value.translation.height
                if isExpanded {
                    liveDragDelta = max(-14, min(36, raw * 0.35))
                } else {
                    liveDragDelta = max(-36, min(14, raw * 0.35))
                }
            }
            .onEnded { value in
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    liveDragDelta = 0
                    if !isExpanded && (value.translation.height < -22 || value.predictedEndTranslation.height < -44) {
                        isExpanded = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onUserInteraction()
                    } else if isExpanded && (value.translation.height > 22 || value.predictedEndTranslation.height > 44) {
                        isExpanded = false
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onUserInteraction()
                    }
                }
            }
    }

    var body: some View {
        let timePair = remainingTimePair
        let distPair = remainingDistancePair

        VStack(spacing: 0) {
            // Iconic Apple Maps top centered grabber pill + 3-Column Metrics (drag UP to expand, drag DOWN / tap to toggle)
            VStack(spacing: 0) {
                Capsule()
                    .fill(Color.primary.opacity(0.28))
                    .frame(width: compact ? 34 : 38, height: 4)
                    .padding(.top, ultraCompact ? 4 : (compact ? 5 : 8))
                    .padding(.bottom, ultraCompact ? 3 : (compact ? 5 : 10))

                // Iconic 3-Column Metrics Row: Arrival | Minutes | Distance
                HStack(spacing: 0) {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        metricColumn(
                            value: arrivalTimeText(now: context.date),
                            label: theme.tr("抵達", "arrival", "到着")
                        )
                    }
                    metricColumn(
                        value: timePair.value,
                        label: timePair.unit
                    )
                    metricColumn(
                        value: distPair.value,
                        label: distPair.unit
                    )
                }
                .padding(.horizontal, compact ? 8 : 12)
                .padding(.bottom, ultraCompact ? 5 : (compact ? 6 : 11))
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    isExpanded.toggle()
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onUserInteraction()
            }
            .highPriorityGesture(bottomVerticalDragGesture())
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(theme.tr("展開或收合導航資訊", "Toggle navigation details", "ナビ詳細を切り替え"))

            // Expandable Compact Action Strip (all buttons preserved cleanly!)
            if isExpanded {
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 0.5)
                    .padding(.horizontal, 16)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(nav.destinationName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if !nav.waypoints.isEmpty {
                            Text(theme.tr(
                                "含 \(nav.waypoints.count) 中途點",
                                "\(nav.waypoints.count) stop(s)",
                                "経由地 \(nav.waypoints.count)件"
                            ))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if nav.isDeveloperDebugMode {
                        Button(action: onOpenWaypoints) {
                            Image(systemName: "plus")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.primary)
                                .frame(width: 34, height: 34)
                                .background(Color.primary.opacity(0.10), in: Circle())
                                .shMinimumTouchTarget()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("編輯停靠點與順序", "Edit Stops", "経由地を編集"))

                        if nav.isSimulating {
                            // Bug #93 (v1.0.27): Live HUD menu to adjust BOTH simulated km/h speed & time multiplier mid-drive!
                            Menu {
                                Section(theme.tr("模擬車速 (km/h)", "Sim Speed (km/h)")) {
                                    Button {
                                        nav.setSimulationCustomSpeed(enabled: false)
                                    } label: {
                                        Label(theme.tr("自動依道路速限", "Auto Road Speed"), systemImage: nav.simulationUseCustomSpeed ? "speedometer" : "checkmark")
                                    }
                                    ForEach([40.0, 60.0, 80.0, 100.0, 120.0], id: \.self) { spd in
                                        let selected = nav.simulationUseCustomSpeed && Swift.abs(nav.simulationCustomSpeedKmh - spd) < 2.5
                                        Button {
                                            nav.setSimulationCustomSpeed(enabled: true, kmh: spd)
                                        } label: {
                                            Label("\(Int(spd)) km/h", systemImage: selected ? "checkmark" : "gauge.medium")
                                        }
                                    }
                                }
                                Section(theme.tr("時間倍速", "Time Speed")) {
                                    ForEach([0.5, 1.0, 2.0, 3.0], id: \.self) { mul in
                                        let label = (mul == 0.5) ? "0.5x" : "\(Int(mul))x"
                                        let selected = Swift.abs(nav.simulationSpeedMultiplier - mul) < 0.1
                                        Button {
                                            nav.setSimulationSpeedMultiplier(mul)
                                        } label: {
                                            Label(label, systemImage: selected ? "checkmark" : "forward.fill")
                                        }
                                    }
                                }
                            } label: {
                                let mulStr = (nav.simulationSpeedMultiplier < 0.8)
                                    ? "0.5x"
                                    : "\(Int(nav.simulationSpeedMultiplier.rounded()))x"
                                let spdStr = nav.simulationUseCustomSpeed ? " \(Int(nav.simulationCustomSpeedKmh.rounded()))" : ""
                                Text("\(mulStr)\(spdStr)")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(Color.primary.opacity(0.10), in: Capsule())
                                    .shMinimumTouchTarget(minWidth: 44, minHeight: SHLayout.minTouchTarget)
                            }

                            Button {
                                nav.stopSimulation(restoreRealLocation: true, playEndPrompt: true)
                            } label: {
                                Text(theme.tr("停止模擬", "Stop Sim"))
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, compact ? 8 : 10)
                                    .padding(.vertical, 7)
                                    .background(Color.primary.opacity(0.10), in: Capsule())
                                    .shMinimumTouchTarget(minWidth: 44, minHeight: SHLayout.minTouchTarget)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                nav.startSimulation(multiplier: 1.0)
                            } label: {
                                Text(theme.tr("模擬 1x", "Sim 1x"))
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, compact ? 8 : 10)
                                    .padding(.vertical, 7)
                                    .background(Color.primary.opacity(0.10), in: Capsule())
                                    .shMinimumTouchTarget(minWidth: 44, minHeight: SHLayout.minTouchTarget)
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        // Req #112 (v1.0.62): Clean crystal capsule opening the live-map draggable Stop Editor!
                        let btnScale: CGFloat = theme.hudControlScale(compact: compact)
                        Button(action: onOpenWaypoints) {
                            HStack(spacing: 5) {
                                Image(systemName: nav.waypoints.isEmpty ? "plus" : "list.bullet")
                                    .font(.system(size: 12 * btnScale, weight: .bold))
                                Text(nav.waypoints.isEmpty
                                     ? theme.tr("停靠點", "Stops", "経由地")
                                     : theme.tr("停靠點 (\(nav.waypoints.count))", "Stops (\(nav.waypoints.count))", "経由 (\(nav.waypoints.count))"))
                                    .font(.system(size: (compact ? 12.5 : 14) * btnScale, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, compact ? 10 : 14)
                            .frame(minHeight: max(SHLayout.minTouchTarget, 44 * btnScale))
                            .background(Color.primary.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    // Req #119 (v1.0.65): Larger, glove-friendly End Navigation button for effortless one-tap dismissal!
                    let endScale: CGFloat = theme.hudControlScale(compact: compact)
                    Button {
                        nav.stopSession()
                    } label: {
                        Text(theme.tr("結束", "End", "終了"))
                            .font(.system(size: (compact ? 14.5 : 16.5) * endScale, weight: .bold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(.white)
                            .frame(minWidth: (compact ? 64 : 88) * endScale, minHeight: max(SHLayout.minTouchTarget, 44 * endScale))
                            .padding(.horizontal, compact ? 10 : 14)
                            .background(Color.red.opacity(0.90), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, compact ? 12 : 16)
                .padding(.vertical, compact ? 7 : 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Req #115 (v1.0.63): Road Name, District, Lane Badge & Doorplate integrated at the very bottom of this card!
            CurrentRoadFooterStripView(
                nav: nav,
                theme: theme,
                embeddedInBottomCard: true,
                compact: compact,
                ultraCompact: ultraCompact,
                onLongPressEmergencyCard: onLongPressRoadFooter,
                onTripleTapParkedFinder: onTripleTapRoadFooter,
                onWheelPickerVisibilityChanged: onWheelPickerVisibilityChanged
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: SHLayout.primaryCardRadius(compact: compact), style: .continuous))
        .shAppleMapsSheetGlass(theme, cornerRadius: SHLayout.primaryCardRadius(compact: compact))
        .offset(y: liveDragDelta * 0.28)
        .animation(.spring(response: 0.34, dampingFraction: 0.85), value: isExpanded)
    }

    private func metricColumn(value: String, label: String) -> some View {
        let fontScale = theme.hudFontScale(compact: compact)
        let effectiveNumSize = ultraCompact
            ? 19
            : min(compact ? 25 : 34, 24 * (compact ? 0.78 : 1.0) * fontScale)
        return VStack(spacing: ultraCompact ? 0 : (compact ? 1 : 2)) {
            Text(value)
                .font(.system(size: effectiveNumSize, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(label)
                .font((compact || ultraCompact) ? .caption2.weight(.medium) : .caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}
