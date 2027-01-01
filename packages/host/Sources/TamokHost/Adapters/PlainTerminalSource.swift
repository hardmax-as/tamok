import Foundation
import TamokProtocol

/// One line of `ps -axo pid=,ppid=,tty=,command=`.
public struct TerminalProcess: Equatable, Sendable {
  public var pid: Int32
  public var ppid: Int32
  /// `ttys003`, or nil for `??` (no controlling terminal).
  public var tty: String?
  public var command: String
}

public enum PlainTerminalParsers {
  /// Processes whose sessions an adapter always lists while they run. An agent below one of them is that
  /// adapter's. Terminal emulators (Ghostty, Terminal, iTerm, editors) are not here: an agent in a plain window
  /// of theirs is a hook-only session. kitty and cmux are claimed only while their opt-in adapter is active
  /// (`PlainTerminalSource.Configuration.claimed`).
  public static let multiplexers: Set<String> = ["zmx", "tmux", "herdr", "zellij", "wezterm-mux-server", "wezterm-gui"]

  /// Parses `ps -axo pid=,ppid=,tty=,command=`; commands capped at `maxCommandLength` (untrusted input).
  public static func processes(_ output: String, maxCommandLength: Int = 4096) -> [TerminalProcess] {
    output.split(separator: "\n").compactMap { line in
      let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
      guard parts.count == 4, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { return nil }
      let tty = parts[2] == "??" || parts[2] == "-" ? nil : String(parts[2].prefix(32))
      let command = String(parts[3].prefix(maxCommandLength)).trimmingCharacters(in: .whitespaces)
      return TerminalProcess(pid: pid, ppid: ppid, tty: tty, command: command)
    }
  }

  public static func isMultiplexer(_ command: String) -> Bool {
    multiplexers.contains(AgentProcessFinder.executable(of: command))
  }

  /// `codex` (the TUI) rather than a headless subcommand such as `exec` or `app-server`.
  public static func isInteractiveCodex(_ command: String) -> Bool {
    let headless: Set = ["exec", "e", "app-server", "mcp", "mcp-server", "proto", "login", "logout"]
    let tokens = command.split(separator: " ")
    guard let index = tokens.firstIndex(where: { AgentProcessFinder.agent(of: String($0)) == .codex }) else {
      return true
    }
    let next = tokens.dropFirst(index + 1).first { !$0.hasPrefix("-") }.map(String.init)
    return next.map { !headless.contains($0) } ?? true
  }
}

