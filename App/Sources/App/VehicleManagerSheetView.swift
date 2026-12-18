import SwiftUI
import ShioriMapCoreSwift

/// Saved vehicle entry for Shiori Vehicle Management (extensible foundation for maintenance, specs & routing rules).
public struct SHManagedVehicleProfile: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID = UUID()
    public var name: String
    public var vehicleMode: SHVehicleMode
    public var licensePlate: String
    public var notes: String

    public init(
        id: UUID = UUID(),
        name: String,
        vehicleMode: SHVehicleMode,
        licensePlate: String = "",
        notes: String = ""
    ) {
        self.id = id
        self.name = name
        self.vehicleMode = vehicleMode
        self.licensePlate = licensePlate
        self.notes = notes
    }
}

/// Vehicle Management sheet opened by long-pressing the HUD vehicle orb.
public struct VehicleManagerSheetView: View {
    public let nav: NavSessionController
    public let theme: ThemeManager

    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [SHManagedVehicleProfile] = []
    @State private var activeProfileID: UUID? = nil
    @State private var isPresentingEditor: Bool = false
    @State private var editingProfile: SHManagedVehicleProfile? = nil

    private static let storageKey = "shiori.vehicles.garage.v1"
    private static let activeIDKey = "shiori.vehicles.activeProfileID.v1"

    public init(nav: NavSessionController, theme: ThemeManager) {
        self.nav = nav
        self.theme = theme
    }

