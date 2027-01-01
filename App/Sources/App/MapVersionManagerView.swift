import SwiftUI
import UniformTypeIdentifiers
import ShioriMapCoreSwift

/// Dedicated Liquid Glass Map Version & Module Manager inside Settings.
/// Supports online delta OTA updates, manual local import from Files App (`.smap`, `.pmtiles`, `.snet`,
/// `alerts.sqlite`), instant RCU version switching & rollback, and cleanup.
/// Legacy 2D static junction pack (`junctions.spack`) UI has been removed after OSM decoupling (D-09).
public struct MapVersionManagerView: View {
    public let vault: ShioriMapVault
    @Bindable public var theme: ThemeManager

    @State private var showingMapImporter = false
    @State private var showingAlertsImporter = false
    @State private var showingKeyImporter = false
    @State private var statusMessage: String?
    @State private var statusIsError: Bool = false
    @State private var pendingDeleteReleaseVersion: String?
    @State private var showingRemoveKeyConfirm: Bool = false
    @State private var showingClearAlertsOverrideConfirm: Bool = false

    public init(vault: ShioriMapVault, theme: ThemeManager) {
        self.vault = vault
        self.theme = theme
    }

    private var infoHint: String {
        theme.tr("說明", "Info", "説明")
    }

    private var canTriggerManualOnlineCheck: Bool {
        guard vault.hasConfiguredPrivateFeed else { return false }
        switch vault.onlineUpdateState {
        case .checking, .downloading, .installing:
            return false
        case .idle, .upToDate, .available, .failed:
            return true
        }
    }

