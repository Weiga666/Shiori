import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import ShioriMapCoreSwift

// MARK: - Shared Apple HIG Info Popover Components (T-20270102-09)

/// Compact, accessible `ⓘ` button that opens a lightweight popover explanation without triggering
/// sibling controls (such as `Toggle` or `Picker`) inside `Form` / `List`.
struct SHSettingInfoButton: View {
    let title: String
    let message: String
    let accessibilityHintLabel: String
    @State private var isPresented: Bool = false

    init(
        title: String,
        message: String,
        accessibilityHintLabel: String = "說明"
    ) {
        self.title = title
        self.message = message
        self.accessibilityHintLabel = accessibilityHintLabel
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("\(title) \(accessibilityHintLabel)")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            SHSettingInfoPopoverContent(title: title, message: message)
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct SHSettingInfoPopoverContent: View {
    let title: String
    let message: String

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textCase(nil)
        .multilineTextAlignment(.leading)
        .frame(minWidth: 220, idealWidth: 270, maxWidth: 310, alignment: .leading)
        .padding(16)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            textBlock
            ScrollView {
                textBlock
            }
            .frame(maxHeight: 240)
        }
    }
}

/// Section header with a clean trailing `ⓘ` popover button, replacing verbose footer walls of text.
struct SHSectionHeaderWithInfo: View {
    let title: String
    let infoTitle: String?
    let infoMessage: String
    let accessibilityHintLabel: String

    init(
        _ title: String,
        infoTitle: String? = nil,
        infoMessage: String,
        accessibilityHintLabel: String = "說明"
    ) {
        self.title = title
        self.infoTitle = infoTitle
        self.infoMessage = infoMessage
        self.accessibilityHintLabel = accessibilityHintLabel
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            SHSettingInfoButton(
                title: infoTitle ?? title,
                message: infoMessage,
                accessibilityHintLabel: accessibilityHintLabel
            )
            Spacer(minLength: 0)
        }
    }
}

/// Toggle row with an independent sibling `ⓘ` button so tapping `ⓘ` never accidentally flips the toggle.
struct SHInfoToggleRow: View {
    let title: String
    let systemImage: String?
    @Binding var isOn: Bool
    let infoTitle: String?
    let infoMessage: String
    let accessibilityHintLabel: String
    let font: Font

    init(
        _ title: String,
        systemImage: String? = nil,
        isOn: Binding<Bool>,
        infoTitle: String? = nil,
        infoMessage: String,
        accessibilityHintLabel: String = "說明",
        font: Font = .body
    ) {
        self.title = title
        self.systemImage = systemImage
        self._isOn = isOn
        self.infoTitle = infoTitle
        self.infoMessage = infoMessage
        self.accessibilityHintLabel = accessibilityHintLabel
        self.font = font
    }

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Label(title, systemImage: systemImage)
                    .font(font)
            } else {
                Text(title)
                    .font(font)
            }
            SHSettingInfoButton(
                title: infoTitle ?? title,
                message: infoMessage,
                accessibilityHintLabel: accessibilityHintLabel
            )
            Spacer(minLength: 4)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .accessibilityLabel(title)
        }
    }
}

/// Menu-style Picker row with an independent sibling `ⓘ` popover button.
struct SHInfoPickerRow<SelectionValue: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: SelectionValue
    let infoTitle: String?
    let infoMessage: String
    let accessibilityHintLabel: String
    let font: Font
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        selection: Binding<SelectionValue>,
        infoTitle: String? = nil,
        infoMessage: String,
        accessibilityHintLabel: String = "說明",
        font: Font = .body,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self._selection = selection
        self.infoTitle = infoTitle
        self.infoMessage = infoMessage
        self.accessibilityHintLabel = accessibilityHintLabel
        self.font = font
        self.content = content
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(font)
            SHSettingInfoButton(
                title: infoTitle ?? title,
                message: infoMessage,
                accessibilityHintLabel: accessibilityHintLabel
            )
            Spacer(minLength: 4)
            Picker(title, selection: $selection) {
                content()
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityLabel(title)
        }
    }
}

// MARK: - Settings Hub (5 Clean Categories, Apple HIG Inset Grouped)

/// Categorized Settings Hub organized into 5 clear groups:
/// Navigation & Route, Voice & Audio, Map & Display, Maps & Data, and System & About.
public struct SettingsAndThemeSheetView: View {
    @Bindable public var theme: ThemeManager
    public let mapManager: ShioriMapVault
    public let backup: BackupManager
    public let audio: AudioPromptManager
    public let recorder: TripRecorder
    @Bindable public var nav: NavSessionController
    public var appUpdate: SHAppUpdateService?
    public var music: SHMusicControlManager?
    public var onOpenEasterEggGuide: (() -> Void)?
    public var onRequestDismiss: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var versionTapCount: Int = 0
    @State private var showingVehicleManager: Bool = false

    public init(
        theme: ThemeManager,
        mapManager: ShioriMapVault,
        backup: BackupManager,
        audio: AudioPromptManager,
        recorder: TripRecorder,
        nav: NavSessionController,
        appUpdate: SHAppUpdateService? = nil,
        music: SHMusicControlManager? = nil,
        onOpenEasterEggGuide: (() -> Void)? = nil,
        onRequestDismiss: (() -> Void)? = nil
    ) {
        self.theme = theme
        self.mapManager = mapManager
        self.backup = backup
        self.audio = audio
        self.recorder = recorder
        self.nav = nav
        self.appUpdate = appUpdate
        self.music = music
        self.onOpenEasterEggGuide = onOpenEasterEggGuide
        self.onRequestDismiss = onRequestDismiss
    }

    private func closeSheet() {
        if let onRequestDismiss {
            onRequestDismiss()
        } else {
            dismiss()
        }
    }

