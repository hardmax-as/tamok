import Foundation

/// Reads open Antigravity conversation locks/files from live `agy` processes via one batched `lsof`.
enum GeminiTerminalProcess {
  /// Queries open file descriptors of live `agy` PIDs and returns active conversation UUIDs per PID.
  /// Resolves open files in three tiers per PID: writable `conversations/<uuid>.db` (strongest live
  /// writer signal), then writable `presence/<uuid>.lock`, then read-only `brain/<uuid>` references.
  static func openConversationIDs(
    pids: [Int32],
    runner: any CommandRunner,
    baseDirectory: URL
  ) async -> [Int32: Set<String>] {
    await openConversationIDsWithStatus(pids: pids, runner: runner, baseDirectory: baseDirectory).ids
  }

  static func openConversationIDsWithStatus(
    pids: [Int32],
    runner: any CommandRunner,
    baseDirectory: URL
  ) async -> (ids: [Int32: Set<String>], isComplete: Bool) {
    guard !pids.isEmpty else { return ([:], true) }
    let list = pids.map(String.init).joined(separator: ",")
    let request = CommandRequest(
      "/usr/sbin/lsof", ["-nP", "-a", "-p", list, "-d", "0-2147483647", "-F0pftan"],
      timeout: .seconds(2), maxOutputBytes: 2 * 1024 * 1024
    )
    guard let result = try? await runner.run(request), !result.truncated, result.status == 0 else {
      DiscoveryCoverage.incomplete()
      return ([:], false)
    }
    return (parseOpenConversationIDs(in: result.stdout, baseDirectory: baseDirectory), true)
  }

  private struct OpenParseState {
    var conversationDBs: [Int32: Set<String>] = [:]
    var presenceLocks: [Int32: Set<String>] = [:]
    var brainRefs: [Int32: Set<String>] = [:]
    var pid: Int32?
    var writable = false
    var fileType = ""

    mutating func consume(tag: UInt8, value: String, prefixes: [String]) {
      switch tag {
      case UInt8(ascii: "p"):
        pid = Int32(value)
      case UInt8(ascii: "f"):
        writable = false
        fileType = ""
      case UInt8(ascii: "a"):
        writable = value == "u" || value == "w"
      case UInt8(ascii: "t"):
        fileType = value
      case UInt8(ascii: "n"):
        guard let pid, let relative = GeminiTerminalProcess.relativePath(value, prefixes: prefixes) else { return }
        if writable, fileType == "REG", let id = GeminiTerminalProcess.conversationDBID(relative) {
          conversationDBs[pid, default: []].insert(id)
        } else if writable, fileType == "REG", let id = GeminiTerminalProcess.presenceLockID(relative) {
          presenceLocks[pid, default: []].insert(id)
        } else if let id = GeminiTerminalProcess.brainRefID(relative) {
          brainRefs[pid, default: []].insert(id)
        }
      default:
        break
      }
    }
  }

  /// Parses NUL-delimited `lsof -F0pftan` output under `baseDirectory` (and its canonical symlink path).
  static func parseOpenConversationIDs(in output: Data, baseDirectory: URL) -> [Int32: Set<String>] {
    let prefixes = basePrefixes(for: baseDirectory)
    var state = OpenParseState()
    for raw in output.split(separator: 0) {
      let field = raw.drop(while: { $0 == 10 })
      guard let tag = field.first, let value = String(bytes: field.dropFirst(), encoding: .utf8) else { continue }
      state.consume(tag: tag, value: value, prefixes: prefixes)
    }
    var resolved = state.conversationDBs
    for (pid, ids) in state.presenceLocks where resolved[pid] == nil {
      resolved[pid] = ids
    }
    for (pid, ids) in state.brainRefs where resolved[pid] == nil {
      resolved[pid] = ids
    }
    return resolved
  }

  private static func basePrefixes(for directory: URL) -> [String] {
    let raw = GeminiParsers.normalizePath(directory.path) + "/"
    let canonical = GeminiParsers.normalizePath(directory.resolvingSymlinksInPath().path) + "/"
    return raw == canonical ? [raw] : [raw, canonical]
  }

  private static func relativePath(_ path: String, prefixes: [String]) -> Substring? {
    for prefix in prefixes where path.hasPrefix(prefix) {
      return path.dropFirst(prefix.count)
    }
    return nil
  }

  /// `conversations/<uuid>.db` → lowercased UUID.
  private static func conversationDBID(_ relative: Substring) -> String? {
    guard relative.hasPrefix("conversations/"), relative.hasSuffix(".db") else { return nil }
    let name = relative.dropFirst("conversations/".count).dropLast(".db".count)
    guard !name.contains("/"), let uuid = UUID(uuidString: String(name)) else { return nil }
    return uuid.uuidString.lowercased()
  }

  /// `presence/<uuid>.lock` → lowercased UUID.
  static func presenceLockID(_ relative: Substring) -> String? {
    guard relative.hasPrefix("presence/"), relative.hasSuffix(".lock") else { return nil }
    let name = relative.dropFirst("presence/".count).dropLast(".lock".count)
    guard !name.contains("/"), let uuid = UUID(uuidString: String(name)) else { return nil }
    return uuid.uuidString.lowercased()
  }

