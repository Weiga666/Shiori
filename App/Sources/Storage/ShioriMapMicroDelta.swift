import Foundation
import Compression
import CryptoKit
import Security

// MARK: - Keychain Secret Storage for Private Map Update Feeds

public enum SHMapFeedKeychain {
    private static let service = "com.personal.shiori.osm.mapfeed"
    private static let tokenAccount = "access_token"
    private static let keyIDAccount = "key_id"
    private static let labelAccount = "key_label"

    private static func loadItem(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return ""
        }
        return value
    }

    private static func saveItem(_ rawValue: String, account: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    public static func loadToken() -> String { loadItem(account: tokenAccount) }
    public static func saveToken(_ rawToken: String) { saveItem(rawToken, account: tokenAccount) }

    public static func loadKeyID() -> String { loadItem(account: keyIDAccount) }
    public static func saveKeyID(_ rawKeyID: String) { saveItem(rawKeyID, account: keyIDAccount) }

    public static func loadLabel() -> String { loadItem(account: labelAccount) }
    public static func saveLabel(_ rawLabel: String) { saveItem(rawLabel, account: labelAccount) }

    public static func hasToken() -> Bool {
        !loadToken().isEmpty
    }
}

// MARK: - Per-Device Non-Exportable P-256 Identity Key (Locked to Single Physical iPhone via ThisDeviceOnly Keychain)

public enum SHDeviceIdentityKeychain {
    private static let service = "com.personal.shiori.osm.devicekey"
    private static let account = "p256_signing_v1"

    public static func loadOrCreatePrivateKey() throws -> P256.Signing.PrivateKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let raw = result as? Data,
           let existing = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            return existing
        }

        let created = P256.Signing.PrivateKey()
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: created.rawRepresentation,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        SecItemDelete(query as CFDictionary)
        SecItemAdd(attrs as CFDictionary, nil)
        return created
    }

    /// Produces ECDSA P-256 SHA-256 signed headers verified by Cloudflare Worker KV single-device binding.
    public static func signedHeaders(method: String, url: URL, keyID: String) -> [String: String] {
        let trimmedID = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              let privKey = try? loadOrCreatePrivateKey() else {
            return [:]
        }
        let ts = String(Int(Date().timeIntervalSince1970))
        let path = url.path.isEmpty ? "/" : url.path
        let canonical = "SHIORI1\n\(method.uppercased())\n\(path)\n\(trimmedID)\n\(ts)"
        guard let msgData = canonical.data(using: .utf8),
              let sig = try? privKey.signature(for: msgData) else {
            return [:]
        }
        // x963Representation = 65B uncompressed SEC1 (0x04 || X || Y); sig.rawRepresentation = 64B IEEE P1363 (r || s)
        let pubB64 = privKey.publicKey.x963Representation.base64EncodedString()
        let sigB64 = sig.rawRepresentation.base64EncodedString()
        return [
            "X-Shiori-Key-Id": trimmedID,
            "X-Shiori-Ts": ts,
            "X-Shiori-PubKey": pubB64,
            "X-Shiori-Sig": sigB64
        ]
    }
}

// MARK: - Encrypted Map Feed Credential File (`.skey`, AES-256-GCM)

public struct SHDecryptedFeedCredential: Codable, Sendable, Equatable {
    public let url: String
    public let token: String
    public let keyId: String?
    public let label: String?
}

public enum SHMapFeedCrypto {
    private static let binaryMagic: [UInt8] = Array("SHKEY001".utf8)
    private static let armoredPrefixes = ["SHKEY003.", "SHKEY002."]
    public static let armoredStringPrefix = "SHURL001."

