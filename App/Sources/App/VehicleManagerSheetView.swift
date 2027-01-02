import SwiftUI
import UniformTypeIdentifiers
#if canImport(SceneKit)
import SceneKit

/// One-shot transfer container for moving a newly constructed `SCNScene` from a background loader task to `@MainActor`.
private struct SHUncheckedSceneBox: @unchecked Sendable {
    let scene: SCNScene
}
#endif
import ShioriMapCoreSwift

/// Saved vehicle entry for Shiori Vehicle Management (3D `.glb` model, maintenance, fuel/energy stats & routing rules).
public struct SHManagedVehicleProfile: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID = UUID()
    public var name: String
    public var brand: String
    public var modelName: String
    public var vehicleMode: SHVehicleMode
    public var licensePlate: String
    public var notes: String
    public var displacementCC: Int
    public var fuelTankLiters: Double
    public var batteryKwh: Double
    public var officialEfficiency: Double
    public var modelFileName: String?
    public var puckImageFileName: String?
    public var modelYawOffsetDeg: Int
    public var useTopDownModelAsMapPuck: Bool
    public var odometerKm: Double
    public var powertrain: SHVehiclePowertrain
    public var maintenanceReminders: [SHVehicleMaintenanceItem]
    public var maintenanceLogs: [SHVehicleServiceLog]
    public var fuelLogs: [SHVehicleFuelLog]
    public var routingRules: SHVehicleRoutingRuleSet

    public init(
        id: UUID = UUID(),
        name: String,
        brand: String = "",
        modelName: String = "",
        vehicleMode: SHVehicleMode,
        licensePlate: String = "",
        notes: String = "",
        displacementCC: Int = 0,
        fuelTankLiters: Double = 0,
        batteryKwh: Double = 0,
        officialEfficiency: Double = 0,
        modelFileName: String? = nil,
        puckImageFileName: String? = nil,
        modelYawOffsetDeg: Int = 0,
        useTopDownModelAsMapPuck: Bool = false,
        odometerKm: Double = 0,
        powertrain: SHVehiclePowertrain = .gasoline,
        maintenanceReminders: [SHVehicleMaintenanceItem]? = nil,
        maintenanceLogs: [SHVehicleServiceLog] = [],
        fuelLogs: [SHVehicleFuelLog] = [],
        routingRules: SHVehicleRoutingRuleSet? = nil
    ) {
        self.id = id
        self.name = name
        self.brand = brand
        self.modelName = modelName
        self.vehicleMode = vehicleMode
        self.licensePlate = licensePlate
        self.notes = notes
        self.displacementCC = max(0, displacementCC)
        self.fuelTankLiters = max(0, fuelTankLiters)
        self.batteryKwh = max(0, batteryKwh)
        self.officialEfficiency = max(0, officialEfficiency)
        self.modelFileName = modelFileName
        self.puckImageFileName = puckImageFileName
        self.modelYawOffsetDeg = modelYawOffsetDeg
        self.useTopDownModelAsMapPuck = useTopDownModelAsMapPuck
        self.odometerKm = max(0, odometerKm)
        self.powertrain = powertrain
        self.maintenanceReminders = maintenanceReminders ?? SHVehicleMaintenanceItem.defaultPresets(for: vehicleMode, odometerKm: odometerKm)
        self.maintenanceLogs = maintenanceLogs
        self.fuelLogs = fuelLogs
        self.routingRules = routingRules ?? SHVehicleRoutingRuleSet.defaultRules(for: vehicleMode)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, brand, modelName, vehicleMode, licensePlate, notes
        case displacementCC, fuelTankLiters, batteryKwh, officialEfficiency
        case modelFileName, puckImageFileName, modelYawOffsetDeg, useTopDownModelAsMapPuck
        case odometerKm, powertrain, maintenanceReminders, maintenanceLogs, fuelLogs, routingRules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decode(String.self, forKey: .name)
        self.brand = try c.decodeIfPresent(String.self, forKey: .brand) ?? ""
        self.modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? ""
        let mode = try c.decode(SHVehicleMode.self, forKey: .vehicleMode)
        self.vehicleMode = mode
        self.licensePlate = try c.decodeIfPresent(String.self, forKey: .licensePlate) ?? ""
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.displacementCC = try c.decodeIfPresent(Int.self, forKey: .displacementCC) ?? 0
        self.fuelTankLiters = try c.decodeIfPresent(Double.self, forKey: .fuelTankLiters) ?? 0
        self.batteryKwh = try c.decodeIfPresent(Double.self, forKey: .batteryKwh) ?? 0
        self.officialEfficiency = try c.decodeIfPresent(Double.self, forKey: .officialEfficiency) ?? 0
        self.modelFileName = try c.decodeIfPresent(String.self, forKey: .modelFileName)
        self.puckImageFileName = try c.decodeIfPresent(String.self, forKey: .puckImageFileName)
        self.modelYawOffsetDeg = try c.decodeIfPresent(Int.self, forKey: .modelYawOffsetDeg) ?? 0
        self.useTopDownModelAsMapPuck = try c.decodeIfPresent(Bool.self, forKey: .useTopDownModelAsMapPuck) ?? false
        let odo = try c.decodeIfPresent(Double.self, forKey: .odometerKm) ?? 0
        self.odometerKm = odo
        self.powertrain = try c.decodeIfPresent(SHVehiclePowertrain.self, forKey: .powertrain) ?? .gasoline
        self.maintenanceReminders = try c.decodeIfPresent([SHVehicleMaintenanceItem].self, forKey: .maintenanceReminders)
            ?? SHVehicleMaintenanceItem.defaultPresets(for: mode, odometerKm: odo)
        self.maintenanceLogs = try c.decodeIfPresent([SHVehicleServiceLog].self, forKey: .maintenanceLogs) ?? []
        self.fuelLogs = try c.decodeIfPresent([SHVehicleFuelLog].self, forKey: .fuelLogs) ?? []
        self.routingRules = try c.decodeIfPresent(SHVehicleRoutingRuleSet.self, forKey: .routingRules)
            ?? SHVehicleRoutingRuleSet.defaultRules(for: mode)
    }

    public var dueMaintenanceCount: Int {
        maintenanceReminders.filter { $0.urgency(currentOdometerKm: odometerKm) >= .dueSoon }.count
    }

    public var highestMaintenanceUrgency: SHMaintenanceUrgency {
        maintenanceReminders.map { $0.urgency(currentOdometerKm: odometerKm) }.max() ?? .ok
    }
}

