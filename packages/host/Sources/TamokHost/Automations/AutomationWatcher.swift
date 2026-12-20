#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
import TamokProtocol

/// Runs argv-only commands with close-on-exec pipes, concurrent stdout/stderr draining, bounded output, and timeout.
public struct AutomationProcessRunner: CommandRunner {
  public init() {}

  public func run(_ request: CommandRequest) async throws -> CommandResult {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        continuation.resume(with: Self.execute(request))
      }
    }
  }

  private struct PipeStreamState {
    let fd: Int32
    let limit: Int
    var data = Data()
    var truncated = false
    var closed = false

    mutating func readOnce(buffer: inout [UInt8]) {
      while true {
        let count = PlatformC.read(fd, &buffer, buffer.count)
        if count < 0, errno == EINTR {
          continue
        }
        if count <= 0 {
          closed = true
          return
        }
        let room = limit - data.count
        if room <= 0 {
          truncated = true
        } else if count > room {
          data.append(contentsOf: buffer.prefix(room))
          truncated = true
        } else {
          data.append(contentsOf: buffer.prefix(count))
        }
        return
      }
    }
  }

  private static func execute(_ request: CommandRequest) -> Result<CommandResult, any Error> {
    let process = Process()
    let outPipe = AutomationProcessLaunch.pipe()
    let errPipe = AutomationProcessLaunch.pipe()
    defer {
      try? outPipe.fileHandleForWriting.close()
      try? errPipe.fileHandleForWriting.close()
      try? outPipe.fileHandleForReading.close()
      try? errPipe.fileHandleForReading.close()
    }
    configure(process: process, request: request, outPipe: outPipe, errPipe: errPipe)
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do {
      try process.run()
    } catch {
      return .failure(CommandRunnerError.launchFailed((request.executable as NSString).lastPathComponent))
    }
    try? outPipe.fileHandleForWriting.close()
    try? errPipe.fileHandleForWriting.close()
    let deadline = ContinuousClock.now + request.timeout
    let drained = drainBoth(
      outFD: outPipe.fileHandleForReading.fileDescriptor,
      errFD: errPipe.fileHandleForReading.fileDescriptor,
      outLimit: request.maxOutputBytes,
      errLimit: min(request.maxOutputBytes, 32 * 1024),
      deadline: deadline
    )
    if drained.timedOut || exited.wait(timeout: .now() + .milliseconds(500)) != .success {
      terminate(process, exited: exited)
      return .failure(CommandRunnerError.timedOut((request.executable as NSString).lastPathComponent))
    }
    return .success(CommandResult(
      status: process.terminationStatus, stdout: drained.stdout, stderr: drained.stderr, truncated: drained.truncated
    ))
  }

  private static func configure(process: Process, request: CommandRequest, outPipe: Pipe, errPipe: Pipe) {
    process.executableURL = URL(fileURLWithPath: request.executable)
    process.arguments = request.arguments
    if let dir = request.currentDirectory {
      process.currentDirectoryURL = URL(fileURLWithPath: dir, isDirectory: true)
    }
    process.environment = request.inheritsEnvironment
      ? ProcessInfo.processInfo.environment.merging(request.environment) { _, new in new }
      : request.environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = outPipe
    process.standardError = errPipe
  }

  private struct DrainResult {
    var stdout: Data
    var stderr: Data
    var truncated: Bool
    var timedOut: Bool
  }

  private static func drainBoth(
    outFD: Int32, errFD: Int32, outLimit: Int, errLimit: Int, deadline: ContinuousClock.Instant
  ) -> DrainResult {
    var out = PipeStreamState(fd: outFD, limit: outLimit)
    var err = PipeStreamState(fd: errFD, limit: errLimit)
    var buffer = [UInt8](repeating: 0, count: 8192)
    while !out.closed || !err.closed {
      if deadline - ContinuousClock.now <= .zero {
        return DrainResult(stdout: out.data, stderr: err.data, truncated: true, timedOut: true)
      }
      var fds = [
        pollfd(fd: out.closed ? -1 : out.fd, events: Int16(POLLIN), revents: 0),
        pollfd(fd: err.closed ? -1 : err.fd, events: Int16(POLLIN), revents: 0),
      ]
      let ready = poll(&fds, nfds_t(fds.count), 100)
      if ready == 0 || (ready < 0 && errno == EINTR) {
        continue
      }
      if ready < 0 {
        break
      }
      if !out.closed, fds[0].revents != 0 {
        out.readOnce(buffer: &buffer)
      }
      if !err.closed, fds[1].revents != 0 {
        err.readOnce(buffer: &buffer)
      }
    }
    return DrainResult(
      stdout: out.data, stderr: err.data, truncated: out.truncated || err.truncated, timedOut: false
    )
  }

  private static func terminate(_ process: Process, exited: DispatchSemaphore) {
    if process.isRunning {
      process.terminate()
      if exited.wait(timeout: .now() + .milliseconds(300)) != .success, process.isRunning {
        kill(process.processIdentifier, SIGKILL)
      }
    }
  }
}

