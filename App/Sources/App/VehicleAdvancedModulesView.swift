import SwiftUI
import SwiftData
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

// MARK: - Vehicle Maintenance, Energy/Fuel, and Per-Vehicle Routing Data Models

public enum SHVehiclePowertrain: String, Codable, Sendable, CaseIterable, Identifiable {
    case gasoline
    case electric
    case hybrid

    public var id: String { rawValue }

    public func localizedName(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.gasoline, .traditionalChinese): return "燃油車"
        case (.gasoline, .english): return "Gasoline"
        case (.gasoline, .japanese): return "ガソリン"
        case (.electric, .traditionalChinese): return "電動車"
        case (.electric, .english): return "Electric"
        case (.electric, .japanese): return "電気 (EV)"
        case (.hybrid, .traditionalChinese): return "油電混合"
        case (.hybrid, .english): return "Hybrid"
        case (.hybrid, .japanese): return "ハイブリッド"
        }
    }

    public var volumeUnit: String { self == .electric ? "kWh" : "L" }
    public var efficiencyUnit: String { self == .electric ? "km/kWh" : "km/L" }
}

public enum SHMaintenanceUrgency: Int, Sendable, Comparable {
    case ok = 0
    case dueSoon = 1
    case overdue = 2

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct SHVehicleMaintenanceItem: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID = UUID()
    public var title: String
    public var intervalKm: Double
    public var intervalDays: Int?
    public var lastServicedOdometerKm: Double
    public var lastServicedDate: Date
    public var notes: String

    public init(
        id: UUID = UUID(),
        title: String,
        intervalKm: Double,
        intervalDays: Int? = nil,
        lastServicedOdometerKm: Double,
        lastServicedDate: Date = .now,
        notes: String = ""
    ) {
        self.id = id
        self.title = title
        self.intervalKm = max(100, intervalKm)
        self.intervalDays = intervalDays
        self.lastServicedOdometerKm = max(0, lastServicedOdometerKm)
        self.lastServicedDate = lastServicedDate
        self.notes = notes
    }

    public func kmDrivenSinceService(currentOdometerKm: Double) -> Double {
        max(0, currentOdometerKm - lastServicedOdometerKm)
    }

    public func remainingKm(currentOdometerKm: Double) -> Double {
        intervalKm - kmDrivenSinceService(currentOdometerKm: currentOdometerKm)
    }

    public func progress(currentOdometerKm: Double) -> Double {
        guard intervalKm > 0 else { return 0 }
        return min(1.0, max(0.0, kmDrivenSinceService(currentOdometerKm: currentOdometerKm) / intervalKm))
    }

    public func daysRemaining(now: Date = .now) -> Int? {
        guard let days = intervalDays, days > 0 else { return nil }
        let elapsed = Calendar.current.dateComponents([.day], from: lastServicedDate, to: now).day ?? 0
        return days - elapsed
    }

    public func urgency(currentOdometerKm: Double, now: Date = .now) -> SHMaintenanceUrgency {
        let remKm = remainingKm(currentOdometerKm: currentOdometerKm)
        let remDays = daysRemaining(now: now)
        if remKm <= 0 || (remDays ?? 1) <= 0 {
            return .overdue
        }
        let warnKm = max(300.0, intervalKm * 0.15)
        if remKm <= warnKm || (remDays ?? 999) <= 14 {
            return .dueSoon
        }
        return .ok
    }

