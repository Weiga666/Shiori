import SwiftUI
import CoreLocation
import ShioriMapCoreSwift

/// Developer Debug Console (triggered by long-pressing the Settings gear button;
/// long-press Settings again to exit Developer Mode and snap back to real hardware GPS).
public struct DeveloperDebugSheetView: View {
    @Bindable public var nav: NavSessionController
    public let theme: ThemeManager
    public var onPickOriginOnMap: () -> Void
    public var onExitAndRestoreRealGPS: () -> Void

    @Environment(\.dismiss) private var dismiss

    private struct FieldTestPreset: Identifiable {
        let id = UUID()
        let titleZh: String
        let titleEn: String
        let subtitleZh: String
        let subtitleEn: String
        let coordinate: CLLocationCoordinate2D
        let headingDeg: Double
    }

    private static let taiwanPresets: [FieldTestPreset] = [
        FieldTestPreset(
            titleZh: "秀朗橋往新店快速道路入口",
            titleEn: "Xiulang Bridge → Xindian Expressway",
            subtitleZh: "驗證匝道進入（靠右上匝道）與快慢分流",
            subtitleEn: "Verify ramp entry & fast/slow lane split",
            coordinate: CLLocationCoordinate2D(latitude: 24.9892, longitude: 121.5280),
            headingDeg: 120.0
        ),
        FieldTestPreset(
            titleZh: "辛亥隧道區間測速起點前",
            titleEn: "Xinhai Tunnel Avg-Speed Zone",
            subtitleZh: "驗證區間測速起終點語音與區間均速計時",
            subtitleEn: "Verify section speed start/end voice & average timer",
            coordinate: CLLocationCoordinate2D(latitude: 25.0124, longitude: 121.5562),
            headingDeg: 175.0
        ),
        FieldTestPreset(
            titleZh: "建國高架 × 仁愛路重疊段",
            titleEn: "Jianguo Viaduct × Ren'ai Rd. Overlap",
            subtitleZh: "驗證高架／平面圖層切換與測速隔離",
            subtitleEn: "Verify viaduct/surface switching & camera isolation",
            coordinate: CLLocationCoordinate2D(latitude: 25.0377, longitude: 121.5376),
            headingDeg: 180.0
        ),
        FieldTestPreset(
            titleZh: "忠孝東路四段多號誌路段",
            titleEn: "Zhongxiao E. Rd. Sec. 4 Multi-Signal",
            subtitleZh: "驗證雙號誌／號誌後轉向與車道語音",
            subtitleEn: "Verify multi-signal turns & lane voice guidance",
            coordinate: CLLocationCoordinate2D(latitude: 25.0416, longitude: 121.5435),
            headingDeg: 90.0
        ),
        FieldTestPreset(
            titleZh: "台北橋往三重入口",
            titleEn: "Taipei Bridge → Sanchong Entry",
            subtitleZh: "驗證白牌機車專用道 vs 汽車／重機主橋",
            subtitleEn: "Verify scooter bridge lane vs car/big-bike main deck",
            coordinate: CLLocationCoordinate2D(latitude: 25.0630, longitude: 121.5112),
            headingDeg: 270.0
        ),
        FieldTestPreset(
            titleZh: "仁愛圓環",
            titleEn: "Ren'ai Traffic Circle",
            subtitleZh: "驗證圓環導航與敦化南路快慢車道",
            subtitleEn: "Verify roundabout exits & Dunhua S. Rd. lanes",
            coordinate: CLLocationCoordinate2D(latitude: 25.0377, longitude: 121.5491),
            headingDeg: 90.0
        )
    ]

    @State private var searchQuery: String = ""
    @State private var addressResults: [SHAddressItem] = []
    @State private var poiResults: [SHPoiItem] = []
    @State private var coordOrLinkInput: String = ""
    @State private var statusBanner: String?
    @State private var statusIsError: Bool = false
    @State private var isSearchingPlaces: Bool = false
    @FocusState private var isInputFocused: Bool

