import AppKit
import Darwin
import Security

/// Vendor signature checks for prepared downloads, shared by both providers.
enum VendorSignature {
    static let claude = "anchor apple generic and identifier \"com.anthropic.claudefordesktop\" and certificate leaf[subject.OU] = \"Q6L2SF6YDW\""
    static let codex = "anchor apple generic and identifier \"com.openai.codex\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
    /// Full nested-code validation followed by Gatekeeper's assessment.
    static func verify(_ app: URL, requirement: String) -> Bool {
        var code: SecStaticCode?, parsed: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, flags, parsed) == errSecSuccess else { return false }
        let assessment = Process()
        assessment.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        assessment.arguments = ["--assess", "--type", "execute", app.path]
        assessment.standardOutput = FileHandle.nullDevice; assessment.standardError = FileHandle.nullDevice
        do { try assessment.run() } catch { return false }
        assessment.waitUntilExit()
        return assessment.terminationStatus == 0
    }
}

/// Each download lives in its own UUID folder. Once one is ready, older or
/// duplicate folders are only wasted disk space.
enum DownloadCache {
    static func removeStale(in downloads: URL, keeping: URL?) {
        let keep = keeping?.resolvingSymlinksInPath().standardizedFileURL
        let folders = (try? FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)) ?? []
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  folder.resolvingSymlinksInPath().standardizedFileURL != keep else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// Both providers use the same cadence, including failed downloads.
enum DesktopUpdatePolicy {
    static let checkInterval: TimeInterval = 60 * 60
    static let retryInterval: TimeInterval = 10 * 60

    static func isDue(lastAttempt: Date?, failed: Bool, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        let elapsed = now.timeIntervalSince(lastAttempt)
        return elapsed < 0 || elapsed >= (failed ? retryInterval : checkInterval)
    }
}

/// Captured by an explicit update click. Never saved or created by a timer.
/// The helper checks all three fields immediately before a normal quit.
struct DesktopUpdateProcess {
    let pid: Int32
    let started: TimeInterval
    let path: String
    @MainActor init?(_ app: NSRunningApplication) {
        guard !app.isTerminated, let started = app.launchDate, let url = app.bundleURL else { return nil }
        pid = app.processIdentifier; self.started = started.timeIntervalSince1970
        path = url.resolvingSymlinksInPath().standardizedFileURL.path
    }
    init(pid: Int32, started: TimeInterval, path: String) { self.pid = pid; self.started = started; self.path = path }
    /// Every running instance of a provider, captured when the user approves
    /// closing. Approvals are later matched to the exact bundle being replaced.
    @MainActor static func running(_ bundleIdentifier: String) -> [DesktopUpdateProcess] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).compactMap(DesktopUpdateProcess.init)
    }
    static func matching(_ approvals: [DesktopUpdateProcess], targets: [URL]) -> [URL: DesktopUpdateProcess] {
        var closing: [URL: DesktopUpdateProcess] = [:]
        for target in targets {
            let path = target.resolvingSymlinksInPath().standardizedFileURL.path
            if let approval = approvals.first(where: { $0.path == path }) { closing[target] = approval }
        }
        return closing
    }
    /// Whole milliseconds: AppleScript's text-to-real coercion is region-dependent.
    var arguments: [String] { [String(pid), String(Int64((started * 1000).rounded())), path] }
}

