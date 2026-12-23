import SwiftUI
import ShioriMapCoreSwift

/// Item #5 Refinement: Tappable bottom road-status strip showing Current Road Name,
/// Fast/Slow/Elevated lane badge, Administrative District (`DB/search.sqlite`), and Nearest Doorplate (`鄰近 XX 號`).
/// Strictly verifies whether parallel fast/slow lanes or elevated/surface layers actually exist at the current location,
/// and opens a smooth inline Liquid Glass Wheel Picker when switchable lanes exist!
struct CurrentRoadFooterStripView: View {
    let nav: NavSessionController
    let theme: ThemeManager
    /// Req #115 (v1.0.63): When `true`, embeds seamlessly as the bottom footer band INSIDE the active navigation ETA card
    /// (without an extra outer glass pill), preserving parallel-lane switching, Emergency SOS long-press & Parked Finder triple-tap!
    var embeddedInBottomCard: Bool = false
    var compact: Bool = false
    var onLongPressEmergencyCard: (() -> Void)? = nil
    var onTripleTapParkedFinder: (() -> Void)? = nil

    @State private var showingWheelPicker: Bool = false
    @State private var pickerSelection: SHRoadLayerLock = .automatic
    @State private var showNoParallelToast: Bool = false
    @State private var toastDismissTask: Task<Void, Never>?

    private var laneBadgeColor: Color {
        switch nav.currentLaneLabel {
        case "快車道": return .cyan
        case "慢車道": return .mint
        case "快速道路": return .blue
        case "高架道路": return .orange
        case "隧道", "地下道": return .indigo
        default: return theme.routeGlowColor
        }
    }

    private struct LaneWheelEntry: Identifiable, Hashable {
        let lock: SHRoadLayerLock
        let displayTitle: String
        var id: SHRoadLayerLock { lock }
    }

    private var wheelEntries: [LaneWheelEntry] {
        var list: [LaneWheelEntry] = []
        var seenLocks: Set<SHRoadLayerLock> = []
        for opt in nav.availableParallelRoadOptions {
            if seenLocks.insert(opt.targetLock).inserted {
                let roadPrefix = opt.roadName.isEmpty ? "" : "\(opt.roadName) • "
                let suffix = opt.isCurrent ? theme.tr("（目前）", " (Current)") : ""
                let locLabel = SHAppLocalizer.laneLabel(opt.label, lang: theme.appLanguage)
                list.append(LaneWheelEntry(lock: opt.targetLock, displayTitle: "\(roadPrefix)\(locLabel)\(suffix)"))
            }
        }
        if nav.preferences.startLayer != .automatic || !list.isEmpty {
            list.append(LaneWheelEntry(lock: .automatic, displayTitle: theme.tr("智慧自動判別", "Smart Auto")))
        }
        return list
    }

    private var hasSwitchableParallelRoad: Bool {
        nav.availableParallelRoadOptions.count >= 2 || nav.preferences.startLayer != .automatic
    }

