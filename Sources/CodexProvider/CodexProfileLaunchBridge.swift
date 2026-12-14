import AppKit
import CryptoKit

/// Port of Claude Launcher's explicit, native-permission script setup.
/// Fixed profile and read-only account operations only; the caller still verifies the vendor signature
/// and kernel PID/start-time/profile identity before adopting or controlling a process.
@MainActor final class ProfileLaunchBridge {
  static let shared = ProfileLaunchBridge()
  private let resource = "CodexProfileBridge"
  private let approvalKey = "approvedCodexLaunchBridgeDigestV1"
  private var activeTasks: [UUID: NSUserAppleScriptTask] = [:]

  private struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  private func bundled() throws -> URL {
    guard let url = Bundle.main.url(forResource: resource, withExtension: "scpt") else {
      throw Failure("The profile launch helper is missing. Reinstall PT Launcher.")
    }
    return url
  }
  private func directory() throws -> URL {
    try FileManager.default.url(
      for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
  }
  private func digest(_ url: URL) throws -> String {
    var error: NSDictionary?
    guard let source = NSAppleScript(contentsOf: url, error: &error)?.source else {
      throw Failure("The profile helper could not be verified. Run setup again.")
    }
    // Executing a compiled script changes its serialized runtime state.
    // Verify the decompiled source, as in the original launcher.
    return SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
  }
  private func installed() throws -> URL {
    try directory().appendingPathComponent("PTLauncher-\(resource)-\(digest(bundled()).prefix(12)).scpt")
  }
  var ready: Bool {
    guard let source = try? digest(bundled()), let existing = try? digest(installed()),
      source == existing
    else { return false }
    return UserDefaults.standard.string(forKey: approvalKey) == source
  }
  private func restoreFolderPermission(for folder: URL) -> URL? {
    guard let data = UserDefaults.standard.data(forKey: "helperFolderBookmarkV1") else { return nil }
    var stale = false
    guard let selected = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
      relativeTo: nil, bookmarkDataIsStale: &stale),
      selected.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path,
      selected.startAccessingSecurityScopedResource() else { return nil }
    if stale, let refreshed = try? selected.bookmarkData(options: .withSecurityScope,
      includingResourceValuesForKeys: nil, relativeTo: nil) {
      UserDefaults.standard.set(refreshed, forKey: "helperFolderBookmarkV1")
    }
    return selected
  }
  func ensureReady() async throws {
    guard !ready else { return }
    let folder = try directory()
    if let granted = restoreFolderPermission(for: folder) {
      defer { granted.stopAccessingSecurityScopedResource() }
      try await installBundledHelper()
      return
    }
    let panel = NSOpenPanel()
    panel.title = "Allow PT Launcher Setup"
    panel.message = "Allow this folder once so PT Launcher can open your profiles and install app updates. Everything is set up automatically."
    panel.prompt = "Allow Setup"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = folder
    panel.setContentSize(NSSize(width: 640, height: 380))
    panel.center()
    guard panel.runModal() == .OK, let selected = panel.url else { throw CancellationError() }
    defer { selected.stopAccessingSecurityScopedResource() }
    guard
      selected.resolvingSymlinksInPath().standardizedFileURL.path
        == folder.resolvingSymlinksInPath().standardizedFileURL.path
    else {
      throw Failure(
        "Use the folder shown in the permission dialog. Launcher handles the setup inside it.")
    }
    let bookmark = try selected.bookmarkData(options: .withSecurityScope,
      includingResourceValuesForKeys: nil, relativeTo: nil)
    UserDefaults.standard.set(bookmark, forKey: "helperFolderBookmarkV1")
    try await installBundledHelper()
  }
  /// Upgrade an approved helper using its saved grant without presenting UI.
  func prepareForBackgroundRead() async throws -> Bool {
    if ready { return true }
    let folder = try directory()
    guard let granted = restoreFolderPermission(for: folder) else { return false }
    defer { granted.stopAccessingSecurityScopedResource() }
    try await installBundledHelper()
    return true
  }
  private func installBundledHelper() async throws {
    let target = try installed()
    if FileManager.default.fileExists(atPath: target.path) {
      guard try digest(target) == digest(bundled()) else {
        throw Failure("Another helper uses this filename. It was preserved; setup stopped.")
      }
    } else {
      try Data(contentsOf: bundled()).write(to: target, options: .atomic)
    }
    guard try await execute(["check"], requiresApproval: false) == "codex-launcher-bridge-1" else {
      throw Failure("The launch helper did not pass its setup check.")
    }
    UserDefaults.standard.set(try digest(bundled()), forKey: approvalKey)
  }
  func execute(_ arguments: [String], requiresApproval: Bool = true) async throws -> String {
    guard !requiresApproval || ready else { throw Failure("Allow profile launching first.") }
    let id = UUID()
    let task = try NSUserAppleScriptTask(url: installed())
    activeTasks[id] = task
    defer { activeTasks.removeValue(forKey: id) }
    let event = NSAppleEventDescriptor(
      eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    let list = NSAppleEventDescriptor.list()
    for (index, value) in arguments.enumerated() {
      list.insert(NSAppleEventDescriptor(string: value), at: index + 1)
    }
    event.setParam(list, forKeyword: AEKeyword(keyDirectObject))
    return try await withCheckedThrowingContinuation { continuation in
      task.execute(withAppleEvent: event) { result, error in
        if let error {
          continuation.resume(throwing: error)
        } else if let result, result.descriptorType == typeSInt32 {
          continuation.resume(returning: String(result.int32Value))
        } else {
          continuation.resume(returning: result?.stringValue ?? "")
        }
      }
    }
  }
}
