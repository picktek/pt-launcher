import AppKit
import SwiftUI
import Combine

struct Profile: Identifiable, Codable {
    var id = UUID()
    var name: String
    var appFileName: String?
    var desktopPath: String
    var codePath: String
    var desktopBookmark: Data?
    var codeBookmark: Data?
    var usesDefaultClaude: Bool?
    var migratedFromDefault: Bool?
    var processID: Int32?
    var launchDate: Date?
    var launchedAppVersion: String?
    var accountEmail: String?
    var accountUUID: String?
}

enum ProfileSheet: String, Identifiable {
    case add, migrate, settings, desktop
    var id: String { rawValue }
}

@MainActor
final class ProfileStore: ObservableObject {
    @Published private(set) var profiles: [Profile] = []
    @Published var sheet: ProfileSheet?
    @Published var busy = false
    @Published var progress = ""
    @Published var error: String?
    @Published var notice: String?
    @Published private(set) var helperReady = false
    @Published private(set) var profilesLocation: String
    @Published private(set) var running: Set<UUID> = []
    @Published private(set) var activeProfileID: UUID?
    @Published var usage: [UUID: ProfileUsageState] = [:]
    @Published var usageRefreshing: Set<UUID> = []
    private var usageCheckedAt: [UUID: Date] = [:]
    private var usageIdentities: [UUID: ClaudeUsageIdentity] = [:]
    private let service = LaunchService()
    private let legacyRegistry: URL
    private var libraryRoot: URL?
    private var registryReadable = true
    private var observers: [NSObjectProtocol] = []
    let desktop = ClaudeDesktop()
    let actions = ProfileActionQueue()
    private var actionChanges: AnyCancellable?
    private var desktopChanges: AnyCancellable?

