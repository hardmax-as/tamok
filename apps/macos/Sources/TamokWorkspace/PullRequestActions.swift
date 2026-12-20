import Foundation
import Observation
import TamokClient

/// Hard caps for PR/CI actions: how many runs one click touches and how much CI log text it handles.
nonisolated enum PullRequestActionLimits {
  static let maxRuns = 5
  static let maxPullRequestNumber = 100_000_000
  static let maxRunID = 1_000_000_000_000_000
  /// Tail of `gh run view --log-failed` kept per run; the rest of the stream is read and dropped.
  static let maxLogFetchBytes = 512 * 1024
  static let maxLogLinesPerRun = 1200
  static let maxClipboardCharacters = 64000
  static let maxAgentCharacters = 16000
}

/// Validates the only values that ever reach `gh` argv: positive bounded integers and hex commit IDs.
nonisolated enum PullRequestActionValidation {
  static func isPullRequestNumber(_ number: Int) -> Bool {
    number > 0 && number < PullRequestActionLimits.maxPullRequestNumber
  }

  static func isRunID(_ runID: Int) -> Bool {
    runID > 0 && runID < PullRequestActionLimits.maxRunID
  }

  /// A full 40- or 64-character lowercase hex object ID, or nil.
  static func commitSHA(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let lower = raw.lowercased()
    guard lower.count == 40 || lower.count == 64,
          lower.unicodeScalars.allSatisfy({ ("0" ... "9").contains($0) || ("a" ... "f").contains($0) })
    else { return nil }
    return lower
  }

  /// Run ID from `https://<host>/<owner>/<repo>/actions/runs/<digits>[/job/<digits>]`; nil for anything else.
  static func actionsRunID(from url: URL?) -> Int? {
    guard let url, url.scheme == "https" else { return nil }
    let parts = url.pathComponents.filter { $0 != "/" }
    guard let runs = parts.firstIndex(of: "runs"), runs >= 1, parts[runs - 1] == "actions",
          runs + 1 < parts.count
    else { return nil }
    let digits = parts[runs + 1]
    guard !digits.isEmpty, digits.count <= 16, digits.unicodeScalars.allSatisfy({ ("0" ... "9").contains($0) }),
          let value = Int(digits), isRunID(value)
    else { return nil }
    return value
  }
}

/// One explicit, user-clicked PR or CI action. Each case builds its own `gh` argv; nothing goes through a shell.
nonisolated enum PullRequestAction: Equatable, Sendable {
  enum Strategy: String, Equatable, Sendable {
    case merge
    case squash
    case rebase
  }

  case merge(number: Int, strategy: Strategy, headSHA: String?)
  case markReady(number: Int)
  case close(number: Int)
  case rerunFailed(runID: Int)
  case failedLog(runID: Int)

  /// The argv after the `gh` binary, or nil when an ID is out of range.
  var arguments: [String]? {
    switch self {
    case let .merge(number, strategy, headSHA):
      guard PullRequestActionValidation.isPullRequestNumber(number) else { return nil }
      var args = ["pr", "merge", String(number), "--\(strategy.rawValue)"]
      if let sha = PullRequestActionValidation.commitSHA(headSHA) {
        args += ["--match-head-commit", sha]
      }
      return args
    case let .markReady(number):
      return PullRequestActionValidation.isPullRequestNumber(number) ? ["pr", "ready", String(number)] : nil
    case let .close(number):
      return PullRequestActionValidation.isPullRequestNumber(number) ? ["pr", "close", String(number)] : nil
    case let .rerunFailed(runID):
      return PullRequestActionValidation.isRunID(runID) ? ["run", "rerun", String(runID), "--failed"] : nil
    case let .failedLog(runID):
      return PullRequestActionValidation.isRunID(runID) ? ["run", "view", String(runID), "--log-failed"] : nil
    }
  }

  var timeout: Duration {
    switch self {
    case .merge: .seconds(60)
    case .failedLog: .seconds(45)
    case .markReady, .close, .rerunFailed: .seconds(30)
    }
  }
}

extension PullRequestMergeStrategy {
  var actionStrategy: PullRequestAction.Strategy {
    switch self {
    case .merge: .merge
    case .squash: .squash
    case .rebase: .rebase
    }
  }

