import AppKit
import CryptoKit

struct LauncherError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
extension LauncherError { init(_ message: String) { self.init(message: message) } }

@MainActor
final class LaunchService {
    static let claudeID = "com.anthropic.claudefordesktop"
    private let approvalKey: String
    private let scriptResource: String
    private var activeTasks: [UUID: NSUserAppleScriptTask] = [:]
    private var cachedBundledDigest: String?
    private var verifiedSources: [URL: (fileDigest: String, sourceDigest: String)] = [:]

    init(scriptResource: String = "ProfileBridge", approvalKey: String = "installedBridgeSourceDigestV2") {
        self.scriptResource = scriptResource; self.approvalKey = approvalKey
    }

    private var bundledScript: URL {
        get throws {
            guard let url = Bundle.main.url(forResource: scriptResource, withExtension: "scpt") else {
                throw LauncherError(message: "The launch helper is missing. Reinstall PT Launcher.")
            }
            return url
        }
    }
    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private func sourceDigest(_ url: URL) throws -> String {
        // NSUserAppleScriptTask saves runtime state back into compiled scripts.
        // Compare their decompiled program, not that mutable serialization.
        let fileDigest = digest(try Data(contentsOf: url))
        if let cached = verifiedSources[url], cached.fileDigest == fileDigest { return cached.sourceDigest }
        let value = try autoreleasepool {
            var error: NSDictionary?
            guard let script = NSAppleScript(contentsOf: url, error: &error), let source = script.source else {
                throw LauncherError(message: "The launch helper could not be read. Run setup again.")
            }
            return digest(Data(source.utf8))
        }
        verifiedSources[url] = (fileDigest, value)
        return value
    }
    private func expectedDigest() throws -> String {
        // The signed bundle is immutable for this app run. Avoid loading a new
        // OSA language context for it on every helper readiness check.
        if let cachedBundledDigest { return cachedBundledDigest }
        let value = try sourceDigest(bundledScript)
        cachedBundledDigest = value
        return value
    }
    private func scriptDirectory() throws -> URL {
        try FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }
    private func installedURL() throws -> URL {
        let hash = try expectedDigest()
        return try scriptDirectory().appendingPathComponent("ClaudeLauncher-\(hash.prefix(12)).scpt")
    }
    var ready: Bool {
        guard let bundled = try? expectedDigest(),
              let installed = try? sourceDigest(installedURL()), bundled == installed else { return false }
        return UserDefaults.standard.string(forKey: approvalKey) == bundled
    }

    /// An already approved helper can update under the existing folder grant.
    /// This never opens a permission dialog or installs a first-time helper.
    func updateIfPreviouslyApproved() async throws -> Bool {
        if ready { return true }
        guard UserDefaults.standard.string(forKey: approvalKey) != nil,
              let granted = restoreFolderPermission(for: try scriptDirectory()) else { return false }
        defer { granted.stopAccessingSecurityScopedResource() }
        return try await installBundledHelper()
    }

    /// Read-only provider checks can install their bundled helper under the same
    /// already approved script-folder grant. This never shows a folder picker.
    func prepareForBackgroundRead() async throws -> Bool {
        if ready { return true }
        guard let granted = restoreFolderPermission(for: try scriptDirectory()) else { return false }
        defer { granted.stopAccessingSecurityScopedResource() }
        return try await installBundledHelper()
    }

