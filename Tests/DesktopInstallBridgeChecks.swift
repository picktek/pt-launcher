import AppKit
import Darwin

func invoke(_ script: NSAppleScript, _ arguments: [String]) -> (String?, NSDictionary?) {
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    let list = NSAppleEventDescriptor.list()
    for (i, value) in arguments.enumerated() { list.insert(.init(string: value), at: i + 1) }
    event.setParam(list, forKeyword: AEKeyword(keyDirectObject))
    var error: NSDictionary?
    let result = script.executeAppleEvent(event, error: &error)
    return (result.stringValue, error)
}
var loadError: NSDictionary?
let script = NSAppleScript(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]), error: &loadError)!
precondition(invoke(script, ["check"]).0 == "claude-launcher-bridge-1")
let hash = String(repeating: "0", count: 64)
for arguments in [["unknown", "/tmp/Claude.dmg", "2.0.0", hash], ["install"], ["inspect", "relative.dmg", "2.0.0", hash], ["inspect", "/tmp/Claude.dmg", "2.0.0", "bad"], ["inspect", "/tmp/Claude.dmg", "../../bad", hash]] {
    precondition(invoke(script, arguments).1 != nil)
}
print("PASS: installation helper rejects invalid operations, paths, versions, and checksums")
for arguments in [["metadata"], ["metadata", "relative.app", "codex"], ["metadata", "/tmp/a.app", "unknown"], ["install-codex", "/tmp/a.app", "not-a-build", "/tmp/b.app"]] {
    precondition(invoke(script, arguments).1 != nil)
}

