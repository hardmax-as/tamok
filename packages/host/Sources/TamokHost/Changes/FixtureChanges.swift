import Foundation

/// The Changes tab in fixture mode (`serve --fixtures`, TAM-23): "Refactor auth middleware" (fixture:auth) gets
/// a real, throwaway git repository with a bare origin, created inside the host's data directory (a fresh
/// /tmp directory in `scripts/e2e`), never in the user's repositories. Its branch `feat/auth` is one commit
/// ahead of origin and two ahead of main (README.md and docs/auth.md, the "Whole PR" view, TAM-54), and has
/// three changed files; its pull request comes from a recorded `gh pr view` (`FixtureGhRunner`).
/// `POST /fixtures/reset` seeds it again.
public final class FixtureWorktrees: Sendable {
  public static let sessionID = "fixture:auth"

  public let directory: URL
  private let runner: any CommandRunner
  private let git: String

  public init(directory: URL, runner: any CommandRunner = ProcessCommandRunner(), git: String = "/usr/bin/git") {
    self.directory = directory.appendingPathComponent("fixture-worktrees", isDirectory: true)
    self.runner = runner
    self.git = git
  }

  public var root: String {
    directory.appendingPathComponent("shop").path
  }

  /// The Changes service for fixture mode: fixture:auth reads this repository; other fixture sessions have
  /// folders that do not exist, so their tab says they are not a git worktree.
  public func service() -> ChangesService {
    let root = root
    return ChangesService(
      runner: runner,
      git: git,
      pullRequests: PullRequestDetailCache(runner: FixtureGhRunner(), lookups: .fixtures(), ghPath: "gh"),
      rootOverride: { $0 == Self.sessionID ? root : nil },
      // The throwaway repository is tiny, but on a hosted CI Mac with a Simulator running one git status took up to
      // 11 s. The fixture host runs only there and in local E2E; the default stays for every real worktree.
      gitReadLimit: .seconds(30)
    )
  }

  /// Deletes and recreates the repository and its origin.
  public func seed() async throws {
    try? FileManager.default.removeItem(at: directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let origin = directory.appendingPathComponent("origin.git").path
    try await run(directory.path, ["init", "-q", "--bare", "-b", "main", origin])
    try await run(directory.path, ["init", "-q", "-b", "main", root])
    for (key, value) in [
      ("user.name", "Tamok Fixture"), ("user.email", "fixture@example.com"), ("commit.gpgsign", "false"),
      ("core.hooksPath", "/dev/null"), ("remote.origin.url", origin),
      ("remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"),
    ] {
      try await run(root, ["config", key, value])
    }
    try write("src/middleware/auth.ts", Self.authBefore)
    try write("src/legacy/check.ts", "export const check = (user) => user != null\n")
    try write("README.md", "# shop\n")
    // An image and notes the transcript names, for the chat's previews (TAM-25). Committed: not a change.
    try FixtureAttachments.seed(root: root)
    try await run(root, ["add", "-A"])
    try await run(root, ["commit", "-q", "-m", "Initial shop"])
    try await run(root, ["push", "-q", "origin", "main"])
    try await run(root, ["remote", "set-head", "origin", "main"])
    try await run(root, ["switch", "-q", "-c", "feat/auth"])
    try write("README.md", "# shop\n\nAuth lives in src/middleware.\n")
    try write("docs/auth.md", "# Auth\n\nEvery route that needs a user goes through requireUser.\n")
    try await run(root, ["add", "-A"])
    try await run(root, ["commit", "-q", "-m", "Document the auth middleware"])
    try await run(root, ["push", "-q", "--set-upstream", "origin", "feat/auth"])
    try write("README.md", "# shop\n\nAuth lives in src/middleware.\nSessions use cookies.\n")
    try await run(root, ["commit", "-q", "-am", "Mention session cookies"])
    // Three changed files: one modified, one new, one deleted.
    try write("src/middleware/auth.ts", Self.authAfter)
    try write("src/middleware/session.ts", "export const cookieName = 'shop_session'\nexport const maxAge = 3600\n")
    try FileManager.default.removeItem(atPath: root + "/src/legacy/check.ts")
  }

  private func write(_ path: String, _ text: String) throws {
    let url = URL(fileURLWithPath: root).appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  private func run(_ directory: String, _ arguments: [String]) async throws {
    let request = CommandRequest(
      git, ["-C", directory] + arguments,
      timeout: .seconds(10),
      environment: ["GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0"]
    )
    let result = try await runner.run(request)
    guard result.status == 0 else {
      throw SourceError.commandFailed("git \(arguments.first ?? "")")
    }
  }

  static let authBefore = """
  export function requireUser(req, res, next) {
    if (!req.session.user) {
      return res.redirect('/login')
    }
    next()
  }
  """

  static let authAfter = """
  import { cookieName } from './session'

  // One middleware for every route that needs a signed-in user.
  export function requireUser(req, res, next) {
    const user = req.session?.user
    if (!user) {
      res.clearCookie(cookieName)
      return res.redirect('/login?next=' + encodeURIComponent(req.originalUrl))
    }
    req.user = user
    next()
  }
  """
}

/// Answers every `gh` call with the recorded `gh pr view` output (scrubbed; the same bytes as
/// `Tests/TamokHostTests/Fixtures/real/gh/pr-view.json`, checked by `ChangesFixtureModeTests`). Fixture mode only.
public struct FixtureGhRunner: CommandRunner {
  public static let recordedPullRequest = #"""
  {
    "baseRefName": "main",
    "isDraft": false,
    "number": 30,
    "state": "MERGED",
    "statusCheckRollup": [
      {
        "__typename": "CheckRun",
        "completedAt": "2026-11-28T10:51:20Z",
        "conclusion": "SUCCESS",
        "detailsUrl": "https://github.com/example/shop/actions/runs/1/job/1",
        "name": "swift",
        "startedAt": "2026-11-28T10:49:20Z",
        "status": "COMPLETED",
        "workflowName": "ci"
      },
      {
        "__typename": "CheckRun",
        "completedAt": "2026-11-28T10:49:16Z",
        "conclusion": "SKIPPED",
        "detailsUrl": "https://checks.example.com/proof",
        "name": "Proof",
        "startedAt": "2026-11-28T10:49:17Z",
        "status": "COMPLETED",
        "workflowName": ""
      }
    ],
    "title": "Refactor auth middleware",
    "url": "https://github.com/example/shop/pull/30"
  }
  """#

  public init() {}

  public func run(_: CommandRequest) async throws -> CommandResult {
    .ok(Self.recordedPullRequest)
  }
}
