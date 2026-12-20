import Darwin
import Foundation
import TamokClient
import TamokProtocol

/// On-demand, bounded disk-usage and Git worktree inspection + safe `git worktree remove` (`TAM-248`).
/// Never polls in the background; every scan and deletion runs only when the user asks.
nonisolated enum WorktreeStorageScanner {
  enum RemovalError: LocalizedError, Equatable, Sendable {
    case mainCheckoutProtected
    case activeAgentRunning
    case liveTerminalOpen
    case dirtyConfirmationRequired(count: Int?)
    case gitFailed(String)

    var errorDescription: String? {
      switch self {
      case .mainCheckoutProtected:
        "The default checkout cannot be deleted."
      case .activeAgentRunning:
        "Stop the running agent in this worktree before deleting it."
      case .liveTerminalOpen:
        "Close open terminals in this worktree before deleting it."
      case let .dirtyConfirmationRequired(count?):
        "This worktree has \(count) uncommitted or untracked \(count == 1 ? "file" : "files"). Confirm before deleting."
      case .dirtyConfirmationRequired(nil):
        "Git status could not be verified for this worktree. Confirm before deleting."
      case let .gitFailed(reason):
        reason
      }
    }
  }

  struct Candidate: Sendable {
    let repositoryRoot: String
    let repositoryName: String
    let path: String
    let branch: String?
    let isMainCheckout: Bool
    let pullRequest: PullRequestBadge?
    let activeAgents: [AgentIdentity.Mark]
    let hasLiveTerminal: Bool
  }

  static let environment = [
    "PATH": "/usr/bin:/bin",
    "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
    "GIT_ALLOW_PROTOCOL": "",
    "GIT_NO_LAZY_FETCH": "1",
    "GIT_TERMINAL_PROMPT": "0",
  ]

  static func gitArguments(in directory: String) -> [String] {
    [
      "--no-optional-locks", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
      "-c", "submodule.recurse=false", "-C", directory,
    ]
  }

  private struct InodeKey: Hashable {
    let device: dev_t
    let inode: ino_t
  }

  static let defaultMaxConcurrency = 4

  /// Measures on-disk bytes for `path` without following symlinks, bounded by `timeout`, `maxEntries`,
  /// and cooperative task cancellation.
  static func diskUsageBytes(
    at path: String,
    timeout: TimeInterval = 8,
    maxEntries: Int = 200_000,
    isCancelled: () -> Bool = { Task.isCancelled }
  ) -> UInt64 {
    guard !isCancelled() else { return 0 }
    var rootStat = stat()
    guard lstat(path, &rootStat) == 0, (rootStat.st_mode & S_IFMT) != S_IFLNK, let rootCString = strdup(path) else {
      return 0
    }
    defer { free(rootCString) }

    var paths: [UnsafeMutablePointer<CChar>?] = [rootCString, nil]
    guard let stream = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
      return 0
    }
    defer { fts_close(stream) }

    let deadline = ContinuousClock.now + .seconds(timeout)
    var total: UInt64 = 0
    var visited = 0
    var seenHardLinks: Set<InodeKey> = []

    while let entry = fts_read(stream) {
      let info = Int32(entry.pointee.fts_info)
      guard info != FTS_DP else { continue }
      visited += 1
      if visited > maxEntries || (visited & 0xFF == 0 && (isCancelled() || ContinuousClock.now >= deadline)) {
        break
      }
      guard info == FTS_F, let statPtr = entry.pointee.fts_statp else { continue }
      total &+= allocatedBytes(for: statPtr.pointee, seenHardLinks: &seenHardLinks)
    }
    return total
  }

  private static func allocatedBytes(for fileStat: stat, seenHardLinks: inout Set<InodeKey>) -> UInt64 {
    if fileStat.st_nlink > 1 {
      let key = InodeKey(device: fileStat.st_dev, inode: fileStat.st_ino)
      guard seenHardLinks.insert(key).inserted else { return 0 }
    }
    if fileStat.st_blocks > 0 {
      return UInt64(fileStat.st_blocks) &* 512
    }
    return fileStat.st_size > 0 ? UInt64(fileStat.st_size) : 0
  }

  /// Counts modified, staged, or untracked entries via `git status --porcelain=v1`. Returns `nil` on error/timeout.
  static func dirtyFileCount(at path: String) -> Int? {
    guard let data = LocalCommand.read(
      "/usr/bin/git",
      gitArguments(in: path) + ["status", "--porcelain=v1", "--untracked-files=normal"],
      environment: environment
    ) else { return nil }
    return parsePorcelainCount(data)
  }

  static func parsePorcelainCount(_ data: Data) -> Int {
    data.split(separator: UInt8(ascii: "\n"))
      .filter { !$0.isEmpty }
      .count
  }

  /// Latest of the last commit timestamp and the checkout folder's modification date.
  static func lastActivityDate(at path: String) -> Date? {
    var latest: Date?
    if let data = LocalCommand.read(
         "/usr/bin/git",
         gitArguments(in: path) + ["log", "-1", "--format=%ct"],
         environment: environment
       ),
       let raw = String(bytes: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
       let seconds = TimeInterval(raw)
    {
      latest = Date(timeIntervalSince1970: seconds)
    }
    if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
       let modified = attrs[.modificationDate] as? Date
    {
      if let existing = latest {
        latest = max(existing, modified)
      } else {
        latest = modified
      }
    }
    return latest
  }
}

