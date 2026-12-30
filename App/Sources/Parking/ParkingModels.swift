import Foundation
import CoreLocation
import SwiftUI
import SQLite3
import ShioriMapCoreSwift

// MARK: - Three-Vehicle Bitmask & Heavy-Motorcycle Friendliness Tier

/// Bitmask matching `parking_lots.vehicle_mask` in `ShioriOsmMaster.gpkg` & `search.sqlite`.
public struct SHParkingVehicleMask: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let car     = SHParkingVehicleMask(rawValue: 1 << 0) // 汽車
    public static let bigBike = SHParkingVehicleMask(rawValue: 1 << 1) // 大型重機 (>=250cc 黃/紅牌)
    public static let scooter = SHParkingVehicleMask(rawValue: 1 << 2) // 白牌機車 (<250cc)
    public static let allVehicles: SHParkingVehicleMask = [.car, .bigBike, .scooter]

    public static func from(_ mode: SHVehicleMode) -> SHParkingVehicleMask {
        switch mode {
        case .car:     return .car
        case .bigBike: return .bigBike
        case .scooter: return .scooter
        }
    }
}

/// 3-tier heavy-motorcycle (黃/紅牌大型重機) friendliness & mechanical-lift warning classification.
/// Raw values match `parking_lots.heavy_moto_tier` 1:1.
public enum SHHeavyMotoFriendlinessTier: UInt8, Sendable, CaseIterable, Codable, Identifiable, Hashable {
    case unknown           = 0 // 未標示（依現場公告與柵欄感應為準）
    case dedicated         = 1 // 大型重機專用格位（官方標記或專屬格位）
    case friendly          = 2 // 重機友善平面／非機械（依道交規則§112停放汽車格）
    case cautionMechanical = 3 // 機械／塔式／限入警示（重機請勿駛入升降機械車位）

    public var id: UInt8 { rawValue }

    public var sfSymbolName: String {
        switch self {
        case .dedicated:         return "checkmark.seal.fill"
        case .friendly:          return "hand.thumbsup.fill"
        case .unknown:           return "questionmark.circle.fill"
        case .cautionMechanical: return "exclamationmark.triangle.fill"
        }
    }

    public var tintColor: Color {
        switch self {
        case .dedicated:         return .green
        case .friendly:          return .teal
        case .unknown:           return .secondary
        case .cautionMechanical: return .orange
        }
    }

    public func shortBadge(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.dedicated, .traditionalChinese):         return "重機專用格"
        case (.dedicated, .english):                    return "BigBike Spots"
        case (.dedicated, .japanese):                   return "大型二輪専用"
        case (.friendly, .traditionalChinese):          return "重機友善"
        case (.friendly, .english):                     return "BigBike OK"
        case (.friendly, .japanese):                    return "大型二輪可"
        case (.unknown, .traditionalChinese):           return "重機依現場"
        case (.unknown, .english):                      return "Check Gate"
        case (.unknown, .japanese):                     return "現地確認"
        case (.cautionMechanical, .traditionalChinese): return "機械／慎入"
        case (.cautionMechanical, .english):            return "Mechanical!"
        case (.cautionMechanical, .japanese):           return "機械式注意"
        }
    }

    public func detailedAdvice(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.dedicated, .traditionalChinese):
            return "本場設有大型重型機車專用格位或官方標記重機友善設施，可安心進場。"
        case (.dedicated, .english):
            return "Dedicated large-motorcycle parking bays verified for this facility."
        case (.dedicated, .japanese):
            return "大型自動二輪車専用スペースが確認されている駐車場です。"
        case (.friendly, .traditionalChinese):
            return "平面或非機械式坡道停車場，依規定大型重機可停放小型車格（進場請留意車牌辨識角度）。"
        case (.friendly, .english):
            return "Flat or non-mechanical lot where large motorcycles may use car bays (check plate-reader alignment)."
        case (.friendly, .japanese):
            return "平面・非機械式のため大型二輪は普通車枠に駐車可能です（ナンバー認識にご注意ください）。"
        case (.unknown, .traditionalChinese):
            return "未提供重機專屬標示，建議入場前確認現場高度、地感線圈或管理員規範。"
        case (.unknown, .english):
            return "No explicit large-motorcycle status on record; verify signage and gate sensor on arrival."
        case (.unknown, .japanese):
            return "大型二輪の専用情報がないため、入場前に現地案内をご確認ください。"
        case (.cautionMechanical, .traditionalChinese):
            return "偵測為機械車位、停車塔或限汽車入場，大型重機可能有傾倒或無法感應風險，請優先改選平面車場。"
        case (.cautionMechanical, .english):
            return "Mechanical lift, parking tower, or car-only restriction detected. Not recommended for large motorcycles."
        case (.cautionMechanical, .japanese):
            return "機械式・タワー型または四輪専用のため、大型二輪の入場は推奨されません。"
        }
    }

    public var isRecommendedForBigBike: Bool {
        self == .dedicated || self == .friendly
    }
}

/// Physical structure classification matching `parking_lots.structure_type`.
public enum SHParkingStructureType: String, Sendable, CaseIterable, Codable, Identifiable, Hashable {
    case surface     = "surface"
    case underground = "underground"
    case multiStorey = "multi_storey"
    case mechanical  = "mechanical"
    case roadside    = "roadside"
    case unknown     = "unknown"

    public var id: String { rawValue }

    public var sfSymbolName: String {
        switch self {
        case .surface:     return "square.dashed"
        case .underground: return "arrow.down.to.line.compact"
        case .multiStorey: return "building.2.fill"
        case .mechanical:  return "gearshape.2.fill"
        case .roadside:    return "road.lanes"
        case .unknown:     return "parkingsign"
        }
    }

