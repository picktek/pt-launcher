import AppKit

@main
struct ClaudeDesktopChecks {
    @MainActor static func main() async throws {
        let settingsRoot = FileManager.default.temporaryDirectory.appendingPathComponent("PT-update-policy-" + UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: settingsRoot) }
        try ManagedProviderUpdates.prepareClaude(in: settingsRoot.appendingPathComponent("desktop"))
        let configFolder = settingsRoot.appendingPathComponent("desktop-3p/configLibrary")
        let metaURL = configFolder.appendingPathComponent("_meta.json")
        let meta = try JSONSerialization.jsonObject(with: Data(contentsOf: metaURL)) as! [String: Any]
        let configURL = configFolder.appendingPathComponent((meta["appliedId"] as! String) + ".json")
        var config = try JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as! [String: Any]
        precondition(config["disableAutoUpdates"] as? Bool == true && config["installedUpdateEnforcementEnabled"] as? Bool == false)
        config["unrelatedSetting"] = "keep"
        config["disableAutoUpdates"] = false
        try JSONSerialization.data(withJSONObject: config).write(to: configURL)
        let beforeMeta = try Data(contentsOf: metaURL)
        try ManagedProviderUpdates.prepareClaude(in: settingsRoot.appendingPathComponent("desktop"))
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as! [String: Any]
        let afterMeta = try Data(contentsOf: metaURL)
        precondition(after["unrelatedSetting"] as? String == "keep" && after["disableAutoUpdates"] as? Bool == true && beforeMeta == afterMeta)
        try Data("broken json".utf8).write(to: configURL)
        do { try ManagedProviderUpdates.prepareClaude(in: settingsRoot.appendingPathComponent("desktop")); preconditionFailure("Replaced unreadable settings") } catch {}
        let permissions = try FileManager.default.attributesOfItem(atPath: configURL.path)[.posixPermissions] as! NSNumber
        precondition(permissions.intValue == 0o600)
        let broken = try String(contentsOf: configURL, encoding: .utf8)
        precondition(broken == "broken json")
        try FileManager.default.removeItem(at: configURL)
        try FileManager.default.createSymbolicLink(at: configURL, withDestinationURL: settingsRoot.appendingPathComponent("outside.json"))
        do { try ManagedProviderUpdates.prepareClaude(in: settingsRoot.appendingPathComponent("desktop")); preconditionFailure("Followed settings symlink") } catch {}
        // Hosted or unselected configurations are left untouched and do not block opening.
        for hostedMeta in [["hybridPointer": "https://example.test/config"], ["entries": [["id": "x"]]]] as [[String: Any]] {
            let hostedRoot = settingsRoot.appendingPathComponent("hosted-" + UUID().uuidString)
            let hostedFolder = hostedRoot.appendingPathComponent("desktop-3p/configLibrary")
            try FileManager.default.createDirectory(at: hostedFolder, withIntermediateDirectories: true)
            let hostedMetaURL = hostedFolder.appendingPathComponent("_meta.json")
            let original = try JSONSerialization.data(withJSONObject: hostedMeta)
            try original.write(to: hostedMetaURL)
            let applied = try ManagedProviderUpdates.prepareClaude(in: hostedRoot.appendingPathComponent("desktop"))
            let after = try Data(contentsOf: hostedMetaURL), files = try FileManager.default.contentsOfDirectory(atPath: hostedFolder.path)
            precondition(!applied && after == original && files == ["_meta.json"])
        }
        print("PASS: profile-scoped update policy preserves other settings and rejects malformed or linked configuration")

        precondition(DesktopVersion("2.10.0")! > DesktopVersion("2.9.99")!)
        precondition(DesktopVersion("2.9939.4")! == DesktopVersion("2.9939.4")!)
        for value in ["", "2.0", "2..0", "2.0.0.1", "-2.0.0", "2.0.beta", "２.0.0", "2.0.0\n", String(repeating: "9", count: 39) + ".0.0"] {
            precondition(DesktopVersion(value) == nil)
        }
        print("PASS: version ordering is numeric and malformed versions are rejected")

