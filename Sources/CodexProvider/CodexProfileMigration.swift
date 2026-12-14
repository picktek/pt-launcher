import Darwin
import Foundation
import SQLite3

/// Copies saved Codex state without mutating the source. Browser storage is deliberately rebuilt:
/// SQLite backup provides a DB snapshot, but copying a live Chromium LevelDB is not a transaction.
enum CodexProfileMigration {
  struct Receipt: Codable {
    let created: Date
    let source: String
    let destination: String
    let files: Int
    let databases: Int
    let worktrees: Int
    let threadCount: Int
    let notes: [String]
  }
  struct Result {
    let receipt: Receipt
    let destination: URL
  }
  static let skipped: Set<String> = [
    "log", "logs_2.sqlite", "logs_2.sqlite-wal", "logs_2.sqlite-shm", "tmp", ".tmp", "ipc",
    "app-server-control", "node_repl", "process_manager", "thread-writer-locks", "mcp-oauth-locks",
    "project-metadata-locks", "shell_snapshots", "chrome-native-hosts-v2.json", "installation_id",
    "cache", "computer-use", "browser", "realtime-voice-continuity.json", "device-backups",
    "device-keys", "device-readbacks", "device-artifacts", "backups", ".DS_Store",
  ]
  static func migrate(
    source: URL, destination: URL, support: URL, progress: @escaping @Sendable (String) -> Void
  ) throws -> Result {
    let fm = FileManager.default
    let source = source.resolvingSymlinksInPath().standardizedFileURL
    guard source != destination, !destination.path.hasPrefix(source.path + "/"),
      !source.path.hasPrefix(destination.path + "/"), !fm.fileExists(atPath: destination.path)
    else { throw CodexLauncherError("Choose a new profile folder outside the source Codex home.") }
    let job = support.appendingPathComponent("migrations/\(UUID().uuidString)")
    let stage = job.appendingPathComponent("profile")
    let target = stage.appendingPathComponent("codex")
    let finalHome = destination.appendingPathComponent("codex")
    try CodexLibraryFiles.directory(target)
    try CodexLibraryFiles.directory(stage.appendingPathComponent("desktop"))
    var count = 0
    var dbs = 0
    var worktrees = 0
    var manifest: [String: String] = [:]
    let entries = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil).sorted {
      $0.lastPathComponent < $1.lastPathComponent
    }
    guard
      entries.contains(where: {
        ["config.toml", "sessions", "archived_sessions"].contains($0.lastPathComponent)
          || ($0.lastPathComponent.hasPrefix("state_") && $0.pathExtension == "sqlite")
      })
    else {
      throw CodexLauncherError(
        "This folder does not look like a Codex home. Choose the folder containing Codex’s config.toml or saved sessions."
      )
    }

