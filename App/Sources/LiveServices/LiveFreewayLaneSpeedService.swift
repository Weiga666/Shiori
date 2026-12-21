import Foundation
import CoreLocation
import ShioriMapCoreSwift

/// Recommended faster lane derived from official Taiwan Freeway Bureau (TISVCloud `VDLive.xml`)
/// real-time per-lane vehicle detector speeds inside the tunnel itself.
public enum SHFreewayRecommendedLane: String, Sendable, Equatable {
    case inner    // 內側（最左）
    case middle   // 中線（3+ 車道隧道）
    case outer    // 外側（最右）
    case balanced // 車速相當 / 順暢
}

/// Explicit geometric query mode driven strictly by map-matching (`snap.isTunnel` + `snap.roadName`)
/// and active-route `enter_tunnel` steps — NEVER guessed from approximate mileage ranges!
public enum SHTunnelQueryMode: Sendable, Equatable {
    /// Vehicle is outside (`isInTunnel == false`) and strictly within `D_preview(v)` ahead of `spec`'s entrance portal.
    case approaching(spec: SHFreewayTunnelSpec, portalDistanceMeters: Double)
    /// Vehicle is physically inside (`isInTunnel == true`) `spec`.
    case inside(spec: SHFreewayTunnelSpec)

    public var spec: SHFreewayTunnelSpec {
        switch self {
        case .approaching(let s, _), .inside(let s): return s
        }
    }
}

/// Live per-lane speed snapshot for an approaching (`<= D_preview(v)`) or active (`isInTunnel == true`)
/// Taiwan national freeway tunnel. Strictly queries VDs INSIDE the tunnel itself (never open-road approach traffic).
public struct SHFreewayLaneSpeedAdvisory: Sendable, Equatable {
    public let highwayCode: String               // e.g. "N5", "N3", "N4", "N6"
    public let highwayDisplayName: String        // e.g. "國道5號", "國道3號"
    public let tunnelName: String                // e.g. "雪山隧道", "彭山隧道", "石碇隧道"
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
    public let highwayCode: String   // e.g. "N5", "N3", "N3A", "N4", "N6"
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

/// Geometrically verified specification of Taiwan national freeway tunnels equipped with per-lane VD sensors.
/// - `portalStartKm ... portalEndKm` and `startPortalLat/Lon ... endPortalLat/Lon` were extracted directly
///   from OSM tunnel portal nodes in `ShioriOsmMaster.gpkg`.
/// - `vdStartKm ... vdEndKm` were verified directly by intersecting official TISV `VD.xml` coordinates
///   against OSM tunnel geometries (strictly internal VDs — never open-road approach VDs!).
public struct SHFreewayTunnelSpec: Sendable, Equatable {
    public let name: String
    public let highwayCode: String
    public let highwayDisplayName: String
    public let isEastWest: Bool
    /// Exact start/end km of TISV VD sensors located INSIDE this tunnel (never approach road VDs!).
    public let vdStartKm: Double
    public let vdEndKm: Double
    /// Exact map portal mileages & WGS-84 coordinates (`start` = lower-km S/E entrance, `end` = higher-km N/W entrance).
    public let portalStartKm: Double
    public let portalEndKm: Double
    public let startPortalLat: Double
    public let startPortalLon: Double
    public let endPortalLat: Double
    public let endPortalLon: Double
    public let isHsuehshan: Bool
    public let noLaneChangeInside: Bool

