import Foundation
import UIKit
import ShioriLiveActivityShared
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Manages Dynamic Island & Lock Screen Live Activities using `ShioriLiveActivityShared.ShioriActivityAttributes`
/// backed by `ShioriLiveActivityExtension` (WidgetKit Extension).
/// 100% compatible with Free Personal Apple ID & SideStore (`pushType: nil` — zero Push Notification entitlement!).
///
/// Bug #9 Fix:
/// - `endSynchronouslyForTermination()` flushes `activity.end(nil, dismissalPolicy: .immediate)` inside
///   `UIApplicationDelegate.applicationWillTerminate(_:)` so swiping the app closed removes Dynamic Island & Lock Screen!
/// - Uses a 20-second `staleDate` heartbeat (refreshed every <= 6s while running) so even an abrupt OS Jetsam kill
///   transitions the Live Activity into an expired state cleanly.
@MainActor
public final class NavLiveActivityController {
    public static let shared = NavLiveActivityController()

    #if canImport(ActivityKit)
    private var currentActivity: Activity<ShioriActivityAttributes>?
    private var lastUpdateTimestamp: TimeInterval = 0
    private var lastSignature: String = ""
    #endif

    private init() {}

    public func startOrUpdate(
        destination: String,
        modeLabel: String = "導航中",
        nextRoad: String,
        maneuverSymbol: String,
        distanceMeters: Int,
        etaMinutes: Int,
        speedKmh: Int = 0,
        speedLimitKmh: Int = 0,
        cameraAlertText: String? = nil
    ) {
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let state = ShioriActivityAttributes.ContentState(
            modeLabel: modeLabel,
            nextRoad: nextRoad.isEmpty ? "繼續行駛" : nextRoad,
            maneuverSymbol: maneuverSymbol,
            distanceMeters: max(0, distanceMeters),
            etaMinutes: max(0, etaMinutes),
            speedKmh: max(0, speedKmh),
            speedLimitKmh: max(0, speedLimitKmh),
            cameraAlertText: cameraAlertText
        )

        let now = Date().timeIntervalSince1970
        let importantSig = "\(modeLabel)|\(state.nextRoad)|\(maneuverSymbol)|\(state.etaMinutes)|\(cameraAlertText ?? "")"
        let staleDeadline = Date().addingTimeInterval(45)

        if let activity = currentActivity {
            // v1.0.21 Thermal Fix: Throttle routine Live Activity IPC wakeups to 4.0s (immediate on road/turn/ETA/camera change)
            if importantSig == lastSignature && (now - lastUpdateTimestamp) < 4.0 {
                return
            }
            lastSignature = importantSig
            lastUpdateTimestamp = now
            Task {
                await activity.update(ActivityContent(state: state, staleDate: staleDeadline))
            }
        } else {
            // Clean up any stale activities left over from a prior terminated session
            for stale in Activity<ShioriActivityAttributes>.activities {
                Task { await stale.end(nil, dismissalPolicy: .immediate) }
            }
            let attrs = ShioriActivityAttributes(destinationName: destination.isEmpty ? modeLabel : destination)
            currentActivity = try? Activity.request(
                attributes: attrs,
                content: ActivityContent(state: state, staleDate: staleDeadline),
                pushType: nil // Local-only updates: zero paid Push Notification entitlement needed!
            )
            lastSignature = importantSig
            lastUpdateTimestamp = now
        }
        #endif
    }

    public func end() {
        #if canImport(ActivityKit)
        let active = currentActivity
        currentActivity = nil
        lastSignature = ""
        lastUpdateTimestamp = 0
        if let active {
            Task {
                await active.end(nil, dismissalPolicy: .immediate)
            }
        }
        for stale in Activity<ShioriActivityAttributes>.activities {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
        #endif
    }

    /// Bug #9 Fix: Synchronously dispatches `.end(nil, dismissalPolicy: .immediate)` to `activityd`
    /// during `applicationWillTerminate(_:)` before iOS destroys the process, preventing orphaned Dynamic Island banners.
    public func endSynchronouslyForTermination() {
        #if canImport(ActivityKit)
        currentActivity = nil
        lastSignature = ""
        lastUpdateTimestamp = 0
        guard !Activity<ShioriActivityAttributes>.activities.isEmpty else { return }

        let sem = DispatchSemaphore(value: 0)
        let bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "EndShioriLiveActivities") {
            sem.signal()
        }
        Task.detached(priority: .userInitiated) {
            for activity in Activity<ShioriActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1.5)
        if bgTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskID)
        }
        #endif
    }
}