    public static func defaultPresets(
        for mode: SHVehicleMode,
        odometerKm: Double,
        lang: SHAppLanguage = .traditionalChinese
    ) -> [SHVehicleMaintenanceItem] {
        func label(_ zh: String, _ en: String, _ ja: String) -> String {
            switch lang {
            case .traditionalChinese: return zh
            case .english: return en
            case .japanese: return ja
            }
        }
        switch mode {
        case .car:
            return [
                SHVehicleMaintenanceItem(title: label("機油與機油芯", "Engine Oil & Filter", "エンジンオイル・フィルター"), intervalKm: 5000, intervalDays: 180, lastServicedOdometerKm: odometerKm),
                SHVehicleMaintenanceItem(title: label("輪胎對調與胎壓檢查", "Tire Rotation & Pressure", "タイヤローテーション・空気圧"), intervalKm: 10000, intervalDays: 365, lastServicedOdometerKm: odometerKm),
                SHVehicleMaintenanceItem(title: label("煞車油與電瓶健檢", "Brake Fluid & Battery Check", "ブレーキフルード・バッテリー点検"), intervalKm: 20000, intervalDays: 365, lastServicedOdometerKm: odometerKm)
            ]
        case .bigBike:
            return [
                SHVehicleMaintenanceItem(title: label("機油與濾芯更換", "Engine Oil & Filter", "オイル・フィルター交換"), intervalKm: 3000, intervalDays: 180, lastServicedOdometerKm: odometerKm),
                SHVehicleMaintenanceItem(title: label("鏈條清潔與張力調整", "Chain Clean & Tension", "チェーン清掃・張り調整"), intervalKm: 1000, intervalDays: 90, lastServicedOdometerKm: odometerKm),
                SHVehicleMaintenanceItem(title: label("前後輪胎與煞車皮", "Tires & Brake Pads", "前後タイヤ・ブレーキパッド"), intervalKm: 8000, intervalDays: 365, lastServicedOdometerKm: odometerKm)
            ]
        case .scooter:
            return [
                SHVehicleMaintenanceItem(title: label("機油更換", "Engine Oil Change", "エンジンオイル交換"), intervalKm: 1000, intervalDays: 120, lastServicedOdometerKm: odometerKm),
                SHVehicleMaintenanceItem(title: label("齒輪油更換", "Gear Oil Change", "ギアオイル交換"), intervalKm: 2000, intervalDays: 180, lastServicedOdometerKm: odometerKm),
                SHVehicleMaintenanceItem(title: label("空濾／皮帶與煞車皮", "Air Filter, Belt & Pads", "エアフィルター・ベルト・ブレーキ"), intervalKm: 5000, intervalDays: 365, lastServicedOdometerKm: odometerKm)
            ]
        }
    }
}

public struct SHVehicleServiceLog: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID = UUID()
    public var date: Date
    public var title: String
    public var odometerKm: Double
    public var costTWD: Int
    public var shopName: String
    public var notes: String

    public init(
        id: UUID = UUID(),
        date: Date = .now,
        title: String,
        odometerKm: Double,
        costTWD: Int = 0,
        shopName: String = "",
        notes: String = ""
    ) {
        self.id = id
        self.date = date
        self.title = title
        self.odometerKm = max(0, odometerKm)
        self.costTWD = max(0, costTWD)
        self.shopName = shopName
        self.notes = notes
    }
}

public struct SHVehicleFuelLog: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID = UUID()
    public var date: Date
    public var odometerKm: Double
    public var volume: Double
    public var totalCostTWD: Int
    public var isFullFill: Bool
    public var stationName: String
    public var notes: String

    public init(
        id: UUID = UUID(),
        date: Date = .now,
        odometerKm: Double,
        volume: Double,
        totalCostTWD: Int,
        isFullFill: Bool = true,
        stationName: String = "",
        notes: String = ""
    ) {
        self.id = id
        self.date = date
        self.odometerKm = max(0, odometerKm)
        self.volume = max(0.01, volume)
        self.totalCostTWD = max(0, totalCostTWD)
        self.isFullFill = isFullFill
        self.stationName = stationName
        self.notes = notes
    }
}

public struct SHVehicleRoutingRuleSet: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var avoidTolls: Bool
    public var fewerTrafficLights: Bool
    public var avoidNarrowAlleys: Bool
    public var unlockBigBikeFreeway: Bool
    public var useOfflineTraffic: Bool
    public var vehicleHeightMeters: Double
    public var vehicleWeightTons: Double

    public init(
        enabled: Bool = true,
        avoidTolls: Bool = false,
        fewerTrafficLights: Bool = false,
        avoidNarrowAlleys: Bool = true,
        unlockBigBikeFreeway: Bool = false,
        useOfflineTraffic: Bool = true,
        vehicleHeightMeters: Double = 1.6,
        vehicleWeightTons: Double = 1.6
    ) {
        self.enabled = enabled
        self.avoidTolls = avoidTolls
        self.fewerTrafficLights = fewerTrafficLights
        self.avoidNarrowAlleys = avoidNarrowAlleys
        self.unlockBigBikeFreeway = unlockBigBikeFreeway
        self.useOfflineTraffic = useOfflineTraffic
        self.vehicleHeightMeters = vehicleHeightMeters
        self.vehicleWeightTons = vehicleWeightTons
    }

    public static func defaultRules(for mode: SHVehicleMode) -> SHVehicleRoutingRuleSet {
        switch mode {
        case .car:
            return SHVehicleRoutingRuleSet(
                enabled: true,
                avoidTolls: false,
                fewerTrafficLights: false,
                avoidNarrowAlleys: true,
                unlockBigBikeFreeway: false,
                useOfflineTraffic: true,
                vehicleHeightMeters: 1.6,
                vehicleWeightTons: 1.6
            )
        case .bigBike:
            return SHVehicleRoutingRuleSet(
                enabled: true,
                avoidTolls: false,
                fewerTrafficLights: true,
                avoidNarrowAlleys: true,
                unlockBigBikeFreeway: false,
                useOfflineTraffic: true,
                vehicleHeightMeters: 1.3,
                vehicleWeightTons: 0.25
            )
        case .scooter:
            return SHVehicleRoutingRuleSet(
                enabled: true,
                avoidTolls: true,
                fewerTrafficLights: false,
                avoidNarrowAlleys: false,
                unlockBigBikeFreeway: false,
                useOfflineTraffic: true,
                vehicleHeightMeters: 1.2,
                vehicleWeightTons: 0.13
            )
        }
    }
}

