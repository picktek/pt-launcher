import AppKit

@MainActor enum CodexLaunchService {
  static func open(_ profile: CodexProfile, library: URL, app: InstalledCodex) async throws
    -> ProcessIdentity
  {
    if let existing = ProcessIdentity.match(
      profile: profile, library: library, requireSaved: false),
      let start = ProcessIdentity.start(existing.processIdentifier)
    {
      var known = profile
      known.pid = existing.processIdentifier
      known.started = start
      try await focus(known, library: library)
      return .init(pid: existing.processIdentifier, started: start)
    }
    for url in [
      profile.root(in: library), profile.codex(in: library), profile.desktop(in: library),
    ] {
      guard FileManager.default.fileExists(atPath: url.path),
        url.resolvingSymlinksInPath() == url.standardizedFileURL
      else {
        throw CodexLauncherError(
          "This profile folder is missing or linked elsewhere. Reveal its folder and restore it before opening."
        )
      }
    }
    try await Task.detached { try app.verifySignature() }.value
    #if APP_STORE
      try await ProfileLaunchBridge.shared.ensureReady()
      let response = try await ProfileLaunchBridge.shared.execute([
        "launch", app.url.path, profile.desktop(in: library).path, profile.codex(in: library).path,
      ])
      guard let pid = Int32(response.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else {
        throw CodexLauncherError("Codex did not return a valid process. Try Open again.")
      }
      for _ in 0..<100 {
        if let running = NSRunningApplication(processIdentifier: pid),
          running.bundleIdentifier == InstalledCodex.bundleID, !running.isTerminated,
          let started = running.launchDate?.timeIntervalSince1970 {
          return .init(pid: pid, started: started)
        }
        try await Task.sleep(for: .milliseconds(100))
      }
      throw CodexLauncherError("Codex opened, but macOS could not confirm its process. No process was adopted.")
    #else
      let c = NSWorkspace.OpenConfiguration()
      c.createsNewApplicationInstance = true
      c.activates = true
      c.environment = [
        "CODEX_HOME": profile.codex(in: library).path,
        "CODEX_SPARKLE_ENABLED": "false",
        "CODEX_ELECTRON_USER_DATA_PATH": profile.desktop(in: library).path,
      ]
      c.arguments = ["--user-data-dir=" + profile.desktop(in: library).path]
      _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: c)
    for _ in 0..<100 {
      try await Task.sleep(for: .milliseconds(100))
      if let opened = ProcessIdentity.match(
        profile: profile, library: library, requireSaved: false),
        let started = ProcessIdentity.start(opened.processIdentifier)
      {
        return .init(pid: opened.processIdentifier, started: started)
      }
    }
    throw CodexLauncherError(
      "Codex opened, but its profile identity could not be confirmed. No process was adopted. Try Open again."
    )
    #endif
  }
  static func focus(_ profile: CodexProfile, library: URL) async throws {
    guard let target = ProcessIdentity.match(profile: profile, library: library) else {
      throw CodexLauncherError("This profile has closed. Use Open to start it again.")
    }
    #if APP_STORE
      try await ProfileLaunchBridge.shared.ensureReady()
      guard let date = target.launchDate else {
        throw CodexLauncherError("The process start time is unavailable.")
      }
      _ = try await ProfileLaunchBridge.shared.execute([
        "focus", String(target.processIdentifier), String(date.timeIntervalSince1970),
        profile.desktop(in: library).path,
      ])
    #else
      NSApp.yieldActivation(to: target)
      if target.activate(from: .current, options: [.activateAllWindows]) { return }
      // macOS can deny cross-process activation. Re-issue the exact isolated launch contract:
      // Codex forwards this request through that desktop directory's tested single-instance lock.
      // Never fall back to opening a bundle identifier, which could focus the default account.
      guard let url = target.bundleURL, let app = InstalledCodex.read(url) else {
        throw CodexLauncherError("The running Codex app could not be verified.")
      }
      try await Task.detached { try app.verifySignature() }.value
      let request = NSWorkspace.OpenConfiguration()
      request.createsNewApplicationInstance = true
      request.activates = true
      request.environment = [
        "CODEX_HOME": profile.codex(in: library).path,
        "CODEX_SPARKLE_ENABLED": "false",
        "CODEX_ELECTRON_USER_DATA_PATH": profile.desktop(in: library).path,
      ]
      request.arguments = ["--user-data-dir=" + profile.desktop(in: library).path]
      let handoff = try await NSWorkspace.shared.openApplication(
        at: app.url, configuration: request)
      for _ in 0..<60 {
        try await Task.sleep(for: .milliseconds(100))
        if let current = ProcessIdentity.match(profile: profile, library: library),
          current.isActive,
          handoff.processIdentifier == current.processIdentifier || handoff.isTerminated
        {
          return
        }
      }
      throw CodexLauncherError(
        "macOS did not confirm focus for this profile. Its process is unchanged; use its Dock icon."
      )
    #endif
  }
  static func close(_ profile: CodexProfile, library: URL) async throws {
    guard let app = ProcessIdentity.match(profile: profile, library: library) else {
      throw CodexLauncherError("This process no longer matches the profile. Nothing was closed.")
    }
    #if APP_STORE
      try await ProfileLaunchBridge.shared.ensureReady()
      guard let date = app.launchDate else {
        throw CodexLauncherError("The process start time is unavailable.")
      }
      _ = try await ProfileLaunchBridge.shared.execute([
        "quit", String(app.processIdentifier), String(date.timeIntervalSince1970),
        profile.desktop(in: library).path,
      ])
    #else
      guard app.terminate() else {
        throw CodexLauncherError(
          "Codex declined to close. Finish any dialog in that profile and try again.")
      }
    #endif
    for _ in 0..<150 {
      if ProcessIdentity.confirmedExit(pid: app.processIdentifier, started: profile.started) {
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw CodexLauncherError(
      "Codex is still closing. Finish any save or confirmation dialog. Launcher never force-quits a profile."
    )
  }
}
