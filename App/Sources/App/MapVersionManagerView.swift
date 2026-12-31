import SwiftUI
import UniformTypeIdentifiers
import ShioriMapCoreSwift

/// Dedicated Liquid Glass Map Version & Module Manager inside Settings.
/// Supports manual local import from Files App (`.smap` full map packs, `alerts.sqlite` camera patches,
/// `junctions.spack` custom junction illustration packs), instant RCU version switching & rollback, and cleanup.
public struct MapVersionManagerView: View {
    public let vault: ShioriMapVault
    @Bindable public var theme: ThemeManager

    @State private var showingMapImporter = false
    @State private var showingAlertsImporter = false
    @State private var showingJunctionsImporter = false
    @State private var showingKeyImporter = false
    @State private var statusMessage: String?
    @State private var statusIsError: Bool = false
    @State private var pendingDeleteReleaseVersion: String?
    @State private var showingRemoveKeyConfirm: Bool = false
    @State private var showingClearAlertsOverrideConfirm: Bool = false
    @State private var showingClearJunctionsOverrideConfirm: Bool = false

    public init(vault: ShioriMapVault, theme: ThemeManager) {
        self.vault = vault
        self.theme = theme
    }

    public var body: some View {
        Form {
            // 0. Direct Online Delta OTA Map Updater
            onlineDirectUpdateSection

            // 1. Active Map Summary
            Section(theme.tr("目前使用中圖資", "Active Map Pack", "使用中の地図パック")) {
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
                            Text("RCU Live")
                                .font(.caption2.bold())
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.green.opacity(0.16), in: Capsule())
                                .foregroundStyle(Color.green)
                        }
                        Text(theme.tr(
                            "路網 \(info.roadLinks.formatted()) 條 • 門牌 \(info.doorplates.formatted()) • POI \(info.pois.formatted())",
                            "\(info.roadLinks.formatted()) links • \(info.doorplates.formatted()) addresses • \(info.pois.formatted()) POIs",
                            "道路 \(info.roadLinks.formatted()) • 住所 \(info.doorplates.formatted()) • POI \(info.pois.formatted())"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Text(theme.tr(
                            "執法測速 \(info.speedCameras.formatted()) 處 • 自繪路口圖 \(info.junctionAssets.formatted()) 張",
                            "\(info.speedCameras.formatted()) cameras • \(info.junctionAssets.formatted()) custom junction images",
                            "取締ポイント \(info.speedCameras.formatted()) 件 • 交差点図 \(info.junctionAssets.formatted()) 枚"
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
                        Text(theme.tr("正在無縫掛載圖資...", "Mounting map pack...", "地図をマウント中..."))
                            .font(.subheadline)
                    }

                case .notInstalled:
                    Text(theme.tr(
                        "尚未匯入圖資。請從下方選擇 .smap 圖資包，或直接透過「檔案」App 將檔案分享至 Shiori。",
                        "No offline map installed. Import a .smap bundle below or share it from the Files app.",
                        "地図パックが未導入です。下のボタンから .smap を読み込んでください。"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                case .failed(let msg):
                    Text(msg)
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                }
            }

            // 2. Detected Local Files in Documents / ShioriMaps
            if !vault.detectedImportFiles.isEmpty {
                Section(theme.tr("偵測到本機待匯入檔案", "Detected Local Files", "検出されたローカルファイル")) {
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

            // 3. Manual Import via Files App
            Section {
                Button {
                    showingMapImporter = true
                } label: {
                    Label(
                        theme.tr("匯入完整或差異更新包 (.smap / .pmtiles / .snet)", "Import Full or Delta Pack (.smap / .pmtiles / .snet)", "地図パック・差分パッチ読込 (.smap / .pmtiles)"),
                        systemImage: "map.fill"
                    )
                    .font(.subheadline.bold())
                }

                Button {
                    showingAlertsImporter = true
                } label: {
                    Label(
                        theme.tr("單獨更新測速與執法 (alerts.sqlite)", "Import Speed Camera Patch (alerts.sqlite)", "オービスDB単体更新 (alerts.sqlite)"),
                        systemImage: "camera.metering.spot"
                    )
                }

                Button {
                    showingJunctionsImporter = true
                } label: {
                    Label(
                        theme.tr("單獨更新自繪路口圖 (junctions.spack)", "Import Custom Junction Pack (junctions.spack)", "交差点イラストパック読込 (.spack)"),
                        systemImage: "photo.stack.fill"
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
                Text(theme.tr("離線手動匯入（支援差異包與單模組）", "Manual Offline Import (Delta & Single Module)", "オフライン手動インポート"))
            } footer: {
                Text(theme.tr(
                    "除了直接線上更新外，也支援匯入精簡差異包（如僅含 basemap.pmtiles 的 .smap）或單獨匯入 .pmtiles / .snet / .sqlite / .spack。",
                    "In addition to direct online updates, you can import compact delta .smap patches or single .pmtiles / .snet / .sqlite / .spack modules.",
                    "オンライン更新のほか、差分 .smap パッチや単体 .pmtiles / .snet / .sqlite / .spack の手動読み込みにも対応しています。"
                ))
            }

            // 4. Independent Module Overrides
            if vault.activeAlertsOverrideFile != nil || vault.activeJunctionsOverrideFile != nil {
                Section(theme.tr("跨版本覆寫模組", "Active Module Overrides", "モジュール上書き適用中")) {
                    if let ov = vault.activeAlertsOverrideFile {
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
                    if let ov = vault.activeJunctionsOverrideFile {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr("路口圖包覆寫", "Junctions Override", "交差点図上書き"))
                                    .font(.subheadline.bold())
                                Text(ov)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 6)
                            Button(theme.tr("還原預設", "Reset", "戻す"), role: .destructive) {
                                showingClearJunctionsOverrideConfirm = true
                            }
                            .font(.caption.bold())
                            .lineLimit(1)
                            .fixedSize()
                            .buttonStyle(.borderless)
                            .frame(minHeight: SHLayout.minTouchTarget)
                        }
                    }
                }
            }

            // 5. Installed Releases & 1-Tap Rollback
            if !vault.installedReleases.isEmpty {
                Section(theme.tr("已安裝版本（支援一鍵切換／回退）", "Installed Versions (Instant Switch / Rollback)", "導入済みバージョン（切替・ロールバック）")) {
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
                }
            }
        }
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .shDrawerNavigationBackground()
        .navigationTitle(theme.tr("圖資版本管理", "Map Versions", "地図バージョン管理"))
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
            theme.tr("還原預設路口圖包？", "Reset junctions override?", "交差点図上書きを戻しますか？"),
            isPresented: $showingClearJunctionsOverrideConfirm
        ) {
            Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {}
            Button(theme.tr("還原", "Reset", "戻す"), role: .destructive) {
                Task { await vault.clearJunctionsOverride() }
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
        .sheet(isPresented: $showingJunctionsImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item, .data]) { url in
                showingJunctionsImporter = false
                Task {
                    await vault.importJunctionPack(from: url)
                    applyVaultResultStatus(
                        success: theme.tr("已更新路口圖包：\(url.lastPathComponent)", "Imported junctions: \(url.lastPathComponent)", "交差点図パックを更新しました：\(url.lastPathComponent)")
                    )
                }
            } onCancel: {
                showingJunctionsImporter = false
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
                           ? theme.tr("已綁定單機加密憑證", "Device-Bound Credential Active", "端末専用証明書を設定済み")
                           : theme.tr("已綁定單機憑證（\(vault.mapFeedCredentialLabel)）", "Bound Credential (\(vault.mapFeedCredentialLabel))", "端末専用証明書（\(vault.mapFeedCredentialLabel)）"))
                        : theme.tr("尚未匯入更新憑證 (.skey)", "No Credential Imported (.skey)", "証明書 (.skey) 未導入")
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
                        vault.hasConfiguredPrivateFeed ? "更換加密憑證 (.skey)" : "匯入加密憑證 (.skey)",
                        vault.hasConfiguredPrivateFeed ? "Replace Credential (.skey)" : "Import Credential (.skey)",
                        vault.hasConfiguredPrivateFeed ? "証明書を変更 (.skey)" : "証明書を読み込む (.skey)"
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

            if vault.hasConfiguredPrivateFeed {
                Toggle(
                    theme.tr("開啟時自動更新圖資（不限大小）", "Auto-Update Maps on Launch (No Size Limit)", "起動時に地図を自動更新（サイズ制限なし）"),
                    isOn: Binding(
                        get: { vault.autoSilentUpdateEnabled },
                        set: { vault.autoSilentUpdateEnabled = $0 }
                    )
                )
                .font(.caption)
            }
        } header: {
            Text(theme.tr("線上自動更新", "Online Auto-Update", "オンライン自動更新"))
        } footer: {
            Text(theme.tr(
                "開啟自動更新後，不限檔案大小皆會於啟動時背景更新，且更新完成後會自動刪除舊版圖資以節省空間。",
                "When enabled, updates of any size download automatically on launch and older map packs are automatically removed after activation.",
                "自動更新を有効にするとサイズ制限なく起動時に自動更新され、完了後に古い地図データは自動削除されます。"
            ))
        }
    }
}
