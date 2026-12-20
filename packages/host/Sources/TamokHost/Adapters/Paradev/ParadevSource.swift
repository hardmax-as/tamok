import Foundation
import TamokProtocol

/// Paradev (formerly Superset) workspace & task observer (`~/.paradev/local.db` + `~/.paradev/app-state.json`).
///
/// Paradev does not expose a recipient-verified local terminal write API outside its own Electron/relay host,
/// so `ParadevSource` runs in strict **verified read-only observation mode**: every write refuses cleanly with
/// `SourceError.readOnly(Self.writeRefusal)`. When a live terminal multiplexer session already owns the same
/// worktree or agent session ID, `SessionRegistry.reconcileParadev` drops the duplicate Paradev row and merges
/// Paradev's repo/branch metadata onto the live session.
public actor ParadevSource: SessionSource {
  public struct Snapshot: Equatable, Sendable {
    public var workspaces: [ParadevWorkspace]
    public var appState: ParadevAppState

    public init(workspaces: [ParadevWorkspace], appState: ParadevAppState = .init()) {
      self.workspaces = workspaces
      self.appState = appState
    }
  }

  public struct Configuration: Sendable {
    public var homeDirectory: URL?
    public var maxDatabaseBytes: Int

    public init(
      homeDirectory: URL? = ParadevParsers.defaultHomeDirectory(),
      maxDatabaseBytes: Int = ReadOnlySQLite.defaultMaxBytes
    ) {
      self.homeDirectory = homeDirectory
      self.maxDatabaseBytes = maxDatabaseBytes
    }
  }

  public static let writeRefusal =
    "Paradev sessions are read-only in Tamok. Answer in Paradev or run the agent in a supported terminal multiplexer."

  public nonisolated let id = "paradev"
  public nonisolated var writeRefusal: String? {
    Self.writeRefusal
  }

  private let configuration: Configuration
  private let runner: any CommandRunner
  private let claude: ClaudeCodeEnricher
  private let codex: CodexEnricher
  private let gemini: GeminiEnricher
  private let worktrees: WorktreeResolver
  private let loader: (@Sendable () async throws -> Snapshot?)?
  private var records: [String: (workspace: ParadevWorkspace, hint: ParadevAppState.AgentHint?)] = [:]

  public init(
    configuration: Configuration = .init(),
    runner: any CommandRunner = ProcessCommandRunner(),
    claude: ClaudeCodeEnricher = ClaudeCodeEnricher(runner: ProcessCommandRunner()),
    codex: CodexEnricher = CodexEnricher(),
    gemini: GeminiEnricher = GeminiEnricher(),
    worktrees: WorktreeResolver = WorktreeResolver(runner: ProcessCommandRunner()),
    loader: (@Sendable () async throws -> Snapshot?)? = nil
  ) {
    self.configuration = configuration
    self.runner = runner
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.worktrees = worktrees
    self.loader = loader
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }

  public func discover() async throws -> [SessionSummary] {
    guard let snapshot = await loadSnapshot() else {
      records = [:]
      return []
    }
    var summaries: [SessionSummary] = []
    var fresh: [String: (workspace: ParadevWorkspace, hint: ParadevAppState.AgentHint?)] = [:]
    for workspace in snapshot.workspaces {
      let wireID = "\(id):\(workspace.id)"
      let hint = snapshot.appState.workspaceHints[workspace.id]
      let summary = await buildSummary(wireID: wireID, workspace: workspace, hint: hint)
      fresh[wireID] = (workspace, hint)
      summaries.append(summary)
    }
    records = fresh
    return summaries
  }

  public func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    let entry = try await record(for: sessionID)
    guard let agent = entry.workspace.agentKind ?? entry.hint?.agent,
          let nativeID = entry.workspace.agentSessionID ?? entry.hint?.agentSessionID
    else {
      throw SourceError.notSupported
    }
    let cwd = entry.workspace.worktreePath ?? entry.workspace.mainRepoPath
    guard let path = await resolveTranscriptPath(agent: agent, nativeID: nativeID, cwd: cwd) else {
      throw SourceError.notSupported
    }
    switch agent {
    case "claude":
      return await claude.transcript(path: path, limit: limit)
    case "codex":
      return await codex.transcript(path: path, limit: limit)
    case "gemini":
      return await gemini.transcript(path: path, limit: limit)
    default:
      throw SourceError.notSupported
    }
  }

  public func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    throw SourceError.notSupported
  }

  public func send(text _: String, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.writeRefusal)
  }

  public func paste(text _: String, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.writeRefusal)
  }

  public func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.writeRefusal)
  }

  public func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}