  /// Title of the inspector's Merge button (it opens a confirmation first).
  var buttonTitle: String {
    switch self {
    case .merge: "Merge Pull Request…"
    case .squash: "Squash and Merge…"
    case .rebase: "Rebase and Merge…"
    }
  }

  /// Verb shown in the merge confirmation, matching GitHub's own buttons.
  var confirmationVerb: String {
    switch self {
    case .merge: "Create a merge commit"
    case .squash: "Squash and merge"
    case .rebase: "Rebase and merge"
    }
  }
}

/// Outcome of one `gh` action; failure text is scrubbed to one short line.
nonisolated enum PullRequestActionResult: Equatable, Sendable {
  case succeeded(output: String, truncated: Bool)
  case failed(String)
}

nonisolated protocol PullRequestActionRunning: Sendable {
  func run(_ action: PullRequestAction, repository: String) async -> PullRequestActionResult
}

/// Runs one validated action through `gh` with argv only, a timeout and capped output.
nonisolated struct GhPullRequestActionRunner: PullRequestActionRunning {
  let ghPath: String

  static func installed() -> GhPullRequestActionRunner? {
    GhPullRequestDetailLookup.installed().map { Self(ghPath: $0.ghPath) }
  }

  @concurrent func run(_ action: PullRequestAction, repository: String) async -> PullRequestActionResult {
    guard LocalRepositories.directoryExists(repository) else { return .failed("Repository folder is missing.") }
    guard let arguments = action.arguments else { return .failed("Refused: invalid pull request or run ID.") }
    var spec = GhPullRequestDetailLookup.CommandSpec(
      binary: ghPath,
      arguments: arguments,
      environment: GhPullRequestDetailLookup.environment(),
      currentDirectory: repository,
      timeout: action.timeout
    )
    if case .failedLog = action {
      spec.maxStdoutBytes = PullRequestActionLimits.maxLogFetchBytes
      spec.keepStdoutTail = true
    } else {
      spec.maxStdoutBytes = 64 * 1024
    }
    guard let output = GhPullRequestDetailLookup.run(spec) else { return .failed("gh timed out or could not start.") }
    let stdout = WorktreeDiffScrubber.decodeUTF8Lossy(output.stdout)
    guard output.status == 0 else {
      let stderr = WorktreeDiffScrubber.decodeUTF8Lossy(output.stderr)
      let message = [stderr, stdout].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty } ?? "gh exited with status \(output.status)."
      return .failed(WorktreeDiffScrubber.scrubSingleLine(message, limit: 240))
    }
    return .succeeded(output: stdout, truncated: output.stdoutTruncated)
  }
}

/// Turns untrusted `gh run view --log-failed` output into bounded plain text for the clipboard or an agent.
nonisolated enum FailedLogFormatter {
  static func section(runID: Int, raw: String, truncated: Bool) -> String {
    let plain = VTSanitizer.plainText(raw)
    var lines = plain.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    while lines.last?.isEmpty == true {
      lines.removeLast()
    }
    var dropped = truncated
    if lines.count > PullRequestActionLimits.maxLogLinesPerRun {
      lines = Array(lines.suffix(PullRequestActionLimits.maxLogLinesPerRun))
      dropped = true
    }
    let header = "=== Failed CI log: run \(runID)\(dropped ? " (earlier lines omitted)" : "") ==="
    let body = lines.isEmpty ? "(gh returned no failed-step log for this run)" : lines.joined(separator: "\n")
    return header + "\n" + body
  }

  /// Joins sections and keeps the tail within `limit` characters, where the failure usually is.
  static func combine(_ sections: [String], limit: Int) -> String {
    let joined = sections.joined(separator: "\n\n")
    guard joined.count > limit, limit > 0 else { return joined }
    let notice = "[Log truncated to the last \(limit) characters]\n"
    let tail = joined.suffix(max(0, limit - notice.count))
    let lineStart = tail.firstIndex(of: "\n").map { tail.index(after: $0) } ?? tail.startIndex
    return notice + tail[lineStart...]
  }

  /// Prefixes the log with a short instruction header for an agent prompt (inserted, never submitted).
  static func agentPrompt(pullRequest number: Int, log: String) -> String {
    let body = combine([log], limit: PullRequestActionLimits.maxAgentCharacters)
    return "CI failed on PR #\(number). Failed job logs below; please investigate and fix:\n\n" + body
  }
}