nonisolated extension WorktreeStorageScanner {
  /// Measures a single worktree's disk usage, Git dirty status, and last activity, returning `nil` if cancelled.
  @concurrent static func measure(
    candidate: Candidate,
    timeout: TimeInterval = 8
  ) async -> WorktreeStorageItem? {
    guard !Task.isCancelled else { return nil }
    let bytes = diskUsageBytes(at: candidate.path, timeout: timeout)
    guard !Task.isCancelled else { return nil }
    let dirty = dirtyFileCount(at: candidate.path)
    guard !Task.isCancelled else { return nil }
    let activity = lastActivityDate(at: candidate.path)
    guard !Task.isCancelled else { return nil }
    return WorktreeStorageItem(
      id: candidate.path,
      repositoryRoot: candidate.repositoryRoot,
      repositoryName: candidate.repositoryName,
      path: candidate.path,
      branch: candidate.branch,
      isMainCheckout: candidate.isMainCheckout,
      diskBytes: bytes,
      lastActivity: activity,
      dirtyFileCount: dirty,
      pullRequest: candidate.pullRequest,
      activeAgents: candidate.activeAgents,
      hasLiveTerminal: candidate.hasLiveTerminal
    )
  }

  /// Streams measured worktrees as each finishes, using bounded concurrency and cooperative cancellation.
  static func scanStream(
    candidates: [Candidate],
    perWorktreeTimeout: TimeInterval = 8,
    maxConcurrency: Int = defaultMaxConcurrency
  ) -> AsyncStream<WorktreeStorageItem> {
    AsyncStream { continuation in
      let worker = Task {
        await streamMeasurements(
          candidates: candidates,
          perWorktreeTimeout: perWorktreeTimeout,
          maxConcurrency: max(1, maxConcurrency),
          continuation: continuation
        )
        continuation.finish()
      }
      continuation.onTermination = { _ in
        worker.cancel()
      }
    }
  }

  @concurrent private static func streamMeasurements(
    candidates: [Candidate],
    perWorktreeTimeout: TimeInterval,
    maxConcurrency: Int,
    continuation: AsyncStream<WorktreeStorageItem>.Continuation
  ) async {
    guard !candidates.isEmpty, !Task.isCancelled else { return }
    let limit = max(1, min(maxConcurrency, candidates.count))
    await withTaskGroup(of: WorktreeStorageItem?.self) { group in
      var nextIndex = 0
      while nextIndex < limit, !Task.isCancelled {
        let candidate = candidates[nextIndex]
        nextIndex += 1
        group.addTask {
          await measure(candidate: candidate, timeout: perWorktreeTimeout)
        }
      }
      for await measured in group {
        if Task.isCancelled {
          group.cancelAll()
          break
        }
        if let measured {
          continuation.yield(measured)
        }
        if nextIndex < candidates.count, !Task.isCancelled {
          let candidate = candidates[nextIndex]
          nextIndex += 1
          group.addTask {
            await measure(candidate: candidate, timeout: perWorktreeTimeout)
          }
        }
      }
    }
  }

  @concurrent static func checkDirtyFileCount(at path: String) async -> Int? {
    dirtyFileCount(at: path)
  }

  @concurrent static func scan(
    candidates: [Candidate],
    perWorktreeTimeout: TimeInterval = 8,
    maxConcurrency: Int = defaultMaxConcurrency
  ) async -> [WorktreeStorageItem] {
    guard !candidates.isEmpty else { return [] }
    let indexByPath = Dictionary(
      candidates.enumerated().map { ($0.element.path, $0.offset) },
      uniquingKeysWith: { first, _ in first }
    )
    var ordered = [WorktreeStorageItem?](repeating: nil, count: candidates.count)
    for await item in scanStream(
      candidates: candidates,
      perWorktreeTimeout: perWorktreeTimeout,
      maxConcurrency: maxConcurrency
    ) {
      if let index = indexByPath[item.path] {
        ordered[index] = item
      }
    }
    return ordered.compactMap(\.self)
  }
}