    public var body: some View {
        NavigationStack {
            List {
                // 1. Navigation & Route
                Section(theme.tr("導航與路線", "Navigation & Route", "ナビ・ルート")) {
                    Button {
                        showingVehicleManager = true
                    } label: {
                        HStack(spacing: 8) {
                            settingsCategoryRow(
                                icon: "car.2.fill",
                                tint: .teal,
                                title: theme.tr("愛車與車種", "Vehicles", "車種・愛車"),
                                subtitle: nav.preferences.vehicle.localizedName(theme.appLanguage)
                            )
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        NavAlertSettingsSubView(theme: theme, nav: nav)
                    } label: {
                        settingsCategoryRow(
                            icon: "bell.badge.fill",
                            tint: .red,
                            title: theme.tr("路線與警示", "Route & Alerts", "ルート・警告"),
                            subtitle: theme.tr("測速、執法、避開偏好", "Cameras, alerts & routing", "オービス・取締り・ルート")
                        )
                    }
                }

                // 2. Voice & Audio
                Section(theme.tr("語音與音訊", "Voice & Audio", "音声・オーディオ")) {
                    NavigationLink {
                        VoiceSettingsContainerView(theme: theme, audio: audio)
                    } label: {
                        settingsCategoryRow(
                            icon: "waveform.badge.mic",
                            tint: .indigo,
                            title: theme.tr("語音與音量", "Voice & Volume", "音声・音量"),
                            subtitle: voiceSummarySubtitle
                        )
                    }

                    if let music {
                        NavigationLink {
                            MusicPlaybackSettingsSubView(theme: theme, music: music)
                        } label: {
                            let statusText = music.isMusicControlEnabled
                                ? theme.tr("圓鈕開啟", "Orb On", "ボタン表示")
                                : theme.tr("已隱藏", "Hidden", "非表示")
                            settingsCategoryRow(
                                icon: "music.note",
                                tint: music.preferredApp.accentColor,
                                title: theme.tr("音樂控制", "Music Control", "音楽コントロール"),
                                subtitle: "\(music.preferredApp.displayName) • \(statusText)"
                            )
                        }
                    }
                }

                // 3. Map & Display
                Section(theme.tr("地圖與顯示", "Map & Display", "地図・表示")) {
                    NavigationLink {
                        ThemeAppearanceSubView(theme: theme)
                    } label: {
                        settingsCategoryRow(
                            icon: "paintbrush.fill",
                            tint: .purple,
                            title: theme.tr("外觀與顯示", "Appearance & Display", "外観・表示"),
                            subtitle: theme.settingsRowThemeSubtitle
                        )
                    }

                    NavigationLink {
                        PerformanceSettingsSubView(theme: theme, nav: nav)
                    } label: {
                        settingsCategoryRow(
                            icon: "bolt.batteryblock.fill",
                            tint: .orange,
                            title: theme.tr("效能與省電", "Performance & Power", "動作・省電力"),
                            subtitle: theme.performanceSummaryText
                        )
                    }
                }

                // 4. Maps & Data
                Section(theme.tr("圖資與資料", "Maps & Data", "地図・データ")) {
                    NavigationLink {
                        MapVersionManagerView(vault: mapManager, theme: theme)
                    } label: {
                        HStack(spacing: 8) {
                            settingsCategoryRow(
                                icon: "map.fill",
                                tint: .blue,
                                title: theme.tr("離線圖資與憑證", "Offline Maps", "オフライン地図"),
                                subtitle: mapStatusSubtitle
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if mapManager.hasAvailableOnlineUpdate {
                                Text(theme.tr("有新圖資", "Update", "更新あり"))
                                    .font(.caption2.bold())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.blue.opacity(0.18), in: Capsule())
                                    .foregroundStyle(Color.blue)
                            }
                        }
                    }

                    NavigationLink {
                        TripHistoryView(recorder: recorder, theme: theme, embeddedInNavigationStack: true)
                            .scrollContentBackground(.hidden)
                            .shDrawerNavigationBackground()
                    } label: {
                        settingsCategoryRow(
                            icon: "gauge.with.dots.needle.67percent",
                            tint: .mint,
                            title: theme.tr("行程紀錄", "Trip History", "走行履歴"),
                            subtitle: theme.tr("軌跡與測速紀錄", "Trips & camera logs", "軌跡・オービス記録")
                        )
                    }

                    NavigationLink {
                        BackupAndRestoreSubView(
                            backup: backup,
                            theme: theme,
                            audio: audio,
                            recorder: recorder,
                            music: music,
                            nav: nav
                        )
                    } label: {
                        settingsCategoryRow(
                            icon: "externaldrive.badge.timemachine",
                            tint: .gray,
                            title: theme.tr("備份與還原", "Backup & Restore", "バックアップ・復元"),
                            subtitle: theme.tr("本機備份檔 (.sbak)", "Local backup (.sbak)", "ローカルバックアップ (.sbak)")
                        )
                    }
                }

                // 5. System & About
                Section(theme.tr("系統與關於", "System & About", "システム・情報")) {
                    NavigationLink {
                        LanguageSettingsSubView(theme: theme, audio: audio)
                    } label: {
                        settingsCategoryRow(
                            icon: "globe",
                            tint: .cyan,
                            title: theme.tr("語言", "Language", "言語"),
                            subtitle: "\(theme.appLanguage.nativeLabel) • \(audio.voiceLanguage.nativeLabel)"
                        )
                    }

                    if let onOpenEasterEggGuide {
                        Button {
                            closeSheet()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(220))
                                onOpenEasterEggGuide()
                            }
                        } label: {
                            HStack(spacing: 8) {
                                settingsCategoryRow(
                                    icon: "sparkles",
                                    tint: .pink,
                                    title: theme.tr("實用工具", "Utilities", "便利ツール"),
                                    subtitle: theme.tr("抬頭投影、找車、救援字卡", "HUD mirror, parked radar & SOS", "HUD投影・駐車探索・SOS")
                                )
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if let appUpdate {
                        NavigationLink {
                            AppUpdateSettingsSubView(appUpdate: appUpdate, mapManager: mapManager, theme: theme)
                        } label: {
                            HStack(spacing: 8) {
                                settingsCategoryRow(
                                    icon: "arrow.down.app.fill",
                                    tint: .green,
                                    title: theme.tr("檢查更新", "App Updates", "アップデート"),
                                    subtitle: appUpdate.availableUpdate.map {
                                        theme.tr("發現新版 \($0.versionBadge)", "New \($0.versionBadge)", "新版 \($0.versionBadge)")
                                    } ?? "v\(appUpdate.currentVersion) (Build \(appUpdate.currentBuild))"
                                )
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if appUpdate.shouldShowUpdateBadge {
                                    Text(theme.tr("有新版", "New", "更新あり"))
                                        .font(.caption2.bold())
                                        .lineLimit(1)
                                        .fixedSize()
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.green.opacity(0.18), in: Capsule())
                                        .foregroundStyle(Color.green)
                                }
                            }
                        }
                    }

                    Button {
                        versionTapCount += 1
                        if versionTapCount >= 5 {
                            versionTapCount = 0
                            closeSheet()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(220))
                                onOpenEasterEggGuide?()
                            }
                        }
                    } label: {
                        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.5.23"
                        let bld = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "79"
                        let versionText = versionTapCount > 0
                            ? theme.tr(
                                "v\(ver) (\(bld)) • 再點 \(5 - versionTapCount) 次",
                                "v\(ver) (\(bld)) • \(5 - versionTapCount) more taps",
                                "v\(ver) (\(bld)) • あと \(5 - versionTapCount) 回タップ"
                            )
                            : "v\(ver) (Build \(bld))"
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                Text(theme.tr("關於 Shiori", "About Shiori", "Shiori について"))
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(versionText)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr("關於 Shiori", "About Shiori", "Shiori について"))
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                Text(versionText)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle(theme.tr("設定", "Settings", "設定"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("完成", "Done", "完了")) {
                        closeSheet()
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showingVehicleManager) {
                VehicleManagerSheetView(nav: nav, theme: theme)
                    .presentationDragIndicator(.visible)
            }
        }
        .background(Color.clear)
        .onAppear {
            // Migrate any legacy `.customImagesOnly` preference (deprecated after OSM decoupling) to `.firstPerson3D`.
            if theme.junctionFallbackMode == .customImagesOnly {
                theme.junctionFallbackMode = .firstPerson3D
            }
        }
    }

    private var voiceSummarySubtitle: String {
        let activeDevName = resolvedAudioDeviceTitle(
            displayName: audio.currentAudioDeviceDisplayName,
            category: audio.currentAudioDeviceCategory,
            theme: theme
        )
        let activeVoiceName: String = {
            if !theme.enableVoiceGuidance || (!theme.enableEnforcementVoiceGroup && !theme.enableNavigationVoiceGroup) {
                return theme.tr("已靜音", "Muted", "ミュート中")
            }
            let modeSuffix: String
            if theme.enableEnforcementVoiceGroup && !theme.enableNavigationVoiceGroup {
                modeSuffix = theme.tr("（僅測速）", " (Alerts)", "（取締りのみ）")
            } else if !theme.enableEnforcementVoiceGroup && theme.enableNavigationVoiceGroup {
                modeSuffix = theme.tr("（僅導航）", " (Nav)", "（案内のみ）")
            } else {
                modeSuffix = ""
            }
            let voiceLabel: String
            if audio.voiceLanguage == .japanese && audio.voicevox.isActive {
                voiceLabel = "VOICEVOX：\(audio.voicevox.activeCharacterName)"
            } else {
                voiceLabel = audio.activePackID.flatMap { id in audio.installedPacks.first(where: { $0.id == id })?.packName }
                    ?? audio.voiceLanguage.nativeLabel
            }
            return voiceLabel + modeSuffix
        }()
        return "\(activeDevName) • \(activeVoiceName)"
    }

    private var mapStatusSubtitle: String {
        switch mapManager.state {
        case .ready(let info):
            return theme.tr(
                "已安裝 \(info.mapVersion)",
                "Installed \(info.mapVersion)",
                "導入済み \(info.mapVersion)"
            )
        case .extracting(let p, _):
            return theme.tr(
                "匯入中 (\(Int(p * 100))%)",
                "Importing (\(Int(p * 100))%)",
                "読込中 (\(Int(p * 100))%)"
            )
        case .mounting:
            return theme.tr("載入中...", "Loading...", "読込中...")
        case .notInstalled:
            return theme.tr("尚未安裝圖資", "No map installed", "未導入")
        case .failed:
            return theme.tr("載入異常", "Load error", "読込エラー")
        }
    }

    private func settingsCategoryRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Sub-Page 0: Language Settings

private struct LanguageSettingsSubView: View {
    @Bindable var theme: ThemeManager
    @Bindable var audio: AudioPromptManager

    var body: some View {
        Form {
            Section(theme.tr("介面語言", "App Language", "表示言語")) {
                ForEach(SHAppLanguage.allCases) { item in
                    Button {
                        theme.appLanguage = item
                    } label: {
                        HStack {
                            Text(item.nativeLabel)
                                .font(.body.weight(theme.appLanguage == item ? .semibold : .regular))
                                .foregroundStyle(.primary)
                            Spacer()
                            if theme.appLanguage == item {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(theme.routeGlowColor)
                            }
                        }
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(theme.appLanguage == item ? .isSelected : [])
                }
            }

            Section(theme.tr("語音語言", "Voice Language", "音声言語")) {
                ForEach(SHVoiceLanguage.allCases) { item in
                    Button {
                        audio.voiceLanguage = item
                    } label: {
                        HStack {
                            Text(item.nativeLabel)
                                .font(.body.weight(audio.voiceLanguage == item ? .semibold : .regular))
                                .foregroundStyle(.primary)
                            Spacer()
                            if audio.voiceLanguage == item {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(theme.routeGlowColor)
                            }
                        }
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(audio.voiceLanguage == item ? .isSelected : [])
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("語言", "Language", "言語"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sub-Page 1: Route & Alert Settings

private struct NavAlertSettingsSubView: View {
    @Bindable var theme: ThemeManager
    @Bindable var nav: NavSessionController

    private var infoHint: String {
        theme.tr("說明", "Info", "説明")
    }

    var body: some View {
        Form {
            Section(theme.tr("測速與執法", "Cameras & Enforcement", "オービス・取締り")) {
                Toggle(isOn: $theme.enableFixedCameraAlerts) {
                    Label(theme.tr("固定／移動測速", "Speed Cameras", "固定・移動オービス"), systemImage: "camera.metering.spot")
                }
                Toggle(isOn: $theme.enableTechEnforcementAlerts) {
                    Label(theme.tr("科技執法與闖紅燈", "AI & Red-Light", "AI取締り・信号無視"), systemImage: "exclamationmark.triangle.fill")
                }
                Toggle(isOn: $theme.enableSectionSpeedAlerts) {
                    Label(theme.tr("區間測速", "Average Speed", "区間速度取締り"), systemImage: "gauge.with.dots.needle.67percent")
                }
                SHInfoToggleRow(
                    theme.tr("隧道車道速差", "Tunnel Lane Speeds", "トンネル車線速度"),
                    systemImage: "road.lanes",
                    isOn: $theme.enableFreewayLaneSpeedAdvisory,
                    infoMessage: theme.tr(
                        "行經支援即時車偵（VD）的國道隧道前與隧道內，顯示各車道即時車速，協助提前切換較快車道。",
                        "Shows live per-lane speeds before and inside VD-equipped freeway tunnels so you can pick the faster lane.",
                        "対応する高速道路トンネルの進入前・走行中に各車線のリアルタイム速度を表示します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                SHInfoPickerRow(
                    theme.tr("語音預警距離", "Alert Distance", "音声の通知距離"),
                    selection: $theme.cameraAlertDistanceProfile,
                    infoMessage: theme.tr(
                        "畫面雷達圖示仍會提前顯示；此項調整語音預告的距離倍數，並隨車速與道路層級動態計算。",
                        "On-screen radar icons still appear early; this adjusts spoken warning lead distance dynamically by speed and road class.",
                        "画面の警告表示は早めに表示されます。音声通知の距離倍率を速度・道路種別に合わせて調整します。"
                    ),
                    accessibilityHintLabel: infoHint
                ) {
                    ForEach(SHCameraAlertDistanceProfile.allCases) { profile in
                        Text(profile.localizedName(theme.appLanguage)).tag(profile)
                    }
                }
                if theme.enableTechEnforcementAlerts {
                    Picker(
                        theme.tr("科技執法播報", "AI Alert Style", "AI取締りの通知"),
                        selection: $theme.techEnforcementVoiceStyle
                    ) {
                        ForEach(SHTechEnforcementVoiceStyle.allCases) { style in
                            Text(style.localizedName(theme.appLanguage)).tag(style)
                        }
                    }
                }
            }

            Section(theme.tr("超速警示", "Overspeed", "速度超過")) {
                Toggle(isOn: $theme.enableOverspeedWarning) {
                    Label(theme.tr("超速提醒", "Overspeed Warning", "速度超過アラート"), systemImage: "speedometer")
                }
                if theme.enableOverspeedWarning {
                    SHInfoPickerRow(
                        theme.tr("超速寬限值", "Tolerance", "許容値"),
                        selection: $theme.overspeedToleranceKmh,
                        infoMessage: theme.tr(
                            "車速高於「速限＋寬限值」時觸發提醒。例如限速 50 設 +5，會在 55 km/h 以上警示。",
                            "Triggers when speed exceeds the posted limit plus tolerance (e.g. +5 warns above 55 km/h in a 50 zone).",
                            "制限速度に許容値を足した速度を超えると警告します。"
                        ),
                        accessibilityHintLabel: infoHint
                    ) {
                        Text("0 km/h").tag(0)
                        Text("+5 km/h").tag(5)
                        Text("+10 km/h").tag(10)
                    }
                }
            }

            Section(theme.tr("路線偏好", "Routing", "ルート設定")) {
                SHInfoToggleRow(
                    theme.tr("離線歷史路況", "Offline Traffic", "オフライン渋滞傾向"),
                    isOn: $nav.preferences.useOfflineTraffic,
                    infoMessage: theme.tr(
                        "規劃路線時納入圖資內建的歷史尖離峰車速，避開常態壅塞路段，全程無需網路。",
                        "Factors built-in historical rush-hour speeds into route calculation completely offline.",
                        "地図内蔵の時間帯別渋滞傾向を考慮してルートを探索します（オフライン動作）。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                Toggle(theme.tr("少紅綠燈優先", "Fewer Traffic Lights", "信号少なめ優先"), isOn: $nav.preferences.fewerTrafficLights)
                Toggle(theme.tr("避開小巷", "Avoid Narrow Alleys", "狭い道を回避"), isOn: $nav.preferences.avoidNarrowAlleys)
                Toggle(theme.tr("避開收費國道", "Avoid Toll Freeways", "有料高速を回避"), isOn: $nav.preferences.avoidTolls)
                SHInfoToggleRow(
                    theme.tr("重機國道實驗解鎖", "Big Bike Freeway", "大型二輪の高速許可"),
                    isOn: $nav.preferences.unlockBigBikeFreeway,
                    infoMessage: theme.tr(
                        "僅供測試或模擬規劃使用。開啟後，大型重機車種在路徑規劃時將允許行駛國道。",
                        "Experimental option for testing or simulation: allows big-bike routes to use freeways.",
                        "テスト・シミュレーション用の設定です。オンにすると大型二輪でも高速道路を通行可能にします。"
                    ),
                    accessibilityHintLabel: infoHint
                )
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("路線與警示", "Route & Alerts", "ルート・警告"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sub-Page 2: Voice & Volume Settings

private struct VoiceSettingsContainerView: View {
    @Bindable var theme: ThemeManager
    @Bindable var audio: AudioPromptManager

    @State private var showingVoicevoxSheet: Bool = false
    @State private var showingVoicePackImporter: Bool = false
    @State private var importNotice: String?
    @State private var importIsError: Bool = false
    @State private var isEnforcementVoiceExpanded: Bool = false
    @State private var isNavigationVoiceExpanded: Bool = false

    private var infoHint: String {
        theme.tr("說明", "Info", "説明")
    }

    private var enforcementVoiceActiveCount: Int {
        guard theme.enableEnforcementVoiceGroup else { return 0 }
        return [
            theme.enableSpeedCameraVoice,
            theme.enableTechEnforcementVoice,
            theme.enableSectionSpeedVoice,
            theme.enableOverspeedVoice,
            theme.enableCameraPassedChime
        ].filter { $0 }.count
    }

    private var navigationVoiceActiveCount: Int {
        guard theme.enableNavigationVoiceGroup else { return 0 }
        return [
            theme.enableTurnGuidanceVoice,
            theme.enableTurnGuidanceVoice && theme.enableLaneGuidanceVoice,
            theme.enableRerouteVoicePrompt,
            audio.enableEasterEggVoices
        ].filter { $0 }.count
    }

    var body: some View {
        let isJapanese = (audio.voiceLanguage == .japanese)
        let hasAudioPack = (audio.activePackID != nil)
        let activeTarget = audio.activeScriptTarget
        let customTextCnt = audio.customizedScriptCount(for: activeTarget)
        let customAudioCnt = audio.customizedAudioCount()
        let showVoicevoxControls = isJapanese && (!hasAudioPack || audio.japanesePackFallbackMode == .voicevox)

        Form {
            // 1. Active Audio Output Device Profile
            Section {
                let deviceTitle = resolvedAudioDeviceTitle(
                    displayName: audio.currentAudioDeviceDisplayName,
                    category: audio.currentAudioDeviceCategory,
                    theme: theme
                )
                HStack(spacing: 12) {
                    Image(systemName: audio.currentAudioDeviceCategory.sfSymbolName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.blue.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(deviceTitle)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Text(theme.tr("已記憶", "Saved", "記憶済"))
                                .font(.caption2.bold())
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.16), in: Capsule())
                                .foregroundStyle(Color.green)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(deviceTitle)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            Text(theme.tr("已記憶", "Saved", "記憶済"))
                                .font(.caption2.bold())
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.16), in: Capsule())
                                .foregroundStyle(Color.green)
                        }
                    }
                }
                .padding(.vertical, 2)

                if audio.savedAudioDeviceProfiles.count > 1 {
                    NavigationLink {
                        SavedAudioDeviceProfilesSubView(theme: theme, audio: audio)
                    } label: {
                        HStack {
                            Label(
                                theme.tr("已記憶裝置", "Saved Devices", "記憶済みの機器"),
                                systemImage: "list.bullet.rectangle"
                            )
                            .font(.subheadline)
                            Spacer()
                            Text("\(audio.savedAudioDeviceProfiles.count)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                SHSectionHeaderWithInfo(
                    theme.tr("音訊裝置", "Audio Device", "オーディオ機器"),
                    infoMessage: theme.tr(
                        "系統會依連接的藍牙耳機、車機、CarPlay 或手機喇叭分別記憶音量與語音設定，切換裝置時自動還原。",
                        "Remembers volume, boost, and voice settings separately per Bluetooth device, CarPlay, or iPhone speaker and restores them automatically.",
                        "Bluetooth機器・CarPlay・スピーカーごとに音量や音声設定を自動保存し、接続切替時に復元します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
            }

            // 2. Voice Switches & Language
            Section(theme.tr("播報開關", "Voice Switches", "音声スイッチ")) {
                Toggle(isOn: $theme.enableVoiceGuidance) {
                    Label(
                        theme.tr("語音與音效總開關", "Voice & Alerts Master", "音声・効果音（全体）"),
                        systemImage: theme.enableVoiceGuidance ? "speaker.wave.2.fill" : "speaker.slash.fill"
                    )
                    .font(.subheadline.bold())
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label(theme.tr("語音語言", "Voice Language", "音声言語"), systemImage: "waveform")
                        .font(.subheadline)
                    Picker(theme.tr("語音語言", "Voice Language", "音声言語"), selection: $audio.voiceLanguage) {
                        ForEach(SHVoiceLanguage.allCases) { item in
                            Text(item.nativeLabel).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)
            }

            if theme.enableVoiceGuidance {
                // 2A. Enforcement & Camera Voice Group
                Section(theme.tr("測速執法語音", "Camera Voice", "オービス・取締り音声")) {
                    Toggle(isOn: $theme.enableEnforcementVoiceGroup) {
                        HStack(spacing: 8) {
                            Label(
                                theme.tr("測速與執法播報", "Cameras & Enforcement", "取締り・速度超過"),
                                systemImage: "camera.metering.spot"
                            )
                            .font(.subheadline.bold())
                            Spacer(minLength: 4)
                            Text(theme.enableEnforcementVoiceGroup ? "\(enforcementVoiceActiveCount)/5" : theme.tr("已關", "Off", "オフ"))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    (theme.enableEnforcementVoiceGroup ? Color.red : Color.secondary).opacity(0.14),
                                    in: Capsule()
                                )
                                .foregroundStyle(theme.enableEnforcementVoiceGroup ? Color.red : Color.secondary)
                        }
                    }

                    if theme.enableEnforcementVoiceGroup {
                        DisclosureGroup(isExpanded: $isEnforcementVoiceExpanded) {
                            Toggle(isOn: $theme.enableSpeedCameraVoice) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("固定／移動測速", "Speed Cameras", "固定・移動オービス"),
                                        systemImage: "camera.fill"
                                    )
                                    .font(.subheadline)
                                    if !theme.enableFixedCameraAlerts {
                                        Text(theme.tr("視覺警示目前為關閉", "Visual alert is off", "視覚警告オフ"))
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }

                            Toggle(isOn: $theme.enableTechEnforcementVoice) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("科技執法與闖紅燈", "AI & Red-Light", "AI取締り・信号無視"),
                                        systemImage: "exclamationmark.triangle.fill"
                                    )
                                    .font(.subheadline)
                                    if !theme.enableTechEnforcementAlerts {
                                        Text(theme.tr("視覺警示目前為關閉", "Visual alert is off", "視覚警告オフ"))
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }

                            Toggle(isOn: $theme.enableSectionSpeedVoice) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("區間測速起訖", "Average Speed Zones", "区間速度の開始・終了"),
                                        systemImage: "gauge.with.dots.needle.67percent"
                                    )
                                    .font(.subheadline)
                                    if !theme.enableSectionSpeedAlerts {
                                        Text(theme.tr("視覺警示目前為關閉", "Visual alert is off", "視覚警告オフ"))
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }

                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        Label(
                                            theme.tr("超速語音與警示音", "Overspeed & Beep", "速度超過・警告音"),
                                            systemImage: "speedometer"
                                        )
                                        .font(.subheadline)
                                        SHSettingInfoButton(
                                            title: theme.tr("超速語音與警示音", "Overspeed & Beep", "速度超過・警告音"),
                                            message: theme.tr(
                                                "包含測速前減速提醒、區間測速超速建議時速與連續警示音。",
                                                "Includes pre-camera slow-down warnings, average-speed advice, and continuous overspeed beeps.",
                                                "オービス手前の減速案内、区間推奨速度、連続警告ビープ音を含みます。"
                                            ),
                                            accessibilityHintLabel: infoHint
                                        )
                                    }
                                    if !theme.enableOverspeedWarning {
                                        Text(theme.tr("「路線與警示」的超速提醒目前為關閉", "Overspeed warning is off in Route & Alerts", "ルート設定の速度超過がオフ"))
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                                Spacer(minLength: 4)
                                Toggle("", isOn: $theme.enableOverspeedVoice)
                                    .labelsHidden()
                                    .accessibilityLabel(theme.tr("超速語音與警示音", "Overspeed & Beep", "速度超過・警告音"))
                            }

                            Toggle(isOn: $theme.enableCameraPassedChime) {
                                Label(
                                    theme.tr("通過測速點提示音", "Passed Chime", "通過チャイム"),
                                    systemImage: "bell.and.waves.left.and.right"
                                )
                                .font(.subheadline)
                            }
                        } label: {
                            Text(theme.tr("細項開關", "Customize Items", "詳細項目"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // 2B. Turn-by-Turn Navigation Voice Group
                Section(theme.tr("導航指引語音", "Guidance Voice", "ナビ案内音声")) {
                    Toggle(isOn: $theme.enableNavigationVoiceGroup) {
                        HStack(spacing: 8) {
                            Label(
                                theme.tr("導航路線播報", "Navigation Voice", "ナビ案内播報"),
                                systemImage: "arrow.triangle.turn.up.right.diamond.fill"
                            )
                            .font(.subheadline.bold())
                            Spacer(minLength: 4)
                            Text(theme.enableNavigationVoiceGroup ? "\(navigationVoiceActiveCount)/4" : theme.tr("已關", "Off", "オフ"))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    (theme.enableNavigationVoiceGroup ? Color.blue : Color.secondary).opacity(0.14),
                                    in: Capsule()
                                )
                                .foregroundStyle(theme.enableNavigationVoiceGroup ? Color.blue : Color.secondary)
                        }
                    }

                    if theme.enableNavigationVoiceGroup {
                        DisclosureGroup(isExpanded: $isNavigationVoiceExpanded) {
                            SHInfoToggleRow(
                                theme.tr("轉向與抵達", "Turns & Arrival", "右左折・到着"),
                                systemImage: "arrow.turn.up.right",
                                isOn: $theme.enableTurnGuidanceVoice,
                                infoMessage: theme.tr(
                                    "關閉後可僅保留測速執法語音（純雷達模式）。",
                                    "Turn off to keep speed-camera voice alerts only while navigating.",
                                    "オフにするとオービス警告音声のみを残す純レーダーモードになります。"
                                ),
                                accessibilityHintLabel: infoHint,
                                font: .subheadline
                            )

                            SHInfoToggleRow(
                                theme.tr("車道與隧道提示", "Lane & Tunnel Tips", "車線・トンネル案内"),
                                systemImage: "road.lanes",
                                isOn: $theme.enableLaneGuidanceVoice,
                                infoMessage: theme.tr(
                                    "播報靠左／中／右車道、進入快慢車道與國道隧道較快車道。",
                                    "Announces left/middle/right lanes, fast/slow lane entries, and faster freeway tunnel lanes.",
                                    "走行車線、快慢車線の進入、高速トンネルの推奨車線を音声案内します。"
                                ),
                                accessibilityHintLabel: infoHint,
                                font: .subheadline
                            )
                            .disabled(!theme.enableTurnGuidanceVoice)
                            .opacity(theme.enableTurnGuidanceVoice ? 1.0 : 0.45)

                            SHInfoToggleRow(
                                theme.tr("重新規劃語音", "Recalculating Voice", "再探索音声"),
                                systemImage: "arrow.triangle.branch",
                                isOn: $theme.enableRerouteVoicePrompt,
                                infoMessage: theme.tr(
                                    "偏離路線或切換高架／平面重新計算時，播報「重新規劃路線」。",
                                    "Speaks a recalculating prompt when off-route or switching road layers.",
                                    "ルート外れや高架／一般道切替による再探索時に音声で通知します。"
                                ),
                                accessibilityHintLabel: infoHint,
                                font: .subheadline
                            )

                            SHInfoToggleRow(
                                theme.tr("貼心彩蛋語音", "Friendly Prompts", "おまけ音声"),
                                systemImage: "sparkles",
                                isOn: $audio.enableEasterEggVoices,
                                infoMessage: theme.tr(
                                    "包含啟程、下雨、長途休息與安全通過測速等台詞（需使用自訂錄音包或 VOICEVOX 才會播報）。",
                                    "Departure, rain, fatigue break, and safe-pass prompts (plays only with a custom voice pack or VOICEVOX).",
                                    "出発・雨天・休憩・安全通過の音声です（カスタムパックまたはVOICEVOX使用時に再生）。"
                                ),
                                accessibilityHintLabel: infoHint,
                                font: .subheadline
                            )
                        } label: {
                            Text(theme.tr("細項開關", "Customize Items", "詳細項目"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // 3. Voice Source & Packs
            Section(theme.tr("語音來源與語音包", "Voice Packs", "音声パック")) {
                Picker(theme.tr("自訂錄音包", "Custom Pack", "録音パック"), selection: $audio.activePackID) {
                    Text(theme.tr("不使用", "None", "未使用")).tag(UUID?.none)
                    ForEach(audio.installedPacks) { pack in
                        Text("\(pack.packName)（\(pack.slotFiles.count) 句）").tag(UUID?.some(pack.id))
                    }
                }

                if isJapanese && hasAudioPack {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            theme.tr("缺漏語音補齊", "Missing Slot Fallback", "未収録音声の補完"),
                            systemImage: "arrow.triangle.branch"
                        )
                        .font(.subheadline)
                        Picker(theme.tr("缺漏語音補齊", "Missing Slot Fallback", "未収録音声の補完"), selection: $audio.japanesePackFallbackMode) {
                            Text(theme.tr("系統 TTS", "System TTS", "標準TTS")).tag(SHJapaneseMissingSlotFallback.systemTTS)
                            Text("VOICEVOX").tag(SHJapaneseMissingSlotFallback.voicevox)
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)
                }

                if showVoicevoxControls {
                    if !audio.voicevox.selectableStyleChoices.isEmpty {
                        Picker(
                            theme.tr("VOICEVOX 角色", "VOICEVOX Character", "VOICEVOXキャラ"),
                            selection: Binding(
                                get: { audio.voicevox.activeSelectionKey },
                                set: { newKey in
                                    audio.voicevox.selectStyleByKey(newKey)
                                }
                            )
                        ) {
                            Text(theme.tr("停用（系統 TTS）", "Off (System TTS)", "オフ（標準TTS）")).tag("")
                            ForEach(audio.voicevox.selectableStyleChoices) { choice in
                                Text(choice.displayName).tag(choice.id)
                            }
                        }
                    }

                    Button {
                        showingVoicevoxSheet = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: audio.voicevox.isActive ? "waveform.circle.fill" : "sparkles.rectangle.stack")
                                .font(.body.bold())
                                .foregroundStyle(audio.voicevox.isActive ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr("VOICEVOX 模型", "VOICEVOX Models", "VOICEVOXモデル"))
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.primary)
                                if audio.voicevox.isActive {
                                    Text("\(audio.voicevox.activeCharacterName)（\(audio.voicevox.activeStyleName)）")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                ForEach(audio.detectedLocalPackArchives, id: \.self) { archiveURL in
                    Button {
                        Task { await performVoicePackImport(from: archiveURL) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "tray.and.arrow.down.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(theme.tr("匯入偵測到的語音包", "Import Detected Pack", "検出したパックを読込"))
                                    .font(.caption.bold())
                                    .foregroundStyle(.green)
                                Text(archiveURL.lastPathComponent)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 6)
                            Text(theme.tr("匯入", "Import", "読込"))
                                .font(.caption.bold())
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(.green)
                        }
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showingVoicePackImporter = true
                } label: {
                    Label(theme.tr("匯入錄音包 (.svoice)", "Import Pack (.svoice)", "パックを読込 (.svoice)"), systemImage: "square.and.arrow.down")
                        .font(.subheadline.bold())
                        .foregroundStyle(theme.routeGlowColor)
                }

                NavigationLink {
                    VoicePackStudioView(
                        audioManager: audio,
                        theme: theme,
                        embeddedInNavigationStack: true
                    )
                    .scrollContentBackground(.hidden)
                    .shDrawerNavigationBackground()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.below.square.and.square.filled")
                            .font(.body.bold())
                            .foregroundStyle(.indigo)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.tr("台詞與錄音工坊", "Voice Studio", "台本・録音スタジオ"))
                                .font(.subheadline.bold())
                            Text(theme.tr(
                                "台詞 \(customTextCnt) 句 • 錄音 \(customAudioCnt) 句",
                                "\(customTextCnt) edited • \(customAudioCnt) clips",
                                "台本 \(customTextCnt)件 • 音声 \(customAudioCnt)件"
                            ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let note = importNotice {
                    Text(note)
                        .font(.caption.bold())
                        .foregroundStyle(importIsError ? Color.red : Color.green)
                }
            }

            // 4. Volume & Mixing (retains v3.5.21 live Bluetooth audio route diagnostics!)
            Section {
                volumeSliderRow(
                    title: theme.tr("一般導航音量", "Navigation", "通常ナビ音量"),
                    activeSymbol: "speaker.wave.3.fill",
                    value: $audio.voiceVolume,
                    context: .navigation
                )

                volumeSliderRow(
                    title: theme.tr("播放媒體時音量", "With Media", "メディア再生時"),
                    activeSymbol: "music.note",
                    value: $audio.mediaVoiceVolume,
                    context: .media
                )

                volumeSliderRow(
                    title: theme.tr("通話中音量", "During Call", "通話中"),
                    activeSymbol: "phone.fill",
                    value: $audio.phoneCallVoiceVolume,
                    context: .phoneCall
                )

                HStack(spacing: 6) {
                    Label(
                        theme.tr("持續試播調整音量", "Loop Voice Test", "連続再生で音量調整"),
                        systemImage: audio.isContinuousVolumeTestPlaying ? "stop.circle.fill" : "repeat.circle.fill"
                    )
                    .font(.subheadline)
                    .foregroundStyle(audio.isContinuousVolumeTestPlaying ? Color.orange : Color.primary)
                    SHSettingInfoButton(
                        title: theme.tr("持續試播調整音量", "Loop Voice Test", "連続再生で音量調整"),
                        message: theme.tr(
                            "循環播報語音，方便即時測試手機實體音量鍵與上方三組滑桿，並於下方顯示目前藍牙／音訊路由診斷。",
                            "Loops a sample prompt so you can test hardware volume buttons and sliders live, showing real-time Bluetooth audio routing diagnostics below.",
                            "テスト音声を連続再生して本体音量ボタンやスライダーを調整でき、現在のBluetooth音声ルート診断も表示します。"
                        ),
                        accessibilityHintLabel: infoHint
                    )
                    Spacer(minLength: 4)
                    Toggle("", isOn: Binding(
                        get: { audio.isContinuousVolumeTestPlaying },
                        set: { on in
                            if on {
                                audio.startContinuousVolumeTest()
                            } else {
                                audio.stopContinuousVolumeTest()
                            }
                        }
                    ))
                    .labelsHidden()
                    .accessibilityLabel(theme.tr("持續試播調整音量", "Loop Voice Test", "連続再生で音量調整"))
                }

                // v3.5.21 live Bluetooth audio routing diagnostics banner (preserved!)
                if audio.isContinuousVolumeTestPlaying && !audio.lastAudioDiagnosticsSummary.isEmpty {
                    Text(audio.lastAudioDiagnosticsSummary)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.vertical, 2)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        Label(theme.tr("語音響度增強", "Loudness Boost", "音量ブースト"), systemImage: "waveform.path.ecg")
                            .font(.subheadline)
                        SHSettingInfoButton(
                            title: theme.tr("語音響度增強", "Loudness Boost", "音量ブースト"),
                            message: theme.tr(
                                "提高語音人聲響度以對抗高速風切聲或車室噪音；通話與 HFP 通道會自動關閉以免爆音。",
                                "Boosts vocal loudness against wind or cabin noise; automatically bypassed on phone calls and HFP channels.",
                                "風切り音や車内騒音に対抗するため音声を強調します。通話時は自動でオフになります。"
                            ),
                            accessibilityHintLabel: infoHint
                        )
                    }
                    Picker(theme.tr("語音響度增強", "Loudness Boost", "音量ブースト"), selection: $audio.voiceBoostLevel) {
                        Text(theme.tr("原音", "Off", "オフ")).tag(SHVoiceBoostLevel.off)
                        Text(theme.tr("標準", "Med", "標準")).tag(SHVoiceBoostLevel.standard)
                        Text(theme.tr("超強", "Max", "最大")).tag(SHVoiceBoostLevel.ultra)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Label(theme.tr("藍牙前導靜音", "BT Lead-in", "Bluetooth頭切れ防止"), systemImage: "headphones")
                            .font(.subheadline)
                        SHSettingInfoButton(
                            title: theme.tr("藍牙前導靜音", "BT Lead-in", "Bluetooth頭切れ防止"),
                            message: theme.tr(
                                "部分安全帽耳機或車機從休眠喚醒較慢，在語音前加入極短靜音可避免開頭第一兩個字被吞掉。",
                                "Adds brief silence before speech so sleeping helmet intercoms or car stereos wake up without clipping the first word.",
                                "スリープ中のBluetooth機器を起こすための短い無音を挿入し、語頭の途切れを防ぎます。"
                            ),
                            accessibilityHintLabel: infoHint
                        )
                        Spacer()
                        Text("\(audio.bluetoothLeadInSilenceMs) ms")
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(audio.bluetoothLeadInSilenceMs) },
                            set: { audio.bluetoothLeadInSilenceMs = Int($0.rounded()) }
                        ),
                        in: 0...500,
                        step: 20
                    )
                }

                Toggle(isOn: $audio.duckOtherAppsDuringSpeech) {
                    Label(
                        theme.tr("播報時降低音樂音量", "Duck Other Apps", "案内時に他アプリを減音"),
                        systemImage: "speaker.wave.2.fill"
                    )
                    .font(.subheadline)
                }
            } header: {
                SHSectionHeaderWithInfo(
                    theme.tr("音量與混音", "Volume & Mixing", "音量・ミキシング"),
                    infoMessage: theme.tr(
                        "三組獨立音量優先順序：通話中 > 播放媒體時 > 一般導航。拉到 0% 即該情境靜音；通話中自動維持 -16 dBFS 防爆音並停用連續超速警報。",
                        "Priority: During Call > With Media > Navigation. Set to 0% to mute that context; calls keep -16 dBFS protection and disable continuous overspeed beeps.",
                        "優先順：通話中 > メディア再生時 > 通常ナビ。0% でその状況のみ無音、通話中は -16 dBFS 保護と連続超過音オフを自動維持します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
            }

            // 5. Advanced Audio Routing
            Section(theme.tr("進階音訊路由", "Audio Routing", "詳細オーディオ設定")) {
                SHInfoToggleRow(
                    theme.tr("播報時暫停 Podcast", "Pause Spoken Audio", "ポッドキャスト一時停止"),
                    systemImage: "pause.circle.fill",
                    isOn: $audio.interruptSpokenAudioDuringSpeech,
                    infoMessage: theme.tr(
                        "導航說話時自動暫停有聲書或 Podcast，講完後自動恢復播放，避免人聲重疊。",
                        "Pauses podcasts or audiobooks during spoken guidance and resumes them afterward.",
                        "案内音声の再生中だけポッドキャストやオーディオブックを一時停止します。"
                    ),
                    accessibilityHintLabel: infoHint,
                    font: .subheadline
                )

                SHInfoToggleRow(
                    theme.tr("藍牙改走通話通道", "Bluetooth HFP Channel", "Bluetooth通話チャンネル"),
                    systemImage: "phone.connection.fill",
                    isOn: $audio.promptPlayAsPhoneCallOnBluetooth,
                    infoMessage: theme.tr(
                        "僅在「未播放音樂」時，嘗試透過藍牙通話（HFP）通道插播語音，適合車機停留在收音機來源時使用。若同時連藍牙聽音樂，建議保持關閉以確保音量鍵正常控制。",
                        "Routes prompts over Bluetooth HFP only when no music is playing (useful when your car stereo is on FM radio). Keep off if you listen to Bluetooth music.",
                        "音楽未再生時のみBluetooth通話チャンネル（HFP）で案内します。Bluetooth音楽再生中はオフを推奨します。"
                    ),
                    accessibilityHintLabel: infoHint,
                    font: .subheadline
                )

                SHInfoToggleRow(
                    theme.tr("使用媒體音量播報", "Use Media Volume", "メディア音量で再生"),
                    systemImage: "music.note",
                    isOn: $audio.useMediaSessionForPrompts,
                    infoMessage: theme.tr(
                        "強制讓導航語音走一般媒體音訊通道，與音樂共用同一個系統音量條。",
                        "Forces navigation speech onto the standard media audio channel so it shares one volume bar with music.",
                        "案内音声を通常のメディア音量チャンネルで再生し、音楽と共通の音量バーで調整できるようにします。"
                    ),
                    accessibilityHintLabel: infoHint,
                    font: .subheadline
                )

                if audio.useMediaSessionForPrompts {
                    Toggle(isOn: $audio.useMediaSessionOnlyOnFreeDrive) {
                        Label(
                            theme.tr("僅巡航時套用", "Cruise Mode Only", "巡航モード時のみ"),
                            systemImage: "car.fill"
                        )
                        .font(.subheadline)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("語音與音量", "Voice & Volume", "音声・音量"))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            audio.stopContinuousVolumeTest()
        }
        .task {
            audio.syncActiveAudioOutputDeviceProfile(forceApplyIfSaved: false)
            audio.reloadInstalledPacks()
            audio.scanLocalVoicePackArchives()
            await audio.voicevox.reloadInstalledPacks(allowAutoSelect: audio.voiceLanguage == .japanese)
        }
        .sheet(isPresented: $showingVoicevoxSheet) {
            VoicevoxPackManagerView(audioManager: audio, theme: theme)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingVoicePackImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item]) { url in
                showingVoicePackImporter = false
                Task { await performVoicePackImport(from: url) }
            } onCancel: {
                showingVoicePackImporter = false
            }
            #endif
        }
    }

    @ViewBuilder
    private func volumeSliderRow(
        title: String,
        activeSymbol: String,
        value: Binding<Double>,
        context: SHAudioVolumeContext
    ) -> some View {
        let isMutedValue = value.wrappedValue <= SHVoiceLoudnessPolicy.muteThreshold
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(title, systemImage: isMutedValue ? "speaker.slash.fill" : activeSymbol)
                    .font(.subheadline)
                    .foregroundStyle(isMutedValue ? .secondary : .primary)
                Spacer()
                Text(isMutedValue
                     ? theme.tr("靜音", "Muted", "ミュート")
                     : "\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(isMutedValue ? Color.orange : Color.secondary)
            }
            Slider(
                value: Binding(
                    get: { value.wrappedValue },
                    set: { newVal in
                        if audio.isContinuousVolumeTestPlaying {
                            audio.setVolumeTestPreviewContext(context)
                        }
                        value.wrappedValue = newVal
                    }
                ),
                in: 0.0...1.0,
                step: 0.05,
                onEditingChanged: { editing in
                    if editing && audio.isContinuousVolumeTestPlaying {
                        audio.setVolumeTestPreviewContext(context)
                    }
                }
            )
        }
    }

    private func performVoicePackImport(from url: URL) async {
        do {
            let imported = try await audio.importVoicePack(from: url)
            audio.scanLocalVoicePackArchives()
            importIsError = false
            importNotice = theme.tr(
                "已匯入「\(imported.packName)」（\(imported.slotFiles.count) 句）",
                "Imported \"\(imported.packName)\" (\(imported.slotFiles.count) clips)",
                "「\(imported.packName)」を読み込みました（\(imported.slotFiles.count)件）"
            )
        } catch {
            importIsError = true
            importNotice = theme.tr(
                "匯入失敗：\(error.localizedDescription)",
                "Import failed: \(error.localizedDescription)",
                "読み込み失敗：\(error.localizedDescription)"
            )
        }
    }
}

@MainActor
private func resolvedAudioDeviceTitle(
    displayName: String,
    category: SHAudioOutputDeviceCategory,
    theme: ThemeManager
) -> String {
    let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    if category != .builtInSpeaker && !trimmed.isEmpty {
        return trimmed
    }
    switch theme.appLanguage {
    case .traditionalChinese: return category.defaultZhTitle
    case .english: return category.defaultEnTitle
    case .japanese: return category.defaultJaTitle
    }
}

/// Management list of all remembered per-audio-device voice profiles.
private struct SavedAudioDeviceProfilesSubView: View {
    let theme: ThemeManager
    @Bindable var audio: AudioPromptManager

    var body: some View {
        List {
            Section {
                ForEach(audio.sortedSavedAudioDeviceProfiles) { profile in
                    let isCurrent = (profile.profileKey == audio.currentAudioDeviceProfileKey)
                    let title = resolvedAudioDeviceTitle(
                        displayName: profile.displayName,
                        category: profile.category,
                        theme: theme
                    )
                    let boostLabel: String = {
                        switch profile.voiceBoostLevel {
                        case .off: return theme.tr("原音", "Off", "オフ")
                        case .standard: return theme.tr("標準", "Med", "標準")
                        case .ultra: return theme.tr("超強", "Max", "最大")
                        }
                    }()
                    let navVol = min(1.0, max(0.0, profile.voiceVolume))
                    let mediaVol = SHVoiceLoudnessPolicy.resolveMediaVoiceVolume(
                        savedMediaVolume: profile.mediaVoiceVolume,
                        fallbackNavigationVolume: navVol,
                        hasSavedLegacyNavigationVolume: true
                    )
                    let callVol = SHVoiceLoudnessPolicy.resolvePhoneCallVoiceVolume(
                        savedCallVolume: profile.phoneCallVoiceVolume,
                        legacyBehavior: profile.phoneCallVoiceBehavior,
                        legacyPlayDuringCall: profile.playVoiceDuringPhoneCall
                    )
                    let fmtVol: (Double) -> String = { v in
                        v <= SHVoiceLoudnessPolicy.muteThreshold
                            ? theme.tr("靜音", "Muted", "ミュート")
                            : "\(Int((v * 100).rounded()))%"
                    }
                    let volumesSummary = theme.tr(
                        "導航 \(fmtVol(navVol))・媒體 \(fmtVol(mediaVol))・通話 \(fmtVol(callVol))",
                        "Nav \(fmtVol(navVol))・Media \(fmtVol(mediaVol))・Call \(fmtVol(callVol))",
                        "ナビ \(fmtVol(navVol))・メディア \(fmtVol(mediaVol))・通話 \(fmtVol(callVol))"
                    )
                    HStack(spacing: 12) {
                        Image(systemName: profile.category.sfSymbolName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background((isCurrent ? Color.blue : Color.gray).gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                if isCurrent {
                                    Text(theme.tr("使用中", "Active", "使用中"))
                                        .font(.caption2.bold())
                                        .lineLimit(1)
                                        .fixedSize()
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.16), in: Capsule())
                                        .foregroundStyle(Color.green)
                                }
                            }
                            Text("\(profile.voiceLanguage.nativeLabel) • \(volumesSummary) • \(boostLabel) • \(profile.bluetoothLeadInSilenceMs)ms")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .frame(minHeight: SHLayout.minTouchTarget)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !isCurrent {
                            Button(role: .destructive) {
                                audio.deleteSavedAudioDeviceProfile(forKey: profile.profileKey)
                            } label: {
                                Label(theme.tr("刪除", "Delete", "削除"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("已記憶裝置", "Saved Devices", "記憶済みの機器"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sub-Page 3: Appearance, 3D Junction Guidance & Display

private struct ThemeAppearanceSubView: View {
    @Bindable var theme: ThemeManager

    /// Active self-rendered junction display modes only (deprecated legacy `.customImagesOnly` excluded).
    private static let activeJunctionDisplayModes: [SHJunctionFallbackMode] = [
        .firstPerson3D,
        .topDownTactical,
        .signboardAndLaneCard
    ]

    private var infoHint: String {
        theme.tr("說明", "Info", "説明")
    }

    private func minuteBinding(_ keyPath: ReferenceWritableKeyPath<ThemeManager, Int>) -> Binding<Date> {
        Binding<Date>(
            get: {
                let mins = max(0, min(1439, theme[keyPath: keyPath]))
                var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
                comps.hour = mins / 60
                comps.minute = mins % 60
                return Calendar.current.date(from: comps) ?? Date()
            },
            set: { newDate in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                theme[keyPath: keyPath] = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
            }
        )
    }

    private func junctionDisplayModeTitle(_ mode: SHJunctionFallbackMode) -> String {
        switch mode {
        case .firstPerson3D:
            return theme.tr("3D 實景路口（推薦）", "3D Junction View (Recommended)", "3D 交差点ビュー（推奨）")
        case .topDownTactical:
            return theme.tr("2D 路口俯視圖", "2D Top-Down Map", "2D 俯瞰マップ")
        case .signboardAndLaneCard:
            return theme.tr("路牌與車道卡", "Signboard & Lanes", "看板・車線カード")
        case .customImagesOnly:
            return theme.tr("3D 實景路口（推薦）", "3D Junction View (Recommended)", "3D 交差点ビュー（推奨）")
        }
    }

    var body: some View {
        Form {
            // 1. Auto Time-of-Day Theme
            Section {
                Picker(theme.tr("切換模式", "Schedule", "切替モード"), selection: $theme.autoThemeScheduleMode) {
                    ForEach(SHAutoThemeScheduleMode.allCases) { mode in
                        Text(mode.localizedName(theme.appLanguage)).tag(mode)
                    }
                }

                if theme.autoThemeScheduleMode != .off {
                    Picker(theme.tr("日間主題", "Day Theme", "昼間テーマ"), selection: $theme.dayThemePreset) {
                        ForEach(SHThemePreset.schedulableCases) { p in
                            Text(p.localizedName(theme.appLanguage)).tag(p)
                        }
                    }

                    Picker(theme.tr("夜間主題", "Night Theme", "夜間テーマ"), selection: $theme.nightThemePreset) {
                        ForEach(SHThemePreset.schedulableCases) { p in
                            Text(p.localizedName(theme.appLanguage)).tag(p)
                        }
                    }

                    if theme.autoThemeScheduleMode == .customSchedule {
                        DatePicker(
                            theme.tr("日間開始", "Day Starts", "昼間開始"),
                            selection: minuteBinding(\.dayStartMinuteOfDay),
                            displayedComponents: .hourAndMinute
                        )
                        DatePicker(
                            theme.tr("夜間開始", "Night Starts", "夜間開始"),
                            selection: minuteBinding(\.nightStartMinuteOfDay),
                            displayedComponents: .hourAndMinute
                        )
                    }
                }
            } header: {
                Text(theme.tr("自動切換主題", "Auto Theme", "自動テーマ切替"))
            } footer: {
                if theme.autoThemeScheduleMode != .off {
                    Text(theme.scheduleStatusDescription())
                }
            }

            // 2. Theme & Colors
            Section(theme.tr("主題與配色", "Theme & Colors", "テーマ・配色")) {
                Picker(theme.tr("主題風格", "Theme Preset", "テーマ"), selection: $theme.selectedPreset) {
                    ForEach(SHThemePreset.allCases) { p in
                        Text(p.localizedName(theme.appLanguage)).tag(p)
                    }
                }
                .disabled(theme.autoThemeScheduleMode != .off)
                .opacity(theme.autoThemeScheduleMode != .off ? 0.55 : 1.0)

                ColorPicker(theme.tr("玻璃色調", "Glass Tint", "ガラス色"), selection: Binding(
                    get: { theme.glassTintColor },
                    set: { theme.selectedPreset = .custom; theme.glassTintColor = $0 }
                ), supportsOpacity: false)

                ColorPicker(theme.tr("路線顏色", "Route Color", "ルート色"), selection: Binding(
                    get: { theme.routeGlowColor },
                    set: { theme.selectedPreset = .custom; theme.routeGlowColor = $0 }
                ), supportsOpacity: false)

                VStack(alignment: .leading, spacing: 8) {
                    Text(theme.tr(
                        "玻璃不透明度：\(Int((theme.glassOpacity * 100).rounded()))%",
                        "Glass Opacity: \(Int((theme.glassOpacity * 100).rounded()))%",
                        "ガラス不透明度：\(Int((theme.glassOpacity * 100).rounded()))%"
                    ))
                    .font(.caption)
                    Slider(value: $theme.glassOpacity, in: 0.25...0.92)

                    ZStack {
                        LinearGradient(
                            colors: theme.effectiveDarkMapMode
                                ? [Color(hex: "#0D1B2A"), Color(hex: "#1B3A5C"), Color(hex: "#153B2C")]
                                : [Color(hex: "#D6E8F8"), Color(hex: "#B7D6EE"), Color(hex: "#C5E8C8")],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        GeometryReader { geo in
                            Path { p in
                                let w = geo.size.width
                                let h = geo.size.height
                                p.move(to: CGPoint(x: w * 0.05, y: h * 0.88))
                                p.addLine(to: CGPoint(x: w * 0.48, y: h * 0.34))
                                p.addLine(to: CGPoint(x: w * 0.95, y: h * 0.68))
                            }
                            .stroke(theme.routeGlowColor, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                        }

                        let bannerPreviewInk: Color = theme.effectiveDarkMapMode ? .white : Color(hex: "#0F172A")
                        HStack(spacing: 10) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.turn.up.right")
                                    .font(.caption.bold())
                                    .foregroundStyle(bannerPreviewInk)
                                Text("620 m")
                                    .font(.caption.bold().monospacedDigit())
                                    .foregroundStyle(bannerPreviewInk)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .shAppleMapsTopBannerGlass(theme, cornerRadius: 14)

                            HStack(spacing: 6) {
                                Text("24")
                                    .font(.caption.bold().monospacedDigit())
                                Text(theme.tr("分", "min", "分"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .shAppleMapsSheetGlass(theme, cornerRadius: 14)
                        }
                    }
                    .frame(height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
                }
            }

            // 3. Text & Button Scale
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(
                            theme.tr("字體大小", "Text Size", "文字サイズ"),
                            systemImage: "textformat.size"
                        )
                        .font(.subheadline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        Spacer(minLength: 6)
                        Text(theme.fontSizeScale.localizedName(theme.appLanguage))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(theme.routeGlowColor)
                    }
                    Picker(theme.tr("字體大小", "Text Size", "文字サイズ"), selection: $theme.fontSizeScale) {
                        ForEach(SHFontSizeScale.allCases) { scale in
                            Text(scale.localizedName(theme.appLanguage)).tag(scale)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(
                            theme.tr("按鈕與面板", "Controls", "ボタンサイズ"),
                            systemImage: "arrow.up.left.and.arrow.down.right"
                        )
                        .font(.subheadline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        Spacer(minLength: 6)
                        Text(theme.interfaceSizeScale.localizedName(theme.appLanguage))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(theme.routeGlowColor)
                    }
                    Picker(theme.tr("按鈕與面板", "Controls", "ボタンサイズ"), selection: $theme.interfaceSizeScale) {
                        ForEach(SHInterfaceSizeScale.allCases) { scale in
                            Text(scale.localizedName(theme.appLanguage)).tag(scale)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                let fScale = theme.hudFontScale(compact: false)
                let uScale = theme.hudControlScale(compact: false)
                let scalePreviewPrimary: Color = theme.effectiveDarkMapMode ? .white : Color(hex: "#0F172A")
                let scalePreviewSecondary: Color = theme.effectiveDarkMapMode ? .white.opacity(0.85) : Color(hex: "#334155")
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.turn.up.right")
                            .font(.system(size: 18 * uScale, weight: .bold))
                            .foregroundStyle(scalePreviewPrimary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("250 m")
                                .font(.system(size: min(22, 16 * fScale), weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(scalePreviewPrimary)
                            Text(theme.tr("忠孝東路四段", "Zhongxiao E. Rd.", "忠孝東路四段"))
                                .font(.system(size: min(16, 12 * fScale), weight: .semibold))
                                .foregroundStyle(scalePreviewSecondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8 * min(1.15, max(0.88, uScale)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .shAppleMapsTopBannerGlass(theme, cornerRadius: 16)

                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 16 * uScale, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: min(50, max(36, 40 * uScale)), height: min(50, max(36, 40 * uScale)))
                        .shAppleMapsOrbGlass(theme)
                }
                .environment(\.colorScheme, theme.effectiveDarkMapMode ? .dark : .light)
                .padding(.vertical, 4)
            } header: {
                SHSectionHeaderWithInfo(
                    theme.tr("字體與介面大小", "Text & Control Size", "文字・UIサイズ"),
                    infoMessage: theme.tr(
                        "分別調整導航字體（指引、路名、時速與選單）與功能鈕／面板縮放比例，直橫向畫面皆即時套用。",
                        "Independently scales navigation text and HUD buttons/panels across both portrait and landscape.",
                        "案内文字とボタン・パネルのサイズを個別に調整でき、縦横画面に即時反映されます。"
                    ),
                    accessibilityHintLabel: infoHint
                )
            }

            // 4. Self-Rendered 3D Junction Guidance (relocated from Alerts & legacy 2D `.customImagesOnly` removed)
            Section {
                Toggle(isOn: $theme.enableJunctionRealViewPopup) {
                    Label(theme.tr("顯示 3D 路口引導", "3D Junction Guidance", "3D 交差点ガイド"), systemImage: "road.lanes.curved.right")
                }
                if theme.enableJunctionRealViewPopup {
                    Picker(
                        theme.tr("顯示樣式", "Display Style", "表示スタイル"),
                        selection: Binding(
                            get: {
                                theme.junctionFallbackMode == .customImagesOnly
                                    ? .firstPerson3D
                                    : theme.junctionFallbackMode
                            },
                            set: { theme.junctionFallbackMode = $0 }
                        )
                    ) {
                        ForEach(Self.activeJunctionDisplayModes) { mode in
                            Text(junctionDisplayModeTitle(mode)).tag(mode)
                        }
                    }
                    Picker(
                        theme.tr("觸發範圍", "Trigger Scope", "表示対象"),
                        selection: $theme.junctionTriggerScope
                    ) {
                        ForEach(SHJunctionTriggerScope.allCases) { scope in
                            Text(scope.localizedTitle(theme.appLanguage)).tag(scope)
                        }
                    }
                    Picker(
                        theme.tr("顯示時機", "Trigger Timing", "表示タイミング"),
                        selection: $theme.junctionTriggerTiming
                    ) {
                        ForEach(SHJunctionTriggerTiming.allCases) { timing in
                            Text(timing.localizedTitle(theme.appLanguage)).tag(timing)
                        }
                    }
                }
            } header: {
                SHSectionHeaderWithInfo(
                    theme.tr("3D 路口引導", "3D Junction Guidance", "3D 交差点ガイド"),
                    infoMessage: theme.tr(
                        "接近高快速交流道、複雜分叉或圓環時，直接以離線 OSM 路網即時渲染 3D 或俯視路口引導卡，無需另外下載靜態圖片包。",
                        "Renders live 3D or top-down junction guidance directly from offline OSM road geometry at ramps, forks, and roundabouts—no static image pack needed.",
                        "ランプや複雑な分岐に近づくと、オフライン地図データからリアルタイムに3D／俯瞰ガイドを描画します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
            }

            // 5. Map & HUD Controls
            Section(theme.tr("地圖與操作", "Map & Controls", "地図・操作")) {
                SHInfoToggleRow(
                    theme.tr("3D 近景傾斜視角", "3D Close-Tilt View", "3D クローズチルト"),
                    isOn: $theme.enableImmersive3DNavCamera,
                    infoMessage: theme.tr(
                        "導航時自動拉近視野並加深前傾角度，凸顯 3D 建築立體感（會一併啟用 3D 建築物）。",
                        "Zooms closer with deeper forward tilt during navigation to highlight 3D buildings (also enables 3D Buildings).",
                        "ナビ時に視点を近づけて前傾を強め、3D建物を立体的に表示します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                SHInfoToggleRow(
                    theme.tr("顯示歷史路況", "Offline Traffic Layer", "渋滞傾向レイヤー"),
                    isOn: $theme.showOfflineTrafficOverlay,
                    infoMessage: theme.tr(
                        "在地圖道路旁以顏色標示常態尖離峰車流狀況，完全離線顯示。",
                        "Draws subtle color-coded historical traffic ribbons along roads completely offline.",
                        "道路沿いに時間帯別の常態的な混雑傾向をオフラインで表示します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                SHInfoToggleRow(
                    theme.tr("自動隱藏按鈕", "Auto-Hide Controls", "ボタン自動非表示"),
                    isOn: $theme.autoHideHudControls,
                    infoMessage: theme.tr(
                        "行駛中數秒無觸控自動收起右側工具列，只保留導航核心資訊，輕點地圖即可展開。",
                        "Fades out side HUD buttons after a few idle seconds while driving; tap the map anytime to reveal.",
                        "走行中に操作がないとサイドボタンを自動で隠し、地図タップで再表示します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                Toggle(theme.tr("依車種切換配色", "Theme by Vehicle", "車種別テーマ切替"), isOn: $theme.autoSwitchByVehicle)
                SHInfoToggleRow(
                    theme.tr("手套大按鈕", "Glove Mode", "グローブ大ボタン"),
                    isOn: $theme.isGloveLargeButtonMode,
                    infoMessage: theme.tr(
                        "放大導航與工具按鈕尺寸，方便騎車配戴手套時點擊。",
                        "Enlarges tap targets across HUD buttons for easier use while wearing riding gloves.",
                        "グローブ着用時でも押しやすいように操作ボタンを拡大します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                SHInfoToggleRow(
                    theme.tr("強光高對比", "Sunlight Contrast", "強光高コントラスト"),
                    isOn: $theme.isSunlightHighContrast,
                    infoMessage: theme.tr(
                        "強化大太陽直射下的路名、路線與卡片對比度，提升戶外辨識度。",
                        "Boosts road, route, and HUD contrast for legibility under harsh direct sunlight.",
                        "強い日差しの下でも見やすいように路線とHUDのコントラストを強調します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                SHInfoToggleRow(
                    theme.tr("拖曳後自動回正", "Auto-Recenter", "操作後に自動復帰"),
                    isOn: $theme.autoRecenterMapAfterPan,
                    infoMessage: theme.tr(
                        "手動滑動瀏覽地圖後，停止操作 8 秒自動回到目前車輛位置。",
                        "Automatically snaps the camera back to your vehicle 8 seconds after panning the map.",
                        "地図をドラッグした後、8秒間操作がないと現在地へ自動で戻ります。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                SHInfoToggleRow(
                    theme.tr("偵測剪貼簿連結", "Clipboard Links", "クリップボード検出"),
                    isOn: $theme.autoDetectClipboardLinks,
                    infoMessage: theme.tr(
                        "回到 App 時若剪貼簿有 Google Maps 地點連結，自動提示一鍵解析導航。",
                        "Detects Google Maps links on your clipboard when opening Shiori for 1-tap routing.",
                        "起動時にクリップボード内のGoogleマップURLを検出し、ワンタップで案内できます。"
                    ),
                    accessibilityHintLabel: infoHint
                )
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("外觀與顯示", "Appearance & Display", "外観・表示"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if theme.junctionFallbackMode == .customImagesOnly {
                theme.junctionFallbackMode = .firstPerson3D
            }
        }
    }
}

// MARK: - Sub-Page 4: Music Playback Settings

private struct MusicPlaybackSettingsSubView: View {
    @Bindable var theme: ThemeManager
    @Bindable var music: SHMusicControlManager

    private var infoHint: String {
        theme.tr("說明", "Info", "説明")
    }

    var body: some View {
        Form {
            Section {
                ForEach(SHMusicAppShortcut.primarySelectableApps) { app in
                    let isSelected = (music.preferredApp == app)
                    Button {
                        music.selectPreferredApp(app)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: app.sfSymbolName)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(app.accentColor.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.displayName)
                                    .font(.body.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(.primary)
                                Text(platformCapabilityHint(app))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(app.accentColor)
                            }
                        }
                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr(
                        "預設音樂來源：\(app.displayName)",
                        "Preferred Music Platform: \(app.displayName)",
                        "優先音楽サービス：\(app.displayName)"
                    ))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            } header: {
                SHSectionHeaderWithInfo(
                    theme.tr("音樂平台", "Music App", "音楽サービス"),
                    infoMessage: theme.tr(
                        "Apple Music 支援內建播放、切歌與挑歌；Spotify 與 YouTube Music 支援播放偵測、語音避讓、藍牙輸出切換與一鍵開啟，且不會誤喚醒 Apple Music。",
                        "Apple Music supports built-in playback, skip, and library picking. Spotify and YouTube Music support playback detection, voice-ducking sync, output switching, and 1-tap launch without waking Apple Music.",
                        "Apple Musicは直接再生・選曲に対応。Spotify・YouTube Musicは再生検出、音声ダッキング連携、出力切替、ワンタップ起動に対応します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
            }

            Section(theme.tr("導航音樂圓鈕", "HUD Music Orb", "HUD音楽ボタン")) {
                Toggle(
                    theme.tr("顯示音樂圓鈕", "Show Music Orb", "音楽ボタンを表示"),
                    isOn: $music.isMusicControlEnabled
                )
                Toggle(
                    theme.tr("他 App 播放時顯示", "Auto-Show on Audio", "他アプリ再生時に表示"),
                    isOn: $music.autoShowOnOtherAudio
                )
            }

            Section {
                Button {
                    music.openApp(music.preferredApp)
                } label: {
                    Label(
                        theme.tr("開啟 \(music.preferredApp.displayName)", "Open \(music.preferredApp.displayName)", "\(music.preferredApp.displayName) を開く"),
                        systemImage: "arrow.up.right.square.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(music.preferredApp.accentColor)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("音樂控制", "Music Control", "音楽コントロール"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func platformCapabilityHint(_ app: SHMusicAppShortcut) -> String {
        switch app {
        case .appleMusic:
            return theme.tr("內建播放控制、切歌與挑歌", "Built-in controls & library", "再生・切替・選曲に対応")
        case .spotify, .youtubeMusic:
            return theme.tr("狀態偵測、輸出切換與一鍵開啟", "Live status & 1-tap launch", "状態検出・ワンタップ起動")
        case .kkbox, .podcasts:
            return theme.tr("一鍵快速開啟", "1-tap quick launch", "ワンタップ起動")
        }
    }
}

// MARK: - Sub-Page 5: Performance & Power Settings

private struct PerformanceSettingsSubView: View {
    @Bindable var theme: ThemeManager
    @Bindable var nav: NavSessionController

    private var infoHint: String {
        theme.tr("說明", "Info", "説明")
    }

    var body: some View {
        Form {
            Section(theme.tr("畫面渲染", "Rendering", "描画")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(theme.tr("導航幀率上限", "Frame-Rate Cap", "フレームレート上限"))
                        .font(.subheadline)
                    Picker(theme.tr("導航幀率上限", "Frame-Rate Cap", "フレームレート上限"), selection: $theme.mapFrameRateCap) {
                        ForEach(ShioriMapFrameRateCap.allCases) { cap in
                            Text(cap.displayLabel).tag(cap)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                SHInfoToggleRow(
                    theme.tr("靜止降為 30 FPS", "30 FPS When Stopped", "停車時は 30 FPS"),
                    isOn: $theme.enableStationaryFrameRateDrop,
                    infoMessage: theme.tr(
                        "等紅綠燈或車輛停妥時自動降低地圖更新頻率省電，起步時立即恢復原幀率。",
                        "Lowers map refresh rate while stopped at lights to save battery, restoring instantly when moving.",
                        "信号待ちや停車中は描画頻度を下げて省電力化し、発進すると即座に復帰します。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                SHInfoToggleRow(
                    theme.tr("高溫自動降幀", "Thermal Throttle", "高温時の自動制限"),
                    isOn: $theme.enableThermalFrameRateThrottle,
                    infoMessage: theme.tr(
                        "機身發熱時自動降低渲染幀率以減少發熱與掉電，保護手機電池。",
                        "Reduces rendering frame rate if the device gets hot to prevent overheating.",
                        "端末が発熱した際に自動でフレームレートを抑え、過熱を防ぎます。"
                    ),
                    accessibilityHintLabel: infoHint
                )
                Toggle(theme.tr("顯示 3D 建築物", "3D Buildings", "3D 建物を表示"), isOn: $theme.enable3DBuildings)
            }

            Section(theme.tr("感測與螢幕", "Sensors & Screen", "センサー・画面")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        Text(theme.tr("感測取樣頻率", "Sensor Rate", "センサー頻度"))
                            .font(.subheadline)
                        SHSettingInfoButton(
                            title: theme.tr("感測取樣頻率", "Sensor Rate", "センサー頻度"),
                            message: theme.tr(
                                "控制陀螺儀與氣壓計更新頻率。較高頻率有助於高架／平面判別與隧道慣性推算，但會略增耗電。",
                                "Controls IMU and barometer polling rate. Higher rates improve viaduct/tunnel detection at slightly higher battery use.",
                                "ジャイロ・気圧計の更新頻度です。高いほど高架・トンネル判定が機敏になります。"
                            ),
                            accessibilityHintLabel: infoHint
                        )
                    }
                    Picker(theme.tr("感測取樣頻率", "Sensor Rate", "センサー頻度"), selection: $theme.imuSamplingRate) {
                        ForEach(SHImuSamplingRate.allCases) { rate in
                            Text(rate.displayLabel).tag(rate)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                Toggle(theme.tr("待機螢幕常亮", "Keep Screen Awake", "待機中も画面オン"), isOn: $theme.keepScreenAwakeWhileIdle)
            }

            Section(theme.tr("快速預設", "Presets", "プリセット")) {
                HStack(spacing: 8) {
                    ForEach(SHPerformanceMode.allCases) { preset in
                        Button {
                            theme.applyPerformancePreset(preset)
                        } label: {
                            Text(preset.localizedName(theme.appLanguage))
                                .font(.caption.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget - 8)
                        }
                        .buttonStyle(.bordered)
                        .tint(theme.performanceSettings == preset.presetSettings ? theme.routeGlowColor : Color.secondary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("效能與省電", "Performance & Power", "動作・省電力"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: theme.performanceSettings) { _, _ in
            nav.refreshIdleTimerAndPerformanceMode()
        }
    }
}

// MARK: - Sub-Page 6: App Update Check

private struct AppUpdateSettingsSubView: View {
    let appUpdate: SHAppUpdateService
    let mapManager: ShioriMapVault
    let theme: ThemeManager

    var body: some View {
        Form {
            Section(theme.tr("目前版本", "Installed Version", "現在のバージョン")) {
                LabeledContent(theme.tr("版本", "Version", "バージョン"), value: "v\(appUpdate.currentVersion)")
                LabeledContent("Build", value: "\(appUpdate.currentBuild)")
                if let checked = appUpdate.lastCheckedAt {
                    LabeledContent(
                        theme.tr("上次檢查", "Last Checked", "最終確認"),
                        value: checked.formatted(date: .abbreviated, time: .shortened)
                    )
                }
            }

            Section(theme.tr("更新狀態", "Update Status", "アップデート状況")) {
                if let release = appUpdate.availableUpdate {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(release.versionBadge, systemImage: "sparkles")
                                .font(.headline)
                                .foregroundStyle(.green)
                            Spacer()
                            if appUpdate.isCurrentUpdateSkipped {
                                Text(theme.tr("已略過", "Skipped", "スキップ済"))
                                    .font(.caption2.bold())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.16), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let date = release.releasedAt, !date.isEmpty {
                            Text(theme.tr("發佈日：\(date.prefix(10))", "Released: \(date.prefix(10))", "公開日：\(date.prefix(10))"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(release.notes)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            _ = appUpdate.openDownloadFolder()
                        } label: {
                            Label(
                                theme.tr("下載新版 .ipa", "Download New .ipa", "新版 .ipa を取得"),
                                systemImage: "arrow.up.right.square.fill"
                            )
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)

                        if appUpdate.isCurrentUpdateSkipped {
                            Button(theme.tr("取消略過", "Unskip Version", "スキップ解除")) {
                                appUpdate.clearSkippedVersion()
                            }
                            .font(.caption.bold())
                            .frame(minHeight: SHLayout.minTouchTarget)
                        } else {
                            Button(theme.tr("略過此版", "Skip Version", "この版をスキップ")) {
                                appUpdate.skipCurrentAvailableUpdate()
                            }
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .frame(minHeight: SHLayout.minTouchTarget)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    Text(appUpdate.lastStatusMessage ?? theme.tr("目前已是最新版本。", "You are running the latest version.", "最新バージョンです。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Button {
                    Task {
                        await appUpdate.checkForUpdateManually(using: mapManager)
                    }
                } label: {
                    HStack {
                        if appUpdate.isChecking {
                            ProgressView()
                                .padding(.trailing, 4)
                        }
                        Label(
                            theme.tr("立即檢查更新", "Check Now", "今すぐ確認"),
                            systemImage: "arrow.clockwise"
                        )
                        .font(.subheadline.bold())
                    }
                }
                .disabled(appUpdate.isChecking)

                Button {
                    _ = appUpdate.openDownloadFolder()
                } label: {
                    Label(
                        theme.tr("開啟下載資料夾", "Open Download Folder", "ダウンロードフォルダを開く"),
                        systemImage: "folder.badge.person.crop"
                    )
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("檢查更新", "App Updates", "アップデート"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sub-Page 7: Dedicated Local Backup & Restore Center

private struct BackupAndRestoreSubView: View {
    let backup: BackupManager
    let theme: ThemeManager
    let audio: AudioPromptManager
    let recorder: TripRecorder
    let music: SHMusicControlManager?
    let nav: NavSessionController

    @State private var showingBackupRestoreImporter: Bool = false
    @State private var exportedBackupURL: URL?
    @State private var backupErrorMessage: String?

    private var infoHint: String {
        theme.tr("說明", "Info", "説明")
    }

    var body: some View {
        Form {
            Section {
                if backup.isProcessingBackup {
                    ProgressView(theme.tr("處理備份中...", "Processing backup...", "バックアップ処理中..."))
                } else {
                    Button {
                        backupErrorMessage = nil
                        Task {
                            do {
                                exportedBackupURL = try await backup.exportBackupArchive()
                            } catch {
                                backupErrorMessage = theme.tr(
                                    "匯出備份失敗：\(error.localizedDescription)",
                                    "Backup export failed: \(error.localizedDescription)",
                                    "バックアップ書き出し失敗：\(error.localizedDescription)"
                                )
                            }
                        }
                    } label: {
                        Label(theme.tr("匯出備份檔 (.sbak)", "Export Backup (.sbak)", "バックアップ書出 (.sbak)"), systemImage: "externaldrive.badge.timemachine")
                    }

                    Button {
                        backupErrorMessage = nil
                        showingBackupRestoreImporter = true
                    } label: {
                        Label(theme.tr("還原備份檔 (.sbak)", "Restore Backup (.sbak)", "バックアップ復元 (.sbak)"), systemImage: "arrow.clockwise.icloud")
                    }
                }

                if let url = exportedBackupURL {
                    ShareLink(item: url) {
                        Label(theme.tr(
                            "分享／儲存 \(url.lastPathComponent)",
                            "Share / Save \(url.lastPathComponent)",
                            "\(url.lastPathComponent) を共有・保存"
                        ), systemImage: "square.and.arrow.up")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    }
                }

                if let err = backupErrorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            backupErrorMessage = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .shMinimumTouchTarget()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("關閉錯誤提示", "Dismiss Error", "エラーを閉じる"))
                    }
                } else if let msg = backup.lastBackupMessage {
                    Label(msg, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            } header: {
                SHSectionHeaderWithInfo(
                    theme.tr("本機備份 (.sbak)", "Local Backup (.sbak)", "ローカルバックアップ (.sbak)"),
                    infoMessage: theme.tr(
                        "將所有偏好設定、收藏地點、愛車資料、自訂語音包與行程紀錄打包為單一 .sbak 檔案，換機或重裝 App 時可一鍵完整還原。",
                        "Packages all settings, saved places, vehicles, custom voice packs, and trip logs into a single .sbak archive for 1-tap restore.",
                        "設定、お気に入り、車両情報、音声パック、走行履歴を1つの .sbak ファイルにまとめて保存・復元できます。"
                    ),
                    accessibilityHintLabel: infoHint
                )
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("備份與還原", "Backup & Restore", "バックアップ・復元"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingBackupRestoreImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item]) { url in
                showingBackupRestoreImporter = false
                backupErrorMessage = nil
                Task {
                    do {
                        try await backup.restoreBackupArchive(from: url)
                        theme.reloadFromUserDefaults()
                        audio.reloadFromUserDefaults()
                        music?.reloadFromUserDefaults()
                        audio.isMuted = !theme.enableVoiceGuidance
                        if !theme.enableVoiceGuidance {
                            audio.stopAllPlayback()
                        }
                        audio.reloadInstalledPacks()
                        nav.reloadPreferencesFromUserDefaults()
                        nav.refreshIdleTimerAndPerformanceMode()
                        await recorder.refreshTrips()
                    } catch {
                        backupErrorMessage = theme.tr(
                            "還原備份失敗：\(error.localizedDescription)",
                            "Backup restore failed: \(error.localizedDescription)",
                            "バックアップ復元失敗：\(error.localizedDescription)"
                        )
                    }
                }
            } onCancel: {
                showingBackupRestoreImporter = false
            }
            #endif
        }
    }
}

#Preview("Categorized Settings Hub") {
    let deps = SHAppDependencies(inMemoryPreview: true)
    SettingsAndThemeSheetView(
        theme: deps.themeManager,
        mapManager: deps.mapManager,
        backup: deps.backupManager,
        audio: deps.audioManager,
        recorder: deps.tripRecorder,
        nav: deps.navSession
    )
    .modelContainer(deps.modelContainer)
}