/// Explicit-tap PR/CI actions for the inspector. Never runs anything on its own.
@Observable
final class PullRequestActionStore {
  enum Kind: Equatable {
    case merge
    case markReady
    case close
    case rerun
    case logs
  }

  enum Feedback: Equatable {
    case success(String)
    case failure(String)
  }

  private(set) var running: Kind?
  private(set) var feedback: Feedback?
  /// Last fetched failed log, keyed by run IDs so a newer CI run never reuses stale text.
  private(set) var failedLog: (runIDs: [Int], text: String)?
  @ObservationIgnored private let runner: (any PullRequestActionRunning)?

  init(runner: (any PullRequestActionRunning)? = GhPullRequestActionRunner.installed()) {
    self.runner = runner
  }

  var canRun: Bool {
    runner != nil
  }

  func dismissFeedback() {
    feedback = nil
  }

  @discardableResult
  func merge(_ detail: PullRequestDetail, repository: String, strategy: PullRequestMergeStrategy) async -> Bool {
    guard detail.state == .open else { return fail("Only an open, ready pull request can be merged.") }
    let action = PullRequestAction.merge(
      number: detail.number, strategy: strategy.actionStrategy, headSHA: detail.headRefOid
    )
    return await perform(.merge, action, repository: repository, success: "Merged PR #\(detail.number).")
  }

  @discardableResult
  func markReady(_ detail: PullRequestDetail, repository: String) async -> Bool {
    guard detail.state == .draft else { return fail("Only a draft pull request can be marked ready.") }
    return await perform(
      .markReady, .markReady(number: detail.number), repository: repository,
      success: "PR #\(detail.number) is ready for review."
    )
  }

  @discardableResult
  func close(_ detail: PullRequestDetail, repository: String) async -> Bool {
    guard detail.state == .open || detail.state == .draft else { return fail("This pull request is not open.") }
    return await perform(
      .close, .close(number: detail.number), repository: repository, success: "Closed PR #\(detail.number)."
    )
  }

  @discardableResult
  func rerunFailedJobs(_ detail: PullRequestDetail, repository: String) async -> Bool {
    let runs = detail.failedRunIDs
    guard !runs.isEmpty else { return fail("No failed GitHub Actions runs to re-run.") }
    guard running == nil, let runner else { return false }
    running = .rerun
    defer { running = nil }
    for runID in runs {
      if case let .failed(message) = await runner.run(.rerunFailed(runID: runID), repository: repository) {
        return fail(message)
      }
    }
    feedback = .success("Re-running failed jobs in \(runs.count) run\(runs.count == 1 ? "" : "s").")
    return true
  }

  /// Fetches failed-step logs for every failing run (capped) and returns clipboard-sized text.
  func fetchFailedLogs(_ detail: PullRequestDetail, repository: String) async -> String? {
    let runs = detail.failedRunIDs
    if let cached = failedLog, cached.runIDs == runs, !runs.isEmpty {
      return cached.text
    }
    guard !runs.isEmpty else {
      fail("No failed GitHub Actions runs with logs.")
      return nil
    }
    guard running == nil, let runner else { return nil }
    running = .logs
    defer { running = nil }
    var sections: [String] = []
    for runID in runs {
      switch await runner.run(.failedLog(runID: runID), repository: repository) {
      case let .succeeded(output, truncated):
        sections.append(FailedLogFormatter.section(runID: runID, raw: output, truncated: truncated))
      case let .failed(message):
        fail(message)
        return nil
      }
    }
    let text = FailedLogFormatter.combine(sections, limit: PullRequestActionLimits.maxClipboardCharacters)
    failedLog = (runs, text)
    return text
  }

  func noteCopiedLogs(characters: Int) {
    feedback = .success("Copied failed CI logs (\(characters) characters).")
  }

  func note(_ value: Feedback) {
    feedback = value
  }

  private func perform(
    _ kind: Kind, _ action: PullRequestAction, repository: String, success: String
  ) async -> Bool {
    guard running == nil, let runner else { return false }
    running = kind
    defer { running = nil }
    switch await runner.run(action, repository: repository) {
    case .succeeded:
      feedback = .success(success)
      failedLog = nil
      return true
    case let .failed(message):
      return fail(message)
    }
  }

  @discardableResult
  private func fail(_ message: String) -> Bool {
    feedback = .failure(message)
    return false
  }
}
