import XCTest
@testable import Shiori

/// T-20270103-02: Deterministic unit tests verifying `AudioPromptManager` navigation/safety queue
/// arbitration, non-dropping of P4 post-maneuver & early-P3 follow-ups, P2 overwrite protection,
/// `cancelStaleNavigationPrompt(completedStepIndex:)` stale step purging & same-frame state consistency,
/// and 12.0s `pendingNavFollowUp` TTL.
final class AudioPromptQueueArbitrationTests: XCTestCase {

    // MARK: - Helpers

    @MainActor
    private final class TestClock {
        var now: TimeInterval
        init(now: TimeInterval) { self.now = now }
    }

    @MainActor
    private func withTestManager(
        initialNow: TimeInterval = 1_700_000_000.0,
        _ body: (AudioPromptManager, TestClock) throws -> Void
    ) rethrows {
        let profilesKey = "shiori.voice.deviceProfiles.v1"
        let savedProfilesRaw = UserDefaults.standard.string(forKey: profilesKey)
        let mgr = AudioPromptManager()
        let savedVoiceVolume = mgr.voiceVolume
        let savedMediaVolume = mgr.mediaVoiceVolume
        let savedCallVolume = mgr.phoneCallVoiceVolume
        let savedLanguage = mgr.voiceLanguage
        let savedPackID = mgr.activePackID
        let savedEasterEggs = mgr.enableEasterEggVoices
        let savedMuted = mgr.isMuted

        defer {
            mgr.stopAllPlayback()
            mgr.suppressAsyncPlaybackForTesting = false
            mgr.voiceVolume = savedVoiceVolume
            mgr.mediaVoiceVolume = savedMediaVolume
            mgr.phoneCallVoiceVolume = savedCallVolume
            mgr.voiceLanguage = savedLanguage
            mgr.activePackID = savedPackID
            mgr.enableEasterEggVoices = savedEasterEggs
            mgr.isMuted = savedMuted
            if let savedProfilesRaw {
                UserDefaults.standard.set(savedProfilesRaw, forKey: profilesKey)
            } else {
                UserDefaults.standard.removeObject(forKey: profilesKey)
            }
        }

        mgr.stopAllPlayback()
        mgr.suppressAsyncPlaybackForTesting = true
        mgr.isMuted = false
        mgr.voiceVolume = 1.0
        mgr.mediaVoiceVolume = 1.0
        mgr.phoneCallVoiceVolume = 1.0
        mgr.voiceLanguage = .traditionalChinese
        mgr.activePackID = nil
        mgr.enableEasterEggVoices = false

        let clock = TestClock(now: initialNow)
        mgr.nowProvider = { clock.now }

        try body(mgr, clock)
    }

    private func navTokens(_ text: String, slotID: String? = nil) -> [SHVoiceToken] {
        [SHVoiceToken(slotID: slotID, text: text, pauseAfter: false)]
    }

    private func safetyTokens(_ text: String = "前方有測速照相，限速 50 公里") -> [SHVoiceToken] {
        [SHVoiceToken(slotID: nil, text: text, pauseAfter: false)]
    }

