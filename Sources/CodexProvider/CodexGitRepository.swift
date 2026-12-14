import CLibgit2
import Foundation

/// Local repository inspection only. No Git executable, hooks, credential helpers or network.
final class GitRepository {
  private let repo: OpaquePointer
  private static let initialized: Int32 = git_libgit2_init()
  struct Snapshot: Equatable {
    let head: String
    let status: [String: UInt32]
  }
  private final class StatusBox { var values: [String: UInt32] = [:] }
  init(_ path: URL) throws {
    _ = Self.initialized
    var pointer: OpaquePointer?
    try Self.check(git_repository_open(&pointer, path.path))
    guard let pointer else { throw CodexLauncherError("The Git repository could not be opened.") }
    repo = pointer
  }
  deinit { git_repository_free(repo) }
  var directory: URL { URL(fileURLWithPath: String(cString: git_repository_path(repo))) }
  var commonDirectory: URL { URL(fileURLWithPath: String(cString: git_repository_commondir(repo))) }
  func snapshot() throws -> Snapshot {
    var oid = git_oid()
    try Self.check(git_reference_name_to_id(&oid, repo, "HEAD"))
    let head = String(cString: git_oid_tostr_s(&oid))
    let box = StatusBox()
    var options = git_status_options()
    git_status_options_init(&options, UInt32(GIT_STATUS_OPTIONS_VERSION))
    options.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue
      | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue
      | GIT_STATUS_OPT_NO_REFRESH.rawValue
      | GIT_STATUS_OPT_INCLUDE_UNREADABLE.rawValue
    try Self.check(git_status_foreach_ext(repo, &options, { path, flags, context in
      guard let path, let context else { return -1 }
      Unmanaged<StatusBox>.fromOpaque(context).takeUnretainedValue().values[String(cString: path)] = flags
      return 0
    }, Unmanaged.passUnretained(box).toOpaque()))
    return Snapshot(head: head, status: box.values)
  }
  static func makeIndependentConfig(_ gitDirectory: URL) throws {
    _ = initialized
    var config: OpaquePointer?
    try check(git_config_open_ondisk(&config, gitDirectory.appendingPathComponent("config").path))
    defer { git_config_free(config) }
    try check(git_config_set_bool(config, "core.bare", 0))
    for key in ["core.worktree", "extensions.worktreeConfig"] {
      let code = git_config_delete_entry(config, key)
      if code != GIT_ENOTFOUND.rawValue { try check(code) }
    }
  }
  /// Read and hash every stored object; then traverse every reference's history and tree.
  func verifyObjects() throws {
    var odb: OpaquePointer?
    try Self.check(git_repository_odb(&odb, repo))
    guard let odb else { throw CodexLauncherError("Git objects could not be opened.") }
    defer { git_odb_free(odb) }
    try Self.check(git_odb_foreach(odb, { oid, context in
      guard let oid, let context else { return -1 }
      let database = OpaquePointer(context)
      var object: OpaquePointer?
      let code = git_odb_read(&object, database, oid)
      guard code == 0, let object else { return -1 }
      defer { git_odb_object_free(object) }
      var actual = git_oid()
      guard git_odb_hash(&actual, git_odb_object_data(object), git_odb_object_size(object), git_odb_object_type(object)) == 0,
        git_oid_equal(&actual, oid) == 1 else { return -1 }
      return 0
    }, UnsafeMutableRawPointer(odb)))
    var iterator: OpaquePointer?
    try Self.check(git_reference_iterator_new(&iterator, repo))
    defer { git_reference_iterator_free(iterator) }
    var walk: OpaquePointer?
    try Self.check(git_revwalk_new(&walk, repo))
    defer { git_revwalk_free(walk) }
    while true {
      var reference: OpaquePointer?
      let next = git_reference_next(&reference, iterator)
      if next == GIT_ITEROVER.rawValue { break }
      try Self.check(next)
      defer { git_reference_free(reference) }
      var object: OpaquePointer?
      try Self.check(git_reference_peel(&object, reference, GIT_OBJECT_ANY))
      defer { git_object_free(object) }
      if git_object_type(object) == GIT_OBJECT_COMMIT {
        try Self.check(git_revwalk_push(walk, git_object_id(object)))
      }
    }
    try Self.check(git_revwalk_push_head(walk))
    var oid = git_oid()
    while true {
      let next = git_revwalk_next(&oid, walk)
      if next == GIT_ITEROVER.rawValue { break }
      try Self.check(next)
      var commit: OpaquePointer?
      try Self.check(git_commit_lookup(&commit, repo, &oid))
      defer { git_commit_free(commit) }
      var tree: OpaquePointer?
      try Self.check(git_commit_tree(&tree, commit))
      defer { git_tree_free(tree) }
      try Self.check(git_tree_walk(tree, GIT_TREEWALK_PRE, { _, entry, context in
        guard let entry, let context else { return -1 }
        // Gitlinks point to a separate repository, which is rejected earlier for worktrees.
        if git_tree_entry_type(entry) == GIT_OBJECT_COMMIT { return 0 }
        return git_odb_exists(OpaquePointer(context), git_tree_entry_id(entry)) == 1 ? 0 : -1
      }, UnsafeMutableRawPointer(odb)))
    }
  }
  private static func check(_ code: Int32) throws {
    guard code >= 0 else {
      throw CodexLauncherError("Git metadata could not be verified. The source repository was preserved.")
    }
  }
}
