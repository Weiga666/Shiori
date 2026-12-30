import SwiftUI
import UIKit
import ShioriMapCoreSwift

/// Adaptive high-contrast foreground palette for `TopUnifiedNavAndSpeedBannerCard` and all child rows.
/// - Light Glacier White frosted glass (`isDarkText == true`): deep slate ink `#0F172A` / `#334155` / `#0284C7` accents.
/// - Dark / Tunnel mode OR Red Overspeed Alert (`isDarkText == false`): crisp `.white` / `.yellow` high-contrast foreground.
public struct TopBannerPalette: Sendable, Equatable {
    public let isDarkText: Bool
    public let isRedOverspeed: Bool

    public init(isDarkText: Bool, isRedOverspeed: Bool = false) {
        self.isDarkText = isDarkText
        self.isRedOverspeed = isRedOverspeed
    }

    public static func resolve(effectiveDarkMapMode: Bool, isRedOverspeed: Bool) -> TopBannerPalette {
        let useDarkSurface = effectiveDarkMapMode || isRedOverspeed
        return TopBannerPalette(isDarkText: !useDarkSurface, isRedOverspeed: isRedOverspeed)
    }

    public var usesLightForeground: Bool { !isDarkText }
    public var primaryTextHex: String { isDarkText ? "#0F172A" : "#FFFFFF" }

    public var primaryText: Color { isDarkText ? Color(hex: "#0F172A") : .white }
    public var primaryIcon: Color { isDarkText ? Color(hex: "#0F172A") : .white }
    public var roadNameText: Color { isDarkText ? Color(hex: "#1E293B") : Color.white.opacity(0.90) }
    public var secondaryText: Color { isDarkText ? Color(hex: "#334155") : Color.white.opacity(0.84) }
    public var mutedText: Color { isDarkText ? Color(hex: "#475569") : Color.white.opacity(0.76) }
    public var subtleDot: Color { isDarkText ? Color(hex: "#64748B") : Color.white.opacity(0.45) }

    public var verticalDivider: Color { isDarkText ? Color.black.opacity(0.12) : Color.white.opacity(0.18) }
    public var cruiseVerticalDivider: Color { isDarkText ? Color.black.opacity(0.12) : Color.white.opacity(0.14) }
    public var horizontalDivider: Color { isDarkText ? Color.black.opacity(0.10) : Color.white.opacity(0.12) }
    public var lowerTierFill: Color { isDarkText ? Color.black.opacity(0.045) : Color.white.opacity(0.08) }
    public var lowerTierTopBorder: Color { isDarkText ? Color.black.opacity(0.10) : Color.white.opacity(0.10) }
    public var grabberHandle: Color { isDarkText ? Color.black.opacity(0.24) : Color.white.opacity(0.50) }

    public var badgePillBackground: Color { isDarkText ? Color.black.opacity(0.08) : Color.white.opacity(0.22) }
    public var tunnelIconBackground: Color { isDarkText ? Color.black.opacity(0.08) : Color.white.opacity(0.16) }
    public var expandedRowBackground: Color { isDarkText ? Color.black.opacity(0.055) : Color.white.opacity(0.06) }
    public var expandedRowIconCircle: Color { isDarkText ? Color.black.opacity(0.075) : Color.white.opacity(0.11) }
    public var expandedArriveColor: Color { isDarkText ? Color(hex: "#15803D") : Color.green }

    public var recommendedLaneTint: Color { isDarkText ? Color(hex: "#0F172A") : .white }
    public var inactiveLaneTint: Color { isDarkText ? Color.black.opacity(0.24) : Color.white.opacity(0.32) }
    public var recommendedLaneBoxFill: Color { isDarkText ? Color(hex: "#0284C7").opacity(0.18) : Color.white.opacity(0.18) }
    public var recommendedLaneBoxStroke: Color { isDarkText ? Color(hex: "#0284C7").opacity(0.45) : Color.clear }
    public var inactiveLaneBoxFill: Color { isDarkText ? Color.black.opacity(0.05) : Color.white.opacity(0.05) }
    public var cruiseLaneTint: Color { isDarkText ? Color(hex: "#0F172A") : Color.white.opacity(0.92) }
    public var cruiseLaneBoxFill: Color { isDarkText ? Color.black.opacity(0.06) : Color.white.opacity(0.14) }

    public var tunnelInnerAccent: Color { isDarkText ? Color(hex: "#0E7490") : .cyan }
    public var tunnelMiddleAccent: Color { isDarkText ? Color(hex: "#0F766E") : .teal }
    public var tunnelOuterAccent: Color { isDarkText ? Color(hex: "#15803D") : .green }
    public var tunnelWarningAccent: Color { isDarkText ? Color(hex: "#C2410C") : .orange }
    public var tunnelBalancedText: Color { isDarkText ? Color(hex: "#475569") : Color.white.opacity(0.75) }
    public var tunnelSlowRed: Color { isDarkText ? Color(hex: "#DC2626") : .red }
    public var tunnelModerateOrange: Color { isDarkText ? Color(hex: "#C2410C") : .orange }
    public var tunnelNeutralBadgeFill: Color { isDarkText ? Color.black.opacity(0.06) : Color.white.opacity(0.08) }

    public var weatherRainTint: Color { isDarkText ? Color(hex: "#0369A1") : Color(red: 0.44, green: 0.84, blue: 1.0) }
    public var weatherRainTextTint: Color { isDarkText ? Color(hex: "#0369A1") : Color(red: 0.56, green: 0.88, blue: 1.0) }
    public var weatherSunTint: Color { isDarkText ? Color(hex: "#B45309") : Color(red: 1.0, green: 0.85, blue: 0.30) }
    public var weatherCloudSunTint: Color { isDarkText ? Color(hex: "#B45309") : Color(red: 1.0, green: 0.88, blue: 0.54) }
    public var weatherMoonTint: Color { isDarkText ? Color(hex: "#334155") : Color(red: 0.78, green: 0.88, blue: 1.0) }
    public var weatherDefaultIconTint: Color { isDarkText ? Color(hex: "#334155") : Color.white.opacity(0.84) }

    public var speedNormalColor: Color { isDarkText ? Color(hex: "#0F172A") : .white }
    public var speedGraceOverspeedColor: Color { isDarkText ? Color(hex: "#B45309") : .yellow }
    public var speedOverGraceColor: Color { isDarkText ? Color(hex: "#C2410C") : .orange }
    public var speedUnitColor: Color {
        isDarkText ? Color(hex: "#475569") : Color.white.opacity(isRedOverspeed ? 0.90 : 0.76)
    }

    public var sectionAvgNormalColor: Color { isDarkText ? Color(hex: "#15803D") : .green }
    public var sectionAvgWarningColor: Color { isDarkText ? Color(hex: "#B45309") : .yellow }
    public var sectionAvgDangerColor: Color { isDarkText ? Color(hex: "#C2410C") : .orange }
    public var sectionRecNormalColor: Color { isDarkText ? Color(hex: "#0369A1") : .cyan }
    public var sectionRecSlowWarningColor: Color { isDarkText ? Color(hex: "#B45309") : .yellow }
    public var sectionRecSlowDangerColor: Color { isDarkText ? Color(hex: "#DC2626") : .red }
    public var sectionSlashColor: Color { isDarkText ? Color(hex: "#64748B") : Color.white.opacity(0.68) }

    public var cameraNormalIconColor: Color { isDarkText ? Color(hex: "#B45309") : .yellow }
    public var cameraNormalIconBg: Color { isDarkText ? Color(hex: "#D97706").opacity(0.16) : Color.yellow.opacity(0.18) }
    public var cameraOverspeedIconColor: Color { isDarkText ? Color(hex: "#DC2626") : .white }
    public var cameraOverspeedIconBg: Color { isDarkText ? Color(hex: "#DC2626").opacity(0.16) : Color.white.opacity(0.22) }
    public var cameraOverspeedDistColor: Color { isDarkText ? Color(hex: "#DC2626") : .yellow }