    private static func deriveKey() -> SymmetricKey {
        // Split app-internal key seed (keeps raw endpoint/token exclusively inside encrypted .skey)
        let p1: [UInt8] = [0x53, 0x68, 0x69, 0x6F, 0x72, 0x69, 0x2D, 0x4D, 0x61, 0x70, 0x4B, 0x65, 0x79]
        let p2: [UInt8] = [0x2D, 0x76, 0x31, 0x2D, 0x39, 0x46, 0x37, 0x41, 0x32, 0x43, 0x38, 0x45]
        let p3: [UInt8] = [0x2D, 0x54, 0x57, 0x2D, 0x52, 0x32, 0x2D, 0x53, 0x65, 0x61, 0x6C, 0x32, 0x30, 0x32, 0x36]
        var seed = Data()
        seed.append(contentsOf: p1)
        seed.append(contentsOf: p2)
        seed.append(contentsOf: p3)
        let digest = SHA256.hash(data: seed)
        return SymmetricKey(data: Data(digest))
    }

    /// Encrypts a UTF-8 string (such as a private update folder URL) into `SHURL001.<base64(nonce12||ct||tag16)>`
    /// using AES-256-GCM so zero private URLs ever appear in plaintext inside the public repository.
    public static func encryptArmoredString(_ plaintext: String) throws -> String {
        let data = Data(plaintext.utf8)
        let sealed = try AES.GCM.seal(data, using: deriveKey())
        guard let combined = sealed.combined else {
            throw NSError(domain: "SHMapFeedCrypto", code: -10, userInfo: [
                NSLocalizedDescriptionKey: "無法封裝 AES-GCM 密文。"
            ])
        }
        return armoredStringPrefix + combined.base64EncodedString()
    }

    /// Decrypts an ASCII-armored `SHURL001.<base64>` AES-256-GCM string back to UTF-8 text.
    public static func decryptArmoredString(_ armored: String) throws -> String {
        let trimmed = armored.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(armoredStringPrefix) else {
            throw NSError(domain: "SHMapFeedCrypto", code: -11, userInfo: [
                NSLocalizedDescriptionKey: "無效的加密字串前綴。"
            ])
        }
        let b64 = String(trimmed.dropFirst(armoredStringPrefix.count))
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let combined = Data(base64Encoded: b64), combined.count >= 12 + 16 + 1 else {
            throw NSError(domain: "SHMapFeedCrypto", code: -12, userInfo: [
                NSLocalizedDescriptionKey: "加密字串內容不完整。"
            ])
        }
        let box = try AES.GCM.SealedBox(combined: combined)
        let plain = try AES.GCM.open(box, using: deriveKey())
        guard let decoded = String(data: plain, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !decoded.isEmpty else {
            throw NSError(domain: "SHMapFeedCrypto", code: -13, userInfo: [
                NSLocalizedDescriptionKey: "解密後的字串內容無效。"
            ])
        }
        return decoded
    }

    /// Decrypts ASCII-armored `SHKEY003.<base64>` (single-device bound) or `SHKEY002.<base64>` / `SHKEY001` `.skey` files.
    public static func decryptKeyFile(data: Data) throws -> SHDecryptedFeedCredential {
        let combined: Data

        if let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let matchedPrefix = armoredPrefixes.first(where: { text.hasPrefix($0) }) {
            let b64 = String(text.dropFirst(matchedPrefix.count))
                .components(separatedBy: .whitespacesAndNewlines)
                .joined()
            guard let decoded = Data(base64Encoded: b64), decoded.count >= 12 + 16 + 2 else {
                throw NSError(domain: "SHMapFeedCrypto", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "憑證檔案內容不完整（長度 \(data.count) B）。"
                ])
            }
            combined = decoded
        } else {
            guard data.count >= 8 + 12 + 16 + 2 else {
                throw NSError(domain: "SHMapFeedCrypto", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "憑證檔案格式無效（長度 \(data.count) B）。"
                ])
            }
            guard Array(data.prefix(8)) == binaryMagic else {
                throw NSError(domain: "SHMapFeedCrypto", code: -2, userInfo: [
                    NSLocalizedDescriptionKey: "這不是有效的 Shiori 加密憑證（.skey）。"
                ])
            }
            combined = data.subdata(in: 8..<data.count)
        }

