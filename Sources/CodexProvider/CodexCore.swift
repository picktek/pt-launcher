import AppKit
import CryptoKit
import Darwin

/// Both providers report user-facing failures with the same error type.
typealias CodexLauncherError = LauncherError
struct CodexProfile: Identifiable, Codable, Equatable {
  var id = UUID()
  var name: String
  var appFileName: String?
  var folder: String
  var email: String?
  var suggestedName: String?
  var pid: Int32?
  var started: TimeInterval?
  var migrated = false
  var lastOpened: Date?
  var launchedAppVersion: String?
  var launchedAppBuild: Int?
  func root(in library: URL) -> URL { library.appendingPathComponent(folder) }
  func codex(in library: URL) -> URL { root(in: library).appendingPathComponent("codex") }
  func desktop(in library: URL) -> URL { root(in: library).appendingPathComponent("desktop") }
}
enum CodexLibraryFiles {
  static let home = URL(
    fileURLWithPath: getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) }
      ?? NSHomeDirectory())
  static let defaultRoot = home.appendingPathComponent("Developer/_pt_launcher")
  static func support(_ root: URL) -> URL {
    let legacy = root.appendingPathComponent("_codex_launcher")
    if FileManager.default.fileExists(atPath: legacy.appendingPathComponent("profiles.json").path) { return legacy }
    return root.appendingPathComponent("_pt/codex")
  }
  static func registry(_ root: URL) -> URL { support(root).appendingPathComponent("profiles.json") }
  static func directory(_ url: URL) throws {
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard
      try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]).isSymbolicLink != true
    else {
      throw CodexLauncherError("A managed folder cannot be a symbolic link: \(url.lastPathComponent)")
    }
  }
  static func validName(_ name: String) throws -> String {
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !n.isEmpty, n.count <= 64, !n.hasPrefix("."), !n.hasPrefix("_"), !n.contains("/"),
      !n.contains(":"), !n.contains("\\"),
      n.unicodeScalars.allSatisfy({
        !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
      })
    else {
      throw CodexLauncherError(
        "Use 1–64 characters, without slashes, colons, or a leading dot or underscore.")
    }
    return n
  }
  static func write(_ data: Data, to url: URL) throws {
    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      attrs[.type] as? FileAttributeType != .typeRegular
    {
      throw CodexLauncherError("Refusing to replace a linked or special file.")
    }
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }
  static func save(_ profiles: [CodexProfile], root: URL) throws {
    let base = root.resolvingSymlinksInPath().standardizedFileURL
    let target = support(root).standardizedFileURL
    guard target.path.hasPrefix(root.standardizedFileURL.path + "/") else { throw CodexLauncherError("Invalid support folder.") }
    var current = base
    for component in target.path.dropFirst(root.standardizedFileURL.path.count + 1).split(separator: "/") {
      current.appendPathComponent(String(component))
      if let attributes = try? FileManager.default.attributesOfItem(atPath: current.path) {
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw CodexLauncherError("A support folder cannot be linked elsewhere.") }
      } else { try directory(current) }
    }
    try write(JSONEncoder().encode(profiles), to: registry(root))
  }
  static func validate(_ profiles: [CodexProfile], root: URL) throws {
    var names = Set<String>()
    var ids = Set<UUID>()
    for p in profiles {
      guard try validName(p.folder) == p.folder, names.insert(p.folder.lowercased()).inserted,
        ids.insert(p.id).inserted
      else {
        throw CodexLauncherError(
          "This library has duplicate or invalid profile entries. Its registry has been preserved.")
      }
    }
  }
  static func hash(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hash = SHA256()
    while try autoreleasepool(invoking: { () throws -> Bool in
      guard let data = try handle.read(upToCount: 1_048_576), !data.isEmpty else { return false }
      hash.update(data: data)
      return true
    }) {}
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

/// Fixed executables + argument arrays. Never invokes a shell or logs credentials.
enum Command {
  struct Result {
    let code: Int32
    let data: Data
    var text: String { String(decoding: data, as: UTF8.self) }
  }
  static func run(
    _ executable: String, _ args: [String], environment: [String: String]? = nil,
    timeout: Double = 60
  ) throws -> Result {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = args
    p.environment =
      environment ?? [
        "HOME": CodexLibraryFiles.home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "LANG": "en_US.UTF-8",
      ]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    try p.run()
    let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    timer.cancel()
    return .init(code: p.terminationStatus, data: data)
  }
}

struct ProcessIdentity: Equatable {
  let pid: Int32
  let started: TimeInterval
  /// NSRunningApplication can retain stale termination state for another app.
  /// Only ESRCH or a changed kernel start time establishes that this process ended.
  @MainActor static func confirmedExit(pid: Int32, started: TimeInterval?) -> Bool {
    #if APP_STORE
    guard pid > 0, let started else { return false }
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier == pid }) else { return true }
    guard let launch = app.launchDate else { return false }
    return abs(launch.timeIntervalSince1970 - started) >= 0.001
    #else
    guard pid > 0, let started else { return false }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    errno = 0
    let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
    if result <= 0 { return errno == ESRCH }
    guard result == size else { return false }
    let actual = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    return abs(actual - started) >= 0.001
    #endif
  }
  @MainActor static func start(_ pid: Int32) -> TimeInterval? {
    #if APP_STORE
    return NSRunningApplication(processIdentifier: pid)?.launchDate?.timeIntervalSince1970
    #else
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
      info.pbi_pid == UInt32(pid)
    else { return nil }
    return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    #endif
  }
  /// Kernel argument boundaries prevent substring matches and spaces in paths from identifying the wrong profile.
  static func arguments(_ pid: Int32) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size < 8_000_000 else { return nil }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return nil }
    let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    guard count > 0, count < 4096 else { return nil }
    var i = 4
    while i < size && bytes[i] != 0 { i += 1 }
    while i < size && bytes[i] == 0 { i += 1 }
    var args: [String] = []
    for _ in 0..<count {
      let start = i
      while i < size && bytes[i] != 0 { i += 1 }
      guard i < size else { return nil }
      args.append(String(decoding: bytes[start..<i], as: UTF8.self))
      i += 1
    }
    // The remaining kernel buffer is the environment and is intentionally never returned.
    return args
  }
  @MainActor static func match(profile: CodexProfile, library: URL, requireSaved: Bool = true)
    -> NSRunningApplication?
  {
    #if APP_STORE
    // Sandbox apps cannot inspect another process's arguments. Only adopt the
    // PID returned by our launch bridge; every control request also verifies
    // its exact profile path inside that bridge.
    guard let pid = profile.pid, let started = profile.started,
      let app = DesktopAppDiscovery.application(pid: pid), !app.isTerminated,
      app.bundleIdentifier == InstalledCodex.bundleID, let date = app.launchDate,
      abs(date.timeIntervalSince1970 - started) < 0.001 else { return nil }
    return app
    #else
    let path = profile.desktop(in: library).path
    let matches = NSRunningApplication.runningApplications(
      withBundleIdentifier: InstalledCodex.bundleID
    ).filter { app in
      guard !app.isTerminated, let time = start(app.processIdentifier),
        let args = arguments(app.processIdentifier), args.contains("--user-data-dir=" + path)
      else { return false }
      if requireSaved {
        return app.processIdentifier == profile.pid
          && profile.started.map { abs($0 - time) < 0.001 } == true
      }
      return true
    }
    return matches.count == 1 ? matches.first : nil
    #endif
  }
}