    public var sectionTimerIconColor: Color { isDarkText ? Color(hex: "#6D28D9") : Color(red: 0.78, green: 0.56, blue: 1.0) }
    public var sectionTimerIconBg: Color { isDarkText ? Color(hex: "#7C3AED").opacity(0.14) : Color.purple.opacity(0.26) }
    public var signpostBorderColor: Color { isDarkText ? Color.black.opacity(0.14) : Color.white.opacity(0.42) }
}

/// Req #109 (v1.0.61), #114 & #116 (v1.0.63) + Bug #24 & Audit #2 Granularly Isolated iOS 26 Apple Maps Frosted-Glass Top Banner:
/// - Upper primary tier: adaptive high-contrast maneuver arrow, distance, road name & observation-isolated speedometer cluster.
/// - Lower integrated translucent tier (within the same `28pt` continuous glass card): overhead signpost, monochrome
///   lane arrows, next-step "Then / 然後" preview WITH compact rightmost weather icon + rain `%`, active speed camera &
///   section speed status, interactive drag-down / tap handle opening upcoming turn-by-turn steps with per-step ETA weather!
/// - `TopUnifiedNavAndSpeedBannerCard` NEVER reads `nav.currentSpeedKmh` directly so high-frequency speed ticks only
///   invalidate `TopSpeedAndLimitClusterView` and `TopBannerOverspeedTintBackground`. It reads only the transition-gated
///   `nav.isTopBannerRedOverspeedActive` Bool (0 Hz during normal driving).
struct TopUnifiedNavAndSpeedBannerCard: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let compact: Bool
    @Binding var isStepsExpanded: Bool
    let onInspectEnforcement: ((SHEnforcementDetailItem) -> Void)?
    var onLongPressSpeedometer: (() -> Void)? = nil
    var onUserInteraction: (() -> Void)? = nil
    var onSelectStep: ((SHRouteStep) -> Void)? = nil
    var maxExpandedStepsHeight: CGFloat? = nil
    var ultraCompact: Bool = false
    var suppressNextStepForCompactBudget: Bool = false

    @State private var liveDragDelta: CGFloat = 0

    private var btnScale: CGFloat {
        theme.hudControlScale(compact: compact)
    }

    private func handleVerticalDragGesture() -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .onChanged { value in
                guard Swift.abs(value.translation.height) > Swift.abs(value.translation.width) * 0.7 else { return }
                let raw = value.translation.height
                if isStepsExpanded {
                    liveDragDelta = max(-36, min(16, raw * 0.35))
                } else {
                    liveDragDelta = max(-14, min(36, raw * 0.35))
                }
            }
            .onEnded { value in
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    liveDragDelta = 0
                    if !isStepsExpanded && (value.translation.height > 22 || value.predictedEndTranslation.height > 44) {
                        isStepsExpanded = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onUserInteraction?()
                    } else if isStepsExpanded && (value.translation.height < -22 || value.predictedEndTranslation.height < -44) {
                        isStepsExpanded = false
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onUserInteraction?()
                    }
                }
            }
    }

    var body: some View {
        let activeSectionZone = nav.activeSectionSpeedZone
        let isRedOverspeed = theme.enableOverspeedWarning && nav.isTopBannerRedOverspeedActive
        let palette = TopBannerPalette.resolve(
            effectiveDarkMapMode: theme.effectiveDarkMapMode,
            isRedOverspeed: isRedOverspeed
        )
        let hasActiveTurnGuidance = (nav.driveMode == .activeNavigation &&
            nav.activeRoute != nil &&
            nav.currentStepIndex < (nav.activeRoute?.steps.count ?? 0))

        if hasActiveTurnGuidance,
           let route = nav.activeRoute,
           nav.currentStepIndex < route.steps.count {
            let step = route.steps[nav.currentStepIndex]
            let nextEntry = route.nextActionableManeuverEntry(after: nav.currentStepIndex)
            let maxLaneDisplayMeters: Double = (step.roadFRC <= 1) ? 800.0 : 400.0
            let showLaneGuidance = (step.maneuver != .depart && step.maneuver != .arrive &&
                nav.distanceToNextManeuverMeters <= maxLaneDisplayMeters &&
                (!step.laneArrowMasks.isEmpty || step.recommendedLaneMask != 0))
            let hasSignpost = (step.signpostText?.isEmpty == false)
            // Apple HIG HUD Vertical Density Budget: prevent simultaneous signpost + lanes + section timer + 2 cameras
            // from eating half the driving viewport; show the 1 closest highest-priority camera when secondary rows are busy or in landscape.
            let maxVisibleCams = (compact || activeSectionZone != nil || (hasSignpost && showLaneGuidance)) ? 1 : 2
            let visibleCams = Array(nav.approachingCameras.prefix(maxVisibleCams))
            let activeCam = visibleCams.first
            let overspeedAlertCam = visibleCams.first(where: { $0.speedLimitKmh > 0 && $0.cameraType != .sectionStart }) ?? activeCam
            let tunnelAdvisory = theme.enableFreewayLaneSpeedAdvisory ? nav.freewayLaneSpeedAdvisory : nil
            let showTunnelLaneRow = (!isStepsExpanded && tunnelAdvisory != nil)
            let showNextStepRow = (!isStepsExpanded && !suppressNextStepForCompactBudget && !showTunnelLaneRow && nextEntry != nil && activeCam == nil && activeSectionZone == nil && !hasSignpost)
            let cornerRadius: CGFloat = SHLayout.primaryCardRadius(compact: compact)
            let innerHorizontalPad: CGFloat = ultraCompact ? 10 : (compact ? 12 : 16)
            let nestedRowRadius: CGFloat = SHLayout.concentricRadius(outer: cornerRadius, padding: innerHorizontalPad, minRadius: 10)
            let baseExpandedStepsHeight: CGFloat = maxExpandedStepsHeight ?? (compact ? 112 : 240)
            let resolvedExpandedStepsHeight: CGFloat = ultraCompact ? min(baseExpandedStepsHeight, 136) : baseExpandedStepsHeight

            VStack(spacing: 0) {
                // UPPER PRIMARY TIER — Adaptive High-Contrast Turn + Speedometer on Frosted Glass
                HStack(alignment: .center, spacing: ultraCompact ? 8 : (compact ? 10 : 12)) {
                    TopPrimaryManeuverHeaderView(
                        nav: nav,
                        theme: theme,
                        palette: palette,
                        step: step,
                        compact: compact,
                        btnScale: btnScale,
                        ultraCompact: ultraCompact
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Rectangle()
                        .fill(palette.verticalDivider)
                        .frame(width: 0.6, height: ultraCompact ? 36 : (compact ? 44 : 54))

                    TopSpeedAndLimitClusterView(
                        nav: nav,
                        theme: theme,
                        palette: palette,
                        compact: compact,
                        btnScale: btnScale,
                        overspeedAlertCam: overspeedAlertCam,
                        onInspectEnforcement: onInspectEnforcement,
                        onLongPressSpeedometer: onLongPressSpeedometer,
                        ultraCompact: ultraCompact
                    )
                }
                .padding(.horizontal, innerHorizontalPad)
                .padding(.top, ultraCompact ? 6 : (compact ? 8 : 13))
                .padding(.bottom, ultraCompact ? 5 : (compact ? 7 : 11))

                // LOWER SECONDARY TIER — Always present during active navigation with live drag-down/tap drawer!
                VStack(alignment: .leading, spacing: ultraCompact ? 4 : (compact ? 6 : 8)) {
                    if let spText = step.signpostText, !spText.isEmpty {
                        TopOverheadSignpostPill(
                            text: spText,
                            style: step.signpostBoardStyle,
                            palette: palette,
                            compact: compact,
                            fontScale: theme.hudFontScale(compact: compact),
                            cornerRadius: nestedRowRadius
                        )
                    }

                    if showLaneGuidance {
                        TopMonochromeLaneBarView(
                            step: step,
                            theme: theme,
                            palette: palette,
                            ultraCompact: ultraCompact
                        )
                    }

                    if showTunnelLaneRow, let advisory = tunnelAdvisory {
                        TopTunnelLaneSpeedInlineRow(
                            advisory: advisory,
                            theme: theme,
                            palette: palette,
                            compact: compact
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                isStepsExpanded = true
                            }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onUserInteraction?()
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(theme.tr("展開後續轉向步驟", "Expand upcoming steps", "今後の案内を展開"))
                        .transition(.opacity)
                    } else if showNextStepRow, let next = nextEntry {
                        TopNextManeuverPreviewRow(
                            nextStep: next.step,
                            weatherBadge: nav.predictedWeatherBadge(forStepAt: next.stepIndex),
                            theme: theme,
                            palette: palette,
                            compact: compact
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                isStepsExpanded = true
                            }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onUserInteraction?()
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(theme.tr("展開後續轉向步驟", "Expand upcoming steps", "今後の案内を展開"))
                    }

                    if let sectionZone = activeSectionZone {
                        TopSectionSpeedLeftTimerRow(
                            zone: sectionZone,
                            theme: theme,
                            palette: palette,
                            btnScale: btnScale,
                            onInspectEnforcement: onInspectEnforcement
                        )
                    }

                    ForEach(visibleCams) { cam in
                        TopCameraAlertRowView(
                            nav: nav,
                            theme: theme,
                            palette: palette,
                            cam: cam,
                            btnScale: btnScale,
                            onInspectEnforcement: onInspectEnforcement
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                    }

                    // Req #114, #116 & #80: Pulled-down upcoming maneuver steps with per-step weather & tap-to-focus map!
                    if isStepsExpanded {
                        let upcoming = route.upcomingActionableManeuverEntries(after: nav.currentStepIndex)
                        if !upcoming.isEmpty {
                            Rectangle()
                                .fill(palette.horizontalDivider)
                                .frame(height: 0.5)
                                .padding(.vertical, 2)

                            ScrollView(.vertical, showsIndicators: true) {
                                LazyVStack(spacing: 6) {
                                    ForEach(Array(upcoming.enumerated()), id: \.element.id) { offset, entry in
                                        Button {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                                                isStepsExpanded = false
                                            }
                                            onUserInteraction?()
                                            onSelectStep?(entry.step)
                                        } label: {
                                            TopExpandedManeuverStepRow(
                                                step: entry.step,
                                                stepNumber: offset + 1,
                                                isFocused: nav.focusedStepID == entry.step.id,
                                                weatherBadge: nav.predictedWeatherBadge(forStepAt: entry.stepIndex),
                                                theme: theme,
                                                palette: palette,
                                                compact: compact,
                                                cornerRadius: nestedRowRadius
                                            )
                                            .contentShape(RoundedRectangle(cornerRadius: nestedRowRadius, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .frame(maxHeight: resolvedExpandedStepsHeight)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }

                    // Interactive Apple Maps centered bottom grabber handle (full 44pt hit area on standard screens;
                    // slim 14pt visual pill on ultra-short outer displays while the whole lower tier stays tappable/draggable!)
                    HStack {
                        Spacer(minLength: 0)
                        Capsule()
                            .fill(palette.grabberHandle)
                            .frame(width: ultraCompact ? 34 : 38, height: 4)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, ultraCompact ? 2 : 0)
                    .padding(.bottom, ultraCompact ? 5 : 0)
                    .frame(minHeight: ultraCompact ? 14 : SHLayout.minTouchTarget)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            isStepsExpanded.toggle()
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onUserInteraction?()
                    }
                    .highPriorityGesture(handleVerticalDragGesture())
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(isStepsExpanded
                        ? theme.tr("收合後續轉向步驟", "Collapse upcoming steps", "今後の案内を折りたたむ")
                        : theme.tr("展開後續轉向步驟", "Expand upcoming steps", "今後の案内を展開"))
                }
                .padding(.horizontal, innerHorizontalPad)
                .padding(.top, ultraCompact ? 4 : (compact ? 5 : 8))
                .padding(.bottom, 0)
                .frame(maxWidth: .infinity, minHeight: ultraCompact ? 22 : 0, alignment: .leading)
                .background {
                    palette.lowerTierFill
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if ultraCompact {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                    isStepsExpanded.toggle()
                                }
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onUserInteraction?()
                            }
                        }
                }
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(palette.lowerTierTopBorder)
                        .frame(height: 0.5)
                }
                // Only attach drag-to-expand on the whole lower tier when collapsed so scrolling inside
                // the expanded upcoming-steps ScrollView NEVER accidentally triggers collapse!
                .simultaneousGesture(handleVerticalDragGesture(), including: isStepsExpanded ? .subviews : .all)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .background {
                TopBannerOverspeedTintBackground(
                    nav: nav,
                    theme: theme,
                    activeCam: visibleCams.first(where: { $0.speedLimitKmh > 0 && $0.cameraType != .sectionStart }) ?? activeCam,
                    activeSectionZone: activeSectionZone,
                    cornerRadius: cornerRadius
                )
            }
            .shAppleMapsTopBannerGlass(theme, cornerRadius: cornerRadius, forceDarkSurface: isRedOverspeed)
            .offset(y: liveDragDelta * 0.28)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: isStepsExpanded)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: activeCam?.id)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: activeSectionZone?.startCameraID)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: nav.freewayLaneSpeedAdvisory)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: nav.driveMode)
        } else {
            // BROWSE / CRUISE MODE — Floating Frosted Glass Speed, Cruise Lane & Enforcement Cluster
            let cruiseMaxCams = (compact || activeSectionZone != nil) ? 1 : 2
            let visibleCams = Array(nav.approachingCameras.prefix(cruiseMaxCams))
            let activeCam = visibleCams.first
            let cruiseOverspeedCam = visibleCams.first(where: { $0.speedLimitKmh > 0 && $0.cameraType != .sectionStart }) ?? activeCam
            let cruiseRadius: CGFloat = SHLayout.primaryCardRadius(compact: compact)
            let cruiseLaneArrows = nav.currentFreeDriveLaneArrows
            let cruiseTunnelAdvisory = theme.enableFreewayLaneSpeedAdvisory ? nav.freewayLaneSpeedAdvisory : nil
            let hasCruiseLeftContent = activeCam != nil || activeSectionZone != nil || cruiseTunnelAdvisory != nil || !cruiseLaneArrows.isEmpty
            HStack(alignment: .center, spacing: compact ? 10 : 12) {
                if hasCruiseLeftContent {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(visibleCams) { cam in
                            TopCameraAlertRowView(
                                nav: nav,
                                theme: theme,
                                palette: palette,
                                cam: cam,
                                btnScale: btnScale,
                                onInspectEnforcement: onInspectEnforcement
                            )
                            .transition(.opacity)
                        }
                        if let sectionZone = activeSectionZone {
                            TopSectionSpeedLeftTimerRow(
                                zone: sectionZone,
                                theme: theme,
                                palette: palette,
                                btnScale: btnScale,
                                onInspectEnforcement: onInspectEnforcement
                            )
                            .transition(.opacity)
                        }
                        if let advisory = cruiseTunnelAdvisory {
                            TopTunnelLaneSpeedInlineRow(
                                advisory: advisory,
                                theme: theme,
                                palette: palette,
                                compact: true
                            )
                            .transition(.opacity)
                        }
                        if !cruiseLaneArrows.isEmpty {
                            TopCruiseLaneArrowsRow(
                                laneArrowMasks: cruiseLaneArrows,
                                theme: theme,
                                palette: palette,
                                compact: compact
                            )
                            .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    let leftRowCount = visibleCams.count + (activeSectionZone != nil ? 1 : 0) + (cruiseTunnelAdvisory != nil ? 1 : 0) + (!cruiseLaneArrows.isEmpty ? 1 : 0)
                    Rectangle()
                        .fill(palette.cruiseVerticalDivider)
                        .frame(width: 0.6, height: (leftRowCount >= 2 || activeSectionZone != nil ? 64 : 42) * btnScale)
                }

                TopSpeedAndLimitClusterView(
                    nav: nav,
                    theme: theme,
                    palette: palette,
                    compact: compact,
                    btnScale: btnScale,
                    overspeedAlertCam: cruiseOverspeedCam,
                    onInspectEnforcement: onInspectEnforcement,
                    onLongPressSpeedometer: onLongPressSpeedometer,
                    ultraCompact: ultraCompact
                )
            }
            .frame(maxWidth: hasCruiseLeftContent ? .infinity : nil, alignment: .trailing)
            .padding(.horizontal, compact ? 12 : 15)
            .padding(.vertical, ultraCompact ? 6 : (compact ? 9 : 11))
            .background {
                TopBannerOverspeedTintBackground(
                    nav: nav,
                    theme: theme,
                    activeCam: visibleCams.first(where: { $0.speedLimitKmh > 0 && $0.cameraType != .sectionStart }) ?? activeCam,
                    activeSectionZone: activeSectionZone,
                    cornerRadius: cruiseRadius
                )
            }
            .shAppleMapsTopBannerGlass(theme, cornerRadius: cruiseRadius, forceDarkSurface: isRedOverspeed)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: activeCam?.id)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: activeSectionZone?.startCameraID)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: nav.freewayLaneSpeedAdvisory)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: cruiseLaneArrows)
        }
    }
}