    /// Minimal valid 16-bit mono PCM WAV (24 kHz, 10ms silence) for testing custom-clip Easter Egg gating.
    private func makeMinimalValidWavData() -> Data {
        let sampleRate: UInt32 = 24_000
        let sampleCount: UInt32 = 240
        let dataBytes: UInt32 = sampleCount * 2
        let riffChunkSize: UInt32 = 36 + dataBytes
        var data = Data()
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        var le = riffChunkSize.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        var fmtSize = UInt32(16).littleEndian
        withUnsafeBytes(of: &fmtSize) { data.append(contentsOf: $0) }
        var audioFmt = UInt16(1).littleEndian
        withUnsafeBytes(of: &audioFmt) { data.append(contentsOf: $0) }
        var channels = UInt16(1).littleEndian
        withUnsafeBytes(of: &channels) { data.append(contentsOf: $0) }
        var sr = sampleRate.littleEndian
        withUnsafeBytes(of: &sr) { data.append(contentsOf: $0) }
        var byteRate = (sampleRate * 2).littleEndian
        withUnsafeBytes(of: &byteRate) { data.append(contentsOf: $0) }
        var blockAlign = UInt16(2).littleEndian
        withUnsafeBytes(of: &blockAlign) { data.append(contentsOf: $0) }
        var bitsPerSample = UInt16(16).littleEndian
        withUnsafeBytes(of: &bitsPerSample) { data.append(contentsOf: $0) }
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        var dSize = dataBytes.littleEndian
        withUnsafeBytes(of: &dSize) { data.append(contentsOf: $0) }
        data.append(Data(count: Int(dataBytes)))
        return data
    }

    // MARK: - 1. P4 Post-Maneuver Must Never Be Dropped Behind Safety or Active Speech

    @MainActor
    func testP4PostManeuverQueuesBehindActiveSafetyAndPlaysNext() {
        withTestManager { mgr, _ in
            // Active standard safety alert (speed camera, P3)
            mgr.enqueueSafetyTokens(safetyTokens("前方有測速照相"), priority: .p3Preview, protected: false, cameraID: 101)
            XCTAssertTrue(mgr.debugIsPlayingQueue)
            XCTAssertTrue(mgr.debugActiveIsSafetyAlert)
            XCTAssertEqual(mgr.debugActivePriority, .p3Preview)

            // Post-maneuver P4 arrives while camera alert is speaking -> MUST queue into pendingNavFollowUp
            mgr.enqueueNavigationTokens(
                navTokens("繼續行駛 500 公尺後右轉"),
                priority: .p4PostManeuver,
                stepRouteIndex: 4
            )
            XCTAssertEqual(mgr.debugPendingNavPriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 4)
            XCTAssertEqual(mgr.debugPendingNavFirstText, "繼續行駛 500 公尺後右轉")

            // When camera alert finishes, P4 seamlessly becomes active
            let advanced = mgr.debugCompleteActiveItemAndAdvance()
            XCTAssertTrue(advanced)
            XCTAssertFalse(mgr.debugActiveIsSafetyAlert)
            XCTAssertEqual(mgr.debugActivePriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugActiveStepRouteIndex, 4)
            XCTAssertTrue(mgr.debugActiveIsPostManeuverSegmentEntry)
            XCTAssertEqual(mgr.debugActiveFirstText, "繼續行駛 500 公尺後右轉")
            XCTAssertNil(mgr.debugPendingNavPriority)
        }
    }

    @MainActor
    func testP4PostManeuverQueuesBehindProtectedSafetyAlert() {
        withTestManager { mgr, _ in
            // Protected safety alert (e.g. overspeed deceleration warning)
            mgr.enqueueSafetyTokens(safetyTokens("請減速，前方固定測速"), priority: .p2PreManeuver, protected: true, cameraID: 202)
            XCTAssertTrue(mgr.debugActiveIsSafetyAlert)
            XCTAssertTrue(mgr.debugActiveIsProtected)

            // P4 arrives during protected safety alert -> MUST NOT be dropped
            mgr.enqueueNavigationTokens(
                navTokens("繼續行駛 1 公里後靠左"),
                priority: .p4PostManeuver,
                stepRouteIndex: 5
            )
            XCTAssertEqual(mgr.debugPendingNavPriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 5)

            // Protected safety alert finishes -> P4 plays next
            XCTAssertTrue(mgr.debugCompleteActiveItemAndAdvance())
            XCTAssertEqual(mgr.debugActivePriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugActiveStepRouteIndex, 5)
            XCTAssertEqual(mgr.debugActiveFirstText, "繼續行駛 1 公里後靠左")
        }
    }