    static var realHome: URL {
        URL(fileURLWithPath: getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory(), isDirectory: true)
    }
    static var suggestedRoot: URL { realHome.appendingPathComponent("Developer/_pt_launcher", isDirectory: true) }
    var usesSuggestedLocation: Bool {
        URL(fileURLWithPath: profilesLocation).resolvingSymlinksInPath() == Self.suggestedRoot.resolvingSymlinksInPath()
    }
    var displayLocation: String {
        let path = usesSuggestedLocation ? Self.suggestedRoot.path : profilesLocation
        return path.replacingOccurrences(of: Self.realHome.path + "/", with: "~/")
    }
    var claudeInstalled: Bool { desktop.installed != nil }
    @Published var accountStates: [UUID: String] = [:]
    private var lastRecovery: Date?
    func recoverRunningProfiles() async {
        #if DESIGN_PREVIEW
        if isDesignPreview { return }
        #endif
        guard registryReadable, !busy, !actions.busy, Date().timeIntervalSince(lastRecovery ?? .distantPast) >= 60 else { return }
        lastRecovery = Date()
        guard (try? await service.prepareForBackgroundRead()) == true else { return }
        let requestedRoot = libraryRoot
        for profile in profiles where application(for: profile) == nil {
            guard !Task.isCancelled, !busy, !actions.busy, requestedRoot == libraryRoot,
                  let folder = try? access(profile.desktopBookmark) else { continue }
            defer { folder.stopAccessingSecurityScopedResource() }
            guard let response = try? await service.execute(["status", folder.resolvingSymlinksInPath().standardizedFileURL.path]),
                  requestedRoot == libraryRoot,
                  let app = DesktopAppDiscovery.runningApplication(response, bundleID: LaunchService.claudeID),
                  let launched = app.launchDate,
                  let i = profiles.firstIndex(where: { $0.id == profile.id && $0.desktopBookmark == profile.desktopBookmark }) else { continue }
            var updated = profiles
            updated[i].processID = app.processIdentifier
            updated[i].launchDate = launched
            updated[i].launchedAppVersion = app.bundleURL.flatMap { InstalledDesktop.versionAtLaunch($0, launched: launched) }
            do { try save(updated) } catch { self.error = error.localizedDescription }
        }
        refreshRunningState()
    }
    func runningVersion(_ profile: Profile) -> String? {
        guard let app = application(for: profile), let launched = app.launchDate else { return nil }
        return profile.launchedAppVersion ?? app.bundleURL.flatMap { InstalledDesktop.versionAtLaunch($0, launched: launched) }
    }
    func needsReopen(_ profile: Profile) -> Bool {
        InstalledDesktop.needsReopen(running: runningVersion(profile), installed: installedApp(for: profile)?.version)
    }
    private var apps: ManagedProviderApps { .claude(library: URL(fileURLWithPath: profilesLocation)) }
    func appURL(for profile: Profile) -> URL { apps.appURL(id: profile.id, fileName: profile.appFileName) }
    private func legacyAppURL(for profile: Profile) -> URL { apps.legacyApp(profile.id) }
    var hasLibraryApps: Bool {
        #if DESIGN_PREVIEW
        if isDesignPreview { return previewLibraryApps }
        #endif
        return apps.hasLibraryApps(profiles.map(\.id))
    }
    private func migrateLibraryApps(skippingRunning: Bool = false) async throws {
        try await apps.migrateLibraryApps(profiles.map { ($0.id, $0.name) }, skippingRunning: skippingRunning, progress: { progress = $0 }) { id in
            if let profile = profiles.first(where: { $0.id == id }) { _ = try await prepareApp(for: profile) }
        }
    }
    func moveAppsToApplications() async {
        guard !busy, !actions.busy, !desktop.working, desktop.phase != .installing else { return }
        busy = true; error = nil
        defer { busy = false; refresh() }
        do {
            guard let root = try root() else { return }
            defer { root.stopAccessingSecurityScopedResource() }
            try await migrateLibraryApps()
            notice = "Claude apps are in Applications. Your profile data stayed in its library."
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
    private func prepareApp(for profile: Profile, allowMissing: Bool = false) async throws -> URL {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { throw CancellationError() }
        var current = profiles[index]
        let others = profiles.filter { $0.id != current.id }.map(\.appFileName)
        if let fileName = try apps.newFileName(id: current.id, name: current.name, saved: current.appFileName, others: others) {
            current.appFileName = fileName
            var updated = profiles; updated[index] = current
            try save(updated)
        }
        return try await apps.prepare(id: current.id, fileName: current.appFileName, installed: desktop.installed?.url, allowMissing: allowMissing)
    }
    func installedApp(for profile: Profile) -> InstalledDesktop? {
        let target = appURL(for: profile)
        if FileManager.default.fileExists(atPath: target.path) { return InstalledDesktop.read(target) }
        if let legacy = InstalledDesktop.read(legacyAppURL(for: profile)) { return legacy }
        return application(for: profile)?.bundleURL.flatMap(InstalledDesktop.read) ?? desktop.installed
    }
    func updateApproval(_ id: UUID) -> DesktopUpdateProcess? {
        profiles.first(where: { $0.id == id }).flatMap { application(for: $0) }.flatMap(DesktopUpdateProcess.init)
    }
    /// Updates the selected profiles in one batch. `approvals` are the running
    /// processes captured at the click; those profiles reopen when they are done.
    func updateProfiles(_ ids: [UUID], closing approvals: [UUID: DesktopUpdateProcess], status: @escaping (UUID, String) -> Void) async {
        func fail(_ error: Error) { for id in ids { status(id, ProfileUpdateBatch.message(error)) } }
        guard !busy, !actions.busy else { return fail(LauncherError(message: "Claude profiles are busy. Try again in a moment.")) }
        guard desktop.phase == .ready else { return fail(LauncherError(message: "Download the update before installing.")) }
        busy = true
        defer { busy = false; desktop.releaseDestination(); refresh() }
        do {
            guard let root = try root() else { throw CancellationError() }
            defer { root.stopAccessingSecurityScopedResource() }
            let access = try ApplicationsAccess.acquire()
            defer { access.stopAccessingSecurityScopedResource() }
            progress = "Preparing Claude update…"
            var items: [ProfileUpdateBatch.Item] = []
            for id in ids {
                do {
                    guard let profile = profiles.first(where: { $0.id == id }) else { throw LauncherError(message: "This profile is no longer in the library.") }
                    items.append(.init(id: id, target: try await prepareApp(for: profile, allowMissing: true), closing: approvals[id]))
                } catch { status(id, ProfileUpdateBatch.message(error)) }
            }
            let owners = Dictionary(items.map { ($0.target, ManagedApplications.owner($0.id)) }, uniquingKeysWith: { first, _ in first })
            let closing = Dictionary(items.compactMap { item in item.closing.map { (item.target, $0) } }, uniquingKeysWith: { first, _ in first })
            await ProfileUpdateBatch.run(items, appName: "Claude", status: status) { [self] finished in
                guard try desktop.chooseDestination(in: root, targets: items.map(\.target)) else { throw LauncherError(message: "Download the update before installing.") }
                try await desktop.install(owners: owners, closing: closing, finished: finished)
            } reopen: { [self] item, updated in
                guard let profile = profiles.first(where: { $0.id == item.id }) else { return }
                if updated, ManagedApplications.exists(legacyAppURL(for: profile)) { _ = try await prepareApp(for: profile) }
                if item.closing != nil { try await open(profile) }
            }
        } catch { fail(error) }
    }
    func runtimeDetail(_ profile: Profile) -> String? {
        guard running.contains(profile.id) else { return nil }
        var known = runningVersion(profile)
        #if DESIGN_PREVIEW
        if isDesignPreview { known = known ?? profile.launchedAppVersion }
        #endif
        guard let version = known else { return "Desktop version unknown · reopen to check" }
        let opened = profile.launchDate.map { " · opened " + $0.formatted(.dateTime.month().day()) } ?? ""
        return "Desktop \(version)\(opened)"
    }
    var profilesNeedingReopen: [Profile] { profiles.filter(needsReopen) }
    var desktopHomeStatus: String {
        guard desktop.isCurrent, !desktop.working, !desktop.installationInProgress else { return desktop.homeStatus }
        if !profilesNeedingReopen.isEmpty { return "Reopen for update" }
        if profiles.contains(where: { running.contains($0.id) && runningVersion($0) == nil }) { return "Running version unknown" }
        return desktop.homeStatus
    }
    var desktopHomeHelp: String {
        if desktop.updateAvailable { return desktop.homeHelp }
        guard !profilesNeedingReopen.isEmpty, let installed = desktop.installed else { return desktop.homeHelp }
        return "Claude \(installed.version) is installed. Close and reopen \(profilesNeedingReopen.map(\.name).joined(separator: ", ")) when you’re ready to use it."
    }

    #if DESIGN_PREVIEW
    private var isDesignPreview = false
    var previewLibraryApps = false
    /// Rendering fixtures never read or write the user's profile registry.
    init(previewProfiles: [Profile], runningIDs: Set<UUID> = [], helperReady: Bool = true, busy: Bool = false, progress: String = "", error: String? = nil) {
        legacyRegistry = URL(fileURLWithPath: "/dev/null")
        profilesLocation = Self.suggestedRoot.path
        profiles = previewProfiles
        running = runningIDs
        self.helperReady = helperReady
        self.busy = busy
        self.progress = progress
        self.error = error
        isDesignPreview = true
        desktop.configurePreview(installed: true, checked: true)
        actionChanges = actions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        desktopChanges = desktop.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
    #endif

    init() {
        UserDefaults.standard.removeObject(forKey: "claudeLiveUsageEnabled")
        legacyRegistry = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Claude Launcher/profiles.json")
        profilesLocation = UserDefaults.standard.string(forKey: "profilesRootPath") ?? Self.suggestedRoot.path
        do {
            if FileManager.default.fileExists(atPath: legacyRegistry.path) {
                profiles = try JSONDecoder().decode([Profile].self, from: Data(contentsOf: legacyRegistry))
            }
            if let bookmark = UserDefaults.standard.data(forKey: "profilesRootBookmark") {
                let root = try access(bookmark)
                defer { root.stopAccessingSecurityScopedResource() }
                try rememberRoot(root)
            }
        } catch {
            registryReadable = false
            self.error = "Your profile list could not be read. It has been kept intact. \(error.localizedDescription)"
        }
        refresh()
        actionChanges = actions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        desktopChanges = desktop.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        for notification in [NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: notification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshRunningState() }
            })
        }
    }

