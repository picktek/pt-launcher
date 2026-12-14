import AppKit
import Foundation

func check(_ value: Bool) { precondition(value) }
@main struct CoreChecks {
  @MainActor static func main() throws {
    for invalid in ["", "../bad", "_codex_launcher", "a/b", "bad\nname", ".hidden", "a:b"] {
      do {
        _ = try CodexLibraryFiles.validName(invalid)
        fatalError("accepted \(invalid)")
      } catch {}
    }
    check(try CodexLibraryFiles.validName(" Personal ") == "Personal")
    precondition(
      ProcessIdentity.arguments(ProcessInfo.processInfo.processIdentifier)?.contains(
        CommandLine.arguments[0]) == true)
    precondition(ProcessIdentity.start(ProcessInfo.processInfo.processIdentifier) != nil)
    let ownPID = ProcessInfo.processInfo.processIdentifier
    let ownStart = ProcessIdentity.start(ownPID)!
    precondition(!ProcessIdentity.confirmedExit(pid: ownPID, started: ownStart))
    precondition(ProcessIdentity.confirmedExit(pid: ownPID, started: ownStart - 10))
    precondition(!ProcessIdentity.confirmedExit(pid: ownPID, started: nil))
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["0.2"]
    try child.run()
    let childStart = ProcessIdentity.start(child.processIdentifier)!
    child.waitUntilExit()
    precondition(ProcessIdentity.confirmedExit(pid: child.processIdentifier, started: childStart))
    let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathComponent("Codex.app")
    try FileManager.default.createDirectory(at: fixture.appendingPathComponent("Contents/MacOS"),
      withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
    let executable = fixture.appendingPathComponent("Contents/MacOS/Codex")
    try Data("fixture".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    for build in [1, 2] {
      let data = try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleIdentifier": InstalledCodex.bundleID, "CFBundleExecutable": "Codex",
        "CFBundleShortVersionString": "1.0", "CFBundleVersion": String(build),
      ], format: .xml, options: 0)
      try data.write(to: fixture.appendingPathComponent("Contents/Info.plist"), options: .atomic)
      precondition(InstalledCodex.read(fixture)?.build == build, "stale metadata after update")
    }
    let release = try CodexRelease.parse(
      Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
    precondition(release.build >= 11645 && release.url.pathExtension == "zip")
    precondition(
      !CodexRelease.allowed(URL(string: "https://evil.example/codex-app-prod/test.zip")!))
    let bad = Data(
      "<rss><channel><item><sparkle:version>99999</sparkle:version></item></channel></rss>".utf8)
    do {
      _ = try CodexRelease.parse(bad)
      fatalError("accepted missing release")
    } catch {}
    print(
      "PASS core: profile names, kernel process identity, OpenAI signature, release parsing and origin validation"
    )
  }
}