    var databases: [(URL, URL)] = []
    func copy(_ from: URL, _ to: URL) throws {
      try Task.checkCancellation()
      let name = from.lastPathComponent
      if skipped.contains(name) || ["goals_1.sqlite", "queue_1.sqlite"].contains(name)
        || name.hasPrefix("..codex-global-state") || name.contains(".tmp-")
        || name.hasSuffix("-wal") || name.hasSuffix("-shm") || name.hasSuffix("-journal")
        || name == "SingletonLock" || name == "SingletonCookie" || name == "SingletonSocket"
      {
        return
      }
      let attrs = try fm.attributesOfItem(atPath: from.path)
      let type = attrs[.type] as? FileAttributeType
      switch type {
      case .typeDirectory:
        try CodexLibraryFiles.directory(to)
        for child in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) {
          try autoreleasepool {
            try copy(child, to.appendingPathComponent(child.lastPathComponent))
          }
        }
      case .typeSymbolicLink:
        let link = try fm.destinationOfSymbolicLink(atPath: from.path)
        let absolute =
          (link.hasPrefix("/")
          ? URL(fileURLWithPath: link)
          : from.deletingLastPathComponent().appendingPathComponent(link)).standardizedFileURL.path
        let replacement =
          absolute == source.path || absolute.hasPrefix(source.path + "/")
          ? finalHome.path + absolute.dropFirst(source.path.count) : absolute
        try fm.createSymbolicLink(atPath: to.path, withDestinationPath: replacement)
        guard try fm.destinationOfSymbolicLink(atPath: to.path) == replacement else {
          throw CodexLauncherError("A copied symbolic link failed verification.")
        }
      case .typeRegular:
        let h = try FileHandle(forReadingFrom: from)
        let header = try h.read(upToCount: 16)
        try h.close()
        if header == Data("SQLite format 3\0".utf8) {
          databases.append((from, to))
          return
        }
        if count % 25 == 0 { progress("Copying \(count + 1) saved files…") }
        if from.pathExtension == "jsonl",
          from.path.hasPrefix(source.appendingPathComponent("sessions").path + "/")
            || from.path.hasPrefix(source.appendingPathComponent("archived_sessions").path + "/")
        {
          try stableRollout(from: from, to: to)
          manifest[String(to.path.dropFirst(stage.path.count + 1))] = try CodexLibraryFiles.hash(to)
          count += 1
          return
        }
        var verified = false
        for _ in 0..<3 {
          if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
          // FileManager uses APFS cloning where available; verification is still independent.
          try fm.copyItem(at: from, to: to)
          let digest = try CodexLibraryFiles.hash(to)
          if digest == (try CodexLibraryFiles.hash(from)) {
            verified = true
            manifest[String(to.path.dropFirst(stage.path.count + 1))] = digest
            break
          }
        }
        guard verified else {
          throw CodexLauncherError(
            "\(name) is changing too quickly to copy safely. Retry when its active work has finished. The partial copy is retained at \(job.path)."
          )
        }
        count += 1
      case .typeSocket, .typeCharacterSpecial, .typeBlockSpecial, .typeUnknown: return
      default:
        throw CodexLauncherError("An unsupported file was found: \(name). The originals are unchanged.")
      }
    }
    do {
      // Saved data first. Live work, caches, queues and scheduled actions never start in the copy.
      for item in entries
      where !skipped.contains(item.lastPathComponent)
        && !["automations", "goals_1.sqlite", "queue_1.sqlite"].contains(item.lastPathComponent)
      {
        try copy(item, target.appendingPathComponent(item.lastPathComponent))
      }
      for pair in databases.sorted(by: { a, b in
        // The central thread index is captured last, then its rollout files are reconciled below.
        (a.0.lastPathComponent.hasPrefix("state_") ? 1 : 0)
          < (b.0.lastPathComponent.hasPrefix("state_") ? 1 : 0)
      }) {
        progress("Snapshotting \(pair.0.lastPathComponent)…")
        do { try SQLiteSnapshot.backup(from: pair.0, to: pair.1) }
        catch { throw CodexLauncherError("Could not snapshot \(pair.0.lastPathComponent): \(error.localizedDescription)") }
        dbs += 1
      }
      // A thread may have appeared while large files copied. Copy every indexed rollout from the
      // source snapshot before rebasing its index; live tails are copied at a complete JSONL record.
      var threadIDs = Set<String>()
      for pair in databases where pair.0.lastPathComponent.hasPrefix("state_") {
        try SQLiteSnapshot.withDB(pair.1) { db in
          let rows = try SQLiteSnapshot.rows(db, "SELECT id, rollout_path FROM threads")
          threadIDs.formUnion(rows.map { $0[0] })
          for row in rows {
            let path = row[1]
            guard path.hasPrefix(source.path + "/") else { continue }
            let from = URL(fileURLWithPath: path)
            let to = target.appendingPathComponent(String(path.dropFirst(source.path.count + 1)))
            guard fm.fileExists(atPath: from.path) else { continue }  // Some indexed threads have projected history only.
            try CodexLibraryFiles.directory(to.deletingLastPathComponent())
            try stableRollout(from: from, to: to)
          }
        }
      }
      // Rebase structural absolute paths in the copied configuration, index and saved JSON.
      progress("Reconnecting saved paths…")
      try rebaseFiles(root: target, from: source.path, to: finalHome.path)
      for pair in databases {
        try SQLiteSnapshot.rebase(pair.1, from: source.path, to: finalHome.path)
      }
      // Convert copied Git worktrees into independent repositories. Never modify a source repo's
      // .git/worktrees metadata, prune a worktree or point a copied checkout back at that metadata.
      let worktreeRoot = target.appendingPathComponent("worktrees")
      if fm.fileExists(atPath: worktreeRoot.path),
        let walk = fm.enumerator(at: worktreeRoot, includingPropertiesForKeys: nil)
      {
        for case let entry as URL in walk where entry.lastPathComponent == ".git" {
          walk.skipDescendants()
          let sourceGit = source.appendingPathComponent(
            String(entry.path.dropFirst(target.path.count + 1)))
          if (try? fm.attributesOfItem(atPath: entry.path)[.type] as? FileAttributeType)
            == .typeRegular
          {
            progress(
              "Making worktree \(entry.deletingLastPathComponent().lastPathComponent) independent…")
            try materializeWorktree(
              source: sourceGit.deletingLastPathComponent(), copy: entry.deletingLastPathComponent()
            )
            worktrees += 1
          }
        }
      }
      // Credentials stored in auth.json belong to this copied home. Keychain-only login is not
      // exported; the destination uses file storage and clearly requests sign-in if necessary.
      let auth = target.appendingPathComponent("auth.json")
      if fm.fileExists(atPath: auth.path) {
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: auth.path)
      }
      let config = target.appendingPathComponent("config.toml")
      var text = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
      text = text.replacingOccurrences(
        of: #"(?m)^\s*cli_auth_credentials_store\s*=.*\n?"#, with: "", options: .regularExpression)
      text = "cli_auth_credentials_store = \"file\"\n" + text
      try CodexLibraryFiles.write(Data(text.utf8), to: config)
      // Preserve schedules as an inactive archive outside the Codex home to avoid replaying them.
      let schedules = source.appendingPathComponent("automations")
      if fm.fileExists(atPath: schedules.path) {
        try fm.copyItem(at: schedules, to: job.appendingPathComponent("automations-not-activated"))
      }
      let notes = [
        "Original files retained. Copy reflects saved data during migration; future changes do not sync.",
        "SQLite online backup + integrity_check used; databases are individually consistent snapshots, not a global transaction of work still running.",
        "Desktop browser storage rebuilt; cookies, window layout, shared OS Keychain items and OS permissions are not cloned. auth.json copied when present; otherwise sign in inside Codex.",
        "Named worktrees converted to independent repositories. External project folders and external symbolic links retain their original targets and remain shared.",
        "Active queues, goals, schedules, runtime locks, logs, device state and caches do not run in the copy. Schedules archived in migration support files.",
      ]
      let receipt = Receipt(
        created: Date(), source: source.path, destination: destination.path, files: count,
        databases: dbs, worktrees: worktrees, threadCount: threadIDs.count, notes: notes)
      try CodexLibraryFiles.write(
        JSONEncoder().encode(receipt), to: job.appendingPathComponent("receipt.json"))
      try CodexLibraryFiles.write(
        JSONEncoder().encode(manifest), to: job.appendingPathComponent("verified-source-files.json")
      )
      try CodexLibraryFiles.write(
        JSONEncoder().encode(receipt), to: stage.appendingPathComponent("migration-receipt.json"))
      guard renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
        throw CodexLauncherError(
          "The verified profile could not be published. It remains at \(stage.path).")
      }
      progress("Verified \(threadIDs.count) saved conversations")
      return Result(receipt: receipt, destination: destination)
    } catch {
      throw CodexLauncherError(
        "\(error.localizedDescription)\nOriginals are intact. Recovery copy: \(job.path)")
    }
  }
  static func stableRollout(from: URL, to: URL) throws {
    // A recorded prefix is a valid saved JSONL history even if the source appends another turn.
    let input = try FileHandle(forReadingFrom: from)
    defer { try? input.close() }
    let size = try input.seekToEnd()
    try input.seek(toOffset: 0)
    let temp = to.appendingPathExtension("copying")
    FileManager.default.createFile(
      atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600])
    let output = try FileHandle(forWritingTo: temp)
    defer { try? output.close() }
    var left = size
    var lastNewline: UInt64 = 0
    var written: UInt64 = 0
    while left > 0 {
      try autoreleasepool {
        let block = try input.read(upToCount: Int(min(left, 1_048_576))) ?? Data()
        guard !block.isEmpty else {
          throw CodexLauncherError("A conversation file was truncated while copying.")
        }
        if let n = block.lastIndex(of: 10) { lastNewline = written + UInt64(n) + 1 }
        try output.write(contentsOf: block)
        written += UInt64(block.count)
        left -= UInt64(block.count)
      }
    }
    try output.truncate(atOffset: lastNewline)
    try output.synchronize()
    // Verify the copied prefix against the source without requiring its length to stop growing.
    try input.seek(toOffset: 0)
    let check = try FileHandle(forReadingFrom: temp)
    defer { try? check.close() }
    left = lastNewline
    while left > 0 {
      try autoreleasepool {
        let n = Int(min(left, 1_048_576))
        guard try input.read(upToCount: n) == check.read(upToCount: n) else {
          throw CodexLauncherError("A conversation changed during verification.")
        }
        left -= UInt64(n)
      }
    }
    guard rename(temp.path, to.path) == 0 else { throw POSIXError(.EIO) }
  }
  static func rebaseFiles(root: URL, from: String, to: String) throws {
    guard
      let files = FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: [.isRegularFileKey])
    else { return }
    for case let file as URL in files {
      if file.lastPathComponent == ".git"
        || file.path == root.appendingPathComponent("worktrees").path
      {
        files.skipDescendants()
        continue
      }
      // Rollout byte offsets index JSONL; never rewrite rollout contents or projected message text.
      guard ["json", "toml"].contains(file.pathExtension), file.lastPathComponent != "auth.json",
        !file.path.contains("/plugins/cache/"),
        try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber,
        size.intValue < 16_000_000,
        let content = try? String(contentsOf: file, encoding: .utf8), content.contains(from + "/")
      else { continue }
      try CodexLibraryFiles.write(
        Data(content.replacingOccurrences(of: from + "/", with: to + "/").utf8), to: file)
    }
  }
  /// Read only in-home Git pointer files before copying; request access to external
  /// metadata up front, rather than discovering a missing grant after a large copy.
  static func externalGitMetadata(in source: URL) throws -> [URL] {
    let root = source.appendingPathComponent("worktrees")
    guard
      let walk = FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    else { return [] }
    var roots = Set<URL>()
    for case let file as URL in walk {
      let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      if values.isSymbolicLink == true {
        walk.skipDescendants()
        continue
      }
      guard file.lastPathComponent == ".git", values.isRegularFile == true else { continue }
      let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(
        in: .whitespacesAndNewlines)
      guard text.hasPrefix("gitdir: ") else {
        throw CodexLauncherError("A worktree has an unrecognized Git pointer. Its files were preserved.")
      }
      let target = URL(
        fileURLWithPath: String(text.dropFirst(8)), relativeTo: file.deletingLastPathComponent()
      ).absoluteURL.standardizedFileURL
      guard !target.path.hasPrefix(source.standardizedFileURL.path + "/") else { continue }
      guard let index = target.pathComponents.lastIndex(of: ".git") else {
        throw CodexLauncherError(
          "This worktree uses a nonstandard external Git directory. Its files were preserved; automatic migration is not supported for this layout."
        )
      }
      roots.insert(
        URL(fileURLWithPath: NSString.path(withComponents: Array(target.pathComponents[...index]))))
    }
    return roots.sorted { $0.path < $1.path }
  }
  static func materializeWorktree(source: URL, copy: URL) throws {
    let fm = FileManager.default
    let original = try GitRepository(source)
    let gitDir = original.directory
    let commonDir = original.commonDirectory
    guard !fm.fileExists(atPath: source.appendingPathComponent(".gitmodules").path) else {
      throw CodexLauncherError(
        "Migration of a worktree with submodules needs separate handling. This worktree was preserved; no profile was published."
      )
    }
    // Shared object stores and symlinked Git metadata cannot be promised independent.
    guard !fm.fileExists(atPath: commonDir.appendingPathComponent("objects/info/alternates").path)
    else {
      throw CodexLauncherError(
        "This worktree uses a shared Git object store. Its originals and recovery copy are preserved; an independent migration needs separate handling."
      )
    }
    if let metadata = fm.enumerator(at: commonDir, includingPropertiesForKeys: [.isSymbolicLinkKey])
    {
      for case let item as URL in metadata {
        if ["worktrees", "hooks", "modules"].contains(item.lastPathComponent) {
          metadata.skipDescendants()
          continue
        }
        if try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
          throw CodexLauncherError(
            "This worktree uses linked Git metadata. The copy was preserved without publishing a profile."
          )
        }
      }
    }
    let before = try original.snapshot()
    let outputGit = copy.appendingPathComponent(".git")
    try fm.removeItem(at: outputGit)
    try CodexLibraryFiles.directory(outputGit)
    for file in try fm.contentsOfDirectory(at: commonDir, includingPropertiesForKeys: nil)
    where !["worktrees", "index", "HEAD", "config.worktree", "hooks", "modules"].contains(
      file.lastPathComponent) && !file.lastPathComponent.hasSuffix(".lock")
    {
      try fm.copyItem(at: file, to: outputGit.appendingPathComponent(file.lastPathComponent))
    }
    for name in ["HEAD", "index"]
    where fm.fileExists(atPath: gitDir.appendingPathComponent(name).path) {
      try fm.copyItem(
        at: gitDir.appendingPathComponent(name), to: outputGit.appendingPathComponent(name))
    }
    try GitRepository.makeIndependentConfig(outputGit)
    let copied = try GitRepository(copy)
    try copied.verifyObjects()
    guard try copied.snapshot() == before, try GitRepository(source).snapshot() == before
    else {
      throw CodexLauncherError(
        "A worktree changed or could not be verified. Retry after its work finishes.")
    }
  }
}

