import Foundation
import CoreGraphics
#if canImport(Darwin)
import Darwin
#endif
import CoreLocation
import CxxStdlib
import ShioriMapCore

/// Swift 6 Sendable vehicle mode mapped 1:1 to `shiori::VehicleType`.
public enum SHVehicleMode: UInt8, Sendable, CaseIterable, Codable, Identifiable {
    case car = 0        // 汽車
    case bigBike = 1    // 大型重機 >=250cc 黃/紅牌
    case scooter = 2    // 普通白/綠牌機車 <250cc

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .car: return "汽車"
        case .bigBike: return "大型重機"
        case .scooter: return "白牌機車"
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .car: return "car.fill"
        case .bigBike: return "motorcycle.fill"
        case .scooter: return "moped.fill"
        }
    }

    var cxxValue: shiori.VehicleType {
        switch self {
        case .car: return .Car
        case .bigBike: return .BigBike
        case .scooter: return .Scooter
        }
    }
}

public enum SHRoadLayerLock: UInt8, Sendable, Codable, Equatable, Hashable {
    case automatic = 0
    case elevatedOnly = 1
    case surfaceOnly = 2
    case fastLaneOnly = 3
    case slowLaneOnly = 4

    public var displayBadge: String {
        switch self {
        case .automatic: return "智慧判別"
        case .elevatedOnly: return "鎖定高架"
        case .surfaceOnly: return "鎖定平面"
        case .fastLaneOnly: return "鎖定快車道"
        case .slowLaneOnly: return "鎖定慢車道"
        }
    }

    var cxxValue: shiori.RoadLayerFilter {
        switch self {
        case .automatic: return .Auto
        case .elevatedOnly: return .ElevatedOnly
        case .surfaceOnly: return .SurfaceOnly
        case .fastLaneOnly: return .FastLaneOnly
        case .slowLaneOnly: return .SlowLaneOnly
        }
    }

    init(cxxValue: shiori.RoadLayerFilter) {
        if cxxValue == .ElevatedOnly {
            self = .elevatedOnly
        } else if cxxValue == .SurfaceOnly {
            self = .surfaceOnly
        } else if cxxValue == .FastLaneOnly {
            self = .fastLaneOnly
        } else if cxxValue == .SlowLaneOnly {
            self = .slowLaneOnly
        } else {
            self = .automatic
        }
    }
}

public struct SHParallelRoadOption: Identifiable, Sendable, Equatable {
    public let id: UInt8
    public let targetLock: SHRoadLayerLock
    public let globalLinkID: UInt32
    public let label: String
    public let roadName: String
    public let distanceMeters: Double
    public let isCurrent: Bool

    public init(
        targetLock: SHRoadLayerLock,
        globalLinkID: UInt32,
        label: String,
        roadName: String,
        distanceMeters: Double,
        isCurrent: Bool
    ) {
        self.id = targetLock.rawValue
        self.targetLock = targetLock
        self.globalLinkID = globalLinkID
        self.label = label
        self.roadName = roadName
        self.distanceMeters = distanceMeters
        self.isCurrent = isCurrent
    }
}

public enum SHManeuverKind: UInt8, Sendable, Codable {
    case depart = 0
    case straight = 1
    case slightRight = 2
    case turnRight = 3
    case sharpRight = 4
    case slightLeft = 5
    case turnLeft = 6
    case sharpLeft = 7
    case uTurn = 8
    case twoStageLeftTurn = 9
    case enterRamp = 10
    case enterTunnel = 11
    case arrive = 12
    case enterRampLeft = 13
    case enterRoundabout = 14

    public var sfSymbolName: String {
        switch self {
        case .depart: return "location.north.line.fill"
        case .straight: return "arrow.up"
        case .slightRight: return "arrow.up.right"
        case .turnRight: return "arrow.turn.up.right"
        case .sharpRight: return "arrow.uturn.right"
        case .slightLeft: return "arrow.up.left"
        case .turnLeft: return "arrow.turn.up.left"
        case .sharpLeft: return "arrow.uturn.left"
        case .uTurn: return "arrow.uturn.down"
        case .twoStageLeftTurn: return "2.square.fill"
        case .enterRamp: return "arrow.up.right"
        case .enterRampLeft: return "arrow.up.left"
        case .enterRoundabout: return "arrow.triangle.2.circlepath"
        case .enterTunnel: return "road.lanes.curved.right"
        case .arrive: return "flag.checkered"
        }
    }
}

public struct SHRoutePreferences: Sendable, Codable, Equatable {
    public var vehicle: SHVehicleMode = .car
    public var avoidTolls: Bool = false
    public var fewerTrafficLights: Bool = false
    public var avoidNarrowAlleys: Bool = true
    public var unlockBigBikeFreeway: Bool = false
    public var startLayer: SHRoadLayerLock = .automatic
    public var useOfflineTraffic: Bool = true
    public var pinnedOriginLinkID: UInt32? = nil

    public init(
        vehicle: SHVehicleMode = .car,
        avoidTolls: Bool = false,
        fewerTrafficLights: Bool = false,
        avoidNarrowAlleys: Bool = true,
        unlockBigBikeFreeway: Bool = false,
        startLayer: SHRoadLayerLock = .automatic,
        useOfflineTraffic: Bool = true,
        pinnedOriginLinkID: UInt32? = nil
    ) {
        self.vehicle = vehicle
        self.avoidTolls = avoidTolls
        self.fewerTrafficLights = fewerTrafficLights
        self.avoidNarrowAlleys = avoidNarrowAlleys
        self.unlockBigBikeFreeway = unlockBigBikeFreeway
        self.startLayer = startLayer
        self.useOfflineTraffic = useOfflineTraffic
        self.pinnedOriginLinkID = pinnedOriginLinkID
    }
}

public struct SHRouteStep: Identifiable, Sendable {
    public let id = UUID()
    public let maneuver: SHManeuverKind
    public let roadName: String
    public let junctionImageName: String?
    public let distanceMeters: Double
    public let durationSeconds: Double
    public let coordinate: CLLocationCoordinate2D
    public let polylineVertexIndex: Int
    public let voiceKey: String
    public let isElevated: Bool
    public let isTunnel: Bool
    public let junctionEndVertexIndex: Int
    public let hasTrafficLight: Bool
    public let roadFRC: UInt8
    public let laneCount: UInt8
    public let recommendedLaneMask: UInt8
    public let entersFastLane: Bool
    public let entersSlowLane: Bool
    public let isFirstIntersectionAfterSignal: Bool
    public let roundaboutExitNumber: UInt8
    public let isRoundaboutExit: Bool
    public let signpostText: String?
    public let signpostBoardStyle: UInt8
    public let realImageDay: String?
    public let realImageNight: String?
    public let laneArrowMasks: [UInt16]
    public let physicalLaneCount: UInt8

    public init(
        maneuver: SHManeuverKind,
        roadName: String,
        junctionImageName: String?,
        distanceMeters: Double,
        durationSeconds: Double,
        coordinate: CLLocationCoordinate2D,
        polylineVertexIndex: Int,
        voiceKey: String,
        isElevated: Bool,
        isTunnel: Bool,
        junctionEndVertexIndex: Int? = nil,
        hasTrafficLight: Bool = false,
        roadFRC: UInt8 = 5,
        laneCount: UInt8 = 0,
        recommendedLaneMask: UInt8 = 0,
        entersFastLane: Bool = false,
        entersSlowLane: Bool = false,
        isFirstIntersectionAfterSignal: Bool = false,
        roundaboutExitNumber: UInt8 = 0,
        isRoundaboutExit: Bool = false,
        signpostText: String? = nil,
        signpostBoardStyle: UInt8 = 0,
        realImageDay: String? = nil,
        realImageNight: String? = nil,
        laneArrowMasks: [UInt16] = [],
        physicalLaneCount: UInt8 = 0
    ) {
        self.maneuver = maneuver
        self.roadName = roadName
        self.junctionImageName = junctionImageName
        self.distanceMeters = distanceMeters
        self.durationSeconds = durationSeconds
        self.coordinate = coordinate
        self.polylineVertexIndex = polylineVertexIndex
        self.voiceKey = voiceKey
        self.isElevated = isElevated
        self.isTunnel = isTunnel
        self.junctionEndVertexIndex = junctionEndVertexIndex ?? polylineVertexIndex
        self.hasTrafficLight = hasTrafficLight
        self.roadFRC = roadFRC
        self.laneCount = laneCount
        self.recommendedLaneMask = recommendedLaneMask
        self.entersFastLane = entersFastLane
        self.entersSlowLane = entersSlowLane
        self.isFirstIntersectionAfterSignal = isFirstIntersectionAfterSignal
        self.roundaboutExitNumber = roundaboutExitNumber
        self.isRoundaboutExit = isRoundaboutExit
        self.signpostText = signpostText
        self.signpostBoardStyle = signpostBoardStyle
        self.realImageDay = realImageDay
        self.realImageNight = realImageNight
        self.laneArrowMasks = laneArrowMasks
        self.physicalLaneCount = physicalLaneCount
    }
}

public enum SHJunctionEventTriggerKind: UInt8, Sendable, Codable, Equatable {
    case freewayExitOrSplit = 0
    case complexRampOrMerge = 1
    case roundabout = 2
    case complexSurface = 3
}

public struct SHRouteJunctionEvent: Identifiable, Sendable, Equatable {
    public let id: UInt32
    public let kind: SHJunctionEventTriggerKind
    public let anchorLinkIndex: Int
    public let anchorVertexIndex: Int
    public let exitVertexIndex: Int
    public let anchorRouteMeters: Double
    public let exitRouteMeters: Double
    public let anchorCoordinate: CLLocationCoordinate2D
    public let approachHeadingDegrees: Double
    public let maneuver: SHManeuverKind
    public let roadFRC: UInt8
    public let laneCount: UInt8
    public let physicalLaneCount: UInt8
    public let recommendedLaneMask: UInt8
    public let laneArrowMasks: [UInt16]
    public let roadName: String
    public let signpostText: String?
    public let signpostBoardStyle: UInt8
    public let staticImageKey: String?
    public let realImageDay: String?
    public let realImageNight: String?
    public let preMergeCutInCoordinate: CLLocationCoordinate2D?
    public let priority: UInt8

    public init(
        id: UInt32,
        kind: SHJunctionEventTriggerKind,
        anchorLinkIndex: Int,
        anchorVertexIndex: Int,
        exitVertexIndex: Int,
        anchorRouteMeters: Double,
        exitRouteMeters: Double,
        anchorCoordinate: CLLocationCoordinate2D,
        approachHeadingDegrees: Double,
        maneuver: SHManeuverKind,
        roadFRC: UInt8,
        laneCount: UInt8 = 0,
        physicalLaneCount: UInt8 = 0,
        recommendedLaneMask: UInt8 = 0,
        laneArrowMasks: [UInt16] = [],
        roadName: String = "",
        signpostText: String? = nil,
        signpostBoardStyle: UInt8 = 0,
        staticImageKey: String? = nil,
        realImageDay: String? = nil,
        realImageNight: String? = nil,
        preMergeCutInCoordinate: CLLocationCoordinate2D? = nil,
        priority: UInt8 = 2
    ) {
        self.id = id
        self.kind = kind
        self.anchorLinkIndex = anchorLinkIndex
        self.anchorVertexIndex = anchorVertexIndex
        self.exitVertexIndex = exitVertexIndex
        self.anchorRouteMeters = anchorRouteMeters
        self.exitRouteMeters = exitRouteMeters
        self.anchorCoordinate = anchorCoordinate
        self.approachHeadingDegrees = approachHeadingDegrees
        self.maneuver = maneuver
        self.roadFRC = roadFRC
        self.laneCount = laneCount
        self.physicalLaneCount = physicalLaneCount
        self.recommendedLaneMask = recommendedLaneMask
        self.laneArrowMasks = laneArrowMasks
        self.roadName = roadName
        self.signpostText = signpostText
        self.signpostBoardStyle = signpostBoardStyle
        self.staticImageKey = staticImageKey
        self.realImageDay = realImageDay
        self.realImageNight = realImageNight
        self.preMergeCutInCoordinate = preMergeCutInCoordinate
        self.priority = priority
    }

    public static func == (lhs: SHRouteJunctionEvent, rhs: SHRouteJunctionEvent) -> Bool {
        lhs.id == rhs.id &&
        lhs.kind == rhs.kind &&
        lhs.anchorVertexIndex == rhs.anchorVertexIndex &&
        lhs.exitVertexIndex == rhs.exitVertexIndex &&
        lhs.anchorRouteMeters == rhs.anchorRouteMeters &&
        lhs.exitRouteMeters == rhs.exitRouteMeters &&
        lhs.maneuver == rhs.maneuver &&
        lhs.priority == rhs.priority
    }
}

