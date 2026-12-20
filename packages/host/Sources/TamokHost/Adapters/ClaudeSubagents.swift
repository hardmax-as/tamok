import Foundation
import TamokProtocol

// Claude Code subagents (TAM-47), verified on 2.1.332 (docs/versions/2026-11-28-claude-subagents.md):
// `<projects>/<slug>/<sessionId>/subagents/agent-<id>.jsonl` + `.meta.json`, ends in the parent's
// `<task-notification>` lines. Untrusted input: every read is capped, nothing found in the files is followed.

public extension ClaudeParsers {
  /// What `agent-<id>.meta.json` says.
  struct SubagentMeta: Equatable, Sendable {
    public var agentType: String?
    public var description: String?
    /// True once the run ended (completed or failed; a killed run never gets it).
    public var finished: Bool
  }

  /// Agent ids are `a` + hex (16 today). Anything else (paths, Bash task ids) is refused.
  static func isAgentID(_ value: String) -> Bool {
    value.wholeMatch(of: /a[0-9a-f]{8,40}/) != nil
  }

  static func subagentMeta(_ data: Data) -> SubagentMeta? {
    guard let object = JSONLines.object(data) else { return nil }
    return SubagentMeta(
      agentType: (object["agentType"] as? String).map { $0.oneLine(limit: 64) },
      description: (object["description"] as? String).map { $0.oneLine(limit: WireLimits.maxPreviewCharacters) },
      finished: object["finished"] as? Bool == true
    )
  }

  /// Each agent's end from the `<task-notification>`s in a parent transcript slice, later ones winning. They
  /// arrive as `user` lines (parent idle) or `queued_command` attachments (parent busy). Background Bash task
  /// ids are skipped.
  static func subagentEnds(_ data: Data) -> [String: SubagentSummary.Status] {
    var ends: [String: SubagentSummary.Status] = [:]
    for line in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
      where line.count <= 2 * 1024 * 1024 && line.firstRange(of: notificationMarker) != nil
    {
      guard let object = JSONLines.object(Data(line)), let text = notificationText(object),
            let id = text.firstMatch(of: /<task-id>([^<]{1,64})<\/task-id>/).map({ String($0.1) }),
            isAgentID(id),
            let raw = text.firstMatch(of: /<status>([a-z_]{1,20})<\/status>/).map({ String($0.1) })
      else { continue }
      ends[id] = endStatus(raw)
    }
    return ends
  }

  internal static let notificationMarker = Data("<task-notification>".utf8)

  internal static func endStatus(_ raw: String) -> SubagentSummary.Status {
    switch raw {
    case "completed": .done
    case "failed": .failed
    case "killed", "stopped": .stopped
    default: .unknown
    }
  }

  /// The notification text of a `user` line or a task-notification attachment, capped.
  internal static func notificationText(_ line: [String: Any]) -> String? {
    let text: String? = switch line["type"] as? String {
    case "attachment":
      (line["attachment"] as? [String: Any]).flatMap { attachment in
        (attachment["origin"] as? [String: Any])?["kind"] as? String == "task-notification"
          ? attachment["prompt"] as? String : nil
      }
    case "user":
      plainText((line["message"] as? [String: Any])?["content"])
    default:
      nil
    }
    return text.map { String($0.prefix(8 * 1024)) }
  }
}

/// One subagent file's cached reading.
struct SubagentCacheEntry {
  var metaStat: BoundedFile.Stat?
  var fileStat: BoundedFile.Stat?
  var meta: ClaudeParsers.SubagentMeta?
  var startedAt: Date?
  var activity: TailActivity
}

extension ClaudeCodeEnricher {
  /// Directories with more files than this are read only by their newest agents.
  static let maxSubagentCandidates = 40
  static let subagentTailBytes = 256 * 1024
  /// No end recorded and nothing written for this long: the status is unknown (killed, or an old format).
  static let subagentStaleAfter: TimeInterval = 60 * 60
  /// Ended runs older than this are left out.
  static let subagentKeepFor: TimeInterval = 24 * 60 * 60

  /// Subagents of the session with this id (herdr panes and other sources that know the id).
  public func subagents(sessionId: String, cwd: String?) -> [SubagentSummary] {
    guard let path = transcriptPath(sessionId: sessionId, cwd: cwd) else { return [] }
    return subagents(transcriptPath: path, ends: tailSummary(path: path).subagentEnds)
  }