    public func localizedLabel(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.surface, .traditionalChinese):     return "平面"
        case (.surface, .english):                return "Surface"
        case (.surface, .japanese):               return "平面"
        case (.underground, .traditionalChinese): return "地下"
        case (.underground, .english):            return "Underground"
        case (.underground, .japanese):           return "地下"
        case (.multiStorey, .traditionalChinese): return "立體"
        case (.multiStorey, .english):            return "Multi-Storey"
        case (.multiStorey, .japanese):           return "立体"
        case (.mechanical, .traditionalChinese):  return "機械"
        case (.mechanical, .english):             return "Mechanical"
        case (.mechanical, .japanese):            return "機械式"
        case (.roadside, .traditionalChinese):    return "路邊"
        case (.roadside, .english):               return "Roadside"
        case (.roadside, .japanese):              return "路上"
        case (.unknown, .traditionalChinese):     return "停車場"
        case (.unknown, .english):                return "Parking"
        case (.unknown, .japanese):               return "駐車場"
        }
    }
}

// MARK: - Zero-Key Municipal Live Availability Providers & Snapshots

/// Keyless, zero-quota Taiwan municipal live-availability feed identifier.
public enum SHParkingLiveProvider: String, Sendable, CaseIterable, Codable, Identifiable, Hashable {
    case none      = ""
    case taipei    = "taipei"
    case newTaipei = "new_taipei"
    case taoyuan   = "taoyuan"
    case taichung  = "taichung"
    case tainan    = "tainan"

    public var id: String { rawValue }

    public var isSupported: Bool { self != .none }

    public func displayName(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.none, .traditionalChinese):      return "離線資料"
        case (.none, .english):                 return "Offline Data"
        case (.none, .japanese):                return "オフライン"
        case (.taipei, .traditionalChinese):    return "臺北市停管處即時"
        case (.taipei, .english):               return "Taipei Live"
        case (.taipei, .japanese):              return "台北市リアルタイム"
        case (.newTaipei, .traditionalChinese): return "新北市交通局即時"
        case (.newTaipei, .english):            return "New Taipei Live"
        case (.newTaipei, .japanese):           return "新北市リアルタイム"
        case (.taoyuan, .traditionalChinese):   return "桃園市開放資料即時"
        case (.taoyuan, .english):              return "Taoyuan Live"
        case (.taoyuan, .japanese):             return "桃園市リアルタイム"
        case (.taichung, .traditionalChinese):  return "臺中市交通網即時"
        case (.taichung, .english):             return "Taichung Live"
        case (.taichung, .japanese):            return "台中市リアルタイム"
        case (.tainan, .traditionalChinese):    return "臺南市停管中心即時"
        case (.tainan, .english):               return "Tainan Live"
        case (.tainan, .japanese):              return "台南市リアルタイム"
        }
    }
}

public enum SHParkingCongestionLevel: UInt8, Sendable, Codable, Equatable, Hashable {
    case unknown  = 0
    case plenty   = 1 // 充裕（綠燈 / >20% 空位）
    case moderate = 2 // 普通（黃燈 / 5%~20% 空位）
    case few      = 3 // 緊張（橘燈 / 1~5 格或 <5%）
    case full     = 4 // 已滿（紅燈 / 0 格）

    public var color: Color {
        switch self {
        case .plenty:   return .green
        case .moderate: return .yellow
        case .few:      return .orange
        case .full:     return .red
        case .unknown:  return .secondary
        }
    }

    public func localizedLabel(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.plenty, .traditionalChinese):   return "車位充裕"
        case (.plenty, .english):              return "Plenty"
        case (.plenty, .japanese):             return "空車あり"
        case (.moderate, .traditionalChinese): return "車位普通"
        case (.moderate, .english):            return "Moderate"
        case (.moderate, .japanese):           return "やや混雑"
        case (.few, .traditionalChinese):      return "車位緊張"
        case (.few, .english):                 return "Limited"
        case (.few, .japanese):                return "残りわずか"
        case (.full, .traditionalChinese):     return "已滿位"
        case (.full, .english):                return "Full"
        case (.full, .japanese):               return "満車"
        case (.unknown, .traditionalChinese):  return "無即時資料"
        case (.unknown, .english):             return "No Live Data"
        case (.unknown, .japanese):            return "空き情報なし"
        }
    }
}

public struct SHParkingAvailabilitySnapshot: Sendable, Equatable {
    public let provider: SHParkingLiveProvider
    public let stationID: String
    public let availableCar: Int?
    public let availableScooter: Int?
    public let availableHeavyMoto: Int?
    public let congestionLevel: SHParkingCongestionLevel
    public let fetchedAt: Date
    public let sourceUpdatedAt: String?
    public let isStale: Bool

    public init(
        provider: SHParkingLiveProvider,
        stationID: String,
        availableCar: Int? = nil,
        availableScooter: Int? = nil,
        availableHeavyMoto: Int? = nil,
        congestionLevel: SHParkingCongestionLevel = .unknown,
        fetchedAt: Date = Date(),
        sourceUpdatedAt: String? = nil,
        isStale: Bool = false
    ) {
        self.provider = provider
        self.stationID = stationID
        self.availableCar = availableCar
        self.availableScooter = availableScooter
        self.availableHeavyMoto = availableHeavyMoto
        self.congestionLevel = congestionLevel
        self.fetchedAt = fetchedAt
        self.sourceUpdatedAt = sourceUpdatedAt
        self.isStale = isStale
    }

