import Foundation
import CoreLocation

public struct SHDestinationWeatherSummary: Sendable, Equatable {
    public let arrivalDate: Date
    public let temperatureCelsius: Double
    public let precipitationProbabilityPercent: Int
    public let windSpeedKmh: Double
    public let weatherCode: Int
    public let conditionText: String
    public let sfSymbolName: String
}

/// Req #116 (v1.0.63): Compact icon + precipitation `%` weather badge displayed on each upcoming maneuver step.
public struct SHStepWeatherBadge: Sendable, Equatable {
    public let sfSymbolName: String
    public let precipitationProbabilityPercent: Int
    public let temperatureCelsius: Double
    public let weatherCode: Int

    public init(
        sfSymbolName: String,
        precipitationProbabilityPercent: Int,
        temperatureCelsius: Double,
        weatherCode: Int
    ) {
        self.sfSymbolName = sfSymbolName
        self.precipitationProbabilityPercent = precipitationProbabilityPercent
        self.temperatureCelsius = temperatureCelsius
        self.weatherCode = weatherCode
    }
}

/// Req #116 (v1.0.63): Cached hourly Open-Meteo forecast sample at one geographic point along the active route,
/// enabling instant offline O(1) lookup of predicted weather at ANY future maneuver's exact `(coordinate, ETA)`!
public struct SHRouteWeatherSample: Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double
    public let hourlyDates: [Date]
    public let hourlyTemperaturesC: [Double]
    public let hourlyRainProbabilities: [Int]
    public let hourlyWeatherCodes: [Int]
    public let hourlyWindKmh: [Double]

    public func summary(at targetDate: Date) -> SHDestinationWeatherSummary? {
        guard !hourlyDates.isEmpty else { return nil }
        var bestIdx = 0
        var bestDiff = Double.greatestFiniteMagnitude
        for (i, dt) in hourlyDates.enumerated() {
            let diff = Swift.abs(dt.timeIntervalSince(targetDate))
            if diff < bestDiff {
                bestDiff = diff
                bestIdx = i
            }
        }
        let temp = bestIdx < hourlyTemperaturesC.count ? hourlyTemperaturesC[bestIdx] : 25.0
        let rain = bestIdx < hourlyRainProbabilities.count ? hourlyRainProbabilities[bestIdx] : 0
        let wcode = bestIdx < hourlyWeatherCodes.count ? hourlyWeatherCodes[bestIdx] : 0
        let wind = bestIdx < hourlyWindKmh.count ? hourlyWindKmh[bestIdx] : 0.0
        let isDaytime = ServerlessLiveClient.isSolarDaytime(
            at: targetDate,
            latitude: latitude,
            longitude: longitude
        )
        let (label, symbol) = ServerlessLiveClient.decodeWmoWeatherCode(wcode, isDaytime: isDaytime)
        return SHDestinationWeatherSummary(
            arrivalDate: targetDate,
            temperatureCelsius: temp,
            precipitationProbabilityPercent: rain,
            windSpeedKmh: wind,
            weatherCode: wcode,
            conditionText: label,
            sfSymbolName: symbol
        )
    }
}

/// Serverless, zero-entitlement live data client (100% Free Personal Apple ID compatible — NO Apple WeatherKit!):
/// 1. Keyless **Open-Meteo API** aligned to exact **Destination ETA (`arrivalTime`)** & **per-step route ETAs**!
/// 2. Optional user-supplied Taiwan **CWA (`中央氣象署`)** Open Data key & **MOTC TDX** traffic credentials.
public struct ServerlessLiveClient: Sendable {
    public init() {}

    public func fetchEtaWeather(
        at destination: CLLocationCoordinate2D,
        arrivalTime: Date
    ) async -> SHDestinationWeatherSummary? {
        guard let sample = await fetchHourlyWeatherSample(at: destination) else { return nil }
        return sample.summary(at: arrivalTime)
    }

