import Foundation
import SQLite3

func check(_ value: Bool) { precondition(value) }
@main struct MigrationChecks {
  static func main() throws {
    let fm = FileManager.default
    let base = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(
      UUID().uuidString)
    let source = base.appendingPathComponent("Original-é-🧑🏽‍💻")
    let dest = base.appendingPathComponent("Library/Imported")
    try CodexLibraryFiles.directory(source)
    try CodexLibraryFiles.directory(dest.deletingLastPathComponent())
    func write(_ relative: String, _ value: String) throws {
      let p = source.appendingPathComponent(relative)
      try CodexLibraryFiles.directory(p.deletingLastPathComponent())
      try CodexLibraryFiles.write(Data(value.utf8), to: p)
    }
    try write(
      "config.toml",
      "cli_auth_credentials_store = \"keyring\"\nmodel = \"fixture\"\n[projects.\"\(source.path)/worktrees/test/repo\"]\ntrust_level = \"trusted\"\n"
    )
    try write("auth.json", "{\"testOnly\":true}")
    try write("sessions/thread.jsonl", "{\"type\":\"session_meta\"}\n{\"type\":\"event\"}\n")
    try write(
      ".codex-global-state.json",
      "{\"saved-workspace-roots\":[\"\(source.path)/worktrees/test/repo\"]}")
    try write("automations/example/automation.toml", "status = \"ACTIVE\"\n")
    try write("queue_1.sqlite", "not copied")
    let liveDB = source.appendingPathComponent("state_5.sqlite")
    var writer: OpaquePointer?
    sqlite3_open(liveDB.path, &writer)
    let db = writer!
    defer { sqlite3_close(db) }
    try SQLiteSnapshot.exec(
      db,
      "PRAGMA journal_mode=WAL; CREATE TABLE threads(id TEXT, rollout_path TEXT, cwd TEXT, title TEXT); INSERT INTO threads VALUES ('fixture','\(source.path)/sessions/thread.jsonl','\(source.path)/worktrees/test/repo','Title')"
    )
    try SQLiteSnapshot.exec(
      db,
      "CREATE TABLE automations(id TEXT,status TEXT,next_run_at INTEGER);INSERT INTO automations VALUES ('fixture','ACTIVE',100)"
    )
    try CodexLibraryFiles.directory(source.appendingPathComponent("sqlite"))
    try SQLiteSnapshot.backup(
      from: liveDB, to: source.appendingPathComponent("sqlite/state_5.sqlite"))
    let original = base.appendingPathComponent("original-repo")
    try CodexLibraryFiles.directory(original)
    func git(_ args: [String]) throws {
      let r = try Command.run("/usr/bin/git", args)
      precondition(r.code == 0, "git failed: \(args)")
    }
    try git(["init", original.path])
    try git(["-C", original.path, "config", "user.name", "Fixture"])
    try git(["-C", original.path, "config", "user.email", "fixture@example.test"])
    try Data("base\n".utf8).write(to: original.appendingPathComponent("hello.txt"))
    try git(["-C", original.path, "add", "."])
    try git(["-C", original.path, "commit", "-m", "fixture"])
    let wt = source.appendingPathComponent("worktrees/test/repo")
    try CodexLibraryFiles.directory(wt.deletingLastPathComponent())
    try git(["-C", original.path, "worktree", "add", "-b", "fixture-work", wt.path])
    check(
      try CodexProfileMigration.externalGitMetadata(in: source).map(\.path) == [
        original.appendingPathComponent(".git").path
      ])
    try Data("uncommitted\n".utf8).write(to: wt.appendingPathComponent("hello.txt"))
    try Data("untracked\n".utf8).write(to: wt.appendingPathComponent("new.txt"))
    try fm.createSymbolicLink(
      atPath: source.appendingPathComponent("internal-link").path,
      withDestinationPath: source.appendingPathComponent("sessions").path)
    let before = try CodexLibraryFiles.hash(source.appendingPathComponent("config.toml"))
    let originalGit = try CodexLibraryFiles.hash(wt.appendingPathComponent(".git"))
    let result = try CodexProfileMigration.migrate(
      source: source, destination: dest,
      support: CodexLibraryFiles.support(dest.deletingLastPathComponent())
    ) { _ in }
    precondition(
      result.receipt.databases == 2 && result.receipt.threadCount == 1
        && result.receipt.worktrees == 1)
    check(try CodexLibraryFiles.hash(source.appendingPathComponent("config.toml")) == before)
    check(try CodexLibraryFiles.hash(wt.appendingPathComponent(".git")) == originalGit)
    let home = dest.appendingPathComponent("codex")
    try SQLiteSnapshot.withDB(home.appendingPathComponent("state_5.sqlite")) { db in
      check(try SQLiteSnapshot.rows(db, "SELECT status FROM automations") == [["PAUSED"]])
      let rows = try SQLiteSnapshot.rows(db, "SELECT rollout_path,cwd FROM threads")
      precondition(rows[0][0] == home.appendingPathComponent("sessions/thread.jsonl").path)
      precondition(rows[0][1] == home.appendingPathComponent("worktrees/test/repo").path)
    }
    check(
      try String(contentsOf: home.appendingPathComponent("config.toml"), encoding: .utf8).contains(
        "cli_auth_credentials_store = \"file\""))
    precondition(!fm.fileExists(atPath: home.appendingPathComponent("queue_1.sqlite").path))
    precondition(!fm.fileExists(atPath: home.appendingPathComponent("automations").path))
    check(
      try fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("internal-link").path)
        == home.appendingPathComponent("sessions").path)
    try Data("copy only\n".utf8).write(
      to: home.appendingPathComponent("worktrees/test/repo/hello.txt"))
    check(
      try String(contentsOf: wt.appendingPathComponent("hello.txt"), encoding: .utf8)
        == "uncommitted\n")
    try git(["-C", home.appendingPathComponent("worktrees/test/repo").path, "add", "."])
    check(try CodexLibraryFiles.hash(wt.appendingPathComponent(".git")) == originalGit)
    do {
      _ = try CodexProfileMigration.migrate(
        source: source, destination: dest,
        support: CodexLibraryFiles.support(dest.deletingLastPathComponent())
      ) { _ in }
      fatalError("overwrote existing")
    } catch {}
    check(try SQLiteSnapshot.rows(db, "SELECT status FROM automations") == [["ACTIVE"]])
    let copiedRepository = try GitRepository(home.appendingPathComponent("worktrees/test/repo"))
    let objectRoot = copiedRepository.directory.appendingPathComponent("objects")
    let object = fm.enumerator(at: objectRoot, includingPropertiesForKeys: [.isRegularFileKey])!
      .compactMap { $0 as? URL }.first { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }!
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: object.path)
    try Data("corrupt fixture object".utf8).write(to: object)
    do {
      try copiedRepository.verifyObjects()
      fatalError("accepted corrupted Git objects")
    } catch {}
    try CodexLibraryFiles.directory(original.appendingPathComponent(".git/objects/info"))
    try Data("/fixture/shared/objects\n".utf8).write(
      to: original.appendingPathComponent(".git/objects/info/alternates"))
    do {
      try CodexProfileMigration.materializeWorktree(
        source: wt, copy: home.appendingPathComponent("worktrees/test/repo"))
      fatalError("accepted shared Git object store")
    } catch {}
    let partial = base.appendingPathComponent("partial.jsonl")
    try Data("{\"x\":1}\n{partial".utf8).write(to: partial)
    try CodexProfileMigration.stableRollout(
      from: partial, to: base.appendingPathComponent("prefix.jsonl"))
    check(
      try String(contentsOf: base.appendingPathComponent("prefix.jsonl"), encoding: .utf8)
        == "{\"x\":1}\n")
    print(
      "PASS migration: live WAL backup, source preservation, verified rollout prefix, path rebasing, independent dirty worktree, credentials policy, inactive schedules, collision refusal"
    )
  }
}
