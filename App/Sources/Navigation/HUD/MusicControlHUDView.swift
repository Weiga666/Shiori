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
                        .allowsHitTesting(false)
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
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SHOrbPressButtonStyle(onPressDown: onUserInteraction))
        .accessibilityLabel(theme.tr(
            "音樂控制：\(music.isControllingAppleMusic ? "Apple Music" : music.preferredApp.displayName)",
            "Music Control: \(music.isControllingAppleMusic ? "Apple Music" : music.preferredApp.displayName)",
            "音楽コントロール：\(music.isControllingAppleMusic ? "Apple Music" : music.preferredApp.displayName)"
        ))
    }
}

/// v3.4.2 Slim Floating Music Control Bar (expanded state):
/// - Removed 3rd-row platform switcher (platform selection lives in Settings) to reclaim >65% vertical map space.
/// - Spotify / YouTube Music mode: Single-row ultra-slim Liquid Glass horizontal capsule (~52pt height) with
///   app icon, live playback/ducking status, 1-tap Open button, native AirPlay/BT route picker, and collapse button.
/// - Apple Music mode: Compact 2-row Liquid Glass mini-player (<= 88pt compact / <= 96pt portrait) with direct
///   `MPMusicPlayerController` transport, album art, library picker, and `AVRoutePickerView`.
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
        if music.isControllingAppleMusic {
            appleMusicSlimCard
        } else {
            externalAppSlimCapsule
        }
    }

    // MARK: - Spotify / YouTube Music Single-Row Ultra-Slim Capsule (~52pt)

    private var externalAppSlimCapsule: some View {
        HStack(spacing: 6) {
            artworkBadge(size: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(music.preferredApp.shortName)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                HStack(spacing: 4) {
                    if music.isNavigationDuckingAudio {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 5, height: 5)
                        Text(theme.tr("語音避讓", "Ducking", "案内中"))
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else {
                        Circle()
                            .fill(music.isOtherAudioPlaying ? activeAppAccent : Color.secondary.opacity(0.45))
                            .frame(width: 5, height: 5)
                        Text(music.isOtherAudioPlaying
                             ? theme.tr("播放中", "Playing", "再生中")
                             : theme.tr("待命", "Ready", "待機"))
                            .font(.system(size: SHLayout.minReadableFontPt, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                onUserInteraction()
                music.registerUserInteraction()
                music.openApp(music.preferredApp)
            } label: {
                HStack(spacing: 4) {
                    Text(theme.tr("開啟", "Open", "開く"))
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(minHeight: 36)
                .background(music.preferredApp.accentColor.gradient, in: Capsule())
                .frame(minHeight: SHLayout.minTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(theme.tr(
                "開啟 \(music.preferredApp.displayName)",
                "Open \(music.preferredApp.displayName)",
                "\(music.preferredApp.displayName) を開く"
            ))

            audioRoutePickerOrb(visualSize: 36)

            collapseButton(layoutHeight: SHLayout.minTouchTarget)
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .frame(maxWidth: maxExpandedWidth)
        .shAppleMapsCapsuleGlass(theme, interactive: true)
        .shadow(color: .black.opacity(0.16), radius: 12, x: 0, y: 5)
    }

    // MARK: - Apple Music Compact 2-Row Card (<= 88pt compact / <= 96pt portrait)

    private var appleMusicSlimCard: some View {
        let radius = SHLayout.secondaryCardRadius(compact: compact)
        return VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            appleMusicHeaderRow
            appleMusicTransportRow
        }
        .padding(.horizontal, compact ? 8 : 10)
        .padding(.vertical, 5)
        .frame(maxWidth: maxExpandedWidth)
        .shAppleMapsSheetGlass(theme, cornerRadius: radius)
        .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 5)
    }

    private var appleMusicHeaderRow: some View {
        HStack(spacing: compact ? 7 : 8) {
            artworkBadge(size: compact ? 24 : 32)

            if compact {
                HStack(spacing: 5) {
                    Text(appleMusicHeaderTitle)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if music.isNavigationDuckingAudio {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(appleMusicHeaderTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 4) {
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
                                .fill(music.isSystemMusicPlaying ? activeAppAccent : Color.secondary.opacity(0.45))
                                .frame(width: 5, height: 5)
                            Text(appleMusicHeaderSubtitle)
                                .font(.system(size: SHLayout.minReadableFontPt, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            collapseButton(layoutHeight: compact ? 30 : 36)
        }
    }

    private var appleMusicHeaderTitle: String {
        if !music.nowPlayingTitle.isEmpty {
            return music.nowPlayingTitle
        }
        return "Apple Music"
    }

    private var appleMusicHeaderSubtitle: String {
        if !music.nowPlayingArtist.isEmpty {
            return music.nowPlayingArtist
        }
        return music.isSystemMusicPlaying
            ? theme.tr("播放中", "Playing", "再生中")
            : theme.tr("點曲庫挑歌或開始播放", "Pick a song or tap Play", "選曲または再生をタップ")
    }

    // MARK: - Apple Music Direct Transport Row

    private var appleMusicTransportRow: some View {
        let visualOrb: CGFloat = compact ? 36 : 38
        let btnWidth: CGFloat = compact ? 40 : SHLayout.minTouchTarget
        return HStack(spacing: compact ? 4 : 6) {
            transportButton(
                symbol: "backward.fill",
                label: theme.tr("上一首", "Previous", "前の曲"),
                visualSize: visualOrb,
                hitWidth: btnWidth
            ) {
                onUserInteraction()
                music.skipToPreviousTrack()
            }

            Button {
                onUserInteraction()
                music.togglePlayPause()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: music.isSystemMusicPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: compact ? 13 : 14, weight: .bold))
                    if !compact {
                        Text(music.isSystemMusicPlaying
                             ? theme.tr("暫停", "Pause", "一時停止")
                             : theme.tr("播放", "Play", "再生"))
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: visualOrb)
                .background(activeAppAccent.gradient, in: Capsule())
                .frame(maxWidth: .infinity, minHeight: SHLayout.minTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            transportButton(
                symbol: "forward.fill",
                label: theme.tr("下一首", "Next", "次の曲"),
                visualSize: visualOrb,
                hitWidth: btnWidth
            ) {
                onUserInteraction()
                music.skipToNextTrack()
            }

            Button {
                onUserInteraction()
                music.registerUserInteraction()
                onOpenMediaLibraryPicker()
            } label: {
                Image(systemName: "music.note.list")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: visualOrb, height: visualOrb)
                    .background(Color.primary.opacity(0.10), in: Circle())
                    .frame(width: btnWidth, height: SHLayout.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(theme.tr("從 Apple Music 曲庫挑歌", "Pick from Apple Music Library", "Apple Musicから選曲"))

            audioRoutePickerOrb(visualSize: visualOrb, hitWidth: btnWidth)
        }
    }

    // MARK: - Shared Subcomponents

    private func collapseButton(layoutHeight: CGFloat) -> some View {
        Button {
            onUserInteraction()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                music.isExpanded = false
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.08), in: Circle())
                .frame(width: SHLayout.minTouchTarget, height: SHLayout.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: SHLayout.minTouchTarget, height: layoutHeight)
        .accessibilityLabel(theme.tr("收合音樂控制", "Collapse Music Controls", "音楽コントロールを閉じる"))
    }

    @ViewBuilder
    private func audioRoutePickerOrb(visualSize: CGFloat, hitWidth: CGFloat = SHLayout.minTouchTarget) -> some View {
        #if canImport(AVKit) && canImport(UIKit)
        SHAudioRoutePickerButton(
            tintColor: theme.effectiveDarkMapMode ? .white : .label,
            activeTintColor: UIColor(activeAppAccent)
        )
        .frame(width: hitWidth, height: SHLayout.minTouchTarget)
        .background {
            Circle()
                .fill(Color.primary.opacity(0.10))
                .frame(width: visualSize, height: visualSize)
        }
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
                Circle()
                    .fill(activeAppAccent.opacity(0.20))
                Image(systemName: music.isAnyAudioPlaying ? "waveform" : music.preferredApp.sfSymbolName)
                    .font(.system(size: size * 0.46, weight: .bold))
                    .foregroundStyle(activeAppAccent)
            }
            .frame(width: size, height: size)
        }
    }

    private func transportButton(
        symbol: String,
        label: String,
        visualSize: CGFloat,
        hitWidth: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: visualSize, height: visualSize)
                .background(Color.primary.opacity(0.10), in: Circle())
                .frame(width: hitWidth, height: SHLayout.minTouchTarget)
                .contentShape(Rectangle())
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
