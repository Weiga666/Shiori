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

/// Curated offline Taiwan Vehicle Specification Database (320+ popular Cars, Big Bikes, Scooters, EVs & Trucks).
/// Stored as compact static pipe-delimited tables for instant Swift compile times and zero network dependency.
public enum SHVehicleCatalogDatabase {
    public static let allEntries: [SHVehicleCatalogEntry] = parseCatalog()

    public static func brands(for mode: SHVehicleMode?) -> [String] {
        let filtered = mode == nil ? allEntries : allEntries.filter { $0.vehicleMode == mode }
        var seen = Set<String>()
        var out: [String] = []
        for e in filtered where seen.insert(e.brand).inserted {
            out.append(e.brand)
        }
        return out
    }

    // Format per line:
    // brand|model|mode(B/S/C)|pwr(G/H/E)|cc|tankL|batKwh|eff|heightM|weightT|oilKm|secType(chain/belt/gear/tire/shaft/truck)|secKm|majKm
    private static func parseCatalog() -> [SHVehicleCatalogEntry] {
        let combined = [bigBikeTable, scooterTable, carTable].joined(separator: "\n")
        var out: [SHVehicleCatalogEntry] = []
        out.reserveCapacity(360)

        for rawLine in combined.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let f = line.split(separator: "|", omittingEmptySubsequences: false)
            guard f.count >= 14 else { continue }

            let mode: SHVehicleMode = {
                switch f[2] {
                case "B": return .bigBike
                case "S": return .scooter
                default: return .car
                }
            }()
            let pwr: SHVehiclePowertrain = {
                switch f[3] {
                case "H": return .hybrid
                case "E": return .electric
                default: return .gasoline
                }
            }()
            let secTitle: String = {
                switch f[11] {
                case "chain": return "鏈條清潔與張力調整"
                case "belt": return "傳動皮帶與普利珠檢查"
                case "gear": return "齒輪油更換"
                case "shaft": return "軸傳動油與胎壓檢查"
                case "evsc": return "皮帶／鏈條與胎壓健檢"
                case "hyb": return "輪胎對調與大電池濾網清潔"
                case "truck": return "輪胎、煞車與限高限重健檢"
                default: return "輪胎對調與胎壓檢查"
                }
            }()

            out.append(SHVehicleCatalogEntry(
                brand: String(f[0]),
                model: String(f[1]),
                vehicleMode: mode,
                powertrain: pwr,
                displacementCC: Int(f[4]) ?? 0,
                fuelTankLiters: Double(f[5]) ?? 0,
                batteryKwh: Double(f[6]) ?? 0,
                officialEfficiency: Double(f[7]) ?? 0,
                heightMeters: Double(f[8]) ?? 1.5,
                weightTons: Double(f[9]) ?? 1.5,
                oilChangeKm: Double(f[10]) ?? 5000,
                secondaryServiceTitle: secTitle,
                secondaryServiceKm: Double(f[12]) ?? 10000,
                majorServiceKm: Double(f[13]) ?? 20000
            ))
        }
        return out
    }

    // MARK: - 1. 大型重機（黃牌 / 紅牌）

    private static let bigBikeTable = """
    Honda|CB300R|B|G|286|10.1|0|33.2|1.36|0.144|4000|chain|1000|12000
    Honda|CB350 / H'ness|B|G|348|15.0|0|35.0|1.38|0.181|4000|chain|1000|12000
    Honda|CB350 RS|B|G|348|15.0|0|34.8|1.38|0.179|4000|chain|1000|12000
    Honda|Rebel 300|B|G|286|11.2|0|32.0|1.32|0.170|4000|chain|1000|12000
    Honda|Forza 350|B|G|330|11.7|0|29.4|1.48|0.186|4000|belt|12000|12000
    Honda|ADV 350|B|G|330|11.7|0|29.0|1.48|0.186|4000|belt|12000|12000
    Honda|CBR500R|B|G|471|17.1|0|28.5|1.35|0.192|5000|chain|1000|12000
    Honda|CB500F / Hornet|B|G|471|17.1|0|28.6|1.37|0.188|5000|chain|1000|12000
    Honda|NX500 / CB500X|B|G|471|17.7|0|27.8|1.48|0.196|5000|chain|1000|12000
    Honda|CL500|B|G|471|12.0|0|27.5|1.38|0.192|5000|chain|1000|12000
    Honda|Rebel 500|B|G|471|11.2|0|27.9|1.32|0.191|5000|chain|1000|12000
    Honda|CBR600RR|B|G|599|18.0|0|17.5|1.33|0.193|3000|chain|1000|12000
    Honda|CB650R|B|G|649|15.4|0|20.4|1.38|0.205|5000|chain|1000|12000
    Honda|CBR650R|B|G|649|15.4|0|20.8|1.36|0.209|5000|chain|1000|12000
    Honda|CB750 Hornet|B|G|755|15.2|0|23.0|1.38|0.190|5000|chain|1000|12000
    Honda|XL750 Transalp|B|G|755|16.9|0|22.5|1.52|0.208|5000|chain|1000|12000
    Honda|NC750X|B|G|745|14.1|0|28.5|1.46|0.224|6000|chain|1000|12000
    Honda|X-ADV 750|B|G|745|13.2|0|27.6|1.50|0.236|6000|chain|1000|12000
    Honda|Forza 750|B|G|745|13.2|0|27.8|1.48|0.235|6000|chain|1000|12000
    Honda|CB1000 Hornet / SP|B|G|999|17.0|0|17.0|1.38|0.211|5000|chain|1000|12000
    Honda|CBR1000RR-R|B|G|999|16.1|0|15.8|1.32|0.201|3000|chain|1000|10000
    Honda|Rebel 1100|B|G|1084|13.6|0|19.5|1.35|0.233|6000|chain|1000|12000
    Honda|CRF1100L Africa Twin|B|G|1084|24.8|0|20.4|1.56|0.240|6000|chain|1000|12000
    Honda|NT1100|B|G|1084|20.4|0|20.0|1.52|0.248|6000|chain|1000|12000
    Honda|Gold Wing Tour|B|G|1833|21.1|0|17.8|1.56|0.390|6000|shaft|10000|16000
    Yamaha|YZF-R3|B|G|321|14.0|0|26.8|1.34|0.170|3000|chain|1000|10000
    Yamaha|MT-03|B|G|321|14.0|0|26.5|1.36|0.168|3000|chain|1000|10000
    Yamaha|XMAX 300|B|G|292|13.2|0|31.2|1.46|0.181|3000|belt|15000|15000
    Yamaha|Tricity 300 三輪|B|G|292|13.0|0|27.5|1.48|0.239|3000|belt|15000|15000
    Yamaha|TMAX 560|B|G|562|15.0|0|20.8|1.46|0.220|4000|belt|15000|20000
    Yamaha|MT-07|B|G|689|14.0|0|23.4|1.38|0.184|4000|chain|1000|10000
    Yamaha|YZF-R7|B|G|689|13.0|0|23.6|1.34|0.188|4000|chain|1000|10000
    Yamaha|XSR700|B|G|689|14.0|0|23.2|1.38|0.188|4000|chain|1000|10000
    Yamaha|Ténéré 700|B|G|689|16.0|0|23.0|1.52|0.205|4000|chain|1000|10000
    Yamaha|MT-09 / SP|B|G|890|14.0|0|20.0|1.40|0.193|4000|chain|1000|10000
    Yamaha|YZF-R9|B|G|890|14.0|0|20.0|1.35|0.195|4000|chain|1000|10000
    Yamaha|XSR900 / GP|B|G|890|14.0|0|20.0|1.38|0.193|4000|chain|1000|10000
    Yamaha|Tracer 9 GT+|B|G|890|18.7|0|19.6|1.50|0.223|4000|chain|1000|10000
    Yamaha|MT-10 / SP|B|G|998|17.0|0|14.7|1.40|0.212|3000|chain|1000|10000
    Yamaha|YZF-R1 / R1M|B|G|998|17.0|0|14.5|1.34|0.201|3000|chain|1000|10000
    Kawasaki|Ninja 400|B|G|399|14.0|0|26.8|1.35|0.168|4000|chain|1000|12000
    Kawasaki|Ninja 500|B|G|451|14.0|0|26.2|1.35|0.171|4000|chain|1000|12000
    Kawasaki|Z400 / Z500|B|G|451|14.0|0|26.4|1.36|0.167|4000|chain|1000|12000
    Kawasaki|Eliminator 500|B|G|451|13.0|0|26.5|1.32|0.176|4000|chain|1000|12000
    Kawasaki|Ninja ZX-4R / ZX-4RR|B|G|399|15.0|0|20.5|1.34|0.189|3000|chain|1000|10000
    Kawasaki|Ninja 650|B|G|649|15.0|0|22.5|1.36|0.193|4000|chain|1000|12000
    Kawasaki|Z650 / Z650RS|B|G|649|12.0|0|22.8|1.37|0.187|4000|chain|1000|12000
    Kawasaki|Vulcan S 650|B|G|649|14.0|0|22.0|1.32|0.229|4000|chain|1000|12000
    Kawasaki|Versys 650|B|G|649|21.0|0|21.8|1.50|0.219|4000|chain|1000|12000
    Kawasaki|Ninja ZX-6R|B|G|636|17.0|0|17.2|1.34|0.198|3000|chain|1000|10000
    Kawasaki|W800|B|G|773|15.0|0|21.0|1.38|0.226|4000|chain|1000|12000
    Kawasaki|Z900|B|G|948|17.0|0|17.8|1.38|0.212|4000|chain|1000|12000
    Kawasaki|Z900RS / Cafe|B|G|948|17.0|0|17.5|1.38|0.215|4000|chain|1000|12000
    Kawasaki|Ninja 1000SX / 1100SX|B|G|1043|19.0|0|17.2|1.42|0.235|4000|chain|1000|12000
    Kawasaki|Ninja ZX-10R|B|G|998|17.0|0|15.2|1.34|0.207|3000|chain|1000|10000
    Kawasaki|Z H2 / Ninja H2 SX|B|G|998|19.0|0|14.8|1.40|0.240|3000|chain|1000|12000
    Suzuki|Burgman 400|B|G|400|13.5|0|25.0|1.48|0.218|4000|belt|15000|15000
    Suzuki|DR-Z4S / DR-Z4SM|B|G|398|8.7|0|28.0|1.50|0.151|3000|chain|1000|10000
    Suzuki|SV650 / SV650X|B|G|645|14.5|0|24.4|1.36|0.198|4000|chain|1000|12000
    Suzuki|V-Strom 650 / XT|B|G|645|20.0|0|24.0|1.52|0.216|4000|chain|1000|12000
    Suzuki|GSX-8S|B|G|776|14.0|0|23.8|1.38|0.202|4000|chain|1000|12000
    Suzuki|GSX-8R|B|G|776|14.0|0|23.8|1.36|0.205|4000|chain|1000|12000
    Suzuki|V-Strom 800 / DE|B|G|776|20.0|0|22.8|1.52|0.223|4000|chain|1000|12000
    Suzuki|GSX-S1000 / GT / GX|B|G|999|19.0|0|16.5|1.40|0.226|4000|chain|1000|12000
    Suzuki|Katana|B|G|999|12.0|0|16.5|1.38|0.215|4000|chain|1000|12000
    Suzuki|GSX-R1000R|B|G|999|16.0|0|15.8|1.34|0.203|3000|chain|1000|10000
    Suzuki|V-Strom 1050 / DE|B|G|1037|20.0|0|19.2|1.54|0.242|4000|chain|1000|12000
    Suzuki|Hayabusa 隼|B|G|1340|20.0|0|14.9|1.36|0.264|3000|chain|1000|12000
    SYM 三陽|Joymax Z+ 300|B|G|278|12.0|0|28.4|1.46|0.185|3000|belt|12000|12000
    SYM 三陽|Cruisym α 300|B|G|278|12.0|0|28.0|1.48|0.194|3000|belt|12000|12000
    SYM 三陽|ADXTG 400|B|G|399|13.0|0|24.0|1.50|0.213|3000|chain|1000|12000
    SYM 三陽|Maxsym 400 GT|B|G|399|13.0|0|25.1|1.48|0.215|3000|belt|15000|15000
    SYM 三陽|Maxsym TL 508|B|G|508|12.5|0|20.4|1.46|0.227|3000|chain|1000|12000
    SYM 三陽|TTLBT 508|B|G|508|16.0|0|20.0|1.50|0.254|3000|chain|1000|12000
    Kymco 光陽|GDink CT300|B|G|276|10.5|0|27.6|1.45|0.198|2500|belt|12000|12000
    Kymco 光陽|X-Town ST 250 / 350|B|G|321|12.5|0|27.0|1.46|0.192|3000|belt|12000|12000
    Kymco 光陽|DTX 360|B|G|321|12.5|0|26.8|1.48|0.194|3000|belt|12000|12000
    Kymco 光陽|Xciting VS 400|B|G|400|12.5|0|23.6|1.48|0.213|3000|belt|15000|15000
    Kymco 光陽|CV3 550 三輪|B|G|550|15.5|0|18.6|1.52|0.282|3000|belt|15000|15000
    Kymco 光陽|AK 550 Premium|B|G|550|14.5|0|19.8|1.48|0.238|3000|belt|10000|15000
    BMW Motorrad|G 310 R / GS|B|G|313|11.0|0|30.0|1.42|0.170|5000|chain|1000|10000
    BMW Motorrad|C 400 X / GT|B|G|350|12.8|0|28.5|1.48|0.214|5000|belt|15000|20000
    BMW Motorrad|CE 04 電動重機|B|E|0|0|8.9|14.6|1.46|0.231|0|evsc|10000|20000
    BMW Motorrad|F 900 R / XR|B|G|895|15.5|0|21.5|1.44|0.219|5000|chain|1000|10000
    BMW Motorrad|F 800 / 900 GS|B|G|895|14.5|0|22.0|1.54|0.219|5000|chain|1000|10000
    BMW Motorrad|R nineT / R 12|B|G|1170|17.0|0|19.5|1.38|0.221|5000|shaft|10000|20000
    BMW Motorrad|S 1000 R / XR|B|G|999|20.0|0|16.2|1.46|0.226|5000|chain|1000|10000
    BMW Motorrad|S 1000 RR|B|G|999|16.5|0|15.6|1.34|0.197|4000|chain|1000|10000
    BMW Motorrad|R 1250 GS / Adventure|B|G|1254|20.0|0|21.0|1.56|0.249|5000|shaft|10000|20000
    BMW Motorrad|R 1300 GS|B|G|1300|19.0|0|20.8|1.56|0.237|5000|shaft|10000|20000
    BMW Motorrad|R 18|B|G|1802|16.0|0|17.8|1.36|0.345|5000|shaft|10000|20000
    Ducati|Scrambler Icon 800|B|G|803|13.5|0|19.2|1.38|0.185|5000|chain|1000|12000
    Ducati|Hypermotard 698 / 950|B|G|937|14.5|0|18.8|1.46|0.200|5000|chain|1000|15000
    Ducati|Monster|B|G|937|14.0|0|19.2|1.36|0.188|5000|chain|1000|15000
    Ducati|SuperSport 950|B|G|937|16.0|0|18.0|1.36|0.210|5000|chain|1000|15000
    Ducati|Panigale V2|B|G|955|17.0|0|16.5|1.34|0.200|4000|chain|1000|12000
    Ducati|Streetfighter V2 / V4|B|G|1103|16.0|0|14.5|1.36|0.201|4000|chain|1000|12000
    Ducati|Panigale V4|B|G|1103|17.0|0|13.8|1.32|0.198|4000|chain|1000|12000
    Ducati|Multistrada V4|B|G|1158|22.0|0|15.4|1.56|0.240|6000|chain|1000|15000
    Ducati|Diavel V4|B|G|1158|20.0|0|15.6|1.36|0.236|6000|chain|1000|15000
    Triumph|Speed 400|B|G|398|13.0|0|28.5|1.38|0.170|5000|chain|1000|16000
    Triumph|Scrambler 400 X|B|G|398|13.0|0|28.0|1.42|0.179|5000|chain|1000|16000
    Triumph|Trident 660|B|G|660|14.0|0|21.3|1.36|0.189|5000|chain|1000|16000
    Triumph|Tiger Sport 660|B|G|660|17.2|0|21.8|1.50|0.206|5000|chain|1000|16000
    Triumph|Daytona 660|B|G|660|14.0|0|20.5|1.35|0.201|5000|chain|1000|16000
    Triumph|Street Triple 765 R / RS|B|G|765|15.0|0|19.2|1.36|0.188|5000|chain|1000|10000
    Triumph|Bonneville T100 / T120|B|G|1200|14.5|0|21.0|1.38|0.236|5000|chain|1000|16000
    Triumph|Speed Twin 900 / 1200|B|G|1200|14.5|0|19.8|1.38|0.216|5000|chain|1000|16000
    Triumph|Tiger 900 / 1200|B|G|888|20.0|0|19.5|1.54|0.222|5000|chain|1000|16000
    KTM|390 Duke|B|G|399|15.0|0|28.0|1.38|0.165|3500|chain|1000|10000
    KTM|RC 390|B|G|399|13.7|0|28.5|1.35|0.172|3500|chain|1000|10000
    KTM|390 Adventure|B|G|399|14.5|0|27.5|1.50|0.177|3500|chain|1000|10000
    KTM|790 / 890 Duke|B|G|889|14.0|0|21.0|1.38|0.189|4000|chain|1000|15000
    KTM|890 Adventure|B|G|889|20.0|0|21.5|1.54|0.215|4000|chain|1000|15000
    KTM|1290 / 1390 Super Duke R|B|G|1350|17.5|0|15.5|1.38|0.212|4000|chain|1000|15000
    Husqvarna|Svartpilen / Vitpilen 401|B|G|399|13.0|0|28.0|1.38|0.159|3500|chain|1000|10000
    Aprilia|RS 457 / Tuono 457|B|G|457|13.0|0|24.4|1.34|0.175|4000|chain|1000|10000
    Aprilia|RS 660 / Tuono 660|B|G|659|15.0|0|20.4|1.34|0.183|4000|chain|1000|10000
    Aprilia|Tuareg 660|B|G|659|18.0|0|21.0|1.54|0.204|4000|chain|1000|10000
    Aprilia|RSV4 / Tuono V4|B|G|1099|17.9|0|13.6|1.34|0.202|3500|chain|1000|10000
    Moto Guzzi|V7 Stone / Special|B|G|853|21.0|0|20.4|1.38|0.218|5000|shaft|10000|10000
    Harley-Davidson|Nightster 975|B|G|975|11.7|0|19.2|1.32|0.221|5000|belt|16000|16000
    Harley-Davidson|Sportster S 1250|B|G|1252|11.8|0|19.0|1.32|0.228|5000|belt|16000|16000
    Harley-Davidson|Fat Boy / Breakout 117|B|G|1923|18.9|0|16.5|1.35|0.310|5000|belt|16000|16000
    Harley-Davidson|Street Glide / Road Glide|B|G|1923|22.7|0|16.0|1.48|0.375|5000|belt|16000|16000
    Indian|Scout / Chief|B|G|1250|13.0|0|18.5|1.34|0.252|5000|belt|16000|16000
    Vespa|GTS 300 Super / Tech|B|G|278|8.5|0|29.0|1.40|0.160|3000|belt|10000|10000
    Royal Enfield|Classic 350 / Meteor 350|B|G|349|13.0|0|35.0|1.38|0.195|4000|chain|1000|10000
    Royal Enfield|Interceptor 650 / GT 650|B|G|648|13.7|0|24.0|1.38|0.218|5000|chain|1000|10000
    CFMoto 春風|450SR / 450NK|B|G|449|14.0|0|25.5|1.35|0.168|3500|chain|1000|10000
    CFMoto 春風|450MT|B|G|449|17.5|0|25.0|1.50|0.185|3500|chain|1000|10000
    Aeon 宏佳騰|STR 300|B|G|278|10.0|0|28.5|1.44|0.148|2000|belt|12000|12000
    """

    // MARK: - 2. 白牌機車（速克達 / 輕檔車 / 電動機車）

    private static let scooterTable = """
    SYM 三陽|全新迪爵 125|S|G|125|6.3|0|63.9|1.24|0.102|1000|gear|2000|5000
    SYM 三陽|新迪爵 125|S|G|125|5.5|0|59.7|1.24|0.111|1000|gear|2000|5000
    SYM 三陽|活力 125|S|G|125|5.5|0|59.1|1.22|0.104|1000|gear|2000|5000
    SYM 三陽|Woo 115|S|G|115|5.5|0|56.4|1.20|0.099|1000|gear|2000|5000
    SYM 三陽|CLBCU 125 蜂鳥|S|G|125|6.5|0|60.9|1.22|0.094|1000|gear|2000|5000
    SYM 三陽|Fiddle LT 115|S|G|115|5.5|0|55.8|1.22|0.099|1000|gear|2000|5000
    SYM 三陽|Fiddle 125 / DX 150|S|G|125|6.2|0|57.7|1.24|0.116|1000|gear|2000|5000
    SYM 三陽|Z1 attila 125|S|G|125|5.7|0|53.2|1.24|0.109|1000|gear|2000|5000
    SYM 三陽|JET SR 125|S|G|125|6.8|0|45.8|1.25|0.124|1000|gear|2000|5000
    SYM 三陽|JET SL 125|S|G|125|6.8|0|47.3|1.25|0.127|1000|gear|2000|5000
    SYM 三陽|JET SL+ 158|S|G|158|6.8|0|43.8|1.25|0.127|1000|gear|2000|5000
    SYM 三陽|MMBCU 158 曼巴|S|G|158|7.4|0|43.5|1.30|0.136|1000|gear|2000|5000
    SYM 三陽|DRGBT 158（一代 / 二代）|S|G|158|7.4|0|43.8|1.28|0.137|1000|gear|2000|5000
    SYM 三陽|KRNBT 125|S|G|125|6.0|0|47.5|1.26|0.118|1000|gear|2000|5000
    SYM 三陽|4MICA 125 / 150|S|G|150|6.8|0|45.0|1.26|0.125|1000|gear|2000|5000
    SYM 三陽|金發財 125 / 150|S|G|150|6.5|0|46.0|1.26|0.122|1000|gear|2000|5000
    SYM 三陽|野狼 125 / 傳奇|S|G|125|9.3|0|51.0|1.28|0.122|1000|chain|1000|5000
    SYM 三陽|NH-T 200|S|G|183|11.0|0|38.0|1.42|0.150|2000|chain|1000|6000
    Kymco 光陽|GP 125|S|G|125|5.5|0|52.8|1.22|0.112|1000|gear|2000|5000
    Kymco 光陽|新豪邁 125|S|G|125|6.5|0|61.5|1.22|0.108|1000|gear|2000|5000
    Kymco 光陽|大地名流 125 / 150|S|G|125|6.5|0|61.3|1.24|0.109|1000|gear|2000|5000
    Kymco 光陽|Many 110 / 125|S|G|125|5.5|0|54.0|1.22|0.103|1000|gear|2000|5000
    Kymco 光陽|Yogurt 優格 125|S|G|125|5.7|0|61.4|1.22|0.108|1000|gear|2000|5000
    Kymco 光陽|Like 125 / 150|S|G|125|6.8|0|52.0|1.24|0.115|1000|gear|2000|5000
    Kymco 光陽|RTS 125 / 135|S|G|134|7.0|0|47.4|1.26|0.124|1000|gear|2000|5000
    Kymco 光陽|RTS R 165|S|G|165|7.0|0|43.2|1.26|0.125|1000|gear|2000|5000
    Kymco 光陽|RCS Moto 125 / 150|S|G|150|6.0|0|41.2|1.26|0.126|1000|gear|2000|5000
    Kymco 光陽|Racing S 125 / 150|S|G|150|5.7|0|39.5|1.26|0.128|1000|gear|2000|5000
    Kymco 光陽|KRV 180（皮帶 / 鏈條）|S|G|175|7.2|0|35.1|1.30|0.143|1000|gear|2000|6000
    Kymco 光陽|RomaGT 180|S|G|175|7.2|0|35.5|1.32|0.145|1000|gear|2000|6000
    Kymco 光陽|Dollar 大樂 125 / 150|S|G|150|8.0|0|44.8|1.26|0.128|1000|gear|2000|5000
    Kymco 光陽|Ionex i-One / Air|S|E|0|0|1.7|38.0|1.22|0.088|0|evsc|3000|6000
    Kymco 光陽|Ionex S6 / S7 / S7R|S|E|0|0|3.4|34.0|1.25|0.120|0|evsc|3000|6000
    Yamaha|勁豪 125 Axis Z|S|G|125|5.5|0|56.6|1.24|0.095|1000|gear|2000|5000
    Yamaha|Jog 125|S|G|125|4.0|0|57.6|1.20|0.095|1000|gear|2000|5000
    Yamaha|RS NEO 125|S|G|125|4.0|0|55.8|1.22|0.093|1000|gear|2000|5000
    Yamaha|Limi 125|S|G|125|4.0|0|58.1|1.22|0.097|1000|gear|2000|5000
    Yamaha|Vinoora 125|S|G|125|4.0|0|54.6|1.22|0.094|1000|gear|2000|5000
    Yamaha|勁戰五代 / 六代 Cygnus Gryphus|S|G|125|6.1|0|48.9|1.26|0.125|1000|gear|2000|5000
    Yamaha|BWS 125|S|G|125|6.1|0|47.5|1.28|0.127|1000|gear|2000|5000
    Yamaha|Force 155 / Force 2.0|S|G|155|6.1|0|44.9|1.28|0.130|1000|gear|2000|5000
    Yamaha|Augur 155|S|G|155|6.1|0|43.9|1.28|0.132|1000|gear|2000|5000
    Yamaha|SMAX 155|S|G|155|7.4|0|41.5|1.30|0.148|1000|gear|2000|5000
    Yamaha|NMAX 155|S|G|155|7.1|0|45.2|1.32|0.131|1000|gear|2000|5000
    Yamaha|YZF-R15 V4 / R15M|S|G|155|11.0|0|45.0|1.30|0.141|2000|chain|1000|6000
    Yamaha|MT-15|S|G|155|10.0|0|46.0|1.32|0.138|2000|chain|1000|6000
    Yamaha|XSR155|S|G|155|10.4|0|46.0|1.32|0.134|2000|chain|1000|6000
    Yamaha|EMF / EC-05 電動機車|S|E|0|0|3.4|33.0|1.24|0.114|0|evsc|3000|6000
    Gogoro|JEGO|S|E|0|0|1.7|40.0|1.20|0.077|0|evsc|3000|6000
    Gogoro|VIVA|S|E|0|0|1.7|38.0|1.20|0.080|0|evsc|3000|6000
    Gogoro|VIVA MIX|S|E|0|0|3.4|36.0|1.24|0.112|0|evsc|3000|6000
    Gogoro|VIVA XL|S|E|0|0|3.4|35.0|1.25|0.114|0|evsc|3000|6000
    Gogoro|Delight|S|E|0|0|3.4|35.0|1.24|0.117|0|evsc|3000|6000
    Gogoro|CrossOver|S|E|0|0|3.4|33.0|1.28|0.126|0|evsc|3000|6000
    Gogoro|SuperSport / S2|S|E|0|0|3.4|33.5|1.26|0.123|0|evsc|3000|6000
    Gogoro|Pulse|S|E|0|0|3.4|32.0|1.26|0.135|0|evsc|3000|6000
    Suzuki|Sui 125|S|G|124|5.5|0|51.7|1.24|0.113|1000|gear|2000|5000
    Suzuki|Saluto 125|S|G|124|5.5|0|51.7|1.24|0.114|1000|gear|2000|5000
    Suzuki|Swish 125|S|G|124|5.5|0|51.1|1.24|0.114|1000|gear|2000|5000
    Suzuki|NEX G2 125|S|G|124|5.5|0|49.5|1.24|0.114|1000|gear|2000|5000
    Suzuki|GSX-R150 / S150|S|G|147|11.0|0|45.0|1.30|0.136|2000|chain|1000|6000
    Suzuki|Gixxer 250 / SF250|S|G|249|12.0|0|38.5|1.32|0.161|2000|chain|1000|6000
    Suzuki|V-Strom 250SX|S|G|249|12.0|0|37.0|1.44|0.167|2000|chain|1000|6000
    Honda|MSX Grom 125|S|G|124|6.0|0|63.0|1.26|0.103|2000|chain|1000|6000
    Honda|Monkey 125|S|G|124|5.6|0|65.0|1.26|0.104|2000|chain|1000|6000
    Honda|Dax 125|S|G|124|3.8|0|65.0|1.26|0.107|2000|chain|1000|6000
    Honda|Super Cub C125|S|G|124|3.7|0|66.0|1.26|0.110|2000|chain|1000|6000
    Honda|CT125 Hunter Cub|S|G|124|5.3|0|63.0|1.30|0.118|2000|chain|1000|6000
    Honda|CB150R / CBR150R|S|G|149|8.5|0|42.0|1.30|0.125|2000|chain|1000|6000
    Honda|PCX 160 / ADV 160|S|G|157|8.1|0|45.0|1.34|0.133|2000|gear|4000|8000
    PGO|TIG 170|S|G|170|8.0|0|40.5|1.26|0.135|1000|gear|2000|5000
    PGO|J-Bubu 115 / 125|S|G|125|5.5|0|48.0|1.22|0.103|1000|gear|2000|5000
    PGO|Spring 125|S|G|125|5.5|0|46.0|1.22|0.106|1000|gear|2000|5000
    PGO|Ur1 電動機車|S|E|0|0|3.4|35.0|1.24|0.121|0|evsc|3000|6000
    Aeon 宏佳騰|STR 250（白牌）|S|G|245|10.0|0|31.0|1.42|0.148|2000|belt|12000|12000
    Aeon 宏佳騰|Brera X 250|S|G|249|13.5|0|30.5|1.44|0.159|2000|belt|12000|12000
    Aeon 宏佳騰|Ai-1 Sport / More|S|E|0|0|3.4|34.0|1.24|0.121|0|evsc|3000|6000
    Vespa|LX 125|S|G|125|7.0|0|43.0|1.26|0.120|2000|gear|4000|8000
    Vespa|Primavera 125 / 150|S|G|155|8.0|0|41.0|1.28|0.130|2000|gear|4000|8000
    Vespa|Sprint 150|S|G|155|8.0|0|41.0|1.28|0.131|2000|gear|4000|8000
    """

    // MARK: - 3. 汽車（房車 / SUV / MPV / 電動車 / 跑車 / 商用貨車）

    private static let carTable = """
    Toyota|Vios|C|G|1496|42.0|0|17.3|1.48|1.09|10000|tire|10000|20000
    Toyota|Yaris|C|G|1496|42.0|0|16.4|1.50|1.11|10000|tire|10000|20000
    Toyota|Yaris Cross|C|G|1496|42.0|0|17.5|1.62|1.14|10000|tire|10000|20000
    Toyota|Corolla Altis 汽油|C|G|1798|50.0|0|14.9|1.44|1.32|10000|tire|10000|20000
    Toyota|Corolla Altis Hybrid|C|H|1798|43.0|0|25.3|1.44|1.37|10000|hyb|10000|20000
    Toyota|Corolla Sport|C|G|1987|50.0|0|16.2|1.44|1.40|10000|tire|10000|20000
    Toyota|Corolla Cross 汽油|C|G|1798|47.0|0|14.3|1.62|1.38|10000|tire|10000|20000
    Toyota|Corolla Cross Hybrid|C|H|1798|36.0|0|23.5|1.62|1.43|10000|hyb|10000|20000
    Toyota|RAV4 2.0 汽油|C|G|1987|55.0|0|15.3|1.69|1.56|10000|tire|10000|20000
    Toyota|RAV4 2.5 Hybrid|C|H|2487|55.0|0|22.6|1.69|1.68|10000|hyb|10000|20000
    Toyota|Camry 2.0 汽油|C|G|1987|60.0|0|16.3|1.45|1.54|10000|tire|10000|20000
    Toyota|Camry 2.5 Hybrid|C|H|2487|50.0|0|25.3|1.45|1.64|10000|hyb|10000|20000
    Toyota|Prius PHEV|C|H|1987|40.0|13.6|32.0|1.43|1.58|10000|hyb|10000|20000
    Toyota|Crown 皇家 / 貴族版|C|H|2487|55.0|0|22.4|1.54|1.78|10000|hyb|10000|20000
    Toyota|Sienna Hybrid|C|H|2487|68.0|0|18.7|1.78|2.13|10000|hyb|10000|20000
    Toyota|Alphard Hybrid|C|H|2487|60.0|0|15.5|1.95|2.31|10000|hyb|10000|20000
    Toyota|bZ4X 電動車|C|E|0|0|71.4|6.8|1.65|1.92|0|tire|10000|20000
    Toyota|GR86|C|G|2387|50.0|0|12.2|1.31|1.29|5000|tire|10000|20000
    Toyota|GR Yaris|C|G|1618|50.0|0|12.8|1.46|1.29|5000|tire|10000|20000
    Toyota|GR Supra|C|G|2998|52.0|0|12.5|1.30|1.54|5000|tire|10000|20000
    Toyota|Town Ace 廂型 / 貨卡|C|G|1496|43.0|0|15.2|1.92|1.32|5000|tire|10000|20000
    Toyota|Hiace / Granvia|C|G|2755|70.0|0|12.0|2.28|2.35|10000|tire|10000|20000
    Honda|Fit 汽油|C|G|1498|40.0|0|17.9|1.54|1.11|10000|tire|10000|20000
    Honda|Fit e:HEV|C|H|1498|40.0|0|26.9|1.54|1.21|10000|hyb|10000|20000
    Honda|HR-V|C|G|1498|40.0|0|17.0|1.59|1.28|10000|tire|10000|20000
    Honda|CR-V 1.5T|C|G|1498|57.0|0|15.0|1.68|1.59|10000|tire|10000|20000
    Honda|Civic e:HEV|C|H|1993|40.0|0|23.7|1.41|1.52|10000|hyb|10000|20000
    Honda|Civic Type R (FL5)|C|G|1996|47.0|0|11.5|1.41|1.43|5000|tire|10000|20000
    Honda|Odyssey|C|G|2356|55.0|0|12.9|1.70|1.88|10000|tire|10000|20000
    Lexus|LBX|C|H|1490|36.0|0|26.4|1.56|1.31|10000|hyb|10000|20000
    Lexus|UX 200 / UX 300h|C|H|1987|43.0|0|24.6|1.54|1.54|10000|hyb|10000|20000
    Lexus|NX 200|C|G|1987|55.0|0|15.8|1.66|1.62|10000|tire|10000|20000
    Lexus|NX 250 / NX 350|C|G|2393|55.0|0|13.0|1.66|1.82|10000|tire|10000|20000
    Lexus|NX 350h / 450h+|C|H|2487|55.0|0|19.7|1.66|1.79|10000|hyb|10000|20000
    Lexus|RX 350 / 350h / 500h|C|H|2487|65.0|0|18.2|1.70|2.02|10000|hyb|10000|20000
    Lexus|ES 200 / ES 300h|C|H|2487|50.0|0|21.3|1.45|1.70|10000|hyb|10000|20000
    Lexus|IS 300h|C|H|2494|66.0|0|18.0|1.44|1.68|10000|hyb|10000|20000
    Lexus|LM 350h / 500h|C|H|2487|60.0|0|16.2|1.95|2.35|10000|hyb|10000|20000
    Lexus|RZ 450e 電動車|C|E|0|0|71.4|5.9|1.64|2.10|0|tire|10000|20000
    Mazda|Mazda2|C|G|1496|44.0|0|17.9|1.50|1.09|10000|tire|10000|20000
    Mazda|Mazda3 5D / 4D|C|G|1998|51.0|0|15.4|1.44|1.38|10000|tire|10000|20000
    Mazda|CX-3|C|G|1998|48.0|0|15.4|1.54|1.28|10000|tire|10000|20000
    Mazda|CX-30|C|G|1998|51.0|0|15.0|1.54|1.45|10000|tire|10000|20000
    Mazda|CX-5|C|G|1998|56.0|0|14.3|1.68|1.56|10000|tire|10000|20000
    Mazda|CX-60 25S / 33T|C|G|2488|58.0|0|13.1|1.69|1.75|10000|tire|10000|20000
    Mazda|CX-90 33T AWD|C|H|3283|74.0|0|12.2|1.75|2.18|10000|tire|10000|20000
    Mazda|MX-5|C|G|1998|45.0|0|14.8|1.24|1.08|5000|tire|10000|20000
    Nissan|Sentra|C|G|1598|47.0|0|17.7|1.45|1.31|10000|tire|10000|20000
    Nissan|Kicks 1.6|C|G|1598|41.0|0|16.0|1.61|1.18|10000|tire|10000|20000
    Nissan|Kicks e-POWER|C|H|1198|41.0|0|22.0|1.61|1.36|10000|hyb|10000|20000
    Nissan|X-Trail 輕油電|C|H|1497|55.0|0|16.0|1.72|1.65|10000|tire|10000|20000
    Nissan|X-Trail e-POWER|C|H|1497|55.0|0|17.5|1.72|1.88|10000|hyb|10000|20000
    Nissan|Altima|C|G|1997|61.0|0|13.3|1.45|1.58|10000|tire|10000|20000
    Nissan|Ariya 電動車|C|E|0|0|91.0|6.0|1.66|2.12|0|tire|10000|20000
    Ford|Focus 5D / Wagon / Active|C|G|1497|52.0|0|16.7|1.47|1.38|10000|tire|10000|20000
    Ford|Focus ST|C|G|2261|52.0|0|12.0|1.46|1.51|5000|tire|10000|20000
    Ford|Kuga 1.5T / 2.0T|C|G|1497|54.0|0|15.9|1.68|1.54|10000|tire|10000|20000
    Ford|Mustang Mach-E|C|E|0|0|91.0|5.8|1.62|2.15|0|tire|10000|20000
    Ford|Mustang EcoBoost / GT|C|G|2261|60.0|0|10.5|1.39|1.72|5000|tire|10000|20000
    Ford|Tourneo Connect 旅玩家|C|G|1498|50.0|0|16.0|1.84|1.69|10000|tire|10000|20000
    Ford|Tourneo Custom 旅行家|C|G|1996|70.0|0|12.5|1.98|2.42|10000|tire|10000|20000
    Ford|Ranger 貨卡|C|G|1996|80.0|0|11.5|1.89|2.38|10000|tire|10000|20000
    Hyundai|Venue|C|G|1598|45.0|0|17.1|1.62|1.18|10000|tire|10000|20000
    Hyundai|Tucson L 汽油|C|G|1598|54.0|0|15.2|1.67|1.55|10000|tire|10000|20000
    Hyundai|Tucson L Turbo Hybrid|C|H|1598|52.0|0|21.1|1.67|1.68|10000|hyb|10000|20000
    Hyundai|Santa Fe Turbo Hybrid|C|H|1598|67.0|0|18.4|1.78|1.96|10000|hyb|10000|20000
    Hyundai|Custin 七人座|C|G|1497|58.0|0|15.0|1.74|1.72|10000|tire|10000|20000
    Hyundai|Staria 商旅|C|G|2199|75.0|0|14.0|1.99|2.38|10000|tire|10000|20000
    Hyundai|Kona Electric|C|E|0|0|48.6|7.1|1.58|1.65|0|tire|10000|20000
    Hyundai|Ioniq 5|C|E|0|0|77.4|6.4|1.61|2.02|0|tire|10000|20000
    Hyundai|Ioniq 6|C|E|0|0|77.4|7.3|1.50|1.99|0|tire|10000|20000
    Hyundai|Porter Pro 小霸王|C|G|2497|65.0|0|11.5|1.98|2.10|5000|truck|10000|20000
    Kia|Picanto|C|G|1197|35.0|0|18.3|1.49|0.98|10000|tire|10000|20000
    Kia|Stonic|C|H|998|45.0|0|19.9|1.52|1.24|10000|tire|10000|20000
    Kia|Ceed Sportswagon|C|H|1482|50.0|0|19.0|1.47|1.44|10000|tire|10000|20000
    Kia|Sportage|C|G|1598|54.0|0|13.8|1.66|1.61|10000|tire|10000|20000
    Kia|Sorento Turbo Hybrid / 柴油|C|H|1598|67.0|0|19.4|1.70|1.94|10000|hyb|10000|20000
    Kia|Carnival 七/八人座|C|G|2151|72.0|0|14.5|1.78|2.15|10000|tire|10000|20000
    Kia|EV6|C|E|0|0|77.4|6.7|1.55|1.98|0|tire|10000|20000
    Kia|EV9 七人座電動休旅|C|E|0|0|99.8|5.4|1.78|2.64|0|tire|10000|20000
    Tesla|Model 3 RWD (Highland)|C|E|0|0|60.0|7.4|1.44|1.76|0|tire|10000|20000
    Tesla|Model 3 Long Range / Perf|C|E|0|0|78.1|7.1|1.44|1.83|0|tire|10000|20000
    Tesla|Model Y RWD|C|E|0|0|60.0|6.7|1.62|1.91|0|tire|10000|20000
    Tesla|Model Y Long Range / Perf|C|E|0|0|78.1|6.4|1.62|1.98|0|tire|10000|20000
    Tesla|Model S / Plaid|C|E|0|0|100.0|6.2|1.45|2.16|0|tire|10000|20000
    Tesla|Model X / Plaid|C|E|0|0|100.0|5.5|1.68|2.45|0|tire|10000|20000
    Luxgen 納智捷|U6 NEO|C|G|1798|55.0|0|12.0|1.62|1.50|10000|tire|10000|20000
    Luxgen 納智捷|URX NEO|C|G|1798|55.0|0|11.9|1.76|1.63|10000|tire|10000|20000
    Luxgen 納智捷|n7 標準版|C|E|0|0|57.7|6.6|1.62|1.92|0|tire|10000|20000
    Luxgen 納智捷|n7 LR 長程版|C|E|0|0|82.7|6.4|1.62|2.08|0|tire|10000|20000
    MG|ZS 1.5|C|G|1498|48.0|0|15.3|1.65|1.32|10000|tire|10000|20000
    MG|HS 1.5T|C|G|1490|55.0|0|13.5|1.68|1.55|10000|tire|10000|20000
    MG|HS PHEV|C|H|1490|37.0|16.6|24.0|1.68|1.78|10000|hyb|10000|20000
    MG|MG4 EV / XPower|C|E|0|0|64.0|6.9|1.50|1.68|0|tire|10000|20000
    Mercedes-Benz|A-Class / CLA|C|H|1332|43.0|0|17.4|1.44|1.46|10000|tire|10000|20000
    Mercedes-Benz|GLA / GLB|C|H|1332|43.0|0|16.1|1.66|1.62|10000|tire|10000|20000
    Mercedes-Benz|C-Class (W206)|C|H|1496|66.0|0|16.0|1.44|1.65|10000|tire|10000|20000
    Mercedes-Benz|GLC / GLC Coupe (X254)|C|H|1999|62.0|0|14.4|1.64|1.92|10000|tire|10000|20000
    Mercedes-Benz|E-Class (W214)|C|H|1999|66.0|0|14.9|1.47|1.83|10000|tire|10000|20000
    Mercedes-Benz|GLE / GLE Coupe|C|H|2999|85.0|0|11.5|1.77|2.28|10000|tire|10000|20000
    Mercedes-Benz|S-Class (W223)|C|H|2999|76.0|0|12.0|1.50|2.07|10000|tire|10000|20000
    Mercedes-Benz|V-Class / Vito|C|G|1950|70.0|0|13.5|1.92|2.30|10000|tire|10000|20000
    Mercedes-Benz|EQA / EQB 電動休旅|C|E|0|0|66.5|6.2|1.66|2.10|0|tire|10000|20000
    Mercedes-Benz|EQE / EQE SUV|C|E|0|0|90.6|6.0|1.69|2.45|0|tire|10000|20000
    BMW|1 Series / 2 Series AT|C|H|1499|45.0|0|16.8|1.57|1.52|10000|tire|10000|20000
    BMW|3 Series / Touring (G20/G21)|C|G|1998|59.0|0|15.2|1.44|1.58|10000|tire|10000|20000
    BMW|4 Series Coupe / Gran Coupe|C|G|1998|59.0|0|14.8|1.44|1.66|10000|tire|10000|20000
    BMW|5 Series / i5 (G60)|C|H|1998|60.0|0|15.5|1.52|1.80|10000|tire|10000|20000
    BMW|X1 / X2|C|H|1499|45.0|0|15.8|1.64|1.62|10000|tire|10000|20000
    BMW|iX1 / iX2 電動休旅|C|E|0|0|66.5|6.3|1.64|2.01|0|tire|10000|20000
    BMW|X3 / X4|C|H|1998|65.0|0|13.8|1.66|1.86|10000|tire|10000|20000
    BMW|X5 / X6|C|H|2998|83.0|0|11.5|1.76|2.24|10000|tire|10000|20000
    BMW|i4 電動轎跑|C|E|0|0|83.9|6.6|1.45|2.12|0|tire|10000|20000
    BMW|iX 電動旗艦休旅|C|E|0|0|111.5|5.6|1.70|2.51|0|tire|10000|20000
    Audi|A3 Sportback|C|H|1498|50.0|0|18.9|1.45|1.38|10000|tire|15000|30000
    Audi|A4 / A4 Avant|C|H|1984|54.0|0|15.2|1.43|1.59|10000|tire|15000|30000
    Audi|Q2 / Q3|C|G|1498|58.0|0|15.4|1.62|1.54|10000|tire|15000|30000
    Audi|Q5 / Q5 Sportback|C|H|1984|70.0|0|12.8|1.66|1.88|10000|tire|15000|30000
    Audi|Q4 e-tron / Q8 e-tron|C|E|0|0|82.0|6.1|1.63|2.20|0|tire|15000|30000
    Volkswagen|Polo|C|G|999|40.0|0|19.0|1.45|1.18|10000|tire|15000|30000
    Volkswagen|Golf 280 eTSI / GTI / R|C|H|1498|50.0|0|18.5|1.46|1.38|10000|tire|15000|30000
    Volkswagen|T-Cross / T-Roc|C|G|1498|50.0|0|17.4|1.58|1.36|10000|tire|15000|30000
    Volkswagen|Tiguan 280 / 330 / 380|C|G|1498|58.0|0|14.6|1.68|1.62|10000|tire|15000|30000
    Volkswagen|Touran|C|G|1498|58.0|0|16.5|1.66|1.56|10000|tire|15000|30000
    Volkswagen|ID.4 / ID.5 電動休旅|C|E|0|0|82.0|6.5|1.64|2.14|0|tire|15000|30000
    Volkswagen|Caddy Maxi / Multivan|C|G|1968|50.0|0|16.5|1.90|2.05|10000|tire|15000|30000
    Skoda|Fabia / Scala|C|G|1498|50.0|0|18.0|1.47|1.28|10000|tire|15000|30000
    Skoda|Kamiq / Karoq|C|G|1498|50.0|0|17.8|1.60|1.44|10000|tire|15000|30000
    Skoda|Octavia / Combi|C|H|1498|45.0|0|18.5|1.47|1.40|10000|tire|15000|30000
    Skoda|Superb / Combi|C|G|1984|66.0|0|14.6|1.48|1.62|10000|tire|15000|30000
    Skoda|Kodiaq|C|H|1498|58.0|0|14.4|1.68|1.72|10000|tire|15000|30000
    Skoda|Enyaq 電動休旅|C|E|0|0|82.0|6.4|1.62|2.12|0|tire|15000|30000
    Subaru|Impreza / Crosstrek|C|G|1995|63.0|0|14.2|1.60|1.54|10000|tire|10000|20000
    Subaru|Forester|C|G|1995|63.0|0|13.7|1.73|1.60|10000|tire|10000|20000
    Subaru|Outback|C|G|2498|63.0|0|12.8|1.68|1.72|10000|tire|10000|20000
    Subaru|WRX / WRX Wagon|C|G|2387|63.0|0|11.2|1.47|1.62|5000|tire|10000|20000
    Subaru|Solterra 電動車|C|E|0|0|71.4|6.1|1.65|2.03|0|tire|10000|20000
    Suzuki|Ignis 輕油電|C|H|1197|32.0|0|22.1|1.60|0.91|10000|tire|10000|20000
    Suzuki|Swift 輕油電|C|H|1197|37.0|0|24.5|1.50|0.95|10000|tire|10000|20000
    Suzuki|Vitara / S-Cross|C|H|1373|47.0|0|19.3|1.61|1.28|10000|tire|10000|20000
    Suzuki|Jimny|C|G|1462|40.0|0|14.5|1.73|1.11|10000|tire|10000|20000
    Suzuki|Carry 小貨車|C|G|1462|43.0|0|14.7|1.91|1.15|5000|truck|10000|20000
    Volvo|EX30 電動休旅|C|E|0|0|69.0|6.9|1.55|1.85|0|tire|10000|20000
    Volvo|XC40 / EX40 / EC40|C|E|0|0|69.0|6.3|1.65|2.04|0|tire|10000|20000
    Volvo|XC60 B5 / T8|C|H|1969|71.0|0|13.2|1.66|1.98|10000|tire|10000|20000
    Volvo|V60 B4 / T8|C|H|1969|60.0|0|15.5|1.43|1.78|10000|tire|10000|20000
    Volvo|XC90 B5 / T8|C|H|1969|71.0|0|11.5|1.77|2.22|10000|tire|10000|20000
    Porsche|718 Boxster / Cayman|C|G|1988|54.0|0|11.8|1.29|1.39|10000|tire|10000|20000
    Porsche|911 Carrera / GT3|C|G|2981|64.0|0|10.2|1.30|1.52|10000|tire|10000|20000
    Porsche|Macan / Macan Electric|C|G|1984|65.0|0|10.8|1.62|1.92|10000|tire|10000|20000
    Porsche|Cayenne / Coupe|C|G|2995|75.0|0|9.5|1.70|2.15|10000|tire|10000|20000
    Porsche|Taycan 電動跑車|C|E|0|0|97.0|5.8|1.38|2.28|0|tire|10000|20000
    Mitsubishi|Colt Plus|C|G|1499|45.0|0|15.9|1.56|1.15|10000|tire|10000|20000
    Mitsubishi|Eclipse Cross|C|G|1499|63.0|0|13.1|1.69|1.54|10000|tire|10000|20000
    Mitsubishi|Outlander|C|G|2359|63.0|0|13.7|1.71|1.58|10000|tire|10000|20000
    Mitsubishi|Zinger 1.5T|C|G|1499|55.0|0|13.4|1.78|1.57|10000|tire|10000|20000
    Mitsubishi|Delica 得利卡廂型／貨車|C|G|2378|65.0|0|9.8|2.15|2.55|5000|truck|10000|20000
    CMC 中華|Veryca 菱利 / J Space|C|G|1488|43.0|0|14.5|1.92|1.28|5000|truck|10000|20000
    MINI|Cooper 3D / 5D / Electric|C|G|1998|44.0|0|15.8|1.43|1.36|10000|tire|10000|20000
    MINI|Countryman / SE|C|G|1998|54.0|0|14.5|1.66|1.68|10000|tire|10000|20000
    Peugeot / Citroën|Peugeot 2008 / 3008 / 408|C|H|1199|52.0|0|19.5|1.62|1.48|10000|tire|10000|20000
    Peugeot / Citroën|Citroën Berlingo 布丁狗|C|G|1499|50.0|0|19.9|1.84|1.66|10000|tire|10000|20000
    Land Rover|Defender 90 / 110|C|H|2996|89.0|0|10.5|1.97|2.42|10000|tire|10000|20000
    Land Rover|Discovery Sport / Evoque|C|H|1997|67.0|0|12.0|1.73|1.95|10000|tire|10000|20000
    商用貨車與大車|3.5 噸小貨車（Fuso 堅達 / Hino / Isuzu）|C|G|2998|100.0|0|8.5|2.75|3.50|5000|truck|10000|20000
    商用貨車與大車|5 噸貨車（Fuso Canter 5T / Isuzu NLR）|C|G|2998|100.0|0|7.5|2.95|5.00|5000|truck|10000|20000
    商用貨車與大車|6.5 噸貨車（Hino 300 / Fuso）|C|G|4009|100.0|0|6.5|3.15|6.50|5000|truck|10000|20000
    商用貨車與大車|8.5 噸～11 噸中型貨車|C|G|5193|200.0|0|5.2|3.45|11.00|10000|truck|15000|30000
    商用貨車與大車|15 噸～17 噸大貨車|C|G|7684|250.0|0|4.2|3.70|17.00|10000|truck|15000|30000
    商用貨車與大車|大型遊覽車 / 巴士|C|G|10520|400.0|0|3.2|3.80|17.50|10000|truck|15000|30000
    商用貨車與大車|聯結車 / 曳引車（35T–43T）|C|G|12809|400.0|0|2.6|4.00|35.00|15000|truck|20000|40000
    """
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
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("清除搜尋", "Clear Search", "検索をクリア"))
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, searchText.isEmpty ? 12 : 2)
                .frame(minHeight: SHLayout.minTouchTarget)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal)

                // Vehicle mode filter chips + live count
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        modeChip(title: theme.tr("全部（\(SHVehicleCatalogDatabase.allEntries.count)）", "All (\(SHVehicleCatalogDatabase.allEntries.count))", "すべて"), mode: nil)
                        ForEach(SHVehicleMode.allCases) { m in
                            modeChip(title: m.localizedName(theme.appLanguage), mode: m)
                        }
                    }
                    .padding(.horizontal)
                }
                .scrollIndicators(.hidden)

                // Brand quick-filter strip
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        brandChip(title: theme.tr("全部廠牌", "All Brands", "全メーカー"), brand: nil)
                        ForEach(availableBrands, id: \.self) { b in
                            brandChip(title: b, brand: b)
                        }
                    }
                    .padding(.horizontal)
                }
                .scrollIndicators(.hidden)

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
                                            SHVehicleModeGlyph(mode: entry.vehicleMode, style: .badge, iconSize: 15)
                                                .foregroundStyle(theme.routeGlowColor)
                                                .frame(width: 38, height: 38)
                                                .background(theme.routeGlowColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                                .accessibilityLabel(entry.vehicleMode.localizedName(theme.appLanguage))

                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 6) {
                                                    Text(entry.model)
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(.primary)
                                                    if entry.powertrain != .gasoline {
                                                        Text(entry.powertrain.localizedName(theme.appLanguage))
                                                            .font(.caption2.bold())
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
                                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(theme.tr(
                                        "選擇 \(entry.displayFullName)",
                                        "Select \(entry.displayFullName)",
                                        "\(entry.displayFullName) を選択"
                                    ))
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollDismissesKeyboard(.interactively)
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
            Group {
                if let m = mode {
                    SHVehicleModeGlyph(mode: m, style: .segmented)
                        .padding(.horizontal, 12)
                        .frame(minWidth: 56, minHeight: SHLayout.minTouchTarget)
                } else {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(minHeight: SHLayout.minTouchTarget)
                }
            }
            .background(active ? Color.blue : Color.secondary.opacity(0.14), in: Capsule())
            .foregroundStyle(active ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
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
