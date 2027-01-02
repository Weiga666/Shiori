import SwiftUI
import SwiftData
import AVFoundation
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

/// Req #78 & #89: Redesigned 159-Slot Voice Script & Audio Pack Studio (`VoicePackKit`).
/// Cleanly separates System TTS text scripts (`zh-TW` / `en-US` / neutral `ja-JP`) from per-character VOICEVOX
/// script packs (`ずんだもん`, `四国めたん`, etc.) and `.svoice` custom audio packs!
/// Strict Playback Rules:
/// 1. Imported / Recorded Custom Audio Clip (`pack.slotFiles[slotID]`) — highest priority (including Easter Eggs).
/// 2. Active VOICEVOX Character Script Pack (isolated per character, supports Easter Eggs).
/// 3. System TTS Text (`customTtsTextsByLanguage` > built-in neutral default; Easter Eggs strictly prohibited).
public struct VoicePackStudioView: View {
    @Bindable public var audioManager: AudioPromptManager
    public let theme: ThemeManager
    public let embeddedInNavigationStack: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var scriptTarget: SHVoiceScriptTarget
    @State private var selectedCategory: SHVoiceCategory = .turnAndLane
    @State private var searchText: String = ""
    @State private var showOnlyCustomized: Bool = false
    @State private var editingSlot: SHVoiceSlot?
    @State private var showingNewPackAlert: Bool = false
    @State private var newPackTitle: String = ""
    @State private var showingVoicePackImporter: Bool = false
    @State private var showingResetScriptsConfirm: Bool = false
    @State private var showingDeletePackConfirm: Bool = false
    @State private var isExportingPack: Bool = false
    @State private var exportedVoicePackURL: URL?
    @State private var statusBanner: String?
    @State private var statusBannerIsError: Bool = false
    @FocusState private var isSearchFocused: Bool

    @MainActor
    public init(
        audioManager: AudioPromptManager,
        theme: ThemeManager,
        embeddedInNavigationStack: Bool = false,
        initialTarget: SHVoiceScriptTarget? = nil
    ) {
        self.audioManager = audioManager
        self.theme = theme
        self.embeddedInNavigationStack = embeddedInNavigationStack
        _scriptTarget = State(initialValue: initialTarget ?? audioManager.activeScriptTarget)
    }

    private var activePack: SHCustomVoicePackManifest? {
        audioManager.installedPacks.first { $0.id == audioManager.activePackID }
    }

    private var isEditingVoicevox: Bool {
        if case .voicevoxCharacter = scriptTarget { return true }
        return false
    }

    private var scriptTargetLabel: String {
        switch scriptTarget {
        case .systemTTS(let lang):
            let suffix = (lang == .japanese) ? theme.tr("・標準", " (Standard)", "・標準") : ""
            return theme.tr("系統 TTS（\(lang.nativeLabel)\(suffix)）", "System TTS (\(lang.nativeLabel)\(suffix))", "標準TTS（\(lang.nativeLabel)\(suffix)）")
        case .voicevoxCharacter(let charKey):
            return "VOICEVOX：\(charKey)"
        }
    }