    /// Req #116 (v1.0.63): Fetches up to 4 spatially distributed hourly forecast samples along a route in parallel
    /// so EVERY upcoming turn/action displays accurate weather icon & rain `%` for the exact predicted arrival time!
    public func fetchRouteWeatherSamples(
        coordinates: [CLLocationCoordinate2D],
        totalDistanceMeters: Double
    ) async -> [SHRouteWeatherSample] {
        guard let first = coordinates.first, let last = coordinates.last else { return [] }
        let sampleCoords: [CLLocationCoordinate2D]
        if totalDistanceMeters <= 6_000 || coordinates.count < 3 {
            sampleCoords = [last]
        } else if totalDistanceMeters <= 25_000 {
            sampleCoords = [first, last]
        } else if totalDistanceMeters <= 65_000 {
            let mid = coordinates[coordinates.count / 2]
            sampleCoords = [first, mid, last]
        } else {
            let p1 = coordinates[coordinates.count / 3]
            let p2 = coordinates[(coordinates.count * 2) / 3]
            sampleCoords = [first, p1, p2, last]
        }

        return await withTaskGroup(of: (Int, SHRouteWeatherSample?).self) { group in
            for (idx, coord) in sampleCoords.enumerated() {
                group.addTask {
                    let s = await self.fetchHourlyWeatherSample(at: coord)
                    return (idx, s)
                }
            }
            var ordered: [(Int, SHRouteWeatherSample)] = []
            for await (idx, sample) in group {
                if let sample {
                    ordered.append((idx, sample))
                }
            }
            ordered.sort { $0.0 < $1.0 }
            return ordered.map(\.1)
        }
    }

    public static func weatherBadge(
        for coordinate: CLLocationCoordinate2D,
        at targetDate: Date,
        samples: [SHRouteWeatherSample],
        fallback: SHDestinationWeatherSummary?
    ) -> SHStepWeatherBadge? {
        if !samples.isEmpty {
            let cosLat = cos(coordinate.latitude * .pi / 180.0)
            var bestSample = samples[0]
            var bestDistSq = Double.greatestFiniteMagnitude
            for s in samples {
                let dx = (s.longitude - coordinate.longitude) * cosLat
                let dy = s.latitude - coordinate.latitude
                let d2 = dx * dx + dy * dy
                if d2 < bestDistSq {
                    bestDistSq = d2
                    bestSample = s
                }
            }
            if let sum = bestSample.summary(at: targetDate) {
                return SHStepWeatherBadge(
                    sfSymbolName: sum.sfSymbolName,
                    precipitationProbabilityPercent: sum.precipitationProbabilityPercent,
                    temperatureCelsius: sum.temperatureCelsius,
                    weatherCode: sum.weatherCode
                )
            }
        }
        if let fb = fallback {
            return SHStepWeatherBadge(
                sfSymbolName: fb.sfSymbolName,
                precipitationProbabilityPercent: fb.precipitationProbabilityPercent,
                temperatureCelsius: fb.temperatureCelsius,
                weatherCode: fb.weatherCode
            )
        }
        return nil
    }