    /// Macro bearing (degrees, 0...360) from lower-km portal (`start`) to higher-km portal (`end`),
    /// i.e. canonical `S` (North/South freeways) or `E` (East/West freeways) travel axis.
    public var increasingKmBearingDegrees: Double {
        LiveFreewayLaneSpeedService.bearingDegrees(
            fromLat: startPortalLat, fromLon: startPortalLon,
            toLat: endPortalLat, toLon: endPortalLon
        )
    }
}

/// Serverless, zero-API-key Taiwan Freeway Tunnel per-lane speed service:
/// 1. Primary: Official Freeway Bureau TISVCloud `VDLive.xml` (per-lane `LaneID=0/1/2...`, updated every 1 min)
///    covering ALL 25 geometrically verified VD-equipped Taiwan freeway tunnels.
/// 2. Fallback (Hsuehshan Tunnel only): `https://tw.live/national-highway/5/guide/?act=get_traffic` (`pinglin_toucheng`
///    inside-tunnel section ONLY — never approach road traffic!).
public actor LiveFreewayLaneSpeedService {
    public static let shared = LiveFreewayLaneSpeedService()

    public static let vdLiveEndpoint = URL(string: "https://tisvcloud.freeway.gov.tw/history/motc20/VDLive.xml")!
    public static let twLiveN5FallbackEndpoint = URL(string: "https://tw.live/national-highway/5/guide/?act=get_traffic")!

    /// Freshness ceiling (15 minutes) matching `tw.live` staleness safety guard.
    public static let maxObservationAgeSeconds: TimeInterval = 15 * 60
    /// Minimum interval between network refreshes while approaching/inside a freeway tunnel.
    public static let cacheTTLSeconds: TimeInterval = 60

    /// All 25 Taiwan national freeway tunnels with geometrically verified internal TISV VD bounds
    /// AND exact map portal coordinates from `ShioriOsmMaster.gpkg`.
    public static let tunnelCatalog: [SHFreewayTunnelSpec] = [
        // 國道5號 (蔣渭水高速公路)
        SHFreewayTunnelSpec(name: "南港隧道",   highwayCode: "N5",  highwayDisplayName: "國道5號", isEastWest: false, vdStartKm: 0.17,   vdEndKm: 0.71,   portalStartKm: 0.18,   portalEndKm: 0.61,   startPortalLat: 25.03458, startPortalLon: 121.62557, endPortalLat: 25.03314, endPortalLon: 121.62968, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "石碇隧道",   highwayCode: "N5",  highwayDisplayName: "國道5號", isEastWest: false, vdStartKm: 0.71,   vdEndKm: 3.51,   portalStartKm: 0.73,   portalEndKm: 3.34,   startPortalLat: 25.03265, startPortalLon: 121.63070, endPortalLat: 25.01252, endPortalLon: 121.64407, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "彭山隧道",   highwayCode: "N5",  highwayDisplayName: "國道5號", isEastWest: false, vdStartKm: 9.33,   vdEndKm: 13.35,  portalStartKm: 9.63,   portalEndKm: 13.45,  startPortalLat: 24.97403, startPortalLon: 121.67811, endPortalLat: 24.94956, endPortalLon: 121.70103, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "雪山隧道",   highwayCode: "N5",  highwayDisplayName: "國道5號", isEastWest: false, vdStartKm: 15.13,  vdEndKm: 28.25,  portalStartKm: 15.27,  portalEndKm: 28.13,  startPortalLat: 24.93848, startPortalLon: 121.71459, endPortalLat: 24.84783, endPortalLon: 121.79127, isHsuehshan: true,  noLaneChangeInside: true),
        // 國道3號 (福爾摩沙高速公路)
        SHFreewayTunnelSpec(name: "基隆隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 0.60,   vdEndKm: 2.10,   portalStartKm: 0.76,   portalEndKm: 1.93,   startPortalLat: 25.13674, startPortalLon: 121.70831, endPortalLat: 25.13043, endPortalLon: 121.69874, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "七堵隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 5.49,   vdEndKm: 6.31,   portalStartKm: 5.65,   portalEndKm: 6.26,   startPortalLat: 25.10264, startPortalLon: 121.68043, endPortalLat: 25.10001, endPortalLon: 121.67615, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "汐止隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 7.95,   vdEndKm: 8.74,   portalStartKm: 8.03,   portalEndKm: 8.73,   startPortalLat: 25.09199, startPortalLon: 121.66011, endPortalLat: 25.09022, endPortalLon: 121.65421, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "福德隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 18.40,  vdEndKm: 19.74,  portalStartKm: 18.34,  portalEndKm: 19.80,  startPortalLat: 25.02378, startPortalLon: 121.60213, endPortalLat: 25.00929, endPortalLon: 121.59661, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "木柵隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 21.72,  vdEndKm: 23.04,  portalStartKm: 22.12,  portalEndKm: 23.61,  startPortalLat: 24.99207, startPortalLon: 121.59281, endPortalLat: 24.97868, endPortalLon: 121.58294, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "景美隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 24.12,  vdEndKm: 24.30,  portalStartKm: 23.78,  portalEndKm: 24.41,  startPortalLat: 24.97781, startPortalLon: 121.58111, endPortalLat: 24.97641, endPortalLon: 121.57593, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "新店隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 27.11,  vdEndKm: 27.73,  portalStartKm: 27.18,  portalEndKm: 28.54,  startPortalLat: 24.97101, startPortalLon: 121.55153, endPortalLat: 24.96227, endPortalLon: 121.54464, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "碧潭隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 28.68,  vdEndKm: 29.11,  portalStartKm: 28.66,  portalEndKm: 29.04,  startPortalLat: 24.96117, startPortalLon: 121.54370, endPortalLat: 24.95869, endPortalLon: 121.53958, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "安坑隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 32.53,  vdEndKm: 33.22,  portalStartKm: 32.74,  portalEndKm: 33.19,  startPortalLat: 24.97788, startPortalLon: 121.51266, endPortalLat: 24.97787, endPortalLon: 121.50881, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "中和隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 34.41,  vdEndKm: 35.31,  portalStartKm: 34.26,  portalEndKm: 34.85,  startPortalLat: 24.98067, startPortalLon: 121.49779, endPortalLat: 24.98574, endPortalLon: 121.49172, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "埔頂1號隧道", highwayCode: "N3", highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 59.68,  vdEndKm: 59.90,  portalStartKm: 59.76,  portalEndKm: 60.16,  startPortalLat: 24.90865, startPortalLon: 121.28793, endPortalLat: 24.90746, endPortalLon: 121.28274, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "埔頂2號隧道", highwayCode: "N3", highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 60.46,  vdEndKm: 60.51,  portalStartKm: 60.35,  portalEndKm: 60.60,  startPortalLat: 24.90704, startPortalLon: 121.28023, endPortalLat: 24.90602, endPortalLon: 121.27709, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "蘭潭隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 293.39, vdEndKm: 294.28, portalStartKm: 293.13, portalEndKm: 293.85, startPortalLat: 23.48709, startPortalLon: 120.49647, endPortalLat: 23.47671, endPortalLon: 120.50038, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "中寮隧道",   highwayCode: "N3",  highwayDisplayName: "國道3號", isEastWest: false, vdStartKm: 379.68, vdEndKm: 380.75, portalStartKm: 379.25, portalEndKm: 380.89, startPortalLat: 22.82055, startPortalLon: 120.42016, endPortalLat: 22.80580, endPortalLon: 120.42594, isHsuehshan: false, noLaneChangeInside: true),
        // 國道3甲
        SHFreewayTunnelSpec(name: "台北1號隧道", highwayCode: "N3A", highwayDisplayName: "國道3甲", isEastWest: true, vdStartKm: 2.14,   vdEndKm: 2.29,   portalStartKm: 1.79,   portalEndKm: 2.64,   startPortalLat: 25.00926, startPortalLon: 121.56604, endPortalLat: 25.00735, endPortalLon: 121.57366, isHsuehshan: false, noLaneChangeInside: true),
        // 國道4號 (台中環線)
        SHFreewayTunnelSpec(name: "豐原1號隧道", highwayCode: "N4", highwayDisplayName: "國道4號", isEastWest: true,  vdStartKm: 18.34,  vdEndKm: 20.14,  portalStartKm: 18.24,  portalEndKm: 19.83,  startPortalLat: 24.26679, startPortalLon: 120.75271, endPortalLat: 24.25253, endPortalLon: 120.75330, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "豐原2號隧道", highwayCode: "N4", highwayDisplayName: "國道4號", isEastWest: true,  vdStartKm: 19.99,  vdEndKm: 20.70,  portalStartKm: 20.13,  portalEndKm: 20.91,  startPortalLat: 24.25120, startPortalLon: 120.75170, endPortalLat: 24.24820, endPortalLon: 120.74862, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "豐原3號隧道", highwayCode: "N4", highwayDisplayName: "國道4號", isEastWest: true,  vdStartKm: 20.65,  vdEndKm: 22.56,  portalStartKm: 21.08,  portalEndKm: 22.33,  startPortalLat: 24.24730, startPortalLon: 120.74795, endPortalLat: 24.23736, endPortalLon: 120.73707, isHsuehshan: false, noLaneChangeInside: true),
        // 國道6號 (水沙連高速公路)
        SHFreewayTunnelSpec(name: "國姓1號隧道", highwayCode: "N6", highwayDisplayName: "國道6號", isEastWest: true,  vdStartKm: 17.59,  vdEndKm: 19.83,  portalStartKm: 17.83,  portalEndKm: 19.73,  startPortalLat: 24.00498, startPortalLon: 120.81927, endPortalLat: 24.00053, endPortalLon: 120.84271, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "國姓2號隧道", highwayCode: "N6", highwayDisplayName: "國道6號", isEastWest: true,  vdStartKm: 24.39,  vdEndKm: 25.09,  portalStartKm: 24.94,  portalEndKm: 25.33,  startPortalLat: 23.97661, startPortalLon: 120.87522, endPortalLat: 23.97824, endPortalLon: 120.87990, isHsuehshan: false, noLaneChangeInside: true),
        SHFreewayTunnelSpec(name: "埔里隧道",   highwayCode: "N6",  highwayDisplayName: "國道6號", isEastWest: true,  vdStartKm: 27.58,  vdEndKm: 28.82,  portalStartKm: 27.49,  portalEndKm: 29.42,  startPortalLat: 23.97880, startPortalLon: 120.90265, endPortalLat: 23.97890, endPortalLon: 120.91538, isHsuehshan: false, noLaneChangeInside: true)
    ]

    private var cachedSnapshot: SHFreewayVDLiveSnapshot?
    private var lastFetchAttempt: Date?
    private var inFlightTask: Task<SHFreewayVDLiveSnapshot?, Never>?

    public init() {}

    /// Fetches (or returns cached <= 60s) official Freeway Bureau `VDLive.xml`,
    /// automatically merging `tw.live` Hsuehshan Tunnel JSON if N5 is missing or TISVCloud is unreachable.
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
                let hasHsuehshan = official.stations.contains(where: {
                    $0.highwayCode == "N5" && $0.mileageKm >= 15.13 && $0.mileageKm <= 28.25
                })
                if !hasHsuehshan, let tw = await Self.downloadAndParseTwLiveN5Fallback() {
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
        // URLSession automatically requests gzip and transparently decompresses ONLY when not overridden.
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

    /// Fallback source strictly for Hsuehshan Tunnel (`pinglin_toucheng` ONLY — never approach road sections!).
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

    /// Parses `https://tw.live/national-highway/5/guide/?act=get_traffic` JSON strictly for Hsuehshan Tunnel (`pinglin_toucheng`).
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
              let sections = decoded.route_sections,
              let dirMap = sections["pinglin_toucheng"] else {
            return nil
        }
        let obsDate = decoded.observed_at.map { Date(timeIntervalSince1970: $0) } ?? fallbackDate
        var stations: [SHMainlineVDSample] = []

        for dir in ["N", "S"] {
            guard let d = dirMap[dir] else { continue }
            let l = (d.avgL ?? 0) > 0 ? d.avgL : nil
            let r = (d.avgR ?? 0) > 0 ? d.avgR : nil
            guard l != nil || r != nil else { continue }
            for km in [16.0, 21.5, 27.0] {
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
        return stations.isEmpty ? nil : SHFreewayVDLiveSnapshot(observedAt: obsDate, stations: stations)
    }

    /// Fast tunnel-only pre-filter used by `parseVDLiveXML` to skip ~95% of non-tunnel VDs across Taiwan
    /// without parsing their `<LinkFlows>/<Lanes>/<Vehicles>` subtrees (~10x faster on iPhone!).
    /// Uses a conservative ±0.15 km pad; `resolveAdvisory` still enforces the strict internal ±0.05 km window.
    public static func isMainlineVDNearAnyCatalogTunnel(highwayCode: String, mileageKm: Double) -> Bool {
        tunnelCatalog.contains(where: {
            $0.highwayCode == highwayCode &&
            mileageKm >= ($0.vdStartKm - 0.15) &&
            mileageKm <= ($0.vdEndKm + 0.15)
        })
    }

    /// Parses official MOTC/Freeway Bureau `VDLive.xml` into tunnel-only mainline per-lane speed samples,
    /// fast-skipping ~95% of non-tunnel VDs immediately after `<VDID>` AND strictly ignoring nested
    /// `<Vehicles><Vehicle><Speed>` (e.g. banned trailer trucks `T` reporting `Speed=0`!).
    public static func parseVDLiveXML(data: Data, fallbackDate: Date = Date()) -> SHFreewayVDLiveSnapshot {
        final class Delegate: NSObject, XMLParserDelegate {
            var observedAt: Date?
            var stations: [SHMainlineVDSample] = []

            private var inVDLive = false
            private var skipCurrentVD = false
            private var inLane = false
            private var inVehicle = false
            private var buffer = ""

            private var parsedID: (highwayCode: String, directionCode: String, mileageKm: Double)? = nil
            private var status = -1
            private var currentLaneID = -1
            private var currentLaneType = 1
            private var currentLaneSpeed = -99
            private var lanes: [(id: Int, type: Int, speed: Int)] = []

            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
                if inVDLive && skipCurrentVD { return }
                buffer = ""
                if elementName == "VDLive" {
                    inVDLive = true
                    skipCurrentVD = false
                    inLane = false
                    inVehicle = false
                    parsedID = nil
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
                if inVDLive && (skipCurrentVD || inVehicle) { return }
                buffer.append(string)
            }

            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
                if inVDLive && skipCurrentVD {
                    if elementName == "VDLive" {
                        inVDLive = false
                        skipCurrentVD = false
                    }
                    return
                }
                let val = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !inVDLive {
                    if elementName == "UpdateTime", observedAt == nil {
                        observedAt = LiveFreewayLaneSpeedService.parseIso8601Date(val)
                    }
                    buffer = ""
                    return
                }

                if inVehicle {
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
                        if let pid = LiveFreewayLaneSpeedService.parseMainlineVDID(val),
                           LiveFreewayLaneSpeedService.isMainlineVDNearAnyCatalogTunnel(highwayCode: pid.highwayCode, mileageKm: pid.mileageKm) {
                            parsedID = pid
                        } else {
                            parsedID = nil
                            skipCurrentVD = true
                        }
                    case "Status":
                        status = Int(val) ?? -1
                        if status != 0 {
                            skipCurrentVD = true
                        }
                    case "VDLive":
                        inVDLive = false
                        if status == 0, let pid = parsedID {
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
                                        highwayCode: pid.highwayCode,
                                        directionCode: pid.directionCode,
                                        mileageKm: pid.mileageKm,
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

    // MARK: - Exact Tunnel Name & Highway Helpers

    /// Looks up a known VD-equipped freeway tunnel strictly by its exact name in `tunnelCatalog`.
    public static func matchTunnelSpec(byName roadName: String) -> SHFreewayTunnelSpec? {
        let trimmed = roadName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return tunnelCatalog.first(where: { trimmed.contains($0.name) })
    }

    /// Maps a route number / road name to one of the freeway codes in `tunnelCatalog` (`N5`, `N3`, `N3A`, `N4`, `N6`).
    public static func highwayCode(routeNumber: String, roadName: String) -> String? {
        if let t = matchTunnelSpec(byName: roadName) { return t.highwayCode }
        let rn = routeNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = roadName.trimmingCharacters(in: .whitespacesAndNewlines)
        if rn == "國道5號" || name.contains("蔣渭水") || name.contains("國道5號") || name.contains("國道五號") { return "N5" }
        if rn == "國道3甲" || name.contains("國道3甲") { return "N3A" }
        if rn == "國道3號" || name.contains("福爾摩沙") || name.contains("國道3號") { return "N3" }
        if rn == "國道4號" || name.contains("台中環線") || name.contains("臺中環線") || name.contains("國道4號") { return "N4" }
        if rn == "國道6號" || name.contains("水沙連") || name.contains("國道6號") { return "N6" }
        return nil
    }

    // MARK: - Planar Geo Helpers (Exact Portal Geometry)

    public static func planarDistanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let cosLat = cos(((lat1 + lat2) * 0.5) * .pi / 180.0)
        let dx = (lon2 - lon1) * 111_320.0 * cosLat
        let dy = (lat2 - lat1) * 110_540.0
        return hypot(dx, dy)
    }

    public static func bearingDegrees(fromLat: Double, fromLon: Double, toLat: Double, toLon: Double) -> Double {
        let cosLat = cos(((fromLat + toLat) * 0.5) * .pi / 180.0)
        let dx = (toLon - fromLon) * 111_320.0 * cosLat
        let dy = (toLat - fromLat) * 110_540.0
        let rad = atan2(dx, dy)
        return ((rad * 180.0 / .pi).truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    public static func angleDifferenceDegrees(_ a: Double, _ b: Double) -> Double {
        let diff = Swift.abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return diff > 180.0 ? (360.0 - diff) : diff
    }

    /// Resolves canonical direction (`N`/`S` or `E`/`W`) for a tunnel spec using the tunnel's exact
    /// physical `startPortal -> endPortal` axis (immune to curved highways like 中和隧道 / 豐原3號隧道!).
    public static func resolveDirection(
        for spec: SHFreewayTunnelSpec,
        routeDirection: String,
        headingDegrees: Double
    ) -> (code: String, label: String) {
        if spec.isEastWest {
            if routeDirection.contains("東") { return ("E", "東向") }
            if routeDirection.contains("西") { return ("W", "西向") }
            let diff = angleDifferenceDegrees(headingDegrees, spec.increasingKmBearingDegrees)
            return (diff <= 90.0) ? ("E", "東向") : ("W", "西向")
        } else {
            if routeDirection.contains("北") { return ("N", "北上") }
            if routeDirection.contains("南") { return ("S", "南下") }
            let diff = angleDifferenceDegrees(headingDegrees, spec.increasingKmBearingDegrees)
            return (diff <= 90.0) ? ("S", "南下") : ("N", "北上")
        }
    }

    /// Fallback lookup ONLY while `isInTunnel == true` on an unnamed tunnel sub-link (e.g. a 200m `蔣渭水高速公路` link
    /// with `isTunnel == true` right between 南港隧道 and 石碇隧道). NEVER called when `isInTunnel == false`!
    public static func matchInsideTunnelByMileage(highwayCode: String, mileageKm: Double) -> SHFreewayTunnelSpec? {
        tunnelCatalog.first(where: {
            $0.highwayCode == highwayCode &&
            mileageKm >= (Swift.min($0.portalStartKm, $0.vdStartKm) - 0.25) &&
            mileageKm <= (Swift.max($0.portalEndKm, $0.vdEndKm) + 0.25)
        })
    }

    /// Cruise-radar (free-drive, no active route) upcoming tunnel lookup driven by **EXACT entrance portal
    /// GPS coordinates** (sub-10m precision, immune to 1-km quantized or missing mileage posts!):
    /// Matches ONLY when:
    /// 1. Vehicle is within `maxApproachMeters` of an entrance portal on `highwayCode`,
    /// 2. Vehicle is strictly on the approach side (`distToEntry < distToExit`, NEVER after exiting!), AND
    /// 3. The entrance portal lies strictly ahead of the vehicle (`angleDiff(heading, bearingToEntry) <= 60°`).
    public static func matchApproachingTunnelForCruiseByCoordinate(
        highwayCode: String,
        coordinate: CLLocationCoordinate2D,
        headingDegrees: Double,
        maxApproachMeters: Double
    ) -> (spec: SHFreewayTunnelSpec, directionCode: String, directionLabel: String, portalDistanceMeters: Double)? {
        let capM = Swift.max(0.0, maxApproachMeters)
        var best: (spec: SHFreewayTunnelSpec, dirCode: String, dirLabel: String, distM: Double)? = nil

        for t in tunnelCatalog where t.highwayCode == highwayCode {
            let dStart = planarDistanceMeters(
                lat1: coordinate.latitude, lon1: coordinate.longitude,
                lat2: t.startPortalLat, lon2: t.startPortalLon
            )
            let dEnd = planarDistanceMeters(
                lat1: coordinate.latitude, lon1: coordinate.longitude,
                lat2: t.endPortalLat, lon2: t.endPortalLon
            )

            // Candidate 1: Approaching `startPortal` (increasing-km direction: S or E)
            if dStart <= capM && dStart < dEnd {
                let brgToStart = bearingDegrees(
                    fromLat: coordinate.latitude, fromLon: coordinate.longitude,
                    toLat: t.startPortalLat, toLon: t.startPortalLon
                )
                if angleDifferenceDegrees(headingDegrees, brgToStart) <= 60.0 {
                    let dirCode = t.isEastWest ? "E" : "S"
                    let dirLabel = t.isEastWest ? "東向" : "南下"
                    if best == nil || dStart < best!.distM {
                        best = (t, dirCode, dirLabel, dStart)
                    }
                }
            }

            // Candidate 2: Approaching `endPortal` (decreasing-km direction: N or W)
            if dEnd <= capM && dEnd < dStart {
                let brgToEnd = bearingDegrees(
                    fromLat: coordinate.latitude, fromLon: coordinate.longitude,
                    toLat: t.endPortalLat, toLon: t.endPortalLon
                )
                if angleDifferenceDegrees(headingDegrees, brgToEnd) <= 60.0 {
                    let dirCode = t.isEastWest ? "W" : "N"
                    let dirLabel = t.isEastWest ? "西向" : "北上"
                    if best == nil || dEnd < best!.distM {
                        best = (t, dirCode, dirLabel, dEnd)
                    }
                }
            }
        }
        return best.map { ($0.spec, $0.dirCode, $0.dirLabel, $0.distM) }
    }

    /// Mileage-based cruise-radar fallback strictly using exact `portalStartKm / portalEndKm`
    /// (`0.00 km .. maxApproachMeters` ahead of the map portal — NEVER inside or behind!).
    public static func matchApproachingTunnelForCruise(
        highwayCode: String,
        directionCode: String,
        mileageKm: Double,
        maxApproachMeters: Double
    ) -> (spec: SHFreewayTunnelSpec, portalDistanceMeters: Double)? {
        let increasingKm = (directionCode == "S" || directionCode == "E")
        let maxKm = Swift.max(0.0, maxApproachMeters / 1000.0)
        var best: (spec: SHFreewayTunnelSpec, distKm: Double)? = nil
        for t in tunnelCatalog where t.highwayCode == highwayCode {
            let portalKm = increasingKm ? t.portalStartKm : t.portalEndKm
            let distKm = increasingKm ? (portalKm - mileageKm) : (mileageKm - portalKm)
            // Strictly ahead of exact map entrance portal (`0.00 km .. maxKm`), NEVER inside or behind!
            guard distKm >= 0.0 && distKm <= maxKm else { continue }
            if best == nil || distKm < best!.distKm {
                best = (t, distKm)
            }
        }
        return best.map { ($0.spec, $0.distKm * 1000.0) }
    }

    // MARK: - Core Tunnel-Only Lane Speed Advisory Resolver

    /// Computes a live per-lane speed advisory strictly from VD sensors INSIDE `mode.spec` (`vdStartKm ... vdEndKm`).
    /// - `mode == .inside`: vehicle is physically inside the tunnel (`isInsideNoLaneChangeTunnel = true`).
    /// - `mode == .approaching`: vehicle is within `D_preview(v)` ahead of the tunnel portal (`isInsideNoLaneChangeTunnel = false`).
    public static func resolveAdvisory(
        snapshot: SHFreewayVDLiveSnapshot,
        mode: SHTunnelQueryMode,
        directionCode: String,
        directionLabel: String,
        now: Date = Date()
    ) -> SHFreewayLaneSpeedAdvisory? {
        let age = now.timeIntervalSince(snapshot.observedAt)
        guard age >= -120.0 && age <= maxObservationAgeSeconds else { return nil }

        let spec = mode.spec
        let isInside: Bool
        let portalDistanceMeters: Double?
        switch mode {
        case .inside:
            isInside = true
            portalDistanceMeters = nil
        case .approaching(_, let distM):
            isInside = false
            portalDistanceMeters = Swift.max(0.0, distM)
        }

        // Query strictly VDs located INSIDE this exact tunnel (never open-road VDs before/after!)
        let windowRange = (spec.vdStartKm - 0.05)...(spec.vdEndKm + 0.05)
        let matched = snapshot.stations.filter {
            $0.highwayCode == spec.highwayCode &&
            $0.directionCode == directionCode &&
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
            directionCode: directionCode,
            directionLabel: directionLabel,
            sectionTitle: isInside ? "\(spec.name)內" : "前方\(spec.name)",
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
    /// (`lane_left` / `lane_middle` / `lane_right`) — zero newly invented voice phrases!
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
