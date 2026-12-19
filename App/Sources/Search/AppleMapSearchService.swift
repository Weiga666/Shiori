import Foundation
import CoreLocation
import ShioriMapCoreSwift
#if canImport(MapKit)
import MapKit
#endif

/// Online Apple MapKit (`MKLocalSearch`) search service biased around Taiwan & the driver's live coordinate,
/// with automatic fallback to offline `search.sqlite` if the user manually installed a full offline pack.
public enum SHAppleMapSearchService {
    private static let defaultTaiwanCenter = CLLocationCoordinate2D(latitude: 25.033964, longitude: 121.564468)

    private static func effectiveCenter(_ center: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if Swift.abs(center.latitude) < 1.0 && Swift.abs(center.longitude) < 1.0 {
            return defaultTaiwanCenter
        }
        return center
    }

    public static func searchPlacesAndAddresses(
        query: String,
        near center: CLLocationCoordinate2D,
        maxResults: Int = 20
    ) async -> (addresses: [SHAddressItem], pois: [SHPoiItem]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], []) }

        let anchor = effectiveCenter(center)

        #if canImport(MapKit)
        do {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = trimmed
            request.resultTypes = [.address, .pointOfInterest]
            request.region = MKCoordinateRegion(
                center: anchor,
                span: MKCoordinateSpan(latitudeDelta: 0.45, longitudeDelta: 0.45)
            )

            let response = try await MKLocalSearch(request: request).start()
            guard !Task.isCancelled else { return ([], []) }

            let anchorLoc = CLLocation(latitude: anchor.latitude, longitude: anchor.longitude)
            var addresses: [SHAddressItem] = []
            var pois: [SHPoiItem] = []

            for (idx, item) in response.mapItems.prefix(maxResults).enumerated() {
                let pm = item.placemark
                let coord = pm.coordinate
                guard CLLocationCoordinate2DIsValid(coord) else { continue }

                let county = pm.administrativeArea ?? pm.subAdministrativeArea ?? ""
                let town = pm.locality ?? pm.subLocality ?? ""
                let road = pm.thoroughfare ?? ""
                let doorplate = pm.subThoroughfare ?? ""
                let formattedAddress = formatTaiwanAddress(from: pm, fallbackName: item.name)
                let distM = anchorLoc.distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude))

                let isPureAddress = (item.pointOfInterestCategory == nil)
                    && (!road.isEmpty || !doorplate.isEmpty)
                    && (item.name == nil || item.name == formattedAddress || item.name == road || formattedAddress.contains(item.name ?? ""))

                if isPureAddress {
                    addresses.append(SHAddressItem(
                        fullAddress: formattedAddress,
                        county: county,
                        town: town,
                        road: road,
                        doorplate: doorplate,
                        coordinate: coord
                    ))
                } else {
                    let displayName = item.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedName = (displayName?.isEmpty == false) ? displayName! : formattedAddress
                    let stableID = UInt32(truncatingIfNeeded:
                        Int((coord.latitude * 100_000).rounded()) &* 73856093
                        ^ Int((coord.longitude * 100_000).rounded()) &* 19349663
                        ^ (idx &* 83492791)
                    )
                    pois.append(SHPoiItem(
                        id: stableID == 0 ? UInt32(idx + 1) : stableID,
                        name: resolvedName,
                        branchName: "",
                        address: formattedAddress,
                        phone: item.phoneNumber ?? "",
                        distanceMeters: distM,
                        coordinate: coord
                    ))
                }
            }

            if !addresses.isEmpty || !pois.isEmpty {
                return (addresses, pois)
            }
        } catch {
            // Fall through to offline SQLite fallback if installed
        }
        #endif

        // Optional offline fallback when user imported a full .smap containing search.sqlite
        async let offlineAddrs = ShioriMapEngine.shared.searchAddress(trimmed, limit: 15)
        async let offlinePois = ShioriMapEngine.shared.searchPoi(
            keyword: trimmed,
            near: anchor,
            radiusMeters: 45_000,
            limit: 20
        )
        return await (offlineAddrs, offlinePois)
    }

    public static func searchIntersection(
        roadA: String,
        roadB: String,
        near center: CLLocationCoordinate2D
    ) async -> [SHIntersectionItem] {
        let a = roadA.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = roadB.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return [] }

        let offline = await ShioriMapEngine.shared.searchIntersection(roadA: a, roadB: b)
        if !offline.isEmpty {
            return offline
        }

        #if canImport(MapKit)
        let anchor = effectiveCenter(center)
        do {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = "\(a) \(b)"
            request.resultTypes = [.address, .pointOfInterest]
            request.region = MKCoordinateRegion(
                center: anchor,
                span: MKCoordinateSpan(latitudeDelta: 0.45, longitudeDelta: 0.45)
            )
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems.prefix(10).compactMap { item in
                let coord = item.placemark.coordinate
                guard CLLocationCoordinate2DIsValid(coord) else { return nil }
                let desc = formatTaiwanAddress(from: item.placemark, fallbackName: item.name ?? "\(a) × \(b)")
                return SHIntersectionItem(
                    description: desc,
                    roadA: a,
                    roadB: b,
                    coordinate: coord
                )
            }
        } catch {
            return []
        }
        #else
        return []
        #endif
    }

    #if canImport(MapKit)
    private static func formatTaiwanAddress(from pm: MKPlacemark, fallbackName: String?) -> String {
        let parts = [
            pm.administrativeArea,
            pm.locality != pm.administrativeArea ? pm.locality : nil,
            pm.subLocality != pm.locality ? pm.subLocality : nil,
            pm.thoroughfare,
            pm.subThoroughfare
        ].compactMap { s -> String? in
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        if !parts.isEmpty {
            return parts.joined()
        }
        if let title = pm.title, !title.isEmpty {
            return title
        }
        return fallbackName ?? ""
    }
    #endif
}
