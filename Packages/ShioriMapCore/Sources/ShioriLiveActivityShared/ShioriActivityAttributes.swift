import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// Shared ActivityKit attributes compiled into BOTH `Shiori` and `ShioriLiveActivityExtension`
/// from `ShioriLiveActivityShared` so Dynamic Island & Lock Screen Live Activities stay synchronized.
public struct ShioriActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var modeLabel: String          // "導航中" or "巡航測速"
        public var nextRoad: String           // Upcoming road or current road
        public var maneuverSymbol: String     // SF Symbol name (e.g. "arrow.turn.up.right")
        public var distanceMeters: Int        // Distance to next turn (or camera in cruise mode)
        public var etaMinutes: Int            // Remaining ETA minutes (0 in cruise mode)
        public var speedKmh: Int              // Live speed (km/h)
        public var speedLimitKmh: Int         // Current road / camera speed limit (km/h)
        public var cameraAlertText: String?   // Optional live approaching camera badge

        public init(
            modeLabel: String = "導航中",
            nextRoad: String,
            maneuverSymbol: String,
            distanceMeters: Int,
            etaMinutes: Int,
            speedKmh: Int = 0,
            speedLimitKmh: Int = 0,
            cameraAlertText: String? = nil
        ) {
            self.modeLabel = modeLabel
            self.nextRoad = nextRoad
            self.maneuverSymbol = maneuverSymbol
            self.distanceMeters = distanceMeters
            self.etaMinutes = etaMinutes
            self.speedKmh = speedKmh
            self.speedLimitKmh = speedLimitKmh
            self.cameraAlertText = cameraAlertText
        }
    }

    public var destinationName: String

    public init(destinationName: String) {
        self.destinationName = destinationName
    }
}
#endif
