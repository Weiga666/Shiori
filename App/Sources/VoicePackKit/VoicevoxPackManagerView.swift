import SwiftUI
import UniformTypeIdentifiers
import ShioriMapCoreSwift

/// Req #77 (v1.0.34): Native VOICEVOX `.vvm` Model Pack Manager & Character/Style Selector.
/// Supports importing ANY `.vvm` file from Files App OR 1-tap downloading official VOICEVOX 0.17.1 models
/// (such as `0.vvm` with ずんだもん・四国めたん・春日部つむぎ・雨晴はう), with automatic metadata discovery,
/// Zundamon 「〜なのだ！」 tone conversion, and 1-tap full-catalog zero-latency pre-caching!
public struct VoicevoxPackManagerView: View {
    @Bindable public var audioManager: AudioPromptManager
    public let theme: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var showingVvmImporter: Bool = false
    @State private var isPreviewingVoice: Bool = false
    @State private var isReloadingPacks: Bool = false
    @State private var pendingDeletePack: SHVoicevoxVvmPack? = nil
    @State private var showingClearCacheConfirm: Bool = false
    @State private var previewTask: Task<Void, Never>? = nil
    @State private var previewRequestID: UInt64 = 0

    public init(audioManager: AudioPromptManager, theme: ThemeManager) {
        self.audioManager = audioManager
        self.theme = theme
    }

    private var vv: VoicevoxEngineManager { audioManager.voicevox }

    public var body: some View {
        NavigationStack {
            List {
                // 1. Active VOICEVOX Status & Credit
                Section {
                    if vv.isActive {
                        HStack(spacing: 12) {
                            Image(systemName: "waveform.circle.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(vv.activeCharacterName)（\(vv.activeStyleName)）")
                                    .font(.headline)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 6) {
                                        Text(vv.activeVvmFileName ?? "")
                                            .font(.caption2.monospacedDigit())
                                            .lineLimit(1)
                                            .fixedSize()
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.18), in: Capsule())
                                        if let credit = vv.activeCreditText {
                                            Text(credit)
                                                .font(.caption2.bold())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.8)
                                        }
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(vv.activeVvmFileName ?? "")
                                            .font(.caption2.monospacedDigit())
                                            .lineLimit(1)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.18), in: Capsule())
                                        if let credit = vv.activeCreditText {
                                            Text(credit)
                                                .font(.caption2.bold())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                            Spacer(minLength: 4)
                            Button {
                                previewActiveVoice()
                            } label: {
                                if isPreviewingVoice {
                                    ProgressView()
                                        .controlSize(.small)
                                        .frame(minWidth: 44)
                                } else {
                                    Label(theme.tr("試聽", "Test", "試聴"), systemImage: "play.circle.fill")
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .disabled(isPreviewingVoice)
                        }

                        Button(role: .destructive) {
                            vv.deactivateVoicevox()
                        } label: {
                            Label(
                                theme.tr("停用 VOICEVOX（改回系統 TTS）", "Disable VOICEVOX (Use System TTS)", "VOICEVOXを無効化（標準TTSに戻す）"),
                                systemImage: "speaker.wave.2"
                            )
                            .font(.subheadline)
                        }
                    } else {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles.rectangle.stack")
                                .font(.title2)
                                .foregroundStyle(theme.routeGlowColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr("尚未啟用 VOICEVOX", "VOICEVOX Inactive", "VOICEVOX未選択"))
                                    .font(.subheadline.bold())
                            }
                        }
                    }

