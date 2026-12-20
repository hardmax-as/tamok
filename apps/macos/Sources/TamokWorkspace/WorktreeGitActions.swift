import Darwin
import Foundation
import Synchronization

/// Snapshot of a local Git worktree's commit/push readiness, read without touching the network.
nonisolated struct WorktreeGitStatus: Equatable, Sendable {
  let branch: String?
  let isDetachedHead: Bool
  let upstream: String?
  let aheadCount: Int
  let behindCount: Int
  let stagedCount: Int
  let unstagedCount: Int
  let untrackedCount: Int
  let hasRemote: Bool
  let latestCommitSubject: String?

  var isDefaultBranch: Bool {
    guard let branch else { return false }
    return ["main", "master"].contains(branch)
  }

  var hasWorkingChanges: Bool {
    stagedCount + unstagedCount + untrackedCount > 0
  }

  var canCommitStageAll: Bool {
    hasWorkingChanges
  }

  var canCommitStagedOnly: Bool {
    stagedCount > 0
  }

  var canPush: Bool {
    guard let branch, !branch.isEmpty, !isDetachedHead, hasRemote else { return false }
    return upstream == nil || aheadCount > 0
  }

  var canOpenPullRequest: Bool {
    guard let branch, !branch.isEmpty, !isDetachedHead, !isDefaultBranch, hasRemote else { return false }
    return true
  }
}

