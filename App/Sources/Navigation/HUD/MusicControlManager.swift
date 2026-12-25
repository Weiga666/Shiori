import Foundation
import SwiftUI
import Observation
import AVFoundation
#if canImport(MediaPlayer)
import MediaPlayer
#endif
#if canImport(UIKit)
import UIKit
#endif
import ShioriMapCoreSwift

/// Supported Waze-style quick-launch music & podcast apps (requires matching `LSApplicationQueriesSchemes` in `Info.plist`).
public enum SHMusicAppShortcut: String, CaseIterable, Codable, Sendable, Identifiable {
    case appleMusic = "apple_music"
    case spotify = "spotify"
    case youtubeMusic = "youtube_music"
    case kkbox = "kkbox"
    case podcasts = "podcasts"

    public static let primarySelectableApps: [SHMusicAppShortcut] = [.appleMusic, .spotify, .youtubeMusic]

    public var id: String { rawValue }

    public var supportsDirectSystemTransport: Bool {
        self == .appleMusic
    }

    public var displayName: String {
        switch self {
        case .appleMusic:   return "Apple Music"
        case .spotify:      return "Spotify"
        case .youtubeMusic: return "YouTube Music"
        case .kkbox:        return "KKBOX"
        case .podcasts:     return "Podcasts"
        }
    }

    public var shortName: String {
        switch self {
        case .appleMusic:   return "Music"
        case .spotify:      return "Spotify"
        case .youtubeMusic: return "YT Music"
        case .kkbox:        return "KKBOX"
        case .podcasts:     return "Podcasts"
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .appleMusic:   return "music.note"
        case .spotify:      return "dot.radiowaves.left.and.right"
        case .youtubeMusic: return "play.circle.fill"
        case .kkbox:        return "waveform.circle.fill"
        case .podcasts:     return "mic.circle.fill"
        }
    }

    public var accentColor: Color {
        switch self {
        case .appleMusic:   return Color(red: 0.98, green: 0.22, blue: 0.38)
        case .spotify:      return Color(red: 0.11, green: 0.73, blue: 0.33)
        case .youtubeMusic: return Color(red: 0.96, green: 0.15, blue: 0.15)
        case .kkbox:        return Color(red: 0.06, green: 0.68, blue: 0.90)
        case .podcasts:     return Color(red: 0.65, green: 0.32, blue: 0.95)
        }
    }

    public var launchURLString: String {
        switch self {
        case .appleMusic:   return "music://"
        case .spotify:      return "spotify://"
        case .youtubeMusic: return "youtubemusic://"
        case .kkbox:        return "kkbox://"
        case .podcasts:     return "podcasts://"
        }
    }

    public var webFallbackURLString: String {
        switch self {
        case .appleMusic:   return "https://music.apple.com"
        case .spotify:      return "https://open.spotify.com"
        case .youtubeMusic: return "https://music.youtube.com"
        case .kkbox:        return "https://www.kkbox.com"
        case .podcasts:     return "https://podcasts.apple.com"
        }
    }

    @MainActor
    public var isInstalled: Bool {
        #if canImport(UIKit)
        guard let url = URL(string: launchURLString) else { return false }
        return UIApplication.shared.canOpenURL(url)
        #else
        return false
        #endif
    }
}

/// Req #8 (v3.2.0): Waze-style HUD Music Controller powered by `MPMusicPlayerController.systemMusicPlayer`,
/// `AVAudioSession.isOtherAudioPlaying`, quick external music app switching, Apple Music library picking,
/// and direct `AVAudioSession` focus/ducking coordination with `AudioPromptManager`.
@MainActor
@Observable
public final class SHMusicControlManager {
    private static let enabledKey = "shiori.music.enabled"
    private static let preferredAppKey = "shiori.music.preferredApp"
    private static let autoShowOtherAudioKey = "shiori.music.autoShowOnOtherAudio"