/// One deduplicated external GitHub event observed by `AutomationWatcher` (`TAM-249`).
public struct AutomationWatchEvent: Equatable, Sendable {
  public var eventIDs: [String]
  public var summary: String
  public var untrustedContext: String

  public init(eventIDs: [String], summary: String, untrustedContext: String) {
    self.eventIDs = eventIDs
    self.summary = summary
    self.untrustedContext = untrustedContext
  }
}

/// Optional local `gh` watcher for PR review comments and CI failures. Respects `GitHubLookups` opt-in
/// and refuses to execute `gh` in uncataloged or mismatched repository directories.
public struct AutomationWatcher: Sendable {
  public enum PollResult: Equatable, Sendable {
    case notApplicable
    case disabledByOptIn
    case unavailable(String)
    case noNewEvents
    case event(AutomationWatchEvent)
  }

  public static let maxOutputBytes = 256 * 1024
  private static let ghEnvironment = ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"]
  private static let keptHostEnvironmentKeys: Set<String> = GitEnvironment.kept.union([
    "GH_TOKEN", "GITHUB_TOKEN", "GH_CONFIG_DIR", "GH_HOST",
    "XDG_CONFIG_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME",
  ])

  private let runner: any CommandRunner
  private let lookups: GitHubLookups
  private let ghPath: String?
  private let isCatalogRepo: (@Sendable (String) async -> Bool)?
  private let ghSubprocessEnvironment: [String: String]

  public init(
    runner: any CommandRunner = AutomationProcessRunner(),
    lookups: GitHubLookups,
    ghPath: String? = PullRequestProvider.findGh(),
    isCatalogRepo: (@Sendable (String) async -> Bool)? = nil,
    hostEnvironment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    self.runner = runner
    self.lookups = lookups
    self.ghPath = ghPath
    self.isCatalogRepo = isCatalogRepo
    ghSubprocessEnvironment = Self.sanitizedGhEnvironment(from: hostEnvironment)
  }

  /// Allowlisted `gh` environment: excludes `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY`,
  /// `GIT_ALTERNATE_OBJECT_DIRECTORIES`, `GIT_CONFIG_*`, and `GH_REPO` so `gh` always inspects `currentDirectory`.
  public static func sanitizedGhEnvironment(
    from host: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    host.filter { keptHostEnvironmentKeys.contains($0.key) }.merging(ghEnvironment) { _, control in control }
  }

  /// True when the rule uses a GitHub watcher and host-level `githubLookups` opt-in is enabled.
  public var isGitHubOptInEnabled: Bool {
    lookups.isAllowed
  }

  public func poll(rule: AutomationRule, seenIDs: Set<String>) async -> PollResult {
    switch rule.trigger {
    case .intervalMinutes, .dailyAt:
      return .notApplicable
    case let .prReviewComments(repoPath):
      if let rejection = await checkPreconditions(ruleRepo: rule.repoPath, triggerRepo: repoPath) {
        return rejection
      }
      guard let ghPath else { return .unavailable("GitHub CLI (gh) is not installed.") }
      return await pollPRComments(ghPath: ghPath, repoPath: repoPath, seenIDs: seenIDs)
    case let .ciFailure(repoPath):
      if let rejection = await checkPreconditions(ruleRepo: rule.repoPath, triggerRepo: repoPath) {
        return rejection
      }
      guard let ghPath else { return .unavailable("GitHub CLI (gh) is not installed.") }
      return await pollCIFailures(ghPath: ghPath, repoPath: repoPath, seenIDs: seenIDs)
    }
  }

