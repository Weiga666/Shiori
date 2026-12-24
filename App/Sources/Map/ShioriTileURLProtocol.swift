import Foundation
import Synchronization
import ShioriMapCoreSwift
#if canImport(MapLibre)
import MapLibre
#endif

/// Custom in-memory URLProtocol serving Shiori's Dual Vector Sources & offline-first Glyphs:
/// 1. `https://shiori.local/base/{z}/{x}/{y}.mvt` -> Pre-compiled PMTiles v3 (`basemap.pmtiles`, < 0.5 ms).
/// 2. `https://shiori.local/live/{z}/{x}/{y}.mvt` -> Dynamic offline traffic, section zones & `alerts.sqlite` cameras.
/// 3. `https://shiori.local/glyphs/{fontstack}/{range}.pbf` -> Persistent local cache + valid offline PBF fallback.
public final class ShioriTileURLProtocol: URLProtocol, @unchecked Sendable {
    private struct LoadState: Sendable {
        var isStopped: Bool = false
        var task: Task<Void, Never>?
    }

    private final class WeakProtocolBox: @unchecked Sendable {
        weak var value: ShioriTileURLProtocol?
        init(_ value: ShioriTileURLProtocol) {
            self.value = value
        }
    }

    private static let registrationLock = Mutex(false)
    private let stateMutex = Mutex(LoadState())

    public static func registerProtocol() {
        registrationLock.withLock { alreadyRegistered in
            if !alreadyRegistered {
                purgeStaleMapLibreDiskCacheIfBuildChanged()
            }
            URLProtocol.registerClass(ShioriTileURLProtocol.self)
            #if canImport(MapLibre)
            let sessionConfig = URLSessionConfiguration.default
            sessionConfig.urlCache = nil
            sessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            var classes = sessionConfig.protocolClasses ?? []
            if !classes.contains(where: { $0 == ShioriTileURLProtocol.self }) {
                classes.insert(ShioriTileURLProtocol.self, at: 0)
            }
            sessionConfig.protocolClasses = classes
            MLNNetworkConfiguration.sharedManager.sessionConfiguration = sessionConfig
            #endif
            alreadyRegistered = true
        }
    }

