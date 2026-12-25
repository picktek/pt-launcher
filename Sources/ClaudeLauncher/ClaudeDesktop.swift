import AppKit
import Combine
import CryptoKit
import Darwin

struct DesktopVersion: Comparable, Equatable {
    let components: [Int]
    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, text.count < 40,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3 else { return nil }
        components = numbers
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.components.lexicographicallyPrecedes(rhs.components) }
}

/// Claude's public desktop release channels, as Claude's own updater names them.
/// Stable is Claude's default; Latest gets daily builds. Both feeds are static
/// files on downloads.claude.ai, so checking one sends no device identifier.
enum ClaudeUpdateChannel: String, CaseIterable, Identifiable {
    case stable, latest
    static let defaultsKey = "claudeUpdateChannel"
    static var current: Self { UserDefaults.standard.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .stable }
    var id: String { rawValue }
    var title: String { self == .stable ? "Stable" : "Latest" }
    var detail: String { self == .stable ? "Claude’s default release." : "Daily builds, before they reach Stable." }
    /// First path component of this channel's files on downloads.claude.ai.
    var folder: String { self == .stable ? "releases" : "releases-latest" }
    var feedURL: URL { URL(string: "https://downloads.claude.ai/\(folder)/darwin/universal/RELEASES.json")! }
    /// Stable publishes a disk image beside each update archive; Latest publishes only the archive.
    var packageExtension: String { self == .stable ? "dmg" : "zip" }
}

struct DesktopRelease: Equatable {
    let version: String
    /// The package PT downloads: a disk image on Stable, an update archive on Latest.
    let imageURL: URL
    var channel: ClaudeUpdateChannel = .stable
    static var feedURL: URL { ClaudeUpdateChannel.stable.feedURL }
    static let downloadURL = URL(string: "https://api.anthropic.com/api/desktop/darwin/universal/dmg/latest/redirect")!
    static let helpURL = URL(string: "https://support.claude.com/en/articles/12611117-deploy-claude-desktop-for-macos")!

    static func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
            && ["downloads.claude.ai", "api.anthropic.com"].contains(url.host?.lowercased() ?? "")
    }
    /// The version named by an official package URL of `channel`, or nil.
    static func packageVersion(_ url: URL, channel: ClaudeUpdateChannel) -> String? {
        let parts = url.pathComponents
        guard allowed(url), url.host == "downloads.claude.ai", parts.count == 6,
              Array(parts[1...3]) == [channel.folder, "darwin", "universal"],
              DesktopVersion(parts[4]) != nil, parts[5].hasPrefix("Claude-"), parts[5].hasSuffix("." + channel.packageExtension) else { return nil }
        return parts[4]
    }
    static func imageVersion(_ url: URL) -> String? { packageVersion(url, channel: .stable) }
    static func parse(_ data: Data, channel: ClaudeUpdateChannel = .stable) throws -> Self {
        struct Feed: Decodable {
            struct Entry: Decodable {
                struct Update: Decodable { let version: String; let url: URL }
                let version: String; let updateTo: Update
            }
            let currentRelease: String; let releases: [Entry]
        }
        guard data.count <= 1_000_000,
              let feed = try? JSONDecoder().decode(Feed.self, from: data), DesktopVersion(feed.currentRelease) != nil,
              let entry = feed.releases.first(where: { $0.version == feed.currentRelease && $0.updateTo.version == feed.currentRelease }),
              allowed(entry.updateTo.url), entry.updateTo.url.pathExtension == "zip" else {
            throw LauncherError(message: "Claude’s latest version could not be confirmed. Try again or open the official download page.")
        }
        let package = entry.updateTo.url.deletingPathExtension().appendingPathExtension(channel.packageExtension)
        guard packageVersion(package, channel: channel) == feed.currentRelease else { throw LauncherError(message: "Claude’s download information was not recognized.") }
        return Self(version: feed.currentRelease, imageURL: package, channel: channel)
    }
}

