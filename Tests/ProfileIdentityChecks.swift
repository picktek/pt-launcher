import Foundation

@main
struct IdentityChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("claude-identity-tests-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let desktop = root.appendingPathComponent("desktop")
        try fm.createDirectory(at: desktop, withIntermediateDirectories: true)
        let legacy = root.appendingPathComponent(".claude.json")
        func write(_ object: [String: Any], _ url: URL) throws { try JSONSerialization.data(withJSONObject: object).write(to: url) }
        func detect() -> ProfileIdentity.Identity? { ProfileIdentity.detect(desktop: desktop, code: nil, legacySettings: legacy) }
        try write(["lastKnownAccountUuid": "account-1"], desktop.appendingPathComponent("config.json"))
        try write(["oauthAccount": ["accountUuid": "account-1", "emailAddress": "alex@example.com", "displayName": "Alex"]], legacy)
        precondition(detect()?.label == "alex@example.com")
        print("PASS: matching Desktop and Code account IDs produce the email as profile name")
        try write(["oauthAccount": ["accountUuid": "other-account", "emailAddress": "other@example.com"]], legacy)
        precondition(detect() == nil)
        print("PASS: a different Code account cannot rename the Desktop profile")
        try write(["account": ["uuid": "account-1", "display_name": " Alex\u{202e}\n "]], desktop.appendingPathComponent("config.json"))
        precondition(detect()?.label == "Alex")
        print("PASS: account display name is used when email is missing, with control characters removed")
        try write(["mcpServers": ["contact": ["email": "unrelated@example.com"]]], desktop.appendingPathComponent("config.json"))
        try write(["projects": ["/tmp": ["email": "wrong@example.com"]]], legacy)
        precondition(detect() == nil)
        print("PASS: unrelated nested email fields are ignored")
        try "{broken".write(to: legacy, atomically: true, encoding: .utf8)
        precondition(detect() == nil)
        print("PASS: missing or corrupt metadata safely falls back to a generic profile name")
        let code = root.appendingPathComponent("code")
        try fm.createDirectory(at: code, withIntermediateDirectories: true)
        let accountFile = code.appendingPathComponent(".claude.json")
        try write(["lastKnownAccountUuid": "account-1"], desktop.appendingPathComponent("config.json"))
        try write(["oauthAccount": ["accountUuid": "account-1", "emailAddress": "signed-in@example.com"]], accountFile)
        precondition(ProfileIdentity.currentEmail(desktop: desktop, code: code) == .resolved("signed-in@example.com"))
        print("PASS: a profile created without email discovers the account after sign-in")
        try write(["lastKnownAccountUuid": "account-2"], desktop.appendingPathComponent("config.json"))
        precondition(ProfileIdentity.currentEmail(desktop: desktop, code: code) == .resolved(nil))
        try write(["oauthAccount": ["accountUuid": "account-2", "emailAddress": "new-account@example.com"]], accountFile)
        precondition(ProfileIdentity.currentEmail(desktop: desktop, code: code) == .resolved("new-account@example.com"))
        print("PASS: switching Desktop accounts clears the old email until matching metadata arrives")
        try write([:], desktop.appendingPathComponent("config.json"))
        precondition(ProfileIdentity.currentEmail(desktop: desktop, code: code) == .resolved(nil))
        print("PASS: stale Code metadata cannot label a signed-out Desktop profile")
        try "{partial".write(to: desktop.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        precondition(ProfileIdentity.currentEmail(desktop: desktop, code: code) == .unavailable)
        print("PASS: temporary unreadable Desktop metadata preserves the previous email")
    }
}
