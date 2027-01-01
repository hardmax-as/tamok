import Foundation
import TamokProtocol

/// One live Claude Code session, from `claude agents --json` or `~/.claude/sessions/<pid>.json`.
/// Field names verified against Claude Code 2.1.332 (docs/versions/2026-11-27-claude-code-session-files.md).
public struct ClaudeLiveSession: Equatable, Sendable {
  public var pid: Int32
  public var sessionId: String
  public var cwd: String?
  /// `busy`, `idle`, `waiting` or `shell`.
  public var status: String
  /// Set while a dialog is open, e.g. `"dialog open"`.
  public var waitingFor: String?
  public var name: String?
  public var startedAt: Date?
  public var updatedAt: Date?
  /// `interactive` for a session in a terminal; `background` and others are not (nil when not reported).
  public var kind: String?

  public var state: SessionState {
    ClaudeParsers.state(status: status, waitingFor: waitingFor)
  }
}

/// Pure parsers for Claude Code's files. Untrusted input: every text is capped, nothing is executed.
public enum ClaudeParsers {
  /// The live status alone. The enricher reconciles `shell` with the foreground turn.
  /// `waiting` + `waitingFor: "dialog open"` is a panel the user opened (/usage, /config …), not a choice
  /// for them: idle. Real prompts still come through the PermissionRequest/Notification hooks.
  public static func state(status: String, waitingFor: String?) -> SessionState {
    switch status {
    case "busy", "shell": .working
    case "waiting" where waitingFor == "dialog open": .idle
    case "waiting": .needsYou(reason: (waitingFor ?? "").contains("permission") ? .permission : .input)
    case "idle": .idle
    default: .unknown
    }
  }

  /// `claude agents --json`: an array of `{pid, sessionId, cwd, kind, name, startedAt, status, waitingFor?}`.
  public static func agentsList(_ data: Data) -> [ClaudeLiveSession]? {
    guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
    return array.compactMap(liveSession)
  }

  /// `~/.claude/sessions/<pid>.json`.
  public static func stateFile(_ data: Data) -> ClaudeLiveSession? {
    JSONLines.object(data).flatMap(liveSession)
  }

  static func liveSession(_ object: [String: Any]) -> ClaudeLiveSession? {
    guard let pid = (object["pid"] as? NSNumber)?.int32Value,
          let sessionId = object["sessionId"] as? String,
          let status = object["status"] as? String
    else { return nil }
    return ClaudeLiveSession(
      pid: pid,
      sessionId: sessionId,
      cwd: object["cwd"] as? String,
      status: status,
      waitingFor: object["waitingFor"] as? String,
      name: (object["name"] as? String).map { $0.oneLine(limit: WireLimits.maxPreviewCharacters) },
      startedAt: ISODate.fromMilliseconds(object["startedAt"]),
      updatedAt: ISODate.fromMilliseconds(object["statusUpdatedAt"] ?? object["updatedAt"]),
      kind: (object["kind"] as? String).map { String($0.prefix(32)) }
    )
  }

  /// Titles and preview from a transcript slice: last `custom-title`, last `ai-title`, first visible
  /// user prompt and last visible assistant text.
  public struct Titles: Equatable, Sendable {
    public var customTitle: String?
    public var aiTitle: String?
    public var firstPrompt: String?
    public var lastAssistant: String?
  }

  /// Polled every few seconds over megabytes of JSONL, so only candidate lines are parsed: a cheap
  /// byte search picks title lines, the first user line with text and the last assistant line with text.
  public static func titles(_ data: Data) -> Titles {
    var titles = Titles()
    let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
    func object(_ line: Data.SubSequence) -> [String: Any]? {
      line.count <= 2 * 1024 * 1024 ? JSONLines.object(Data(line)) : nil
    }
    for line in lines where line.firstRange(of: Marker.title) != nil {
      guard let object = object(line) else { continue }
      if object["type"] as? String == "custom-title", let value = object["customTitle"] as? String, !value.isEmpty {
        titles.customTitle = value
      } else if object["type"] as? String == "ai-title", let value = object["aiTitle"] as? String, !value.isEmpty {
        titles.aiTitle = value
      }
    }
    for line in lines where line.firstRange(of: Marker.user) != nil {
      if let text = object(line).flatMap({ transcriptEntries($0).first { $0.role == .user } })?.text {
        titles.firstPrompt = text
        break
      }
    }
    for line in lines.reversed() where line.firstRange(of: Marker.assistant) != nil {
      if let text = object(line).flatMap({ transcriptEntries($0).last { $0.role == .assistant } })?.text {
        titles.lastAssistant = text
        break
      }
    }
    return titles
  }