    public func availableSpaces(for mode: SHVehicleMode) -> Int? {
        switch mode {
        case .car:
            return availableCar
        case .bigBike:
            return availableHeavyMoto ?? availableCar
        case .scooter:
            return availableScooter
        }
    }

    public func effectiveCongestion(for mode: SHVehicleMode, totalCapacity: Int) -> SHParkingCongestionLevel {
        if let avail = availableSpaces(for: mode) {
            if avail <= 0 { return .full }
            if avail <= 5 { return .few }
            if totalCapacity > 0 {
                let ratio = Double(avail) / Double(totalCapacity)
                if ratio >= 0.20 { return .plenty }
                if ratio >= 0.08 { return .moderate }
                return .few
            }
            return avail >= 15 ? .plenty : .moderate
        }
        return congestionLevel
    }

    public func hasAvailableSpace(for mode: SHVehicleMode) -> Bool {
        if let n = availableSpaces(for: mode) {
            return n > 0
        }
        return congestionLevel == .plenty || congestionLevel == .moderate || congestionLevel == .few
    }

    public func markedStale() -> SHParkingAvailabilitySnapshot {
        SHParkingAvailabilitySnapshot(
            provider: provider,
            stationID: stationID,
            availableCar: availableCar,
            availableScooter: availableScooter,
            availableHeavyMoto: availableHeavyMoto,
            congestionLevel: congestionLevel,
            fetchedAt: fetchedAt,
            sourceUpdatedAt: sourceUpdatedAt,
            isStale: true
        )
    }
}

// MARK: - Core Parking Lot Value Model (1:1 with `parking_lots` SQLite schema)

public struct SHParkingLotItem: Identifiable, Sendable, Equatable, Hashable {
    public let id: Int64
    public let name: String
    public let operatorName: String
    public let county: String
    public let town: String
    public let address: String
    public let phone: String
    public let latitude: Double
    public let longitude: Double
    public let entryLatitude: Double?
    public let entryLongitude: Double?
    public let exitLatitude: Double?
    public let exitLongitude: Double?
    public let vehicleMask: SHParkingVehicleMask
    /// `-1` means capacity unknown; `0` means none; `> 0` means confirmed capacity.
    public let carSpaces: Int
    public let scooterSpaces: Int
    public let heavyMotoSpaces: Int
    public let evSpaces: Int
    public let heavyMotoTier: SHHeavyMotoFriendlinessTier
    public let structureType: SHParkingStructureType
    public let isMechanical: Bool
    public let isFree: Bool
    public let feeSummary: String
    public let openingHours: String
    /// `0.0` means unknown height limit; `> 0` means height limit in meters (e.g. `2.0`).
    public let maxHeightMeters: Double
    public let liveProvider: SHParkingLiveProvider
    public let liveStationID: String
    public let distanceMeters: Double