    private func save(_ updated: [Profile]) throws {
        guard registryReadable else { throw LauncherError(message: "The saved profile list needs repair before it can be changed. Your data has been preserved.") }
        if libraryRoot == nil {
            guard let root = try root() else { throw CancellationError() }
            root.stopAccessingSecurityScopedResource()
        }
        guard let libraryRoot else { throw LauncherError(message: "Choose your Launcher folder first.") }
        try LibraryFiles.saveRegistry(JSONEncoder().encode(updated), in: libraryRoot)
        profiles = updated
    }
    private func application(for profile: Profile) -> NSRunningApplication? {
        guard let pid = profile.processID, let date = profile.launchDate,
              let app = DesktopAppDiscovery.application(pid: pid), !app.isTerminated,
              app.bundleIdentifier == LaunchService.claudeID, let currentDate = app.launchDate,
              abs(currentDate.timeIntervalSince(date)) < 1 else { return nil }
        return app
    }
    func refresh() {
        #if DESIGN_PREVIEW
        if isDesignPreview { return }
        #endif
        helperReady = service.ready
        desktop.refresh()
        refreshRunningState()
        refreshAccountEmails()
    }
    func refreshAccountEmails() {
        #if DESIGN_PREVIEW
        if isDesignPreview { return }
        #endif
        guard registryReadable, libraryRoot != nil, !busy else { return }
        var updated = profiles
        var changed = false
        for i in updated.indices {
            // Resolve saved grants: their URLs can follow a moved library even
            // when the registry's display paths still point to its old location.
            guard let desktop = try? access(updated[i].desktopBookmark) else { accountStates[updated[i].id] = "Account check unavailable"; continue }
            defer { desktop.stopAccessingSecurityScopedResource() }
            guard let code = try? access(updated[i].codeBookmark) else { accountStates[updated[i].id] = "Account check unavailable"; continue }
            defer { code.stopAccessingSecurityScopedResource() }
            let id = updated[i].id
            guard let desktopConfig = UsageJSON.object(desktop.appendingPathComponent("config.json")) else {
                accountStates[id] = "Account check unavailable"
                usage[id] = .unavailable("Account check unavailable · try again")
                continue
            }
            let activeAccount = UsageJSON.identifier(desktopConfig["lastKnownAccountUuid"])
            let identity = ClaudeUsageIdentity.read(desktop: desktop, code: code)
            if identity != usageIdentities[id] {
                usageIdentities[id] = identity
                usage[id] = .pending
                usageCheckedAt.removeValue(forKey: id)
            }
            if let verified = updated[i].accountUUID, verified == activeAccount, let email = updated[i].accountEmail {
                accountStates[id] = email
                continue
            }
            if updated[i].accountUUID != nil, updated[i].accountUUID != activeAccount {
                updated[i].accountUUID = nil; updated[i].accountEmail = nil; changed = true
                usage[id] = .pending; usageCheckedAt.removeValue(forKey: id)
            }
            guard case .resolved(let email) = ProfileIdentity.currentEmail(desktop: desktop, code: code) else {
                accountStates[id] = "Account check unavailable"
                usage[id] = .unavailable("Account check unavailable · try again")
                continue
            }
            accountStates[id] = email ?? "Account not detected yet · sign in inside Claude"
            guard updated[i].accountEmail != email else { continue }
            updated[i].accountEmail = email
            changed = true
        }
        if changed {
            do { try save(updated) }
            catch { self.error = "Account details could not be saved. \(error.localizedDescription)" }
        }
    }
    func refreshUsage(_ id: UUID, allowDesktopPermission: Bool = false) async {
        #if DESIGN_PREVIEW
        if isDesignPreview { return }
        #endif
        guard !busy, registryReadable, !usageRefreshing.contains(id),
              let profile = profiles.first(where: { $0.id == id }),
              allowDesktopPermission || Date().timeIntervalSince(usageCheckedAt[id] ?? .distantPast) >= 30 else { return }
        guard let folder = try? access(profile.desktopBookmark) else { usage[id] = .unavailable("Profile folder is unavailable"); return }
        defer { folder.stopAccessingSecurityScopedResource() }
        guard let account = UsageJSON.identifier(UsageJSON.object(folder.appendingPathComponent("config.json"))?["lastKnownAccountUuid"]) else {
            usage[id] = .unavailable("Desktop account unavailable · open this profile"); return
        }
        let requestedRoot = libraryRoot
        usageRefreshing.insert(id); usageCheckedAt[id] = Date()
        defer { usageRefreshing.remove(id) }
        do {
            guard let reader = Bundle.main.url(forAuxiliaryExecutable: "ClaudeDesktopUsageReader") else {
                usage[id] = .unavailable("The desktop usage reader is missing. Reinstall PT Launcher."); return
            }
            let raw = try await DesktopUsageProcess.read(reader: reader, desktop: folder, account: account, allowPrompt: allowDesktopPermission)
            guard requestedRoot == libraryRoot, let index = profiles.firstIndex(where: { $0.id == id && $0.desktopBookmark == profile.desktopBookmark }),
                  UsageJSON.identifier(UsageJSON.object(folder.appendingPathComponent("config.json"))?["lastKnownAccountUuid"]) == account else {
                usage[id] = .unavailable("Account changed · check again"); usageCheckedAt.removeValue(forKey: id); return
            }
            guard let result = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { throw LauncherError(message: "Invalid usage response.") }
            usage[id] = ClaudeDesktopUsageParser.parse(result, expectedAccount: account)
            if let verified = result["account"] as? [String: Any], UsageJSON.identifier(verified["uuid"]) == account,
               let email = ProfileIdentity.email(in: verified) {
                accountStates[id] = email
                if profiles[index].accountEmail != email || profiles[index].accountUUID != account {
                    var updated = profiles; updated[index].accountEmail = email; updated[index].accountUUID = account
                    try save(updated)
                }
            }
        } catch {
            guard requestedRoot == libraryRoot else { return }
            usage[id] = .unavailable("Desktop usage unavailable · try again")
        }
    }
    func refreshUsageIfNeeded() async {
        #if DESIGN_PREVIEW
        if isDesignPreview { return }
        #endif
        for id in profiles.map(\.id) {
            guard !Task.isCancelled, !busy else { return }
            if UsageRefreshPolicy.isDue(usage[id], lastAttempt: usageCheckedAt[id]) { await refreshUsage(id) }
        }
    }