public struct SHCalculatedRoute: Identifiable, Sendable {
    public let id = UUID()
    public let strategyLabel: String
    public let vehicle: SHVehicleMode
    public let totalDistanceMeters: Double
    public let expectedTravelTimeSeconds: Double
    public let trafficLightCount: UInt32
    public let twoStageLeftTurnCount: UInt32
    public let linkIDs: [UInt32]
    public let coordinates: [CLLocationCoordinate2D]
    public let steps: [SHRouteStep]
    public let computeTimeMs: Double
    public let trafficLightVertexIndices: [Int]
    public let unsignalizedLeftTurnVertexIndices: [Int]
    public let unsignalizedRightTurnVertexIndices: [Int]
    public let trafficDelaySeconds: Double
    public let trafficModerateMeters: Double
    public let trafficCongestedMeters: Double
    public let usedOfflineTraffic: Bool
    public let junctionEvents: [SHRouteJunctionEvent]
    public let snappedDestinationCoordinate: CLLocationCoordinate2D?
    public let destinationArrivalSide: SHDestinationArrivalSide
    public let destinationLateralOffsetMeters: Double
    public let destinationApproachHeadingDegrees: Double?
    public let destinationRoadMatched: Bool

    public init(
        strategyLabel: String,
        vehicle: SHVehicleMode,
        totalDistanceMeters: Double,
        expectedTravelTimeSeconds: Double,
        trafficLightCount: UInt32,
        twoStageLeftTurnCount: UInt32,
        linkIDs: [UInt32] = [],
        coordinates: [CLLocationCoordinate2D],
        steps: [SHRouteStep],
        computeTimeMs: Double,
        trafficLightVertexIndices: [Int] = [],
        unsignalizedLeftTurnVertexIndices: [Int] = [],
        unsignalizedRightTurnVertexIndices: [Int] = [],
        trafficDelaySeconds: Double = 0.0,
        trafficModerateMeters: Double = 0.0,
        trafficCongestedMeters: Double = 0.0,
        usedOfflineTraffic: Bool = false,
        junctionEvents: [SHRouteJunctionEvent] = [],
        snappedDestinationCoordinate: CLLocationCoordinate2D? = nil,
        destinationArrivalSide: SHDestinationArrivalSide = .unknown,
        destinationLateralOffsetMeters: Double = 0.0,
        destinationApproachHeadingDegrees: Double? = nil,
        destinationRoadMatched: Bool = true
    ) {
        self.strategyLabel = strategyLabel
        self.vehicle = vehicle
        self.totalDistanceMeters = totalDistanceMeters
        self.expectedTravelTimeSeconds = expectedTravelTimeSeconds
        self.trafficLightCount = trafficLightCount
        self.twoStageLeftTurnCount = twoStageLeftTurnCount
        self.linkIDs = linkIDs
        self.coordinates = coordinates
        self.steps = steps
        self.computeTimeMs = computeTimeMs
        self.trafficLightVertexIndices = trafficLightVertexIndices
        self.unsignalizedLeftTurnVertexIndices = unsignalizedLeftTurnVertexIndices
        self.unsignalizedRightTurnVertexIndices = unsignalizedRightTurnVertexIndices
        self.trafficDelaySeconds = trafficDelaySeconds
        self.trafficModerateMeters = trafficModerateMeters
        self.trafficCongestedMeters = trafficCongestedMeters
        self.usedOfflineTraffic = usedOfflineTraffic
        self.junctionEvents = junctionEvents
        self.snappedDestinationCoordinate = snappedDestinationCoordinate
        self.destinationArrivalSide = destinationArrivalSide
        self.destinationLateralOffsetMeters = destinationLateralOffsetMeters
        self.destinationApproachHeadingDegrees = destinationApproachHeadingDegrees
        self.destinationRoadMatched = destinationRoadMatched
    }
}

public enum SHDestinationArrivalSide: UInt8, Sendable, Codable, Equatable {
    case ahead = 0
    case left = 1
    case right = 2
    case unknown = 3

    public init(rawCode: UInt8) {
        self = SHDestinationArrivalSide(rawValue: rawCode) ?? .unknown
    }
}

public struct SHDestinationHint: Sendable, Codable, Equatable {
    public let roadName: String
    public let alleyToken: String
    public let targetLinkID: UInt32?
    public let preferRightSide: Bool

    public init(
        roadName: String = "",
        alleyToken: String = "",
        targetLinkID: UInt32? = nil,
        preferRightSide: Bool = true
    ) {
        self.roadName = roadName
        self.alleyToken = alleyToken
        self.targetLinkID = targetLinkID
        self.preferRightSide = preferRightSide
    }

    public var isEmpty: Bool {
        roadName.isEmpty && alleyToken.isEmpty && targetLinkID == nil
    }

    /// Normalizes a Taiwan road name (`臺→台`, half-width digits, strips fast/slow lane suffixes & delimiters).
    public static func normalizeRoadName(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        text = text.replacingOccurrences(of: "臺", with: "台")
        var halfWidth = ""
        halfWidth.reserveCapacity(text.count)
        for ch in text {
            if ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first {
                let v = scalar.value
                if v >= 0xFF10 && v <= 0xFF19, let ascii = UnicodeScalar(v - 0xFEE0) {
                    halfWidth.append(Character(ascii))
                    continue
                }
            }
            halfWidth.append(ch)
        }
        text = halfWidth
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
        for suffix in ["(快車道)", "(慢車道)", "（快車道）", "（慢車道）", "機慢車道", "快車道", "慢車道"] {
            text = text.replacingOccurrences(of: suffix, with: "")
        }
        let segDigits: [(String, String)] = [
            ("10段", "十段"), ("1段", "一段"), ("2段", "二段"), ("3段", "三段"),
            ("4段", "四段"), ("5段", "五段"), ("6段", "六段"), ("7段", "七段"),
            ("8段", "八段"), ("9段", "九段")
        ]
        for (d, zh) in segDigits where text.contains(d) {
            text = text.replacingOccurrences(of: d, with: zh)
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "•·/\\:-—、："))
    }

    /// Parses normalized Taiwan road name and alley/lane token (`"188巷"`, `"188巷4弄"`, `"4弄"`)
    /// from an address string (fallback for legacy favorites, recents, Google Maps links, and POIs).
    public static func parse(
        fromAddress address: String?,
        targetLinkID: UInt32? = nil,
        preferRightSide: Bool = true
    ) -> SHDestinationHint? {
        let validLinkID: UInt32? = (targetLinkID != nil && targetLinkID != UInt32.max) ? targetLinkID : nil
        guard let raw = address?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            if let lid = validLinkID {
                return SHDestinationHint(roadName: "", alleyToken: "", targetLinkID: lid, preferRightSide: preferRightSide)
            }
            return nil
        }

        var text = normalizeRoadName(raw)
        // Strip leading Taiwan postal code (3–6 digits)
        if let postal = text.range(of: #"^\d{3,6}"#, options: .regularExpression) {
            text.removeSubrange(postal)
        }
        // Ignore bare coordinate pairs ("25.03396,121.56447")
        if text.range(of: #"^-?\d{1,2}\.\d+[,，]-?\d{1,3}\.\d+$"#, options: .regularExpression) != nil {
            if let lid = validLinkID {
                return SHDestinationHint(roadName: "", alleyToken: "", targetLinkID: lid, preferRightSide: preferRightSide)
            }
            return nil
        }
        // Strip country/county/district prefixes without clipping road names like 台灣大道 or 新市路
        if let adminRange = text.range(
            of: #"^(?:台灣(?!大道|路|街)|中華民國)?(?:[^縣市]{1,4}[縣市])?(?:[^區市鎮鄉]{1,5}(?:區|鎮|鄉|市(?!路|街|大道|[一二三四五六七八九十\d]路)))?"#,
            options: .regularExpression
        ) {
            let remainder = String(text[adminRange.upperBound...])
            if !remainder.isEmpty {
                text = remainder
            }
        }
        // Strip optional village/neighbor prefixes (without crossing 路/街)
        if let liRange = text.range(of: #"^(?:[^里路街]{1,4}里)?(?:\d+鄰)?"#, options: .regularExpression) {
            let remainder = String(text[liRange.upperBound...])
            if !remainder.isEmpty {
                text = remainder
            }
        }

        let roadPattern = #"([^0-9\s,，\(\)（）•·]+?(?:大道|路|街)(?:[一二三四五六七八九十]+段)?)"#
        var roadName = ""
        var afterRoad = text
        if let r = text.range(of: roadPattern, options: .regularExpression) {
            roadName = String(text[r])
            if let sepIdx = roadName.lastIndex(where: { $0 == "/" || $0 == "：" || $0 == ":" || $0 == "、" || $0 == "—" || $0 == "-" }) {
                roadName = String(roadName[roadName.index(after: sepIdx)...])
            }
            afterRoad = String(text[r.upperBound...])
        }

        var lanePart = ""
        var alleyPart = ""
        if let lr = afterRoad.range(of: #"^(\d+(?:之\d+|-\d+)?巷)"#, options: .regularExpression) {
            lanePart = String(afterRoad[lr]).replacingOccurrences(of: "-", with: "之")
            let rest = String(afterRoad[lr.upperBound...])
            if let ar = rest.range(of: #"^(\d+(?:之\d+|-\d+)?弄)"#, options: .regularExpression) {
                alleyPart = String(rest[ar]).replacingOccurrences(of: "-", with: "之")
            }
        } else if let ar = afterRoad.range(of: #"^(\d+(?:之\d+|-\d+)?弄)"#, options: .regularExpression) {
            alleyPart = String(afterRoad[ar]).replacingOccurrences(of: "-", with: "之")
        }
        let alleyToken = lanePart + alleyPart

        guard !roadName.isEmpty || !alleyToken.isEmpty || validLinkID != nil else {
            return nil
        }
        return SHDestinationHint(
            roadName: roadName,
            alleyToken: alleyToken,
            targetLinkID: validLinkID,
            preferRightSide: preferRightSide
        )
    }
}

public struct SHRoadSnapInfo: Sendable {
    public let globalLinkID: UInt32
    public let snappedCoordinate: CLLocationCoordinate2D
    public let distanceMeters: Double
    public let matchScore: Double
    public let fractionAlongLink: Double
    public let snappedForwardSE: Bool
    public let roadHeadingDegrees: Double
    public let roadName: String
    public let laneLabel: String
    public let nearbyDoorplate: String
    public let speedLimitKmh: Int
    public let isElevated: Bool
    public let isRamp: Bool
    public let isTunnel: Bool
    public let hasParallelElevatedOrSurface: Bool
    public let isWrongWay: Bool
    public let routeNumber: String
    public let routeDirection: String
    public let routeMileageKm: Double?
    public let adminDistrict: String
    public let heightLimitMeters: Float
    public let openShoulderActive: Bool
    public let openShoulderSpeedKmh: Int
    public let openShoulderHours: String
    public let roadkillHazardAhead: Bool
    public let roadkillDistanceMeters: Double
    public let nextHighwayFacilityName: String
    public let nextHighwayFacilityDistMeters: Double
    public let upcomingLaneArrows: [UInt16]
    public let roadFRC: UInt8

    public init(
        globalLinkID: UInt32,
        snappedCoordinate: CLLocationCoordinate2D,
        distanceMeters: Double,
        matchScore: Double = 0.0,
        fractionAlongLink: Double,
        snappedForwardSE: Bool,
        roadHeadingDegrees: Double,
        roadName: String,
        laneLabel: String,
        nearbyDoorplate: String,
        speedLimitKmh: Int,
        isElevated: Bool,
        isRamp: Bool = false,
        isTunnel: Bool,
        hasParallelElevatedOrSurface: Bool,
        isWrongWay: Bool = false,
        routeNumber: String = "",
        routeDirection: String = "",
        routeMileageKm: Double? = nil,
        adminDistrict: String = "",
        heightLimitMeters: Float = 0.0,
        openShoulderActive: Bool = false,
        openShoulderSpeedKmh: Int = 0,
        openShoulderHours: String = "",
        roadkillHazardAhead: Bool = false,
        roadkillDistanceMeters: Double = 0.0,
        nextHighwayFacilityName: String = "",
        nextHighwayFacilityDistMeters: Double = 0.0,
        upcomingLaneArrows: [UInt16] = [],
        roadFRC: UInt8 = 5
    ) {
        self.globalLinkID = globalLinkID
        self.snappedCoordinate = snappedCoordinate
        self.distanceMeters = distanceMeters
        self.matchScore = matchScore
        self.fractionAlongLink = fractionAlongLink
        self.snappedForwardSE = snappedForwardSE
        self.roadHeadingDegrees = roadHeadingDegrees
        self.roadName = roadName
        self.laneLabel = laneLabel
        self.nearbyDoorplate = nearbyDoorplate
        self.speedLimitKmh = speedLimitKmh
        self.isElevated = isElevated
        self.isRamp = isRamp
        self.isTunnel = isTunnel
        self.hasParallelElevatedOrSurface = hasParallelElevatedOrSurface
        self.isWrongWay = isWrongWay
        self.routeNumber = routeNumber
        self.routeDirection = routeDirection
        self.routeMileageKm = routeMileageKm
        self.adminDistrict = adminDistrict
        self.heightLimitMeters = heightLimitMeters
        self.openShoulderActive = openShoulderActive
        self.openShoulderSpeedKmh = openShoulderSpeedKmh
        self.openShoulderHours = openShoulderHours
        self.roadkillHazardAhead = roadkillHazardAhead
        self.roadkillDistanceMeters = roadkillDistanceMeters
        self.nextHighwayFacilityName = nextHighwayFacilityName
        self.nextHighwayFacilityDistMeters = nextHighwayFacilityDistMeters
        self.upcomingLaneArrows = upcomingLaneArrows
        self.roadFRC = roadFRC
    }
}