    var body: some View {
        VStack(spacing: 8) {
            if showNoParallelToast {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                    Text(theme.tr("此路段無平行高架或快慢車道可切換", "No parallel elevated or fast/slow lanes here"))
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    embeddedInBottomCard ? Color.primary.opacity(0.08) : Color.clear,
                    in: Capsule()
                )
                .modifier(ConditionalStandaloneCapsuleGlass(isEnabled: !embeddedInBottomCard, theme: theme, interactive: false))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if showingWheelPicker && !wheelEntries.isEmpty {
                VStack(spacing: 6) {
                    HStack {
                        Button(theme.tr("取消", "Cancel")) {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                                showingWheelPicker = false
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .shMinimumTouchTarget()

                        Spacer()

                        Text(theme.tr("滾動切換行駛車道", "Switch Road Layer"))
                            .font(.subheadline.weight(.bold))

                        Spacer()

                        Button(theme.tr("套用", "Apply")) {
                            let chosen = pickerSelection
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                                showingWheelPicker = false
                            }
                            Task { await nav.selectRoadLayerLock(chosen) }
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.blue)
                        .shMinimumTouchTarget()
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)

                    Picker("切換目標車道", selection: $pickerSelection) {
                        ForEach(wheelEntries) { entry in
                            Text(entry.displayTitle)
                                .font(.callout.weight(.semibold))
                                .tag(entry.lock)
                        }
                    }
                    .pickerStyle(.wheel)
                    .frame(height: compact ? 86 : 118)
                    .clipped()
                }
                .padding(.bottom, 6)
                .modifier(ConditionalStandalonePillGlass(isEnabled: !embeddedInBottomCard, theme: theme, cornerRadius: SHLayout.primaryCardRadius(compact: compact)))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            Button {
                if showingWheelPicker {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                        showingWheelPicker = false
                    }
                    return
                }
                Task {
                    await nav.refreshParallelRoadOptions()
                    if nav.availableParallelRoadOptions.count >= 2 || nav.preferences.startLayer != .automatic {
                        if let currentOpt = nav.availableParallelRoadOptions.first(where: { $0.isCurrent }) {
                            pickerSelection = currentOpt.targetLock
                        } else if let firstOpt = nav.availableParallelRoadOptions.first {
                            pickerSelection = firstOpt.targetLock
                        } else {
                            pickerSelection = .automatic
                        }
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            showNoParallelToast = false
                            showingWheelPicker = true
                        }
                    } else {
                        triggerNoParallelToast()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if !nav.currentRouteNumber.isEmpty {
                        routeShieldBadge(nav.currentRouteNumber)
                    } else {
                        Image(systemName: "road.lanes")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if !nav.currentAdminDistrict.isEmpty {
                            Text(nav.currentAdminDistrict)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }

                    Text(nav.currentRoadName.isEmpty ? theme.tr("定位道路中...", "Locating road...") : nav.currentRoadName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .allowsTightening(true)

                    if !nav.currentLaneLabel.isEmpty {
                        let badgePt = max(SHLayout.minReadableFontPt, 11 * theme.hudFontScale(compact: compact))
                        Text(SHAppLocalizer.laneLabel(nav.currentLaneLabel, lang: theme.appLanguage))
                            .font(.system(size: min(14.5, badgePt), weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(laneBadgeColor.opacity(0.18), in: Capsule())
                            .foregroundStyle(laneBadgeColor)
                            .fixedSize()
                    }

                    if nav.preferences.startLayer != .automatic {
                        Image(systemName: "lock.fill")
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .bold))
                            .foregroundStyle(.secondary)
                    }

                    if !nav.currentNearbyDoorplate.isEmpty {
                        Text("•")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(nav.currentNearbyDoorplate)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                    }

                    if !nav.currentRouteNumber.isEmpty,
                       let rightBadge = routeDirectionAndMileageText {
                        Text("•")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(rightBadge)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .fixedSize()
                    }

                    if hasSwitchableParallelRoad {
                        Image(systemName: showingWheelPicker ? "chevron.down" : "chevron.up.chevron.down")
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, compact ? 12 : (embeddedInBottomCard ? 16 : 14))
                .padding(.vertical, compact ? 7 : (embeddedInBottomCard ? 10 : 9))
                .frame(maxWidth: embeddedInBottomCard ? .infinity : nil, minHeight: compact ? 38 : SHLayout.minTouchTarget)
                .background(embeddedInBottomCard ? Color.primary.opacity(0.05) : Color.clear)
                .overlay(alignment: .top) {
                    if embeddedInBottomCard {
                        Rectangle()
                            .fill(Color.primary.opacity(0.10))
                            .frame(height: 0.5)
                    }
                }
                .contentShape(Rectangle())
                .modifier(ConditionalStandaloneCapsuleGlass(isEnabled: !embeddedInBottomCard, theme: theme, interactive: true))
            }
            .buttonStyle(.plain)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.65).onEnded { _ in
                    onLongPressEmergencyCard?()
                }
            )
            .simultaneousGesture(
                TapGesture(count: 3).onEnded {
                    onTripleTapParkedFinder?()
                }
            )
        }
    }

    private var routeDirectionAndMileageText: String? {
        var parts: [String] = []
        if !nav.currentRouteDirection.isEmpty {
            parts.append(SHAppLocalizer.directionLabel(nav.currentRouteDirection, lang: theme.appLanguage))
        }
        if let km = nav.currentRouteMileageKm {
            parts.append(String(format: "%.1fK", km))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    @ViewBuilder
    private func routeShieldBadge(_ number: String) -> some View {
        let bg: Color = {
            if number.hasPrefix("國道") { return Color.green }
            if number.hasPrefix("台") { return Color.red }
            return Color.indigo
        }()
        Text(number)
            .font(.system(size: min(14.5, max(SHLayout.minReadableFontPt, 11 * theme.hudFontScale(compact: compact))), weight: .black))
            .foregroundStyle(.white)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(bg, in: Capsule())
            .fixedSize()
    }

    private func triggerNoParallelToast() {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            showNoParallelToast = true
        }
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                showNoParallelToast = false
            }
        }
    }
}

private struct ConditionalStandalonePillGlass: ViewModifier {
    let isEnabled: Bool
    let theme: ThemeManager
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if isEnabled {
            content.shAppleMapsSheetGlass(theme, cornerRadius: cornerRadius)
        } else {
            content
        }
    }
}

private struct ConditionalStandaloneCapsuleGlass: ViewModifier {
    let isEnabled: Bool
    let theme: ThemeManager
    let interactive: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.shAppleMapsCapsuleGlass(theme, interactive: interactive)
        } else {
            content
        }
    }
}