  /// `brain/<uuid>(/...)` → lowercased UUID.
  private static func brainRefID(_ relative: Substring) -> String? {
    guard relative.hasPrefix("brain/") else { return nil }
    let rest = relative.dropFirst("brain/".count)
    let component = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
    guard let uuid = UUID(uuidString: component) else { return nil }
    return uuid.uuidString.lowercased()
  }
}

/// Safe three-tier binding from live `agy` processes to Antigravity conversation IDs:
/// 1. Unambiguous kernel-verified open conversation file (`conversations/<uuid>.db`, `presence/<uuid>.lock`,
///    or `brain/<uuid>`) held by a live PID — allowed when multiple live tabs hold the same conversation.
/// 2. Explicit `--resume` / `--conversation` / `-r` flag claimed exclusively by one live PID.
/// 3. Unique unbound process in a canonicalized cwd matched via metadata / `last_conversations.json` + start time.
/// Never guesses when multiple unbound `agy` processes share the exact same cwd.
enum GeminiBinding {
  private struct Context {
    var metadata: [String: GeminiParsers.ConversationMeta]
    var lastConversations: [String: String]
  }

  static func match(
    processes: [GeminiProcess],
    openIDs: [Int32: Set<String>],
    metadata: [String: GeminiParsers.ConversationMeta],
    lastConversations: [String: String],
    transcriptModified: (String) -> Date?
  ) -> [Int32: String] {
    var (result, claimedIDs) = matchDirect(processes: processes, openIDs: openIDs)
    let context = Context(metadata: metadata, lastConversations: lastConversations)
    matchUnboundByCwd(
      processes: processes.filter { result[$0.pid] == nil },
      context: context,
      claimedIDs: &claimedIDs,
      result: &result,
      transcriptModified: transcriptModified
    )
    return result
  }

  private static func matchDirect(
    processes: [GeminiProcess],
    openIDs: [Int32: Set<String>]
  ) -> (matches: [Int32: String], claimed: Set<String>) {
    var kernelClaims: [Int32: String] = [:]
    var flagClaims: [Int32: String] = [:]
    var claimedCounts: [String: Int] = [:]
    for process in processes {
      if let opened = openIDs[process.pid], !opened.isEmpty {
        if opened.count == 1, let id = opened.first {
          kernelClaims[process.pid] = id
          claimedCounts[id, default: 0] += 1
        }
      } else if let resumed = process.resumedConversationID {
        flagClaims[process.pid] = resumed
        claimedCounts[resumed, default: 0] += 1
      }
    }
    var result = kernelClaims
    for (pid, id) in flagClaims where claimedCounts[id] == 1 {
      result[pid] = id
    }
    return (result, Set(claimedCounts.keys))
  }

  private static func matchUnboundByCwd(
    processes: [GeminiProcess],
    context: Context,
    claimedIDs: inout Set<String>,
    result: inout [Int32: String],
    transcriptModified: (String) -> Date?
  ) {
    let byCwd = Dictionary(grouping: processes, by: { canonicalPath($0.cwd) })
    let normalizedLast = Dictionary(
      context.lastConversations.map { (canonicalPath($0.key), $0.value) },
      uniquingKeysWith: { _, latest in latest }
    )
    for (cwd, group) in byCwd {
      guard group.count == 1, let process = group.first, let matchedID = uniqueCwdMatch(
        cwd: cwd,
        cutoff: process.startedAt.addingTimeInterval(-60),
        claimedIDs: claimedIDs,
        candidates: (context.metadata, normalizedLast[cwd]),
        transcriptModified: transcriptModified
      ) else { continue }
      result[process.pid] = matchedID
      claimedIDs.insert(matchedID)
    }
  }

  private static func uniqueCwdMatch(
    cwd: String,
    cutoff: Date,
    claimedIDs: Set<String>,
    candidates source: (metadata: [String: GeminiParsers.ConversationMeta], recentID: String?),
    transcriptModified: (String) -> Date?
  ) -> String? {
    let candidates = source.metadata.values.filter { meta in
      !meta.isInternal && !claimedIDs.contains(meta.id)
        && meta.workspacePaths.contains(where: { canonicalPath($0) == cwd })
        && (meta.updatedAt ?? transcriptModified(meta.id)).map { $0 >= cutoff } == true
    }
    if candidates.count == 1 {
      return candidates.first?.id
    }
    guard let recentID = source.recentID, !claimedIDs.contains(recentID) else { return nil }
    if candidates.contains(where: { $0.id == recentID }) {
      return recentID
    }
    if candidates.isEmpty, let modified = transcriptModified(recentID), modified >= cutoff {
      return recentID
    }
    return nil
  }

  static func canonicalPath(_ path: String) -> String {
    let normalized = GeminiParsers.normalizePath(path)
    let resolved = URL(fileURLWithPath: normalized).resolvingSymlinksInPath().path
    return GeminiParsers.normalizePath(resolved)
  }
}