    @MainActor
    func testP4PostManeuverQueuesBehindPreviousNavigationPromptButNotArrival() {
        withTestManager { mgr, _ in
            // Previous navigation speech (e.g. P2 finishing) is still active
            mgr.enqueueNavigationTokens(navTokens("前方路口右轉"), priority: .p2PreManeuver, stepRouteIndex: 2)
            XCTAssertEqual(mgr.debugActivePriority, .p2PreManeuver)

            // Incoming P4 for step 3 -> queues instead of dropping
            mgr.enqueueNavigationTokens(navTokens("繼續行駛 400 公尺後左轉"), priority: .p4PostManeuver, stepRouteIndex: 3)
            XCTAssertEqual(mgr.debugPendingNavPriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 3)

            // Previous speech finishes -> P4 plays next
            XCTAssertTrue(mgr.debugCompleteActiveItemAndAdvance())
            XCTAssertEqual(mgr.debugActivePriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugActiveFirstText, "繼續行駛 400 公尺後左轉")

            // Active P1 arrival MUST NOT queue a P4 behind it
            mgr.enqueueNavigationTokens(navTokens("目的地在右側"), priority: .p1Arrival, stepRouteIndex: 9)
            XCTAssertEqual(mgr.debugActivePriority, .p1Arrival)
            mgr.enqueueNavigationTokens(navTokens("不應排隊的 P4"), priority: .p4PostManeuver, stepRouteIndex: 9)
            XCTAssertNil(mgr.debugPendingNavPriority)
        }
    }

    // MARK: - 2. Post-Maneuver Early-P3 (`isPostManeuverEntry == true`) Must Never Be Dropped

