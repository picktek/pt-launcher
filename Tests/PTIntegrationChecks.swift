import AppKit
import Foundation

@main struct PTIntegrationChecks {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PT-Checks-" + UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let claude = Profile(name: "Personal", desktopPath: root.appendingPathComponent("personal/desktop").path, codePath: root.appendingPathComponent("personal/code").path)
        let codex = CodexProfile(name: "Work", folder: "Work")
        try LibraryFiles.saveRegistry(JSONEncoder().encode([claude]), in: root)
        try CodexLibraryFiles.save([codex], root: root)
        let entries = try fm.contentsOfDirectory(atPath: root.path)
        precondition(entries == ["_pt"])
        try ProfileStore.validateLibrary(root)
        let loaded = try CodexProfileStore.validateLibrary(root)
        precondition(loaded == [codex])
        precondition(loaded[0].launchedAppBuild == nil && loaded[0].launchedAppVersion == nil)
        var launchedCodex = codex
        launchedCodex.launchedAppBuild = 200
        launchedCodex.launchedAppVersion = "26.1.0"
        launchedCodex.appFileName = "pt-codex-work.app"
        launchedCodex.name = "Renamed work"
        let restoredCodex = try JSONDecoder().decode(CodexProfile.self, from: JSONEncoder().encode(launchedCodex))
        precondition(restoredCodex.launchedAppBuild == 200 && restoredCodex.launchedAppVersion == "26.1.0")
        precondition(restoredCodex.appFileName == "pt-codex-work.app")
        let claudeData = try Data(contentsOf: LibraryFiles.registry(in: root))
        let oldProfile = try JSONDecoder().decode([Profile].self, from: claudeData)[0]
        precondition(oldProfile.launchedAppVersion == nil)
        var launchedProfile = oldProfile
        launchedProfile.launchedAppVersion = "2.16120.0"
        launchedProfile.appFileName = "pt-claude-personal.app"
        launchedProfile.name = "Renamed personal"
        let restoredProfile = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(launchedProfile))
        precondition(restoredProfile.launchedAppVersion == "2.16120.0")
        precondition(restoredProfile.appFileName == "pt-claude-personal.app")
        let claudeLocations = ProfileStore(previewProfiles: [restoredProfile])
        let codexLocations = CodexProfileStore(previewProfiles: [restoredCodex])
        precondition(claudeLocations.appURL(for: restoredProfile).path == "/Applications/pt-claude-personal.app")
        precondition(codexLocations.appURL(for: restoredCodex).path == "/Applications/pt-codex-work.app")
        precondition(oldProfile.appFileName == nil && loaded[0].appFileName == nil)
        print("PASS: existing registries remain readable and launch-version snapshots survive reloads")
        try CodexLibraryFiles.save([], root: root)
        precondition((try? Data(contentsOf: LibraryFiles.registry(in: root))) == claudeData)
        print("PASS: both providers use one _pt folder and independent registries")
        let sharedID = UUID()
        let claudeApps = LibraryFiles.applications(in: root)
        let codexApps = CodexLibraryFiles.support(root).appendingPathComponent("Applications")
        let firstApp = DesktopAppDiscovery.legacyProfileApp(in: claudeApps, id: sharedID, name: "Claude")
        let secondApp = DesktopAppDiscovery.legacyProfileApp(in: claudeApps, id: UUID(), name: "Claude")
        let codexApp = DesktopAppDiscovery.legacyProfileApp(in: codexApps, id: sharedID, name: "Codex")
        precondition(Set([firstApp, secondApp, codexApp]).count == 3)
        precondition(firstApp.path.hasPrefix(root.path + "/_pt/claude/Applications/Profiles/"))
        try fm.createDirectory(at: firstApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: secondApp, withIntermediateDirectories: true)
        let foundApps = DesktopAppDiscovery.legacyProfileApps(in: claudeApps, name: "Claude")
        precondition(Set(foundApps.map { $0.resolvingSymlinksInPath().path }) == Set([firstApp, secondApp].map { $0.resolvingSymlinksInPath().path }))
        var versions = [firstApp: "1.0.0", secondApp: "1.0.0"]
        var touched: [URL] = []
        let oneFailure = await DesktopInstallBatch.run(targets: [firstApp], version: "2.0.0", read: { url in versions[url].map { InstalledDesktop(url: url, version: $0) } }) { url in
            touched.append(url); versions[url] = "2.0.0"
        }
        precondition(oneFailure.isEmpty && touched == [firstApp] && versions[secondApp] == "1.0.0")
        touched = []
        let batchFailure = await DesktopInstallBatch.run(targets: [firstApp, secondApp], version: "2.0.0", read: { url in versions[url].map { InstalledDesktop(url: url, version: $0) } }) { url in
            touched.append(url); versions[url] = "2.0.0"
        }
        precondition(batchFailure.isEmpty && touched == [secondApp])
        print("PASS: legacy app discovery remains available; per-target updates leave other copies untouched and skip completed copies")
        let legacy = root.appendingPathComponent("legacy")
        try fm.createDirectory(at: legacy.appendingPathComponent("_claude_launcher"), withIntermediateDirectories: true)
        try claudeData.write(to: legacy.appendingPathComponent("_claude_launcher/profiles.json"))
        precondition(LibraryFiles.metadata(in: legacy).lastPathComponent == "_claude_launcher")
        try ProfileStore.validateLibrary(legacy)
        print("PASS: existing Claude registry is detected without moving original files")
        try Data("not JSON".utf8).write(to: CodexLibraryFiles.registry(root))
        do { _ = try CodexProfileStore.validateLibrary(root); fatalError("Invalid Codex library accepted") } catch {}
        precondition((try? Data(contentsOf: LibraryFiles.registry(in: root))) == claudeData)
        print("PASS: malformed provider data leaves the other registry unchanged")
        await checkCombinedProfileState(claude: claude, codex: codex)
        try await checkActionsAndUpdateApproval(root: root)
        await checkUpdateBatch(root: root)
        let demo = PTDemoStore()
        precondition(demo.profiles.count == 3 && demo.error == nil)
        await demo.copy(.claude)
        precondition(demo.error == nil && demo.profiles.count == 4, demo.error ?? "Claude copy missing")
        await demo.copy(.codex)
        precondition(demo.error == nil && demo.profiles.count == 5, demo.error ?? "Codex copy missing")
        let samples = try fm.contentsOfDirectory(at: demo.root.appendingPathComponent("Samples"), includingPropertiesForKeys: nil)
        precondition(samples.count == 2)
        precondition(samples.contains { fm.fileExists(atPath: $0.appendingPathComponent("code/settings.json").path) })
        precondition(samples.contains { fm.fileExists(atPath: $0.appendingPathComponent("AGENTS.md").path) })
        let disposable = demo.root
        demo.shutdown()
        precondition(!fm.fileExists(atPath: disposable.path))
        precondition(fm.fileExists(atPath: root.path))
        print("PASS: public demo runs both production copy engines, retains sources, and only cleans its own temporary folder")
    }
    @MainActor static func checkCombinedProfileState(claude: Profile, codex: CodexProfile) async {
        let claudeStore = ProfileStore(previewProfiles: [claude])
        let codexStore = CodexProfileStore(previewProfiles: [codex])
        let session = PTSession(claude: claudeStore, codex: codexStore, isPreview: true)
        let usage = ProfileUsageState.available(.init(source: .claude, capturedAt: .now,
            windows: [.init(id: "weekly", title: "Weekly", usedPercent: 42)]))
        claudeStore.usage[claude.id] = usage
        claudeStore.usageRefreshing.insert(claude.id)
        codexStore.usage[codex.id] = .requiresSignIn
        claudeStore.actions.enqueue(claude.id, message: "Opening…") {
            throw LauncherError(message: "Profile launch failed")
        }
        let opening = session.profiles.first { $0.profileID == claude.id }!
        precondition(opening.usage == usage && opening.usageRefreshing && opening.activity == "Opening…")
        precondition(session.changingProfiles && !session.busy)
        session.filter = .codex
        precondition(session.visibleProfiles.count == 1)
        precondition(session.visibleProfiles[0].usage == .requiresSignIn && !session.visibleProfiles[0].actionsBlocked)
        await claudeStore.actions.waitUntilIdle()
        let failed = session.profiles.first { $0.profileID == claude.id }!
        precondition(failed.usage == usage && failed.activity == nil && failed.actionError == "Profile launch failed")
        precondition(!session.changingProfiles && session.problem == nil)
        print("PASS: usage readings survive profile progress and local errors while the other provider and filters stay usable")
    }
    @MainActor static func checkActionsAndUpdateApproval(root: URL) async throws {
        let first = UUID(), second = UUID()
        let actions = ProfileActionQueue(), otherProvider = ProfileActionQueue()
        var resume: CheckedContinuation<Void, Never>?
        var events: [String] = []
        precondition(actions.enqueue(first, message: "Opening…") {
            events.append("first")
            await withCheckedContinuation { resume = $0 }
        })
        precondition(!actions.enqueue(first, message: "Duplicate") { fatalError("Duplicate ran") })
        actions.enqueue(second, message: "Closing…") { events.append("second") }
        otherProvider.enqueue(first, message: "Opening…") { events.append("other provider") }
        await otherProvider.waitUntilIdle()
        precondition(resume != nil && actions.progress[first] == "Opening…" && actions.progress[second] == "Waiting…")
        precondition(events.contains("other provider") && !events.contains("second"))
        resume?.resume()
        await actions.waitUntilIdle()
        precondition(!actions.busy && events.last == "second")
        actions.enqueue(first, message: "Opening…") { throw LauncherError(message: "Test launch failure") }
        await actions.waitUntilIdle()
        precondition(actions.errors[first] == "Test launch failure" && actions.errors[second] == nil)
        actions.enqueue(first, message: "Retrying…") {}
        await actions.waitUntilIdle()
        precondition(actions.errors[first] == nil && !actions.busy)
        print("PASS: duplicate clicks are rejected, provider actions stay responsive, and failures remain local to one profile")

        let release = CodexRelease(version: "99.0.0", build: 99, url: URL(string: "https://persistent.oaistatic.com/codex-app-prod/test.zip")!, signature: "fixture", size: 1)
        let old = InstalledCodex(url: root.appendingPathComponent("Old.app"), version: "98.0.0", build: 98)
        var prepareCount = 0, installCount = 0
        var preparation: CheckedContinuation<Void, Never>?
        var failInstall = true
        let desktop = CodexDesktop(loadRelease: { release }, prepareUpdate: { release, library in
            prepareCount += 1
            await withCheckedContinuation { preparation = $0 }
            let folder = library.appendingPathComponent("prepared-fixture")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return CodexPreparedUpdate(app: InstalledCodex(url: folder.appendingPathComponent("Codex.app"), version: release.version, build: release.build), release: release, library: library, directory: folder)
        }, commitUpdate: { prepared in
            installCount += 1
            if failInstall { throw CodexLauncherError("Fixture app is still running") }
            return prepared.app
        })
        desktop.installed = old
        await desktop.check(force: true)
        let download = desktop.downloadAutomatically(in: root)
        precondition(download != nil && desktop.downloading && !desktop.installing && !desktop.readyToInstall)
        precondition(desktop.download(in: root) == nil)
        for _ in 0..<30 where preparation == nil { await Task.yield() }
        precondition(preparation != nil && prepareCount == 1 && installCount == 0)
        preparation?.resume()
        await download?.value
        precondition(desktop.readyToInstall && !desktop.downloading && installCount == 0)
        await desktop.check(force: true)
        precondition(desktop.readyToInstall && installCount == 0)
        do { try await desktop.install(in: root.appendingPathComponent("other")); fatalError("Wrong library accepted") } catch {}
        precondition(installCount == 0 && desktop.readyToInstall)
        do { try await desktop.install(in: root); fatalError("Install failure lost") } catch {}
        precondition(desktop.readyToInstall && !desktop.installing && installCount == 1)
        failInstall = false
        try await desktop.install(in: root)
        precondition(!desktop.readyToInstall && desktop.installed?.build == 99 && installCount == 2 && prepareCount == 1)
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("prepared-fixture").path))
        print("PASS: automatic downloads stop before installation; approval is explicit, library-bound, and retry reuses the verified download")

        var canceledPrepared: URL?
        let canceled = CodexDesktop(loadRelease: { release }, prepareUpdate: { release, library in
            try? await Task.sleep(for: .milliseconds(20))
            let folder = library.appendingPathComponent("canceled-fixture")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            canceledPrepared = folder
            return CodexPreparedUpdate(app: old, release: release, library: library, directory: folder)
        }, commitUpdate: { _ in fatalError("Cancellation installed an update") })
        await canceled.check(force: true)
        let cancellation = canceled.download(in: root)
        canceled.cancelDownload()
        await cancellation?.value
        precondition(!canceled.readyToInstall && !canceled.downloading && canceled.failure == nil)
        if let canceledPrepared { precondition(!FileManager.default.fileExists(atPath: canceledPrepared.path)) }
        let failed = CodexDesktop(loadRelease: { release }, prepareUpdate: { _, _ in throw CodexLauncherError("Bad signature") })
        await failed.check(force: true)
        await failed.download(in: root)?.value
        precondition(!failed.readyToInstall && !failed.downloading && failed.failure == "Bad signature")
        do { try await failed.install(in: root); fatalError("Unverified update installed") } catch {}
        print("PASS: canceled and unverified downloads cannot install and do not remain ready")
    }

    /// One profile that is slow to close must not hold back the others.
    @MainActor static func checkUpdateBatch(root: URL) async {
        let ids = (0..<4).map { _ in UUID() }
        let blocked = ids[0], stopped = ids[1], quick = ids[2], broken = ids[3]
        let approval = DesktopUpdateProcess(pid: -1, started: 1, path: "/fixture/Claude.app")
        let items = ids.map { ProfileUpdateBatch.Item(id: $0, target: root.appendingPathComponent("\($0).app"), closing: $0 == stopped ? nil : approval) }
        var results: [UUID: String] = [:], reopened: [UUID: Bool] = [:], versions: [URL: String] = [:], installs = 0
        var release: CheckedContinuation<Void, Never>?
        let batch = Task { @MainActor in
            await ProfileUpdateBatch.run(items, appName: "Claude", status: { results[$0] = $1 }) { finished in
                let failures = await DesktopInstallBatch.run(targets: items.map(\.target), version: "2.0.0",
                                                             read: { url in versions[url].map { InstalledDesktop(url: url, version: $0) } }, finished: finished) { url in
                    installs += 1
                    if url == items[0].target { await withCheckedContinuation { release = $0 } }
                    if url == items[3].target { throw LauncherError(message: "Disk full") }
                    versions[url] = "2.0.0"
                }
                throw LauncherError(message: failures.joined())
            } reopen: { item, updated in if item.closing != nil { reopened[item.id] = updated } }
        }
        func wait(_ condition: () -> Bool) async {
            for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        }
        await wait { release != nil && results[stopped] == "Updated" && results[quick] == "Updated" && results[broken] == "Disk full" }
        precondition(installs == 4 && results[stopped] == "Updated" && results[quick] == "Updated" && results[broken] == "Disk full")
        precondition(reopened == [quick: true, broken: false] && results[blocked] == "Updating…")
        DistributedNotificationCenter.default().postNotificationName(ProfileUpdateBatch.waitingToClose, object: items[0].target.path, userInfo: nil, deliverImmediately: true)
        await wait { results[blocked]?.hasPrefix("Waiting for Claude to close") == true }
        precondition(results[blocked]?.hasPrefix("Waiting for Claude to close") == true && results[quick] == "Updated")
        release?.resume()
        await batch.value
        precondition(results[blocked] == "Updated" && reopened[blocked] == true && results[broken] == "Disk full")
        print("PASS: profiles update together; one waiting to close says so and never delays, relabels or reopens the others")
    }
}
