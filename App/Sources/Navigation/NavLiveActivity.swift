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
/// - Uses a 45-second `staleDate` refreshed at 1 Hz when driving state changes (and every 20s as a stationary heartbeat)
///   with serialized IPC draining so Dynamic Island & Lock Screen stay smoothly in sync without out-of-order overwrites.
@MainActor
public final class NavLiveActivityController {
    public static let shared = NavLiveActivityController()

    /// Routine Dynamic Island / Lock Screen refresh cadence when speed, distance, or speed limit changes (1 Hz).
    nonisolated public static let routineUpdateIntervalSeconds: TimeInterval = 1.0
    /// Keep-alive heartbeat cadence when stationary with identical state (conserves `activityd` budget).
    nonisolated public static let heartbeatRefreshIntervalSeconds: TimeInterval = 20.0

    #if canImport(ActivityKit)
    private struct PendingActivityUpdate: Sendable {
        let activityID: String
        let state: ShioriActivityAttributes.ContentState
        let staleDate: Date
    }

    private var currentActivityID: String?
    private var lastUpdateTimestamp: TimeInterval = 0
    private var lastSignature: String = ""
    private var lastSentState: ShioriActivityAttributes.ContentState?
    private var queuedUpdate: PendingActivityUpdate?
    private var updateDrainTask: Task<Void, Never>?
    private var drainGeneration: UInt64 = 0
    #endif

    private init() {}

    /// Whether a Shiori Live Activity is currently active in `ActivityKit`.
    public var hasActiveActivity: Bool {
        #if canImport(ActivityKit)
        guard let activeID = currentActivityID else { return false }
        return Activity<ShioriActivityAttributes>.activities.contains(where: { $0.id == activeID })
        #else
        return false
        #endif
    }

    /// Pure Live Activity IPC dispatch policy (v3.4.1 — 1 Hz live updates with stationary IPC conservation):
    /// - First dispatch (`!hasPreviousState`) or important metadata change (`importantChanged`) dispatches immediately.
    /// - Identical state (`!stateChanged`) only dispatches on the `heartbeatRefreshIntervalSeconds` (20s) keep-alive cadence
    ///   to refresh `staleDate` without burning `activityd` budget while stopped at 0 km/h.
    /// - Changed dynamic state (`stateChanged`, e.g., speed/distance/speedLimit) dispatches at `routineUpdateIntervalSeconds` (1.0s).
    nonisolated public static func shouldDispatchUpdate(
        hasPreviousState: Bool,
        stateChanged: Bool,
        importantChanged: Bool,
        elapsedSeconds: TimeInterval
    ) -> Bool {
        guard hasPreviousState else { return true }
        if importantChanged { return true }
        if !stateChanged {
            return elapsedSeconds >= heartbeatRefreshIntervalSeconds
        }
        return elapsedSeconds >= routineUpdateIntervalSeconds
    }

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

        if let activeID = currentActivityID,
           Activity<ShioriActivityAttributes>.activities.contains(where: { $0.id == activeID }) {
            let importantChanged = (importantSig != lastSignature)
            let stateChanged = (lastSentState != state)
            let elapsed = now - lastUpdateTimestamp
            guard Self.shouldDispatchUpdate(
                hasPreviousState: lastSentState != nil,
                stateChanged: stateChanged,
                importantChanged: importantChanged,
                elapsedSeconds: elapsed
            ) else {
                return
            }
            lastSignature = importantSig
            lastUpdateTimestamp = now
            lastSentState = state
            enqueueSerializedUpdate(
                PendingActivityUpdate(activityID: activeID, state: state, staleDate: staleDeadline)
            )
        } else {
            cancelPendingUpdates()
            // Clean up any stale activities left over from a prior terminated session
            let staleIDs = Set(Activity<ShioriActivityAttributes>.activities.map(\.id))
            if !staleIDs.isEmpty {
                Task.detached(priority: .utility) {
                    for stale in Activity<ShioriActivityAttributes>.activities where staleIDs.contains(stale.id) {
                        await stale.end(nil, dismissalPolicy: .immediate)
                    }
                }
            }
            let attrs = ShioriActivityAttributes(destinationName: destination.isEmpty ? modeLabel : destination)
            let created = try? Activity.request(
                attributes: attrs,
                content: ActivityContent(state: state, staleDate: staleDeadline),
                pushType: nil // Local-only updates: zero paid Push Notification entitlement needed!
            )
            currentActivityID = created?.id
            if created != nil {
                lastSignature = importantSig
                lastUpdateTimestamp = now
                lastSentState = state
            } else {
                lastSignature = ""
                lastUpdateTimestamp = 0
                lastSentState = nil
            }
        }
        #endif
    }

    public func end() {
        #if canImport(ActivityKit)
        cancelPendingUpdates()
        currentActivityID = nil
        lastSignature = ""
        lastUpdateTimestamp = 0
        lastSentState = nil
        Task.detached(priority: .userInitiated) {
            for activity in Activity<ShioriActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }

    /// Bug #9 Fix: Synchronously dispatches `.end(nil, dismissalPolicy: .immediate)` to `activityd`
    /// during `applicationWillTerminate(_:)` before iOS destroys the process, preventing orphaned Dynamic Island banners.
    public func endSynchronouslyForTermination() {
        #if canImport(ActivityKit)
        cancelPendingUpdates()
        currentActivityID = nil
        lastSignature = ""
        lastUpdateTimestamp = 0
        lastSentState = nil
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

    #if canImport(ActivityKit)
    private func enqueueSerializedUpdate(_ pending: PendingActivityUpdate) {
        queuedUpdate = pending
        guard updateDrainTask == nil else { return }
        drainGeneration &+= 1
        let generation = drainGeneration
        updateDrainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.drainGeneration == generation {
                    self.updateDrainTask = nil
                }
            }
            while let next = self.queuedUpdate {
                self.queuedUpdate = nil
                await Self.performActivityUpdate(next)
                if Task.isCancelled { break }
            }
        }
    }

    private func cancelPendingUpdates() {
        drainGeneration &+= 1
        queuedUpdate = nil
        updateDrainTask?.cancel()
        updateDrainTask = nil
    }

    nonisolated private static func performActivityUpdate(_ pending: PendingActivityUpdate) async {
        if let activity = Activity<ShioriActivityAttributes>.activities.first(where: { $0.id == pending.activityID }) {
            await activity.update(ActivityContent(state: pending.state, staleDate: pending.staleDate))
        }
    }
    #endif
}
