import Foundation
import CoreLocation
import ShioriMapCoreSwift

/// Recommended faster lane derived from official Taiwan Freeway Bureau (TISVCloud `VDLive.xml`)
/// real-time per-lane vehicle detector speeds (with `tw.live` JSON automatic fallback for Freeway 5).
public enum SHFreewayRecommendedLane: String, Sendable, Equatable {
    case inner    // 內側（最左）
    case middle   // 中線（3+ 車道隧道）
    case outer    // 外側（最右）
    case balanced // 車速相當 / 順暢
}

/// Live per-lane speed snapshot for an approaching or active Taiwan national freeway tunnel.
public struct SHFreewayLaneSpeedAdvisory: Sendable, Equatable {
    public let highwayCode: String               // e.g. "N5", "N3", "N4", "N6"
    public let highwayDisplayName: String        // e.g. "國道5號", "國道3號"
    public let tunnelName: String                // e.g. "雪山隧道", "彭山隧道", "木柵隧道"
    public let directionCode: String             // "N", "S", "E", "W"
    public let directionLabel: String            // "北上", "南下", "東向", "西向"
    public let sectionTitle: String              // e.g. "前方雪山隧道", "雪山隧道內"
    public let innerSpeedKmh: Int?               // LaneID 0 (左側／內側)
    public let middleSpeedKmh: Int?              // Middle lane(s) on 3+ lane tunnels (nil on 2-lane)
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
        observedAt.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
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
    public let highwayCode: String   // e.g. "N5", "N3", "N4", "N6"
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

/// Parsed snapshot of Taiwan national freeway mainline VD speeds.
public struct SHFreewayVDLiveSnapshot: Sendable, Equatable {
    public let observedAt: Date
    public let stations: [SHMainlineVDSample]

