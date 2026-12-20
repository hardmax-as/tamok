import Foundation
import TamokProtocol

/// Pure parsers for Codex CLI rollouts and `session_index.jsonl` (verified on codex-cli 0.169.0,
/// docs/versions/2026-11-27-codex-rollouts.md). Never reads `config.toml` or `auth.json`.
public enum CodexParsers {
  public struct SessionMeta: Equatable, Sendable {
    public var id: String
    public var cwd: String
    public var startedAt: Date?
    /// Set on a subagent's own rollout (CodexSubagents.swift, TAM-47): the thread that spawned it.
    public var parentThreadID: String?
    public var nickname: String?
    /// "/root/<task_name>".
    public var agentPath: String?
  }

  /// Line 1 of a rollout: `{"type":"session_meta","payload":{"id","cwd","timestamp",…}}`.
  public static func sessionMeta(_ line: Data) -> SessionMeta? {
    guard let object = JSONLines.object(line), object["type"] as? String == "session_meta",
          let payload = object["payload"] as? [String: Any],
          let id = payload["id"] as? String, let cwd = payload["cwd"] as? String
    else { return nil }
    return SessionMeta(
      id: id,
      cwd: cwd,
      startedAt: ISODate.parse(payload["timestamp"]),
      parentThreadID: (payload["parent_thread_id"] as? String).flatMap { $0.count <= 64 ? $0 : nil },
      nickname: (payload["agent_nickname"] as? String).map { $0.oneLine(limit: 64) },
      agentPath: (payload["agent_path"] as? String).map { $0.oneLine(limit: 200) }
    )
  }

  /// `session_index.jsonl` → thread id → name (the last line for an id wins).
  public static func index(_ data: Data) -> [String: String] {
    var names: [String: String] = [:]
    for line in JSONLines.objects(data) {
      if let id = line["id"] as? String, let name = line["thread_name"] as? String, !name.isEmpty {
        names[id] = name
      }
    }
    return names
  }

