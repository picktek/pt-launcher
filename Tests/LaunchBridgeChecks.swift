import AppKit

let url = URL(fileURLWithPath: CommandLine.arguments[1])
func invoke(_ arguments: [String]) throws -> (String?, NSDictionary?) {
    var loadError: NSDictionary?
    guard let script = NSAppleScript(contentsOf: url, error: &loadError) else { fatalError("Cannot load helper: \(loadError?.description ?? "unknown")") }
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    let list = NSAppleEventDescriptor.list()
    for (i, value) in arguments.enumerated() { list.insert(.init(string: value), at: i + 1) }
    event.setParam(list, forKeyword: AEKeyword(keyDirectObject))
    var error: NSDictionary?
    let result = script.executeAppleEvent(event, error: &error)
    return (result.stringValue, error)
}
let check = try invoke(["check"])
let marker = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "claude-launcher-bridge-1"
precondition(check.0 == marker && check.1 == nil, "Helper health check failed: \(String(describing: check))")
print("PASS: compiled helper accepts the launcher's Apple event and returns its health marker")
for arguments in [["unknown"], ["launch"], ["launch", "/Applications/Claude.app", "relative", "/tmp/test-code"], ["quit"]] {
    let result = try invoke(arguments)
    precondition(result.1 != nil, "Invalid request accepted: \(arguments)")
}
print("PASS: unknown operations, malformed requests, and non-absolute profile paths are rejected")
for arguments in [["focus"], ["focus", "0", "0"], ["focus", "not-a-pid", "invalid"], ["focus", String(getpid()), "1000"]] {
    let result = try invoke(arguments)
    precondition(result.1 != nil, "Invalid focus request accepted: \(arguments)")
}
print("PASS: focus rejects malformed requests and processes that are not Claude")
for arguments in [["status"], ["status", "relative"], ["status", "/tmp/test", "extra"]] {
    let result = try invoke(arguments)
    precondition(result.1 != nil)
}
let absent = try invoke(["status", "/tmp/PT-absent-profile-" + UUID().uuidString])
precondition(absent.0 == "closed" && absent.1 == nil)
print("PASS: read-only profile recovery validates paths and leaves absent profiles closed")
