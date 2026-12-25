import Foundation
import CoreLocation
import Observation
import ShioriMapCoreSwift
#if canImport(UIKit)
import UIKit
#endif

/// Contract B: Report categories aligned with Worker `POST /osm/reports` and MapEditor `POST /api/public/reports`.
public enum SHFeedbackReportCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case cameraExists = "camera_exists"
    case cameraGone = "camera_gone"
    case cameraMissing = "camera_missing"
    case cameraWrongLimit = "camera_wrong_limit"
    case laneError = "lane_error"
    case turnRestrictionError = "turn_restriction_error"
    case roadError = "road_error"
    case parkingError = "parking_error"
    case tagError = "tag_error"
    case other = "other"

    public var id: String { rawValue }

    public var sfSymbolName: String {
        switch self {
        case .cameraExists: return "checkmark.seal.fill"
        case .cameraGone: return "xmark.octagon.fill"
        case .cameraMissing: return "camera.badge.ellipsis"
        case .cameraWrongLimit: return "gauge.with.dots.needle.67percent"
        case .laneError: return "road.lanes"
        case .turnRestrictionError: return "arrow.uturn.left.circle.fill"
        case .roadError: return "exclamationmark.triangle.fill"
        case .parkingError: return "parkingsign.circle.fill"
        case .tagError: return "tag.slash.fill"
        case .other: return "bubble.left.and.exclamationmark.bubble.right.fill"
        }
    }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.cameraExists, .traditionalChinese): return "測速存在 ✓"
        case (.cameraExists, .english): return "Camera Exists ✓"
        case (.cameraExists, .japanese): return "オービス存在 ✓"
        case (.cameraGone, .traditionalChinese): return "已消失／拆除 ✕"
        case (.cameraGone, .english): return "Camera Removed ✕"
        case (.cameraGone, .japanese): return "撤去済み ✕"
        case (.cameraMissing, .traditionalChinese): return "遺漏測速／科技執法"
        case (.cameraMissing, .english): return "Missing Speed / AI Camera"
        case (.cameraMissing, .japanese): return "未登録オービス・取締り"
        case (.cameraWrongLimit, .traditionalChinese): return "測速速限錯誤"
        case (.cameraWrongLimit, .english): return "Wrong Speed Limit"
        case (.cameraWrongLimit, .japanese): return "制限速度の誤り"
        case (.laneError, .traditionalChinese): return "車道預告／箭頭錯誤"
        case (.laneError, .english): return "Lane Guidance Error"
        case (.laneError, .japanese): return "車線案内の誤り"
        case (.turnRestrictionError, .traditionalChinese): return "禁轉／兩段式規則錯誤"
        case (.turnRestrictionError, .english): return "Turn / 2-Stage Rule Error"
        case (.turnRestrictionError, .japanese): return "右左折禁止・二段階誤り"
        case (.roadError, .traditionalChinese): return "道路／單行道／高架錯誤"
        case (.roadError, .english): return "Road / One-Way / Layer Error"
        case (.roadError, .japanese): return "道路・一方通行・高架誤り"
        case (.parkingError, .traditionalChinese): return "停車場資訊有誤"
        case (.parkingError, .english): return "Parking Info Error"
        case (.parkingError, .japanese): return "駐車場情報の誤り"
        case (.tagError, .traditionalChinese): return "地圖標籤有誤"
        case (.tagError, .english): return "Map Tag Error"
        case (.tagError, .japanese): return "地図タグの誤り"
        case (.other, .traditionalChinese): return "其他導航問題"
        case (.other, .english): return "Other Issue"
        case (.other, .japanese): return "その他の不具合"
        }
    }

    /// Categories shown in the general HUD/Settings quick-report sheet.
    public static var generalIssueCategories: [SHFeedbackReportCategory] {
        [.cameraMissing, .laneError, .turnRestrictionError, .roadError, .other]
    }
}

/// Contract B: Camera type strings accepted by Worker & MapEditor.
public enum SHReportCameraType: String, CaseIterable, Codable, Sendable, Identifiable {
    case fixed = "fixed"
    case mobile = "mobile"
    case tech = "tech"
    case sectionStart = "section_start"
    case sectionEnd = "section_end"
    case unknown = "unknown"