/// Explicit, user-triggered Git commit, push, and GitHub PR actions for Tamok Workspace.
/// Never auto-commits, never force-pushes, and never bypasses repository hooks (`--no-verify`).
nonisolated enum WorktreeGitActions {
  private static let keptEnvKeys: Set<String> = [
    "HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR", "SSH_AUTH_SOCK", "GNUPGHOME",
    "GH_CONFIG_DIR", "XDG_CONFIG_HOME", "__CF_USER_TEXT_ENCODING",
  ]

  @concurrent
  static func readStatusAsync(root: String) async -> WorktreeGitStatus? {
    readStatus(root: root)
  }

  @concurrent
  static func commitAsync(root: String, message: String, stageAll: Bool) async throws -> ActionOutcome {
    try commit(root: root, message: message, stageAll: stageAll)
  }

  @concurrent
  static func pushAsync(
    root: String,
    branch: String,
    hasUpstream: Bool,
    allowProtectedBranch: Bool = false
  ) async throws -> ActionOutcome {
    try push(root: root, branch: branch, hasUpstream: hasUpstream, allowProtectedBranch: allowProtectedBranch)
  }

  @concurrent
  static func createPullRequestAsync(
    root: String, title: String, body: String, baseBranch: String?, draft: Bool
  ) async throws -> ActionOutcome {
    try createPullRequest(root: root, title: title, body: body, baseBranch: baseBranch, draft: draft)
  }

  static func readStatus(root: String) -> WorktreeGitStatus? {
    guard let output = WorktreeDiffGit.run(
      root: root,
      arguments: ["status", "--porcelain=v2", "--branch"]
    ), let text = String(data: output.data, encoding: .utf8) else {
      return nil
    }
    let remoteOut = WorktreeDiffGit.run(root: root, arguments: ["remote"])
    let hasRemote = remoteOut.flatMap { String(data: $0.data, encoding: .utf8) }?
      .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    let subjectOut = WorktreeDiffGit.run(root: root, arguments: ["log", "-1", "--pretty=%s"])
    let subject = subjectOut.flatMap { String(data: $0.data, encoding: .utf8) }?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return parsePorcelainV2(
      text,
      hasRemote: hasRemote,
      latestCommitSubject: subject?.isEmpty == true ? nil : subject
    )
  }

  static func parsePorcelainV2(
    _ output: String,
    hasRemote: Bool,
    latestCommitSubject: String? = nil
  ) -> WorktreeGitStatus {
    var parser = PorcelainV2Parser()
    for line in output.split(whereSeparator: \.isNewline) {
      parser.consume(line)
    }
    return parser.finish(hasRemote: hasRemote, latestCommitSubject: latestCommitSubject)
  }

  static func commit(root: String, message: String, stageAll: Bool) throws -> ActionOutcome {
    let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty, !cleaned.utf8.contains(0) else { throw ActionError.invalidMessage }
    if stageAll {
      let addResult = runTool(
        executable: "/usr/bin/git",
        arguments: ["-C", root, "add", "-A"],
        timeout: .seconds(20)
      )
      guard addResult.status == 0 else {
        throw ActionError.commandFailed(readableError(addResult, fallback: "Could not stage changes."))
      }
    }
    if let status = readStatus(root: root), status.stagedCount == 0 {
      throw ActionError.nothingToCommit
    }
    let commitResult = runTool(
      executable: "/usr/bin/git",
      arguments: ["-C", root, "commit", "-F", "-"],
      stdin: Data((cleaned + "\n").utf8),
      timeout: .seconds(30)
    )
    guard commitResult.status == 0 else {
      throw ActionError.commandFailed(readableError(commitResult, fallback: "Commit failed."))
    }
    let shortSha = WorktreeDiffGit.run(root: root, arguments: ["rev-parse", "--short", "HEAD"])
      .flatMap { String(data: $0.data, encoding: .utf8) }?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let firstLine = cleaned.split(whereSeparator: \.isNewline).first.map(String.init) ?? cleaned
    let label = shortSha.map { "Committed \($0)" } ?? "Committed changes"
    return ActionOutcome(summary: label, detail: firstLine, url: nil)
  }

  static func push(
    root: String,
    branch: String,
    hasUpstream: Bool,
    allowProtectedBranch: Bool = false
  ) throws -> ActionOutcome {
    guard isValidBranchName(branch) else { throw ActionError.invalidBranch }
    let repoDefault = defaultBranch(root: root)
    if !allowProtectedBranch, isProtectedBranch(branch, defaultBranch: repoDefault) {
      throw ActionError.protectedBranch(branch)
    }
    let expectedMerge = "refs/heads/\(branch)"
    if let configuredMerge = configuredMergeRef(root: root, branch: branch), configuredMerge != expectedMerge {
      throw ActionError.mismatchedUpstream(branch: branch, mergeRef: configuredMerge)
    }
    let refspec = "\(expectedMerge):\(expectedMerge)"
    var args = ["-C", root, "-c", "push.default=simple", "-c", "remote.origin.mirror=false", "push"]
    if !hasUpstream {
      args.append("-u")
    }
    args += ["origin", refspec]
    let result = runTool(executable: "/usr/bin/git", arguments: args, timeout: .seconds(45))
    guard result.status == 0 else {
      throw ActionError.commandFailed(readableError(result, fallback: "Push failed."))
    }
    return ActionOutcome(summary: "Pushed \(branch)", detail: nil, url: nil)
  }

  static func createPullRequest(
    root: String, title: String, body: String, baseBranch: String?, draft: Bool, ghPath: String? = nil
  ) throws -> ActionOutcome {
    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedTitle.isEmpty, !trimmedTitle.utf8.contains(0) else { throw ActionError.invalidMessage }
    guard let gh = ghPath ?? findGh() else { throw ActionError.ghNotInstalled }
    var args = ["pr", "create", "--title", trimmedTitle, "--body", body]
    if let base = baseBranch?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty, isValidBranchName(base) {
      args += ["--base", base]
    }
    if draft {
      args.append("--draft")
    }
    let result = runTool(executable: gh, arguments: args, cwd: root, timeout: .seconds(45))
    guard result.status == 0 else {
      throw ActionError.commandFailed(readableError(result, fallback: "Could not create pull request."))
    }
    let url = firstURL(in: result.stdout) ?? firstURL(in: result.stderr)
    return ActionOutcome(
      summary: draft ? "Draft PR opened" : "Pull request opened", detail: url?.absoluteString, url: url
    )
  }

  static func findGh(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
    let fm = FileManager.default
    var candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
    if let path = environment["PATH"] {
      for dir in path.split(separator: ":") {
        candidates.append("\(dir)/gh")
      }
    }
    return candidates.first { fm.isExecutableFile(atPath: $0) }
  }

  static func isValidBranchName(_ branch: String) -> Bool {
    guard !branch.isEmpty, !branch.hasPrefix("-"), branch.utf8.count <= 255 else { return false }
    return branch.utf8.allSatisfy { $0 > 32 && $0 != 127 }
  }

  private static func firstURL(in text: String) -> URL? {
    for token in text.split(whereSeparator: \.isWhitespace) {
      let raw = String(token)
      if raw.hasPrefix("https://") || raw.hasPrefix("http://"), let url = URL(string: raw) {
        return url
      }
    }
    return nil
  }

  private static func readableError(_ result: RunResult, fallback: String) -> String {
    let raw = [result.stderr, result.stdout]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty } ?? fallback
    return WorktreeDiffScrubber.scrubSingleLine(raw, limit: 220)
  }

  private static func toolEnvironment() -> [String: String] {
    var env = ProcessInfo.processInfo.environment.filter { keptEnvKeys.contains($0.key) }
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_PAGER"] = "cat"
    env["GIT_EDITOR"] = "true"
    env["LC_ALL"] = "C"
    return env
  }

  private static func runTool(
    executable: String, arguments: [String], cwd: String? = nil, stdin: Data? = nil, timeout: Duration
  ) -> RunResult {
    let process = Process()
    let stdoutPipe = ProcessLaunch.pipe()
    let stderrPipe = ProcessLaunch.pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let cwd {
      process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
    }
    process.environment = toolEnvironment()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    let stdinPipe = stdin != nil ? ProcessLaunch.pipe() : nil
    process.standardInput = stdinPipe ?? FileHandle.nullDevice
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do { try process.run() } catch { return RunResult(status: 127, stdout: "", stderr: error.localizedDescription) }
    if let stdin, let stdinPipe {
      try? stdinPipe.fileHandleForWriting.write(contentsOf: stdin)
      try? stdinPipe.fileHandleForWriting.close()
    }
    return collectOutput(process: process, stdout: stdoutPipe, stderr: stderrPipe, exited: exited, timeout: timeout)
  }

  private static func collectOutput(
    process: Process, stdout: Pipe, stderr: Pipe, exited: DispatchSemaphore, timeout: Duration
  ) -> RunResult {
    let outBox = LockedData()
    let errBox = LockedData()
    let group = DispatchGroup()
    drain(pipe: stdout, into: outBox, group: group)
    drain(pipe: stderr, into: errBox, group: group)
    let ms = max(1000, Int(timeout.components.seconds * 1000))
    guard exited.wait(timeout: .now() + .milliseconds(ms)) == .success else {
      process.terminate()
      _ = exited.wait(timeout: .now() + .milliseconds(500))
      return RunResult(status: 124, stdout: "", stderr: "Command timed out.")
    }
    _ = group.wait(timeout: .now() + .seconds(2))
    let outText = outBox.utf8String()
    let errText = errBox.utf8String()
    return RunResult(status: process.terminationStatus, stdout: outText, stderr: errText)
  }

  private static func drain(pipe: Pipe, into box: LockedData, group: DispatchGroup) {
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      box.set(data)
      group.leave()
    }
  }
}

