import Foundation

enum CodexDiscoveryMode: Equatable, Sendable {
  case standard
  /// The writer-lock layout requires proof that the foreground client owns the thread.
  case terminal
  /// Validate the same mapping without reading agent status, messages or subagents.
  case verifyTerminalIdentity
  /// Validate a known TUI binding without walking the rollout tree between the daemon check and input.
  case verifyTUI(CodexTUISelection)
}

struct CodexTUISelection: Equatable, Sendable {
  let process: CodexProcess
  let thread: String
  let port: UInt16
  let path: String
}

/// A running codex process to match to its rollout.
public struct CodexProcess: Equatable, Sendable {
  public var pid: Int32
  public var cwd: String
  public var startedAt: Date

  public var resumedThreadID: String?

  public init(pid: Int32, cwd: String, startedAt: Date, resumedThreadID: String? = nil) {
    self.pid = pid
    self.cwd = cwd
    self.startedAt = startedAt
    self.resumedThreadID = resumedThreadID
  }
}

extension CodexProcess {
  func claimedThreads(writablePaths: Set<String>?) -> Set<String>? {
    if let writablePaths {
      return Set(writablePaths.compactMap { CodexParsers.threadID(fromRolloutName: $0) })
    }
    return resumedThreadID.map { [$0] }
  }

  /// Only trust a UUID in the resume subcommand position. Prompts may also contain UUIDs.
  static func resumeID(in command: String?) -> String? {
    guard let command else { return nil }
    var words = command.split(separator: " ")[...]
    if let launcher = words.first, ["node", "bun"].contains((String(launcher) as NSString).lastPathComponent) {
      words = words.dropFirst()
    }
    guard let executable = words.first, AgentProcessFinder.agent(of: command) == .codex,
          ["codex", "codex.js"].contains((String(executable) as NSString).lastPathComponent) else { return nil }
    words = words.dropFirst()
    if words.first == "--no-daemon" {
      words = words.dropFirst()
    }
    guard words.first == "resume", let argument = words.dropFirst().first,
          let id = UUID(uuidString: String(argument)) else { return nil }
    return id.uuidString.lowercased()
  }
}

extension CodexEnricher {
  /// Compare only paths below our configured session store. lsof can spell a symlinked home
  /// differently from Foundation. Keep the enumerator's spelling for the final exact path check.
  func sessionWriterPaths(_ observed: [Int32: Set<String>]) -> [Int32: Set<String>] {
    let root = configuration.baseDirectory.appending(path: "sessions")
    let base = root.path + "/"
    let canonical = root.resolvingSymlinksInPath().path + "/"
    return observed.compactMapValues { paths in
      let local = Set(paths.compactMap { path -> String? in
        guard CodexParsers.threadID(fromRolloutName: path) != nil else { return nil }
        if path.hasPrefix(base) {
          return path
        }
        if path.hasPrefix(canonical) {
          return base + path.dropFirst(canonical.count)
        }
        return nil
      })
      return local.isEmpty ? nil : local
    }
  }

  /// On the writer-lock layout, a missing marker vetoes a stale launch match. A file owned
  /// by a shared daemon cannot identify which of its clients is displaying that thread.
  func permitsLaunchMatch(_ rollout: Rollout, for process: CodexProcess) -> Bool {
    let locks = configuration.baseDirectory.appending(path: "thread-writer-locks")
    guard FileManager.default.fileExists(atPath: locks.path) else { return true }
    guard let id = CodexParsers.threadID(fromRolloutName: rollout.path), id == rollout.meta.id,
          FileManager.default.fileExists(atPath: locks.appending(path: id + ".lock").path) else { return false }
    return process.resumedThreadID == id || Self.launched(rollout, by: process)
  }

  /// An unassigned root with a writer marker may be the client's current thread after an interactive resume.
  func ambiguousHookDirectories(rollouts: [Rollout], matches: [Int32: Rollout]) -> Set<String> {
    let assigned = Set(matches.values.map(\.meta.id))
    let directories = Set(matches.values.map { Self.normalize($0.meta.cwd) })
    let locks = configuration.baseDirectory.appending(path: "thread-writer-locks")
    return Set(rollouts.compactMap { rollout in
      let cwd = Self.normalize(rollout.meta.cwd)
      guard directories.contains(cwd), !assigned.contains(rollout.meta.id),
            let id = CodexParsers.threadID(fromRolloutName: rollout.path), id == rollout.meta.id,
            FileManager.default.fileExists(atPath: locks.appending(path: id + ".lock").path) else { return nil }
      return cwd
    })
  }

  private static func launched(_ rollout: Rollout, by process: CodexProcess) -> Bool {
    guard let start = rollout.meta.startedAt else { return false }
    // ps reports whole seconds. Allow for rounding and the interactive CLI's startup.
    return (-1 ... 60).contains(start.timeIntervalSince(process.startedAt))
  }

  /// A write can come from any live thread in the folder. Only use it to exclude stale files.
  /// In a shared folder, require an unambiguous launch window in both directions.
  static func matchRollouts(
    processes: [CodexProcess], rollouts: [Rollout], writablePaths: [Int32: Set<String>] = [:]
  ) -> [Int32: Rollout] {
    let processesByCwd = Dictionary(grouping: processes, by: { normalize($0.cwd) })
    let rolloutsByCwd = Dictionary(grouping: rollouts, by: { normalize($0.meta.cwd) })
    var claims: [Int32: Set<String>] = [:]
    for process in processes {
      claims[process.pid] = process.claimedThreads(writablePaths: writablePaths[process.pid])
    }
    let explicit = Dictionary(grouping: claims.values.flatMap(\.self), by: { $0 })
    var matches: [Int32: Rollout] = [:]
    for (cwd, processes) in processesByCwd {
      let candidates = (rolloutsByCwd[cwd] ?? []).filter { explicit[$0.meta.id] == nil }
      var launches: [Int32: [Rollout]] = [:]
      var owners: [String: Set<Int32>] = [:]
      for process in processes {
        if let ids = claims[process.pid] {
          guard ids.count == 1, let id = ids.first, explicit[id]?.count == 1 else { continue }
          let exact = rollouts.filter { $0.meta.id == id }
          if exact.count == 1, let rollout = exact.first,
             writablePaths[process.pid]?.contains(rollout.path) != false
          {
            matches[process.pid] = rollout
          }
          continue
        }
        let fresh = candidates.filter { $0.modified >= process.startedAt.addingTimeInterval(-60) }
        if processes.count == 1, fresh.count == 1 {
          // A lone resumed session may be older than its current terminal process.
          matches[process.pid] = fresh[0]
          continue
        }
        for rollout in fresh where launched(rollout, by: process) {
          launches[process.pid, default: []].append(rollout)
          owners[rollout.meta.id, default: []].insert(process.pid)
        }
      }
      for (pid, candidates) in launches where candidates.count == 1 {
        let candidate = candidates[0]
        if owners[candidate.meta.id]?.count == 1 {
          matches[pid] = candidate
        }
      }
    }
    return matches
  }
}
