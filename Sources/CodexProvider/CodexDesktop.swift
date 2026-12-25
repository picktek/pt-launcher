import AppKit
import CryptoKit
import Security

struct InstalledCodex: Equatable {
  static let bundleID = "com.openai.codex"
  let url: URL
  let version: String
  let build: Int
  var cli: URL {
    url.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
  }
  static func read(_ url: URL) -> Self? {
    // Bundle caches metadata by path, including across an in-place app update.
    // Always inspect the current plist before reporting the installed version.
    guard url.pathExtension == "app", !url.path.hasPrefix("/Volumes/"),
      let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      info["CFBundleIdentifier"] as? String == bundleID,
      let v = info["CFBundleShortVersionString"] as? String,
      let n = info["CFBundleVersion"] as? String, let build = Int(n), build > 0,
      let executable = info["CFBundleExecutable"] as? String,
      !executable.isEmpty, !executable.contains("/"), executable != ".", executable != "..",
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: url.appendingPathComponent("Contents/MacOS/\(executable)").path),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let permissions = attributes[.posixPermissions] as? NSNumber,
      permissions.intValue & 0o111 != 0
    else { return nil }
    return .init(url: url, version: v, build: build)
  }
  @MainActor static func find(library: URL) -> Self? {
    preferred(in: findAll(library: library), library: library)
  }
  static func preferred(in copies: [Self], library: URL) -> Self? {
    let managed = ManagedApplications.base("codex")
    return copies.first { $0.url.resolvingSymlinksInPath().standardizedFileURL == managed } ?? copies.max { $0.build < $1.build }
  }
  @MainActor static func candidateURLs(library: URL) -> [URL] {
    let folders = [CodexLibraryFiles.support(library).appendingPathComponent("Applications"),
                   URL(fileURLWithPath: "/Applications"), CodexLibraryFiles.home.appendingPathComponent("Applications")]
    let profiles = DesktopAppDiscovery.registeredLegacyApps(in: folders[0], name: "Codex")
    let legacy = profiles + [folders[0].appendingPathComponent("Codex.app")]
    return DesktopAppDiscovery.candidates(bundleID: bundleID, known: [ManagedApplications.base("codex")] + profiles + folders.flatMap { [$0.appendingPathComponent("Codex.app"), $0.appendingPathComponent("ChatGPT.app")] }, folders: folders)
      .filter { ManagedApplications.isDiscoverable($0, legacy: legacy) }
  }
  @MainActor static func findAll(library: URL) -> [Self] {
    candidateURLs(library: library).compactMap(read)
  }
  static func buildAtLaunch(_ url: URL, launched: Date) -> Int? {
    guard DesktopAppDiscovery.unchangedSinceLaunch(url, launched: launched) else { return nil }
    return read(url)?.build
  }
  func verifySignature() throws {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
      throw CodexLauncherError("The selected app’s signature cannot be read.")
    }
    var req: SecRequirement?
    let expression =
      "anchor apple generic and identifier \"com.openai.codex\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
    guard SecRequirementCreateWithString(expression as CFString, [], &req) == errSecSuccess,
      SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), req)
        == errSecSuccess
    else { throw CodexLauncherError("This app is not a valid OpenAI-signed Codex installation.") }
  }
}
struct CodexRelease: Equatable {
  let version: String
  let build: Int
  let url: URL
  let signature: String
  let size: Int
  static let feed = URL(string: "https://persistent.oaistatic.com/codex-app-prod/appcast.xml")!
  static let publicKey = "mNfr1v9t63BfgDtlw4C8lRvSY6uMggIXABDOCi3tS6k="
  static func allowed(_ url: URL) -> Bool {
    url.scheme == "https" && url.host == "persistent.oaistatic.com"
      && url.path.hasPrefix("/codex-app-prod/") && url.user == nil && url.password == nil
  }
  static func parse(_ data: Data) throws -> Self {
    let d = FeedParser()
    let parser = XMLParser(data: data)
    parser.delegate = d
    parser.shouldResolveExternalEntities = false
    guard data.count < 4_000_000, parser.parse(),
      let release = d.releases.max(by: { $0.build < $1.build })
    else { throw CodexLauncherError("OpenAI’s public release feed could not be understood.") }
    return release
  }
}
private final class FeedParser: NSObject, XMLParserDelegate {
  var releases: [CodexRelease] = []
  var fields: [String: String] = [:]
  var element = ""
  var depth = 0
  var delta = false
  func parser(
    _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]
  ) {
    element = name
    if name == "item" {
      fields = [:]
      depth = 1
    }
    if name == "sparkle:deltas" { delta = true }
    if name == "enclosure", !delta { fields.merge(attributes) { _, new in new } }
  }
  func parser(_ parser: XMLParser, foundCharacters string: String) {
    if depth > 0 { fields[element, default: ""] += string }
  }
  func parser(
    _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
  ) {
    if name == "sparkle:deltas" { delta = false }
    if name == "item" {
      defer { depth = 0 }
      #if arch(arm64)
        let architecture = "arm64"
      #else
        let architecture = "x86_64"
      #endif
      guard
        fields["sparkle:hardwareRequirements"]?.trimmingCharacters(in: .whitespacesAndNewlines)
          == architecture,
        let version = fields["sparkle:shortVersionString"]?.trimmingCharacters(
          in: .whitespacesAndNewlines),
        let raw = fields["sparkle:version"]?.trimmingCharacters(in: .whitespacesAndNewlines),
        let build = Int(raw),
        let rawURL = fields["url"], let url = URL(string: rawURL), CodexRelease.allowed(url),
        url.pathExtension == "zip",
        let signature = fields["sparkle:edSignature"], let count = Int(fields["length"] ?? ""),
        count > 0, count < 2_000_000_000
      else { return }
      releases.append(
        .init(version: version, build: build, url: url, signature: signature, size: count))
    }
    element = ""
  }
}
private final class OfficialOnly: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  let progress: @Sendable (Double?) -> Void
  init(progress: @escaping @Sendable (Double?) -> Void = { _ in }) { self.progress = progress }
  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(request.url.map(CodexRelease.allowed) == true ? request : nil) }
  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
    if totalBytesWritten > 2_000_000_000 { downloadTask.cancel(); return }
    progress(totalBytesExpectedToWrite > 0 ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) : nil)
  }
  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

