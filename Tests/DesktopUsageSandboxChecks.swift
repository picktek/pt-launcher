import Foundation

@main struct DesktopUsageSandboxChecks {
    static func main() async throws {
        let fm = FileManager.default
        let resources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
        // Run once before sandbox signing to prepare a fictional folder outside
        // the container and a transferable grant, then run the signed host.
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--prepare-fixture" {
            let desktop = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("desktop")
            try fm.createDirectory(at: desktop, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["lastKnownAccountUuid": "11111111-2222-3333-4444-555555555555"]).write(to: desktop.appendingPathComponent("config.json"))
            try desktop.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil).write(to: resources.appendingPathComponent("fixture.bookmark"))
            try desktop.path.write(to: resources.appendingPathComponent("fixture.path"), atomically: true, encoding: .utf8)
            return
        }
        let path = try String(contentsOf: resources.appendingPathComponent("fixture.path"), encoding: .utf8)
        precondition((try? Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("config.json"))) == nil, "Fixture must be outside the parent's initial sandbox")
        var stale = false
        let desktop = try URL(resolvingBookmarkData: Data(contentsOf: resources.appendingPathComponent("fixture.bookmark")), options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        defer { desktop.stopAccessingSecurityScopedResource() }
        let account = "11111111-2222-3333-4444-555555555555"
        let marker = try Data(contentsOf: desktop.appendingPathComponent("config.json"))
        precondition(String(data: marker, encoding: .utf8)!.contains(account))
        guard let reader = Bundle.main.url(forAuxiliaryExecutable: "ClaudeDesktopUsageReader") else { fatalError("Missing helper") }
        let raw = try await DesktopUsageProcess.read(reader: reader, desktop: desktop, account: account, allowPrompt: false)
        let result = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: String]
        // No cookies exist, so no Keychain/network is used. Reading this marker
        // proves the sandboxed reader receives the external folder's grant.
        precondition(result == ["desktopUsageError": "sessionUnavailable"], "The helper did not inherit the parent's profile access: \(result)")
        let mismatch = try await DesktopUsageProcess.read(reader: reader, desktop: desktop, account: UUID().uuidString, allowPrompt: false)
        precondition(mismatch.contains("accountChanged"))
        do {
            _ = try await DesktopUsageProcess.read(reader: URL(fileURLWithPath: "/usr/bin/false"), desktop: desktop, account: account, allowPrompt: false)
            fatalError("Accepted a tool without the expected signing identity")
        } catch DesktopUsageProcess.Failure.signature { }
        print("PASS: sandboxed parent and signed helper read an initially denied external fixture through transferred bookmarks; mismatched accounts and unexpected executables are rejected")
    }
}