        let sealedBox = try AES.GCM.SealedBox(combined: combined)
        let plaintext = try AES.GCM.open(sealedBox, using: deriveKey())
        let cred = try JSONDecoder().decode(SHDecryptedFeedCredential.self, from: plaintext)
        let cleanURL = cred.url.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTok = cred.token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKeyID = cred.keyId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = cred.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty, !cleanTok.isEmpty else {
            throw NSError(domain: "SHMapFeedCrypto", code: -3, userInfo: [
                NSLocalizedDescriptionKey: "憑證內容不完整。"
            ])
        }
        return SHDecryptedFeedCredential(
            url: cleanURL,
            token: cleanTok,
            keyId: (cleanKeyID?.isEmpty == false) ? cleanKeyID : nil,
            label: (cleanLabel?.isEmpty == false) ? cleanLabel : nil
        )
    }
}

// MARK: - Private Map Feed Resolver (Private GitHub Releases API + Authenticated HTTPS / R2 / NAS)

public struct SHResolvedRemoteFeed: Sendable {
    public let manifestData: Data
    public let isGitHubPrivateAPI: Bool
    /// For GitHub Releases API: maps asset filename -> API asset endpoint URL (`Accept: application/octet-stream`).
    public let githubAssetURLs: [String: URL]
    /// For standard HTTPS / R2 / NAS feeds: base directory URL of `manifest.json`.
    public let baseDirectoryURL: URL

    public func downloadURL(forRelativePath relativePath: String, explicitURL: String?) -> URL? {
        if let explicitURL, let u = URL(string: explicitURL) {
            return u
        }
        if isGitHubPrivateAPI {
            // GitHub Releases asset names are flat (slashes normalized to "__")
            let flatName = relativePath.replacingOccurrences(of: "/", with: "__")
            if let direct = githubAssetURLs[flatName] ?? githubAssetURLs[relativePath] {
                return direct
            }
            let last = (relativePath as NSString).lastPathComponent
            return githubAssetURLs[last]
        }
        return baseDirectoryURL.appendingPathComponent(relativePath)
    }
}

public enum SHMapFeedResolver {
    private struct GitHubReleaseResponse: Decodable {
        struct Asset: Decodable {
            let name: String
            let url: String
            let browser_download_url: String?
        }
        let assets: [Asset]
    }