    @MainActor
    func testPostManeuverEarlyP3QueuesBehindActiveGeneralAndProtectedSpeech() {
        withTestManager { mgr, _ in
            // Active general navigation speech (non-safety)
            mgr.enqueueNavigationTokens(navTokens("前方路口左轉"), priority: .p2PreManeuver, stepRouteIndex: 1)
            XCTAssertFalse(mgr.debugActiveIsSafetyAlert)

            // Early-P3 (`isPostManeuverEntry: true`) arrives while non-safety speech is active -> MUST queue
            mgr.enqueueNavigationTokens(
                navTokens("150 公尺後右轉"),
                priority: .p3Preview,
                isPostManeuverEntry: true,
                stepRouteIndex: 2
            )
            XCTAssertEqual(mgr.debugPendingNavPriority, .p3Preview)
            XCTAssertTrue(mgr.debugPendingNavIsPostManeuverEntry)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 2)

            // Active prompt finishes -> early-P3 plays next
            XCTAssertTrue(mgr.debugCompleteActiveItemAndAdvance())
            XCTAssertEqual(mgr.debugActivePriority, .p3Preview)
            XCTAssertTrue(mgr.debugActiveIsPostManeuverSegmentEntry)
            XCTAssertEqual(mgr.debugActiveFirstText, "150 公尺後右轉")

            // Contrast: general non-entry P3 (`isPostManeuverEntry: false`) MUST NOT interrupt or queue behind active post-maneuver speech
            mgr.enqueueNavigationTokens(
                navTokens("不應打斷動作後語音的一般 P3"),
                priority: .p3Preview,
                isPostManeuverEntry: false,
                stepRouteIndex: 2
            )
            XCTAssertNil(mgr.debugPendingNavPriority)

            // Protected safety alert + early-P3 -> MUST also queue
            mgr.stopAllPlayback()
            mgr.enqueueSafetyTokens(safetyTokens("前方科技執法"), priority: .p2PreManeuver, protected: true, cameraID: 303)
            mgr.enqueueNavigationTokens(
                navTokens("200 公尺後左轉"),
                priority: .p3Preview,
                isPostManeuverEntry: true,
                stepRouteIndex: 3
            )
            XCTAssertEqual(mgr.debugPendingNavPriority, .p3Preview)
            XCTAssertTrue(mgr.debugPendingNavIsPostManeuverEntry)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 3)
        }
    }

    // MARK: - 3. Queued P2 Must Never Be Overwritten by P3 / P4 / Easter Egg

    @MainActor
    func testQueuedP2IsProtectedAgainstP3P4AndEasterEggOverwrites() throws {
        try withTestManager { mgr, _ in
            // Create a real minimal temporary custom pack containing `egg_depart.wav` so `canPlayEasterEggVoice` is authentically true.
            var pack = mgr.createNewPack(name: "QueueTestPack", author: "Test")
            defer { mgr.deletePack(pack.id) }
            let wavURL = mgr.folderURL(for: pack.id).appendingPathComponent("egg_depart.wav")
            try makeMinimalValidWavData().write(to: wavURL, options: .atomic)
            pack.slotFiles["egg_depart"] = "egg_depart.wav"
            mgr.saveManifest(pack)
            mgr.activePackID = pack.id
            mgr.enableEasterEggVoices = true
            XCTAssertTrue(mgr.canPlayEasterEggVoice(for: "egg_depart"))

            // Active safety alert (non-protected P3)
            mgr.enqueueSafetyTokens(safetyTokens("前方固定測速"), priority: .p3Preview, protected: false, cameraID: 404)

            // Soft-yield P2 for step 3 into pendingNavFollowUp
            mgr.enqueueNavigationTokens(
                navTokens("紅綠燈右轉"),
                priority: .p2PreManeuver,
                allowSoftYield: true,
                isUrgentPreempt: false,
                stepRouteIndex: 3
            )
            XCTAssertEqual(mgr.debugPendingNavPriority, .p2PreManeuver)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 3)
            XCTAssertEqual(mgr.debugPendingNavFirstText, "紅綠燈右轉")

            // 3a. General P3 for same step MUST NOT overwrite queued P2
            mgr.enqueueNavigationTokens(
                navTokens("300 公尺後右轉"),
                priority: .p3Preview,
                isPostManeuverEntry: false,
                stepRouteIndex: 3
            )
            XCTAssertEqual(mgr.debugPendingNavPriority, .p2PreManeuver)
            XCTAssertEqual(mgr.debugPendingNavFirstText, "紅綠燈右轉")

            // 3b. Early-P3 for same step MUST NOT overwrite queued P2
            mgr.enqueueNavigationTokens(
                navTokens("250 公尺後右轉"),
                priority: .p3Preview,
                isPostManeuverEntry: true,
                stepRouteIndex: 3
            )
            XCTAssertEqual(mgr.debugPendingNavPriority, .p2PreManeuver)
            XCTAssertEqual(mgr.debugPendingNavFirstText, "紅綠燈右轉")

            // 3c. P4 for same step MUST NOT overwrite queued P2
            mgr.enqueueNavigationTokens(
                navTokens("繼續行駛 500 公尺後右轉"),
                priority: .p4PostManeuver,
                stepRouteIndex: 3
            )
            XCTAssertEqual(mgr.debugPendingNavPriority, .p2PreManeuver)
            XCTAssertEqual(mgr.debugPendingNavFirstText, "紅綠燈右轉")

            // 3d. Easter Egg with `allowQueueIfBusy: true` MUST NOT overwrite queued P2
            mgr.enqueueEasterEggPrompt(slotID: "egg_depart", cooldownSeconds: 0.0, allowQueueIfBusy: true)
            XCTAssertEqual(mgr.debugPendingNavPriority, .p2PreManeuver)
            XCTAssertEqual(mgr.debugPendingNavFirstText, "紅綠燈右轉")

            // 3e. Strictly newer step (step 4 > step 3) P4 MAY replace stale older-step P2
            mgr.enqueueNavigationTokens(
                navTokens("繼續行駛 800 公尺後左轉"),
                priority: .p4PostManeuver,
                stepRouteIndex: 4
            )
            XCTAssertEqual(mgr.debugPendingNavPriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 4)
            XCTAssertEqual(mgr.debugPendingNavFirstText, "繼續行駛 800 公尺後左轉")
        }
    }

    // MARK: - 4. `cancelStaleNavigationPrompt(completedStepIndex:)` & Same-Frame Race

    @MainActor
    func testCancelStaleNavigationPromptPurgesOldStepPendingAndAllowsSameFrameP4() {
        withTestManager { mgr, _ in
            // Step 3 P3 is active and another stale step 3 P2 is queued
            mgr.enqueueNavigationTokens(navTokens("步驟3執行中"), priority: .p3Preview, stepRouteIndex: 3)
            mgr.enqueueNavigationTokens(navTokens("步驟3過期P2"), priority: .p2PreManeuver, allowSoftYield: true, stepRouteIndex: 3)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 3)

            // Vehicle completes step 3 -> cancels active step 3 AND purges step 3 pendingNavFollowUp
            mgr.cancelStaleNavigationPrompt(completedStepIndex: 3)
            XCTAssertNil(mgr.debugPendingNavPriority)
            XCTAssertFalse(mgr.debugIsPlayingQueue)
            XCTAssertNil(mgr.debugActivePriority)
            XCTAssertNil(mgr.debugActiveStepRouteIndex)

            // Same-frame P4 for step 4 starts immediately without being pushed to busy!
            mgr.enqueueNavigationTokens(navTokens("步驟4動作後播報"), priority: .p4PostManeuver, stepRouteIndex: 4)
            XCTAssertTrue(mgr.debugIsPlayingQueue)
            XCTAssertEqual(mgr.debugActivePriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugActiveStepRouteIndex, 4)
            XCTAssertEqual(mgr.debugActiveFirstText, "步驟4動作後播報")
        }
    }

    @MainActor
    func testCancelStaleNavigationPromptPreservesNewerStepPendingNavAndPendingSafety() {
        withTestManager { mgr, _ in
            // Case A: Active step 3 nav + queued step 4 P4 -> step 4 is preserved and synchronously promoted
            mgr.enqueueNavigationTokens(navTokens("步驟3舊語音"), priority: .p2PreManeuver, stepRouteIndex: 3)
            mgr.enqueueNavigationTokens(navTokens("步驟4動作後"), priority: .p4PostManeuver, stepRouteIndex: 4)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 4)

            mgr.cancelStaleNavigationPrompt(completedStepIndex: 3)
            XCTAssertTrue(mgr.debugIsPlayingQueue)
            XCTAssertFalse(mgr.debugActiveIsSafetyAlert)
            XCTAssertEqual(mgr.debugActivePriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugActiveStepRouteIndex, 4)
            XCTAssertEqual(mgr.debugActiveFirstText, "步驟4動作後")
            XCTAssertNil(mgr.debugPendingNavPriority)

            // Case B: Active step 3 nav + stale step 3 pendingNav + valid pendingSafety ->
            // stale step 3 nav is purged, pendingSafety is synchronously promoted, and same-frame step 4 P4 queues cleanly
            mgr.stopAllPlayback()
            mgr.enqueueNavigationTokens(navTokens("步驟3舊導航"), priority: .p3Preview, stepRouteIndex: 3)
            mgr.enqueueNavigationTokens(navTokens("步驟3舊P2"), priority: .p2PreManeuver, allowSoftYield: true, stepRouteIndex: 3)
            mgr.enqueueSafetyTokens(safetyTokens("前方區間測速起點"), priority: .p3Preview, deferBehindActiveNavigation: true, expiresAfterSeconds: 6.0, cameraID: 505)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 3)
            XCTAssertEqual(mgr.debugPendingSafetyCameraID, 505)

            mgr.cancelStaleNavigationPrompt(completedStepIndex: 3)
            XCTAssertNil(mgr.debugPendingNavPriority)
            XCTAssertTrue(mgr.debugIsPlayingQueue)
            XCTAssertTrue(mgr.debugActiveIsSafetyAlert)
            XCTAssertEqual(mgr.debugActivePriority, .p3Preview)
            XCTAssertNil(mgr.debugPendingSafetyCameraID)

            // Same-frame step 4 P4 sees consistent `activeIsSafetyAlert == true` and queues cleanly into pendingNavFollowUp
            mgr.enqueueNavigationTokens(navTokens("步驟4接續播報"), priority: .p4PostManeuver, stepRouteIndex: 4)
            XCTAssertEqual(mgr.debugPendingNavPriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 4)
        }
    }

    @MainActor
    func testCancelStaleNavigationPromptPurgesStalePendingEvenDuringActiveSafetyAlert() {
        withTestManager { mgr, _ in
            // Active safety alert + stale step 3 pendingNav
            mgr.enqueueSafetyTokens(safetyTokens("前方測速照相"), priority: .p3Preview, protected: true, cameraID: 606)
            mgr.enqueueNavigationTokens(navTokens("步驟3過期轉彎"), priority: .p2PreManeuver, allowSoftYield: true, stepRouteIndex: 3)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 3)

            // Completing step 3 MUST purge stale step 3 pendingNav WITHOUT interrupting active safety alert
            mgr.cancelStaleNavigationPrompt(completedStepIndex: 3)
            XCTAssertTrue(mgr.debugIsPlayingQueue)
            XCTAssertTrue(mgr.debugActiveIsSafetyAlert)
            XCTAssertNil(mgr.debugPendingNavPriority)

            // Active safety alert + newer step 4 pendingNav -> MUST preserve step 4 pendingNav
            mgr.enqueueNavigationTokens(navTokens("步驟4新語音"), priority: .p4PostManeuver, stepRouteIndex: 4)
            mgr.cancelStaleNavigationPrompt(completedStepIndex: 3)
            XCTAssertTrue(mgr.debugActiveIsSafetyAlert)
            XCTAssertEqual(mgr.debugPendingNavPriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 4)

            // Backward-compatible zero-argument call still cancels active stale nav prompt
            mgr.stopAllPlayback()
            mgr.enqueueNavigationTokens(navTokens("舊版無參數呼叫測試"), priority: .p2PreManeuver, stepRouteIndex: 2)
            mgr.cancelStaleNavigationPrompt()
            XCTAssertFalse(mgr.debugIsPlayingQueue)
            XCTAssertNil(mgr.debugActivePriority)
        }
    }

    @MainActor
    func testCancelStaleNavigationPromptWithStepIndexPreservesStandaloneEasterEgg() throws {
        try withTestManager { mgr, _ in
            // Prepare a minimal custom pack containing `egg_rest_break.wav` (step-less standalone Easter Egg)
            var pack = mgr.createNewPack(name: "StandaloneEggTestPack", author: "Test")
            defer { mgr.deletePack(pack.id) }
            let wavURL = mgr.folderURL(for: pack.id).appendingPathComponent("egg_rest_break.wav")
            try makeMinimalValidWavData().write(to: wavURL, options: .atomic)
            pack.slotFiles["egg_rest_break"] = "egg_rest_break.wav"
            mgr.saveManifest(pack)
            mgr.activePackID = pack.id
            mgr.enableEasterEggVoices = true
            XCTAssertTrue(mgr.canPlayEasterEggVoice(for: "egg_rest_break"))

            // Start standalone Easter Egg (`activeStepRouteIndex == nil`)
            mgr.enqueueEasterEggPrompt(slotID: "egg_rest_break", cooldownSeconds: 0.0, allowQueueIfBusy: false)
            XCTAssertTrue(mgr.debugIsPlayingQueue)
            XCTAssertEqual(mgr.debugActivePriority, .p4PostManeuver)
            XCTAssertNil(mgr.debugActiveStepRouteIndex)
            XCTAssertEqual(mgr.debugActiveFirstText, "egg_rest_break.wav")

            // Queue a stale step 3 P2 behind the active standalone Easter Egg
            mgr.enqueueNavigationTokens(
                navTokens("步驟3過期轉彎"),
                priority: .p2PreManeuver,
                allowSoftYield: true,
                stepRouteIndex: 3
            )
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 3)

            // Crossing step 3 MUST purge stale step 3 pendingNavFollowUp while preserving the active standalone Easter Egg
            mgr.cancelStaleNavigationPrompt(completedStepIndex: 3)
            XCTAssertNil(mgr.debugPendingNavPriority)
            XCTAssertTrue(mgr.debugIsPlayingQueue)
            XCTAssertNil(mgr.debugActiveStepRouteIndex)
            XCTAssertEqual(mgr.debugActiveFirstText, "egg_rest_break.wav")

            // A newer step 4 pendingNav queued behind the Easter Egg MUST also be preserved across step 3 completion
            mgr.enqueueNavigationTokens(
                navTokens("步驟4動作後播報"),
                priority: .p4PostManeuver,
                stepRouteIndex: 4
            )
            mgr.cancelStaleNavigationPrompt(completedStepIndex: 3)
            XCTAssertTrue(mgr.debugIsPlayingQueue)
            XCTAssertEqual(mgr.debugActiveFirstText, "egg_rest_break.wav")
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 4)
        }
    }

    // MARK: - 5. `pendingNavFollowUp` TTL = 12.0 Seconds (9s Valid, 13s Expired)

    @MainActor
    func testPendingNavFollowUpTTLIsTwelveSeconds() {
        let t0: TimeInterval = 1_700_000_000.0
        withTestManager(initialNow: t0) { mgr, clock in
            // Active safety alert, enqueue P2 nav follow-up at t0
            mgr.enqueueSafetyTokens(safetyTokens("前方固定測速"), priority: .p3Preview, protected: false, cameraID: 707)
            mgr.enqueueNavigationTokens(navTokens("前方右轉"), priority: .p2PreManeuver, allowSoftYield: true, stepRouteIndex: 6)
            XCTAssertEqual(mgr.debugPendingNavExpiresAt ?? 0.0, t0 + 12.0, accuracy: 0.001)

            // At t0 + 9.0s -> NOT expired
            clock.now = t0 + 9.0
            mgr.debugPurgeExpiredPendingFollowUps()
            XCTAssertEqual(mgr.debugPendingNavPriority, .p2PreManeuver)
            XCTAssertEqual(mgr.debugPendingNavStepRouteIndex, 6)

            // Completing safety alert at t0 + 9.0s still plays the queued P2
            XCTAssertTrue(mgr.debugCompleteActiveItemAndAdvance())
            XCTAssertEqual(mgr.debugActivePriority, .p2PreManeuver)
            XCTAssertEqual(mgr.debugActiveFirstText, "前方右轉")

            // Enqueue P4 follow-up at t1 = t0 + 100.0s, advance to t1 + 13.0s -> EXPIRED
            let t1 = t0 + 100.0
            clock.now = t1
            mgr.enqueueNavigationTokens(navTokens("繼續行駛 500 公尺後左轉"), priority: .p4PostManeuver, stepRouteIndex: 7)
            XCTAssertEqual(mgr.debugPendingNavPriority, .p4PostManeuver)
            XCTAssertEqual(mgr.debugPendingNavExpiresAt ?? 0.0, t1 + 12.0, accuracy: 0.001)

            clock.now = t1 + 13.0
            mgr.debugPurgeExpiredPendingFollowUps()
            XCTAssertNil(mgr.debugPendingNavPriority)
            XCTAssertFalse(mgr.debugCompleteActiveItemAndAdvance())
            XCTAssertFalse(mgr.debugIsPlayingQueue)
        }
    }
}
