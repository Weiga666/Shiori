import SwiftUI
#if canImport(AVKit)
import AVKit
#endif
#if canImport(MediaPlayer)
import MediaPlayer
#endif
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

/// v3.3 Req #3: Compact 44pt Circular Liquid Glass Music Orb (collapsed) for the independent Left Edge Mini Dock.
/// Replaces the old ~190pt horizontal capsule so the road ahead stays 100% unobstructed.
struct HUDMusicCollapsedOrbButton: View {
    @Bindable var music: SHMusicControlManager
    let theme: ThemeManager
    let compact: Bool
    var onUserInteraction: () -> Void = {}

    private var activeAppAccent: Color {
        music.isControllingAppleMusic ? SHMusicAppShortcut.appleMusic.accentColor : music.preferredApp.accentColor
    }

    private var orbSize: CGFloat {
        compact ? SHLayout.minTouchTarget : 46
    }

    var body: some View {
        Button {
            onUserInteraction()
            music.refreshNowPlayingState()
            withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                music.isExpanded = true
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if music.isControllingAppleMusic, let img = music.nowPlayingArtwork {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: orbSize - 8, height: orbSize - 8)
                            .clipShape(Circle())
                    } else {
                        Image(systemName: music.isControllingAppleMusic
                              ? SHMusicAppShortcut.appleMusic.sfSymbolName
                              : music.preferredApp.sfSymbolName)
                            .font(.system(size: compact ? 17 : 18, weight: .semibold))
                            .foregroundStyle(music.isAnyAudioPlaying ? activeAppAccent : .primary)
                    }
                }
                .frame(width: orbSize, height: orbSize)
                .shAppleMapsOrbGlass(theme, highlightedTint: music.isAnyAudioPlaying ? activeAppAccent : nil)
                .overlay(
                    Circle()
                        .strokeBorder(
                            music.isAnyAudioPlaying ? activeAppAccent.opacity(0.65) : Color.clear,
                            lineWidth: 1.5
                        )
                )

                if music.isAnyAudioPlaying || music.isNavigationDuckingAudio {
                    Circle()
                        .fill(music.isNavigationDuckingAudio ? Color.orange : activeAppAccent)
                        .frame(width: 15, height: 15)
                        .overlay(
                            Image(systemName: music.isNavigationDuckingAudio ? "speaker.wave.2.fill" : "waveform")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                        )
                        .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.0))
                        .offset(x: 1, y: 1)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.tr(
            "音樂控制：\(music.isControllingAppleMusic ? "Apple Music" : music.preferredApp.displayName)",
            "Music Control: \(music.isControllingAppleMusic ? "Apple Music" : music.preferredApp.displayName)",
            "音楽コントロール：\(music.isControllingAppleMusic ? "Apple Music" : music.preferredApp.displayName)"
        ))
    }
}

/// v3.3 Req #3: Refined Liquid Glass Floating Mini-Player Card (expanded state).
/// - Apple Music mode: Full `MPMusicPlayerController` transport, metadata, album art, library picker, and `AVRoutePickerView`.
/// - Spotify / YouTube Music mode (Zero-Client-ID honest integration): Real `isOtherAudioPlaying` live status,
///   navigation ducking badge, 1-tap Open App button, native `AVRoutePickerView` AirPlay/Bluetooth switcher,
///   and 3-platform switcher — NEVER shows fake non-functional prev/next buttons and NEVER wakes Apple Music!
struct HUDMusicExpandedMiniPlayerCard: View {
    @Bindable var music: SHMusicControlManager
    let theme: ThemeManager
    let compact: Bool
    var maxExpandedWidth: CGFloat = 304
    var onUserInteraction: () -> Void = {}
    var onOpenMediaLibraryPicker: () -> Void = {}

    private var activeAppAccent: Color {
        music.isControllingAppleMusic ? SHMusicAppShortcut.appleMusic.accentColor : music.preferredApp.accentColor
    }

