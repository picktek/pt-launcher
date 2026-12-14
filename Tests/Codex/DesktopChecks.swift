import AppKit

@main struct CodexDesktopChecks {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PT-Update-Checks-" + UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let folder = CodexLibraryFiles.support(root).appendingPathComponent("Applications")
        func app(_ name: String, build: Int, id: String = InstalledCodex.bundleID) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleShortVersionString": "26.1.0", "CFBundleVersion": String(build), "CFBundleExecutable": "test"], format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
            let executable = url.appendingPathComponent("Contents/MacOS/test")
            try Data("fixture".utf8).write(to: executable)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            return url
        }
        let current = try app("Codex.app", build: 200)
        let old = try app("ChatGPT.app", build: 100)
        _ = try app("Unrelated.app", build: 1, id: "example.other")
        let unreadable = folder.appendingPathComponent("Damaged.app")
        try fm.createDirectory(at: unreadable, withIntermediateDirectories: true)
        let candidates = DesktopAppDiscovery.collect(bundleID: InstalledCodex.bundleID, known: [current, current, unreadable], folders: [folder])
        precondition(Set(candidates.map(\.path)) == Set([current, old, unreadable].map(\.path)), "Discovery: \(candidates.map(\.path))")
        for path in ["/library/_pt/codex/downloads/id/ChatGPT.app", "/library/_claude_launcher/downloads/id/Claude.app", "/Applications/.ClaudeLauncher-backup-id.app", "/Applications/.ClaudeLauncher-stage-id/Claude.app"] {
            precondition(DesktopAppDiscovery.isInstallerArtifact(URL(fileURLWithPath: path)))
        }
        precondition(!DesktopAppDiscovery.isInstallerArtifact(current))
        var copies = candidates.compactMap(InstalledCodex.read)
        var unknown: [URL] = []
        var now = Date(timeIntervalSince1970: 100_000)
        var requests = 0, fail = false
        let release = CodexRelease(version: "26.1.0", build: 200, url: URL(string: "https://persistent.oaistatic.com/codex-app-prod/test.zip")!, signature: "fixture", size: 1)
        let desktop = CodexDesktop(loadRelease: {
            requests += 1
            if fail { throw URLError(.notConnectedToInternet) }
            return release
        }, lookupInstallations: { _ in copies }, lookupUnverified: { _ in unknown }, now: { now })
        desktop.refresh(root)
        await desktop.check()
        precondition(desktop.installed?.url.path == current.path && desktop.outdatedInstallations.map { $0.url.path } == [old.path] && desktop.status == "Update available")
        copies = [InstalledCodex.read(current)!]
        desktop.refresh(root)
        precondition(desktop.isCurrent && desktop.status == "Up to date")
        unknown = [unreadable]; desktop.refresh(root)
        precondition(!desktop.isCurrent && desktop.status == "Version unavailable")
        unknown = []; desktop.refresh(root)
        now += 3599
        await desktop.check()
        precondition(requests == 1)
        now += 1
        await desktop.check()
        precondition(requests == 2 && desktop.isCurrent)
        fail = true
        await desktop.check(force: true)
        precondition(!desktop.isCurrent && desktop.failure != nil)
        now += 599
        await desktop.check()
        precondition(requests == 3)
        now += 1; fail = false
        await desktop.check()
        precondition(requests == 4 && desktop.isCurrent)
        print("PASS: renamed copies, unreadable copies, hourly checks, and ten-minute retries after recent success")

        var prepares = 0
        let download = CodexDesktop(loadRelease: { release }, prepareUpdate: { _, _ in
            prepares += 1
            throw URLError(.networkConnectionLost)
        }, lookupInstallations: { _ in [InstalledCodex.read(old)!] }, lookupUnverified: { _ in [] }, now: { now })
        download.refresh(root)
        await download.check()
        await download.downloadAutomatically(in: root)?.value
        precondition(prepares == 1 && download.failure != nil)
        now += 599
        await download.check()
        precondition(download.downloadAutomatically(in: root) == nil)
        now += 1
        await download.check()
        await download.downloadAutomatically(in: root)?.value
        precondition(prepares == 2)
        print("PASS: failed automatic downloads retry after ten minutes without installing")

        var stagedChecks = 0
        var stagedRelease = release
        let stagedDirectory = root.appendingPathComponent("staged-cadence")
        try fm.createDirectory(at: stagedDirectory, withIntermediateDirectories: true)
        let pending = CodexDesktop(loadRelease: { stagedChecks += 1; return stagedRelease }, prepareUpdate: { release, library in
            CodexPreparedUpdate(app: .init(url: current, version: release.version, build: release.build), release: release, library: library, directory: stagedDirectory)
        }, lookupInstallations: { _ in [InstalledCodex.read(old)!] }, lookupUnverified: { _ in [] }, now: { now })
        pending.refresh(root)
        await pending.check()
        await pending.download(in: root)?.value
        precondition(pending.readyToInstall)
        now += 3599; await pending.check(); precondition(stagedChecks == 1)
        now += 1; await pending.check(); precondition(stagedChecks == 2 && pending.readyToInstall)
        stagedRelease = .init(version: "26.2.0", build: 300, url: release.url, signature: "fixture", size: 1)
        now += 3600; await pending.check()
        precondition(stagedChecks == 3 && !pending.readyToInstall && pending.release?.build == 300)
        print("PASS: hourly checks continue with a staged update and retire it when a newer release arrives")

        var versions = [current: 100, old: 100]
        var attempts: [URL] = []
        func read(_ url: URL) -> InstalledCodex? { versions[url].map { .init(url: url, version: "26.1.0", build: $0) } }
        let failures = await CodexInstallBatch.run(targets: [current, old], build: 200, read: read) { url in
            attempts.append(url)
            if url == old { throw URLError(.noPermissionsToReadFile) }
            versions[url] = 200
        }
        precondition(failures.count == 1 && versions[current] == 200 && versions[old] == 100)
        attempts = []
        let retry = await CodexInstallBatch.run(targets: [current, old], build: 200, read: read) { url in attempts.append(url); versions[url] = 200 }
        precondition(retry.isEmpty && attempts == [old])
        precondition(InstalledCodex.buildAtLaunch(current, launched: .distantPast) == nil)
        precondition(InstalledCodex.buildAtLaunch(current, launched: Date().addingTimeInterval(1)) == 200)
        for response in ["closed", "0:0", "1:nan", "not-a-pid:100", "1:100:extra"] {
            precondition(DesktopAppDiscovery.runningApplication(response, bundleID: InstalledCodex.bundleID) == nil)
        }
        print("PASS: partial installs preserve success, retry only older copies, and never infer running builds from replaced bundles")
    }
}