    public var body: some View {
        NavigationStack {
            List {
                // Active driving mode quick selector
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: nav.preferences.vehicle.sfSymbolName)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(theme.routeGlowColor.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(theme.tr("目前使用車種", "Active Vehicle Mode", "現在の車種"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(nav.preferences.vehicle.localizedName(theme.appLanguage))
                                .font(.headline)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)

                    Picker(
                        theme.tr("快速切換車種", "Quick Switch", "車種切替"),
                        selection: Binding(
                            get: { nav.preferences.vehicle },
                            set: { nav.setVehicleMode($0) }
                        )
                    ) {
                        ForEach(SHVehicleMode.allCases) { mode in
                            Text(mode.localizedName(theme.appLanguage)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text(theme.tr("目前車輛狀態", "Current Mode", "現在のステータス"))
                }

                // Saved Garage Profiles
                Section {
                    if profiles.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(theme.tr("尚未新增自訂車輛", "No Saved Vehicles", "登録済みの車両がありません"))
                                .font(.subheadline.weight(.semibold))
                            Text(theme.tr(
                                "點選右上角「＋」新增常用車輛（汽車、大型重機或機車），即可快速切換並管理車輛資訊。",
                                "Tap \"+\" to add your vehicles for quick switching and future vehicle tracking.",
                                "右上の「＋」からよく使う車両を登録できます。"
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    } else {
                        ForEach(profiles) { profile in
                            let isSelected = (activeProfileID == profile.id && nav.preferences.vehicle == profile.vehicleMode)
                            Button {
                                selectProfile(profile)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: profile.vehicleMode.sfSymbolName)
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .frame(width: 36, height: 36)
                                        .background(
                                            isSelected ? theme.routeGlowColor : Color.secondary.opacity(0.16),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(profile.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            if !profile.licensePlate.isEmpty {
                                                Text(profile.licensePlate)
                                                    .font(.caption2.weight(.semibold).monospaced())
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                                            }
                                        }
                                        Text(profile.vehicleMode.localizedName(theme.appLanguage) + (profile.notes.isEmpty ? "" : " • \(profile.notes)"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(theme.routeGlowColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    deleteProfile(profile)
                                } label: {
                                    Label(theme.tr("刪除", "Delete", "削除"), systemImage: "trash")
                                }
                                Button {
                                    editingProfile = profile
                                    isPresentingEditor = true
                                } label: {
                                    Label(theme.tr("編輯", "Edit", "編集"), systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                        }
                    }
                } header: {
                    Text(theme.tr("我的車庫", "My Garage", "マイガレージ"))
                }

                // Planned expandable vehicle modules placeholder
                Section {
                    Label(theme.tr("保養里程與提醒（規劃中）", "Maintenance & Service Log (Planned)", "整備記録・リマインダー（予定）"), systemImage: "wrench.and.screwdriver")
                        .foregroundStyle(.secondary)
                    Label(theme.tr("油耗／電耗與行車統計（規劃中）", "Fuel / Energy Statistics (Planned)", "燃費・電費統計（予定）"), systemImage: "fuelpump")
                        .foregroundStyle(.secondary)
                    Label(theme.tr("各車獨立導航偏好與限高限重（規劃中）", "Per-Vehicle Routing & Clearance Rules (Planned)", "車両別ルート設定・高さ制限（予定）"), systemImage: "slider.horizontal.3")
                        .foregroundStyle(.secondary)
                } header: {
                    Text(theme.tr("進階管理模組", "Upcoming Modules", "拡張機能"))
                }
            }
            .listStyle(.insetGrouped)
            .containerBackground(.background, for: .navigation)
            .navigationTitle(theme.tr("車輛管理", "Vehicle Manager", "車両管理"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(theme.tr("關閉", "Close", "閉じる")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editingProfile = nil
                        isPresentingEditor = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(theme.tr("新增車輛", "Add Vehicle", "車両を追加"))
                }
            }
            .onAppear {
                loadProfiles()
            }
            .sheet(isPresented: $isPresentingEditor) {
                VehicleProfileEditorSheet(
                    existing: editingProfile,
                    defaultMode: nav.preferences.vehicle,
                    theme: theme
                ) { saved in
                    upsertProfile(saved)
                }
            }
        }
    }

    private func loadProfiles() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([SHManagedVehicleProfile].self, from: data) {
            profiles = decoded
        }
        if let rawID = UserDefaults.standard.string(forKey: Self.activeIDKey) {
            activeProfileID = UUID(uuidString: rawID)
        }
    }

    private func saveProfiles() {
        if let encoded = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(encoded, forKey: Self.storageKey)
        }
        UserDefaults.standard.set(activeProfileID?.uuidString, forKey: Self.activeIDKey)
    }

    private func selectProfile(_ profile: SHManagedVehicleProfile) {
        activeProfileID = profile.id
        nav.setVehicleMode(profile.vehicleMode)
        saveProfiles()
    }

    private func upsertProfile(_ profile: SHManagedVehicleProfile) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        activeProfileID = profile.id
        nav.setVehicleMode(profile.vehicleMode)
        saveProfiles()
    }

    private func deleteProfile(_ profile: SHManagedVehicleProfile) {
        profiles.removeAll { $0.id == profile.id }
        if activeProfileID == profile.id {
            activeProfileID = nil
        }
        saveProfiles()
    }
}

private struct VehicleProfileEditorSheet: View {
    let existing: SHManagedVehicleProfile?
    let theme: ThemeManager
    let onSave: (SHManagedVehicleProfile) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var vehicleMode: SHVehicleMode
    @State private var licensePlate: String
    @State private var notes: String

    init(
        existing: SHManagedVehicleProfile?,
        defaultMode: SHVehicleMode,
        theme: ThemeManager,
        onSave: @escaping (SHManagedVehicleProfile) -> Void
    ) {
        self.existing = existing
        self.theme = theme
        self.onSave = onSave
        self._name = State(initialValue: existing?.name ?? "")
        self._vehicleMode = State(initialValue: existing?.vehicleMode ?? defaultMode)
        self._licensePlate = State(initialValue: existing?.licensePlate ?? "")
        self._notes = State(initialValue: existing?.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(theme.tr("基本資料", "Basic Info", "基本情報")) {
                    TextField(theme.tr("車輛名稱（例如：通勤白牌、假日重機）", "Vehicle Name", "車両名"), text: $name)
                    Picker(theme.tr("車種", "Type", "車種"), selection: $vehicleMode) {
                        ForEach(SHVehicleMode.allCases) { mode in
                            Label(mode.localizedName(theme.appLanguage), systemImage: mode.sfSymbolName).tag(mode)
                        }
                    }
                    TextField(theme.tr("車牌號碼（選填）", "License Plate (Optional)", "ナンバー（任意）"), text: $licensePlate)
                        .textInputAutocapitalization(.characters)
                    TextField(theme.tr("備註（選填）", "Notes (Optional)", "メモ（任意）"), text: $notes)
                }
            }
            .containerBackground(.background, for: .navigation)
            .navigationTitle(existing == nil
                             ? theme.tr("新增車輛", "Add Vehicle", "車両を追加")
                             : theme.tr("編輯車輛", "Edit Vehicle", "車両を編集"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("取消", "Cancel", "キャンセル")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("儲存", "Save", "保存")) {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalName = trimmed.isEmpty ? vehicleMode.localizedName(theme.appLanguage) : trimmed
                        let profile = SHManagedVehicleProfile(
                            id: existing?.id ?? UUID(),
                            name: finalName,
                            vehicleMode: vehicleMode,
                            licensePlate: licensePlate.trimmingCharacters(in: .whitespacesAndNewlines),
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        onSave(profile)
                        dismiss()
                    }
                }
            }
        }
    }
}