    private func refreshRunningState() {
        let applications = profiles.compactMap { profile in application(for: profile).map { (profile.id, $0) } }
        let updatedRunning = Set(applications.map { $0.0 })
        let updatedActive = applications.first { $0.1.isActive }?.0
        if running != updatedRunning { running = updatedRunning }
        if activeProfileID != updatedActive { activeProfileID = updatedActive }
    }
    /// Focus only an existing process whose PID and launch date still match.
    func focusRunningProfile(_ id: UUID) async {
        guard !busy, desktop.phase != .installing else { return }
        actions.enqueue(id, message: "Focusing…") { [self] in
            defer { refresh() }
            guard let current = profiles.first(where: { $0.id == id }), let app = application(for: current) else { return }
            NSApp.yieldActivation(to: app)
            if !app.activate(from: .current, options: [.activateAllWindows]) {
                guard try await prepareLaunching() else { return }
                try await service.focus(app)
            }
        }
    }

    deinit { libraryRoot?.stopAccessingSecurityScopedResource(); for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) } }
    private func makeBookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
    private func access(_ data: Data?) throws -> URL {
        guard let data else { throw LauncherError(message: "Folder access needs to be renewed. Choose the profile’s folder again from its menu.") }
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        guard url.startAccessingSecurityScopedResource() else { throw LauncherError(message: "The profile folder is unavailable. Reconnect it from the profile’s menu.") }
        return url
    }

    @discardableResult
    func chooseLocation() -> Bool {
        guard !busy, !actions.busy, !desktop.installationInProgress else { return false }
        let panel = folderPanel(title: "Choose Claude Profile Library", message: "Open an existing library or choose a folder for new profiles. Your current library stays in place.", prompt: "Use Library", directory: URL(fileURLWithPath: profilesLocation))
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        defer { url.stopAccessingSecurityScopedResource() }
        do { try connectLibrary(url); return true } catch { self.error = error.localizedDescription; return false }
    }
    func connectLibrary(_ url: URL) throws {
        guard !busy, !actions.busy, running.isEmpty, !desktop.installationInProgress else {
            throw LauncherError(message: "Close managed profiles and finish downloads before switching libraries. All files stay in place.")
        }
        try Self.validateLibrary(url)
        let previousRoot = libraryRoot
        let previousProfiles = profiles
        libraryRoot = nil; profiles = []
        do {
            try rememberRoot(url)
            previousRoot?.stopAccessingSecurityScopedResource()
            refresh()
        } catch {
            libraryRoot = previousRoot; profiles = previousProfiles
            throw error
        }
    }
    static func validateLibrary(_ root: URL) throws {
        let registry = LibraryFiles.registry(in: root)
        guard FileManager.default.fileExists(atPath: registry.path) else { return }
        let values = try JSONDecoder().decode([Profile].self, from: Data(contentsOf: registry))
        guard Set(values.map(\.id)).count == values.count else {
            throw LauncherError(message: "The library has duplicate profiles. Its registry has been preserved.")
        }
    }
    private func rememberRoot(_ url: URL) throws {
        let url = url.resolvingSymlinksInPath().standardizedFileURL
        let data = try makeBookmark(url)
        let retained = try access(data)
        var accepted = false
        defer { if !accepted { retained.stopAccessingSecurityScopedResource() } }
        if let old = libraryRoot, old.path != url.path {
            try relocateLibrary(from: old, to: url)
        } else if libraryRoot == nil {
            try LibraryFiles.prepare(LibraryFiles.metadata(in: url), in: url)
            let registry = LibraryFiles.registry(in: url)
            let fm = FileManager.default
            if fm.fileExists(atPath: registry.path) {
                profiles = try JSONDecoder().decode([Profile].self, from: Data(contentsOf: registry))
                // A newly selected library grants access to its descendants. Refresh
                // bookmarks made by a previous launcher bundle without moving files.
                for i in profiles.indices {
                    let desktop = URL(fileURLWithPath: profiles[i].desktopPath).resolvingSymlinksInPath()
                    let code = URL(fileURLWithPath: profiles[i].codePath).resolvingSymlinksInPath()
                    if desktop.path.hasPrefix(url.path + "/"), code.path.hasPrefix(url.path + "/") {
                        profiles[i].desktopBookmark = try makeBookmark(desktop)
                        profiles[i].codeBookmark = try makeBookmark(code)
                    }
                }

            } else {
                try LibraryFiles.saveRegistry(JSONEncoder().encode(profiles), in: url)
            }
            // Consolidate the old app-container record only after verified write.
            if fm.fileExists(atPath: legacyRegistry.path) {
                let old = try Data(contentsOf: legacyRegistry)
                let preserved = LibraryFiles.metadata(in: url).appendingPathComponent("profiles-before-consolidation.json")
                if !fm.fileExists(atPath: preserved.path) { try old.write(to: preserved, options: .atomic) }
                guard try Data(contentsOf: preserved) == old else { throw LauncherError(message: "The saved profile list could not be verified. Its original has been preserved.") }
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: preserved.path)
                try fm.removeItem(at: legacyRegistry)
            }
        }
        // Keep the chosen library available for registry reads and managed apps.
        libraryRoot?.stopAccessingSecurityScopedResource()
        if libraryRoot != retained { usage = [:]; usageCheckedAt = [:]; usageIdentities = [:] }
        libraryRoot = retained
        accepted = true
        registryReadable = true
        UserDefaults.standard.set(data, forKey: "profilesRootBookmark")
        UserDefaults.standard.set(url.path, forKey: "profilesRootPath")
        profilesLocation = url.path
        desktop.refresh()
    }
    private func relocateLibrary(from old: URL, to new: URL) throws {
        guard running.isEmpty, !desktop.installationInProgress else {
            throw LauncherError(message: "Close your running profiles and finish the Claude download before moving your Launcher folder.")
        }
        let runningManagedApp = NSRunningApplication.runningApplications(withBundleIdentifier: LaunchService.claudeID).contains {
            $0.bundleURL?.resolvingSymlinksInPath().path.hasPrefix(LibraryFiles.metadata(in: old).path + "/") == true
        }
        guard !runningManagedApp else { throw LauncherError(message: "Close Claude before moving its Launcher folder.") }
        var names = ["_claude_launcher"]
        var updated = profiles
        for i in updated.indices {
            let desktop = URL(fileURLWithPath: updated[i].desktopPath).resolvingSymlinksInPath()
            let code = URL(fileURLWithPath: updated[i].codePath).resolvingSymlinksInPath()
            let parent = desktop.deletingLastPathComponent()
            guard parent == code.deletingLastPathComponent(), parent.deletingLastPathComponent() == old else {
                throw LauncherError(message: "Reconnect profiles stored outside this library before moving it.")
            }
            names.append(parent.lastPathComponent)
            updated[i].desktopPath = new.appendingPathComponent(parent.lastPathComponent + "/desktop").path
            updated[i].codePath = new.appendingPathComponent(parent.lastPathComponent + "/code").path
        }
        try LibraryFiles.relocate(names: names, from: old, to: new)
        do {
            for i in updated.indices {
                updated[i].desktopBookmark = try makeBookmark(URL(fileURLWithPath: updated[i].desktopPath))
                updated[i].codeBookmark = try makeBookmark(URL(fileURLWithPath: updated[i].codePath))
            }
            try LibraryFiles.saveRegistry(JSONEncoder().encode(updated), in: new)
        } catch {
            try LibraryFiles.relocate(names: names, from: new, to: old)
            try LibraryFiles.saveRegistry(JSONEncoder().encode(profiles), in: old)
            throw error
        }
        if let app = UserDefaults.standard.string(forKey: "preferredClaudeAppPath"), app.hasPrefix(old.path + "/") {
            UserDefaults.standard.set(new.path + app.dropFirst(old.path.count), forKey: "preferredClaudeAppPath")
        }
        profiles = updated
    }
    private func folderPanel(title: String, message: String, prompt: String, directory: URL) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title; panel.message = message; panel.prompt = prompt
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false; panel.directoryURL = directory
        return panel
    }
    private func root() throws -> URL? {
        if let bookmark = UserDefaults.standard.data(forKey: "profilesRootBookmark") {
            let url = try access(bookmark)
            do { try rememberRoot(url) } catch { url.stopAccessingSecurityScopedResource(); throw error }
            return url
        }
        // A shared PT library needs only one grant, regardless of the first app used.
        if let shared = UserDefaults.standard.data(forKey: "libraryBookmark") {
            let granted = try access(shared)
            defer { granted.stopAccessingSecurityScopedResource() }
            try rememberRoot(granted)
            return try access(UserDefaults.standard.data(forKey: "profilesRootBookmark"))
        }
        // Start at an existing parent; the app creates all missing folders.
        let desired = URL(fileURLWithPath: profilesLocation, isDirectory: true)
        var parent = desired
        while !FileManager.default.fileExists(atPath: parent.path), parent.path != "/" { parent.deleteLastPathComponent() }
        let panel = folderPanel(title: "Allow Your Launcher Folder", message: "Allow access here and we’ll create \(displayLocation) for you.", prompt: "Allow", directory: parent)
        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        defer { chosen.stopAccessingSecurityScopedResource() }
        let base = chosen.resolvingSymlinksInPath().standardizedFileURL.path
        let target = desired.resolvingSymlinksInPath().standardizedFileURL.path
        guard target == base || target.hasPrefix(base + "/") else {
            throw LauncherError(message: "Choose the folder shown to create the default location, or use Change Folder to pick a different location.")
        }
        try FileManager.default.createDirectory(at: desired, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try rememberRoot(desired)
        return try access(UserDefaults.standard.data(forKey: "profilesRootBookmark"))
    }
    private func freshDestination(in root: URL, name: String) -> URL {
        let parts = name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let slug = String((parts.isEmpty ? "profile" : parts.joined(separator: "-")).prefix(64))
        var candidate = root.appendingPathComponent(slug, isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(slug)-\(suffix)", isDirectory: true); suffix += 1
        }
        return candidate
    }
    private func prepareLaunching() async throws -> Bool {
        guard claudeInstalled else { sheet = .desktop; return false }
        guard desktop.phase != .installing else { sheet = .desktop; return false }
        if !service.ready {
            progress = "Setting up profile launching…"
            guard try await service.install() else { return false }
            refresh()
        }
        return true
    }
    func setup() async {
        guard !busy else { return }; busy = true; error = nil
        defer { busy = false; refresh() }
        do { if try await prepareLaunching() { notice = "Profile launching is ready." } }
        catch { self.error = error.localizedDescription }
    }
    func disableHelper() { service.turnOff(); refresh() }
    func showDesktopSetup() { desktop.refresh(); sheet = .desktop }
    func checkDesktopFromHome() async {
        guard !busy else { return }
        let showInstaller = await desktop.homeNeedsInstaller()
        if showInstaller, sheet == nil, !busy { sheet = .desktop }
        else if desktop.isCurrent, !profilesNeedingReopen.isEmpty { notice = desktopHomeHelp }
    }
    func downloadClaudeAutomatically() {
        guard !busy, let libraryRoot else { return }
        desktop.downloadAutomatically(in: libraryRoot)
    }
    func downloadClaude() {
        do {
            guard let root = try root() else { return }
            defer { root.stopAccessingSecurityScopedResource() }
            desktop.download(in: root)
        } catch { self.error = error.localizedDescription }
    }
    func continueClaudeInstaller(allowClosing: Bool = false) async {
        guard !busy, !actions.busy, desktop.phase == .ready else { return }
        // Capture approvals at the click: an app opened later is never closed.
        let approvals = allowClosing ? DesktopUpdateProcess.running(LaunchService.claudeID) : []
        busy = true; error = nil
        defer { desktop.releaseDestination(); busy = false; refresh() }
        do {
            guard let root = try root() else { return }
            defer { root.stopAccessingSecurityScopedResource() }
            let access = try ApplicationsAccess.acquire()
            defer { access.stopAccessingSecurityScopedResource() }
            // Migration has its own explicit action; it must finish before an update.
            if hasLibraryApps { try await migrateLibraryApps(skippingRunning: true) }
            guard try desktop.chooseDestination(in: root) else { return }
            progress = "Preparing Claude update…"
            try await desktop.install(approvals: approvals)
        } catch { self.error = error.localizedDescription }
    }
    func useDefaultLocation() {
        guard !busy else { return }
        let panel = folderPanel(title: "Use the Default Launcher Folder", message: "Open this library. Your current library stays in place.", prompt: "Use Folder", directory: Self.suggestedRoot)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        do { try connectLibrary(url) } catch { self.error = error.localizedDescription }
    }

    func add(name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !busy, !actions.busy else { return }
        busy = true; error = nil; progress = "Preparing your profile…"
        defer { busy = false; refresh() }
        do {
            guard try await prepareLaunching(), let root = try root() else { return }
            defer { root.stopAccessingSecurityScopedResource() }
            let directory = freshDestination(in: root, name: name)
            let desktop = directory.appendingPathComponent("desktop", isDirectory: true)
            let code = directory.appendingPathComponent("code", isDirectory: true)
            try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let profile = Profile(name: name, desktopPath: desktop.path, codePath: code.path, desktopBookmark: try makeBookmark(desktop), codeBookmark: try makeBookmark(code))
            try save(profiles + [profile])
            sheet = nil
            try await open(profile)
        } catch { self.error = error.localizedDescription }
    }
    private func open(_ profile: Profile) async throws {
        if let app = application(for: profile) {
            NSApp.yieldActivation(to: app)
            if !app.activate(from: .current, options: [.activateAllWindows]) { try await service.focus(app) }
            return
        }
        let desktop = try access(profile.desktopBookmark)
        defer { desktop.stopAccessingSecurityScopedResource() }
        let code = try access(profile.codeBookmark)
        defer { code.stopAccessingSecurityScopedResource() }
        guard FileManager.default.fileExists(atPath: desktop.path), FileManager.default.fileExists(atPath: code.path) else {
            throw LauncherError(message: "This profile’s folder has moved or is unavailable. Reconnect it from the profile’s menu.")
        }
        progress = "Opening \(profile.name)…"
        // Recover a live legacy instance before attempting to move its bundle.
        // A stale/missing saved PID must not turn Open into a migration error.
        if let response = try? await service.execute(["status", desktop.resolvingSymlinksInPath().standardizedFileURL.path]),
           let existing = DesktopAppDiscovery.runningApplication(response, bundleID: LaunchService.claudeID),
           let launched = existing.launchDate, let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            var updated = profiles
            updated[index].processID = existing.processIdentifier; updated[index].launchDate = launched
            updated[index].launchedAppVersion = existing.bundleURL.flatMap { InstalledDesktop.versionAtLaunch($0, launched: launched) }
            try save(updated)
            NSApp.yieldActivation(to: existing)
            if !existing.activate(from: .current, options: [.activateAllWindows]) { try await service.focus(existing) }
            refreshRunningState()
            return
        }
        let target = try await prepareApp(for: profile)
        guard let selectedApp = InstalledDesktop.read(target) else { throw LauncherError(message: "This profile’s Claude app could not be verified. Update it before opening.") }
        let launchStarted = Date()
        let app = try await service.launch(desktop: desktop, code: code, app: selectedApp.url)
        var updated = profiles
        guard let i = updated.firstIndex(where: { $0.id == profile.id }) else { return }
        updated[i].processID = app.processIdentifier; updated[i].launchDate = app.launchDate
        // Keep this snapshot across app updates: reading Info.plist later can
        // describe the replacement on disk instead of this running process.
        updated[i].launchedAppVersion = (app.launchDate ?? .distantPast) >= launchStarted && app.bundleURL?.resolvingSymlinksInPath() == selectedApp.url.resolvingSymlinksInPath()
            ? selectedApp.version : app.bundleURL.flatMap { url in app.launchDate.flatMap { InstalledDesktop.versionAtLaunch(url, launched: $0) } }
        updated[i].desktopPath = desktop.path; updated[i].codePath = code.path
        updated[i].desktopBookmark = try makeBookmark(desktop); updated[i].codeBookmark = try makeBookmark(code)
        try save(updated)
        refreshRunningState()
    }
    func launch(_ profile: Profile) async {
        guard !busy, desktop.phase != .installing else { return }
        if running.contains(profile.id) { await focusRunningProfile(profile.id); return }
        actions.enqueue(profile.id, message: "Opening…") { [self] in
            defer { refresh() }
            guard let current = profiles.first(where: { $0.id == profile.id }), try await prepareLaunching() else { return }
            try await open(current)
        }
    }
    func close(_ profile: Profile) async {
        guard !busy, desktop.phase != .installing else { return }
        actions.enqueue(profile.id, message: "Closing…") { [self] in
            defer { refresh() }
            guard let current = profiles.first(where: { $0.id == profile.id }), let app = application(for: current) else { return }
            try await service.close(app)
        }
    }
    func rename(_ profile: Profile, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !busy, !actions.contains(profile.id) else { return }
        var updated = profiles
        guard let i = updated.firstIndex(where: { $0.id == profile.id }) else { return }
        updated[i].name = clean
        do { try save(updated) } catch { self.error = error.localizedDescription }
    }
    func remove(_ profile: Profile) {
        guard !busy, !actions.contains(profile.id) else { return }
        do { try save(profiles.filter { $0.id != profile.id }); refresh(); notice = "Removed from the list. Its files are still in your profiles folder." }
        catch { self.error = error.localizedDescription }
    }
    func reveal(_ profile: Profile) {
        do { let url = try access(profile.desktopBookmark); defer { url.stopAccessingSecurityScopedResource() }; NSWorkspace.shared.activateFileViewerSelecting([url]) }
        catch { self.error = error.localizedDescription }
    }
    func reconnect(_ profile: Profile) {
        guard !busy, !actions.contains(profile.id) else { return }
        let panel = folderPanel(title: "Reconnect \(profile.name)", message: "Choose this profile’s folder, containing its desktop and code folders.", prompt: "Reconnect", directory: URL(fileURLWithPath: profile.desktopPath).deletingLastPathComponent())
        guard panel.runModal() == .OK, let url = panel.url else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let desktop = url.appendingPathComponent("desktop"); let code = url.appendingPathComponent("code")
            for folder in [desktop, code] {
                guard (try folder.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { throw LauncherError(message: "Choose the profile folder containing both desktop and code.") }
            }
            var updated = profiles
            guard let i = updated.firstIndex(where: { $0.id == profile.id }) else { return }
            updated[i].desktopPath = desktop.path; updated[i].codePath = code.path
            updated[i].desktopBookmark = try makeBookmark(desktop); updated[i].codeBookmark = try makeBookmark(code)
            try save(updated)
        } catch { self.error = error.localizedDescription }
    }
    func migrate() async {
        guard !busy, !actions.busy else { return }; busy = true; error = nil; notice = nil
        defer { busy = false; refresh() }
        do {
            guard try await prepareLaunching() else { return }
            let panel = folderPanel(title: "Allow Access to Your Existing Claude", message: "Allow your home folder so we can copy your Claude data into a managed profile. Your original files stay where they are.", prompt: "Allow Migration", directory: Self.realHome)
            guard panel.runModal() == .OK, let home = panel.url else { return }
            defer { home.stopAccessingSecurityScopedResource() }
            guard home.resolvingSymlinksInPath() == Self.realHome.resolvingSymlinksInPath() else { throw LauncherError(message: "Select your home folder shown in the access dialog so we can find your existing Claude.") }
            // A home-folder grant also allows creating the default root. No second
            // folder dialog is needed for the usual migration path.
            if UserDefaults.standard.data(forKey: "profilesRootBookmark") == nil, profilesLocation == Self.suggestedRoot.path {
                try FileManager.default.createDirectory(at: Self.suggestedRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try rememberRoot(Self.suggestedRoot)
            }
            guard let root = try root() else { return }
            defer { root.stopAccessingSecurityScopedResource() }
            let desktop = home.appendingPathComponent("Library/Application Support/Claude")
            guard FileManager.default.fileExists(atPath: desktop.path) else { throw LauncherError(message: "No existing Claude Desktop data was found. Create a new profile to get started.") }
            var items = [ProfileMigration.Item(source: desktop, destinationName: "desktop")]
            for (path, name) in [(".claude", "code"), (".claude.json", "legacy-code-settings")] {
                let source = home.appendingPathComponent(path)
                if FileManager.default.fileExists(atPath: source.path) { items.append(.init(source: source, destinationName: name)) }
            }
            progress = "Recognizing your account…"
            let identity = ProfileIdentity.detect(desktop: desktop, code: home.appendingPathComponent(".claude"), legacySettings: home.appendingPathComponent(".claude.json"))
            let profileName = identity?.label ?? "My Claude"
            let destination = freshDestination(in: root, name: profileName)
            let task = Task.detached(priority: .userInitiated) { [items] in
                try ProfileMigration.copyVerified(items: items, destination: destination) { message in
                    Task { @MainActor in self.progress = message }
                }
            }
            let result = try await task.value
            let newDesktop = result.destination.appendingPathComponent("desktop")
            let newCode = result.destination.appendingPathComponent("code")
            let profile = Profile(name: profileName, desktopPath: newDesktop.path, codePath: newCode.path, desktopBookmark: try makeBookmark(newDesktop), codeBookmark: try makeBookmark(newCode), migratedFromDefault: true, accountEmail: identity?.email)
            try save(profiles + [profile])
            sheet = nil
            notice = "\(profileName) is ready. Your original profile is unchanged. Open this copy here, or open Claude directly for the original."
            try await open(profile)
        } catch { self.error = error.localizedDescription }
    }
}