    public var body: some View {
        Form {
            // 1. Direct Online Delta OTA Map Updater & Credential
            onlineDirectUpdateSection

            // 2. Active Map Summary
            Section(theme.tr("目前圖資", "Active Map", "使用中の地図")) {
                switch vault.state {
                case .ready(let info):
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Label(info.mapVersion, systemImage: "checkmark.seal.fill")
                                .font(.headline)
                                .foregroundStyle(.green)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Spacer(minLength: 4)
                            Text(theme.tr("使用中", "Active", "使用中"))
                                .font(.caption2.bold())
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.green.opacity(0.16), in: Capsule())
                                .foregroundStyle(Color.green)
                        }
                        Text(theme.tr(
                            "路網 \(info.roadLinks.formatted()) 條 • 門牌 \(info.doorplates.formatted())",
                            "\(info.roadLinks.formatted()) links • \(info.doorplates.formatted()) addresses",
                            "道路 \(info.roadLinks.formatted()) • 住所 \(info.doorplates.formatted())"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Text(theme.tr(
                            "地標 \(info.pois.formatted()) 處 • 執法測速 \(info.speedCameras.formatted()) 處",
                            "\(info.pois.formatted()) POIs • \(info.speedCameras.formatted()) cameras",
                            "スポット \(info.pois.formatted()) • 取締り \(info.speedCameras.formatted()) 件"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)

                case .extracting(let progress, let entry):
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: progress)
                        Text("\(Int(progress * 100))% • \(entry)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }

                case .mounting:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(theme.tr("載入圖資中...", "Loading map...", "地図を読み込み中..."))
                            .font(.subheadline)
                    }

                case .notInstalled:
                    Text(theme.tr(
                        "尚未安裝離線圖資，可於上方匯入憑證線上更新或從下方手動匯入 .smap。",
                        "No offline map installed. Import a credential above for online updates or import a .smap file below.",
                        "地図が未導入です。上の証明書でオンライン更新するか、下から .smap を読み込んでください。"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                case .failed(let msg):
                    Text(msg)
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                }
            }

            // 3. Detected Local Files in Documents / ShioriMaps
            if !vault.detectedImportFiles.isEmpty {
                Section(theme.tr("本機待匯入", "Detected Files", "検出ファイル")) {
                    ForEach(vault.detectedImportFiles, id: \.self) { fileURL in
                        Button {
                            Task {
                                await vault.importFile(from: fileURL)
                                applyVaultResultStatus(
                                    success: theme.tr("已匯入：\(fileURL.lastPathComponent)", "Imported: \(fileURL.lastPathComponent)", "読込完了：\(fileURL.lastPathComponent)")
                                )
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "tray.and.arrow.down.fill")
                                    .foregroundStyle(.green)
                                Text(fileURL.lastPathComponent)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .minimumScaleFactor(0.85)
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
                    }
                }
            }

            // 4. Manual Import via Files App
            Section {
                Button {
                    showingMapImporter = true
                } label: {
                    Label(
                        theme.tr("匯入圖資包", "Import Map Pack", "地図パック読込"),
                        systemImage: "map.fill"
                    )
                    .font(.subheadline.bold())
                }

                Button {
                    showingAlertsImporter = true
                } label: {
                    Label(
                        theme.tr("更新測速資料庫", "Import Camera DB", "オービスDB更新"),
                        systemImage: "camera.metering.spot"
                    )
                }

                Button {
                    Task {
                        await vault.checkAndMountExistingMap()
                        applyVaultResultStatus(
                            success: theme.tr("已完成本機圖資掃描", "Finished rescanning map folder", "地図フォルダの再スキャン完了")
                        )
                    }
                } label: {
                    Label(
                        theme.tr("重新掃描資料夾", "Rescan Map Folder", "フォルダを再スキャン"),
                        systemImage: "folder.badge.gearshape"
                    )
                }

                if let msg = statusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(statusIsError ? Color.red : Color.green)
                        Text(msg)
                            .font(.caption.bold())
                            .foregroundStyle(statusIsError ? Color.red : Color.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            statusMessage = nil
                            statusIsError = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .shMinimumTouchTarget()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("關閉提示", "Dismiss", "閉じる"))
                    }
                }
            } header: {
                SHSectionHeaderWithInfo(
                    theme.tr("手動匯入", "Manual Import", "手動インポート"),
                    infoMessage: theme.tr(
                        "支援從「檔案」App 匯入完整／差異圖資包 (.smap)、向量底圖 (.pmtiles)、路網 (.snet) 或單獨更新測速執法資料庫 (alerts.sqlite)。",
                        "Supports importing full or delta .smap packs, .pmtiles basemaps, .snet road graphs, or standalone alerts.sqlite camera databases from Files.",
                        "ファイルアプリから .smap パック、.pmtiles、.snet、または alerts.sqlite 単体更新を読み込めます。"
                    ),
                    accessibilityHintLabel: infoHint
                )
            }

            // 5. Independent Alerts Module Override (legacy junctions.spack override removed)
            if let ov = vault.activeAlertsOverrideFile {
                Section(theme.tr("模組覆寫", "Active Override", "上書き適用中")) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.tr("測速執法覆寫", "Alerts Override", "オービス上書き"))
                                .font(.subheadline.bold())
                            Text(ov)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 6)
                        Button(theme.tr("還原預設", "Reset", "戻す"), role: .destructive) {
                            showingClearAlertsOverrideConfirm = true
                        }
                        .font(.caption.bold())
                        .lineLimit(1)
                        .fixedSize()
                        .buttonStyle(.borderless)
                        .frame(minHeight: SHLayout.minTouchTarget)
                    }
                }
            }

            // 6. Installed Releases & 1-Tap Rollback
            if !vault.installedReleases.isEmpty {
                Section {
                    ForEach(vault.installedReleases) { rel in
                        let isActive = (rel.version == vault.activeReleaseVersion)
                        HStack(spacing: 12) {
                            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isActive ? Color.green : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rel.version)
                                    .font(.subheadline.weight(isActive ? .bold : .regular))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Text("\(ByteCountFormatter.string(fromByteCount: Int64(rel.totalSizeBytes), countStyle: .file))\(rel.builtAt.isEmpty ? "" : " • \(rel.builtAt.prefix(10))")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            if !isActive {
                                Button(theme.tr("切換", "Use", "切替")) {
                                    Task { await vault.switchActiveRelease(to: rel.version) }
                                }
                                .font(.caption.bold())
                                .lineLimit(1)
                                .fixedSize()
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .frame(minHeight: SHLayout.minTouchTarget)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !isActive {
                                Button(role: .destructive) {
                                    pendingDeleteReleaseVersion = rel.version
                                } label: {
                                    Label(theme.tr("刪除", "Delete", "削除"), systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    SHSectionHeaderWithInfo(
                        theme.tr("已安裝版本", "Installed Versions", "導入済みバージョン"),
                        infoMessage: theme.tr(
                            "可一鍵切換或回退已安裝的離線圖資版本；左滑非使用中的版本可刪除釋放空間。",
                            "Switch or roll back between installed map versions in one tap. Swipe left on an inactive version to delete it.",
                            "導入済みの地図バージョンをワンタップで切替できます。未使用の版は左スワイプで削除可能です。"
                        ),
                        accessibilityHintLabel: infoHint
                    )
                }
            }
        }
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("離線圖資與憑證", "Offline Maps", "オフライン地図"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            vault.refreshCatalog()
        }
        .alert(
            theme.tr("確定要移除加密憑證？", "Remove encryption credential?", "証明書を削除しますか？"),
            isPresented: $showingRemoveKeyConfirm
        ) {
            Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {}
            Button(theme.tr("移除", "Remove", "削除"), role: .destructive) {
                vault.clearPrivateFeedConfiguration()
            }
        } message: {
            Text(theme.tr(
                "移除後將停止線上自動檢查與下載圖資，需要重新匯入 .skey 憑證才能恢復。",
                "Online map updates will pause until you re-import a .skey credential.",
                "削除後は .skey 証明書を再導入するまでオンライン更新が停止します。"
            ))
        }
        .alert(
            theme.tr("還原預設測速資料庫？", "Reset alerts override?", "オービス上書きを戻しますか？"),
            isPresented: $showingClearAlertsOverrideConfirm
        ) {
            Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {}
            Button(theme.tr("還原", "Reset", "戻す"), role: .destructive) {
                Task { await vault.clearAlertsOverride() }
            }
        }
        .alert(
            theme.tr("確定要刪除此離線圖資版本？", "Delete this offline map version?", "この地図バージョンを削除しますか？"),
            isPresented: Binding(
                get: { pendingDeleteReleaseVersion != nil },
                set: { if !$0 { pendingDeleteReleaseVersion = nil } }
            ),
            presenting: pendingDeleteReleaseVersion
        ) { version in
            Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {
                pendingDeleteReleaseVersion = nil
            }
            Button(theme.tr("刪除", "Delete", "削除"), role: .destructive) {
                pendingDeleteReleaseVersion = nil
                Task { await vault.deleteRelease(version: version) }
            }
        } message: { version in
            Text(theme.tr(
                "刪除版本「\(version)」後無法復原，如需使用需重新下載或匯入。",
                "Deleting \"\(version)\" cannot be undone. Re-download or re-import to use it again.",
                "「\(version)」を削除すると元に戻せません。"
            ))
        }
        .sheet(isPresented: $showingMapImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item, .data, .zip]) { url in
                showingMapImporter = false
                Task {
                    await vault.importFile(from: url)
                    applyVaultResultStatus(
                        success: theme.tr("已匯入：\(url.lastPathComponent)", "Imported: \(url.lastPathComponent)", "読込完了：\(url.lastPathComponent)")
                    )
                }
            } onCancel: {
                showingMapImporter = false
            }
            #endif
        }
        .sheet(isPresented: $showingAlertsImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item, .data]) { url in
                showingAlertsImporter = false
                Task {
                    await vault.importAlertsPatch(from: url)
                    applyVaultResultStatus(
                        success: theme.tr("已更新測速資料庫：\(url.lastPathComponent)", "Imported alerts: \(url.lastPathComponent)", "オービスDBを更新しました：\(url.lastPathComponent)")
                    )
                }
            } onCancel: {
                showingAlertsImporter = false
            }
            #endif
        }
        .sheet(isPresented: $showingKeyImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item, .data]) { url in
                showingKeyImporter = false
                Task {
                    let ok = await vault.importEncryptedFeedKey(from: url)
                    if ok {
                        statusIsError = false
                        statusMessage = theme.tr("已匯入加密憑證", "Credential imported", "証明書を読み込みました")
                    } else {
                        statusIsError = true
                        statusMessage = theme.tr("加密憑證匯入失敗，請確認 .skey 檔案是否正確。", "Failed to import credential. Check the .skey file.", "証明書の読み込みに失敗しました。.skey ファイルを確認してください。")
                    }
                }
            } onCancel: {
                showingKeyImporter = false
            }
            #endif
        }
    }

    private func applyVaultResultStatus(success: String) {
        if case .failed(let msg) = vault.state {
            statusIsError = true
            statusMessage = msg
        } else {
            statusIsError = false
            statusMessage = success
        }
    }

    @ViewBuilder
    private var onlineDirectUpdateSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: vault.hasConfiguredPrivateFeed ? "lock.shield.fill" : "key.slash")
                    .foregroundStyle(vault.hasConfiguredPrivateFeed ? Color.green : Color.orange)
                Text(
                    vault.hasConfiguredPrivateFeed
                        ? (vault.mapFeedCredentialLabel.isEmpty
                           ? theme.tr("已綁定更新憑證", "Credential Active", "証明書を設定済み")
                           : theme.tr("更新憑證（\(vault.mapFeedCredentialLabel)）", "Credential (\(vault.mapFeedCredentialLabel))", "証明書（\(vault.mapFeedCredentialLabel)）"))
                        : theme.tr("尚未匯入更新憑證", "No Credential (.skey)", "証明書未導入")
                )
                .font(.subheadline.bold())
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                if vault.hasConfiguredPrivateFeed {
                    Button(theme.tr("移除", "Remove", "削除"), role: .destructive) {
                        showingRemoveKeyConfirm = true
                    }
                    .font(.caption.bold())
                    .lineLimit(1)
                    .fixedSize()
                    .buttonStyle(.borderless)
                    .frame(minHeight: SHLayout.minTouchTarget)
                }
            }

            Button {
                showingKeyImporter = true
            } label: {
                Label(
                    theme.tr(
                        vault.hasConfiguredPrivateFeed ? "更換憑證 (.skey)" : "匯入憑證 (.skey)",
                        vault.hasConfiguredPrivateFeed ? "Replace Credential (.skey)" : "Import Credential (.skey)",
                        vault.hasConfiguredPrivateFeed ? "証明書を変更 (.skey)" : "証明書を読込 (.skey)"
                    ),
                    systemImage: "key.fill"
                )
                .font(.subheadline.bold())
                .foregroundStyle(theme.routeGlowColor)
            }

            switch vault.onlineUpdateState {
            case .idle:
                EmptyView()

            case .checking:
                HStack(spacing: 10) {
                    ProgressView()
                    Text(theme.tr("檢查更新中...", "Checking...", "確認中..."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .upToDate(let ver):
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(theme.tr("已是最新（\(ver)）", "Up to date (\(ver))", "最新（\(ver)）"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .available(let plan):
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        theme.tr("可更新：\(plan.targetVersion)", "Update: \(plan.targetVersion)", "更新あり：\(plan.targetVersion)"),
                        systemImage: "icloud.and.arrow.down.fill"
                    )
                    .font(.subheadline.bold())
                    .foregroundStyle(.blue)

                    if let notes = plan.releaseNotes, !notes.isEmpty {
                        Text(notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(plan.modulesToDownload) { mod in
                            HStack(spacing: 6) {
                                Text(mod.localizedDisplayName(theme.appLanguage))
                                    .font(.caption)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Text(mod.localizedModeBadge(theme.appLanguage))
                                    .font(.caption2.bold())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.blue.opacity(0.16), in: Capsule())
                                    .foregroundStyle(.blue)
                                Spacer(minLength: 4)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(mod.sizeBytes), countStyle: .file))
                                    .font(.caption2.monospacedDigit())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(8)
                    .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Button {
                        Task { await vault.installOnlineMapUpdate() }
                    } label: {
                        Label(
                            theme.tr(
                                "立即下載更新（\(ByteCountFormatter.string(fromByteCount: Int64(plan.totalDownloadBytes), countStyle: .file))）",
                                "Download Update (\(ByteCountFormatter.string(fromByteCount: Int64(plan.totalDownloadBytes), countStyle: .file)))",
                                "今すぐ更新（\(ByteCountFormatter.string(fromByteCount: Int64(plan.totalDownloadBytes), countStyle: .file))）"
                            ),
                            systemImage: "arrow.down.to.line.compact"
                        )
                        .font(.subheadline.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 4)

            case .downloading(let progress, let currentModule, let dlBytes, let totalBytes):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(currentModule)
                            .font(.caption.bold())
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(.blue)
                    }
                    ProgressView(value: progress)
                    HStack(spacing: 8) {
                        Text("\(ByteCountFormatter.string(fromByteCount: dlBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))")
                            .font(.caption2.monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button(theme.tr("取消", "Cancel", "キャンセル"), role: .destructive) {
                            vault.cancelOnlineUpdate()
                        }
                        .font(.caption.bold())
                        .lineLimit(1)
                        .fixedSize()
                        .buttonStyle(.borderless)
                        .frame(minHeight: 36)
                    }
                }
                .padding(.vertical, 4)

            case .installing(let detail):
                HStack(spacing: 10) {
                    ProgressView()
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .failed(let msg):
                Text(msg)
                    .font(.caption.bold())
                    .foregroundStyle(.red)
            }

            if canTriggerManualOnlineCheck {
                Button {
                    Task {
                        await vault.checkForOnlineMapUpdate(silent: false, autoInstallIfSmall: false)
                    }
                } label: {
                    Label(
                        theme.tr("檢查圖資更新", "Check Map Updates", "地図更新を確認"),
                        systemImage: "arrow.clockwise"
                    )
                    .font(.subheadline)
                }
            }

            if vault.hasConfiguredPrivateFeed {
                Toggle(
                    theme.tr("啟動時自動更新", "Auto-Update on Launch", "起動時に自動更新"),
                    isOn: Binding(
                        get: { vault.autoSilentUpdateEnabled },
                        set: { vault.autoSilentUpdateEnabled = $0 }
                    )
                )
            }
        } header: {
            SHSectionHeaderWithInfo(
                theme.tr("線上更新與憑證", "Online Updates", "オンライン更新"),
                infoMessage: theme.tr(
                    "匯入單機加密憑證 (.skey) 即可直接線上增量更新圖資。開啟「啟動時自動更新」後，不限檔案大小皆會於背景自動更新，完成後自動刪除舊版節省空間。",
                    "Import a .skey credential to enable online delta map updates. With Auto-Update enabled, updates download automatically on launch and older versions are cleaned up after activation.",
                    ".skey 証明書を導入すると差分オンライン更新が可能になります。自動更新オン時は起動時に自動ダウンロードされ、完了後に古い版を自動削除します。"
                ),
                accessibilityHintLabel: infoHint
            )
        }
    }
}