    public var id: String { rawValue }

    public static func from(_ type: SHCameraType?) -> SHReportCameraType {
        guard let type else { return .unknown }
        switch type {
        case .fixedSpeed: return .fixed
        case .mobileSpeed: return .mobile
        case .redLight, .redLightSpeed, .aiEnforcement: return .tech
        case .sectionStart: return .sectionStart
        case .sectionEnd: return .sectionEnd
        }
    }

    public func localizedTitle(_ lang: SHAppLanguage) -> String {
        switch (self, lang) {
        case (.fixed, .traditionalChinese): return "固定測速"
        case (.fixed, .english): return "Fixed Speed"
        case (.fixed, .japanese): return "固定オービス"
        case (.mobile, .traditionalChinese): return "移動測速"
        case (.mobile, .english): return "Mobile Speed"
        case (.mobile, .japanese): return "移動オービス"
        case (.tech, .traditionalChinese): return "科技執法／闖紅燈"
        case (.tech, .english): return "AI / Red-Light"
        case (.tech, .japanese): return "AI取締り・信号無視"
        case (.sectionStart, .traditionalChinese): return "區間測速起點"
        case (.sectionStart, .english): return "Section Start"
        case (.sectionStart, .japanese): return "区間測速 開始"
        case (.sectionEnd, .traditionalChinese): return "區間測速終點"
        case (.sectionEnd, .english): return "Section End"
        case (.sectionEnd, .japanese): return "区間測速 終了"
        case (.unknown, .traditionalChinese): return "未指定"
        case (.unknown, .english): return "Unknown"
        case (.unknown, .japanese): return "不明"
        }
    }
}

/// Contract B: Exact unified JSON payload shared between iOS App, Cloudflare Worker, and MapEditor inbox.
public struct SHFeedbackReportPayload: Codable, Sendable, Equatable, Identifiable {
    public let report_id: String
    public let created_at: String
    public let category: String
    public let camera_id: Int?
    public let camera_type: String?
    public let reported_speed_limit_kmh: Int?
    public let lat: Double
    public let lon: Double
    public let heading_deg: Double
    public let link_id: UInt32?
    public let road_name: String
    public let vehicle_mode: String
    public let app_version: String
    public let app_build: Int
    public let map_version: String
    public let reporter_key_id: String
    public let note: String

    public var id: String { report_id }

    public static func contractVehicleModeString(_ mode: SHVehicleMode) -> String {
        switch mode {
        case .car: return "car"
        case .bigBike: return "heavy_moto"
        case .scooter: return "scooter"
        }
    }

    public static func make(
        category: SHFeedbackReportCategory,
        cameraID: Int? = nil,
        cameraType: SHReportCameraType? = nil,
        reportedSpeedLimitKmh: Int? = nil,
        coordinate: CLLocationCoordinate2D,
        headingDegrees: Double,
        linkID: UInt32?,
        roadName: String,
        vehicleMode: SHVehicleMode,
        appVersion: String? = nil,
        appBuild: Int? = nil,
        mapVersion: String,
        reporterKeyID: String,
        note: String = ""
    ) -> SHFeedbackReportPayload {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let ver = appVersion ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.1.31")
        let bld = appBuild ?? (Int((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "42") ?? 42)
        let normalizedHeading = headingDegrees.isFinite
            ? ((headingDegrees.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0))
            : 0.0
        let trimmedNote = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        return SHFeedbackReportPayload(
            report_id: UUID().uuidString,
            created_at: iso.string(from: Date()),
            category: category.rawValue,
            camera_id: cameraID,
            camera_type: cameraType?.rawValue,
            reported_speed_limit_kmh: reportedSpeedLimitKmh,
            lat: (coordinate.latitude * 1_000_000.0).rounded() / 1_000_000.0,
            lon: (coordinate.longitude * 1_000_000.0).rounded() / 1_000_000.0,
            heading_deg: (normalizedHeading * 10.0).rounded() / 10.0,
            link_id: linkID,
            road_name: roadName.trimmingCharacters(in: .whitespacesAndNewlines),
            vehicle_mode: contractVehicleModeString(vehicleMode),
            app_version: ver,
            app_build: bld,
            map_version: mapVersion.isEmpty ? "unknown" : mapVersion,
            reporter_key_id: reporterKeyID.trimmingCharacters(in: .whitespacesAndNewlines),
            note: trimmedNote
        )
    }

    public func prettyJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    public func shareSummaryText() -> String {
        var lines: [String] = [
            "[Shiori OSM 回報] \(category)",
            "ID: \(report_id)",
            "時間: \(created_at)",
            String(format: "座標: %.6f, %.6f (航向 %.1f°)", lat, lon, heading_deg),
            "道路: \(road_name.isEmpty ? "未知名道路" : road_name)\(link_id.map { " (Link \($0))" } ?? "")",
            "車種: \(vehicle_mode)｜App v\(app_version) (\(app_build))｜圖資 \(map_version)"
        ]
        if let camera_id {
            lines.append("相機 ID: \(camera_id) (\(camera_type ?? "unknown"))")
        }
        if let reported_speed_limit_kmh {
            lines.append("回報速限: \(reported_speed_limit_kmh) km/h")
        }
        if !note.isEmpty {
            lines.append("備註: \(note)")
        }
        lines.append("")
        lines.append(prettyJSONString())
        return lines.joined(separator: "\n")
    }
}

public enum SHFeedbackSubmissionOutcome: Sendable, Equatable {
    case sent(reportID: String, endpointHost: String)
    case queuedEndpointUnavailable(reportID: String, httpStatus: Int?, reason: String)
    case queuedOffline(reportID: String, reason: String)