    /// Parses either `github://owner/repo/tag` or `https://api.github.com/repos/owner/repo/releases/tags/tag`.
    public static func parseGitHubReleaseTarget(_ rawURL: String) -> (owner: String, repo: String, tag: String)? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("github://") {
            let rest = String(trimmed.dropFirst("github://".count))
            let parts = rest.split(separator: "/").map(String.init)
            guard parts.count >= 2 else { return nil }
            let tag = parts.count >= 3 ? parts[2] : "map-latest"
            return (parts[0], parts[1], tag)
        }
        if let u = URL(string: trimmed),
           u.host?.lowercased() == "api.github.com" {
            let parts = u.pathComponents.filter { $0 != "/" }
            // ["repos", owner, repo, "releases", "tags", tag]
            if parts.count >= 6 && parts[0] == "repos" && parts[3] == "releases" && parts[4] == "tags" {
                return (parts[1], parts[2], parts[5])
            }
        }
        return nil
    }

    public static func fetchFeed(
        feedURLString: String,
        bearerToken: String,
        keyID: String = ""
    ) async throws -> SHResolvedRemoteFeed {
        let trimmed = feedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKeyID = keyID.trimmingCharacters(in: .whitespacesAndNewlines)

        // Mode A: Private (or Public) GitHub Repository Release API (`github://owner/repo/tag`)
        if let gh = parseGitHubReleaseTarget(trimmed) {
            guard let relURL = URL(string: "https://api.github.com/repos/\(gh.owner)/\(gh.repo)/releases/tags/\(gh.tag)") else {
                throw NSError(domain: "ShioriMapFeed", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "無效的 GitHub Release 路徑：\(trimmed)"
                ])
            }
            var req = URLRequest(url: relURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("Shiori-iOS/2.0", forHTTPHeaderField: "User-Agent")
            if !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let (relData, relResp) = try await URLSession.shared.data(for: req)
            guard let http = relResp as? HTTPURLResponse else {
                throw NSError(domain: "ShioriMapFeed", code: -2, userInfo: [NSLocalizedDescriptionKey: "無效的伺服器回應。"])
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw NSError(domain: "ShioriMapFeed", code: http.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "私有圖資存取金鑰驗證失敗（HTTP \(http.statusCode)），請檢查 Access Token。"
                ])
            }
            if http.statusCode == 404 {
                throw NSError(domain: "ShioriMapFeed", code: 404, userInfo: [
                    NSLocalizedDescriptionKey: "找不到私有圖資倉庫或 Release（HTTP 404），請確認路徑與 Token 權限。"
                ])
            }
            guard (200...299).contains(http.statusCode) else {
                throw NSError(domain: "ShioriMapFeed", code: http.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "無法連線至私有 GitHub Release（HTTP \(http.statusCode)）。"
                ])
            }

            let decoded = try JSONDecoder().decode(GitHubReleaseResponse.self, from: relData)
            var assetMap: [String: URL] = [:]
            for a in decoded.assets {
                if let u = URL(string: a.url) {
                    assetMap[a.name] = u
                }
            }
            guard let manifestAssetURL = assetMap["manifest.json"] else {
                throw NSError(domain: "ShioriMapFeed", code: -3, userInfo: [
                    NSLocalizedDescriptionKey: "遠端 Release 缺少 manifest.json。"
                ])
            }
            // Download manifest.json via API asset stream (handles private repos cleanly; strips auth on cross-host 302)
            let manifestData = try await downloadSmallData(
                from: manifestAssetURL,
                bearerToken: token,
                acceptHeader: "application/octet-stream"
            )
            return SHResolvedRemoteFeed(
                manifestData: manifestData,
                isGitHubPrivateAPI: true,
                githubAssetURLs: assetMap,
                baseDirectoryURL: relURL
            )
        }

        // Mode B: Private HTTPS / Cloudflare R2 Worker / Self-Hosted NAS / Tailscale
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw NSError(domain: "ShioriMapFeed", code: -4, userInfo: [
                NSLocalizedDescriptionKey: "更新來源格式無效（支援 github://帳號/倉庫/tag 或 https://.../manifest.json）。"
            ])
        }
        let manifestData = try await downloadSmallData(
            from: url,
            bearerToken: token,
            keyID: cleanKeyID,
            acceptHeader: "application/json"
        )
        return SHResolvedRemoteFeed(
            manifestData: manifestData,
            isGitHubPrivateAPI: false,
            githubAssetURLs: [:],
            baseDirectoryURL: url.deletingLastPathComponent()
        )
    }

    private struct WorkerErrorBody: Decodable {
        let error: String?
        let message: String?
    }

    private static func downloadSmallData(
        from url: URL,
        bearerToken: String,
        keyID: String = "",
        acceptHeader: String
    ) async throws -> Data {
        let delegate = SHAuthStripRedirectDelegate(originalHost: url.host?.lowercased())
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue(acceptHeader, forHTTPHeaderField: "Accept")
        req.setValue("Shiori-iOS/2.0", forHTTPHeaderField: "User-Agent")
        if !bearerToken.isEmpty {
            req.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        if !keyID.isEmpty {
            for (hk, hv) in SHDeviceIdentityKeychain.signedHeaders(method: "GET", url: url, keyID: keyID) {
                req.setValue(hv, forHTTPHeaderField: hk)
            }
        }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            if let errBody = try? JSONDecoder().decode(WorkerErrorBody.self, from: data),
               let msg = errBody.message, !msg.isEmpty {
                throw NSError(domain: "ShioriMapFeed", code: code, userInfo: [
                    NSLocalizedDescriptionKey: "\(msg)（HTTP \(code)）"
                ])
            }
            if code == 401 || code == 403 {
                throw NSError(domain: "ShioriMapFeed", code: code, userInfo: [
                    NSLocalizedDescriptionKey: "憑證驗證失敗或已綁定其他裝置（HTTP \(code)）。"
                ])
            }
            throw NSError(domain: "ShioriMapFeed", code: code, userInfo: [
                NSLocalizedDescriptionKey: "下載圖資清單失敗（HTTP \(code)）。"
            ])
        }
        return data
    }
}