  /// The subagents next to a parent transcript, newest first; `ends` come from the parent's tail.
  func subagents(transcriptPath: String, ends: [String: SubagentSummary.Status]) -> [SubagentSummary] {
    let directory = Self.subagentDirectory(transcriptPath)
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
    var candidates: [(id: String, modified: Date)] = []
    for id in Self.agentIDs(in: names.prefix(5000)) {
      let stats = [Self.file(directory, id, "jsonl"), Self.file(directory, id, "meta.json")]
        .compactMap(BoundedFile.stat)
      if let modified = stats.map(\.modified).max() {
        candidates.append((id, modified))
      }
    }
    let now = Date()
    let newest = candidates.sorted { $0.modified > $1.modified }.prefix(Self.maxSubagentCandidates)
    return newest.compactMap { candidate in
      let entry = cachedSubagent(directory: directory, id: candidate.id)
      let quiet = now.timeIntervalSince(candidate.modified)
      let status: SubagentSummary.Status = if let end = ends[candidate.id] {
        end
      } else if entry.meta?.finished == true {
        .done
      } else if quiet > Self.subagentStaleAfter {
        .unknown
      } else {
        .running
      }
      guard status == .running || quiet <= Self.subagentKeepFor else { return nil }
      return SubagentSummary(
        id: candidate.id,
        title: entry.meta?.description ?? entry.meta?.agentType ?? "Subagent",
        agentType: entry.meta?.agentType,
        status: status,
        activityLine: status == .running ? entry.activity.activityLine : nil,
        startedAt: entry.startedAt,
        lastActivityAt: entry.activity.lastActivityAt
      ).capped
    }
  }

  /// One subagent's transcript (its own file, sidechain lines included), or nil when the id is not a
  /// subagent of this session.
  public func subagentTranscript(sessionId: String, cwd: String?, agentID: String, limit: Int) -> [TranscriptEntry]? {
    guard let path = transcriptPath(sessionId: sessionId, cwd: cwd) else { return nil }
    return subagentTranscript(transcriptPath: path, agentID: agentID, limit: limit)
  }

  public func subagentTranscript(transcriptPath: String, agentID: String, limit: Int) -> [TranscriptEntry]? {
    guard ClaudeParsers.isAgentID(agentID),
          let data = BoundedFile.tail(
            Self.file(Self.subagentDirectory(transcriptPath), agentID, "jsonl"),
            maxBytes: configuration.transcriptTailBytes
          )
    else { return nil }
    return ClaudeParsers.transcript(data, limit: limit, includeSidechain: true)
  }

  private func cachedSubagent(directory: String, id: String) -> SubagentCacheEntry {
    let metaPath = Self.file(directory, id, "meta.json")
    let filePath = Self.file(directory, id, "jsonl")
    let metaStat = BoundedFile.stat(metaPath)
    let fileStat = BoundedFile.stat(filePath)
    if let cached = subagentCache[filePath], cached.metaStat == metaStat, cached.fileStat == fileStat {
      return cached
    }
    let firstLine = fileStat == nil ? nil : BoundedFile.firstLine(filePath, maxBytes: Self.subagentTailBytes)
    let entry = SubagentCacheEntry(
      metaStat: metaStat,
      fileStat: fileStat,
      meta: metaStat == nil ? nil : BoundedFile.whole(metaPath, maxBytes: 64 * 1024)
        .flatMap(ClaudeParsers.subagentMeta),
      startedAt: firstLine.flatMap(JSONLines.object).flatMap { ISODate.parse($0["timestamp"]) },
      activity: BoundedFile.tail(filePath, maxBytes: Self.subagentTailBytes)
        .map { ClaudeParsers.tailActivity($0, includeSidechain: true) } ?? TailActivity()
    )
    if subagentCache.count > 2048 {
      subagentCache.removeAll()
    }
    subagentCache[filePath] = entry
    return entry
  }

  /// `<projects>/<slug>/<sessionId>.jsonl` → `<projects>/<slug>/<sessionId>/subagents`.
  static func subagentDirectory(_ transcriptPath: String) -> String {
    let base = transcriptPath.hasSuffix(".jsonl") ? String(transcriptPath.dropLast(6)) : transcriptPath
    return base + "/subagents"
  }

  static func file(_ directory: String, _ id: String, _ suffix: String) -> String {
    "\(directory)/agent-\(id).\(suffix)"
  }

  /// Agent ids from `agent-<id>.jsonl` and `agent-<id>.meta.json` names.
  static func agentIDs(in names: some Sequence<String>) -> Set<String> {
    var ids = Set<String>()
    for name in names where name.hasPrefix("agent-") {
      for suffix in [".meta.json", ".jsonl"] where name.hasSuffix(suffix) {
        let id = String(name.dropFirst(6).dropLast(suffix.count))
        if ClaudeParsers.isAgentID(id) {
          ids.insert(id)
        }
      }
    }
    return ids
  }
}
