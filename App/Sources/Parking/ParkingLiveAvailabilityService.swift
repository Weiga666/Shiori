import Foundation

// MARK: - Feed Health & Diagnostics

public struct SHParkingLiveFeedStatus: Sendable, Equatable {
    public let provider: SHParkingLiveProvider
    public let stationCount: Int
    public let lastUpdatedAt: Date?
    public let isUsingStaleCache: Bool
    public let lastErrorSummary: String?

    public init(
        provider: SHParkingLiveProvider,
        stationCount: Int,
        lastUpdatedAt: Date?,
        isUsingStaleCache: Bool,
        lastErrorSummary: String? = nil
    ) {
        self.provider = provider
        self.stationCount = stationCount
        self.lastUpdatedAt = lastUpdatedAt
        self.isUsingStaleCache = isUsingStaleCache
        self.lastErrorSummary = lastErrorSummary
    }
}

// MARK: - Zero-Key, Zero-Quota Taiwan Municipal Live Parking Service

/// Keyless, zero-TDX, zero-quota live parking availability client connecting directly to official
/// Taiwan municipal open-data endpoints with per-city TTL caching, in-flight deduplication,
/// and graceful offline/stale-cache degradation.
///
/// Supported zero-key municipal live feeds:
/// - **Taipei (`taipei`)**: `TCMSV_allavailable.json` (car + scooter live spaces)
/// - **New Taipei (`new_taipei`)**: `data.ntpc.gov.tw` dataset `e09b35a5-a738-48cc-b0f5-570b67ad9c78` (car live spaces)
/// - **Taoyuan (`taoyuan`)**: `opendata.tycg.gov.tw` rid `0daad6e6-0632-44f5-bd25-5e1de1e9146f` (car live spaces)
/// - **Taichung (`taichung`)**: `motoretag.taichung.gov.tw` `ParkingAPI` (RGB congestion) + `ParkingSpotListAPI` (exact counts)
/// - **Tainan (`tainan`)**: `parkweb.tainan.gov.tw/api/parking.php` (car + scooter live spaces)
public actor SHParkingLiveAvailabilityService {
    public static let shared = SHParkingLiveAvailabilityService()

    private struct CityCacheEntry: Sendable {
        let fetchedAt: Date
        let snapshotsByStationID: [String: SHParkingAvailabilitySnapshot]
        let sourceUpdatedAt: String?
    }

    private let session: URLSession
    private let freshTTL: TimeInterval
    private let staleTTL: TimeInterval
    private let requestTimeout: TimeInterval

    private var cityCaches: [SHParkingLiveProvider: CityCacheEntry] = [:]
    private var inFlightTasks: [SHParkingLiveProvider: Task<CityCacheEntry?, Never>] = [:]
    private var lastErrors: [SHParkingLiveProvider: String] = [:]

    public init(
        session: URLSession? = nil,
        freshTTL: TimeInterval = 90.0,
        staleTTL: TimeInterval = 600.0,
        requestTimeout: TimeInterval = 7.5
    ) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = requestTimeout
            cfg.timeoutIntervalForResource = requestTimeout * 1.6
            cfg.waitsForConnectivity = false
            cfg.httpAdditionalHeaders = [
                "User-Agent": "ShioriNav/3.2 (iOS; KeylessOpenData)",
                "Accept": "application/json"
            ]
            self.session = URLSession(configuration: cfg)
        }
        self.freshTTL = freshTTL
        self.staleTTL = staleTTL
        self.requestTimeout = requestTimeout
    }

    // MARK: - Public API

    /// Fetches live availability for a single parking lot; returns `nil` gracefully if unsupported or offline with no cache.
    public func availability(
        for lot: SHParkingLotItem,
        forceRefresh: Bool = false
    ) async -> SHParkingAvailabilitySnapshot? {
        guard lot.supportsLiveAvailability else { return nil }
        guard let map = await fetchCityMap(for: lot.liveProvider, forceRefresh: forceRefresh) else {
            return nil
        }
        return map[lot.liveStationID]
    }

    /// Batch-fetches live availability for a list of lots, issuing at most ONE network fetch per unique municipality.
    /// Returned dictionary is keyed by `lot.liveLookupKey`.
    public func availabilities(
        for lots: [SHParkingLotItem],
        forceRefresh: Bool = false
    ) async -> [String: SHParkingAvailabilitySnapshot] {
        var providers: Set<SHParkingLiveProvider> = []
        for lot in lots where lot.supportsLiveAvailability {
            providers.insert(lot.liveProvider)
        }
        guard !providers.isEmpty else { return [:] }

        var cityResults: [SHParkingLiveProvider: [String: SHParkingAvailabilitySnapshot]] = [:]
        await withTaskGroup(of: (SHParkingLiveProvider, [String: SHParkingAvailabilitySnapshot]?).self) { group in
            for provider in providers {
                group.addTask {
                    let map = await self.fetchCityMap(for: provider, forceRefresh: forceRefresh)
                    return (provider, map)
                }
            }
            for await (provider, map) in group {
                if let map {
                    cityResults[provider] = map
                }
            }
        }

        var output: [String: SHParkingAvailabilitySnapshot] = [:]
        output.reserveCapacity(lots.count)
        for lot in lots where lot.supportsLiveAvailability {
            if let snap = cityResults[lot.liveProvider]?[lot.liveStationID] {
                output[lot.liveLookupKey] = snap
            }
        }
        return output
    }

    /// Returns cached health/diagnostics for a municipal provider without triggering network traffic.
    public func feedStatus(for provider: SHParkingLiveProvider) -> SHParkingLiveFeedStatus {
        let now = Date()
        if let entry = cityCaches[provider] {
            let isStale = now.timeIntervalSince(entry.fetchedAt) > freshTTL
            return SHParkingLiveFeedStatus(
                provider: provider,
                stationCount: entry.snapshotsByStationID.count,
                lastUpdatedAt: entry.fetchedAt,
                isUsingStaleCache: isStale,
                lastErrorSummary: lastErrors[provider]
            )
        }
        return SHParkingLiveFeedStatus(
            provider: provider,
            stationCount: 0,
            lastUpdatedAt: nil,
            isUsingStaleCache: false,
            lastErrorSummary: lastErrors[provider]
        )
    }

    public func clearCache() {
        cityCaches.removeAll()
        lastErrors.removeAll()
    }

    // MARK: - Per-City Cache & Request Deduplication

    private func fetchCityMap(
        for provider: SHParkingLiveProvider,
        forceRefresh: Bool
    ) async -> [String: SHParkingAvailabilitySnapshot]? {
        guard provider.isSupported else { return nil }
        let now = Date()

        if !forceRefresh,
           let cached = cityCaches[provider],
           now.timeIntervalSince(cached.fetchedAt) <= freshTTL {
            return cached.snapshotsByStationID
        }

        // Reuse any already in-flight refresh for the same city to prevent duplicate HTTP bursts.
        if let existingTask = inFlightTasks[provider] {
            if let fresh = await existingTask.value {
                return fresh.snapshotsByStationID
            }
            return staleFallback(for: provider, now: Date())
        }

        let sessionRef = self.session
        let timeout = self.requestTimeout
        let task = Task<CityCacheEntry?, Never> {
            await Self.downloadAndParse(provider: provider, session: sessionRef, timeout: timeout)
        }
        inFlightTasks[provider] = task
        let fetched = await task.value
        inFlightTasks[provider] = nil

        if let fetched, !fetched.snapshotsByStationID.isEmpty {
            cityCaches[provider] = fetched
            lastErrors[provider] = nil
            return fetched.snapshotsByStationID
        }

        lastErrors[provider] = "暫時無法連線至\(provider.displayName(.traditionalChinese))"
        return staleFallback(for: provider, now: Date())
    }

    private func staleFallback(
        for provider: SHParkingLiveProvider,
        now: Date
    ) -> [String: SHParkingAvailabilitySnapshot]? {
        guard let cached = cityCaches[provider],
              now.timeIntervalSince(cached.fetchedAt) <= staleTTL else {
            return nil
        }
        return cached.snapshotsByStationID.mapValues { $0.markedStale() }
    }

    // MARK: - Keyless Municipal Endpoint Fetchers (Static Pure Async — Off-Actor Safe)

    private static func downloadAndParse(
        provider: SHParkingLiveProvider,
        session: URLSession,
        timeout: TimeInterval
    ) async -> CityCacheEntry? {
        switch provider {
        case .none:
            return nil
        case .taipei:
            return await fetchTaipei(session: session, timeout: timeout)
        case .newTaipei:
            return await fetchNewTaipei(session: session, timeout: timeout)
        case .taoyuan:
            return await fetchTaoyuan(session: session, timeout: timeout)
        case .taichung:
            return await fetchTaichung(session: session, timeout: timeout)
        case .tainan:
            return await fetchTainan(session: session, timeout: timeout)
        }
    }

    private static func fetchData(urlString: String, session: URLSession, timeout: TimeInterval) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    // 1. Taipei City (`TCMSV_allavailable.json`)
    private static func fetchTaipei(session: URLSession, timeout: TimeInterval) async -> CityCacheEntry? {
        guard let data = await fetchData(
            urlString: "https://tcgbusfs.blob.core.windows.net/blobtcmsv/TCMSV_allavailable.json",
            session: session,
            timeout: timeout
        ) else { return nil }

        struct Envelope: Decodable {
            struct Payload: Decodable {
                let UPDATETIME: String?
                let park: [Item]
            }
            struct Item: Decodable {
                let id: String
                let availablecar: Int?
                let availablemotor: Int?
            }
            let data: Payload
        }

        guard let decoded = try? JSONDecoder().decode(Envelope.self, from: data) else { return nil }
        let now = Date()
        var map: [String: SHParkingAvailabilitySnapshot] = [:]
        map.reserveCapacity(decoded.data.park.count)
        for item in decoded.data.park {
            let car = (item.availablecar ?? -9) >= 0 ? item.availablecar : nil
            let moto = (item.availablemotor ?? -9) >= 0 ? item.availablemotor : nil
            guard car != nil || moto != nil else { continue }
            let cong = inferCongestion(available: car ?? moto)
            map[item.id] = SHParkingAvailabilitySnapshot(
                provider: .taipei,
                stationID: item.id,
                availableCar: car,
                availableScooter: moto,
                availableHeavyMoto: nil,
                congestionLevel: cong,
                fetchedAt: now,
                sourceUpdatedAt: decoded.data.UPDATETIME,
                isStale: false
            )
        }
        return CityCacheEntry(fetchedAt: now, snapshotsByStationID: map, sourceUpdatedAt: decoded.data.UPDATETIME)
    }

    // 2. New Taipei City (`data.ntpc.gov.tw`, 2 pages of 1000)
    private static func fetchNewTaipei(session: URLSession, timeout: TimeInterval) async -> CityCacheEntry? {
        let base = "https://data.ntpc.gov.tw/api/datasets/e09b35a5-a738-48cc-b0f5-570b67ad9c78/json"
        async let p0 = fetchData(urlString: "\(base)?page=0&size=1000", session: session, timeout: timeout)
        async let p1 = fetchData(urlString: "\(base)?page=1&size=1000", session: session, timeout: timeout)
        let (d0, d1) = await (p0, p1)
        let pages = [d0, d1].compactMap { $0 }
        guard !pages.isEmpty else { return nil }

        struct Item: Decodable {
            let ID: String?
            let id: String?
            let AVAILABLECAR: String?
            let availablecar: String?
        }

        let now = Date()
        var map: [String: SHParkingAvailabilitySnapshot] = [:]
        for data in pages {
            guard let arr = try? JSONDecoder().decode([Item].self, from: data) else { continue }
            for row in arr {
                guard let rawID = row.ID ?? row.id, !rawID.isEmpty else { continue }
                let rawVal = row.AVAILABLECAR ?? row.availablecar ?? ""
                guard let parsed = Int(rawVal.trimmingCharacters(in: .whitespaces)), parsed >= 0 else { continue }
                map[rawID] = SHParkingAvailabilitySnapshot(
                    provider: .newTaipei,
                    stationID: rawID,
                    availableCar: parsed,
                    availableScooter: nil,
                    availableHeavyMoto: nil,
                    congestionLevel: inferCongestion(available: parsed),
                    fetchedAt: now,
                    sourceUpdatedAt: nil,
                    isStale: false
                )
            }
        }
        return map.isEmpty ? nil : CityCacheEntry(fetchedAt: now, snapshotsByStationID: map, sourceUpdatedAt: nil)
    }

    // 3. Taoyuan City (`opendata.tycg.gov.tw`)
    private static func fetchTaoyuan(session: URLSession, timeout: TimeInterval) async -> CityCacheEntry? {
        let url = "https://opendata.tycg.gov.tw/api/v1/dataset.api_access?rid=0daad6e6-0632-44f5-bd25-5e1de1e9146f&format=json&limit=1000"
        guard let data = await fetchData(urlString: url, session: session, timeout: timeout) else { return nil }

        struct Item: Decodable {
            let parkid: String?
            let surplusspace: String?
            let totalspace: String?
        }

        guard let arr = try? JSONDecoder().decode([Item].self, from: data) else { return nil }
        let now = Date()
        var map: [String: SHParkingAvailabilitySnapshot] = [:]
        map.reserveCapacity(arr.count)
        for row in arr {
            guard let pid = row.parkid, !pid.isEmpty else { continue }
            let availStr = (row.surplusspace ?? "").trimmingCharacters(in: .whitespaces)
            guard let avail = Int(availStr), avail >= 0 else { continue }
            let total = Int((row.totalspace ?? "").trimmingCharacters(in: .whitespaces)) ?? 0
            map[pid] = SHParkingAvailabilitySnapshot(
                provider: .taoyuan,
                stationID: pid,
                availableCar: avail,
                availableScooter: nil,
                availableHeavyMoto: nil,
                congestionLevel: inferCongestion(available: avail, total: total),
                fetchedAt: now,
                sourceUpdatedAt: nil,
                isStale: false
            )
        }
        return map.isEmpty ? nil : CityCacheEntry(fetchedAt: now, snapshotsByStationID: map, sourceUpdatedAt: nil)
    }

    // 4. Taichung City (`ParkingAPI` RGB status + `ParkingSpotListAPI` exact counts)
    private static func fetchTaichung(session: URLSession, timeout: TimeInterval) async -> CityCacheEntry? {
        async let mainData = fetchData(
            urlString: "https://motoretag.taichung.gov.tw/DataAPI/api/ParkingAPI",
            session: session,
            timeout: timeout
        )
        async let spotData = fetchData(
            urlString: "https://motoretag.taichung.gov.tw/DataAPI/api/ParkingSpotListAPI",
            session: session,
            timeout: timeout
        )

        struct MainItem: Decodable {
            let ID: String?
            let Position: String?
            let AvailableCarRGB: String?
        }
        struct SpotGroup: Decodable {
            struct SpotLot: Decodable {
                let ID: String?
                let Position: String?
                let TotalCar: Int?
                let AvailableCar: Int?
                let AvailableCarRGB: String?
                let Updatetime: String?
            }
            let ParkingLots: [SpotLot]?
        }

        let (mainBytes, spotBytes) = await (mainData, spotData)
        let now = Date()
        var map: [String: SHParkingAvailabilitySnapshot] = [:]

        if let data = mainBytes, let arr = try? JSONDecoder().decode([MainItem].self, from: data) {
            for row in arr {
                guard let pos = row.Position, !pos.isEmpty else { continue }
                let stationKey = makeTaichungStationKey(id: row.ID, position: pos)
                let level = decodeTaichungRGB(row.AvailableCarRGB)
                map[stationKey] = SHParkingAvailabilitySnapshot(
                    provider: .taichung,
                    stationID: stationKey,
                    availableCar: nil,
                    availableScooter: nil,
                    availableHeavyMoto: nil,
                    congestionLevel: level,
                    fetchedAt: now,
                    sourceUpdatedAt: nil,
                    isStale: false
                )
            }
        }

        if let data = spotBytes, let groups = try? JSONDecoder().decode([SpotGroup].self, from: data) {
            for grp in groups {
                for lot in grp.ParkingLots ?? [] {
                    guard let pos = lot.Position, !pos.isEmpty else { continue }
                    let stationKey = makeTaichungStationKey(id: lot.ID, position: pos)
                    let avail = (lot.AvailableCar ?? -1) >= 0 ? lot.AvailableCar : nil
                    let total = lot.TotalCar ?? 0
                    let rgbLevel = decodeTaichungRGB(lot.AvailableCarRGB)
                    let cong = (rgbLevel != .unknown) ? rgbLevel : inferCongestion(available: avail, total: total)
                    map[stationKey] = SHParkingAvailabilitySnapshot(
                        provider: .taichung,
                        stationID: stationKey,
                        availableCar: avail,
                        availableScooter: nil,
                        availableHeavyMoto: nil,
                        congestionLevel: cong,
                        fetchedAt: now,
                        sourceUpdatedAt: lot.Updatetime,
                        isStale: false
                    )
                }
            }
        }

        return map.isEmpty ? nil : CityCacheEntry(fetchedAt: now, snapshotsByStationID: map, sourceUpdatedAt: nil)
    }

    // 5. Tainan City (`parkweb.tainan.gov.tw/api/parking.php`)
    private static func fetchTainan(session: URLSession, timeout: TimeInterval) async -> CityCacheEntry? {
        guard let data = await fetchData(
            urlString: "https://parkweb.tainan.gov.tw/api/parking.php",
            session: session,
            timeout: timeout
        ) else { return nil }

        struct Item: Decodable {
            let id: String?
            let code: String?
            let car: Int?
            let moto: Int?
            let car_total: Int?
            let moto_total: Int?
            let update_time: String?
        }

        guard let arr = try? JSONDecoder().decode([Item].self, from: data) else { return nil }
        let now = Date()
        var map: [String: SHParkingAvailabilitySnapshot] = [:]
        map.reserveCapacity(arr.count)
        var latestUpdate: String?
        for row in arr {
            let sid = (row.code?.isEmpty == false ? row.code : row.id) ?? ""
            guard !sid.isEmpty else { continue }
            let carTotal = row.car_total ?? 0
            let motoTotal = row.moto_total ?? 0
            let carAvail = (carTotal > 0 && (row.car ?? -1) >= 0) ? row.car : nil
            let motoAvail = (motoTotal > 0 && (row.moto ?? -1) >= 0) ? row.moto : nil
            if let ut = row.update_time, !ut.isEmpty { latestUpdate = ut }
            map[sid] = SHParkingAvailabilitySnapshot(
                provider: .tainan,
                stationID: sid,
                availableCar: carAvail,
                availableScooter: motoAvail,
                availableHeavyMoto: nil,
                congestionLevel: inferCongestion(available: carAvail ?? motoAvail, total: carTotal > 0 ? carTotal : motoTotal),
                fetchedAt: now,
                sourceUpdatedAt: row.update_time,
                isStale: false
            )
        }
        return map.isEmpty ? nil : CityCacheEntry(fetchedAt: now, snapshotsByStationID: map, sourceUpdatedAt: latestUpdate)
    }

    // MARK: - Helpers

    /// Canonical Taichung station key matching `parking_builder.py` (`Position` fallback when `ID` is non-unique or phone).
    public static func makeTaichungStationKey(id: String?, position: String) -> String {
        let trimmedPos = position.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedID = (id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedID.isEmpty ? trimmedPos : "\(trimmedID)|\(trimmedPos)"
    }

    private static func decodeTaichungRGB(_ raw: String?) -> SHParkingCongestionLevel {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "G", "B": return .plenty     // Green / Blue (充裕)
        case "Y":      return .moderate   // Yellow (普通)
        case "O":      return .few        // Orange (緊張)
        case "R":      return .full       // Red (滿位)
        default:       return .unknown
        }
    }

    private static func inferCongestion(available: Int?, total: Int = 0) -> SHParkingCongestionLevel {
        guard let avail = available else { return .unknown }
        if avail <= 0 { return .full }
        if avail <= 5 { return .few }
        if total > 0 {
            let ratio = Double(avail) / Double(total)
            if ratio >= 0.20 { return .plenty }
            if ratio >= 0.08 { return .moderate }
            return .few
        }
        return avail >= 15 ? .plenty : .moderate
    }
}