    public var isSent: Bool {
        if case .sent = self { return true }
        return false
    }
}

/// Manages in-app tester camera/road feedback submissions (Contract B):
/// - Auto-discovers endpoint from `osm/manifest.json` (`reports.endpoint_url` / `fallback_editor_url`),
///   optional user custom MapEditor URL, or sibling `/osm/reports` derived from the private map feed URL.
/// - Signs requests with existing `SHIORI1` P-256 device-bound headers (`Authorization` + `X-Shiori-*`).
/// - Persists unsent reports to an offline JSON queue and auto-flushes whenever network/endpoint becomes available.
/// - Gracefully handles HTTP 405 / offline states with 1-tap Copy & Share fallback so zero tester reports are ever lost.
@MainActor
@Observable
public final class SHFeedbackReportService {
    private static let manifestEndpointKey = "shiori.reports.manifestEndpointURL"
    private static let fallbackEditorKey = "shiori.reports.fallbackEditorURL"
    private static let customEndpointKey = "shiori.reports.customEndpointURL"

    public private(set) var pendingQueue: [SHFeedbackReportPayload] = []
    public private(set) var recentSubmittedIDs: [String] = []
    public private(set) var isSubmitting: Bool = false
    public private(set) var isFlushingQueue: Bool = false
    public private(set) var lastFlushSummary: String?
    public private(set) var manifestEndpointURLString: String
    public private(set) var fallbackEditorURLString: String

