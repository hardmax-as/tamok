#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
import Foundation
import TamokProtocol

extension WorktreeCleanupService {
  struct SessionActivity {
    var activeAgentNames: [String] = []
    var hasLiveTerminal = false
    var pullRequest: PullRequestBadge?
  }

  func measureAll(_ candidates: [Candidate]) async -> [WorktreeCleanupItem] {
    let limit = min(maxConcurrency, candidates.count)
    var results: [WorktreeCleanupItem] = []
    results.reserveCapacity(candidates.count)
    await withTaskGroup(of: WorktreeCleanupItem.self) { group in
      var nextIndex = 0
      while nextIndex < limit {
        let candidate = candidates[nextIndex]
        nextIndex += 1
        group.addTask { await self.measure(candidate) }
      }
      for await item in group {
        results.append(item)
        if nextIndex < candidates.count {
          let candidate = candidates[nextIndex]
          nextIndex += 1
          group.addTask { await self.measure(candidate) }
        }
      }
    }
    return results
  }

  func measure(_ candidate: Candidate) async -> WorktreeCleanupItem {
    let bytes = Self.diskUsageBytes(at: candidate.path, timeout: perWorktreeTimeout, maxEntries: maxEntries)
    let dirty = await dirtyFileCount(at: candidate.path)
    let activity = await lastActivityDate(at: candidate.path)
    return WorktreeCleanupItem(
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
      activeAgentNames: candidate.activeAgentNames,
      hasLiveTerminal: candidate.hasLiveTerminal
    )
  }

  func dirtyFileCount(at path: String) async -> Int? {
    let request = CommandRequest(
      git,
      Self.gitArguments(in: path) + ["status", "--porcelain=v1", "--untracked-files=normal"],
      timeout: perWorktreeTimeout,
      maxOutputBytes: 512 * 1024,
      environment: Self.gitEnvironment,
      inheritsEnvironment: false
    )
    guard let result = try? await runner.run(request), result.status == 0 else { return nil }
    return result.stdout.split(separator: UInt8(ascii: "\n")).filter { !$0.isEmpty }.count
  }

