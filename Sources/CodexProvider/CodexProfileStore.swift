import AppKit
import Combine
import SwiftUI

enum CodexProfileSheet: String, Identifiable {
  case add, migrate, settings, updates
  var id: String { rawValue }
}
@MainActor final class CodexProfileStore: ObservableObject {
  @Published var profiles: [CodexProfile] = []
  @Published var library: URL
  @Published var sheet: CodexProfileSheet?
  @Published var busy = false
  @Published var progress = ""
  @Published var error: String?
  @Published var notice: String?
  @Published var running = Set<UUID>()
  @Published var accountStates: [UUID: String] = [:]
  @Published var usage: [UUID: ProfileUsageState] = [:]
  @Published var usageRefreshing = Set<UUID>()
  let desktop = CodexDesktop()
  let actions = ProfileActionQueue()
  private var actionChanges: AnyCancellable?
  private var timer: Timer?
  private var subscription: AnyCancellable?
  private var scoped: URL?
  private var readable = true
  private var reading = Set<UUID>()
  private var accountCheckedAt: [UUID: Date] = [:]
  private var usageCheckedAt: [UUID: Date] = [:]
  var fixture = false
  private var lastRecovery: Date?
  func recoverRunningProfiles() async {
    guard !fixture, readable, !busy, !actions.busy, Date().timeIntervalSince(lastRecovery ?? .distantPast) >= 60 else { return }
    lastRecovery = Date()
    guard (try? await ProfileLaunchBridge.shared.prepareForBackgroundRead()) == true else { return }
    let requestedLibrary = library
    for profile in profiles where ProcessIdentity.match(profile: profile, library: library) == nil {
      guard !Task.isCancelled, !busy, !actions.busy, library == requestedLibrary else { return }
      guard let response = try? await ProfileLaunchBridge.shared.execute(["status", profile.desktop(in: library).resolvingSymlinksInPath().standardizedFileURL.path]),
            library == requestedLibrary,
            let app = DesktopAppDiscovery.runningApplication(response, bundleID: InstalledCodex.bundleID),
            let launched = app.launchDate,
            let i = profiles.firstIndex(where: { $0.id == profile.id && $0.folder == profile.folder }) else { continue }
      profiles[i].pid = app.processIdentifier
      profiles[i].started = launched.timeIntervalSince1970
      profiles[i].launchedAppBuild = app.bundleURL.flatMap { InstalledCodex.buildAtLaunch($0, launched: launched) }
      profiles[i].launchedAppVersion = profiles[i].launchedAppBuild.flatMap { _ in app.bundleURL.flatMap(InstalledCodex.read)?.version }
      do { try save() } catch { self.error = error.localizedDescription }
    }
    refresh()
  }
  func runningBuild(_ profile: CodexProfile) -> Int? {
    guard let app = ProcessIdentity.match(profile: profile, library: library), let launched = app.launchDate else { return nil }
    return profile.launchedAppBuild ?? app.bundleURL.flatMap { InstalledCodex.buildAtLaunch($0, launched: launched) }
  }
  func needsReopen(_ profile: CodexProfile) -> Bool {
    guard let running = runningBuild(profile), let installed = installedApp(for: profile) else { return false }
    return running < installed.build
  }
  private var apps: ManagedProviderApps {
    ManagedProviderApps(provider: "codex", appName: "Codex", bundleIdentifier: InstalledCodex.bundleID,
                        legacyApplications: CodexLibraryFiles.support(library).appendingPathComponent("Applications"))
  }
  func appURL(for profile: CodexProfile) -> URL { apps.appURL(id: profile.id, fileName: profile.appFileName) }
  private func legacyAppURL(for profile: CodexProfile) -> URL { apps.legacyApp(profile.id) }
  var hasLibraryApps: Bool {
    #if DESIGN_PREVIEW
    if fixture { return previewLibraryApps }
    #endif
    return apps.hasLibraryApps(profiles.map(\.id))
  }
  private func migrateLibraryApps(skippingRunning: Bool = false) async throws {
    try await apps.migrateLibraryApps(profiles.map { ($0.id, $0.name) }, skippingRunning: skippingRunning, progress: { progress = $0 }) { id in
      if let profile = profiles.first(where: { $0.id == id }) { _ = try await prepareApp(for: profile) }
    }
  }
  func moveAppsToApplications() {
    guard ensureLibraryAccess() else { return }
    perform {
      try await self.migrateLibraryApps()
      self.notice = "Codex apps are in Applications. Your profile data stayed in its library."
    }
  }
  private func prepareApp(for profile: CodexProfile, allowMissing: Bool = false) async throws -> URL {
    guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { throw CancellationError() }
    let others = profiles.filter { $0.id != profile.id }.map(\.appFileName)
    if let fileName = try apps.newFileName(id: profile.id, name: profiles[index].name, saved: profiles[index].appFileName, others: others) {
      let before = profiles[index]
      profiles[index].appFileName = fileName
      do { try save() } catch { profiles[index] = before; throw error }
    }
    return try await apps.prepare(id: profile.id, fileName: profiles[index].appFileName, installed: desktop.installed?.url, allowMissing: allowMissing)
  }
  func installedApp(for profile: CodexProfile) -> InstalledCodex? {
    let target = appURL(for: profile)
    if FileManager.default.fileExists(atPath: target.path) { return InstalledCodex.read(target) }
    if let legacy = InstalledCodex.read(legacyAppURL(for: profile)) { return legacy }
    return ProcessIdentity.match(profile: profile, library: library)?.bundleURL.flatMap(InstalledCodex.read) ?? desktop.installed
  }
  func updateApproval(_ id: UUID) -> DesktopUpdateProcess? {
    profiles.first(where: { $0.id == id }).flatMap { ProcessIdentity.match(profile: $0, library: library) }.flatMap(DesktopUpdateProcess.init)
  }
  /// Updates the selected profiles in one batch. `approvals` are the running
  /// processes captured at the click; those profiles reopen when they are done.
  func updateProfiles(_ ids: [UUID], closing approvals: [UUID: DesktopUpdateProcess], status: @escaping (UUID, String) -> Void) async {
    func fail(_ error: Error) { for id in ids { status(id, ProfileUpdateBatch.message(error)) } }
    guard !busy, !actions.busy, !desktop.installing, ensureLibraryAccess() else {
      return fail(CodexLauncherError("Codex profiles are busy or their library is unavailable."))
    }
    guard desktop.readyToInstall else { return fail(CodexLauncherError("Download the update before installing.")) }
    busy = true
    defer { busy = false; refresh() }
    do {
      let access = try ApplicationsAccess.acquire()
      defer { access.stopAccessingSecurityScopedResource() }
      progress = "Preparing Codex update…"
      var items: [ProfileUpdateBatch.Item] = []
      for id in ids {
        do {
          guard let profile = profiles.first(where: { $0.id == id }) else { throw CodexLauncherError("This profile is no longer in the library.") }
          items.append(.init(id: id, target: try await prepareApp(for: profile, allowMissing: true), closing: approvals[id]))
        } catch { status(id, ProfileUpdateBatch.message(error)) }
      }
      let owners = Dictionary(items.map { ($0.target, ManagedApplications.owner($0.id)) }, uniquingKeysWith: { first, _ in first })
      let closing = Dictionary(items.compactMap { item in item.closing.map { (item.target, $0) } }, uniquingKeysWith: { first, _ in first })
      await ProfileUpdateBatch.run(items, appName: "Codex", status: status) { [self] finished in
        try await desktop.install(in: library, targets: items.map(\.target), owners: owners, closing: closing, finished: finished)
      } reopen: { [self] item, updated in
        guard let profile = profiles.first(where: { $0.id == item.id }) else { return }
        if updated, ManagedApplications.exists(legacyAppURL(for: profile)) { _ = try await prepareApp(for: profile) }
        if item.closing != nil { try await openNow(item.id) }
      }
    } catch { fail(error) }
  }
  func runtimeDetail(_ profile: CodexProfile) -> String? {
    guard running.contains(profile.id) else { return nil }
    guard let build = runningBuild(profile) else { return "Desktop version unknown · reopen to check" }
    let opened = profile.started.map { " · opened " + Date(timeIntervalSince1970: $0).formatted(.dateTime.month().day()) } ?? ""
    return "Desktop build \(build)\(opened)"
  }
  var desktopHomeStatus: String {
    guard desktop.isCurrent else { return desktop.status }
    if profiles.contains(where: needsReopen) { return "Reopen for update" }
    if profiles.contains(where: { running.contains($0.id) && runningBuild($0) == nil }) { return "Running version unknown" }
    return desktop.status
  }
  var displayLocation: String {
    library == CodexLibraryFiles.defaultRoot.resolvingSymlinksInPath()
      ? "~/Developer/_pt_launcher"
      : library.path.replacingOccurrences(of: CodexLibraryFiles.home.path + "/", with: "~/")
  }
  #if DESIGN_PREVIEW
  var previewLibraryApps = false
  init(previewProfiles: [CodexProfile], runningIDs: Set<UUID> = []) {
    library = CodexLibraryFiles.defaultRoot
    profiles = previewProfiles; running = runningIDs; fixture = true
    actionChanges = actions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
  }
  #endif
  init() {
    library = CodexLibraryFiles.defaultRoot
    if let override = ProcessInfo.processInfo.environment["CODEX_LAUNCHER_TEST_LIBRARY"] {
      library = URL(fileURLWithPath: override)
    } else if let data = UserDefaults.standard.data(forKey: "libraryBookmark") {
      var stale = false
      if let url = try? URL(
        resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil,
        bookmarkDataIsStale: &stale)
      {
        library = url
        if url.startAccessingSecurityScopedResource() { scoped = url }
      }
    }
    library = library.resolvingSymlinksInPath()
    load()
    desktop.refresh(library)
    actionChanges = actions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    subscription = desktop.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    refresh()
    timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
  }
  private func load() {
    #if APP_STORE
      guard scoped != nil else {
        profiles = []
        readable = false
        return
      }
    #endif
    do {
      if FileManager.default.fileExists(atPath: CodexLibraryFiles.registry(library).path) {
        let value = try JSONDecoder().decode(
          [CodexProfile].self, from: Data(contentsOf: CodexLibraryFiles.registry(library)))
        try CodexLibraryFiles.validate(value, root: library)
        profiles = value
      } else {
        profiles = []
      }
      readable = true
    } catch {
      readable = false
      self.error =
        "The profile registry could not be read. It has been preserved. \(error.localizedDescription)"
    }
  }
  func save() throws {
    guard readable else {
      throw CodexLauncherError(
        "Repair or reconnect this library before changing it. The existing registry has been preserved."
      )
    }
    try CodexLibraryFiles.directory(library)
    try CodexLibraryFiles.save(profiles, root: library)
  }
  func refresh() {
    guard !fixture else { return }
    var changed = false
    var ids = Set<UUID>()
    for i in profiles.indices {
      if let app = ProcessIdentity.match(
        profile: profiles[i], library: library, requireSaved: false),
        let start = ProcessIdentity.start(app.processIdentifier)
      {
        ids.insert(profiles[i].id)
        if profiles[i].pid != app.processIdentifier || profiles[i].started != start {
          profiles[i].pid = app.processIdentifier
          profiles[i].started = start
          profiles[i].launchedAppBuild = app.bundleURL.flatMap { InstalledCodex.buildAtLaunch($0, launched: Date(timeIntervalSince1970: start)) }
          profiles[i].launchedAppVersion = profiles[i].launchedAppBuild.flatMap { _ in app.bundleURL.flatMap(InstalledCodex.read)?.version }
          changed = true
        }
      }
    }
    if ids != running { running = ids }
    if changed { do { try save() } catch { self.error = error.localizedDescription } }
  }
  func chooseLibrary() {
    guard !busy, !actions.busy, running.isEmpty, !desktop.hasPendingDownload else {
      error =
        "Close your managed profiles and finish or discard pending downloads before switching libraries. Their files stay where they are."
      return
    }
    let panel = NSOpenPanel()
    panel.title = "Choose PT Launcher Library"
    panel.message =
      "Profile folders live directly inside this folder. Switching opens another library; your current library stays intact."
    panel.prompt = "Use Library"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.directoryURL = library
    guard panel.runModal() == .OK, let url = panel.url else { return }
    defer { url.stopAccessingSecurityScopedResource() }
    do { try connectLibrary(url) } catch { self.error = error.localizedDescription }
  }
  static func validateLibrary(_ root: URL) throws -> [CodexProfile] {
    guard FileManager.default.fileExists(atPath: CodexLibraryFiles.registry(root).path) else { return [] }
    let profiles = try JSONDecoder().decode([CodexProfile].self, from: Data(contentsOf: CodexLibraryFiles.registry(root)))
    try CodexLibraryFiles.validate(profiles, root: root)
    return profiles
  }
  func connectLibrary(_ url: URL) throws {
    guard !busy, !actions.busy, running.isEmpty, !desktop.hasPendingDownload else { throw CodexLauncherError("Close managed profiles and finish downloads before switching libraries. All files stay in place.") }
    let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    var stale = false
    let retained = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
    guard retained.startAccessingSecurityScopedResource() else { throw CodexLauncherError("Allow access to this library again.") }
    do {
      let values = try Self.validateLibrary(retained)
      try CodexLibraryFiles.directory(retained)
      scoped?.stopAccessingSecurityScopedResource()
      scoped = retained; library = retained.resolvingSymlinksInPath(); profiles = values; readable = true
      usage = [:]; usageCheckedAt = [:]; accountCheckedAt = [:]; accountStates = [:]
      UserDefaults.standard.set(bookmark, forKey: "libraryBookmark")
      desktop.refresh(library); refresh()
    } catch { retained.stopAccessingSecurityScopedResource(); throw error }
  }

