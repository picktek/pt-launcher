import Foundation
import CommonCrypto
import CryptoKit
import SQLite3

@main struct ClaudeDesktopUsageChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PT-Desktop-Usage-" + UUID().uuidString).resolvingSymlinksInPath()
        let desktop = root.appendingPathComponent("desktop")
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let account = UUID().uuidString.lowercased(), org = UUID().uuidString.lowercased()
        func config(_ id: String) throws { try JSONSerialization.data(withJSONObject: ["lastKnownAccountUuid": id]).write(to: desktop.appendingPathComponent("config.json")) }
        try config(account)
        var db: OpaquePointer?
        precondition(sqlite3_open(desktop.appendingPathComponent("Cookies").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ value: String) { precondition(sqlite3_exec(db, value, nil, nil, nil) == SQLITE_OK) }
        sql("CREATE TABLE meta (key TEXT,value TEXT); INSERT INTO meta VALUES ('version','24'); CREATE TABLE cookies(host_key TEXT,name TEXT,path TEXT,value TEXT,encrypted_value BLOB,expires_utc INTEGER)")
        let key = Data(repeating: 7, count: 16)
        func encrypted(_ value: String, host: String = ".claude.ai", modern: Bool = true) -> Data {
            var data = modern ? Data(SHA256.hash(data: Data(host.utf8))) : Data()
            data.append(Data(value.utf8))
            var bytes = Data(count: data.count + 16), length = 0
            let capacity = bytes.count, iv = [UInt8](repeating: 32, count: 16)
            let result = bytes.withUnsafeMutableBytes { output in
                data.withUnsafeBytes { input in key.withUnsafeBytes { keyBytes in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), keyBytes.baseAddress, 16, iv, input.baseAddress, data.count, output.baseAddress, capacity, &length)
                } }
            }
            precondition(result == kCCSuccess); bytes.count = length
            return Data("v10".utf8) + bytes
        }
        func cookie(_ name: String, value: String, host: String = ".claude.ai") {
            let cipher = encrypted(value, host: host).map { String(format: "%02x", $0) }.joined()
            sql("INSERT INTO cookies VALUES ('\(host)','\(name)','/','',X'\(cipher)',0)")
        }
        cookie("sessionKey", value: "sk-ant-fixture-session")
        cookie("lastActiveOrg", value: org)
        cookie("sessionKey", value: "sk-ant-unrelated", host: "unrelated.example")
        let session = try ClaudeDesktopUsageReader.readSession(desktop) { key }
        precondition(session.key == "sk-ant-fixture-session" && session.organization == org)
        let legacy = try ClaudeDesktopUsageReader.decrypt(encrypted("legacy", modern: false), host: ".claude.ai", version: 23, key: key)
        precondition(legacy == "legacy")
        do { _ = try ClaudeDesktopUsageReader.decrypt(encrypted("secret"), host: "claude.ai", version: 24, key: key); fatalError("Accepted wrong host hash") } catch DesktopUsageError.cookieFormat { }
        print("PASS: Chromium legacy and current cookies; exact-host filtering and domain-hash validation")
        let info: [String: Any] = ["uuid": account, "email_address": "current@example.com", "memberships": [["organization": ["uuid": org]]]]
        var requested: [String] = []
        let result = try await ClaudeDesktopUsageReader.fetch(desktop: desktop, expected: account, allowPrompt: false, keyLookup: { key }) { path, token in
            precondition(token == "sk-ant-fixture-session")
            requested.append(path)
            if path == "/api/account" { return info }
            return ["five_hour": ["utilization": 9, "resets_at": "2027-01-15T08:00:00Z"], "seven_day": ["utilization": 38], "secret": "never return this"]
        }
        precondition(requested == ["/api/account", "/api/organizations/\(org)/usage"])
        let output = try JSONSerialization.data(withJSONObject: result)
        let text = String(data: output, encoding: .utf8)!
        precondition(!text.contains("sk-ant") && !text.contains("never return"))
        precondition((result["account"] as? [String: String])?["email"] == "current@example.com")
        print("PASS: server identity verified before usage; credentials and unrelated response data never leave reader")
        for bad in ["wrong-account", "wrong-organization"] {
            var calls = 0
            do {
                _ = try await ClaudeDesktopUsageReader.fetch(desktop: desktop, expected: account, allowPrompt: false, keyLookup: { key }) { _, _ in
                    calls += 1
                    var changed = info
                    if bad == "wrong-account" { changed["uuid"] = UUID().uuidString }
                    else { changed["memberships"] = [] }
                    return changed
                }
                fatalError("Accepted mismatched identity")
            } catch { precondition(calls == 1) }
        }
        do {
            _ = try await ClaudeDesktopUsageReader.fetch(desktop: desktop, expected: account, allowPrompt: false, keyLookup: { key }) { path, _ in
                if path == "/api/account" { return info }
                try config(UUID().uuidString)
                return ["five_hour": ["utilization": 1]]
            }
            fatalError("Accepted account switch")
        } catch DesktopUsageError.accountChanged { }
        try config(account)
        do {
            _ = try await ClaudeDesktopUsageReader.fetch(desktop: desktop, expected: account, allowPrompt: false, keyLookup: { key }) { path, _ in
                if path == "/api/account" { return info }
                sql("DELETE FROM cookies WHERE name='sessionKey' AND host_key='.claude.ai'")
                cookie("sessionKey", value: "sk-ant-rotated")
                return ["five_hour": ["utilization": 1]]
            }
            fatalError("Accepted session rotation")
        } catch DesktopUsageError.accountChanged { }
        cookie("sessionKey", value: "sk-ant-ambiguous", host: "claude.ai")
        do { _ = try ClaudeDesktopUsageReader.readSession(desktop) { key }; fatalError("Accepted ambiguous sessions") } catch DesktopUsageError.sessionUnavailable { }
        print("PASS: mismatched accounts, workspace changes, account switches, session rotation and ambiguous sessions fail closed")
        let normalized = ClaudeDesktopUsageReader.normalize(["five_hour": ["utilization": true], "seven_day": ["utilization": 101]])
        precondition(normalized.isEmpty)
    }
}