struct InstalledDesktop: Equatable {
    let url: URL
    let version: String
    static func read(_ url: URL) -> Self? {
        guard url.pathExtension == "app", !url.path.hasPrefix("/Volumes/"),
              let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "com.anthropic.claudefordesktop",
              let version = info["CFBundleShortVersionString"] as? String,
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty, !executable.contains("/"), executable != ".", executable != "..",
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent("Contents/MacOS").appendingPathComponent(executable).path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let permissions = attributes[.posixPermissions] as? NSNumber,
              permissions.intValue & 0o111 != 0 else { return nil }
        // X_OK asks whether this sandboxed process may execute the binary.
        // The launch helper executes Claude, so inspect its file mode here;
        // downloaded apps are signature-checked by the installer.
        return Self(url: url, version: version)
    }
    @MainActor static func findAll() -> [Self] {
        candidateURLs().compactMap(read)
    }
    @MainActor static func candidateURLs() -> [URL] {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        let preferred = UserDefaults.standard.string(forKey: "preferredClaudeAppPath").map { URL(fileURLWithPath: $0) }
        let library = UserDefaults.standard.string(forKey: "profilesRootPath").map { URL(fileURLWithPath: $0) }
        let managed = library.map { LibraryFiles.applications(in: $0).appendingPathComponent("Claude.app") }
        let folders = [managed?.deletingLastPathComponent(), URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: home).appendingPathComponent("Applications")].compactMap { $0 }
        let profiles = managed.map { DesktopAppDiscovery.registeredLegacyApps(in: $0.deletingLastPathComponent(), name: "Claude") } ?? []
        let legacy = [managed].compactMap { $0 } + profiles
        return DesktopAppDiscovery.candidates(bundleID: "com.anthropic.claudefordesktop", known: [ManagedApplications.base("claude")] + [managed, preferred].compactMap { $0 } + profiles + folders.map { $0.appendingPathComponent("Claude.app") }, folders: folders)
            .filter { ManagedApplications.isDiscoverable($0, legacy: legacy) }
    }
    static func unique(_ copies: [Self]) -> [Self] {
        var paths = Set<String>()
        return copies.filter { paths.insert($0.url.resolvingSymlinksInPath().standardizedFileURL.path).inserted }
    }
    @MainActor static func preferred(in copies: [Self]) -> Self? {
        if let found = copies.first(where: { $0.url.standardizedFileURL == ManagedApplications.base("claude") }) { return found }
        if let library = UserDefaults.standard.string(forKey: "profilesRootPath") {
            let managed = LibraryFiles.applications(in: URL(fileURLWithPath: library)).appendingPathComponent("Claude.app").resolvingSymlinksInPath()
            if let found = copies.first(where: { $0.url.resolvingSymlinksInPath() == managed }) { return found }
        }
        return newest(copies)
    }
    @MainActor static func find() -> Self? { preferred(in: findAll()) }
    static func outdated(in copies: [Self], latest: String) -> [Self] {
        guard let latest = DesktopVersion(latest) else { return [] }
        return unique(copies).filter { DesktopVersion($0.version).map { $0 < latest } == true }
    }
    /// A stale preferred path or LaunchServices registration must not hide a
    /// newer installed copy. Equal versions keep the managed-library preference.
    static func newest(_ candidates: [Self]) -> Self? {
        candidates.reduce(nil) { best, candidate in
            guard let best else { return candidate }
            guard let version = DesktopVersion(candidate.version) else { return best }
            guard let current = DesktopVersion(best.version) else { return candidate }
            return version > current ? candidate : best
        }
    }
    /// Older registries did not save the launched version. Only infer it from
    /// disk when the bundle has not been changed since this process started.
    static func versionAtLaunch(_ url: URL, launched: Date) -> String? {
        guard DesktopAppDiscovery.unchangedSinceLaunch(url, launched: launched) else { return nil }
        return read(url)?.version
    }
    static func needsReopen(running: String?, installed: String?) -> Bool {
        guard let running, let installed, let old = DesktopVersion(running), let new = DesktopVersion(installed) else { return false }
        return old < new
    }
}

