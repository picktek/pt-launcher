import Foundation

@main struct ProfileUsageChecks {
    static func main() throws {
        try checkAccountBinding()
        checkRefreshScheduling()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func snapshot(_ state: ProfileUsageState) -> UsageSnapshot {
            guard case .available(let value) = state else { fatalError("Expected usage: \(state)") }
            return value
        }
        func unavailable(_ state: ProfileUsageState) { guard case .unavailable = state else { fatalError("Unexpected quota: \(state)") } }
        let claude = snapshot(ClaudeUsageParser.parse(["rate_limits_available": true, "rate_limits": [
            "five_hour": ["utilization": 12, "resets_at": "2027-01-15T08:00:00.123Z"],
            "seven_day": ["utilization": 74, "resets_at": "2027-01-19T08:00:00Z"],
            "seven_day_sonnet": ["utilization": 25],
            "model_scoped": [["display_name": "Sonnet", "utilization": 25], ["display_name": "Fable", "utilization": 9]]
        ]], now: now))
        precondition(claude.windows.count == 4 && claude.windows[0].remainingPercent == 88)
        precondition(claude.windows[0].resetsAt != nil && claude.windows[1].resetsAt != nil)
        precondition(claude.windows[2].resetsAt == nil && claude.capturedAt == now)
        precondition(ClaudeUsageParser.parse(["signedIn": false]) == .requiresSignIn)
        unavailable(ClaudeUsageParser.parse(["rate_limits_available": false, "rate_limits": NSNull()]))
        unavailable(ClaudeUsageParser.parse(["accountMismatch": true]))
        unavailable(ClaudeUsageParser.parse(["rate_limits_available": true, "rate_limits": ["five_hour": ["utilization": true]]]))
        precondition(ClaudeUsageParser.resetDate("bad date") == nil)
        print("PASS: Claude native usage, reset timestamps, model windows, missing limits and sign-in states")
        let desktopResult: [String: Any] = ["account": ["uuid": "account-a", "email": "current@example.com"], "rate_limits_available": true, "rate_limits": ["five_hour": ["utilization": 9], "seven_day": ["utilization": 38]]]
        let desktop = snapshot(ClaudeDesktopUsageParser.parse(desktopResult, expectedAccount: "account-a", now: now))
        precondition(desktop.source == .claudeDesktop && desktop.windows[1].remainingPercent == 62)
        unavailable(ClaudeDesktopUsageParser.parse(desktopResult, expectedAccount: "account-b"))
        precondition(ClaudeDesktopUsageParser.parse(["desktopUsageError": "keychainPermission"], expectedAccount: "account-a") == .requiresDesktopAccess)
        for error in ["sessionUnavailable", "serviceUnavailable", "accountChanged", "rateLimited"] {
            let state = ClaudeDesktopUsageParser.parse(["desktopUsageError": error], expectedAccount: "account-a")
            unavailable(state); precondition(state != .requiresSignIn)
        }
        print("PASS: desktop API readings require verified identity; permission and availability errors never claim the user is signed out")
        let window: [String: Any] = ["usedPercent": 39, "windowDurationMins": 10080, "resetsAt": now.addingTimeInterval(600).timeIntervalSince1970]
        let native = snapshot(CodexUsageParser.parse(["rateLimitsByLimitId": ["codex": ["primary": window, "secondary": NSNull()]], "rateLimits": ["primary": ["usedPercent": 0]]], now: now))
        precondition(native.windows.count == 1 && native.windows[0].title == "Weekly" && native.windows[0].remainingPercent == 61)
        precondition(!native.isStale(at: now) && native.isStale(at: now.addingTimeInterval(601)))
        precondition(snapshot(CodexUsageParser.parse(["rateLimits": ["primary": window]], now: now)).windows.count == 1)
        unavailable(CodexUsageParser.parse(["rateLimits": ["primary": NSNull()]]))
        unavailable(CodexUsageParser.parse(["rateLimits": ["primary": ["usedPercent": true]]]))
        unavailable(CodexUsageParser.parse(["rateLimits": ["primary": ["usedPercent": 120]]]))
        let multiple = snapshot(CodexUsageParser.parse(["rateLimitsByLimitId": ["codex": ["primary": window], "review": ["limitName": "Code review", "primary": window]]], now: now))
        precondition(multiple.windows.count == 2 && multiple.windows[1].title == "Code review · Weekly")
        print("PASS: Codex live windows, legacy fallback, extra buckets, missing values and reset expiry")
    }
    static func checkRefreshScheduling() {
        let captured = Date(timeIntervalSince1970: 1_800_000_000)
        let session = UsageWindow(id: "session", title: "5 hours", usedPercent: 92, resetsAt: captured.addingTimeInterval(60))
        let weekly = UsageWindow(id: "weekly", title: "Weekly", usedPercent: 42, resetsAt: captured.addingTimeInterval(86400))
        for source in [UsageSnapshot.Source.claudeDesktop, .codex] {
            let snapshot = UsageSnapshot(source: source, capturedAt: captured, windows: [session, weekly])
            let state = ProfileUsageState.available(snapshot)
            let reset = captured.addingTimeInterval(60)
            precondition(!UsageRefreshPolicy.isDue(state, lastAttempt: captured, now: captured.addingTimeInterval(59)))
            precondition(UsageRefreshPolicy.isDue(state, lastAttempt: captured, now: reset))
            precondition(!UsageRefreshPolicy.isDue(state, lastAttempt: reset, now: reset.addingTimeInterval(29)))
            precondition(session.hasReset(at: reset) && !weekly.hasReset(at: reset))
            precondition(!snapshot.isStale(at: reset), "A session reset must not mark the unexpired weekly reading stale")
            // Some providers keep returning the last reset for an idle account.
            // The next response must return to normal polling, not a 30-second loop.
            let reread = ProfileUsageState.available(.init(source: source, capturedAt: reset, windows: [session, weekly]))
            precondition(!UsageRefreshPolicy.isDue(reread, lastAttempt: reset, now: reset.addingTimeInterval(30)))
            precondition(!UsageRefreshPolicy.isDue(reread, lastAttempt: reset, now: reset.addingTimeInterval(299)))
            precondition(UsageRefreshPolicy.isDue(reread, lastAttempt: reset, now: reset.addingTimeInterval(300)))
            precondition(snapshot.isStale(at: captured.addingTimeInterval(7 * 60)))
            precondition(UsageRefreshPolicy.isDue(state, lastAttempt: captured, now: captured.addingTimeInterval(7 * 60)))
        }
        precondition(UsageRefreshPolicy.isDue(nil, lastAttempt: nil, now: captured))
        precondition(!UsageRefreshPolicy.isDue(.unavailable("Offline"), lastAttempt: captured, now: captured.addingTimeInterval(30)))
        precondition(UsageRefreshPolicy.isDue(.unavailable("Offline"), lastAttempt: captured, now: captured.addingTimeInterval(300)))
        print("PASS: both providers refresh after five minutes or a crossed reset; old reset responses and failed checks stay rate limited")
    }
    static func checkAccountBinding() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PT-Usage-Identity-" + UUID().uuidString)
        let desktop = root.appendingPathComponent("desktop"), code = root.appendingPathComponent("code")
        try fm.createDirectory(at: desktop, withIntermediateDirectories: true)
        try fm.createDirectory(at: code, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func write(_ object: [String: Any], to url: URL) throws { try JSONSerialization.data(withJSONObject: object).write(to: url) }
        let current = code.appendingPathComponent(".claude.json"), legacy = code.appendingPathComponent(".config.json")
        try write(["lastKnownAccountUuid": "account-a"], to: desktop.appendingPathComponent("config.json"))
        try write(["oauthAccount": ["accountUuid": "account-a", "organizationUuid": "org", "emailAddress": "current@example.com"]], to: current)
        try write(["oauthAccount": ["accountUuid": "account-a", "organizationUuid": "old-org", "emailAddress": "old@example.com"]], to: legacy)
        precondition(ProfileIdentity.currentEmail(desktop: desktop, code: code) == .resolved("current@example.com"))
        precondition(ClaudeUsageIdentity.read(desktop: desktop, code: code)?.email == "current@example.com")
        precondition(ClaudeUsageIdentity.read(desktop: desktop, code: code)?.organization == "org")
        try write(["lastKnownAccountUuid": "account-b"], to: desktop.appendingPathComponent("config.json"))
        precondition(ProfileIdentity.currentEmail(desktop: desktop, code: code) == .resolved(nil))
        precondition(ClaudeUsageIdentity.read(desktop: desktop, code: code) == nil)
        for invalid in ["bad@address", "bad\n@example.com", "a@b.com\u{202E}", String(repeating: "x", count: 255) + "@example.com"] {
            precondition(ProfileIdentity.email(in: ["emailAddress": invalid]) == nil)
        }
        precondition(ProfileIdentity.email(in: ["email": " valid@example.com "]) == "valid@example.com")
        print("PASS: email and usage select the same account metadata; switches and malformed addresses cannot inherit quota")
    }
}
