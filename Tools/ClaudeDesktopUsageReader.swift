import Foundation
import Security
import LocalAuthentication
import CommonCrypto
import CryptoKit
import SQLite3

// Fixed Claude Desktop account/usage reader. Session material stays in memory;
// only verified identity and normalized limits leave this process. The web API
// is the same private endpoint used by Claude Desktop (also used by CodexBar).
// No browser discovery, Keychain writes, token refresh, or UI automation.
enum DesktopUsageError: String, Error {
    case invalidProfile, accountChanged, sessionUnavailable, keychainPermission, cookieFormat
    case serviceUnavailable, sessionRejected, rateLimited, accountMismatch, organizationUnavailable
}

struct DesktopSession: Equatable {
    let key: String
    let organization: String
}

enum ClaudeDesktopUsageReader {
    static func activeAccount(_ desktop: URL) -> String? {
        guard let data = try? Data(contentsOf: desktop.appendingPathComponent("config.json")), data.count <= 2_097_152,
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = config["lastKnownAccountUuid"] as? String, UUID(uuidString: id) != nil else { return nil }
        return id.lowercased()
    }
    static func storageKey(allowPrompt: Bool) throws -> Data {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Safe Storage", kSecAttrAccount as String: "Claude Key",
            kSecMatchLimit as String: kSecMatchLimitOne, kSecReturnData as String: true]
        if !allowPrompt {
            let context = LAContext(); context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess, let password = value as? Data else {
            throw DesktopUsageError.keychainPermission
        }
        let salt = Array("saltysalt".utf8)
        var key = Data(count: 16)
        let status = key.withUnsafeMutableBytes { target in
            password.withUnsafeBytes { secret in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret.bindMemory(to: Int8.self).baseAddress,
                    password.count, salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                    target.bindMemory(to: UInt8.self).baseAddress, 16)
            }
        }
        guard status == kCCSuccess else { throw DesktopUsageError.cookieFormat }
        return key
    }
    static func decrypt(_ bytes: Data, host: String, version: Int, key: Data) throws -> String {
        guard bytes.starts(with: Data("v10".utf8)), bytes.count > 3, (bytes.count - 3) % 16 == 0 else { throw DesktopUsageError.cookieFormat }
        let ciphertext = bytes.dropFirst(3), iv = [UInt8](repeating: 32, count: 16)
        var plaintext = Data(count: ciphertext.count + 16), written = 0
        let capacity = plaintext.count
        let status = plaintext.withUnsafeMutableBytes { output in
            ciphertext.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress, key.count, iv, input.baseAddress, ciphertext.count,
                        output.baseAddress, capacity, &written)
                }
            }
        }
        guard status == kCCSuccess else { throw DesktopUsageError.cookieFormat }
        plaintext.count = written
        if version >= 24 {
            let hash = Data(SHA256.hash(data: Data(host.utf8)))
            guard plaintext.starts(with: hash) else { throw DesktopUsageError.cookieFormat }
            plaintext = plaintext.dropFirst(hash.count)
        }
        guard let result = String(data: plaintext, encoding: .utf8) else { throw DesktopUsageError.cookieFormat }
        return result
    }
    static func readSession(_ desktop: URL, keyProvider: () throws -> Data) throws -> DesktopSession {
        let fm = FileManager.default
        let candidates = [desktop.appendingPathComponent("Network/Cookies"), desktop.appendingPathComponent("Cookies")]
        guard let path = candidates.first(where: { fm.fileExists(atPath: $0.path) }), path.resolvingSymlinksInPath() == path.standardizedFileURL else {
            throw DesktopUsageError.sessionUnavailable
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db); throw DesktopUsageError.sessionUnavailable
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw DesktopUsageError.sessionUnavailable }
        defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
        var schema: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key='version'", -1, &schema, nil) == SQLITE_OK else { throw DesktopUsageError.cookieFormat }
        defer { sqlite3_finalize(schema) }
        guard sqlite3_step(schema) == SQLITE_ROW else { throw DesktopUsageError.cookieFormat }
        let version = Int(sqlite3_column_int(schema, 0))
        var statement: OpaquePointer?
        // Only the exact Claude host and two session-routing fields are read.
        let sql = "SELECT host_key,name,value,encrypted_value,expires_utc FROM cookies WHERE host_key IN ('claude.ai','.claude.ai') AND path='/' AND name IN ('sessionKey','lastActiveOrg') LIMIT 12"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw DesktopUsageError.cookieFormat }
        defer { sqlite3_finalize(statement) }
        var values: [String: Set<String>] = [:], secret: Data?
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            func text(_ index: Int32) -> String { sqlite3_column_text(statement, index).map { String(cString: $0) } ?? "" }
            let host = text(0), name = text(1), plain = text(2)
            let expires = sqlite3_column_int64(statement, 4)
            let expired = expires > 0 && Double(expires) / 1_000_000 - 11_644_473_600 <= Date().timeIntervalSince1970
            if !expired {
                let value: String
                if !plain.isEmpty { value = plain }
                else {
                    let count = Int(sqlite3_column_bytes(statement, 3))
                    guard count > 0, count <= 16_384, let bytes = sqlite3_column_blob(statement, 3) else { throw DesktopUsageError.cookieFormat }
                    if secret == nil { secret = try keyProvider() }
                    value = try decrypt(Data(bytes: bytes, count: count), host: host, version: version, key: secret!)
                }
                values[name, default: []].insert(value)
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw DesktopUsageError.sessionUnavailable }
        guard let sessions = values["sessionKey"], sessions.count == 1, let session = sessions.first,
              session.hasPrefix("sk-ant-"), session.count < 8192,
              session.unicodeScalars.allSatisfy({ $0.isASCII && !CharacterSet.controlCharacters.contains($0) && $0 != ";" }),
              let organizations = values["lastActiveOrg"], organizations.count == 1, let organization = organizations.first,
              UUID(uuidString: organization) != nil else { throw DesktopUsageError.sessionUnavailable }
        return DesktopSession(key: session, organization: organization.lowercased())
    }
    static func verifiedAccount(_ object: [String: Any], expected: String, organization: String) throws -> String {
        guard (object["uuid"] as? String)?.lowercased() == expected.lowercased() else { throw DesktopUsageError.accountMismatch }
        guard let email = object["email_address"] as? String, email.count <= 254,
              email.range(of: #"^[^\s@/\\]+@[^\s@/\\]+\.[^\s@/\\]+$"#, options: .regularExpression) != nil,
              email.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }) else { throw DesktopUsageError.accountMismatch }
        guard let memberships = object["memberships"] as? [[String: Any]], memberships.contains(where: {
            (($0["organization"] as? [String: Any])?["uuid"] as? String)?.lowercased() == organization.lowercased()
        }) else { throw DesktopUsageError.organizationUnavailable }
        return email
    }
    static func fetch(desktop: URL, expected: String, allowPrompt: Bool,
                      keyLookup: (() throws -> Data)? = nil,
                      request: ((String, String) async throws -> [String: Any])? = nil) async throws -> [String: Any] {
        guard desktop.path.hasPrefix("/"), desktop.lastPathComponent == "desktop", desktop.resolvingSymlinksInPath() == desktop.standardizedFileURL,
              UUID(uuidString: expected) != nil else { throw DesktopUsageError.invalidProfile }
        guard activeAccount(desktop) == expected.lowercased() else { throw DesktopUsageError.accountChanged }
        var key: Data?
        func obtainKey() throws -> Data {
            if let key { return key }
            let loaded = try keyLookup?() ?? storageKey(allowPrompt: allowPrompt); key = loaded; return loaded
        }
        let session = try readSession(desktop, keyProvider: obtainKey)
        let transport = ClaudeUsageHTTP(sessionKey: session.key)
        defer { transport.session.invalidateAndCancel() }
        func get(_ path: String) async throws -> [String: Any] {
            if let request { return try await request(path, session.key) }
            return try await transport.object(path: path)
        }
        let account = try await get("/api/account")
        let email = try verifiedAccount(account, expected: expected, organization: session.organization)
        let usage = try await get("/api/organizations/\(session.organization)/usage")
        // Reject a sign-out, account/workspace switch or session rotation during the request.
        guard activeAccount(desktop) == expected.lowercased(), try readSession(desktop, keyProvider: obtainKey) == session else { throw DesktopUsageError.accountChanged }
        let safe = normalize(usage)
        return ["source": "desktop", "account": ["uuid": expected.lowercased(), "email": email, "organization": session.organization],
            "rate_limits_available": true, "rate_limits": safe]
    }
    static func normalize(_ usage: [String: Any]) -> [String: Any] {
        // Forward only quota percentages, reset times, and bounded display names.
        var output: [String: Any] = [:]
        for name in ["five_hour", "seven_day", "seven_day_opus", "seven_day_sonnet", "seven_day_oauth_apps", "seven_day_cowork"] {
            if let window = usage[name] as? [String: Any], let value = validPercent(window["utilization"]) {
                var normalized: [String: Any] = ["utilization": value]
                if let reset = window["resets_at"] as? String, reset.count < 80 { normalized["resets_at"] = reset }
                output[name] = normalized
            }
        }
        var scoped: [[String: Any]] = []
        for item in (usage["limits"] as? [[String: Any]] ?? []).prefix(32) {
            guard let percent = validPercent(item["percent"]), let kind = item["kind"] as? String else { continue }
            let group = item["group"] as? String
            let scope = item["scope"] as? [String: Any]
            let model = (scope?["model"] as? [String: Any])?["display_name"] as? String
            let surface = (scope?["surface"] as? [String: Any])?["display_name"] as? String
            var window: [String: Any] = ["utilization": percent]
            if let reset = item["resets_at"] as? String, reset.count < 80 { window["resets_at"] = reset }
            if kind == "five_hour" && group == "all" { output["five_hour"] = window }
            else if kind == "seven_day" && group == "all" { output["seven_day"] = window }
            else if kind == "seven_day", let name = model ?? surface, name.count <= 80 { window["display_name"] = name; scoped.append(window) }
        }
        if !scoped.isEmpty { output["model_scoped"] = scoped }
        return output
    }
    static func validPercent(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite, (0...100).contains(n.doubleValue) else { return nil }
        return n.doubleValue
    }
}

