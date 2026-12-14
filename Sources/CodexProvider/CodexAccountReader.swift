import Darwin
import Foundation

enum AccountReader {
  struct Account: Equatable {
    let email: String?
    let kind: String
    var suggestedName: String? {
      email?.components(separatedBy: "@").first.map {
        $0.replacingOccurrences(of: ".", with: " ").capitalized
      }
    }
  }
  static func read(cli: URL, home: URL) async throws -> Account? {
    account(from: try await fetch(cli: cli, home: home, includeUsage: false))
  }
  static func readUsage(cli: URL, home: URL) async throws -> (Account?, ProfileUsageState) {
    let result = try await fetch(cli: cli, home: home, includeUsage: true)
    let account = account(from: result)
    guard let account else { return (nil, .unavailable("Sign in inside Codex to see usage")) }
    guard let usage = result["usage"] as? [String: Any] else {
      return (account, .unavailable(account.kind == "apikey" ? "Plan limits aren’t available for API keys" : "Usage check unavailable · try again later"))
    }
    return (account, CodexUsageParser.parse(usage))
  }
  private static func fetch(cli: URL, home: URL, includeUsage: Bool) async throws -> [String: Any] {
    let home = home.resolvingSymlinksInPath().standardizedFileURL
    var bundle = cli
    for _ in 0..<7 { bundle.deleteLastPathComponent() }
    guard let app = InstalledCodex.read(bundle) else {
      throw CodexLauncherError("The official Codex account interface is unavailable.")
    }
    try await Task.detached { try app.verifySignature() }.value
    #if APP_STORE
      return try await bridgedAccount(app: app, home: home, includeUsage: includeUsage)
    #else
      return try await Task.detached(priority: .utility) { try request(
        cli: cli, home: home, method: "account/read", params: ["refreshToken": false], includeUsage: includeUsage)
      }.value
    #endif
  }
  private static func account(from result: [String: Any]) -> Account? {
      guard let account = result["account"] as? [String: Any], let type = account["type"] as? String
      else { return nil }
      let email = ProfileIdentity.email(in: account)
      return Account(email: email, kind: type)
  }
  #if APP_STORE
    @MainActor private static func bridgedAccount(app: InstalledCodex, home: URL, includeUsage: Bool) async throws -> [String: Any] {
      try await ProfileLaunchBridge.shared.ensureReady()
      let response = try await ProfileLaunchBridge.shared.execute([includeUsage ? "usage" : "account", app.url.path, home.path])
      guard let result = try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any] else {
        throw CodexLauncherError("Codex returned an invalid account response.")
      }
      return result
    }
  #endif
  /// Uses the documented stdio app-server protocol. No token files are decoded and no login/logout is invoked.
  static func request(cli: URL, home: URL, method: String, params: [String: Any], includeUsage: Bool = false) throws -> [String:
    Any]
  {
    let process = Process()
    process.executableURL = cli
    process.currentDirectoryURL = home
    process.arguments = ["app-server", "--listen", "stdio://"]
    process.environment = [
      "HOME": CodexLibraryFiles.home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
      "CODEX_HOME": home.path, "LANG": "en_US.UTF-8",
    ]
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer {
      try? input.fileHandleForWriting.close()
      if process.isRunning { process.terminate() }
      try? output.fileHandleForReading.close()
    }
    func send(_ obj: [String: Any]) throws {
      var data = try JSONSerialization.data(withJSONObject: obj)
      data.append(10)
      try input.fileHandleForWriting.write(contentsOf: data)
    }
    try send([
      "id": 1, "method": "initialize",
      "params": [
        "clientInfo": ["name": "picktek_codex_launcher", "version": "1.0.0"],
        "capabilities": ["experimentalApi": false],
      ],
    ])
    var buffer = Data()
    let end = Date().addingTimeInterval(20)
    var expectedID = 1
    var originalAccount: NSDictionary?
    var usage: [String: Any]?
    var receivedBytes = 0
    while Date() < end {
      try Task.checkCancellation()
      var descriptor = pollfd(
        fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
      if poll(&descriptor, 1, 100) <= 0 { continue }
      var bytes = [UInt8](repeating: 0, count: 65536)
      let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
      guard count > 0 else { break }
      buffer.append(contentsOf: bytes.prefix(count))
      receivedBytes += count
      guard receivedBytes < 1_048_576 else {
        throw CodexLauncherError("Codex returned more data than expected.")
      }
      while let newline = buffer.firstIndex(of: 10) {
        let line = buffer.prefix(upTo: newline)
        buffer.removeSubrange(...newline)
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
        if includeUsage, json["method"] as? String == "account/updated", let originalAccount {
          let notification = json["params"] as? [String: Any]
          if notification?["authMode"] as? String != originalAccount["type"] as? String {
            throw CodexLauncherError("The account changed during the usage check. Try again.")
          }
        }
        guard let id = json["id"] as? Int, id == expectedID else { continue }
        if json["error"] != nil, id != 3 {
          throw CodexLauncherError(
            "Codex could not read this profile. Open it to finish sign-in or configuration.")
        }
        if id == 1 {
          expectedID = 2
          try send(["method": "initialized"])
          try send(["id": 2, "method": method, "params": params])
        }
        if id == 2, let result = json["result"] as? [String: Any] {
          guard includeUsage, let account = result["account"] as? NSDictionary,
                account["type"] as? String != "apikey" else { return result }
          originalAccount = account
          expectedID = 3
          try send(["id": 3, "method": "account/rateLimits/read"])
        } else if id == 3 {
          usage = json["result"] as? [String: Any]
          expectedID = 4
          try send(["id": 4, "method": "account/read", "params": ["refreshToken": false]])
        } else if id == 4 {
          guard let result = json["result"] as? [String: Any], let account = result["account"] as? NSDictionary,
                account == originalAccount else { throw CodexLauncherError("The account changed during the usage check. Try again.") }
          return ["account": account, "usage": usage as Any? ?? NSNull()]
        }
      }
    }
    throw CodexLauncherError("Codex did not answer the account check. You can still open this profile.")
  }
}