/// Configure only this profile, before launch. Never change system preferences,
/// signed vendor bundles, or a running app's configuration.
enum ManagedProviderUpdates {
    /// Returns false when the profile's active configuration is managed
    /// elsewhere (hosted settings, or none selected). Those profiles still open
    /// and keep Claude's own updater; PT never rewrites such configurations.
    @discardableResult static func prepareClaude(in desktop: URL) throws -> Bool {
        // Claude keeps its local policy library next to userData in a -3p folder,
        // including for first-party accounts. Its packaged app ignores the
        // CLAUDE_USER_DATA_DIR environment override, so use its actual path rule.
        let settings = desktop.path.hasSuffix("-3p") ? desktop : URL(fileURLWithPath: desktop.path + "-3p", isDirectory: true)
        let folder = settings.appendingPathComponent("configLibrary", isDirectory: true)
        let metaURL = folder.appendingPathComponent("_meta.json")
        let fm = FileManager.default
        func requireLocal(_ url: URL) throws {
            let type = (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
            guard type != .typeSymbolicLink, url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path else {
                throw LauncherError(message: "Claude’s update settings are linked outside this profile. Restore its configuration folder before opening.")
            }
        }
        func read(_ url: URL) throws -> [String: Any] {
            try requireLocal(url)
            guard fm.fileExists(atPath: url.path) else { return [:] }
            guard let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
                throw LauncherError(message: "Claude’s profile settings could not be read. They have been left unchanged.")
            }
            return value
        }
        let existingMeta = try read(metaURL)
        var meta = existingMeta
        // A hosted configuration supplies its own policy; never replace that link.
        guard (meta["hybridPointer"] as? String)?.isEmpty != false else { return false }
        let id: String
        if let applied = meta["appliedId"] as? String, !applied.isEmpty {
            guard UUID(uuidString: applied) != nil, applied == applied.lowercased() else {
                throw LauncherError(message: "Claude’s active configuration could not be identified. Its settings have been left unchanged.")
            }
            id = applied
        } else {
            guard meta.isEmpty else { return false }
            id = UUID().uuidString.lowercased()
            meta = ["appliedId": id, "entries": [["id": id, "name": "Default"]]]
        }
        let configURL = folder.appendingPathComponent(id + ".json")
        var config = try read(configURL)
        let changed = config["disableAutoUpdates"] as? Bool != true || config["installedUpdateEnforcementEnabled"] as? Bool != false
        config["disableAutoUpdates"] = true
        config["installedUpdateEnforcementEnabled"] = false
        try requireLocal(folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func write(_ value: [String: Any], to url: URL) throws {
            let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            let temporary = folder.appendingPathComponent(".pt-update-" + UUID().uuidString)
            defer { try? fm.removeItem(at: temporary) }
            // Existing configurations can contain credentials. Create the whole
            // replacement privately, then publish it with one atomic rename.
            guard fm.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw LauncherError(message: "Claude’s update settings could not be saved.")
            }
            guard rename(temporary.path, url.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        if changed { try write(config, to: configURL) }
        // Publish a new configuration only after its content is safely written.
        if existingMeta.isEmpty { try write(meta, to: metaURL) }
        return true
    }
}

/// Bundle filenames are allocated once and saved in the profile registry. The
/// ownership attribute lives on the bundle directory, outside its signed files.
enum ManagedApplications {
    static let directory = URL(fileURLWithPath: "/Applications", isDirectory: true)
    static let ownerAttribute = "com.picktek.pt-launcher.profile-owner"
    static func owner(_ id: UUID) -> String { "\(getuid()):\(id.uuidString.lowercased())" }
    static func base(_ provider: String) -> URL { directory.appendingPathComponent("pt-\(provider).app") }

    static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        let words = folded.components(separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789").inverted).filter { !$0.isEmpty }
        let value = String(words.joined(separator: "-").prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return value.isEmpty ? "profile" : value
    }
    static func savedURL(_ filename: String?, provider: String, in directory: URL = directory) -> URL? {
        guard let filename, filename.hasPrefix("pt-\(provider)-"), filename.hasSuffix(".app"),
              filename.utf8.count <= 240, !filename.contains("/"), !filename.contains("\\"),
              filename.dropLast(4).unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-").contains($0) }) else { return nil }
        return directory.appendingPathComponent(filename, isDirectory: true)
    }
    static func exists(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }
    static func owner(at url: URL) -> String? {
        // Do not follow a substituted symlink when deciding whether a name is ours.
        let size = getxattr(url.path, ownerAttribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size < 128 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        let count = getxattr(url.path, ownerAttribute, &bytes, size, 0, XATTR_NOFOLLOW)
        guard count == size else { return nil }
        return String(bytes: bytes, encoding: .utf8)
    }
    /// `reserved` holds filenames already saved for other profiles, which may
    /// not exist on disk yet (for example, an installation that was cancelled).
    static func allocate(name: String, provider: String, id: UUID, reserved: Set<String> = [], in directory: URL = directory) throws -> URL {
        let stem = "pt-\(provider)-\(slug(name))"
        let suffix = id.uuidString.lowercased()
        for filename in [stem + ".app", stem + "-" + suffix.prefix(8) + ".app", stem + "-" + suffix + ".app"] where !reserved.contains(filename) {
            let url = directory.appendingPathComponent(filename, isDirectory: true)
            if !exists(url) || owner(at: url) == owner(id) { return url }
        }
        throw LauncherError(message: "Another app uses this profile’s Applications filename. Move that app before trying again.")
    }
    static func isTopLevel(_ url: URL) -> Bool {
        url.pathExtension == "app" && url.standardizedFileURL.deletingLastPathComponent() == directory
            && url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL
    }
    static func isDiscoverable(_ url: URL, legacy: [URL]) -> Bool {
        if let owner = owner(at: url), !owner.hasPrefix("\(getuid()):") { return false }
        return isTopLevel(url) || legacy.contains { $0.standardizedFileURL == url.standardizedFileURL }
    }
}

@MainActor enum ApplicationsAccess {
    /// User-selected access never bypasses the account's filesystem permissions.
    static func acquire() throws -> URL {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "applicationsFolderBookmarkV1") {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
               url.standardizedFileURL == ManagedApplications.directory,
               url.resolvingSymlinksInPath() == ManagedApplications.directory,
               url.startAccessingSecurityScopedResource() {
                if stale, let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                    defaults.set(data, forKey: "applicationsFolderBookmarkV1")
                }
                return url
            }
        }
        let panel = NSOpenPanel()
        panel.title = "Allow Applications Access"
        panel.message = "PT Launcher keeps each profile’s Claude or Codex app in Applications. Allow this folder to install and update those apps. Your profile data stays in your library."
        panel.prompt = "Allow Applications"
        panel.directoryURL = ManagedApplications.directory
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false; panel.canCreateDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { throw CancellationError() }
        guard url.standardizedFileURL == ManagedApplications.directory, url.resolvingSymlinksInPath() == ManagedApplications.directory else {
            url.stopAccessingSecurityScopedResource()
            throw LauncherError(message: "Choose the Applications folder at the top level of your Mac’s disk.")
        }
        do {
            let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults.set(bookmark, forKey: "applicationsFolderBookmarkV1")
            return url
        } catch { url.stopAccessingSecurityScopedResource(); throw error }
    }
}

/// Everything the Claude and Codex stores share about a provider's managed
/// app copies: where they live, how a profile gets its filename, how a copy is
/// prepared, and how pre-Applications library copies are moved.
struct ManagedProviderApps {
    let provider: String
    let appName: String
    let bundleIdentifier: String
    /// The library folder that held app copies before they moved to Applications.
    let legacyApplications: URL

    @MainActor static func claude(library: URL) -> Self {
        Self(provider: "claude", appName: "Claude", bundleIdentifier: LaunchService.claudeID, legacyApplications: LibraryFiles.applications(in: library))
    }
    var legacyBase: URL { legacyApplications.appendingPathComponent(appName + ".app") }
    func legacyApp(_ id: UUID) -> URL { DesktopAppDiscovery.legacyProfileApp(in: legacyApplications, id: id, name: appName) }
    func savedApp(_ fileName: String?) -> URL? { ManagedApplications.savedURL(fileName, provider: provider) }
    func appURL(id: UUID, fileName: String?) -> URL { savedApp(fileName) ?? legacyApp(id) }
    func hasLibraryApps(_ ids: [UUID]) -> Bool {
        ManagedApplications.exists(legacyBase) || ids.contains { ManagedApplications.exists(legacyApp($0)) }
    }

    /// A new filename when the profile needs one, or nil to keep its saved one.
    /// Older builds could save one filename for two profiles: the profile whose
    /// tag is on the app keeps it, and the other is given a new name.
    @MainActor func newFileName(id: UUID, name: String, saved: String?, others: [String?]) throws -> String? {
        let reserved = Set(others.compactMap { $0 })
        if let saved, !reserved.contains(saved) || savedApp(saved).flatMap(ManagedApplications.owner(at:)) == ManagedApplications.owner(id) {
            return nil
        }
        let access = try ApplicationsAccess.acquire()
        defer { access.stopAccessingSecurityScopedResource() }
        return try ManagedApplications.allocate(name: name, provider: provider, id: id, reserved: reserved).lastPathComponent
    }

    /// The profile's app in Applications, copied or moved there when needed.
    @MainActor func prepare(id: UUID, fileName: String?, installed: URL?, allowMissing: Bool) async throws -> URL {
        guard let target = savedApp(fileName) else {
            throw LauncherError("This profile’s saved app filename is invalid. Its files have been preserved.")
        }
        if allowMissing { return target }
        let legacy = legacyApp(id)
        guard let source = ManagedApplications.exists(legacy) ? legacy : ManagedApplications.exists(target) ? target : installed else {
            throw LauncherError("Install \(appName) first.")
        }
        try await ProfileAppCopy.ensure(source: source, legacy: legacy, target: target, provider: provider, id: id)
        return target
    }

    /// Moves library copies to Applications. Running copies cannot move: the
    /// explicit Move action reports them, while an update skips them until the
    /// profile's next Open after it closes.
    @MainActor func migrateLibraryApps(_ profiles: [(id: UUID, name: String)], skippingRunning: Bool,
                                       progress: (String) -> Void, prepare: (UUID) async throws -> Void) async throws {
        let running = skippingRunning ? Set(DesktopUpdateProcess.running(bundleIdentifier).map(\.path)) : []
        func movable(_ url: URL) -> Bool {
            ManagedApplications.exists(url) && !running.contains(url.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        for profile in profiles where movable(legacyApp(profile.id)) {
            progress("Moving \(profile.name) to Applications…")
            try await prepare(profile.id)
        }
        if movable(legacyBase) { try await ProfileAppCopy.migrateBase(legacy: legacyBase, provider: provider) }
    }
}

@MainActor enum ProfileAppCopy {
    private static let installer = LaunchService(scriptResource: "DesktopInstallBridge", approvalKey: "installedDesktopInstallDigestV1")
    static func ensure(source: URL, legacy: URL, target: URL, provider: String, id: UUID) async throws {
        guard ManagedApplications.isTopLevel(target) else { throw LauncherError(message: "Profile apps must be installed directly in Applications.") }
        // An installed copy already tagged for this profile needs no helper
        // round trip, folder grant or full signature scan on every Open.
        if !ManagedApplications.exists(legacy), ManagedApplications.exists(target),
           ManagedApplications.owner(at: target) == ManagedApplications.owner(id) { return }
        let access = try ApplicationsAccess.acquire()
        defer { access.stopAccessingSecurityScopedResource() }
        guard try await installer.install() else { throw CancellationError() }
        let migrating = ManagedApplications.exists(legacy)
        let operation = migrating ? "migrate-profile" : "copy-app"
        guard try await installer.execute([operation, migrating ? legacy.path : source.path, target.path, provider, ManagedApplications.owner(id)]) == "installed" else {
            throw LauncherError(message: "This profile’s app copy could not be prepared.")
        }
    }
    static func migrateBase(legacy: URL, provider: String) async throws {
        guard ManagedApplications.exists(legacy) else { return }
        let access = try ApplicationsAccess.acquire()
        defer { access.stopAccessingSecurityScopedResource() }
        guard try await installer.install() else { throw CancellationError() }
        guard try await installer.execute(["migrate-base", legacy.path, ManagedApplications.base(provider).path, provider]) == "installed" else {
            throw LauncherError(message: "The old app copy could not be moved to Applications.")
        }
    }
}

enum DesktopAppDiscovery {
    static func legacyProfileApp(in applications: URL, id: UUID, name: String) -> URL {
        applications.appendingPathComponent("Profiles", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent(name + ".app", isDirectory: true)
    }
    static func legacyProfileApps(in applications: URL, name: String) -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: applications.appendingPathComponent("Profiles"), includingPropertiesForKeys: nil)) ?? []
        return folders.filter { UUID(uuidString: $0.lastPathComponent) != nil }.map { $0.appendingPathComponent(name + ".app", isDirectory: true) }
    }
    static func registeredLegacyApps(in applications: URL, name: String) -> [URL] {
        let registry = applications.deletingLastPathComponent().appendingPathComponent("profiles.json")
        guard let data = try? Data(contentsOf: registry),
              let profiles = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return profiles.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }
            .map { legacyProfileApp(in: applications, id: $0, name: name) }
    }
    @MainActor static func running(at targets: [URL], bundleID: String) -> [NSRunningApplication] {
        let paths = Set(targets.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
            !$0.isTerminated && $0.bundleURL.map { paths.contains($0.resolvingSymlinksInPath().standardizedFileURL.path) } == true
        }
    }
    // Retain AppKit's live objects so repeated lookups share process metadata
    // and termination notifications.
    @MainActor private static var runningApplications: [Int32: NSRunningApplication] = [:]
    @MainActor static func application(pid: Int32) -> NSRunningApplication? {
        if let known = runningApplications[pid], !known.isTerminated { return known }
        runningApplications.removeValue(forKey: pid)
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
        if app.bundleIdentifier != nil, app.launchDate != nil { runningApplications[pid] = app }
        return app
    }
    @MainActor static func runningApplication(_ response: String, bundleID: String) -> NSRunningApplication? {
        let parts = response.split(separator: ":")
        guard parts.count == 2, let pid = Int32(parts[0]), pid > 0,
              let start = Double(parts[1]), start.isFinite,
              let app = application(pid: pid), !app.isTerminated,
              app.bundleIdentifier == bundleID, let launched = app.launchDate,
              abs(launched.timeIntervalSince1970 - start) < 0.001 else { return nil }
        return app
    }
    /// LaunchServices can register several copies, including renamed apps. Also
    /// inspect immediate children of the managed and standard Applications folders.
    @MainActor static func candidates(bundleID: String, known: [URL], folders: [URL]) -> [URL] {
        let registered = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        for app in apps where !app.isTerminated && app.launchDate != nil { runningApplications[app.processIdentifier] = app }
        let running = apps.compactMap(\.bundleURL)
        return collect(bundleID: bundleID, known: known + registered + running, folders: folders)
    }

    static func collect(bundleID: String, known: [URL], folders: [URL]) -> [URL] {
        let fm = FileManager.default
        let scanned = folders.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] }
            .filter { $0.pathExtension == "app" && metadata($0)?["CFBundleIdentifier"] as? String == bundleID }
        var seen = Set<String>()
        return (known + scanned).map { $0.resolvingSymlinksInPath().standardizedFileURL }.filter {
            guard $0.pathExtension == "app", !$0.path.hasPrefix("/Volumes/"),
                  !isInstallerArtifact($0),
                  fm.fileExists(atPath: $0.path), seen.insert($0.path).inserted else { return false }
            // A stale registration must not classify an unrelated replacement app.
            if let identifier = metadata($0)?["CFBundleIdentifier"] as? String { return identifier == bundleID }
            return true // Keep unreadable known copies visible as unverified.
        }
    }

    static func isInstallerArtifact(_ url: URL) -> Bool {
        let path = url.path
        let stagingFolders = ["/_pt/claude/downloads/", "/_pt/codex/downloads/", "/_claude_launcher/downloads/", "/_codex_launcher/downloads/"]
        return stagingFolders.contains(where: path.contains) || url.pathComponents.contains {
            $0.hasPrefix(".ClaudeLauncher-stage-") || $0.hasPrefix(".ClaudeLauncher-backup-")
        }
    }

    static func metadata(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// An on-disk version only describes a running process if the bundle has
    /// not changed since launch. Installers can preserve mtime, so check ctime too.
    static func unchangedSinceLaunch(_ url: URL, launched: Date) -> Bool {
        for file in [url, url.appendingPathComponent("Contents/Info.plist")] {
            var metadata = stat()
            guard lstat(file.path, &metadata) == 0 else { return false }
            let modified = Double(metadata.st_mtimespec.tv_sec) + Double(metadata.st_mtimespec.tv_nsec) / 1_000_000_000
            let changed = Double(metadata.st_ctimespec.tv_sec) + Double(metadata.st_ctimespec.tv_nsec) / 1_000_000_000
            guard max(modified, changed) <= launched.timeIntervalSince1970 else { return false }
        }
        return true
    }
}

