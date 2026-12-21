import Foundation
import CoreLocation
import ShioriMapCoreSwift

public struct SHResolvedSharedDestination: Sendable, Equatable {
    public let title: String
    public let coordinate: CLLocationCoordinate2D

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title &&
        Swift.abs(lhs.coordinate.latitude - rhs.coordinate.latitude) < 1e-6 &&
        Swift.abs(lhs.coordinate.longitude - rhs.coordinate.longitude) < 1e-6
    }
}

/// Resolves Google Maps App share links (`https://maps.app.goo.gl/...`, `https://goo.gl/maps/...`),
/// LINE forwarded location messages, full Google Maps URLs (`!3d...!4d...`, `@lat,lon`, `?q=lat,lon`, `ftid=...`),
/// raw `lat, lon` coordinate pairs, and `shiori://` deep links (Bug #98, v1.0.31).
public enum GoogleMapsLinkParser {

    public static func containsGoogleMapsLink(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("maps.app.goo.gl") ||
               lower.contains("goo.gl/maps") ||
               lower.contains("google.com/maps") ||
               lower.contains("google.com.tw/maps") ||
               lower.contains("maps.google.") ||
               lower.contains("shiori-osm://") ||
               lower.contains("shiori://")
    }

    public static func looksLikeCoordinatePair(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return matchLatLon(pattern: #"^(-?\d{1,2}\.\d{3,})\s*[,，\s]\s*(-?\d{1,3}\.\d{3,})$"#, in: trimmed) != nil
    }

    public static func resolveSharedInput(
        _ rawTextOrURL: String,
        allowNetworkFetch: Bool = true
    ) async -> SHResolvedSharedDestination? {
        let trimmed = rawTextOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 0. Direct raw `lat, lon` coordinates (e.g. "25.033964, 121.564468")
        if let rawCoord = matchLatLon(pattern: #"^(-?\d{1,2}\.\d{3,})\s*[,，\s]\s*(-?\d{1,3}\.\d{3,})$"#, in: trimmed) {
            return SHResolvedSharedDestination(
                title: String(format: "座標 (%.5f, %.5f)", rawCoord.latitude, rawCoord.longitude),
                coordinate: rawCoord
            )
        }

        // 1. Direct shiori-osm:// or shiori:// deep link
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           (scheme == "shiori-osm" || scheme == "shiori") {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let items = comps?.queryItems ?? []
            if let latStr = items.first(where: { $0.name == "lat" })?.value,
               let lonStr = items.first(where: { $0.name == "lon" })?.value,
               let lat = Double(latStr), let lon = Double(lonStr) {
                let name = items.first(where: { $0.name == "name" })?.value ?? "分享目的地"
                return SHResolvedSharedDestination(
                    title: name,
                    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)
                )
            }
            if let nested = items.first(where: { $0.name == "text" || $0.name == "url" })?.value {
                return await resolveSharedInput(nested, allowNetworkFetch: allowNetworkFetch)
            }
        }

        // 2. Extract first HTTP(S) URL (handles multi-line Google Maps / LINE share payloads)
        var targetURLString = trimmed
        var fetchedHTML: String? = nil

        if let firstURL = extractFirstWebURL(from: trimmed) {
            targetURLString = firstURL.absoluteString
            if allowNetworkFetch {
                let (expandedURL, html) = await fetchRedirectAndBody(firstURL)
                if let exp = expandedURL {
                    targetURLString = unwrapConsentURL(exp).absoluteString
                }
                fetchedHTML = html
            }
        }

        let decodedURLString = targetURLString.removingPercentEncoding ?? targetURLString

        // 3. Extract the cleanest human-readable title hint from URL, HTML og:title, or leading share line
        let htmlTitle = fetchedHTML.flatMap { extractHTMLTitle(from: $0) }
        let urlTitle = extractPlaceName(from: targetURLString) ?? extractPlaceName(from: decodedURLString)
        let leadingLine = extractLeadingTitleLine(from: trimmed)
        let titleHint = nonEmptyFirst([urlTitle, htmlTitle, leadingLine]) ?? "Google 地圖選點"

        // 4. Parse coordinates directly from URL (both raw & percent-decoded) in strict accuracy priority
        for candidate in [targetURLString, decodedURLString] {
            if let coord = extractCoordinatesFromURLString(candidate) {
                return SHResolvedSharedDestination(title: titleHint, coordinate: coord)
            }
        }

        // 5. Parse coordinates from fetched HTML body (Google Maps short-links often redirect to `?ftid=...`
        //    or `consent.google.com` where exact lat/lon lives inside `og:image`, `APP_INITIALIZATION_STATE`, or JSON!)
        if let html = fetchedHTML {
            if let embeddedCoord = extractCoordinatesFromHTML(html) {
                return SHResolvedSharedDestination(title: titleHint, coordinate: embeddedCoord)
            }
            // Sometimes maps.app.goo.gl returns a JS/meta redirect URL inside HTML pointing to the real google.com/maps URL
            if let innerMapsURL = extractEmbeddedGoogleMapsURL(from: html) {
                let decodedInner = innerMapsURL.removingPercentEncoding ?? innerMapsURL
                if let coord = extractCoordinatesFromURLString(decodedInner) {
                    let innerTitle = extractPlaceName(from: decodedInner) ?? titleHint
                    return SHResolvedSharedDestination(title: innerTitle, coordinate: coord)
                }
            }
        }

        // 6. Fallback A: Offline Taiwan Doorplate / POI match using extracted place name
        if titleHint != "Google 地圖選點" {
            let addrs = await ShioriMapEngine.shared.searchAddress(titleHint, limit: 1)
            if let first = addrs.first {
                return SHResolvedSharedDestination(title: first.fullAddress, coordinate: first.coordinate)
            }
            let pois = await ShioriMapEngine.shared.searchPoi(
                keyword: titleHint,
                near: CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468),
                radiusMeters: 300_000,
                limit: 1
            )
            if let firstPoi = pois.first {
                return SHResolvedSharedDestination(title: firstPoi.name, coordinate: firstPoi.coordinate)
            }

            // 7. Fallback B: Apple CLGeocoder online geocoding for brand-new stores / landmarks not yet in offline DB
            if allowNetworkFetch, let geoCoord = await geocodeAddressOnline(titleHint) {
                return SHResolvedSharedDestination(title: titleHint, coordinate: geoCoord)
            }
        }
        return nil
    }

    // MARK: - Coordinate & Title Extraction

    /// Extracts destination info from a live embedded Google Maps `WKWebView` URL without network fetching.
    /// Strictly rejects `/maps/search/<query>/@<lat>,<lon>` viewport centers (which start at the user's current
    /// location!) so searching a place NEVER falsely sets the destination pin to the user's current location!
    public static func resolveEmbeddedWebURL(
        _ urlString: String,
        domTitle: String? = nil,
        initialCenter: CLLocationCoordinate2D? = nil
    ) -> SHResolvedSharedDestination? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        let lower = decoded.lowercased()

        // 1. Clean title: prefer live DOM <h1> place heading when valid, else URL `/maps/place/<name>`
        let cleanedDomTitle: String? = {
            guard let raw = domTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  raw.lowercased() != "google maps",
                  raw != "Google 地圖",
                  raw != "結果",
                  raw != "Results" else { return nil }
            return raw
        }()
        let urlPlaceName = extractPlaceName(from: trimmed) ?? extractPlaceName(from: decoded)
        let title = nonEmptyFirst([cleanedDomTitle, urlPlaceName]) ?? "Google 地圖選點"

        // 2. Always trust EXACT POI pin coordinates (`!3d<lat>!4d<lon>`, `!2d<lon>!3d<lat>`, explicit coord params, `/maps/place/lat,lon`)
        for candidate in [trimmed, decoded] {
            if let exactPin = extractExactPinCoordinatesFromURLString(candidate) {
                return SHResolvedSharedDestination(title: title, coordinate: exactPin)
            }
        }

        // 3. NEVER treat `/maps/search/.../@<lat>,<lon>` as a selected destination pin!
        //    Its `@lat,lon` is only the search viewport center (initially the user's current GPS position).
        if lower.contains("/maps/search/") {
            return nil
        }

        // 4. On a `/maps/place/<name>/@<lat>,<lon>` detail page without `!3d...!4d...` yet, accept `@<lat>,<lon>`
        //    ONLY if it is genuinely distinct from `initialCenter` (> 45m away), preventing stale current-location locks!
        if lower.contains("/maps/place/") {
            for candidate in [trimmed, decoded] {
                if let atCoord = matchLatLon(pattern: #"@(-?\d+\.\d+),\s*(-?\d+\.\d+)"#, in: candidate) {
                    if let origin = initialCenter {
                        let dLat = (atCoord.latitude - origin.latitude) * 111_320.0
                        let dLon = (atCoord.longitude - origin.longitude) * 111_320.0 * cos(origin.latitude * .pi / 180.0)
                        if hypot(dLat, dLon) < 45.0 {
                            return nil
                        }
                    }
                    return SHResolvedSharedDestination(title: title, coordinate: atCoord)
                }
            }
        }
        return nil
    }

    private static func extractExactPinCoordinatesFromURLString(_ text: String) -> CLLocationCoordinate2D? {
        // Priority 1: Exact POI pin `!3d<lat>!4d<lon>`
        if let pin = matchLatLon(pattern: #"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)"#, in: text) {
            return pin
        }
        // Priority 2: Reverse embed order `!2d<lon>!3d<lat>`
        if let rev = matchLonLat(pattern: #"!2d(-?\d+\.\d+)!3d(-?\d+\.\d+)"#, in: text) {
            return rev
        }
        // Priority 3: Query coordinate params (`q=`, `query=`, `ll=`, `sll=`, `center=`, `destination=`, `daddr=`)
        if let qCoord = matchLatLon(
            pattern: #"(?:[?&](?:q|query|ll|sll|center|destination|daddr)=)(?:loc:)?(-?\d+\.\d+)(?:,|%2C|\s|\+)+(-?\d+\.\d+)"#,
            in: text
        ) {
            return qCoord
        }
        // Priority 4: `/maps/search/<lat>,<lon>` or `/maps/place/<lat>,<lon>`
        if let pathCoord = matchLatLon(
            pattern: #"/maps/(?:search|place)/(-?\d+\.\d+)[,\s\+]+(-?\d+\.\d+)"#,
            in: text
        ) {
            return pathCoord
        }
        return nil
    }

    private static func extractCoordinatesFromURLString(_ text: String) -> CLLocationCoordinate2D? {
        if let exact = extractExactPinCoordinatesFromURLString(text) {
            return exact
        }
        // Priority 5: Viewport center `@<lat>,<lon>` (used only for external shared links, NOT live WebView search URLs)
        if let atCoord = matchLatLon(pattern: #"@(-?\d+\.\d+),\s*(-?\d+\.\d+)"#, in: text) {
            return atCoord
        }
        return nil
    }

    private static func extractCoordinatesFromHTML(_ html: String) -> CLLocationCoordinate2D? {
        // 1. Exact pin `!3d<lat>!4d<lon>` inside embedded canonical/meta URLs
        if let pin = matchLatLon(pattern: #"!3d(-?\d+\.\d{4,})!4d(-?\d+\.\d{4,})"#, in: html) {
            return pin
        }
        // 2. Google Maps static preview image in <meta property="og:image" content="...center=25.0339%2C121.5644...">
        if let ogCenter = matchLatLon(
            pattern: #"(?:center|markers)=[^"&]{0,30}?(-?\d{1,2}\.\d{4,})(?:%2C|,)(-?\d{1,3}\.\d{4,})"#,
            in: html
        ) {
            return ogCenter
        }
        // 3. Google Maps `APP_INITIALIZATION_STATE` array `[null,null,lat,lon]`
        if let appState = matchLatLon(
            pattern: #"\[null,null,(-?\d{1,2}\.\d{4,}),(-?\d{1,3}\.\d{4,})\]"#,
            in: html
        ) {
            return appState
        }
        // 4. Generic JSON `"lat":25.0339,"lng":121.5644`
        if let jsonCoord = matchLatLon(
            pattern: #""lat"\s*:\s*(-?\d{1,2}\.\d{4,})\s*,\s*"lng"\s*:\s*(-?\d{1,3}\.\d{4,})"#,
            in: html
        ) {
            return jsonCoord
        }
        // 5. Fallback `@<lat>,<lon>` inside canonical link
        if let atCoord = matchLatLon(pattern: #"google\.com/maps[^"'\s]*@(-?\d{1,2}\.\d{4,}),(-?\d{1,3}\.\d{4,})"#, in: html) {
            return atCoord
        }
        return nil
    }

    private static func extractEmbeddedGoogleMapsURL(from html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"https://(?:www\.)?google\.com(?:\.tw)?/maps/[^\s"'<>\\]+"#) else {
            return nil
        }
        let ns = html as NSString
        guard let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: m.range)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\\u0026", with: "&")
    }

    private static func extractHTMLTitle(from html: String) -> String? {
        // Prefer <meta property="og:title" content="..."> or <meta itemprop="name" content="...">
        for pat in [
            #"<meta[^>]+property="og:title"[^>]+content="([^"]+)""#,
            #"<meta[^>]+content="([^"]+)"[^>]+property="og:title""#,
            #"<title>([^<]+)</title>"#
        ] {
            if let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                let ns = html as NSString
                if let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
                   m.numberOfRanges >= 2 {
                    var raw = ns.substring(with: m.range(at: 1))
                        .replacingOccurrences(of: " - Google 地圖", with: "")
                        .replacingOccurrences(of: " - Google Maps", with: "")
                        .replacingOccurrences(of: " · Google 地圖", with: "")
                        .replacingOccurrences(of: "&amp;", with: "&")
                        .replacingOccurrences(of: "&#39;", with: "'")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let firstSegment = raw.components(separatedBy: " · ").first, !firstSegment.isEmpty {
                        raw = firstSegment.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if !raw.isEmpty && raw.lowercased() != "google maps" && raw != "Google 地圖" && raw != "Before you continue" {
                        return raw
                    }
                }
            }
        }
        return nil
    }

    private static func unwrapConsentURL(_ url: URL) -> URL {
        guard let host = url.host?.lowercased(), host.contains("consent.google."),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let cont = comps.queryItems?.first(where: { $0.name == "continue" })?.value,
              let unwrapped = URL(string: cont) else {
            return url
        }
        return unwrapped
    }

    private static func extractFirstWebURL(from text: String) -> URL? {
        // Explicit regex first so trailing Chinese punctuation / parentheses never corrupt the URL
        if let regex = try? NSRegularExpression(pattern: #"https?://[^\s\u{3000}-\u{303F}\u{FF00}-\u{FFEF}<>"']+"#) {
            let ns = text as NSString
            if let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let raw = ns.substring(with: m.range)
                if let u = URL(string: raw) {
                    return u
                }
                if let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   let u = URL(string: encoded) {
                    return u
                }
            }
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let ns = text as NSString
        let matches = detector.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap(\.url).first { $0.scheme?.hasPrefix("http") == true }
    }

    private static func fetchRedirectAndBody(_ url: URL) async -> (URL?, String?) {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8.0
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        req.setValue("zh-TW,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        // Bypass EU/region consent interstitials where possible
        req.setValue("CONSENT=YES+cb; SOCS=CAI", forHTTPHeaderField: "Cookie")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let finalURL = response.url
            let slice = data.prefix(524_288)
            let html = String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1)
            return (finalURL, html)
        } catch {
            return (nil, nil)
        }
    }

    private static func geocodeAddressOnline(_ query: String) async -> CLLocationCoordinate2D? {
        let geocoder = CLGeocoder()
        do {
            let placemarks = try await geocoder.geocodeAddressString(query)
            return placemarks.first?.location?.coordinate
        } catch {
            return nil
        }
    }

    private static func matchLatLon(pattern: String, in text: String) -> CLLocationCoordinate2D? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 3,
              let lat = Double(ns.substring(with: m.range(at: 1))),
              let lon = Double(ns.substring(with: m.range(at: 2))),
              Swift.abs(lat) <= 90.0, Swift.abs(lon) <= 180.0,
              !(Swift.abs(lat) < 0.001 && Swift.abs(lon) < 0.001) else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private static func matchLonLat(pattern: String, in text: String) -> CLLocationCoordinate2D? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 3,
              let lon = Double(ns.substring(with: m.range(at: 1))),
              let lat = Double(ns.substring(with: m.range(at: 2))),
              Swift.abs(lat) <= 90.0, Swift.abs(lon) <= 180.0,
              !(Swift.abs(lat) < 0.001 && Swift.abs(lon) < 0.001) else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private static func extractPlaceName(from urlString: String) -> String? {
        // 1. `/maps/place/<EncodedName>/` or `/maps/search/<EncodedName>/`
        if let regex = try? NSRegularExpression(pattern: #"/maps/(?:place|search)/([^/?@]+)"#) {
            let ns = urlString as NSString
            if let m = regex.firstMatch(in: urlString, range: NSRange(location: 0, length: ns.length)),
               m.numberOfRanges >= 2 {
                let raw = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "+", with: " ")
                if let decoded = raw.removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !decoded.isEmpty,
                   !looksLikeCoordinatePair(decoded) {
                    return decoded
                }
            }
        }
        // 2. Query parameters `?q=<name>`, `query=<name>`, `destination=<name>`
        if let url = URL(string: urlString),
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let items = comps.queryItems {
            for key in ["q", "query", "destination", "daddr"] {
                if let val = items.first(where: { $0.name == key })?.value?
                    .replacingOccurrences(of: "+", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty,
                   !looksLikeCoordinatePair(val),
                   !val.lowercased().hasPrefix("loc:") {
                    return val
                }
            }
        }
        return nil
    }

    private static func extractLeadingTitleLine(from rawText: String) -> String? {
        let lines = rawText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("http") }
        return lines.first
    }

    private static func nonEmptyFirst(_ candidates: [String?]) -> String? {
        for c in candidates {
            if let s = c?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
        }
        return nil
    }
}