    public init(observedAt: Date, stations: [SHMainlineVDSample]) {
        self.observedAt = observedAt
        self.stations = stations
    }
}

/// Static specification of major Taiwan national freeway tunnels equipped with per-lane VD sensors.
public struct SHFreewayTunnelSpec: Sendable, Equatable {
    public let name: String
    public let highwayCode: String
    public let highwayDisplayName: String
    public let isEastWest: Bool
    public let startKm: Double
    public let endKm: Double
    public let approachWindowKm: Double
    public let isHsuehshan: Bool
    public let noLaneChangeInside: Bool
}

/// Serverless, zero-API-key Taiwan Freeway Tunnel per-lane speed service:
/// 1. Primary: Official Freeway Bureau TISVCloud `VDLive.xml` (per-lane `LaneID=0/1/2...`, updated every 1 min)
///    covering ALL 15 major VD-equipped Taiwan freeway tunnels (雪山、彭山、石碇、木柵、福德、新店、安坑、蘭潭、中寮、國姓1/2號、埔里、豐原1/3號、基隆隧道).
/// 2. Fallback (Freeway 5): `https://tw.live/national-highway/5/guide/?act=get_traffic` JSON if TISVCloud is unreachable.
/// Strictly scoped to TUNNELS ONLY (returns `nil` on open non-tunnel freeway stretches).
public actor LiveFreewayLaneSpeedService {
    public static let shared = LiveFreewayLaneSpeedService()

    public static let vdLiveEndpoint = URL(string: "https://tisvcloud.freeway.gov.tw/history/motc20/VDLive.xml")!
    public static let twLiveN5FallbackEndpoint = URL(string: "https://tw.live/national-highway/5/guide/?act=get_traffic")!

    /// Freshness ceiling (15 minutes) matching `tw.live` staleness safety guard.
    public static let maxObservationAgeSeconds: TimeInterval = 15 * 60
    /// Minimum interval between network refreshes while approaching/inside a freeway tunnel.
    public static let cacheTTLSeconds: TimeInterval = 60

    /// Official Taiwan freeway tunnels confirmed to carry live per-lane VD sensors in Freeway Bureau `VDLive.xml`.
    public static let tunnelCatalog: [SHFreewayTunnelSpec] = [
        // 國道5號 (蔣渭水高速公路)
        SHFreewayTunnelSpec(name: "雪山隧道",   highwayCode: "N5", highwayDisplayName: "國道5號", isEastWest: false, startKm: 15.2,  endKm: 28.2,  approachWindowKm: 12.0, isHsuehshan: true,  noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "彭山隧道",   highwayCode: "N5", highwayDisplayName: "國道5號", isEastWest: false, startKm: 8.0,   endKm: 11.9,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "石碇隧道",   highwayCode: "N5", highwayDisplayName: "國道5號", isEastWest: false, startKm: 4.6,   endKm: 7.4,   approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        // 國道3號 (福爾摩沙高速公路)
        SHFreewayTunnelSpec(name: "基隆隧道",   highwayCode: "N3", highwayDisplayName: "國道3號", isEastWest: false, startKm: 4.2,   endKm: 5.5,   approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "福德隧道",   highwayCode: "N3", highwayDisplayName: "國道3號", isEastWest: false, startKm: 17.0,  endKm: 18.8,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "木柵隧道",   highwayCode: "N3", highwayDisplayName: "國道3號", isEastWest: false, startKm: 21.8,  endKm: 23.7,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "新店隧道",   highwayCode: "N3", highwayDisplayName: "國道3號", isEastWest: false, startKm: 29.3,  endKm: 30.6,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "安坑隧道",   highwayCode: "N3", highwayDisplayName: "國道3號", isEastWest: false, startKm: 33.4,  endKm: 34.0,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "蘭潭隧道",   highwayCode: "N3", highwayDisplayName: "國道3號", isEastWest: false, startKm: 292.9, endKm: 294.2, approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "中寮隧道",   highwayCode: "N3", highwayDisplayName: "國道3號", isEastWest: false, startKm: 378.0, endKm: 379.9, approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        // 國道4號 (台中環線)
        SHFreewayTunnelSpec(name: "豐原1號隧道", highwayCode: "N4", highwayDisplayName: "國道4號", isEastWest: true,  startKm: 19.3,  endKm: 21.2,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "豐原3號隧道", highwayCode: "N4", highwayDisplayName: "國道4號", isEastWest: true,  startKm: 24.1,  endKm: 25.7,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        // 國道6號 (水沙連高速公路)
        SHFreewayTunnelSpec(name: "國姓1號隧道", highwayCode: "N6", highwayDisplayName: "國道6號", isEastWest: true,  startKm: 17.5,  endKm: 20.1,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "國姓2號隧道", highwayCode: "N6", highwayDisplayName: "國道6號", isEastWest: true,  startKm: 24.4,  endKm: 25.0,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "埔里隧道",   highwayCode: "N6", highwayDisplayName: "國道6號", isEastWest: true,  startKm: 27.6,  endKm: 29.0,  approachWindowKm: 3.5,  isHsuehshan: false, noLaneChangeInside: true)
    ]

    private var cachedSnapshot: SHFreewayVDLiveSnapshot?
    private var lastFetchAttempt: Date?
    private var inFlightTask: Task<SHFreewayVDLiveSnapshot?, Never>?

    public init() {}

    /// Fetches (or returns cached <= 60s) official Freeway Bureau `VDLive.xml`,
    /// automatically falling back to `tw.live` N5 JSON if TISVCloud is unavailable.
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
           now.timeIntervalSince(last) < 15.0 {
            return nil
        }
        if let running = inFlightTask {
            return await running.value
        }

        lastFetchAttempt = now
        let task = Task<SHFreewayVDLiveSnapshot?, Never> {
            if let official = await Self.downloadAndParseVDLive(), !official.stations.isEmpty {
                // If official VDLive succeeded, verify N5 has valid stations; if not, merge tw.live N5 fallback!
                let hasN5 = official.stations.contains(where: { $0.highwayCode == "N5" })
                if !hasN5, let tw = await Self.downloadAndParseTwLiveN5Fallback() {
                    return SHFreewayVDLiveSnapshot(
                        observedAt: official.observedAt,
                        stations: official.stations + tw.stations
                    )
                }
                return official
            }
            return await Self.downloadAndParseTwLiveN5Fallback()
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
        req.timeoutInterval = 12.0
        // CRITICAL (iOS URLSession): Do NOT manually set "Accept-Encoding: gzip"!
        // URLSession automatically sends Accept-Encoding: gzip AND transparently decompresses the body
        // ONLY when that header is not manually overridden.
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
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

    /// Fallback source for Freeway 5 (Hsuehshan / Pengshan / Shiding tunnels) using `tw.live` live JSON.
    private static func downloadAndParseTwLiveN5Fallback() async -> SHFreewayVDLiveSnapshot? {
        var req = URLRequest(url: twLiveN5FallbackEndpoint)
        req.timeoutInterval = 8.0
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        req.setValue("https://tw.live/national-highway/5/guide/", forHTTPHeaderField: "Referer")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                return nil
            }
            return parseTwLiveN5JSON(data: data)
        } catch {
            return nil
        }
    }

    // MARK: - Deterministic Parsers (Testable Offline)

    /// Parses `https://tw.live/national-highway/5/guide/?act=get_traffic` JSON into synthetic N5 tunnel samples.
    public static func parseTwLiveN5JSON(data: Data, fallbackDate: Date = Date()) -> SHFreewayVDLiveSnapshot? {
        struct DirPayload: Decodable {
            let avgL: Int?
            let avgR: Int?
        }
        struct Response: Decodable {
            let observed_at: TimeInterval?
            let data_mode: String?
            let route_sections: [String: [String: DirPayload]]?
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              decoded.data_mode == "live",
              let sections = decoded.route_sections else {
            return nil
        }
        let obsDate = decoded.observed_at.map { Date(timeIntervalSince1970: $0) } ?? fallbackDate
        var stations: [SHMainlineVDSample] = []

        func appendSamples(sectionKey: String, mileages: [Double]) {
            guard let dirMap = sections[sectionKey] else { return }
            for dir in ["N", "S"] {
                guard let d = dirMap[dir] else { continue }
                let l = (d.avgL ?? 0) > 0 ? d.avgL : nil
                let r = (d.avgR ?? 0) > 0 ? d.avgR : nil
                guard l != nil || r != nil else { continue }
                for km in mileages {
                    stations.append(SHMainlineVDSample(
                        highwayCode: "N5",
                        directionCode: dir,
                        mileageKm: km,
                        innerSpeedKmh: l,
                        middleSpeedKmh: nil,
                        outerSpeedKmh: r,
                        laneCount: 2
                    ))
                }
            }
        }

        // Map tw.live sections onto official N5 tunnel mileages (Hsuehshan 15.2..28.2K, Pengshan 8.0..11.9K, Shiding 4.6..7.4K)
        appendSamples(sectionKey: "pinglin_toucheng", mileages: [16.0, 21.5, 27.0])
        appendSamples(sectionKey: "shiding_pinglin",  mileages: [6.0, 9.5, 11.0])
        return stations.isEmpty ? nil : SHFreewayVDLiveSnapshot(observedAt: obsDate, stations: stations)
    }

    /// Parses official MOTC/Freeway Bureau `VDLive.xml` into mainline-only per-lane speed samples.
    public static func parseVDLiveXML(data: Data, fallbackDate: Date = Date()) -> SHFreewayVDLiveSnapshot {
        final class Delegate: NSObject, XMLParserDelegate {
            var observedAt: Date?
            var stations: [SHMainlineVDSample] = []

            private var inVDLive = false
            private var inLane = false
            private var inVehicle = false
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
                    inLane = false
                    inVehicle = false
                    vdid = ""
                    status = -1
                    lanes.removeAll(keepingCapacity: true)
                } else if inVDLive && elementName == "Lane" {
                    inLane = true
                    inVehicle = false
                    currentLaneID = -1
                    currentLaneType = 1
                    currentLaneSpeed = -99
                } else if inLane && elementName == "Vehicle" {
                    inVehicle = true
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

                if inVehicle {
                    // CRITICAL (MOTC VDLive.xml): Ignore nested <Vehicles><Vehicle><Speed> (e.g. trailer trucks 'T'
                    // have Speed=0 inside tunnels where trucks are banned!) so it NEVER overwrites <Lane><Speed>!
                    if elementName == "Vehicle" {
                        inVehicle = false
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

    // MARK: - Taiwan Freeway Identification & Tunnel Matching

    public struct FreewayContext: Sendable, Equatable {
        public let highwayCode: String
        public let displayName: String
        public let directionCode: String
        public let directionLabel: String
        public let mileageKm: Double?
        public let explicitTunnelSpec: SHFreewayTunnelSpec?
        public let explicitPortalDistanceMeters: Double?
    }

    /// Looks up a known VD-equipped freeway tunnel by road/step name (e.g. "雪山隧道", "木柵隧道", "國姓1號隧道").
    public static func matchTunnelSpec(byName roadName: String) -> SHFreewayTunnelSpec? {
        let trimmed = roadName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return tunnelCatalog.first(where: { trimmed.contains($0.name) })
    }

    /// Maps Shiori road telemetry to a canonical Taiwan national freeway context (only for highways with VD tunnels or explicit tunnel steps).
    public static func identifyFreewayContext(
        routeNumber: String,
        roadName: String,
        routeDirection: String,
        mileageKm: Double?,
        headingDegrees: Double,
        coordinate: CLLocationCoordinate2D,
        explicitTunnel: SHFreewayTunnelSpec? = nil,
        explicitPortalDistanceMeters: Double? = nil
    ) -> FreewayContext? {
        let rn = routeNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = roadName.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedTunnel = explicitTunnel ?? matchTunnelSpec(byName: name)

        let matched: (code: String, label: String, isEastWest: Bool)? = {
            if let t = matchedTunnel {
                return (t.highwayCode, t.highwayDisplayName, t.isEastWest)
            }
            if rn == "國道5號" || name.contains("蔣渭水") || name.contains("國道5號") || name.contains("國道五號") {
                return ("N5", "國道5號", false)
            }
            if rn == "國道3號" || name.contains("福爾摩沙") || name.contains("國道3號") {
                return ("N3", "國道3號", false)
            }
            if rn == "國道4號" || name.contains("台中環線") || name.contains("臺中環線") || name.contains("國道4號") {
                return ("N4", "國道4號", true)
            }
            if rn == "國道6號" || name.contains("水沙連") || name.contains("國道6號") {
                return ("N6", "國道6號", true)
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
            explicitTunnelSpec: matchedTunnel,
            explicitPortalDistanceMeters: explicitPortalDistanceMeters
        )
    }

    /// Reference coordinate-to-mileage estimator for Freeway 5 (Nangang 0K -> Pinglin 14.5K -> Hsuehshan Tunnel 15.2K..28.2K -> Suao 54K).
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

    /// Finds the active or nearest approaching VD-equipped freeway tunnel for the given context.
    /// - `maxApproachMeters`: Strict upper bound for approaching display (e.g. `NavVoiceGuidanceEngine.dPreview(speedMps:)`
    ///   for UI display, or `3000m` for silent background pre-fetch).
    /// - `isCurrentlyInTunnel`: Actual map-matched tunnel flag (`snap.isTunnel`), ensuring immediate dismissal
    ///   upon exiting the tunnel portal even if mileage markers lag by 100-300m!
    /// Returns `nil` on open non-tunnel freeway stretches or immediately after exiting a tunnel.
    public static func matchActiveOrApproachingTunnel(
        context: FreewayContext,
        maxApproachMeters: Double? = nil,
        isCurrentlyInTunnel: Bool? = nil
    ) -> (spec: SHFreewayTunnelSpec, isInside: Bool, portalDistMeters: Double?)? {
        let increasingKm = (context.directionCode == "S" || context.directionCode == "E")

        func effectiveApproachLimitKm(for spec: SHFreewayTunnelSpec) -> Double {
            if let capM = maxApproachMeters {
                return Swift.min(spec.approachWindowKm, Swift.max(0.0, capM / 1000.0))
            }
            return spec.approachWindowKm
        }

        func isInsideSpec(_ spec: SHFreewayTunnelSpec, km: Double) -> Bool {
            // If real map-matching explicitly reports we have exited to open sky near the exit portal
            // (last 350m of tunnel or past it), immediately treat as EXITED so the banner collapses cleanly!
            if let inTun = isCurrentlyInTunnel, !inTun {
                let pastExitThresholdKm = increasingKm ? (spec.endKm - 0.35) : (spec.startKm + 0.35)
                if increasingKm ? (km >= pastExitThresholdKm) : (km <= pastExitThresholdKm) {
                    return false
                }
            }
            return km >= spec.startKm + 0.05 && km <= spec.endKm - 0.05
        }

        if let explicit = context.explicitTunnelSpec {
            let limitKm = effectiveApproachLimitKm(for: explicit)
            if let km = context.mileageKm {
                // Strictly reject if vehicle has already exited past this tunnel! (NEVER fall through to explicitPortalDistanceMeters!)
                let exitedPast = increasingKm ? (km > explicit.endKm - 0.02) : (km < explicit.startKm + 0.02)
                if exitedPast {
                    return nil
                }
                if isInsideSpec(explicit, km: km) {
                    return (explicit, true, nil)
                }
                let portalKm = increasingKm ? explicit.startKm : explicit.endKm
                let distKm = increasingKm ? (portalKm - km) : (km - portalKm)
                if distKm >= -0.05 && distKm <= limitKm {
                    return (explicit, false, Swift.max(0.0, distKm * 1000.0))
                }
                return nil
            }
            if let distM = context.explicitPortalDistanceMeters {
                let capM = maxApproachMeters ?? (explicit.approachWindowKm * 1000.0)
                if distM >= -30.0 && distM <= capM {
                    return (explicit, false, Swift.max(0.0, distM))
                }
            }
            return nil
        }

        guard let km = context.mileageKm else { return nil }
        let highwayTunnels = tunnelCatalog.filter { $0.highwayCode == context.highwayCode }
        guard !highwayTunnels.isEmpty else { return nil }

        // 1. Check if currently inside any tunnel (honoring real snap.isTunnel exit!)
        if let insideTunnel = highwayTunnels.first(where: { isInsideSpec($0, km: km) }) {
            return (insideTunnel, true, nil)
        }

        // 2. Find nearest approaching tunnel within its effective approach window in travel direction
        var best: (spec: SHFreewayTunnelSpec, distKm: Double)? = nil
        for t in highwayTunnels {
            let limitKm = effectiveApproachLimitKm(for: t)
            let portalKm = increasingKm ? t.startKm : t.endKm
            let distKm = increasingKm ? (portalKm - km) : (km - portalKm)
            guard distKm >= -0.05 && distKm <= limitKm else { continue }
            if best == nil || distKm < best!.distKm {
                best = (t, distKm)
            }
        }
        if let picked = best {
            return (picked.spec, false, Swift.max(0.0, picked.distKm * 1000.0))
        }
        return nil
    }

    // MARK: - Core Tunnel-Only Lane Speed Advisory Engine

    /// Computes a real-time lane-speed advisory ONLY when within `maxApproachMeters` (`D_preview(v)`) before
    /// or inside a VD-equipped Taiwan freeway tunnel. Returns `nil` on non-tunnel roads, past exit, or stale data.
    public static func resolveAdvisory(
        snapshot: SHFreewayVDLiveSnapshot,
        context: FreewayContext,
        maxApproachMeters: Double? = nil,
        isCurrentlyInTunnel: Bool? = nil,
        now: Date = Date()
    ) -> SHFreewayLaneSpeedAdvisory? {
        let age = now.timeIntervalSince(snapshot.observedAt)
        guard age >= -120.0 && age <= maxObservationAgeSeconds else { return nil }

        guard let tunnelMatch = matchActiveOrApproachingTunnel(
            context: context,
            maxApproachMeters: maxApproachMeters,
            isCurrentlyInTunnel: isCurrentlyInTunnel
        ) else {
            return nil
        }

        let spec = tunnelMatch.spec
        let isInside = tunnelMatch.isInside
        let portalDistanceMeters = tunnelMatch.portalDistMeters
        let sectionTitle = isInside ? "\(spec.name)內" : "前方\(spec.name)"

        let windowRange = (spec.startKm - 0.25)...(spec.endKm + 0.25)
        let matched = snapshot.stations.filter {
            $0.highwayCode == spec.highwayCode &&
            $0.directionCode == context.directionCode &&
            windowRange.contains($0.mileageKm)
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

        let minDeltaRequired = (slowest.1 >= 90) ? 6 : 4
        let recommended: SHFreewayRecommendedLane
        if isInside && spec.noLaneChangeInside {
            recommended = .balanced
        } else if leadOverSecond >= minDeltaRequired {
            recommended = fastest.0
        } else if candidates.count == 3 && maxSpread >= (minDeltaRequired + 2) && leadOverSecond >= 2 {
            recommended = fastest.0
        } else {
            recommended = .balanced
        }

        return SHFreewayLaneSpeedAdvisory(
            highwayCode: spec.highwayCode,
            highwayDisplayName: spec.highwayDisplayName,
            tunnelName: spec.name,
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
            isHsuehshanTunnelApproach: spec.isHsuehshan && !isInside,
            isInsideNoLaneChangeTunnel: isInside && spec.noLaneChangeInside,
            distanceToTunnelPortalMeters: portalDistanceMeters
        )
    }

    // MARK: - Existing Voice Slot Mapper (Zero New TTS Phrases!)

    /// Maps a live tunnel lane speed recommendation strictly to an EXISTING `SHVoiceSlotCatalog` lane slot
    /// (`lane_left` = 「請行駛左側車道」 / `lane_middle` = 「請行駛中間車道」 / `lane_right` = 「請行駛右側車道」)
    /// so custom `.svoice` voice packs, VOICEVOX, and System TTS all work with ZERO newly added phrases.
    public static func existingVoiceLaneSlot(
        for advisory: SHFreewayLaneSpeedAdvisory
    ) -> (slotID: String, text: String)? {
        guard !advisory.isInsideNoLaneChangeTunnel,
              advisory.recommendedLane != .balanced,
              advisory.speedDeltaKmh >= 4 else {
            return nil
        }
        switch advisory.recommendedLane {
        case .inner:
            return ("lane_left", "請行駛左側車道")
        case .middle:
            return ("lane_middle", "請行駛中間車道")
        case .outer:
            return ("lane_right", "請行駛右側車道")
        case .balanced:
            return nil
        }
    }
}