/// Audit #2 (v1.0.25) & Req #6 (v3.2.0): Tiny background-only observer that turns the banner red ONLY when
/// within the unified `TTA <= 10.0s` overspeed lead distance (`overspeedAlertLeadDistanceMeters`):
/// 1. Approaching an ordinary speed-enforced camera (not a section-start gate) above `limit + tolerance`, OR
/// 2. Approaching the END gate of an active Section Speed zone while average speed still exceeds `limit + tolerance`.
private struct TopBannerOverspeedTintBackground: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let activeCam: SHSpeedCameraAlert?
    let activeSectionZone: SHSectionSpeedZoneState?
    let cornerRadius: CGFloat

    var body: some View {
        let tol = theme.overspeedToleranceKmh
        let roundedSpeed = Int(nav.currentSpeedKmh.rounded())
        let overspeedLeadDist = NavSessionController.overspeedAlertLeadDistanceMeters(
            speedKmh: nav.currentSpeedKmh,
            leadSeconds: 10.0
        )
        let ordinaryCamOverspeed: Bool = {
            guard theme.enableOverspeedWarning,
                  let cam = activeCam,
                  cam.cameraType != .sectionStart,
                  cam.speedLimitKmh > 0,
                  cam.distanceMeters <= overspeedLeadDist else { return false }
            return roundedSpeed > (cam.speedLimitKmh + tol)
        }()
        let sectionExitOverspeed: Bool = {
            guard theme.enableOverspeedWarning,
                  let zone = activeSectionZone else { return false }
            return NavSessionController.shouldTriggerSectionEndOverspeedAlert(
                remainingMeters: zone.remainingMeters,
                traveledMeters: zone.traveledMeters,
                averageSpeedKmh: zone.averageSpeedKmh,
                speedLimitKmh: zone.speedLimitKmh,
                currentSpeedKmh: nav.currentSpeedKmh,
                toleranceKmh: tol,
                leadSeconds: 10.0
            )
        }()

        if (theme.enableOverspeedWarning && nav.isTopBannerRedOverspeedActive) || ordinaryCamOverspeed || sectionExitOverspeed {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.red.opacity(0.86))
        }
    }
}