  private enum Marker {
    static let title = Data("-title\"".utf8)
    static let user = Data("\"type\":\"user\"".utf8)
    static let assistant = Data("\"type\":\"assistant\"".utf8)
  }

  /// `~/.claude/projects/<slug>/`: every character outside `[A-Za-z0-9]` in the cwd becomes `-`.
  public static func projectSlug(cwd: String) -> String {
    String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
  }
}

/// Reads Claude Code's live state and transcripts. Read-only: it never writes under `baseDirectory`.
public actor ClaudeCodeEnricher {
  public struct Configuration: Sendable {
    /// `~/.claude` (never redirected; tests point it at a fixture directory).
    public var baseDirectory: URL
    /// The `claude` binary for `claude agents --json`; nil uses the state files only.
    public var claudeExecutable: String?
    public var transcriptTailBytes: Int
    public var titleTailBytes: Int
    public var titleHeadBytes: Int

    public init(
      baseDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude"),
      claudeExecutable: String? = Configuration.findClaude(),
      transcriptTailBytes: Int = 4 * 1024 * 1024,
      titleTailBytes: Int = 1024 * 1024,
      titleHeadBytes: Int = 512 * 1024
    ) {
      self.baseDirectory = baseDirectory
      self.claudeExecutable = claudeExecutable
      self.transcriptTailBytes = transcriptTailBytes
      self.titleTailBytes = titleTailBytes
      self.titleHeadBytes = titleHeadBytes
    }

    public static func findClaude() -> String? {
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
  }

  private struct TitleCacheEntry {
    var stat: BoundedFile.Stat
    var summary: TailSummary
    var modelLine: Range<UInt64>?

    func confirmedModel(in file: BoundedFile.Opened, tailCount: Int) -> SessionModel? {
      guard file.stat.identity == stat.identity, file.stat.size > stat.size,
            file.stat.size - stat.size <= UInt64(tailCount),
            let expected = summary.model, expected.observedAt != nil, let line = modelLine else { return nil }
      // A writer may rewrite the same inode before appending. Check the original line and both delimiters.
      let newline = Data([UInt8(ascii: "\n")])
      guard line.lowerBound == 0 || file.read(from: line.lowerBound - 1, count: 1) == newline,
            file.read(from: line.upperBound, count: 1) == newline,
            let bytes = file.read(from: line.lowerBound, count: line.count),
            ClaudeParsers.sessionModel(bytes) == expected else { return nil }
      return expected
    }
  }

  let configuration: Configuration
  private let runner: any CommandRunner
  private var titleCache: [String: TitleCacheEntry] = [:]
  /// Per subagent file: what its meta and tail said, cached on their (mtime, size) (ClaudeSubagents.swift).
  var subagentCache: [String: SubagentCacheEntry] = [:]
  /// After `claude agents --json` fails, fall back to state files for a minute before retrying.
  private var agentsCommandFailedAt: Date?

  public init(configuration: Configuration = Configuration(), runner: any CommandRunner) {
    self.configuration = configuration
    self.runner = runner
  }

  /// Live sessions by pid: `claude agents --json` when it works (official, read-only), else the
  /// state files. Only a matching state file can date the listed status.
  public func liveSessions() async -> [Int32: ClaudeLiveSession] {
    var sessions: [Int32: ClaudeLiveSession] = [:]
    if let listed = await agentsList() {
      for session in listed {
        sessions[session.pid] = session
      }
    } else {
      for session in stateFiles() {
        sessions[session.pid] = session
      }
      return sessions
    }
    for (pid, session) in sessions {
      if let file = stateFile(pid: pid), file.sessionId == session.sessionId,
         file.status == session.status, let updated = file.updatedAt
      {
        sessions[pid]?.updatedAt = updated
      }
    }
    return sessions
  }

  private func agentsList() async -> [ClaudeLiveSession]? {
    guard let claude = configuration.claudeExecutable else { return nil }
    if let failed = agentsCommandFailedAt, Date().timeIntervalSince(failed) < 60 {
      return nil
    }
    let request = CommandRequest(claude, ["agents", "--json"], timeout: .seconds(5), maxOutputBytes: 2 * 1024 * 1024)
    guard let result = try? await runner.run(request), result.status == 0, !result.truncated,
          let sessions = ClaudeParsers.agentsList(result.stdout)
    else {
      agentsCommandFailedAt = Date()
      return nil
    }
    return sessions
  }

  private func stateFile(pid: Int32) -> ClaudeLiveSession? {
    let path = configuration.baseDirectory.appending(path: "sessions/\(pid).json").path
    return BoundedFile.whole(path, maxBytes: 256 * 1024).flatMap(ClaudeParsers.stateFile)
  }

  private func stateFiles() -> [ClaudeLiveSession] {
    let directory = configuration.baseDirectory.appending(path: "sessions")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.filter { $0.hasSuffix(".json") }.prefix(1000).compactMap { name in
      BoundedFile.whole(directory.appending(path: name).path, maxBytes: 256 * 1024).flatMap(ClaudeParsers.stateFile)
    }
  }

  /// Enrichment for agent pids found in terminal sessions. Pids Claude does not know are absent.
  public func enrich(pids: [Int32]) async -> [Int32: AgentEnrichment] {
    guard !pids.isEmpty else { return [:] }
    let live = await liveSessions()
    var resolved: [(Int32, ClaudeLiveSession)] = []
    resolved.reserveCapacity(pids.count)
    for pid in pids {
      guard let session = live[pid] ?? stateFile(pid: pid) else { continue }
      resolved.append((pid, session))
    }
    func isActive(_ state: SessionState) -> Bool {
      switch state {
      case .working, .needsYou: true
      case .idle, .done, .failed, .unknown: false
      }
    }
    let activeSharedIDs = Set(resolved.compactMap { isActive($0.1.state) ? $0.1.sessionId : nil })
    var result: [Int32: AgentEnrichment] = [:]
    for (pid, session) in resolved {
      // When two live tabs resume the same Claude conversation UUID, an idle duplicate must not borrow
      // live tail activity, subagents or timestamps from the actively working peer's shared JSONL file.
      let suppressed = !isActive(session.state) && activeSharedIDs.contains(session.sessionId)
      result[pid] = enrichment(for: session, suppressedByActivePeer: suppressed)
    }
    return result
  }

  func enrichment(for session: ClaudeLiveSession, suppressedByActivePeer: Bool = false) -> AgentEnrichment {
    let path = transcriptPath(sessionId: session.sessionId, cwd: session.cwd)
    let tail = path.map(tailSummary(path:))
    let titles = tail?.titles ?? ClaudeParsers.Titles()
    let title = titles.customTitle ?? titles.aiTitle ?? session.name ?? titles.firstPrompt
    let end = tail?.turnEnd
    // A background command can keep presence in shell after the turn that launched it closes.
    let completedShell = session.status == "shell" && end?.explainsShell(reportedAt: session.updatedAt) == true
    let lastActivity = suppressedByActivePeer
      ? (session.updatedAt ?? session.startedAt)
      : (tail?.activity.lastActivityAt ?? end?.at ?? session.updatedAt)
    let updated = suppressedByActivePeer
      ? (session.updatedAt ?? session.startedAt)
      : ([session.updatedAt, lastActivity, end?.at].compactMap(\.self).max()
        ?? session.startedAt ?? path.flatMap { BoundedFile.stat($0)?.modified })
    let activityLine = suppressedByActivePeer ? nil : tail?.activity.activityLine
    let subagents = suppressedByActivePeer
      ? nil : path.map { self.subagents(transcriptPath: $0, ends: tail?.subagentEnds ?? [:]) }
    var enrichment = AgentEnrichment(
      agent: .claude,
      agentSessionID: session.sessionId,
      title: title?.oneLine(limit: WireLimits.maxPreviewCharacters),
      state: completedShell ? .idle : session.state,
      statusSource: .stateFile,
      updatedAt: updated,
      cwd: session.cwd,
      preview: titles.lastAssistant?.oneLine(limit: WireLimits.maxPreviewCharacters),
      transcriptPath: path,
      lastActivityAt: lastActivity,
      activityLine: activityLine,
      subagents: subagents,
      model: tail?.model
    )
    enrichment.backgroundShellsAfterTurn = completedShell
    return enrichment
  }

  /// Last activity for a transcript (herdr panes and other sources that know the session id).
  public func lastActivity(sessionId: String, cwd: String?) -> TailActivity? {
    transcriptPath(sessionId: sessionId, cwd: cwd).map { tailSummary(path: $0).activity }
  }

  /// `projects/<slug(cwd)>/<sessionId>.jsonl`, else a scan of the project directories.
  public func transcriptPath(sessionId: String, cwd: String?) -> String? {
    guard sessionId.wholeMatch(of: /[A-Za-z0-9-]{1,64}/) != nil else { return nil }
    let projects = configuration.baseDirectory.appending(path: "projects")
    let file = "\(sessionId).jsonl"
    if let cwd {
      let direct = projects.appending(path: ClaudeParsers.projectSlug(cwd: cwd)).appending(path: file).path
      if FileManager.default.fileExists(atPath: direct) {
        return direct
      }
    }
    let directories = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
    for directory in directories.prefix(5000) {
      let candidate = projects.appending(path: directory).appending(path: file).path
      if FileManager.default.fileExists(atPath: candidate) {
        return candidate
      }
    }
    return nil
  }

  struct TailSummary {
    var model: SessionModel?
    var titles = ClaudeParsers.Titles()
    var turnEnd: ClaudeParsers.TurnEnd?
    var activity = TailActivity()
    var subagentEnds: [String: SubagentSummary.Status] = [:]
  }

  /// Titles, tail activity and subagent ends from one capped tail read, cached by file identity, modification time and
  /// size.
  func tailSummary(path: String) -> TailSummary {
    // The size, the cache check, the tail and the head come from one descriptor.
    let cached = titleCache[path]
    let (headBytes, tailBytes) = (configuration.titleHeadBytes, configuration.titleTailBytes)
    let entry: TitleCacheEntry? = BoundedFile.open(path) { file in
      if let cached, cached.stat == file.stat {
        return cached
      }
      return Self.summary(file, headBytes: headBytes, tailBytes: tailBytes, previous: cached)
    }
    guard let entry else { return TailSummary() }
    titleCache[path] = entry
    return entry.summary
  }

  private static func summary(
    _ file: BoundedFile.Opened, headBytes: Int, tailBytes: Int, previous: TitleCacheEntry?
  ) -> TitleCacheEntry {
    let tail = file.tail(maxBytes: tailBytes)
    var model: SessionModel?
    var modelLine: Range<UInt64>?
    if let tail, let record = ClaudeParsers.modelRecord(tail) {
      let offset = file.stat.size - UInt64(tail.count)
      model = record.model
      modelLine = (offset + UInt64(record.bytes.lowerBound)) ..< (offset + UInt64(record.bytes.upperBound))
    } else if let tail, let previous, let confirmed = previous.confirmedModel(in: file, tailCount: tail.count) {
      model = confirmed
      modelLine = previous.modelLine
    }
    let activity = tail.map { ClaudeParsers.tailActivity($0) } ?? TailActivity()
    let ends = tail.map(ClaudeParsers.subagentEnds) ?? [:]
    var titles = tail.map(ClaudeParsers.titles) ?? ClaudeParsers.Titles()
    if titles.customTitle == nil, titles.aiTitle == nil || titles.firstPrompt == nil,
       let head = file.head(maxBytes: headBytes)
    {
      let early = ClaudeParsers.titles(head)
      titles.firstPrompt = early.firstPrompt ?? titles.firstPrompt
      titles.customTitle = titles.customTitle ?? early.customTitle
      titles.aiTitle = titles.aiTitle ?? early.aiTitle
    }
    let summary = TailSummary(
      model: model, titles: titles, turnEnd: tail.flatMap(ClaudeParsers.latestTurnEnd),
      activity: activity, subagentEnds: ends
    )
    return TitleCacheEntry(stat: file.stat, summary: summary, modelLine: modelLine)
  }

  /// The last `limit` entries from the tail of a transcript file.
  public func transcript(path: String, limit: Int) -> [TranscriptEntry] {
    // "Load earlier" reads a wider tail for one request (TranscriptReading.swift, TAM-179).
    let budget = TranscriptReading.tailBytes ?? configuration.transcriptTailBytes
    let read = BoundedFile.open(path) { opened in opened.tail(maxBytes: budget).map { ($0, opened.stat.size) } }
    guard let (data, size) = read else { return [] }
    TranscriptReading.report?.read(fileSize: size, budget: budget)
    return ClaudeParsers.transcript(
      data, limit: limit, startingAt: size - UInt64(data.count), includesStart: size <= UInt64(budget)
    )
  }
}