// Exercise the production filesystem transaction with explicit test doubles for
// signature assessment and running applications. No real app or profile is used.
let production = try String(contentsOfFile: "Resources/DesktopInstallBridge.applescript", encoding: .utf8)
let handlers = String(production[production.range(of: "on makeFolder(")!.lowerBound...])
let verification = handlers.range(of: "on verifyApp(")!.lowerBound..<handlers.range(of: "end verifyApp")!.upperBound
let stub = """
on verifyApp(appPath, expectedVersion)
    set {value, readError} to current application's NSString's stringWithContentsOfFile:(appPath & "/version.txt") encoding:(current application's NSUTF8StringEncoding) |error|:(reference)
    if value is missing value then error "Unrecognized fixture"
    set actualVersion to value as text
    if expectedVersion is not "" then
        if actualVersion is not expectedVersion then error "Fixture version mismatch"
    end if
    if rejectCommit and expectedVersion is requestedVersion and appPath is simulatedTarget then error "Injected verification failure after commit"
    if appPath contains "/.ClaudeLauncher-stage-" then set verifiedStage to true
    return actualVersion
end verifyApp
"""
var testHandlers = handlers.replacingCharacters(in: verification, with: stub)
let codexVerification = testHandlers.range(of: "on verifyCodex(")!.lowerBound..<testHandlers.range(of: "end verifyCodex")!.upperBound
testHandlers.replaceSubrange(codexVerification, with: "on verifyCodex(appPath, expectedBuild)\nreturn my verifyApp(appPath, expectedBuild)\nend verifyCodex")
let runningCheck = testHandlers.range(of: "on runningAppPaths(")!.lowerBound..<testHandlers.range(of: "end runningAppPaths")!.upperBound
testHandlers.replaceSubrange(runningCheck, with: "on runningAppPaths(provider)\nif simulatedRunning then return {simulatedPath}\nreturn {\"/fixture/unrelated/Other.app\"}\nend runningAppPaths")
// The transaction runs in a temporary Applications fixture. Production entry
// points below are separately checked against the real /Applications boundary.
let targetCheck = testHandlers.range(of: "on validateInstallationTarget(")!.lowerBound..<testHandlers.range(of: "end validateInstallationTarget")!.upperBound
testHandlers.replaceSubrange(targetCheck, with: """
on validateInstallationTarget(target)
    my validateTarget(target)
    set parentPath to ((current application's NSURL's fileURLWithPath:target)'s URLByDeletingLastPathComponent()'s |path|()) as text
    if parentPath does not end with "/Applications" or parentPath does not contain "/ClaudeInstallFixture-" then error "Fixture boundary violated"
end validateInstallationTarget
""")
let versionReader = testHandlers.range(of: "on installationVersion(")!.lowerBound..<testHandlers.range(of: "end installationVersion")!.upperBound
testHandlers.replaceSubrange(versionReader, with: """
on installationVersion(appPath, provider)
    return my verifyApp(appPath, "")
end installationVersion
""")
// Copy and post-install checks route through the fixture verifier so staging
// order and post-commit rollback stay observable.
let copyCheck = testHandlers.range(of: "on verifyCopy(")!.lowerBound..<testHandlers.range(of: "end verifyCopy")!.upperBound
testHandlers.replaceSubrange(copyCheck, with: "on verifyCopy(appPath, expectedVersion, provider)\nmy verifyApp(appPath, expectedVersion)\nend verifyCopy")
let onceCheck = testHandlers.range(of: "on verifyOnce(")!.lowerBound..<testHandlers.range(of: "end verifyOnce")!.upperBound
testHandlers.replaceSubrange(onceCheck, with: "on verifyOnce(appPath, expectedVersion, provider)\nmy verifyCopy(appPath, expectedVersion, provider)\nend verifyOnce")
let installedCheck = testHandlers.range(of: "on confirmInstalled(")!.lowerBound..<testHandlers.range(of: "end confirmInstalled")!.upperBound
testHandlers.replaceSubrange(installedCheck, with: "on confirmInstalled(appPath, expectedVersion, provider)\nmy verifyApp(appPath, expectedVersion)\nend confirmInstalled")
let approvedClose = testHandlers.range(of: "on closeApprovedApp(")!.lowerBound..<testHandlers.range(of: "end closeApprovedApp")!.upperBound
testHandlers.replaceSubrange(approvedClose, with: """
on closeApprovedApp(closeRequest, provider, target, profileOwner)
    if (count of closeRequest) is 0 then return
    if not verifiedStage then error "A process was closed before staging and verification"
    if not (current application's NSFileManager's defaultManager()'s fileExistsAtPath:target) as boolean then error "Old app disappeared before close"
    set closeCount to closeCount + 1
    if simulateSelfUpdate then
        (current application's NSString's stringWithString:"999.0.0")'s writeToFile:(target & "/version.txt") atomically:true encoding:(current application's NSUTF8StringEncoding) |error|:(missing value)
    end if
    set simulatedRunning to false
end closeApprovedApp
""")
let fixtureSource = """
use framework "Foundation"
use framework "AppKit"
use scripting additions
property simulateSelfUpdate : false
property verifiedStage : false
property closeCount : 0
property rejectCommit : false
property simulatedRunning : false
property simulatedPath : ""
property simulatedTarget : ""
property requestedVersion : ""
on run inputs
    set simulateSelfUpdate to (item 3 of inputs) is "approved-self-update"
    set verifiedStage to false
    set closeCount to 0
    set rejectCommit to (item 3 of inputs) is "commit-failure" or (item 3 of inputs) is "migration-failure"
    set requestedVersion to item 5 of inputs
    set simulatedTarget to item 2 of inputs
    set simulatedRunning to (item 3 of inputs) is "running" or (item 3 of inputs) is "migration-running"
    set simulatedPath to item 2 of inputs
    set profileOwner to ""
    if (count of inputs) > 5 then set profileOwner to item 6 of inputs
    if (item 3 of inputs) starts with "migration-" then
        set simulatedPath to item 1 of inputs
        my migrateProviderApp(item 1 of inputs, item 2 of inputs, item 4 of inputs, profileOwner)
    else if (item 3 of inputs) starts with "approved" then
        set simulatedRunning to true
        my replaceProviderApp(item 1 of inputs, item 2 of inputs, item 5 of inputs, "fixture", item 4 of inputs, profileOwner, {"approved"})
        if closeCount is not 1 then error "Expected one authorized close"
    else
        my installProviderApp(item 1 of inputs, item 2 of inputs, item 5 of inputs, "fixture", item 4 of inputs, profileOwner)
    end if
    return "installed"
end run

""" + testHandlers
let fixture = NSAppleScript(source: fixtureSource)!
var compileError: NSDictionary?
precondition(fixture.compileAndReturnError(&compileError), "\(String(describing: compileError))")
let root = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeInstallFixture-\(UUID().uuidString)").resolvingSymlinksInPath()
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let source = root.appendingPathComponent("Source.app")
try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
let metadataApp = root.appendingPathComponent("Metadata.app")
try FileManager.default.createDirectory(at: metadataApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
let executable = metadataApp.appendingPathComponent("Contents/MacOS/fixture")
try Data("fixture".utf8).write(to: executable)
try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.openai.codex", "CFBundleShortVersionString": "26.1.0", "CFBundleVersion": "200", "CFBundleExecutable": "fixture"], format: .xml, options: 0).write(to: metadataApp.appendingPathComponent("Contents/Info.plist"))
let metadata = invoke(script, ["metadata", metadataApp.path, "codex"])
precondition(metadata.1 == nil, String(describing: metadata.1))
let fields = try JSONSerialization.jsonObject(with: Data(metadata.0!.utf8)) as! [String: String]
precondition(fields == ["version": "26.1.0", "build": "200"])
precondition(invoke(script, ["metadata", metadataApp.path, "claude"]).1 != nil)
print("PASS: the metadata helper only returns app version/build and rejects unrelated providers")
for (provider, current, older, newer) in [("claude", "2.0.0", "1.0.0", "3.0.0"), ("codex", "200", "100", "300")] {
try Data(current.utf8).write(to: source.appendingPathComponent("version.txt"))
for (scenario, oldVersion, success) in [("fresh", "", true), ("update", older, true), ("approved", older, true), ("approved-self-update", older, false), ("renamed", older, true), ("commit-failure", older, false), ("running", older, false), ("newer", newer, true), ("same", current, true)] {
    let destination = root.appendingPathComponent(provider + "/" + scenario + "/Applications")
    let target = destination.appendingPathComponent(scenario == "renamed" ? "Claude Work.app" : "Claude.app")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    if !oldVersion.isEmpty {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data(oldVersion.utf8).write(to: target.appendingPathComponent("version.txt"))
    }
    let sentinel = destination.appendingPathComponent("Keep.txt")
    try Data("unrelated".utf8).write(to: sentinel)
    let result = invoke(fixture, [source.path, target.path, scenario, provider, current])
    precondition((result.1 == nil) == success, "\(scenario): \(String(describing: result))")
    let resultingVersion = try String(contentsOf: target.appendingPathComponent("version.txt"), encoding: .utf8)
    let unrelated = try String(contentsOf: sentinel, encoding: .utf8)
    let remaining = try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted()
    precondition(resultingVersion == (scenario == "approved-self-update" ? "999.0.0" : success && scenario != "newer" ? current : oldVersion))
    precondition(unrelated == "unrelated")
    precondition(remaining == [target.lastPathComponent, "Keep.txt"].sorted())
}
}
print("PASS: authorized closure follows complete staging and verification; a vendor update applied on quit is never overwritten")
print("PASS: both providers’ per-copy replacement preserves unrelated files, rolls back failures, blocks running apps, and skips same/newer versions")

let profileID = UUID().uuidString.lowercased()
let owner = "\(getuid()):\(profileID)"
for target in ["/tmp/Claude.app", "/Applications/Nested/Claude.app", NSHomeDirectory() + "/Applications/Claude.app", "/Applications/../tmp/Claude.app"] {
    let rejected = invoke(script, ["copy-app", "/tmp/Source.app", target, "claude", owner])
    precondition(rejected.1 != nil, "Accepted non-top-level destination: \(target)")
}
for source in ["/Applications/Claude.app", "/library/Claude.app", "/library/_pt/claude/Applications/Profiles/\(UUID().uuidString)/Claude.app"] {
    precondition(invoke(script, ["migrate-profile", source, "/Applications/pt-claude-fixture.app", "claude", owner]).1 != nil)
}
print("PASS: production entry points reject nested/home destinations and unrelated migration sources")

func mark(_ app: URL, _ owner: String) {
    let result = owner.withCString { setxattr(app.path, "com.picktek.pt-launcher.profile-owner", $0, owner.utf8.count, 0, XATTR_NOFOLLOW) }
    precondition(result == 0)
}
func fixtureApp(_ app: URL, version: String) throws {
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try Data(version.utf8).write(to: app.appendingPathComponent("version.txt"))
}
for scenario in ["migration-success", "migration-failure", "migration-running", "migration-retry", "migration-newer", "migration-collision", "migration-older"] {
    let area = root.appendingPathComponent(scenario)
    let original = area.appendingPathComponent("library/_pt/claude/Applications/Profiles/\(profileID)/Claude.app")
    let target = area.appendingPathComponent("Applications/pt-claude-research.app")
    try fixtureApp(original, version: "2.0.0")
    let sentinel = original.deletingLastPathComponent().appendingPathComponent("Keep.txt")
    try Data("profile data".utf8).write(to: sentinel)
    if ["migration-retry", "migration-newer", "migration-collision", "migration-older"].contains(scenario) {
        try fixtureApp(target, version: scenario == "migration-newer" ? "3.0.0" : scenario == "migration-older" ? "1.0.0" : "2.0.0")
        mark(target, scenario == "migration-collision" ? "\(getuid()):\(UUID().uuidString.lowercased())" : owner)
    }
    let result = invoke(fixture, [original.path, target.path, scenario, "claude", "2.0.0", owner])
    let succeeds = ["migration-success", "migration-retry", "migration-newer", "migration-older"].contains(scenario)
    precondition((result.1 == nil) == succeeds, "\(scenario): \(String(describing: result))")
    precondition(FileManager.default.fileExists(atPath: original.path) != succeeds)
    precondition(FileManager.default.fileExists(atPath: sentinel.path))
    if succeeds {
        let content = try String(contentsOf: target.appendingPathComponent("version.txt"), encoding: .utf8)
        precondition(content == (scenario == "migration-newer" ? "3.0.0" : "2.0.0"))
        // Production updates must carry the profile identity onto the replacement.
        try Data("4.0.0".utf8).write(to: source.appendingPathComponent("version.txt"))
        let update = invoke(fixture, [source.path, target.path, "owned-update", "claude", "4.0.0", owner])
        precondition(update.1 == nil, String(describing: update.1))
        let differentOwner = invoke(fixture, [source.path, target.path, "owned-update", "claude", "5.0.0", "\(getuid()):\(UUID().uuidString.lowercased())"])
        precondition(differentOwner.1 != nil)
        // A verified copy that lost its tag is re-tagged for this profile, never another.
        precondition(removexattr(target.path, "com.picktek.pt-launcher.profile-owner", XATTR_NOFOLLOW) == 0)
        try Data("5.0.0".utf8).write(to: source.appendingPathComponent("version.txt"))
        let adopted = invoke(fixture, [source.path, target.path, "owned-update", "claude", "5.0.0", owner])
        precondition(adopted.1 == nil, String(describing: adopted.1))
        var tag = [UInt8](repeating: 0, count: 128)
        let length = getxattr(target.path, "com.picktek.pt-launcher.profile-owner", &tag, tag.count, 0, XATTR_NOFOLLOW)
        precondition(length > 0 && String(decoding: tag.prefix(length), as: UTF8.self) == owner)
    }
}
print("PASS: migration preserves source on failure/running/collision, retries safely, preserves newer targets and retains ownership through updates")
print("PASS: a verified profile app that lost its ownership tag is re-tagged for that profile only")