        // Only stale UUID download folders are removed; the active one and anything else stay.
        let downloads = settingsRoot.appendingPathComponent("downloads-" + UUID().uuidString)
        let active = downloads.appendingPathComponent(UUID().uuidString), stale = downloads.appendingPathComponent(UUID().uuidString)
        let unrelated = downloads.appendingPathComponent("Keep me")
        for folder in [active, stale, unrelated] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        DownloadCache.removeStale(in: downloads, keeping: active)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: downloads.path))
        precondition(left == [active.lastPathComponent, "Keep me"])
        DownloadCache.removeStale(in: downloads, keeping: nil)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: downloads.path)
        precondition(remaining == ["Keep me"])
        print("PASS: stale download folders are removed while the active download and unrelated files stay")

        func feed(_ url: String, version: String = "2.9939.4", entry: String = "2.9939.4") throws -> Data {
            try JSONSerialization.data(withJSONObject: ["currentRelease": version, "releases": [["version": entry, "updateTo": ["version": entry, "url": url]]]])
        }
        let official = "https://downloads.claude.ai/releases/darwin/universal/2.9939.4/Claude-official.zip"
        let release = try DesktopRelease.parse(feed(official))
        precondition(release.version == "2.9939.4" && release.imageURL.absoluteString == official.replacingOccurrences(of: ".zip", with: ".dmg"))
        for data in try [
            feed(official.replacingOccurrences(of: "https:", with: "http:")),
            feed(official.replacingOccurrences(of: "downloads.claude.ai", with: "downloads.claude.ai.evil.example")),
            feed(official.replacingOccurrences(of: "downloads.claude.ai", with: "user@downloads.claude.ai")),
            feed(official.replacingOccurrences(of: "/2.9939.4/", with: "/2.0.0/")),
            feed(official, entry: "2.0.0"), feed(official, version: "2.0.0"),
            feed(official.replacingOccurrences(of: "/darwin/", with: "/windows/")),
            feed(official.replacingOccurrences(of: "Claude-official.zip", with: "Other.zip"))
        ] {
            do { _ = try DesktopRelease.parse(data); fatalError("Unsafe release accepted") } catch {}
        }
        precondition(!DesktopRelease.allowed(URL(string: "https://downloads.claude.ai:8443/file")!))
        print("PASS: release feed binds the version to an official macOS download and rejects host/path/version substitutions")

        let daily = "https://downloads.claude.ai/releases-latest/darwin/universal/2.9939.4/Claude-official.zip"
        let latest = try DesktopRelease.parse(feed(daily), channel: .latest)
        precondition(latest.version == "2.9939.4" && latest.channel == .latest && latest.imageURL.absoluteString == daily)
        // Each feed is bound to its own folder: neither channel accepts the other's files.
        for (data, channel) in try [(feed(official), ClaudeUpdateChannel.latest), (feed(daily), .stable),
                                    (feed(daily.replacingOccurrences(of: "releases-latest", with: "releases-other")), .latest),
                                    (feed(daily.replacingOccurrences(of: "/2.9939.4/", with: "/2.0.0/")), .latest)] {
            do { _ = try DesktopRelease.parse(data, channel: channel); fatalError("Cross-channel release accepted") } catch {}
        }
        precondition(ClaudeUpdateChannel.stable.feedURL == DesktopRelease.feedURL)
        precondition(ClaudeUpdateChannel.latest.feedURL.absoluteString == "https://downloads.claude.ai/releases-latest/darwin/universal/RELEASES.json")
        print("PASS: Latest channel binds its daily archive and rejects Stable or foreign paths")

        let archiveRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: archiveRoot) }
        func archive(_ name: String, app: String, version: String) throws -> URL {
            let stage = archiveRoot.appendingPathComponent("stage-\(name)")
            let bundle = stage.appendingPathComponent(app).appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: bundle.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.anthropic.claudefordesktop", "CFBundleShortVersionString": version, "CFBundleExecutable": "Claude"], format: .xml, options: 0)
                .write(to: bundle.appendingPathComponent("Info.plist"))
            FileManager.default.createFile(atPath: bundle.appendingPathComponent("MacOS/Claude").path, contents: Data(), attributes: [.posixPermissions: 0o755])
            let folder = archiveRoot.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let zip = folder.appendingPathComponent("Claude-\(version).zip")
            let ditto = Process(); ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-ck", "--keepParent", stage.appendingPathComponent(app).path, zip.path]
            try ditto.run(); ditto.waitUntilExit(); precondition(ditto.terminationStatus == 0)
            return zip
        }
        let good = try archive("good", app: "Claude.app", version: "2.9939.4")
        let prepared = try await DesktopArchive.unpack(good, version: "2.9939.4")
        precondition(prepared == good.deletingLastPathComponent().appendingPathComponent("Prepared/Claude.app") && InstalledDesktop.read(prepared)?.version == "2.9939.4")
        for (zip, version) in try [(archive("other", app: "Other.app", version: "2.9939.4"), "2.9939.4"), (good, "2.9940.0")] {
            do { _ = try await DesktopArchive.unpack(zip, version: version); fatalError("Unexpected archive accepted") } catch {}
            precondition(!FileManager.default.fileExists(atPath: zip.deletingLastPathComponent().appendingPathComponent("Prepared").path))
        }
        print("PASS: Latest archives unpack only a single Claude.app of the expected version")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let firstID = UUID(), secondID = UUID()
        let first = try ManagedApplications.allocate(name: "Research", provider: "claude", id: firstID, in: folder)
        precondition(first.lastPathComponent == "pt-claude-research.app")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        let second = try ManagedApplications.allocate(name: "RESEARCH", provider: "claude", id: secondID, in: folder)
        precondition(second != first && second.lastPathComponent == "pt-claude-research-\(secondID.uuidString.lowercased().prefix(8)).app")
        // A filename saved for another profile is reserved even before its app exists.
        let pending = try ManagedApplications.allocate(name: "Notes", provider: "claude", id: secondID, reserved: ["pt-claude-notes.app"], in: folder)
        precondition(pending.lastPathComponent == "pt-claude-notes-\(secondID.uuidString.lowercased().prefix(8)).app")
        // Close approvals match the exact bundle they run from, after symlink resolution.
        let shared = DesktopUpdateProcess(pid: 42, started: 1, path: "/Applications/pt-claude.app")
        let matched = DesktopUpdateProcess.matching([shared], targets: [URL(fileURLWithPath: "/Applications/pt-claude.app", isDirectory: true), first])
        precondition(matched.count == 1 && matched.keys.first?.lastPathComponent == "pt-claude.app")
        precondition(shared.arguments == ["42", "1000", "/Applications/pt-claude.app"])
        let codexName = try ManagedApplications.allocate(name: "Research", provider: "codex", id: firstID, in: folder)
        precondition(codexName.lastPathComponent == "pt-codex-research.app")
        precondition(ManagedApplications.slug("  Résearch / Writing 👋  ") == "research-writing")
        precondition(ManagedApplications.slug("../") == "profile")
        precondition(ManagedApplications.slug(String(repeating: "a", count: 100)).count == 80)
        let owner = ManagedApplications.owner(firstID)
        let marked = owner.withCString { setxattr(first.path, ManagedApplications.ownerAttribute, $0, owner.utf8.count, 0, XATTR_NOFOLLOW) }
        precondition(marked == 0 && ManagedApplications.owner(at: first) == owner)
        let recovered = try ManagedApplications.allocate(name: "Research", provider: "claude", id: firstID, in: folder)
        precondition(recovered == first)
        let link = folder.appendingPathComponent("pt-claude-linked.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("missing"))
        let afterLink = try ManagedApplications.allocate(name: "linked", provider: "claude", id: firstID, in: folder)
        precondition(afterLink != link)
        for filename in ["../pt-claude-research.app", "pt-claude-a/../research.app", "pt-codex-research.app", "pt-claude-ReSearch.app"] {
            precondition(ManagedApplications.savedURL(filename, provider: "claude") == nil)
        }
        let saved = ManagedApplications.savedURL(first.lastPathComponent, provider: "claude")!
        precondition(saved.path == "/Applications/pt-claude-research.app" && ManagedApplications.isTopLevel(saved))
        precondition(!ManagedApplications.isTopLevel(URL(fileURLWithPath: "/Applications/Profiles/pt-claude-research.app")))
        precondition(!ManagedApplications.isTopLevel(URL(fileURLWithPath: NSHomeDirectory() + "/Applications/pt-claude-research.app")))
        print("PASS: readable top-level names, case/sanitization collisions, ownership recovery, dangling links and invalid registry paths")
        let file = folder.appendingPathComponent("digest.dmg")
        try Data("abc".utf8).write(to: file)
        let digest = try await DesktopImageDigest.hash(file)
        precondition(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        print("PASS: downloaded image digest matches the standard SHA-256 test vector")

        let app = folder.appendingPathComponent("Claude.app")
        let executable = app.appendingPathComponent("Contents/MacOS/Claude")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        func metadata(_ version: String, id: String = "com.anthropic.claudefordesktop") throws {
            let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": "Claude", "CFBundleShortVersionString": version], format: .xml, options: 0)
            try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
        }
        try metadata("2.0.0")
        precondition(InstalledDesktop.read(app)?.version == "2.0.0")
        try metadata("3.0.0")
        precondition(InstalledDesktop.read(app)?.version == "3.0.0")
        let beforeUpdate = Date(timeIntervalSince1970: 1)
        precondition(InstalledDesktop.versionAtLaunch(app, launched: beforeUpdate) == nil)
        precondition(InstalledDesktop.versionAtLaunch(app, launched: Date().addingTimeInterval(1)) == "3.0.0")
        // Copying an app can preserve old mtimes. Its new ctime must still
        // prevent attributing the replacement's version to an older process.
        for file in [app.appendingPathComponent("Contents/Info.plist"), app] {
            try FileManager.default.setAttributes([.modificationDate: beforeUpdate], ofItemAtPath: file.path)
        }
        precondition(InstalledDesktop.versionAtLaunch(app, launched: Date().addingTimeInterval(-60)) == nil)
        precondition(InstalledDesktop.needsReopen(running: "2.16120.0", installed: "2.19675.0"))
        precondition(!InstalledDesktop.needsReopen(running: "2.19675.0", installed: "2.19675.0"))
        precondition(!InstalledDesktop.needsReopen(running: "3.0.0", installed: "2.19675.0"))
        precondition(!InstalledDesktop.needsReopen(running: nil, installed: "2.19675.0"))
        precondition(!InstalledDesktop.needsReopen(running: "unknown", installed: "2.19675.0"))
        print("PASS: older running versions need reopening; changed bundles never masquerade as the running version")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: executable.path)
        precondition(InstalledDesktop.read(app) == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try metadata("3.0.0", id: "example.other")
        precondition(InstalledDesktop.read(app) == nil)
        print("PASS: installed app detection reads fresh metadata and rejects other applications")
        let oldSystem = InstalledDesktop(url: URL(fileURLWithPath: "/Applications/Claude.app"), version: "2.16120.0")
        let newManaged = InstalledDesktop(url: URL(fileURLWithPath: "/library/_pt/claude/Applications/Claude.app"), version: "2.19675.0")
        precondition(InstalledDesktop.newest([oldSystem, newManaged]) == newManaged)
        precondition(InstalledDesktop.newest([newManaged, oldSystem]) == newManaged)
        let newerSystem = InstalledDesktop(url: oldSystem.url, version: "3.0.0")
        precondition(InstalledDesktop.newest([newManaged, newerSystem]) == newerSystem)
        let equalSystem = InstalledDesktop(url: oldSystem.url, version: newManaged.version)
        precondition(InstalledDesktop.newest([newManaged, equalSystem]) == newManaged)
        print("PASS: a stale system or preferred installation cannot hide a newer managed app; ties prefer the library")
        try await checkUpdateFlow(release)
        await checkAllCopies()
        if let index = CommandLine.arguments.firstIndex(of: "--official-download") {
            let root = URL(fileURLWithPath: CommandLine.arguments[index + 1]).resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let downloads = LibraryFiles.downloads(in: root).appendingPathComponent(UUID().uuidString)
            try LibraryFiles.prepare(downloads, in: root)
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let (data, _) = try await session.data(from: DesktopRelease.feedURL)
            let official = try DesktopRelease.parse(data)
            let (dailyData, _) = try await session.data(from: ClaudeUpdateChannel.latest.feedURL)
            let daily = try DesktopRelease.parse(dailyData, channel: .latest)
            print("PASS: official feeds parse · Stable \(official.version) · Latest \(daily.version)")
            let image = downloads.appendingPathComponent("Claude-\(official.version).dmg")
            try await DesktopFileDownload.fetch(official, to: image) { _ in }
            let digest = try await DesktopImageDigest.hash(image)
            try JSONSerialization.data(withJSONObject: ["image": image.path, "version": official.version, "sha256": digest], options: [.prettyPrinted]).write(to: root.appendingPathComponent("download-verification.json"))
            print("PASS: official DMG streamed directly into _claude_launcher/downloads")
        }
    }

    @MainActor static func checkUpdateFlow(_ release: DesktopRelease) async throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var requests = 0
        var fail = false
        var installed: InstalledDesktop? = .init(url: URL(fileURLWithPath: "/fixture/Claude.app"), version: release.version)
        let desktop = ClaudeDesktop(lookupInstallations: { installed.map { [$0] } ?? [] }, loadRelease: {
            requests += 1
            await Task.yield()
            if fail { throw URLError(.notConnectedToInternet) }
            return release
        }, now: { now })

        let automatic = desktop.checkAutomatically()
        precondition(automatic != nil && desktop.homeStatus == "Checking…" && !desktop.installationInProgress)
        // Clicking while an automatic check is in flight shares that request.
        let currentOpensInstaller = await desktop.homeNeedsInstaller()
        precondition(!currentOpensInstaller && desktop.homeStatus == "Up to date" && requests == 1)
        precondition(desktop.checkAutomatically() == nil)
        now += 60 * 60 - 1
        precondition(desktop.checkAutomatically() == nil)
        now += 1
        await desktop.checkAutomatically()?.value
        precondition(requests == 2 && desktop.isCurrent)
        print("PASS: automatic checks share in-flight requests and refresh after one hour; current versions stay inline")

        installed = .init(url: URL(fileURLWithPath: "/fixture/Claude.app"), version: "2.0.0")
        let updateOpensInstaller = await desktop.homeNeedsInstaller()
        precondition(updateOpensInstaller && desktop.homeStatus == "Update available" && desktop.phase == .idle)
        installed = .init(url: URL(fileURLWithPath: "/fixture/Claude.app"), version: "99.0.0")
        let newerOpensInstaller = await desktop.homeNeedsInstaller()
        precondition(!newerOpensInstaller && desktop.homeStatus == "Up to date")
        installed = nil
        let missingOpensInstaller = await desktop.homeNeedsInstaller()
        precondition(missingOpensInstaller && desktop.homeStatus == "Install Claude")
        precondition(desktop.checkAutomatically() == nil)
        print("PASS: home opens installation for missing Claude or a real update, while newer installed versions stay inline")

        installed = .init(url: URL(fileURLWithPath: "/fixture/Claude.app"), version: release.version)
        fail = true; now += 1 // A manual failure must retry even after a recent success.
        let failedOpensInstaller = await desktop.homeNeedsInstaller()
        precondition(!failedOpensInstaller && desktop.homeStatus == "Couldn’t check · Retry" && !desktop.isCurrent)
        let requestsBeforeRetry = requests
        now += 10 * 60 - 1
        precondition(desktop.checkAutomatically() == nil && requests == requestsBeforeRetry)
        now += 1
        fail = false
        await desktop.checkAutomatically()?.value
        precondition(requests == requestsBeforeRetry + 1 && desktop.homeStatus == "Up to date")
        print("PASS: failed checks stay inline, never claim the latest version, and retry after ten minutes, even after a recent successful check")
    }

    @MainActor static func checkAllCopies() async {
        let managed = URL(fileURLWithPath: "/fixture/library/Applications/Claude.app")
        let system = URL(fileURLWithPath: "/fixture/Applications/Claude.app")
        let custom = URL(fileURLWithPath: "/fixture/Other/Claude Work.app")
        let release = DesktopRelease(version: "2.19675.0", imageURL: DesktopRelease.downloadURL)
        var versions = [managed: release.version, system: "2.16120.0", custom: "2.0.0"]
        func read(_ url: URL) -> InstalledDesktop? { versions[url].map { InstalledDesktop(url: url, version: $0) } }
        let desktop = ClaudeDesktop(lookupInstallations: { [managed, system, custom, managed].compactMap(read) }, loadRelease: { release })
        await desktop.check()?.value
        precondition(desktop.installations.count == 3 && desktop.updateAvailable && !desktop.isCurrent)
        precondition(Set(desktop.outdatedInstallations.map(\.url)) == Set([system, custom]))
        precondition(desktop.homeStatus == "Update available")
        let opensInstaller = await desktop.homeNeedsInstaller()
        precondition(opensInstaller)
        print("PASS: a current managed copy cannot hide older system or running copies; duplicate paths count once")

        var writes: [URL] = []
        let failures = await DesktopInstallBatch.run(targets: [managed, system, custom], version: release.version, read: read) { url in
            writes.append(url)
            if url == system { throw URLError(.noPermissionsToReadFile) }
            versions[url] = release.version
        }
        precondition(Set(writes) == [system, custom] && writes.count == 2 && failures.count == 1 && failures[0].contains(system.path))
        desktop.refresh()
        precondition(desktop.updateAvailable && !desktop.isCurrent && desktop.outdatedInstallations.map(\.url) == [system])
        writes = []
        let retry = await DesktopInstallBatch.run(targets: [managed, system, custom], version: release.version, read: read) { url in
            writes.append(url); versions[url] = release.version
        }
        desktop.refresh()
        precondition(retry.isEmpty && writes == [system] && desktop.isCurrent && !desktop.updateAvailable)
        print("PASS: batch updates continue after one failure, report it, and retry only the remaining older copy")

        versions[system] = "99.0.0"; versions[custom] = "unknown"
        writes = []
        let unknown = await DesktopInstallBatch.run(targets: [system, custom], version: release.version, read: read) { writes.append($0) }
        desktop.refresh()
        precondition(writes.isEmpty && unknown.count == 1 && !desktop.isCurrent && desktop.unknownVersion)
        versions[custom] = "1.0.0"
        let unconfirmed = await DesktopInstallBatch.run(targets: [custom], version: release.version, read: read) { _ in }
        precondition(unconfirmed.count == 1)
        print("PASS: unknown versions and unconfirmed installs cannot report success; newer copies are never downgraded")
    }
}
