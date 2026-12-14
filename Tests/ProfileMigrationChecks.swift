import Foundation

@main
struct MigrationChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("claude-migration-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let code = root.appendingPathComponent("code-source")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try fm.createDirectory(at: code, withIntermediateDirectories: false)
        try Data([0, 255, 127, 13]).write(to: source.appendingPathComponent("binary file"))
        try "history".write(to: code.appendingPathComponent(".hidden-history"), atomically: true, encoding: .utf8)
        let legacy = root.appendingPathComponent(".claude.json")
        try "{\"fixture\":true}".write(to: legacy, atomically: true, encoding: .utf8)
        let items = [ProfileMigration.Item(source: source, destinationName: "desktop"), .init(source: code, destinationName: "code"), .init(source: legacy, destinationName: "legacy-code-settings")]
        let before = try ProfileMigration.snapshot(source)
        let result = try ProfileMigration.copyVerified(items: items, destination: root.appendingPathComponent("success"))
        precondition(result.fileCount == 3)
        let after = try ProfileMigration.snapshot(source)
        precondition(before == after, "Original must remain unchanged")
        let copied = try Data(contentsOf: result.destination.appendingPathComponent("code/.claude.json"))
        let legacyContents = try Data(contentsOf: legacy)
        precondition(copied == legacyContents)
        print("PASS: verified copy includes hidden files, binary contents, and legacy Code settings; source is preserved")

        func expectFailure(_ label: String, operation: () throws -> Void) throws {
            do { try operation() } catch { print("PASS: \(label)"); return }
            fatalError("Expected failure: \(label)")
        }
        try expectFailure("existing destination is never overwritten") {
            _ = try ProfileMigration.copyVerified(items: items, destination: result.destination)
        }
        try expectFailure("destination inside source is rejected") {
            _ = try ProfileMigration.copyVerified(items: items, destination: source.appendingPathComponent("nested"))
        }
        let changedDestination = root.appendingPathComponent("changed")
        try expectFailure("source changed during copy prevents publication") {
            _ = try ProfileMigration.copyVerified(items: items, destination: changedDestination, beforeVerification: {
                try UUID().uuidString.write(to: source.appendingPathComponent("new-file"), atomically: true, encoding: .utf8)
            })
        }
        precondition(!fm.fileExists(atPath: changedDestination.path))
        var saves = 0
        let retried = try ProfileMigration.copyVerified(items: items, destination: root.appendingPathComponent("retry"), beforeVerification: {
            if saves == 0 { try "last save".write(to: source.appendingPathComponent("new-file"), atomically: true, encoding: .utf8) }
            saves += 1
        })
        precondition(saves == 2)
        let retriedContents = try String(contentsOf: retried.destination.appendingPathComponent("desktop/new-file"), encoding: .utf8)
        precondition(retriedContents == "last save")
        print("PASS: a live save triggers a fresh verified copy automatically")
        for name in ["SingletonLock", "SingletonCookie", "SingletonSocket"] {
            try fm.createSymbolicLink(atPath: source.appendingPathComponent(name).path, withDestinationPath: "running-instance")
        }
        try "journal".write(to: source.appendingPathComponent("database-wal"), atomically: true, encoding: .utf8)
        let live = try ProfileMigration.copyVerified(items: items, destination: root.appendingPathComponent("live"))
        for name in ["SingletonLock", "SingletonCookie", "SingletonSocket"] {
            precondition((try? fm.destinationOfSymbolicLink(atPath: live.destination.appendingPathComponent("desktop/" + name).path)) == nil)
            let originalLock = try fm.destinationOfSymbolicLink(atPath: source.appendingPathComponent(name).path)
            precondition(originalLock == "running-instance")
            try fm.removeItem(at: source.appendingPathComponent(name))
        }
        let journal = try String(contentsOf: live.destination.appendingPathComponent("desktop/database-wal"), encoding: .utf8)
        precondition(journal == "journal")
        print("PASS: instance locks stay with the original; database journals are preserved")
        let cachedRuntime = source.appendingPathComponent("claude-code/1.0/claude.app")
        try fm.createDirectory(at: cachedRuntime, withIntermediateDirectories: true)
        try "runtime fixture".write(to: cachedRuntime.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        let sessions = source.appendingPathComponent("claude-code-sessions")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: false)
        try "saved session".write(to: sessions.appendingPathComponent("session.json"), atomically: true, encoding: .utf8)
        let dataOnly = try ProfileMigration.copyVerified(items: items, destination: root.appendingPathComponent("data-only"))
        precondition(!fm.fileExists(atPath: dataOnly.destination.appendingPathComponent("desktop/claude-code").path))
        precondition(fm.fileExists(atPath: cachedRuntime.appendingPathComponent("claude").path))
        let sessionContents = try String(contentsOf: dataOnly.destination.appendingPathComponent("desktop/claude-code-sessions/session.json"), encoding: .utf8)
        precondition(sessionContents == "saved session")
        print("PASS: Claude installs its own runtime; saved sessions and original runtime remain intact")
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("external-link").path, withDestinationPath: legacy.path)
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("internal-link").path, withDestinationPath: "binary file")
        let linked = try ProfileMigration.copyVerified(items: items, destination: root.appendingPathComponent("linked"))
        let externalTarget = try fm.destinationOfSymbolicLink(atPath: linked.destination.appendingPathComponent("desktop/external-link").path)
        precondition(externalTarget == linked.destination.appendingPathComponent("legacy-code-settings").path)
        let internalTarget = try fm.destinationOfSymbolicLink(atPath: linked.destination.appendingPathComponent("desktop/internal-link").path)
        precondition(internalTarget == linked.destination.appendingPathComponent("desktop/binary file").path)
        let linkedData = try Data(contentsOf: URL(fileURLWithPath: internalTarget))
        precondition(linkedData == Data([0, 255, 127, 13]))
        print("PASS: internal and cross-folder symlinks follow the managed copy without traversing linked data")
        try fm.removeItem(at: source.appendingPathComponent("external-link"))
        try fm.removeItem(at: source.appendingPathComponent("internal-link"))
        try "different".write(to: code.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        let settings = try ProfileMigration.copyVerified(items: items, destination: root.appendingPathComponent("settings"))
        let activeSettings = try Data(contentsOf: settings.destination.appendingPathComponent("code/.claude.json"))
        let retainedSettings = try String(contentsOf: settings.destination.appendingPathComponent("code-settings-before-copy.json"), encoding: .utf8)
        let originalSettings = try String(contentsOf: code.appendingPathComponent(".claude.json"), encoding: .utf8)
        precondition(activeSettings == legacyContents && retainedSettings == "different" && originalSettings == "different")
        print("PASS: active default Code settings follow the copy; inactive settings and originals are retained")
        try "preferred settings".write(to: code.appendingPathComponent(".config.json"), atomically: true, encoding: .utf8)
        let preferred = try ProfileMigration.copyVerified(items: items, destination: root.appendingPathComponent("preferred"))
        let preferredContents = try String(contentsOf: preferred.destination.appendingPathComponent("code/.config.json"), encoding: .utf8)
        let unchangedContents = try String(contentsOf: preferred.destination.appendingPathComponent("code/.claude.json"), encoding: .utf8)
        precondition(preferredContents == "preferred settings" && unchangedContents == "different")
        try fm.removeItem(at: code.appendingPathComponent(".config.json"))
        print("PASS: existing .config.json retains Claude's precedence")
        try expectFailure("duplicate sources are rejected without a crash") {
            _ = try ProfileMigration.copyVerified(items: [.init(source: source, destinationName: "desktop"), .init(source: source, destinationName: "code")], destination: root.appendingPathComponent("duplicate"))
        }
        try fm.removeItem(at: code.appendingPathComponent(".claude.json"))
        let outside = root.appendingPathComponent("outside")
        try "external".write(to: outside, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("outside-link").path, withDestinationPath: "../outside")
        let external = try ProfileMigration.copyVerified(items: items, destination: root.appendingPathComponent("external"))
        let linkTarget = try fm.destinationOfSymbolicLink(atPath: external.destination.appendingPathComponent("desktop/outside-link").path)
        precondition(linkTarget == outside.path)
        let outsideData = try String(contentsOf: outside, encoding: .utf8)
        precondition(outsideData == "external")
        print("PASS: external relative links preserve their target without copying external files")
        let corruptDestination = root.appendingPathComponent("corrupt")
        try expectFailure("copy corruption prevents publication") {
            _ = try ProfileMigration.copyVerified(items: items, destination: corruptDestination, beforeVerification: {
                for staging in try fm.contentsOfDirectory(at: LibraryFiles.metadata(in: root).appendingPathComponent("temporary"), includingPropertiesForKeys: nil) where staging.lastPathComponent.hasPrefix("migration-") {
                    let file = staging.appendingPathComponent("desktop/binary file")
                    if fm.fileExists(atPath: file.path) { try Data([1]).write(to: file) }
                }
            })
        }
        precondition(!fm.fileExists(atPath: corruptDestination.path))
        let sourceBinary = try Data(contentsOf: source.appendingPathComponent("binary file"))
        precondition(sourceBinary == Data([0, 255, 127, 13]))
    }
}