  /// Thread id from `rollout-<local time>-<uuid>.jsonl`.
  public static func threadID(fromRolloutName name: String) -> String? {
    let pattern = /([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jsonl$/
    guard let match = name.firstMatch(of: pattern) else {
      return nil
    }
    return String(match.1)
  }
}

/// Reads Codex rollouts and thread names. Read-only under `baseDirectory`.
public actor CodexEnricher {
  public struct Configuration: Sendable {
    /// `~/.codex` (never redirected; tests point it at a fixture directory).
    public var baseDirectory: URL
    public var transcriptTailBytes: Int
    var tuiInventory: @Sendable (URL) async -> CodexTUIInventory = CodexTUIControl.read
    var tuiListeners: @Sendable (Int32) -> Set<UInt16> = CodexTUIInventory.listeners
    public var statusTailBytes: Int

    public init(
      baseDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex"),
      transcriptTailBytes: Int = 4 * 1024 * 1024,
      statusTailBytes: Int = 512 * 1024
    ) {
      self.baseDirectory = baseDirectory
      self.transcriptTailBytes = transcriptTailBytes
      self.statusTailBytes = statusTailBytes
    }
  }

  /// What one capped tail read of a rollout says, cached on its (mtime, size).
  struct RolloutTail {
    var model: SessionModel?
    var stat: BoundedFile.Stat?
    var status: CodexParsers.TurnStatus
    var lastAssistant: String?
    var activity: TailActivity
  }

  struct Rollout {
    var path: String
    var meta: CodexParsers.SessionMeta
    var modified: Date
  }

  let configuration: Configuration
  /// session_meta never changes within a file, so it is read once per path.
  private var metaCache: [String: CodexParsers.SessionMeta] = [:]
  private var indexCache: (stat: BoundedFile.Stat, names: [String: String])?
  /// Tail-derived status per rollout, cached on (mtime, size): rollouts are polled every few seconds.
  private var tailCache: [String: RolloutTail] = [:]
  /// Subagent rollout paths by thread id, with the parent thread they belong to (CodexSubagents.swift).
  var subagentRollouts: [String: (parent: String, path: String)] = [:]
  /// Rollout paths by thread id (a directory walk; thread files never move).
  private var rolloutPaths: [String: String] = [:]

  public init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
  }

  /// Join processes to root threads before reading any conversation content.
  public func enrich(processes: [CodexProcess]) async -> [Int32: AgentEnrichment] {
    await enrich(processes: processes, writablePaths: [:])
  }

  func enrich(
    processes: [CodexProcess], writablePaths: [Int32: Set<String>], mode: CodexDiscoveryMode = .standard
  ) async -> [Int32: AgentEnrichment] {
    if case let .verifyTUI(selection) = mode {
      return await verifyTUI(selection, processes: processes, writers: writablePaths)
    }
    guard let earliest = processes.map(\.startedAt).min() else { return [:] }
    let requireWriter = mode != .standard && FileManager.default.fileExists(
      atPath: configuration.baseDirectory.appending(path: "thread-writer-locks").path
    )
    var paths = sessionWriterPaths(writablePaths)
    let bindings = requireWriter ? await tuiBindings(
      processes: processes.filter { writablePaths[$0.pid, default: []].isEmpty }
    ) : [:]
    let ids = paths.values.flatMap { $0.compactMap { CodexParsers.threadID(fromRolloutName: $0) } }
    let all = recentRollouts(
      since: earliest.addingTimeInterval(-60),
      including: Set(processes.compactMap(\.resumedThreadID) + ids + bindings.values.map(\.thread))
    )
    addTUIPaths(bindings, processes: processes, rollouts: all, paths: &paths)
    // A subagent's rollout has its parent's cwd; it is never the process's own thread (TAM-47).
    let rollouts = all.filter { $0.meta.parentThreadID == nil }
    let subagentPaths = Set(all.filter { $0.meta.parentThreadID != nil }.map(\.path))
    let matches = Self.matchRollouts(
      processes: processes, rollouts: rollouts, writablePaths: paths.mapValues { $0.subtracting(subagentPaths) }
    )
    let names = mode == .verifyTerminalIdentity ? [:] : threadNames()
    var result: [Int32: AgentEnrichment] = [:]
    let useHooks = requireWriter && mode == .terminal
    let ambiguous = useHooks ? ambiguousHookDirectories(rollouts: rollouts, matches: matches) : []
    for process in processes {
      guard let match = matches[process.pid],
            paths[process.pid]?.contains(match.path) == true || (!requireWriter && permitsLaunchMatch(
              match,
              for: process
            ))
      else {
        result[process.pid] = unresolved(process, match: matches[process.pid], mode: mode, ambiguous: ambiguous)
        continue
      }
      if mode == .verifyTerminalIdentity {
        result[process.pid] = AgentEnrichment(
          agent: .codex, agentSessionID: match.meta.id, state: .unknown, statusSource: .stateFile, cwd: process.cwd
        )
        result[process.pid]?.codexTUIPort = bindings[process.pid]?.port
        continue
      }
      var enrichment = enrichment(rollout: match, names: names)
      enrichment.codexTUIPort = bindings[process.pid]?.port
      enrichment.subagents = subagents(of: match.meta.id, among: all)
      result[process.pid] = enrichment
    }
    return result
  }

  private func unresolved(
    _ process: CodexProcess, match: Rollout?, mode: CodexDiscoveryMode, ambiguous: Set<String>
  ) -> AgentEnrichment {
    var unresolved = AgentEnrichment(agent: .codex, state: .unknown, statusSource: .heuristic, cwd: process.cwd)
    if mode == .terminal, let match, !ambiguous.contains(Self.normalize(match.meta.cwd)),
       permitsLaunchMatch(match, for: process)
    {
      unresolved.codexHookThreadID = match.meta.id
    }
    return unresolved
  }

  private func enrichment(rollout: Rollout, names: [String: String]) -> AgentEnrichment {
    let summary = tailSummary(path: rollout.path)
    let status = summary.status
    let lastAssistant = summary.lastAssistant
    var title = names[rollout.meta.id]
    if title == nil, let head = BoundedFile.head(rollout.path, maxBytes: 512 * 1024) {
      title = CodexParsers.transcript(head, limit: Int.max).first { $0.role == .user }?.text
    }
    let state = status.state
    return AgentEnrichment(
      agent: .codex,
      agentSessionID: rollout.meta.id,
      title: title?.oneLine(limit: WireLimits.maxPreviewCharacters),
      state: state,
      statusSource: state == .unknown ? .heuristic : .stateFile,
      updatedAt: status.lastEventAt ?? rollout.modified,
      cwd: rollout.meta.cwd,
      preview: lastAssistant?.oneLine(limit: WireLimits.maxPreviewCharacters),
      transcriptPath: rollout.path,
      lastActivityAt: summary.activity.lastActivityAt,
      activityLine: summary.activity.activityLine,
      model: summary.model
    )
  }

  func tailSummary(path: String) -> RolloutTail {
    // The size, the cache check and the tail come from one descriptor.
    let sample: (stat: BoundedFile.Stat, tail: Data?)? = BoundedFile.open(path) { file in
      (file.stat, tailCache[path]?.stat == file.stat ? nil : file.tail(maxBytes: configuration.statusTailBytes))
    }
    let stat = sample?.stat
    if let stat, let cached = tailCache[path], cached.stat == stat {
      return cached
    }
    let tail = sample?.tail ?? Data()
    var status = CodexParsers.turnStatus(tail)
    var model = CodexParsers.sessionModel(tail)
    // Every byte since the previous sample fits in this read. Keep timestamped observations across appends.
    if let previous = tailCache[path], let before = previous.stat, let stat,
       stat.size > before.size, stat.size - before.size <= UInt64(tail.count)
    {
      if status.inTurn == nil {
        status = previous.status
      }
      if model == nil, previous.model?.observedAt != nil {
        model = previous.model
      }
    }
    let summary = RolloutTail(
      model: model ?? CodexThreadModel.read(base: configuration.baseDirectory, rollout: path),
      stat: stat,
      status: status,
      lastAssistant: CodexParsers.transcript(tail, limit: 50).last { $0.role == .assistant }?.text,
      activity: CodexParsers.tailActivity(tail)
    )
    if stat != nil {
      if tailCache.count > 512 {
        tailCache.removeAll()
      }
      tailCache[path] = summary
    }
    return summary
  }

  /// Last activity for a thread id (herdr panes report the native thread id).
  public func lastActivity(threadID: String) -> TailActivity? {
    tailSummary(threadID: threadID)?.activity
  }

  func tailSummary(threadID: String) -> RolloutTail? {
    let path = rolloutPaths[threadID] ?? rolloutPath(threadID: threadID)
    guard let path else { return nil }
    rolloutPaths[threadID] = path
    return tailSummary(path: path)
  }

  /// Read fresh rollouts and any thread explicitly resumed by a running process in the same bounded scan.
  func recentRollouts(since: Date, including resumed: Set<String> = []) -> [Rollout] {
    let root = configuration.baseDirectory.appending(path: "sessions")
    guard let enumerator = FileManager.default.enumerator(atPath: root.path) else { return [] }
    var result: [Rollout] = []
    var visited = 0
    while let relative = enumerator.nextObject() as? String {
      visited += 1
      if visited > 50000 {
        break
      }
      let name = (relative as NSString).lastPathComponent
      guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { continue }
      let path = root.appending(path: relative).path
      guard let stat = BoundedFile.stat(path) else { continue }
      if stat.modified < since {
        guard !resumed.isEmpty, let id = CodexParsers.threadID(fromRolloutName: name),
              resumed.contains(id) else { continue }
      }
      guard let meta = meta(path: path) else { continue }
      result.append(Rollout(path: path, meta: meta, modified: stat.modified))
    }
    return result
  }

  private func meta(path: String) -> CodexParsers.SessionMeta? {
    if let cached = metaCache[path] {
      return cached
    }
    guard let line = BoundedFile.firstLine(path, maxBytes: 1024 * 1024),
          let meta = CodexParsers.sessionMeta(line)
    else { return nil }
    metaCache[path] = meta
    return meta
  }

  private func threadNames() -> [String: String] {
    let path = configuration.baseDirectory.appending(path: "session_index.jsonl").path
    let cached = indexCache
    let read: (stat: BoundedFile.Stat, names: [String: String])? = BoundedFile.open(path) { file in
      if let cached, cached.stat == file.stat {
        return cached
      }
      return (file.stat, file.tail(maxBytes: 4 * 1024 * 1024).map(CodexParsers.index) ?? [:])
    }
    guard let read else { return [:] }
    indexCache = read
    return read.names
  }

  /// The last `limit` entries from the tail of a rollout.
  public func transcript(path: String, limit: Int) -> [TranscriptEntry] {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return [] }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return [] }
    return transcript(handle: handle, size: UInt64(info.st_size), limit: limit)
  }

  /// The rollout for a thread id (for sources such as herdr that report the native thread id).
  public func rolloutPath(threadID: String) -> String? {
    guard threadID.wholeMatch(of: /[0-9a-f-]{36}/) != nil else { return nil }
    let root = configuration.baseDirectory.appending(path: "sessions")
    guard let enumerator = FileManager.default.enumerator(atPath: root.path) else { return nil }
    while let relative = enumerator.nextObject() as? String {
      if relative.hasSuffix("\(threadID).jsonl") {
        return root.appending(path: relative).path
      }
    }
    return nil
  }

  static func normalize(_ path: String) -> String {
    path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
  }
}