private extension ParadevSource {
  func record(for sessionID: String) async throws -> (workspace: ParadevWorkspace, hint: ParadevAppState.AgentHint?) {
    if let existing = records[sessionID] {
      return existing
    }
    guard sessionID.hasPrefix("\(id):") else { throw SourceError.unknownSession(sessionID) }
    _ = try await discover()
    guard let found = records[sessionID] else { throw SourceError.unknownSession(sessionID) }
    return found
  }

  func loadSnapshot() async -> Snapshot? {
    if let loader {
      return try? await loader()
    }
    guard let home = configuration.homeDirectory else { return nil }
    let appState = readAppState(beneath: home)
    let runner = runner
    do {
      let rows = try await ReadOnlySQLite.withSnapshot(
        beneath: home,
        relativeComponents: ["local.db"],
        maxBytes: configuration.maxDatabaseBytes
      ) { copyURL, hasWAL in
        try await ReadOnlySQLite.queryRows(
          at: copyURL,
          hasWAL: hasWAL,
          sql: ParadevParsers.workspacesSQL,
          limit: ParadevParsers.maxWorkspaces,
          runner: runner
        )
      }
      let workspaces = try ParadevParsers.parseSQLiteRows(rows, hints: appState.workspaceHints)
      return Snapshot(workspaces: workspaces, appState: appState)
    } catch ReadOnlySQLiteError.missing {
      return nil
    } catch {
      DiscoveryCoverage.incomplete()
      return nil
    }
  }

  func readAppState(beneath home: URL) -> ParadevAppState {
    let url = home.appending(path: "app-state.json")
    guard let data = BoundedFile.open(
            beneath: home,
            file: url,
            { $0.whole(maxBytes: ParadevParsers.maxAppStateBytes) }
          ),
          let parsed = try? ParadevParsers.parseAppState(data)
    else {
      return ParadevAppState()
    }
    return parsed
  }

  func buildSummary(
    wireID: String,
    workspace: ParadevWorkspace,
    hint: ParadevAppState.AgentHint?
  ) async -> SessionSummary {
    let cwd = workspace.worktreePath ?? workspace.mainRepoPath
    let resolved: WorktreeResolver.Resolution? = if let cwd {
      await worktrees.resolve(cwd: cwd)
    } else {
      nil
    }
    let agent = workspace.agentKind ?? hint?.agent ?? "paradev"
    let nativeID = workspace.agentSessionID ?? hint?.agentSessionID
    let state = ParadevParsers.mapState(workspace, hintStatus: hint?.status)
    let title = workspace.taskTitle ?? workspace.name
    let capabilities: SessionCapabilities = await hasReadableTranscript(agent: agent, nativeID: nativeID, cwd: cwd)
      ? [.readTranscript]
      : []
    let subtitle = workspace.taskStatus ?? workspace.projectName
    var summary = SessionSummary(
      id: wireID,
      title: title.oneLine(limit: WireLimits.maxPreviewCharacters),
      agent: agent,
      agentSessionID: nativeID,
      source: id,
      cwd: cwd,
      state: state,
      statusSource: .stateFile,
      updatedAt: workspace.updatedAt,
      repoRoot: resolved?.repoRoot ?? workspace.mainRepoPath,
      branch: resolved?.branch ?? workspace.branch,
      capabilities: capabilities
    )
    summary.inboxRow = subtitle.map { InboxRow(activityLine: ActivityLine.cap($0)) }
    return summary
  }

  func resolveTranscriptPath(agent: String, nativeID: String, cwd: String?) async -> String? {
    switch agent {
    case "claude":
      await claude.transcriptPath(sessionId: nativeID, cwd: cwd)
    case "codex":
      await codex.rolloutPath(threadID: nativeID)
    case "gemini":
      await gemini.transcriptPath(conversationID: nativeID)
    default:
      nil
    }
  }

  func hasReadableTranscript(agent: String, nativeID: String?, cwd: String?) async -> Bool {
    guard let nativeID, let path = await resolveTranscriptPath(agent: agent, nativeID: nativeID, cwd: cwd) else {
      return false
    }
    switch agent {
    case "claude":
      return await !claude.transcript(path: path, limit: 1).isEmpty
    case "codex":
      return await !codex.transcript(path: path, limit: 1).isEmpty
    case "gemini":
      return await !gemini.transcript(path: path, limit: 1).isEmpty
    default:
      return false
    }
  }
}
