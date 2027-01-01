import Foundation
import TamokProtocol

/// What runs inside each keeper session (TAM-144). The keeper reports program status (OSC 7501), but not which agent
/// runs, its native session id or its folder. The host finds those as it does for zmx and tmux: one `ps` snapshot,
/// rooted at the process the keeper started (the child of the keeper process that serves the session's socket), then
/// one batched `lsof` and the Claude Code and Codex readers. Nothing is written.
struct KeeperIdentity: Sendable {
  struct Found: Sendable, Equatable {
    var terminalPID: Int32?
    var pid: Int32?
    var agent: AgentKind?
    var catalogAgent: String?
    var isPlainShell = false
    var enrichment: AgentEnrichment?
    var cwd: String?
    var repoRoot: String?
    var branch: String?
  }

  let scanner: TerminalAgentScan
  let claude: ClaudeCodeEnricher
  let codex: CodexEnricher
  let gemini: GeminiEnricher
  let worktrees: WorktreeResolver

  init(
    runner: any CommandRunner,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    gemini: GeminiEnricher = GeminiEnricher(),
    kimi: KimiEnricher = KimiEnricher(),
    worktrees: WorktreeResolver
  ) {
    scanner = TerminalAgentScan(
      inspector: ProcessInspector(runner: runner), claude: claude, codex: codex, gemini: gemini, kimi: kimi
    )
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.worktrees = worktrees
  }

  /// Per session id, what runs under its keeper process. A keeper whose program has exited finds nothing.
  func scan(keepers: [String: Int32]) async -> [String: Found] {
    guard !keepers.isEmpty else { return [:] }
    let table = await scanner.inspector.snapshot()
    let startedEntries = keepers.compactMapValues { Self.programEntry(of: $0, in: table) }
    let ids = startedEntries.keys.sorted()
    guard !ids.isEmpty else { return [:] }
    let result = await scanner.scan(table: table, roots: ids.compactMap { startedEntries[$0]?.pid })
    var found: [String: Found] = [:]
    for (id, match) in zip(ids, result.matches) {
      let entry = startedEntries[id]
      let enrichment = result.enrichment(match)
      let cwd = result.cwd(match) ?? enrichment?.cwd
      var resolution = WorktreeResolver.Resolution()
      if let cwd {
        resolution = await worktrees.resolve(cwd: cwd)
      }
      let isShell = entry
        .map { AgentProcessFinder.shells.contains(AgentProcessFinder.executable(of: $0.command)) } ?? false
      let isPlainShell = isShell && match.agent == nil && match.catalogAgent == nil && match.foregroundPid == nil
      found[id] = Found(
        terminalPID: entry?.pid, pid: match.agentPid, agent: match.agent, catalogAgent: match.catalogAgent,
        isPlainShell: isPlainShell,
        enrichment: enrichment, cwd: cwd,
        repoRoot: resolution.repoRoot,
        branch: resolution.branch
      )
    }
    return found
  }

  /// The process the keeper started for its terminal: its shell, or the agent itself.
  static func program(of keeper: Int32, in table: ProcessTable) -> Int32? {
    programEntry(of: keeper, in: table)?.pid
  }

  private static func programEntry(of keeper: Int32, in table: ProcessTable) -> ProcessTable.Entry? {
    let children = table.children(of: keeper)
    let shell = children.first { AgentProcessFinder.shells.contains(AgentProcessFinder.executable(of: $0.command)) }
    return shell ?? children.first
  }
}

extension SessionSummary {
  /// Claude Code reports `working` while background shells it started outlive the turn. Its own state file (`shell`)
  /// and the transcript's turn end say the turn is over and the input line takes input.
  mutating func applyBackgroundShells(_ enrichment: AgentEnrichment) {
    guard enrichment.backgroundShellsAfterTurn else { return }
    if state == .working, pendingPermission == nil {
      state = .idle
      statusSource = enrichment.statusSource
    }
    backgroundWork = true
  }

  /// Adds what the process scan found to a keeper row. The keeper's program status stays the state, unless it knows
  /// none. The agent, its native session id, folder, branch, model, subagents and transcript come from the scan.
  func withIdentity(_ found: KeeperIdentity.Found?) -> SessionSummary {
    guard let found else { return self }
    var row = self
    if let agentName = found.agent?.rawValue ?? found.catalogAgent {
      row.agent = agentName
    } else if found.isPlainShell, row.agent == "terminal" {
      row.agent = "shell"
    }
    row.cwd = found.cwd ?? row.cwd
    row.repoRoot = found.repoRoot ?? row.repoRoot
    row.branch = found.branch ?? row.branch
    if let enrichment = found.enrichment {
      if let title = enrichment.title, !title.isEmpty,
         row.title == row.id || row.title.hasPrefix("r-") || row.title == "Terminal"
      {
        row.title = title
      }
      row.agentSessionID = enrichment.agentSessionID ?? row.agentSessionID
      row.preview = row.preview ?? enrichment.preview
      if enrichment.transcriptPath != nil {
        row.capabilities.insert(.readTranscript)
      }
      if row.state == .unknown {
        row.state = enrichment.state
        row.statusSource = enrichment.statusSource
      }
      row.applyBackgroundShells(enrichment)
      return row
        .withInboxRow(InboxRow(lastActivityAt: enrichment.lastActivityAt, activityLine: enrichment.activityLine))
        .withSubagents(enrichment.subagents)
        .withModel(enrichment.model)
    }
    if found.isPlainShell {
      if let folder = row.cwd.map({ ($0 as NSString).lastPathComponent }), !folder.isEmpty,
         row.title == row.id || row.title.hasPrefix("r-") || row.title == "Terminal"
      {
        row.title = folder
      }
      if row.state == .unknown {
        row.state = .idle
        row.statusSource = .heuristic
      }
    }
    return row
  }
}