/// Runs one install per target at the same time. Each target is a separate
/// app bundle with its own staging folder, so copies never share files. The
/// failures come back in target order. `finished` runs as soon as its own
/// target is done, so one slow copy never holds back the others.
enum ParallelInstall {
    typealias Finished = @MainActor (URL, Error?) async -> Void
    @MainActor static func run(_ targets: [URL], finished: @escaping Finished = { _, _ in }, _ body: @escaping @MainActor (URL) async throws -> Void) async -> [String] {
        await withTaskGroup(of: (Int, String?).self) { group in
            for (index, url) in targets.enumerated() {
                group.addTask { @MainActor in
                    do { try await body(url) }
                    catch { await finished(url, error); return (index, "\(url.path): \(error.localizedDescription)") }
                    await finished(url, nil)
                    return (index, nil)
                }
            }
            var failures: [(Int, String)] = []
            for await (index, failure) in group { if let failure { failures.append((index, failure)) } }
            return failures.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}

/// Updates several profiles of one provider together: one install batch, with
/// each profile reopened and reported as soon as its own copy is ready.
@MainActor enum ProfileUpdateBatch {
    /// Posted by the install helper, with the target path, when an app the user
    /// agreed to close is still open shortly after being asked to quit.
    static let waitingToClose = Notification.Name("com.picktek.pt-launcher.waiting-to-close")
    struct Item {
        let id: UUID
        let target: URL
        /// The running process the user approved closing, if there is one.
        let closing: DesktopUpdateProcess?
    }

    static func run(_ items: [Item], appName: String, status: @escaping (UUID, String) -> Void,
                    install: (@escaping ParallelInstall.Finished) async throws -> Void,
                    reopen: @escaping (Item, _ updated: Bool) async throws -> Void) async {
        guard !items.isEmpty else { return }
        let byPath = Dictionary(items.map { ($0.target.path, $0) }, uniquingKeysWith: { first, _ in first })
        var settled = Set<UUID>()
        for item in items { status(item.id, "Updating…") }
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: waitingToClose, object: nil, queue: .main) { note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated {
                guard let item = byPath[path], !settled.contains(item.id), let closing = item.closing else { return }
                status(item.id, "Waiting for \(appName) to close. It may be asking you to confirm in its window.")
                // Only while the user is still watching the update here.
                if NSApp?.isActive == true, let app = DesktopAppDiscovery.application(pid: closing.pid) {
                    NSApp.yieldActivation(to: app)
                    app.activate(from: .current, options: [.activateAllWindows])
                }
            }
        }
        defer { center.removeObserver(observer) }
        do {
            try await install { url, error in
                guard let item = byPath[url.path] else { return }
                settled.insert(item.id)
                if let error {
                    status(item.id, message(error))
                    if item.closing != nil { try? await reopen(item, false) }
                    return
                }
                if item.closing != nil { status(item.id, "Reopening…") }
                do { try await reopen(item, true); status(item.id, "Updated") }
                catch { status(item.id, "Updated, but it needs attention: " + message(error)) }
            }
        } catch {
            // Copies that finished keep their own result.
            for item in items where !settled.contains(item.id) { status(item.id, message(error)) }
        }
    }
    static func message(_ error: Error) -> String {
        error is CancellationError ? "Update canceled" : error.localizedDescription
    }
}