/// Heading-up local road polyline around an upcoming intersection for the Top-Down Tactical Junction View.
public struct SHJunctionLocalSegment: Identifiable, Sendable, Equatable {
    public let id: UInt32
    public let frc: UInt8
    public let widthDecimeters: UInt8
    /// Bit 0 = drivable forward along `points`, Bit 1 = drivable reverse along `points`.
    public let onewayFlags: UInt8
    public let isElevated: Bool
    public let isRamp: Bool
    public let isTunnel: Bool
    public let isOnActiveRoute: Bool
    /// Non-route outgoing branch directly diverging from an active-route fork node.
    public let isCompetingFork: Bool
    /// Non-route road on a DIFFERENT vertical layer (e.g. surface beneath viaduct or overhead bridge above surface).
    public let isOtherVerticalLayer: Bool
    public let roadName: String
    /// Heading-up local meter coordinates relative to junction center (`+X` right, `+Y` ahead).
    public let points: [CGPoint]
    /// Elevation in meters, 1:1 with `points` (`localZ.count == points.count`).
    public let localZ: [Float]
    /// Raw `SnetRoadForm` code for structural styling (viaduct, bridge, tunnel, ramp, etc.).
    public let roadForm: UInt8
    /// Coarse vertical layer (`-1` underground, `0` surface, `+1` elevated).
    public let baseTier: Int8
    /// Directional physical lane count from `lane_conns_` (`0` = unknown).
    public let laneCount: UInt8

    public init(
        id: UInt32,
        frc: UInt8,
        widthDecimeters: UInt8,
        onewayFlags: UInt8 = 3,
        isElevated: Bool,
        isRamp: Bool,
        isTunnel: Bool,
        isOnActiveRoute: Bool,
        isCompetingFork: Bool = false,
        isOtherVerticalLayer: Bool = false,
        roadName: String,
        points: [CGPoint],
        localZ: [Float] = [],
        roadForm: UInt8 = 0,
        baseTier: Int8 = 0,
        laneCount: UInt8 = 0
    ) {
        self.id = id
        self.frc = frc
        self.widthDecimeters = widthDecimeters
        self.onewayFlags = onewayFlags
        self.isElevated = isElevated
        self.isRamp = isRamp
        self.isTunnel = isTunnel
        self.isOnActiveRoute = isOnActiveRoute
        self.isCompetingFork = isCompetingFork
        self.isOtherVerticalLayer = isOtherVerticalLayer
        self.roadName = roadName
        self.points = points
        self.localZ = localZ
        self.roadForm = roadForm
        self.baseTier = baseTier
        self.laneCount = laneCount
    }
}

public struct SHJunctionLocalGeometry: Sendable, Equatable {
    public let radiusMeters: Double
    public let approachHeadingDegrees: Double
    public let centerLatitude: Double
    public let centerLongitude: Double
    public let segments: [SHJunctionLocalSegment]
    public let activeRoutePoints: [CGPoint]
    /// Heading-up local coordinates of diverging fork gore apexes along the active route.
    public let forkPoints: [CGPoint]
    /// Elevation in meters along `activeRoutePoints` (`activeRouteZ.count == activeRoutePoints.count`).
    public let activeRouteZ: [Float]

    public init(
        radiusMeters: Double,
        approachHeadingDegrees: Double,
        centerLatitude: Double = 0.0,
        centerLongitude: Double = 0.0,
        segments: [SHJunctionLocalSegment],
        activeRoutePoints: [CGPoint],
        forkPoints: [CGPoint] = [],
        activeRouteZ: [Float] = []
    ) {
        self.radiusMeters = radiusMeters
        self.approachHeadingDegrees = approachHeadingDegrees
        self.centerLatitude = centerLatitude
        self.centerLongitude = centerLongitude
        self.segments = segments
        self.activeRoutePoints = activeRoutePoints
        self.forkPoints = forkPoints
        self.activeRouteZ = activeRouteZ
    }
}

/// Explicit module URLs for atomic RCU bundle mounting (supports multi-version releases, stacked tile deltas & overrides).
public struct SHMapBundlePaths: Sendable, Equatable {
    public let basemapPMTiles: URL
    public let basemapDeltaPMTiles: [URL]
    public let routingSnet: URL
    public let searchSqlite: URL
    public let alertsSqlite: URL
    public let junctionsSpack: URL?

    public init(
        basemapPMTiles: URL,
        basemapDeltaPMTiles: [URL] = [],
        routingSnet: URL,
        searchSqlite: URL,
        alertsSqlite: URL,
        junctionsSpack: URL? = nil
    ) {
        self.basemapPMTiles = basemapPMTiles
        self.basemapDeltaPMTiles = basemapDeltaPMTiles
        self.routingSnet = routingSnet
        self.searchSqlite = searchSqlite
        self.alertsSqlite = alertsSqlite
        self.junctionsSpack = junctionsSpack
    }
}

public struct SHAddressItem: Identifiable, Sendable {
    public let id = UUID()
    public let fullAddress: String
    public let county: String
    public let town: String
    public let road: String
    public let doorplate: String
    public let coordinate: CLLocationCoordinate2D
    public let targetLinkID: UInt32?
    public let alleyToken: String
    public let bindQuality: UInt8

    public init(
        fullAddress: String,
        county: String,
        town: String,
        road: String,
        doorplate: String,
        coordinate: CLLocationCoordinate2D,
        targetLinkID: UInt32? = nil,
        alleyToken: String = "",
        bindQuality: UInt8 = 255
    ) {
        self.fullAddress = fullAddress
        self.county = county
        self.town = town
        self.road = road
        self.doorplate = doorplate
        self.coordinate = coordinate
        self.targetLinkID = (targetLinkID != nil && targetLinkID != UInt32.max) ? targetLinkID : nil
        self.alleyToken = alleyToken
        self.bindQuality = bindQuality
    }

    public var destinationHint: SHDestinationHint {
        let parsed = SHDestinationHint.parse(fromAddress: fullAddress, targetLinkID: targetLinkID)
        let roadSplit = SHDestinationHint.parse(fromAddress: road, targetLinkID: targetLinkID)
        let resolvedRoad = (roadSplit?.roadName.isEmpty == false ? roadSplit!.roadName : nil)
            ?? (parsed?.roadName.isEmpty == false ? parsed!.roadName : nil)
            ?? SHDestinationHint.normalizeRoadName(road)
        let resolvedAlley = !alleyToken.isEmpty
            ? alleyToken
            : ((roadSplit?.alleyToken.isEmpty == false ? roadSplit!.alleyToken : nil) ?? parsed?.alleyToken ?? "")
        return SHDestinationHint(
            roadName: resolvedRoad,
            alleyToken: resolvedAlley,
            targetLinkID: targetLinkID,
            preferRightSide: true
        )
    }
}

public struct SHPoiItem: Identifiable, Sendable {
    public let id: UInt32
    public let name: String
    public let branchName: String
    public let address: String
    public let phone: String
    public let distanceMeters: Double
    public let coordinate: CLLocationCoordinate2D
    public let addrRoadName: String
    public let addrAlleyToken: String
    public let targetLinkID: UInt32?

    public init(
        id: UInt32,
        name: String,
        branchName: String,
        address: String,
        phone: String,
        distanceMeters: Double,
        coordinate: CLLocationCoordinate2D,
        addrRoadName: String = "",
        addrAlleyToken: String = "",
        targetLinkID: UInt32? = nil
    ) {
        self.id = id
        self.name = name
        self.branchName = branchName
        self.address = address
        self.phone = phone
        self.distanceMeters = distanceMeters
        self.coordinate = coordinate
        self.addrRoadName = addrRoadName
        self.addrAlleyToken = addrAlleyToken
        self.targetLinkID = (targetLinkID != nil && targetLinkID != UInt32.max) ? targetLinkID : nil
    }

    public var destinationHint: SHDestinationHint {
        let parsed = SHDestinationHint.parse(fromAddress: address, targetLinkID: targetLinkID)
        let roadSplit = addrRoadName.isEmpty ? nil : SHDestinationHint.parse(fromAddress: addrRoadName, targetLinkID: targetLinkID)
        let resolvedRoad = (roadSplit?.roadName.isEmpty == false ? roadSplit!.roadName : nil)
            ?? (!addrRoadName.isEmpty ? SHDestinationHint.normalizeRoadName(addrRoadName) : nil)
            ?? (parsed?.roadName ?? "")
        let resolvedAlley = !addrAlleyToken.isEmpty
            ? addrAlleyToken
            : ((roadSplit?.alleyToken.isEmpty == false ? roadSplit!.alleyToken : nil) ?? parsed?.alleyToken ?? "")
        return SHDestinationHint(
            roadName: resolvedRoad,
            alleyToken: resolvedAlley,
            targetLinkID: targetLinkID,
            preferRightSide: true
        )
    }
}

public struct SHIntersectionItem: Identifiable, Sendable {
    public let id = UUID()
    public let description: String
    public let roadA: String
    public let roadB: String
    public let coordinate: CLLocationCoordinate2D

    public var destinationHint: SHDestinationHint? {
        let primary = !roadA.isEmpty ? roadA : roadB
        return SHDestinationHint.parse(fromAddress: primary, preferRightSide: true)
    }
}

/// Enforcement camera type (alerts.sqlite `camera_type`). Raw values mirror `shiori::CameraType`.
public enum SHCameraType: UInt8, Sendable, Codable, CaseIterable, Equatable, Hashable {
    case fixedSpeed = 1
    case mobileSpeed = 2
    case redLight = 3
    case redLightSpeed = 4
    case sectionStart = 5
    case sectionEnd = 6
    case aiEnforcement = 7

    /// Stable text key used in alerts.sqlite and the live map tiles.
    public var key: String {
        switch self {
        case .fixedSpeed: return "fixed_speed"
        case .mobileSpeed: return "mobile_speed"
        case .redLight: return "red_light"
        case .redLightSpeed: return "red_light_speed"
        case .sectionStart: return "section_start"
        case .sectionEnd: return "section_end"
        case .aiEnforcement: return "ai_enforcement"
        }
    }

    public init(key: String) {
        self = SHCameraType.allCases.first(where: { $0.key == key }) ?? .fixedSpeed
    }

    public init(rawCode: UInt8) {
        self = SHCameraType(rawValue: rawCode) ?? .fixedSpeed
    }

    public var isSection: Bool { self == .sectionStart || self == .sectionEnd }
    /// Intersection-type enforcement (red light / AI) that is relevant regardless of corridor speed.
    public var isIntersectionEnforcement: Bool { self == .redLight || self == .redLightSpeed || self == .aiEnforcement }
}

public struct SHSpeedCameraAlert: Identifiable, Sendable {
    public let id: Int32
    public let coordinate: CLLocationCoordinate2D
    /// Map icon anchor coordinate (equals intersection centroid for merged AI enforcement markers; otherwise `coordinate`).
    public let displayCoordinate: CLLocationCoordinate2D
    public let distanceMeters: Double
    public let speedLimitKmh: Int
    public let cameraType: SHCameraType
    public let sectionLengthMeters: Int
    public let isOverspeed: Bool
    public let overspeedDeltaKmh: Double
    public let globalLinkID: UInt32
    public let pairedCameraID: Int32
    public let roadName: String
    public let enforcementTags: UInt32
    public let enforcementTagCount: UInt8
    public let enforcementLabel: String

    public init(
        id: Int32,
        coordinate: CLLocationCoordinate2D,
        displayCoordinate: CLLocationCoordinate2D? = nil,
        distanceMeters: Double,
        speedLimitKmh: Int,
        cameraType: SHCameraType,
        sectionLengthMeters: Int = 0,
        isOverspeed: Bool = false,
        overspeedDeltaKmh: Double = 0,
        globalLinkID: UInt32 = 0,
        pairedCameraID: Int32 = 0,
        roadName: String = "",
        enforcementTags: UInt32 = 0,
        enforcementTagCount: UInt8 = 0,
        enforcementLabel: String = ""
    ) {
        self.id = id
        self.coordinate = coordinate
        self.displayCoordinate = displayCoordinate ?? coordinate
        self.distanceMeters = distanceMeters
        self.speedLimitKmh = speedLimitKmh
        self.cameraType = cameraType
        self.sectionLengthMeters = sectionLengthMeters
        self.isOverspeed = isOverspeed
        self.overspeedDeltaKmh = overspeedDeltaKmh
        self.globalLinkID = globalLinkID
        self.pairedCameraID = pairedCameraID
        self.roadName = roadName
        self.enforcementTags = enforcementTags
        self.enforcementTagCount = enforcementTagCount
        self.enforcementLabel = enforcementLabel
    }

    /// Individual enforced violations (Traditional Chinese labels, e.g. "闖紅燈").
    public var enforcementItems: [String] {
        guard !enforcementLabel.isEmpty else { return [] }
        return enforcementLabel.split(separator: "、").map(String.init)
    }