    public init(
        id: Int64,
        name: String,
        operatorName: String = "",
        county: String = "",
        town: String = "",
        address: String = "",
        phone: String = "",
        latitude: Double,
        longitude: Double,
        entryLatitude: Double? = nil,
        entryLongitude: Double? = nil,
        exitLatitude: Double? = nil,
        exitLongitude: Double? = nil,
        vehicleMask: SHParkingVehicleMask = [.car, .bigBike],
        carSpaces: Int = -1,
        scooterSpaces: Int = -1,
        heavyMotoSpaces: Int = -1,
        evSpaces: Int = 0,
        heavyMotoTier: SHHeavyMotoFriendlinessTier = .unknown,
        structureType: SHParkingStructureType = .unknown,
        isMechanical: Bool = false,
        isFree: Bool = false,
        feeSummary: String = "",
        openingHours: String = "",
        maxHeightMeters: Double = 0.0,
        liveProvider: SHParkingLiveProvider = .none,
        liveStationID: String = "",
        distanceMeters: Double = 0.0
    ) {
        self.id = id
        self.name = name
        self.operatorName = operatorName
        self.county = county
        self.town = town
        self.address = address
        self.phone = phone
        self.latitude = latitude
        self.longitude = longitude
        self.entryLatitude = entryLatitude
        self.entryLongitude = entryLongitude
        self.exitLatitude = exitLatitude
        self.exitLongitude = exitLongitude
        self.vehicleMask = vehicleMask
        self.carSpaces = carSpaces
        self.scooterSpaces = scooterSpaces
        self.heavyMotoSpaces = heavyMotoSpaces
        self.evSpaces = evSpaces
        self.heavyMotoTier = heavyMotoTier
        self.structureType = structureType
        self.isMechanical = isMechanical
        self.isFree = isFree
        self.feeSummary = feeSummary
        self.openingHours = openingHours
        self.maxHeightMeters = maxHeightMeters
        self.liveProvider = liveProvider
        self.liveStationID = liveStationID
        self.distanceMeters = distanceMeters
    }

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    public var entryCoordinate: CLLocationCoordinate2D? {
        guard let lat = entryLatitude, let lon = entryLongitude,
              lat.isFinite, lon.isFinite, abs(lat) > 0.1, abs(lon) > 0.1 else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    public var exitCoordinate: CLLocationCoordinate2D? {
        guard let lat = exitLatitude, let lon = exitLongitude,
              lat.isFinite, lon.isFinite, abs(lat) > 0.1, abs(lon) > 0.1 else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    /// Preferred routing target: uses paired garage entrance (`入口`) when available so turn-by-turn
    /// navigation leads directly to the entry ramp instead of the building centroid.
    public var navigationCoordinate: CLLocationCoordinate2D {
        entryCoordinate ?? coordinate
    }

    /// Destination road/alley hint derived from the parking lot's address (Taiwan RHT right-side arrival).
    public var destinationHint: SHDestinationHint? {
        SHDestinationHint.parse(fromAddress: displayAddress, preferRightSide: true)
    }

    public var hasDedicatedEntrance: Bool { entryCoordinate != nil }

    public var supportsLiveAvailability: Bool {
        liveProvider.isSupported && !liveStationID.isEmpty
    }

    public var liveLookupKey: String {
        "\(liveProvider.rawValue)::\(liveStationID)"
    }

    public var districtDisplay: String {
        let parts = [county, town].filter { !$0.isEmpty }
        return parts.joined(separator: "")
    }

    public var displayAddress: String {
        if !address.isEmpty {
            if !districtDisplay.isEmpty && !address.contains(county) && !county.isEmpty {
                return "\(districtDisplay)\(address)"
            }
            return address
        }
        return districtDisplay
    }

    public func supports(_ mode: SHVehicleMode) -> Bool {
        vehicleMask.contains(SHParkingVehicleMask.from(mode))
    }

    public func totalSpaces(for mode: SHVehicleMode) -> Int {
        switch mode {
        case .car:
            return max(0, carSpaces)
        case .bigBike:
            if heavyMotoSpaces > 0 { return heavyMotoSpaces }
            return isMechanical ? 0 : max(0, carSpaces)
        case .scooter:
            return max(0, scooterSpaces)
        }
    }

    public func exceedsHeightLimit(vehicleHeightMeters: Double) -> Bool {
        guard vehicleHeightMeters > 0.1, maxHeightMeters > 0.1 else { return false }
        return vehicleHeightMeters > maxHeightMeters
    }

    public func withDistance(from anchor: CLLocationCoordinate2D) -> SHParkingLotItem {
        let d = Self.haversineMeters(anchor, coordinate)
        return SHParkingLotItem(
            id: id,
            name: name,
            operatorName: operatorName,
            county: county,
            town: town,
            address: address,
            phone: phone,
            latitude: latitude,
            longitude: longitude,
            entryLatitude: entryLatitude,
            entryLongitude: entryLongitude,
            exitLatitude: exitLatitude,
            exitLongitude: exitLongitude,
            vehicleMask: vehicleMask,
            carSpaces: carSpaces,
            scooterSpaces: scooterSpaces,
            heavyMotoSpaces: heavyMotoSpaces,
            evSpaces: evSpaces,
            heavyMotoTier: heavyMotoTier,
            structureType: structureType,
            isMechanical: isMechanical,
            isFree: isFree,
            feeSummary: feeSummary,
            openingHours: openingHours,
            maxHeightMeters: maxHeightMeters,
            liveProvider: liveProvider,
            liveStationID: liveStationID,
            distanceMeters: d
        )
    }

    public static func formatDistance(_ meters: Double, lang: SHAppLanguage) -> String {
        if meters < 1000 {
            let rounded = max(10, Int((meters / 10.0).rounded() * 10))
            return lang == .traditionalChinese ? "\(rounded) 公尺" : "\(rounded) m"
        }
        let km = meters / 1000.0
        return lang == .traditionalChinese
            ? String(format: "%.1f 公里", km)
            : String(format: "%.1f km", km)
    }

    /// Formats concise straight-line distance + walking time estimate (~75 m/min urban walking speed)
    /// so users immediately understand the walking relationship between a searched landmark and a parking lot.
    public static func formatDistanceWithWalk(_ meters: Double, lang: SHAppLanguage) -> String {
        let distStr: String
        if meters < 1000 {
            let rounded = max(10, Int((meters / 10.0).rounded() * 10))
            distStr = "\(rounded)m"
        } else {
            distStr = String(format: "%.1fkm", meters / 1000.0)
        }
        let walkMins = max(1, Int((meters / 75.0).rounded()))
        if walkMins <= 30 {
            switch lang {
            case .traditionalChinese: return "\(distStr) • 步行 \(walkMins) 分"
            case .english: return "\(distStr) · \(walkMins) min walk"
            case .japanese: return "\(distStr)・徒歩 \(walkMins) 分"
            }
        }
        return distStr
    }

    public static func haversineMeters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let r = 6_371_000.0
        let dLat = (b.latitude - a.latitude) * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let s1 = sin(dLat * 0.5)
        let s2 = sin(dLon * 0.5)
        let h = s1 * s1 + cos(lat1) * cos(lat2) * s2 * s2
        return 2.0 * r * asin(min(1.0, sqrt(h)))
    }
}

// MARK: - Search Anchor, Filter Options & Sorting

public enum SHParkingSearchAnchor: String, CaseIterable, Sendable, Identifiable {
    case nearbyMe        = "nearby"
    case nearDestination = "destination"

    public var id: String { rawValue }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.nearbyMe, .traditionalChinese):        return "目前位置附近"
        case (.nearbyMe, .english):                   return "Near Me"
        case (.nearbyMe, .japanese):                  return "現在地周辺"
        case (.nearDestination, .traditionalChinese): return "終點周邊"
        case (.nearDestination, .english):            return "Near Destination"
        case (.nearDestination, .japanese):           return "目的地周辺"
        }
    }
}

/// Live spatial bridge between `ParkingSearchDrawerView` and `ShioriMapLibreView` so the user can
/// visually inspect searched landmarks, nearby parking `P` markers, selected lot highlight, and the
/// dashed distance + walking-time connector inside the unoccluded map viewport across all devices.
public struct SHMapParkingExploreState: Equatable, Sendable {
    public enum AnchorKind: String, Equatable, Sendable {
        case user
        case destination
        case landmark
    }

    public enum CameraFitMode: String, Equatable, Sendable {
        case overviewAll
        case focusAnchorAndSelectedLot
    }