    public func fetchHourlyWeatherSample(at coord: CLLocationCoordinate2D) async -> SHRouteWeatherSample? {
        let urlString = String(
            format: "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&hourly=temperature_2m,precipitation_probability,weather_code,wind_speed_10m&forecast_days=2&timezone=GMT",
            coord.latitude,
            coord.longitude
        )
        guard let url = URL(string: urlString) else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 6.0

        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
            let hourly = decoded.hourly
            guard !hourly.time.isEmpty else { return nil }
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd'T'HH:mm"
            df.timeZone = TimeZone(secondsFromGMT: 0)
            var dates: [Date] = []
            var temps: [Double] = []
            var rains: [Int] = []
            var codes: [Int] = []
            var winds: [Double] = []
            dates.reserveCapacity(hourly.time.count)
            for (i, tStr) in hourly.time.enumerated() {
                if let dt = df.date(from: tStr) {
                    dates.append(dt)
                    temps.append(i < hourly.temperature_2m.count ? hourly.temperature_2m[i] : 25.0)
                    rains.append((hourly.precipitation_probability != nil && i < hourly.precipitation_probability!.count) ? hourly.precipitation_probability![i] : 0)
                    codes.append(i < hourly.weather_code.count ? hourly.weather_code[i] : 0)
                    winds.append(i < hourly.wind_speed_10m.count ? hourly.wind_speed_10m[i] : 0.0)
                }
            }
            guard !dates.isEmpty else { return nil }
            return SHRouteWeatherSample(
                latitude: coord.latitude,
                longitude: coord.longitude,
                hourlyDates: dates,
                hourlyTemperaturesC: temps,
                hourlyRainProbabilities: rains,
                hourlyWeatherCodes: codes,
                hourlyWindKmh: winds
            )
        } catch {
            return nil
        }
    }

    private struct OpenMeteoResponse: Decodable {
        struct Hourly: Decodable {
            let time: [String]
            let temperature_2m: [Double]
            let precipitation_probability: [Int]?
            let weather_code: [Int]
            let wind_speed_10m: [Double]
        }
        let hourly: Hourly
    }

    /// Pure astronomical NOAA solar elevation check (100% timezone-independent, accurate to ±1 min).
    /// Returns `true` when the sun is above the standard refraction horizon (`elevation > -0.833°`) at `(latitude, longitude)` for `date`.
    public static func isSolarDaytime(at date: Date, latitude: Double, longitude: Double) -> Bool {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let doy = Double(utcCal.ordinality(of: .day, in: .year, for: date) ?? 172)
        let comps = utcCal.dateComponents([.hour, .minute, .second], from: date)
        let utcMinutes = Double(comps.hour ?? 0) * 60.0
            + Double(comps.minute ?? 0)
            + Double(comps.second ?? 0) / 60.0

        let gamma = 2.0 * Double.pi / 365.0 * (doy - 1.0 + (utcMinutes / 60.0 - 12.0) / 24.0)
        let eqTime = 229.18 * (
            0.000075
            + 0.001868 * Foundation.cos(gamma)
            - 0.032077 * Foundation.sin(gamma)
            - 0.014615 * Foundation.cos(2.0 * gamma)
            - 0.040849 * Foundation.sin(2.0 * gamma)
        )
        let decl = 0.006918
            - 0.399912 * Foundation.cos(gamma)
            + 0.070257 * Foundation.sin(gamma)
            - 0.006758 * Foundation.cos(2.0 * gamma)
            + 0.000907 * Foundation.sin(2.0 * gamma)
            - 0.002697 * Foundation.cos(3.0 * gamma)
            + 0.001480 * Foundation.sin(3.0 * gamma)

        let trueSolarTime = utcMinutes + eqTime + 4.0 * longitude
        let hourAngleRad = ((trueSolarTime / 4.0) - 180.0) * Double.pi / 180.0
        let latRad = latitude * Double.pi / 180.0

        let sinElevation = Foundation.sin(latRad) * Foundation.sin(decl)
            + Foundation.cos(latRad) * Foundation.cos(decl) * Foundation.cos(hourAngleRad)
        return sinElevation > Foundation.cos(90.833 * Double.pi / 180.0)
    }

    static func decodeWmoWeatherCode(_ code: Int, isDaytime: Bool = true) -> (String, String) {
        switch code {
        case 0: return isDaytime ? ("晴朗", "sun.max.fill") : ("晴朗", "moon.stars.fill")
        case 1, 2: return isDaytime ? ("晴時多雲", "cloud.sun.fill") : ("多雲", "cloud.moon.fill")
        case 3: return ("陰天", "cloud.fill")
        case 45, 48: return ("濃霧", "cloud.fog.fill")
        case 51, 53, 55: return ("毛毛雨", "cloud.drizzle.fill")
        case 61, 63, 80, 81: return ("陣雨", "cloud.rain.fill")
        case 65, 82: return ("豪大雨", "cloud.heavyrain.fill")
        case 95, 96, 99: return ("雷陣雨", "cloud.bolt.rain.fill")
        default: return ("多雲", "cloud.fill")
        }
    }
}

// MARK: - Bug #99 (v1.0.31): Live Taiwan Freeway / Expressway CCTV Open-Data Catalog (TISVCLOUD CCTV.xml)

public struct SHLiveCctvStation: Identifiable, Sendable, Equatable {
    public let id: String
    public let roadName: String
    public let locationMile: String
    public let roadDirection: String
    public let descriptionText: String
    public let streamURL: URL
    public let latitude: Double
    public let longitude: Double
    public let distanceMeters: Double

    public var displayTitle: String {
        let base = [roadName, locationMile].filter { !$0.isEmpty }.joined(separator: " ")
        if !descriptionText.isEmpty {
            return base.isEmpty ? descriptionText : "\(base) • \(descriptionText)"
        }
        return base.isEmpty ? id : base
    }
}