/// Unpacks a Latest-channel update archive beside it as `Prepared/Claude.app`,
/// the same layout the disk-image inspection produces.
enum DesktopArchive {
    static func unpack(_ archive: URL, version: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let prepared = archive.deletingLastPathComponent().appendingPathComponent("Prepared", isDirectory: true)
            do {
                // Only one top-level Claude.app, with no absolute or parent paths.
                let listing = try run("/usr/bin/unzip", ["-Z1", archive.path])
                let entries = String(decoding: listing.data, as: UTF8.self).split(separator: "\n")
                guard listing.code == 0, !entries.isEmpty,
                      entries.allSatisfy({ $0 == "Claude.app/" || ($0.hasPrefix("Claude.app/") && !$0.split(separator: "/").contains("..")) }) else {
                    throw LauncherError(message: "Claude’s download contains unexpected files. Nothing was installed.")
                }
                try? FileManager.default.removeItem(at: prepared)
                try FileManager.default.createDirectory(at: prepared, withIntermediateDirectories: false)
                guard try run("/usr/bin/ditto", ["-xk", archive.path, prepared.path], timeout: 300).code == 0 else {
                    throw LauncherError(message: "Claude’s download could not be unpacked.")
                }
                let app = prepared.appendingPathComponent("Claude.app")
                guard InstalledDesktop.read(app)?.version == version else {
                    throw LauncherError(message: "Claude’s downloaded version does not match. Download it again.")
                }
                return app
            } catch {
                try? FileManager.default.removeItem(at: prepared)
                throw error
            }
        }.value
    }
    /// Fixed executable and arguments; never a shell.
    private static func run(_ executable: String, _ arguments: [String], timeout: Double = 60) throws -> (code: Int32, data: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        return (process.terminationStatus, data)
    }
}

enum DesktopImageDigest {
    static func hash(_ url: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            while let data = try file.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}

/// Each copy commits independently and at the same time. A failed copy must
/// not prevent the others from updating, and a retry must not replace an
/// already-current app.
enum DesktopInstallBatch {
    @MainActor static func run(targets: [URL], version: String,
                               read: @escaping @MainActor (URL) async -> InstalledDesktop? = { InstalledDesktop.read($0) },
                               finished: @escaping ParallelInstall.Finished = { _, _ in },
                               install: @escaping @MainActor (URL) async throws -> Void) async -> [String] {
        await ParallelInstall.run(targets, finished: finished) { url in
            guard let expected = DesktopVersion(version) else { throw LauncherError(message: "The update version is invalid.") }
            if let found = await read(url) {
                guard let current = DesktopVersion(found.version) else { throw LauncherError(message: "The installed version could not be read.") }
                if current >= expected { return }
            }
            try await install(url)
            guard let found = await read(url), let current = DesktopVersion(found.version), current >= expected else {
                throw LauncherError(message: "The installed version could not be confirmed.")
            }
        }
    }
}

private final class DesktopDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: @Sendable (Double?) -> Void
    init(progress: @escaping @Sendable (Double?) -> Void) { self.progress = progress }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(DesktopRelease.allowed) == true ? request : nil)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > 1_500_000_000 { downloadTask.cancel(); return }
        progress(totalBytesExpectedToWrite > 0 ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) : nil)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