    public var typeLabel: String {
        switch cameraType {
        case .sectionStart: return "區間測速"
        case .sectionEnd: return "區間終點"
        case .redLightSpeed: return "闖紅燈測速"
        case .redLight: return "闖紅燈照相"
        case .aiEnforcement:
            if enforcementTagCount == 1 && !enforcementLabel.isEmpty {
                return enforcementLabel
            }
            return enforcementTagCount >= 2 ? "多種科技執法" : "科技執法"
        case .mobileSpeed: return "常有取締"
        case .fixedSpeed: return speedLimitKmh > 0 ? "固定測速" : "科技執法"
        }
    }
}

/// Projection of the vehicle onto an active section-speed zone corridor (start gate -> end gate) from `alerts.sqlite`.
public struct SHSectionCorridorFix: Sendable, Equatable {
    public let lateralMeters: Double
    public let alongMeters: Double
    public let remainingMeters: Double
    public let corridorHeadingDegrees: Double

    public init(lateralMeters: Double, alongMeters: Double, remainingMeters: Double, corridorHeadingDegrees: Double) {
        self.lateralMeters = lateralMeters
        self.alongMeters = alongMeters
        self.remainingMeters = remainingMeters
        self.corridorHeadingDegrees = corridorHeadingDegrees
    }
}

public struct SHSectionSpeedZoneState: Sendable, Equatable {
    public let startCameraID: Int32
    public let endCameraID: Int32
    public let speedLimitKmh: Int
    public let zoneLengthMeters: Int
    public let roadName: String
    public var traveledMeters: Double
    public var elapsedSeconds: Double
    public var averageSpeedKmh: Double
    public var remainingMeters: Double
    public var recommendedTargetSpeedKmh: Int?
    public var recommendedExactSpeedKmh: Int?
    public let latitude: Double
    public let longitude: Double

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    public init(
        startCameraID: Int32,
        endCameraID: Int32,
        speedLimitKmh: Int,
        zoneLengthMeters: Int,
        roadName: String,
        traveledMeters: Double,
        elapsedSeconds: Double,
        averageSpeedKmh: Double,
        remainingMeters: Double,
        recommendedTargetSpeedKmh: Int? = nil,
        recommendedExactSpeedKmh: Int? = nil,
        coordinate: CLLocationCoordinate2D
    ) {
        self.startCameraID = startCameraID
        self.endCameraID = endCameraID
        self.speedLimitKmh = speedLimitKmh
        self.zoneLengthMeters = zoneLengthMeters
        self.roadName = roadName
        self.traveledMeters = traveledMeters
        self.elapsedSeconds = elapsedSeconds
        self.averageSpeedKmh = averageSpeedKmh
        self.remainingMeters = remainingMeters
        self.recommendedTargetSpeedKmh = recommendedTargetSpeedKmh
        self.recommendedExactSpeedKmh = recommendedExactSpeedKmh
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
    }
}

public struct SHEnforcementDetailItem: Identifiable, Sendable, Equatable {
    public let id: Int32
    public let cameraID: Int32
    public let cameraType: SHCameraType
    public let speedLimitKmh: Int
    public let sectionLengthMeters: Int
    public let roadName: String
    public let distanceMeters: Double?
    public let latitude: Double
    public let longitude: Double
    public let enforcementTags: UInt32
    public let enforcementTagCount: UInt8
    public let enforcementLabel: String
    public let descriptionText: String

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    public var enforcementItems: [String] {
        guard !enforcementLabel.isEmpty else { return [] }
        return enforcementLabel.split(separator: "、").map(String.init)
    }

    public var title: String {
        switch cameraType {
        case .sectionStart: return "區間測速起點門架"
        case .sectionEnd: return "區間測速終點門架"
        case .redLightSpeed: return "闖紅燈兼測速照相"
        case .redLight: return "闖紅燈照相"
        case .aiEnforcement:
            if enforcementTagCount == 1 && !enforcementLabel.isEmpty {
                return "科技執法・\(enforcementLabel)"
            }
            return enforcementTagCount >= 2 ? "多功能科技執法（\(enforcementTagCount) 項取締）" : Self.inferredTechEnforcementTitle(roadName: roadName)
        case .mobileSpeed: return "常有流動測速取締"
        case .fixedSpeed: return speedLimitKmh > 0 ? "固定式測速照相" : "科技執法監測點"
        }
    }

    private static func inferredTechEnforcementTitle(roadName: String) -> String {
        if roadName.contains("國道") || roadName.contains("快速") || roadName.contains("高架") || roadName.contains("交流道") || roadName.contains("匝道") {
            return "高快速道路科技執法"
        }
        if roadName.contains("隧道") || roadName.contains("橋") {
            return "橋梁／隧道科技執法"
        }
        return "路口科技執法"
    }

    public init(
        cameraID: Int32,
        cameraType: SHCameraType,
        speedLimitKmh: Int,
        sectionLengthMeters: Int = 0,
        roadName: String = "",
        distanceMeters: Double? = nil,
        coordinate: CLLocationCoordinate2D,
        enforcementTags: UInt32 = 0,
        enforcementTagCount: UInt8 = 0,
        enforcementLabel: String = "",
        descriptionText: String? = nil
    ) {
        self.id = cameraID != 0 ? cameraID : Int32(clamping: Int((coordinate.latitude * 100_000).rounded()) ^ Int((coordinate.longitude * 100_000).rounded()))
        self.cameraID = cameraID
        self.cameraType = cameraType
        self.speedLimitKmh = speedLimitKmh
        self.sectionLengthMeters = sectionLengthMeters
        self.roadName = roadName
        self.distanceMeters = distanceMeters
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
        self.enforcementTags = enforcementTags
        self.enforcementTagCount = enforcementTagCount
        self.enforcementLabel = enforcementLabel
        self.descriptionText = descriptionText ?? Self.defaultDescription(
            cameraType: cameraType,
            speedLimitKmh: speedLimitKmh,
            sectionLengthMeters: sectionLengthMeters,
            roadName: roadName,
            enforcementLabel: enforcementLabel
        )
    }

    public static func defaultDescription(
        cameraType: SHCameraType,
        speedLimitKmh: Int,
        sectionLengthMeters: Int,
        roadName: String = "",
        enforcementLabel: String = ""
    ) -> String {
        switch cameraType {
        case .sectionStart, .sectionEnd:
            if sectionLengthMeters > 0 {
                return "偵測路段平均車速（區間全長約 \(sectionLengthMeters) 公尺），請控制定速避免均速超標。"
            }
            return "區間平均車速執法起訖門架，計算通過起迄點之平均時速。"
        case .redLight:
            return "固定式闖紅燈與越線停等自動化照相取締點（無測速功能），路口切勿搶黃燈與超越停止線。"
        case .redLightSpeed:
            return speedLimitKmh > 0
                ? "固定式闖紅燈兼測速照相（速限 \(speedLimitKmh) km/h），同時偵測超速、闖紅燈與越線。"
                : "路口闖紅燈、越線停等自動化照相取締點。"
        case .mobileSpeed:
            return "常有警政移動式三腳架或巡邏測速取締熱區，請依速限平穩行駛。"
        case .aiEnforcement, .fixedSpeed:
            if cameraType == .aiEnforcement || speedLimitKmh == 0 {
                if !enforcementLabel.isEmpty {
                    return "本點位 AI 科技執法自動錄影舉發項目：\(enforcementLabel)。請務必遵守標誌標線與路口停讓規定。"
                }
                if roadName.contains("國道") || roadName.contains("快速") || roadName.contains("高架") || roadName.contains("交流道") || roadName.contains("匝道") {
                    return "高快速道路／匝道 AI 科技執法：自動偵測違規跨線、插隊或禁行違規行為。"
                }
                return "市區路口 AI 科技執法監測點，請依標誌標線與號誌行駛並禮讓行人。"
            }
            return "固定式測速桿，偵測行經車輛瞬時車速是否超過速限 \(speedLimitKmh) km/h。"
        }
    }
}

public struct SHVirtualGateEvent: Identifiable, Sendable, Codable {
    public let id: UUID
    public let cameraID: Int32
    public let latitude: Double
    public let longitude: Double
    public let crossingTimestamp: TimeInterval
    public let passSpeedKmh: Double
    public let speedLimitKmh: Int
    public let speedDeltaKmh: Double
    public let lateralOffsetMeters: Double
    public let cameraType: SHCameraType
    public let sectionLengthMeters: Int

    public init(
        id: UUID,
        cameraID: Int32,
        latitude: Double,
        longitude: Double,
        crossingTimestamp: TimeInterval,
        passSpeedKmh: Double,
        speedLimitKmh: Int,
        speedDeltaKmh: Double,
        lateralOffsetMeters: Double,
        cameraType: SHCameraType,
        sectionLengthMeters: Int
    ) {
        self.id = id
        self.cameraID = cameraID
        self.latitude = latitude
        self.longitude = longitude
        self.crossingTimestamp = crossingTimestamp
        self.passSpeedKmh = passSpeedKmh
        self.speedLimitKmh = speedLimitKmh
        self.speedDeltaKmh = speedDeltaKmh
        self.lateralOffsetMeters = lateralOffsetMeters
        self.cameraType = cameraType
        self.sectionLengthMeters = sectionLengthMeters
    }
}

public struct SHCctvStationItem: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let streamCode: String
    public let coordinate: CLLocationCoordinate2D
    public let mileageMeters: Int32
    public let isExit: Bool
}

public struct SHMapDiagnostics: Sendable {
    public let roadLinks: Int
    public let roadNodes: Int
    public let doorplates: UInt32
    public let pois: UInt32
    public let speedCameras: Int
    public let junctionAssets: Int
    public let trafficCorridors: Int
    public let networkEpoch: String

    public init(
        roadLinks: Int,
        roadNodes: Int,
        doorplates: UInt32,
        pois: UInt32,
        speedCameras: Int,
        junctionAssets: Int = 0,
        trafficCorridors: Int = 0,
        networkEpoch: String = ""
    ) {
        self.roadLinks = roadLinks
        self.roadNodes = roadNodes
        self.doorplates = doorplates
        self.pois = pois
        self.speedCameras = speedCameras
        self.junctionAssets = junctionAssets
        self.trafficCorridors = trafficCorridors
        self.networkEpoch = networkEpoch
    }
}

// MARK: - Testable Routing & Map Engine Protocol Seam

public protocol ShioriMapRoutingClient: Sendable {
    func calculateRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double?,
        preferences: SHRoutePreferences,
        strategyLabel: String,
        isReroute: Bool,
        rerouteBufferMeters: Double,
        destinationHint: SHDestinationHint?
    ) async -> SHCalculatedRoute?

    func calculateRouteAlternatives(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double?,
        basePreferences: SHRoutePreferences,
        destinationHint: SHDestinationHint?
    ) async -> [SHCalculatedRoute]

    func registerActiveRouteLinks(_ routeLinkIDs: [UInt32]) async -> UInt64
    func clearActiveRouteHandle(_ routeToken: UInt64) async

    func snapLocation(
        _ coordinate: CLLocationCoordinate2D,
        headingDegrees: Double?,
        vehicle: SHVehicleMode,
        layerLock: SHRoadLayerLock,
        unlockBigBikeFreeway: Bool,
        previousLinkID: UInt32?,
        activeRouteToken: UInt64,
        verticalLayerHint: Int8,
        horizontalAccuracyMeters: Double
    ) async -> SHRoadSnapInfo?

    func areLinksConnected(_ linkA: UInt32, _ linkB: UInt32) async -> Bool
    func areLinksForwardConnected(
        _ prevLinkID: UInt32,
        prevForwardSE: Bool,
        to nextLinkID: UInt32,
        nextForwardSE: Bool
    ) async -> Bool

    func parallelRoadOptions(
        at coordinate: CLLocationCoordinate2D,
        headingDegrees: Double?,
        vehicle: SHVehicleMode,
        unlockBigBikeFreeway: Bool,
        currentLinkID: UInt32?
    ) async -> [SHParallelRoadOption]

    func approachingCameras(
        at coordinate: CLLocationCoordinate2D,
        headingDegrees: Double,
        speedKmh: Double,
        lookaheadMeters: Double
    ) async -> [SHSpeedCameraAlert]

    func approachingCamerasOnRoad(
        snappedLinkID: UInt32,
        snappedForwardSE: Bool,
        fractionAlongLink: Double,
        speedKmh: Double,
        lookaheadMeters: Double
    ) async -> [SHSpeedCameraAlert]

    func approachingCamerasAlongRoute(
        snappedLinkID: UInt32,
        snappedForwardSE: Bool,
        fractionAlongLink: Double,
        activeRouteToken: UInt64,
        startRouteIndex: Int,
        speedKmh: Double,
        lookaheadMeters: Double
    ) async -> [SHSpeedCameraAlert]

    func evaluateVirtualGate(
        from prevCoord: CLLocationCoordinate2D,
        prevTime: TimeInterval,
        prevSpeedKmh: Double,
        to currCoord: CLLocationCoordinate2D,
        currTime: TimeInterval,
        currSpeedKmh: Double
    ) async -> [SHVirtualGateEvent]

    func junctionAssetData(named name: String) async -> Data?

    func junctionLocalGeometry(
        center: CLLocationCoordinate2D,
        approachHeadingDegrees: Double,
        radiusMeters: Double,
        activeRouteToken: UInt64,
        centerRouteIndex: Int
    ) async -> SHJunctionLocalGeometry?

    func cameraDetails(id: Int32) async -> SHEnforcementDetailItem?

    /// Projects `coordinate` onto the section-speed corridor that starts at `startCameraID` (nil when unavailable).
    func sectionCorridorFix(startCameraID: Int32, coordinate: CLLocationCoordinate2D) async -> SHSectionCorridorFix?
}

