import Foundation
import TamokProtocol

/// A running interactive Antigravity (`agy`) process to match to its conversation.
public struct GeminiProcess: Equatable, Sendable {
  public var pid: Int32
  public var cwd: String
  public var startedAt: Date
  public var resumedConversationID: String?
  public var cliModel: String?
  public var cliEffort: String?

  public init(
    pid: Int32,
    cwd: String,
    startedAt: Date,
    resumedConversationID: String? = nil,
    cliModel: String? = nil,
    cliEffort: String? = nil
  ) {
    self.pid = pid
    self.cwd = cwd
    self.startedAt = startedAt
    self.resumedConversationID = resumedConversationID
    self.cliModel = cliModel
    self.cliEffort = cliEffort
  }
}

/// Reads Google Antigravity (`agy`) conversation metadata and transcripts. Read-only under `baseDirectory`.
public actor GeminiEnricher {
  public typealias OpenConversationLookup = @Sendable ([Int32], any CommandRunner, URL) async -> [Int32: Set<String>]

  public struct Configuration: Sendable {
    /// `~/.gemini/antigravity-cli` (never redirected; tests point it at a fixture directory).
    public var baseDirectory: URL
    public var transcriptTailBytes: Int
    public var statusTailBytes: Int
    public var titleHeadBytes: Int
    var openConversationIDsOverride: OpenConversationLookup?
    var openConversationIDs: OpenConversationLookup {
      get { openConversationIDsOverride ?? GeminiTerminalProcess.openConversationIDs }
      set { openConversationIDsOverride = newValue }
    }

    public init(
      baseDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".gemini/antigravity-cli"),
      transcriptTailBytes: Int = 4 * 1024 * 1024,
      statusTailBytes: Int = 512 * 1024,
      titleHeadBytes: Int = 512 * 1024
    ) {
      self.baseDirectory = baseDirectory
      self.transcriptTailBytes = transcriptTailBytes
      self.statusTailBytes = statusTailBytes
      self.titleHeadBytes = titleHeadBytes
    }
  }

  struct TailSummary {
    var stat: BoundedFile.Stat?
    var status = GeminiParsers.TurnStatus()
    var model: SessionModel?
    var lastAssistant: String?
    var firstPrompt: String?
    var activity = TailActivity()
  }

  let configuration: Configuration
  private var metadataCache: (stat: BoundedFile.Stat, entries: [String: GeminiParsers.ConversationMeta])?
  private var lastConversationsCache: (stat: BoundedFile.Stat, entries: [String: String])?
  private var tailCache: [String: TailSummary] = [:]

  public init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
  }

  /// Enriches running interactive `agy` processes with conversation binding, status, preview and model.
  public func enrich(
    processes: [GeminiProcess],
    openIDs: [Int32: Set<String>] = [:],
    verifyOnly: Bool = false
  ) -> [Int32: AgentEnrichment] {
    guard !processes.isEmpty else { return [:] }
    let meta = conversationMetadata()
    let last = lastConversations()
    let bound = GeminiBinding.match(
      processes: processes,
      openIDs: openIDs,
      metadata: meta,
      lastConversations: last,
      transcriptModified: { [self] id in
        transcriptPath(conversationID: id).flatMap { BoundedFile.stat($0)?.modified }
      }
    )
    var result: [Int32: AgentEnrichment] = [:]
    for process in processes {
      guard let conversationID = bound[process.pid] else {
        result[process.pid] = AgentEnrichment(
          agent: .gemini,
          state: .unknown,
          statusSource: .heuristic,
          updatedAt: process.startedAt,
          cwd: process.cwd,
          model: GeminiParsers.sessionModel(
            Data(), fallbackModel: process.cliModel, fallbackEffort: process.cliEffort
          )
        )
        continue
      }
      if verifyOnly {
        result[process.pid] = AgentEnrichment(
          agent: .gemini,
          agentSessionID: conversationID,
          state: .unknown,
          statusSource: .stateFile,
          cwd: process.cwd
        )
        continue
      }
      result[process.pid] = enrichment(
        for: process,
        conversationID: conversationID,
        metadata: meta[conversationID],
        hasOpenLock: openIDs[process.pid]?.contains(conversationID) == true
      )
    }
    return result
  }

  private func enrichment(
    for process: GeminiProcess,
    conversationID: String,
    metadata: GeminiParsers.ConversationMeta?,
    hasOpenLock: Bool
  ) -> AgentEnrichment {
    let path = transcriptPath(conversationID: conversationID)
    let tail = path.map { tailSummary(path: $0) }
    let model = tail?.model ?? GeminiParsers.sessionModel(
      Data(), fallbackModel: process.cliModel, fallbackEffort: process.cliEffort
    )
    let (state, statusSource) = resolvedState(tail: tail, hasOpenLock: hasOpenLock, hasTranscript: path != nil)
    let title = metadata?.title ?? tail?.firstPrompt
    let preview = tail?.lastAssistant ?? metadata?.preview
    let updatedAt = [tail?.status.lastEventAt, tail?.activity.lastActivityAt, metadata?.updatedAt, tail?.stat?.modified]
      .compactMap(\.self).max() ?? process.startedAt
    return AgentEnrichment(
      agent: .gemini,
      agentSessionID: conversationID,
      title: title?.oneLine(limit: WireLimits.maxPreviewCharacters),
      state: state,
      statusSource: statusSource,
      updatedAt: updatedAt,
      cwd: process.cwd,
      preview: preview?.oneLine(limit: WireLimits.maxPreviewCharacters),
      transcriptPath: path,
      lastActivityAt: tail?.activity.lastActivityAt ?? metadata?.updatedAt,
      activityLine: tail?.activity.activityLine,
      model: model
    )
  }

  private func resolvedState(
    tail: TailSummary?,
    hasOpenLock: Bool,
    hasTranscript: Bool
  ) -> (SessionState, StatusSource) {
    if let turn = tail?.status, turn.state != .unknown {
      return (turn.state, .stateFile)
    }
    if hasOpenLock || hasTranscript {
      return (.idle, .stateFile)
    }
    return (.unknown, .heuristic)
  }

  /// Canonical path to a conversation's transcript JSONL if it exists on disk.
  public func transcriptPath(conversationID: String) -> String? {
    guard let uuid = UUID(uuidString: conversationID) else { return nil }
    let id = uuid.uuidString.lowercased()
    let logs = configuration.baseDirectory
      .appending(path: "brain")
      .appending(path: id)
      .appending(path: ".system_generated/logs")
    let compact = logs.appending(path: "transcript.jsonl").path
    if FileManager.default.fileExists(atPath: compact) {
      return compact
    }
    let full = logs.appending(path: "transcript_full.jsonl").path
    if FileManager.default.fileExists(atPath: full) {
      return full
    }
    return nil
  }

  /// Last `limit` entries from a conversation's transcript file.
  public func transcript(path: String, limit: Int) -> [TranscriptEntry] {
    guard let data = BoundedFile.tail(path, maxBytes: configuration.transcriptTailBytes) else { return [] }
    return GeminiParsers.transcript(data, limit: limit)
  }

  /// Last activity for a conversation id (for sources that report a native conversation id).
  public func lastActivity(conversationID: String) -> TailActivity? {
    transcriptPath(conversationID: conversationID).map { tailSummary(path: $0).activity }
  }

  /// Last observed model for a conversation id.
  func observedModel(conversationID: String) -> SessionModel? {
    transcriptPath(conversationID: conversationID).flatMap { tailSummary(path: $0).model }
  }

  func tailSummary(path: String) -> TailSummary {
    let cached = tailCache[path]
    let (statusBytes, headBytes) = (configuration.statusTailBytes, configuration.titleHeadBytes)
    let summary: TailSummary? = BoundedFile.open(path) { file in
      if let cached, cached.stat == file.stat {
        return cached
      }
      return Self.readTailSummary(file: file, cached: cached, statusBytes: statusBytes, headBytes: headBytes)
    }
    guard let summary else { return TailSummary() }
    if tailCache.count > 512 {
      tailCache.removeAll()
    }
    tailCache[path] = summary
    return summary
  }

  private static func readTailSummary(
    file: BoundedFile.Opened,
    cached: TailSummary?,
    statusBytes: Int,
    headBytes: Int
  ) -> TailSummary {
    let tail = file.tail(maxBytes: statusBytes) ?? Data()
    var status = GeminiParsers.turnStatus(tail)
    var model = GeminiParsers.sessionModel(tail)
    if let previous = cached, let before = previous.stat,
       file.stat.size > before.size, file.stat.size - before.size <= UInt64(tail.count)
    {
      if status.state == .unknown {
        status = previous.status
      }
      if model == nil, previous.model?.observedAt != nil {
        model = previous.model
      }
    }
    let recentEntries = GeminiParsers.transcript(tail, limit: 50)
    var firstPrompt = recentEntries.first { $0.role == .user }?.text
    if firstPrompt == nil, let head = file.head(maxBytes: headBytes) {
      firstPrompt = GeminiParsers.transcript(head, limit: 20).first { $0.role == .user }?.text
    }
    return TailSummary(
      stat: file.stat,
      status: status,
      model: model,
      lastAssistant: recentEntries.last { $0.role == .assistant }?.text,
      firstPrompt: firstPrompt,
      activity: GeminiParsers.tailActivity(tail)
    )
  }

  private func conversationMetadata() -> [String: GeminiParsers.ConversationMeta] {
    let path = configuration.baseDirectory.appending(path: "cache/conversation_metadata.json").path
    let cached = metadataCache
    let read: (stat: BoundedFile.Stat, entries: [String: GeminiParsers.ConversationMeta])? = BoundedFile.open(path) {
      if let cached, cached.stat == $0.stat {
        return cached
      }
      let entries = $0.whole(maxBytes: 4 * 1024 * 1024).map(GeminiParsers.metadata) ?? [:]
      return ($0.stat, entries)
    }
    guard let read else { return [:] }
    metadataCache = read
    return read.entries
  }

  private func lastConversations() -> [String: String] {
    let path = configuration.baseDirectory.appending(path: "cache/last_conversations.json").path
    let cached = lastConversationsCache
    let read: (stat: BoundedFile.Stat, entries: [String: String])? = BoundedFile.open(path) {
      if let cached, cached.stat == $0.stat {
        return cached
      }
      let entries = $0.whole(maxBytes: 1024 * 1024).map(GeminiParsers.lastConversations) ?? [:]
      return ($0.stat, entries)
    }
    guard let read else { return [:] }
    lastConversationsCache = read
    return read.entries
  }
}

extension GeminiEnricher {
  /// Queries open conversation IDs held by live `agy` PIDs (one batched `lsof`).
  func openConversationIDs(pids: [Int32], runner: any CommandRunner) async -> [Int32: Set<String>] {
    await openConversationIDsWithStatus(pids: pids, runner: runner).ids
  }

  func openConversationIDsWithStatus(
    pids: [Int32], runner: any CommandRunner
  ) async -> (ids: [Int32: Set<String>], isComplete: Bool) {
    guard !pids.isEmpty else { return ([:], true) }
    if let override = configuration.openConversationIDsOverride {
      return await (override(pids, runner, configuration.baseDirectory), true)
    }
    return await GeminiTerminalProcess.openConversationIDsWithStatus(
      pids: pids, runner: runner, baseDirectory: configuration.baseDirectory
    )
  }
}