/// Stream directly into the chosen library, without a URLSession download file
/// in the system temporary directory. The delegate queue serializes writes.
final class DesktopFileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let version: String
    let channel: ClaudeUpdateChannel
    let file: FileHandle
    let progress: @Sendable (Double?) -> Void
    var continuation: CheckedContinuation<Void, Error>?
    var failure: Error?
    var received: Int64 = 0
    var expected: Int64 = -1
    var lastProgress = Date.distantPast
    init(version: String, channel: ClaudeUpdateChannel, file: FileHandle, progress: @escaping @Sendable (Double?) -> Void) {
        self.version = version; self.channel = channel; self.file = file; self.progress = progress
    }
    static func fetch(_ release: DesktopRelease, to target: URL, progress: @escaping @Sendable (Double?) -> Void) async throws {
        guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw LauncherError(message: "Claude’s download could not be saved in your Launcher folder.")
        }
        let file = try FileHandle(forWritingTo: target)
        defer { try? file.close() }
        let delegate = DesktopFileDownload(version: release.version, channel: release.channel, file: file, progress: progress)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 60; config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let request = session.dataTask(with: release.imageURL)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                request.resume()
            }
        } onCancel: { request.cancel() }
        try Task.checkCancellation()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(DesktopRelease.allowed) == true ? request : nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url.flatMap({ DesktopRelease.packageVersion($0, channel: channel) }) == version,
              response.expectedContentLength <= 1_500_000_000 else {
            failure = LauncherError(message: "Claude’s official download could not be confirmed. Nothing was installed.")
            completionHandler(.cancel); return
        }
        expected = response.expectedContentLength
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            received += Int64(data.count)
            guard received <= 1_500_000_000 else { throw LauncherError(message: "Claude’s download was larger than expected. Nothing was installed.") }
            try file.write(contentsOf: data)
            if Date().timeIntervalSince(lastProgress) >= 0.1 {
                progress(expected > 0 ? min(1, Double(received) / Double(expected)) : nil)
                lastProgress = Date()
            }
        } catch { failure = error; dataTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error { continuation?.resume(throwing: error) }
        else { continuation?.resume() }
        continuation = nil
    }
}

