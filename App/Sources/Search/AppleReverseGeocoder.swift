import Foundation
import CoreLocation

public struct SHReverseGeocodeInfo: Sendable, Equatable {
    public let adminDistrict: String
    public let roadName: String
    public let doorplate: String
    public let fullDisplayAddress: String

    public init(adminDistrict: String, roadName: String, doorplate: String, fullDisplayAddress: String) {
        self.adminDistrict = adminDistrict
        self.roadName = roadName
        self.doorplate = doorplate
        self.fullDisplayAddress = fullDisplayAddress
    }
}

/// Rate-limited Apple `CLGeocoder` reverse geocoder (`zh_TW` locale) restoring Taiwan county/district
/// and live doorplate numbers in the bottom road footer bar without needing a 1.58 GB offline `search.sqlite`.
public actor SHAppleReverseGeocoder {
    public static let shared = SHAppleReverseGeocoder()

    private var lastCoord: CLLocationCoordinate2D?
    private var lastQueryTime: TimeInterval = 0
    private var lastRoadHint: String = ""
    private var cachedLiveInfo: SHReverseGeocodeInfo?
    private var isLiveQueryInFlight: Bool = false

    /// Throttled live reverse lookup for the bottom HUD road strip (<= ~20 req/min, 0 req/min when stationary).
    public func liveAddressIfNeeded(
        at coordinate: CLLocationCoordinate2D,
        currentRoadName: String
    ) async -> SHReverseGeocodeInfo? {
        guard CLLocationCoordinate2DIsValid(coordinate),
              !(Swift.abs(coordinate.latitude) < 1.0 && Swift.abs(coordinate.longitude) < 1.0) else {
            return cachedLiveInfo
        }

        let now = Date.timeIntervalSinceReferenceDate
        let roadChanged = !currentRoadName.isEmpty && currentRoadName != lastRoadHint
        if let prev = lastCoord {
            let movedMeters = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
            let minInterval: TimeInterval = roadChanged ? 1.8 : 2.8
            let minDistance: CLLocationDistance = roadChanged ? 6.0 : 24.0
            if (now - lastQueryTime) < minInterval || movedMeters < minDistance {
                return cachedLiveInfo
            }
        }

        guard !isLiveQueryInFlight else { return cachedLiveInfo }
        isLiveQueryInFlight = true
        defer { isLiveQueryInFlight = false }

        lastCoord = coordinate
        lastQueryTime = now
        lastRoadHint = currentRoadName

        if let info = await Self.performGeocode(at: coordinate, roadHint: currentRoadName) {
            cachedLiveInfo = info
            return info
        }
        return cachedLiveInfo
    }

    /// Unthrottled one-shot reverse geocode for user map long-press pins.
    public func lookupExactAddress(
        at coordinate: CLLocationCoordinate2D,
        roadHint: String = ""
    ) async -> SHReverseGeocodeInfo? {
        guard CLLocationCoordinate2DIsValid(coordinate),
              !(Swift.abs(coordinate.latitude) < 1.0 && Swift.abs(coordinate.longitude) < 1.0) else {
            return nil
        }
        return await Self.performGeocode(at: coordinate, roadHint: roadHint)
    }

    private nonisolated static func activeLocale() -> Locale {
        let saved = UserDefaults.standard.string(forKey: "shiori.ui.language") ?? "繁體中文"
        switch saved {
        case "English": return Locale(identifier: "en_US")
        case "日本語": return Locale(identifier: "ja_JP")
        default: return Locale(identifier: "zh_TW")
        }
    }

    private nonisolated static func performGeocode(
        at coordinate: CLLocationCoordinate2D,
        roadHint: String
    ) async -> SHReverseGeocodeInfo? {
        let geocoder = CLGeocoder()
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        do {
            let placemarks = try await geocoder.reverseGeocodeLocation(location, preferredLocale: activeLocale())
            guard let pm = placemarks.first else { return nil }
            return parseTaiwanPlacemark(pm, roadHint: roadHint)
        } catch {
            return nil
        }
    }

    private static func parseTaiwanPlacemark(_ pm: CLPlacemark, roadHint: String) -> SHReverseGeocodeInfo {
        let county = cleanPiece(pm.administrativeArea)
        let subAdmin = cleanPiece(pm.subAdministrativeArea)
        let locality = cleanPiece(pm.locality)
        let subLocality = cleanPiece(pm.subLocality)

        // Assemble clean Taiwan county + district (e.g. "新北市三峽區", "台北市信義區", "新竹市東區")
        let districtParts: [String] = {
            var arr: [String] = []
            for p in [county, subAdmin, locality, subLocality] where !p.isEmpty {
                if !arr.contains(p) && !arr.joined().contains(p) {
                    arr.append(p)
                }
            }
            return Array(arr.prefix(2))
        }()
        let adminDistrict = districtParts.joined()

        let road = cleanPiece(pm.thoroughfare)
        let rawSub = cleanPiece(pm.subThoroughfare)
        var doorplate = formatTaiwanDoorplate(rawSub, fallbackName: cleanPiece(pm.name), roadName: road.isEmpty ? roadHint : road)

        // Avoid repeating road name inside doorplate if Apple returned full street string in subThoroughfare
        if !road.isEmpty && doorplate.hasPrefix(road) {
            doorplate = String(doorplate.dropFirst(road.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let effectiveRoad = road.isEmpty ? roadHint : road
        let fullDisplay = [adminDistrict, effectiveRoad, doorplate]
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return SHReverseGeocodeInfo(
            adminDistrict: adminDistrict,
            roadName: effectiveRoad,
            doorplate: doorplate,
            fullDisplayAddress: fullDisplay
        )
    }

    private static func cleanPiece(_ s: String?) -> String {
        guard let raw = s?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ""
        }
        return raw.replacingOccurrences(of: "臺灣", with: "")
            .replacingOccurrences(of: "台灣", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func formatTaiwanDoorplate(_ rawSub: String, fallbackName: String, roadName: String) -> String {
        var candidate = rawSub
        if candidate.isEmpty && !fallbackName.isEmpty {
            // Try extracting trailing Taiwan doorplate pattern like "20號", "110之1號", "109巷20號"
            if let regex = try? NSRegularExpression(pattern: #"(?:\d+巷)?(?:\d+弄)?\d+(?:之\d+|-\d+)?號"#) {
                let ns = fallbackName as NSString
                if let match = regex.firstMatch(in: fallbackName, range: NSRange(location: 0, length: ns.length)) {
                    candidate = ns.substring(with: match.range)
                }
            }
        }
        guard !candidate.isEmpty else { return "" }

        // Strip lane/alley prefix if already present in roadName (e.g. roadName="華新街109巷", candidate="109巷20號" -> "20號")
        if !roadName.isEmpty {
            for unit in ["巷", "弄"] {
                if let rRange = candidate.range(of: unit) {
                    let prefix = String(candidate[..<rRange.upperBound])
                    if roadName.contains(prefix) && candidate.count > prefix.count {
                        candidate = String(candidate[rRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
        }

        // Normalize bare numbers like "20" or "110-1" into "20號" / "110之1號"
        if !candidate.hasSuffix("號") {
            let allowed = CharacterSet.decimalDigits.union(CharacterSet(charactersIn: "-之"))
            if candidate.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
                candidate = candidate.replacingOccurrences(of: "-", with: "之") + "號"
            }
        }
        return candidate
    }
}