    /// Powerbox grants the folder access; this app then installs and checks its
    /// helper. No external editor, clipboard, shell, or user-created file needed.
    func install(allowPrompt: Bool = true) async throws -> Bool {
        if ready { return true }
        let directory = try scriptDirectory()
        // Both providers and the installer use the same macOS-owned script
        // directory. Keep its grant so a helper update never needs another picker.
        if let granted = restoreFolderPermission(for: directory) {
            defer { granted.stopAccessingSecurityScopedResource() }
            return try await installBundledHelper()
        }
        guard allowPrompt else { return false }
        let panel = NSOpenPanel()
        panel.title = "Allow PT Launcher Setup"
        panel.message = "Allow this folder once so PT Launcher can open your profiles and install app updates. Everything is set up automatically."
        panel.prompt = "Allow Setup"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        guard panel.runModal() == .OK, let chosen = panel.url else { return false }
        defer { chosen.stopAccessingSecurityScopedResource() }
        guard chosen.standardizedFileURL.resolvingSymlinksInPath() == directory.standardizedFileURL.resolvingSymlinksInPath() else {
            throw LauncherError(message: "Use the folder shown in the access dialog. We’ll handle everything inside it.")
        }
        let bookmark = try chosen.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: "helperFolderBookmarkV1")
        return try await installBundledHelper()
    }

    private func restoreFolderPermission(for directory: URL) -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: "helperFolderBookmarkV1") else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale),
              url.resolvingSymlinksInPath().standardizedFileURL == directory.resolvingSymlinksInPath().standardizedFileURL,
              url.startAccessingSecurityScopedResource() else { return nil }
        if stale, let refreshed = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(refreshed, forKey: "helperFolderBookmarkV1")
        }
        return url
    }

    private func installBundledHelper() async throws -> Bool {
        let data = try Data(contentsOf: bundledScript)
        let target = try installedURL()
        // Never replace an unrelated file that happens to share the name.
        if FileManager.default.fileExists(atPath: target.path) {
            guard try sourceDigest(target) == expectedDigest() else {
                throw LauncherError(message: "A different helper already uses this filename. Setup stopped to preserve it.")
            }
        } else {
            try data.write(to: target, options: .atomic)
        }
        let response = try await execute(["check"], requireApproval: false)
        guard response == "claude-launcher-bridge-1" else {
            throw LauncherError(message: "The launch helper did not pass its check. Setup is not complete.")
        }
        UserDefaults.standard.set(try expectedDigest(), forKey: approvalKey)
        return true
    }

    func turnOff() { UserDefaults.standard.removeObject(forKey: approvalKey) }

    func execute(_ arguments: [String], requireApproval: Bool = true) async throws -> String {
        if requireApproval && !ready { throw LauncherError(message: "Set up profile launching first.") }
        let id = UUID()
        let task = try NSUserAppleScriptTask(url: installedURL())
        activeTasks[id] = task
        defer { activeTasks.removeValue(forKey: id) }
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        let list = NSAppleEventDescriptor.list()
        for (index, argument) in arguments.enumerated() { list.insert(NSAppleEventDescriptor(string: argument), at: index + 1) }
        event.setParam(list, forKeyword: AEKeyword(keyDirectObject))
        return try await withCheckedThrowingContinuation { continuation in
            task.execute(withAppleEvent: event) { result, error in
                if let error { continuation.resume(throwing: error) }
                else if let result, result.descriptorType == typeSInt32 {
                    continuation.resume(returning: String(result.int32Value))
                } else { continuation.resume(returning: result?.stringValue ?? "") }
            }
        }
    }

    func launch(desktop: URL, code: URL, app selected: URL? = nil) async throws -> NSRunningApplication {
        guard let app = selected ?? InstalledDesktop.find()?.url else {
            throw LauncherError(message: "Install Claude Desktop in Applications, then try again.")
        }
        try ManagedProviderUpdates.prepareClaude(in: desktop)
        let response = try await execute(["launch", app.path, desktop.path, code.path])
        guard let pid = Int32(response.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw LauncherError(message: "Claude did not finish opening. Try again.")
        }
        // LaunchServices can return the PID before AppKit knows its bundle ID.
        for _ in 0..<100 {
            if let running = NSRunningApplication(processIdentifier: pid), running.bundleIdentifier == Self.claudeID, running.launchDate != nil, !running.isTerminated {
                running.activate(options: [.activateAllWindows])
                return running
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LauncherError(message: "Claude started but its window could not be confirmed. If this profile is already open, close its window and try again.")
    }

    func close(_ application: NSRunningApplication) async throws {
        guard application.bundleIdentifier == Self.claudeID, !application.isTerminated else { return }
        _ = try await execute(["quit", String(application.processIdentifier)])
    }

    func appMetadata(at url: URL, provider: String) async -> [String: String]? {
        guard let response = try? await execute(["metadata", url.path, provider]),
              let object = try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: String] else { return nil }
        return object
    }

    func focus(_ application: NSRunningApplication) async throws {
        guard application.bundleIdentifier == Self.claudeID, !application.isTerminated, let date = application.launchDate else {
            throw LauncherError(message: "This Claude profile has closed.")
        }
        let response = try await execute(["focus", String(application.processIdentifier), String(Int64(date.timeIntervalSince1970 * 1000))])
        guard response == "focused" else { throw LauncherError(message: "Claude could not bring this profile forward.") }
    }
}