struct CodexPreparedUpdate {
  let app: InstalledCodex
  let release: CodexRelease
  let library: URL
  let directory: URL
}

enum CodexInstallBatch {
  @MainActor static func run(targets: [URL], build: Int,
                            read: @escaping @MainActor (URL) async -> InstalledCodex? = { InstalledCodex.read($0) },
                            finished: @escaping ParallelInstall.Finished = { _, _ in },
                            install: @escaping @MainActor (URL) async throws -> Void) async -> [String] {
    await ParallelInstall.run(targets, finished: finished) { target in
      if let current = await read(target), current.build >= build { return }
      try await install(target)
      guard let current = await read(target), current.build >= build else {
        throw CodexLauncherError("The installed build could not be confirmed.")
      }
    }
  }
}

@MainActor final class CodexDesktop: ObservableObject {
  @Published var installed: InstalledCodex?
  @Published private(set) var installations: [InstalledCodex] = []
  @Published private(set) var unverifiedInstallations: [URL] = []
  @Published var release: CodexRelease?
  @Published var checking = false
  @Published private(set) var downloading = false
  @Published private(set) var installing = false
  @Published var progress = ""
  @Published private(set) var fraction: Double?
  @Published private(set) var readyVersion: String?
  @Published var failure: String?
  @Published var checkedAt: Date?
  private var prepared: CodexPreparedUpdate?
  private var downloadTask: Task<Void, Never>?
  private var lastAttempt: Date?
  private var automaticAttempt: (key: String, date: Date)?
  private var downloadFailed = false
  private let now: () -> Date
  private let lookupInstallations: @MainActor (URL) -> [InstalledCodex]
  private let lookupUnverified: @MainActor (URL) -> [URL]
  private var accessibleCopies: [String: (app: InstalledCodex, checked: Date)] = [:]
  private let installer = LaunchService(scriptResource: "DesktopInstallBridge", approvalKey: "installedDesktopInstallDigestV1")
  private let loadRelease: (() async throws -> CodexRelease)?
  private let prepareUpdate: ((CodexRelease, URL) async throws -> CodexPreparedUpdate)?
  private let commitUpdate: ((CodexPreparedUpdate) async throws -> InstalledCodex)?
  init(loadRelease: (() async throws -> CodexRelease)? = nil,
       prepareUpdate: ((CodexRelease, URL) async throws -> CodexPreparedUpdate)? = nil,
       commitUpdate: ((CodexPreparedUpdate) async throws -> InstalledCodex)? = nil,
       lookupInstallations: @escaping @MainActor (URL) -> [InstalledCodex] = InstalledCodex.findAll,
       lookupUnverified: @escaping @MainActor (URL) -> [URL] = { library in InstalledCodex.candidateURLs(library: library).filter { InstalledCodex.read($0) == nil } },
       now: @escaping () -> Date = { Date() }) {
    self.loadRelease = loadRelease; self.prepareUpdate = prepareUpdate; self.commitUpdate = commitUpdate
    self.lookupInstallations = lookupInstallations; self.lookupUnverified = lookupUnverified; self.now = now
  }
  var runningCount: Int {
    NSRunningApplication.runningApplications(withBundleIdentifier: InstalledCodex.bundleID).filter { !$0.isTerminated }.count
  }
  var readyToInstall: Bool { readyVersion != nil }
  var hasPendingDownload: Bool { downloading || readyToInstall || installing }
  var outdatedInstallations: [InstalledCodex] {
    guard let release else { return [] }
    return copies.filter { $0.build < release.build }
  }
  private var copies: [InstalledCodex] { installations.isEmpty ? installed.map { [$0] } ?? [] : installations }
  var updateAvailable: Bool { release != nil && (installed == nil || !outdatedInstallations.isEmpty) }
  var isCurrent: Bool {
    guard failure == nil, unverifiedInstallations.isEmpty, !copies.isEmpty, let release, let checkedAt,
          (0..<DesktopUpdatePolicy.checkInterval).contains(now().timeIntervalSince(checkedAt)) else { return false }
    return copies.allSatisfy { $0.build >= release.build }
  }
  var homeHelp: String { failure ?? "Checks \(copies.count + unverifiedInstallations.count) discovered Codex copies every hour; retries failures every 10 minutes while Launcher is running. The public release feed can differ from an account’s in-app update eligibility." }
  var status: String {
    if installing { return "Installing…" }
    if downloading { return fraction.map { "Downloading \(Int($0 * 100))%" } ?? progress }
    if readyToInstall { return failure == nil ? "Ready to install" : "Install needs attention" }
    if checking { return "Checking…" }
    if failure != nil { return "Update needs attention" }
    if installed == nil { return "Install Codex" }
    if updateAvailable { return "Update available" }
    if !unverifiedInstallations.isEmpty { return "Version unavailable" }
    return isCurrent ? "Up to date" : "Check updates"
  }
  func refresh(_ library: URL) {
    accessibleCopies = accessibleCopies.filter { (0..<120).contains(now().timeIntervalSince($0.value.checked)) }
    let unreadable = lookupUnverified(library)
    installations = lookupInstallations(library) + unreadable.compactMap { accessibleCopies[$0.path]?.app }
    unverifiedInstallations = unreadable.filter { accessibleCopies[$0.path] == nil }
    installed = InstalledCodex.preferred(in: installations, library: library)
    if !installing, let prepared, unverifiedInstallations.isEmpty, !installations.isEmpty, installations.allSatisfy({ $0.build >= prepared.release.build }) {
      discardDownload(); failure = nil
    }
  }
  func refreshAccessibleInstallations(in library: URL, force: Bool = false) async {
    let due = lookupUnverified(library).filter { force || now().timeIntervalSince(accessibleCopies[$0.path]?.checked ?? .distantPast) >= 60 }
    guard !due.isEmpty, (try? await installer.prepareForBackgroundRead()) == true else { return }
    for url in due { _ = await readInstallation(url) }
    refresh(library)
  }
  private func readInstallation(_ url: URL) async -> InstalledCodex? {
    if let app = InstalledCodex.read(url) { return app }
    guard let metadata = await installer.appMetadata(at: url, provider: "codex"),
          let version = metadata["version"], let raw = metadata["build"], let build = Int(raw), build > 0 else {
      accessibleCopies.removeValue(forKey: url.path); return nil
    }
    let app = InstalledCodex(url: url, version: version, build: build)
    accessibleCopies[url.path] = (app, now())
    return app
  }
  func check(force: Bool = false) async {
    guard !checking, !downloading, !installing,
      force || DesktopUpdatePolicy.isDue(lastAttempt: downloadFailed ? automaticAttempt?.date ?? lastAttempt : lastAttempt, failed: failure != nil, now: now()) else { return }
    checking = true; lastAttempt = now()
    defer { checking = false }
    do {
      if let loadRelease { release = try await loadRelease() }
      else {
        let session = URLSession(configuration: .ephemeral, delegate: OfficialOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: URLRequest(url: CodexRelease.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25))
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url.map(CodexRelease.allowed) == true
        else { throw CodexLauncherError("OpenAI’s update service is unavailable. Try again later.") }
        release = try CodexRelease.parse(data)
      }
      if let prepared, let release, prepared.release.build != release.build { discardDownload() }
      checkedAt = now(); failure = nil
    } catch { failure = error.localizedDescription }
  }
  @discardableResult func downloadAutomatically(in library: URL) -> Task<Void, Never>? {
    guard installed != nil, updateAvailable, let release, failure == nil else { return nil }
    let key = "\(library.standardizedFileURL.path):\(release.build)"
    if let automaticAttempt, automaticAttempt.key == key, !DesktopUpdatePolicy.isDue(lastAttempt: automaticAttempt.date, failed: true, now: now()) { return nil }
    guard !checking, !hasPendingDownload else { return nil }
    automaticAttempt = (key, now())
    return download(in: library, automatic: true)
  }
  @discardableResult func download(in library: URL, automatic: Bool = false) -> Task<Void, Never>? {
    guard !checking, !hasPendingDownload, let release else { return nil }
    automaticAttempt = ("\(library.standardizedFileURL.path):\(release.build)", now())
    downloading = true; failure = nil; downloadFailed = false; fraction = nil; progress = "Downloading…"
    downloadTask = Task {
      defer { downloading = false; fraction = nil }
      do {
        let candidate: CodexPreparedUpdate
        if let prepareUpdate { candidate = try await prepareUpdate(release, library) }
        else {
          guard try await installer.install(allowPrompt: !automatic) else {
            if automatic { throw CodexLauncherError("Choose Download update to allow setup. Updates will then download in the background.") }
            throw CancellationError()
          }
          candidate = try await preparePackage(release, in: library)
        }
        if Task.isCancelled {
          try? FileManager.default.removeItem(at: candidate.directory)
          throw CancellationError()
        }
        prepared = candidate; readyVersion = candidate.release.version
        DownloadCache.removeStale(in: CodexLibraryFiles.support(library).appendingPathComponent("downloads"), keeping: candidate.directory)
        progress = "Ready to install"
      } catch {
        if !(error is CancellationError) && (error as NSError).code != NSURLErrorCancelled { failure = error.localizedDescription; downloadFailed = true; automaticAttempt = ("\(library.standardizedFileURL.path):\(release.build)", now()) }
        progress = ""
      }
    }
    return downloadTask
  }
  func cancelDownload() { downloadTask?.cancel() }
  func discardDownload() {
    guard !downloading, !installing else { return }
    clearPreparedDownload(); failure = nil
  }
  private func clearPreparedDownload() {
    if let prepared { try? FileManager.default.removeItem(at: prepared.directory) }
    prepared = nil; readyVersion = nil
  }
  #if DESIGN_PREVIEW
  func configurePreview(ready: Bool = false, downloading: Bool = false) {
    readyVersion = ready ? "99.0.0" : nil
    self.downloading = downloading
    progress = downloading ? "Downloading…" : ""
    fraction = downloading ? 0.42 : nil
  }
  #endif
  private func preparePackage(_ release: CodexRelease, in library: URL) async throws -> CodexPreparedUpdate {
    // A launcher restart must not waste a verified download. Revalidate both
    // the feed-signed archive and vendor-signed app before reusing local staging.
    if let recovered = await Self.recoverPrepared(release, in: library) { return recovered }
    let temp = CodexLibraryFiles.support(library).appendingPathComponent("downloads/" + UUID().uuidString)
    try CodexLibraryFiles.directory(temp)
    do {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForResource = 600
      let session = URLSession(configuration: configuration, delegate: OfficialOnly { [weak self] value in
        Task { @MainActor in if self?.progress == "Downloading…" { self?.fraction = value } }
      }, delegateQueue: nil)
      defer { session.invalidateAndCancel() }
      let (url, response) = try await session.download(from: release.url)
      guard (response as? HTTPURLResponse)?.statusCode == 200, response.url.map(CodexRelease.allowed) == true
      else { throw CodexLauncherError("The official download could not be confirmed.") }
      let zip = temp.appendingPathComponent("Codex.zip")
      try FileManager.default.moveItem(at: url, to: zip)
      progress = "Verifying…"; fraction = nil
      let app = try await Task.detached {
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        guard data.count == release.size,
          let publicData = Data(base64Encoded: CodexRelease.publicKey),
          let signature = Data(base64Encoded: release.signature),
          try Curve25519.Signing.PublicKey(rawRepresentation: publicData).isValidSignature(signature, for: data)
        else { throw CodexLauncherError("The release signature did not match. Nothing was installed.") }
        let listing = try Command.run("/usr/bin/unzip", ["-Z1", zip.path])
        guard listing.code == 0, listing.text.split(separator: "\n").allSatisfy({ !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") })
        else { throw CodexLauncherError("The download contains unsafe archive paths.") }
        guard try Command.run("/usr/bin/ditto", ["-xk", zip.path, temp.path], timeout: 300).code == 0
        else { throw CodexLauncherError("The download could not be unpacked.") }
        let candidates = try FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil).compactMap(InstalledCodex.read)
        guard candidates.count == 1, let app = candidates.first, app.build == release.build, app.version == release.version
        else { throw CodexLauncherError("The downloaded app’s version could not be confirmed.") }
        try app.verifySignature()
        guard try Command.run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.url.path]).code == 0
        else { throw CodexLauncherError("macOS could not verify this download. Nothing was installed.") }
        return app
      }.value
      try Task.checkCancellation()
      return CodexPreparedUpdate(app: app, release: release, library: library.standardizedFileURL, directory: temp)
    } catch { try? FileManager.default.removeItem(at: temp); throw error }
  }
  private static func recoverPrepared(_ release: CodexRelease, in library: URL) async -> CodexPreparedUpdate? {
    await Task.detached(priority: .utility) {
      let downloads = CodexLibraryFiles.support(library).appendingPathComponent("downloads")
      let folders = (try? FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)) ?? []
      for folder in folders {
        guard let attributes = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), attributes.isDirectory == true, attributes.isSymbolicLink != true,
              let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
              let app = children.compactMap(InstalledCodex.read).first(where: { $0.build == release.build && $0.version == release.version }),
              let data = try? Data(contentsOf: folder.appendingPathComponent("Codex.zip"), options: .mappedIfSafe), data.count == release.size,
              let publicData = Data(base64Encoded: CodexRelease.publicKey), let signature = Data(base64Encoded: release.signature),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicData), key.isValidSignature(signature, for: data),
              (try? app.verifySignature()) != nil,
              (try? Command.run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.url.path]).code) == 0 else { continue }
        return CodexPreparedUpdate(app: app, release: release, library: library.standardizedFileURL, directory: folder)
      }
      return nil
    }.value
  }
  /// Only the explicit Install button calls this method; checks/downloads never do.
  /// `approvals` are running instances the user agreed to close; each is
  /// matched to the destination bundle it runs from.
  func install(in library: URL, targets: [URL]? = nil, owners: [URL: String] = [:], closing: [URL: DesktopUpdateProcess] = [:], approvals: [DesktopUpdateProcess] = [],
               finished: @escaping ParallelInstall.Finished = { _, _ in }) async throws {
    guard !installing, !downloading, let prepared else { throw CodexLauncherError("Download and verify the update before installing.") }
    guard prepared.library.standardizedFileURL == library.standardizedFileURL else { throw CodexLauncherError("This download belongs to a different library. Download it again for the current library.") }
    installing = true; failure = nil; progress = "Installing…"
    defer { installing = false }
    do {
      if let commitUpdate { installed = try await commitUpdate(prepared) }
      else { try await commit(prepared, selectedTargets: targets, owners: owners, closing: closing, approvals: approvals, finished: finished) }
      if targets == nil || (!updateAvailable && unverifiedInstallations.isEmpty) { clearPreparedDownload() }
      progress = "Installed"
    } catch { failure = error.localizedDescription; throw error }
  }
  private func commit(_ prepared: CodexPreparedUpdate, selectedTargets: [URL]?, owners: [URL: String], closing explicit: [URL: DesktopUpdateProcess], approvals: [DesktopUpdateProcess], finished: @escaping ParallelInstall.Finished) async throws {
    let access = try ApplicationsAccess.acquire()
    defer { access.stopAccessingSecurityScopedResource() }
    await refreshAccessibleInstallations(in: prepared.library, force: true)
    refresh(prepared.library)
    guard selectedTargets != nil || unverifiedInstallations.isEmpty else { throw CodexLauncherError("A Codex copy could not be verified. Check the listed paths before installing.") }
    let destination = ManagedApplications.base("codex")
    guard let staged = InstalledCodex.read(prepared.app.url), staged.build == prepared.release.build, staged.version == prepared.release.version else { throw CodexLauncherError("The prepared update changed. Download it again.") }
    var targets = selectedTargets ?? installations.filter { $0.build < prepared.release.build }.map(\.url).filter(ManagedApplications.isTopLevel)
    guard targets.allSatisfy(ManagedApplications.isTopLevel) else { throw CodexLauncherError("Move these apps to Applications before updating them.") }
    if selectedTargets == nil, InstalledCodex.read(destination) == nil { targets.append(destination) }
    let closing = explicit.merging(DesktopUpdateProcess.matching(approvals, targets: targets)) { chosen, _ in chosen }
    // The helper then fully checks the signature of every staged copy.
    guard try await installer.execute(["assess-prepared", staged.url.path, String(prepared.release.build), "codex"]) == "verified" else {
      throw CodexLauncherError("The prepared update could not be verified. Download it again.")
    }
    progress = targets.count == 1 ? "Installing \(targets[0].lastPathComponent)…" : "Installing \(targets.count) copies…"
    let failures = await CodexInstallBatch.run(targets: targets, build: prepared.release.build, read: { await self.readInstallation($0) }, finished: finished) { [closing, installer] target in
      var request = ["install-prepared", staged.url.path, target.path, String(prepared.release.build), "codex", owners[target] ?? ""]
      request += closing[target]?.arguments ?? []
      let result = try await installer.execute(request)
      guard result == "installed" else { throw CodexLauncherError("The installer did not confirm completion.") }
    }
    await refreshAccessibleInstallations(in: prepared.library, force: true)
    refresh(prepared.library)
    if !failures.isEmpty || (selectedTargets == nil && (!unverifiedInstallations.isEmpty || installations.contains(where: { $0.build < prepared.release.build }))) {
      throw CodexLauncherError("Some Codex copies still need updating. Updated copies are ready; retry to finish.\n" + (failures.isEmpty ? "Check the listed copies and continue." : failures.joined(separator: "\n")))
    }
  }
}
