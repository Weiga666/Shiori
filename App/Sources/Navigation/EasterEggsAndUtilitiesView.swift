import SwiftUI
import CoreLocation
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

// MARK: - Persisted Parked Vehicle Store (Easter Egg #2)

public struct SHParkedVehicleRecord: Codable, Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double
    public let savedAt: Date
    public let roadName: String
    public let detailAddress: String
    public var note: String

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

@MainActor
@Observable
public final class SHParkedVehicleStore {
    public private(set) var record: SHParkedVehicleRecord?

    private static let storageKey = "shiori.easteregg.parkedVehicle.v1"

    public init() {
        load()
    }

    public func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode(SHParkedVehicleRecord.self, from: data) else {
            record = nil
            return
        }
        record = decoded
    }

    public func saveSpot(
        coordinate: CLLocationCoordinate2D,
        roadName: String,
        detailAddress: String,
        note: String
    ) {
        let rec = SHParkedVehicleRecord(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            savedAt: Date(),
            roadName: roadName,
            detailAddress: detailAddress,
            note: note
        )
        record = rec
        persist()
    }

    public func updateNote(_ note: String) {
        guard var current = record else { return }
        current.note = note
        record = current
        persist()
    }

    public func clear() {
        record = nil
        UserDefaults.standard.removeObject(forKey: Self.storageKey)
    }

    private func persist() {
        guard let record, let data = try? JSONEncoder().encode(record) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

// MARK: - Easter Egg #1: Night Windshield HUD Mirror Projection Mode

/// Full-screen pure OLED black, vertically mirrored Windshield HUD projection (`Req #66`).
/// Trigger: Long-press the right-side Speedometer cluster in the top banner.
public struct WindshieldHudMirrorView: View {
    public let nav: NavSessionController
    public let theme: ThemeManager
    public var onDismiss: () -> Void

    @State private var isMirrored: Bool = true
    @State private var isRotated180: Bool = false
    @State private var showControls: Bool = true
    @State private var hideControlsTask: Task<Void, Never>?

    public init(nav: NavSessionController, theme: ThemeManager, onDismiss: @escaping () -> Void) {
        self.nav = nav
        self.theme = theme
        self.onDismiss = onDismiss
    }

    private var effectiveSpeedLimit: Int {
        nav.displaySpeedLimitKmh
    }

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public var body: some View {
        let roundedSpeed = Int(nav.currentSpeedKmh.rounded())
        let limit = effectiveSpeedLimit
        let tol = theme.overspeedToleranceKmh
        let isOverGrace = theme.enableOverspeedWarning && limit > 0 && roundedSpeed > (limit + tol)
        let isWithinGrace = theme.enableOverspeedWarning && limit > 0 && roundedSpeed > limit && !isOverGrace
        let speedColor: Color = isOverGrace ? .red : (isWithinGrace ? .yellow : Color(hex: "#38BDF8"))
        let activeStep: SHRouteStep? = {
            guard nav.driveMode == .activeNavigation,
                  let route = nav.activeRoute,
                  nav.currentStepIndex < route.steps.count else { return nil }
            return route.steps[nav.currentStepIndex]
        }()

        GeometryReader { geo in
            let isLandscape = SHLayout.isLandscape(
                viewport: geo.size,
                verticalSizeClass: verticalSizeClass,
                horizontalSizeClass: horizontalSizeClass
            )
            let hudFontScale = min(1.16, max(0.88, theme.effectiveFontScale))
            let landscapeSpeedFont = min(126 * hudFontScale, max(76, geo.size.width * 0.145))
            let landscapeLimitSize = min(84 * hudFontScale, max(60, geo.size.width * 0.095))
            let landscapeLimitFont = min(36 * hudFontScale, max(24, landscapeLimitSize * 0.43))
            ZStack {
                Color.black
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showControls.toggle()
                        }
                        if showControls {
                            scheduleHideControls()
                        }
                    }
                    .accessibilityLabel(
                        showControls
                            ? theme.tr("隱藏操作列", "Hide controls", "操作バーを隠す")
                            : theme.tr("顯示操作列", "Show controls", "操作バーを表示")
                    )
                    .accessibilityAddTraits(.isButton)

                // Vertically mirrored projection canvas:
                // When the phone lies flat on the dashboard facing UP toward the ~45° windshield,
                // optical reflection preserves Left/Right (X) and inverts Top/Bottom (Y), so
                // pre-mirroring uses `y: -1.0` (with optional 180° flip for cable-toward-windshield placement).
                Group {
                    if isLandscape {
                        HStack(alignment: .center, spacing: 34) {
                            if activeStep != nil || nav.approachingCameras.first != nil || !nav.currentRoadName.isEmpty {
                                VStack(alignment: .leading, spacing: 16) {
                                    if let step = activeStep {
                                        HStack(spacing: 16) {
                                            Image(systemName: step.maneuver.sfSymbolName)
                                                .font(.system(size: 62 * hudFontScale, weight: .bold))
                                                .foregroundStyle(Color(hex: "#22D3EE"))

                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(NavigationHUDView.formatDistance(nav.distanceToNextManeuverMeters))
                                                    .font(.system(size: 46 * hudFontScale, weight: .black, design: .rounded).monospacedDigit())
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                    .minimumScaleFactor(0.70)
                                                Text(step.roadName.isEmpty ? theme.tr("繼續行駛", "Continue", "直進") : step.roadName)
                                                    .font(.system(size: 22 * hudFontScale, weight: .bold))
                                                    .foregroundStyle(Color.white.opacity(0.85))
                                                    .lineLimit(1)
                                                    .minimumScaleFactor(0.70)
                                            }
                                        }
                                    }

                                    if let cam = nav.approachingCameras.first {
                                        HStack(spacing: 10) {
                                            Image(systemName: "camera.metering.spot")
                                                .font(.title3.bold())
                                                .foregroundStyle(.yellow)
                                            Text("\(cam.localizedTypeLabel(theme.appLanguage))  \(max(10, Int((cam.distanceMeters / 10.0).rounded() * 10)))m")
                                                .font(.title3.weight(.heavy).monospacedDigit())
                                                .foregroundStyle(.yellow)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .overlay(
                                            Capsule().strokeBorder(Color.yellow.opacity(0.85), lineWidth: 2)
                                        )
                                    } else if !nav.currentRoadName.isEmpty {
                                        Text(nav.currentRoadName)
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(Color.white.opacity(0.68))
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            HStack(alignment: .center, spacing: 20) {
                                VStack(spacing: 0) {
                                    Text("\(roundedSpeed)")
                                        .font(.system(size: landscapeSpeedFont, weight: .black, design: .rounded).monospacedDigit())
                                        .foregroundStyle(speedColor)
                                        .minimumScaleFactor(0.60)
                                        .lineLimit(1)
                                    Text("KM/H")
                                        .font(.title3.weight(.heavy))
                                        .foregroundStyle(speedColor.opacity(0.75))
                                }

                                if limit > 0 {
                                    Text("\(limit)")
                                        .font(.system(size: landscapeLimitFont, weight: .black, design: .rounded))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                        .frame(width: landscapeLimitSize, height: landscapeLimitSize)
                                        .overlay(Circle().strokeBorder(Color.red, lineWidth: 7))
                                }
                            }
                            .fixedSize()
                        }
                        .padding(.horizontal, 36)
                        .padding(.vertical, 20)
                    } else {
                        VStack(spacing: 24) {
                            if let step = activeStep {
                                HStack(spacing: 18) {
                                    Image(systemName: step.maneuver.sfSymbolName)
                                        .font(.system(size: 54 * hudFontScale, weight: .bold))
                                        .foregroundStyle(Color(hex: "#22D3EE"))

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(NavigationHUDView.formatDistance(nav.distanceToNextManeuverMeters))
                                            .font(.system(size: 42 * hudFontScale, weight: .black, design: .rounded).monospacedDigit())
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.72)
                                        Text(step.roadName.isEmpty ? theme.tr("繼續行駛", "Continue", "直進") : step.roadName)
                                            .font(.system(size: 22 * hudFontScale, weight: .bold))
                                            .foregroundStyle(Color.white.opacity(0.85))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.72)
                                    }
                                }
                                .padding(.horizontal, 24)
                            }

                            HStack(alignment: .center, spacing: 26) {
                                VStack(spacing: 2) {
                                    Text("\(roundedSpeed)")
                                        .font(.system(size: 118 * hudFontScale, weight: .black, design: .rounded).monospacedDigit())
                                        .foregroundStyle(speedColor)
                                        .minimumScaleFactor(0.60)
                                        .lineLimit(1)
                                    Text("KM/H")
                                        .font(.title3.weight(.heavy))
                                        .foregroundStyle(speedColor.opacity(0.75))
                                }

                                if limit > 0 {
                                    Text("\(limit)")
                                        .font(.system(size: 36 * hudFontScale, weight: .black, design: .rounded))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                        .frame(width: 82 * hudFontScale, height: 82 * hudFontScale)
                                        .overlay(Circle().strokeBorder(Color.red, lineWidth: 7))
                                }
                            }

                            if let cam = nav.approachingCameras.first {
                                HStack(spacing: 12) {
                                    Image(systemName: "camera.metering.spot")
                                        .font(.title2.bold())
                                        .foregroundStyle(.yellow)
                                    Text("\(cam.localizedTypeLabel(theme.appLanguage))  \(max(10, Int((cam.distanceMeters / 10.0).rounded() * 10)))m")
                                        .font(.title2.weight(.heavy).monospacedDigit())
                                        .foregroundStyle(.yellow)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .overlay(
                                    Capsule().strokeBorder(Color.yellow.opacity(0.85), lineWidth: 2)
                                )
                            } else if !nav.currentRoadName.isEmpty {
                                Text(nav.currentRoadName)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(Color.white.opacity(0.68))
                                    .lineLimit(1)
                            }
                        }
                        .padding(24)
                    }
                }
                .scaleEffect(x: 1.0, y: isMirrored ? -1.0 : 1.0)
                .rotationEffect(.degrees(isRotated180 ? 180.0 : 0.0))
                .allowsHitTesting(false)

                // Non-mirrored subtle control strip (auto-fades after 5 seconds so windshield reflection stays pure)
                if showControls {
                    VStack {
                        HStack {
                            Text(isMirrored
                                ? theme.tr("擋風玻璃鏡像投影中（平放儀表板）", "Windshield Mirror HUD (place flat on dash)", "フロントガラス鏡像投影中（ダッシュボード平置き）")
                                : theme.tr("純黑夜間大字模式（未鏡像）", "Pure OLED Night Mode (unmirrored)", "純黒OLED夜間大文字モード（反転なし）"))
                                .font(.caption.bold())
                                .foregroundStyle(Color.white.opacity(0.72))
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.12), in: Capsule())
                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, isLandscape ? 10 : 14)

                        Spacer()

                        let mirrorBtn = Button {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                isMirrored.toggle()
                            }
                            scheduleHideControls()
                        } label: {
                            Label(
                                isMirrored
                                    ? theme.tr("切換正向", "Unmirror", "通常表示")
                                    : theme.tr("切換鏡像", "Mirror", "鏡像表示"),
                                systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down.fill"
                            )
                                .font(.subheadline.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .padding(.horizontal, isLandscape ? 14 : 11)
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .background(Color.white.opacity(0.18), in: Capsule())
                                .foregroundStyle(.white)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isMirrored
                            ? theme.tr("切換為正向顯示", "Switch to unmirrored display", "通常表示に切り替え")
                            : theme.tr("切換為擋風玻璃鏡像顯示", "Switch to windshield mirror display", "鏡像表示に切り替え"))

                        let flipBtn = Button {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                isRotated180.toggle()
                            }
                            scheduleHideControls()
                        } label: {
                            Label(
                                theme.tr("翻轉 180°", "Flip 180°", "180°反転"),
                                systemImage: "arrow.trianglehead.2.clockwise.rotate.90"
                            )
                                .font(.subheadline.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .padding(.horizontal, isLandscape ? 14 : 11)
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .background(isRotated180 ? Color.cyan.opacity(0.35) : Color.white.opacity(0.18), in: Capsule())
                                .foregroundStyle(.white)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("畫面翻轉 180 度", "Flip display 180 degrees", "画面を180度反転"))

                        let exitBtn = Button {
                            onDismiss()
                        } label: {
                            Label(theme.tr("結束抬頭投影", "Exit HUD", "HUD終了"), systemImage: "xmark.circle.fill")
                                .font(.subheadline.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .padding(.horizontal, isLandscape ? 16 : 12)
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .background(Color.red.opacity(0.85), in: Capsule())
                                .foregroundStyle(.white)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("結束抬頭投影模式", "Exit Windshield HUD", "ヘッドアップディスプレイを終了"))

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                mirrorBtn
                                flipBtn
                                exitBtn
                            }
                            VStack(spacing: 8) {
                                HStack(spacing: 8) {
                                    mirrorBtn
                                    flipBtn
                                }
                                exitBtn
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, isLandscape ? 10 : 12)
                    }
                    .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear {
            scheduleHideControls()
        }
        .onDisappear {
            hideControlsTask?.cancel()
        }
        .statusBarHidden(true)
    }

    private func scheduleHideControls() {
        hideControlsTask?.cancel()
        hideControlsTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5.0))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                showControls = false
            }
        }
    }
}