  func remove(_ id: UUID) {
    guard !busy, !actions.contains(id) else { return }
    let before = profiles
    profiles.removeAll { $0.id == id }
    do { try save(); notice = "Removed from the list. Its files remain in your library." }
    catch { profiles = before; self.error = error.localizedDescription }
  }
  func perform(_ operation: @escaping () async throws -> Void) {
    guard !busy, !actions.busy, !desktop.installing else { return }
    busy = true
    error = nil
    Task {
      defer {
        busy = false
        refresh()
      }
      do { try await operation() } catch is CancellationError {} catch {
        self.error = error.localizedDescription
      }
    }
  }
  func create(name: String) {
    guard ensureLibraryAccess() else { return }
    perform {
      let name = try CodexLibraryFiles.validName(name)
      let folder = self.library.appendingPathComponent(name)
      guard !FileManager.default.fileExists(atPath: folder.path),
        !self.profiles.contains(where: { $0.folder.caseInsensitiveCompare(name) == .orderedSame })
      else {
        throw CodexLauncherError("A profile folder named \(name) already exists. Choose another name.")
      }
      guard self.readable else { throw CodexLauncherError("The library registry needs repair.") }
      self.progress = "Preparing \(name)…"
      try CodexLibraryFiles.directory(self.library)
      let p = CodexProfile(name: name, folder: name)
      try CodexLibraryFiles.directory(p.codex(in: self.library))
      try CodexLibraryFiles.directory(p.desktop(in: self.library))
      try CodexLibraryFiles.write(
        Data("cli_auth_credentials_store = \"file\"\n".utf8),
        to: p.codex(in: self.library).appendingPathComponent("config.toml"))
      let old = self.profiles
      self.profiles.append(p)
      do { try self.save() } catch {
        self.profiles = old
        throw error
      }
      self.sheet = nil
      self.notice = "\(name) is ready. Sign in inside its Codex window."
      if self.desktop.installed != nil {
        try await self.openNow(p.id)
      } else {
        self.sheet = .updates
      }
    }
  }
  func open(_ id: UUID) {
    guard !busy, !desktop.installing else { return }
    actions.enqueue(id, message: "Opening…") { [self] in
      defer { refresh() }
      try await openNow(id)
    }
  }
  private func openNow(_ id: UUID) async throws {
    desktop.refresh(library)
    guard let profile = profiles.first(where: { $0.id == id }) else {
      throw CodexLauncherError("Install the official Codex app first.")
    }
    if let existing = ProcessIdentity.match(profile: profile, library: library, requireSaved: false), let date = existing.launchDate {
      var known = profile; known.pid = existing.processIdentifier; known.started = date.timeIntervalSince1970
      try await CodexLaunchService.focus(known, library: library)
      if let index = profiles.firstIndex(where: { $0.id == id }) {
        if profiles[index].pid != known.pid || profiles[index].started != known.started {
          profiles[index].launchedAppBuild = existing.bundleURL.flatMap { InstalledCodex.buildAtLaunch($0, launched: date) }
          profiles[index].launchedAppVersion = profiles[index].launchedAppBuild.flatMap { _ in existing.bundleURL.flatMap(InstalledCodex.read)?.version }
        }
        profiles[index].pid = known.pid; profiles[index].started = known.started; profiles[index].lastOpened = Date()
        try save()
        refresh()
      }
      return
    }
    let target = try await prepareApp(for: profile)
    guard let app = InstalledCodex.read(target) else { throw CodexLauncherError("This profile’s Codex app could not be verified. Update it before opening.") }
    progress = "Opening \(profile.name)…"
    let launchStarted = Date().timeIntervalSince1970
    let identity = try await CodexLaunchService.open(profile, library: library, app: app)
    guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
    let runningApp = NSRunningApplication(processIdentifier: identity.pid)
    if identity.started >= launchStarted, runningApp?.bundleURL?.resolvingSymlinksInPath() == app.url.resolvingSymlinksInPath() {
      profiles[i].launchedAppBuild = app.build
      profiles[i].launchedAppVersion = app.version
    } else if profiles[i].pid != identity.pid || profiles[i].started != identity.started || profiles[i].launchedAppBuild == nil {
      profiles[i].launchedAppBuild = runningApp?.bundleURL.flatMap { InstalledCodex.buildAtLaunch($0, launched: Date(timeIntervalSince1970: identity.started)) }
      profiles[i].launchedAppVersion = profiles[i].launchedAppBuild.flatMap { _ in runningApp?.bundleURL.flatMap(InstalledCodex.read)?.version }
    }
    profiles[i].pid = identity.pid
    profiles[i].started = identity.started
    profiles[i].lastOpened = Date()
    try save()
    refresh()
    // Account checks continue after the launch action is complete.
    Task { await refreshAccount(id, includeUsage: true) }
  }
  func focus(_ id: UUID) {
    guard !busy, !desktop.installing else { return }
    actions.enqueue(id, message: "Focusing…") {
      defer { self.refresh() }
      guard let p = self.profiles.first(where: { $0.id == id }) else { return }
      self.progress = "Focusing \(p.name)…"
      try await CodexLaunchService.focus(p, library: self.library)
    }
  }
  func close(_ id: UUID) {
    guard !busy, !desktop.installing else { return }
    actions.enqueue(id, message: "Closing…") {
      defer { self.refresh() }
      guard let p = self.profiles.first(where: { $0.id == id }) else { return }
      self.progress = "Closing \(p.name)…"
      try await CodexLaunchService.close(p, library: self.library)
    }
  }
  func reveal(_ profile: CodexProfile) {
    NSWorkspace.shared.activateFileViewerSelecting([profile.root(in: library)])
  }
  func rename(_ id: UUID, to name: String) {
    guard !busy, !actions.contains(id) else { return }
    do {
      let value = try CodexLibraryFiles.validName(name)
      guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
      let old = profiles[i]
      profiles[i].name = value
      do { try save() } catch {
        profiles[i] = old
        throw error
      }
    } catch { self.error = error.localizedDescription }
  }
  func refreshAccount(_ id: UUID, includeUsage: Bool = false) async {
    guard !reading.contains(id), let p = profiles.first(where: { $0.id == id }),
      let app = desktop.installed
    else { return }
    let requestedLibrary = library
    accountCheckedAt[id] = Date()
    reading.insert(id)
    if includeUsage { usageCheckedAt[id] = Date(); usageRefreshing.insert(id) }
    defer { reading.remove(id); usageRefreshing.remove(id) }
    do {
      let account: AccountReader.Account?
      var reading: ProfileUsageState?
      if includeUsage {
        (account, reading) = try await AccountReader.readUsage(cli: app.cli, home: p.codex(in: requestedLibrary))
      } else {
        account = try await AccountReader.read(cli: app.cli, home: p.codex(in: requestedLibrary))
      }
      guard library == requestedLibrary, let i = profiles.firstIndex(where: { $0.id == id }), profiles[i].folder == p.folder else { return }
      let changed = profiles[i].email != account?.email || profiles[i].suggestedName != account?.suggestedName
      if changed || account == nil {
        usage[id] = .unavailable(account == nil ? "Sign in inside Codex to see usage" : "Waiting for a new account reading")
        if !includeUsage { usageCheckedAt.removeValue(forKey: id) }
      }
      if let reading { usage[id] = reading }
      profiles[i].email = account?.email
      profiles[i].suggestedName = account?.suggestedName
      accountStates[id] =
        account == nil ? "Sign in inside Codex" : account?.email ?? "Connected · \(account!.kind)"
      if changed { try save() }
    } catch {
      guard library == requestedLibrary, profiles.contains(where: { $0.id == id && $0.folder == p.folder }) else { return }
      accountStates[id] = "Account check unavailable"
      // Identity could not be confirmed, so don't leave a previous login's quota visible.
      usage[id] = .unavailable("Usage check unavailable · try again later")
    }
  }
  func refreshUsage(_ id: UUID) async {
    guard !fixture, !busy, readable, !reading.contains(id),
          Date().timeIntervalSince(usageCheckedAt[id] ?? .distantPast) >= 15 else { return }
    guard desktop.installed != nil else { usage[id] = .unavailable("Install Codex to check usage"); return }
    #if APP_STORE
      guard (try? await ProfileLaunchBridge.shared.prepareForBackgroundRead()) == true else {
        usage[id] = .unavailable("Open this profile once to enable usage checks")
        return
      }
    #endif
    await refreshAccount(id, includeUsage: true)
  }
  private func usageNeedsRefresh(_ id: UUID) -> Bool {
    UsageRefreshPolicy.isDue(usage[id], lastAttempt: usageCheckedAt[id])
  }
  func refreshAccountsIfNeeded() async {
    guard !fixture, !busy, readable, desktop.installed != nil else { return }
    let due = profiles.map(\.id).filter {
      !reading.contains($0) && (Date().timeIntervalSince(accountCheckedAt[$0] ?? .distantPast) >= 60 || usageNeedsRefresh($0))
    }
    guard !due.isEmpty else { return }
    #if APP_STORE
      // Background metadata refresh must never open a setup permission dialog.
      guard (try? await ProfileLaunchBridge.shared.prepareForBackgroundRead()) == true else { return }
    #endif
    for id in due {
      guard !Task.isCancelled, !busy else { return }
      await refreshAccount(id, includeUsage: usageNeedsRefresh(id))
    }
  }
  func migrate(name: String) {
    guard !busy else { return }
    guard ensureLibraryAccess() else { return }
    let panel = NSOpenPanel()
    panel.title = "Allow Access to Your Codex Data"
    panel.message =
      "Choose your existing Codex home. Launcher copies saved conversations and settings, snapshots databases, and preserves every original. Desktop browser storage starts fresh."
    panel.prompt = "Copy This Codex"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.showsHiddenFiles = true
    panel.directoryURL = CodexLibraryFiles.home.appendingPathComponent(".codex")
    guard panel.runModal() == .OK, let source = panel.url else { return }
    var gitScopes: [URL] = []
    #if APP_STORE
      do {
        for root in try CodexProfileMigration.externalGitMetadata(in: source) {
          let access = NSOpenPanel()
          access.title = "Allow Worktree Metadata Access"
          access.message =
            "This Codex worktree references Git metadata outside its home folder. Allow access to the selected .git folder so Launcher can create an independent copy. Originals are retained."
          access.prompt = "Allow Git Copy"
          access.canChooseFiles = false
          access.canChooseDirectories = true
          access.showsHiddenFiles = true
          access.directoryURL = root
          guard access.runModal() == .OK, let selected = access.url else {
            throw CancellationError()
          }
          guard
            selected.standardizedFileURL.resolvingSymlinksInPath().path
              == root.resolvingSymlinksInPath().path
          else {
            selected.stopAccessingSecurityScopedResource()
            throw CodexLauncherError(
              "Choose the Git folder shown in the dialog. No migration was started.")
          }
          gitScopes.append(selected)
        }
      } catch {
        source.stopAccessingSecurityScopedResource()
        gitScopes.forEach { $0.stopAccessingSecurityScopedResource() }
        if !(error is CancellationError) { self.error = error.localizedDescription }
        return
      }
    #endif
    perform {
      defer {
        source.stopAccessingSecurityScopedResource()
        gitScopes.forEach { $0.stopAccessingSecurityScopedResource() }
      }
      let name = try CodexLibraryFiles.validName(name)
      guard self.readable else { throw CodexLauncherError("The library registry needs repair.") }
      try CodexLibraryFiles.directory(self.library)
      let root = self.library
      var folderName = name
      var suffix = 2
      while FileManager.default.fileExists(atPath: root.appendingPathComponent(folderName).path) {
        folderName = "\(name)-\(suffix)"; suffix += 1
      }
      let destination = root.appendingPathComponent(folderName)
      let result = try await Task.detached(priority: .userInitiated) {
        try CodexProfileMigration.migrate(
          source: source, destination: destination, support: CodexLibraryFiles.support(root)
        ) { message in Task { @MainActor in self.progress = message } }
      }.value
      var p = CodexProfile(name: name, folder: folderName)
      p.migrated = true
      self.profiles.append(p)
      try self.save()
      self.sheet = nil
      let conversations = result.receipt.threadCount == 1 ? "conversation" : "conversations"
      self.notice =
        "Copied \(result.receipt.threadCount) saved \(conversations). Originals are intact. Open this profile to continue; later changes won’t sync."
      await self.refreshAccount(p.id)
      if name == "My Codex", let copied = self.profiles.first(where: { $0.id == p.id }),
        let suggestion = copied.suggestedName ?? copied.email,
        let accepted = try? CodexLibraryFiles.validName(suggestion) {
        self.rename(p.id, to: accepted)
      }
    }
  }
  func downloadCodexAutomatically() {
    guard !fixture, !busy else { return }
    #if APP_STORE
    guard scoped != nil else { return }
    #endif
    desktop.downloadAutomatically(in: library)
  }
  func downloadCodex() {
    guard ensureLibraryAccess() else { return }
    Task {
      if desktop.release == nil { await desktop.check(force: true) }
      desktop.download(in: library)
    }
  }
  func installCodex(allowClosing: Bool = false) {
    guard !busy, !actions.busy, !desktop.installing, ensureLibraryAccess() else { return }
    // Capture approvals at the click: an app opened later is never closed.
    let approvals = allowClosing ? DesktopUpdateProcess.running(InstalledCodex.bundleID) : []
    perform { [self] in
      let access = try ApplicationsAccess.acquire()
      defer { access.stopAccessingSecurityScopedResource() }
      if hasLibraryApps { try await migrateLibraryApps(skippingRunning: true) }
      progress = "Preparing Codex update…"
      try await desktop.install(in: library, approvals: approvals)
    }
  }
  private func ensureLibraryAccess() -> Bool {
    #if APP_STORE
      if scoped == nil, let shared = UserDefaults.standard.data(forKey: "profilesRootBookmark") {
        do {
          var stale = false
          let url = try URL(resolvingBookmarkData: shared, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
          guard url.startAccessingSecurityScopedResource() else { throw CodexLauncherError("Allow access to your library again.") }
          defer { url.stopAccessingSecurityScopedResource() }
          try connectLibrary(url)
        } catch { self.error = error.localizedDescription; return false }
      }
      if scoped == nil, !FileManager.default.fileExists(atPath: library.path) {
        let desired = library
        var parent = desired
        while !FileManager.default.fileExists(atPath: parent.path), parent.path != "/" { parent.deleteLastPathComponent() }
        let panel = NSOpenPanel()
        panel.title = "Allow Your Launcher Folder"
        panel.message = "Allow access here and we’ll create \(displayLocation) for you."
        panel.prompt = "Allow"; panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.directoryURL = parent
        guard panel.runModal() == .OK, let selected = panel.url else { return false }
        defer { selected.stopAccessingSecurityScopedResource() }
        let base = selected.resolvingSymlinksInPath().path, target = desired.resolvingSymlinksInPath().path
        guard target == base || target.hasPrefix(base + "/") else {
          error = "Choose the folder shown to create the default location, or use Change to choose another library."
          return false
        }
        do { try CodexLibraryFiles.directory(desired); try connectLibrary(desired) }
        catch { self.error = error.localizedDescription; return false }
      }
      if scoped == nil { chooseLibrary() }
      return scoped != nil
    #else
      return true
    #endif
  }
  deinit {
    timer?.invalidate()
    scoped?.stopAccessingSecurityScopedResource()
  }
}
