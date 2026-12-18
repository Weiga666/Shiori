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
    @State private var showingFeedURLConfig = false
    @State private var statusMessage: String?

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
                        HStack {
                            Label(info.mapVersion, systemImage: "checkmark.seal.fill")
                                .font(.headline)
                                .foregroundStyle(.green)
                            Spacer()
                            Text("RCU Live")
                                .font(.caption2.bold())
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
                                statusMessage = theme.tr("已匯入：\(fileURL.lastPathComponent)", "Imported: \(fileURL.lastPathComponent)")
                            }
                        } label: {
                            HStack {
                                Image(systemName: "tray.and.arrow.down.fill")
                                    .foregroundStyle(.green)
                                Text(fileURL.lastPathComponent)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                                Spacer()
                                Text(theme.tr("匯入", "Import", "読込"))
                                    .font(.caption.bold())
                                    .foregroundStyle(.green)
                            }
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
                    Text(msg)
                        .font(.caption.bold())
                        .foregroundStyle(.green)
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
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr("測速執法覆寫", "Alerts Override", "オービス上書き"))
                                    .font(.subheadline.bold())
                                Text(ov)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(theme.tr("還原預設", "Reset", "戻す"), role: .destructive) {
                                Task { await vault.clearAlertsOverride() }
                            }
                            .font(.caption.bold())
                        }
                    }
                    if let ov = vault.activeJunctionsOverrideFile {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr("路口圖包覆寫", "Junctions Override", "交差点図上書き"))
                                    .font(.subheadline.bold())
                                Text(ov)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(theme.tr("還原預設", "Reset", "戻す"), role: .destructive) {
                                Task { await vault.clearJunctionsOverride() }
                            }
                            .font(.caption.bold())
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
                                Text("\(ByteCountFormatter.string(fromByteCount: Int64(rel.totalSizeBytes), countStyle: .file))\(rel.builtAt.isEmpty ? "" : " • \(rel.builtAt.prefix(10))")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !isActive {
                                Button(theme.tr("切換", "Use", "切替")) {
                                    Task { await vault.switchActiveRelease(to: rel.version) }
                                }
                                .font(.caption.bold())
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if !isActive {
                                Button(role: .destructive) {
                                    Task { await vault.deleteRelease(version: rel.version) }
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
        .containerBackground(.background, for: .navigation)
        .navigationTitle(theme.tr("圖資版本管理", "Map Versions", "地図バージョン管理"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            vault.refreshCatalog()
        }
        .sheet(isPresented: $showingMapImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item, .data, .zip]) { url in
                showingMapImporter = false
                Task { await vault.importFile(from: url) }
            } onCancel: {
                showingMapImporter = false
            }
            #endif
        }
        .sheet(isPresented: $showingAlertsImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item, .data]) { url in
                showingAlertsImporter = false
                Task { await vault.importAlertsPatch(from: url) }
            } onCancel: {
                showingAlertsImporter = false
            }
            #endif
        }
        .sheet(isPresented: $showingJunctionsImporter) {
            #if canImport(UIKit)
            SHDocumentPickerSheet(contentTypes: [.item, .data]) { url in
                showingJunctionsImporter = false
                Task { await vault.importJunctionPack(from: url) }
            } onCancel: {
                showingJunctionsImporter = false
            }
            #endif
        }
    }

    @ViewBuilder
    private var onlineDirectUpdateSection: some View {
        Section {
            switch vault.onlineUpdateState {
            case .idle:
                Button {
                    Task { await vault.checkForOnlineMapUpdate(silent: false) }
                } label: {
                    Label(
                        theme.tr("檢查線上圖資更新", "Check for Online Map Updates", "オンライン地図更新を確認"),
                        systemImage: "arrow.triangle.2.circlepath.circle.fill"
                    )
                    .font(.subheadline.bold())
                    .foregroundStyle(theme.routeGlowColor)
                }

            case .checking:
                HStack(spacing: 10) {
                    ProgressView()
                    Text(theme.tr("正在比對遠端圖資模組清單...", "Checking remote map modules...", "リモート地図モジュールを確認中..."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

            case .upToDate(let ver):
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(theme.tr("目前已是最新圖資", "Map Is Up to Date", "地図は最新です"))
                            .font(.subheadline.bold())
                        Text(ver)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(theme.tr("重新檢查", "Recheck", "再確認")) {
                        Task { await vault.checkForOnlineMapUpdate(silent: false) }
                    }
                    .font(.caption.bold())
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

            case .available(let plan):
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(
                            plan.isInitialInstall
                                ? theme.tr("線上直接安裝：\(plan.targetVersion)", "Install Online: \(plan.targetVersion)", "オンライン導入：\(plan.targetVersion)")
                                : theme.tr("發現新圖資：\(plan.targetVersion)", "Update Available: \(plan.targetVersion)", "新しい地図：\(plan.targetVersion)"),
                            systemImage: "icloud.and.arrow.down.fill"
                        )
                        .font(.subheadline.bold())
                        .foregroundStyle(.blue)
                        Spacer()
                    }

                    if let notes = plan.releaseNotes, !notes.isEmpty {
                        Text(notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(plan.modulesToDownload) { mod in
                            HStack {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.blue)
                                Text(mod.displayNameZh)
                                    .font(.caption)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(mod.sizeBytes), countStyle: .file))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(8)
                    .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    if !plan.modulesReused.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.shield.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                            Text(theme.tr(
                                "已略過 \(plan.modulesReused.count) 個未變動模組，省去 \(ByteCountFormatter.string(fromByteCount: Int64(plan.savedBytes), countStyle: .file)) 下載流量",
                                "Skipping \(plan.modulesReused.count) unchanged modules (saving \(ByteCountFormatter.string(fromByteCount: Int64(plan.savedBytes), countStyle: .file)))",
                                "変更なし \(plan.modulesReused.count) モジュールを省略（\(ByteCountFormatter.string(fromByteCount: Int64(plan.savedBytes), countStyle: .file)) 節約）"
                            ))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.green)
                        }
                    }

                    HStack(spacing: 10) {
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
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            Task { await vault.checkForOnlineMapUpdate(silent: false) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 4)

            case .downloading(let progress, let currentModule, let dlBytes, let totalBytes):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(theme.tr("正在下載：\(currentModule)", "Downloading: \(currentModule)", "ダウンロード中：\(currentModule)"))
                            .font(.caption.bold())
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(.blue)
                    }
                    ProgressView(value: progress)
                    HStack {
                        Text("\(ByteCountFormatter.string(fromByteCount: dlBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(theme.tr("取消", "Cancel", "キャンセル"), role: .destructive) {
                            vault.cancelOnlineUpdate()
                        }
                        .font(.caption.bold())
                    }
                }
                .padding(.vertical, 4)

            case .installing(let detail):
                HStack(spacing: 10) {
                    ProgressView()
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

            case .failed(let msg):
                VStack(alignment: .leading, spacing: 8) {
                    Text(msg)
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                    Button {
                        Task { await vault.checkForOnlineMapUpdate(silent: false) }
                    } label: {
                        Label(theme.tr("重新檢查更新", "Retry Check", "再試行"), systemImage: "arrow.clockwise")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 2)
            }

            DisclosureGroup(
                isExpanded: $showingFeedURLConfig,
                content: {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField(
                            "https://.../manifest.json",
                            text: Binding(
                                get: { vault.mapUpdateFeedURLString },
                                set: { vault.mapUpdateFeedURLString = $0 }
                            )
                        )
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)

                        HStack {
                            Button(theme.tr("還原預設來源", "Reset Default", "デフォルトに戻す")) {
                                vault.resetUpdateFeedURLToDefault()
                            }
                            .font(.caption)
                            Spacer()
                            Button(theme.tr("測試此來源", "Check Now", "接続確認")) {
                                Task { await vault.checkForOnlineMapUpdate(silent: false) }
                            }
                            .font(.caption.bold())
                        }
                    }
                    .padding(.vertical, 4)
                },
                label: {
                    Label(
                        theme.tr("更新來源網址（預設 GitHub Releases）", "Update Feed URL (Default: GitHub)", "更新ソースURL設定"),
                        systemImage: "link"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            )
        } header: {
            Text(theme.tr("線上差異直連更新（免手動抓整包）", "Direct Online Delta Update", "オンライン差分ダイレクト更新"))
        } footer: {
            Text(theme.tr(
                "App 會自動比對各模組 SHA-256，只下載有變動的檔案（例如僅更新底圖或測速），未變動的門牌與路網直接沿用本機零空間複本，完成後即時熱切換免重開。",
                "Shiori compares per-module SHA-256 hashes and downloads ONLY changed modules, reusing unchanged local files via zero-copy cloning and hot-swapping live.",
                "モジュールごとのSHA-256を比較し、変更されたファイルのみをダウンロードして即時適用します。"
            ))
        }
    }
}