    public var isMusicControlEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isMusicControlEnabled, forKey: Self.enabledKey)
            if !isMusicControlEnabled {
                isExpanded = false
            }
        }
    }

    public var preferredApp: SHMusicAppShortcut {
        didSet {
            UserDefaults.standard.set(preferredApp.rawValue, forKey: Self.preferredAppKey)
        }
    }

    public var autoShowOnOtherAudio: Bool {
        didSet {
            UserDefaults.standard.set(autoShowOnOtherAudio, forKey: Self.autoShowOtherAudioKey)
        }
    }

    public var isExpanded: Bool = false {
        didSet {
            if isExpanded {
                startExpandedPollingAndAutoCollapse()
            } else {
                stopExpandedPollingAndAutoCollapse()
            }
        }
    }
    public private(set) var nowPlayingTitle: String = ""
    public private(set) var nowPlayingArtist: String = ""
    public private(set) var nowPlayingAlbum: String = ""
    public private(set) var nowPlayingArtwork: UIImage?
    public private(set) var isSystemMusicPlaying: Bool = false
    public private(set) var isOtherAudioPlaying: Bool = false
    public private(set) var isNavigationDuckingAudio: Bool = false
    public private(set) var hasAppleMusicQueueItem: Bool = false
    public private(set) var currentAudioOutputName: String = ""
    public private(set) var installedApps: [SHMusicAppShortcut] = SHMusicAppShortcut.primarySelectableApps

    @ObservationIgnored private var lastArtworkPersistentID: UInt64 = 0
    @ObservationIgnored private var notificationTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var isGeneratingNotifications: Bool = false
    @ObservationIgnored private var expandedRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var autoCollapseTask: Task<Void, Never>?

    /// Pure policy helper: only use `MPMusicPlayerController.systemMusicPlayer` transport controls
    /// when the user selected Apple Music OR Apple Music is already actively playing.
    /// Prevents accidentally waking Apple Music when Spotify / YouTube Music is selected!
    public static func shouldUseAppleMusicTransport(
        preferredApp: SHMusicAppShortcut,
        isSystemMusicPlaying: Bool
    ) -> Bool {
        preferredApp == .appleMusic || isSystemMusicPlaying
    }

    public var isControllingAppleMusic: Bool {
        Self.shouldUseAppleMusicTransport(
            preferredApp: preferredApp,
            isSystemMusicPlaying: isSystemMusicPlaying
        )
    }

    public var isAnyAudioPlaying: Bool {
        isSystemMusicPlaying || isOtherAudioPlaying
    }

    public var shouldShowOnHUD: Bool {
        isMusicControlEnabled || (autoShowOnOtherAudio && isAnyAudioPlaying)
    }

    public init(startMonitoring: Bool = true) {
        self.isMusicControlEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        self.preferredApp = UserDefaults.standard.string(forKey: Self.preferredAppKey)
            .flatMap(SHMusicAppShortcut.init(rawValue:)) ?? .appleMusic
        self.autoShowOnOtherAudio = UserDefaults.standard.object(forKey: Self.autoShowOtherAudioKey) as? Bool ?? true
        if startMonitoring {
            startSystemMonitoring()
        }
    }

    public func reloadFromUserDefaults() {
        isMusicControlEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        preferredApp = UserDefaults.standard.string(forKey: Self.preferredAppKey)
            .flatMap(SHMusicAppShortcut.init(rawValue:)) ?? .appleMusic
        autoShowOnOtherAudio = UserDefaults.standard.object(forKey: Self.autoShowOtherAudioKey) as? Bool ?? true
    }

    public func startSystemMonitoring() {
        refreshInstalledApps()
        #if canImport(MediaPlayer)
        if !isGeneratingNotifications {
            MPMusicPlayerController.systemMusicPlayer.beginGeneratingPlaybackNotifications()
            isGeneratingNotifications = true
        }
        #endif
        installObserversIfNeeded()
        refreshNowPlayingState()
    }

    public func refreshInstalledApps() {
        let detected = SHMusicAppShortcut.primarySelectableApps.filter { $0.isInstalled }
        installedApps = detected.isEmpty ? SHMusicAppShortcut.primarySelectableApps : detected
    }

    public func registerUserInteraction() {
        if isExpanded {
            rescheduleAutoCollapseTimer()
        }
    }

    public func selectPreferredApp(_ app: SHMusicAppShortcut) {
        preferredApp = app
        registerUserInteraction()
        refreshNowPlayingState()
    }

    private func startExpandedPollingAndAutoCollapse() {
        refreshNowPlayingState()
        expandedRefreshTask?.cancel()
        expandedRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.0))
                guard !Task.isCancelled, let self, self.isExpanded else { break }
                self.refreshNowPlayingState()
            }
        }
        rescheduleAutoCollapseTimer()
    }

    private func rescheduleAutoCollapseTimer() {
        autoCollapseTask?.cancel()
        autoCollapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12.0))
            guard !Task.isCancelled, let self, self.isExpanded else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                self.isExpanded = false
            }
        }
    }

    private func stopExpandedPollingAndAutoCollapse() {
        expandedRefreshTask?.cancel()
        expandedRefreshTask = nil
        autoCollapseTask?.cancel()
        autoCollapseTask = nil
    }

    /// Synchronized from `AudioPromptManager.onAudioFocusStateChanged` so HUD reflects ducking cleanly
    /// and re-checks external playback right after navigation audio finishes & releases focus.
    public func handleNavigationAudioFocusChanged(isNavSpeaking: Bool) {
        isNavigationDuckingAudio = isNavSpeaking
        if !isNavSpeaking {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(160))
                self?.refreshNowPlayingState()
            }
        } else {
            isOtherAudioPlaying = AVAudioSession.sharedInstance().isOtherAudioPlaying
        }
    }

    public func refreshNowPlayingState() {
        let session = AVAudioSession.sharedInstance()
        isOtherAudioPlaying = session.isOtherAudioPlaying
        currentAudioOutputName = session.currentRoute.outputs.first?.portName
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #if canImport(MediaPlayer)
        let player = MPMusicPlayerController.systemMusicPlayer
        let playbackState = player.playbackState
        isSystemMusicPlaying = (playbackState == .playing)

        if let item = player.nowPlayingItem {
            hasAppleMusicQueueItem = true
            nowPlayingTitle = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            nowPlayingArtist = item.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            nowPlayingAlbum = item.albumTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let pid = item.persistentID
            if pid != lastArtworkPersistentID {
                lastArtworkPersistentID = pid
                nowPlayingArtwork = item.artwork?.image(at: CGSize(width: 96, height: 96))
            }
        } else {
            hasAppleMusicQueueItem = false
            nowPlayingTitle = ""
            nowPlayingArtist = ""
            nowPlayingAlbum = ""
            if lastArtworkPersistentID != 0 {
                lastArtworkPersistentID = 0
                nowPlayingArtwork = nil
            }
        }
        #endif
    }

    public func togglePlayPause() {
        registerUserInteraction()
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
        guard isControllingAppleMusic else {
            openApp(preferredApp)
            return
        }
        #if canImport(MediaPlayer)
        let player = MPMusicPlayerController.systemMusicPlayer
        if player.nowPlayingItem != nil {
            if player.playbackState == .playing {
                player.pause()
            } else {
                player.play()
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                self?.refreshNowPlayingState()
            }
            return
        }
        player.play()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            self?.refreshNowPlayingState()
            if let self, !self.isSystemMusicPlaying && !self.hasAppleMusicQueueItem {
                self.openApp(.appleMusic)
            }
        }
        #else
        openApp(.appleMusic)
        #endif
    }

    public func skipToNextTrack() {
        registerUserInteraction()
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
        guard isControllingAppleMusic else {
            openApp(preferredApp)
            return
        }
        #if canImport(MediaPlayer)
        let player = MPMusicPlayerController.systemMusicPlayer
        if player.nowPlayingItem != nil {
            player.skipToNextItem()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                self?.refreshNowPlayingState()
            }
            return
        }
        #endif
        openApp(preferredApp)
    }

    public func skipToPreviousTrack() {
        registerUserInteraction()
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
        guard isControllingAppleMusic else {
            openApp(preferredApp)
            return
        }
        #if canImport(MediaPlayer)
        let player = MPMusicPlayerController.systemMusicPlayer
        if player.nowPlayingItem != nil {
            if player.currentPlaybackTime > 4.0 {
                player.skipToBeginning()
            } else {
                player.skipToPreviousItem()
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                self?.refreshNowPlayingState()
            }
            return
        }
        #endif
        openApp(preferredApp)
    }

    #if canImport(MediaPlayer)
    public func requestMediaLibraryPermission() async -> Bool {
        let status = MPMediaLibrary.authorizationStatus()
        if status == .authorized { return true }
        if status == .denied || status == .restricted { return false }
        let granted: Bool = await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { newStatus in
                continuation.resume(returning: newStatus == .authorized)
            }
        }
        return granted
    }

    public func playSelectedMediaCollection(_ collection: MPMediaItemCollection) {
        guard !collection.items.isEmpty else { return }
        let player = MPMusicPlayerController.systemMusicPlayer
        player.setQueue(with: collection)
        player.prepareToPlay()
        player.play()
        preferredApp = .appleMusic
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            self?.refreshNowPlayingState()
        }
    }
    #endif

    public func openApp(_ app: SHMusicAppShortcut) {
        preferredApp = app
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if let schemeURL = URL(string: app.launchURLString), UIApplication.shared.canOpenURL(schemeURL) {
            UIApplication.shared.open(schemeURL)
        } else if let webURL = URL(string: app.webFallbackURLString) {
            UIApplication.shared.open(webURL)
        }
        #endif
    }

    private func installObserversIfNeeded() {
        guard notificationTokens.isEmpty else { return }
        let nc = NotificationCenter.default
        #if canImport(MediaPlayer)
        notificationTokens.append(nc.addObserver(
            forName: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: MPMusicPlayerController.systemMusicPlayer,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNowPlayingState()
            }
        })
        notificationTokens.append(nc.addObserver(
            forName: .MPMusicPlayerControllerPlaybackStateDidChange,
            object: MPMusicPlayerController.systemMusicPlayer,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNowPlayingState()
            }
        })
        #endif
        notificationTokens.append(nc.addObserver(
            forName: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNowPlayingState()
            }
        })
        notificationTokens.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNowPlayingState()
            }
        })
        #if canImport(UIKit)
        notificationTokens.append(nc.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshInstalledApps()
                self?.refreshNowPlayingState()
            }
        })
        #endif
    }
}