/// Vehicle Management sheet opened by long-pressing the HUD vehicle orb.
public struct VehicleManagerSheetView: View {
    public let nav: NavSessionController
    public let theme: ThemeManager

    private enum VehicleEditorDestination: Identifiable {
        case add
        case edit(SHManagedVehicleProfile)

        var id: String {
            switch self {
            case .add: return "add-vehicle"
            case .edit(let profile): return "edit-\(profile.id.uuidString)"
            }
        }

        var existingProfile: SHManagedVehicleProfile? {
            if case .edit(let profile) = self { return profile }
            return nil
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var profiles: [SHManagedVehicleProfile] = []
    @State private var activeProfileID: UUID? = nil
    @State private var editorDestination: VehicleEditorDestination? = nil
    @State private var pendingDeleteProfile: SHManagedVehicleProfile? = nil
    #if canImport(SceneKit) && canImport(UIKit)
    @State private var showcaseScene: SCNScene? = nil
    @State private var showcaseCacheKey: String = ""
    @State private var showcaseLoadTask: Task<Void, Never>? = nil
    @State private var isPresentingFullScreen3D: Bool = false
    #endif

    private static let storageKey = "shiori.vehicles.garage.v1"
    private static let activeIDKey = "shiori.vehicles.activeProfileID.v1"

    /// Synchronizes the map's custom top-down 3D puck when switching vehicle mode from the main HUD orb.
    @MainActor
    public static func syncCustomPuck(for vehicleMode: SHVehicleMode, theme: ThemeManager) {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let savedProfiles = try? JSONDecoder().decode([SHManagedVehicleProfile].self, from: data) else {
            return
        }
        let currentActiveID = UserDefaults.standard.string(forKey: activeIDKey).flatMap(UUID.init(uuidString:))
        let chosen = savedProfiles.first(where: { $0.id == currentActiveID && $0.vehicleMode == vehicleMode })
            ?? savedProfiles.first(where: { $0.vehicleMode == vehicleMode && $0.useTopDownModelAsMapPuck && $0.puckImageFileName != nil })
            ?? savedProfiles.first(where: { $0.vehicleMode == vehicleMode })

        if let chosen {
            UserDefaults.standard.set(chosen.id.uuidString, forKey: activeIDKey)
            if chosen.useTopDownModelAsMapPuck, let puckFile = chosen.puckImageFileName {
                theme.setActiveCustomPuck(fileName: puckFile)
            } else {
                theme.setActiveCustomPuck(fileName: nil)
            }
        } else {
            theme.setActiveCustomPuck(fileName: nil)
        }
    }

    public init(nav: NavSessionController, theme: ThemeManager) {
        self.nav = nav
        self.theme = theme
    }

    private var selectedProfileIndex: Int? {
        if let activeProfileID, let idx = profiles.firstIndex(where: { $0.id == activeProfileID }) {
            return idx
        }
        if let idx = profiles.firstIndex(where: { $0.vehicleMode == nav.preferences.vehicle }) {
            return idx
        }
        return profiles.isEmpty ? nil : 0
    }

    private var selectedProfile: SHManagedVehicleProfile? {
        selectedProfileIndex.map { profiles[$0] }
    }

    public var body: some View {
        NavigationStack {
            List {
                // Direct 3D Vehicle Garage Showcase (displayed whenever >= 1 vehicle has been added;
                // renders imported .glb or sleek default matte-black 3D template silhouette)
                #if canImport(SceneKit) && canImport(UIKit)
                if let current = selectedProfile {
                    Section {
                        ZStack {
                            if let scene = showcaseScene {
                                SHVehicle3DPreviewView(
                                    scene: scene,
                                    yawOffsetDeg: current.modelFileName != nil ? current.modelYawOffsetDeg : 0,
                                    isDark: theme.effectiveDarkMapMode,
                                    interactionStyle: .horizontalOnly
                                )
                            } else {
                                ZStack {
                                    (theme.effectiveDarkMapMode ? Color(hex: "#0F172A") : Color(hex: "#E2E8F0"))
                                    VStack(spacing: 8) {
                                        ProgressView()
                                        Text(theme.tr("載入 3D 展台...", "Loading 3D showcase...", "3Dガレージを読み込み中..."))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }

                            VStack {
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(current.name)
                                                .font(.headline.weight(.bold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.85)
                                            if !current.licensePlate.isEmpty {
                                                Text(current.licensePlate)
                                                    .font(.caption2.weight(.bold).monospaced())
                                                    .foregroundStyle(.white.opacity(0.92))
                                                    .lineLimit(1)
                                                    .fixedSize()
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(.white.opacity(0.18), in: Capsule())
                                            }
                                        }
                                        HStack(spacing: 6) {
                                            Text(current.modelFileName != nil
                                                 ? theme.tr("自訂 3D 模型", "Custom 3D Model", "カスタム3Dモデル")
                                                 : theme.tr("預設黑色模板", "Default Black Template", "標準ブラックモデル"))
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.white.opacity(0.85))
                                                .lineLimit(1)
                                            if current.odometerKm > 0 {
                                                Text("• \(Int(current.odometerKm).formatted()) km")
                                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                                    .foregroundStyle(.white.opacity(0.85))
                                                    .lineLimit(1)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .layoutPriority(0)

                                    Spacer(minLength: 4)

                                    Button {
                                        editorDestination = .edit(current)
                                    } label: {
                                        Label(theme.tr("編輯", "Edit", "編集"), systemImage: "pencil")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                            .fixedSize()
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(.black.opacity(0.56), in: Capsule())
                                            .frame(minHeight: 44, alignment: .top)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .layoutPriority(1)
                                }

                                Spacer()

                                HStack(spacing: 6) {
                                    if profiles.count >= 2, let curIdx = selectedProfileIndex {
                                        HStack(spacing: 0) {
                                            Button {
                                                let prevIdx = (curIdx - 1 + profiles.count) % profiles.count
                                                selectProfile(profiles[prevIdx])
                                            } label: {
                                                Image(systemName: "chevron.left")
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(.white)
                                                    .frame(width: 28, height: 28)
                                                    .background(.black.opacity(0.56), in: Circle())
                                                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                                    .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel(theme.tr("上一輛車", "Previous Vehicle", "前の車両"))

                                            Text("\(curIdx + 1)/\(profiles.count)")
                                                .font(.caption2.weight(.bold).monospacedDigit())
                                                .foregroundStyle(.white.opacity(0.92))
                                                .lineLimit(1)
                                                .fixedSize()
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 4)
                                                .background(.black.opacity(0.48), in: Capsule())

                                            Button {
                                                let nextIdx = (curIdx + 1) % profiles.count
                                                selectProfile(profiles[nextIdx])
                                            } label: {
                                                Image(systemName: "chevron.right")
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(.white)
                                                    .frame(width: 28, height: 28)
                                                    .background(.black.opacity(0.56), in: Circle())
                                                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                                    .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel(theme.tr("下一輛車", "Next Vehicle", "次の車両"))
                                        }
                                    } else {
                                        Label(
                                            theme.tr("左右滑動旋轉", "Swipe Left / Right", "左右スワイプで回転"),
                                            systemImage: "arrow.left.and.right"
                                        )
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(.black.opacity(0.48), in: Capsule())
                                    }

                                    Spacer()

                                    Button {
                                        isPresentingFullScreen3D = true
                                    } label: {
                                        Label(
                                            theme.tr("全螢幕", "Full Screen", "全画面"),
                                            systemImage: "arrow.up.left.and.arrow.down.right"
                                        )
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .fixedSize()
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(.black.opacity(0.56), in: Capsule())
                                        .frame(minHeight: 44, alignment: .bottom)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(10)
                        }
                        .frame(height: verticalSizeClass == .compact ? 168 : 244)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
                    } header: {
                        Text(theme.tr("3D 車庫展台", "3D Garage Showcase", "3Dガレージ"))
                    }
                }
                #endif

                // Active driving mode quick selector
                Section {
                    HStack(spacing: 12) {
                        SHVehicleModeGlyph(mode: nav.preferences.vehicle, style: .badge, iconSize: 20)
                            .foregroundStyle(theme.routeGlowForegroundColor)
                            .frame(width: 46, height: 46)
                            .background(theme.routeGlowColor.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .accessibilityHidden(true)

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

                    HStack(spacing: 8) {
                        ForEach(SHVehicleMode.allCases) { mode in
                            let isSelected = (nav.preferences.vehicle == mode)
                            Button {
                                #if canImport(UIKit)
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                #endif
                                withAnimation(.spring(duration: 0.24)) {
                                    nav.setVehicleMode(mode)
                                    if let matched = profiles.first(where: { $0.id == activeProfileID && $0.vehicleMode == mode })
                                        ?? profiles.first(where: { $0.vehicleMode == mode }) {
                                        activeProfileID = matched.id
                                        applyRoutingRules(for: matched)
                                    } else {
                                        activeProfileID = nil
                                    }
                                    saveProfiles()
                                    syncActivePuckForSelection()
                                    refreshShowcaseScene()
                                }
                            } label: {
                                SHVehicleModeGlyph(mode: mode, style: .segmented)
                                    .foregroundStyle(isSelected ? theme.routeGlowForegroundColor : Color.primary)
                                    .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                                    .background(
                                        isSelected ? theme.routeGlowColor : Color.secondary.opacity(0.14),
                                        in: Capsule(style: .continuous)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.tr(
                                "切換車種：\(mode.localizedName(theme.appLanguage))",
                                "Switch vehicle: \(mode.localizedName(theme.appLanguage))",
                                "車種切替：\(mode.localizedName(theme.appLanguage))"
                            ))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text(theme.tr("目前車輛狀態", "Current Mode", "現在のステータス"))
                }

                // Saved Garage Profiles
                Section {
                    if profiles.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "car.2.fill")
                                .font(.title)
                                .foregroundStyle(theme.routeGlowColor)
                            Text(theme.tr("尚未新增自訂車輛", "No Saved Vehicles", "登録済みの車両がありません"))
                                .font(.subheadline.weight(.semibold))
                            Text(theme.tr(
                                "新增常用車輛（汽車、大型重機或機車），即可快速切換並管理 3D 模型、保養與油耗。",
                                "Add your vehicles to unlock quick switching, 3D showcase, maintenance, and fuel logs.",
                                "よく使う車両を登録すると、3D表示や整備・燃費管理を利用できます。"
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            Button {
                                editorDestination = .add
                            } label: {
                                Label(theme.tr("新增第一輛愛車", "Add First Vehicle", "車両を追加"), systemImage: "plus.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(theme.routeGlowColor)
                            .foregroundStyle(theme.routeGlowForegroundColor)
                            .padding(.top, 2)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    } else {
                        ForEach(profiles) { profile in
                            let isSelected = (activeProfileID == profile.id && nav.preferences.vehicle == profile.vehicleMode)
                            Button {
                                selectProfile(profile)
                            } label: {
                                HStack(spacing: 12) {
                                    #if canImport(UIKit)
                                    if let puckImg = SHVehicleModelStore.loadPuckImage(fileName: profile.puckImageFileName) {
                                        Image(uiImage: puckImg)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(width: 40, height: 40)
                                            .background(
                                                isSelected ? theme.routeGlowColor.opacity(0.24) : Color.secondary.opacity(0.14),
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            )
                                    } else {
                                        SHVehicleModeGlyph(mode: profile.vehicleMode, style: .badge, iconSize: 16)
                                            .foregroundStyle(isSelected ? theme.routeGlowForegroundColor : Color.primary)
                                            .frame(width: 40, height: 40)
                                            .background(
                                                isSelected ? theme.routeGlowColor : Color.secondary.opacity(0.16),
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            )
                                            .accessibilityHidden(true)
                                    }
                                    #else
                                    SHVehicleModeGlyph(mode: profile.vehicleMode, style: .badge, iconSize: 16)
                                        .foregroundStyle(isSelected ? theme.routeGlowForegroundColor : Color.primary)
                                        .frame(width: 40, height: 40)
                                        .background(
                                            isSelected ? theme.routeGlowColor : Color.secondary.opacity(0.16),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                        .accessibilityHidden(true)
                                    #endif

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(profile.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.85)
                                            if profile.modelFileName != nil {
                                                Text(profile.useTopDownModelAsMapPuck
                                                     ? theme.tr("3D 車標", "3D Puck", "3Dアイコン")
                                                     : "3D")
                                                    .font(.caption2.weight(.bold))
                                                    .lineLimit(1)
                                                    .fixedSize()
                                                    .foregroundStyle(profile.useTopDownModelAsMapPuck ? theme.routeGlowForegroundColor : theme.routeGlowColor)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        profile.useTopDownModelAsMapPuck ? theme.routeGlowColor : theme.routeGlowColor.opacity(0.16),
                                                        in: Capsule()
                                                    )
                                            }
                                        }
                                        HStack(spacing: 6) {
                                            if !profile.licensePlate.isEmpty {
                                                Text(profile.licensePlate)
                                                    .font(.caption2.weight(.semibold).monospaced())
                                                    .lineLimit(1)
                                                    .fixedSize()
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1.5)
                                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                                            }
                                            Text(profile.vehicleMode.localizedName(theme.appLanguage) + (profile.notes.isEmpty ? "" : " • \(profile.notes)"))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(theme.routeGlowColor)
                                    }

                                    Button {
                                        editorDestination = .edit(profile)
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 30, height: 30)
                                            .background(Color.secondary.opacity(0.14), in: Circle())
                                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(theme.tr("編輯車輛：\(profile.name)", "Edit Vehicle: \(profile.name)", "車両を編集：\(profile.name)"))
                                }
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDeleteProfile = profile
                                } label: {
                                    Label(theme.tr("刪除", "Delete", "削除"), systemImage: "trash")
                                }
                                Button {
                                    editorDestination = .edit(profile)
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

                // Advanced Vehicle Management Modules (Maintenance, Fuel/Energy Stats, Per-Vehicle Routing & Clearance)
                Section {
                    if let idx = selectedProfileIndex {
                        let current = profiles[idx]
                        let targetID = current.id
                        let profileBinding = Binding<SHManagedVehicleProfile>(
                            get: { profiles.first(where: { $0.id == targetID }) ?? current },
                            set: { updated in
                                if let i = profiles.firstIndex(where: { $0.id == targetID }) {
                                    profiles[i] = updated
                                }
                            }
                        )

                        NavigationLink {
                            VehicleMaintenanceView(profile: profileBinding, theme: theme) {
                                saveProfiles()
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "wrench.and.screwdriver.fill")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(theme.tr("保養里程與提醒", "Maintenance & Reminders", "整備記録・リマインダー"))
                                        .font(.subheadline.weight(.medium))
                                    Text("\(Int(current.odometerKm).formatted()) km • \(current.maintenanceReminders.count) \(theme.tr("項週期", "items", "項目"))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if current.dueMaintenanceCount > 0 {
                                    let tint: Color = current.highestMaintenanceUrgency == .overdue ? .red : .orange
                                    Text("\(current.dueMaintenanceCount)")
                                        .font(.caption2.weight(.bold).monospacedDigit())
                                        .lineLimit(1)
                                        .fixedSize()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(tint, in: Capsule())
                                }
                            }
                        }

                        NavigationLink {
                            VehicleEnergyStatsView(profile: profileBinding, theme: theme) {
                                saveProfiles()
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: current.powertrain == .electric ? "bolt.car.fill" : "fuelpump.fill")
                                    .foregroundStyle(.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(theme.tr("油耗／電耗與行車統計", "Fuel / Energy & Trip Stats", "燃費・電費・走行統計"))
                                        .font(.subheadline.weight(.medium))
                                    Text("\(current.powertrain.localizedName(theme.appLanguage)) • \(current.fuelLogs.count) \(theme.tr("筆紀錄", "logs", "件"))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        NavigationLink {
                            VehicleRoutingRulesView(profile: profileBinding, theme: theme) {
                                saveProfiles()
                                if let updated = profiles.first(where: { $0.id == targetID }) {
                                    applyRoutingRules(for: updated)
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "slider.horizontal.3")
                                    .foregroundStyle(theme.routeGlowColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(theme.tr("各車獨立導航偏好與限高限重", "Per-Vehicle Routing & Clearance", "車両別ルート・高さ制限"))
                                        .font(.subheadline.weight(.medium))
                                    let hStr = String(format: "%.1f", current.routingRules.vehicleHeightMeters)
                                    let wStr = String(format: "%.2f", current.routingRules.vehicleWeightTons)
                                    let statusStr = current.routingRules.enabled ? theme.tr("自動套用", "Auto", "自動") : theme.tr("停用", "Off", "オフ")
                                    Text(theme.tr("車高 \(hStr)m • 車重 \(wStr)t • \(statusStr)", "H \(hStr)m • W \(wStr)t • \(statusStr)", "車高 \(hStr)m • 車重 \(wStr)t • \(statusStr)"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        Text(theme.tr(
                            "請先點選右上角「＋」新增車輛，即可使用 3D 展台、保養提醒、油耗統計與專屬導航規則。",
                            "Tap \"+\" above to add a vehicle first to unlock the 3D showcase, maintenance, stats, and routing rules.",
                            "右上の「＋」から車両を登録すると、3D表示や整備・燃費管理が使えます。"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(theme.tr("車輛進階管理", "Vehicle Modules", "車両管理機能"))
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle(theme.tr("車輛管理", "Vehicle Manager", "車両管理"))
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                theme.tr("確定要刪除此車輛？", "Delete this vehicle?", "この車両を削除しますか？"),
                isPresented: Binding(
                    get: { pendingDeleteProfile != nil },
                    set: { if !$0 { pendingDeleteProfile = nil } }
                ),
                presenting: pendingDeleteProfile
            ) { profile in
                Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {
                    pendingDeleteProfile = nil
                }
                Button(theme.tr("刪除", "Delete", "削除"), role: .destructive) {
                    pendingDeleteProfile = nil
                    deleteProfile(profile)
                }
            } message: { profile in
                Text(theme.tr(
                    "刪除「\(profile.name)」後將一併移除該車輛的保養、油耗與 3D 模型資料。",
                    "Deleting \"\(profile.name)\" removes all maintenance, fuel logs, and 3D model files.",
                    "「\(profile.name)」の整備記録、燃費履歴、3Dモデルデータも削除されます。"
                ))
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(theme.tr("關閉", "Close", "閉じる")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editorDestination = .add
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(theme.tr("新增車輛", "Add Vehicle", "車両を追加"))
                }
            }
            .onAppear {
                loadProfiles()
                refreshShowcaseScene()
            }
            .onDisappear {
                #if canImport(SceneKit) && canImport(UIKit)
                showcaseLoadTask?.cancel()
                showcaseLoadTask = nil
                #endif
            }
            .sheet(item: $editorDestination) { destination in
                VehicleProfileEditorSheet(
                    existing: destination.existingProfile,
                    defaultMode: nav.preferences.vehicle,
                    theme: theme,
                    onSave: { saved in
                        upsertProfile(saved)
                    },
                    onDelete: destination.existingProfile.map { profileToDelete in
                        {
                            deleteProfile(profileToDelete)
                        }
                    }
                )
                .presentationDragIndicator(.visible)
            }
            #if canImport(SceneKit) && canImport(UIKit)
            .fullScreenCover(isPresented: $isPresentingFullScreen3D) {
                if let current = selectedProfile, let scene = showcaseScene {
                    SHVehicleFullScreen3DInspectorView(
                        title: current.name,
                        subtitle: current.licensePlate,
                        scene: scene,
                        yawOffsetDeg: current.modelFileName != nil ? current.modelYawOffsetDeg : 0,
                        theme: theme
                    )
                }
            }
            #endif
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

    private func syncActivePuckForSelection() {
        if let activeID = activeProfileID,
           let active = profiles.first(where: { $0.id == activeID }),
           active.useTopDownModelAsMapPuck,
           let puckFile = active.puckImageFileName {
            theme.setActiveCustomPuck(fileName: puckFile)
        } else {
            theme.setActiveCustomPuck(fileName: nil)
        }
    }

    private func applyRoutingRules(for profile: SHManagedVehicleProfile) {
        let r = profile.routingRules
        guard r.enabled else { return }
        var next = nav.preferences
        next.vehicle = profile.vehicleMode
        next.avoidTolls = r.avoidTolls
        next.fewerTrafficLights = r.fewerTrafficLights
        next.avoidNarrowAlleys = r.avoidNarrowAlleys
        next.unlockBigBikeFreeway = (profile.vehicleMode == .bigBike) ? r.unlockBigBikeFreeway : false
        next.useOfflineTraffic = r.useOfflineTraffic
        nav.preferences = next
        nav.applyVehicleClearance(heightMeters: r.vehicleHeightMeters, weightTons: r.vehicleWeightTons)
    }

    private func refreshShowcaseScene() {
        #if canImport(SceneKit) && canImport(UIKit)
        guard let current = selectedProfile else {
            showcaseLoadTask?.cancel()
            showcaseLoadTask = nil
            showcaseScene = nil
            showcaseCacheKey = ""
            return
        }
        let key = "\(current.id.uuidString)_\(current.modelFileName ?? "default")_\(current.vehicleMode.rawValue)"
        guard key != showcaseCacheKey || showcaseScene == nil else { return }
        showcaseCacheKey = key
        showcaseLoadTask?.cancel()

        if let modelName = current.modelFileName,
           let url = SHVehicleModelStore.fileURL(for: modelName) {
            let mode = current.vehicleMode
            showcaseScene = nil
            showcaseLoadTask = Task {
                let data: Data? = await Task.detached(priority: .userInitiated) {
                    try? Data(contentsOf: url)
                }.value
                guard !Task.isCancelled, showcaseCacheKey == key else { return }
                if let data, let scene = try? SHVehicleGLBLoader.loadScene(from: data) {
                    showcaseScene = scene
                } else {
                    showcaseScene = SHVehicleGLBLoader.makeDefaultBlackTemplateScene(for: mode)
                }
            }
        } else {
            showcaseScene = SHVehicleGLBLoader.makeDefaultBlackTemplateScene(for: current.vehicleMode)
        }
        #endif
    }

    private func selectProfile(_ profile: SHManagedVehicleProfile) {
        activeProfileID = profile.id
        nav.setVehicleMode(profile.vehicleMode)
        applyRoutingRules(for: profile)
        saveProfiles()
        syncActivePuckForSelection()
        refreshShowcaseScene()
    }

    private func upsertProfile(_ profile: SHManagedVehicleProfile) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        activeProfileID = profile.id
        nav.setVehicleMode(profile.vehicleMode)
        applyRoutingRules(for: profile)
        saveProfiles()
        syncActivePuckForSelection()
        showcaseCacheKey = ""
        refreshShowcaseScene()
    }

    private func deleteProfile(_ profile: SHManagedVehicleProfile) {
        SHVehicleModelStore.deleteAssets(
            modelFileName: profile.modelFileName,
            puckFileName: profile.puckImageFileName
        )
        profiles.removeAll { $0.id == profile.id }
        if activeProfileID == profile.id {
            activeProfileID = profiles.first?.id
        }
        saveProfiles()
        syncActivePuckForSelection()
        showcaseCacheKey = ""
        refreshShowcaseScene()
    }
}

private struct VehicleProfileEditorSheet: View {
    let existing: SHManagedVehicleProfile?
    let profileID: UUID
    let theme: ThemeManager
    let onSave: (SHManagedVehicleProfile) -> Void
    let onDelete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var brand: String
    @State private var modelName: String
    @State private var vehicleMode: SHVehicleMode
    @State private var licensePlate: String
    @State private var notes: String
    @State private var odometerText: String
    @State private var powertrain: SHVehiclePowertrain
    @State private var displacementCC: Int
    @State private var fuelTankLiters: Double
    @State private var batteryKwh: Double
    @State private var officialEfficiency: Double
    @State private var importedRoutingRules: SHVehicleRoutingRuleSet?
    @State private var importedMaintenanceReminders: [SHVehicleMaintenanceItem]?
    @State private var isShowingCatalogPicker: Bool = false
    @State private var modelFileName: String?
    @State private var puckImageFileName: String?
    @State private var modelYawOffsetDeg: Int
    @State private var useTopDownModelAsMapPuck: Bool
    @State private var isPickingModelFile: Bool = false
    @State private var isConfirmingDelete: Bool = false
    @State private var modelLoadError: String? = nil
    @FocusState private var isEditorFieldFocused: Bool
    #if canImport(SceneKit) && canImport(UIKit)
    @State private var loadedScene: SCNScene? = nil
    @State private var modelLoadTask: Task<Void, Never>? = nil
    @State private var topDownPreviewImage: UIImage? = nil
    @State private var isPresentingFullScreen3D: Bool = false
    #endif

    init(
        existing: SHManagedVehicleProfile?,
        defaultMode: SHVehicleMode,
        theme: ThemeManager,
        onSave: @escaping (SHManagedVehicleProfile) -> Void,
        onDelete: (() -> Void)? = nil
    ) {
        self.existing = existing
        self.profileID = existing?.id ?? UUID()
        self.theme = theme
        self.onSave = onSave
        self.onDelete = onDelete
        self._name = State(initialValue: existing?.name ?? "")
        self._brand = State(initialValue: existing?.brand ?? "")
        self._modelName = State(initialValue: existing?.modelName ?? "")
        self._vehicleMode = State(initialValue: existing?.vehicleMode ?? defaultMode)
        self._licensePlate = State(initialValue: existing?.licensePlate ?? "")
        self._notes = State(initialValue: existing?.notes ?? "")
        let initOdo = existing?.odometerKm ?? 0
        self._odometerText = State(initialValue: initOdo > 0 ? String(Int(initOdo.rounded())) : "")
        self._powertrain = State(initialValue: existing?.powertrain ?? .gasoline)
        self._displacementCC = State(initialValue: existing?.displacementCC ?? 0)
        self._fuelTankLiters = State(initialValue: existing?.fuelTankLiters ?? 0)
        self._batteryKwh = State(initialValue: existing?.batteryKwh ?? 0)
        self._officialEfficiency = State(initialValue: existing?.officialEfficiency ?? 0)
        self._importedRoutingRules = State(initialValue: existing?.routingRules)
        self._importedMaintenanceReminders = State(initialValue: existing?.maintenanceReminders)
        self._modelFileName = State(initialValue: existing?.modelFileName)
        self._puckImageFileName = State(initialValue: existing?.puckImageFileName)
        self._modelYawOffsetDeg = State(initialValue: existing?.modelYawOffsetDeg ?? 0)
        self._useTopDownModelAsMapPuck = State(initialValue: existing?.useTopDownModelAsMapPuck ?? false)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        isShowingCatalogPicker = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "car.2.fill")
                                .font(.title3)
                                .foregroundStyle(Color.blue)
                                .frame(width: 36, height: 36)
                                .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(brand.isEmpty
                                     ? theme.tr("選擇廠牌與車型（自動帶入原廠數據）", "Select Brand & Model (Auto-Fill Specs)", "メーカー・車種から自動入力")
                                     : "\(brand) \(modelName)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(theme.tr(
                                    "自動導入排氣量、油箱/電池、車高限重、油耗與原廠保養週期",
                                    "Auto-fills displacement, tank/battery, height/weight limits & service intervals",
                                    "排気量・タンク/電池・車高/重量・整備周期を自動設定"
                                ))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(
                        brand.isEmpty
                            ? theme.tr("選擇廠牌與車型", "Select Brand & Model", "メーカー・車種を選択")
                            : theme.tr("變更廠牌與車型：\(brand) \(modelName)", "Change Brand & Model: \(brand) \(modelName)", "メーカー・車種を変更：\(brand) \(modelName)")
                    )

                    if displacementCC > 0 || batteryKwh > 0 || officialEfficiency > 0 || importedRoutingRules != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            let displacementChip = Group {
                                if powertrain == .electric && batteryKwh > 0 {
                                    Label(String(format: "%.1f kWh", batteryKwh), systemImage: "bolt.batteryblock.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .lineLimit(1)
                                        .fixedSize()
                                } else if displacementCC > 0 {
                                    Label("\(displacementCC) cc", systemImage: "engine.combustion.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.orange)
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                            }
                            let tankChip = Group {
                                if fuelTankLiters > 0 {
                                    Label(
                                        String(format: theme.tr("油箱 %.1f L", "Tank %.1f L", "タンク %.1f L"), fuelTankLiters),
                                        systemImage: "fuelpump.fill"
                                    )
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.blue)
                                    .lineLimit(1)
                                    .fixedSize()
                                }
                            }
                            let effChip = Group {
                                if officialEfficiency > 0 {
                                    Label(
                                        String(format: "%.1f %@", officialEfficiency, powertrain.efficiencyUnit),
                                        systemImage: "gauge.with.dots.needle.50percent"
                                    )
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.teal)
                                    .lineLimit(1)
                                    .fixedSize()
                                }
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) {
                                    displacementChip
                                    tankChip
                                    effChip
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 12) {
                                        displacementChip
                                        tankChip
                                    }
                                    effChip
                                }
                            }
                            if let rules = importedRoutingRules {
                                HStack(spacing: 12) {
                                    Label(
                                        String(format: theme.tr("車高 %.2f m", "Height %.2f m", "車高 %.2f m"), rules.vehicleHeightMeters),
                                        systemImage: "arrow.up.and.down"
                                    )
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    let wtLabel = rules.vehicleWeightTons < 1.0
                                        ? theme.tr(
                                            "車重 \(Int((rules.vehicleWeightTons * 1000).rounded())) kg",
                                            "Weight \(Int((rules.vehicleWeightTons * 1000).rounded())) kg",
                                            "車重 \(Int((rules.vehicleWeightTons * 1000).rounded())) kg"
                                        )
                                        : String(format: theme.tr("車重 %.2f t", "Weight %.2f t", "車重 %.2f t"), rules.vehicleWeightTons)
                                    Label(wtLabel, systemImage: "scalemass")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text(theme.tr("廠牌車型資料庫", "Vehicle Spec Database", "車種スペックデータベース"))
                }

                Section(theme.tr("基本資料", "Basic Info", "基本情報")) {
                    TextField(theme.tr("車輛名稱（例如：通勤白牌、假日重機）", "Vehicle Name", "車両名"), text: $name)
                        .focused($isEditorFieldFocused)
                    Picker(theme.tr("車種", "Type", "車種"), selection: $vehicleMode) {
                        ForEach(SHVehicleMode.allCases) { mode in
                            Label(mode.localizedName(theme.appLanguage), systemImage: mode.sfSymbolName).tag(mode)
                        }
                    }
                    Picker(theme.tr("動力類型", "Powertrain", "パワートレイン"), selection: $powertrain) {
                        ForEach(SHVehiclePowertrain.allCases) { p in
                            Text(p.localizedName(theme.appLanguage)).tag(p)
                        }
                    }
                    HStack {
                        Text(theme.tr("目前里程 (km)", "Odometer (km)", "走行距離 (km)"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 8)
                        TextField("0", text: $odometerText)
                            .keyboardType(.decimalPad)
                            .focused($isEditorFieldFocused)
                            .multilineTextAlignment(.trailing)
                            .frame(minWidth: 80)
                    }
                    TextField(theme.tr("車牌號碼（選填）", "License Plate (Optional)", "ナンバー（任意）"), text: $licensePlate)
                        .textInputAutocapitalization(.characters)
                        .focused($isEditorFieldFocused)
                    TextField(theme.tr("備註（選填）", "Notes (Optional)", "メモ（任意）"), text: $notes)
                        .focused($isEditorFieldFocused)
                }

                #if canImport(SceneKit) && canImport(UIKit)
                Section {
                    if let scene = loadedScene {
                        VStack(spacing: 10) {
                            ZStack(alignment: .bottom) {
                                SHVehicle3DPreviewView(
                                    scene: scene,
                                    yawOffsetDeg: modelYawOffsetDeg,
                                    isDark: theme.effectiveDarkMapMode,
                                    interactionStyle: .horizontalOnly
                                )
                                .frame(height: 230)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                                HStack {
                                    Label(
                                        theme.tr("左右滑動旋轉", "Swipe Left / Right", "左右スワイプで回転"),
                                        systemImage: "arrow.left.and.right"
                                    )
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.black.opacity(0.55), in: Capsule())

                                    Spacer(minLength: 4)

                                    Button {
                                        isPresentingFullScreen3D = true
                                    } label: {
                                        Label(
                                            theme.tr("全螢幕", "Full Screen", "全画面"),
                                            systemImage: "arrow.up.left.and.arrow.down.right"
                                        )
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .fixedSize()
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(.black.opacity(0.58), in: Capsule())
                                        .frame(minHeight: SHLayout.minTouchTarget, alignment: .bottom)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(10)
                            }

                            HStack(spacing: 8) {
                                Button {
                                    rotateHeadingBy90()
                                } label: {
                                    Label(theme.tr("車頭轉 90°", "Rotate 90°", "正面を90°回転"), systemImage: "arrow.clockwise")
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                }
                                .buttonStyle(.bordered)

                                Button {
                                    isPickingModelFile = true
                                } label: {
                                    Label(theme.tr("更換 .glb", "Replace .glb", ".glb変更"), systemImage: "cube.transparent")
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                }
                                .buttonStyle(.bordered)

                                Button(role: .destructive) {
                                    removeModel()
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption.weight(.semibold))
                                        .frame(minWidth: 36, minHeight: 36)
                                }
                                .buttonStyle(.bordered)
                                .accessibilityLabel(theme.tr("移除 3D 模型", "Remove 3D Model", "3Dモデルを削除"))
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))

                        Toggle(isOn: $useTopDownModelAsMapPuck) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr("將導航車標改為車輛俯視圖", "Use Top-Down Vehicle as Map Puck", "ナビアイコンを車両の上面図にする"))
                                    .font(.subheadline.weight(.medium))
                                Text(theme.tr("自動從 .glb 模型擷取高解析俯視圖，取代預設箭頭", "Renders a crisp top-down vehicle icon from your .glb model", ".glbモデルから上面図アイコンを自動生成します"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let puck = topDownPreviewImage {
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(theme.effectiveDarkMapMode ? Color(hex: "#162238") : Color(hex: "#E2E8F0"))
                                        .frame(width: 68, height: 68)
                                    // Road lane center dashed guide showing Forward (Up) direction
                                    Rectangle()
                                        .fill(theme.effectiveDarkMapMode ? Color.white.opacity(0.28) : Color.black.opacity(0.22))
                                        .frame(width: 2, height: 54)
                                    Image(uiImage: puck)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 52, height: 52)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(theme.tr("導航俯視車標預覽（車頭朝上 ↑）", "Top-Down Map Puck Preview (Front ↑)", "上面図アイコンプレビュー（正面 ↑）"))
                                        .font(.caption.weight(.semibold))
                                    Text(theme.tr(
                                        "若車頭沒有朝正上方，請點選上方「車頭轉 90°」校正（目前角度：\(modelYawOffsetDeg)°）。",
                                        "If the nose is not pointing straight up, tap \"Rotate 90°\" above (offset: \(modelYawOffsetDeg)°).",
                                        "正面が上を向いていない場合は「正面を90°回転」で調整してください（現在：\(modelYawOffsetDeg)°）。"
                                    ))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    } else {
                        Button {
                            isPickingModelFile = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "cube.fill")
                                    .font(.title3)
                                    .foregroundStyle(theme.routeGlowColor)
                                    .frame(width: 36, height: 36)
                                    .background(theme.routeGlowColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(theme.tr("匯入 3D 車輛模型（.glb）", "Import 3D Vehicle Model (.glb)", "3D車両モデル (.glb) を読み込む"))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(theme.tr("匯入後可 360° 旋轉檢視，並可切換為導航俯視車標", "Inspect in 360° 3D and optionally use its top-down view as your map puck", "360°回転表示や上面図ナビアイコンに対応"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(theme.tr("匯入 3D 車輛模型（.glb）", "Import 3D Vehicle Model (.glb)", "3D車両モデル (.glb) を読み込む"))
                    }

                    if let err = modelLoadError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text(theme.tr("3D 車輛模型（.glb）", "3D Vehicle Model (.glb)", "3D車両モデル (.glb)"))
                }
                #endif

                if onDelete != nil {
                    Section {
                        Button(role: .destructive) {
                            isConfirmingDelete = true
                        } label: {
                            HStack {
                                Spacer()
                                Label(theme.tr("刪除此車輛", "Delete Vehicle", "この車両を削除"), systemImage: "trash")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                            }
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle(existing == nil
                             ? theme.tr("新增車輛", "Add Vehicle", "車両を追加")
                             : theme.tr("編輯車輛", "Edit Vehicle", "車両を編集"))
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(theme.tr("完成", "Done", "完了")) {
                        isEditorFieldFocused = false
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert(
                theme.tr("確定要刪除此車輛？", "Delete this vehicle?", "この車両を削除しますか？"),
                isPresented: $isConfirmingDelete
            ) {
                Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {}
                Button(theme.tr("刪除", "Delete", "削除"), role: .destructive) {
                    onDelete?()
                    dismiss()
                }
            } message: {
                Text(theme.tr(
                    "刪除後將一併移除該車輛的保養、油耗與 3D 模型資料。",
                    "All maintenance, fuel logs, and 3D model files for this vehicle will be removed.",
                    "整備記録、燃費履歴、3Dモデルデータも削除されます。"
                ))
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("取消", "Cancel", "キャンセル")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("儲存", "Save", "保存")) {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalName = trimmed.isEmpty ? vehicleMode.localizedName(theme.appLanguage) : trimmed
                        let parsedOdo = Double(odometerText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? (existing?.odometerKm ?? 0)
                        let profile = SHManagedVehicleProfile(
                            id: profileID,
                            name: finalName,
                            brand: brand,
                            modelName: modelName,
                            vehicleMode: vehicleMode,
                            licensePlate: licensePlate.trimmingCharacters(in: .whitespacesAndNewlines),
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
                            displacementCC: displacementCC,
                            fuelTankLiters: fuelTankLiters,
                            batteryKwh: batteryKwh,
                            officialEfficiency: officialEfficiency,
                            modelFileName: modelFileName,
                            puckImageFileName: puckImageFileName,
                            modelYawOffsetDeg: modelYawOffsetDeg,
                            useTopDownModelAsMapPuck: modelFileName != nil ? useTopDownModelAsMapPuck : false,
                            odometerKm: parsedOdo,
                            powertrain: powertrain,
                            maintenanceReminders: importedMaintenanceReminders ?? existing?.maintenanceReminders,
                            maintenanceLogs: existing?.maintenanceLogs ?? [],
                            fuelLogs: existing?.fuelLogs ?? [],
                            routingRules: importedRoutingRules ?? existing?.routingRules
                        )
                        onSave(profile)
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $isShowingCatalogPicker) {
                SHVehicleCatalogPickerSheet(
                    theme: theme,
                    initialMode: nil,
                    onSelect: { entry in
                        applyCatalogEntry(entry)
                    }
                )
                .presentationDragIndicator(.visible)
            }
            #if canImport(SceneKit) && canImport(UIKit)
            .onAppear {
                loadExistingModelIfPresent()
            }
            .onDisappear {
                modelLoadTask?.cancel()
                modelLoadTask = nil
            }
            .sheet(isPresented: $isPickingModelFile) {
                SHDocumentPickerSheet(
                    contentTypes: [.item],
                    onPick: { url in
                        isPickingModelFile = false
                        handlePickedGLB(url)
                    },
                    onCancel: {
                        isPickingModelFile = false
                    }
                )
            }
            .fullScreenCover(isPresented: $isPresentingFullScreen3D) {
                if let scene = loadedScene {
                    SHVehicleFullScreen3DInspectorView(
                        title: name.isEmpty ? theme.tr("3D 模型檢視", "3D Model Viewer", "3Dモデル表示") : name,
                        subtitle: licensePlate,
                        scene: scene,
                        yawOffsetDeg: modelYawOffsetDeg,
                        theme: theme
                    )
                }
            }
            #endif
        }
    }

    private func applyCatalogEntry(_ entry: SHVehicleCatalogEntry) {
        let prevAuto = brand.isEmpty ? "" : "\(brand) \(modelName)"
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name == prevAuto || name == modelName {
            name = entry.model
        }
        brand = entry.brand
        modelName = entry.model
        vehicleMode = entry.vehicleMode
        powertrain = entry.powertrain
        displacementCC = entry.displacementCC
        fuelTankLiters = entry.fuelTankLiters
        batteryKwh = entry.batteryKwh
        officialEfficiency = entry.officialEfficiency
        importedRoutingRules = entry.makeRoutingRules()
        let parsedOdo = Double(odometerText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? (existing?.odometerKm ?? 0)
        if existing == nil || (existing?.maintenanceLogs.isEmpty ?? true) {
            importedMaintenanceReminders = entry.makeMaintenancePresets(odometerKm: parsedOdo)
        }
    }

    #if canImport(SceneKit) && canImport(UIKit)
    private func loadExistingModelIfPresent() {
        guard loadedScene == nil, let modelName = modelFileName,
              let url = SHVehicleModelStore.fileURL(for: modelName) else { return }
        let targetProfileID = profileID
        let targetYaw = modelYawOffsetDeg
        let existingPuckName = puckImageFileName
        modelLoadTask?.cancel()
        modelLoadTask = Task {
            let data: Data? = await Task.detached(priority: .userInitiated) {
                try? Data(contentsOf: url)
            }.value
            guard !Task.isCancelled, modelFileName == modelName,
                  let data, let scene = try? SHVehicleGLBLoader.loadScene(from: data) else { return }
            loadedScene = scene
            if let existingPuck = SHVehicleModelStore.loadPuckImage(fileName: existingPuckName) {
                topDownPreviewImage = existingPuck
            } else if let regen = SHVehicleModelStore.regenerateTopDownPuck(
                modelFileName: modelName,
                profileID: targetProfileID,
                yawOffsetDeg: targetYaw
            ) {
                puckImageFileName = regen.puckFileName
                topDownPreviewImage = regen.puckImage
            }
        }
    }

    private func handlePickedGLB(_ url: URL) {
        modelLoadError = nil
        do {
            let result = try SHVehicleModelStore.importGLB(
                from: url,
                profileID: profileID,
                yawOffsetDeg: modelYawOffsetDeg
            )
            modelFileName = result.modelFileName
            puckImageFileName = result.puckFileName
            loadedScene = result.scene
            topDownPreviewImage = result.puckImage
        } catch {
            modelLoadError = error.localizedDescription
        }
    }

    private func rotateHeadingBy90() {
        modelYawOffsetDeg = (modelYawOffsetDeg + 90) % 360
        guard let modelName = modelFileName else { return }
        if let regen = SHVehicleModelStore.regenerateTopDownPuck(
            modelFileName: modelName,
            profileID: profileID,
            yawOffsetDeg: modelYawOffsetDeg
        ) {
            puckImageFileName = regen.puckFileName
            topDownPreviewImage = regen.puckImage
        }
    }

    private func removeModel() {
        SHVehicleModelStore.deleteAssets(modelFileName: modelFileName, puckFileName: puckImageFileName)
        modelFileName = nil
        puckImageFileName = nil
        useTopDownModelAsMapPuck = false
        loadedScene = nil
        topDownPreviewImage = nil
        modelLoadError = nil
    }
    #endif
}

#if canImport(SceneKit) && canImport(UIKit)
/// Full-screen interactive 3D inspector unlocking unrestricted 360° orbit, pinch zoom, and two-finger pan/move.
private struct SHVehicleFullScreen3DInspectorView: View {
    let title: String
    let subtitle: String
    let scene: SCNScene
    let yawOffsetDeg: Int
    let theme: ThemeManager

    @Environment(\.dismiss) private var dismiss
    @State private var cameraResetToken: Int = 0

    var body: some View {
        ZStack {
            SHVehicle3DPreviewView(
                scene: scene,
                yawOffsetDeg: yawOffsetDeg,
                isDark: theme.effectiveDarkMapMode,
                interactionStyle: .fullFree3D,
                cameraResetToken: cameraResetToken
            )
            .ignoresSafeArea()

            VStack {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption.weight(.semibold).monospaced())
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Spacer()

                    Button {
                        cameraResetToken &+= 1
                    } label: {
                        Label(theme.tr("重設視角", "Reset", "リセット"), systemImage: "arrow.counterclockwise")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .fixedSize()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.58), in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.black.opacity(0.62), in: Circle())
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("關閉全螢幕", "Close Full Screen", "全画面を閉じる"))
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                Label(
                    theme.tr("單指 360° 自由旋轉 • 雙指縮放與移動", "Drag 360° • Pinch Zoom • Two-Finger Pan", "1本指で360°回転・2本指で拡大/移動"),
                    systemImage: "rotate.3d"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .statusBarHidden(false)
    }
}
#endif
