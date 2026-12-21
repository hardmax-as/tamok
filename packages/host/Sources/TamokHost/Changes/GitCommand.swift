import Foundation

/// Runs git for the Changes tab (TAM-23) in one worktree, the only directory it ever gets.
///
/// Every call passes the argv directly (no shell), a timeout and an output cap, and settings that keep git
/// from running anything the repository's own config names: no fsmonitor hook, no external diff, no textconv
/// (the diff call adds `--no-ext-diff --no-textconv`). Pathspecs are literal (`GIT_LITERAL_PATHSPECS`), so a
/// file named `*` matches only itself. Reads add `--no-optional-locks`, so they never take the index lock
/// from the agent working in the same tree. The environment is complete (`GitEnvironment`): nothing inherited
/// can redirect git to another repository, index or config. Output is untrusted: callers parse it with caps and
/// never log it.
struct GitCommand: Sendable {
  enum Failure: Error, Equatable {
    /// git exited non-zero; `output` is the start of its stdout and stderr, kept on the host.
    case failed(status: Int32, output: String)
    case truncated
  }

  static let readTimeout: Duration = .seconds(5)
  static let writeTimeout: Duration = .seconds(60)

  let runner: any CommandRunner
  let git: String
  /// The worktree root (`git rev-parse --show-toplevel`), absolute.
  let root: String
  /// Every call's complete environment.
  var environment = GitEnvironment.make(controls)
  /// How long a read may take (`readTimeout`, longer in fixture mode).
  var readLimit = Self.readTimeout

  /// Set on every call, over the variables `GitEnvironment` keeps.
  static let controls = [
    "GIT_OPTIONAL_LOCKS": "0",
    "GIT_TERMINAL_PROMPT": "0",
    "GIT_LITERAL_PATHSPECS": "1",
    "GIT_PAGER": "cat",
    "GIT_EDITOR": "true",
    "GIT_ASKPASS": "true",
    "LC_ALL": "C",
  ]

  static let safety = ["-c", "core.fsmonitor=false", "-c", "core.quotepath=false", "-c", "color.ui=false"]

  /// The same command runner in the same worktree with `extra` variables over the environment (the commit box's
  /// temporary index: `GIT_INDEX_FILE`).
  func with(environment extra: [String: String]) -> GitCommand {
    var copy = self
    copy.environment.merge(extra) { _, new in new }
    return copy
  }

  /// Runs a read-only git command; throws unless the exit status is in `accept`.
  func read(
    _ arguments: [String],
    maxBytes: Int = 1024 * 1024,
    accept: Set<Int32> = [0],
    allowTruncation: Bool = false
  ) async throws -> CommandResult {
    let options = Options(
      maxBytes: maxBytes,
      accept: accept,
      allowTruncation: allowTruncation,
      timeout: readLimit
    )
    return try await run(["--no-optional-locks"] + arguments, options, stdin: nil)
  }

  /// Runs a git command that changes the repository (commit, add, push). Only from a user's tap.
  func write(_ arguments: [String], stdin: Data? = nil, timeout: Duration = Self.writeTimeout) async throws
    -> CommandResult
  {
    try await run(
      arguments,
      Options(maxBytes: 256 * 1024, accept: [0], allowTruncation: true, timeout: timeout),
      stdin: stdin
    )
  }

  private struct Options {
    var maxBytes: Int
    var accept: Set<Int32>
    var allowTruncation: Bool
    var timeout: Duration
  }

  private func run(_ arguments: [String], _ options: Options, stdin: Data?) async throws -> CommandResult {
    let request = CommandRequest(
      git, ["-C", root] + Self.safety + arguments,
      stdin: stdin,
      timeout: options.timeout,
      maxOutputBytes: options.maxBytes,
      environment: environment,
      inheritsEnvironment: false
    )
    let result = try await runner.run(request)
    guard options.accept.contains(result.status) else {
      let output = lossyUTF8(result.stdout.prefix(4096)) + "\n" + lossyUTF8(result.stderr.prefix(4096))
      throw Failure.failed(status: result.status, output: output)
    }
    if result.truncated, !options.allowTruncation {
      throw Failure.truncated
    }
    return result
  }

  /// The worktree root that contains `cwd`, or nil when `cwd` is not in a git work tree.
  static func worktreeRoot(
    cwd: String, runner: any CommandRunner, git: String, environment: [String: String] = GitEnvironment.make(controls)
  ) async -> String? {
    guard cwd.hasPrefix("/") else { return nil }
    let request = CommandRequest(
      git, ["-C", cwd] + safety + ["--no-optional-locks", "rev-parse", "--path-format=absolute", "--show-toplevel"],
      timeout: readTimeout,
      maxOutputBytes: 8 * 1024,
      environment: environment,
      inheritsEnvironment: false
    )
    guard let result = try? await runner.run(request), result.status == 0 else { return nil }
    let root = result.stdoutString.trimmingCharacters(in: .newlines)
    return root.hasPrefix("/") && !root.contains("\n") ? root : nil
  }
}

/// Checks a path a client sent before git sees it: relative, inside the worktree by its own spelling, no
/// control characters. The caller also requires it to be one the latest `git status` listed.
enum ChangesPath {
  static func isSafe(_ path: String) -> Bool {
    guard !path.isEmpty, path.count <= 1024, !path.hasPrefix("/"),
          !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
    else { return false }
    return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0.isEmpty }
  }
}