    public var isActive: Bool
    public var anchorCoordinate: CLLocationCoordinate2D
    public var anchorTitle: String
    public var anchorKind: AnchorKind
    public var searchRadiusMeters: Double
    public var lots: [SHParkingLotItem]
    public var focusedLotID: Int64?
    public var focusedLotDistanceText: String
    public var cameraFitMode: CameraFitMode
    public var cameraFitTrigger: Int
    public var bottomPortraitOcclusion: CGFloat
    public var leftLandscapeOcclusion: CGFloat

    public init(
        isActive: Bool = false,
        anchorCoordinate: CLLocationCoordinate2D = kCLLocationCoordinate2DInvalid,
        anchorTitle: String = "",
        anchorKind: AnchorKind = .user,
        searchRadiusMeters: Double = 1500,
        lots: [SHParkingLotItem] = [],
        focusedLotID: Int64? = nil,
        focusedLotDistanceText: String = "",
        cameraFitMode: CameraFitMode = .overviewAll,
        cameraFitTrigger: Int = 0,
        bottomPortraitOcclusion: CGFloat = 0,
        leftLandscapeOcclusion: CGFloat = 0
    ) {
        self.isActive = isActive
        self.anchorCoordinate = anchorCoordinate
        self.anchorTitle = anchorTitle
        self.anchorKind = anchorKind
        self.searchRadiusMeters = searchRadiusMeters
        self.lots = lots
        self.focusedLotID = focusedLotID
        self.focusedLotDistanceText = focusedLotDistanceText
        self.cameraFitMode = cameraFitMode
        self.cameraFitTrigger = cameraFitTrigger
        self.bottomPortraitOcclusion = bottomPortraitOcclusion
        self.leftLandscapeOcclusion = leftLandscapeOcclusion
    }

    public static func == (lhs: SHMapParkingExploreState, rhs: SHMapParkingExploreState) -> Bool {
        lhs.isActive == rhs.isActive &&
        lhs.anchorCoordinate.latitude == rhs.anchorCoordinate.latitude &&
        lhs.anchorCoordinate.longitude == rhs.anchorCoordinate.longitude &&
        lhs.anchorTitle == rhs.anchorTitle &&
        lhs.anchorKind == rhs.anchorKind &&
        lhs.searchRadiusMeters == rhs.searchRadiusMeters &&
        lhs.lots.map(\.id) == rhs.lots.map(\.id) &&
        lhs.focusedLotID == rhs.focusedLotID &&
        lhs.focusedLotDistanceText == rhs.focusedLotDistanceText &&
        lhs.cameraFitMode == rhs.cameraFitMode &&
        lhs.cameraFitTrigger == rhs.cameraFitTrigger &&
        Swift.abs(lhs.bottomPortraitOcclusion - rhs.bottomPortraitOcclusion) < 2.0 &&
        Swift.abs(lhs.leftLandscapeOcclusion - rhs.leftLandscapeOcclusion) < 2.0
    }
}

public enum SHParkingSortOrder: String, CaseIterable, Sendable, Identifiable {
    case distance          = "distance"
    case availableSpaces   = "available"
    case totalSpaces       = "capacity"
    case heavyMotoPriority = "bigbike"

    public var id: String { rawValue }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.distance, .traditionalChinese):          return "距離最近"
        case (.distance, .english):                     return "Nearest"
        case (.distance, .japanese):                    return "距離が近い順"
        case (.availableSpaces, .traditionalChinese):   return "即時空位優先"
        case (.availableSpaces, .english):              return "Most Available"
        case (.availableSpaces, .japanese):             return "空きが多い順"
        case (.totalSpaces, .traditionalChinese):       return "總格數優先"
        case (.totalSpaces, .english):                  return "Largest Lot"
        case (.totalSpaces, .japanese):                 return "収容台数順"
        case (.heavyMotoPriority, .traditionalChinese): return "重機友善優先"
        case (.heavyMotoPriority, .english):            return "BigBike Friendly"
        case (.heavyMotoPriority, .japanese):           return "大型二輪優先"
        }
    }
}

public struct SHParkingFilterOptions: Sendable, Equatable {
    public var vehicleMode: SHVehicleMode
    public var radiusMeters: Double
    public var onlyWithLiveAvailability: Bool
    public var onlyHeavyMotoFriendlyOrDedicated: Bool
    public var excludeMechanical: Bool
    public var onlyFree: Bool
    public var onlyEVCharging: Bool
    public var minHeightMeters: Double?
    public var sortOrder: SHParkingSortOrder

    public init(
        vehicleMode: SHVehicleMode = .car,
        radiusMeters: Double = 1500,
        onlyWithLiveAvailability: Bool = false,
        onlyHeavyMotoFriendlyOrDedicated: Bool = false,
        excludeMechanical: Bool = false,
        onlyFree: Bool = false,
        onlyEVCharging: Bool = false,
        minHeightMeters: Double? = nil,
        sortOrder: SHParkingSortOrder = .distance
    ) {
        self.vehicleMode = vehicleMode
        self.radiusMeters = radiusMeters
        self.onlyWithLiveAvailability = onlyWithLiveAvailability
        self.onlyHeavyMotoFriendlyOrDedicated = onlyHeavyMotoFriendlyOrDedicated
        self.excludeMechanical = excludeMechanical
        self.onlyFree = onlyFree
        self.onlyEVCharging = onlyEVCharging
        self.minHeightMeters = minHeightMeters
        self.sortOrder = sortOrder
    }

