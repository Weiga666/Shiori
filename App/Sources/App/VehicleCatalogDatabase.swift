import SwiftUI
import ShioriMapCoreSwift

/// Authentic Taiwan-market vehicle specification entry for instant auto-fill in Vehicle Management.
public struct SHVehicleCatalogEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let brand: String
    public let model: String
    public let vehicleMode: SHVehicleMode
    public let powertrain: SHVehiclePowertrain
    public let displacementCC: Int
    public let fuelTankLiters: Double
    public let batteryKwh: Double
    /// Official average efficiency (`km/L` for ICE/Hybrid, `km/kWh` for EV).
    public let officialEfficiency: Double
    /// Overall height in meters (including typical seated rider height for bikes, roof/box height for vans/trucks).
    public let heightMeters: Double
    /// Curb / operating weight in metric tons (`t`).
    public let weightTons: Double
    public let oilChangeKm: Double
    public let secondaryServiceTitle: String
    public let secondaryServiceKm: Double
    public let majorServiceKm: Double

    public init(
        brand: String,
        model: String,
        vehicleMode: SHVehicleMode,
        powertrain: SHVehiclePowertrain = .gasoline,
        displacementCC: Int = 0,
        fuelTankLiters: Double = 0,
        batteryKwh: Double = 0,
        officialEfficiency: Double,
        heightMeters: Double,
        weightTons: Double,
        oilChangeKm: Double,
        secondaryServiceTitle: String,
        secondaryServiceKm: Double,
        majorServiceKm: Double
    ) {
        self.id = "\(brand)|\(model)"
        self.brand = brand
        self.model = model
        self.vehicleMode = vehicleMode
        self.powertrain = powertrain
        self.displacementCC = displacementCC
        self.fuelTankLiters = fuelTankLiters
        self.batteryKwh = batteryKwh
        self.officialEfficiency = officialEfficiency
        self.heightMeters = heightMeters
        self.weightTons = weightTons
        self.oilChangeKm = oilChangeKm
        self.secondaryServiceTitle = secondaryServiceTitle
        self.secondaryServiceKm = secondaryServiceKm
        self.majorServiceKm = majorServiceKm
    }

    public var displayFullName: String { "\(brand) \(model)" }

    public var specSummaryLine: String {
        var parts: [String] = []
        if powertrain == .electric {
            if batteryKwh > 0 { parts.append(String(format: "%.1f kWh", batteryKwh)) }
            if officialEfficiency > 0 { parts.append(String(format: "%.1f km/kWh", officialEfficiency)) }
        } else {
            if displacementCC > 0 { parts.append("\(displacementCC) cc") }
            if fuelTankLiters > 0 { parts.append(String(format: "%.1f L", fuelTankLiters)) }
            if officialEfficiency > 0 { parts.append(String(format: "%.1f km/L", officialEfficiency)) }
        }
        if weightTons < 1.0 {
            parts.append("\(Int((weightTons * 1000).rounded())) kg")
        } else {
            parts.append(String(format: "%.2f t", weightTons))
        }
        parts.append(String(format: "高 %.2f m", heightMeters))
        return parts.joined(separator: " • ")
    }

    public func makeMaintenancePresets(odometerKm: Double) -> [SHVehicleMaintenanceItem] {
        var list: [SHVehicleMaintenanceItem] = []
        if powertrain != .electric && oilChangeKm > 0 {
            list.append(SHVehicleMaintenanceItem(
                title: vehicleMode == .scooter ? "機油更換" : "機油與機油芯更換",
                intervalKm: oilChangeKm,
                intervalDays: 180,
                lastServicedOdometerKm: odometerKm
            ))
        }
        list.append(SHVehicleMaintenanceItem(
            title: secondaryServiceTitle,
            intervalKm: secondaryServiceKm,
            intervalDays: secondaryServiceKm <= 2000 ? 120 : 365,
            lastServicedOdometerKm: odometerKm
        ))
        list.append(SHVehicleMaintenanceItem(
            title: powertrain == .electric ? "煞車油、冷卻液與底盤健檢" : "大保養（空濾／火星塞／煞車油）",
            intervalKm: majorServiceKm,
            intervalDays: 365,
            lastServicedOdometerKm: odometerKm
        ))
        return list
    }

    public func makeRoutingRules() -> SHVehicleRoutingRuleSet {
        var base = SHVehicleRoutingRuleSet.defaultRules(for: vehicleMode)
        base.vehicleHeightMeters = heightMeters
        base.vehicleWeightTons = weightTons
        if weightTons >= 3.0 || heightMeters >= 2.2 {
            base.avoidNarrowAlleys = true
        }
        return base
    }
}

/// Curated offline Taiwan Vehicle Specification Database (120+ popular Cars, Big Bikes, Scooters, EVs & Commercial Vans/Trucks).
public enum SHVehicleCatalogDatabase {
    public static let allEntries: [SHVehicleCatalogEntry] = bigBikes + scooters + cars

    public static func brands(for mode: SHVehicleMode?) -> [String] {
        let filtered = mode == nil ? allEntries : allEntries.filter { $0.vehicleMode == mode }
        var seen = Set<String>()
        var out: [String] = []
        for e in filtered where seen.insert(e.brand).inserted {
            out.append(e.brand)
        }
        return out
    }

    // MARK: - 大型重機（黃牌 / 紅牌）