    public init(
        nav: NavSessionController,
        theme: ThemeManager,
        onPickOriginOnMap: @escaping () -> Void,
        onExitAndRestoreRealGPS: @escaping () -> Void
    ) {
        self.nav = nav
        self.theme = theme
        self.onPickOriginOnMap = onPickOriginOnMap
        self.onExitAndRestoreRealGPS = onExitAndRestoreRealGPS
    }

    public var body: some View {
        let snap = nav.voiceEngineDebugSnapshot

        NavigationStack {
            Form {
                // 1. Virtual Origin Control
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Label(theme.tr("目前虛擬起點", "Virtual Origin"), systemImage: "location.viewfinder")
                                .font(.subheadline.bold())
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 4)
                            Text(nav.developerVirtualOriginLabel.isEmpty ? theme.tr("目前位置", "Current Location") : nav.developerVirtualOriginLabel)
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Text(String(format: "%.6f, %.6f  •  %@ %@", nav.currentCoordinate.latitude, nav.currentCoordinate.longitude, snap.roadName, SHAppLocalizer.laneLabel(snap.laneLabel, lang: theme.appLanguage)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        onPickOriginOnMap()
                    } label: {
                        Label(theme.tr("返回地圖長按指定新起點", "Long-Press Map to Pick Origin"), systemImage: "mappin.and.ellipse")
                            .font(.subheadline.bold())
                            .foregroundStyle(.orange)
                    }

                    HStack(spacing: 8) {
                        TextField(theme.tr("輸入 lat, lon 或貼上 Google Maps 連結", "Enter lat, lon or Google Maps link"), text: $coordOrLinkInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .focused($isInputFocused)
                            .font(.caption)
                            .onSubmit {
                                isInputFocused = false
                                Task { await applyCoordinateOrLinkInput() }
                            }
                        Button(theme.tr("傳送", "Jump")) {
                            isInputFocused = false
                            Task { await applyCoordinateOrLinkInput() }
                        }
                        .lineLimit(1)
                        .fixedSize()
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .font(.caption.bold())
                        .disabled(coordOrLinkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let msg = statusBanner {
                        HStack(spacing: 8) {
                            Image(systemName: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(statusIsError ? Color.red : Color.green)
                            Text(msg)
                                .font(.caption.bold())
                                .foregroundStyle(statusIsError ? Color.red : Color.green)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                statusBanner = nil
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
                        theme.tr("虛擬起點", "Virtual Origin", "仮想出発地"),
                        infoMessage: theme.tr(
                            "設定虛擬起點後關閉面板，所有導航、巡航與搜尋皆會以該點執行。再次長按主畫面「設定鍵」即可立即退出並回到真實 GPS 定位點。",
                            "Close this sheet after setting a virtual origin to search, route, or simulate from there. Long-press Settings again to exit and return to real GPS.",
                            "仮想出発地を設定してパネルを閉じると、全ナビ・検索がその地点から動作します。設定ボタン再長押しで実GPSへ復帰します。"
                        ),
                        accessibilityHintLabel: theme.tr("說明", "Info", "説明")
                    )
                }

                // 2. Offline Search to Set Origin
                Section(theme.tr("搜尋起點", "Search Origin", "出発地を検索")) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(theme.tr("輸入地址或地標（如：台北車站、信義路五段7號）", "Search Taiwan address or landmark"), text: $searchQuery)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($isInputFocused)
                            .onSubmit {
                                isInputFocused = false
                            }
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                                addressResults = []
                                poiResults = []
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

                    if isSearchingPlaces && addressResults.isEmpty && poiResults.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(theme.tr("離線搜尋中...", "Searching offline...", "オフライン検索中..."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && addressResults.isEmpty && poiResults.isEmpty {
                        Text(theme.tr("找不到符合的地址或地標", "No matching address or place found", "一致する住所や場所がありません"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(addressResults.prefix(5)) { item in
                        Button {
                            Task {
                                await nav.setDeveloperVirtualOrigin(item.coordinate, label: item.fullAddress)
                                statusIsError = false
                                statusBanner = theme.tr(
                                    "起點已設為：\(item.fullAddress)",
                                    "Origin set to: \(item.fullAddress)",
                                    "出発地を設定：\(item.fullAddress)"
                                )
                                searchQuery = ""
                                addressResults = []
                                poiResults = []
                                isInputFocused = false
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.fullAddress)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                Text(String(format: "%.5f, %.5f", item.coordinate.latitude, item.coordinate.longitude))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    ForEach(poiResults.prefix(5)) { poi in
                        Button {
                            Task {
                                await nav.setDeveloperVirtualOrigin(poi.coordinate, label: poi.name)
                                statusIsError = false
                                statusBanner = theme.tr(
                                    "起點已設為：\(poi.name)",
                                    "Origin set to: \(poi.name)",
                                    "出発地を設定：\(poi.name)"
                                )
                                searchQuery = ""
                                addressResults = []
                                poiResults = []
                                isInputFocused = false
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(poi.name)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.primary)
                                if !poi.address.isEmpty {
                                    Text(poi.address)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                // 3. Taiwan Field-Test Quick Presets
                Section(theme.tr("台灣實測熱點", "Field-Test Presets", "テスト地点")) {
                    ForEach(Self.taiwanPresets) { preset in
                        let presetTitle = theme.tr(preset.titleZh, preset.titleEn)
                        let presetSub = theme.tr(preset.subtitleZh, preset.subtitleEn)
                        Button {
                            Task {
                                await nav.setDeveloperVirtualOrigin(
                                    preset.coordinate,
                                    label: presetTitle,
                                    headingDegrees: preset.headingDeg
                                )
                                statusIsError = false
                                statusBanner = theme.tr(
                                    "已傳送至：\(presetTitle)",
                                    "Jumped to: \(presetTitle)",
                                    "移動完了：\(presetTitle)"
                                )
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(presetTitle)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.primary)
                                Text(presetSub)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                // 4. Virtual Heading, Speed & Free-Drive Cruise
                Section(theme.tr("方向與模擬車速", "Heading & Speed", "方位・模擬速度")) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(theme.tr("車頭方位角", "Heading"))
                            Spacer()
                            Text("\(Int(nav.developerMockHeadingDeg.rounded()))°")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { nav.developerMockHeadingDeg },
                                set: { nav.applyDeveloperMockKinematics(headingDegrees: $0, speedKmh: nav.developerMockSpeedKmh) }
                            ),
                            in: 0...359,
                            step: 5
                        )
                        HStack(spacing: 8) {
                            ForEach([
                                (theme.tr("北 0°", "N 0°"), 0.0),
                                (theme.tr("東 90°", "E 90°"), 90.0),
                                (theme.tr("南 180°", "S 180°"), 180.0),
                                (theme.tr("西 270°", "W 270°"), 270.0)
                            ], id: \.0) { label, deg in
                                Button(label) {
                                    nav.applyDeveloperMockKinematics(headingDegrees: deg, speedKmh: nav.developerMockSpeedKmh)
                                }
                                .buttonStyle(.bordered)
                                .font(.caption2.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(theme.tr("虛擬車速", "Mock Speed"))
                            Spacer()
                            Text("\(Int(nav.developerMockSpeedKmh.rounded())) km/h")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { nav.developerMockSpeedKmh },
                                set: { nav.applyDeveloperMockKinematics(headingDegrees: nav.developerMockHeadingDeg, speedKmh: $0) }
                            ),
                            in: 0...120,
                            step: 5
                        )
                        HStack(spacing: 8) {
                            ForEach([0.0, 40.0, 60.0, 85.0, 100.0], id: \.self) { spd in
                                Button("\(Int(spd))") {
                                    nav.applyDeveloperMockKinematics(headingDegrees: nav.developerMockHeadingDeg, speedKmh: spd)
                                }
                                .buttonStyle(.bordered)
                                .font(.caption2.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { nav.isDeveloperAutoDriving },
                        set: { nav.setDeveloperAutoDriving($0) }
                    )) {
                        Label(theme.tr("巡航自由行駛（無路線沿道路前進）", "Free-Drive Cruise Auto-Move"), systemImage: "car.side.arrowtriangle.up")
                    }

                    // Bug #93 (v1.0.27): Dedicated Simulation Navigation Speed (km/h) & Multiplier controls (always accessible!)
                    VStack(alignment: .leading, spacing: 8) {
                        SHInfoToggleRow(
                            theme.tr("模擬自訂車速", "Custom Sim Speed", "模擬速度を指定"),
                            systemImage: "speedometer",
                            isOn: Binding(
                                get: { nav.simulationUseCustomSpeed },
                                set: { nav.setSimulationCustomSpeed(enabled: $0) }
                            ),
                            infoMessage: theme.tr(
                                "關閉時自動依道路速限行駛（市區約 48 km/h、高架／快速約 85 km/h）；開啟後可自由設定 10–140 km/h 實測測速與超速提醒。",
                                "When off, simulation follows road speed limits (~48 km/h city, ~85 km/h expressway). Enable to test 10–140 km/h speed & camera alerts.",
                                "オフ時は道路制限速度に従います。オンにすると10–140 km/hで自由にテストできます。"
                            ),
                            accessibilityHintLabel: theme.tr("說明", "Info", "説明")
                        )

                        if nav.simulationUseCustomSpeed {
                            HStack {
                                Text(theme.tr("模擬目標車速", "Target Sim Speed", "目標速度"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(nav.simulationCustomSpeedKmh.rounded())) km/h")
                                    .font(.subheadline.bold().monospacedDigit())
                                    .foregroundStyle(theme.routeGlowColor)
                            }
                            Slider(
                                value: Binding(
                                    get: { nav.simulationCustomSpeedKmh },
                                    set: { nav.setSimulationCustomSpeed(enabled: true, kmh: $0) }
                                ),
                                in: 10...140,
                                step: 5
                            )
                            ScrollView(.horizontal) {
                                HStack(spacing: 6) {
                                    ForEach([30.0, 50.0, 70.0, 90.0, 110.0, 130.0], id: \.self) { spd in
                                        Button("\(Int(spd))") {
                                            nav.setSimulationCustomSpeed(enabled: true, kmh: spd)
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(Swift.abs(nav.simulationCustomSpeedKmh - spd) < 2.5 ? .orange : nil)
                                        .font(.caption2.bold())
                                    }
                                }
                            }
                            .scrollIndicators(.hidden)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(theme.tr("模擬導航時間倍速", "Simulation Speed Multiplier"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker(theme.tr("模擬導航倍速", "Sim Multiplier"), selection: Binding(
                                get: { nav.simulationSpeedMultiplier },
                                set: { nav.setSimulationSpeedMultiplier($0) }
                            )) {
                                Text("0.5x").tag(0.5)
                                Text("1x").tag(1.0)
                                Text("2x").tag(2.0)
                                Text("3x").tag(3.0)
                            }
                            .pickerStyle(.segmented)
                        }
                    }
                }

                // 5. Live Telemetry & Voice State-Machine Diagnostics
                Section(theme.tr("即時遙測與語音診斷", "Live Telemetry & Voice FSM", "計測・音声診断")) {
                    LabeledContent(theme.tr("路網匹配 Link", "Snapped Link")) {
                        Text(snap.snappedLinkID.map { "#\($0)" } ?? theme.tr("無匹配", "None"))
                            .monospacedDigit()
                    }
                    LabeledContent(theme.tr("道路與圖層", "Road & Layer")) {
                        Text("\(snap.roadName.isEmpty ? "-" : snap.roadName) • \(snap.isElevated ? theme.tr("高架", "Elev") : theme.tr("平面", "Surf")) • \(theme.tr("限速", "Lim")) \(snap.speedLimitKmh)")
                            .font(.caption)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent(theme.tr("語音狀態機", "Voice FSM")) {
                        Text("\(snap.stateLabel) (\(snap.activeStepIndex)/\(snap.totalEffectiveSteps))")
                            .font(.caption.monospacedDigit())
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(theme.tr(
                            "動態門檻 (EMA \(Int(snap.smoothedSpeedKmh.rounded())) km/h)",
                            "Thresholds (EMA \(Int(snap.smoothedSpeedKmh.rounded())) km/h)",
                            "動的閾値 (EMA \(Int(snap.smoothedSpeedKmh.rounded())) km/h)"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Text("C \(Int(snap.dCloseMeters))m / P2 \(Int(snap.dPreMeters))m / P4 \(Int(snap.dPostP4MinMeters))m / P3 \(Int(snap.dPreviewMeters))m")
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(theme.tr("最後播報紀錄", "Last Spoken Prompt"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(snap.lastVoiceSummary)
                            .font(.caption.bold())
                            .foregroundStyle(theme.routeGlowColor)
                    }

                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach([
                                SHDeveloperVoiceTestKind.p3Preview,
                                .p2PreManeuver,
                                .s10Preempt,
                                .p1Arrival,
                                .sectionSpeed
                            ], id: \.rawValue) { kind in
                                Button(kind.rawValue) {
                                    nav.triggerDeveloperVoiceTest(kind)
                                }
                                .buttonStyle(.bordered)
                                .font(.caption.bold())
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.hidden)
                }

                // 6. Exit Developer Mode
                Section {
                    Button(role: .destructive) {
                        onExitAndRestoreRealGPS()
                    } label: {
                        Label(theme.tr("退出開發者調試並回到真實 GPS 定位點", "Exit Debug Mode & Restore Real GPS"), systemImage: "location.fill")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget, alignment: .center)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle(theme.tr("開發者調試模式", "Developer Debug"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("完成", "Done", "完了")) { dismiss() }
                        .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(theme.tr("完成", "Done", "完了")) {
                        isInputFocused = false
                    }
                    .fontWeight(.semibold)
                }
            }
            .task(id: searchQuery) {
                let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !q.isEmpty else {
                    isSearchingPlaces = false
                    addressResults = []
                    poiResults = []
                    return
                }
                isSearchingPlaces = true
                defer { isSearchingPlaces = false }
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                let addrs = await ShioriMapEngine.shared.searchAddress(q, limit: 8)
                let pois = await ShioriMapEngine.shared.searchPoi(
                    keyword: q,
                    near: nav.currentCoordinate,
                    radiusMeters: 80_000,
                    limit: 8
                )
                guard !Task.isCancelled else { return }
                addressResults = addrs
                poiResults = pois
            }
        }
    }

    private func applyCoordinateOrLinkInput() async {
        let raw = coordOrLinkInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        // 1. Direct "lat, lon" parsing
        let parts = raw
            .replacingOccurrences(of: "，", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if parts.count == 2,
           let lat = Double(parts[0]),
           let lon = Double(parts[1]),
           lat >= -90, lat <= 90, lon >= -180, lon <= 180 {
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            let coordLabel = theme.tr(
                String(format: "座標 (%.4f, %.4f)", lat, lon),
                String(format: "Coords (%.4f, %.4f)", lat, lon),
                String(format: "座標 (%.4f, %.4f)", lat, lon)
            )
            await nav.setDeveloperVirtualOrigin(coord, label: coordLabel)
            statusIsError = false
            statusBanner = theme.tr(
                "已傳送至座標 (\(lat), \(lon))",
                "Jumped to (\(lat), \(lon))",
                "座標へ移動 (\(lat), \(lon))"
            )
            coordOrLinkInput = ""
            return
        }

        // 2. Google Maps shared link fallback
        if let resolved = await GoogleMapsLinkParser.resolveSharedInput(raw) {
            await nav.setDeveloperVirtualOrigin(resolved.coordinate, label: resolved.title)
            statusIsError = false
            statusBanner = theme.tr(
                "已解析連結並設為起點：\(resolved.title)",
                "Link resolved as origin: \(resolved.title)",
                "リンクを出発地に設定：\(resolved.title)"
            )
            coordOrLinkInput = ""
            return
        }

        statusIsError = true
        statusBanner = theme.tr(
            "無法解析座標或連結，請輸入如 25.0339, 121.5644",
            "Unable to parse coordinates or link (e.g. 25.0339, 121.5644)"
        )
    }
}