    private var filteredSlots: [SHVoiceSlot] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [SHVoiceSlot] = q.isEmpty
            ? SHVoiceSlotCatalog.allSlots.filter { $0.category == selectedCategory }
            : SHVoiceSlotCatalog.allSlots.filter { slot in
                let effective = audioManager.effectiveScript(for: slot.id, target: scriptTarget)
                let defText = audioManager.defaultScript(for: slot.id, target: scriptTarget)
                return slot.id.localizedCaseInsensitiveContains(q) ||
                       slot.title.localizedCaseInsensitiveContains(q) ||
                       effective.localizedCaseInsensitiveContains(q) ||
                       defText.localizedCaseInsensitiveContains(q) ||
                       "\(slot.slotNumber)".contains(q)
            }
        if showOnlyCustomized {
            return base.filter {
                let src = audioManager.playbackSource(for: $0.id, target: scriptTarget)
                return src == .customAudio || src == .customText || src == .voicevoxCustomScript
            }
        }
        return base
    }

    public var body: some View {
        if embeddedInNavigationStack {
            studioContent
        } else {
            NavigationStack {
                studioContent
            }
        }
    }

    private var studioContent: some View {
        VStack(spacing: 10) {
            topPackAndPriorityHeader
            searchAndFilterBar
            if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                categoryPicker
            }
            slotList
        }
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("台詞與錄音工坊", "Voice Script Studio", "台本・音声スタジオ"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embeddedInNavigationStack {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("完成", "Done", "完了")) { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(theme.tr("完成", "Done", "完了")) {
                    isSearchFocused = false
                }
                .fontWeight(.semibold)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        showingVoicePackImporter = true
                    } label: {
                        Label(theme.tr("從檔案匯入錄音包 (.svoice)", "Import Audio Pack", "ファイルから読込"), systemImage: "square.and.arrow.down")
                    }
                    Button {
                        audioManager.reloadInstalledPacks()
                        audioManager.scanLocalVoicePackArchives()
                        statusBannerIsError = false
                        statusBanner = theme.tr(
                            "已重新掃描 App 語音包資料夾（偵測到 \(audioManager.detectedLocalPackArchives.count) 個待匯入檔）",
                            "Rescanned app folders (\(audioManager.detectedLocalPackArchives.count) archives found)",
                            "フォルダを再スキャンしました（\(audioManager.detectedLocalPackArchives.count)件検出）"
                        )
                    } label: {
                        Label(theme.tr("重新掃描本機語音包資料夾", "Rescan Local Folders", "ローカルフォルダ再スキャン"), systemImage: "arrow.clockwise")
                    }
                    Button {
                        showingNewPackAlert = true
                    } label: {
                        Label(theme.tr("建立新錄音包", "New Audio Pack", "新規録音パック"), systemImage: "plus.circle")
                    }
                    if let pack = activePack {
                        Divider()
                        Button {
                            guard !isExportingPack else { return }
                            isExportingPack = true
                            statusBannerIsError = false
                            statusBanner = theme.tr("正在打包匯出 .svoice...", "Exporting .svoice archive...", ".svoice を書き出し中...")
                            Task {
                                defer { isExportingPack = false }
                                do {
                                    let url = try await audioManager.exportVoicePack(packID: pack.id)
                                    exportedVoicePackURL = url
                                    statusBannerIsError = false
                                    statusBanner = theme.tr(
                                        "已打包「\(pack.packName)」，點擊上方按鈕即可分享。",
                                        "Exported \"\(pack.packName)\". Tap Share above.",
                                        "「\(pack.packName)」を書き出しました。上のボタンから共有できます。"
                                    )
                                } catch {
                                    statusBannerIsError = true
                                    statusBanner = theme.tr(
                                        "匯出失敗：\(error.localizedDescription)",
                                        "Export failed: \(error.localizedDescription)",
                                        "書き出し失敗：\(error.localizedDescription)"
                                    )
                                }
                            }
                        } label: {
                            Label(theme.tr("打包匯出「\(pack.packName)」.svoice", "Export \"\(pack.packName)\" .svoice", "「\(pack.packName)」を書出"), systemImage: "square.and.arrow.up")
                        }
                        .disabled(isExportingPack)
                        Button(role: .destructive) {
                            showingDeletePackConfirm = true
                        } label: {
                            Label(theme.tr("刪除此錄音包", "Delete Active Pack", "このパックを削除"), systemImage: "trash")
                        }
                    }
                    if audioManager.customizedScriptCount(for: scriptTarget) > 0 {
                        Divider()
                        Button(role: .destructive) {
                            showingResetScriptsConfirm = true
                        } label: {
                            Label(theme.tr("重設此台詞庫自訂文字", "Reset Custom Scripts", "カスタム台本をリセット"), systemImage: "arrow.uturn.backward")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(theme.tr("更多語音包選項", "More Voice Pack Options", "その他の音声パック操作"))
            }
        }
        .onAppear {
            if audioManager.voiceLanguage != .japanese, case .voicevoxCharacter = scriptTarget {
                scriptTarget = .systemTTS(audioManager.voiceLanguage)
            }
            audioManager.scanLocalVoicePackArchives()
        }
        .onChange(of: audioManager.voiceLanguage) { _, newLang in
            if newLang != .japanese, case .voicevoxCharacter = scriptTarget {
                scriptTarget = .systemTTS(newLang)
            }
        }
        .alert(theme.tr("建立新自訂語音包", "Create Custom Voice Pack"), isPresented: $showingNewPackAlert) {
            TextField(theme.tr("語音包名稱（如：專屬導航語音）", "Pack Name (e.g. My Voice)"), text: $newPackTitle)
                .writingToolsBehavior(.disabled)
            Button(theme.tr("建立", "Create")) {
                let title = newPackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                _ = audioManager.createNewPack(name: title.isEmpty ? theme.tr("我的自訂語音包", "My Voice Pack") : title)
                newPackTitle = ""
            }
            Button(theme.tr("取消", "Cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            theme.tr("確定要重設「\(scriptTargetLabel)」的全部自訂台詞？", "Reset all custom scripts for \(scriptTargetLabel)?", "「\(scriptTargetLabel)」のカスタム台本をすべてリセットしますか？"),
            isPresented: $showingResetScriptsConfirm,
            titleVisibility: .visible
        ) {
            Button(theme.tr("重設全部自訂台詞", "Reset All", "すべてリセット"), role: .destructive) {
                audioManager.resetAllCustomScripts(for: scriptTarget)
                statusBannerIsError = false
                statusBanner = theme.tr("已還原預設台詞。", "Restored default scripts.", "標準台本に戻しました。")
            }
            Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {}
        }
        .alert(
            theme.tr("確定要刪除此錄音包？", "Delete this audio pack?", "この録音パックを削除しますか？"),
            isPresented: $showingDeletePackConfirm
        ) {
            Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {}
            Button(theme.tr("刪除", "Delete", "削除"), role: .destructive) {
                if let pack = activePack {
                    let deletedName = pack.packName
                    audioManager.deletePack(pack.id)
                    exportedVoicePackURL = nil
                    statusBannerIsError = false
                    statusBanner = theme.tr(
                        "已刪除錄音包「\(deletedName)」。",
                        "Deleted audio pack \"\(deletedName)\".",
                        "録音パック「\(deletedName)」を削除しました。"
                    )
                }
            }
        } message: {
            Text(theme.tr(
                "刪除「\(activePack?.packName ?? "")」將永久移除此錄音包內的所有已錄製與匯入音檔，無法復原。",
                "Deleting \"\(activePack?.packName ?? "")\" permanently removes all recorded and imported audio clips in this pack.",
                "「\(activePack?.packName ?? "")」を削除すると、含まれる録音・読込音声がすべて完全に削除されます。"
            ))
        }
        .sheet(item: $editingSlot) { slot in
            VoiceSlotEditorSheet(
                slot: slot,
                scriptTarget: scriptTarget,
                audioManager: audioManager,
                theme: theme
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingVoicePackImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item]) { url in
                showingVoicePackImporter = false
                Task {
                    do {
                        let imported = try await audioManager.importVoicePack(from: url)
                        audioManager.scanLocalVoicePackArchives()
                        statusBannerIsError = false
                        statusBanner = theme.tr(
                            "已成功匯入「\(imported.packName)」（\(imported.slotFiles.count) 句音檔）！",
                            "Imported \"\(imported.packName)\" (\(imported.slotFiles.count) clips)!",
                            "「\(imported.packName)」を読み込みました（\(imported.slotFiles.count)件）！"
                        )
                    } catch {
                        statusBannerIsError = true
                        statusBanner = theme.tr(
                            "匯入失敗：\(error.localizedDescription)",
                            "Import failed: \(error.localizedDescription)",
                            "読み込み失敗：\(error.localizedDescription)"
                        )
                    }
                }
            } onCancel: {
                showingVoicePackImporter = false
            }
            #endif
        }
    }

    // MARK: - Compact Top Bar (Script Target + Active Pack, VOICEVOX strictly Japanese-only)

    private var topPackAndPriorityHeader: some View {
        let isJapanese = (audioManager.voiceLanguage == .japanese)
        let vvChars = isJapanese ? audioManager.voicevox.availableCharacterKeys : []
        let targetMenu = Menu {
            Section(theme.tr("系統 TTS 台詞庫（標準口調・不播彩蛋）", "System TTS Scripts (Standard, No Easter Eggs)", "標準TTS台本（標準口調・おまけ無効）")) {
                ForEach(SHVoiceLanguage.allCases) { lang in
                    let target = SHVoiceScriptTarget.systemTTS(lang)
                    let editedCnt = audioManager.customizedScriptCount(for: target)
                    let suffix = (lang == .japanese) ? theme.tr("・標準", " Standard", "・標準") : ""
                    Button {
                        scriptTarget = target
                    } label: {
                        Label(
                            editedCnt > 0
                                ? "\(lang.nativeLabel)\(suffix) (\(editedCnt))"
                                : "\(lang.nativeLabel)\(suffix)",
                            systemImage: scriptTarget == target ? "checkmark" : "text.bubble"
                        )
                    }
                }
            }

            if !vvChars.isEmpty {
                Section(theme.tr("VOICEVOX 角色台詞包（獨立儲存）", "VOICEVOX Character Script Packs", "VOICEVOXキャラ専用台本")) {
                    ForEach(vvChars, id: \.self) { charKey in
                        let target = SHVoiceScriptTarget.voicevoxCharacter(charKey)
                        let editedCnt = audioManager.customizedScriptCount(for: target)
                        Button {
                            scriptTarget = target
                        } label: {
                            Label(
                                editedCnt > 0
                                    ? "VOICEVOX：\(charKey) (\(editedCnt))"
                                    : "VOICEVOX：\(charKey)",
                                systemImage: scriptTarget == target ? "checkmark" : "sparkles"
                            )
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isEditingVoicevox ? "sparkles" : "text.bubble.fill")
                    .foregroundStyle(isEditingVoicevox ? Color.green : theme.routeGlowColor)
                Text(scriptTargetLabel)
                    .font(.caption.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                (isEditingVoicevox ? Color.green : theme.routeGlowColor).opacity(0.14),
                in: Capsule()
            )
            .frame(minHeight: SHLayout.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        let packMenu = Menu {
            Button {
                audioManager.activePackID = nil
            } label: {
                Label(
                    theme.tr("不使用錄音包", "No Audio Pack", "録音パック未使用"),
                    systemImage: audioManager.activePackID == nil ? "checkmark" : "waveform.slash"
                )
            }
            if !audioManager.installedPacks.isEmpty {
                Divider()
                ForEach(audioManager.installedPacks) { pack in
                    Button {
                        audioManager.activePackID = pack.id
                    } label: {
                        Label(
                            theme.tr(
                                "\(pack.packName)（\(pack.slotFiles.count)/\(SHVoiceSlotCatalog.allSlots.count) 句）",
                                "\(pack.packName) (\(pack.slotFiles.count)/\(SHVoiceSlotCatalog.allSlots.count) clips)",
                                "\(pack.packName)（\(pack.slotFiles.count)/\(SHVoiceSlotCatalog.allSlots.count)件）"
                            ),
                            systemImage: audioManager.activePackID == pack.id ? "checkmark" : "waveform"
                        )
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: activePack != nil ? "waveform.badge.mic" : "folder")
                    .foregroundStyle(activePack != nil ? Color.green : Color.secondary)
                Text(activePack.map { "\($0.packName) (\($0.slotFiles.count)/\(SHVoiceSlotCatalog.allSlots.count))" }
                     ?? theme.tr("無錄音包", "No Pack", "パックなし"))
                    .font(.caption.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .frame(minHeight: SHLayout.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        return VStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    targetMenu.fixedSize()
                    Spacer(minLength: 4)
                    packMenu.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        targetMenu
                        Spacer(minLength: 0)
                    }
                    HStack {
                        packMenu
                        Spacer(minLength: 0)
                    }
                }
            }

            if let shareURL = exportedVoicePackURL {
                HStack {
                    ShareLink(item: shareURL) {
                        Label(theme.tr("分享剛打包的 .svoice 語音包", "Share Exported .svoice", "書き出した .svoice を共有"), systemImage: "square.and.arrow.up")
                            .font(.caption.bold())
                    }
                    Spacer()
                }
            }

            if let msg = statusBanner {
                HStack(spacing: 8) {
                    Image(systemName: statusBannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(statusBannerIsError ? Color.red : Color.green)
                    Text(msg)
                        .font(.caption.bold())
                        .foregroundStyle(statusBannerIsError ? Color.red : Color.green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        statusBanner = nil
                        statusBannerIsError = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("關閉提示", "Dismiss", "閉じる"))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    (statusBannerIsError ? Color.red : Color.green).opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }
        }
        .padding(.horizontal)
        .padding(.top, 4)
    }

    // MARK: - Search & "Only Modified" Filter

    private var searchAndFilterBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    theme.tr(
                        "搜尋 \(SHVoiceSlotCatalog.allSlots.count) 句語音項目或台詞...",
                        "Search \(SHVoiceSlotCatalog.allSlots.count) voice slots...",
                        "\(SHVoiceSlotCatalog.allSlots.count)フレーズを検索..."
                    ),
                    text: $searchText
                )
                .autocorrectionDisabled()
                .writingToolsBehavior(.disabled)
                .focused($isSearchFocused)
                .submitLabel(.search)
                .onSubmit {
                    isSearchFocused = false
                }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("清除搜尋", "Clear Search", "検索をクリア"))
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, searchText.isEmpty ? 10 : 2)
            .frame(minHeight: SHLayout.minTouchTarget)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button {
                showOnlyCustomized.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: showOnlyCustomized ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.caption.bold())
                    Text(theme.tr("已自訂", "Edited", "変更済"))
                        .font(.caption.bold())
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, 10)
                .frame(minHeight: SHLayout.minTouchTarget)
                .background(
                    showOnlyCustomized ? theme.routeGlowColor : Color.secondary.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .foregroundStyle(showOnlyCustomized ? theme.routeGlowForegroundColor : Color.primary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal)
    }

    private var categoryPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SHVoiceCategory.allCases, id: \.self) { cat in
                    let isSelected = (selectedCategory == cat)
                    Button {
                        selectedCategory = cat
                    } label: {
                        HStack(spacing: 4) {
                            if cat == .easterEgg {
                                Image(systemName: "sparkles")
                                    .font(.caption2.bold())
                            }
                            Text(cat.localizedName(theme.appLanguage))
                                .font(.caption.bold())
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            isSelected ? theme.routeGlowColor : Color.secondary.opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(isSelected ? theme.routeGlowForegroundColor : Color.primary)
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: - Voice Slot List

    private var slotList: some View {
        List {
            if !isEditingVoicevox && selectedCategory == .easterEgg && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label(
                    theme.tr(
                        "預設語音（系統 TTS）一律不播報彩蛋。若要啟用彩蛋播報，請點選項目匯入自訂錄音檔，或切換至 VOICEVOX 角色語音。",
                        "Default System TTS never plays Easter Eggs. Import a custom audio clip for a slot or activate a VOICEVOX character to enable them.",
                        "標準TTSではおまけ音声は再生されません。音声ファイルを登録するか、VOICEVOXキャラを有効にしてください。"
                    ),
                    systemImage: "info.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.orange.opacity(0.08))
            }

            if filteredSlots.isEmpty {
                ContentUnavailableView {
                    Label(
                        showOnlyCustomized
                            ? theme.tr("目前沒有已自訂的語音項目", "No Customized Phrases Yet", "カスタム済みのフレーズはありません")
                            : theme.tr("找不到相符的語音項目", "No Matching Voice Slots", "一致するフレーズがありません"),
                        systemImage: "waveform.slash"
                    )
                } description: {
                    Text(theme.tr(
                        "點擊任意語音項目即可修改台詞內容，或匯入／錄製專屬音檔。",
                        "Tap any phrase to edit its script or import/record a custom audio clip.",
                        "任意の項目をタップすると台本編集や音声ファイルの読込ができます。"
                    ))
                } actions: {
                    if showOnlyCustomized || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(theme.tr("清除篩選", "Clear Filters", "絞り込みを解除")) {
                            showOnlyCustomized = false
                            searchText = ""
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ForEach(filteredSlots) { slot in
                    let source = audioManager.playbackSource(for: slot.id, target: scriptTarget)
                    let effectiveText = audioManager.effectiveScript(for: slot.id, target: scriptTarget)
                    let canPreview = (source != .disabledOnSystemTTS)
                    HStack(spacing: 10) {
                        Button {
                            editingSlot = slot
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(slot.slotNumber)")
                                    .font(.caption.monospacedDigit().bold())
                                    .frame(width: 28, height: 28)
                                    .background(sourceBadgeColor(source).opacity(0.22), in: Circle())
                                    .foregroundStyle(
                                        (source == .defaultText || source == .disabledOnSystemTTS)
                                            ? Color.primary
                                            : sourceBadgeColor(source)
                                    )

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(slot.title)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(source == .disabledOnSystemTTS ? Color.secondary : Color.primary)
                                            .lineLimit(1)
                                        sourceChip(source)
                                    }
                                    Text(effectiveText)
                                        .font(.caption)
                                        .foregroundStyle(
                                            source == .customText ? Color.orange
                                                : (source == .voicevoxCustomScript ? Color.purple : Color.secondary)
                                        )
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 4)
                            }
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        // Quick 1-tap preview of the EXACT effective output for the selected target
                        Button {
                            Task { await audioManager.previewEffectiveSlot(slot.id, target: scriptTarget) }
                        } label: {
                            Image(systemName: canPreview ? "play.circle.fill" : "speaker.slash.circle")
                                .font(.title3)
                                .foregroundStyle(canPreview ? sourceBadgeColor(source) : Color.secondary.opacity(0.45))
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canPreview)
                        .accessibilityLabel(theme.tr(
                            "試聽第 \(slot.slotNumber) 句：\(slot.title)",
                            "Preview Slot \(slot.slotNumber): \(slot.title)",
                            "スロット \(slot.slotNumber) を試聴：\(slot.title)"
                        ))

                        Image(systemName: "chevron.right")
                            .font(.caption2.bold())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
    }

    private func sourceBadgeColor(_ source: SHVoiceSlotSource) -> Color {
        switch source {
        case .customAudio: return .green
        case .voicevoxCustomScript: return .purple
        case .voicevoxDefaultScript: return .teal
        case .customText: return .orange
        case .defaultText: return .secondary
        case .disabledOnSystemTTS: return .gray
        }
    }

    @ViewBuilder
    private func sourceChip(_ source: SHVoiceSlotSource) -> some View {
        switch source {
        case .customAudio:
            Text(theme.tr("音檔優先", "Audio", "音声優先"))
                .font(.caption2.bold())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.green.opacity(0.20), in: Capsule())
                .foregroundStyle(.green)
        case .voicevoxCustomScript:
            Text(theme.tr("角色自訂", "Custom VV", "キャラ編集"))
                .font(.caption2.bold())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.purple.opacity(0.20), in: Capsule())
                .foregroundStyle(.purple)
        case .voicevoxDefaultScript:
            EmptyView()
        case .customText:
            Text(theme.tr("TTS 自訂", "Custom TTS", "TTS編集"))
                .font(.caption2.bold())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.20), in: Capsule())
                .foregroundStyle(.orange)
        case .defaultText:
            EmptyView()
        case .disabledOnSystemTTS:
            Text(theme.tr("TTS 不播報", "Off on TTS", "TTS無効"))
                .font(.caption2.bold())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.gray.opacity(0.22), in: Capsule())
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Dedicated Per-Slot Editor Sheet (Edit Isolated Script OR Import/Record Custom Audio)

private struct VoiceSlotEditorSheet: View {
    let slot: SHVoiceSlot
    let scriptTarget: SHVoiceScriptTarget
    @Bindable var audioManager: AudioPromptManager
    let theme: ThemeManager

    @Environment(\.dismiss) private var dismiss
    @State private var draftText: String = ""
    @State private var isRecordingMic: Bool = false
    @State private var isRequestingMicPermission: Bool = false
    @State private var recordingElapsedSeconds: Int = 0
    @State private var recordingTimerTask: Task<Void, Never>? = nil
    @State private var isNormalizingAudio: Bool = false
    @State private var recorder: AVAudioRecorder?
    @State private var activeRecordingURL: URL? = nil
    @State private var showingAudioImporter: Bool = false
    @State private var showingRemoveClipConfirm: Bool = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false
    @FocusState private var isScriptEditorFocused: Bool

    private var activePack: SHCustomVoicePackManifest? {
        audioManager.installedPacks.first { $0.id == audioManager.activePackID }
    }

    private var isVoicevoxTarget: Bool {
        if case .voicevoxCharacter = scriptTarget { return true }
        return false
    }

    private var isBlockedEasterEggOnSystemTTS: Bool {
        if case .systemTTS = scriptTarget {
            return SHVoiceSlotCatalog.isEasterEggSlot(slot.id)
        }
        return false
    }

    private var defaultTextForTarget: String {
        audioManager.defaultScript(for: slot.id, target: scriptTarget)
    }

    private var currentSource: SHVoiceSlotSource {
        audioManager.playbackSource(for: slot.id, target: scriptTarget)
    }

    private var hasAudioClip: Bool {
        audioManager.hasCustomAudioClip(for: slot.id)
    }

    private var isTextEdited: Bool {
        audioManager.customScript(for: slot.id, target: scriptTarget) != nil
    }

    private var targetSubtitle: String {
        switch scriptTarget {
        case .systemTTS(let lang):
            let suffix = (lang == .japanese) ? theme.tr("・標準口調", " Standard", "・標準口調") : ""
            return theme.tr(
                "系統 TTS（\(lang.nativeLabel)\(suffix)）• 與 VOICEVOX 分離",
                "System TTS (\(lang.nativeLabel)\(suffix)) • Isolated from VOICEVOX",
                "標準TTS（\(lang.nativeLabel)\(suffix)）• VOICEVOXと独立"
            )
        case .voicevoxCharacter(let charKey):
            return theme.tr(
                "VOICEVOX 角色台詞包：\(charKey) • 不影響系統 TTS",
                "VOICEVOX Script Pack: \(charKey) • Isolated from System TTS",
                "VOICEVOX台本パック：\(charKey) • 標準TTSと独立"
            )
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. Live Effective Mode & 1-Tap Road Preview
                Section {
                    let headerMeta = HStack(spacing: 12) {
                        Image(systemName: effectiveIcon)
                            .font(.title2.bold())
                            .foregroundStyle(effectiveColor)
                            .frame(width: 40, height: 40)
                            .background(effectiveColor.opacity(0.16), in: Circle())

                        VStack(alignment: .leading, spacing: 3) {
                            Text(effectiveModeTitle)
                                .font(.subheadline.bold())
                                .foregroundStyle(effectiveColor)
                                .lineLimit(2)
                            Text(targetSubtitle)
                                .font(.caption2)
                                .foregroundStyle(isVoicevoxTarget ? Color.green : Color.secondary)
                                .lineLimit(2)
                        }
                    }
                    let previewBtn = Button {
                        Task { await audioManager.previewEffectiveSlot(slot.id, target: scriptTarget) }
                    } label: {
                        Label(theme.tr("試聽目前效果", "Play Active", "現在の設定を試聴"), systemImage: "play.fill")
                            .font(.caption.bold())
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(effectiveColor == .secondary ? theme.routeGlowColor : effectiveColor)
                    .disabled(currentSource == .disabledOnSystemTTS)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            headerMeta
                            Spacer(minLength: 4)
                            previewBtn
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            headerMeta
                            previewBtn
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if let msg = feedbackMessage {
                        HStack(spacing: 8) {
                            Image(systemName: feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(feedbackIsError ? Color.red : Color.green)
                            Text(msg)
                                .font(.caption.bold())
                                .foregroundStyle(feedbackIsError ? Color.red : Color.green)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                feedbackMessage = nil
                                feedbackIsError = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.tr("關閉提示", "Dismiss", "閉じる"))
                        }
                    }
                } header: {
                    Text(theme.tr(
                        "第 \(slot.slotNumber) 句 • \(slot.title)（\(slot.id)）",
                        "Slot \(slot.slotNumber) • \(slot.title) (\(slot.id))",
                        "スロット \(slot.slotNumber) • \(slot.title)（\(slot.id)）"
                    ))
                }

                // 2. Section A — Editable Script Content (Strictly Scoped to Selected Target)
                Section {
                    if isBlockedEasterEggOnSystemTTS {
                        Label(
                            theme.tr(
                                "預設語音（系統 TTS）一律禁止播報彩蛋。若要播報此彩蛋，請於下方匯入／錄製專屬音檔，或在語音工坊頂部切換至 VOICEVOX 角色台詞包。",
                                "Default System TTS never plays Easter Eggs. Import/record a custom audio clip below, or switch to a VOICEVOX character script pack.",
                                "標準TTSではおまけ音声を再生しません。下の音声ファイルを追加するか、VOICEVOXキャラ台本に切り替えてください。"
                            ),
                            systemImage: "hand.raised.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        if hasAudioClip {
                            Label(
                                theme.tr(
                                    "本句已綁定匯入音檔（優先播放音檔）；移除下方音檔後即會唸出此台詞。",
                                    "An audio clip is currently active (highest priority). Remove the clip below to use this script.",
                                    "音声ファイルが設定中のため音声が優先されます。下の音声を削除するとこの台本が再生されます。"
                                ),
                                systemImage: "info.circle.fill"
                            )
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        }

                        TextField(
                            defaultTextForTarget,
                            text: $draftText,
                            axis: .vertical
                        )
                        .lineLimit(2...5)
                        .font(.body.weight(.semibold))
                        .writingToolsBehavior(.disabled)
                        .focused($isScriptEditorFocused)

                        let saveBtn = Button {
                            isScriptEditorFocused = false
                            audioManager.setCustomScript(draftText, for: slot.id, target: scriptTarget)
                            feedbackIsError = false
                            feedbackMessage = isVoicevoxTarget
                                ? theme.tr("已儲存角色專屬台詞！", "Saved character script!", "キャラ専用台本を保存しました！")
                                : theme.tr("已儲存系統 TTS 自訂文字！", "Saved System TTS text!", "標準TTSカスタム文字を保存しました！")
                        } label: {
                            Label(theme.tr("儲存台詞", "Save Script", "台本保存"), systemImage: "checkmark.circle.fill")
                                .font(.caption.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(minHeight: 34)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isVoicevoxTarget ? Color.green : theme.routeGlowColor)

                        let testBtn = Button {
                            isScriptEditorFocused = false
                            let toSpeak = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                            Task { await audioManager.previewScriptText(toSpeak.isEmpty ? defaultTextForTarget : toSpeak, target: scriptTarget) }
                        } label: {
                            Label(theme.tr("試聽台詞", "Test Script", "台本を試聴"), systemImage: "speaker.wave.2.fill")
                                .font(.caption.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(minHeight: 34)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isVoicevoxTarget && !audioManager.voicevox.isActive)

                        let copyBtn = Button {
                            #if canImport(UIKit)
                            let textToCopy = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                            UIPasteboard.general.string = textToCopy.isEmpty ? defaultTextForTarget : textToCopy
                            #endif
                            feedbackIsError = false
                            feedbackMessage = theme.tr(
                                "已複製台詞到剪貼簿！",
                                "Script copied to clipboard!",
                                "台本をコピーしました！"
                            )
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.caption.bold())
                                .frame(minWidth: 34, minHeight: 34)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(theme.tr("複製台詞", "Copy Script", "台本をコピー"))

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                saveBtn
                                testBtn
                                copyBtn
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                saveBtn
                                HStack(spacing: 8) {
                                    testBtn
                                    copyBtn
                                }
                            }
                        }

                        if isTextEdited || draftText.trimmingCharacters(in: .whitespacesAndNewlines) != defaultTextForTarget {
                            Button(role: .destructive) {
                                draftText = defaultTextForTarget
                                audioManager.setCustomScript(nil, for: slot.id, target: scriptTarget)
                                feedbackIsError = false
                                feedbackMessage = theme.tr(
                                    "已還原為此台詞庫的預設台詞。",
                                    "Restored built-in default script.",
                                    "この台本パックの標準に戻しました。"
                                )
                            } label: {
                                Label(theme.tr("還原預設台詞", "Reset to Default", "標準に戻す"), systemImage: "arrow.uturn.backward")
                                    .font(.caption.bold())
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(isVoicevoxTarget
                                 ? theme.tr("角色預設台詞", "Character Default Script", "キャラ標準台本")
                                 : theme.tr("系統預設文字", "Built-In Default Text", "標準デフォルトテキスト"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(defaultTextForTarget)
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(isVoicevoxTarget
                         ? theme.tr("VOICEVOX 角色專屬台詞（獨立儲存，不影響系統 TTS）", "VOICEVOX Character Script (Isolated from System TTS)", "VOICEVOXキャラ専用台本（標準TTSと完全分離）")
                         : theme.tr("系統 TTS 播報文字（無匯入音檔時自動唸出）", "System TTS Script (used when no audio clip is imported)", "標準TTSテキスト（音声未設定時に再生）"))
                } footer: {
                    Text(isVoicevoxTarget
                         ? theme.tr(
                             "修改後會直接由 VOICEVOX 以您編輯的原文合成（不會再額外改寫口調），且切回系統 TTS 時完全不會帶入角色口調。",
                             "Edited lines are synthesized verbatim by VOICEVOX and never affect System TTS when switching back.",
                             "編集後のテキストをそのままVOICEVOXで合成します。標準TTSに戻しても口調は一切混ざりません。"
                         )
                         : theme.tr(
                             "僅套用於系統 TTS 播報，不會影響任何 VOICEVOX 角色台詞包。",
                             "Applies strictly to System TTS and never overwrites VOICEVOX character scripts.",
                             "標準TTSのみに適用され、VOICEVOXキャラ台本には影響しません。"
                         ))
                }

                // 3. Section B — Custom Imported / Recorded Audio Override (Highest Priority)
                Section {
                    if hasAudioClip, let pack = activePack {
                        HStack(spacing: 8) {
                            Label(theme.tr("已綁定自訂音檔 (-13 LUFS)", "Custom Audio Bound (-13 LUFS)", "カスタム音声設定済 (-13 LUFS)"), systemImage: "checkmark.seal.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(.green)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 4)
                            Button {
                                audioManager.previewCustomSlot(slot.id, in: pack.id)
                            } label: {
                                Label(theme.tr("試聽音檔", "Play Clip", "音声試聴"), systemImage: "play.circle.fill")
                                    .font(.caption.bold())
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .buttonStyle(.bordered)
                        }

                        Button(role: .destructive) {
                            showingRemoveClipConfirm = true
                        } label: {
                            Label(theme.tr("移除此句匯入音檔（改回 TTS 文字）", "Remove Audio Clip (Revert to TTS)", "この音声を削除（TTSテキストに戻す）"), systemImage: "trash")
                                .font(.subheadline)
                        }
                    }

                    if isNormalizingAudio {
                        ProgressView(theme.tr("正在背景執行 -13 LUFS 響度平衡與防破音處理...", "Normalizing audio to -13 LUFS...", "-13 LUFS 音量正規化とリミッター処理中..."))
                            .font(.caption)
                    } else {
                        if !isRecordingMic {
                            Button {
                                showingAudioImporter = true
                            } label: {
                                Label(
                                    theme.tr("從「檔案」匯入音檔 (WAV / MP3 / M4A)", "Import Audio Clip (WAV / MP3 / M4A)", "ファイルから音声を読み込む (WAV/MP3/M4A)"),
                                    systemImage: "folder.badge.plus"
                                )
                                .font(.subheadline.bold())
                                .foregroundStyle(theme.routeGlowColor)
                            }
                        }

                        Button {
                            Task { await toggleMicRecording() }
                        } label: {
                            HStack(spacing: 8) {
                                Label(
                                    isRecordingMic
                                        ? theme.tr("結束錄音並套用", "Stop & Save Recording", "録音終了して保存")
                                        : theme.tr("使用麥克風現場錄製本句", "Record This Phrase with Mic", "マイクでこのフレーズを録音"),
                                    systemImage: isRecordingMic ? "stop.circle.fill" : "mic.circle.fill"
                                )
                                .font(.subheadline.bold())
                                .foregroundStyle(isRecordingMic ? Color.red : Color.primary)
                                Spacer()
                                if isRecordingMic {
                                    Text(String(format: "%02d:%02d", recordingElapsedSeconds / 60, recordingElapsedSeconds % 60))
                                        .font(.caption.monospacedDigit().bold())
                                        .lineLimit(1)
                                        .fixedSize()
                                        .foregroundStyle(.red)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.red.opacity(0.14), in: Capsule())
                                }
                            }
                        }
                        .disabled(isRequestingMicPermission)

                        if isRecordingMic {
                            Button(role: .destructive) {
                                cancelMicRecording()
                            } label: {
                                Label(
                                    theme.tr("取消錄音（不覆蓋原音檔）", "Cancel Recording (Discard)", "録音をキャンセル（上書きしない）"),
                                    systemImage: "xmark.circle"
                                )
                                .font(.subheadline)
                            }
                        }
                    }
                } header: {
                    Text(theme.tr("匯入／錄製專屬音檔（最高優先權）", "Import / Record Audio Clip (Highest Priority)", "音声ファイルの読込・録音（最優先）"))
                } footer: {
                    Text(theme.tr(
                        "匯入或錄製後會自動進行 -13 LUFS 響度正規化，播報時優先播放此音檔。",
                        "Imported or recorded clips are normalized to -13 LUFS and take top priority over TTS text.",
                        "読み込み・録音した音声は自動で-13 LUFS正規化され、TTSテキストより優先して再生されます。"
                    ))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle(theme.tr("編輯語音項目", "Edit Voice Slot", "音声フレーズ編集"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("完成", "Done", "完了")) {
                        isScriptEditorFocused = false
                        // Auto-save text changes when dismissing if editable and modified
                        if !isBlockedEasterEggOnSystemTTS {
                            let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                            let currentEffective = audioManager.effectiveScript(for: slot.id, target: scriptTarget)
                            if trimmed != currentEffective {
                                audioManager.setCustomScript(trimmed, for: slot.id, target: scriptTarget)
                            }
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(theme.tr("完成", "Done", "完了")) {
                        isScriptEditorFocused = false
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert(
                theme.tr("移除此句自訂音檔？", "Remove this custom audio clip?", "このカスタム音声を削除しますか？"),
                isPresented: $showingRemoveClipConfirm
            ) {
                Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {}
                Button(theme.tr("移除", "Remove", "削除"), role: .destructive) {
                    if let pack = activePack {
                        audioManager.removeSlotOverride(slotID: slot.id, in: pack.id)
                        feedbackIsError = false
                        feedbackMessage = theme.tr(
                            "已移除匯入音檔，改回使用 TTS 文字播報。",
                            "Removed audio clip; reverted to TTS text.",
                            "音声ファイルを削除し、TTSテキスト再生に戻しました。"
                        )
                    }
                }
            } message: {
                Text(theme.tr(
                    "移除後將改回使用目前設定的 TTS 台詞文字播報。",
                    "Playback will revert to the active TTS script text.",
                    "削除後は設定中のTTSテキストで再生されます。"
                ))
            }
            .onAppear {
                draftText = audioManager.effectiveScript(for: slot.id, target: scriptTarget)
            }
            .onDisappear {
                if isRecordingMic {
                    cancelMicRecording()
                }
            }
            .sheet(isPresented: $showingAudioImporter) {
                #if canImport(UIKit)
                SHDocumentPickerSheet(contentTypes: [.item]) { url in
                    showingAudioImporter = false
                    Task { await importExternalAudioClip(from: url) }
                } onCancel: {
                    showingAudioImporter = false
                }
                #endif
            }
        }
    }

    private var effectiveIcon: String {
        switch currentSource {
        case .customAudio: return "music.note"
        case .voicevoxCustomScript: return "sparkles.rectangle.stack.fill"
        case .voicevoxDefaultScript: return "sparkles"
        case .customText: return "pencil.and.outline"
        case .defaultText: return "speaker.wave.2.fill"
        case .disabledOnSystemTTS: return "speaker.slash.fill"
        }
    }

    private var effectiveColor: Color {
        switch currentSource {
        case .customAudio: return .green
        case .voicevoxCustomScript: return .purple
        case .voicevoxDefaultScript: return .teal
        case .customText: return .orange
        case .defaultText: return .secondary
        case .disabledOnSystemTTS: return .gray
        }
    }

    private var effectiveModeTitle: String {
        switch currentSource {
        case .customAudio:
            return theme.tr("目前生效：匯入音檔（最高優先）", "Active: Custom Audio Clip", "現在有効：カスタム音声（最優先）")
        case .voicevoxCustomScript:
            return theme.tr("目前生效：VOICEVOX 角色自訂台詞", "Active: Custom VOICEVOX Script", "現在有効：VOICEVOXカスタム台本")
        case .voicevoxDefaultScript:
            return theme.tr("目前生效：VOICEVOX 角色預設台詞", "Active: VOICEVOX Character Script", "現在有効：VOICEVOXキャラ標準台本")
        case .customText:
            return theme.tr("目前生效：系統 TTS 自訂文字", "Active: Custom System TTS Text", "現在有効：標準TTSカスタム文字")
        case .defaultText:
            return theme.tr("目前生效：系統 TTS 預設文字", "Active: System TTS Default Text", "現在有効：標準TTSデフォルト文字")
        case .disabledOnSystemTTS:
            return theme.tr("系統 TTS 不播報此彩蛋（需音檔或 VOICEVOX）", "Disabled on System TTS (Needs Audio or VOICEVOX)", "標準TTSでは再生されません（音声またはVOICEVOX必要）")
        }
    }

    private func ensureEditablePack() -> SHCustomVoicePackManifest {
        if let existing = activePack { return existing }
        return audioManager.createNewPack(name: theme.tr("我的自訂語音包", "My Voice Pack"))
    }

    private func cancelMicRecording() {
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
        recorder?.stop()
        recorder = nil
        isRecordingMic = false
        recordingElapsedSeconds = 0
        if let rawURL = activeRecordingURL {
            try? FileManager.default.removeItem(at: rawURL)
            activeRecordingURL = nil
        }
        audioManager.restorePlaybackAudioSessionAfterRecording()
    }

    private func toggleMicRecording() async {
        if isRecordingMic {
            recordingTimerTask?.cancel()
            recordingTimerTask = nil
            recorder?.stop()
            let rawURL = activeRecordingURL ?? recorder?.url
            recorder = nil
            activeRecordingURL = nil
            isRecordingMic = false
            recordingElapsedSeconds = 0
            audioManager.restorePlaybackAudioSessionAfterRecording()
            if let rawURL {
                await finalizeClip(sourceURL: rawURL)
                try? FileManager.default.removeItem(at: rawURL)
            }
            return
        }

        isRequestingMicPermission = true
        let granted = await AVAudioApplication.requestRecordPermission()
        isRequestingMicPermission = false
        guard granted else {
            feedbackIsError = true
            feedbackMessage = theme.tr(
                "尚未取得麥克風權限，請至 iOS「設定 > 隱私權與安全性 > 麥克風」開啟 Shiori 權限。",
                "Microphone access denied. Enable Shiori in iOS Settings > Privacy & Security > Microphone.",
                "マイク権限がありません。iOSの「設定 > プライバシーとセキュリティ > マイク」でShioriを許可してください。"
            )
            return
        }

        let rawURL = FileManager.default.temporaryDirectory.appendingPathComponent("raw_rec_\(slot.id)_\(UUID().uuidString).wav")
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)

            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 24_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16
            ]
            let rec = try AVAudioRecorder(url: rawURL, settings: settings)
            guard rec.record() else {
                audioManager.restorePlaybackAudioSessionAfterRecording()
                try? FileManager.default.removeItem(at: rawURL)
                feedbackIsError = true
                feedbackMessage = theme.tr(
                    "無法啟動麥克風錄音，請確認麥克風未被其他 App 佔用。",
                    "Failed to start microphone recording. Check if another app is using the mic.",
                    "マイク録音を開始できませんでした。他のアプリが使用中でないか確認してください。"
                )
                return
            }
            recorder = rec
            activeRecordingURL = rawURL
            isRecordingMic = true
            recordingElapsedSeconds = 0
            feedbackMessage = nil
            feedbackIsError = false
            recordingTimerTask?.cancel()
            recordingTimerTask = Task { @MainActor in
                while !Task.isCancelled && isRecordingMic {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled && isRecordingMic else { break }
                    recordingElapsedSeconds += 1
                }
            }
        } catch {
            audioManager.restorePlaybackAudioSessionAfterRecording()
            try? FileManager.default.removeItem(at: rawURL)
            feedbackIsError = true
            feedbackMessage = theme.tr(
                "啟動錄音失敗：\(error.localizedDescription)",
                "Recording setup failed: \(error.localizedDescription)",
                "録音の開始に失敗しました：\(error.localizedDescription)"
            )
        }
    }

    private func importExternalAudioClip(from securityURL: URL) async {
        let accessed = securityURL.startAccessingSecurityScopedResource()
        defer { if accessed { securityURL.stopAccessingSecurityScopedResource() } }
        await finalizeClip(sourceURL: securityURL)
    }

    private func finalizeClip(sourceURL: URL) async {
        var pack = ensureEditablePack()
        let outFileName = "\(slot.id).wav"
        let dstURL = audioManager.folderURL(for: pack.id).appendingPathComponent(outFileName)
        isNormalizingAudio = true
        defer { isNormalizingAudio = false }

        do {
            try await LoudnessNormalizer.trimAndNormalizeAsync(sourceURL: sourceURL, destinationWavURL: dstURL)
            pack.slotFiles[slot.id] = outFileName
            audioManager.saveManifest(pack)
            feedbackIsError = false
            feedbackMessage = theme.tr(
                "已儲存「\(slot.title)」並完成 -13 LUFS 響度平衡",
                "Saved \"\(slot.title)\" (-13 LUFS normalized)",
                "「\(slot.title)」を保存しました (-13 LUFS 調整済)"
            )
        } catch {
            feedbackIsError = true
            feedbackMessage = theme.tr(
                "音訊處理失敗：\(error.localizedDescription)",
                "Audio processing failed: \(error.localizedDescription)",
                "音声処理に失敗しました：\(error.localizedDescription)"
            )
        }
    }
}

#Preview("VoicePack Studio") {
    let deps = SHAppDependencies(inMemoryPreview: true)
    VoicePackStudioView(audioManager: deps.audioManager, theme: deps.themeManager)
        .modelContainer(deps.modelContainer)
}