    public func matches(
        _ lot: SHParkingLotItem,
        availability: SHParkingAvailabilitySnapshot?
    ) -> Bool {
        guard lot.supports(vehicleMode) else { return false }
        if excludeMechanical && lot.isMechanical { return false }
        if onlyFree && !lot.isFree { return false }
        if onlyEVCharging && lot.evSpaces <= 0 { return false }
        if vehicleMode == .bigBike && onlyHeavyMotoFriendlyOrDedicated && !lot.heavyMotoTier.isRecommendedForBigBike {
            return false
        }
        if let minH = minHeightMeters, minH > 0.1, lot.exceedsHeightLimit(vehicleHeightMeters: minH) {
            return false
        }
        if onlyWithLiveAvailability {
            guard let snap = availability, snap.hasAvailableSpace(for: vehicleMode) else {
                return false
            }
        }
        return true
    }

    public func sort(
        _ lots: [SHParkingLotItem],
        availabilities: [String: SHParkingAvailabilitySnapshot]
    ) -> [SHParkingLotItem] {
        lots.sorted { lhs, rhs in
            switch sortOrder {
            case .distance:
                return lhs.distanceMeters < rhs.distanceMeters
            case .availableSpaces:
                let la = availabilities[lhs.liveLookupKey]?.availableSpaces(for: vehicleMode) ?? -1
                let ra = availabilities[rhs.liveLookupKey]?.availableSpaces(for: vehicleMode) ?? -1
                if la != ra { return la > ra }
                return lhs.distanceMeters < rhs.distanceMeters
            case .totalSpaces:
                let lc = lhs.totalSpaces(for: vehicleMode)
                let rc = rhs.totalSpaces(for: vehicleMode)
                if lc != rc { return lc > rc }
                return lhs.distanceMeters < rhs.distanceMeters
            case .heavyMotoPriority:
                let lp = Self.heavyMotoRank(lhs.heavyMotoTier)
                let rp = Self.heavyMotoRank(rhs.heavyMotoTier)
                if lp != rp { return lp < rp }
                return lhs.distanceMeters < rhs.distanceMeters
            }
        }
    }

    private static func heavyMotoRank(_ tier: SHHeavyMotoFriendlinessTier) -> Int {
        switch tier {
        case .dedicated:         return 0
        case .friendly:          return 1
        case .unknown:           return 2
        case .cautionMechanical: return 3
        }
    }
}

// MARK: - Offline Parking Query Protocol & Read-Only SQLite Store

/// Abstraction seam so `ParkingSearchDrawerView` works identically with:
/// - Standalone `SHParkingOfflineSQLiteStore` (direct read-only SQLite / preview DB), or
/// - Wave 2 C++ `SqliteSearchEngine` bridge via `ShioriMapEngine.shared`, or
/// - Deterministic `#Preview` / unit-test fixtures!
public protocol SHParkingRepository: Sendable {
    func nearbyParkingLots(
        center: CLLocationCoordinate2D,
        radiusMeters: Double,
        vehicleMode: SHVehicleMode,
        limit: Int
    ) async -> [SHParkingLotItem]

    func searchParkingLots(
        keyword: String,
        center: CLLocationCoordinate2D,
        radiusMeters: Double,
        vehicleMode: SHVehicleMode,
        limit: Int
    ) async -> [SHParkingLotItem]
}

