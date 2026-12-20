import Foundation
@testable import TamokHost
import TamokProtocol

/// A throwaway git repository under /tmp for the Changes tests (TAM-23). Never touches a real repository:
/// every path is inside `/tmp/tamok-changes-tests-<uuid>`, and the user's global git config is ignored while
/// seeding. Local config turns off signing and hooks, so commits never wait on a key or a prompt.
struct ThrowawayRepo {
  let base: URL
  let root: String
  let origin: String

  static func make(branch: String = "feat/x", withOrigin: Bool = true) async throws -> ThrowawayRepo {
    let base = URL(fileURLWithPath: "/tmp/tamok-changes-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let repo = ThrowawayRepo(
      base: base,
      root: base.appendingPathComponent("repo").path,
      origin: base.appendingPathComponent("origin.git").path
    )
    try await repo.git(["init", "-q", "-b", "main", repo.root], in: base.path)
    for (key, value) in [
      ("user.name", "Tamok Test"), ("user.email", "test@example.com"), ("commit.gpgsign", "false"),
      ("core.hooksPath", "/dev/null"),
    ] {
      try await repo.git(["config", key, value])
    }
    try repo.write("a.txt", "one\ntwo\nthree\n")
    try repo.write("old.txt", "old\n")
    try repo.write("gone.txt", "gone\n")
    try await repo.git(["add", "-A"])
    try await repo.git(["commit", "-q", "-m", "init"])
    if withOrigin {
      try await repo.git(["init", "-q", "--bare", "-b", "main", repo.origin], in: base.path)
      try await repo.git(["remote", "add", "origin", repo.origin])
      try await repo.git(["push", "-q", "origin", "main"])
      try await repo.git(["remote", "set-head", "origin", "main"])
    }
    if branch != "main" {
      try await repo.git(["switch", "-q", "-c", branch])
    }
    return repo
  }

  func write(_ path: String, _ text: String) throws {
    let url = URL(fileURLWithPath: root).appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func remove(_ path: String) throws {
    try FileManager.default.removeItem(atPath: root + "/" + path)
  }

  @discardableResult
  func git(_ arguments: [String], in directory: String? = nil) async throws -> String {
    let request = CommandRequest(
      "/usr/bin/git", ["-C", directory ?? root] + arguments,
      timeout: .seconds(20),
      environment: ["GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0"]
    )
    let result = try await ProcessCommandRunner().run(request)
    guard result.status == 0 else {
      throw SourceError.commandFailed("git \(arguments.joined(separator: " ")): \(lossyUTF8(result.stderr))")
    }
    return result.stdoutString
  }

  /// The files of the last commit, sorted.
  func lastCommitFiles() async throws -> [String] {
    try await git(["show", "--name-only", "--no-renames", "--format=", "HEAD"]).split(separator: "\n").map(String.init)
      .sorted()
  }

  func head() async throws -> String {
    try await git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func remoteHead(_ branch: String) async throws -> String? {
    let out = try await git(["--git-dir", origin, "for-each-ref", "--format=%(objectname)", "refs/heads/\(branch)"])
    let value = out.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
  }

  func session(id: String = "zmx:repo", cwd: String? = nil, branch: String? = "feat/x") -> SessionSummary {
    SessionSummary(
      id: id, title: "t", agent: "claude", source: "zmx", cwd: cwd ?? root, state: .idle, statusSource: .hook,
      updatedAt: Date(), branch: branch
    )
  }

  func reader() -> WorktreeReader {
    WorktreeReader(git: GitCommand(runner: ProcessCommandRunner(), git: "/usr/bin/git", root: root))
  }

  func delete() {
    try? FileManager.default.removeItem(at: base)
  }
}