/// Primary Apple Maps Maneuver Header (adaptive high-contrast arrow, distance & road name — zero speed dependency).
private struct TopPrimaryManeuverHeaderView: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let palette: TopBannerPalette
    let step: SHRouteStep
    let compact: Bool
    let btnScale: CGFloat
    var ultraCompact: Bool = false

    var body: some View {
        let fontScale = theme.hudFontScale(compact: compact)
        let effectiveDistSize = ultraCompact
            ? min(24, max(22, 22 * fontScale))
            : min(compact ? 29 : 36, 26 * (compact ? 0.85 : 1.0) * fontScale)
        let effectiveRoadSize = ultraCompact
            ? min(16, max(14.5, 15 * fontScale))
            : min(compact ? 19 : 24, 17 * (compact ? 0.86 : 1.0) * fontScale)
        let iconBoxSize = ultraCompact ? 34 : (compact ? 40 : 46) * btnScale
        HStack(alignment: .center, spacing: ultraCompact ? 8 : (compact ? 10 : 12)) {
            Image(systemName: step.maneuver.sfSymbolName)
                .font(.system(size: ultraCompact ? 23 : (compact ? 28 : 34) * btnScale, weight: .bold))
                .foregroundStyle(palette.primaryIcon)
                .frame(width: iconBoxSize, height: iconBoxSize)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(NavigationHUDView.formatDistance(nav.distanceToNextManeuverMeters))
                        .font(.system(size: effectiveDistSize, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    if step.maneuver == .twoStageLeftTurn {
                        Text(theme.tr("兩段式", "2-Stage"))
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.badgePillBackground, in: Capsule())
                            .foregroundStyle(palette.primaryText)
                    }
                    if nav.isDeadReckoningInTunnel {
                        Image(systemName: "waveform.path.ecg")
                            .font(.caption2.bold())
                            .foregroundStyle(palette.roadNameText)
                            .padding(4)
                            .background(palette.tunnelIconBackground, in: Circle())
                    }
                }

                Text(step.roadName.isEmpty ? theme.tr("繼續行駛", "Continue") : step.roadName)
                    .font(.system(size: effectiveRoadSize, weight: .semibold))
                    .foregroundStyle(palette.roadNameText)
                    .lineLimit(compact ? 1 : 2)
                    .minimumScaleFactor(0.76)
                    .allowsTightening(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Apple Maps-style lower-tier "Then / 然後" next-maneuver preview row with compact rightmost weather icon + `%` (Req #116).
private struct TopNextManeuverPreviewRow: View {
    let nextStep: SHRouteStep
    let weatherBadge: SHStepWeatherBadge?
    let theme: ThemeManager
    let palette: TopBannerPalette
    let compact: Bool

    private var fallbackActionLabel: String {
        if nextStep.voiceKey == "ramp_exit_right" { return theme.tr("靠右下匝道", "Exit ramp right", "右出口ランプへ") }
        if nextStep.voiceKey == "ramp_exit_left" { return theme.tr("靠左下匝道", "Exit ramp left", "左出口ランプへ") }
        switch nextStep.maneuver {
        case .turnLeft, .slightLeft, .sharpLeft: return theme.tr("左轉", "Turn left", "左折")
        case .turnRight, .slightRight, .sharpRight: return theme.tr("右轉", "Turn right", "右折")
        case .uTurn: return theme.tr("迴轉", "U-turn", "Uターン")
        case .enterRamp, .enterRampLeft: return theme.tr("進入匝道", "Enter ramp", "ランプへ")
        case .enterRoundabout: return theme.tr("進入圓環", "Roundabout", "ロータリー")
        case .arrive: return theme.tr("抵達目的地", "Destination", "目的地")
        default: return theme.tr("繼續行駛", "Continue", "直進")
        }
    }

    var body: some View {
        let fontScale = theme.hudFontScale(compact: compact)
        HStack(spacing: 10) {
            Image(systemName: nextStep.maneuver.sfSymbolName)
                .font(.system(size: (compact ? 15 : 17) * fontScale, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
                .frame(width: 24, alignment: .center)

            Text(theme.tr("然後", "Then", "その先"))
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.mutedText)

            Text(nextStep.roadName.isEmpty ? fallbackActionLabel : nextStep.roadName)
                .font(.system(size: min(compact ? 16 : 19, (compact ? 14 : 15) * fontScale), weight: .medium))
                .foregroundStyle(palette.roadNameText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Spacer(minLength: 6)

            if let badge = weatherBadge {
                TopStepCompactWeatherBadgeView(badge: badge, palette: palette)
            }
        }
    }
}

/// Inline tunnel per-lane live speed strip seamlessly integrated into the Top Banner's lower "Then / 然後" slot.
/// Appears strictly at P3 maneuver-preview distance (`D_preview(v)`) before VD-equipped freeway tunnels and
/// collapses immediately upon exiting the tunnel.
private struct TopTunnelLaneSpeedInlineRow: View {
    let advisory: SHFreewayLaneSpeedAdvisory
    let theme: ThemeManager
    let palette: TopBannerPalette
    let compact: Bool

    private var highlightTint: Color {
        if advisory.isInsideNoLaneChangeTunnel { return palette.tunnelWarningAccent }
        switch advisory.recommendedLane {
        case .inner: return palette.tunnelInnerAccent
        case .middle: return palette.tunnelMiddleAccent
        case .outer: return palette.tunnelOuterAccent
        case .balanced: return palette.tunnelBalancedText
        }
    }

    private func speedColor(_ kmh: Int?, isRecommended: Bool) -> Color {
        if isRecommended { return highlightTint }
        guard let v = kmh else { return palette.mutedText }
        if v < 40 { return palette.tunnelSlowRed }
        if v < 70 { return palette.tunnelModerateOrange }
        return palette.roadNameText
    }

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            Image(systemName: "road.lanes")
                .font(.system(size: compact ? 12 : 14, weight: .semibold))
                .foregroundStyle(highlightTint)
                .frame(width: compact ? 18 : 22, alignment: .center)

            Text(advisory.tunnelName)
                .font(.system(size: compact ? 12 : 13, weight: .semibold))
                .foregroundStyle(palette.roadNameText)
                .lineLimit(1)
                .minimumScaleFactor(0.78)

            HStack(spacing: 4) {
                laneBadge(
                    label: theme.tr("左", "L", "左"),
                    speed: advisory.innerSpeedKmh,
                    isRec: advisory.recommendedLane == .inner
                )
                if let mid = advisory.middleSpeedKmh {
                    laneBadge(
                        label: theme.tr("中", "M", "中"),
                        speed: mid,
                        isRec: advisory.recommendedLane == .middle
                    )
                }
                laneBadge(
                    label: theme.tr("右", "R", "右"),
                    speed: advisory.outerSpeedKmh,
                    isRec: advisory.recommendedLane == .outer
                )
            }

            Spacer(minLength: 4)

            Text(advisory.recommendationBadgeText(language: theme.appLanguage))
                .font(.system(size: SHLayout.minReadableFontPt, weight: .bold))
                .foregroundStyle(advisory.recommendedLane == .balanced && !advisory.isInsideNoLaneChangeTunnel ? palette.mutedText : highlightTint)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(highlightTint.opacity(palette.isDarkText ? 0.14 : 0.18), in: Capsule())
                .lineLimit(1)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func laneBadge(label: String, speed: Int?, isRec: Bool) -> some View {
        HStack(spacing: 2) {
            Text(label)
                .font(.system(size: SHLayout.minReadableFontPt, weight: isRec ? .bold : .medium))
                .foregroundStyle(isRec ? highlightTint : palette.mutedText)
            Text(speed.map { "\($0)" } ?? "--")
                .font(.system(size: compact ? 12 : 13, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(speedColor(speed, isRecommended: isRec))
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 2.5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isRec ? highlightTint.opacity(palette.isDarkText ? 0.15 : 0.20) : palette.tunnelNeutralBadgeFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isRec ? highlightTint.opacity(0.55) : Color.clear, lineWidth: 0.8)
        )
        .fixedSize()
    }
}

/// Req #114 & #116 (v1.0.63): Upcoming maneuver row inside the pulled-down top banner drawer,
/// showing maneuver arrow, road/action, leg distance, and rightmost compact weather icon + rain `%` (no text!).
private struct TopExpandedManeuverStepRow: View {
    let step: SHRouteStep
    let stepNumber: Int
    let isFocused: Bool
    let weatherBadge: SHStepWeatherBadge?
    let theme: ThemeManager
    let palette: TopBannerPalette
    let compact: Bool
    var cornerRadius: CGFloat = 12

    private var fallbackActionLabel: String {
        if step.voiceKey == "ramp_exit_right" { return theme.tr("靠右下匝道", "Exit ramp right", "右出口ランプへ") }
        if step.voiceKey == "ramp_exit_left" { return theme.tr("靠左下匝道", "Exit ramp left", "左出口ランプへ") }
        switch step.maneuver {
        case .turnLeft: return theme.tr("左轉", "Turn left", "左折")
        case .slightLeft: return theme.tr("靠左行駛", "Keep left", "左寄り")
        case .sharpLeft: return theme.tr("轉左後方", "Sharp left", "左後方へ")
        case .turnRight: return theme.tr("右轉", "Turn right", "右折")
        case .slightRight: return theme.tr("靠右行駛", "Keep right", "右寄り")
        case .sharpRight: return theme.tr("轉右後方", "Sharp right", "右後方へ")
        case .uTurn: return theme.tr("迴轉", "U-turn", "Uターン")
        case .twoStageLeftTurn: return theme.tr("兩段式左轉", "2-stage left", "二段階左折")
        case .enterRamp: return theme.tr("靠右上匝道", "Ramp right", "右ランプへ")
        case .enterRampLeft: return theme.tr("靠左上匝道", "Ramp left", "左ランプへ")
        case .enterRoundabout: return theme.tr("進入圓環", "Roundabout", "ロータリー")
        case .enterTunnel: return theme.tr("進入隧道", "Tunnel", "トンネル")
        case .arrive: return theme.tr("抵達目的地", "Arrive at destination", "目的地に到着")
        default: return theme.tr("繼續行駛", "Continue", "直進")
        }
    }

    var body: some View {
        let fontScale = theme.hudFontScale(compact: compact)
        HStack(spacing: 9) {
            Text("\(stepNumber)")
                .font(.system(size: SHLayout.minReadableFontPt, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(isFocused ? Color.white : palette.mutedText)
                .frame(minWidth: 20, minHeight: 20)
                .background(
                    isFocused ? Color.blue : palette.expandedRowIconCircle,
                    in: Circle()
                )

            Image(systemName: step.maneuver == .arrive ? "flag.checkered" : step.maneuver.sfSymbolName)
                .font(.system(size: (compact ? 13 : 15) * fontScale, weight: .semibold))
                .foregroundStyle(isFocused ? Color.white : (step.maneuver == .arrive ? palette.expandedArriveColor : palette.primaryIcon))
                .frame(width: 26, height: 26)
                .background(isFocused ? Color.blue : palette.expandedRowIconCircle, in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(step.roadName.isEmpty ? fallbackActionLabel : step.roadName)
                    .font(.system(size: min(compact ? 15 : 18, (compact ? 13 : 14) * fontScale), weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)

                HStack(spacing: 5) {
                    if step.distanceMeters > 0 {
                        Text(NavigationHUDView.formatDistance(step.distanceMeters))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                    }
                    if !step.roadName.isEmpty && step.maneuver != .straight {
                        Text(fallbackActionLabel)
                            .font(.caption2)
                            .foregroundStyle(palette.mutedText)
                            .lineLimit(1)
                    }
                    if step.hasTrafficLight {
                        Text(theme.tr("紅綠燈", "Signal", "信号"))
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                    }
                    if step.maneuver == .twoStageLeftTurn {
                        Text(theme.tr("待轉", "2-Stage", "二段階"))
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                    }
                    if step.isElevated {
                        Text(theme.tr("高架", "Elev", "高架"))
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                            .foregroundStyle(.cyan)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.cyan.opacity(0.16), in: Capsule())
                    }
                    if step.isTunnel {
                        Text(theme.tr("隧道", "Tunnel", "トンネル"))
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                            .foregroundStyle(.indigo)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.indigo.opacity(0.18), in: Capsule())
                    }
                }
            }

            Spacer(minLength: 6)

            if let badge = weatherBadge {
                TopStepCompactWeatherBadgeView(badge: badge, palette: palette)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(minHeight: SHLayout.minTouchTarget)
        .background(
            isFocused ? Color.blue.opacity(palette.isDarkText ? 0.14 : 0.24) : palette.expandedRowBackground,
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(isFocused ? Color.blue.opacity(0.88) : Color.clear, lineWidth: isFocused ? 1.5 : 0)
        )
    }
}

/// Req #116 (v1.0.63): Ultra-clean icon + `%` only weather indicator (zero text clutter).
private struct TopStepCompactWeatherBadgeView: View {
    let badge: SHStepWeatherBadge
    let palette: TopBannerPalette

    private var iconTint: Color {
        if badge.precipitationProbabilityPercent >= 45 ||
            badge.sfSymbolName.contains("rain") ||
            badge.sfSymbolName.contains("drizzle") {
            return palette.weatherRainTint
        }
        if badge.sfSymbolName == "sun.max.fill" {
            return palette.weatherSunTint
        }
        if badge.sfSymbolName == "cloud.sun.fill" {
            return palette.weatherCloudSunTint
        }
        if badge.sfSymbolName == "moon.stars.fill" || badge.sfSymbolName == "cloud.moon.fill" {
            return palette.weatherMoonTint
        }
        return palette.weatherDefaultIconTint
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: badge.sfSymbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(iconTint)
            Text("\(badge.precipitationProbabilityPercent)%")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(badge.precipitationProbabilityPercent >= 50 ? palette.weatherRainTextTint : palette.mutedText)
        }
        .fixedSize()
    }
}

/// Refined Taiwan Freeway Green / Expressway Blue Overhead Signpost Pill inside the lower tier.
private struct TopOverheadSignpostPill: View {
    let text: String
    let style: UInt8
    let palette: TopBannerPalette
    let compact: Bool
    var fontScale: CGFloat = 1.0
    var cornerRadius: CGFloat = 10

    var body: some View {
        let boardColor: Color = (style == 1)
            ? Color(red: 0.055, green: 0.365, blue: 0.220)   // Taiwan Freeway Green
            : Color(red: 0.095, green: 0.320, blue: 0.620)   // Expressway / Arterial Blue
        let fontSize: CGFloat = min(16.5, (compact ? 11.5 : 12.5) * fontScale)
        let customFont: Font = .system(size: fontSize, weight: .semibold)

        HStack(spacing: 5) {
            Image(systemName: "signpost.right.fill")
                .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                .foregroundStyle(.white.opacity(0.90))
            Text(text)
                .font(customFont)
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(boardColor.opacity(0.92), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(palette.signpostBorderColor, lineWidth: 0.7)
        )
    }
}

/// Monochrome Apple Maps-style per-lane guidance bar (adaptive high-contrast recommended lanes vs subtle dimmed inactive lanes).
private struct TopMonochromeLaneBarView: View {
    let step: SHRouteStep
    let theme: ThemeManager
    let palette: TopBannerPalette
    var ultraCompact: Bool = false

    var body: some View {
        let hint = SHAppLocalizer.laneGuidanceHint(
            laneCount: Int(step.laneCount),
            mask: step.recommendedLaneMask,
            lang: theme.appLanguage
        )
        if !step.laneArrowMasks.isEmpty {
            let masks = step.laneArrowMasks
            // Req #120 (v1.0.65): Slightly larger, clearer lane boxes & arrows for instant driving readability!
            let laneScale: CGFloat = ultraCompact ? 0.82 : min(1.22, max(0.88, theme.effectiveUiScale))
            let boxMinSize: CGFloat = (masks.count >= 7 ? 24 : (masks.count >= 5 ? 26 : 29)) * laneScale
            let singleArrowPt: CGFloat = (masks.count >= 7 ? 13.5 : 15.5) * laneScale
            let dualArrowPt: CGFloat = (masks.count >= 7 ? 11.0 : 12.5) * laneScale
            let tripleArrowPt: CGFloat = (masks.count >= 7 ? 9.5 : 11.0) * laneScale
            HStack(spacing: 8) {
                HStack(spacing: masks.count >= 7 ? 3 : 4.5) {
                    ForEach(Array(masks.enumerated()), id: \.offset) { idx, mask in
                        let isRec = (step.recommendedLaneMask & UInt8(1 << min(idx, 7))) != 0
                        let tint: Color = isRec ? palette.recommendedLaneTint : palette.inactiveLaneTint
                        SHLaneArrowSymbolView(
                            mask: mask,
                            tint: tint,
                            singleSize: singleArrowPt,
                            dualSize: dualArrowPt,
                            tripleSize: tripleArrowPt
                        )
                            .frame(minWidth: boxMinSize, minHeight: boxMinSize)
                            .padding(.horizontal, 3)
                            .background(
                                isRec ? palette.recommendedLaneBoxFill : palette.inactiveLaneBoxFill,
                                in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                    .strokeBorder(isRec ? palette.recommendedLaneBoxStroke : Color.clear, lineWidth: 0.8)
                            )
                    }
                }
                if let hint {
                    Text(hint)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let hint {
            Label(hint, systemImage: "road.lanes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
    }
}

/// Compact lane-arrow preview row displayed to the left of the speed limit during free-drive / cruise mode.
private struct TopCruiseLaneArrowsRow: View {
    let laneArrowMasks: [UInt16]
    let theme: ThemeManager
    let palette: TopBannerPalette
    let compact: Bool

    var body: some View {
        let count = laneArrowMasks.count
        let scale: CGFloat = (compact ? 0.88 : 1.0) * min(1.18, max(0.88, theme.effectiveUiScale))
        let boxSize: CGFloat = (count >= 7 ? 21 : (count >= 5 ? 23 : 26)) * scale
        let singlePt: CGFloat = (count >= 7 ? 11.5 : 13.5) * scale
        let dualPt: CGFloat = (count >= 7 ? 9.5 : 11.0) * scale
        let triplePt: CGFloat = (count >= 7 ? 8.5 : 9.5) * scale

        HStack(spacing: count >= 6 ? 2.5 : 4) {
            ForEach(Array(laneArrowMasks.enumerated()), id: \.offset) { _, mask in
                SHLaneArrowSymbolView(
                    mask: mask,
                    tint: palette.cruiseLaneTint,
                    singleSize: singlePt,
                    dualSize: dualPt,
                    tripleSize: triplePt
                )
                .frame(minWidth: boxSize, minHeight: boxSize)
                .padding(.horizontal, 2.5)
                .background(
                    palette.cruiseLaneBoxFill,
                    in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                )
            }
        }
    }
}

/// Shared monochrome per-lane arrow glyph renderer (supports straight, left, right, U-turn, and multi-direction combos).
struct SHLaneArrowSymbolView: View {
    let mask: UInt16
    let tint: Color
    let singleSize: CGFloat
    let dualSize: CGFloat
    let tripleSize: CGFloat

    var body: some View {
        let hasStraight = (mask & 0x02) != 0 || (mask & 0x40) != 0
        let hasRight = (mask & 0x08) != 0
        let hasLeft = (mask & 0x20) != 0
        let hasUTurn = (mask & 0x80) != 0

        if hasUTurn && hasLeft && hasStraight {
            HStack(spacing: -3) {
                Image(systemName: "arrow.uturn.down").font(.system(size: tripleSize, weight: .bold))
                Image(systemName: "arrow.turn.up.left").font(.system(size: tripleSize, weight: .bold))
                Image(systemName: "arrow.up").font(.system(size: tripleSize, weight: .bold))
            }
            .foregroundStyle(tint)
        } else if hasUTurn && hasLeft {
            HStack(spacing: -2.5) {
                Image(systemName: "arrow.uturn.down").font(.system(size: dualSize, weight: .bold))
                Image(systemName: "arrow.turn.up.left").font(.system(size: dualSize, weight: .bold))
            }
            .foregroundStyle(tint)
        } else if hasUTurn && hasStraight {
            HStack(spacing: -2.5) {
                Image(systemName: "arrow.uturn.down").font(.system(size: dualSize, weight: .bold))
                Image(systemName: "arrow.up").font(.system(size: dualSize, weight: .bold))
            }
            .foregroundStyle(tint)
        } else if hasUTurn {
            Image(systemName: "arrow.uturn.down")
                .font(.system(size: singleSize, weight: .bold))
                .foregroundStyle(tint)
        } else if hasLeft && hasStraight && hasRight {
            HStack(spacing: -3) {
                Image(systemName: "arrow.turn.up.left").font(.system(size: tripleSize, weight: .bold))
                Image(systemName: "arrow.up").font(.system(size: tripleSize, weight: .bold))
                Image(systemName: "arrow.turn.up.right").font(.system(size: tripleSize, weight: .bold))
            }
            .foregroundStyle(tint)
        } else if hasLeft && hasStraight {
            HStack(spacing: -2.5) {
                Image(systemName: "arrow.turn.up.left").font(.system(size: dualSize, weight: .bold))
                Image(systemName: "arrow.up").font(.system(size: dualSize, weight: .bold))
            }
            .foregroundStyle(tint)
        } else if hasStraight && hasRight {
            HStack(spacing: -2.5) {
                Image(systemName: "arrow.up").font(.system(size: dualSize, weight: .bold))
                Image(systemName: "arrow.turn.up.right").font(.system(size: dualSize, weight: .bold))
            }
            .foregroundStyle(tint)
        } else if hasLeft && hasRight {
            HStack(spacing: -2.5) {
                Image(systemName: "arrow.turn.up.left").font(.system(size: dualSize, weight: .bold))
                Image(systemName: "arrow.turn.up.right").font(.system(size: dualSize, weight: .bold))
            }
            .foregroundStyle(tint)
        } else if hasLeft {
            Image(systemName: "arrow.turn.up.left")
                .font(.system(size: singleSize, weight: .bold))
                .foregroundStyle(tint)
        } else if hasRight {
            Image(systemName: "arrow.turn.up.right")
                .font(.system(size: singleSize, weight: .bold))
                .foregroundStyle(tint)
        } else if hasStraight {
            Image(systemName: "arrow.up")
                .font(.system(size: singleSize, weight: .bold))
                .foregroundStyle(tint)
        } else {
            Image(systemName: "minus")
                .font(.system(size: dualSize, weight: .semibold))
                .foregroundStyle(tint.opacity(0.45))
        }
    }
}

/// Audit #2 (v1.0.25): Independently observed right-side Speed Limit + Live Speedometer + Section Speed Average cluster.
private struct TopSpeedAndLimitClusterView: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let palette: TopBannerPalette
    let compact: Bool
    let btnScale: CGFloat
    var overspeedAlertCam: SHSpeedCameraAlert? = nil
    let onInspectEnforcement: ((SHEnforcementDetailItem) -> Void)?
    let onLongPressSpeedometer: (() -> Void)?
    var ultraCompact: Bool = false

    private func isRedOverspeedBannerActive(roundedSpeed: Int, activeSectionZone: SHSectionSpeedZoneState?) -> Bool {
        guard theme.enableOverspeedWarning else { return false }
        let tol = theme.overspeedToleranceKmh
        let leadDist = NavSessionController.overspeedAlertLeadDistanceMeters(
            speedKmh: nav.currentSpeedKmh,
            leadSeconds: 10.0
        )
        if let cam = overspeedAlertCam,
           cam.cameraType != .sectionStart,
           cam.speedLimitKmh > 0,
           cam.distanceMeters <= leadDist,
           roundedSpeed > (cam.speedLimitKmh + tol) {
            return true
        }
        if let zone = activeSectionZone {
            return NavSessionController.shouldTriggerSectionEndOverspeedAlert(
                remainingMeters: zone.remainingMeters,
                traveledMeters: zone.traveledMeters,
                averageSpeedKmh: zone.averageSpeedKmh,
                speedLimitKmh: zone.speedLimitKmh,
                currentSpeedKmh: nav.currentSpeedKmh,
                toleranceKmh: tol,
                leadSeconds: 10.0
            )
        }
        return false
    }

    var body: some View {
        let roundedSpeed = Int(nav.currentSpeedKmh.rounded())
        let activeSectionZone = nav.activeSectionSpeedZone
        let effectiveLimit = nav.displaySpeedLimitKmh
        let tol = theme.overspeedToleranceKmh
        let redBannerActive = palette.isRedOverspeed || isRedOverspeedBannerActive(roundedSpeed: roundedSpeed, activeSectionZone: activeSectionZone)
        let activePalette = redBannerActive
            ? TopBannerPalette.resolve(effectiveDarkMapMode: theme.effectiveDarkMapMode, isRedOverspeed: true)
            : palette
        let isOverGrace = theme.enableOverspeedWarning && effectiveLimit > 0 && roundedSpeed > (effectiveLimit + tol)
        let isWithinGraceOverspeed = theme.enableOverspeedWarning && effectiveLimit > 0 && roundedSpeed > effectiveLimit && !isOverGrace
        // v3.4.0 P1 + v3.5.7 Fix: NEVER draw dark/orange/red digits on a red overspeed alert banner — always switch to crisp pure white/yellow!
        let speedTextColor: Color = {
            if redBannerActive { return .white }
            if isOverGrace { return activePalette.speedOverGraceColor }
            if isWithinGraceOverspeed { return activePalette.speedGraceOverspeedColor }
            return activePalette.speedNormalColor
        }()
        let fontScale = theme.hudFontScale(compact: compact)
        let scaledSpeedPt = ultraCompact
            ? min(27, max(22, 24 * fontScale))
            : min(compact ? 33 : 42, 30 * (compact ? 0.84 : 1.0) * max(fontScale, btnScale))
        let scaledLimitPt = ultraCompact
            ? min(17, max(14, 15.5 * fontScale))
            : min(compact ? 20 : 25, 18 * (compact ? 0.84 : 1.0) * max(fontScale, btnScale))
        let limitDiameter: CGFloat = ultraCompact ? 32 : (compact ? 36 : 42) * btnScale

        VStack(alignment: .trailing, spacing: ultraCompact ? 3 : (compact ? 5 : 7)) {
            HStack(spacing: ultraCompact ? 5 : (compact ? 7 : 9)) {
                if effectiveLimit > 0 {
                    Text("\(effectiveLimit)")
                        .font(.system(size: scaledLimitPt, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.black)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                        .padding(.horizontal, 2)
                        .frame(width: limitDiameter, height: limitDiameter)
                        .background(Circle().fill(.white))
                        .overlay(Circle().strokeBorder(Color.red.opacity(0.92), lineWidth: ultraCompact ? 3.0 : 3.6))
                }

                VStack(alignment: .center, spacing: -1) {
                    Text("\(roundedSpeed)")
                        .font(.system(size: scaledSpeedPt, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(speedTextColor)
                        .shadow(color: redBannerActive ? Color.black.opacity(0.35) : .clear, radius: 2, y: 1)
                    Text("km/h")
                        .font(.system(size: SHLayout.minReadableFontPt, weight: .medium))
                        .foregroundStyle(activePalette.speedUnitColor)
                }
                .frame(minWidth: max(SHLayout.minTouchTarget, (compact ? 44 : 52) * btnScale), minHeight: ultraCompact ? 34 : SHLayout.minTouchTarget)
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.65) {
                    onLongPressSpeedometer?()
                }
            }

            if let sectionZone = activeSectionZone {
                sectionSpeedRightLimitsRow(zone: sectionZone, redBannerActive: redBannerActive, activePalette: activePalette)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func sectionSpeedRightLimitsRow(
        zone: SHSectionSpeedZoneState,
        redBannerActive: Bool,
        activePalette: TopBannerPalette
    ) -> some View {
        let roundedAvg = Int(zone.averageSpeedKmh.rounded())
        let isOverGrace = theme.enableOverspeedWarning && zone.speedLimitKmh > 0 && roundedAvg > (zone.speedLimitKmh + theme.overspeedToleranceKmh)
        let isOverLimit = theme.enableOverspeedWarning && zone.speedLimitKmh > 0 && roundedAvg > zone.speedLimitKmh && !isOverGrace
        let avgColor: Color = {
            if redBannerActive { return .yellow }
            if isOverGrace { return activePalette.sectionAvgDangerColor }
            if isOverLimit { return activePalette.sectionAvgWarningColor }
            return activePalette.sectionAvgNormalColor
        }()

        Button {
            onInspectEnforcement?(SHEnforcementDetailItem(
                cameraID: zone.startCameraID,
                cameraType: .sectionStart,
                speedLimitKmh: zone.speedLimitKmh,
                sectionLengthMeters: zone.zoneLengthMeters,
                roadName: zone.roadName,
                distanceMeters: zone.remainingMeters,
                coordinate: zone.coordinate
            ))
        } label: {
            HStack(spacing: compact ? 6 : 8) {
                if zone.speedLimitKmh > 0 {
                    Text("\(zone.speedLimitKmh)")
                        .font(.system(size: (compact ? 12 : 14) * btnScale, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.black)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                        .padding(.horizontal, 2)
                        .frame(width: (compact ? 28 : 32) * btnScale, height: (compact ? 28 : 32) * btnScale)
                        .background(Circle().fill(.white))
                        .overlay(Circle().strokeBorder(Color.purple, lineWidth: 3.0))
                } else {
                    Image(systemName: "timer")
                        .font(.system(size: 13 * btnScale, weight: .semibold))
                        .foregroundStyle(redBannerActive ? .white : activePalette.sectionTimerIconColor)
                }

                VStack(alignment: .center, spacing: 0) {
                    let graceLimit = zone.speedLimitKmh + theme.overspeedToleranceKmh
                    if let recExact = zone.recommendedExactSpeedKmh ?? (zone.speedLimitKmh > 0 ? graceLimit : nil) {
                        let recColor: Color = {
                            if redBannerActive { return .white }
                            if zone.speedLimitKmh > 0 && recExact < zone.speedLimitKmh {
                                return isOverGrace ? activePalette.sectionRecSlowDangerColor : activePalette.sectionAvgDangerColor
                            }
                            if zone.speedLimitKmh > 0 && recExact < graceLimit {
                                return activePalette.sectionRecSlowWarningColor
                            }
                            return activePalette.sectionRecNormalColor
                        }()
                        HStack(spacing: 1) {
                            Text("\(roundedAvg)").foregroundStyle(avgColor)
                            Text("/").foregroundStyle(activePalette.sectionSlashColor)
                            Text("\(recExact)").foregroundStyle(recColor)
                        }
                        .font(.system(size: (compact ? 15 : 18) * btnScale, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                        Text(theme.tr("均速/建議", "Avg / Rec"))
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .medium))
                            .foregroundStyle(activePalette.speedUnitColor)
                    } else {
                        Text("\(roundedAvg)")
                            .font(.system(size: (compact ? 18 : 22) * btnScale, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(avgColor)
                        Text(theme.tr("均速", "Avg"))
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .medium))
                            .foregroundStyle(activePalette.speedUnitColor)
                    }
                }
                .frame(minWidth: (compact ? 50 : 62) * btnScale)
            }
            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.tr(
            "區間測速均速 \(roundedAvg) 公里，點擊檢視執法詳情",
            "Section average speed \(roundedAvg) km/h, tap for enforcement details",
            "区間平均速度 \(roundedAvg) km/h、タップで取締り詳細を表示"
        ))
    }
}

private struct TopCameraAlertRowView: View {
    let nav: NavSessionController
    let theme: ThemeManager
    let palette: TopBannerPalette
    let cam: SHSpeedCameraAlert
    let btnScale: CGFloat
    let onInspectEnforcement: ((SHEnforcementDetailItem) -> Void)?

    private func cameraSymbol(for type: SHCameraType) -> String {
        switch type {
        case .sectionStart, .sectionEnd: return "gauge.with.dots.needle.67percent"
        case .redLightSpeed, .aiEnforcement: return "exclamationmark.triangle.fill"
        default: return "camera.metering.spot"
        }
    }

    var body: some View {
        let roundedSpeed = Int(nav.currentSpeedKmh.rounded())
        let isCamOverspeed = theme.enableOverspeedWarning &&
            cam.cameraType != .sectionStart &&
            cam.speedLimitKmh > 0 &&
            roundedSpeed > (cam.speedLimitKmh + theme.overspeedToleranceKmh)
        let aiViolationItems: [String] = (cam.cameraType == .aiEnforcement) ? cam.enforcementItems : []

        Button {
            let item = SHEnforcementDetailItem(
                cameraID: cam.id,
                cameraType: cam.cameraType,
                speedLimitKmh: cam.speedLimitKmh,
                sectionLengthMeters: cam.sectionLengthMeters,
                roadName: cam.roadName,
                distanceMeters: cam.distanceMeters,
                coordinate: cam.coordinate,
                enforcementTags: cam.enforcementTags,
                enforcementTagCount: cam.enforcementTagCount,
                enforcementLabel: cam.enforcementLabel
            )
            onInspectEnforcement?(item)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Image(systemName: cameraSymbol(for: cam.cameraType))
                        .font(.system(size: 14 * btnScale, weight: .semibold))
                        .foregroundStyle(isCamOverspeed ? palette.cameraOverspeedIconColor : palette.cameraNormalIconColor)
                        .frame(width: 24 * btnScale, height: 24 * btnScale)
                        .background(
                            (isCamOverspeed ? palette.cameraOverspeedIconBg : palette.cameraNormalIconBg),
                            in: Circle()
                        )

                    HStack(spacing: 6) {
                        Text(cam.localizedTypeLabel(theme.appLanguage))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text("\(max(10, Int((cam.distanceMeters / 10.0).rounded() * 10)))m")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(isCamOverspeed ? palette.cameraOverspeedDistColor : palette.roadNameText)
                        if cam.speedLimitKmh > 0 {
                            Text(theme.tr("• 限\(cam.speedLimitKmh)", "• \(cam.speedLimitKmh)", "• 制限\(cam.speedLimitKmh)"))
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }

                if !aiViolationItems.isEmpty {
                    SHEnforcementViolationIconRow(
                        items: aiViolationItems,
                        size: 22 * btnScale,
                        maxVisible: 6
                    )
                    .padding(.leading, 32 * btnScale)
                }
            }
            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.tr(
            "\(cam.localizedTypeLabel(theme.appLanguage)) 距離 \(max(10, Int((cam.distanceMeters / 10.0).rounded() * 10))) 公尺，點擊檢視執法詳情",
            "\(cam.localizedTypeLabel(theme.appLanguage)) in \(max(10, Int((cam.distanceMeters / 10.0).rounded() * 10))) meters, tap for details",
            "\(cam.localizedTypeLabel(theme.appLanguage)) \(max(10, Int((cam.distanceMeters / 10.0).rounded() * 10))) メートル先、タップで詳細表示"
        ))
    }
}

private struct TopSectionSpeedLeftTimerRow: View {
    let zone: SHSectionSpeedZoneState
    let theme: ThemeManager
    let palette: TopBannerPalette
    let btnScale: CGFloat
    let onInspectEnforcement: ((SHEnforcementDetailItem) -> Void)?

    var body: some View {
        let elapsedSec = max(0, Int(zone.elapsedSeconds.rounded()))
        let timeStr = String(format: "%d:%02d", elapsedSec / 60, elapsedSec % 60)

        Button {
            onInspectEnforcement?(SHEnforcementDetailItem(
                cameraID: zone.startCameraID,
                cameraType: .sectionStart,
                speedLimitKmh: zone.speedLimitKmh,
                sectionLengthMeters: zone.zoneLengthMeters,
                roadName: zone.roadName,
                distanceMeters: zone.remainingMeters,
                coordinate: zone.coordinate
            ))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "timer")
                    .font(.system(size: 12 * btnScale, weight: .semibold))
                    .foregroundStyle(palette.isRedOverspeed ? Color.white : palette.sectionTimerIconColor)
                    .frame(width: 22 * btnScale, height: 22 * btnScale)
                    .background(palette.isRedOverspeed ? Color.white.opacity(0.22) : palette.sectionTimerIconBg, in: Circle())

                Text(timeStr)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(palette.primaryText)
                Text("•")
                    .font(.caption2)
                    .foregroundStyle(palette.subtleDot)
                Text(theme.tr(
                    "餘 \(NavigationHUDView.formatDistance(zone.remainingMeters))",
                    "\(NavigationHUDView.formatDistance(zone.remainingMeters)) left",
                    "残り \(NavigationHUDView.formatDistance(zone.remainingMeters))"
                ))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
            }
            .lineLimit(1)
            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.tr(
            "區間測速計時 \(timeStr)，剩餘 \(NavigationHUDView.formatDistance(zone.remainingMeters))，點擊檢視執法詳情",
            "Section speed timer \(timeStr), \(NavigationHUDView.formatDistance(zone.remainingMeters)) remaining, tap for enforcement details",
            "区間速度計測 \(timeStr)、残り \(NavigationHUDView.formatDistance(zone.remainingMeters))、タップで取締り詳細を表示"
        ))
    }
}
