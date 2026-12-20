import Foundation
import CoreLocation
import ShioriMapCoreSwift

/// Recommended faster lane derived from official Taiwan Freeway Bureau (TISVCloud `VDLive.xml`)
/// real-time per-lane vehicle detector speeds.
public enum SHFreewayRecommendedLane: String, Sendable, Equatable {
    case inner    // 內側（最左）
    case middle   // 中線（3+ 車道國道）
    case outer    // 外側（最右）
    case balanced // 車速相當 / 順暢
}

/// Live per-lane speed snapshot for the upcoming Taiwan national freeway segment ahead of the vehicle.
public struct SHFreewayLaneSpeedAdvisory: Sendable, Equatable {
    public let highwayCode: String               // e.g. "N5", "N1", "N1H", "N3"
    public let highwayDisplayName: String        // e.g. "國道5號", "國道1號", "五楊高架"
    public let directionCode: String             // "N", "S", "E", "W"
    public let directionLabel: String            // "北上", "南下", "東向", "西向"
    public let sectionTitle: String              // e.g. "前方雪山隧道", "雪山隧道內", "國道1號 南下"
    public let innerSpeedKmh: Int?               // LaneID 0 (左側／內側)
    public let middleSpeedKmh: Int?              // Middle lanes on 3+ lane freeways (nil on 2-lane)
    public let outerSpeedKmh: Int?               // Last LaneType=1 lane (右側／外側)
    public let recommendedLane: SHFreewayRecommendedLane
    public let speedDeltaKmh: Int                // Fastest vs slowest valid lane difference
    public let sampleCount: Int
    public let observedAt: Date
    public let isHsuehshanTunnelApproach: Bool
    public let isInsideNoLaneChangeTunnel: Bool
    public let distanceToTunnelPortalMeters: Double?

    public var isTwoLane: Bool {
        middleSpeedKmh == nil
    }

    public var observedTimeShortText: String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: observedAt)
    }

    public func recommendationBadgeText(language: SHAppLanguage) -> String {
        if isInsideNoLaneChangeTunnel {
            switch language {
            case .traditionalChinese: return "禁止變換車道"
            case .english: return "No Lane Change"
            case .japanese: return "車線変更禁止"
            }
        }
        switch recommendedLane {
        case .inner:
            switch language {
            case .traditionalChinese: return "內側較快 (左)"
            case .english: return "Inner Faster (L)"
            case .japanese: return "内側が速い (左)"
            }
        case .middle:
            switch language {
            case .traditionalChinese: return "中線較快"
            case .english: return "Middle Faster"
            case .japanese: return "中央が速い"
            }
        case .outer:
            switch language {
            case .traditionalChinese: return "外側較快 (右)"
            case .english: return "Outer Faster (R)"
            case .japanese: return "外側が速い (右)"
            }
        case .balanced:
            switch language {
            case .traditionalChinese: return "車速相當"
            case .english: return "Even Speed"
            case .japanese: return "車線差なし"
            }
        }
    }
}

/// One parsed mainline Vehicle Detector station from `tisvcloud.freeway.gov.tw/history/motc20/VDLive.xml`.
public struct SHMainlineVDSample: Sendable, Equatable {
    public let highwayCode: String   // e.g. "N5", "N1", "N1H", "N3"
    public let directionCode: String // "N", "S", "E", "W"
    public let mileageKm: Double     // e.g. 15.478
    public let innerSpeedKmh: Int?
    public let middleSpeedKmh: Int?
    public let outerSpeedKmh: Int?
    public let laneCount: Int

    public init(
        highwayCode: String,
        directionCode: String,
        mileageKm: Double,
        innerSpeedKmh: Int?,
        middleSpeedKmh: Int?,
        outerSpeedKmh: Int?,
        laneCount: Int
    ) {
        self.highwayCode = highwayCode
        self.directionCode = directionCode
        self.mileageKm = mileageKm
        self.innerSpeedKmh = innerSpeedKmh
        self.middleSpeedKmh = middleSpeedKmh
        self.outerSpeedKmh = outerSpeedKmh
        self.laneCount = laneCount
    }
}