nonisolated extension WorktreeStorageScanner {
  /// Safely removes one non-main worktree via `git worktree remove` after enforcing every safety invariant.
  @concurrent static func removeWorktree(
    _ item: WorktreeStorageItem,
    confirmDirty: Bool,
    timeout: TimeInterval = 20
  ) async throws(RemovalError) {
    guard !item.isMainCheckout else { throw .mainCheckoutProtected }
    guard !item.hasActiveAgent else { throw .activeAgentRunning }
    guard !item.hasLiveTerminal else { throw .liveTerminalOpen }
    if item.isDirty, !confirmDirty {
      throw .dirtyConfirmationRequired(count: item.dirtyFileCount)
    }
    var args = gitArguments(in: item.repositoryRoot) + ["worktree", "remove"]
    if confirmDirty {
      args.append("--force")
    }
    args += ["--", item.path]

    let result = runBoundedCommand(executable: "/usr/bin/git", args: args, timeout: timeout)
    guard result.status == 0 else {
      let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      throw .gitFailed(detail.isEmpty ? "Git could not remove this worktree." : detail)
    }
  }

  /// Runs a bounded command using `ProcessLaunch.pipe()` (close-on-exec) and incremental `poll` stderr draining.
  static func runBoundedCommand(
    executable: String,
    args: [String],
    timeout: TimeInterval,
    maxCapturedStderr: Int = 2048
  ) -> (status: Int32, stderr: String) {
    let process = Process()
    let errorPipe = ProcessLaunch.pipe()
    defer {
      try? errorPipe.fileHandleForReading.close()
      try? errorPipe.fileHandleForWriting.close()
    }
    process.executableURL = URL(filePath: executable)
    process.arguments = args
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errorPipe
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do {
      try process.run()
    } catch {
      return (-1, "Could not launch command.")
    }
    try? errorPipe.fileHandleForWriting.close()
    defer {
      if process.isRunning {
        process.terminate()
      }
    }
    return drainPipe(
      descriptor: errorPipe.fileHandleForReading.fileDescriptor,
      process: process,
      exited: exited,
      timeout: timeout,
      maxCaptured: maxCapturedStderr
    )
  }

  private static func drainPipe(
    descriptor fd: Int32,
    process: Process,
    exited: DispatchSemaphore,
    timeout: TimeInterval,
    maxCaptured: Int
  ) -> (status: Int32, stderr: String) {
    var captured = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let deadline = ContinuousClock.now + .seconds(timeout)
    while ContinuousClock.now < deadline {
      let ready = poll(&pollFD, 1, 50)
      if ready == 0 || (ready < 0 && errno == EINTR) {
        continue
      }
      guard ready > 0 else { break }
      let count = Darwin.read(fd, &chunk, chunk.count)
      if count < 0, errno == EINTR {
        continue
      }
      guard count >= 0 else { break }
      if count == 0 {
        guard exited.wait(timeout: .now() + .seconds(1)) == .success else {
          return (-1, "Timed out removing worktree.")
        }
        return (process.terminationStatus, String(bytes: captured, encoding: .utf8) ?? "")
      }
      if captured.count < maxCaptured {
        captured.append(contentsOf: chunk.prefix(min(count, maxCaptured - captured.count)))
      }
    }
    return (-1, "Timed out removing worktree.")
  }
}