enum SQLiteSnapshot {
  static func withDB<T>(_ url: URL, readOnly: Bool = false, _ body: (OpaquePointer) throws -> T)
    throws -> T
  {
    var db: OpaquePointer?
    guard
      sqlite3_open_v2(
        url.path, &db, readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
        nil) == SQLITE_OK, let db
    else {
      if let db { sqlite3_close(db) }
      throw CodexLauncherError("Database could not be opened: \(url.lastPathComponent)")
    }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 5000)
    return try body(db)
  }
  static func exec(_ db: OpaquePointer, _ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
      throw CodexLauncherError("Database operation failed: \(String(cString:sqlite3_errmsg(db)))")
    }
  }
  static func rows(_ db: OpaquePointer, _ sql: String) throws -> [[String]] {
    var s: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else {
      throw CodexLauncherError("Database query could not be prepared: \(String(cString: sqlite3_errmsg(db)))")
    }
    defer { sqlite3_finalize(s) }
    var result: [[String]] = []
    var code = sqlite3_step(s)
    while code == SQLITE_ROW {
      result.append(
        (0..<sqlite3_column_count(s)).map {
          sqlite3_column_text(s, $0).map { String(cString: $0) } ?? ""
        })
      code = sqlite3_step(s)
    }
    guard code == SQLITE_DONE else { throw CodexLauncherError("Database query failed.") }
    return result
  }
  static func backup(from: URL, to: URL) throws {
    try withDB(from, readOnly: true) { source in
      // Pin one read snapshot. Backup restarts otherwise when the source is very busy.
      try exec(source, "BEGIN")
      _ = try rows(source, "SELECT name FROM sqlite_master LIMIT 1")
      defer { try? exec(source, "ROLLBACK") }
      try withDB(to) { target in
        guard let backup = sqlite3_backup_init(target, "main", source, "main") else {
          throw CodexLauncherError("SQLite could not start a consistent backup.")
        }
        var finalized = false
        defer { if !finalized { sqlite3_backup_finish(backup) } }
        var code: Int32
        let end = Date().addingTimeInterval(600)
        repeat {
          try Task.checkCancellation()
          code = sqlite3_backup_step(backup, 1024)
          if code == SQLITE_BUSY || code == SQLITE_LOCKED { Thread.sleep(forTimeInterval: 0.05) }
        } while (code == SQLITE_OK || code == SQLITE_BUSY || code == SQLITE_LOCKED) && Date() < end
        let finish = sqlite3_backup_finish(backup)
        finalized = true
        guard code == SQLITE_DONE, finish == SQLITE_OK,
          try rows(target, "PRAGMA integrity_check") == [["ok"]]
        else { throw CodexLauncherError("A database snapshot failed integrity verification.") }
      }
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
  }
  static func rebase(_ url: URL, from: String, to: String) throws {
    try withDB(url) { db in
      let tables = try rows(db, "SELECT name FROM sqlite_master WHERE type='table'").compactMap(
        \.first)
      // Only structural path columns. Keep conversation content and byte offsets unchanged.
      let columns: Set<String> = [
        "rollout_path", "cwd", "path", "worktree_path", "workspace_path", "repo_path", "root_path",
      ]
      func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
      }
      try exec(db, "BEGIN IMMEDIATE")
      do {
        for table in tables where !table.hasPrefix("sqlite_") {
          for column in try rows(db, "PRAGMA table_info(\(quote(table)))").map({ $0[1] })
          where columns.contains(column) {
            let sql =
              "UPDATE \(quote(table)) SET \(quote(column)) = ?1 || substr(\(quote(column)), ?2) WHERE \(quote(column)) = ?3 OR substr(\(quote(column)), 1, ?4) = ?5"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement
            else { throw CodexLauncherError("A saved path could not be rebased.") }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, to, -1, transient)
            sqlite3_bind_int(statement, 2, Int32(from.unicodeScalars.count + 1))
            sqlite3_bind_text(statement, 3, from, -1, transient)
            sqlite3_bind_int(statement, 4, Int32(from.unicodeScalars.count + 1))
            sqlite3_bind_text(statement, 5, from + "/", -1, transient)
            guard sqlite3_step(statement) == SQLITE_DONE else {
              throw CodexLauncherError("A saved path could not be updated.")
            }
          }
        }
        if tables.contains("automations") {
          let automationColumns = Set(try rows(db, "PRAGMA table_info(automations)").map { $0[1] })
          guard automationColumns.contains("status"), automationColumns.contains("next_run_at")
          else {
            throw CodexLauncherError(
              "This Codex automation schema is not supported. No copied schedules were activated.")
          }
          try exec(db, "UPDATE automations SET status='PAUSED', next_run_at=NULL")
        }
        try exec(db, "COMMIT")
      } catch {
        try? exec(db, "ROLLBACK")
        throw error
      }
      guard try rows(db, "PRAGMA integrity_check") == [["ok"]] else {
        throw CodexLauncherError("A migrated database did not pass verification.")
      }
    }
  }
}
