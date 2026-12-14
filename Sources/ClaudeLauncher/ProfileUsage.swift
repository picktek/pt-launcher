import Foundation
import CoreFoundation

struct UsageWindow: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let usedPercent: Double
    var resetsAt: Date?
    var remainingPercent: Int { Int(max(0, 100 - usedPercent).rounded(.down)) }
    func hasReset(at now: Date) -> Bool { resetsAt.map { $0 <= now } ?? false }
}

struct UsageSnapshot: Equatable, Sendable {
    enum Source: Sendable { case claude, claudeDesktop, codex }
    let source: Source
    let capturedAt: Date
    let windows: [UsageWindow]
    func isStale(at now: Date) -> Bool {
        now.timeIntervalSince(capturedAt) > 6 * 60
    }
}

enum ProfileUsageState: Equatable, Sendable {
    case available(UsageSnapshot)
    case unavailable(String)
    case requiresSignIn
    case requiresDesktopAccess
    static let pending = Self.unavailable("Usage hasn’t been checked yet")
}

enum UsageRefreshPolicy {
    static func isDue(_ state: ProfileUsageState?, lastAttempt: Date?, now: Date = Date()) -> Bool {
        let elapsed = now.timeIntervalSince(lastAttempt ?? .distantPast)
        guard elapsed >= 30 else { return false }
        if case .available(let snapshot) = state,
           snapshot.windows.contains(where: { window in
               // A reset crossed since the reading needs a new check. A provider
               // still returning an old reset must not cause repeated requests.
               window.resetsAt.map { $0 > snapshot.capturedAt && $0 <= now } ?? false
           }) { return true }
        return elapsed >= 5 * 60
    }
}

enum ClaudeDesktopUsageParser {
    static func parse(_ result: [String: Any], expectedAccount: String, now: Date = Date()) -> ProfileUsageState {
        if let error = result["desktopUsageError"] as? String {
            switch error {
            case "keychainPermission": return .requiresDesktopAccess
            case "accountChanged", "accountMismatch": return .unavailable("Account changed · check again")
            case "sessionRejected": return .unavailable("Desktop session needs refreshing · open Claude")
            case "sessionUnavailable": return .unavailable("Desktop session unavailable · open this profile")
            case "rateLimited": return .unavailable("Claude asked us to wait · retrying later")
            default: return .unavailable("Desktop usage unavailable · try again")
            }
        }
        guard let account = result["account"] as? [String: Any],
              UsageJSON.identifier(account["uuid"]) == expectedAccount.lowercased(), ProfileIdentity.email(in: account) != nil else {
            return .unavailable("Usage account could not be verified")
        }
        guard case .available(let native) = ClaudeUsageParser.parse(result, now: now) else {
            return .unavailable("Claude hasn’t reported plan limits")
        }
        return .available(UsageSnapshot(source: .claudeDesktop, capturedAt: native.capturedAt, windows: native.windows))
    }
}

struct ClaudeUsageIdentity: Equatable {
    let account: String
    let organization: String
    let email: String
    static func read(desktop: URL, code: URL) -> Self? {
        guard let desktopConfig = UsageJSON.object(desktop.appendingPathComponent("config.json")),
              let account = UsageJSON.identifier(desktopConfig["lastKnownAccountUuid"]) else { return nil }
        guard let oauth = ProfileIdentity.codeAccount(activeID: account, code: code),
              let org = UsageJSON.identifier(oauth["organizationUuid"] ?? oauth["organization_uuid"]),
              let email = ProfileIdentity.email(in: oauth) else { return nil }
        return Self(account: account, organization: org, email: email.lowercased())
    }
}

