import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import ShioriMapCoreSwift

/// New Req #3: Shiori-style Categorized Settings Hub separating Navigation/Alerts,
/// Voice Studio, Trip History (BlackBox), Liquid Glass Appearance, and Offline Map/Backup into distinct sub-pages.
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
                Section(theme.tr("導航與行車警示", "Navigation & Safety Alerts")) {
                    NavigationLink {
                        NavAlertSettingsSubView(theme: theme, nav: nav)
                    } label: {
                        settingsCategoryRow(
                            icon: "bell.badge.fill",
                            tint: .red,
                            title: theme.tr("測速與導航提示", "Cameras & Navigation"),
                            subtitle: theme.tr("測速照相、科技執法、路線偏好", "Cameras, alerts & routing")
                        )
                    }

                    NavigationLink {
                        VoiceSettingsContainerView(theme: theme, audio: audio)
                    } label: {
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
                                modeSuffix = theme.tr("（僅執法／測速）", " (Alerts Only)", "（取締りのみ）")
                            } else if !theme.enableEnforcementVoiceGroup && theme.enableNavigationVoiceGroup {
                                modeSuffix = theme.tr("（僅導航播報）", " (Nav Only)", "（案内のみ）")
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
                        settingsCategoryRow(
                            icon: "waveform.badge.mic",
                            tint: .indigo,
                            title: theme.tr("語音設定與語音包", "Voice & Voice Packs"),
                            subtitle: "\(activeDevName) • \(activeVoiceName)"
                        )
                    }
                }

                Section(theme.tr("行程與外觀", "Trips & Appearance")) {
                    NavigationLink {
                        TripHistoryView(recorder: recorder, theme: theme, embeddedInNavigationStack: true)
                            .scrollContentBackground(.hidden)
                            .shDrawerNavigationBackground()
                    } label: {
                        settingsCategoryRow(
                            icon: "gauge.with.dots.needle.67percent",
                            tint: .teal,
                            title: theme.tr("路線紀錄", "Trip History"),
                            subtitle: theme.tr("軌跡與測速紀錄", "Trips & camera logs")
                        )
                    }

                    NavigationLink {
                        ThemeAppearanceSubView(theme: theme)
                    } label: {
                        settingsCategoryRow(
                            icon: "paintbrush.fill",
                            tint: .purple,
                            title: theme.tr("地圖外觀與主題", "Map Style & Theme", "地図外観とテーマ"),
                            subtitle: theme.settingsRowThemeSubtitle
                        )
                    }

                    if let music {
                        NavigationLink {
                            MusicPlaybackSettingsSubView(theme: theme, music: music)
                        } label: {
                            let statusText = music.isMusicControlEnabled
                                ? theme.tr("HUD 圓鈕開啟", "HUD Orb On", "HUD表示オン")
                                : theme.tr("已隱藏", "Hidden", "非表示")
                            settingsCategoryRow(
                                icon: "music.note",
                                tint: music.preferredApp.accentColor,
                                title: theme.tr("音樂播放設定", "Music Playback", "音楽再生設定"),
                                subtitle: "\(music.preferredApp.displayName) • \(statusText)"
                            )
                        }
                    }

                    NavigationLink {
                        PerformanceSettingsSubView(theme: theme, nav: nav)
                    } label: {
                        settingsCategoryRow(
                            icon: "bolt.batteryblock.fill",
                            tint: .orange,
                            title: theme.tr("效能與省電", "Performance & Power"),
                            subtitle: theme.performanceSummaryText
                        )
                    }

                    // Req #79 (v1.0.36): Dedicated Language Settings Sub-Page for UI & Voice Languages
                    NavigationLink {
                        LanguageSettingsSubView(theme: theme, audio: audio)
                    } label: {
                        settingsCategoryRow(
                            icon: "globe",
                            tint: .cyan,
                            title: theme.tr("語言設定", "Language", "言語設定"),
                            subtitle: "\(theme.appLanguage.nativeLabel) • \(audio.voiceLanguage.nativeLabel)"
                        )
                    }
                }

                Section(theme.tr("圖資與備份", "Map & Backup")) {
                    NavigationLink {
                        MapAndBackupSubView(
                            mapManager: mapManager,
                            backup: backup,
                            theme: theme,
                            audio: audio,
                            recorder: recorder,
                            music: music,
                            nav: nav
                        )
                    } label: {
                        HStack(spacing: 8) {
                            settingsCategoryRow(
                                icon: "map.fill",
                                tint: .blue,
                                title: theme.tr("離線圖資與備份", "Offline Map & Backup"),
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
                }

                if let appUpdate {
                    Section(theme.tr("版本與更新", "App Updates", "アップデート")) {
                        NavigationLink {
                            AppUpdateSettingsSubView(appUpdate: appUpdate, mapManager: mapManager, theme: theme)
                        } label: {
                            HStack(spacing: 8) {
                                settingsCategoryRow(
                                    icon: "arrow.down.app.fill",
                                    tint: .green,
                                    title: theme.tr("App 版本更新檢查", "Check App Update (.ipa)", "アプリ更新チェック"),
                                    subtitle: appUpdate.availableUpdate.map {
                                        theme.tr("發現新版 \($0.versionBadge)", "New \($0.versionBadge)", "新版 \($0.versionBadge)")
                                    } ?? "v\(appUpdate.currentVersion) (Build \(appUpdate.currentBuild))"
                                )
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if appUpdate.shouldShowUpdateBadge {
                                    Text(theme.tr("有新版本", "New", "更新あり"))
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
                }

                Section(theme.tr("其他", "Other")) {
                    if let onOpenEasterEggGuide {
                        Button {
                            closeSheet()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(220))
                                onOpenEasterEggGuide()
                            }
                        } label: {
                            settingsCategoryRow(
                                icon: "sparkles",
                                tint: .pink,
                                title: theme.tr("實用快捷功能", "Utilities & Shortcuts"),
                                subtitle: theme.tr("抬頭投影、找車雷達、救援字卡", "HUD mirror, parked radar & SOS")
                            )
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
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
                        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.4.0"
                        let bld = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "46"
                        let versionText = versionTapCount > 0
                            ? theme.tr(
                                "v\(ver) (\(bld)) • 再點 \(5 - versionTapCount) 次",
                                "v\(ver) (\(bld)) • \(5 - versionTapCount) more taps",
                                "v\(ver) (\(bld)) • あと \(5 - versionTapCount) 回タップ"
                            )
                            : "v\(ver) (Build \(bld))"
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                Text(theme.tr("Shiori 離線導航", "Shiori Offline Navigation", "Shiori オフラインナビ"))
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
                                Text(theme.tr("Shiori 離線導航", "Shiori Offline Navigation", "Shiori オフラインナビ"))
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
            .navigationTitle(theme.tr("設定中心", "Settings", "設定"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("完成", "Done", "完了")) {
                        closeSheet()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .background(Color.clear)
    }

    private var mapStatusSubtitle: String {
        switch mapManager.state {
        case .ready(let info):
            return theme.tr(
                "圖資 \(info.mapVersion) 已就緒 • .sbak 本機備份",
                "Map \(info.mapVersion) ready • .sbak local backup",
                "地図 \(info.mapVersion) 準備完了 • .sbak バックアップ"
            )
        case .extracting(let p, _):
            return theme.tr(
                "圖資匯入中 (\(Int(p * 100))%)",
                "Importing map (\(Int(p * 100))%)",
                "地図を読み込み中 (\(Int(p * 100))%)"
            )
        case .mounting:
            return theme.tr("正在掛載本機圖資...", "Mounting offline map...")
        case .notInstalled:
            return theme.tr("尚未安裝圖資 • 點此匯入 .smap", "No map installed • Tap to import .smap")
        case .failed:
            return theme.tr("圖資載入異常 • 點此重新匯入", "Map load error • Tap to re-import")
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

// MARK: - Sub-Page 0: Dedicated Language Settings (Req #79, v1.0.36)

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

            Section(theme.tr("播報語音語言", "Voice Language", "音声言語")) {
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

            Section {
                NavigationLink {
                    VoiceSettingsContainerView(theme: theme, audio: audio)
                } label: {
                    Label(
                        theme.tr("語音設定與語音包", "Voice & Voice Packs", "音声設定・パック"),
                        systemImage: "waveform.badge.mic"
                    )
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("語言設定", "Language", "言語設定"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sub-Page 1: Navigation & Camera Alert Settings

private struct NavAlertSettingsSubView: View {
    @Bindable var theme: ThemeManager
    @Bindable var nav: NavSessionController

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $theme.enableFixedCameraAlerts) {
                    Label(theme.tr("固定／移動測速照相提醒", "Fixed & Mobile Speed Cameras"), systemImage: "camera.metering.spot")
                }
                Toggle(isOn: $theme.enableTechEnforcementAlerts) {
                    Label(theme.tr("科技執法與闖紅燈提醒", "AI Enforcement & Red Light Cameras"), systemImage: "exclamationmark.triangle.fill")
                }
                Toggle(isOn: $theme.enableSectionSpeedAlerts) {
                    Label(theme.tr("區間測速提醒", "Average Speed Zones"), systemImage: "gauge.with.dots.needle.67percent")
                }
                Toggle(isOn: $theme.enableFreewayLaneSpeedAdvisory) {
                    Label(
                        theme.tr("國道隧道即時車道速差提示", "Live Freeway Tunnel Lane Speeds", "高速トンネル・車線別速度ガイド"),
                        systemImage: "road.lanes"
                    )
                }
                Picker(
                    theme.tr("測速語音預警距離", "Camera Voice Distance", "取締り音声の通知距離"),
                    selection: $theme.cameraAlertDistanceProfile
                ) {
                    ForEach(SHCameraAlertDistanceProfile.allCases) { profile in
                        Text(profile.localizedName(theme.appLanguage)).tag(profile)
                    }
                }
                if theme.enableTechEnforcementAlerts {
                    Picker(
                        theme.tr("科技執法語音方式", "Tech Enforcement Style", "AI取締りの音声形式"),
                        selection: $theme.techEnforcementVoiceStyle
                    ) {
                        ForEach(SHTechEnforcementVoiceStyle.allCases) { style in
                            Text(style.localizedName(theme.appLanguage)).tag(style)
                        }
                    }
                }
            } header: {
                Text(theme.tr("執法與測速照相提醒", "Enforcement & Speed Camera Alerts"))
            } footer: {
                Text(
                    theme.tr(
                        "畫面雷達仍會提前顯示，語音預告則依車速、道路層級與距離檔位動態觸發。",
                        "Radar icons still appear early on screen while voice alerts adapt to speed, road class, and distance profile.",
                        "画面アイコンは早めに表示され、音声は速度・道路種別・距離設定に応じて通知します。"
                    )
                )
            }

            Section(theme.tr("超速與路口俯視圖", "Overspeed & Tactical Junction View")) {
                Toggle(isOn: $theme.enableJunctionRealViewPopup) {
                    Label(theme.tr("複雜路口俯視圖", "Tactical Junction Popups"), systemImage: "map.fill")
                }
                if theme.enableJunctionRealViewPopup {
                    Picker(
                        theme.tr("路口引導顯示模式", "Junction Display Mode", "交差点ガイド表示モード"),
                        selection: $theme.junctionFallbackMode
                    ) {
                        ForEach(SHJunctionFallbackMode.allCases) { mode in
                            Text(mode.localizedTitle(theme.appLanguage)).tag(mode)
                        }
                    }
                    Picker(
                        theme.tr("實景觸發範圍", "Junction Trigger Scope", "表示対象"),
                        selection: $theme.junctionTriggerScope
                    ) {
                        ForEach(SHJunctionTriggerScope.allCases) { scope in
                            Text(scope.localizedTitle(theme.appLanguage)).tag(scope)
                        }
                    }
                    Picker(
                        theme.tr("實景觸發時機", "Junction Trigger Timing", "表示タイミング"),
                        selection: $theme.junctionTriggerTiming
                    ) {
                        ForEach(SHJunctionTriggerTiming.allCases) { timing in
                            Text(timing.localizedTitle(theme.appLanguage)).tag(timing)
                        }
                    }
                }
                Toggle(isOn: $theme.enableOverspeedWarning) {
                    Label(theme.tr("超速警示", "Overspeed Warning"), systemImage: "speedometer")
                }
                if theme.enableOverspeedWarning {
                    Picker(theme.tr("超速寬限值", "Overspeed Tolerance"), selection: $theme.overspeedToleranceKmh) {
                        Text("0 km/h").tag(0)
                        Text("+5 km/h").tag(5)
                        Text("+10 km/h").tag(10)
                    }
                }
            }

            Section(theme.tr("路徑規劃偏好", "Routing Preferences")) {
                Toggle(theme.tr("結合離線歷史路況", "Use Offline Traffic"), isOn: $nav.preferences.useOfflineTraffic)
                Toggle(theme.tr("少紅綠燈優先", "Prefer Fewer Traffic Lights"), isOn: $nav.preferences.fewerTrafficLights)
                Toggle(theme.tr("避開小巷", "Avoid Narrow Alleys"), isOn: $nav.preferences.avoidNarrowAlleys)
                Toggle(theme.tr("避開收費國道", "Avoid Toll Freeways"), isOn: $nav.preferences.avoidTolls)
                Toggle(theme.tr("大型重機國道實驗解鎖", "Big Bike Freeway Unlock"), isOn: $nav.preferences.unlockBigBikeFreeway)
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("測速與導航提示", "Cameras & Route Preferences"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sub-Page 2: Redesigned Clean Voice Settings Form (Req #78, v1.0.35)

private struct VoiceSettingsContainerView: View {
    @Bindable var theme: ThemeManager
    @Bindable var audio: AudioPromptManager

    @State private var showingVoicevoxSheet: Bool = false
    @State private var showingVoicePackImporter: Bool = false
    @State private var importNotice: String?
    @State private var importIsError: Bool = false
    @State private var isEnforcementVoiceExpanded: Bool = true
    @State private var isNavigationVoiceExpanded: Bool = true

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
            // 0. Req #111 (v1.0.62): Active Audio Output Device Profile Auto-Memory Banner
            Section(theme.tr("音訊裝置自動記憶", "Audio Device Profile", "オーディオ機器別設定")) {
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

                    VStack(alignment: .leading, spacing: 2) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                Text(deviceTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Text(theme.tr("已自動記憶", "Auto-Saved", "自動保存"))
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
                                Text(theme.tr("已自動記憶", "Auto-Saved", "自動保存"))
                                    .font(.caption2.bold())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.16), in: Capsule())
                                    .foregroundStyle(Color.green)
                            }
                        }
                        Text(theme.tr(
                            "切換耳機或手機喇叭時自動還原此裝置語音設定",
                            "Auto-restores voice settings when switching audio devices",
                            "イヤホン／スピーカー切替時に設定を自動復元"
                        ))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)

                if audio.savedAudioDeviceProfiles.count > 1 {
                    NavigationLink {
                        SavedAudioDeviceProfilesSubView(theme: theme, audio: audio)
                    } label: {
                        HStack {
                            Label(
                                theme.tr("已記憶的音訊裝置", "Remembered Audio Devices", "記憶済みの機器"),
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
            }

            // 1. Master Toggle & Language + Granular Voice Prompt Categories
            Section(theme.tr("語音開關與語言", "Voice Switches & Language", "音声スイッチ・言語")) {
                Toggle(isOn: $theme.enableVoiceGuidance) {
                    Label(
                        theme.tr("啟用語音與音效播報（總開關）", "Enable Voice & Audio Alerts (Master)", "音声・効果音を有効化（マスター）"),
                        systemImage: theme.enableVoiceGuidance ? "speaker.wave.2.fill" : "speaker.slash.fill"
                    )
                    .font(.subheadline.bold())
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label(theme.tr("播報語音語言", "Voice Language"), systemImage: "waveform")
                        .font(.subheadline)
                    Picker(theme.tr("播報語音語言", "Voice Language"), selection: $audio.voiceLanguage) {
                        ForEach(SHVoiceLanguage.allCases) { item in
                            Text(item.nativeLabel).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)
            }

            if theme.enableVoiceGuidance {
                // 1A. Enforcement, Speed Cameras & Overspeed Voice Switches
                Section {
                    Toggle(isOn: $theme.enableEnforcementVoiceGroup) {
                        HStack(spacing: 8) {
                            Label(
                                theme.tr("執法、測速與超速語音", "Enforcement, Cameras & Overspeed", "取締り・オービス・速度超過音声"),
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
                                        theme.tr("固定／移動測速照相", "Fixed & Mobile Speed Cameras", "固定・移動オービス"),
                                        systemImage: "camera.fill"
                                    )
                                    .font(.subheadline)
                                    if !theme.enableFixedCameraAlerts {
                                        Text(theme.tr("提醒：測速視覺警示目前為關閉", "Note: Visual camera alert is off", "注意：視覚警告がオフです"))
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }

                            Toggle(isOn: $theme.enableTechEnforcementVoice) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("科技執法與闖紅燈照相", "AI Enforcement & Red-Light", "AI取締り・信号無視カメラ"),
                                        systemImage: "exclamationmark.triangle.fill"
                                    )
                                    .font(.subheadline)
                                    if !theme.enableTechEnforcementAlerts {
                                        Text(theme.tr("提醒：科技執法視覺警示目前為關閉", "Note: Visual enforcement alert is off", "注意：視覚警告がオフです"))
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }

                            Toggle(isOn: $theme.enableSectionSpeedVoice) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("區間測速起訖語音", "Average Speed Zone Start/End", "区間速度取締りの開始・終了"),
                                        systemImage: "gauge.with.dots.needle.67percent"
                                    )
                                    .font(.subheadline)
                                    if !theme.enableSectionSpeedAlerts {
                                        Text(theme.tr("提醒：區間測速視覺警示目前為關閉", "Note: Visual section alert is off", "注意：視覚警告がオフです"))
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }

                            Toggle(isOn: $theme.enableOverspeedVoice) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("超速提醒語音與警示音", "Overspeed Voice & Warning Beep", "速度超過音声・警告ビープ音"),
                                        systemImage: "speedometer"
                                    )
                                    .font(.subheadline)
                                    Text(
                                        theme.enableOverspeedWarning
                                            ? theme.tr("含測速前超速語音、區間超速建議時速與連續警示音", "Camera/section overspeed speech & continuous beep", "速度超過の減速案内・区間推奨速度・警告音")
                                            : theme.tr("提醒：「測速與導航提示」的超速警示目前為關閉", "Note: Overspeed warning is off in Alerts settings", "注意：速度超過警告がオフです")
                                    )
                                    .font(.caption2)
                                    .foregroundStyle(theme.enableOverspeedWarning ? Color.secondary : Color.orange)
                                }
                            }

                            Toggle(isOn: $theme.enableCameraPassedChime) {
                                Label(
                                    theme.tr("通過測速點提示音", "Camera Passed Chime", "取締り通過チャイム"),
                                    systemImage: "bell.and.waves.left.and.right"
                                )
                                .font(.subheadline)
                            }
                        } label: {
                            Text(theme.tr("細項設定（測速、科技執法、超速、提示音）", "Fine-tune Alerts (Speed, AI, Overspeed, Chime)", "詳細項目（測速・AI・超過・チャイム）"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(theme.tr("1. 執法與測速語音", "1. Enforcement & Camera Voice", "1. 取締り・オービス音声"))
                }

                // 1B. Turn-by-Turn Navigation, Lanes, Reroute & Easter Egg Voice Switches
                Section {
                    Toggle(isOn: $theme.enableNavigationVoiceGroup) {
                        HStack(spacing: 8) {
                            Label(
                                theme.tr("導航播報語音", "Navigation Guidance Voice", "ナビ案内音声"),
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
                            Toggle(isOn: $theme.enableTurnGuidanceVoice) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("轉向、匝道與抵達指引", "Turns, Ramps & Arrival", "右左折・ランプ・到着案内"),
                                        systemImage: "arrow.turn.up.right"
                                    )
                                    .font(.subheadline)
                                    Text(theme.tr("關閉後可僅保留測速執法語音（純雷達模式）", "Turn off for camera-only voice while navigating", "オフでオービス音声のみの案内が可能"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Toggle(isOn: $theme.enableLaneGuidanceVoice) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("車道與隧道速差語音提示", "Lane & Tunnel Speed Voice", "車線・トンネル速度ガイド音声"),
                                        systemImage: "road.lanes"
                                    )
                                    .font(.subheadline)
                                    Text(theme.tr("播報靠左／中／右車道、進入快慢車道與國道隧道較快車道", "Spoken lane keeping, fast/slow entry & tunnel lane tips", "走行車線・快慢車線進入・トンネル推奨車線の案内"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(!theme.enableTurnGuidanceVoice)
                            .opacity(theme.enableTurnGuidanceVoice ? 1.0 : 0.45)

                            Toggle(isOn: $theme.enableRerouteVoicePrompt) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("偏離路線重新計算語音", "Announce Recalculating Route", "ルート再探索時の案内音声"),
                                        systemImage: "arrow.triangle.branch"
                                    )
                                    .font(.subheadline)
                                    Text(theme.tr("偏離路線或切換車道重算時播報「重新規劃路線」", "Speaks recalculating when off-route or switching layers", "ルート外れ・車線切替での再探索時に発話"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Toggle(isOn: $audio.enableEasterEggVoices) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Label(
                                        theme.tr("彩蛋與貼心語音", "Easter Egg & Friendly Prompts", "おまけ・気配り音声"),
                                        systemImage: "sparkles"
                                    )
                                    .font(.subheadline)
                                    Text(theme.tr("啟程加油、下雨提醒、長途休息與安全通過測速語音", "Departure, rain, fatigue break & safe-pass prompts", "出発・雨天・休憩リマインド・安全通過音声"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } label: {
                            Text(theme.tr("細項設定（轉向、車道、重新計算、彩蛋）", "Fine-tune Guidance (Turns, Lanes, Reroute, Extras)", "詳細項目（案内・車線・再探索・おまけ）"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(theme.tr("2. 導航播報語音", "2. Navigation Guidance Voice", "2. ナビ案内音声"))
                }
            }

            // 2. Clean, Unified Voice Source & Packs (VOICEVOX strictly hidden when language != Japanese)
            Section {
                Picker(theme.tr("自訂錄音包", "Custom Audio Pack", "録音パック"), selection: $audio.activePackID) {
                    Text(theme.tr("不使用", "None", "未使用")).tag(UUID?.none)
                    ForEach(audio.installedPacks) { pack in
                        Text("\(pack.packName)（\(pack.slotFiles.count) 句）").tag(UUID?.some(pack.id))
                    }
                }

                // Req #91 (v1.0.48): Japanese-only missing-slot fallback selector when an audio pack is active
                if isJapanese && hasAudioPack {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            theme.tr("缺漏語音補齊", "Missing Slot Voice", "未収録音声の補完"),
                            systemImage: "arrow.triangle.branch"
                        )
                        .font(.subheadline)
                        Picker(theme.tr("缺漏語音補齊", "Missing Slot Voice", "未収録音声の補完"), selection: $audio.japanesePackFallbackMode) {
                            Text(theme.tr("系統 TTS", "System TTS", "標準TTS")).tag(SHJapaneseMissingSlotFallback.systemTTS)
                            Text("VOICEVOX").tag(SHJapaneseMissingSlotFallback.voicevox)
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)
                }

                // Req #92 (v1.0.48): VOICEVOX options shown ONLY when Japanese voice is selected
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
                            Text(theme.tr("停用（改用系統 TTS）", "Off (System TTS)", "オフ（標準TTS）")).tag("")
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
                                Text(theme.tr("管理 VOICEVOX 模型", "VOICEVOX Models", "VOICEVOXモデル管理"))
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
                    .accessibilityLabel(
                        audio.voicevox.isActive
                            ? theme.tr(
                                "管理 VOICEVOX 模型：\(audio.voicevox.activeCharacterName)（\(audio.voicevox.activeStyleName)）",
                                "Manage VOICEVOX Models: \(audio.voicevox.activeCharacterName) (\(audio.voicevox.activeStyleName))",
                                "VOICEVOXモデル管理：\(audio.voicevox.activeCharacterName)（\(audio.voicevox.activeStyleName)）"
                            )
                            : theme.tr("管理 VOICEVOX 模型", "Manage VOICEVOX Models", "VOICEVOXモデル管理")
                    )
                }

                // Bug #118: 1-tap import for any .svoice dropped in App Documents folders (VoicePacks/, root, VoicevoxModels/)
                ForEach(audio.detectedLocalPackArchives, id: \.self) { archiveURL in
                    Button {
                        Task { await performVoicePackImport(from: archiveURL) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "tray.and.arrow.down.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(theme.tr("匯入偵測到的語音包", "Import Detected Pack", "検出したパックを読み込む"))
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
                    Label(theme.tr("從「檔案」匯入錄音包 (.svoice)", "Import Voice Pack (.svoice)", "ファイルから録音パックを読込"), systemImage: "square.and.arrow.down")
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
                            Text(theme.tr("台詞與錄音工坊", "Voice Script Studio", "台本・音声スタジオ"))
                                .font(.subheadline.bold())
                            Text(theme.tr(
                                "已改台詞 \(customTextCnt) 句 • 錄音檔 \(customAudioCnt) 句（目錄 \(SHVoiceSlotCatalog.allSlots.count) 句）",
                                "\(customTextCnt) edited • \(customAudioCnt) clips (\(SHVoiceSlotCatalog.allSlots.count) slots)",
                                "台本 \(customTextCnt)件 • 音声 \(customAudioCnt)件（全\(SHVoiceSlotCatalog.allSlots.count)件）"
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
            } header: {
                Text(theme.tr("語音來源與語音包", "Voice Source & Packs", "音声ソース・パック"))
            }

            // 3. Volume, Bluetooth & Audio Mixing (v3.4.3: 3-Mode Independent Voice Volume Sliders)
            Section(theme.tr("音量與藍牙", "Volume & Bluetooth", "音量・Bluetooth")) {
                volumeSliderRow(
                    title: theme.tr("一般導航音量", "Navigation Volume", "通常ナビ音量"),
                    activeSymbol: "speaker.wave.3.fill",
                    value: $audio.voiceVolume,
                    context: .navigation
                )

                volumeSliderRow(
                    title: theme.tr("播放媒體時音量", "Media Playback Volume", "メディア再生時音量"),
                    activeSymbol: "music.note",
                    value: $audio.mediaVoiceVolume,
                    context: .media
                )

                volumeSliderRow(
                    title: theme.tr("通話中導航音量", "During-Call Volume", "通話中ナビ音量"),
                    activeSymbol: "phone.fill",
                    value: $audio.phoneCallVoiceVolume,
                    context: .phoneCall
                )

                Text(theme.tr(
                    "優先順序：通話中 > 播放媒體時 > 一般導航。調至 0% 即該情境完全靜音；通話中自動維持 -16 dBFS 防爆音與停用連續超速警報。",
                    "Priority: During Call > Media Playback > Navigation. Set to 0% to mute that mode; calls keep -16 dBFS protection and disable continuous overspeed beeps.",
                    "優先順：通話中 > メディア再生時 > 通常ナビ。0% でその状況のみ無音、通話中は -16 dBFS 保護と連続超過音オフを自動維持します。"
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)

                Toggle(isOn: Binding(
                    get: { audio.isContinuousVolumeTestPlaying },
                    set: { on in
                        if on {
                            audio.startContinuousVolumeTest()
                        } else {
                            audio.stopContinuousVolumeTest()
                        }
                    }
                )) {
                    Label(
                        theme.tr("持續播放語音以調整音量", "Loop Voice to Adjust Volume", "音声を連続再生して音量調整"),
                        systemImage: audio.isContinuousVolumeTestPlaying ? "stop.circle.fill" : "repeat.circle.fill"
                    )
                    .font(.subheadline)
                    .foregroundStyle(audio.isContinuousVolumeTestPlaying ? Color.orange : Color.primary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label(theme.tr("語音響度增強", "Loudness Boost", "音量ブースト"), systemImage: "waveform.path.ecg")
                        .font(.subheadline)
                    Picker(theme.tr("語音響度增強", "Loudness Boost", "音量ブースト"), selection: $audio.voiceBoostLevel) {
                        Text(theme.tr("原音", "Off", "オフ")).tag(SHVoiceBoostLevel.off)
                        Text(theme.tr("標準", "Med", "標準")).tag(SHVoiceBoostLevel.standard)
                        Text(theme.tr("超強", "Max", "最大")).tag(SHVoiceBoostLevel.ultra)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(theme.tr("藍牙防吞字前導靜音", "BT Lead-in Silence", "Bluetooth頭切れ防止無音"), systemImage: "headphones")
                            .font(.subheadline)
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
                        theme.tr("播報語音時降低其他 App 音量", "Duck Other Apps", "案内時に他アプリの音量を下げる"),
                        systemImage: "speaker.wave.2.fill"
                    )
                    .font(.subheadline)
                }

                if audio.isContinuousVolumeTestPlaying && !audio.lastAudioDiagnosticsSummary.isEmpty {
                    Text(audio.lastAudioDiagnosticsSummary)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            // 4. Advanced Audio & Bluetooth Routing (ShioriTM Standard)
            Section(theme.tr("藍牙與進階音訊", "Bluetooth & Advanced Audio", "Bluetooth・詳細音声")) {
                Toggle(isOn: $audio.interruptSpokenAudioDuringSpeech) {
                    Label(
                        theme.tr("導航播報暫停語音音訊", "Pause Spoken Audio (Podcasts)", "案内時にポッドキャストを一時停止"),
                        systemImage: "pause.circle.fill"
                    )
                    .font(.subheadline)
                }

                Toggle(isOn: $audio.promptPlayAsPhoneCallOnBluetooth) {
                    Label(
                        theme.tr("藍牙裝置以通話方式播報", "Bluetooth Phone-Call Channel (HFP)", "Bluetooth通話チャンネルで案内"),
                        systemImage: "phone.connection.fill"
                    )
                    .font(.subheadline)
                }

                Toggle(isOn: $audio.useMediaSessionForPrompts) {
                    Label(
                        theme.tr("使用媒體音量播報導航語音", "Use Media Volume for Prompts", "メディア音量で案内音声を再生"),
                        systemImage: "music.note"
                    )
                    .font(.subheadline)
                }

                if audio.useMediaSessionForPrompts {
                    Toggle(isOn: $audio.useMediaSessionOnlyOnFreeDrive) {
                        Label(
                            theme.tr("僅於巡航模式使用媒體音量", "Media Volume in Cruise Only", "巡航モード時のみメディア音量"),
                            systemImage: "car.fill"
                        )
                        .font(.subheadline)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("語音設定", "Voice Settings", "音声設定"))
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
                "已成功匯入「\(imported.packName)」（\(imported.slotFiles.count) 句音檔）！",
                "Imported \"\(imported.packName)\" (\(imported.slotFiles.count) clips)!",
                "「\(imported.packName)」を読み込みました（\(imported.slotFiles.count)件）！"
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

/// Req #111 (v1.0.62): Clean management list of all remembered per-audio-device voice profiles.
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
        .navigationTitle(theme.tr("已記憶的音訊裝置", "Audio Devices", "記憶済みの機器"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sub-Page 3: Theme & Liquid Glass Appearance

private struct ThemeAppearanceSubView: View {
    @Bindable var theme: ThemeManager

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

    var body: some View {
        Form {
            Section {
                Picker(theme.tr("自動切換模式", "Auto Schedule", "自動切替モード"), selection: $theme.autoThemeScheduleMode) {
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
                            theme.tr("日間開始時間", "Day Starts At", "昼間開始時刻"),
                            selection: minuteBinding(\.dayStartMinuteOfDay),
                            displayedComponents: .hourAndMinute
                        )
                        DatePicker(
                            theme.tr("夜間開始時間", "Night Starts At", "夜間開始時刻"),
                            selection: minuteBinding(\.nightStartMinuteOfDay),
                            displayedComponents: .hourAndMinute
                        )
                    }
                }
            } header: {
                Text(theme.tr("時段自動切換主題", "Auto Time-of-Day Theme", "時間帯自動テーマ切替"))
            } footer: {
                Text(theme.scheduleStatusDescription())
            }

            Section(theme.tr("主題與配色", "Theme & Colors")) {
                Picker(theme.tr("主題預設", "Theme Preset"), selection: $theme.selectedPreset) {
                    ForEach(SHThemePreset.allCases) { p in
                        Text(p.localizedName(theme.appLanguage)).tag(p)
                    }
                }
                .disabled(theme.autoThemeScheduleMode != .off)
                .opacity(theme.autoThemeScheduleMode != .off ? 0.55 : 1.0)

                ColorPicker(theme.tr("玻璃色調", "Glass Tint"), selection: Binding(
                    get: { theme.glassTintColor },
                    set: { theme.selectedPreset = .custom; theme.glassTintColor = $0 }
                ), supportsOpacity: false)

                ColorPicker(theme.tr("導航路線主色", "Route Color"), selection: Binding(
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

                    // Bug #135 (v1.0.63): Live visual preview over a simulated map grid so opacity changes are visible immediately!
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
                            theme.tr("介面與按鈕大小", "Interface & Button Size", "UI・ボタンサイズ"),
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
                    Picker(theme.tr("介面與按鈕大小", "Interface & Button Size", "UI・ボタンサイズ"), selection: $theme.interfaceSizeScale) {
                        ForEach(SHInterfaceSizeScale.allCases) { scale in
                            Text(scale.localizedName(theme.appLanguage)).tag(scale)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                // Live compact HUD typography & control scale preview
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
                Text(theme.tr("字體與介面大小", "Text & Interface Size", "文字・UIサイズ"))
            } footer: {
                Text(theme.tr(
                    "分別調整導航字體（指引、路名、時速與選單）與右側功能鈕／面板縮放比例，即時套用至直向與橫向介面。",
                    "Independently adjust text legibility (guidance, street names, speed & menus) and HUD button/panel scale across portrait and landscape.",
                    "案内文字（距離・道路名・速度・メニュー）とボタン・UIサイズを個別に調整できます。縦・横画面に即時反映されます。"
                ))
            }

            Section(theme.tr("顯示與操作", "Display & Controls")) {
                Toggle(isOn: $theme.enableImmersive3DNavCamera) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(theme.tr("3D 建築近景傾斜視角", "Immersive 3D Close-Tilt Camera", "3D建物クローズチルト視点"))
                        Text(theme.tr(
                            "導航時拉近視野並加深前傾角度，凸顯 3D 立體建築效果",
                            "Zooms closer with deeper forward tilt while navigating to highlight 3D buildings",
                            "ナビ時に視点を近づけて前傾を強め、3D建物を立体的に表示します"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                Toggle(theme.tr("顯示離線歷史路況", "Show Offline Traffic"), isOn: $theme.showOfflineTrafficOverlay)
                Toggle(theme.tr("無觸控自動隱藏按鈕", "Auto-Hide HUD Buttons"), isOn: $theme.autoHideHudControls)
                Toggle(theme.tr("依車種自動變換配色", "Auto-Switch Theme by Vehicle"), isOn: $theme.autoSwitchByVehicle)
                Toggle(theme.tr("手套大按鈕模式", "Glove Large Button Mode"), isOn: $theme.isGloveLargeButtonMode)
                Toggle(theme.tr("強光高對比模式", "Sunlight High-Contrast Mode"), isOn: $theme.isSunlightHighContrast)
                Toggle(theme.tr("拖曳地圖後自動回正", "Auto-Recenter After Pan"), isOn: $theme.autoRecenterMapAfterPan)
                Toggle(theme.tr("自動偵測剪貼簿地圖連結", "Detect Clipboard Map Links"), isOn: $theme.autoDetectClipboardLinks)
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("地圖外觀與主題", "Map Style & Theme"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sub-Page 3b: Dedicated Music Playback Settings (v3.3 Req #3)

private struct MusicPlaybackSettingsSubView: View {
    @Bindable var theme: ThemeManager
    @Bindable var music: SHMusicControlManager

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
                Text(theme.tr("預設音樂來源", "Preferred Music Platform", "優先音楽サービス"))
            } footer: {
                Text(theme.tr(
                    "Apple Music 支援直接播放／暫停／切歌與挑歌；Spotify 與 YouTube Music 支援即時播放偵測、導航語音避讓、藍牙／AirPlay 輸出切換與一鍵開啟，且不會誤喚醒 Apple Music。",
                    "Apple Music supports direct playback, skip & library picking. Spotify and YouTube Music support live playback detection, voice-ducking sync, AirPlay/Bluetooth output switching, and 1-tap launch without waking Apple Music.",
                    "Apple Musicは直接再生・選曲に対応。SpotifyとYouTube Musicは再生検出、音声ダッキング連携、Bluetooth/AirPlay切替、ワンタップ起動に対応します。"
                ))
            }

            Section(theme.tr("導航畫面音樂圓鈕", "HUD Music Orb", "HUD音楽ボタン")) {
                Toggle(
                    theme.tr("在導航畫面顯示音樂控制圓鈕", "Show Compact Music Orb on HUD", "HUDに音楽ボタンを表示"),
                    isOn: $music.isMusicControlEnabled
                )
                Toggle(
                    theme.tr("偵測其他 App 播放時自動顯示", "Auto-Show When Other Audio Plays", "他アプリ再生時に自動表示"),
                    isOn: $music.autoShowOnOtherAudio
                )
            }

            Section {
                Button {
                    music.openApp(music.preferredApp)
                } label: {
                    Label(
                        theme.tr("立即開啟 \(music.preferredApp.displayName)", "Open \(music.preferredApp.displayName)", "\(music.preferredApp.displayName) を開く"),
                        systemImage: "arrow.up.right.square.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(music.preferredApp.accentColor)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("音樂播放設定", "Music Playback", "音楽再生設定"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func platformCapabilityHint(_ app: SHMusicAppShortcut) -> String {
        switch app {
        case .appleMusic:
            return theme.tr("完整內建播放控制、切歌、封面與曲庫挑歌", "Full built-in playback, skip, artwork & library picker", "再生・スキップ・ジャケット・選曲に対応")
        case .spotify:
            return theme.tr("即時播放狀態、藍牙／AirPlay 輸出切換與一鍵開啟", "Live playback status, audio output picker & 1-tap launch", "再生状態検出・音声出力切替・ワンタップ起動")
        case .youtubeMusic:
            return theme.tr("即時播放狀態、藍牙／AirPlay 輸出切換與一鍵開啟", "Live playback status, audio output picker & 1-tap launch", "再生状態検出・音声出力切替・ワンタップ起動")
        case .kkbox, .podcasts:
            return theme.tr("一鍵快速開啟", "1-tap quick launch", "ワンタップ起動")
        }
    }
}

// MARK: - Sub-Page 4: Granular Performance & Power Settings (Req #60)

private struct PerformanceSettingsSubView: View {
    @Bindable var theme: ThemeManager
    @Bindable var nav: NavSessionController

    var body: some View {
        Form {
            Section(theme.tr("畫面與渲染", "Rendering")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(theme.tr("導航幀率上限", "Navigation Frame-Rate Cap"))
                        .font(.subheadline)
                    Picker(theme.tr("導航幀率上限", "Navigation Frame-Rate Cap"), selection: $theme.mapFrameRateCap) {
                        ForEach(ShioriMapFrameRateCap.allCases) { cap in
                            Text(cap.displayLabel).tag(cap)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                Toggle(theme.tr("靜止時自動降為 30 FPS", "Drop to 30 FPS When Stationary"), isOn: $theme.enableStationaryFrameRateDrop)
                Toggle(theme.tr("高溫自動降幀保護", "Thermal Auto-Throttle"), isOn: $theme.enableThermalFrameRateThrottle)
                Toggle(theme.tr("顯示 3D 建築物", "Show 3D Buildings"), isOn: $theme.enable3DBuildings)
            }

            Section(theme.tr("感測與螢幕", "Sensors & Screen")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(theme.tr("感測取樣頻率", "Sensor Sampling Rate"))
                        .font(.subheadline)
                    Picker(theme.tr("感測取樣頻率", "Sensor Rate"), selection: $theme.imuSamplingRate) {
                        ForEach(SHImuSamplingRate.allCases) { rate in
                            Text(rate.displayLabel).tag(rate)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                Toggle(theme.tr("待機時維持螢幕常亮", "Keep Screen Awake While Idle"), isOn: $theme.keepScreenAwakeWhileIdle)
            }

            Section(theme.tr("快速預設", "Presets")) {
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
        .navigationTitle(theme.tr("效能與省電設定", "Performance & Power"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: theme.performanceSettings) { _, _ in
            nav.refreshIdleTimerAndPerformanceMode()
        }
    }
}

// MARK: - Sub-Page 6: App Update Check & Google Drive Launcher (Contract A)

private struct AppUpdateSettingsSubView: View {
    let appUpdate: SHAppUpdateService
    let mapManager: ShioriMapVault
    let theme: ThemeManager

    var body: some View {
        Form {
            Section(theme.tr("目前安裝版本", "Installed Version", "現在のバージョン")) {
                LabeledContent(theme.tr("版本號", "Version", "バージョン"), value: "v\(appUpdate.currentVersion)")
                LabeledContent("Build", value: "\(appUpdate.currentBuild)")
                if let checked = appUpdate.lastCheckedAt {
                    LabeledContent(
                        theme.tr("上次檢查", "Last Checked", "最終確認"),
                        value: checked.formatted(date: .abbreviated, time: .shortened)
                    )
                }
            }

            Section(theme.tr("最新版本狀態", "Update Status", "アップデート状況")) {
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
                            Text(theme.tr("發佈時間：\(date.prefix(10))", "Released: \(date.prefix(10))", "公開日：\(date.prefix(10))"))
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
                                theme.tr("前往 Google Drive 下載新版 .ipa", "Open Google Drive Folder", "Google Drive を開く"),
                                systemImage: "arrow.up.right.square.fill"
                            )
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)

                        if appUpdate.isCurrentUpdateSkipped {
                            Button(theme.tr("取消略過此版", "Unskip This Version", "スキップ解除")) {
                                appUpdate.clearSkippedVersion()
                            }
                            .font(.caption.bold())
                            .frame(minHeight: SHLayout.minTouchTarget)
                        } else {
                            Button(theme.tr("略過此版本提醒", "Skip This Version", "このバージョンをスキップ")) {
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
                            theme.tr("立即檢查 App 更新", "Check for App Updates", "更新を確認"),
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
                        theme.tr("直接開啟 Google Drive 測試版資料夾", "Open Google Drive Test Folder", "Google Drive フォルダを開く"),
                        systemImage: "folder.badge.person.crop"
                    )
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("App 版本更新", "App Updates", "アプリ更新"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sub-Page 5: Offline Map & Local Backup Center

private struct MapAndBackupSubView: View {
    let mapManager: ShioriMapVault
    let backup: BackupManager
    let theme: ThemeManager
    let audio: AudioPromptManager
    let recorder: TripRecorder
    let music: SHMusicControlManager?
    let nav: NavSessionController

    @State private var showingMapZipImporter: Bool = false
    @State private var showingBackupRestoreImporter: Bool = false
    @State private var exportedBackupURL: URL?
    @State private var backupErrorMessage: String?

    var body: some View {
        Form {
            Section(theme.tr("離線圖資", "Offline Map")) {
                switch mapManager.state {
                case .ready(let info):
                    LabeledContent(theme.tr("圖資版本", "Map Version"), value: info.mapVersion)
                    LabeledContent(theme.tr("路網", "Road Links"), value: "\(info.roadLinks.formatted())")
                    LabeledContent(theme.tr("門牌", "Doorplates"), value: "\(info.doorplates.formatted())")
                    LabeledContent(theme.tr("地標", "POIs"), value: "\(info.pois.formatted())")
                    LabeledContent(theme.tr("測速執法", "Speed Cameras"), value: "\(info.speedCameras.formatted())")
                case .extracting(let prog, let entry):
                    ProgressView(value: prog) {
                        Text(theme.tr(
                            "匯入中 (\(Int(prog * 100))%)：\(entry)",
                            "Importing (\(Int(prog * 100))%): \(entry)",
                            "読込中 (\(Int(prog * 100))%)：\(entry)"
                        ))
                            .font(.caption)
                    }
                case .mounting:
                    ProgressView(theme.tr("載入圖資中...", "Loading map..."))
                case .notInstalled:
                    Text(theme.tr("尚未安裝圖資", "No map installed"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .failed(let err):
                    Text(err).font(.caption).foregroundStyle(.red)
                }

                // Online update status (checked automatically on app launch)
                switch mapManager.onlineUpdateState {
                case .available(let plan):
                    Button {
                        Task { await mapManager.installOnlineMapUpdate() }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "icloud.and.arrow.down.fill")
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr(
                                    "下載圖資更新：\(plan.targetVersion)",
                                    "Download Map Update: \(plan.targetVersion)",
                                    "地図更新をダウンロード：\(plan.targetVersion)"
                                ))
                                .font(.subheadline.bold())
                                .foregroundStyle(.blue)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(plan.totalDownloadBytes), countStyle: .file))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                case .downloading(let progress, let mod, let dl, let tot):
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress) {
                            Text("\(Int((progress * 100).rounded()))% • \(mod)")
                                .font(.caption)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        HStack(spacing: 8) {
                            Text("\(ByteCountFormatter.string(fromByteCount: dl, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: tot, countStyle: .file))")
                                .font(.caption2.monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Button(theme.tr("取消", "Cancel", "キャンセル"), role: .destructive) {
                                mapManager.cancelOnlineUpdate()
                            }
                            .font(.caption.bold())
                            .lineLimit(1)
                            .fixedSize()
                            .buttonStyle(.borderless)
                        }
                    }
                case .installing(let step):
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(step).font(.caption).foregroundStyle(.secondary)
                    }
                case .checking:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(theme.tr("檢查更新中...", "Checking...", "確認中..."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case .failed(let msg):
                    Label(msg, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                default:
                    EmptyView()
                }

                NavigationLink {
                    MapVersionManagerView(vault: mapManager, theme: theme)
                } label: {
                    Label(
                        theme.tr("圖資版本管理與模組更新", "Map Versions & Module Updates", "地図バージョン・更新管理"),
                        systemImage: "square.stack.3d.up.fill"
                    )
                    .font(.subheadline.bold())
                }

                Button {
                    showingMapZipImporter = true
                } label: {
                    Label(theme.tr("離線匯入圖資包 / 差異包 / 單模組 (.smap / .pmtiles / .sqlite / .spack)", "Import .smap / .pmtiles / .sqlite / .spack", ".smap / .pmtiles / .sqlite / .spack を読み込む"), systemImage: "doc.zipper")
                }

                Button {
                    Task { await mapManager.checkAndMountExistingMap() }
                } label: {
                    Label(theme.tr("重新掃描圖資資料夾", "Rescan Map Folder"), systemImage: "folder.badge.gearshape")
                }
            }

            Section(theme.tr("本機備份", "Local Backup")) {
                if backup.isProcessingBackup {
                    ProgressView(theme.tr("處理備份中...", "Processing backup..."))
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
                        Label(theme.tr("匯出備份檔 (.sbak)", "Export Backup (.sbak)"), systemImage: "externaldrive.badge.timemachine")
                    }

                    Button {
                        backupErrorMessage = nil
                        showingBackupRestoreImporter = true
                    } label: {
                        Label(theme.tr("還原備份檔 (.sbak)", "Restore Backup (.sbak)"), systemImage: "arrow.clockwise.icloud")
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
            }
        }
        .scrollContentBackground(.hidden)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("離線圖資與備份", "Offline Map & Backup"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingMapZipImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item, .data, .zip]) { url in
                showingMapZipImporter = false
                Task { await mapManager.importFile(from: url) }
            } onCancel: {
                showingMapZipImporter = false
            }
            #endif
        }
        .sheet(isPresented: $showingBackupRestoreImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item]) { url in
                showingBackupRestoreImporter = false
                backupErrorMessage = nil
                Task {
                    do {
                        try await backup.restoreBackupArchive(from: url)
                        // Audit #12 & Bug #137 (v1.0.65) + v3.4.0 sync: Hot-reload all restored theme, voice, music, trips & route preferences!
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