/// Standalone, read-only SQLite 3 R-Tree + FTS5 parking repository (`actor`-isolated, Swift 6.3 safe).
/// Automatically degrades to empty results if the installed `search.sqlite` does not yet contain `parking_lots`.
public actor SHParkingOfflineSQLiteStore: SHParkingRepository {
    /// Serialized by `SHParkingOfflineSQLiteStore` during lifetime and uniquely owned inside `deinit`.
    nonisolated(unsafe) private var db: OpaquePointer?
    private var dbPath: String?
    private var hasParkingTable: Bool = false

    public init(sqlitePath: String? = nil) {
        self.dbPath = sqlitePath
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public func configure(sqlitePath: String) {
        if dbPath == sqlitePath && db != nil { return }
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        dbPath = sqlitePath
        hasParkingTable = false
        openIfNeeded()
    }

    private func openIfNeeded() {
        guard db == nil, let path = dbPath, !path.isEmpty else { return }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let opened = handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        sqlite3_exec(opened, "PRAGMA query_only = ON; PRAGMA cache_size = -8192;", nil, nil, nil)
        db = opened

        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(
            opened,
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='parking_lots' LIMIT 1;",
            -1, &stmt, nil
        ) == SQLITE_OK {
            hasParkingTable = (sqlite3_step(stmt) == SQLITE_ROW)
            sqlite3_finalize(stmt)
        }
    }

    public func nearbyParkingLots(
        center: CLLocationCoordinate2D,
        radiusMeters: Double,
        vehicleMode: SHVehicleMode,
        limit: Int = 80
    ) async -> [SHParkingLotItem] {
        openIfNeeded()
        guard let db, hasParkingTable else { return [] }

        let latDelta = max(0.002, radiusMeters / 111_000.0)
        let cosLat = max(0.25, cos(center.latitude * .pi / 180.0))
        let lonDelta = max(0.002, radiusMeters / (111_000.0 * cosLat))
        let maskBit = Int32(SHParkingVehicleMask.from(vehicleMode).rawValue)

        let sql = """
        SELECT p.parking_id, p.name, p.operator, p.county, p.town, p.address, p.phone,
               p.lon, p.lat, p.entry_lon, p.entry_lat, p.exit_lon, p.exit_lat,
               p.vehicle_mask, p.car_spaces, p.scooter_spaces, p.heavy_moto_spaces, p.ev_spaces,
               p.heavy_moto_tier, p.structure_type, p.is_mechanical, p.is_free,
               p.fee_summary, p.opening_hours, p.max_height_m, p.live_provider, p.live_station_id
        FROM parking_rtree r
        JOIN parking_lots p ON p.parking_id = r.id
        WHERE r.min_x >= ? AND r.max_x <= ?
          AND r.min_y >= ? AND r.max_y <= ?
          AND (p.vehicle_mask & ?) != 0
        LIMIT ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let st = stmt else {
            return []
        }
        defer { sqlite3_finalize(st) }

        sqlite3_bind_double(st, 1, center.longitude - lonDelta)
        sqlite3_bind_double(st, 2, center.longitude + lonDelta)
        sqlite3_bind_double(st, 3, center.latitude - latDelta)
        sqlite3_bind_double(st, 4, center.latitude + latDelta)
        sqlite3_bind_int(st, 5, maskBit)
        sqlite3_bind_int(st, 6, Int32(max(limit * 4, 250)))

        var results: [SHParkingLotItem] = []
        while sqlite3_step(st) == SQLITE_ROW {
            let item = Self.decodeRow(st, center: center)
            if item.distanceMeters <= radiusMeters {
                results.append(item)
            }
        }
        results.sort { $0.distanceMeters < $1.distanceMeters }
        if results.count > limit {
            results.removeSubrange(limit...)
        }
        return results
    }

    public func searchParkingLots(
        keyword: String,
        center: CLLocationCoordinate2D,
        radiusMeters: Double,
        vehicleMode: SHVehicleMode,
        limit: Int = 60
    ) async -> [SHParkingLotItem] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "臺", with: "台")
        if trimmed.isEmpty {
            return await nearbyParkingLots(
                center: center,
                radiusMeters: radiusMeters,
                vehicleMode: vehicleMode,
                limit: limit
            )
        }
        openIfNeeded()
        guard let db, hasParkingTable else { return [] }

        let maskBit = Int32(SHParkingVehicleMask.from(vehicleMode).rawValue)
        let likePattern = "%\(trimmed)%"

        let sql = """
        SELECT p.parking_id, p.name, p.operator, p.county, p.town, p.address, p.phone,
               p.lon, p.lat, p.entry_lon, p.entry_lat, p.exit_lon, p.exit_lat,
               p.vehicle_mask, p.car_spaces, p.scooter_spaces, p.heavy_moto_spaces, p.ev_spaces,
               p.heavy_moto_tier, p.structure_type, p.is_mechanical, p.is_free,
               p.fee_summary, p.opening_hours, p.max_height_m, p.live_provider, p.live_station_id
        FROM parking_lots p
        WHERE (p.vehicle_mask & ?) != 0
          AND (p.name_norm LIKE ? OR p.address LIKE ? OR p.town LIKE ? OR p.operator LIKE ?)
        LIMIT ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let st = stmt else {
            return []
        }
        defer { sqlite3_finalize(st) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_int(st, 1, maskBit)
        sqlite3_bind_text(st, 2, likePattern, -1, transient)
        sqlite3_bind_text(st, 3, likePattern, -1, transient)
        sqlite3_bind_text(st, 4, likePattern, -1, transient)
        sqlite3_bind_text(st, 5, likePattern, -1, transient)
        sqlite3_bind_int(st, 6, Int32(max(limit * 4, 240)))

        var results: [SHParkingLotItem] = []
        while sqlite3_step(st) == SQLITE_ROW {
            results.append(Self.decodeRow(st, center: center))
        }
        results.sort { $0.distanceMeters < $1.distanceMeters }
        if results.count > limit {
            results.removeSubrange(limit...)
        }
        return results
    }

    private static func colText(_ st: OpaquePointer, _ idx: Int32) -> String {
        guard let ptr = sqlite3_column_text(st, idx) else { return "" }
        return String(cString: ptr)
    }

    private static func colOptionalDouble(_ st: OpaquePointer, _ idx: Int32) -> Double? {
        guard sqlite3_column_type(st, idx) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(st, idx)
    }

    private static func decodeRow(_ st: OpaquePointer, center: CLLocationCoordinate2D) -> SHParkingLotItem {
        let lon = sqlite3_column_double(st, 7)
        let lat = sqlite3_column_double(st, 8)
        let dist = SHParkingLotItem.haversineMeters(center, CLLocationCoordinate2D(latitude: lat, longitude: lon))
        let tierRaw = UInt8(max(0, min(3, sqlite3_column_int(st, 18))))
        let structStr = colText(st, 19)
        let provStr = colText(st, 25)
        return SHParkingLotItem(
            id: sqlite3_column_int64(st, 0),
            name: colText(st, 1),
            operatorName: colText(st, 2),
            county: colText(st, 3),
            town: colText(st, 4),
            address: colText(st, 5),
            phone: colText(st, 6),
            latitude: lat,
            longitude: lon,
            entryLatitude: colOptionalDouble(st, 10),
            entryLongitude: colOptionalDouble(st, 9),
            exitLatitude: colOptionalDouble(st, 12),
            exitLongitude: colOptionalDouble(st, 11),
            vehicleMask: SHParkingVehicleMask(rawValue: UInt8(max(0, min(255, sqlite3_column_int(st, 13))))),
            carSpaces: Int(sqlite3_column_int(st, 14)),
            scooterSpaces: Int(sqlite3_column_int(st, 15)),
            heavyMotoSpaces: Int(sqlite3_column_int(st, 16)),
            evSpaces: Int(sqlite3_column_int(st, 17)),
            heavyMotoTier: SHHeavyMotoFriendlinessTier(rawValue: tierRaw) ?? .unknown,
            structureType: SHParkingStructureType(rawValue: structStr) ?? .unknown,
            isMechanical: sqlite3_column_int(st, 20) != 0,
            isFree: sqlite3_column_int(st, 21) != 0,
            feeSummary: colText(st, 22),
            openingHours: colText(st, 23),
            maxHeightMeters: sqlite3_column_double(st, 24),
            liveProvider: SHParkingLiveProvider(rawValue: provStr) ?? .none,
            liveStationID: colText(st, 26),
            distanceMeters: dist
        )
    }
}

// MARK: - Deterministic Preview & Test Fixtures

public struct SHPreviewParkingRepository: SHParkingRepository {
    public let items: [SHParkingLotItem]

    public init(items: [SHParkingLotItem] = SHParkingLotItem.previewSamples) {
        self.items = items
    }

    public func nearbyParkingLots(
        center: CLLocationCoordinate2D,
        radiusMeters: Double,
        vehicleMode: SHVehicleMode,
        limit: Int
    ) async -> [SHParkingLotItem] {
        items
            .map { $0.withDistance(from: center) }
            .filter { $0.supports(vehicleMode) && $0.distanceMeters <= radiusMeters }
            .sorted { $0.distanceMeters < $1.distanceMeters }
            .prefix(limit)
            .map { $0 }
    }

    public func searchParkingLots(
        keyword: String,
        center: CLLocationCoordinate2D,
        radiusMeters: Double,
        vehicleMode: SHVehicleMode,
        limit: Int
    ) async -> [SHParkingLotItem] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            return await nearbyParkingLots(center: center, radiusMeters: radiusMeters, vehicleMode: vehicleMode, limit: limit)
        }
        return items
            .map { $0.withDistance(from: center) }
            .filter { $0.supports(vehicleMode) && ($0.name.localizedCaseInsensitiveContains(q) || $0.address.localizedCaseInsensitiveContains(q)) }
            .sorted { $0.distanceMeters < $1.distanceMeters }
            .prefix(limit)
            .map { $0 }
    }
}