public extension ShioriMapRoutingClient {
    func sectionCorridorFix(startCameraID: Int32, coordinate: CLLocationCoordinate2D) async -> SHSectionCorridorFix? {
        nil
    }
}

public extension ShioriMapRoutingClient {
    func calculateRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double? = nil,
        preferences: SHRoutePreferences,
        strategyLabel: String = "推薦路線",
        destinationHint: SHDestinationHint? = nil
    ) async -> SHCalculatedRoute? {
        await calculateRoute(
            from: origin,
            to: destination,
            originHeadingDegrees: originHeadingDegrees,
            preferences: preferences,
            strategyLabel: strategyLabel,
            isReroute: false,
            rerouteBufferMeters: 0.0,
            destinationHint: destinationHint
        )
    }

    func calculateRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double?,
        preferences: SHRoutePreferences,
        strategyLabel: String,
        isReroute: Bool,
        rerouteBufferMeters: Double
    ) async -> SHCalculatedRoute? {
        await calculateRoute(
            from: origin,
            to: destination,
            originHeadingDegrees: originHeadingDegrees,
            preferences: preferences,
            strategyLabel: strategyLabel,
            isReroute: isReroute,
            rerouteBufferMeters: rerouteBufferMeters,
            destinationHint: nil
        )
    }

    func calculateRouteAlternatives(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double?,
        basePreferences: SHRoutePreferences
    ) async -> [SHCalculatedRoute] {
        await calculateRouteAlternatives(
            from: origin,
            to: destination,
            originHeadingDegrees: originHeadingDegrees,
            basePreferences: basePreferences,
            destinationHint: nil
        )
    }

    func snapLocation(
        _ coordinate: CLLocationCoordinate2D,
        headingDegrees: Double? = nil,
        vehicle: SHVehicleMode,
        layerLock: SHRoadLayerLock,
        unlockBigBikeFreeway: Bool = false,
        previousLinkID: UInt32? = nil,
        activeRouteToken: UInt64 = 0
    ) async -> SHRoadSnapInfo? {
        await snapLocation(
            coordinate,
            headingDegrees: headingDegrees,
            vehicle: vehicle,
            layerLock: layerLock,
            unlockBigBikeFreeway: unlockBigBikeFreeway,
            previousLinkID: previousLinkID,
            activeRouteToken: activeRouteToken,
            verticalLayerHint: 0,
            horizontalAccuracyMeters: 10.0
        )
    }

    func junctionLocalGeometry(
        center: CLLocationCoordinate2D,
        approachHeadingDegrees: Double,
        radiusMeters: Double = 165.0,
        activeRouteToken: UInt64 = 0,
        centerRouteIndex: Int = 0
    ) async -> SHJunctionLocalGeometry? {
        nil
    }
}

/// Deterministic in-memory mock engine for SwiftUI `#Preview`s and unit tests.
public struct SHPreviewMapRoutingClient: ShioriMapRoutingClient {
    public init() {}

    public func calculateRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double?,
        preferences: SHRoutePreferences,
        strategyLabel: String,
        isReroute: Bool,
        rerouteBufferMeters: Double,
        destinationHint: SHDestinationHint?
    ) async -> SHCalculatedRoute? {
        let mid = CLLocationCoordinate2D(
            latitude: (origin.latitude + destination.latitude) * 0.5,
            longitude: (origin.longitude + destination.longitude) * 0.5
        )
        let steps = [
            SHRouteStep(
                maneuver: .depart,
                roadName: "信義路五段",
                junctionImageName: nil,
                distanceMeters: 0,
                durationSeconds: 0,
                coordinate: origin,
                polylineVertexIndex: 0,
                voiceKey: "turn_right",
                isElevated: false,
                isTunnel: false
            ),
            SHRouteStep(
                maneuver: preferences.vehicle == .scooter ? .twoStageLeftTurn : .turnLeft,
                roadName: "松仁路",
                junctionImageName: nil,
                distanceMeters: 420,
                durationSeconds: 45,
                coordinate: mid,
                polylineVertexIndex: 1,
                voiceKey: "turn_left",
                isElevated: false,
                isTunnel: false
            ),
            SHRouteStep(
                maneuver: .arrive,
                roadName: "目的地",
                junctionImageName: nil,
                distanceMeters: 850,
                durationSeconds: 95,
                coordinate: destination,
                polylineVertexIndex: 2,
                voiceKey: "arrived",
                isElevated: false,
                isTunnel: false
            )
        ]
        return SHCalculatedRoute(
            strategyLabel: strategyLabel,
            vehicle: preferences.vehicle,
            totalDistanceMeters: 1270,
            expectedTravelTimeSeconds: 140,
            trafficLightCount: 3,
            twoStageLeftTurnCount: preferences.vehicle == .scooter ? 1 : 0,
            coordinates: [origin, mid, destination],
            steps: steps,
            computeTimeMs: 3.1,
            snappedDestinationCoordinate: destination
        )
    }

    public func calculateRouteAlternatives(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double?,
        basePreferences: SHRoutePreferences,
        destinationHint: SHDestinationHint?
    ) async -> [SHCalculatedRoute] {
        guard let r1 = await calculateRoute(
            from: origin,
            to: destination,
            originHeadingDegrees: originHeadingDegrees,
            preferences: basePreferences,
            strategyLabel: "最快推薦",
            destinationHint: destinationHint
        ) else { return [] }
        return [r1]
    }

    public func registerActiveRouteLinks(_ routeLinkIDs: [UInt32]) async -> UInt64 { 1 }
    public func clearActiveRouteHandle(_ routeToken: UInt64) async {}

    public func snapLocation(
        _ coordinate: CLLocationCoordinate2D,
        headingDegrees: Double?,
        vehicle: SHVehicleMode,
        layerLock: SHRoadLayerLock,
        unlockBigBikeFreeway: Bool,
        previousLinkID: UInt32?,
        activeRouteToken: UInt64,
        verticalLayerHint: Int8,
        horizontalAccuracyMeters: Double
    ) async -> SHRoadSnapInfo? {
        SHRoadSnapInfo(
            globalLinkID: 1,
            snappedCoordinate: coordinate,
            distanceMeters: 1.5,
            matchScore: 1.5,
            fractionAlongLink: 0.35,
            snappedForwardSE: true,
            roadHeadingDegrees: headingDegrees ?? 90.0,
            roadName: "仁愛路四段",
            laneLabel: layerLock == .slowLaneOnly ? "慢車道" : (layerLock == .elevatedOnly ? "高架道路" : "快車道"),
            nearbyDoorplate: "110號",
            speedLimitKmh: 50,
            isElevated: layerLock == .elevatedOnly,
            isTunnel: false,
            hasParallelElevatedOrSurface: true
        )
    }

    public func areLinksConnected(_ linkA: UInt32, _ linkB: UInt32) async -> Bool { linkA == linkB }
    public func areLinksForwardConnected(_ prevLinkID: UInt32, prevForwardSE: Bool, to nextLinkID: UInt32, nextForwardSE: Bool) async -> Bool {
        prevLinkID == nextLinkID
    }

    public func parallelRoadOptions(
        at coordinate: CLLocationCoordinate2D,
        headingDegrees: Double?,
        vehicle: SHVehicleMode,
        unlockBigBikeFreeway: Bool,
        currentLinkID: UInt32?
    ) async -> [SHParallelRoadOption] {
        [
            SHParallelRoadOption(targetLock: .fastLaneOnly, globalLinkID: 1, label: "快車道", roadName: "仁愛路四段", distanceMeters: 1.5, isCurrent: true),
            SHParallelRoadOption(targetLock: .slowLaneOnly, globalLinkID: 2, label: "慢車道", roadName: "仁愛路四段", distanceMeters: 8.2, isCurrent: false)
        ]
    }

    public func approachingCameras(at coordinate: CLLocationCoordinate2D, headingDegrees: Double, speedKmh: Double, lookaheadMeters: Double) async -> [SHSpeedCameraAlert] { [] }
    public func approachingCamerasOnRoad(snappedLinkID: UInt32, snappedForwardSE: Bool, fractionAlongLink: Double, speedKmh: Double, lookaheadMeters: Double) async -> [SHSpeedCameraAlert] { [] }
    public func approachingCamerasAlongRoute(snappedLinkID: UInt32, snappedForwardSE: Bool, fractionAlongLink: Double, activeRouteToken: UInt64, startRouteIndex: Int, speedKmh: Double, lookaheadMeters: Double) async -> [SHSpeedCameraAlert] { [] }
    public func evaluateVirtualGate(from prevCoord: CLLocationCoordinate2D, prevTime: TimeInterval, prevSpeedKmh: Double, to currCoord: CLLocationCoordinate2D, currTime: TimeInterval, currSpeedKmh: Double) async -> [SHVirtualGateEvent] { [] }
    public func junctionAssetData(named name: String) async -> Data? { nil }

    public func cameraDetails(id: Int32) async -> SHEnforcementDetailItem? {
        SHEnforcementDetailItem(
            cameraID: id,
            cameraType: .fixedSpeed,
            speedLimitKmh: 50,
            sectionLengthMeters: 0,
            roadName: "仁愛路四段",
            distanceMeters: nil,
            coordinate: CLLocationCoordinate2D(latitude: 25.0375, longitude: 121.5498)
        )
    }
}

// MARK: - Production Lock-Free RCU Concurrent C++20 Engine (`ShioriMapCore v2`)

/// Production map engine backed by `ShioriMapContext`'s lock-free RCU immutable snapshots (`std::shared_ptr<const Snapshot>`),
/// zero-copy `mmap` PMTiles v3 + SNET0002 + SPACK001, and native SQLite3 FTS5 + R-Tree.
public final class ShioriMapEngine: ShioriMapRoutingClient, @unchecked Sendable {
    public static let shared = ShioriMapEngine()

    private var ctx = shiori.ShioriMapContext()
    private var metaLock = pthread_rwlock_t()
    private var storedBundlePaths: SHMapBundlePaths?
    private var storedBundleVersionTag: String = "0"

    private let baseTileCache: NSCache<NSNumber, NSData> = {
        let c = NSCache<NSNumber, NSData>()
        c.countLimit = 256
        c.totalCostLimit = 18 * 1024 * 1024
        return c
    }()

    private let liveTileCache: NSCache<NSNumber, NSData> = {
        let c = NSCache<NSNumber, NSData>()
        c.countLimit = 160
        c.totalCostLimit = 8 * 1024 * 1024
        return c
    }()