/// Claude Code and Codex sessions running in no known multiplexer: a plain Ghostty, Terminal, iTerm or editor
/// window. Found through the process table (an agent with a terminal and no multiplexer above it) and the
/// agents' own files (`~/.claude/sessions`, Codex rollouts). Status comes from those files and the hooks; the
/// hooks also bring the native approvals. There is no way to type into such a window, so this source reads
/// and approves only: every write throws `SourceError.readOnly(writeRefusal)`.
public actor PlainTerminalSource: SessionSource {
  public static let writeRefusal = "This agent runs in a plain terminal window. Tamok can read it and answer its "
    + "prompts, but cannot type into it. Run it in tmux, zmx or herdr to reply from the phone."

  struct Record: Sendable {
    var pid: Int32
    var enrichment: AgentEnrichment
  }

  public nonisolated let id = "terminal"
  public nonisolated var writeRefusal: String? {
    Self.writeRefusal
  }

  private let runner: any CommandRunner
  private let inspector: ProcessInspector
  private let claude: ClaudeCodeEnricher
  private let codex: CodexEnricher
  private let gemini: GeminiEnricher
  private let kimi: KimiEnricher
  private let worktrees: WorktreeResolver
  private let changeSignal = ChangeSignal()
  /// By raw session id: the agent's own session or thread id, which is what its hooks report.
  private var records: [String: Record] = [:]

  /// Executables of the opt-in terminal adapters that are active now; their agents are not hook-only.
  private let claimed: @Sendable () -> Set<String>

  public init(
    runner: any CommandRunner,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    gemini: GeminiEnricher = GeminiEnricher(),
    worktrees: WorktreeResolver,
    claimed: @escaping @Sendable () -> Set<String> = { [] }
  ) {
    self.init(
      runner: runner, claude: claude, codex: codex, gemini: gemini, kimi: KimiEnricher(), worktrees: worktrees,
      claimed: claimed
    )
  }

  init(
    runner: any CommandRunner,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    gemini: GeminiEnricher = GeminiEnricher(),
    kimi: KimiEnricher,
    worktrees: WorktreeResolver,
    claimed: @escaping @Sendable () -> Set<String> = { [] }
  ) {
    self.claimed = claimed
    self.runner = runner
    inspector = ProcessInspector(runner: runner)
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.kimi = kimi
    self.worktrees = worktrees
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  public func discover() async throws -> [SessionSummary] {
    let request = CommandRequest("/bin/ps", ["-axo", "pid=,ppid=,tty=,command="], maxOutputBytes: 4 * 1024 * 1024)
    let result = try? await runner.run(request)
    if result?.status == 0, result?.truncated == false {
      DiscoveryCoverage.scannedSystemProcesses()
    } else {
      DiscoveryCoverage.incomplete()
      throw SourceError.commandFailed("Incomplete process table")
    }
    let output = result?.stdoutString ?? ""
    let terminals = PlainTerminalParsers.processes(output)
    let candidates = Self.candidates(terminals, claimed: claimed())
    let liveClaude = await knownClaudeSessions(terminals: terminals, candidates: candidates)
    var fresh: [String: Record] = [:]
    if let claudePids = candidates[.claude], !claudePids.isEmpty {
      for pid in claudePids {
        guard let session = liveClaude[pid] else { DiscoveryCoverage.incomplete(); continue }
        guard (session.kind ?? "interactive") == "interactive" else { continue }
        fresh[session.sessionId] = await Record(pid: pid, enrichment: claude.enrichment(for: session))
      }
    }
    if let codexPids = candidates[.codex], !codexPids.isEmpty {
      await discoverCodex(pids: codexPids, terminals: terminals, into: &fresh)
    }
    if let geminiPids = candidates[.gemini], !geminiPids.isEmpty {
      await discoverGemini(pids: geminiPids, terminals: terminals, into: &fresh)
    }
    if let kimiPids = candidates[.kimi], !kimiPids.isEmpty {
      await discoverKimi(pids: kimiPids, terminals: terminals, into: &fresh)
    }
    records = fresh
    var summaries: [SessionSummary] = []
    for (rawID, record) in fresh.sorted(by: { $0.value.pid < $1.value.pid }) {
      await summaries.append(summary(record, id: rawID))
    }
    return summaries
  }

  private func discoverCodex(pids: [Int32], terminals: [TerminalProcess], into fresh: inout [String: Record]) async {
    let cwds = await inspector.cwds(of: pids)
    let starts = await inspector.startTimes(of: pids)
    let processes = pids.compactMap { pid -> CodexProcess? in
      guard let cwd = cwds[pid], let start = starts[pid] else { DiscoveryCoverage.incomplete(); return nil }
      let command = terminals.first { $0.pid == pid }?.command
      return CodexProcess(pid: pid, cwd: cwd, startedAt: start, resumedThreadID: CodexProcess.resumeID(in: command))
    }
    let matched = await codex.enrich(processes: processes)
    if matched.count != processes.count {
      DiscoveryCoverage.incomplete()
    }
    for (pid, enrichment) in matched {
      DiscoveryCoverage.current?.observe(agent: .codex, pid: pid, id: enrichment.agentSessionID)
      fresh[enrichment.agentSessionID ?? "pid-\(pid)"] = Record(pid: pid, enrichment: enrichment)
    }
  }

  private func discoverGemini(pids: [Int32], terminals: [TerminalProcess], into fresh: inout [String: Record]) async {
    async let openIDs = gemini.openConversationIDs(pids: pids, runner: runner)
    let cwds = await inspector.cwds(of: pids)
    let starts = await inspector.startTimes(of: pids)
    let processes = pids.compactMap { pid -> GeminiProcess? in
      guard let cwd = cwds[pid], let start = starts[pid] else { return nil }
      let flags = GeminiParsers.commandFlags(terminals.first { $0.pid == pid }?.command ?? "")
      return GeminiProcess(
        pid: pid,
        cwd: cwd,
        startedAt: start,
        resumedConversationID: flags.resumedConversationID,
        cliModel: flags.model,
        cliEffort: flags.effort
      )
    }
    for (pid, enrichment) in await gemini.enrich(processes: processes, openIDs: openIDs) {
      fresh[enrichment.agentSessionID ?? "pid-\(pid)"] = Record(pid: pid, enrichment: enrichment)
    }
  }

  private func discoverKimi(pids: [Int32], terminals: [TerminalProcess], into fresh: inout [String: Record]) async {
    let pids = pids.filter { KimiTerminal.isInteractive($0) != false }
    let cwds = await inspector.cwds(of: pids)
    let processes = pids.map { pid in
      let children = terminals.filter { $0.ppid == pid && KimiParsers.isInteractive($0.command) }.map(\.pid)
      return KimiProcess(pid: pid, pids: [pid] + children, cwd: cwds[pid])
    }
    for (pid, enrichment) in await kimi.enrich(processes: processes) {
      fresh[enrichment.agentSessionID ?? "pid-\(pid)"] = Record(pid: pid, enrichment: enrichment)
    }
  }

  /// Cross-check the system process scan before excluding panes owned by other adapters from the inbox.
  private func knownClaudeSessions(
    terminals: [TerminalProcess], candidates: [AgentKind: [Int32]]
  ) async -> [Int32: ClaudeLiveSession] {
    guard let coverage = DiscoveryCoverage.current else {
      return candidates[.claude]?.isEmpty == false ? await claude.liveSessions() : [:]
    }
    let running = terminals.filter { $0.tty != nil && AgentProcessFinder.agent(of: $0.command) != nil }
    let sessions = running.contains { AgentProcessFinder.agent(of: $0.command) == .claude } ? await claude
      .liveSessions() : [:]
    for process in running {
      if let id = sessions[process.pid]?.sessionId {
        coverage.observe(agent: .claude, pid: process.pid, id: id)
      } else if AgentProcessFinder.agent(of: process.command) == .claude {
        coverage.observe(agent: .claude, pid: process.pid, id: nil)
      } else if AgentProcessFinder.agent(of: process.command) == .codex,
                PlainTerminalParsers.isInteractiveCodex(process.command)
      {
        coverage.observe(agent: .codex, pid: process.pid, id: CodexProcess.resumeID(in: process.command))
      }
    }
    return sessions
  }

  /// Interactive agent processes with a terminal and no multiplexer or other agent above them.
  /// `claimed` adds the executables of opt-in terminal adapters that are active now (kitty, cmux).
  static func candidates(_ processes: [TerminalProcess], claimed: Set<String> = []) -> [AgentKind: [Int32]] {
    let byPid = Dictionary(processes.map { ($0.pid, $0) }) { first, _ in first }
    var result: [AgentKind: [Int32]] = [:]
    for process in processes where process.tty != nil {
      guard let agent = AgentProcessFinder.agent(of: process.command), agent != .opencode else { continue }
      if agent == .codex, !PlainTerminalParsers.isInteractiveCodex(process.command) {
        continue
      }
      var parent = byPid[process.ppid]
      var depth = 0
      var owned = false
      while let current = parent, depth < 32 {
        if PlainTerminalParsers.isMultiplexer(current.command)
          || claimed.contains(AgentProcessFinder.executable(of: current.command))
          || AgentProcessFinder.agent(of: current.command) != nil
        {
          owned = true
          break
        }
        parent = current.ppid == current.pid ? nil : byPid[current.ppid]
        depth += 1
      }
      if !owned {
        result[agent, default: []].append(process.pid)
      }
    }
    return result
  }

  private func summary(_ record: Record, id rawID: String) async -> SessionSummary {
    let enrichment = record.enrichment
    let cwd = enrichment.cwd
    let resolution = if let cwd {
      await worktrees.resolve(cwd: cwd)
    } else {
      WorktreeResolver.Resolution()
    }
    let fallback = cwd.map { ($0 as NSString).lastPathComponent } ?? "\(enrichment.agent.rawValue) session"
    var summary = SessionSummary(
      id: rawID,
      title: enrichment.title ?? fallback,
      agent: enrichment.agent.rawValue,
      agentSessionID: enrichment.agentSessionID,
      source: id,
      cwd: cwd,
      state: enrichment.state,
      statusSource: enrichment.statusSource,
      updatedAt: enrichment.updatedAt ?? Date(),
      repoRoot: resolution.repoRoot,
      branch: resolution.branch,
      preview: enrichment.preview,
      capabilities: enrichment.transcriptPath == nil ? [] : [.readTranscript]
    ).withInboxRow(InboxRow(lastActivityAt: enrichment.lastActivityAt, activityLine: enrichment.activityLine))
      .withSubagents(enrichment.subagents).withModel(enrichment.model)
    summary.backgroundWork = enrichment.backgroundShellsAfterTurn ? true : nil
    return summary
  }

  public func subagentTranscript(sessionID: String, subagentID: String, limit: Int) async throws -> [TranscriptEntry] {
    var record = records[sessionID]
    if record == nil {
      _ = try await discover()
      record = records[sessionID]
    }
    guard let enrichment = record?.enrichment else { throw SourceError.unknownSession(sessionID) }
    return try await enrichment.subagentTranscript(subagentID, limit: limit, claude: claude, codex: codex)
  }

  public func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    var record = records[sessionID]
    if record == nil {
      _ = try await discover()
      record = records[sessionID]
    }
    guard let enrichment = record?.enrichment else { throw SourceError.unknownSession(sessionID) }
    return try await enrichment.transcript(limit: limit, claude: claude, codex: codex, gemini: gemini)
  }

  /// No terminal API: the window's screen cannot be read.
  public func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    throw SourceError.notSupported
  }

  public func send(text _: String, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.writeRefusal)
  }

  public func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.writeRefusal)
  }

  public func paste(text _: String, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.writeRefusal)
  }

  /// Approvals go through the host's hook broker (the registry adds `answerPermission` while one is held).
  public func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}

public extension PlainTerminalSource {
  /// Each agent and everything under it (TAM-137). The terminal app and the shell around the agent are not the
  /// session's own.
  func processRoots() async -> [String: [Int32]] {
    records.mapValues { [$0.pid] }
  }
}