    private static func purgeStaleMapLibreDiskCacheIfBuildChanged() {
        let currentBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let key = "shiori.map.lastPurgedTileCacheBuild"
        guard UserDefaults.standard.string(forKey: key) != currentBuild else { return }
        UserDefaults.standard.set(currentBuild, forKey: key)
        URLCache.shared.removeAllCachedResponses()

        let fm = FileManager.default
        let searchRoots = [
            fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
            fm.urls(for: .cachesDirectory, in: .userDomainMask).first
        ].compactMap { $0 }

        for root in searchRoots {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent
                if name == "cache.db" || name == "cache.db-wal" || name == "cache.db-shm" {
                    try? fm.removeItem(at: fileURL)
                }
            }
        }
    }

    public override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        let scheme = url.scheme?.lowercased()
        let host = url.host?.lowercased()
        return scheme == "shiori-map" || host == "shiori.local"
    }

    public override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    public override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let path = url.path
        let box = WeakProtocolBox(self)

        if path.contains("/glyphs/") {
            storeOrCancel(Self.startGlyphTask(url: url, box: box))
            return
        }

        guard let (z, x, y) = Self.parseSlippyTile(from: url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let isLiveTile = path.contains("/live/")
        storeOrCancel(Self.startTileTask(url: url, z: z, x: x, y: y, isLiveTile: isLiveTile, box: box))
    }

    private static func startGlyphTask(url: URL, box: WeakProtocolBox) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            let pbfData = await Self.resolveGlyphPbfData(for: url)
            box.value?.deliverResponse(url: url, data: pbfData, contentType: "application/x-protobuf", statusCode: 200, allowDiskCache: true)
        }
    }

    private static func startTileTask(
        url: URL,
        z: Int32,
        x: Int32,
        y: Int32,
        isLiveTile: Bool,
        box: WeakProtocolBox
    ) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            let mvtData: Data
            if isLiveTile {
                mvtData = await ShioriMapEngine.shared.liveVectorTileMvtData(z: z, x: x, y: y, includeTraffic: true)
            } else {
                mvtData = await ShioriMapEngine.shared.baseVectorTileMvtData(z: z, x: x, y: y)
            }
            if mvtData.isEmpty {
                box.value?.deliverResponse(url: url, data: Data(), contentType: "application/vnd.mapbox-vector-tile", statusCode: 204, allowDiskCache: false)
            } else {
                box.value?.deliverResponse(url: url, data: mvtData, contentType: "application/vnd.mapbox-vector-tile", statusCode: 200, allowDiskCache: false)
            }
        }
    }

    private func storeOrCancel(_ newTask: Task<Void, Never>) {
        stateMutex.withLock { state in
            if state.isStopped {
                newTask.cancel()
            } else {
                state.task = newTask
            }
        }
    }

    private func deliverResponse(url: URL, data: Data, contentType: String, statusCode: Int, allowDiskCache: Bool) {
        guard !Task.isCancelled else { return }
        let canDeliver = stateMutex.withLock { !$0.isStopped }
        guard canDeliver else { return }

        let headers: [String: String] = allowDiskCache
            ? [
                "Content-Type": contentType,
                "Content-Length": "\(data.count)",
                "Cache-Control": "max-age=86400"
            ]
            : [
                "Content-Type": contentType,
                "Content-Length": "\(data.count)",
                "Cache-Control": "no-store, no-cache, must-revalidate, max-age=0",
                "Pragma": "no-cache"
            ]
        if let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: allowDiskCache ? .allowedInMemoryOnly : .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    public override func stopLoading() {
        let taskToCancel = stateMutex.withLock { state -> Task<Void, Never>? in
            state.isStopped = true
            let existing = state.task
            state.task = nil
            return existing
        }
        taskToCancel?.cancel()
    }

    private static func parseSlippyTile(from url: URL) -> (Int32, Int32, Int32)? {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3 else { return nil }
        let tail = Array(parts.suffix(3))
        guard let z = Int32(tail[0]),
              let x = Int32(tail[1]) else {
            return nil
        }
        let yStr = tail[2].replacingOccurrences(of: ".mvt", with: "")
        guard let y = Int32(yStr) else { return nil }
        return (z, x, y)
    }

    private static func resolveGlyphPbfData(for url: URL) async -> Data {
        let rangeFile = url.lastPathComponent
        let rangeName = rangeFile.replacingOccurrences(of: ".pbf", with: "")
        let cacheDir = BackupManager.userDataDirectory.appendingPathComponent("GlyphCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let cachedFile = cacheDir.appendingPathComponent(rangeFile)

        if let cached = try? Data(contentsOf: cachedFile), !cached.isEmpty {
            return cached
        }

        if rangeName == "0-255" || rangeName == "256-511",
           let remoteURL = URL(string: "https://demotiles.maplibre.org/font/Noto%20Sans%20Regular/\(rangeFile)") {
            var req = URLRequest(url: remoteURL)
            req.timeoutInterval = 3.0
            if let (downloaded, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               !downloaded.isEmpty {
                try? downloaded.write(to: cachedFile, options: .atomic)
                return downloaded
            }
        }

        return makeMinimalValidGlyphsPbf(fontstack: "Noto Sans Regular", range: rangeName)
    }

    private static func makeMinimalValidGlyphsPbf(fontstack: String, range: String) -> Data {
        let nameBytes = Array(fontstack.utf8)
        let rangeBytes = Array(range.utf8)

        var stackPayload = Data()
        stackPayload.append(0x0A)
        stackPayload.append(UInt8(clamping: nameBytes.count))
        stackPayload.append(contentsOf: nameBytes)
        stackPayload.append(0x12)
        stackPayload.append(UInt8(clamping: rangeBytes.count))
        stackPayload.append(contentsOf: rangeBytes)

        var root = Data()
        root.append(0x0A)
        root.append(UInt8(clamping: stackPayload.count))
        root.append(stackPayload)
        return root
    }
}
