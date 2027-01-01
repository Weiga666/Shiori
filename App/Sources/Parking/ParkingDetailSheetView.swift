import SwiftUI
import CoreLocation
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

/// Authentic iOS 26 Liquid Glass Parking Facility Detail Sheet.
/// Displays 3-vehicle capacities (Car / Heavy Motorcycle 3-tier friendliness / Scooter),
/// live zero-key municipal availability, fee/hours/height clearance warnings, paired entrance routing,
/// and 1-tap Navigate or Add-as-Waypoint actions.
public struct ParkingDetailSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    public let lot: SHParkingLotItem
    public let vehicleMode: SHVehicleMode
    public let vehicleHeightMeters: Double
    public let theme: ThemeManager
    public let initialAvailability: SHParkingAvailabilitySnapshot?
    public let liveService: SHParkingLiveAvailabilityService
    public var nav: NavSessionController? = nil
    public var mapVault: ShioriMapVault? = nil
    public var reportService: SHFeedbackReportService? = nil
    public let showsBackButton: Bool
    public let onBack: (() -> Void)?
    public let onNavigateToLot: ((SHParkingLotItem) -> Void)?
    public let onAddAsWaypoint: ((SHParkingLotItem) -> Void)?

    @State private var availability: SHParkingAvailabilitySnapshot?
    @State private var isLoadingLive: Bool = false
    @State private var copiedAddressToast: Bool = false
    @State private var copyToastTask: Task<Void, Never>?
    @State private var showTagReportOptions: Bool = false
    @State private var tagReportOutcome: SHFeedbackSubmissionOutcome?

    private var hasHeightWarning: Bool {
        lot.exceedsHeightLimit(vehicleHeightMeters: vehicleHeightMeters)
    }

    private var accentColor: Color {
        switch vehicleMode {
        case .car:
            return .blue
        case .bigBike:
            return lot.heavyMotoTier == .cautionMechanical ? .orange : .green
        case .scooter:
            return .purple
        }
    }

    public init(
        lot: SHParkingLotItem,
        vehicleMode: SHVehicleMode = .car,
        vehicleHeightMeters: Double = 0.0,
        theme: ThemeManager,
        initialAvailability: SHParkingAvailabilitySnapshot? = nil,
        liveService: SHParkingLiveAvailabilityService = .shared,
        nav: NavSessionController? = nil,
        mapVault: ShioriMapVault? = nil,
        reportService: SHFeedbackReportService? = nil,
        showsBackButton: Bool = false,
        onBack: (() -> Void)? = nil,
        onNavigateToLot: ((SHParkingLotItem) -> Void)? = nil,
        onAddAsWaypoint: ((SHParkingLotItem) -> Void)? = nil
    ) {
        self.lot = lot
        self.vehicleMode = vehicleMode
        self.vehicleHeightMeters = vehicleHeightMeters
        self.theme = theme
        self.initialAvailability = initialAvailability
        self.liveService = liveService
        self.nav = nav
        self.mapVault = mapVault
        self.reportService = reportService
        self.showsBackButton = showsBackButton
        self.onBack = onBack
        self.onNavigateToLot = onNavigateToLot
        self.onAddAsWaypoint = onAddAsWaypoint
        self._availability = State(initialValue: initialAvailability)
    }

    public var body: some View {
        let isCompactHeight = (verticalSizeClass == .compact)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: isCompactHeight ? 10 : 14) {
                    headerBannerCard

                    if hasHeightWarning {
                        heightClearanceWarningBanner
                    }

                    if vehicleMode == .bigBike || lot.heavyMotoTier == .dedicated || lot.isMechanical {
                        heavyMotoGuidanceCard
                    }

                    liveAvailabilityCard(compact: isCompactHeight)

                    threeVehicleCapacityCard(compact: isCompactHeight)

                    facilityInfoCard

                    if let reportService {
                        parkingTagReportCard(reportService: reportService)
                    }
                }
                .padding(isCompactHeight ? 12 : 16)
            }
            #if canImport(UIKit)
            .background(Color(uiColor: .systemGroupedBackground))
            #endif
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if onNavigateToLot != nil || onAddAsWaypoint != nil {
                    actionButtonsSection(compact: isCompactHeight)
                        .padding(.horizontal, isCompactHeight ? 12 : 16)
                        .padding(.top, isCompactHeight ? 6 : 10)
                        .padding(.bottom, isCompactHeight ? 8 : 12)
                        .background(.ultraThinMaterial)
                        .overlay(alignment: .top) {
                            Divider()
                        }
                }
            }
            .navigationTitle(theme.tr("停車場詳情", "Parking Details", "駐車場詳細"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsBackButton || onBack != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            if let onBack {
                                onBack()
                            } else {
                                dismiss()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                    .font(.subheadline.weight(.semibold))
                                Text(theme.tr("返回", "Back", "戻る"))
                            }
                        }
                        .accessibilityLabel(theme.tr("返回上一頁", "Back to Previous Page", "前の画面に戻る"))
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(theme.tr("關閉", "Close", "閉じる")) {
                            dismiss()
                        }
                        .bold()
                    }
                }
            }
            .overlay(alignment: .top) {
                if copiedAddressToast {
                    Text(theme.tr("已複製地址", "Address copied", "住所をコピーしました"))
                        .font(.caption.bold())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .shAppleMapsCapsuleGlass(theme)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
        .task(id: lot.id) {
            await refreshLiveAvailability(force: false)
        }
        .onDisappear {
            copyToastTask?.cancel()
        }
    }

    // MARK: - Sections

    private var headerBannerCard: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(accentColor.gradient)
                    .frame(width: 54, height: 54)
                Text("P")
                    .font(.system(size: 30, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(lot.name)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if !lot.operatorName.isEmpty && !lot.name.contains(lot.operatorName) {
                    Text(lot.operatorName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        Label(
                            lot.structureType.localizedLabel(theme.appLanguage),
                            systemImage: lot.structureType.sfSymbolName
                        )
                        .font(.caption2.bold())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(accentColor)

                        if lot.isFree {
                            Text(theme.tr("免費", "Free", "無料"))
                                .font(.caption2.bold())
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.green.opacity(0.18), in: Capsule())
                                .foregroundStyle(.green)
                        }

                        if lot.hasDedicatedEntrance {
                            Label(
                                theme.tr("已配對入口", "Entrance Pin", "入口対応"),
                                systemImage: "arrow.right.to.line.compact"
                            )
                            .font(.caption2.bold())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.cyan.opacity(0.16), in: Capsule())
                            .foregroundStyle(.cyan)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }

            Spacer(minLength: 0)

            if lot.distanceMeters > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(SHParkingLotItem.formatDistance(lot.distanceMeters, lang: theme.appLanguage))
                        .font(.subheadline.weight(.heavy).monospacedDigit())
                        .foregroundStyle(theme.routeGlowColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(theme.tr("直線距離", "Away", "距離"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(16)
        .shContentCardSurface(theme, cornerRadius: 22, prominent: true)
    }

    private var heightClearanceWarningBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.up.and.down.circle.fill")
                .font(.title2)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 3) {
                Text(theme.tr("限高警示", "Height Clearance Warning", "高さ制限警告"))
                    .font(.subheadline.bold())
                    .foregroundStyle(.red)
                Text(theme.tr(
                    String(format: "本場限高 %.2f 公尺，低於您設定的車高 %.2f 公尺，請勿駛入。", lot.maxHeightMeters, vehicleHeightMeters),
                    String(format: "Lot clearance %.2fm is below your vehicle height %.2fm.", lot.maxHeightMeters, vehicleHeightMeters),
                    String(format: "高さ制限 %.2fm が車両全高 %.2fm を下回っています。", lot.maxHeightMeters, vehicleHeightMeters)
                ))
                .font(.caption)
                .foregroundStyle(.primary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.red.opacity(0.45), lineWidth: 1.0)
        )
    }

    private var heavyMotoGuidanceCard: some View {
        let tier = lot.heavyMotoTier
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: tier.sfSymbolName)
                .font(.title3.bold())
                .foregroundStyle(tier.tintColor)
                .frame(width: 34, height: 34)
                .background(tier.tintColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(theme.tr("大型重機友善分級", "BigBike Status", "大型二輪判定"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Text(tier.shortBadge(theme.appLanguage))
                        .font(.caption.weight(.heavy))
                        .foregroundStyle(tier.tintColor)
                }
                Text(tier.detailedAdvice(theme.appLanguage))
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shContentCardSurface(theme, cornerRadius: 18, prominent: tier == .cautionMechanical || tier == .dedicated)
    }

    private func liveAvailabilityCard(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack {
                Label(
                    lot.supportsLiveAvailability
                        ? lot.liveProvider.displayName(theme.appLanguage)
                        : theme.tr("即時空位狀態", "Live Availability", "満空情報"),
                    systemImage: lot.supportsLiveAvailability ? "dot.radiowaves.left.and.right" : "wifi.slash"
                )
                .font(.subheadline.bold())
                .foregroundStyle(lot.supportsLiveAvailability ? theme.routeGlowColor : .secondary)

                Spacer()

                if lot.supportsLiveAvailability {
                    Button {
                        Task { await refreshLiveAvailability(force: true) }
                    } label: {
                        Group {
                            if isLoadingLive {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Label(theme.tr("更新", "Refresh", "更新"), systemImage: "arrow.clockwise")
                                    .font(.caption.bold())
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 32)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.primary)
                        .shMinimumTouchTarget(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoadingLive)
                    .accessibilityLabel(theme.tr("重新整理即時空位", "Refresh Live Availability", "満空情報を更新"))
                }
            }

            if !lot.supportsLiveAvailability {
                Text(theme.tr(
                    "此場站暫無縣市政府即時連線，僅顯示離線總格位與收費資訊。",
                    "No municipal live feed for this lot. Showing offline capacity and rate info.",
                    "この駐車場はリアルタイム連携対象外のため、オフライン情報を表示しています。"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if let snap = availability {
                let level = snap.effectiveCongestion(for: vehicleMode, totalCapacity: lot.totalSpaces(for: vehicleMode))
                if snap.availableCar != nil || snap.availableScooter != nil {
                    let carLabel = (vehicleMode == .bigBike)
                        ? theme.tr("汽車／重機剩餘", "Car / BigBike Open", "四輪・大型二輪空き")
                        : theme.tr("汽車剩餘", "Car Open", "四輪空き")
                    let scooterLabel = theme.tr("機車剩餘", "Scooter Open", "二輪空き")

                    HStack(spacing: 10) {
                        if vehicleMode == .scooter {
                            if let scooterAvail = snap.availableScooter {
                                liveCountTile(
                                    title: scooterLabel,
                                    count: scooterAvail,
                                    level: snap.effectiveCongestion(for: .scooter, totalCapacity: max(0, lot.scooterSpaces)),
                                    isPrimary: true,
                                    compact: compact
                                )
                            }
                            if let carAvail = snap.availableCar {
                                liveCountTile(
                                    title: carLabel,
                                    count: carAvail,
                                    level: snap.effectiveCongestion(for: .car, totalCapacity: max(0, lot.carSpaces)),
                                    isPrimary: snap.availableScooter == nil,
                                    compact: compact
                                )
                            }
                        } else {
                            if let carAvail = snap.availableCar {
                                liveCountTile(
                                    title: carLabel,
                                    count: carAvail,
                                    level: snap.effectiveCongestion(for: .car, totalCapacity: max(0, lot.carSpaces)),
                                    isPrimary: true,
                                    compact: compact
                                )
                            }
                            if let scooterAvail = snap.availableScooter {
                                liveCountTile(
                                    title: scooterLabel,
                                    count: scooterAvail,
                                    level: snap.effectiveCongestion(for: .scooter, totalCapacity: max(0, lot.scooterSpaces)),
                                    isPrimary: snap.availableCar == nil,
                                    compact: compact
                                )
                            }
                        }
                    }
                } else {
                    let displayTint: Color = (level == .moderate) ? .orange : level.color
                    HStack(spacing: 8) {
                        Circle()
                            .fill(level.color)
                            .frame(width: 12, height: 12)
                        Text(level.localizedLabel(theme.appLanguage))
                            .font(.headline.bold())
                            .foregroundStyle(displayTint)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, compact ? 8 : 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(displayTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                HStack(spacing: 6) {
                    if snap.isStale {
                        Label(
                            theme.tr("網路離線，顯示快取資料", "Offline — showing cached data", "オフライン（キャッシュ表示）"),
                            systemImage: "clock.badge.exclamationmark"
                        )
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    } else if let updated = snap.sourceUpdatedAt, !updated.isEmpty {
                        Text(theme.tr("官方更新：\(updated)", "Updated: \(updated)", "更新: \(updated)"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(theme.tr("免金鑰官方即時資料", "Keyless Official Live Feed", "公式オープンデータ連携"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if isLoadingLive {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(theme.tr("正在查詢官方即時空位…", "Fetching live spaces…", "空き状況を取得中…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(theme.tr(
                    "目前無法連線至官方即時端點，已優雅降級為離線格位資訊。",
                    "Live feed temporarily unreachable; gracefully showing offline details.",
                    "現在リアルタイム情報に接続できないため、オフライン情報を表示しています。"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(compact ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shContentCardSurface(theme, cornerRadius: 20)
    }

    private func threeVehicleCapacityCard(compact: Bool) -> some View {
        let hero = activeVehicleHeroSpec()
        let otherModes = SHVehicleMode.allCases.filter { $0 != vehicleMode }

        return VStack(alignment: .leading, spacing: compact ? 8 : 11) {
            // Header row + prominent active-vehicle capsule
            HStack(spacing: 8) {
                Label(
                    theme.tr("三車種總格位配置", "Capacity by Vehicle", "車種別収容台数"),
                    systemImage: "square.grid.2x2.fill"
                )
                .font(.subheadline.bold())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Image(systemName: vehicleMode.sfSymbolName)
                        .font(.caption2.bold())
                    Text(theme.tr(
                        "目前：\(localizedVehicleName(vehicleMode))",
                        "Mode: \(localizedVehicleName(vehicleMode))",
                        "現在：\(localizedVehicleName(vehicleMode))"
                    ))
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .foregroundStyle(hero.tint)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(hero.tint.opacity(0.16), in: Capsule())
            }

            // Hero Card: Active Vehicle Primary Capacity & Context
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: vehicleMode.sfSymbolName)
                    .font(.system(size: compact ? 20 : 22, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: compact ? 42 : 46, height: compact ? 42 : 46)
                    .background(hero.tint.gradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(hero.primaryValue)
                        .font((compact ? Font.headline : Font.title3).weight(.black).monospacedDigit())
                        .foregroundStyle(hero.tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)

                    if !hero.subtitle.isEmpty {
                        Text(hero.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(compact ? 10 : 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hero.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(hero.tint.opacity(0.50), lineWidth: 1.2)
            )

            // Secondary Reference Strip: Only the Other 2 Vehicles (Compact & Subordinate)
            VStack(alignment: .leading, spacing: 5) {
                Text(theme.tr("其他車種參考", "Other Vehicles", "他車種の参考"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)

                HStack(spacing: 8) {
                    ForEach(otherModes) { mode in
                        otherVehicleReferenceTile(for: mode, compact: compact)
                    }
                }
            }
        }
        .padding(compact ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shContentCardSurface(theme, cornerRadius: 20)
    }

    private struct ActiveVehicleHeroSpec {
        let primaryValue: String
        let subtitle: String
        let tint: Color
    }

    private func activeVehicleHeroSpec() -> ActiveVehicleHeroSpec {
        switch vehicleMode {
        case .car:
            let mainText: String
            let tint: Color
            if lot.carSpaces > 0 {
                mainText = theme.tr("\(lot.carSpaces) 格", "\(lot.carSpaces) Car Bays", "普通車 \(lot.carSpaces) 台")
                tint = .blue
            } else if lot.supports(.car) {
                mainText = theme.tr("支援汽車", "Car Supported", "自動車対応")
                tint = .blue
            } else {
                mainText = theme.tr("無汽車格位", "No Car Bays", "自動車枠なし")
                tint = .orange
            }
            var notes: [String] = []
            if lot.evSpaces > 0 {
                notes.append(theme.tr(
                    "含電動車充電 \(lot.evSpaces) 格",
                    "Includes \(lot.evSpaces) EV chargers",
                    "EV充電 \(lot.evSpaces) 台あり"
                ))
            }
            if lot.maxHeightMeters > 0.1 {
                notes.append(theme.tr(
                    String(format: "限高 %.2f 公尺", lot.maxHeightMeters),
                    String(format: "Max height %.2fm", lot.maxHeightMeters),
                    String(format: "高さ制限 %.2fm", lot.maxHeightMeters)
                ))
            }
            if lot.isMechanical {
                notes.append(theme.tr("機械式車位", "Mechanical lift", "機械式"))
            }
            if notes.isEmpty && lot.supports(.car) {
                notes.append(lot.structureType.localizedLabel(theme.appLanguage))
            }
            return ActiveVehicleHeroSpec(
                primaryValue: mainText,
                subtitle: notes.joined(separator: " • "),
                tint: tint
            )

        case .bigBike:
            if lot.heavyMotoSpaces > 0 {
                let sub = lot.carSpaces > 0
                    ? theme.tr("官方標記大型重機專區（另有汽車格 \(lot.carSpaces) 格）", "Dedicated BigBike bays (\(lot.carSpaces) car bays)", "大型二輪専用枠あり（普通車 \(lot.carSpaces) 台）")
                    : theme.tr("官方標記大型重機專用格位", "Verified dedicated BigBike bays", "大型自動二輪専用スペース")
                return ActiveVehicleHeroSpec(
                    primaryValue: theme.tr("專用格 \(lot.heavyMotoSpaces) 格", "\(lot.heavyMotoSpaces) Dedicated Bays", "専用枠 \(lot.heavyMotoSpaces) 台"),
                    subtitle: sub,
                    tint: .green
                )
            }
            if lot.heavyMotoTier == .cautionMechanical || lot.isMechanical {
                return ActiveVehicleHeroSpec(
                    primaryValue: theme.tr("機械式慎入", "Mechanical Caution", "機械式注意"),
                    subtitle: theme.tr("機械升降／塔式車位，建議改選平面車場", "Mechanical lift / tower — flat lot recommended", "機械式・タワー型のため平面駐車場を推奨"),
                    tint: .orange
                )
            }
            if lot.supports(.bigBike) {
                let mainText = lot.carSpaces > 0
                    ? theme.tr("可停汽車格（\(lot.carSpaces) 格）", "Car Bays (\(lot.carSpaces))", "四輪枠利用可（\(lot.carSpaces) 台）")
                    : theme.tr("可停汽車格（支援）", "Car Bays Supported", "四輪枠利用可")
                let sub = lot.heavyMotoTier == .friendly
                    ? theme.tr("平面／非機械式，依規定停放汽車格", "Flat / non-mechanical — park in car bays", "平面・非機械式（普通車枠に駐車可）")
                    : theme.tr("入場請留意車牌辨識與現場規範", "Verify gate plate-reader & local signage", "入場前にナンバー認識と現地案内を確認")
                return ActiveVehicleHeroSpec(
                    primaryValue: mainText,
                    subtitle: sub,
                    tint: lot.heavyMotoTier == .friendly ? .teal : .green
                )
            }
            return ActiveVehicleHeroSpec(
                primaryValue: theme.tr("不支援大型重機", "BigBike Not Supported", "大型二輪非対応"),
                subtitle: theme.tr("本場為一般白牌機車區或限停特定車種", "Scooter-only or restricted facility", "原付・小型二輪専用または制限あり"),
                tint: .orange
            )

        case .scooter:
            if lot.scooterSpaces > 0 {
                let sub = lot.isFree
                    ? theme.tr("\(lot.structureType.localizedLabel(theme.appLanguage)) • 免費機車停車", "\(lot.structureType.localizedLabel(theme.appLanguage)) • Free scooter parking", "\(lot.structureType.localizedLabel(theme.appLanguage)) • 無料")
                    : theme.tr("\(lot.structureType.localizedLabel(theme.appLanguage)) • 支援白牌機車", "\(lot.structureType.localizedLabel(theme.appLanguage)) • Scooter bays", "\(lot.structureType.localizedLabel(theme.appLanguage)) • 二輪対応")
                return ActiveVehicleHeroSpec(
                    primaryValue: theme.tr("\(lot.scooterSpaces) 格", "\(lot.scooterSpaces) Scooter Bays", "二輪 \(lot.scooterSpaces) 台"),
                    subtitle: sub,
                    tint: .purple
                )
            }
            if lot.supports(.scooter) {
                return ActiveVehicleHeroSpec(
                    primaryValue: theme.tr("支援白牌機車", "Scooter Supported", "原付・小型対応"),
                    subtitle: lot.structureType.localizedLabel(theme.appLanguage),
                    tint: .purple
                )
            }
            return ActiveVehicleHeroSpec(
                primaryValue: theme.tr("無機車格位", "No Scooter Bays", "二輪枠なし"),
                subtitle: theme.tr("此停車場未提供白牌機車格位", "No standard scooter spaces on record", "原付・小型二輪スペースはありません"),
                tint: .orange
            )
        }
    }

    private func otherVehicleReferenceTile(for mode: SHVehicleMode, compact: Bool) -> some View {
        let value: String = {
            switch mode {
            case .car:
                return formatCapacity(lot.carSpaces, supported: lot.supports(.car))
            case .bigBike:
                if lot.heavyMotoSpaces > 0 { return theme.tr("專用 \(lot.heavyMotoSpaces)", "\(lot.heavyMotoSpaces) ded.", "専用 \(lot.heavyMotoSpaces)") }
                if lot.heavyMotoTier == .cautionMechanical || lot.isMechanical { return theme.tr("機械慎入", "Caution", "機械注意") }
                return lot.supports(.bigBike) ? theme.tr("汽車格", "Car Bay", "四輪枠") : "—"
            case .scooter:
                return formatCapacity(lot.scooterSpaces, supported: lot.supports(.scooter))
            }
        }()

        return HStack(spacing: 6) {
            Image(systemName: mode.sfSymbolName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(localizedVehicleName(mode))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 2)
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 7 : 9)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func localizedVehicleName(_ mode: SHVehicleMode) -> String {
        switch (mode, theme.appLanguage) {
        case (.car, .traditionalChinese):     return "汽車"
        case (.car, .english):                return "Car"
        case (.car, .japanese):               return "自動車"
        case (.bigBike, .traditionalChinese): return "大型重機"
        case (.bigBike, .english):            return "BigBike"
        case (.bigBike, .japanese):           return "大型二輪"
        case (.scooter, .traditionalChinese): return "白牌機車"
        case (.scooter, .english):            return "Scooter"
        case (.scooter, .japanese):           return "原付・小型"
        }
    }

    private var facilityInfoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !lot.feeSummary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label(theme.tr("費率說明", "Rates", "料金"), systemImage: "dollarsign.circle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Text(lot.feeSummary)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
            }

            if !lot.openingHours.isEmpty {
                detailRow(
                    title: theme.tr("營業時間", "Hours", "営業時間"),
                    value: lot.openingHours
                )
            }

            if lot.maxHeightMeters > 0.1 {
                detailRow(
                    title: theme.tr("限高", "Max Height", "高さ制限"),
                    value: String(format: "%.2f m", lot.maxHeightMeters),
                    valueTint: hasHeightWarning ? .red : .primary
                )
            }

            if !lot.displayAddress.isEmpty {
                HStack(alignment: .center, spacing: 8) {
                    Text(theme.tr("地址", "Address", "住所"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 10)
                    Button {
                        copyAddress()
                    } label: {
                        HStack(spacing: 5) {
                            Text(lot.displayAddress)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.trailing)
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("複製地址：\(lot.displayAddress)", "Copy address: \(lot.displayAddress)", "住所をコピー"))
                }
            }

            if !lot.phone.isEmpty {
                HStack {
                    Text(theme.tr("電話", "Phone", "電話"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        let digits = lot.phone.filter { $0.isNumber || $0 == "+" }
                        if let url = URL(string: "tel://\(digits)") {
                            openURL(url)
                        }
                    } label: {
                        Label(lot.phone, systemImage: "phone.fill")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .frame(minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                }
            }

            detailRow(
                title: lot.hasDedicatedEntrance
                    ? theme.tr("導航入口座標", "Entrance Coord", "入口座標")
                    : theme.tr("場站座標", "Coordinates", "座標"),
                value: String(format: "%.5f, %.5f", lot.navigationCoordinate.latitude, lot.navigationCoordinate.longitude)
            )
        }
        .padding(16)
        .shContentCardSurface(theme, cornerRadius: 20)
    }

    private func actionButtonsSection(compact: Bool) -> some View {
        let btnHeight: CGFloat = compact
            ? SHLayout.minTouchTarget
            : max(SHLayout.minTouchTarget, theme.isGloveLargeButtonMode ? 54 : 48)
        return HStack(spacing: 10) {
            if let onAddAsWaypoint {
                Button {
                    #if canImport(UIKit)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                    onAddAsWaypoint(lot)
                    dismiss()
                } label: {
                    Label(
                        theme.tr("設為中途點", "Add Stop", "経由地"),
                        systemImage: "plus.circle.fill"
                    )
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, 14)
                    .frame(minHeight: btnHeight)
                    .shContentCardSurface(theme, cornerRadius: 15, prominent: true)
                    .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if let onNavigateToLot {
                Button {
                    #if canImport(UIKit)
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    #endif
                    onNavigateToLot(lot)
                    dismiss()
                } label: {
                    Label(
                        lot.hasDedicatedEntrance
                            ? theme.tr("導航至入口", "Navigate to Entrance", "入口へナビ")
                            : theme.tr("開始導航", "Navigate Here", "ナビ開始"),
                        systemImage: "arrow.triangle.turn.up.right.diamond.fill"
                    )
                    .font(.headline.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: btnHeight)
                    .background(accentColor.gradient, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Sub-helpers

    private func liveCountTile(
        title: String,
        count: Int?,
        level: SHParkingCongestionLevel,
        isPrimary: Bool = false,
        compact: Bool = false
    ) -> some View {
        let readableTint: Color = (level == .moderate) ? .orange : level.color
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.bold())
                .foregroundStyle(isPrimary ? readableTint : .secondary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let count {
                    Text("\(count)")
                        .font((compact ? Font.title3 : Font.title2).weight(.black).monospacedDigit())
                        .foregroundStyle(readableTint)
                    Text(theme.tr("格", "open", "台"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                } else {
                    Text(level.localizedLabel(theme.appLanguage))
                        .font(.subheadline.bold())
                        .foregroundStyle(readableTint)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 10 : 12)
        .background(readableTint.opacity(isPrimary ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isPrimary ? readableTint.opacity(0.65) : Color.clear, lineWidth: 1.4)
        )
    }

    private func detailRow(title: String, value: String, valueTint: Color = .primary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(valueTint)
                .multilineTextAlignment(.trailing)
        }
    }

    private func formatCapacity(_ count: Int, supported: Bool) -> String {
        if count > 0 { return "\(count)" }
        if supported { return theme.tr("支援", "Yes", "可") }
        return "—"
    }

    private func copyAddress() {
        #if canImport(UIKit)
        UIPasteboard.general.string = lot.displayAddress
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
        copyToastTask?.cancel()
        withAnimation(.spring(duration: 0.25)) {
            copiedAddressToast = true
        }
        copyToastTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                copiedAddressToast = false
            }
        }
    }

    private func refreshLiveAvailability(force: Bool) async {
        guard lot.supportsLiveAvailability else { return }
        isLoadingLive = true
        defer { isLoadingLive = false }
        if let fetched = await liveService.availability(for: lot, forceRefresh: force) {
            availability = fetched
        }
    }

    // MARK: - Minimalist Label Error Report (v3.3 Req #1)

    @ViewBuilder
    private func parkingTagReportCard(reportService: SHFeedbackReportService) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showTagReportOptions.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "tag.slash")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Text(theme.tr("標籤資訊有誤", "Report Incorrect Label", "ラベル情報の誤りを報告"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: showTagReportOptions ? "chevron.up" : "chevron.down")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: SHLayout.minTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showTagReportOptions {
                HStack(spacing: 8) {
                    parkingQuickReportButton(
                        title: theme.tr("已歇業／不存在", "Closed / Gone", "閉鎖・なし"),
                        tint: .red,
                        disabled: reportService.isSubmitting
                    ) {
                        Task { await submitParkingTagReport(reasonCode: "closed_or_missing", via: reportService) }
                    }

                    parkingQuickReportButton(
                        title: theme.tr("車種限制不符", "Vehicle Mismatch", "車種制限誤り"),
                        tint: .orange,
                        disabled: reportService.isSubmitting
                    ) {
                        Task { await submitParkingTagReport(reasonCode: "vehicle_rule_mismatch", via: reportService) }
                    }

                    parkingQuickReportButton(
                        title: theme.tr("位置或費率有誤", "Location / Fee", "位置・料金誤り"),
                        tint: .blue,
                        disabled: reportService.isSubmitting
                    ) {
                        Task { await submitParkingTagReport(reasonCode: "location_or_fee_wrong", via: reportService) }
                    }
                }
            }

            if let outcome = tagReportOutcome {
                switch outcome {
                case .sent:
                    Label(
                        theme.tr("已回報 ✓", "Reported ✓", "報告しました ✓"),
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.caption.bold())
                    .foregroundStyle(.green)
                case .queuedEndpointUnavailable, .queuedOffline:
                    Label(
                        theme.tr("已暫存，連線後自動送出 ✓", "Saved — will auto-send when online ✓", "一時保存・オンライン時に自動送信 ✓"),
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shContentCardSurface(theme, cornerRadius: 16)
    }

    private func parkingQuickReportButton(
        title: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                .padding(.horizontal, 6)
                .background(tint.opacity(0.88), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func submitParkingTagReport(
        reasonCode: String,
        via reportService: SHFeedbackReportService
    ) async {
        let mapVer: String = {
            if let mapVault {
                if case .ready(let info) = mapVault.state { return info.mapVersion }
                return mapVault.activeReleaseVersion ?? "uninstalled"
            }
            return "unknown"
        }()
        let noteText = "parking_id=\(lot.id) | reason=\(reasonCode) | \(lot.name)"
        let payload = SHFeedbackReportPayload.make(
            category: .parkingError,
            coordinate: lot.coordinate,
            headingDegrees: nav?.currentHeading ?? 0.0,
            linkID: nav?.currentSnappedLinkID,
            roadName: lot.name,
            vehicleMode: vehicleMode,
            mapVersion: mapVer,
            reporterKeyID: mapVault?.mapFeedKeyID ?? "",
            note: noteText
        )
        let outcome = await reportService.submit(payload)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            tagReportOutcome = outcome
            showTagReportOptions = false
        }
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }
}

// MARK: - Isolated Previews

#Preview("重機專用格・即時空位") {
    let theme = ThemeManager()
    ParkingDetailSheetView(
        lot: SHParkingLotItem.previewSamples[0],
        vehicleMode: .bigBike,
        vehicleHeightMeters: 1.9,
        theme: theme,
        initialAvailability: SHParkingAvailabilitySnapshot(
            provider: .taipei,
            stationID: "TPE0024",
            availableCar: 186,
            availableScooter: 412,
            congestionLevel: .plenty,
            sourceUpdatedAt: "13:05"
        ),
        onNavigateToLot: { _ in },
        onAddAsWaypoint: { _ in }
    )
}

#Preview("機械車位警示・限高警示") {
    let theme = ThemeManager()
    ParkingDetailSheetView(
        lot: SHParkingLotItem.previewSamples[2],
        vehicleMode: .bigBike,
        vehicleHeightMeters: 1.95,
        theme: theme,
        onNavigateToLot: { _ in }
    )
}