  func lastActivityDate(at path: String) async -> Date? {
    var latest: Date?
    let request = CommandRequest(
      git,
      Self.gitArguments(in: path) + ["log", "-1", "--format=%ct"],
      timeout: .seconds(3),
      maxOutputBytes: 1024,
      environment: Self.gitEnvironment,
      inheritsEnvironment: false
    )
    if let result = try? await runner.run(request),
       result.status == 0,
       let seconds = TimeInterval(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
    {
      latest = Date(timeIntervalSince1970: seconds)
    }
    if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
       let modified = attrs[.modificationDate] as? Date
    {
      latest = latest.map { max($0, modified) } ?? modified
    }
    return latest
  }

  static func sessionActivity(for worktreePath: String, sessions: [SessionSummary]) -> SessionActivity {
    let targetCanonical = canonicalPath(worktreePath)
    let targetStandard = standardizedPath(worktreePath)
    var activity = SessionActivity()
    var seenAgents: Set<String> = []

    for session in sessions {
      guard let cwd = session.cwd,
            pathMatches(cwd, targetStandard: targetStandard, targetCanonical: targetCanonical)
      else { continue }
      mergeSession(session, into: &activity, seenAgents: &seenAgents)
    }
    return activity
  }

  private static func mergeSession(
    _ session: SessionSummary,
    into activity: inout SessionActivity,
    seenAgents: inout Set<String>
  ) {
    if let badge = session.inboxRow?.pullRequest,
       activity.pullRequest == nil || (activity.pullRequest?.state != .merged && badge.state == .merged)
    {
      activity.pullRequest = badge
    }
    let isHookOnly = session.source == SessionRegistry.hookSourceID
    let isAgent = !session.agent.isEmpty && session.agent.lowercased() != "shell"
    if !isHookOnly {
      activity.hasLiveTerminal = true
      if isAgent, seenAgents.insert(session.agent.lowercased()).inserted {
        activity.activeAgentNames.append(session.agent)
      }
      return
    }
    let isActivelyRunning = switch session.state {
    case .working, .needsYou: true
    case .idle, .done, .failed, .unknown: false
    }
    if isAgent, isActivelyRunning, seenAgents.insert(session.agent.lowercased()).inserted {
      activity.activeAgentNames.append(session.agent)
    }
  }

  static func pathMatches(_ candidateCwd: String, targetStandard: String, targetCanonical: String) -> Bool {
    let std = standardizedPath(candidateCwd)
    if std == targetStandard || std.hasPrefix(targetStandard + "/") {
      return true
    }
    let can = canonicalPath(candidateCwd)
    return can == targetCanonical || can.hasPrefix(targetCanonical + "/")
  }

  static func standardizedPath(_ path: String) -> String {
    let raw = URL(fileURLWithPath: path).standardizedFileURL.path
    return raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
  }

  static func canonicalPath(_ path: String) -> String {
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    return resolved.count > 1 && resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
  }

  static func sortOrder(_ lhs: WorktreeCleanupItem, _ rhs: WorktreeCleanupItem) -> Bool {
    if lhs.isSafeToClean != rhs.isSafeToClean {
      return lhs.isSafeToClean
    }
    if lhs.canDelete != rhs.canDelete {
      return lhs.canDelete
    }
    if lhs.diskBytes != rhs.diskBytes {
      return lhs.diskBytes > rhs.diskBytes
    }
    if lhs.repositoryName != rhs.repositoryName {
      return lhs.repositoryName.localizedStandardCompare(rhs.repositoryName) == .orderedAscending
    }
    return lhs.path < rhs.path
  }

  private struct InodeKey: Hashable {
    let device: dev_t
    let inode: ino_t
  }

  static func diskUsageBytes(at path: String, timeout: Duration, maxEntries: Int) -> UInt64 {
    #if canImport(Darwin)
      darwinDiskUsageBytes(at: path, timeout: timeout, maxEntries: maxEntries)
    #else
      fallbackDiskUsageBytes(at: path, timeout: timeout, maxEntries: maxEntries)
    #endif
  }

  #if canImport(Darwin)
    private static func darwinDiskUsageBytes(at path: String, timeout: Duration, maxEntries: Int) -> UInt64 {
      var rootStat = stat()
      guard lstat(path, &rootStat) == 0,
            (rootStat.st_mode & S_IFMT) != S_IFLNK,
            let rootCString = strdup(path)
      else { return 0 }
      defer { free(rootCString) }

      var paths: [UnsafeMutablePointer<CChar>?] = [rootCString, nil]
      guard let stream = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
      defer { fts_close(stream) }

      let deadline = ContinuousClock.now + timeout
      var total: UInt64 = 0
      var visited = 0
      var seenHardLinks: Set<InodeKey> = []

      while let entry = fts_read(stream) {
        let info = Int32(entry.pointee.fts_info)
        guard info != FTS_DP else { continue }
        visited += 1
        if shouldStopTraversal(visited: visited, maxEntries: maxEntries, deadline: deadline) {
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
  #else
    private static func fallbackDiskUsageBytes(at path: String, timeout: Duration, maxEntries: Int) -> UInt64 {
      let deadline = ContinuousClock.now + timeout
      let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]
      guard let enumerator = FileManager.default.enumerator(
        at: URL(fileURLWithPath: path),
        includingPropertiesForKeys: Array(keys),
        options: []
      ) else { return 0 }
      var total: UInt64 = 0
      var visited = 0
      for case let url as URL in enumerator {
        visited += 1
        if shouldStopTraversal(visited: visited, maxEntries: maxEntries, deadline: deadline) {
          break
        }
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isSymbolicLink != true,
              values.isRegularFile == true
        else { continue }
        let bytes = values.totalFileAllocatedSize ?? values.fileSize ?? 0
        if bytes > 0 {
          total &+= UInt64(bytes)
        }
      }
      return total
    }
  #endif

  private static func shouldStopTraversal(visited: Int, maxEntries: Int, deadline: ContinuousClock.Instant) -> Bool {
    visited > maxEntries || (visited & 0xFF == 0 && (Task.isCancelled || ContinuousClock.now >= deadline))
  }
}
