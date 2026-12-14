import AppKit

@main struct ClaudeNativeUsageChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PT-Claude-Usage-" + UUID().uuidString)
        let code = root.appendingPathComponent("profile/code")
        try fm.createDirectory(at: code, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let cli = root.appendingPathComponent("fake-claude")
        let stub = #"""
#!/usr/bin/python3
import os,sys,json
home=os.environ['CLAUDE_CONFIG_DIR']
assert os.environ.get('ANTHROPIC_API_KEY') is None
assert '--safe-mode' in sys.argv and '--no-session-persistence' in sys.argv
mode=open(home+'/mode').read()
for line in sys.stdin:
 r=json.loads(line)
 assert r['type']=='control_request'
 method=r['request']['subtype']
 assert method in ['initialize','get_usage']
 with open(home+'/calls','a') as f:f.write(method+'\n')
 if method=='initialize':
  account={} if mode=='signedout' else {'email':('other@example.test' if mode=='mismatch' else 'user@example.test')}
  payload={'account':account}
 else:
  assert r['request']['skip_behaviors'] is True
  if mode=='error':
   print(json.dumps({'type':'control_response','response':{'subtype':'error','request_id':r['request_id'],'error':'Unsupported operation'}}),flush=True);continue
  payload={'rate_limits_available':True,'rate_limits':{'five_hour':{'utilization':23,'resets_at':'2027-01-15T08:00:00Z'},'seven_day':None},'behaviors':None,'session':{'total_cost_usd':0}}
 print(json.dumps({'type':'control_response','response':{'subtype':'success','request_id':r['request_id'],'response':payload}}),flush=True)
"""#
        try stub.write(to: cli, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        func run() throws -> [String: Any] {
            var error: NSDictionary?
            let script = NSAppleScript(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]), error: &error)!
            // Exercise the transport handler with a test-only fake binary. The
            // production run handler separately discovers and verifies Anthropic.
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(0x61736372 /* ascr */), eventID: AEEventID(0x70736272 /* psbr */), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            event.setParam(.init(string: "performnative"), forKeyword: AEKeyword(0x736E616D /* snam */))
            let args = NSAppleEventDescriptor.list()
            for (i,v) in ["usage", cli.path, code.path, "user@example.test"].enumerated() { args.insert(.init(string: v), at: i + 1) }
            event.setParam(args, forKeyword: AEKeyword(keyDirectObject))
            let result = script.executeAppleEvent(event, error: &error)
            if let error { throw NSError(domain: "TestBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: error.description]) }
            return try JSONSerialization.jsonObject(with: Data(result.stringValue!.utf8)) as! [String: Any]
        }
        for mode in ["success", "signedout", "mismatch", "error"] {
            try mode.write(to: code.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
            try? fm.removeItem(at: code.appendingPathComponent("calls"))
            do {
                let response = try run()
                let state = ClaudeUsageParser.parse(response)
                precondition(mode != "error")
                if mode == "success" {
                    guard case .available(let snapshot) = state else { fatalError("No native usage") }
                    precondition(snapshot.windows.count == 1 && snapshot.windows[0].remainingPercent == 77 && snapshot.windows[0].resetsAt != nil)
                }
                if mode == "signedout" { precondition(state == .requiresSignIn) }
                if mode == "mismatch" { guard case .unavailable = state else { fatalError("Accepted wrong account") } }
            } catch { precondition(mode == "error", "Unexpected failure: \(error)") }
            let calls = try String(contentsOf: code.appendingPathComponent("calls"), encoding: .utf8).split(separator: "\n").map(String.init)
            precondition(calls == (mode == "signedout" || mode == "mismatch" ? ["initialize"] : ["initialize", "get_usage"]))
            let leftovers = try fm.contentsOfDirectory(atPath: root.appendingPathComponent("_pt/claude/usage").path)
            precondition(leftovers.isEmpty)
        }
        print("PASS: native Claude control requests only, isolated folder, matching account, sign-out, errors, reset timestamps and cleanup")
    }
}