                    if !vv.isRuntimeAvailable {
                        Label(
                            theme.tr(
                                "本建置未連結 voicevox_core.xcframework，請使用正式 CI 建置版 IPA。",
                                "voicevox_core.xcframework is not linked in this build.",
                                "このビルドには voicevox_core.xcframework が含まれていません。"
                            ),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    } else if VoicevoxEngineManager.openJtalkDictionaryURL == nil {
                        Label(
                            theme.tr(
                                "找不到 OpenJTalk 辭典 (open_jtalk_dic_utf_8-1.11)。",
                                "OpenJTalk dictionary (open_jtalk_dic_utf_8-1.11) not found.",
                                "OpenJTalk辞書 (open_jtalk_dic_utf_8-1.11) が見つかりません。"
                            ),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }

                    if let msg = vv.statusMessage {
                        Label(msg, systemImage: "checkmark.circle.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.green)
                    }
                    if let err = vv.lastErrorMessage {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text(theme.tr("目前使用中", "Active", "使用中"))
                }

                // 2. Tone, Speed & Pre-Cache (when active)
                if vv.isActive {
                    Section(theme.tr("語音調整與快取", "Speech & Cache", "音声調整・キャッシュ")) {
                        if vv.activeCharacterName.contains("ずんだもん") {
                            Toggle(isOn: Binding(
                                get: { vv.zundamonToneEnabled },
                                set: { vv.zundamonToneEnabled = $0 }
                            )) {
                                Text(theme.tr("ずんだもん「〜なのだ！」口調", "Zundamon \"-nanoda!\" Tone", "ずんだもん「〜なのだ！」口調"))
                                    .font(.subheadline)
                            }
                        }

                        HStack(spacing: 10) {
                            Text(theme.tr("語速倍率", "Speed", "話速"))
                                .font(.subheadline)
                            Slider(
                                value: Binding(
                                    get: { vv.speechSpeedScale },
                                    set: { vv.speechSpeedScale = $0 }
                                ),
                                in: 0.80...1.40,
                                step: 0.04
                            )
                            Text(String(format: "%.2fx", vv.speechSpeedScale))
                                .font(.caption.monospacedDigit().bold())
                                .frame(width: 44, alignment: .trailing)
                        }

                        if vv.isPrecaching {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    ProgressView(
                                        value: Double(vv.precacheCompletedCount),
                                        total: Double(max(1, vv.precacheTotalCount))
                                    )
                                    Text("\(vv.precacheCompletedCount)/\(vv.precacheTotalCount)")
                                        .font(.caption.monospacedDigit().bold())
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                                Button(theme.tr("停止預先合成", "Cancel Pre-Cache", "事前生成を中止"), role: .destructive) {
                                    vv.cancelPrecaching()
                                }
                                .font(.caption.bold())
                                .frame(minHeight: 36)
                            }
                        } else {
                            Button {
                                vv.startPrecachingAllSlots(
                                    highBoost: audioManager.voiceLoudnessBoost,
                                    textResolver: { slotID in
                                        vv.effectiveScript(for: slotID)
                                    }
                                )
                            } label: {
                                Label(
                                    theme.tr(
                                        "預先合成全部 \(SHVoiceSlotCatalog.allSlots.count) 句導航語音（零延遲模式）",
                                        "Pre-Render All \(SHVoiceSlotCatalog.allSlots.count) Phrases (Zero Latency)",
                                        "全 \(SHVoiceSlotCatalog.allSlots.count) フレーズを事前生成（遅延ゼロ化）"
                                    ),
                                    systemImage: "bolt.fill"
                                )
                                .font(.subheadline.bold())
                                .foregroundStyle(theme.routeGlowColor)
                            }
                        }

                        Button(role: .destructive) {
                            showingClearCacheConfirm = true
                        } label: {
                            Label(
                                theme.tr("清除合成語音快取", "Clear Synthesis Cache", "合成音声キャッシュを消去"),
                                systemImage: "trash"
                            )
                            .font(.caption)
                        }
                    }
                }

                // 3. Installed `.vvm` Packs & Character/Style Selector
                Section {
                    Button {
                        showingVvmImporter = true
                    } label: {
                        Label(
                            theme.tr("從「檔案」匯入任意 .vvm 模型檔", "Import Any .vvm Model File from Files", "ファイルから任意の .vvm を読み込む"),
                            systemImage: "doc.badge.plus"
                        )
                        .font(.subheadline.bold())
                        .foregroundStyle(theme.routeGlowColor)
                    }

                    if isReloadingPacks && vv.installedPacks.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(theme.tr("掃描已安裝模型包中...", "Scanning installed packs...", "導入済みパック確認中..."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if vv.installedPacks.isEmpty {
                        Text(theme.tr(
                            "尚未安裝任何 .vvm 模型包。可從上方匯入本機檔案，或在下方一鍵下載官方模型。",
                            "No .vvm packs installed yet. Import a local file above or download an official pack below.",
                            ".vvm パックが未導入です。上から読み込むか、下の公式パックをダウンロードしてください。"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    ForEach(vv.installedPacks) { pack in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pack.fileName)
                                        .font(.subheadline.bold())
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("\(pack.characterSummary) • \(pack.sizeLabel)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    pendingDeletePack = pack
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.subheadline)
                                        .foregroundStyle(.red)
                                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(theme.tr("刪除模型包", "Delete Pack", "パックを削除"))
                            }

                            if pack.characters.isEmpty {
                                Text(theme.tr(
                                    "已儲存 .vvm 檔案（安裝完整版 IPA 後將自動解析內含角色清單）",
                                    "Saved .vvm file (characters auto-discovered on device with VOICEVOX Core).",
                                    ".vvmファイルを保存済み（実機でVOICEVOX Core起動時にキャラ一覧を自動解析します）"
                                ))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(pack.characters) { char in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(char.name)
                                            .font(.caption.bold())
                                            .foregroundStyle(.primary)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 6) {
                                                ForEach(char.talkStyles) { style in
                                                    let selected = (vv.activeVvmFileName == pack.fileName && vv.activeStyleID == style.id)
                                                    Button {
                                                        vv.selectStyle(pack: pack, character: char, style: style)
                                                        audioManager.voiceLanguage = .japanese
                                                        previewActiveVoice()
                                                    } label: {
                                                        HStack(spacing: 4) {
                                                            if selected {
                                                                Image(systemName: "checkmark.circle.fill")
                                                                    .font(.caption2)
                                                            }
                                                            Text(style.name)
                                                                .font(.caption2.bold())
                                                                .lineLimit(1)
                                                                .fixedSize()
                                                        }
                                                        .padding(.horizontal, 10)
                                                        .padding(.vertical, 6)
                                                        .background(
                                                            selected ? Color.green : Color.secondary.opacity(0.14),
                                                            in: Capsule()
                                                        )
                                                        .foregroundStyle(selected ? Color.white : Color.primary)
                                                        .frame(minHeight: SHLayout.minTouchTarget)
                                                        .contentShape(Rectangle())
                                                    }
                                                    .buttonStyle(.plain)
                                                    .accessibilityLabel(theme.tr(
                                                        "\(char.name)（\(style.name)）",
                                                        "\(char.name) (\(style.name))",
                                                        "\(char.name)（\(style.name)）"
                                                    ))
                                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                                }
                                            }
                                        }
                                    }
                                    .padding(.top, 2)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text(theme.tr(
                        "已安裝的 .vvm 模型包（\(vv.installedPacks.count) 個）",
                        "Installed .vvm Packs (\(vv.installedPacks.count))",
                        "導入済み .vvm パック（\(vv.installedPacks.count)件）"
                    ))
                }

                // 4. 1-Tap Official VOICEVOX `.vvm` Downloader
                Section {
                    ForEach(VoicevoxEngineManager.officialCatalog) { entry in
                        let isInstalled = vv.installedPacks.contains(where: { $0.fileName == entry.fileName })
                        let isDownloadingThis = (vv.isDownloadingPack == entry.fileName)
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(theme.tr(entry.zhTitle, entry.enTitle, entry.jaTitle))
                                    .font(.caption.bold())
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text("VOICEVOX 0.17.1 • \(entry.sizeHint)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if isDownloadingThis {
                                    ProgressView(value: vv.downloadProgress)
                                        .tint(theme.routeGlowColor)
                                }
                            }
                            Spacer()
                            if isInstalled {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else if isDownloadingThis {
                                HStack(spacing: 4) {
                                    Text("\(Int(vv.downloadProgress * 100))%")
                                        .font(.caption2.monospacedDigit().bold())
                                        .lineLimit(1)
                                        .fixedSize()
                                        .foregroundStyle(theme.routeGlowColor)
                                    Button(role: .destructive) {
                                        vv.cancelDownload()
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(.red)
                                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(theme.tr("取消下載", "Cancel Download", "ダウンロードを中止"))
                                }
                            } else {
                                Button {
                                    Task { await vv.downloadOfficialPack(entry) }
                                } label: {
                                    Label(theme.tr("下載", "Get", "取得"), systemImage: "arrow.down.circle.fill")
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                                .buttonStyle(.bordered)
                                .disabled(vv.isDownloadingPack != nil)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text(theme.tr("一鍵下載官方 .vvm 模型包", "One-Tap Official .vvm Downloads", "公式 .vvm パックをワンタップ取得"))
                } footer: {
                    Text(theme.tr(
                        "下載來源：GitHub 官方 VOICEVOX/voicevox_vvm (0.17.1)。使用ずんだもん等角色語音時請遵守各角色使用規約並保留 VOICEVOX 標示。",
                        "Downloaded from official GitHub VOICEVOX/voicevox_vvm (0.17.1). Please follow each character library's terms of use.",
                        "取得元：公式 GitHub VOICEVOX/voicevox_vvm (0.17.1)。各キャラクターの利用規約に従ってご利用ください。"
                    ))
                }
            }
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle("VOICEVOX (.vvm)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("完成", "Done", "完了")) { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .alert(
                theme.tr("確定要清除合成語音快取？", "Clear synthesis WAV cache?", "合成音声キャッシュを消去しますか？"),
                isPresented: $showingClearCacheConfirm
            ) {
                Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {}
                Button(theme.tr("清除快取", "Clear Cache", "消去"), role: .destructive) {
                    vv.clearWavCache()
                }
            } message: {
                Text(theme.tr(
                    "清除後已預先生成的零延遲語音檔會被刪除，需要時將重新合成。",
                    "Pre-rendered zero-latency clips will be removed and regenerated on demand.",
                    "事前生成した音声キャッシュが削除され、必要時に再生成されます。"
                ))
            }
            .alert(
                theme.tr("確定要刪除此 .vvm 模型包？", "Delete this .vvm pack?", "この .vvm パックを削除しますか？"),
                isPresented: Binding(
                    get: { pendingDeletePack != nil },
                    set: { if !$0 { pendingDeletePack = nil } }
                ),
                presenting: pendingDeletePack
            ) { pack in
                Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {
                    pendingDeletePack = nil
                }
                Button(theme.tr("刪除", "Delete", "削除"), role: .destructive) {
                    let target = pack
                    pendingDeletePack = nil
                    Task { await vv.deletePack(target) }
                }
            } message: { pack in
                Text(theme.tr(
                    "刪除「\(pack.fileName)」後如需使用需重新匯入或下載。",
                    "Deleting \"\(pack.fileName)\" removes it from device storage until re-imported or re-downloaded.",
                    "「\(pack.fileName)」を削除すると再利用時に再取得が必要になります。"
                ))
            }
            .sheet(isPresented: $showingVvmImporter) {
                #if canImport(UIKit)
                SHDocumentPickerSheet(contentTypes: [.item]) { url in
                    showingVvmImporter = false
                    Task { await vv.importVvmFile(from: url) }
                } onCancel: {
                    showingVvmImporter = false
                }
                #endif
            }
            .task {
                isReloadingPacks = true
                await vv.reloadInstalledPacks()
                isReloadingPacks = false
            }
            .onDisappear {
                previewTask?.cancel()
                previewTask = nil
            }
        }
    }

    private func previewActiveVoice() {
        previewRequestID &+= 1
        let reqID = previewRequestID
        previewTask?.cancel()
        isPreviewingVoice = true
        previewTask = Task {
            audioManager.voiceLanguage = .japanese
            await audioManager.previewVoicevoxSlot("egg_depart")
            guard !Task.isCancelled, reqID == previewRequestID else { return }
            isPreviewingVoice = false
        }
    }
}