    private let engineQueue = DispatchQueue(
        label: "com.personal.shiori.mapengine",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public init() {
        pthread_rwlock_init(&metaLock, nil)
    }

    deinit {
        pthread_rwlock_destroy(&metaLock)
    }

    private func runOnEngineQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            engineQueue.async {
                continuation.resume(returning: work())
            }
        }
    }

    public var activeBundlePaths: SHMapBundlePaths? {
        pthread_rwlock_rdlock(&metaLock)
        defer { pthread_rwlock_unlock(&metaLock) }
        return storedBundlePaths
    }

    public var activeBundleVersionTag: String {
        pthread_rwlock_rdlock(&metaLock)
        defer { pthread_rwlock_unlock(&metaLock) }
        return storedBundleVersionTag
    }

    /// Atomically mounts a full release or mixed-override module bundle via lock-free RCU swap.
    public func openBundle(_ paths: SHMapBundlePaths, versionTag: String) async -> Bool {
        await runOnEngineQueue { [self] () -> Bool in
            var cxxPaths = shiori.MapBundlePaths()
            cxxPaths.basemap_pmtiles = std.string(paths.basemapPMTiles.path(percentEncoded: false))
            for deltaURL in paths.basemapDeltaPMTiles {
                cxxPaths.addBasemapDelta(std.string(deltaURL.path(percentEncoded: false)))
            }
            cxxPaths.routing_snet = std.string(paths.routingSnet.path(percentEncoded: false))
            cxxPaths.search_sqlite = std.string(paths.searchSqlite.path(percentEncoded: false))
            cxxPaths.alerts_sqlite = std.string(paths.alertsSqlite.path(percentEncoded: false))
            if let spack = paths.junctionsSpack {
                cxxPaths.junctions_spack = std.string(spack.path(percentEncoded: false))
            }
            let ok = ctx.openBundle(cxxPaths)
            baseTileCache.removeAllObjects()
            liveTileCache.removeAllObjects()
            pthread_rwlock_wrlock(&metaLock)
            if ok {
                storedBundlePaths = paths
                storedBundleVersionTag = versionTag
            }
            pthread_rwlock_unlock(&metaLock)
            return ok
        }
    }

    public func openReleaseDirectory(at directoryURL: URL, versionTag: String) async -> Bool {
        let spackURL = directoryURL.appendingPathComponent("junctions.spack")
        let paths = SHMapBundlePaths(
            basemapPMTiles: directoryURL.appendingPathComponent("basemap.pmtiles"),
            routingSnet: directoryURL.appendingPathComponent("routing.snet"),
            searchSqlite: directoryURL.appendingPathComponent("search.sqlite"),
            alertsSqlite: directoryURL.appendingPathComponent("alerts.sqlite"),
            junctionsSpack: FileManager.default.fileExists(atPath: spackURL.path) ? spackURL : nil
        )
        return await openBundle(paths, versionTag: versionTag)
    }

    public func close() async {
        await runOnEngineQueue { [self] () -> Void in
            baseTileCache.removeAllObjects()
            liveTileCache.removeAllObjects()
            ctx.close()
            pthread_rwlock_wrlock(&metaLock)
            storedBundlePaths = nil
            storedBundleVersionTag = "0"
            pthread_rwlock_unlock(&metaLock)
        }
    }

    public var isLoaded: Bool {
        ctx.isOpen()
    }

    public func diagnostics() async -> SHMapDiagnostics {
        await runOnEngineQueue { [self] () -> SHMapDiagnostics in
            SHMapDiagnostics(
                roadLinks: Int(ctx.roadLinkCount()),
                roadNodes: Int(ctx.roadNodeCount()),
                doorplates: ctx.doorplateCount(),
                pois: ctx.poiCount(),
                speedCameras: Int(ctx.speedCameraCount()),
                junctionAssets: Int(ctx.junctionAssetCount()),
                trafficCorridors: Int(ctx.trafficCorridorCount()),
                networkEpoch: String(ctx.networkEpoch())
            )
        }
    }

    @inline(__always)
    private static func makeWgs(_ coord: CLLocationCoordinate2D) -> shiori.Wgs84Coord {
        var c = shiori.Wgs84Coord()
        c.lon = coord.longitude
        c.lat = coord.latitude
        return c
    }

    @inline(__always)
    private static func copyByteVector(_ vec: shiori.ByteVector) -> Data? {
        let count = Int(vec.size())
        guard count > 0 else { return nil }
        var out = Data(count: count)
        out.withUnsafeMutableBytes { rawBuf in
            if let dst = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                shiori.copyBytesOut(vec, dst, vec.size())
            }
        }
        return out
    }

    // MARK: - Dual Vector Source MVT Serving (shiori-base PMTiles + shiori-live Dynamic)

    public func clearVectorTileCache() {
        baseTileCache.removeAllObjects()
        liveTileCache.removeAllObjects()
    }

    public func baseVectorTileMvtData(z: Int32, x: Int32, y: Int32) async -> Data {
        let packedKey = ((UInt64(UInt32(bitPattern: z)) & 0x3F) << 44)
            | ((UInt64(UInt32(bitPattern: x)) & 0x3FFFFF) << 22)
            | (UInt64(UInt32(bitPattern: y)) & 0x3FFFFF)
        let cacheKey = NSNumber(value: packedKey)
        if let cached = baseTileCache.object(forKey: cacheKey) {
            return cached as Data
        }
        let encoded = await runOnEngineQueue { [self] () -> Data in
            guard ctx.isOpen() else { return Data() }
            let vec = ctx.getBaseVectorTileMvt(z, x, y)
            return Self.copyByteVector(vec) ?? Data()
        }
        if !encoded.isEmpty {
            baseTileCache.setObject(encoded as NSData, forKey: cacheKey, cost: encoded.count)
        }
        return encoded
    }

    public func liveVectorTileMvtData(z: Int32, x: Int32, y: Int32, includeTraffic: Bool = true) async -> Data {
        let timeBucket = UInt64(Int(Date().timeIntervalSince1970 / 900.0) & 0x7F)
        let trafficBit: UInt64 = includeTraffic ? 1 : 0
        let packedKey = (timeBucket << 52)
            | (trafficBit << 51)
            | ((UInt64(UInt32(bitPattern: z)) & 0x3F) << 44)
            | ((UInt64(UInt32(bitPattern: x)) & 0x3FFFFF) << 22)
            | (UInt64(UInt32(bitPattern: y)) & 0x3FFFFF)
        let cacheKey = NSNumber(value: packedKey)
        if let cached = liveTileCache.object(forKey: cacheKey) {
            return cached as Data
        }
        let encoded = await runOnEngineQueue { [self] () -> Data in
            guard ctx.isOpen() else { return Data() }
            let vec = ctx.getLiveVectorTileMvt(z, x, y, includeTraffic)
            return Self.copyByteVector(vec) ?? Data()
        }
        if !encoded.isEmpty {
            liveTileCache.setObject(encoded as NSData, forKey: cacheKey, cost: encoded.count)
        }
        return encoded
    }

    // MARK: - Zero-Copy 4Hz Active Route Token

    public func registerActiveRouteLinks(_ routeLinkIDs: [UInt32]) async -> UInt64 {
        guard !routeLinkIDs.isEmpty else { return 0 }
        return await runOnEngineQueue { [self] () -> UInt64 in
            var cxxLinks = shiori.LinkIdVector()
            cxxLinks.reserve(routeLinkIDs.count)
            for lid in routeLinkIDs {
                cxxLinks.push_back(lid)
            }
            return ctx.registerActiveRouteLinks(cxxLinks)
        }
    }

    public func clearActiveRouteHandle(_ routeToken: UInt64) async {
        guard routeToken != 0 else { return }
        await runOnEngineQueue { [self] () -> Void in
            ctx.clearActiveRouteHandle(routeToken)
        }
    }

    // MARK: - 3-Vehicle Taiwan Routing (ALT Bidirectional A* + Parallel TaskGroup Alternatives)

    public func calculateRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double?,
        preferences: SHRoutePreferences,
        strategyLabel: String,
        isReroute: Bool,
        rerouteBufferMeters: Double,
        destinationHint: SHDestinationHint?
    ) async -> SHCalculatedRoute? {
        await runOnEngineQueue { [self] () -> SHCalculatedRoute? in
            calculateRouteSync(
                from: origin,
                to: destination,
                originHeadingDegrees: originHeadingDegrees,
                preferences: preferences,
                strategyLabel: strategyLabel,
                isReroute: isReroute,
                rerouteBufferMeters: rerouteBufferMeters,
                destinationHint: destinationHint
            )
        }
    }

    private func calculateRouteSync(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double?,
        preferences: SHRoutePreferences,
        strategyLabel: String,
        isReroute: Bool = false,
        rerouteBufferMeters: Double = 0.0,
        destinationHint: SHDestinationHint? = nil
    ) -> SHCalculatedRoute? {
        guard ctx.isOpen() else { return nil }
        var opts = shiori.RouteOptions()
        opts.vehicle = preferences.vehicle.cxxValue
        opts.avoid_tolls = preferences.avoidTolls
        opts.fewer_traffic_lights = preferences.fewerTrafficLights
        opts.avoid_narrow_alleys = preferences.avoidNarrowAlleys
        opts.unlock_bigbike_freeway = preferences.unlockBigBikeFreeway
        opts.start_layer = preferences.startLayer.cxxValue
        opts.use_offline_traffic = preferences.useOfflineTraffic
        if let pinnedID = preferences.pinnedOriginLinkID {
            opts.has_pinned_origin_link = true
            opts.pinned_origin_link_id = pinnedID
        }
        if let hint = destinationHint {
            if let targetID = hint.targetLinkID, targetID != UInt32.max {
                opts.has_pinned_dest_link = true
                opts.pinned_dest_link_id = targetID
            }
            if !hint.roadName.isEmpty {
                opts.dest_road_name = std.string(hint.roadName)
            }
            if !hint.alleyToken.isEmpty {
                opts.dest_alley_token = std.string(hint.alleyToken)
            }
            opts.prefer_right_side_arrival = hint.preferRightSide
        } else {
            opts.prefer_right_side_arrival = true
        }
        opts.is_reroute = isReroute
        opts.reroute_buffer_m = rerouteBufferMeters
        if let hdg = originHeadingDegrees, hdg >= 0 {
            opts.has_origin_heading = true
            opts.origin_heading_deg = hdg
        }
        // Explicitly supply live iOS Calendar.current local date/time/weekday so timed turn restrictions
        // and offline traffic NEVER depend on POSIX TZ / localtime_r sandbox caching!
        let nowComps = Calendar.current.dateComponents([.month, .day, .hour, .minute, .weekday], from: Date())
        if let mo = nowComps.month, let dy = nowComps.day,
           let hr = nowComps.hour, let mn = nowComps.minute,
           let wd = nowComps.weekday, wd >= 1 && wd <= 7 {
            opts.has_eval_time = true
            opts.eval_mmdd = UInt16(mo * 100 + dy)
            opts.eval_hhmm = UInt16(hr * 100 + mn)
            opts.eval_weekday_bit = UInt8(1 << (wd - 1)) // Calendar.weekday: 1=Sun..7=Sat -> bit0=Sun..bit6=Sat
        }

        let orig = Self.makeWgs(origin)
        let dest = Self.makeWgs(destination)
        let res = ctx.calculateRoute(orig, dest, opts)
        guard res.success else { return nil }

        var coords: [CLLocationCoordinate2D] = []
        coords.reserveCapacity(res.geometry.size())
        for i in 0..<res.geometry.size() {
            let pt = res.geometry[i]
            coords.append(CLLocationCoordinate2D(latitude: pt.lat, longitude: pt.lon))
        }

        var steps: [SHRouteStep] = []
        steps.reserveCapacity(res.steps.size())
        for i in 0..<res.steps.size() {
            let st = res.steps[i]
            let junc = String(st.junction_image_name)
            let spText = String(st.signpost_text)
            let riDay = String(st.real_image_day)
            let riNight = String(st.real_image_night)
            var arrowMasks: [UInt16] = []
            arrowMasks.reserveCapacity(st.lane_arrow_masks.size())
            for k in 0..<st.lane_arrow_masks.size() {
                arrowMasks.append(st.lane_arrow_masks[k])
            }
            steps.append(SHRouteStep(
                maneuver: SHManeuverKind(rawValue: st.maneuver.rawValue) ?? .straight,
                roadName: String(st.road_name),
                junctionImageName: junc.isEmpty ? nil : junc,
                distanceMeters: st.distance_m,
                durationSeconds: st.duration_sec,
                coordinate: CLLocationCoordinate2D(latitude: st.location.lat, longitude: st.location.lon),
                polylineVertexIndex: Int(st.polyline_vertex_index),
                voiceKey: String(st.voice_key),
                isElevated: st.is_elevated,
                isTunnel: st.is_tunnel,
                junctionEndVertexIndex: Int(st.junction_end_vertex_index),
                hasTrafficLight: st.has_traffic_light,
                roadFRC: st.road_frc,
                laneCount: st.lane_count,
                recommendedLaneMask: st.recommended_lane_mask,
                entersFastLane: st.enters_fast_lane,
                entersSlowLane: st.enters_slow_lane,
                isFirstIntersectionAfterSignal: st.is_first_intersection_after_signal,
                roundaboutExitNumber: st.roundabout_exit_number,
                isRoundaboutExit: st.is_roundabout_exit,
                signpostText: spText.isEmpty ? nil : spText,
                signpostBoardStyle: st.signpost_board_style,
                realImageDay: riDay.isEmpty ? nil : riDay,
                realImageNight: riNight.isEmpty ? nil : riNight,
                laneArrowMasks: arrowMasks,
                physicalLaneCount: st.physical_lane_count
            ))
        }

        var linkIDs: [UInt32] = []
        linkIDs.reserveCapacity(res.link_ids.size())
        for i in 0..<res.link_ids.size() {
            linkIDs.append(res.link_ids[i])
        }

        var tlVertexIndices: [Int] = []
        tlVertexIndices.reserveCapacity(res.traffic_light_vertex_indices.size())
        for i in 0..<res.traffic_light_vertex_indices.size() {
            tlVertexIndices.append(Int(res.traffic_light_vertex_indices[i]))
        }

        var unsigLeftIndices: [Int] = []
        unsigLeftIndices.reserveCapacity(res.unsignalized_left_turn_vertex_indices.size())
        for i in 0..<res.unsignalized_left_turn_vertex_indices.size() {
            unsigLeftIndices.append(Int(res.unsignalized_left_turn_vertex_indices[i]))
        }

        var unsigRightIndices: [Int] = []
        unsigRightIndices.reserveCapacity(res.unsignalized_right_turn_vertex_indices.size())
        for i in 0..<res.unsignalized_right_turn_vertex_indices.size() {
            unsigRightIndices.append(Int(res.unsignalized_right_turn_vertex_indices[i]))
        }

        var junctionEvents: [SHRouteJunctionEvent] = []
        junctionEvents.reserveCapacity(res.junction_events.size())
        for i in 0..<res.junction_events.size() {
            let je = res.junction_events[i]
            let sp = String(je.signpost_text)
            let sk = String(je.static_image_key)
            let rd = String(je.real_image_day)
            let rn = String(je.real_image_night)
            var jeArrows: [UInt16] = []
            jeArrows.reserveCapacity(je.lane_arrow_masks.size())
            for k in 0..<je.lane_arrow_masks.size() {
                jeArrows.append(je.lane_arrow_masks[k])
            }
            let cutIn: CLLocationCoordinate2D? = je.has_pre_merge_cut_in
                ? CLLocationCoordinate2D(latitude: je.pre_merge_cut_in_location.lat, longitude: je.pre_merge_cut_in_location.lon)
                : nil
            junctionEvents.append(SHRouteJunctionEvent(
                id: je.event_id,
                kind: SHJunctionEventTriggerKind(rawValue: je.kind.rawValue) ?? .complexSurface,
                anchorLinkIndex: Int(je.anchor_link_idx),
                anchorVertexIndex: Int(je.anchor_vertex_idx),
                exitVertexIndex: Int(je.exit_vertex_idx),
                anchorRouteMeters: je.anchor_route_m,
                exitRouteMeters: je.exit_route_m,
                anchorCoordinate: CLLocationCoordinate2D(latitude: je.anchor_location.lat, longitude: je.anchor_location.lon),
                approachHeadingDegrees: je.approach_heading_deg,
                maneuver: SHManeuverKind(rawValue: je.maneuver.rawValue) ?? .straight,
                roadFRC: je.road_frc,
                laneCount: je.lane_count,
                physicalLaneCount: je.physical_lane_count,
                recommendedLaneMask: je.recommended_lane_mask,
                laneArrowMasks: jeArrows,
                roadName: String(je.road_name),
                signpostText: sp.isEmpty ? nil : sp,
                signpostBoardStyle: je.signpost_board_style,
                staticImageKey: sk.isEmpty ? nil : sk,
                realImageDay: rd.isEmpty ? nil : rd,
                realImageNight: rn.isEmpty ? nil : rn,
                preMergeCutInCoordinate: cutIn,
                priority: je.priority
            ))
        }

        let snappedDestCoord: CLLocationCoordinate2D? = (res.snapped_destination.lat != 0.0 || res.snapped_destination.lon != 0.0)
            ? CLLocationCoordinate2D(latitude: res.snapped_destination.lat, longitude: res.snapped_destination.lon)
            : coords.last
        let destArrivalSide = SHDestinationArrivalSide(rawCode: res.arrival_side.rawValue)
        let destApproachHeading: Double? = (res.destination_approach_heading_deg.isFinite && res.destination_approach_heading_deg >= 0.0)
            ? res.destination_approach_heading_deg
            : nil

        return SHCalculatedRoute(
            strategyLabel: strategyLabel,
            vehicle: preferences.vehicle,
            totalDistanceMeters: res.total_distance_m,
            expectedTravelTimeSeconds: res.total_duration_sec,
            trafficLightCount: res.traffic_light_count,
            twoStageLeftTurnCount: res.hook_turn_count,
            linkIDs: linkIDs,
            coordinates: coords,
            steps: steps,
            computeTimeMs: res.compute_time_ms,
            trafficLightVertexIndices: tlVertexIndices,
            unsignalizedLeftTurnVertexIndices: unsigLeftIndices,
            unsignalizedRightTurnVertexIndices: unsigRightIndices,
            trafficDelaySeconds: res.traffic_delay_sec,
            trafficModerateMeters: res.traffic_moderate_m,
            trafficCongestedMeters: res.traffic_congested_m,
            usedOfflineTraffic: res.used_offline_traffic,
            junctionEvents: junctionEvents,
            snappedDestinationCoordinate: snappedDestCoord,
            destinationArrivalSide: destArrivalSide,
            destinationLateralOffsetMeters: res.destination_lateral_offset_m,
            destinationApproachHeadingDegrees: destApproachHeading,
            destinationRoadMatched: res.destination_road_matched
        )
    }

    public func calculateRouteAlternatives(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        originHeadingDegrees: Double? = nil,
        basePreferences: SHRoutePreferences,
        destinationHint: SHDestinationHint?
    ) async -> [SHCalculatedRoute] {
        var specs: [(Int, SHRoutePreferences, String)] = [(0, basePreferences, "最快推薦")]
        if !basePreferences.fewerTrafficLights {
            var lowLight = basePreferences
            lowLight.fewerTrafficLights = true
            specs.append((1, lowLight, "少紅綠燈"))
        }
        if basePreferences.vehicle == .car && !basePreferences.avoidTolls {
            var noToll = basePreferences
            noToll.avoidTolls = true
            specs.append((2, noToll, "避開收費"))
        }

        let indexedResults = await withTaskGroup(of: (Int, SHCalculatedRoute?).self) { group in
            for (idx, prefs, label) in specs {
                group.addTask { [self] in
                    let route = await self.calculateRoute(
                        from: origin,
                        to: destination,
                        originHeadingDegrees: originHeadingDegrees,
                        preferences: prefs,
                        strategyLabel: label,
                        isReroute: false,
                        rerouteBufferMeters: 0.0,
                        destinationHint: destinationHint
                    )
                    return (idx, route)
                }
            }
            var collected: [(Int, SHCalculatedRoute)] = []
            for await (idx, maybeRoute) in group {
                if let r = maybeRoute {
                    collected.append((idx, r))
                }
            }
            return collected.sorted { $0.0 < $1.0 }
        }

        var candidates: [SHCalculatedRoute] = []
        guard let primary = indexedResults.first(where: { $0.0 == 0 })?.1 else {
            return indexedResults.map(\.1)
        }
        candidates.append(primary)

        for (idx, route) in indexedResults where idx != 0 {
            let distDiff = Swift.abs(primary.totalDistanceMeters - route.totalDistanceMeters)
            if idx == 1 {
                if primary.trafficLightCount != route.trafficLightCount || distDiff > 120.0 {
                    candidates.append(route)
                }
            } else if idx == 2 {
                if distDiff > 250.0 {
                    candidates.append(route)
                }
            }
        }
        return candidates
    }

    // MARK: - Heading & Curve-Aware Map-Matching (Zero-Copy 4Hz Token)

    public func snapLocation(
        _ coordinate: CLLocationCoordinate2D,
        headingDegrees: Double?,
        vehicle: SHVehicleMode,
        layerLock: SHRoadLayerLock,
        unlockBigBikeFreeway: Bool,
        previousLinkID: UInt32?,
        activeRouteToken: UInt64,
        verticalLayerHint: Int8,
        horizontalAccuracyMeters: Double
    ) async -> SHRoadSnapInfo? {
        await runOnEngineQueue { [self] () -> SHRoadSnapInfo? in
            guard ctx.isOpen() else { return nil }
            let pos = Self.makeWgs(coordinate)
            let hasHdg = (headingDegrees != nil && headingDegrees! >= 0)
            let snap = ctx.snapLocationWithToken(
                pos,
                vehicle.cxxValue,
                layerLock.cxxValue,
                hasHdg,
                headingDegrees ?? 0.0,
                unlockBigBikeFreeway,
                previousLinkID != nil,
                previousLinkID ?? 0,
                activeRouteToken,
                verticalLayerHint,
                horizontalAccuracyMeters
            )
            guard snap.distance_m >= 0 else { return nil }

            var upcomingLanes: [UInt16] = []
            upcomingLanes.reserveCapacity(snap.upcoming_lane_arrows.size())
            for i in 0..<snap.upcoming_lane_arrows.size() {
                upcomingLanes.append(snap.upcoming_lane_arrows[i])
            }

            return SHRoadSnapInfo(
                globalLinkID: snap.global_link_id,
                snappedCoordinate: CLLocationCoordinate2D(
                    latitude: snap.snapped_wgs84.lat,
                    longitude: snap.snapped_wgs84.lon
                ),
                distanceMeters: snap.distance_m,
                matchScore: snap.match_score,
                fractionAlongLink: snap.fraction_along_link,
                snappedForwardSE: snap.snapped_forward_se,
                roadHeadingDegrees: snap.road_heading_deg,
                roadName: String(snap.road_name),
                laneLabel: String(snap.lane_label),
                nearbyDoorplate: String(snap.nearby_doorplate),
                speedLimitKmh: Int(snap.speed_limit_kmh),
                isElevated: snap.is_elevated,
                isRamp: snap.is_ramp,
                isTunnel: snap.is_tunnel,
                hasParallelElevatedOrSurface: snap.has_parallel_elevated_or_surface,
                isWrongWay: snap.is_wrong_way,
                routeNumber: String(snap.route_number),
                routeDirection: String(snap.route_direction),
                routeMileageKm: snap.route_mileage_km >= 0.0 ? snap.route_mileage_km : nil,
                adminDistrict: String(snap.admin_district),
                heightLimitMeters: snap.height_limit_m,
                openShoulderActive: snap.open_shoulder_active,
                openShoulderSpeedKmh: Int(snap.open_shoulder_speed_kmh),
                openShoulderHours: String(snap.open_shoulder_hours),
                roadkillHazardAhead: snap.roadkill_hazard_ahead,
                roadkillDistanceMeters: snap.roadkill_distance_m,
                nextHighwayFacilityName: String(snap.next_highway_facility_name),
                nextHighwayFacilityDistMeters: snap.next_highway_facility_dist_m,
                upcomingLaneArrows: upcomingLanes,
                roadFRC: snap.road_frc
            )
        }
    }

    public func areLinksConnected(_ linkA: UInt32, _ linkB: UInt32) async -> Bool {
        await runOnEngineQueue { [self] () -> Bool in
            ctx.isOpen() && ctx.areLinksConnected(linkA, linkB)
        }
    }

    public func areLinksForwardConnected(
        _ prevLinkID: UInt32,
        prevForwardSE: Bool,
        to nextLinkID: UInt32,
        nextForwardSE: Bool
    ) async -> Bool {
        await runOnEngineQueue { [self] () -> Bool in
            ctx.isOpen() && ctx.areLinksForwardConnected(prevLinkID, prevForwardSE, nextLinkID, nextForwardSE)
        }
    }

    public func parallelRoadOptions(
        at coordinate: CLLocationCoordinate2D,
        headingDegrees: Double?,
        vehicle: SHVehicleMode,
        unlockBigBikeFreeway: Bool,
        currentLinkID: UInt32?
    ) async -> [SHParallelRoadOption] {
        await runOnEngineQueue { [self] () -> [SHParallelRoadOption] in
            guard ctx.isOpen() else { return [] }
            let pos = Self.makeWgs(coordinate)
            let hasHdg = (headingDegrees != nil && headingDegrees! >= 0)
            let vec = ctx.collectParallelRoadOptions(
                pos,
                vehicle.cxxValue,
                hasHdg,
                headingDegrees ?? 0.0,
                unlockBigBikeFreeway,
                currentLinkID != nil,
                currentLinkID ?? 0
            )
            var out: [SHParallelRoadOption] = []
            out.reserveCapacity(vec.size())
            for i in 0..<vec.size() {
                let item = vec[i]
                out.append(SHParallelRoadOption(
                    targetLock: SHRoadLayerLock(cxxValue: item.target_filter),
                    globalLinkID: item.global_link_id,
                    label: String(item.label),
                    roadName: String(item.road_name),
                    distanceMeters: item.distance_m,
                    isCurrent: item.is_current
                ))
            }
            return out
        }
    }

    // MARK: - Offline Taiwan Doorplate / POI / Intersection Search (SQLite FTS5 + R-Tree)

    public func searchAddress(_ query: String, limit: Int = 25) async -> [SHAddressItem] {
        await runOnEngineQueue { [self] () -> [SHAddressItem] in
            guard ctx.isOpen() else { return [] }
            let vec = ctx.searchAddress(std.string(query), limit)
            var out: [SHAddressItem] = []
            out.reserveCapacity(vec.size())
            for i in 0..<vec.size() {
                let item = vec[i]
                let targetLink: UInt32? = (item.has_target_link && item.target_link_id != UInt32.max)
                    ? item.target_link_id
                    : nil
                out.append(SHAddressItem(
                    fullAddress: String(item.full_address),
                    county: String(item.county),
                    town: String(item.town),
                    road: String(item.road),
                    doorplate: String(item.doorplate),
                    coordinate: CLLocationCoordinate2D(latitude: item.wgs84.lat, longitude: item.wgs84.lon),
                    targetLinkID: targetLink,
                    alleyToken: String(item.alley_token),
                    bindQuality: item.bind_quality
                ))
            }
            return out
        }
    }

    public func searchPoi(
        keyword: String,
        near center: CLLocationCoordinate2D,
        radiusMeters: Double = 5000,
        limit: Int = 30
    ) async -> [SHPoiItem] {
        await runOnEngineQueue { [self] () -> [SHPoiItem] in
            guard ctx.isOpen() else { return [] }
            let c = Self.makeWgs(center)
            let vec = ctx.searchPoi(std.string(keyword), c, radiusMeters, limit)
            var out: [SHPoiItem] = []
            out.reserveCapacity(vec.size())
            for i in 0..<vec.size() {
                let p = vec[i]
                let targetLink: UInt32? = (p.has_target_link && p.target_link_id != UInt32.max)
                    ? p.target_link_id
                    : nil
                out.append(SHPoiItem(
                    id: p.poi_id,
                    name: String(p.name),
                    branchName: String(p.branch_or_alias),
                    address: String(p.full_address),
                    phone: String(p.phone),
                    distanceMeters: p.distance_m,
                    coordinate: CLLocationCoordinate2D(latitude: p.wgs84.lat, longitude: p.wgs84.lon),
                    addrRoadName: String(p.addr_road_name),
                    addrAlleyToken: String(p.addr_alley_token),
                    targetLinkID: targetLink
                ))
            }
            return out
        }
    }

    public func searchIntersection(
        roadA: String,
        roadB: String,
        areaHint: String = ""
    ) async -> [SHIntersectionItem] {
        await runOnEngineQueue { [self] () -> [SHIntersectionItem] in
            guard ctx.isOpen() else { return [] }
            let vec = ctx.searchIntersection(std.string(roadA), std.string(roadB), std.string(areaHint))
            var out: [SHIntersectionItem] = []
            out.reserveCapacity(vec.size())
            for i in 0..<vec.size() {
                let it = vec[i]
                out.append(SHIntersectionItem(
                    description: String(it.description),
                    roadA: String(it.road_a),
                    roadB: String(it.road_b),
                    coordinate: CLLocationCoordinate2D(latitude: it.wgs84.lat, longitude: it.wgs84.lon)
                ))
            }
            return out
        }
    }

    // MARK: - Direction-Filtered Speed Cameras & Virtual Gate (alerts.sqlite)

    private static func mapCameraAlert(_ a: shiori.ApproachingCameraAlert) -> SHSpeedCameraAlert {
        let exactCoord = CLLocationCoordinate2D(latitude: a.camera.wgs84.lat, longitude: a.camera.wgs84.lon)
        let dispCoord = (a.camera.display_wgs84.lat != 0.0 || a.camera.display_wgs84.lon != 0.0)
            ? CLLocationCoordinate2D(latitude: a.camera.display_wgs84.lat, longitude: a.camera.display_wgs84.lon)
            : exactCoord
        return SHSpeedCameraAlert(
            id: a.camera.camera_id,
            coordinate: exactCoord,
            displayCoordinate: dispCoord,
            distanceMeters: a.distance_m,
            speedLimitKmh: Int(a.camera.speed_limit_kmh),
            cameraType: SHCameraType(rawCode: a.camera.camera_type.rawValue),
            sectionLengthMeters: Int(a.camera.section_length_m),
            isOverspeed: a.is_overspeed,
            overspeedDeltaKmh: a.overspeed_kmh,
            globalLinkID: a.camera.global_link_id,
            pairedCameraID: a.camera.paired_camera_id,
            roadName: String(a.camera.road_name),
            enforcementTags: a.camera.enforcement_tags,
            enforcementTagCount: a.camera.enforcement_tag_count,
            enforcementLabel: String(a.camera.enforcement_label)
        )
    }

    public func cameraDetails(id: Int32) async -> SHEnforcementDetailItem? {
        await runOnEngineQueue { [self] () -> SHEnforcementDetailItem? in
            guard ctx.isOpen(), id != 0 else { return nil }
            let cam = ctx.getDisplayCameraById(id)
            guard cam.camera_id != 0 else { return nil }
            return SHEnforcementDetailItem(
                cameraID: cam.camera_id,
                cameraType: SHCameraType(rawCode: cam.camera_type.rawValue),
                speedLimitKmh: Int(cam.speed_limit_kmh),
                sectionLengthMeters: Int(cam.section_length_m),
                roadName: String(cam.road_name),
                distanceMeters: nil,
                coordinate: CLLocationCoordinate2D(latitude: cam.wgs84.lat, longitude: cam.wgs84.lon),
                enforcementTags: cam.enforcement_tags,
                enforcementTagCount: cam.enforcement_tag_count,
                enforcementLabel: String(cam.enforcement_label)
            )
        }
    }

    public func approachingCameras(
        at coordinate: CLLocationCoordinate2D,
        headingDegrees: Double,
        speedKmh: Double,
        lookaheadMeters: Double = 850
    ) async -> [SHSpeedCameraAlert] {
        await runOnEngineQueue { [self] () -> [SHSpeedCameraAlert] in
            guard ctx.isOpen() else { return [] }
            let p = Self.makeWgs(coordinate)
            let vec = ctx.getApproachingCameras(p, headingDegrees, speedKmh, lookaheadMeters)
            var out: [SHSpeedCameraAlert] = []
            out.reserveCapacity(vec.size())
            for i in 0..<vec.size() {
                out.append(Self.mapCameraAlert(vec[i]))
            }
            return out
        }
    }

    public func approachingCamerasOnRoad(
        snappedLinkID: UInt32,
        snappedForwardSE: Bool,
        fractionAlongLink: Double,
        speedKmh: Double,
        lookaheadMeters: Double = 850
    ) async -> [SHSpeedCameraAlert] {
        await runOnEngineQueue { [self] () -> [SHSpeedCameraAlert] in
            guard ctx.isOpen() else { return [] }
            let vec = ctx.getApproachingCamerasOnRoad(
                snappedLinkID, snappedForwardSE, fractionAlongLink, speedKmh, lookaheadMeters
            )
            var out: [SHSpeedCameraAlert] = []
            out.reserveCapacity(vec.size())
            for i in 0..<vec.size() {
                out.append(Self.mapCameraAlert(vec[i]))
            }
            return out
        }
    }

    public func approachingCamerasAlongRoute(
        snappedLinkID: UInt32,
        snappedForwardSE: Bool,
        fractionAlongLink: Double,
        activeRouteToken: UInt64,
        startRouteIndex: Int,
        speedKmh: Double,
        lookaheadMeters: Double = 850
    ) async -> [SHSpeedCameraAlert] {
        await runOnEngineQueue { [self] () -> [SHSpeedCameraAlert] in
            guard ctx.isOpen(), activeRouteToken != 0, startRouteIndex >= 0 else { return [] }
            let vec = ctx.getApproachingCamerasAlongRoute(
                snappedLinkID, snappedForwardSE, fractionAlongLink,
                activeRouteToken, startRouteIndex, speedKmh, lookaheadMeters
            )
            var out: [SHSpeedCameraAlert] = []
            out.reserveCapacity(vec.size())
            for i in 0..<vec.size() {
                out.append(Self.mapCameraAlert(vec[i]))
            }
            return out
        }
    }

    public func sectionCorridorFix(startCameraID: Int32, coordinate: CLLocationCoordinate2D) async -> SHSectionCorridorFix? {
        await runOnEngineQueue { [self] () -> SHSectionCorridorFix? in
            guard ctx.isOpen(), startCameraID > 0 else { return nil }
            let fix = ctx.locateOnSectionCorridor(startCameraID, Self.makeWgs(coordinate))
            guard fix.found else { return nil }
            return SHSectionCorridorFix(
                lateralMeters: fix.lateral_m,
                alongMeters: fix.along_m,
                remainingMeters: fix.remaining_m,
                corridorHeadingDegrees: fix.corridor_heading_deg
            )
        }
    }

    public func evaluateVirtualGate(
        from prevCoord: CLLocationCoordinate2D,
        prevTime: TimeInterval,
        prevSpeedKmh: Double,
        to currCoord: CLLocationCoordinate2D,
        currTime: TimeInterval,
        currSpeedKmh: Double
    ) async -> [SHVirtualGateEvent] {
        await runOnEngineQueue { [self] () -> [SHVirtualGateEvent] in
            guard ctx.isOpen() else { return [] }
            let p0 = Self.makeWgs(prevCoord)
            let p1 = Self.makeWgs(currCoord)
            let vec = ctx.evaluateVirtualGate(p0, prevTime, prevSpeedKmh, p1, currTime, currSpeedKmh)
            var out: [SHVirtualGateEvent] = []
            out.reserveCapacity(vec.size())
            for i in 0..<vec.size() {
                let ev = vec[i]
                out.append(SHVirtualGateEvent(
                    id: UUID(),
                    cameraID: ev.camera_id,
                    latitude: ev.camera_location.lat,
                    longitude: ev.camera_location.lon,
                    crossingTimestamp: ev.timestamp_sec,
                    passSpeedKmh: ev.pass_speed_kmh,
                    speedLimitKmh: Int(ev.speed_limit_kmh),
                    speedDeltaKmh: ev.speed_delta_kmh,
                    lateralOffsetMeters: ev.lateral_offset_m,
                    cameraType: SHCameraType(rawCode: ev.camera_type.rawValue),
                    sectionLengthMeters: Int(ev.section_length_m)
                ))
            }
            return out
        }
    }

    // MARK: - Junction Assets (.spack) + Top-Down Tactical Fallback Geometry + Live CCTV

    public func junctionAssetData(named name: String) async -> Data? {
        guard !name.isEmpty else { return nil }
        return await runOnEngineQueue { [self] () -> Data? in
            guard ctx.isOpen() else { return nil }
            let vec = ctx.copyJunctionAsset(std.string(name))
            return Self.copyByteVector(vec)
        }
    }

    public func junctionLocalGeometry(
        center: CLLocationCoordinate2D,
        approachHeadingDegrees: Double,
        radiusMeters: Double = 165.0,
        activeRouteToken: UInt64 = 0,
        centerRouteIndex: Int = 0
    ) async -> SHJunctionLocalGeometry? {
        await runOnEngineQueue { [self] () -> SHJunctionLocalGeometry? in
            guard ctx.isOpen() else { return nil }
            let c = Self.makeWgs(center)
            let geom = ctx.getJunctionLocalGeometry(
                c,
                approachHeadingDegrees,
                radiusMeters,
                activeRouteToken,
                max(0, centerRouteIndex)
            )
            guard geom.segments.size() > 0 else { return nil }

            var segments: [SHJunctionLocalSegment] = []
            segments.reserveCapacity(geom.segments.size())
            for i in 0..<geom.segments.size() {
                let s = geom.segments[i]
                let nPairs = s.local_xy.size() / 2
                var pts: [CGPoint] = []
                pts.reserveCapacity(nPairs)
                for p in 0..<nPairs {
                    pts.append(CGPoint(x: CGFloat(s.local_xy[p * 2]), y: CGFloat(s.local_xy[p * 2 + 1])))
                }
                let nZ = s.local_z.size()
                var zs: [Float] = []
                zs.reserveCapacity(nZ)
                for p in 0..<nZ {
                    zs.append(s.local_z[p])
                }
                segments.append(SHJunctionLocalSegment(
                    id: s.link_id,
                    frc: s.frc,
                    widthDecimeters: s.width_dm,
                    onewayFlags: s.oneway_flags,
                    isElevated: s.is_elevated,
                    isRamp: s.is_ramp,
                    isTunnel: s.is_tunnel,
                    isOnActiveRoute: s.is_on_active_route,
                    isCompetingFork: s.is_competing_fork,
                    isOtherVerticalLayer: s.is_other_vertical_layer,
                    roadName: String(s.road_name),
                    points: pts,
                    localZ: zs,
                    roadForm: s.road_form,
                    baseTier: s.base_tier,
                    laneCount: s.lane_count
                ))
            }

            let routePairs = geom.active_route_xy.size() / 2
            var routePts: [CGPoint] = []
            routePts.reserveCapacity(routePairs)
            for p in 0..<routePairs {
                routePts.append(CGPoint(x: CGFloat(geom.active_route_xy[p * 2]), y: CGFloat(geom.active_route_xy[p * 2 + 1])))
            }

            let routeZCount = geom.active_route_z.size()
            var routeZ: [Float] = []
            routeZ.reserveCapacity(routeZCount)
            for p in 0..<routeZCount {
                routeZ.append(geom.active_route_z[p])
            }

            let forkPairs = geom.fork_xy.size() / 2
            var forkPts: [CGPoint] = []
            forkPts.reserveCapacity(forkPairs)
            for p in 0..<forkPairs {
                forkPts.append(CGPoint(x: CGFloat(geom.fork_xy[p * 2]), y: CGFloat(geom.fork_xy[p * 2 + 1])))
            }

            return SHJunctionLocalGeometry(
                radiusMeters: geom.radius_m,
                approachHeadingDegrees: geom.approach_heading_deg,
                centerLatitude: geom.center_lat,
                centerLongitude: geom.center_lon,
                segments: segments,
                activeRoutePoints: routePts,
                forkPoints: forkPts,
                activeRouteZ: routeZ
            )
        }
    }

    public func nearbyCctvStations(
        at center: CLLocationCoordinate2D,
        radiusMeters: Double = 2500
    ) async -> [SHCctvStationItem] {
        await runOnEngineQueue { [self] () -> [SHCctvStationItem] in
            guard ctx.isOpen() else { return [] }
            let c = Self.makeWgs(center)
            let vec = ctx.findNearbyCctv(c, radiusMeters)
            var out: [SHCctvStationItem] = []
            out.reserveCapacity(vec.size())
            for i in 0..<vec.size() {
                let st = vec[i]
                let code = String(st.stream_id)
                out.append(SHCctvStationItem(
                    id: "\(code)-\(i)",
                    name: String(st.name),
                    streamCode: code,
                    coordinate: CLLocationCoordinate2D(latitude: st.wgs84.lat, longitude: st.wgs84.lon),
                    mileageMeters: st.mileage_m,
                    isExit: st.is_exit
                ))
            }
            return out
        }
    }
}
