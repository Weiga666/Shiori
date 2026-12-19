import SwiftUI
import CoreLocation
#if canImport(MapKit)
import MapKit
#endif
#if canImport(UIKit)
import UIKit
#endif

public struct SHLookAroundTarget: Identifiable, Sendable {
    public let id = UUID()
    public let title: String
    public let subtitle: String
    public let coordinate: CLLocationCoordinate2D

    public init(title: String, subtitle: String = "", coordinate: CLLocationCoordinate2D) {
        self.title = title
        self.subtitle = subtitle
        self.coordinate = coordinate
    }
}

#if canImport(MapKit)
private struct SHSendableLookAroundScene: @unchecked Sendable {
    let scene: MKLookAroundScene
}
#endif

/// Interactive Apple Look Around (360° street-level imagery) preview sheet powered natively by MapKit.
public struct AppleLookAroundSheetView: View {
    public let target: SHLookAroundTarget
    public let theme: ThemeManager
    @Environment(\.dismiss) private var dismiss

    #if canImport(MapKit)
    @State private var sceneBox: SHSendableLookAroundScene?
    #endif
    @State private var isLoading: Bool = true
    @State private var unavailableMessage: String?

    public init(target: SHLookAroundTarget, theme: ThemeManager) {
        self.target = target
        self.theme = theme
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                #if canImport(MapKit) && canImport(UIKit)
                if let sceneBox {
                    SHLookAroundRepresentable(scene: sceneBox.scene)
                        .ignoresSafeArea(edges: .bottom)
                } else if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.2)
                        Text(theme.tr("載入 Apple 360° 實景街景中...", "Loading Apple Look Around...", "Look Around を読み込み中..."))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                } else {
                    ContentUnavailableView(
                        theme.tr("此處暫無實景街景", "Look Around Unavailable", "Look Around 非対応エリア"),
                        systemImage: "binoculars.fill",
                        description: Text(unavailableMessage ?? theme.tr(
                            "Apple 地圖目前尚未收錄此座標的 360° 街景影像。",
                            "Apple Maps does not have street-level Look Around imagery at this location yet.",
                            "この地点の Look Around 映像はまだ収録されていません。"
                        ))
                    )
                    .environment(\.colorScheme, .dark)
                }
                #else
                Text("Look Around requires MapKit on iOS")
                    .foregroundStyle(.white)
                #endif
            }
            .navigationTitle(target.title.isEmpty ? theme.tr("實景街景", "Look Around", "実景ビュー") : target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(theme.tr("關閉", "Close", "閉じる")) {
                        dismiss()
                    }
                    .bold()
                }
            }
            .task(id: target.id) {
                await fetchLookAroundScene()
            }
        }
    }

    #if canImport(MapKit)
    private nonisolated static func loadSceneOffMain(at coordinate: CLLocationCoordinate2D) async throws -> SHSendableLookAroundScene? {
        let request = MKLookAroundSceneRequest(coordinate: coordinate)
        guard let fetched = try await request.scene else { return nil }
        return SHSendableLookAroundScene(scene: fetched)
    }
    #endif

    private func fetchLookAroundScene() async {
        #if canImport(MapKit)
        isLoading = true
        unavailableMessage = nil
        do {
            let fetchedBox = try await Self.loadSceneOffMain(at: target.coordinate)
            guard !Task.isCancelled else { return }
            self.sceneBox = fetchedBox
            if fetchedBox == nil {
                self.unavailableMessage = theme.tr(
                    "Apple 地圖目前尚未收錄此位置的實景街景影像。",
                    "No Look Around street imagery is available at this coordinate."
                )
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.unavailableMessage = theme.tr(
                "無法載入街景（請確認網路連線正常）。",
                "Could not load Look Around imagery. Please check your internet connection."
            )
        }
        isLoading = false
        #else
        isLoading = false
        #endif
    }
}

#if canImport(MapKit) && canImport(UIKit)
private struct SHLookAroundRepresentable: UIViewControllerRepresentable {
    let scene: MKLookAroundScene

    func makeUIViewController(context: Context) -> MKLookAroundViewController {
        let vc = MKLookAroundViewController(scene: scene)
        vc.isNavigationEnabled = true
        vc.showsRoadLabels = true
        vc.pointOfInterestFilter = .excludingAll
        return vc
    }

    func updateUIViewController(_ uiViewController: MKLookAroundViewController, context: Context) {
        if uiViewController.scene != scene {
            uiViewController.scene = scene
        }
    }
}
#endif
