import AppKit
import Foundation

/// One-time, local migration. Run with the app closed, then connect the destination
/// through PT Launcher's normal folder permission UI. Never reads tokens into logs.
@main
struct ImportLegacyProfiles {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4 || args.count == 5 else {
            throw LauncherError(message: "Usage: import-legacy <Claude library> <Codex library> <new PT library> [default Codex home]")
        }
        let fm = FileManager.default
        let claudeRoot = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath()
        let codexRoot = URL(fileURLWithPath: args[2]).resolvingSymlinksInPath()
        let target = URL(fileURLWithPath: args[3]).resolvingSymlinksInPath()
        guard target != claudeRoot, target != codexRoot,
              NSRunningApplication.runningApplications(withBundleIdentifier: "com.picktek.pt-launcher").isEmpty else {
            throw LauncherError(message: "Close PT Launcher before importing into a separate library.")
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var claude = fm.fileExists(atPath: LibraryFiles.registry(in: target).path)
            ? try JSONDecoder().decode([Profile].self, from: Data(contentsOf: LibraryFiles.registry(in: target))) : []
        var codex = try CodexProfileStore.validateLibrary(target)
        let oldClaude = try JSONDecoder().decode([Profile].self, from: Data(contentsOf: LibraryFiles.registry(in: claudeRoot)))
        let oldCodex = try CodexProfileStore.validateLibrary(codexRoot)
        let receiptRoot = target.appendingPathComponent("_pt/imports/legacy-launchers")
        try fm.createDirectory(at: receiptRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var report: [String] = []
        func record(_ text: String) throws {
            report.append(text); print(text); fflush(stdout)
            try CodexLibraryFiles.write(Data(report.joined(separator: "\n").utf8), to: receiptRoot.appendingPathComponent("summary.txt"))
        }
        func available(_ preferred: String) -> URL {
            var url = target.appendingPathComponent(preferred), suffix = 2
            while fm.fileExists(atPath: url.path) {
                url = target.appendingPathComponent("\(preferred)-\(suffix)"); suffix += 1
            }
            return url
        }
        func preserve(_ source: URL, as name: String) throws {
            let backup = receiptRoot.appendingPathComponent(name)
            if !fm.fileExists(atPath: backup.path) { try CodexLibraryFiles.write(Data(contentsOf: source), to: backup) }
        }
        try preserve(LibraryFiles.registry(in: claudeRoot), as: "claude-registry-before.json")
        try preserve(CodexLibraryFiles.registry(codexRoot), as: "codex-registry-before.json")
        for original in oldClaude {
            if claude.contains(where: { $0.id == original.id }) { continue }
            let desktop = URL(fileURLWithPath: original.desktopPath).resolvingSymlinksInPath()
            let code = URL(fileURLWithPath: original.codePath).resolvingSymlinksInPath()
            guard fm.fileExists(atPath: desktop.path), fm.fileExists(atPath: code.path) else {
                try record("Missing Claude source: \(original.name); original entry retained."); continue
            }
            guard NSRunningApplication.runningApplications(withBundleIdentifier: LaunchService.claudeID).isEmpty else {
                throw LauncherError(message: "Claude opened during import. Original data is unchanged; retry later.")
            }
            let destination = available("claude-" + desktop.deletingLastPathComponent().lastPathComponent)
            let result = try ProfileMigration.copyVerified(items: [.init(source: desktop, destinationName: "desktop"), .init(source: code, destinationName: "code")], destination: destination)
            // Older Claude versions also saved state beside code/ and desktop/.
            // Preserve that state and recovery receipts along with the active homes.
            let oldProfile = desktop.deletingLastPathComponent()
            if code.deletingLastPathComponent() == oldProfile {
                for extra in try fm.contentsOfDirectory(at: oldProfile, includingPropertiesForKeys: nil)
                where !["desktop", "code", "migration-receipt.txt"].contains(extra.lastPathComponent) {
                    let copied = destination.appendingPathComponent(extra.lastPathComponent)
                    try verifiedCopy(extra, to: copied)
                }
                let oldReceipt = oldProfile.appendingPathComponent("migration-receipt.txt")
                if fm.fileExists(atPath: oldReceipt.path) {
                    try verifiedCopy(oldReceipt, to: destination.appendingPathComponent("previous-migration-receipt.txt"))
                }
            }
            var next = original
            next.desktopPath = destination.appendingPathComponent("desktop").path
            next.codePath = destination.appendingPathComponent("code").path
            next.desktopBookmark = nil; next.codeBookmark = nil
            next.processID = nil; next.launchDate = nil; next.usesDefaultClaude = false
            claude.append(next)
            try LibraryFiles.saveRegistry(JSONEncoder().encode(claude), in: target)
            try record("Copied Claude \(next.name): \(result.fileCount) verified files; original retained.")
        }
        for original in oldCodex {
            if codex.contains(where: { $0.id == original.id }) { continue }
            var source = original.codex(in: codexRoot)
            var fallback = false
            if !fm.fileExists(atPath: source.path) {
                guard args.count == 5 else {
                    try record("Missing Codex source: \(original.name) (\(original.folder)); original entry retained."); continue
                }
                source = URL(fileURLWithPath: args[4]).resolvingSymlinksInPath(); fallback = true
            }
            let destination = available("codex-" + original.name)
            let result = try CodexProfileMigration.migrate(source: source, destination: destination, support: CodexLibraryFiles.support(target), progress: { print($0); fflush(stdout) })
            // A stopped managed profile's desktop storage can be preserved exactly.
            // The current default app stays open; its browser state is rebuilt.
            let oldDesktop = original.desktop(in: codexRoot)
            if !fallback, fm.fileExists(atPath: oldDesktop.path) {
                guard original.pid.flatMap({ NSRunningApplication(processIdentifier: $0) }) == nil else {
                    throw LauncherError(message: "The old Codex profile is running. Its source was retained.")
                }
                try fm.removeItem(at: destination.appendingPathComponent("desktop")) // empty folder made by this migration
                try verifiedCopy(oldDesktop, to: destination.appendingPathComponent("desktop"), desktop: true)
            }
            var next = original
            next.folder = destination.lastPathComponent; next.pid = nil; next.started = nil; next.migrated = true
            codex.append(next)
            try CodexLibraryFiles.save(codex, root: target)
            try record("Copied Codex \(next.name): \(result.receipt.files) saved files, \(result.receipt.databases) databases, \(result.receipt.threadCount) indexed threads; original retained.")
        }
        try ProfileStore.validateLibrary(target)
        _ = try CodexProfileStore.validateLibrary(target)
        try record("Ready: \(claude.count) Claude + \(codex.count) Codex profiles. Connect \(target.path) in PT Launcher.")
    }

    static func verifiedCopy(_ source: URL, to target: URL, desktop: Bool = false) throws {
        let fm = FileManager.default
        let before = try ProfileMigration.snapshot(source, linkRoots: [source.path: "@copy"], desktop: desktop)
        guard !fm.fileExists(atPath: target.path) else { throw LauncherError(message: "A destination already exists; nothing was overwritten.") }
        // Exclude stale Chromium lock/socket entries when copying a stopped app.
        if desktop {
            try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for entry in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            where !["SingletonLock", "SingletonCookie", "SingletonSocket", "claude-code"].contains(entry.lastPathComponent) {
                try fm.copyItem(at: entry, to: target.appendingPathComponent(entry.lastPathComponent))
            }
            let attributes = try fm.attributesOfItem(atPath: source.path)
            try fm.setAttributes([.posixPermissions: attributes[.posixPermissions]!], ofItemAtPath: target.path)
        } else { try fm.copyItem(at: source, to: target) }
        for (relative, entry) in before {
            guard let link = entry.link, link == "@copy" || link.hasPrefix("@copy/") else { continue }
            let copiedLink = URL(fileURLWithPath: target.path + relative)
            try fm.removeItem(at: copiedLink)
            try fm.createSymbolicLink(atPath: copiedLink.path, withDestinationPath: target.path + link.dropFirst(5))
        }
        guard try ProfileMigration.snapshot(source, linkRoots: [source.path: "@copy"], desktop: desktop) == before,
              try ProfileMigration.snapshot(target, linkRoots: [target.path: "@copy"], desktop: desktop) == before else {
            throw LauncherError(message: "An extra profile file changed during copying. Original and partial copy were retained.")
        }
    }
}
