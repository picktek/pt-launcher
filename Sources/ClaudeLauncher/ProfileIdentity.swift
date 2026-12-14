import Foundation

/// Reads only small account-metadata objects. Never scans conversations, cookies,
/// credentials, logs, or arbitrary nested email fields.
enum ProfileIdentity {
    enum EmailRead: Equatable {
        /// A temporary read failure must not erase the last known identity.
        case unavailable
        /// A readable account change or sign-out may deliberately clear it.
        case resolved(String?)
    }
    struct Identity: Equatable {
        let email: String?
        let name: String?
        var label: String { email ?? name ?? "My Claude" }
    }

    static func detect(desktop: URL, code: URL?, legacySettings: URL?) -> Identity? {
        let config = json(desktop.appendingPathComponent("config.json")) ?? [:]
        let activeID = clean(config["lastKnownAccountUuid"] as? String)
        for key in ["account", "currentAccount", "oauthAccount"] {
            if let account = config[key] as? [String: Any], matches(account, activeID: activeID), let identity = identity(account) { return identity }
        }
        // Desktop records its active account UUID. Code records the corresponding
        // email in oauthAccount; use it only when it agrees with Desktop's identity.
        guard let activeID else { return nil }
        return codeAccount(activeID: activeID, code: code, legacySettings: legacySettings).flatMap(identity)
    }

    static func codeAccount(activeID: String, code: URL?, legacySettings: URL? = nil) -> [String: Any]? {
        // Current CLI metadata wins over older settings. Identity and usage must
        // use this same order and the same Desktop account binding.
        let sources = [code?.appendingPathComponent(".claude.json"), code?.appendingPathComponent(".config.json"), legacySettings].compactMap { $0 }
        for source in sources {
            guard let account = json(source)?["oauthAccount"] as? [String: Any], matches(account, activeID: activeID) else { continue }
            if identity(account) != nil { return account }
        }
        return nil
    }

    static func currentEmail(desktop: URL, code: URL) -> EmailRead {
        guard let config = json(desktop.appendingPathComponent("config.json")) else { return .unavailable }
        // Code may still be signed in after Desktop signs out. Only attach its
        // email when Desktop identifies the same account.
        guard clean(config["lastKnownAccountUuid"] as? String) != nil ||
                ["account", "currentAccount", "oauthAccount"].contains(where: { config[$0] is [String: Any] }) else {
            return .resolved(nil)
        }
        return .resolved(detect(desktop: desktop, code: code, legacySettings: nil)?.email)
    }
    private static func matches(_ account: [String: Any], activeID: String?) -> Bool {
        guard let activeID else { return true }
        let candidate = account["accountUuid"] as? String ?? account["account_uuid"] as? String ?? account["uuid"] as? String
        return candidate?.lowercased() == activeID.lowercased()
    }
    private static func json(_ url: URL) -> [String: Any]? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber, size.intValue <= 2 * 1024 * 1024,
              let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object as? [String: Any]
    }
    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let filtered = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }
        let text = String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(254))
    }
    private static func identity(_ account: [String: Any]) -> Identity? {
        let email = email(in: account)
        let name = clean(account["displayName"] as? String ?? account["display_name"] as? String ?? account["fullName"] as? String ?? account["full_name"] as? String)
        guard email != nil || name != nil else { return nil }
        return Identity(email: email, name: name)
    }
    static func email(in account: [String: Any]) -> String? {
        guard let raw = account["emailAddress"] as? String ?? account["email_address"] as? String ?? account["email"] as? String,
              raw.count <= 254, raw.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }) else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.range(of: #"^[^\s@/\\]+@[^\s@/\\]+\.[^\s@/\\]+$"#, options: .regularExpression) == nil ? nil : value
    }
}
