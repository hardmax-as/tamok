import Darwin
import Foundation
import Observation

/// Read-only provider for detailed PR metadata of one branch.
nonisolated protocol PullRequestDetailLookup: Sendable {
  func pullRequest(repository: String, branch: String) async -> PullRequestDetailResponse
}

/// Bounded `gh pr view` invocation for the Pull Request Inspector (TAM-240).
nonisolated struct GhPullRequestDetailLookup: PullRequestDetailLookup {
  let ghPath: String

  static func installed(
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> GhPullRequestDetailLookup? {
    ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first(where: isExecutable).map(Self.init)
  }

  static func validBranch(_ branch: String) -> Bool {
    !branch.isEmpty && !branch.hasPrefix("-") && branch.count <= 255
      && !branch.contains(where: \.isNewline) && !branch.contains("\0")
  }

  @concurrent func pullRequest(repository: String, branch: String) async -> PullRequestDetailResponse {
    guard LocalRepositories.directoryExists(repository), Self.validBranch(branch) else { return .notFound }
    let spec = CommandSpec(
      binary: ghPath,
      arguments: ["pr", "view", branch, "--json", PullRequestDetailParser.fields],
      environment: Self.environment(),
      currentDirectory: repository
    )
    guard let output = Self.run(spec) else { return .failed }
    if output.status != 0 {
      return PullRequestDetailParser.isMissingPullRequest(stderr: output.stderr) ? .notFound : .failed
    }
    return PullRequestDetailParser.parse(output.stdout).map(PullRequestDetailResponse.found) ?? .failed
  }

  /// One argv-only `gh` invocation: no shell, bounded time and output.
  struct CommandSpec {
    let binary: String
    let arguments: [String]
    let environment: [String: String]
    let currentDirectory: String
    var timeout: Duration = .seconds(15)
    var maxStdoutBytes = 2 * 1024 * 1024
    var maxStderrBytes = 16 * 1024
    /// Keep only the last `maxStdoutBytes` instead of failing when stdout grows past the cap (CI logs).
    var keepStdoutTail = false
  }

  struct CommandOutput {
    let status: Int32
    let stdout: Data
    let stderr: Data
    var stdoutTruncated = false
  }

  /// Non-interactive `gh` environment: no prompts, no update notifier, no spinner, no colour.
  static func environment() -> [String: String] {
    var environment = ProcessInfo.processInfo.environment
    environment.merge(
      ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1", "NO_COLOR": "1"]
    ) { $1 }
    return environment
  }

  private struct DrainState {
    var stdout = Data()
    var stderr = Data()
    var outOpen = true
    var errOpen = true
    var buffer = [UInt8](repeating: 0, count: 8192)
    let outFD: Int32
    let errFD: Int32
    let maxStdoutBytes: Int
    let maxStderrBytes: Int
    var keepTail = false
    var truncated = false

    mutating func consume(fd: Int32) -> Bool {
      let count = Darwin.read(fd, &buffer, buffer.count)
      guard count >= 0 else { return false }
      if fd == outFD {
        if count == 0 {
          outOpen = false
          return true
        }
        stdout.append(contentsOf: buffer.prefix(count))
        guard keepTail else { return stdout.count <= maxStdoutBytes }
        if stdout.count > 2 * maxStdoutBytes {
          stdout = Data(stdout.suffix(maxStdoutBytes))
          truncated = true
        }
        return true
      }
      if count == 0 {
        errOpen = false
      } else if stderr.count < maxStderrBytes {
        stderr.append(contentsOf: buffer.prefix(min(count, maxStderrBytes - stderr.count)))
      }
      return true
    }
  }

  /// Reads bounded stdout and stderr concurrently with `poll`, using close-on-exec pipes.
  static func run(_ spec: CommandSpec) -> CommandOutput? {
    let process = Process()
    let outPipe = ProcessLaunch.pipe()
    let errPipe = ProcessLaunch.pipe()
    process.executableURL = URL(fileURLWithPath: spec.binary)
    process.arguments = spec.arguments
    process.environment = spec.environment
    process.currentDirectoryURL = URL(fileURLWithPath: spec.currentDirectory, isDirectory: true)
    process.standardOutput = outPipe
    process.standardError = errPipe
    process.standardInput = FileHandle.nullDevice
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do { try process.run() } catch { return nil }
    defer {
      if process.isRunning {
        process.terminate()
      }
    }
    var state = DrainState(
      outFD: outPipe.fileHandleForReading.fileDescriptor,
      errFD: errPipe.fileHandleForReading.fileDescriptor,
      maxStdoutBytes: spec.maxStdoutBytes,
      maxStderrBytes: spec.maxStderrBytes,
      keepTail: spec.keepStdoutTail
    )
    guard drain(&state, timeout: spec.timeout),
          exited.wait(timeout: .now() + .milliseconds(250)) == .success else { return nil }
    var stdout = state.stdout
    var truncated = state.truncated
    if stdout.count > spec.maxStdoutBytes {
      stdout = Data(stdout.suffix(spec.maxStdoutBytes))
      truncated = true
    }
    return CommandOutput(
      status: process.terminationStatus, stdout: stdout, stderr: state.stderr, stdoutTruncated: truncated
    )
  }

  private static func drain(_ state: inout DrainState, timeout: Duration) -> Bool {
    let deadline = ContinuousClock.now + timeout
    while state.outOpen || state.errOpen, ContinuousClock.now < deadline {
      var fds: [pollfd] = []
      if state.outOpen {
        fds.append(pollfd(fd: state.outFD, events: Int16(POLLIN), revents: 0))
      }
      if state.errOpen {
        fds.append(pollfd(fd: state.errFD, events: Int16(POLLIN), revents: 0))
      }
      let ready = fds.withUnsafeMutableBufferPointer { poll($0.baseAddress, nfds_t($0.count), 100) }
      if ready == 0 || (ready < 0 && errno == EINTR) {
        continue
      }
      guard ready > 0 else { return false }
      for entry in fds where entry.revents != 0 {
        guard state.consume(fd: entry.fd) else { return false }
      }
    }
    return !state.outOpen && !state.errOpen
  }
}

/// Cached per-branch PR details for the inspector, strictly gated on `PullRequestOptIn == .on`.
@Observable
final class PullRequestDetailStore {
  struct Key: Hashable, Sendable {
    let repository: String
    let branch: String
  }

  enum LoadState: Equatable {
    case idle
    case loading
    case loaded(PullRequestDetail)
    case noPullRequest
    case failed
  }

  static let cacheTTL: TimeInterval = 60

  private(set) var states: [Key: LoadState] = [:]
  @ObservationIgnored private var fetchedAt: [Key: Date] = [:]
  @ObservationIgnored private var inFlight: Set<Key> = []
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private let lookup: (any PullRequestDetailLookup)?
  @ObservationIgnored private let now: () -> Date

  init(lookup: (any PullRequestDetailLookup)? = nil, now: @escaping () -> Date = Date.init) {
    self.lookup = lookup
    self.now = now
  }

  var canLookUp: Bool {
    lookup != nil
  }

  func state(repository: String, branch: String) -> LoadState {
    states[Key(repository: repository, branch: branch)] ?? .idle
  }

  func clear() {
    generation += 1
    inFlight.removeAll()
    fetchedAt.removeAll()
    if !states.isEmpty {
      states = [:]
    }
  }

  func load(repository: String, branch: String, optIn: PullRequestOptIn, force: Bool = false) async {
    guard optIn == .on else {
      clear()
      return
    }
    guard let lookup else { return }
    let key = Key(repository: repository, branch: branch)
    guard !WorktreePullRequests.defaultBranches.contains(branch),
          GhPullRequestDetailLookup.validBranch(branch)
    else {
      states[key] = .noPullRequest
      return
    }
    guard shouldFetch(key, force: force) else { return }
    inFlight.insert(key)
    if states[key] == nil || states[key] == .idle {
      states[key] = .loading
    }
    let started = generation
    let response = await lookup.pullRequest(repository: repository, branch: branch)
    inFlight.remove(key)
    guard generation == started else { return }
    record(response, for: key)
  }

  private func shouldFetch(_ key: Key, force: Bool) -> Bool {
    guard !inFlight.contains(key) else { return false }
    guard !force, let last = fetchedAt[key] else { return true }
    return now().timeIntervalSince(last) >= Self.cacheTTL
  }

  private func record(_ response: PullRequestDetailResponse, for key: Key) {
    fetchedAt[key] = now()
    switch response {
    case let .found(detail):
      states[key] = .loaded(detail)
    case .notFound:
      states[key] = .noPullRequest
    case .failed:
      if case .loaded = states[key] {
        return
      }
      states[key] = .failed
    }
  }
}