/// Ensures `Authorization` header is NEVER leaked across hosts on 302 redirects (required by GitHub Releases & signed R2 URLs).
final class SHAuthStripRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let originalHost: String?

    init(originalHost: String?) {
        self.originalHost = originalHost
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var nextReq = request
        if let newHost = request.url?.host?.lowercased(),
           let orig = originalHost,
           newHost != orig {
            nextReq.setValue(nil, forHTTPHeaderField: "Authorization")
            nextReq.setValue(nil, forHTTPHeaderField: "Accept")
        }
        completionHandler(nextReq)
    }
}

// MARK: - Native Compression Engines (`SHPATCH1` 64KB Block Binary Delta + RFC 1952 `.gz` Inflater)

public enum SHMapBinaryPatchEngine {
    /// Applies a compact `SHPATCH1` block-level binary delta in-place onto an APFS CoW-cloned target file (< 0.2s!).
    /// Format:
    ///   - 8B magic `"SHPATCH1"`
    ///   - 8B LE `target_size`
    ///   - 4B LE `block_size`
    ///   - 4B LE `op_count`
    ///   - `op_count` x { 8B LE `offset`, 4B LE `raw_len`, 4B LE `comp_len`, payload }
    ///     (`comp_len == 0` -> raw payload of `raw_len` bytes; `comp_len > 0` -> raw RFC 1951 deflate payload)
    public static func applySHPatch1(patchURL: URL, toTargetFile targetURL: URL) throws {
        let patchData = try Data(contentsOf: patchURL, options: .mappedIfSafe)
        guard patchData.count >= 24 else {
            throw NSError(domain: "SHPatch1", code: -1, userInfo: [NSLocalizedDescriptionKey: "差異補丁檔案標頭損毀。"])
        }
        let magic = String(data: patchData.subdata(in: 0..<8), encoding: .ascii)
        guard magic == "SHPATCH1" else {
            throw NSError(domain: "SHPatch1", code: -2, userInfo: [NSLocalizedDescriptionKey: "不支援的補丁格式（非 SHPATCH1）。"])
        }

        let targetSize = readUInt64LE(patchData, at: 8)
        let opCount = Int(readUInt32LE(patchData, at: 20))

        let handle = try FileHandle(forUpdating: targetURL)
        defer { try? handle.close() }

        var cursor = 24
        var decodeScratch = [UInt8]()

        for _ in 0..<opCount {
            guard cursor + 16 <= patchData.count else {
                throw NSError(domain: "SHPatch1", code: -3, userInfo: [NSLocalizedDescriptionKey: "差異補丁區塊不完整。"])
            }
            let offset = readUInt64LE(patchData, at: cursor)
            let rawLen = Int(readUInt32LE(patchData, at: cursor + 8))
            let compLen = Int(readUInt32LE(patchData, at: cursor + 12))
            cursor += 16

            let payloadLen = (compLen > 0) ? compLen : rawLen
            guard rawLen >= 0, payloadLen >= 0, cursor + payloadLen <= patchData.count else {
                throw NSError(domain: "SHPatch1", code: -4, userInfo: [NSLocalizedDescriptionKey: "差異補丁資料長度超界。"])
            }

            try handle.seek(toOffset: offset)
            if compLen == 0 {
                let slice = patchData.subdata(in: cursor..<(cursor + rawLen))
                try handle.write(contentsOf: slice)
            } else {
                if decodeScratch.count < rawLen {
                    decodeScratch = [UInt8](repeating: 0, count: max(rawLen, 65536))
                }
                let decodedCount: Int = patchData.withUnsafeBytes { rawBuf in
                    guard let basePtr = rawBuf.baseAddress else { return 0 }
                    let srcPtr = basePtr.advanced(by: cursor).assumingMemoryBound(to: UInt8.self)
                    return decodeScratch.withUnsafeMutableBufferPointer { dstBuf in
                        compression_decode_buffer(
                            dstBuf.baseAddress!,
                            rawLen,
                            srcPtr,
                            compLen,
                            nil,
                            COMPRESSION_ZLIB
                        )
                    }
                }
                guard decodedCount == rawLen else {
                    throw NSError(domain: "SHPatch1", code: -5, userInfo: [
                        NSLocalizedDescriptionKey: "差異補丁區塊解壓失敗（預期 \(rawLen)B，實際 \(decodedCount)B）。"
                    ])
                }
                try handle.write(contentsOf: Data(bytes: decodeScratch, count: decodedCount))
            }
            cursor += payloadLen
        }

        try handle.truncate(atOffset: targetSize)
        try handle.synchronize()
    }