    /// Optional custom public MapEditor endpoint override (e.g. `https://<host>/api/public/reports`).
    public var customEndpointURLString: String {
        didSet {
            let trimmed = customEndpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.customEndpointKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: Self.customEndpointKey)
            }
        }
    }

    private let queueFileURL: URL
    private weak var mapVault: ShioriMapVault?

    public init(mapVault: ShioriMapVault? = nil, queueFileURL: URL? = nil) {
        self.mapVault = mapVault
        self.queueFileURL = queueFileURL ?? BackupManager.userDataDirectory.appendingPathComponent("pending_reports.json")
        self.manifestEndpointURLString = UserDefaults.standard.string(forKey: Self.manifestEndpointKey) ?? ""
        self.fallbackEditorURLString = UserDefaults.standard.string(forKey: Self.fallbackEditorKey) ?? ""
        self.customEndpointURLString = UserDefaults.standard.string(forKey: Self.customEndpointKey) ?? ""
        self.pendingQueue = Self.loadQueue(from: self.queueFileURL)
    }

    public func bindMapVault(_ vault: ShioriMapVault) {
        self.mapVault = vault
    }

    /// Ingests optional `reports` config piggybacked on `osm/manifest.json` and flushes any queued reports.
    public func ingestManifestReportsConfig(_ config: SHMapPackManifest.ReportsConfig?) {
        guard let config else { return }
        if let ep = config.endpoint_url?.trimmingCharacters(in: .whitespacesAndNewlines), !ep.isEmpty {
            manifestEndpointURLString = ep
            UserDefaults.standard.set(ep, forKey: Self.manifestEndpointKey)
        }
        if let fb = config.fallback_editor_url?.trimmingCharacters(in: .whitespacesAndNewlines) {
            fallbackEditorURLString = fb
            if fb.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.fallbackEditorKey)
            } else {
                UserDefaults.standard.set(fb, forKey: Self.fallbackEditorKey)
            }
        }
        if !pendingQueue.isEmpty {
            Task { @MainActor in
                await self.flushPendingQueueIfNeeded()
            }
        }
    }

    /// Resolves ordered candidate POST URLs (custom override > manifest endpoint > manifest fallback > derived sibling `/reports`).
    public func resolvedEndpointCandidates() -> [URL] {
        Self.resolveEndpointCandidates(
            customURL: customEndpointURLString,
            manifestEndpointURL: manifestEndpointURLString,
            fallbackEditorURL: fallbackEditorURLString,
            mapFeedURL: mapVault?.mapUpdateFeedURLString ?? ""
        )
    }

    nonisolated public static func resolveEndpointCandidates(
        customURL: String,
        manifestEndpointURL: String,
        fallbackEditorURL: String,
        mapFeedURL: String
    ) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()

        func appendIfValid(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else {
                return
            }
            if seen.insert(url.absoluteString).inserted {
                result.append(url)
            }
        }

        appendIfValid(customURL)
        appendIfValid(manifestEndpointURL)
        appendIfValid(fallbackEditorURL)

        // Automatically derive `<worker-prefix>/reports` from `<worker-prefix>/manifest.json` if configured
        let feedTrimmed = mapFeedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !feedTrimmed.isEmpty,
           !feedTrimmed.lowercased().hasPrefix("github://"),
           let feedURL = URL(string: feedTrimmed),
           let scheme = feedURL.scheme?.lowercased(),
           scheme == "https" || scheme == "http",
           feedURL.lastPathComponent.lowercased() == "manifest.json" {
            let derived = feedURL.deletingLastPathComponent().appendingPathComponent("reports")
            appendIfValid(derived.absoluteString)
        }

        return result
    }

    /// Submits a report immediately; persists it in the offline queue first so zero reports are ever lost on crash/405/offline.
    @discardableResult
    public func submit(_ payload: SHFeedbackReportPayload) async -> SHFeedbackSubmissionOutcome {
        isSubmitting = true
        defer { isSubmitting = false }

        enqueueLocally(payload)
        let outcome = await transmitSingle(payload)
        if outcome.isSent {
            removeFromQueue(reportID: payload.report_id)
            recordSubmitted(payload.report_id)
        }
        return outcome
    }

    /// Retries all queued offline reports in FIFO order.
    @discardableResult
    public func flushPendingQueueIfNeeded() async -> Int {
        guard !isFlushingQueue, !pendingQueue.isEmpty else { return 0 }
        let candidates = resolvedEndpointCandidates()
        guard !candidates.isEmpty else {
            lastFlushSummary = "尚未設定回報端點，待傳佇列保留 \(pendingQueue.count) 筆。"
            return 0
        }

        isFlushingQueue = true
        defer { isFlushingQueue = false }

        let snapshot = pendingQueue
        var sentCount = 0
        for item in snapshot {
            let outcome = await transmitSingle(item)
            if outcome.isSent {
                removeFromQueue(reportID: item.report_id)
                recordSubmitted(item.report_id)
                sentCount += 1
            } else if case .queuedEndpointUnavailable(_, let status, _) = outcome, status == 405 {
                // Stop retrying remaining items when server explicitly returns 405 Method Not Allowed
                break
            } else {
                // Stop on network failure to avoid burning battery/retries while offline
                break
            }
        }
        if sentCount > 0 {
            lastFlushSummary = "已自動補送 \(sentCount) 筆離線回報。"
        }
        return sentCount
    }

    public func removeFromQueue(reportID: String) {
        pendingQueue.removeAll { $0.report_id == reportID }
        Self.saveQueue(pendingQueue, to: queueFileURL)
    }

    public func clearPendingQueue() {
        pendingQueue.removeAll()
        Self.saveQueue(pendingQueue, to: queueFileURL)
    }

    public func copyToClipboard(_ payload: SHFeedbackReportPayload) {
        #if canImport(UIKit)
        UIPasteboard.general.string = payload.shareSummaryText()
        #endif
    }

    public func copyAllPendingAsJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let text: String
        if let data = try? encoder.encode(pendingQueue),
           let str = String(data: data, encoding: .utf8) {
            text = str
        } else {
            text = "[]"
        }
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
        return text
    }

    // MARK: - Network Transport (SHIORI1 P-256 Signed POST)

    private func transmitSingle(_ payload: SHFeedbackReportPayload) async -> SHFeedbackSubmissionOutcome {
        let candidates = resolvedEndpointCandidates()
        guard !candidates.isEmpty else {
            return .queuedEndpointUnavailable(
                reportID: payload.report_id,
                httpStatus: nil,
                reason: "尚未取得雲端回報端點，已存入離線佇列，可先複製或分享給開發者。"
            )
        }

        let bodyData: Data
        do {
            bodyData = try JSONEncoder().encode(payload)
        } catch {
            return .queuedOffline(reportID: payload.report_id, reason: "序列化失敗：\(error.localizedDescription)")
        }

        let token = mapVault?.mapFeedAccessToken.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let keyID = mapVault?.mapFeedKeyID.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var lastHTTPStatus: Int?
        var lastErrorMsg = "網路暫時無法連線"

        for endpoint in candidates {
            var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            req.httpMethod = "POST"
            req.httpBody = bodyData
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("Shiori-iOS/3.2", forHTTPHeaderField: "User-Agent")
            if !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            if !keyID.isEmpty {
                for (hk, hv) in SHDeviceIdentityKeychain.signedHeaders(method: "POST", url: endpoint, keyID: keyID) {
                    req.setValue(hv, forHTTPHeaderField: hk)
                }
            }

            do {
                let (_, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    lastErrorMsg = "伺服器回應格式無效"
                    continue
                }
                if (200...299).contains(http.statusCode) {
                    return .sent(reportID: payload.report_id, endpointHost: endpoint.host ?? endpoint.absoluteString)
                }
                lastHTTPStatus = http.statusCode
                if http.statusCode == 405 {
                    lastErrorMsg = "雲端回報端點尚未啟用 (HTTP 405)，已保留於離線待傳佇列"
                } else if http.statusCode == 401 || http.statusCode == 403 {
                    lastErrorMsg = "憑證驗證未通過 (HTTP \(http.statusCode))，已保留於離線佇列"
                } else {
                    lastErrorMsg = "伺服器暫時回應 HTTP \(http.statusCode)，已保留於離線佇列"
                }
            } catch {
                lastErrorMsg = "目前無網路或連線逾時，已保留於離線待傳佇列"
            }
        }

        if let status = lastHTTPStatus {
            return .queuedEndpointUnavailable(reportID: payload.report_id, httpStatus: status, reason: lastErrorMsg)
        }
        return .queuedOffline(reportID: payload.report_id, reason: lastErrorMsg)
    }

    // MARK: - Local Queue Persistence

    private func enqueueLocally(_ payload: SHFeedbackReportPayload) {
        if !pendingQueue.contains(where: { $0.report_id == payload.report_id }) {
            pendingQueue.append(payload)
            if pendingQueue.count > 200 {
                pendingQueue.removeFirst(pendingQueue.count - 200)
            }
            Self.saveQueue(pendingQueue, to: queueFileURL)
        }
    }

    private func recordSubmitted(_ id: String) {
        recentSubmittedIDs.insert(id, at: 0)
        if recentSubmittedIDs.count > 30 {
            recentSubmittedIDs = Array(recentSubmittedIDs.prefix(30))
        }
    }

    nonisolated private static func loadQueue(from url: URL) -> [SHFeedbackReportPayload] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([SHFeedbackReportPayload].self, from: data) else {
            return []
        }
        return decoded
    }

    nonisolated private static func saveQueue(_ items: [SHFeedbackReportPayload], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