  private func checkPreconditions(ruleRepo: String, triggerRepo: String) async -> PollResult? {
    guard lookups.isAllowed else { return .disabledByOptIn }
    guard let normalizedRule = AutomationSafety.normalizeRepoPath(ruleRepo),
          let normalizedTrigger = AutomationSafety.normalizeRepoPath(triggerRepo),
          normalizedRule == normalizedTrigger
    else {
      return .unavailable("Watcher repository path must match the rule's repository path.")
    }
    if let isCatalogRepo, await !isCatalogRepo(normalizedTrigger) {
      return .unavailable("Repository '\(normalizedTrigger)' is not a git repository in this host's catalog.")
    }
    return nil
  }

  private static let trustedAuthorAssociations: Set<String> = ["OWNER", "MEMBER", "COLLABORATOR"]

  private func pollPRComments(ghPath: String, repoPath: String, seenIDs: Set<String>) async -> PollResult {
    let request = CommandRequest(
      ghPath,
      [
        "pr", "list", "--state", "open", "--limit", "10",
        "--json", "number,title,headRefName,url,isCrossRepository,comments,reviews",
      ],
      timeout: .seconds(10),
      maxOutputBytes: Self.maxOutputBytes,
      environment: ghSubprocessEnvironment,
      inheritsEnvironment: false,
      currentDirectory: repoPath
    )
    guard let result = try? await runner.run(request), result.status == 0, !result.truncated else {
      return .unavailable("Could not read open PR comments through gh.")
    }
    guard let event = Self.parsePRCommentEvent(result.stdout, seenIDs: seenIDs) else {
      return .noNewEvents
    }
    return .event(event)
  }

  private func pollCIFailures(ghPath: String, repoPath: String, seenIDs: Set<String>) async -> PollResult {
    let request = CommandRequest(
      ghPath,
      [
        "run", "list", "--status", "failure", "--limit", "10",
        "--json", "databaseId,name,headBranch,displayTitle,conclusion,url,updatedAt",
      ],
      timeout: .seconds(10),
      maxOutputBytes: Self.maxOutputBytes,
      environment: ghSubprocessEnvironment,
      inheritsEnvironment: false,
      currentDirectory: repoPath
    )
    guard let result = try? await runner.run(request), result.status == 0, !result.truncated else {
      return .unavailable("Could not read CI runs through gh.")
    }
    guard let event = Self.parseCIFailureEvent(result.stdout, seenIDs: seenIDs) else {
      return .noNewEvents
    }
    return .event(event)
  }

  static func parsePRCommentEvent(_ data: Data, seenIDs: Set<String>) -> AutomationWatchEvent? {
    guard let prs = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
    var newIDs: [String] = []
    var snippets: [String] = []
    var prNumbers: [Int] = []
    for pr in prs.prefix(10) {
      guard let number = (pr["number"] as? NSNumber)?.intValue, number > 0 else { continue }
      // Never trigger automations on fork pull requests.
      if (pr["isCrossRepository"] as? Bool) == true {
        continue
      }
      let title = AutomationSafety.sanitizeUntrustedText((pr["title"] as? String) ?? "", maxCharacters: 120)
      let branch = AutomationSafety.sanitizeUntrustedText((pr["headRefName"] as? String) ?? "", maxCharacters: 80)
      for entry in extractPRItems(pr: pr, number: number, seenIDs: seenIDs) {
        newIDs.append(entry.id)
        if !prNumbers.contains(number) {
          prNumbers.append(number)
        }
        snippets.append("PR #\(number) (\(branch)) \(title) — \(entry.author): \(entry.body)")
      }
    }
    guard !newIDs.isEmpty else { return nil }
    let label = prNumbers.prefix(3).map { "#\($0)" }.joined(separator: ", ")
    let context = AutomationSafety.sanitizeUntrustedText(
      snippets.prefix(10).joined(separator: "\n"),
      maxCharacters: AutomationLimits.maxUntrustedContextCharacters
    )
    return AutomationWatchEvent(
      eventIDs: newIDs, summary: "\(newIDs.count) new PR review item(s) on \(label)", untrustedContext: context
    )
  }