// MARK: - Module 1: Maintenance & Service Log View

struct VehicleMaintenanceView: View {
    @Binding var profile: SHManagedVehicleProfile
    let theme: ThemeManager
    let onCommit: () -> Void

    @State private var odometerText: String = ""
    @State private var odometerSavedToast: Bool = false
    @State private var odometerToastTask: Task<Void, Never>? = nil
    @State private var isAddingReminder: Bool = false
    @State private var completingItem: SHVehicleMaintenanceItem? = nil
    @FocusState private var isOdometerFocused: Bool

    var body: some View {
        List {
            Section(theme.tr("目前里程表", "Odometer", "現在の走行距離")) {
                HStack(spacing: 10) {
                    Image(systemName: "speedometer")
                        .foregroundStyle(theme.routeGlowColor)
                    TextField("0", text: $odometerText)
                        .keyboardType(.decimalPad)
                        .focused($isOdometerFocused)
                        .font(.title3.weight(.bold).monospacedDigit())
                    Text("km")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button(odometerSavedToast
                           ? theme.tr("已更新", "Saved", "更新済")
                           : theme.tr("更新", "Save", "更新")) {
                        if let val = Double(odometerText.trimmingCharacters(in: .whitespacesAndNewlines)), val >= 0 {
                            profile.odometerKm = val
                            isOdometerFocused = false
                            onCommit()
                            #if canImport(UIKit)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            #endif
                            odometerSavedToast = true
                            odometerToastTask?.cancel()
                            odometerToastTask = Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.8))
                                guard !Task.isCancelled else { return }
                                odometerSavedToast = false
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(odometerSavedToast ? .green : theme.routeGlowColor)
                    .controlSize(.small)
                    .disabled((Double(odometerText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1) < 0)
                }

                HStack(spacing: 8) {
                    ForEach([50, 100, 500], id: \.self) { step in
                        Button("+\(step) km") {
                            profile.odometerKm += Double(step)
                            odometerText = formatOdo(profile.odometerKm)
                            isOdometerFocused = false
                            onCommit()
                            #if canImport(UIKit)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            #endif
                        }
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    }
                }
            }

            Section {
                if profile.maintenanceReminders.isEmpty {
                    Button {
                        profile.maintenanceReminders = SHVehicleMaintenanceItem.defaultPresets(
                            for: profile.vehicleMode,
                            odometerKm: profile.odometerKm,
                            lang: theme.appLanguage
                        )
                        onCommit()
                    } label: {
                        Label(theme.tr("載入此車種建議保養週期", "Load Default Schedule", "標準メンテナンス項目を追加"), systemImage: "wand.and.stars")
                    }
                } else {
                    ForEach(profile.maintenanceReminders) { item in
                        let urgency = item.urgency(currentOdometerKm: profile.odometerKm)
                        let remKm = item.remainingKm(currentOdometerKm: profile.odometerKm)
                        let tint: Color = urgency == .overdue ? .red : (urgency == .dueSoon ? .orange : .green)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(
                                    remKm <= 0
                                        ? theme.tr("已超期 \(Int(Swift.abs(remKm).rounded())) km", "Overdue \(Int(Swift.abs(remKm).rounded())) km", "\(Int(Swift.abs(remKm).rounded())) km超過")
                                        : theme.tr("剩餘 \(Int(remKm.rounded())) km", "\(Int(remKm.rounded())) km left", "残り \(Int(remKm.rounded())) km")
                                )
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(tint.opacity(0.16), in: Capsule())
                                .foregroundStyle(tint)
                            }

                            ProgressView(value: item.progress(currentOdometerKm: profile.odometerKm))
                                .tint(tint)

                            HStack {
                                let driven = Int(item.kmDrivenSinceService(currentOdometerKm: profile.odometerKm).rounded())
                                Text(theme.tr(
                                    "已跑 \(driven.formatted()) / \(Int(item.intervalKm).formatted()) km",
                                    "\(driven.formatted()) / \(Int(item.intervalKm).formatted()) km",
                                    "\(driven.formatted()) / \(Int(item.intervalKm).formatted()) km"
                                ))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)

                                if let days = item.daysRemaining() {
                                    Text(days <= 0 ? "• \(theme.tr("已逾天數", "Date due", "期限超過"))" : "• \(days)\(theme.tr("天", "d", "日"))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(days <= 14 ? tint : .secondary)
                                }

                                Spacer()

                                Button(theme.tr("完成保養", "Log Done", "完了記録")) {
                                    completingItem = item
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                profile.maintenanceReminders.removeAll { $0.id == item.id }
                                onCommit()
                            } label: {
                                Label(theme.tr("刪除", "Delete", "削除"), systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text(theme.tr("保養週期與提醒", "Service Reminders", "整備リマインダー"))
                    Spacer()
                    Button {
                        isAddingReminder = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(theme.tr("新增保養提醒", "Add Maintenance Reminder", "リマインダーを追加"))
                }
            }

            Section {
                if profile.maintenanceLogs.isEmpty {
                    Text(theme.tr("尚無保養紀錄", "No service history yet", "整備履歴はまだありません"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    let totalSpend = profile.maintenanceLogs.reduce(0) { $0 + $1.costTWD }
                    HStack {
                        Text(theme.tr("累計保養花費", "Total Maintenance Spend", "累計整備費"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("NT$ \(totalSpend.formatted())")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                    }

                    ForEach(profile.maintenanceLogs.sorted { $0.date > $1.date }) { log in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(log.title)
                                    .font(.subheadline.weight(.medium))
                                Text("\(log.date.formatted(date: .abbreviated, time: .omitted)) • \(Int(log.odometerKm).formatted()) km\(log.shopName.isEmpty ? "" : " • \(log.shopName)")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if log.costTWD > 0 {
                                Text("NT$ \(log.costTWD.formatted())")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                profile.maintenanceLogs.removeAll { $0.id == log.id }
                                onCommit()
                            } label: {
                                Label(theme.tr("刪除", "Delete", "削除"), systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                Text(theme.tr("歷史保養紀錄", "Service History", "整備履歴"))
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("保養里程與提醒", "Maintenance", "整備・リマインダー"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            odometerText = formatOdo(profile.odometerKm)
        }
        .onDisappear {
            odometerToastTask?.cancel()
            odometerToastTask = nil
        }
        .sheet(isPresented: $isAddingReminder) {
            AddMaintenanceReminderSheet(currentOdometerKm: profile.odometerKm, theme: theme) { newItem in
                profile.maintenanceReminders.append(newItem)
                onCommit()
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $completingItem) { item in
            CompleteMaintenanceSheet(item: item, currentOdometerKm: profile.odometerKm, theme: theme) { odo, cost, shop, notes in
                if odo > profile.odometerKm {
                    profile.odometerKm = odo
                    odometerText = formatOdo(odo)
                }
                if let idx = profile.maintenanceReminders.firstIndex(where: { $0.id == item.id }) {
                    profile.maintenanceReminders[idx].lastServicedOdometerKm = odo
                    profile.maintenanceReminders[idx].lastServicedDate = .now
                }
                profile.maintenanceLogs.append(SHVehicleServiceLog(
                    date: .now,
                    title: item.title,
                    odometerKm: odo,
                    costTWD: cost,
                    shopName: shop,
                    notes: notes
                ))
                onCommit()
            }
            .presentationDragIndicator(.visible)
        }
    }

    private func formatOdo(_ km: Double) -> String {
        km.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(km)) : String(format: "%.1f", km)
    }
}

private struct AddMaintenanceReminderSheet: View {
    let currentOdometerKm: Double
    let theme: ThemeManager
    let onAdd: (SHVehicleMaintenanceItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String = ""
    @State private var intervalKmText: String = "5000"
    @State private var intervalDaysText: String = "180"
    @State private var lastOdoText: String = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField(theme.tr("保養項目（例如：機油、火星塞）", "Service Item", "整備項目"), text: $title)
                HStack {
                    Text(theme.tr("間隔里程 (km)", "Interval (km)", "間隔距離 (km)"))
                    Spacer()
                    TextField("5000", text: $intervalKmText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text(theme.tr("間隔天數（選填）", "Interval Days", "間隔日数（任意）"))
                    Spacer()
                    TextField("180", text: $intervalDaysText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text(theme.tr("上次保養里程 (km)", "Last Serviced (km)", "前回実施距離 (km)"))
                    Spacer()
                    TextField("0", text: $lastOdoText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(theme.tr("新增保養提醒", "New Reminder", "リマインダー追加"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("取消", "Cancel", "キャンセル")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("新增", "Add", "追加")) {
                        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty else { return }
                        let ivKm = Double(intervalKmText) ?? 5000
                        let ivDays = Int(intervalDaysText)
                        let lastOdo = Double(lastOdoText) ?? currentOdometerKm
                        onAdd(SHVehicleMaintenanceItem(
                            title: t,
                            intervalKm: ivKm,
                            intervalDays: (ivDays ?? 0) > 0 ? ivDays : nil,
                            lastServicedOdometerKm: lastOdo
                        ))
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                lastOdoText = String(Int(currentOdometerKm.rounded()))
            }
        }
    }
}

private struct CompleteMaintenanceSheet: View {
    let item: SHVehicleMaintenanceItem
    let currentOdometerKm: Double
    let theme: ThemeManager
    let onComplete: (Double, Int, String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var odoText: String = ""
    @State private var costText: String = ""
    @State private var shopName: String = ""
    @State private var notes: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(item.title) {
                    HStack {
                        Text(theme.tr("本次里程 (km)", "Odometer (km)", "走行距離 (km)"))
                        Spacer()
                        TextField("0", text: $odoText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text(theme.tr("費用 (NT$)", "Cost (NT$)", "費用 (NT$)"))
                        Spacer()
                        TextField("0", text: $costText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    TextField(theme.tr("店家／車廠（選填）", "Shop (Optional)", "店舗（任意）"), text: $shopName)
                    TextField(theme.tr("備註（選填）", "Notes (Optional)", "メモ（任意）"), text: $notes)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(theme.tr("記錄完成保養", "Log Service", "整備完了を記録"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("取消", "Cancel", "キャンセル")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("儲存", "Save", "保存")) {
                        let odo = Double(odoText) ?? currentOdometerKm
                        let cost = Int(costText) ?? 0
                        onComplete(odo, cost, shopName.trimmingCharacters(in: .whitespacesAndNewlines), notes.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                }
            }
            .onAppear {
                odoText = String(Int(currentOdometerKm.rounded()))
            }
        }
    }
}

// MARK: - Module 2: Fuel / Energy & Trip Driving Statistics View

struct VehicleEnergyStatsView: View {
    @Binding var profile: SHManagedVehicleProfile
    let theme: ThemeManager
    let onCommit: () -> Void

    @Query(sort: \SHTripRecordModel.startTime, order: .reverse) private var allTrips: [SHTripRecordModel]
    @State private var isAddingFuelLog: Bool = false

    private var matchingTrips: [SHTripRecordModel] {
        allTrips.filter { $0.vehicle == profile.vehicleMode }
    }

    private struct EfficiencyPoint: Identifiable {
        let id: UUID
        let date: Date
        let kmPerUnit: Double
        let deltaKm: Double
    }

    private var computedPoints: [EfficiencyPoint] {
        let sorted = profile.fuelLogs.sorted { $0.odometerKm < $1.odometerKm }
        guard sorted.count >= 2 else { return [] }
        var pts: [EfficiencyPoint] = []
        var pendingVolume: Double = 0
        var lastFullOdo: Double? = nil
        for log in sorted {
            if let anchor = lastFullOdo {
                pendingVolume += log.volume
                if log.isFullFill {
                    let dist = log.odometerKm - anchor
                    if dist > 1 && pendingVolume > 0.05 {
                        pts.append(EfficiencyPoint(id: log.id, date: log.date, kmPerUnit: dist / pendingVolume, deltaKm: dist))
                    }
                    lastFullOdo = log.odometerKm
                    pendingVolume = 0
                }
            } else if log.isFullFill {
                lastFullOdo = log.odometerKm
                pendingVolume = 0
            }
        }
        return pts
    }

    private var averageEfficiency: Double? {
        guard !computedPoints.isEmpty else { return nil }
        let totalDist = computedPoints.reduce(0.0) { $0 + $1.deltaKm }
        let totalVol = computedPoints.reduce(0.0) { $0 + ($1.deltaKm / max(0.01, $1.kmPerUnit)) }
        return totalVol > 0 ? totalDist / totalVol : nil
    }

    private var totalEnergySpend: Int {
        profile.fuelLogs.reduce(0) { $0 + $1.totalCostTWD }
    }

    private var costPerKm: Double? {
        let sorted = profile.fuelLogs.sorted { $0.odometerKm < $1.odometerKm }
        guard sorted.count >= 2 else { return nil }
        let spanKm = sorted.last!.odometerKm - sorted.first!.odometerKm
        let spendAfterFirst = sorted.dropFirst().reduce(0) { $0 + $1.totalCostTWD }
        guard spanKm > 1, spendAfterFirst > 0 else { return nil }
        return Double(spendAfterFirst) / spanKm
    }

    var body: some View {
        List {
            Section(theme.tr("動力類型", "Powertrain", "パワートレイン")) {
                Picker(theme.tr("動力", "Type", "タイプ"), selection: Binding(
                    get: { profile.powertrain },
                    set: { profile.powertrain = $0; onCommit() }
                )) {
                    ForEach(SHVehiclePowertrain.allCases) { p in
                        Text(p.localizedName(theme.appLanguage)).tag(p)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section(theme.tr("油耗／電耗總覽", "Efficiency Overview", "燃費・電費サマリー")) {
                HStack(spacing: 10) {
                    statTile(
                        title: theme.tr("平均效率", "Avg Efficiency", "平均効率"),
                        value: averageEfficiency.map { String(format: "%.1f", $0) } ?? "--",
                        unit: profile.powertrain.efficiencyUnit,
                        tint: .green
                    )
                    statTile(
                        title: theme.tr("每公里成本", "Cost / km", "1km単価"),
                        value: costPerKm.map { String(format: "%.2f", $0) } ?? "--",
                        unit: "NT$/km",
                        tint: .orange
                    )
                    statTile(
                        title: theme.tr("累計花費", "Total Spend", "累計費用"),
                        value: "\(totalEnergySpend.formatted())",
                        unit: "NT$",
                        tint: theme.routeGlowColor
                    )
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))

                if computedPoints.count >= 2 {
                    let recent = Array(computedPoints.suffix(8))
                    let maxEff = max(1.0, recent.map(\.kmPerUnit).max() ?? 1.0)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(theme.tr("近期效率走勢（\(profile.powertrain.efficiencyUnit)）", "Recent Trend (\(profile.powertrain.efficiencyUnit))", "最近の推移"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(alignment: .bottom, spacing: 8) {
                            ForEach(recent) { pt in
                                VStack(spacing: 3) {
                                    Text(String(format: "%.1f", pt.kmPerUnit))
                                        .font(.caption2.bold().monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(theme.routeGlowColor.gradient)
                                        .frame(height: max(14, CGFloat(pt.kmPerUnit / maxEff) * 68))
                                    Text(pt.date.formatted(.dateTime.month(.defaultDigits).day()))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(height: 102, alignment: .bottom)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section(theme.tr("行車黑盒子統計（\(profile.vehicleMode.localizedName(theme.appLanguage))）", "Trip BlackBox Stats", "走行ログ統計")) {
                let totalKm = matchingTrips.reduce(0.0) { $0 + $1.totalDistanceMeters } / 1000.0
                let maxSpd = matchingTrips.map(\.maxSpeedKmh).max() ?? 0
                let camCount = matchingTrips.reduce(0) { $0 + $1.cameraPassCount }

                LabeledContent(theme.tr("已記錄行程數", "Recorded Trips", "記録トリップ数"), value: "\(matchingTrips.count)")
                LabeledContent(theme.tr("累計導航距離", "Tracked Distance", "累計記録距離"), value: String(format: "%.1f km", totalKm))
                LabeledContent(theme.tr("歷史最高時速", "Peak Speed", "最高速度"), value: String(format: "%.0f km/h", maxSpd))
                LabeledContent(theme.tr("累計測速通過", "Cameras Passed", "取締通過回数"), value: "\(camCount)")
            }

            Section {
                if profile.fuelLogs.isEmpty {
                    Text(theme.tr(
                        "點選右上角「＋」新增兩筆以上滿油／滿電紀錄，即可自動計算平均效率與每公里成本。",
                        "Tap \"+\" to log 2+ fill-ups or charges to compute efficiency & cost/km.",
                        "右上の「＋」から2件以上記録すると平均燃費・電費を自動計算します。"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    ForEach(profile.fuelLogs.sorted { $0.date > $1.date }) { log in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("\(String(format: "%.2f", log.volume)) \(profile.powertrain.volumeUnit)")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                    if log.isFullFill {
                                        Text(theme.tr("滿", "Full", "満"))
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.green.opacity(0.16), in: Capsule())
                                            .foregroundStyle(.green)
                                    }
                                }
                                Text("\(log.date.formatted(date: .abbreviated, time: .omitted)) • \(Int(log.odometerKm).formatted()) km\(log.stationName.isEmpty ? "" : " • \(log.stationName)")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("NT$ \(log.totalCostTWD.formatted())")
                                .font(.caption.weight(.semibold).monospacedDigit())
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                profile.fuelLogs.removeAll { $0.id == log.id }
                                onCommit()
                            } label: {
                                Label(theme.tr("刪除", "Delete", "削除"), systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                Text(profile.powertrain == .electric
                     ? theme.tr("充電紀錄", "Charging Logs", "充電記録")
                     : theme.tr("加油紀錄", "Refuel Logs", "給油記録"))
            }
        }
        .listStyle(.insetGrouped)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("油耗／電耗與統計", "Fuel & Stats", "燃費・統計"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isAddingFuelLog = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(
                    profile.powertrain == .electric
                        ? theme.tr("新增充電紀錄", "Add Charge Log", "充電記録を追加")
                        : theme.tr("新增加油紀錄", "Add Fuel Log", "給油記録を追加")
                )
            }
        }
        .sheet(isPresented: $isAddingFuelLog) {
            AddFuelLogSheet(
                powertrain: profile.powertrain,
                currentOdometerKm: profile.odometerKm,
                theme: theme
            ) { newLog in
                profile.fuelLogs.append(newLog)
                if newLog.odometerKm > profile.odometerKm {
                    profile.odometerKm = newLog.odometerKm
                }
                onCommit()
            }
            .presentationDragIndicator(.visible)
        }
    }

    private func statTile(title: String, value: String, unit: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.headline.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .minimumScaleFactor(0.75)
                .lineLimit(1)
            Text(unit)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct AddFuelLogSheet: View {
    let powertrain: SHVehiclePowertrain
    let currentOdometerKm: Double
    let theme: ThemeManager
    let onAdd: (SHVehicleFuelLog) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var odoText: String = ""
    @State private var volumeText: String = ""
    @State private var costText: String = ""
    @State private var isFullFill: Bool = true
    @State private var stationName: String = ""

    var body: some View {
        NavigationStack {
            Form {
                HStack {
                    Text(theme.tr("目前里程 (km)", "Odometer (km)", "走行距離 (km)"))
                    Spacer()
                    TextField("0", text: $odoText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text(powertrain == .electric
                         ? theme.tr("充電度數 (kWh)", "Energy (kWh)", "充電量 (kWh)")
                         : theme.tr("加油公升 (L)", "Volume (L)", "給油量 (L)"))
                    Spacer()
                    TextField("0.0", text: $volumeText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text(theme.tr("總金額 (NT$)", "Total Cost (NT$)", "合計金額 (NT$)"))
                    Spacer()
                    TextField("0", text: $costText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                Toggle(
                    powertrain == .electric
                        ? theme.tr("本次充飽電（用於計算電耗）", "Full Charge", "満充電")
                        : theme.tr("本次加滿油（用於計算油耗）", "Full Tank", "満タン給油"),
                    isOn: $isFullFill
                )
                TextField(theme.tr("站點名稱（選填）", "Station (Optional)", "スタンド名（任意）"), text: $stationName)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(powertrain == .electric
                             ? theme.tr("新增充電紀錄", "Add Charge Log", "充電記録を追加")
                             : theme.tr("新增加油紀錄", "Add Fuel Log", "給油記録を追加"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("取消", "Cancel", "キャンセル")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    let parsedOdo = Double(odoText.trimmingCharacters(in: .whitespacesAndNewlines))
                    let parsedVol = Double(volumeText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                    Button(theme.tr("儲存", "Save", "保存")) {
                        guard let odo = parsedOdo, odo >= 0, parsedVol > 0 else { return }
                        let cost = Int(costText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                        onAdd(SHVehicleFuelLog(
                            date: .now,
                            odometerKm: odo,
                            volume: parsedVol,
                            totalCostTWD: cost,
                            isFullFill: isFullFill,
                            stationName: stationName.trimmingCharacters(in: .whitespacesAndNewlines)
                        ))
                        dismiss()
                    }
                    .disabled(parsedOdo == nil || (parsedOdo ?? -1) < 0 || parsedVol <= 0)
                }
            }
            .onAppear {
                odoText = String(Int(currentOdometerKm.rounded()))
            }
        }
    }
}

// MARK: - Module 3: Per-Vehicle Routing Preferences & Height/Weight Clearance View

struct VehicleRoutingRulesView: View {
    @Binding var profile: SHManagedVehicleProfile
    let theme: ThemeManager
    let onCommitAndApply: () -> Void

    var body: some View {
        Form {
            Section {
                Toggle(
                    theme.tr("切換至本車時自動套用專屬設定", "Auto-Apply When Selecting Vehicle", "この車両選択時に自動適用"),
                    isOn: Binding(
                        get: { profile.routingRules.enabled },
                        set: { profile.routingRules.enabled = $0; onCommitAndApply() }
                    )
                )
            }

            Section(theme.tr("專屬路線偏好", "Routing Preferences", "ルート設定")) {
                Toggle(
                    theme.tr("避開收費／國道", "Avoid Tolls / Freeways", "有料道路を回避"),
                    isOn: Binding(
                        get: { profile.routingRules.avoidTolls },
                        set: { profile.routingRules.avoidTolls = $0; onCommitAndApply() }
                    )
                )
                Toggle(
                    theme.tr("減少紅綠燈", "Fewer Traffic Lights", "信号を減らす"),
                    isOn: Binding(
                        get: { profile.routingRules.fewerTrafficLights },
                        set: { profile.routingRules.fewerTrafficLights = $0; onCommitAndApply() }
                    )
                )
                Toggle(
                    theme.tr("避開狹窄巷弄", "Avoid Narrow Alleys", "狭い路地を回避"),
                    isOn: Binding(
                        get: { profile.routingRules.avoidNarrowAlleys },
                        set: { profile.routingRules.avoidNarrowAlleys = $0; onCommitAndApply() }
                    )
                )
                if profile.vehicleMode == .bigBike {
                    Toggle(
                        theme.tr("大型重機開放國道", "Allow BigBike on Freeways", "大型バイク高速許可"),
                        isOn: Binding(
                            get: { profile.routingRules.unlockBigBikeFreeway },
                            set: { profile.routingRules.unlockBigBikeFreeway = $0; onCommitAndApply() }
                        )
                    )
                }
                Toggle(
                    theme.tr("納入離線歷史路況權重", "Use Offline Traffic Weights", "オフライン渋滞を考慮"),
                    isOn: Binding(
                        get: { profile.routingRules.useOfflineTraffic },
                        set: { profile.routingRules.useOfflineTraffic = $0; onCommitAndApply() }
                    )
                )
            }
            .disabled(!profile.routingRules.enabled)

            Section(theme.tr("限高與車重警戒", "Height & Weight Clearance", "高さ・重量制限")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(theme.tr("車身總高", "Vehicle Height", "車高"), systemImage: "arrow.up.and.down")
                        Spacer()
                        Text(String(format: "%.1f m", profile.routingRules.vehicleHeightMeters))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(theme.routeGlowColor)
                    }
                    Slider(
                        value: Binding(
                            get: { profile.routingRules.vehicleHeightMeters },
                            set: {
                                profile.routingRules.vehicleHeightMeters = ($0 * 10).rounded() / 10
                                onCommitAndApply()
                            }
                        ),
                        in: 1.0...4.5,
                        step: 0.1
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(theme.tr("車身總重", "Vehicle Weight", "車重"), systemImage: "scalemass.fill")
                        Spacer()
                        Text(String(format: "%.2f t", profile.routingRules.vehicleWeightTons))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(theme.routeGlowColor)
                    }
                    Slider(
                        value: Binding(
                            get: { profile.routingRules.vehicleWeightTons },
                            set: {
                                profile.routingRules.vehicleWeightTons = ($0 * 20).rounded() / 20
                                onCommitAndApply()
                            }
                        ),
                        in: 0.1...15.0,
                        step: 0.05
                    )
                }
            }
            .disabled(!profile.routingRules.enabled)
        }
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("專屬導航與限高限重", "Routing & Clearance", "ルート・高さ制限"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