final class ClaudeUsageHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let sessionKey: String
    lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15; configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()
    init(sessionKey: String) { self.sessionKey = sessionKey }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // Never forward a desktop session to another URL.
    }
    func object(path: String) async throws -> [String: Any] {
        guard path == "/api/account" || path.range(of: #"^/api/organizations/[a-f0-9-]{36}/usage$"#, options: .regularExpression) != nil else { throw DesktopUsageError.serviceUnavailable }
        var request = URLRequest(url: URL(string: "https://claude.ai" + path)!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("sessionKey=" + sessionKey, forHTTPHeaderField: "Cookie")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw DesktopUsageError.serviceUnavailable }
        if http.statusCode == 401 { throw DesktopUsageError.sessionRejected }
        if http.statusCode == 429 { throw DesktopUsageError.rateLimited }
        guard http.statusCode == 200 else { throw DesktopUsageError.serviceUnavailable }
        var data = Data()
        for try await byte in bytes { data.append(byte); if data.count > 1_048_576 { throw DesktopUsageError.serviceUnavailable } }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw DesktopUsageError.serviceUnavailable }
        return object
    }
}

#if !DESKTOP_USAGE_TESTS
@main struct DesktopUsageMain {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let result: [String: Any]
        do {
            guard args.count == 3, ["background", "interactive"].contains(args[2]) else { throw DesktopUsageError.invalidProfile }
            // Inheritance carries static entitlements. The parent's implicit
            // bookmark transfers its active, user-selected folder permission.
            var bookmark = Data()
            while let bytes = try FileHandle.standardInput.read(upToCount: 65_537 - bookmark.count), !bytes.isEmpty {
                bookmark.append(bytes)
                guard bookmark.count <= 65_536 else { throw DesktopUsageError.invalidProfile }
            }
            var stale = false
            let desktop = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
            defer { desktop.stopAccessingSecurityScopedResource() }
            guard !stale, desktop.resolvingSymlinksInPath().standardizedFileURL.path == args[0] else { throw DesktopUsageError.invalidProfile }
            result = try await ClaudeDesktopUsageReader.fetch(desktop: desktop, expected: args[1], allowPrompt: args[2] == "interactive")
        } catch let error as DesktopUsageError { result = ["desktopUsageError": error.rawValue] }
        catch { result = ["desktopUsageError": "serviceUnavailable"] }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), let output = String(data: data, encoding: .utf8) { print(output) }
    }
}
#endif