@MainActor
final class ClaudeDesktop: ObservableObject {
    enum Phase: String { case idle, checking, downloading, verifying, ready, installing, installed }
    @Published private(set) var installed: InstalledDesktop?
    @Published private(set) var installations: [InstalledDesktop] = []
    @Published private(set) var release: DesktopRelease?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var fraction: Double?
    @Published private(set) var failure: String?
    @Published private(set) var checked = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var homeCheckRequested = false
    private var lastAttempt: Date?
    private let lookupInstallations: @MainActor () -> [InstalledDesktop]
    private let loadRelease: (@MainActor () async throws -> DesktopRelease)?
    private let now: () -> Date
    private static let checkInterval = DesktopUpdatePolicy.checkInterval
    private static let retryInterval = DesktopUpdatePolicy.retryInterval
    @Published private(set) var unverifiedInstallations: [URL] = []
    private let lookupUnverified: @MainActor () -> [URL]
    private var accessibleCopies: [String: (app: InstalledDesktop, checked: Date)] = [:]
    private var task: Task<Void, Never>?
    private var image: URL?
    private var destinations: [URL] = []
    @Published private(set) var installingPath: String?
    private let installer = LaunchService(scriptResource: "DesktopInstallBridge", approvalKey: "installedDesktopInstallDigestV1")
    private var imageVersion: String?
    private var automaticAttempt: (key: String, date: Date)?
    private var downloadFailed = false
    private var preview = false
    private var previewRunningCount: Int?
    var working: Bool { [.checking, .downloading, .verifying].contains(phase) }
    var installationInProgress: Bool { [.downloading, .verifying, .ready, .installing].contains(phase) }
    var outdatedInstallations: [InstalledDesktop] {
        guard let release else { return [] }
        return InstalledDesktop.outdated(in: installations, latest: release.version)
    }
    var updateAvailable: Bool { !outdatedInstallations.isEmpty }
    var unknownVersion: Bool { installations.contains { DesktopVersion($0.version) == nil } }
    var runningCount: Int { previewRunningCount ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").filter { !$0.isTerminated }.count }

    init(lookupInstallations: @escaping @MainActor () -> [InstalledDesktop] = { InstalledDesktop.findAll() },
         lookupUnverified: @escaping @MainActor () -> [URL] = { InstalledDesktop.candidateURLs().filter { InstalledDesktop.read($0) == nil } },
         loadRelease: (@MainActor () async throws -> DesktopRelease)? = nil, now: @escaping () -> Date = { Date() }) {
        self.lookupInstallations = lookupInstallations; self.lookupUnverified = lookupUnverified; self.loadRelease = loadRelease; self.now = now
        installations = InstalledDesktop.unique(lookupInstallations())
        unverifiedInstallations = lookupUnverified()
        installed = InstalledDesktop.preferred(in: installations)
    }
    private var hasRecentCheck: Bool {
        guard let lastChecked else { return false }
        return (0..<Self.checkInterval).contains(now().timeIntervalSince(lastChecked))
    }
    var isCurrent: Bool {
        guard hasRecentCheck, failure == nil, !installations.isEmpty, unverifiedInstallations.isEmpty,
              let latest = release.flatMap({ DesktopVersion($0.version) }) else { return false }
        return installations.allSatisfy { DesktopVersion($0.version).map { $0 >= latest } == true }
    }
    var homeStatus: String {
        switch phase {
        case .checking: return "Checking…"
        case .downloading: return fraction.map { "Downloading \(Int($0 * 100))%" } ?? "Downloading…"
        case .verifying: return "Verifying…"
        case .ready: return "Ready to install"
        case .installing: return "Installing…"
        case .idle, .installed: break
        }
        guard installed != nil else { return "Install Claude" }
        if failure != nil { return downloadFailed ? "Update needs attention" : "Couldn’t check · Retry" }
        if updateAvailable { return "Update available" }
        if unknownVersion || !unverifiedInstallations.isEmpty { return "Version unavailable" }
        if isCurrent { return "Up to date" }
        return "Check updates"
    }
    var homeHelp: String {
        if installed == nil { return "Install the official Claude app in your Launcher folder." }
        if let failure { return failure }
        return "\(ClaudeUpdateChannel.current.title) channel. Checks \(installations.count + unverifiedInstallations.count) discovered Claude copies every hour; retries failures every 10 minutes while Launcher is running. Click to check now. Desktop updates do not control account-specific interface rollouts."
    }
    #if DESIGN_PREVIEW
    func configurePreview(installed: Bool, phase: Phase = .idle, update: Bool = false, checked: Bool = false, running: Int = 0) {
        preview = true
        self.installed = installed ? InstalledDesktop(url: URL(fileURLWithPath: "/Applications/Claude.app"), version: "2.9939.4") : nil
        self.installations = self.installed.map { [$0] } ?? []
        self.phase = phase
        release = (update || checked) ? DesktopRelease(version: update ? "2.9940.0" : "2.9939.4", imageURL: DesktopRelease.downloadURL) : nil
        previewRunningCount = running
        self.checked = update || checked; fraction = phase == .downloading ? 0.42 : nil
        lastChecked = self.checked ? now() : nil
    }
    #endif
    func refresh() {
        guard !preview else { return }
        accessibleCopies = accessibleCopies.filter { (0..<120).contains(now().timeIntervalSince($0.value.checked)) }
        let unreadable = lookupUnverified()
        unverifiedInstallations = unreadable.filter { accessibleCopies[$0.path] == nil }
        let copies = InstalledDesktop.unique(lookupInstallations() + unreadable.compactMap { accessibleCopies[$0.path]?.app })
        if installations != copies {
            installations = copies
            if phase == .installed { phase = .idle }
        }
        let found = InstalledDesktop.preferred(in: copies)
        if installed != found { installed = found }
        // The helper or Claude's own updater can finish while a sheet is open.
        // Retire an already-installed download instead of offering it again.
        if phase == .ready, let imageVersion, let downloaded = DesktopVersion(imageVersion),
           unverifiedInstallations.isEmpty, !copies.isEmpty, copies.allSatisfy({ DesktopVersion($0.version).map { $0 >= downloaded } == true }) {
            discardImage(); failure = nil; phase = .installed
        }
    }
    func refreshAccessibleInstallations(force: Bool = false) async {
        guard !preview else { return }
        let due = lookupUnverified().filter { force || now().timeIntervalSince(accessibleCopies[$0.path]?.checked ?? .distantPast) >= 60 }
        guard !due.isEmpty, (try? await installer.prepareForBackgroundRead()) == true else { return }
        for url in due { _ = await readInstallation(url) }
        refresh()
    }
    private func readInstallation(_ url: URL) async -> InstalledDesktop? {
        if let app = InstalledDesktop.read(url) { return app }
        guard let metadata = await installer.appMetadata(at: url, provider: "claude"), let version = metadata["version"] else {
            accessibleCopies.removeValue(forKey: url.path); return nil
        }
        let app = InstalledDesktop(url: url, version: version)
        accessibleCopies[url.path] = (app, now())
        return app
    }
    @discardableResult
    func check() -> Task<Void, Never>? {
        guard !preview else { return nil }
        if phase == .checking { return task }
        guard phase == .idle || phase == .installed || phase == .ready else { return nil }
        let hadImage = image != nil
        failure = nil; lastAttempt = now(); phase = .checking
        task = Task {
            do {
                release = try await fetchRelease()
                try Task.checkCancellation()
                if let imageVersion, imageVersion != release?.version { discardImage() }
                checked = true; lastChecked = now(); phase = image == nil ? .idle : .ready; refresh()
            }
            catch {
                handle(error)
                if hadImage, image != nil { phase = .ready }
            }
        }
        return task
    }
    @discardableResult
    func checkAutomatically() -> Task<Void, Never>? {
        guard !preview else { return nil }
        refresh()
        guard installed != nil, phase == .idle || phase == .installed || phase == .ready,
              DesktopUpdatePolicy.isDue(lastAttempt: downloadFailed ? automaticAttempt?.date ?? lastAttempt : lastAttempt, failed: failure != nil, now: now()) else { return nil }
        return check()
    }
    func watchForUpdates() async {
        guard !preview else { return }
        while !Task.isCancelled {
            checkAutomatically()
            do { try await Task.sleep(for: .seconds(Self.retryInterval)) } catch { return }
        }
    }
    /// A home click opens the installer only when there is something to do.
    func homeNeedsInstaller() async -> Bool {
        refresh()
        if downloadFailed && failure != nil { return true }
        if installed == nil || [.downloading, .verifying, .ready, .installing].contains(phase) { return true }
        homeCheckRequested = true
        await check()?.value
        return failure == nil && updateAvailable
    }
    private func fetchRelease() async throws -> DesktopRelease {
        if let loadRelease { return try await loadRelease() }
        let delegate = DesktopDownloadDelegate { _ in }
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let channel = ClaudeUpdateChannel.current
        var request = URLRequest(url: channel.feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url.map(DesktopRelease.allowed) == true else { throw LauncherError(message: "Couldn’t reach Claude’s update service. Try again or use the official download page.") }
        return try DesktopRelease.parse(data, channel: channel)
    }
    private func installationNeeded(version: String) throws -> Bool {
        guard let next = DesktopVersion(version) else { throw LauncherError(message: "Claude’s download version was not recognized.") }
        guard !unknownVersion, unverifiedInstallations.isEmpty else {
            throw LauncherError(message: "A Claude installation’s version could not be read. Check the listed copies before continuing.")
        }
        return installations.isEmpty || installations.contains { DesktopVersion($0.version).map { $0 < next } == true }
    }

    private func discardImage() {
        if let image { try? FileManager.default.removeItem(at: image.deletingLastPathComponent()) }
        image = nil; imageVersion = nil
    }
    func downloadAutomatically(in root: URL) {
        guard installed != nil, updateAvailable, failure == nil, let release, phase == .idle || phase == .installed else { return }
        let key = root.standardizedFileURL.path + ":" + release.version
        if let automaticAttempt, automaticAttempt.key == key, !DesktopUpdatePolicy.isDue(lastAttempt: automaticAttempt.date, failed: true, now: now()) { return }
        automaticAttempt = (key, now())
        download(in: root, automatic: true)
    }
    func download(in root: URL, automatic: Bool = false) {
        guard !working, phase != .installing, phase != .ready else { return }
        discardImage()
        downloadFailed = false; failure = nil; phase = .downloading; fraction = nil
        task = Task {
            var destination: URL?
            do {
                // Finish one-time setup before spending time on a download.
                // All launch/install helpers reuse this same saved folder grant.
                if !installer.ready, !(try await installer.install(allowPrompt: !automatic)) {
                    if automatic { throw LauncherError(message: "Choose Download update to allow setup. Updates will then download in the background.") }
                    throw CancellationError()
                }
                let latest = try await fetchRelease()
                automaticAttempt = (root.standardizedFileURL.path + ":" + latest.version, now())
                release = latest; checked = true; lastChecked = now(); lastAttempt = now()
                refresh()
                let downloads = LibraryFiles.downloads(in: root)
                if try !installationNeeded(version: latest.version) {
                    DownloadCache.removeStale(in: downloads, keeping: nil)
                    phase = .idle; return
                }
                // A restart must not waste a verified download of this version.
                if let recovered = await Self.recoverPrepared(version: latest.version, channel: latest.channel, in: downloads) {
                    image = recovered; imageVersion = latest.version; phase = .ready
                    DownloadCache.removeStale(in: downloads, keeping: recovered.deletingLastPathComponent())
                    return
                }
                let folder = downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try LibraryFiles.prepare(folder, in: root)
                let target = folder.appendingPathComponent("Claude-\(latest.version).\(latest.channel.packageExtension)")
                destination = target
                try await DesktopFileDownload.fetch(latest, to: target) { [weak desktop = self] value in
                    Task { @MainActor in if desktop?.phase == .downloading { desktop?.fraction = value } }
                }
                phase = .verifying
                if latest.channel.packageExtension == "dmg" {
                    let hash = try await DesktopImageDigest.hash(target)
                    let result = try await installer.execute(["inspect", target.path, latest.version, hash])
                    guard result == "verified" else { throw LauncherError(message: "Claude’s downloaded app could not be verified.") }
                } else {
                    // Latest ships only the update archive. Unpack it here, then
                    // give the prepared app the same full check as a disk image's copy.
                    let prepared = try await DesktopArchive.unpack(target, version: latest.version)
                    guard try await installer.execute(["verify-prepared", prepared.path, latest.version, "claude"]) == "verified" else {
                        throw LauncherError(message: "Claude’s downloaded app could not be verified.")
                    }
                }
                try Task.checkCancellation()
                image = target; imageVersion = latest.version; phase = .ready
                DownloadCache.removeStale(in: downloads, keeping: folder)
            } catch {
                if let destination { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }
                handle(error)
            }
        }
    }
    /// A prepared app from an earlier run, revalidated before it is reused.
    nonisolated static func recoverPrepared(version: String, channel: ClaudeUpdateChannel = .stable, in downloads: URL) async -> URL? {
        await Task.detached(priority: .utility) {
            let folders = (try? FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)) ?? []
            for folder in folders {
                guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), values.isDirectory == true, values.isSymbolicLink != true else { continue }
                let image = folder.appendingPathComponent("Claude-\(version).\(channel.packageExtension)")
                let app = folder.appendingPathComponent("Prepared/Claude.app")
                guard FileManager.default.fileExists(atPath: image.path), InstalledDesktop.read(app)?.version == version,
                      VendorSignature.verify(app, requirement: VendorSignature.claude) else { continue }
                return image
            }
            return nil
        }.value
    }
    func cancel() { task?.cancel() }
    /// A channel switch retires the previous channel's release and prepared
    /// download, then checks the new feed. Installed copies are never
    /// downgraded: a copy newer than the channel stays until the channel catches up.
    func channelChanged() async {
        guard !preview, phase != .installing else { return }
        if let previous = task { previous.cancel(); await previous.value }
        guard phase != .installing else { return }
        discardImage()
        release = nil; failure = nil; downloadFailed = false; fraction = nil
        automaticAttempt = nil; lastAttempt = nil; lastChecked = nil; checked = false
        phase = .idle
        await check()?.value
    }
    func discardDownload() {
        guard phase == .ready else { return }
        discardImage(); failure = nil; phase = .idle
    }
    private func handle(_ error: Error) {
        downloadFailed = phase == .downloading || phase == .verifying
        if downloadFailed, let attempt = automaticAttempt { automaticAttempt = (attempt.key, now()) }
        phase = .idle
        if !(error is CancellationError) && (error as NSError).code != NSURLErrorCancelled { failure = error.localizedDescription }
    }
    /// Downloads remain in the library; installed apps are direct children of /Applications.
    func chooseDestination(in root: URL, targets: [URL]? = nil) throws -> Bool {
        guard phase == .ready else { return false }
        refresh()
        guard let imageVersion else { return false }
        if let targets {
            guard targets.allSatisfy(ManagedApplications.isTopLevel) else { throw LauncherError(message: "Move these apps to Applications before updating them.") }
            destinations = targets
            return !destinations.isEmpty
        }
        if try !installationNeeded(version: imageVersion) {
            discardImage(); phase = .idle; return false
        }
        destinations = InstalledDesktop.outdated(in: installations, latest: imageVersion).map(\.url).filter(ManagedApplications.isTopLevel)
        let managed = ManagedApplications.base("claude")
        if InstalledDesktop.read(managed) == nil { destinations.append(managed) }
        return !destinations.isEmpty
    }
    func releaseDestination() { destinations = [] }
    /// `approvals` are running instances the user agreed to close; each is
    /// matched to the destination bundle it runs from.
    func install(owners: [URL: String] = [:], closing explicit: [URL: DesktopUpdateProcess] = [:], approvals: [DesktopUpdateProcess] = [],
                 finished: @escaping ParallelInstall.Finished = { _, _ in }) async throws {
        guard phase == .ready, let image, let version = imageVersion, !destinations.isEmpty else { throw LauncherError(message: "Download the update before installing.") }
        let closing = explicit.merging(DesktopUpdateProcess.matching(approvals, targets: destinations)) { chosen, _ in chosen }
        let access = try ApplicationsAccess.acquire()
        defer { access.stopAccessingSecurityScopedResource() }
        phase = .installing
        let source = image.deletingLastPathComponent().appendingPathComponent("Prepared/Claude.app")
        // Make sure this build's Gatekeeper assessment is current before copies
        // run together; each staged copy then gets its own full signature check.
        installingPath = "Checking the update…"
        do {
            guard try await installer.execute(["assess-prepared", source.path, version, "claude"]) == "verified" else {
                throw LauncherError(message: "The prepared update could not be verified. Download it again.")
            }
        } catch {
            phase = .ready; installingPath = nil
            throw error
        }
        installingPath = destinations.count == 1 ? destinations[0].path : "Updating \(destinations.count) copies…"
        let failures = await DesktopInstallBatch.run(targets: destinations, version: version, read: { await self.readInstallation($0) }, finished: finished) { [closing, installer] appURL in
            var request = ["install-prepared", source.path, appURL.path, version, "claude", owners[appURL] ?? ""]
            request += closing[appURL]?.arguments ?? []
            let result = try await installer.execute(request)
            guard result == "installed" else { throw LauncherError(message: "The installer did not confirm completion.") }
        }
        installingPath = nil
        await refreshAccessibleInstallations(force: true)
        refresh()
        if failures.isEmpty {
            failure = nil
            if !updateAvailable && !unknownVersion && unverifiedInstallations.isEmpty { discardImage(); phase = .installed }
            else { phase = .ready }
        } else {
            phase = .ready
            let details = failures.isEmpty ? "Another Claude copy still needs updating. Continue to update it." : failures.joined(separator: "\n")
            let message = "Some Claude copies still need updating. Updated copies are ready; retry to finish.\n" + details
            failure = message
            throw LauncherError(message: message)
        }
    }
    func officialDownloads() { NSWorkspace.shared.open(URL(string: "https://claude.com/download")!) }
}