    private static let bigBikes: [SHVehicleCatalogEntry] = [
        // Honda
        .init(brand: "Honda", model: "CBR500R", vehicleMode: .bigBike, displacementCC: 471, fuelTankLiters: 17.1, officialEfficiency: 28.5, heightMeters: 1.35, weightTons: 0.192, oilChangeKm: 5000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "CB650R", vehicleMode: .bigBike, displacementCC: 649, fuelTankLiters: 15.4, officialEfficiency: 20.4, heightMeters: 1.38, weightTons: 0.205, oilChangeKm: 5000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "CBR650R", vehicleMode: .bigBike, displacementCC: 649, fuelTankLiters: 15.4, officialEfficiency: 20.8, heightMeters: 1.36, weightTons: 0.209, oilChangeKm: 5000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "CB350 / H'ness", vehicleMode: .bigBike, displacementCC: 348, fuelTankLiters: 15.0, officialEfficiency: 35.0, heightMeters: 1.38, weightTons: 0.181, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "Rebel 500", vehicleMode: .bigBike, displacementCC: 471, fuelTankLiters: 11.2, officialEfficiency: 27.9, heightMeters: 1.32, weightTons: 0.191, oilChangeKm: 5000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "Rebel 1100", vehicleMode: .bigBike, displacementCC: 1084, fuelTankLiters: 13.6, officialEfficiency: 19.5, heightMeters: 1.35, weightTons: 0.233, oilChangeKm: 6000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "X-ADV 750", vehicleMode: .bigBike, displacementCC: 745, fuelTankLiters: 13.2, officialEfficiency: 27.6, heightMeters: 1.50, weightTons: 0.236, oilChangeKm: 6000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "Forza 350", vehicleMode: .bigBike, displacementCC: 330, fuelTankLiters: 11.7, officialEfficiency: 29.4, heightMeters: 1.48, weightTons: 0.186, oilChangeKm: 4000, secondaryServiceTitle: "傳動皮帶與普利珠檢查", secondaryServiceKm: 12000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "ADV 350", vehicleMode: .bigBike, displacementCC: 330, fuelTankLiters: 11.7, officialEfficiency: 29.0, heightMeters: 1.48, weightTons: 0.186, oilChangeKm: 4000, secondaryServiceTitle: "傳動皮帶與普利珠檢查", secondaryServiceKm: 12000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "NC750X", vehicleMode: .bigBike, displacementCC: 745, fuelTankLiters: 14.1, officialEfficiency: 28.5, heightMeters: 1.46, weightTons: 0.224, oilChangeKm: 6000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Honda", model: "CBR1000RR-R", vehicleMode: .bigBike, displacementCC: 999, fuelTankLiters: 16.1, officialEfficiency: 15.8, heightMeters: 1.32, weightTons: 0.201, oilChangeKm: 3000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Honda", model: "Gold Wing Tour", vehicleMode: .bigBike, displacementCC: 1833, fuelTankLiters: 21.1, officialEfficiency: 17.8, heightMeters: 1.56, weightTons: 0.390, oilChangeKm: 6000, secondaryServiceTitle: "輪胎與煞車來令片檢查", secondaryServiceKm: 10000, majorServiceKm: 16000),

        // Yamaha
        .init(brand: "Yamaha", model: "YZF-R3", vehicleMode: .bigBike, displacementCC: 321, fuelTankLiters: 14.0, officialEfficiency: 26.8, heightMeters: 1.34, weightTons: 0.170, oilChangeKm: 3000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Yamaha", model: "MT-03", vehicleMode: .bigBike, displacementCC: 321, fuelTankLiters: 14.0, officialEfficiency: 26.5, heightMeters: 1.36, weightTons: 0.168, oilChangeKm: 3000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Yamaha", model: "YZF-R7", vehicleMode: .bigBike, displacementCC: 689, fuelTankLiters: 13.0, officialEfficiency: 23.6, heightMeters: 1.34, weightTons: 0.188, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Yamaha", model: "MT-07", vehicleMode: .bigBike, displacementCC: 689, fuelTankLiters: 14.0, officialEfficiency: 23.4, heightMeters: 1.38, weightTons: 0.184, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Yamaha", model: "MT-09", vehicleMode: .bigBike, displacementCC: 890, fuelTankLiters: 14.0, officialEfficiency: 20.0, heightMeters: 1.40, weightTons: 0.193, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Yamaha", model: "XMAX 300", vehicleMode: .bigBike, displacementCC: 292, fuelTankLiters: 13.2, officialEfficiency: 31.2, heightMeters: 1.46, weightTons: 0.181, oilChangeKm: 3000, secondaryServiceTitle: "傳動皮帶與普利珠檢查", secondaryServiceKm: 15000, majorServiceKm: 15000),
        .init(brand: "Yamaha", model: "TMAX 560", vehicleMode: .bigBike, displacementCC: 562, fuelTankLiters: 15.0, officialEfficiency: 20.8, heightMeters: 1.46, weightTons: 0.220, oilChangeKm: 4000, secondaryServiceTitle: "傳動皮帶與煞車皮檢查", secondaryServiceKm: 15000, majorServiceKm: 20000),
        .init(brand: "Yamaha", model: "Tracer 9 GT", vehicleMode: .bigBike, displacementCC: 890, fuelTankLiters: 18.7, officialEfficiency: 19.6, heightMeters: 1.50, weightTons: 0.223, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),

        // Kawasaki
        .init(brand: "Kawasaki", model: "Ninja 400 / 500", vehicleMode: .bigBike, displacementCC: 451, fuelTankLiters: 14.0, officialEfficiency: 26.2, heightMeters: 1.35, weightTons: 0.171, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Kawasaki", model: "Ninja ZX-4RR", vehicleMode: .bigBike, displacementCC: 399, fuelTankLiters: 15.0, officialEfficiency: 20.5, heightMeters: 1.34, weightTons: 0.189, oilChangeKm: 3000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Kawasaki", model: "Ninja ZX-6R", vehicleMode: .bigBike, displacementCC: 636, fuelTankLiters: 17.0, officialEfficiency: 17.2, heightMeters: 1.34, weightTons: 0.198, oilChangeKm: 3000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Kawasaki", model: "Z900 / Z900RS", vehicleMode: .bigBike, displacementCC: 948, fuelTankLiters: 17.0, officialEfficiency: 17.5, heightMeters: 1.38, weightTons: 0.215, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Kawasaki", model: "Eliminator 500", vehicleMode: .bigBike, displacementCC: 451, fuelTankLiters: 13.0, officialEfficiency: 26.5, heightMeters: 1.32, weightTons: 0.176, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),

        // Suzuki
        .init(brand: "Suzuki", model: "GSX-8R / 8S", vehicleMode: .bigBike, displacementCC: 776, fuelTankLiters: 14.0, officialEfficiency: 23.8, heightMeters: 1.36, weightTons: 0.205, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Suzuki", model: "SV650", vehicleMode: .bigBike, displacementCC: 645, fuelTankLiters: 14.5, officialEfficiency: 24.4, heightMeters: 1.36, weightTons: 0.198, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Suzuki", model: "V-Strom 650 / 800", vehicleMode: .bigBike, displacementCC: 776, fuelTankLiters: 20.0, officialEfficiency: 22.8, heightMeters: 1.52, weightTons: 0.223, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Suzuki", model: "Hayabusa 隼", vehicleMode: .bigBike, displacementCC: 1340, fuelTankLiters: 20.0, officialEfficiency: 14.9, heightMeters: 1.36, weightTons: 0.264, oilChangeKm: 3000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),

        // SYM & Kymco Maxi-Scooters
        .init(brand: "SYM 三陽", model: "Maxsym TL 508", vehicleMode: .bigBike, displacementCC: 508, fuelTankLiters: 12.5, officialEfficiency: 20.4, heightMeters: 1.46, weightTons: 0.227, oilChangeKm: 3000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "SYM 三陽", model: "Maxsym 400 GT", vehicleMode: .bigBike, displacementCC: 399, fuelTankLiters: 13.0, officialEfficiency: 25.1, heightMeters: 1.48, weightTons: 0.215, oilChangeKm: 3000, secondaryServiceTitle: "傳動皮帶與普利珠檢查", secondaryServiceKm: 15000, majorServiceKm: 15000),
        .init(brand: "SYM 三陽", model: "Joymax Z+ 300", vehicleMode: .bigBike, displacementCC: 278, fuelTankLiters: 12.0, officialEfficiency: 28.4, heightMeters: 1.46, weightTons: 0.185, oilChangeKm: 3000, secondaryServiceTitle: "傳動皮帶與普利珠檢查", secondaryServiceKm: 12000, majorServiceKm: 12000),
        .init(brand: "Kymco 光陽", model: "AK 550 Premium", vehicleMode: .bigBike, displacementCC: 550, fuelTankLiters: 14.5, officialEfficiency: 19.8, heightMeters: 1.48, weightTons: 0.238, oilChangeKm: 3000, secondaryServiceTitle: "外露皮帶與煞車皮檢查", secondaryServiceKm: 10000, majorServiceKm: 15000),
        .init(brand: "Kymco 光陽", model: "Xciting VS 400", vehicleMode: .bigBike, displacementCC: 400, fuelTankLiters: 12.5, officialEfficiency: 23.6, heightMeters: 1.48, weightTons: 0.213, oilChangeKm: 3000, secondaryServiceTitle: "傳動皮帶與普利珠檢查", secondaryServiceKm: 15000, majorServiceKm: 15000),
        .init(brand: "Kymco 光陽", model: "GDink CT300", vehicleMode: .bigBike, displacementCC: 276, fuelTankLiters: 10.5, officialEfficiency: 27.6, heightMeters: 1.45, weightTons: 0.198, oilChangeKm: 2500, secondaryServiceTitle: "傳動皮帶與普利珠檢查", secondaryServiceKm: 12000, majorServiceKm: 12000),

        // European Big Bikes
        .init(brand: "BMW Motorrad", model: "R 1300 GS / R 1250 GS", vehicleMode: .bigBike, displacementCC: 1300, fuelTankLiters: 19.0, officialEfficiency: 20.8, heightMeters: 1.56, weightTons: 0.237, oilChangeKm: 5000, secondaryServiceTitle: "軸傳動油與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "BMW Motorrad", model: "S 1000 RR", vehicleMode: .bigBike, displacementCC: 999, fuelTankLiters: 16.5, officialEfficiency: 15.6, heightMeters: 1.34, weightTons: 0.197, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "BMW Motorrad", model: "C 400 GT", vehicleMode: .bigBike, displacementCC: 350, fuelTankLiters: 12.8, officialEfficiency: 28.5, heightMeters: 1.48, weightTons: 0.214, oilChangeKm: 5000, secondaryServiceTitle: "傳動皮帶與煞車皮檢查", secondaryServiceKm: 15000, majorServiceKm: 20000),
        .init(brand: "Ducati", model: "Monster", vehicleMode: .bigBike, displacementCC: 937, fuelTankLiters: 14.0, officialEfficiency: 19.2, heightMeters: 1.36, weightTons: 0.188, oilChangeKm: 5000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 15000),
        .init(brand: "Ducati", model: "Panigale V4", vehicleMode: .bigBike, displacementCC: 1103, fuelTankLiters: 17.0, officialEfficiency: 13.8, heightMeters: 1.32, weightTons: 0.198, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 12000),
        .init(brand: "Ducati", model: "Multistrada V4", vehicleMode: .bigBike, displacementCC: 1158, fuelTankLiters: 22.0, officialEfficiency: 15.4, heightMeters: 1.56, weightTons: 0.240, oilChangeKm: 6000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 15000),
        .init(brand: "Triumph", model: "Trident 660", vehicleMode: .bigBike, displacementCC: 660, fuelTankLiters: 14.0, officialEfficiency: 21.3, heightMeters: 1.36, weightTons: 0.189, oilChangeKm: 5000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 16000),
        .init(brand: "Triumph", model: "Street Triple 765", vehicleMode: .bigBike, displacementCC: 765, fuelTankLiters: 15.0, officialEfficiency: 19.2, heightMeters: 1.36, weightTons: 0.188, oilChangeKm: 5000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Triumph", model: "Bonneville T120", vehicleMode: .bigBike, displacementCC: 1200, fuelTankLiters: 14.5, officialEfficiency: 21.0, heightMeters: 1.38, weightTons: 0.236, oilChangeKm: 5000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 16000),
        .init(brand: "KTM", model: "390 Duke", vehicleMode: .bigBike, displacementCC: 399, fuelTankLiters: 15.0, officialEfficiency: 28.0, heightMeters: 1.38, weightTons: 0.165, oilChangeKm: 3500, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "KTM", model: "790 / 890 Duke", vehicleMode: .bigBike, displacementCC: 889, fuelTankLiters: 14.0, officialEfficiency: 21.0, heightMeters: 1.38, weightTons: 0.189, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 15000),
        .init(brand: "Aprilia", model: "RS 457", vehicleMode: .bigBike, displacementCC: 457, fuelTankLiters: 13.0, officialEfficiency: 24.4, heightMeters: 1.34, weightTons: 0.175, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000),
        .init(brand: "Aprilia", model: "RS 660", vehicleMode: .bigBike, displacementCC: 659, fuelTankLiters: 15.0, officialEfficiency: 20.4, heightMeters: 1.34, weightTons: 0.183, oilChangeKm: 4000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 10000)
    ]

    // MARK: - 白牌機車（速克達 / 輕檔車 / 電動機車）

    private static let scooters: [SHVehicleCatalogEntry] = [
        // SYM
        .init(brand: "SYM 三陽", model: "JET SL 125", vehicleMode: .scooter, displacementCC: 125, fuelTankLiters: 6.8, officialEfficiency: 47.3, heightMeters: 1.25, weightTons: 0.127, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "SYM 三陽", model: "JET SL+ 158", vehicleMode: .scooter, displacementCC: 158, fuelTankLiters: 6.8, officialEfficiency: 43.8, heightMeters: 1.25, weightTons: 0.127, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "SYM 三陽", model: "MMBCU 158 曼巴", vehicleMode: .scooter, displacementCC: 158, fuelTankLiters: 7.4, officialEfficiency: 43.5, heightMeters: 1.30, weightTons: 0.136, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "SYM 三陽", model: "DRGBT 158 二代", vehicleMode: .scooter, displacementCC: 158, fuelTankLiters: 7.4, officialEfficiency: 43.8, heightMeters: 1.28, weightTons: 0.137, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "SYM 三陽", model: "全新迪爵 125", vehicleMode: .scooter, displacementCC: 125, fuelTankLiters: 6.3, officialEfficiency: 63.9, heightMeters: 1.24, weightTons: 0.102, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "SYM 三陽", model: "CLBCU 125 蜂鳥", vehicleMode: .scooter, displacementCC: 125, fuelTankLiters: 6.5, officialEfficiency: 60.9, heightMeters: 1.22, weightTons: 0.094, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "SYM 三陽", model: "FIDDLE 125 / 150", vehicleMode: .scooter, displacementCC: 125, fuelTankLiters: 6.2, officialEfficiency: 57.7, heightMeters: 1.24, weightTons: 0.116, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),

        // Kymco
        .init(brand: "Kymco 光陽", model: "RTS 135", vehicleMode: .scooter, displacementCC: 134, fuelTankLiters: 7.0, officialEfficiency: 47.4, heightMeters: 1.26, weightTons: 0.124, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Kymco 光陽", model: "RTS R 165", vehicleMode: .scooter, displacementCC: 165, fuelTankLiters: 7.0, officialEfficiency: 43.2, heightMeters: 1.26, weightTons: 0.125, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Kymco 光陽", model: "RCS Moto 150", vehicleMode: .scooter, displacementCC: 150, fuelTankLiters: 6.0, officialEfficiency: 41.2, heightMeters: 1.26, weightTons: 0.126, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Kymco 光陽", model: "KRV 180 / RomaGT", vehicleMode: .scooter, displacementCC: 175, fuelTankLiters: 7.2, officialEfficiency: 35.1, heightMeters: 1.30, weightTons: 0.143, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油與皮帶檢查", secondaryServiceKm: 2000, majorServiceKm: 6000),
        .init(brand: "Kymco 光陽", model: "GP 125", vehicleMode: .scooter, displacementCC: 125, fuelTankLiters: 5.5, officialEfficiency: 52.8, heightMeters: 1.22, weightTons: 0.112, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Kymco 光陽", model: "大地名流 125 / 150", vehicleMode: .scooter, displacementCC: 125, fuelTankLiters: 6.5, officialEfficiency: 61.3, heightMeters: 1.24, weightTons: 0.109, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),

        // Yamaha
        .init(brand: "Yamaha", model: "勁戰六代 Cygnus Gryphus", vehicleMode: .scooter, displacementCC: 125, fuelTankLiters: 6.1, officialEfficiency: 48.9, heightMeters: 1.26, weightTons: 0.125, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Yamaha", model: "Force 2.0", vehicleMode: .scooter, displacementCC: 155, fuelTankLiters: 6.1, officialEfficiency: 44.9, heightMeters: 1.28, weightTons: 0.130, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Yamaha", model: "Augur 155", vehicleMode: .scooter, displacementCC: 155, fuelTankLiters: 6.1, officialEfficiency: 43.9, heightMeters: 1.28, weightTons: 0.132, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Yamaha", model: "勁豪 125 Axis Z", vehicleMode: .scooter, displacementCC: 125, fuelTankLiters: 5.5, officialEfficiency: 56.6, heightMeters: 1.24, weightTons: 0.095, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Yamaha", model: "Vinoora 125", vehicleMode: .scooter, displacementCC: 125, fuelTankLiters: 4.0, officialEfficiency: 54.6, heightMeters: 1.22, weightTons: 0.094, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),

        // Gogoro (Electric)
        .init(brand: "Gogoro", model: "Pulse", vehicleMode: .scooter, powertrain: .electric, batteryKwh: 3.4, officialEfficiency: 32.0, heightMeters: 1.26, weightTons: 0.135, oilChangeKm: 0, secondaryServiceTitle: "皮帶／鏈條與胎壓檢查", secondaryServiceKm: 3000, majorServiceKm: 6000),
        .init(brand: "Gogoro", model: "SuperSport", vehicleMode: .scooter, powertrain: .electric, batteryKwh: 3.4, officialEfficiency: 33.5, heightMeters: 1.26, weightTons: 0.123, oilChangeKm: 0, secondaryServiceTitle: "皮帶／鏈條與胎壓檢查", secondaryServiceKm: 3000, majorServiceKm: 6000),
        .init(brand: "Gogoro", model: "Delight", vehicleMode: .scooter, powertrain: .electric, batteryKwh: 3.4, officialEfficiency: 35.0, heightMeters: 1.24, weightTons: 0.117, oilChangeKm: 0, secondaryServiceTitle: "皮帶與煞車皮健檢", secondaryServiceKm: 3000, majorServiceKm: 6000),
        .init(brand: "Gogoro", model: "VIVA MIX", vehicleMode: .scooter, powertrain: .electric, batteryKwh: 3.4, officialEfficiency: 36.0, heightMeters: 1.24, weightTons: 0.112, oilChangeKm: 0, secondaryServiceTitle: "皮帶與煞車皮健檢", secondaryServiceKm: 3000, majorServiceKm: 6000),

        // Suzuki / Honda / PGO / Vespa White-plate
        .init(brand: "Suzuki", model: "Sui 125 / Saluto 125", vehicleMode: .scooter, displacementCC: 124, fuelTankLiters: 5.5, officialEfficiency: 51.7, heightMeters: 1.24, weightTons: 0.113, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Suzuki", model: "GSX-R150 / S150", vehicleMode: .scooter, displacementCC: 147, fuelTankLiters: 11.0, officialEfficiency: 45.0, heightMeters: 1.30, weightTons: 0.136, oilChangeKm: 2000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 6000),
        .init(brand: "Honda", model: "MSX Grom 125", vehicleMode: .scooter, displacementCC: 124, fuelTankLiters: 6.0, officialEfficiency: 63.0, heightMeters: 1.26, weightTons: 0.103, oilChangeKm: 2000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 6000),
        .init(brand: "Honda", model: "Monkey 125 / Super Cub C125", vehicleMode: .scooter, displacementCC: 124, fuelTankLiters: 5.6, officialEfficiency: 65.0, heightMeters: 1.26, weightTons: 0.105, oilChangeKm: 2000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 6000),
        .init(brand: "Honda", model: "CB150R", vehicleMode: .scooter, displacementCC: 149, fuelTankLiters: 8.5, officialEfficiency: 42.0, heightMeters: 1.30, weightTons: 0.125, oilChangeKm: 2000, secondaryServiceTitle: "鏈條清潔與張力調整", secondaryServiceKm: 1000, majorServiceKm: 6000),
        .init(brand: "PGO", model: "TIG 170", vehicleMode: .scooter, displacementCC: 170, fuelTankLiters: 8.0, officialEfficiency: 40.5, heightMeters: 1.26, weightTons: 0.135, oilChangeKm: 1000, secondaryServiceTitle: "齒輪油更換", secondaryServiceKm: 2000, majorServiceKm: 5000),
        .init(brand: "Vespa", model: "Sprint 150 / Primavera 150", vehicleMode: .scooter, displacementCC: 155, fuelTankLiters: 8.0, officialEfficiency: 41.0, heightMeters: 1.28, weightTons: 0.131, oilChangeKm: 2000, secondaryServiceTitle: "齒輪油與煞車皮檢查", secondaryServiceKm: 4000, majorServiceKm: 8000)
    ]

    // MARK: - 汽車（房車 / SUV / 電動車 / 商用貨車）

    private static let cars: [SHVehicleCatalogEntry] = [
        // Toyota
        .init(brand: "Toyota", model: "Corolla Cross 汽油", vehicleMode: .car, displacementCC: 1798, fuelTankLiters: 47.0, officialEfficiency: 14.3, heightMeters: 1.62, weightTons: 1.38, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "Corolla Cross Hybrid", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1798, fuelTankLiters: 36.0, officialEfficiency: 23.5, heightMeters: 1.62, weightTons: 1.43, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與大電池濾網清潔", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "Corolla Altis 汽油", vehicleMode: .car, displacementCC: 1798, fuelTankLiters: 50.0, officialEfficiency: 14.9, heightMeters: 1.44, weightTons: 1.32, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "Corolla Altis Hybrid", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1798, fuelTankLiters: 43.0, officialEfficiency: 25.3, heightMeters: 1.44, weightTons: 1.37, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與大電池濾網清潔", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "RAV4 2.0 汽油", vehicleMode: .car, displacementCC: 1987, fuelTankLiters: 55.0, officialEfficiency: 15.3, heightMeters: 1.69, weightTons: 1.56, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "RAV4 Hybrid", vehicleMode: .car, powertrain: .hybrid, displacementCC: 2487, fuelTankLiters: 55.0, officialEfficiency: 22.6, heightMeters: 1.69, weightTons: 1.68, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與大電池濾網清潔", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "Yaris Cross", vehicleMode: .car, displacementCC: 1496, fuelTankLiters: 42.0, officialEfficiency: 17.5, heightMeters: 1.62, weightTons: 1.14, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "Camry Hybrid", vehicleMode: .car, powertrain: .hybrid, displacementCC: 2487, fuelTankLiters: 50.0, officialEfficiency: 25.3, heightMeters: 1.45, weightTons: 1.64, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "Sienna Hybrid", vehicleMode: .car, powertrain: .hybrid, displacementCC: 2487, fuelTankLiters: 68.0, officialEfficiency: 18.7, heightMeters: 1.78, weightTons: 2.13, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與煞車健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "bZ4X", vehicleMode: .car, powertrain: .electric, batteryKwh: 71.4, officialEfficiency: 6.8, heightMeters: 1.65, weightTons: 1.92, oilChangeKm: 0, secondaryServiceTitle: "輪胎對調與胎壓健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "Town Ace 廂型 / 貨卡", vehicleMode: .car, displacementCC: 1496, fuelTankLiters: 43.0, officialEfficiency: 15.2, heightMeters: 1.92, weightTons: 1.32, oilChangeKm: 5000, secondaryServiceTitle: "輪胎對調與底盤檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Toyota", model: "Hiace 商旅", vehicleMode: .car, displacementCC: 2755, fuelTankLiters: 70.0, officialEfficiency: 12.0, heightMeters: 2.28, weightTons: 2.35, oilChangeKm: 10000, secondaryServiceTitle: "輪胎與柴油濾芯檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),

        // Honda
        .init(brand: "Honda", model: "CR-V 1.5T", vehicleMode: .car, displacementCC: 1498, fuelTankLiters: 57.0, officialEfficiency: 15.0, heightMeters: 1.68, weightTons: 1.59, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Honda", model: "HR-V", vehicleMode: .car, displacementCC: 1498, fuelTankLiters: 40.0, officialEfficiency: 17.0, heightMeters: 1.59, weightTons: 1.28, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Honda", model: "Civic e:HEV", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1993, fuelTankLiters: 40.0, officialEfficiency: 23.7, heightMeters: 1.41, weightTons: 1.52, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Honda", model: "Fit e:HEV", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1498, fuelTankLiters: 40.0, officialEfficiency: 26.9, heightMeters: 1.54, weightTons: 1.21, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),

        // Mazda
        .init(brand: "Mazda", model: "Mazda3", vehicleMode: .car, displacementCC: 1998, fuelTankLiters: 51.0, officialEfficiency: 15.4, heightMeters: 1.44, weightTons: 1.38, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Mazda", model: "CX-30", vehicleMode: .car, displacementCC: 1998, fuelTankLiters: 51.0, officialEfficiency: 15.0, heightMeters: 1.54, weightTons: 1.45, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Mazda", model: "CX-5", vehicleMode: .car, displacementCC: 1998, fuelTankLiters: 56.0, officialEfficiency: 14.3, heightMeters: 1.68, weightTons: 1.56, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Mazda", model: "CX-60", vehicleMode: .car, displacementCC: 2488, fuelTankLiters: 58.0, officialEfficiency: 13.1, heightMeters: 1.69, weightTons: 1.75, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),

        // Tesla & EVs
        .init(brand: "Tesla", model: "Model 3 Highland RWD", vehicleMode: .car, powertrain: .electric, batteryKwh: 60.0, officialEfficiency: 7.4, heightMeters: 1.44, weightTons: 1.76, oilChangeKm: 0, secondaryServiceTitle: "輪胎對調與胎壓健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Tesla", model: "Model 3 Long Range", vehicleMode: .car, powertrain: .electric, batteryKwh: 78.1, officialEfficiency: 7.1, heightMeters: 1.44, weightTons: 1.83, oilChangeKm: 0, secondaryServiceTitle: "輪胎對調與胎壓健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Tesla", model: "Model Y RWD / Long Range", vehicleMode: .car, powertrain: .electric, batteryKwh: 78.1, officialEfficiency: 6.4, heightMeters: 1.62, weightTons: 1.98, oilChangeKm: 0, secondaryServiceTitle: "輪胎對調與胎壓健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Luxgen", model: "n7 亮點 / 長程版", vehicleMode: .car, powertrain: .electric, batteryKwh: 60.0, officialEfficiency: 6.6, heightMeters: 1.62, weightTons: 1.94, oilChangeKm: 0, secondaryServiceTitle: "輪胎對調與胎壓健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),

        // Ford / Nissan / Hyundai / Kia / MG
        .init(brand: "Ford", model: "Focus 1.5T", vehicleMode: .car, displacementCC: 1497, fuelTankLiters: 52.0, officialEfficiency: 16.7, heightMeters: 1.47, weightTons: 1.38, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Ford", model: "Kuga 1.5T / 2.0T", vehicleMode: .car, displacementCC: 1497, fuelTankLiters: 54.0, officialEfficiency: 15.9, heightMeters: 1.68, weightTons: 1.54, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Nissan", model: "Kicks 1.6", vehicleMode: .car, displacementCC: 1598, fuelTankLiters: 41.0, officialEfficiency: 16.0, heightMeters: 1.61, weightTons: 1.18, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Nissan", model: "X-Trail e-POWER / 輕油電", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1497, fuelTankLiters: 55.0, officialEfficiency: 17.5, heightMeters: 1.72, weightTons: 1.76, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Nissan", model: "Sentra", vehicleMode: .car, displacementCC: 1598, fuelTankLiters: 47.0, officialEfficiency: 17.7, heightMeters: 1.45, weightTons: 1.31, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Hyundai", model: "Tucson L 汽油 / Turbo Hybrid", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1598, fuelTankLiters: 52.0, officialEfficiency: 21.1, heightMeters: 1.67, weightTons: 1.68, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Hyundai", model: "Custin 七人座", vehicleMode: .car, displacementCC: 1497, fuelTankLiters: 58.0, officialEfficiency: 15.0, heightMeters: 1.74, weightTons: 1.72, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Hyundai", model: "Ioniq 5", vehicleMode: .car, powertrain: .electric, batteryKwh: 77.4, officialEfficiency: 6.4, heightMeters: 1.61, weightTons: 2.02, oilChangeKm: 0, secondaryServiceTitle: "輪胎對調與胎壓健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Kia", model: "Sportage", vehicleMode: .car, displacementCC: 1598, fuelTankLiters: 54.0, officialEfficiency: 13.8, heightMeters: 1.66, weightTons: 1.61, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Kia", model: "EV6", vehicleMode: .car, powertrain: .electric, batteryKwh: 77.4, officialEfficiency: 6.7, heightMeters: 1.55, weightTons: 1.98, oilChangeKm: 0, secondaryServiceTitle: "輪胎對調與胎壓健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "MG", model: "HS 1.5T / PHEV", vehicleMode: .car, displacementCC: 1490, fuelTankLiters: 55.0, officialEfficiency: 13.5, heightMeters: 1.68, weightTons: 1.55, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "MG", model: "ZS 1.5", vehicleMode: .car, displacementCC: 1498, fuelTankLiters: 48.0, officialEfficiency: 15.3, heightMeters: 1.65, weightTons: 1.32, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "MG", model: "MG4 EV", vehicleMode: .car, powertrain: .electric, batteryKwh: 64.0, officialEfficiency: 6.9, heightMeters: 1.50, weightTons: 1.68, oilChangeKm: 0, secondaryServiceTitle: "輪胎對調與胎壓健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),

        // Lexus / Mercedes / BMW / VW / Skoda / Subaru / Suzuki / Volvo
        .init(brand: "Lexus", model: "NX 200 / NX 350h", vehicleMode: .car, powertrain: .hybrid, displacementCC: 2487, fuelTankLiters: 55.0, officialEfficiency: 19.7, heightMeters: 1.66, weightTons: 1.79, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Lexus", model: "UX 300h", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1987, fuelTankLiters: 43.0, officialEfficiency: 24.6, heightMeters: 1.54, weightTons: 1.54, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Lexus", model: "RX 350 / 350h", vehicleMode: .car, powertrain: .hybrid, displacementCC: 2487, fuelTankLiters: 65.0, officialEfficiency: 18.2, heightMeters: 1.70, weightTons: 2.02, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Mercedes-Benz", model: "C-Class (W206)", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1496, fuelTankLiters: 66.0, officialEfficiency: 16.0, heightMeters: 1.44, weightTons: 1.65, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與煞車健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Mercedes-Benz", model: "GLC (X254)", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1999, fuelTankLiters: 62.0, officialEfficiency: 14.4, heightMeters: 1.64, weightTons: 1.92, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與煞車健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Mercedes-Benz", model: "E-Class (W214)", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1999, fuelTankLiters: 66.0, officialEfficiency: 14.9, heightMeters: 1.47, weightTons: 1.83, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與煞車健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "BMW", model: "3 Series (G20)", vehicleMode: .car, displacementCC: 1998, fuelTankLiters: 59.0, officialEfficiency: 15.2, heightMeters: 1.44, weightTons: 1.58, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與煞車健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "BMW", model: "X1 / iX1", vehicleMode: .car, displacementCC: 1499, fuelTankLiters: 45.0, officialEfficiency: 15.8, heightMeters: 1.64, weightTons: 1.62, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與煞車健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "BMW", model: "X3 (G45)", vehicleMode: .car, displacementCC: 1998, fuelTankLiters: 65.0, officialEfficiency: 13.8, heightMeters: 1.66, weightTons: 1.86, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與煞車健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Volkswagen", model: "Golf 280 eTSI", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1498, fuelTankLiters: 50.0, officialEfficiency: 18.5, heightMeters: 1.46, weightTons: 1.38, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與變速箱健檢", secondaryServiceKm: 15000, majorServiceKm: 30000),
        .init(brand: "Volkswagen", model: "Tiguan 280 / 330 TSI", vehicleMode: .car, displacementCC: 1498, fuelTankLiters: 58.0, officialEfficiency: 14.6, heightMeters: 1.68, weightTons: 1.62, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與煞車健檢", secondaryServiceKm: 15000, majorServiceKm: 30000),
        .init(brand: "Skoda", model: "Octavia / Combi", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1498, fuelTankLiters: 45.0, officialEfficiency: 18.5, heightMeters: 1.47, weightTons: 1.40, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 15000, majorServiceKm: 30000),
        .init(brand: "Skoda", model: "Kodiaq", vehicleMode: .car, displacementCC: 1498, fuelTankLiters: 58.0, officialEfficiency: 14.4, heightMeters: 1.68, weightTons: 1.72, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 15000, majorServiceKm: 30000),
        .init(brand: "Subaru", model: "Crosstrek / Forester", vehicleMode: .car, displacementCC: 1995, fuelTankLiters: 63.0, officialEfficiency: 13.7, heightMeters: 1.73, weightTons: 1.60, oilChangeKm: 10000, secondaryServiceTitle: "四驅輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Suzuki", model: "Swift 輕油電", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1197, fuelTankLiters: 37.0, officialEfficiency: 24.5, heightMeters: 1.50, weightTons: 0.95, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Suzuki", model: "Jimny", vehicleMode: .car, displacementCC: 1462, fuelTankLiters: 40.0, officialEfficiency: 14.5, heightMeters: 1.73, weightTons: 1.11, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與差速器油檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Volvo", model: "XC40 / EX40", vehicleMode: .car, powertrain: .electric, batteryKwh: 69.0, officialEfficiency: 6.3, heightMeters: 1.65, weightTons: 2.04, oilChangeKm: 0, secondaryServiceTitle: "輪胎對調與胎壓健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Volvo", model: "XC60 B5 / T8", vehicleMode: .car, powertrain: .hybrid, displacementCC: 1969, fuelTankLiters: 71.0, officialEfficiency: 13.2, heightMeters: 1.66, weightTons: 1.98, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),

        // Mitsubishi / Commercial Trucks (with real height/weight clearance limits!)
        .init(brand: "Mitsubishi", model: "Zinger 1.5T", vehicleMode: .car, displacementCC: 1499, fuelTankLiters: 55.0, officialEfficiency: 13.4, heightMeters: 1.78, weightTons: 1.57, oilChangeKm: 10000, secondaryServiceTitle: "輪胎對調與胎壓檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "Mitsubishi", model: "Delica 得利卡廂型／貨車", vehicleMode: .car, displacementCC: 2378, fuelTankLiters: 65.0, officialEfficiency: 9.8, heightMeters: 2.15, weightTons: 2.55, oilChangeKm: 5000, secondaryServiceTitle: "輪胎與煞車系統檢查", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "商用貨車", model: "3.5 噸小貨車（Fuso 堅達 / Hino）", vehicleMode: .car, displacementCC: 2998, fuelTankLiters: 100.0, officialEfficiency: 8.5, heightMeters: 2.75, weightTons: 3.50, oilChangeKm: 5000, secondaryServiceTitle: "輪胎、煞車與限高健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "商用貨車", model: "5 噸貨車（Fuso Canter 5T）", vehicleMode: .car, displacementCC: 2998, fuelTankLiters: 100.0, officialEfficiency: 7.5, heightMeters: 2.95, weightTons: 5.00, oilChangeKm: 5000, secondaryServiceTitle: "輪胎、煞車與限高健檢", secondaryServiceKm: 10000, majorServiceKm: 20000),
        .init(brand: "商用貨車", model: "6.5 噸貨車（Hino 300）", vehicleMode: .car, displacementCC: 4009, fuelTankLiters: 100.0, officialEfficiency: 6.5, heightMeters: 3.15, weightTons: 6.50, oilChangeKm: 5000, secondaryServiceTitle: "輪胎、氣壓煞車與限重健檢", secondaryServiceKm: 10000, majorServiceKm: 20000)
    ]
}

// MARK: - Searchable Brand / Model Vehicle Catalog Picker Sheet

public struct SHVehicleCatalogPickerSheet: View {
    public let theme: ThemeManager
    public let initialMode: SHVehicleMode?
    public let onSelect: (SHVehicleCatalogEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedModeFilter: SHVehicleMode?
    @State private var selectedBrandFilter: String? = nil
    @State private var searchText: String = ""

    public init(
        theme: ThemeManager,
        initialMode: SHVehicleMode? = nil,
        onSelect: @escaping (SHVehicleCatalogEntry) -> Void
    ) {
        self.theme = theme
        self.initialMode = initialMode
        self.onSelect = onSelect
        self._selectedModeFilter = State(initialValue: initialMode)
    }

    private var availableBrands: [String] {
        SHVehicleCatalogDatabase.brands(for: selectedModeFilter)
    }

    private var filteredEntries: [SHVehicleCatalogEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return SHVehicleCatalogDatabase.allEntries.filter { entry in
            if let m = selectedModeFilter, entry.vehicleMode != m { return false }
            if let b = selectedBrandFilter, entry.brand != b { return false }
            if q.isEmpty { return true }
            return entry.brand.lowercased().contains(q)
                || entry.model.lowercased().contains(q)
                || entry.displayFullName.lowercased().contains(q)
        }
    }

    private var groupedByBrand: [(brand: String, entries: [SHVehicleCatalogEntry])] {
        var order: [String] = []
        var map: [String: [SHVehicleCatalogEntry]] = [:]
        for e in filteredEntries {
            if map[e.brand] == nil { order.append(e.brand) }
            map[e.brand, default: []].append(e)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                // Search bar
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(
                        theme.tr("搜尋廠牌或車型（例如：CBR500R、RAV4、JET SL）", "Search brand or model (e.g. CBR500R, RAV4)", "メーカー・車種を検索"),
                        text: $searchText
                    )
                    .autocorrectionDisabled()
                    .writingToolsBehavior(.disabled)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal)

                // Vehicle mode filter chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        modeChip(title: theme.tr("全部車種", "All", "すべて"), mode: nil)
                        ForEach(SHVehicleMode.allCases) { m in
                            modeChip(title: m.localizedName(theme.appLanguage), mode: m)
                        }
                    }
                    .padding(.horizontal)
                }

                // Brand quick-filter strip
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        brandChip(title: theme.tr("全部廠牌", "All Brands", "全メーカー"), brand: nil)
                        ForEach(availableBrands, id: \.self) { b in
                            brandChip(title: b, brand: b)
                        }
                    }
                    .padding(.horizontal)
                }

                List {
                    if groupedByBrand.isEmpty {
                        ContentUnavailableView(
                            theme.tr("找不到相符車型", "No Matching Models", "該当車種なし"),
                            systemImage: "car.fill",
                            description: Text(theme.tr("可改輸入其他關鍵字，或返回手動填寫車輛資料。", "Try another keyword or enter specs manually."))
                        )
                    } else {
                        ForEach(groupedByBrand, id: \.brand) { group in
                            Section(group.brand) {
                                ForEach(group.entries) { entry in
                                    Button {
                                        onSelect(entry)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: entry.vehicleMode.sfSymbolName)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(theme.routeGlowColor)
                                                .frame(width: 30, height: 30)
                                                .background(theme.routeGlowColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 6) {
                                                    Text(entry.model)
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(.primary)
                                                    if entry.powertrain != .gasoline {
                                                        Text(entry.powertrain.localizedName(theme.appLanguage))
                                                            .font(.system(size: 10, weight: .bold))
                                                            .padding(.horizontal, 6)
                                                            .padding(.vertical, 2)
                                                            .background(
                                                                (entry.powertrain == .electric ? Color.green : Color.teal).opacity(0.16),
                                                                in: Capsule()
                                                            )
                                                            .foregroundStyle(entry.powertrain == .electric ? Color.green : Color.teal)
                                                    }
                                                }
                                                Text(entry.specSummaryLine)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Image(systemName: "arrow.down.circle.fill")
                                                .foregroundStyle(Color.blue)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .padding(.top, 8)
            .navigationTitle(theme.tr("選擇廠牌與車型", "Select Brand & Model", "メーカー・車種選択"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(theme.tr("關閉", "Close", "閉じる")) { dismiss() }
                }
            }
        }
    }

    private func modeChip(title: String, mode: SHVehicleMode?) -> some View {
        let active = (selectedModeFilter == mode)
        return Button {
            selectedModeFilter = mode
            if let b = selectedBrandFilter, !SHVehicleCatalogDatabase.brands(for: mode).contains(b) {
                selectedBrandFilter = nil
            }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.blue : Color.secondary.opacity(0.14), in: Capsule())
                .foregroundStyle(active ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func brandChip(title: String, brand: String?) -> some View {
        let active = (selectedBrandFilter == brand)
        return Button {
            selectedBrandFilter = brand
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? theme.routeGlowColor.opacity(0.24) : Color.secondary.opacity(0.10), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(active ? theme.routeGlowColor : Color.clear, lineWidth: 1)
                )
                .foregroundStyle(active ? theme.routeGlowColor : Color.secondary)
        }
        .buttonStyle(.plain)
    }
}
