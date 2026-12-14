import AppKit
import Foundation

@main struct UsageReaderChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PT-Usage-RPC-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Fake Codex.app")
        let cli = app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
        let home = root.appendingPathComponent("profile/codex")
        try fm.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.openai.codex", "CFBundlePackageType": "APPL"], format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let stub = #"""
#!/usr/bin/python3
import sys, json, os
home=os.environ['CODEX_HOME']
mode=open(home+'/mode').read()
count=0
for line in sys.stdin:
    req=json.loads(line); method=req['method']
    with open(home+'/calls','a') as f: f.write(method+'\n')
    assert method in ['initialize','initialized','account/read','account/rateLimits/read']
    if method=='initialized': continue
    if method=='initialize': result={}
    elif method=='account/read':
        count+=1
        account=None if mode=='signedout' else {'type':'chatgpt','email':('changed@example.test' if mode=='switch' and count>1 else 'sample@example.test'),'planType':'pro'}
        result={'account':account}
    else:
        if mode=='notify': print(json.dumps({'method':'account/updated','params':{'authMode':None}}),flush=True)
        if mode=='refresh': print(json.dumps({'method':'account/updated','params':{'authMode':'chatgpt','planType':'pro'}}),flush=True)
        if mode=='error':
            print(json.dumps({'id':req['id'],'error':{'code':429,'message':'try later'}}),flush=True); continue
        result={'rateLimitsByLimitId':{'codex':{'primary':{'usedPercent':42,'windowDurationMins':300,'resetsAt':1900000000},'secondary':None}}}
    print(json.dumps({'id':req['id'],'result':result}),flush=True)
"""#
        try stub.write(to: cli, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        func bridge() throws -> [String: Any] {
            var error: NSDictionary?
            guard let script = NSAppleScript(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]), error: &error) else { fatalError("Script load failed") }
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            let list = NSAppleEventDescriptor.list()
            for (i, value) in ["usage", app.path, home.path].enumerated() { list.insert(.init(string: value), at: i + 1) }
            event.setParam(list, forKeyword: AEKeyword(keyDirectObject))
            let result = script.executeAppleEvent(event, error: &error)
            if let error { throw NSError(domain: "Bridge", code: 1, userInfo: [NSLocalizedDescriptionKey: error.description]) }
            return try JSONSerialization.jsonObject(with: Data(result.stringValue!.utf8)) as! [String: Any]
        }
        for nativeBridge in [false, true] {
            for mode in ["success", "refresh", "signedout", "error", "switch", "notify"] {
                try mode.write(to: home.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
                try? fm.removeItem(at: home.appendingPathComponent("calls"))
                do {
                    let result = try nativeBridge ? bridge() : AccountReader.request(cli: cli, home: home, method: "account/read", params: ["refreshToken": false], includeUsage: true)
                    precondition(mode != "switch" && mode != "notify", "Mixed account usage accepted")
                    if mode == "success" || mode == "refresh" {
                        guard case .available(let value) = CodexUsageParser.parse(result["usage"] as! [String: Any]) else { fatalError("Missing usage") }
                        precondition(value.windows[0].remainingPercent == 58)
                    }
                    if mode == "error" { precondition(result["usage"] is NSNull) }
                    if mode == "signedout" { precondition(result["account"] is NSNull) }
                } catch {
                    precondition(mode == "switch" || mode == "notify", "Unexpected \(mode) failure (bridge=\(nativeBridge)): \(error)")
                }
                let calls = try String(contentsOf: home.appendingPathComponent("calls"), encoding: .utf8).split(separator: "\n").map(String.init)
                precondition(calls.prefix(3) == ["initialize", "initialized", "account/read"])
                precondition(calls.count <= 5)
                let checkFiles = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("_pt/codex/usage").path)) ?? []
                precondition(checkFiles.isEmpty, "Bridge did not clean up its own output")
            }
            print("PASS: \(nativeBridge ? "AppleScript" : "Swift") usage transport verifies identity, handles sign-out/errors and sends only read operations")
        }
    }
}