/// Parsed snapshot of all Taiwan national freeway mainline VD speeds.
public struct SHFreewayVDLiveSnapshot: Sendable, Equatable {
    public let observedAt: Date
    public let stations: [SHMainlineVDSample]

    public init(observedAt: Date, stations: [SHMainlineVDSample]) {
        self.observedAt = observedAt
        self.stations = stations
    }
}

/// Serverless, zero-API-key Taiwan Freeway Bureau (`tisvcloud.freeway.gov.tw/history/motc20/VDLive.xml`)
/// real-time per-lane speed service (~119 KB gzipped, updated every 1 minute).
/// Covers ALL Taiwan national freeways (`國1/2/3/4/5/6/8/10`, `國2甲/3甲`, `汐五/五楊高架`) with dedicated
/// Hsuehshan Tunnel (`國道5號雪山隧道`) pre-entry lane selection intelligence.
public actor LiveFreewayLaneSpeedService {
    public static let shared = LiveFreewayLaneSpeedService()

    public static let vdLiveEndpoint = URL(string: "https://tisvcloud.freeway.gov.tw/history/motc20/VDLive.xml")!

    /// Freshness ceiling (15 minutes) matching `tw.live` staleness safety guard.
    public static let maxObservationAgeSeconds: TimeInterval = 15 * 60
    /// Minimum interval between network refreshes while on/approaching a freeway.
    public static let cacheTTLSeconds: TimeInterval = 60

    private var cachedSnapshot: SHFreewayVDLiveSnapshot?
    private var lastFetchAttempt: Date?
    private var inFlightTask: Task<SHFreewayVDLiveSnapshot?, Never>?

    public init() {}

    /// Fetches (or returns cached <= 60s) official Freeway Bureau `VDLive.xml` snapshot.
    public func latestSnapshot(forceRefresh: Bool = false, now: Date = Date()) async -> SHFreewayVDLiveSnapshot? {
        if !forceRefresh,
           let cached = cachedSnapshot,
           let last = lastFetchAttempt,
           now.timeIntervalSince(last) < Self.cacheTTLSeconds {
            return cached
        }
        if !forceRefresh,
           let last = lastFetchAttempt,
           cachedSnapshot == nil,
           now.timeIntervalSince(last) < 20.0 {
            return nil
        }
        if let running = inFlightTask {
            return await running.value
        }

        lastFetchAttempt = now
        let task = Task<SHFreewayVDLiveSnapshot?, Never> {
            await Self.downloadAndParseVDLive()
        }
        inFlightTask = task
        let result = await task.value
        inFlightTask = nil
        if let result {
            cachedSnapshot = result
            lastFetchAttempt = Date()
        }
        return result ?? cachedSnapshot
    }

    public func clearCache() {
        cachedSnapshot = nil
        lastFetchAttempt = nil
    }

    private static func downloadAndParseVDLive() async -> SHFreewayVDLiveSnapshot? {
        var req = URLRequest(url: vdLiveEndpoint)
        req.timeoutInterval = 10.0
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        req.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                return nil
            }
            let parsed = parseVDLiveXML(data: data)
            return parsed.stations.isEmpty ? nil : parsed
        } catch {
            return nil
        }
    }

    // MARK: - Deterministic XML Parser (Testable Offline)

    /// Parses official MOTC/Freeway Bureau `VDLive.xml` into mainline-only per-lane speed samples.
    public static func parseVDLiveXML(data: Data, fallbackDate: Date = Date()) -> SHFreewayVDLiveSnapshot {
        final class Delegate: NSObject, XMLParserDelegate {
            var observedAt: Date?
            var stations: [SHMainlineVDSample] = []

            private var inVDLive = false
            private var inLane = false
            private var buffer = ""

            private var vdid = ""
            private var status = -1
            private var currentLaneID = -1
            private var currentLaneType = 1
            private var currentLaneSpeed = -99
            private var lanes: [(id: Int, type: Int, speed: Int)] = []

            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
                buffer = ""
                if elementName == "VDLive" {
                    inVDLive = true
                    vdid = ""
                    status = -1
                    lanes.removeAll(keepingCapacity: true)
                } else if inVDLive && elementName == "Lane" {
                    inLane = true
                    currentLaneID = -1
                    currentLaneType = 1
                    currentLaneSpeed = -99
                }
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                buffer.append(string)
            }

            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
                let val = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !inVDLive {
                    if elementName == "UpdateTime", observedAt == nil {
                        observedAt = LiveFreewayLaneSpeedService.parseIso8601Date(val)
                    }
                    buffer = ""
                    return
                }

                if inLane {
                    switch elementName {
                    case "LaneID":
                        currentLaneID = Int(val) ?? -1
                    case "LaneType":
                        currentLaneType = Int(val) ?? 1
                    case "Speed":
                        currentLaneSpeed = Int(Double(val) ?? -99)
                    case "Lane":
                        inLane = false
                        if currentLaneID >= 0 {
                            lanes.append((currentLaneID, currentLaneType, currentLaneSpeed))
                        }
                    default:
                        break
                    }
                } else {
                    switch elementName {
                    case "VDID":
                        vdid = val
                    case "Status":
                        status = Int(val) ?? -1
                    case "VDLive":
                        inVDLive = false
                        if status == 0,
                           let parsedID = LiveFreewayLaneSpeedService.parseMainlineVDID(vdid) {
                            let regularLanes = lanes
                                .filter { $0.type == 1 }
                                .sorted { $0.id < $1.id }
                            if regularLanes.count >= 2 {
                                let validSpeed: (Int) -> Int? = { s in (s > 0 && s <= 180) ? s : nil }
                                let inner = validSpeed(regularLanes[0].speed)
                                let outer = validSpeed(regularLanes[regularLanes.count - 1].speed)
                                var middle: Int? = nil
                                if regularLanes.count >= 3 {
                                    let midVals = regularLanes[1..<(regularLanes.count - 1)].compactMap { validSpeed($0.speed) }
                                    if !midVals.isEmpty {
                                        middle = Int((Double(midVals.reduce(0, +)) / Double(midVals.count)).rounded())
                                    }
                                }
                                if inner != nil || middle != nil || outer != nil {
                                    stations.append(SHMainlineVDSample(
                                        highwayCode: parsedID.highwayCode,
                                        directionCode: parsedID.directionCode,
                                        mileageKm: parsedID.mileageKm,
                                        innerSpeedKmh: inner,
                                        middleSpeedKmh: middle,
                                        outerSpeedKmh: outer,
                                        laneCount: regularLanes.count
                                    ))
                                }
                            }
                        }
                    default:
                        break
                    }
                }
                buffer = ""
            }
        }

        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return SHFreewayVDLiveSnapshot(
            observedAt: delegate.observedAt ?? fallbackDate,
            stations: delegate.stations
        )
    }

    /// Parses mainline VDID format `VD-<HW>-<DIR>-<KM>-M-...` (rejects `-I-`, `-O-`, `-R-`, `-L-` ramps/local).
    public static func parseMainlineVDID(_ vdid: String) -> (highwayCode: String, directionCode: String, mileageKm: Double)? {
        let parts = vdid.split(separator: "-")
        guard parts.count >= 5, parts[0] == "VD" else { return nil }
        let hw = String(parts[1]).uppercased()
        let dir = String(parts[2]).uppercased()
        guard dir == "N" || dir == "S" || dir == "E" || dir == "W" else { return nil }
        guard String(parts[4]).uppercased() == "M" else { return nil }
        guard let km = Double(parts[3]), km >= 0.0 && km <= 450.0 else { return nil }
        return (hw, dir, km)
    }

    private static func parseIso8601Date(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let dt = iso.date(from: raw) { return dt }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }

    // MARK: - Taiwan Freeway Identification & Mileage Resolution

    public struct FreewayContext: Sendable, Equatable {
        public let highwayCode: String
        public let displayName: String
        public let directionCode: String
        public let directionLabel: String
        public let mileageKm: Double?
        public let isElevatedExpressDeck: Bool
    }

    /// Maps Shiori road telemetry (`routeNumber`, `roadName`, `routeDirection`, `mileageKm`, `heading`, `coordinate`)
    /// to a canonical Taiwan national freeway code + direction. Returns `nil` for non-freeway roads.
    public static func identifyFreewayContext(
        routeNumber: String,
        roadName: String,
        routeDirection: String,
        mileageKm: Double?,
        headingDegrees: Double,
        coordinate: CLLocationCoordinate2D
    ) -> FreewayContext? {
        let rn = routeNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = roadName.trimmingCharacters(in: .whitespacesAndNewlines)

        let matched: (code: String, label: String, isEastWest: Bool, isElevatedDeck: Bool)? = {
            if rn == "國道5號" || name.contains("雪山隧道") || name.contains("蔣渭水") || name.contains("國道5號") || name.contains("國道五號") {
                return ("N5", "國道5號", false, false)
            }
            if rn == "國道1號" || name.contains("五股楊梅") || name.contains("汐止五股") || name.contains("中山高速") || name.contains("國道1號") {
                let isViaduct = name.contains("五股楊梅") || name.contains("汐止五股")
                return (isViaduct ? "N1H" : "N1", isViaduct ? "國道1號高架" : "國道1號", false, isViaduct)
            }
            if rn == "國道2甲" || name.contains("國道2甲") {
                return ("N2A", "國道2甲", true, false)
            }
            if rn == "國道2號" || name.contains("桃園環線") || name.contains("機場支線") || name.contains("國道2號") {
                return ("N2", "國道2號", true, false)
            }
            if rn == "國道3甲" || name.contains("國道3甲") {
                return ("N3A", "國道3甲", true, false)
            }
            if rn == "國道3號" || name.contains("福爾摩沙") || name.contains("國道3號") {
                return ("N3", "國道3號", false, false)
            }
            if rn == "國道4號" || name.contains("台中環線") || name.contains("臺中環線") || name.contains("國道4號") {
                return ("N4", "國道4號", true, false)
            }
            if rn == "國道6號" || name.contains("水沙連") || name.contains("國道6號") {
                return ("N6", "國道6號", true, false)
            }
            if rn == "國道8號" || name.contains("台南支線") || name.contains("臺南支線") || name.contains("國道8號") {
                return ("N8", "國道8號", true, false)
            }
            if rn == "國道10號" || name.contains("高雄支線") || name.contains("國道10號") {
                return ("N10", "國道10號", true, false)
            }
            return nil
        }()

        guard let m = matched else { return nil }

        let dirCode: String
        let dirLabel: String
        if routeDirection.contains("北") {
            dirCode = "N"; dirLabel = "北上"
        } else if routeDirection.contains("南") {
            dirCode = "S"; dirLabel = "南下"
        } else if routeDirection.contains("東") {
            dirCode = "E"; dirLabel = "東向"
        } else if routeDirection.contains("西") {
            dirCode = "W"; dirLabel = "西向"
        } else {
            let normHdg = ((headingDegrees.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
            if m.isEastWest {
                if normHdg >= 0.0 && normHdg < 180.0 {
                    dirCode = "E"; dirLabel = "東向"
                } else {
                    dirCode = "W"; dirLabel = "西向"
                }
            } else {
                if normHdg >= 90.0 && normHdg < 270.0 {
                    dirCode = "S"; dirLabel = "南下"
                } else {
                    dirCode = "N"; dirLabel = "北上"
                }
            }
        }

        let resolvedKm: Double? = mileageKm ?? (m.code == "N5" ? estimateFreeway5MileageKm(coordinate: coordinate) : nil)
        return FreewayContext(
            highwayCode: m.code,
            displayName: m.label,
            directionCode: dirCode,
            directionLabel: dirLabel,
            mileageKm: resolvedKm,
            isElevatedExpressDeck: m.isElevatedDeck
        )
    }

    /// Reference coordinate-to-mileage estimator for Freeway 5 (Nangang 0K -> Pinglin 14.5K -> Hsuehshan Tunnel 15.3K..28.2K -> Suao 54K)
    /// so drivers approaching Freeway 5 or entering from ramps immediately receive Hsuehshan Tunnel lane speeds.
    public static func estimateFreeway5MileageKm(coordinate: CLLocationCoordinate2D) -> Double? {
        guard coordinate.latitude >= 24.55 && coordinate.latitude <= 25.08 &&
              coordinate.longitude >= 121.55 && coordinate.longitude <= 121.90 else {
            return nil
        }
        let anchors: [(km: Double, lat: Double, lon: Double)] = [
            (0.0,  25.0344, 121.6254), // 南港系統
            (4.0,  24.9960, 121.6480), // 石碇
            (14.5, 24.9405, 121.7130), // 坪林
            (15.3, 24.9368, 121.7190), // 雪山隧道北口
            (21.7, 24.8920, 121.7620), // 雪山隧道中段
            (28.2, 24.8470, 121.8050), // 雪山隧道南口
            (30.0, 24.8325, 121.8020), // 頭城
            (38.0, 24.7650, 121.7870), // 宜蘭
            (46.0, 24.6880, 121.7970), // 羅東
            (54.0, 24.6180, 121.8320)  // 蘇澳
        ]
        var bestKm = 0.0
        var bestDist = Double.greatestFiniteMagnitude
        let cosLat = cos(coordinate.latitude * .pi / 180.0)
        for i in 0..<(anchors.count - 1) {
            let a = anchors[i]
            let b = anchors[i + 1]
            let ax = a.lon * 111_320.0 * cosLat, ay = a.lat * 111_132.0
            let bx = b.lon * 111_320.0 * cosLat, by = b.lat * 111_132.0
            let px = coordinate.longitude * 111_320.0 * cosLat, py = coordinate.latitude * 111_132.0
            let vx = bx - ax, vy = by - ay
            let lenSq = vx * vx + vy * vy
            let t = lenSq > 1.0 ? Swift.max(0.0, Swift.min(1.0, ((px - ax) * vx + (py - ay) * vy) / lenSq)) : 0.0
            let projX = ax + vx * t, projY = ay + vy * t
            let d = hypot(px - projX, py - projY)
            if d < bestDist {
                bestDist = d
                bestKm = a.km + (b.km - a.km) * t
            }
        }
        return bestDist <= 3_500.0 ? bestKm : nil
    }

    // MARK: - Core Lane Speed Recommendation Engine (All Taiwan Freeways + Hsuehshan Tunnel)

    /// Computes a real-time lane-speed advisory for the upcoming freeway corridor ahead of the driver.
    /// Returns `nil` if data is stale (> 15 min) or fewer than 2 valid VD readings exist ahead.
    public static func resolveAdvisory(
        snapshot: SHFreewayVDLiveSnapshot,
        context: FreewayContext,
        now: Date = Date()
    ) -> SHFreewayLaneSpeedAdvisory? {
        let age = now.timeIntervalSince(snapshot.observedAt)
        guard age >= -120.0 && age <= maxObservationAgeSeconds else { return nil }
        guard let km = context.mileageKm else { return nil }

        let increasingKm = (context.directionCode == "S" || context.directionCode == "E")

        // Special Hsuehshan Tunnel intelligence on Freeway 5 (15.1K .. 28.3K)
        var isHsuehshanApproach = false
        var isInsideNoLaneChange = false
        var portalDistanceMeters: Double? = nil
        var sectionTitle = "\(context.displayName) \(context.directionLabel)"
        let windowRange: ClosedRange<Double>

        if context.highwayCode == "N5" {
            if context.directionCode == "S" && km >= 3.0 && km < 15.25 {
                // Southbound approaching Hsuehshan Tunnel (石碇～坪林進洞前) -> show full tunnel live speeds!
                isHsuehshanApproach = true
                portalDistanceMeters = Swift.max(0.0, (15.3 - km) * 1000.0)
                sectionTitle = "前方雪山隧道"
                windowRange = 15.0...28.4
            } else if context.directionCode == "N" && km > 28.15 && km <= 39.0 {
                // Northbound approaching Hsuehshan Tunnel (宜蘭～頭城進洞前) -> show full tunnel live speeds!
                isHsuehshanApproach = true
                portalDistanceMeters = Swift.max(0.0, (km - 28.2) * 1000.0)
                sectionTitle = "前方雪山隧道"
                windowRange = 15.0...28.4
            } else if km >= 15.25 && km <= 28.15 {
                // Already inside Hsuehshan Tunnel (strict double white line — NO lane change!)
                isInsideNoLaneChange = true
                sectionTitle = "雪山隧道內"
                windowRange = increasingKm ? (km...(Swift.min(28.4, km + 10.0))) : ((Swift.max(15.0, km - 10.0))...km)
            } else {
                windowRange = increasingKm ? (km...(km + 6.5)) : (Swift.max(0.0, km - 6.5)...km)
            }
        } else {
            windowRange = increasingKm ? (km...(km + 6.5)) : (Swift.max(0.0, km - 6.5)...km)
        }

        func matchingStations(code: String, range: ClosedRange<Double>) -> [SHMainlineVDSample] {
            snapshot.stations.filter {
                $0.highwayCode == code &&
                $0.directionCode == context.directionCode &&
                range.contains($0.mileageKm)
            }
        }

        var matched = matchingStations(code: context.highwayCode, range: windowRange)
        // Widen search window slightly to 11 km if sparse on rural freeway stretches (e.g. N6/N4/N10)
        if matched.count < 2 && !isHsuehshanApproach && !isInsideNoLaneChange {
            let wider = increasingKm ? (km...(km + 11.0)) : (Swift.max(0.0, km - 11.0)...km)
            matched = matchingStations(code: context.highwayCode, range: wider)
        }
        // Fallback from N1H (elevated viaduct) to N1 if N1H has no stations in range
        if matched.isEmpty && context.highwayCode == "N1H" {
            matched = matchingStations(code: "N1", range: windowRange)
        }

        guard !matched.isEmpty else { return nil }

        let innerVals = matched.compactMap(\.innerSpeedKmh)
        let middleVals = matched.compactMap(\.middleSpeedKmh)
        let outerVals = matched.compactMap(\.outerSpeedKmh)

        let totalSamples = innerVals.count + middleVals.count + outerVals.count
        guard totalSamples >= 2 else { return nil }

        let innerAvg: Int? = innerVals.isEmpty ? nil : Int((Double(innerVals.reduce(0, +)) / Double(innerVals.count)).rounded())
        let outerAvg: Int? = outerVals.isEmpty ? nil : Int((Double(outerVals.reduce(0, +)) / Double(outerVals.count)).rounded())
        let majorityThreePlus = matched.filter { $0.laneCount >= 3 }.count > (matched.count / 2)
        let middleAvg: Int? = (majorityThreePlus && !middleVals.isEmpty)
            ? Int((Double(middleVals.reduce(0, +)) / Double(middleVals.count)).rounded())
            : nil

        // Require at least 2 distinct lanes with live readings to compare
        let candidates: [(SHFreewayRecommendedLane, Int)] = [
            innerAvg.map { (.inner, $0) },
            middleAvg.map { (.middle, $0) },
            outerAvg.map { (.outer, $0) }
        ].compactMap { $0 }
        guard candidates.count >= 2 else { return nil }

        let sorted = candidates.sorted { $0.1 > $1.1 }
        let fastest = sorted[0]
        let secondFastest = sorted[1]
        let slowest = sorted[sorted.count - 1]
        let maxSpread = fastest.1 - slowest.1
        let leadOverSecond = fastest.1 - secondFastest.1

        // Free-flowing (>= 90 km/h across all lanes) requires >= 6 km/h delta; congested/moderate requires >= 4 km/h
        let minDeltaRequired = (slowest.1 >= 90) ? 6 : 4
        let recommended: SHFreewayRecommendedLane
        if isInsideNoLaneChange {
            recommended = .balanced
        } else if leadOverSecond >= minDeltaRequired {
            recommended = fastest.0
        } else if candidates.count == 3 && maxSpread >= (minDeltaRequired + 2) && leadOverSecond >= 2 {
            recommended = fastest.0
        } else {
            recommended = .balanced
        }

        return SHFreewayLaneSpeedAdvisory(
            highwayCode: context.highwayCode,
            highwayDisplayName: context.displayName,
            directionCode: context.directionCode,
            directionLabel: context.directionLabel,
            sectionTitle: sectionTitle,
            innerSpeedKmh: innerAvg,
            middleSpeedKmh: middleAvg,
            outerSpeedKmh: outerAvg,
            recommendedLane: recommended,
            speedDeltaKmh: maxSpread,
            sampleCount: totalSamples,
            observedAt: snapshot.observedAt,
            isHsuehshanTunnelApproach: isHsuehshanApproach,
            isInsideNoLaneChangeTunnel: isInsideNoLaneChange,
            distanceToTunnelPortalMeters: portalDistanceMeters
        )
    }

    // MARK: - Voice Guidance Clause Builders (P3 Preview Suffix & Proactive Freeway Advisory)

    /// Compact suffix appended directly onto an existing P3 maneuver preview (e.g. entering freeway / tunnel)
    /// when a clear faster lane exists and does not conflict with mandatory turn/exit lanes.
    public static func previewVoiceSuffixTokens(
        advisory: SHFreewayLaneSpeedAdvisory,
        language: SHVoiceLanguage
    ) -> [SHVoiceToken] {
        guard !advisory.isInsideNoLaneChangeTunnel,
              advisory.recommendedLane != .balanced,
              advisory.speedDeltaKmh >= 4 else {
            return []
        }
        let text: String
        switch language {
        case .traditionalChinese:
            switch advisory.recommendedLane {
            case .inner:  text = "內側車道較快，建議行駛內側車道"
            case .middle: text = "中線車道較快，建議行駛中線車道"
            case .outer:  text = "外側車道較快，建議行駛外側車道"
            case .balanced: return []
            }
        case .english:
            switch advisory.recommendedLane {
            case .inner:  text = "the inner lane is faster, consider the left lane"
            case .middle: text = "the middle lane is faster"
            case .outer:  text = "the outer lane is faster, consider the right lane"
            case .balanced: return []
            }
        case .japanese:
            switch advisory.recommendedLane {
            case .inner:  text = "追い越し車線がスムーズです"
            case .middle: text = "中央車線がスムーズです"
            case .outer:  text = "走行車線がスムーズです"
            case .balanced: return []
            }
        }
        return [SHVoiceToken(slotID: nil, text: text, pauseAfter: false)]
    }

    /// Standalone P3 freeway lane-speed advisory spoken ahead of Hsuehshan Tunnel (~1.5 km before portal)
    /// or when a major lane speed difference (>= 8 km/h) emerges on any Taiwan national freeway mainline.
    public static func standaloneVoiceAdvisoryTokens(
        advisory: SHFreewayLaneSpeedAdvisory,
        language: SHVoiceLanguage
    ) -> [SHVoiceToken] {
        let suffix = previewVoiceSuffixTokens(advisory: advisory, language: language)
        guard !suffix.isEmpty else { return [] }

        let prefixText: String
        switch language {
        case .traditionalChinese:
            prefixText = advisory.isHsuehshanTunnelApproach ? "前方雪山隧道" : "前方\(advisory.highwayDisplayName)"
        case .english:
            prefixText = advisory.isHsuehshanTunnelApproach ? "Approaching Hsuehshan Tunnel" : "Ahead on \(advisory.highwayCode)"
        case .japanese:
            prefixText = advisory.isHsuehshanTunnelApproach ? "まもなく雪山トンネルです" : "前方の高速道路"
        }

        return [SHVoiceToken(slotID: nil, text: prefixText, pauseAfter: true)] + suffix
    }
}