    var body: some View {
        let radius = SHLayout.secondaryCardRadius(compact: compact)
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            headerRow

            if music.isControllingAppleMusic {
                appleMusicTransportRow
            } else {
                externalAppActionRow
            }

            platformSwitcherRow
        }
        .padding(compact ? 9 : 11)
        .frame(maxWidth: maxExpandedWidth)
        .shAppleMapsSheetGlass(theme, cornerRadius: radius)
        .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 6)
    }

    // MARK: - Header Row

    private var headerRow: some View {
        HStack(spacing: 10) {
            artworkBadge(size: compact ? 36 : 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(headerTitle)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if music.isNavigationDuckingAudio {
                        Label(
                            theme.tr("語音避讓中", "Ducking", "音声案内中"),
                            systemImage: "speaker.wave.2.fill"
                        )
                        .font(.system(size: SHLayout.minReadableFontPt, weight: .bold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                    } else {
                        Circle()
                            .fill(music.isAnyAudioPlaying ? activeAppAccent : Color.secondary.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text(headerSubtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                onUserInteraction()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    music.isExpanded = false
                }
            } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .shMinimumTouchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(theme.tr("收合音樂控制", "Collapse Music Controls", "音楽コントロールを閉じる"))
        }
    }

    private var headerTitle: String {
        if music.isControllingAppleMusic {
            if !music.nowPlayingTitle.isEmpty {
                return music.nowPlayingTitle
            }
            return "Apple Music"
        }
        return music.preferredApp.displayName
    }

    private var headerSubtitle: String {
        if music.isControllingAppleMusic {
            if !music.nowPlayingArtist.isEmpty {
                return music.nowPlayingArtist
            }
            return music.isSystemMusicPlaying
                ? theme.tr("播放中", "Playing", "再生中")
                : theme.tr("點曲庫挑歌或開始播放", "Pick a song or tap Play", "選曲または再生をタップ")
        }
        let status = music.isOtherAudioPlaying
            ? theme.tr("背景播放中", "Playing", "バックグラウンド再生中")
            : theme.tr("待命中", "Ready", "待機中")
        if !music.currentAudioOutputName.isEmpty {
            return "\(status) • \(music.currentAudioOutputName)"
        }
        return status
    }

    // MARK: - Apple Music Direct Transport Row

    private var appleMusicTransportRow: some View {
        HStack(spacing: 7) {
            transportButton(symbol: "backward.fill", label: theme.tr("上一首", "Previous", "前の曲")) {
                onUserInteraction()
                music.skipToPreviousTrack()
            }

            Button {
                onUserInteraction()
                music.togglePlayPause()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: music.isSystemMusicPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                    if !compact {
                        Text(music.isSystemMusicPlaying
                             ? theme.tr("暫停", "Pause", "一時停止")
                             : theme.tr("播放", "Play", "再生"))
                            .font(.caption.weight(.bold))
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                .background(activeAppAccent.gradient, in: Capsule())
            }
            .buttonStyle(.plain)

            transportButton(symbol: "forward.fill", label: theme.tr("下一首", "Next", "次の曲")) {
                onUserInteraction()
                music.skipToNextTrack()
            }

            Button {
                onUserInteraction()
                music.registerUserInteraction()
                onOpenMediaLibraryPicker()
            } label: {
                Image(systemName: "music.note.list")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: SHLayout.minTouchTarget, height: SHLayout.minTouchTarget)
                    .background(Color.primary.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(theme.tr("從 Apple Music 曲庫挑歌", "Pick from Apple Music Library", "Apple Musicから選曲"))

            audioRoutePickerOrb
        }
    }

    // MARK: - Spotify / YouTube Music Zero-Client-ID Honest Action Row

    private var externalAppActionRow: some View {
        HStack(spacing: 8) {
            Button {
                onUserInteraction()
                music.registerUserInteraction()
                music.openApp(music.preferredApp)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: music.preferredApp.sfSymbolName)
                        .font(.system(size: 14, weight: .bold))
                    Text(theme.tr(
                        "開啟 \(music.preferredApp.displayName)",
                        "Open \(music.preferredApp.displayName)",
                        "\(music.preferredApp.displayName) を開く"
                    ))
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                .padding(.horizontal, 12)
                .background(music.preferredApp.accentColor.gradient, in: Capsule())
            }
            .buttonStyle(.plain)

            audioRoutePickerOrb
        }
    }

    // MARK: - 3-Platform Quick Switcher Row (Apple Music / Spotify / YT Music)

    private var platformSwitcherRow: some View {
        HStack(spacing: 6) {
            ForEach(SHMusicAppShortcut.primarySelectableApps) { app in
                let isSelected = (music.preferredApp == app)
                Button {
                    onUserInteraction()
                    if isSelected && !app.supportsDirectSystemTransport {
                        music.openApp(app)
                    } else {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                            music.selectPreferredApp(app)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: app.sfSymbolName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isSelected ? .white : app.accentColor)
                        Text(app.shortName)
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .padding(.horizontal, 6)
                    .background(
                        isSelected ? app.accentColor : Color.primary.opacity(0.08),
                        in: Capsule()
                    )
                    .frame(minHeight: SHLayout.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Shared Subcomponents

    @ViewBuilder
    private var audioRoutePickerOrb: some View {
        #if canImport(AVKit) && canImport(UIKit)
        SHAudioRoutePickerButton(
            tintColor: theme.effectiveDarkMapMode ? .white : .label,
            activeTintColor: UIColor(activeAppAccent)
        )
        .frame(width: SHLayout.minTouchTarget, height: SHLayout.minTouchTarget)
        .background(Color.primary.opacity(0.10), in: Circle())
        .accessibilityLabel(theme.tr("切換音訊輸出裝置（藍牙／AirPlay）", "Switch Audio Output (Bluetooth / AirPlay)", "音声出力切替（Bluetooth / AirPlay）"))
        #else
        EmptyView()
        #endif
    }

    @ViewBuilder
    private func artworkBadge(size: CGFloat) -> some View {
        if music.isControllingAppleMusic, let img = music.nowPlayingArtwork {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(activeAppAccent.opacity(0.20))
                Image(systemName: music.isAnyAudioPlaying ? "waveform" : music.preferredApp.sfSymbolName)
                    .font(.system(size: size * 0.46, weight: .bold))
                    .foregroundStyle(activeAppAccent)
            }
            .frame(width: size, height: size)
        }
    }

    private func transportButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: SHLayout.minTouchTarget, height: SHLayout.minTouchTarget)
                .background(Color.primary.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

#if canImport(AVKit) && canImport(UIKit)
/// Native iOS `AVRoutePickerView` wrapper for 1-tap AirPlay / Bluetooth helmet / CarPlay / speaker audio output switching.
/// 100% `@MainActor` Swift 6.3 concurrency safe.
@MainActor
public struct SHAudioRoutePickerButton: UIViewRepresentable {
    public let tintColor: UIColor
    public let activeTintColor: UIColor

    public init(tintColor: UIColor = .label, activeTintColor: UIColor = .systemBlue) {
        self.tintColor = tintColor
        self.activeTintColor = activeTintColor
    }

    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.backgroundColor = .clear
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}
#endif

#if canImport(MediaPlayer) && canImport(UIKit)
/// Native iOS `MPMediaPickerController` sheet allowing drivers to pick songs/playlists from Apple Music library.
public struct SHMediaLibraryPickerSheet: UIViewControllerRepresentable {
    public let onSelectCollection: @MainActor (MPMediaItemCollection) -> Void
    public let onCancel: @MainActor () -> Void

    public init(
        onSelectCollection: @escaping @MainActor (MPMediaItemCollection) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.onSelectCollection = onSelectCollection
        self.onCancel = onCancel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onSelectCollection: onSelectCollection, onCancel: onCancel)
    }

    public func makeUIViewController(context: Context) -> MPMediaPickerController {
        let picker = MPMediaPickerController(mediaTypes: .music)
        picker.allowsPickingMultipleItems = true
        picker.showsCloudItems = true
        picker.prompt = "選擇要播放的音樂或歌單"
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: MPMediaPickerController, context: Context) {}

    public final class Coordinator: NSObject, MPMediaPickerControllerDelegate {
        private struct UncheckedCollectionBox: @unchecked Sendable {
            let value: MPMediaItemCollection
        }

        let onSelectCollection: @MainActor (MPMediaItemCollection) -> Void
        let onCancel: @MainActor () -> Void

        init(
            onSelectCollection: @escaping @MainActor (MPMediaItemCollection) -> Void,
            onCancel: @escaping @MainActor () -> Void
        ) {
            self.onSelectCollection = onSelectCollection
            self.onCancel = onCancel
        }

        public func mediaPicker(_ mediaPicker: MPMediaPickerController, didPickMediaItems mediaItemCollection: MPMediaItemCollection) {
            let select = onSelectCollection
            let box = UncheckedCollectionBox(value: mediaItemCollection)
            MainActor.assumeIsolated {
                select(box.value)
            }
        }

        public func mediaPickerDidCancel(_ mediaPicker: MPMediaPickerController) {
            let cancel = onCancel
            MainActor.assumeIsolated {
                cancel()
            }
        }
    }
}
#endif