final nonisolated class LockedData: Sendable {
  private let storage = Mutex(Data())

  func set(_ value: Data) {
    storage.withLock { $0 = value }
  }

  func utf8String() -> String {
    storage.withLock { String(data: $0, encoding: .utf8) ?? "" }
  }
}

nonisolated extension WorktreeGitActions {
  enum ActionError: LocalizedError, Equatable, Sendable {
    case invalidMessage
    case invalidBranch
    case protectedBranch(String)
    case mismatchedUpstream(branch: String, mergeRef: String)
    case nothingToCommit
    case ghNotInstalled
    case commandFailed(String)

    var errorDescription: String? {
      switch self {
      case .invalidMessage: "Enter a commit message first."
      case .invalidBranch: "Switch to a named branch before pushing or opening a PR."
      case let .protectedBranch(branch):
        "Confirm directly before pushing to protected default branch '\(branch)'."
      case let .mismatchedUpstream(branch, mergeRef):
        "Refused push: branch '\(branch)' tracks '\(mergeRef)' instead of 'refs/heads/\(branch)'."
      case .nothingToCommit: "There are no changes ready to commit."
      case .ghNotInstalled: "GitHub CLI (gh) was not found. Install gh and run `gh auth login`."
      case let .commandFailed(detail): detail
      }
    }
  }

  struct ActionOutcome: Equatable, Sendable {
    let summary: String
    let detail: String?
    let url: URL?
  }

  struct RunResult: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
  }
}