// MARK: - Easter Egg #2: Parked Vehicle Finder Radar

/// One-tap parking spot memory + live compass finder radar (`Req #66`).
/// Trigger: Long-press the Compass button OR triple-tap the bottom Road Footer Strip.
public struct ParkedVehicleFinderSheetView: View {
    public let nav: NavSessionController
    public let store: SHParkedVehicleStore
    public let theme: ThemeManager
    public var onNavigateToParkedSpot: (CLLocationCoordinate2D, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var noteDraft: String = ""
    @State private var copiedToast: Bool = false
    @State private var copyResetTask: Task<Void, Never>? = nil
    @State private var showingClearConfirm: Bool = false
    @FocusState private var isNoteFocused: Bool

    private var quickBayPresets: [String] {
        switch theme.appLanguage {
        case .japanese: return ["B1", "B2", "B3", "平面", "路上駐車", "軒下"]
        case .english: return ["B1", "B2", "B3", "Surface", "Street", "Covered"]
        case .traditionalChinese: return ["B1", "B2", "B3", "平面格", "路邊停車格", "騎樓旁"]
        }
    }

    public init(
        nav: NavSessionController,
        store: SHParkedVehicleStore,
        theme: ThemeManager,
        onNavigateToParkedSpot: @escaping (CLLocationCoordinate2D, String) -> Void
    ) {
        self.nav = nav
        self.store = store
        self.theme = theme
        self.onNavigateToParkedSpot = onNavigateToParkedSpot
    }

    public var body: some View {
        NavigationStack {
            List {
                if let spot = store.record {
                    Section(theme.tr("愛車尋車雷達", "Parked Vehicle Radar", "愛車探索レーダー")) {
                        parkedRadarCard(spot: spot)
                            .listRowInsets(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                    }

                    Section(theme.tr("停車位置備註（樓層／柱號）", "Parking Note (Floor / Pillar)", "駐車メモ（階・柱番号）")) {
                        TextField(theme.tr("例：B2 C區 18號柱", "e.g. B2 Zone C Pillar 18", "例：B2 C区画 18番柱"), text: $noteDraft)
                            .writingToolsBehavior(.disabled)
                            .focused($isNoteFocused)
                            .submitLabel(.done)
                            .onSubmit {
                                isNoteFocused = false
                                store.updateNote(noteDraft)
                                resetCopiedState()
                            }
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                ForEach(quickBayPresets, id: \.self) { tag in
                                    Button {
                                        if noteDraft.isEmpty {
                                            noteDraft = tag
                                        } else if !noteDraft.contains(tag) {
                                            noteDraft += " \(tag)"
                                        }
                                        store.updateNote(noteDraft)
                                        resetCopiedState()
                                    } label: {
                                        Text(tag)
                                            .font(.caption2.bold())
                                            .lineLimit(1)
                                            .fixedSize()
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                            .foregroundStyle(.primary)
                                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(theme.tr("加入停車備註 \(tag)", "Append parking note \(tag)", "駐車メモに \(tag) を追加"))
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        if noteDraft != spot.note {
                            Button(theme.tr("儲存備註", "Save Note", "メモを保存")) {
                                isNoteFocused = false
                                store.updateNote(noteDraft)
                                resetCopiedState()
                            }
                            .font(.subheadline.bold())
                            .foregroundStyle(theme.routeGlowColor)
                            .frame(minHeight: SHLayout.minTouchTarget)
                        }
                    }

                    Section(theme.tr("快速操作", "Quick Actions", "クイック操作")) {
                        Button {
                            let label = spot.note.isEmpty
                                ? theme.tr("停車位置（\(spot.roadName)）", "Parked (\(spot.roadName))", "駐車場所（\(spot.roadName)）")
                                : theme.tr("愛車：\(spot.note)", "Car: \(spot.note)", "愛車：\(spot.note)")
                            dismiss()
                            onNavigateToParkedSpot(spot.coordinate, label)
                        } label: {
                            Label(theme.tr("導航回愛車位置", "Navigate to Parked Spot", "駐車場所へナビ開始"), systemImage: "location.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(.green)
                        }

                        Button {
                            let txt = formatSpotShareText(spot)
                            #if canImport(UIKit)
                            UIPasteboard.general.string = txt
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            #endif
                            triggerCopiedToast()
                        } label: {
                            Label(
                                copiedToast
                                    ? theme.tr("已複製停車座標與備註", "Copied Parking Spot", "駐車座標とメモをコピー済")
                                    : theme.tr("複製停車位置給同行親友", "Copy Location to Share", "駐車位置をコピーして共有"),
                                systemImage: copiedToast ? "checkmark.circle.fill" : "doc.on.doc"
                            )
                        }

                        Button {
                            saveCurrentLocationAsParked()
                            resetCopiedState()
                        } label: {
                            Label(theme.tr("以目前位置覆蓋更新停車點", "Update Spot to Here", "現在地で駐車位置を更新"), systemImage: "mappin.and.ellipse")
                                .foregroundStyle(theme.routeGlowColor)
                        }

                        Button(role: .destructive) {
                            showingClearConfirm = true
                        } label: {
                            Label(theme.tr("已取車・清除停車紀錄", "Clear Parked Spot", "出庫済・駐車記録を消去"), systemImage: "trash")
                        }
                    }
                } else {
                    Section {
                        VStack(spacing: 14) {
                            Image(systemName: "parkingsign.circle.fill")
                                .font(.system(size: 52))
                                .foregroundStyle(theme.routeGlowColor.gradient)
                            Text(theme.tr("尚未記錄停車位置", "No Parked Location Saved", "駐車位置はまだ記録されていません"))
                                .font(.headline.bold())
                            Text(theme.tr(
                                "記錄目前愛車位置、路段門牌與地下室柱號，離開逛街後可隨時開啟指北雷達找車或一鍵導航返回。",
                                "Save your vehicle's exact spot, address, and floor/pillar note, then use the live compass radar or one-tap navigation to return.",
                                "現在の駐車位置・住所・地下の柱番号を記録し、あとからコンパスレーダーやワンタップナビで愛車へ戻れます。"
                            ))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }

                    Section(theme.tr("停車備註（選填）", "Parking Note (Optional)", "駐車メモ（任意）")) {
                        TextField(theme.tr("例：B2 C區 18號柱", "e.g. B2 Zone C Pillar 18", "例：B2 C区画 18番柱"), text: $noteDraft)
                            .writingToolsBehavior(.disabled)
                            .focused($isNoteFocused)
                            .submitLabel(.done)
                            .onSubmit {
                                isNoteFocused = false
                            }
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                ForEach(quickBayPresets, id: \.self) { tag in
                                    Button {
                                        if noteDraft.isEmpty {
                                            noteDraft = tag
                                        } else if !noteDraft.contains(tag) {
                                            noteDraft += " \(tag)"
                                        }
                                    } label: {
                                        Text(tag)
                                            .font(.caption2.bold())
                                            .lineLimit(1)
                                            .fixedSize()
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                            .foregroundStyle(.primary)
                                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(theme.tr("加入停車備註 \(tag)", "Append parking note \(tag)", "駐車メモに \(tag) を追加"))
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }

                    Section {
                        Button {
                            saveCurrentLocationAsParked()
                        } label: {
                            Label(theme.tr("立即標記目前位置為停車點", "Save Current Spot as Parked", "現在地を駐車位置として記録"), systemImage: "pin.fill")
                                .font(.headline.bold())
                                .frame(maxWidth: .infinity, alignment: .center)
                                .foregroundStyle(theme.routeGlowColor)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle(theme.tr("找車雷達與停車定位", "Parked Vehicle Finder", "駐車位置・愛車レーダー"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("完成", "Done", "完了")) { dismiss() }
                        .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(theme.tr("完成", "Done", "完了")) {
                        isNoteFocused = false
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert(
                theme.tr("確定要清除停車紀錄？", "Clear saved parked spot?", "駐車記録を消去しますか？"),
                isPresented: $showingClearConfirm
            ) {
                Button(theme.tr("取消", "Cancel", "キャンセル"), role: .cancel) {}
                Button(theme.tr("清除紀錄", "Clear", "消去"), role: .destructive) {
                    store.clear()
                    noteDraft = ""
                    resetCopiedState()
                }
            } message: {
                Text(theme.tr(
                    "清除後將無法使用雷達導回目前記錄的停車位置與柱號備註。",
                    "Your saved location and pillar note will be removed.",
                    "保存された駐車位置とメモが消去されます。"
                ))
            }
            .onAppear {
                noteDraft = store.record?.note ?? ""
            }
            .onChange(of: noteDraft) { _, _ in
                if copiedToast { resetCopiedState() }
            }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
            }
        }
    }

    @ViewBuilder
    private func parkedRadarCard(spot: SHParkedVehicleRecord) -> some View {
        let cur = nav.currentCoordinate
        let distMeters = Self.distanceMeters(from: cur, to: spot.coordinate)
        let bearing = Self.bearingDegrees(from: cur, to: spot.coordinate)
        let relativeDeg = bearing - nav.currentHeading

        TimelineView(.periodic(from: .now, by: 30)) { context in
            let elapsedMins = max(0, Int(context.date.timeIntervalSince(spot.savedAt) / 60.0))
            let elapsedStr = elapsedMins >= 60
                ? theme.tr(
                    "已停 \(elapsedMins / 60) 小時 \(elapsedMins % 60) 分",
                    "Parked \(elapsedMins / 60)h \(elapsedMins % 60)m",
                    "駐車 \(elapsedMins / 60)時間\(elapsedMins % 60)分"
                )
                : theme.tr("已停 \(elapsedMins) 分鐘", "Parked \(elapsedMins)m", "駐車 \(elapsedMins)分")

            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(theme.routeGlowColor.opacity(0.16))
                        .frame(width: 68, height: 68)
                    Circle()
                        .strokeBorder(theme.routeGlowColor.opacity(0.55), lineWidth: 2)
                        .frame(width: 68, height: 68)
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(theme.routeGlowColor)
                        .rotationEffect(.degrees(relativeDeg))
                        .animation(.easeOut(duration: 0.25), value: relativeDeg)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(distMeters >= 1000
                         ? String(format: theme.tr("距離愛車 %.2f km", "%.2f km to car", "愛車まで %.2f km"), distMeters / 1000.0)
                         : theme.tr("距離愛車 \(Int(distMeters.rounded())) 公尺", "\(Int(distMeters.rounded())) m to car", "愛車まで \(Int(distMeters.rounded())) m"))
                        .font(.title3.weight(.heavy).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(spot.detailAddress.isEmpty ? spot.roadName : spot.detailAddress)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Label(elapsedStr, systemImage: "clock.fill")
                                .font(.caption2.bold())
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                                .fixedSize()
                            if !spot.note.isEmpty {
                                Text("• \(spot.note)")
                                    .font(.caption2.bold())
                                    .foregroundStyle(theme.routeGlowColor)
                                    .lineLimit(1)
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Label(elapsedStr, systemImage: "clock.fill")
                                .font(.caption2.bold())
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                            if !spot.note.isEmpty {
                                Text(spot.note)
                                    .font(.caption2.bold())
                                    .foregroundStyle(theme.routeGlowColor)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
        }
    }

    private func triggerCopiedToast() {
        copiedToast = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            copiedToast = false
        }
    }

    private func resetCopiedState() {
        copyResetTask?.cancel()
        copyResetTask = nil
        copiedToast = false
    }

    private func saveCurrentLocationAsParked() {
        let road = nav.currentRoadName.isEmpty
            ? theme.tr("目前定位點", "Current Location", "現在地")
            : nav.currentRoadName
        var parts: [String] = []
        if !nav.currentAdminDistrict.isEmpty { parts.append(nav.currentAdminDistrict) }
        if !nav.currentRoadName.isEmpty { parts.append(nav.currentRoadName) }
        if !nav.currentNearbyDoorplate.isEmpty { parts.append(nav.currentNearbyDoorplate) }
        let detail = parts.joined(separator: " ")
        store.saveSpot(
            coordinate: nav.currentCoordinate,
            roadName: road,
            detailAddress: detail.isEmpty ? String(format: "%.5f, %.5f", nav.currentCoordinate.latitude, nav.currentCoordinate.longitude) : detail,
            note: noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
        // Req #76: Parked Spot Saved Easter Egg (slot egg_parking_saved)
        if theme.canSpeakEasterEgg {
            nav.audioManager.enqueueEasterEggPrompt(slotID: "egg_parking_saved", cooldownSeconds: 10.0, allowQueueIfBusy: false)
        }
    }

    private func formatSpotShareText(_ spot: SHParkedVehicleRecord) -> String {
        var lines = [theme.tr("【Shiori 停車位置】", "[Shiori Parked Spot]", "【Shiori 駐車位置】")]
        if !spot.detailAddress.isEmpty {
            lines.append(theme.tr("地點：\(spot.detailAddress)", "Location: \(spot.detailAddress)", "場所：\(spot.detailAddress)"))
        }
        if !spot.note.isEmpty {
            lines.append(theme.tr("備註：\(spot.note)", "Note: \(spot.note)", "メモ：\(spot.note)"))
        }
        lines.append(String(
            format: theme.tr("座標：%.6f, %.6f", "Coords: %.6f, %.6f", "座標：%.6f, %.6f"),
            spot.latitude, spot.longitude
        ))
        lines.append(String(format: "https://maps.google.com/?q=%.6f,%.6f", spot.latitude, spot.longitude))
        return lines.joined(separator: "\n")
    }

    private static func distanceMeters(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let locA = CLLocation(latitude: a.latitude, longitude: a.longitude)
        let locB = CLLocation(latitude: b.latitude, longitude: b.longitude)
        return locA.distance(from: locB)
    }

    private static func bearingDegrees(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return fmod(atan2(y, x) * 180.0 / .pi + 360.0, 360.0)
    }
}

// MARK: - Easter Egg #3: Emergency Roadside Rescue / Reporting Location SOS Card

/// High-contrast large-font Taiwan roadside location card for 110 / 119 / 1968 highway rescue (`Req #66`).
/// Trigger: Long-press the bottom Road Footer Strip.
public struct EmergencyLocationCardSheetView: View {
    public let nav: NavSessionController
    public let audio: AudioPromptManager
    public let theme: ThemeManager

    @Environment(\.dismiss) private var dismiss
    @State private var copied: Bool = false
    @State private var copyResetTask: Task<Void, Never>? = nil

    public init(nav: NavSessionController, audio: AudioPromptManager, theme: ThemeManager) {
        self.nav = nav
        self.audio = audio
        self.theme = theme
    }

    private var headlineLocation: String {
        if !nav.currentRouteNumber.isEmpty {
            var parts = [nav.currentRouteNumber]
            if !nav.currentRouteDirection.isEmpty { parts.append(nav.currentRouteDirection) }
            if let km = nav.currentRouteMileageKm {
                parts.append(String(format: "%.1fK", km))
            }
            return parts.joined(separator: " ")
        }
        var parts: [String] = []
        if !nav.currentAdminDistrict.isEmpty { parts.append(nav.currentAdminDistrict) }
        if !nav.currentRoadName.isEmpty { parts.append(nav.currentRoadName) }
        if !nav.currentNearbyDoorplate.isEmpty { parts.append(nav.currentNearbyDoorplate) }
        return parts.isEmpty ? theme.tr("定位取得中...", "Locating...", "現在地を取得中...") : parts.joined(separator: " ")
    }

    private var copyableSummary: String {
        var lines = [
            theme.tr("【Shiori 精準定位回報】", "[Shiori Precise Location Report]", "【Shiori 現在地レスキュー報告】"),
            theme.tr("位置：\(headlineLocation)", "Location: \(headlineLocation)", "位置：\(headlineLocation)")
        ]
        if !nav.currentRoadName.isEmpty && !headlineLocation.contains(nav.currentRoadName) {
            lines.append(theme.tr("路段：\(nav.currentRoadName)", "Road: \(nav.currentRoadName)", "路線：\(nav.currentRoadName)"))
        }
        if !nav.currentLaneLabel.isEmpty {
            let localizedLane = SHAppLocalizer.laneLabel(nav.currentLaneLabel, lang: theme.appLanguage)
            lines.append(theme.tr("車道層級：\(localizedLane)", "Lane Level: \(localizedLane)", "車線レベル：\(localizedLane)"))
        }
        lines.append(String(
            format: theme.tr("WGS84 座標：%.6f, %.6f", "WGS84 Coords: %.6f, %.6f", "WGS84 座標：%.6f, %.6f"),
            nav.currentCoordinate.latitude, nav.currentCoordinate.longitude
        ))
        lines.append(String(
            format: theme.tr("Google 地圖：https://maps.google.com/?q=%.6f,%.6f", "Google Maps: https://maps.google.com/?q=%.6f,%.6f", "Google マップ：https://maps.google.com/?q=%.6f,%.6f"),
            nav.currentCoordinate.latitude, nav.currentCoordinate.longitude
        ))
        return lines.joined(separator: "\n")
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Label(theme.tr("精準位置大字回報卡", "Emergency Location SOS Card", "緊急位置レスキューカード"), systemImage: "sos.circle.fill")
                                .font(.caption.weight(.heavy))
                                .foregroundStyle(.red)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            if !nav.currentLaneLabel.isEmpty {
                                Text(SHAppLocalizer.laneLabel(nav.currentLaneLabel, lang: theme.appLanguage))
                                    .font(.caption2.bold())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.22), in: Capsule())
                                    .foregroundStyle(.orange)
                            }
                        }

                        Text(headlineLocation)
                            .font(.system(size: 28, weight: .black))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        if !nav.currentRouteNumber.isEmpty && !nav.currentRoadName.isEmpty {
                            Text(nav.currentRoadName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }

                        Divider()

                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.tr("WGS84 經緯度", "WGS84 Coordinates", "WGS84 緯度経度"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(String(format: "%.6f, %.6f", nav.currentCoordinate.latitude, nav.currentCoordinate.longitude))
                                    .font(.callout.weight(.bold).monospacedDigit())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            Spacer(minLength: 6)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(theme.tr("目前行進方位", "Heading", "進行方位"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text("\(Int(nav.currentHeading.rounded()))°")
                                    .font(.callout.weight(.bold).monospacedDigit())
                            }
                            .fixedSize()
                        }
                    }
                    .padding(18)
                    .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.45), lineWidth: 1.5)
                    )

                    let copyBtn = Button {
                        #if canImport(UIKit)
                        UIPasteboard.general.string = copyableSummary
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        #endif
                        copied = true
                        copyResetTask?.cancel()
                        copyResetTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(2.5))
                            guard !Task.isCancelled else { return }
                            copied = false
                        }
                    } label: {
                        Label(
                            copied
                                ? theme.tr("已複製完整位置", "Location Copied", "位置情報をコピー済")
                                : theme.tr("一鍵複製位置", "Copy Location", "位置情報をコピー"),
                            systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc.fill"
                        )
                            .font(.subheadline.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                            .background(copied ? Color.green : theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(copied ? Color.white : theme.routeGlowForegroundColor)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("一鍵複製目前精準位置與座標", "Copy current location and coordinates", "現在地と座標をコピー"))

                    let replayBtn = Button {
                        let spoken = nav.lastVoiceDebugSummary
                        if !spoken.isEmpty && spoken != "尚未播報" {
                            // Strip diagnostic bracket prefix "[P2 ...] " if present before replaying
                            let cleaned: String = {
                                if let closeIdx = spoken.firstIndex(of: "]") {
                                    return String(spoken[spoken.index(after: closeIdx)...]).trimmingCharacters(in: .whitespaces)
                                }
                                return spoken
                            }()
                            audio.enqueueGuidedTurnSpeech(cleaned, urgent: true)
                        } else {
                            let locSpeech: String = {
                                switch audio.voiceLanguage {
                                case .english: return "Current location: \(headlineLocation)"
                                case .japanese: return "現在地は \(headlineLocation) です"
                                case .traditionalChinese: return "目前位於 \(headlineLocation)"
                                }
                            }()
                            audio.enqueueSpokenText(locSpeech, urgent: true)
                        }
                    } label: {
                        Label(theme.tr("重播語音", "Replay Voice", "音声再再生"), systemImage: "speaker.wave.2.fill")
                            .font(.subheadline.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 16)
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.primary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("重播語音位置資訊", "Replay voice location guidance", "位置案内の音声を再再生"))

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            copyBtn.layoutPriority(1)
                            replayBtn.fixedSize(horizontal: true, vertical: false)
                        }
                        VStack(spacing: 10) {
                            copyBtn
                            replayBtn
                                .frame(maxWidth: .infinity)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text(theme.tr("台灣常用救援專線（點擊直撥）", "Taiwan Emergency Numbers (Tap to Call)", "台湾の緊急連絡先（タップで発信）"))
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                quickDialChip(number: "110", title: theme.tr("報案", "Police", "警察"), tint: .blue)
                                quickDialChip(number: "119", title: theme.tr("救護", "Fire/EMS", "消防・救急"), tint: .red)
                                quickDialChip(number: "1968", title: theme.tr("國道救援", "Freeway", "高速救援"), tint: .green)
                                quickDialChip(number: "1999", title: theme.tr("市民熱線", "City", "市民窓口"), tint: .orange)
                            }
                            VStack(spacing: 8) {
                                HStack(spacing: 8) {
                                    quickDialChip(number: "110", title: theme.tr("報案", "Police", "警察"), tint: .blue)
                                    quickDialChip(number: "119", title: theme.tr("救護", "Fire/EMS", "消防・救急"), tint: .red)
                                }
                                HStack(spacing: 8) {
                                    quickDialChip(number: "1968", title: theme.tr("國道救援", "Freeway", "高速救援"), tint: .green)
                                    quickDialChip(number: "1999", title: theme.tr("市民熱線", "City", "市民窓口"), tint: .orange)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.bottom, 20, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle(theme.tr("精準位置救援卡", "Roadside SOS Card", "緊急位置カード"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("關閉", "Close", "閉じる")) { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onChange(of: headlineLocation) { _, _ in
                if copied {
                    copyResetTask?.cancel()
                    copyResetTask = nil
                    copied = false
                }
            }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
            }
        }
    }

    private func quickDialChip(number: String, title: String, tint: Color) -> some View {
        Button {
            #if canImport(UIKit)
            if let url = URL(string: "tel://\(number)") {
                UIApplication.shared.open(url)
            }
            #endif
        } label: {
            VStack(spacing: 2) {
                Text(number)
                    .font(.subheadline.weight(.black).monospacedDigit())
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(title)
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
            .padding(.vertical, 10)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.tr("直撥 \(title) 專線 \(number)", "Call \(title) \(number)", "\(title) \(number) に発信"))
    }
}

// MARK: - Easter Egg #4: Interactive Easter Egg Handbook

public struct EasterEggGuideSheetView: View {
    public let theme: ThemeManager
    public var onLaunchWindshieldHud: () -> Void
    public var onLaunchParkedFinder: () -> Void
    public var onLaunchEmergencyCard: () -> Void

    @Environment(\.dismiss) private var dismiss

    public init(
        theme: ThemeManager,
        onLaunchWindshieldHud: @escaping () -> Void,
        onLaunchParkedFinder: @escaping () -> Void,
        onLaunchEmergencyCard: @escaping () -> Void
    ) {
        self.theme = theme
        self.onLaunchWindshieldHud = onLaunchWindshieldHud
        self.onLaunchParkedFinder = onLaunchParkedFinder
        self.onLaunchEmergencyCard = onLaunchEmergencyCard
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    eggRow(
                        icon: "sparkles.tv.fill",
                        tint: .cyan,
                        title: theme.tr("夜間擋風玻璃 HUD 鏡像投影", "Night Windshield HUD Mirror", "夜間フロントガラス HUD 投影"),
                        trigger: theme.tr("長按頂部導航卡「時速數字區」", "Long-press Speedometer in top banner", "上部バナーの「速度表示」を長押し"),
                        desc: theme.tr(
                            "切換純黑 OLED 鏡像超大字體時速與下個轉向，晚上平放儀表板即可將車速直接投影在擋風玻璃上。",
                            "Pure OLED mirrored high-contrast speed & turn display. Place phone flat on your dashboard at night to reflect onto the windshield.",
                            "純黒OLED反転表示で速度と案内をフロントガラスへ投影。夜間にダッシュボードへ置くだけでHUDになります。"
                        ),
                        actionTitle: theme.tr("立即試用", "Launch", "試す"),
                        action: {
                            let launch = onLaunchWindshieldHud
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(240))
                                launch()
                            }
                        }
                    )

                    eggRow(
                        icon: "parkingsign.circle.fill",
                        tint: .green,
                        title: theme.tr("一鍵停車定位與找車雷達", "Parked Vehicle Finder Radar", "ワンタップ駐車位置＆愛車レーダー"),
                        trigger: theme.tr("長按「指北針」或連點三下「底部路名列」", "Long-press Compass or triple-tap Road Strip", "「コンパス」長押し・または下部道路名バーを3回タップ"),
                        desc: theme.tr(
                            "記住停車座標、門牌與地下室柱號（如 B2 C區 18 號），提供即時箭頭方位雷達、停車計時與導航回愛車。",
                            "Save parking coordinates, address, and floor/pillar notes with live compass radar, parking timer, and one-tap navigation back.",
                            "駐車座標・住所・地下の柱番号を保存し、コンパス矢印レーダーや経過タイマー、愛車へのナビに対応します。"
                        ),
                        actionTitle: theme.tr("立即開啟", "Open", "開く"),
                        action: {
                            let launch = onLaunchParkedFinder
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(240))
                                launch()
                            }
                        }
                    )

                    eggRow(
                        icon: "sos.circle.fill",
                        tint: .red,
                        title: theme.tr("道路救援／報案精準位置大字卡", "Roadside Rescue SOS Card", "緊急ロードサービス位置カード"),
                        trigger: theme.tr("長按「底部路名／里程列」", "Long-press bottom Road / Mileage Strip", "下部の「道路名・キロポストバー」を長押し"),
                        desc: theme.tr(
                            "爆胎、拋錨或報案時一秒顯示國道里程（如國道1號 南下 24.5K）或精準門牌＋WGS84 座標，支援一鍵複製、重播語音與直撥 1968／110。",
                            "Instantly shows highway mileage or exact street address + WGS84 coordinates with one-tap copy, voice replay, and 1968/110/119 quick dial.",
                            "パンクや緊急時に高速キロポストや番地＋WGS84座標を即表示。ワンタップコピー・音声再生・1968/110発信に対応。"
                        ),
                        actionTitle: theme.tr("立即開啟", "Open", "開く"),
                        action: {
                            let launch = onLaunchEmergencyCard
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(240))
                                launch()
                            }
                        }
                    )

                    eggRow(
                        icon: "car.2.fill",
                        tint: .blue,
                        title: theme.tr("3D 愛車庫與車輛進階管理", "3D Garage & Vehicle Manager", "3Dガレージ＆愛車管理"),
                        trigger: theme.tr("長按工具列「車種切換圓鈕」（橫向位於右上方）", "Long-press Vehicle Mode orb (top-right in landscape)", "ツールバーの「車種切替ボタン」を長押し（横画面は右上）"),
                        desc: theme.tr(
                            "快速進入 3D 愛車展台、匯入專屬 .glb 模型作俯視導航車標，並管理多車保養提醒、油耗電耗與限高限重規則。",
                            "Jump straight to the 3D garage showcase, custom .glb map pucks, maintenance reminders, fuel/EV logs, and per-vehicle clearance rules.",
                            "3Dガレージやカスタム.glb自車アイコン、整備リマインダー、燃費・電費記録、車両別ルート設定へ即アクセスできます。"
                        ),
                        actionTitle: nil,
                        action: nil
                    )

                    eggRow(
                        icon: "hand.tap.fill",
                        tint: .purple,
                        title: theme.tr("沉浸無干擾自動隱藏介面", "Auto-Hide Immersive Controls", "没入型ツールバー自動収納"),
                        trigger: theme.tr("開啟自動隱藏後 7 秒自動收合・輕點地圖喚醒", "Auto-hides after 7s idle (when enabled in Settings) • Tap map to wake", "自動収納オン時は7秒無操作で収納・地図タップで再表示"),
                        desc: theme.tr(
                            "於設定啟用自動隱藏時，行駛中會自動收起工具列與非必要按鈕，只保留導航指向、速限測速與精簡 ETA，輕點地圖即可展開。",
                            "When Auto-Hide is enabled in Settings, side tools tuck away while driving to keep the map uncluttered. Tap anywhere on the map to wake.",
                            "設定で自動収納を有効にすると、走行中は不要なボタンを自動で隠し、地図タップですぐ展開できます。"
                        ),
                        actionTitle: nil,
                        action: nil
                    )

                    eggRow(
                        icon: "wrench.and.screwdriver.fill",
                        tint: .orange,
                        title: theme.tr("開發者虛擬定位與調試模式", "Developer Virtual Origin & Debug", "開発者仮想位置・デバッグモード"),
                        trigger: theme.tr("長按工具列「設定齒輪」（橫向位於右上方）", "Long-press Settings gear orb (top-right in landscape)", "ツールバーの「設定歯車」を長押し（横画面は右上）"),
                        desc: theme.tr(
                            "可自由指定全台任意起點進行模擬導航、車速倍速調整與語音狀態機檢視，再次長按設定即還原真實 GPS。",
                            "Teleport your virtual origin anywhere in Taiwan for route simulation, custom speeds, and live voice state-machine inspection.",
                            "台湾各地の仮想出発地での模擬ナビ、倍速走行、音声ステート確認が可能。再度長押しで実GPSへ戻ります。"
                        ),
                        actionTitle: nil,
                        action: nil
                    )
                } header: {
                    Text(theme.tr("已探索的隱藏實用彩蛋（6 項）", "Hidden Features & Shortcuts (6)", "隠し便利ショートカット（6件）"))
                } footer: {
                    Text(theme.tr(
                        "提示：點擊設定中心底部的版本資訊 5 次亦可隨時叫出本彩蛋秘笈。",
                        "Tip: Tap Version Info 5 times in Settings to open this guide anytime.",
                        "ヒント：設定画面下部のバージョン情報を5回タップしてもいつでも開けます。"
                    ))
                }
            }
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .shDrawerNavigationBackground()
            .navigationTitle(theme.tr("隱藏彩蛋與實用快捷", "Hidden Shortcuts & Tips", "隠し機能・ショートカット"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(theme.tr("完成", "Done", "完了")) { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    @ViewBuilder
    private func eggRow(
        icon: String,
        tint: Color,
        title: String,
        trigger: String,
        desc: String,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let headerInfo = HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(theme.tr("觸發方式：\(trigger)", "Trigger: \(trigger)", "起動方法：\(trigger)"))
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let actionTitle, let action {
                ViewThatFits(in: .horizontal) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            headerInfo
                            Spacer(minLength: 6)
                            Button(action: action) {
                                Text(actionTitle)
                                    .font(.caption.bold())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 12)
                                    .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(tint)
                            .accessibilityLabel("\(actionTitle) \(title)")
                        }
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        headerInfo
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(action: action) {
                            Text(actionTitle)
                                .font(.caption.bold())
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(tint)
                        .accessibilityLabel("\(actionTitle) \(title)")
                    }
                }
            } else {
                headerInfo
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}