public extension SHParkingLotItem {
    static let previewSamples: [SHParkingLotItem] = [
        SHParkingLotItem(
            id: 1001,
            name: "府前廣場地下停車場",
            operatorName: "臺北市停車管理工程處",
            county: "台北市",
            town: "信義區",
            address: "松壽路1號地下",
            phone: "02-2722-0152",
            latitude: 25.03752,
            longitude: 121.56442,
            entryLatitude: 25.03695,
            entryLongitude: 121.56485,
            vehicleMask: [.car, .bigBike, .scooter],
            carSpaces: 1998,
            scooterSpaces: 1368,
            heavyMotoSpaces: 32,
            evSpaces: 24,
            heavyMotoTier: .dedicated,
            structureType: .underground,
            isMechanical: false,
            isFree: false,
            feeSummary: "小型車 30元/時（夜間10元/時）；機車計次20元；大型重機專區比照小型車收費",
            openingHours: "24小時營業",
            maxHeightMeters: 2.1,
            liveProvider: .taipei,
            liveStationID: "TPE0024",
            distanceMeters: 280
        ),
        SHParkingLotItem(
            id: 1002,
            name: "信義廣場平面停車場",
            operatorName: "嘟嘟房",
            county: "台北市",
            town: "信義區",
            address: "信義路五段11號旁",
            phone: "02-2655-0818",
            latitude: 25.03320,
            longitude: 121.56610,
            vehicleMask: [.car, .bigBike],
            carSpaces: 145,
            scooterSpaces: 0,
            heavyMotoSpaces: 0,
            evSpaces: 6,
            heavyMotoTier: .friendly,
            structureType: .surface,
            isMechanical: false,
            isFree: false,
            feeSummary: "平日 60元/時，假日 80元/時，當日最高 360元",
            openingHours: "00:00–24:00",
            maxHeightMeters: 0.0,
            liveProvider: .taipei,
            liveStationID: "TPE0002",
            distanceMeters: 420
        ),
        SHParkingLotItem(
            id: 1003,
            name: "忠孝立體機械停車塔",
            operatorName: "民營停車",
            county: "台北市",
            town: "大安區",
            address: "忠孝東路四段180號",
            phone: "",
            latitude: 25.04140,
            longitude: 121.55180,
            vehicleMask: [.car, .bigBike],
            carSpaces: 64,
            scooterSpaces: 0,
            heavyMotoSpaces: 0,
            evSpaces: 0,
            heavyMotoTier: .cautionMechanical,
            structureType: .mechanical,
            isMechanical: true,
            isFree: false,
            feeSummary: "小型車 80元/時，限高 1.75m（機械升降塔式）",
            openingHours: "07:00–23:00",
            maxHeightMeters: 1.75,
            liveProvider: .none,
            liveStationID: "",
            distanceMeters: 640
        ),
        SHParkingLotItem(
            id: 1004,
            name: "台北101周邊機車停車區",
            operatorName: "臺北市停管處",
            county: "台北市",
            town: "信義區",
            address: "松智路與信義路五段口",
            phone: "",
            latitude: 25.03385,
            longitude: 121.56530,
            vehicleMask: [.scooter],
            carSpaces: 0,
            scooterSpaces: 220,
            heavyMotoSpaces: 0,
            evSpaces: 0,
            heavyMotoTier: .unknown,
            structureType: .surface,
            isMechanical: false,
            isFree: true,
            feeSummary: "免費機車格位（部分路段平日計次 20元）",
            openingHours: "24小時開放",
            maxHeightMeters: 0.0,
            liveProvider: .none,
            liveStationID: "",
            distanceMeters: 150
        )
    ]
}
