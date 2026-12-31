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
    var ultraCompact: Bool = false
    var onLongPressEmergencyCard: (() -> Void)? = nil
    var onTripleTapParkedFinder: (() -> Void)? = nil
    var onWheelPickerVisibilityChanged: ((Bool) -> Void)? = nil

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

    private var displayAdminDistrict: String {
        let raw = nav.currentAdminDistrict
        guard (compact || ultraCompact), raw.count >= 5 else { return raw }
        // In compact landscape sidebar, abbreviate "台南市安南區" -> "安南區" so the primary road name never truncates!
        for suffix in ["市", "縣"] {
            if let range = raw.range(of: suffix), range.upperBound < raw.endIndex {
                let tail = String(raw[range.upperBound...])
                if tail.count >= 2 { return tail }
            }
        }
        return raw
    }

    private var shouldShowDoorplateInStrip: Bool {
        guard !nav.currentNearbyDoorplate.isEmpty else { return false }
        // In compact landscape navigation sidebar or ultra-short outer displays, omit low-priority doorplate
        // when a lane/route badge is also shown so the road name and lane pill stay 100% legible.
        if (compact || ultraCompact) && embeddedInBottomCard && (!nav.currentLaneLabel.isEmpty || !nav.currentRouteNumber.isEmpty) {
            return false
        }
        return true
    }

    private static func isTaiwanExpresswayBadge(_ number: String) -> Bool {
        let norm = number.replacingOccurrences(of: "臺", with: "台")
        guard norm.hasPrefix("台") else { return false }
        if norm.hasPrefix("台2己") { return true }
        let after = norm.dropFirst()
        var digits = ""
        for ch in after {
            if ch.isASCII && ch.isNumber { digits.append(ch) } else { break }
        }
        if let n = Int(digits), n >= 61 && n <= 88 {
            return true
        }
        return false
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
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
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

            HStack(spacing: 6) {
                    if !nav.currentRouteNumber.isEmpty {
                        routeShieldBadge(nav.currentRouteNumber)
                    } else {
                        Image(systemName: "road.lanes")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if !displayAdminDistrict.isEmpty {
                            Text(displayAdminDistrict)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .layoutPriority(0.6)
                        }
                    }

                    Text(nav.currentRoadName.isEmpty ? theme.tr("定位道路中...", "Locating road...") : nav.currentRoadName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.80)
                        .allowsTightening(true)
                        .layoutPriority(2.0)

                    if !nav.currentLaneLabel.isEmpty {
                        let badgePt = max(SHLayout.minReadableFontPt, 11 * theme.hudFontScale(compact: compact))
                        Text(SHAppLocalizer.laneLabel(nav.currentLaneLabel, lang: theme.appLanguage))
                            .font(.system(size: min(14.5, badgePt), weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(laneBadgeColor.opacity(0.18), in: Capsule())
                            .foregroundStyle(laneBadgeColor)
                            .fixedSize()
                            .layoutPriority(1.5)
                    }

                    if nav.preferences.startLayer != .automatic {
                        Image(systemName: "lock.fill")
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .bold))
                            .foregroundStyle(.secondary)
                    }

                    if shouldShowDoorplateInStrip {
                        Text("•")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(nav.currentNearbyDoorplate)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .layoutPriority(0.2)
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
                .padding(.vertical, (embeddedInBottomCard && ultraCompact) ? 4 : (compact ? 7 : (embeddedInBottomCard ? 10 : 9)))
                .frame(maxWidth: embeddedInBottomCard ? .infinity : nil, minHeight: (embeddedInBottomCard && ultraCompact) ? 30 : SHLayout.minTouchTarget)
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
                .accessibilityAddTraits(.isButton)
                .gesture(
                    TapGesture(count: 3)
                        .onEnded {
                            onTripleTapParkedFinder?()
                        }
                        .exclusively(before: TapGesture(count: 1).onEnded {
                            handleSingleTapRoadStrip()
                        })
                )
                .highPriorityGesture(
                    LongPressGesture(minimumDuration: 0.65).onEnded { _ in
                        onLongPressEmergencyCard?()
                    }
                )
        }
        .onChange(of: showingWheelPicker) { _, isShown in
            onWheelPickerVisibilityChanged?(isShown)
        }
        .onDisappear {
            if showingWheelPicker {
                onWheelPickerVisibilityChanged?(false)
            }
        }
    }

    private func handleSingleTapRoadStrip() {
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
            if Self.isTaiwanExpresswayBadge(number) { return Color.red }
            if number.hasPrefix("台") || number.hasPrefix("臺") { return Color.blue }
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