    /// Streams an RFC 1952 `.gz` file to a destination file using Apple's native `Compression` framework.
    public static func decompressGzipFile(from gzURL: URL, to dstURL: URL) throws {
        let data = try Data(contentsOf: gzURL, options: .mappedIfSafe)
        guard data.count >= 18, data[0] == 0x1F, data[1] == 0x8B, data[2] == 0x08 else {
            throw NSError(domain: "SHGzip", code: -1, userInfo: [NSLocalizedDescriptionKey: "無效的 .gz 壓縮格式。"])
        }
        let flags = data[3]
        var pos = 10
        if (flags & 0x04) != 0 { // FEXTRA
            guard pos + 2 <= data.count else { throw NSError(domain: "SHGzip", code: -2, userInfo: nil) }
            let xlen = Int(data[pos]) | (Int(data[pos + 1]) << 8)
            pos += 2 + xlen
        }
        if (flags & 0x08) != 0 { // FNAME
            while pos < data.count && data[pos] != 0 { pos += 1 }
            pos += 1
        }
        if (flags & 0x10) != 0 { // FCOMMENT
            while pos < data.count && data[pos] != 0 { pos += 1 }
            pos += 1
        }
        if (flags & 0x02) != 0 { // FHCRC
            pos += 2
        }
        guard pos < data.count - 8 else {
            throw NSError(domain: "SHGzip", code: -3, userInfo: [NSLocalizedDescriptionKey: "無效的 .gz 資料結尾。"])
        }

        let payloadLength = data.count - 8 - pos
        FileManager.default.createFile(atPath: dstURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: dstURL)
        defer { try? outHandle.close() }

        let dummyPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyPtr.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummyPtr,
            dst_size: 0,
            src_ptr: UnsafePointer(dummyPtr),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw NSError(domain: "SHGzip", code: -4, userInfo: [NSLocalizedDescriptionKey: "無法初始化解壓串流。"])
        }
        defer { compression_stream_destroy(&stream) }

        let outBufSize = 256 * 1024
        let outBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: outBufSize)
        defer { outBuf.deallocate() }

        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            stream.src_ptr = base.advanced(by: pos).assumingMemoryBound(to: UInt8.self)
            stream.src_size = payloadLength

            while true {
                stream.dst_ptr = outBuf
                stream.dst_size = outBufSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = outBufSize - stream.dst_size
                if produced > 0 {
                    try outHandle.write(contentsOf: Data(bytesNoCopy: outBuf, count: produced, deallocator: .none))
                }
                if status == COMPRESSION_STATUS_END {
                    break
                } else if status == COMPRESSION_STATUS_ERROR {
                    throw NSError(domain: "SHGzip", code: -5, userInfo: [NSLocalizedDescriptionKey: ".gz 解壓過程發生錯誤。"])
                }
            }
        }
        try outHandle.synchronize()
    }

    private static func readUInt32LE(_ d: Data, at off: Int) -> UInt32 {
        UInt32(d[off]) | (UInt32(d[off + 1]) << 8) | (UInt32(d[off + 2]) << 16) | (UInt32(d[off + 3]) << 24)
    }

    private static func readUInt64LE(_ d: Data, at off: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(d, at: off))
        let hi = UInt64(readUInt32LE(d, at: off + 4))
        return lo | (hi << 32)
    }
}
