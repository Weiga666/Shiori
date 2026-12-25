import SwiftUI
#if canImport(MediaPlayer)
import MediaPlayer
#endif
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

/// Req #8 (v3.2.0): Waze-style collapsible Liquid Glass HUD Music Pill & Mini-Player.
/// Adapts cleanly to both Portrait (docked above bottom bar) and Landscape (docked bottom-trailing in open right viewport)
/// with guaranteed zero overlap against Top Banner, Developer Debug Pill, Context Pills, and Junction View!
struct HUDMusicControlPillView: View {
    @Bindable var music: SHMusicControlManager
    let theme: ThemeManager
    let compact: Bool
    var maxExpandedWidth: CGFloat = 320
    var onUserInteraction: () -> Void = {}
    var onOpenMediaLibraryPicker: () -> Void = {}

    private var activeAppAccent: Color {
        music.hasAppleMusicQueueItem ? SHMusicAppShortcut.appleMusic.accentColor : music.preferredApp.accentColor
    }

    private var collapsedHeadline: String {
        if !music.nowPlayingTitle.isEmpty {
            return music.nowPlayingTitle
        }
        if music.isOtherAudioPlaying {
            return theme.tr("\(music.preferredApp.shortName) 播放中", "\(music.preferredApp.shortName) Playing", "\(music.preferredApp.shortName) 再生中")
        }
        return theme.tr("音樂", "Music", "音楽")
    }

    var body: some View {
        if music.isExpanded {
            expandedMiniPlayer
                .frame(maxWidth: maxExpandedWidth)
                .transition(.scale(scale: 0.90, anchor: .bottomLeading).combined(with: .opacity))
        } else {
            collapsedMusicPill
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
        }
    }

    private var collapsedMusicPill: some View {
        HStack(spacing: 7) {
            Button {
                onUserInteraction()
                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                    music.isExpanded = true
                }
            } label: {
                HStack(spacing: 7) {
                    artworkBadge(size: compact ? 26 : 30)

                    VStack(alignment: .leading, spacing: 0.5) {
                        Text(collapsedHeadline)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .frame(maxWidth: compact ? 88 : 122, alignment: .leading)

                        if !music.nowPlayingArtist.isEmpty {
                            Text(music.nowPlayingArtist)
                                .font(.system(size: SHLayout.minReadableFontPt, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: compact ? 88 : 122, alignment: .leading)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                onUserInteraction()
                music.togglePlayPause()
            } label: {
                Image(systemName: music.isAnyAudioPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: compact ? 13 : 14, weight: .bold))
                    .foregroundStyle(music.isAnyAudioPlaying ? activeAppAccent : .primary)
                    .frame(width: compact ? 32 : 36, height: compact ? 32 : 36)
                    .background(Color.primary.opacity(0.08), in: Circle())
                    .shMinimumTouchTarget(minWidth: 38, minHeight: 38)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(music.isAnyAudioPlaying
                ? theme.tr("暫停音樂", "Pause Music", "一時停止")
                : theme.tr("播放音樂", "Play Music", "再生"))
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .padding(.vertical, 4)
        .frame(minHeight: SHLayout.minTouchTarget)
        .shAppleMapsCapsuleGlass(theme, interactive: true)
    }

    private var expandedMiniPlayer: some View {
        let radius = SHLayout.secondaryCardRadius(compact: compact)
        return VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            // Row 1: Artwork + Track Metadata + Collapse Button
            HStack(spacing: 10) {
                artworkBadge(size: compact ? 40 : 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(music.nowPlayingTitle.isEmpty
                         ? (music.isOtherAudioPlaying
                            ? theme.tr("正在播放背景音樂", "External Audio Playing", "外部オーディオ再生中")
                            : theme.tr("尚未選擇播放曲目", "No Track Selected", "再生中の曲なし"))
                         : music.nowPlayingTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        if music.isNavigationDuckingAudio {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        Text(!music.nowPlayingArtist.isEmpty
                             ? music.nowPlayingArtist
                             : (music.isOtherAudioPlaying
                                ? theme.tr("點下方切換或開啟 \(music.preferredApp.displayName)", "Tap below to open \(music.preferredApp.displayName)", "下から \(music.preferredApp.displayName) を開く")
                                : theme.tr("支援 Apple Music 選曲與外部 App 快切", "Apple Music library & quick app switch", "Apple Music選曲・外部アプリ切替対応")))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
                        .shMinimumTouchTarget(minWidth: 38, minHeight: 38)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("收合音樂控制", "Collapse Music Controls", "音楽コントロールを閉じる"))
            }

            // Row 2: Transport Controls (Prev / Play-Pause / Next) + Library Picker
            HStack(spacing: 8) {
                transportButton(symbol: "backward.fill", label: theme.tr("上一首", "Previous", "前の曲")) {
                    onUserInteraction()
                    music.skipToPreviousTrack()
                }

                Button {
                    onUserInteraction()
                    music.togglePlayPause()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: music.isAnyAudioPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 16, weight: .bold))
                        if !compact {
                            Text(music.isAnyAudioPlaying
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
                    onOpenMediaLibraryPicker()
                } label: {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: SHLayout.minTouchTarget, height: SHLayout.minTouchTarget)
                        .background(Color.primary.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("從 Apple Music 曲庫挑歌", "Pick from Apple Music Library", "Apple Musicから選曲"))
            }

            // Row 3: Waze-style Quick Music App Switcher Strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(SHMusicAppShortcut.allCases) { app in
                        let isPreferred = (music.preferredApp == app)
                        Button {
                            onUserInteraction()
                            music.openApp(app)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: app.sfSymbolName)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(isPreferred ? .white : app.accentColor)
                                Text(app.shortName)
                                    .font(.system(size: SHLayout.minReadableFontPt, weight: .semibold))
                                    .foregroundStyle(isPreferred ? .white : .primary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                isPreferred ? app.accentColor : Color.primary.opacity(0.08),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(compact ? 10 : 12)
        .shAppleMapsSheetGlass(theme, cornerRadius: radius)
    }

    @ViewBuilder
    private func artworkBadge(size: CGFloat) -> some View {
        if let img = music.nowPlayingArtwork {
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
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: SHLayout.minTouchTarget, height: SHLayout.minTouchTarget)
                .background(Color.primary.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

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