enum ClaudeUsageParser {
    static func parse(_ result: [String: Any], now: Date = Date()) -> ProfileUsageState {
        if result["signedIn"] as? Bool == false { return .requiresSignIn }
        if result["accountMismatch"] as? Bool == true { return .unavailable("Claude Code is signed into a different account") }
        guard result["rate_limits_available"] as? Bool == true, let limits = result["rate_limits"] as? [String: Any] else {
            return .unavailable("Claude Code hasn’t reported plan limits")
        }
        var windows: [UsageWindow] = []
        for (key, title) in [("five_hour", "5 hours"), ("seven_day", "Weekly"), ("seven_day_opus", "Opus · weekly"), ("seven_day_sonnet", "Sonnet · weekly"), ("seven_day_oauth_apps", "Apps · weekly"), ("seven_day_cowork", "Cowork · weekly")] {
            guard let limit = limits[key] as? [String: Any], let percent = UsageJSON.percent(limit["utilization"]) else { continue }
            windows.append(UsageWindow(id: key, title: title, usedPercent: percent, resetsAt: resetDate(limit["resets_at"])))
        }
        for limit in (limits["model_scoped"] as? [[String: Any]] ?? []).prefix(16) {
            guard let title = UsageJSON.label(limit["display_name"]), let percent = UsageJSON.percent(limit["utilization"]) else { continue }
            let id = "seven_day_" + title.lowercased().replacingOccurrences(of: " ", with: "_")
            guard !windows.contains(where: { $0.id == id }) else { continue }
            windows.append(UsageWindow(id: id, title: title + " · weekly", usedPercent: percent, resetsAt: resetDate(limit["resets_at"])))
        }
        guard !windows.isEmpty else { return .unavailable("Claude Code hasn’t reported plan limits") }
        return .available(UsageSnapshot(source: .claude, capturedAt: now, windows: windows))
    }
    static func resetDate(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

enum CodexUsageParser {
    static func parse(_ result: [String: Any], now: Date = Date()) -> ProfileUsageState {
        let buckets: [(String, [String: Any])]
        if let map = result["rateLimitsByLimitId"] as? [String: [String: Any]], !map.isEmpty {
            buckets = map.sorted { a, b in a.key == "codex" ? b.key != "codex" : b.key == "codex" ? false : a.key < b.key }
        } else if let legacy = result["rateLimits"] as? [String: Any] {
            buckets = [("codex", legacy)]
        } else { return .unavailable("No usage limits reported for this account") }
        var windows: [UsageWindow] = []
        for (id, bucket) in buckets.prefix(16) {
            let bucketTitle = UsageJSON.label(bucket["limitName"]) ?? UsageJSON.label(id) ?? "Codex"
            for key in ["primary", "secondary"] {
                guard let value = bucket[key] as? [String: Any], let percent = UsageJSON.percent(value["usedPercent"]) else { continue }
                let duration = UsageJSON.number(value["windowDurationMins"])
                let title = duration.map(windowTitle) ?? (key == "primary" ? "Usage" : "Other limit")
                let reset = UsageJSON.number(value["resetsAt"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                windows.append(UsageWindow(id: id + ":" + key, title: id == "codex" ? title : bucketTitle + " · " + title, usedPercent: percent, resetsAt: reset))
            }
        }
        guard !windows.isEmpty else { return .unavailable("No usage limits reported for this account") }
        return .available(UsageSnapshot(source: .codex, capturedAt: now, windows: windows))
    }
    static func windowTitle(_ minutes: Double) -> String {
        if minutes == 10080 { return "Weekly" }
        if minutes == 1440 { return "Daily" }
        if minutes > 0, minutes.truncatingRemainder(dividingBy: 60) == 0 { return "\(Int(min(minutes / 60, 100000))) hours" }
        if minutes > 0 { return "\(Int(min(minutes, 100000))) minutes" }
        return "Usage"
    }
}

enum UsageJSON {
    static func object(_ url: URL) -> [String: Any]? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), attrs[.type] as? FileAttributeType == .typeRegular,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 2 * 1024 * 1024 + 1), data.count <= 2 * 1024 * 1024 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }
    static func percent(_ value: Any?) -> Double? {
        guard let value = number(value), value >= 0, value <= 100 else { return nil }
        return value
    }
    static func identifier(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty, value.count <= 256 else { return nil }
        return value.lowercased()
    }
    static func label(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let text = String(String.UnicodeScalarView(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format })).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(60))
    }
}