/// Fetches & caches Taiwan Freeway Bureau's live official CCTV open data (`tisvcloud.freeway.gov.tw/history/motc20/CCTV.xml`,
/// ~1,900+ live MJPEG cameras) so users get instant, working live video streams instead of 404 web pages!
public actor LiveFreewayCctvCatalog {
    public static let shared = LiveFreewayCctvCatalog()

    private struct RawEntry: Sendable {
        let id: String
        let roadName: String
        let locationMile: String
        let roadDirection: String
        let descriptionText: String
        let streamURL: URL
        let latitude: Double
        let longitude: Double
    }

    private var cachedEntries: [RawEntry] = []
    private var lastFetchDate: Date?

    public func nearbyStations(
        near center: CLLocationCoordinate2D,
        radiusMeters: Double = 25_000,
        limit: Int = 35
    ) async throws -> [SHLiveCctvStation] {
        let entries = try await loadCatalogIfNeeded()
        let cosLat = cos(center.latitude * .pi / 180.0)
        var scored: [(RawEntry, Double)] = []
        scored.reserveCapacity(entries.count)
        for e in entries {
            let dx = (e.longitude - center.longitude) * 111_320.0 * cosLat
            let dy = (e.latitude - center.latitude) * 111_132.0
            let dist = hypot(dx, dy)
            scored.append((e, dist))
        }
        scored.sort { $0.1 < $1.1 }

        let withinRadius = scored.filter { $0.1 <= radiusMeters }
        let picked = (withinRadius.count >= 5 ? withinRadius : Array(scored.prefix(limit))).prefix(limit)
        return picked.map { (e, d) in
            SHLiveCctvStation(
                id: e.id,
                roadName: e.roadName,
                locationMile: e.locationMile,
                roadDirection: e.roadDirection,
                descriptionText: e.descriptionText,
                streamURL: e.streamURL,
                latitude: e.latitude,
                longitude: e.longitude,
                distanceMeters: d
            )
        }
    }

    public func invalidateCache() {
        cachedEntries = []
        lastFetchDate = nil
    }

    private func loadCatalogIfNeeded() async throws -> [RawEntry] {
        if !cachedEntries.isEmpty,
           let last = lastFetchDate,
           Date().timeIntervalSince(last) < 6 * 3600 {
            return cachedEntries
        }
        guard let url = URL(string: "https://tisvcloud.freeway.gov.tw/history/motc20/CCTV.xml") else {
            return []
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NSError(domain: "SHCctv", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "高公局 CCTV 清單回應錯誤 (\(http.statusCode))"])
        }
        let parsed = Self.parseCctvXML(data: data)
        if !parsed.isEmpty {
            cachedEntries = parsed
            lastFetchDate = Date()
        }
        return parsed
    }

    private static func parseCctvXML(data: Data) -> [RawEntry] {
        final class ParserDelegate: NSObject, XMLParserDelegate {
            var results: [RawEntry] = []
            private var inCCTV = false
            private var currentElement = ""
            private var buffer = ""
            private var id = ""
            private var roadName = ""
            private var locationMile = ""
            private var roadDirection = ""
            private var desc = ""
            private var secStart = ""
            private var secEnd = ""
            private var streamURLStr = ""
            private var latStr = ""
            private var lonStr = ""

            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
                currentElement = elementName
                buffer = ""
                if elementName == "CCTV" {
                    inCCTV = true
                    id = ""; roadName = ""; locationMile = ""; roadDirection = ""
                    desc = ""; secStart = ""; secEnd = ""; streamURLStr = ""; latStr = ""; lonStr = ""
                }
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                if inCCTV { buffer.append(string) }
            }

            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
                guard inCCTV else { return }
                let val = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                switch elementName {
                case "CCTVID": id = val
                case "RoadName": roadName = val
                case "LocationMile": locationMile = val
                case "RoadDirection": roadDirection = val
                case "SurveillanceDescription": desc = val
                case "Start": secStart = val
                case "End": secEnd = val
                case "VideoStreamURL": streamURLStr = val
                case "PositionLat": latStr = val
                case "PositionLon": lonStr = val
                case "CCTV":
                    inCCTV = false
                    var cleanedURLStr = streamURLStr
                    if cleanedURLStr.hasPrefix("http://") {
                        cleanedURLStr = "https://" + cleanedURLStr.dropFirst("http://".count)
                    }
                    if let lat = Double(latStr), let lon = Double(lonStr),
                       lat > 20.0 && lat < 27.0 && lon > 118.0 && lon < 124.0,
                       let u = URL(string: cleanedURLStr) {
                        let sectionLabel: String = {
                            if !desc.isEmpty { return desc }
                            if !secStart.isEmpty && !secEnd.isEmpty { return "\(secStart)→\(secEnd)" }
                            return secStart.isEmpty ? secEnd : secStart
                        }()
                        results.append(RawEntry(
                            id: id.isEmpty ? cleanedURLStr : id,
                            roadName: roadName,
                            locationMile: locationMile,
                            roadDirection: roadDirection,
                            descriptionText: sectionLabel,
                            streamURL: u,
                            latitude: lat,
                            longitude: lon
                        ))
                    }
                default: break
                }
                buffer = ""
            }
        }

        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.results
    }
}