  private struct PRItem {
    var id: String
    var author: String
    var body: String
  }

  private static func isTrustedAuthor(_ item: [String: Any]) -> Bool {
    (item["authorAssociation"] as? String).map { trustedAuthorAssociations.contains($0.uppercased()) } ?? false
  }

  private static func extractPRItems(pr: [String: Any], number: Int, seenIDs: Set<String>) -> [PRItem] {
    var items: [PRItem] = []
    for comment in ((pr["comments"] as? [[String: Any]]) ?? []).prefix(25) where isTrustedAuthor(comment) {
      guard let rawId = comment["id"] as? String, !rawId.isEmpty else { continue }
      let eventId = "pr-\(number)-comment-\(rawId)"
      guard !seenIDs.contains(eventId) else { continue }
      let body = AutomationSafety.sanitizeUntrustedText((comment["body"] as? String) ?? "", maxCharacters: 320)
      guard !body.isEmpty else { continue }
      let login = ((comment["author"] as? [String: Any])?["login"] as? String) ?? "reviewer"
      let author = AutomationSafety.sanitizeUntrustedText(login, maxCharacters: 40)
      items.append(PRItem(id: eventId, author: author, body: body))
    }
    for review in ((pr["reviews"] as? [[String: Any]]) ?? []).prefix(25) where isTrustedAuthor(review) {
      guard let rawId = review["id"] as? String, !rawId.isEmpty else { continue }
      let eventId = "pr-\(number)-review-\(rawId)"
      guard !seenIDs.contains(eventId) else { continue }
      let state = (review["state"] as? String) ?? ""
      let body = AutomationSafety.sanitizeUntrustedText((review["body"] as? String) ?? "", maxCharacters: 320)
      guard !body.isEmpty || state.uppercased() == "CHANGES_REQUESTED" else { continue }
      let login = ((review["author"] as? [String: Any])?["login"] as? String) ?? "reviewer"
      let author = AutomationSafety.sanitizeUntrustedText(login, maxCharacters: 40)
      items.append(PRItem(id: eventId, author: author, body: body.isEmpty ? state : "[\(state)] \(body)"))
    }
    return items
  }

  static func parseCIFailureEvent(_ data: Data, seenIDs: Set<String>) -> AutomationWatchEvent? {
    guard let runs = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
    var newIDs: [String] = []
    var lines: [String] = []
    for run in runs.prefix(10) {
      guard let dbId = (run["databaseId"] as? NSNumber)?.int64Value, dbId > 0 else { continue }
      let eventId = "ci-run-\(dbId)"
      guard !seenIDs.contains(eventId) else { continue }
      let name = AutomationSafety.sanitizeUntrustedText((run["name"] as? String) ?? "CI", maxCharacters: 80)
      let branch = AutomationSafety.sanitizeUntrustedText((run["headBranch"] as? String) ?? "", maxCharacters: 80)
      let title = AutomationSafety.sanitizeUntrustedText((run["displayTitle"] as? String) ?? "", maxCharacters: 160)
      let rawConclusion = (run["conclusion"] as? String) ?? "failure"
      let conclusion = AutomationSafety.sanitizeUntrustedText(rawConclusion, maxCharacters: 32)
      newIDs.append(eventId)
      lines.append("Run \(dbId) [\(conclusion)] \(name) on \(branch): \(title)")
    }
    guard !newIDs.isEmpty else { return nil }
    let joined = lines.joined(separator: "\n")
    let context = AutomationSafety.sanitizeUntrustedText(
      joined, maxCharacters: AutomationLimits.maxUntrustedContextCharacters
    )
    return AutomationWatchEvent(
      eventIDs: newIDs, summary: "\(newIDs.count) new failing CI run(s)", untrustedContext: context
    )
  }
}
