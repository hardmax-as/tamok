import Foundation

/// The agent in each terminal session of a multiplexer, and what Claude Code and Codex say about it: one `ps`
/// snapshot, one batched `lsof`, then the enrichers. Shared by every adapter whose sessions are process
/// trees (zmx, tmux), so they all map status the same way.
struct TerminalAgentScan: Sendable {
  struct Result: Sendable {
    var table: ProcessTable
    /// One match per root, in the order of `roots`.
    var matches: [AgentProcessMatch]
    /// Live cwd of each session's agent (or innermost shell when no agent runs).
    var cwds: [Int32: String]
    var enrichments: [Int32: AgentEnrichment]
    var codexProcesses: [Int32: CodexProcess] = [:]
    var geminiProcesses: [Int32: GeminiProcess] = [:]
    var cwdsComplete = true
    var startTimesComplete = true
    var codexWritersComplete = true
    var geminiOpenIDsComplete = true

    func enrichment(_ match: AgentProcessMatch) -> AgentEnrichment? {
      match.agentPid.flatMap { enrichments[$0] }
    }

    func cwd(_ match: AgentProcessMatch) -> String? {
      cwds[match.agentPid ?? match.shellPid]
    }
  }

  let inspector: ProcessInspector
  let claude: ClaudeCodeEnricher
  let codex: CodexEnricher
  let gemini: GeminiEnricher
  let pi: PiEnricher
  let kimi: KimiEnricher

  init(
    inspector: ProcessInspector,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    gemini: GeminiEnricher = GeminiEnricher(),
    pi: PiEnricher = PiEnricher(),
    kimi: KimiEnricher = KimiEnricher()
  ) {
    self.inspector = inspector
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.pi = pi
    self.kimi = kimi
  }

  /// `roots` are the processes the multiplexer started per session (zmx: `login`; tmux: `pane_pid`).
  func scan(roots: [Int32], mode: CodexDiscoveryMode = .standard) async -> Result {
    guard !roots.isEmpty else {
      return Result(table: ProcessTable(psOutput: ""), matches: [], cwds: [:], enrichments: [:])
    }
    return await scan(table: inspector.snapshot(), roots: roots, mode: mode)
  }

  /// The same walk on a snapshot the caller already took (Zellij finds its roots in it). `kimiSessions` are the
  /// sessions Kimi processes reported to a keeper, by pid.
  func scan(
    table: ProcessTable, roots: [Int32], mode: CodexDiscoveryMode = .standard, kimiSessions: [Int32: String] = [:]
  ) async -> Result {
    if roots.contains(where: { table.entries[$0] == nil }) {
      DiscoveryCoverage.incomplete()
    }
    let matches = roots.map { AgentProcessFinder.find(root: $0, in: table) }
    let cwdScan = await inspector.cwdsWithStatus(of: matches.map { $0.agentPid ?? $0.shellPid })
    let cwds = cwdScan.values
    let claudePids = matches.compactMap { $0.agent == .claude ? $0.agentPid : nil }
    var enrichments = mode == .standard || mode == .terminal ? await claude.enrich(pids: claudePids) : [:]
    let codexResult = await scanCodex(matches: matches, table: table, cwds: cwds, mode: mode)
    enrichments.merge(codexResult.enrichments) { _, new in new }
    let geminiResult = await scanGemini(matches: matches, table: table, cwds: cwds, mode: mode)
    enrichments.merge(geminiResult.enrichments) { _, new in new }
    let piEnrichments = await scanPi(matches: matches, table: table, cwds: cwds)
    enrichments.merge(piEnrichments) { _, new in new }
    let kimiProcesses = matches.compactMap {
      KimiProcess(match: $0, table: table, cwd: cwds[$0.agentPid ?? $0.shellPid], reported: kimiSessions)
    }
    await enrichments.merge(kimi.enrich(processes: kimiProcesses)) { _, new in new }
    for pid in claudePids {
      DiscoveryCoverage.current?.observe(agent: .claude, pid: pid, id: enrichments[pid]?.agentSessionID)
    }
    return Result(
      table: table,
      matches: matches,
      cwds: cwds,
      enrichments: enrichments,
      codexProcesses: codexResult.processes,
      geminiProcesses: geminiResult.processes,
      cwdsComplete: cwdScan.isComplete,
      startTimesComplete: codexResult.startsComplete && geminiResult.startsComplete,
      codexWritersComplete: codexResult.writersComplete,
      geminiOpenIDsComplete: geminiResult.openIDsComplete
    )
  }

  private struct CodexScanResult {
    var processes: [Int32: CodexProcess] = [:]
    var enrichments: [Int32: AgentEnrichment] = [:]
    var startsComplete = true
    var writersComplete = true
  }

  private struct GeminiScanResult {
    var processes: [Int32: GeminiProcess] = [:]
    var enrichments: [Int32: AgentEnrichment] = [:]
    var startsComplete = true
    var openIDsComplete = true
  }

  private func scanCodex(
    matches: [AgentProcessMatch],
    table: ProcessTable,
    cwds: [Int32: String],
    mode: CodexDiscoveryMode
  ) async -> CodexScanResult {
    let pids = matches.compactMap { match -> Int32? in
      guard match.agent == .codex, let pid = match.agentPid, let command = table.entries[pid]?.command,
            PlainTerminalParsers.isInteractiveCodex(command) else { return nil }
      return pid
    }
    guard !pids.isEmpty else { return CodexScanResult() }
    async let writers = CodexTerminalProcess.writableRollouts(pids: pids, runner: inspector.runner)
    let startScan = await inspector.startTimesWithStatus(of: pids)
    let starts = startScan.values
    let list = pids.compactMap { pid -> CodexProcess? in
      guard let cwd = cwds[pid], let start = starts[pid] else { return nil }
      return CodexProcess(
        pid: pid, cwd: cwd, startedAt: start, resumedThreadID: CodexProcess.resumeID(in: table.entries[pid]?.command)
      )
    }
    let map = Dictionary(uniqueKeysWithValues: list.map { ($0.pid, $0) })
    let resolvedWriters = await writers
    let found: [Int32: AgentEnrichment] = if let paths = resolvedWriters {
      await codex.enrich(processes: list, writablePaths: paths, mode: mode)
    } else {
      [:]
    }
    for pid in pids {
      DiscoveryCoverage.current?.observe(agent: .codex, pid: pid, id: found[pid]?.agentSessionID)
    }
    return CodexScanResult(
      processes: map,
      enrichments: found,
      startsComplete: startScan.isComplete,
      writersComplete: resolvedWriters != nil
    )
  }

  private func scanGemini(
    matches: [AgentProcessMatch],
    table: ProcessTable,
    cwds: [Int32: String],
    mode: CodexDiscoveryMode
  ) async -> GeminiScanResult {
    let pids = matches.compactMap { match -> Int32? in
      guard match.agent == .gemini, let pid = match.agentPid, let command = table.entries[pid]?.command,
            GeminiParsers.isInteractive(command) else { return nil }
      return pid
    }
    guard !pids.isEmpty else { return GeminiScanResult() }
    async let openScan = gemini.openConversationIDsWithStatus(pids: pids, runner: inspector.runner)
    let startScan = await inspector.startTimesWithStatus(of: pids)
    let starts = startScan.values
    let list = pids.compactMap { pid -> GeminiProcess? in
      guard let cwd = cwds[pid], let start = starts[pid] else { return nil }
      let flags = GeminiParsers.commandFlags(table.entries[pid]?.command ?? "")
      return GeminiProcess(
        pid: pid, cwd: cwd, startedAt: start,
        resumedConversationID: flags.resumedConversationID, cliModel: flags.model, cliEffort: flags.effort
      )
    }
    let map = Dictionary(uniqueKeysWithValues: list.map { ($0.pid, $0) })
    let resolvedOpen = await openScan
    let found = await gemini.enrich(
      processes: list, openIDs: resolvedOpen.ids, verifyOnly: mode == .verifyTerminalIdentity
    )
    return GeminiScanResult(
      processes: map,
      enrichments: found,
      startsComplete: startScan.isComplete,
      openIDsComplete: resolvedOpen.isComplete
    )
  }

  private func scanPi(
    matches: [AgentProcessMatch],
    table: ProcessTable,
    cwds: [Int32: String]
  ) async -> [Int32: AgentEnrichment] {
    let processes = matches.compactMap { match -> PiProcess? in
      guard match.agent == .pi, let pid = match.agentPid, let command = table.entries[pid]?.command,
            PiParsers.isInteractive(command) else { return nil }
      return PiProcess(pid: pid, cwd: cwds[pid] ?? cwds[match.shellPid], command: command)
    }
    guard !processes.isEmpty else { return [:] }
    return await pi.enrich(processes: processes)
  }
}

/// Bounded grace window for keeping last-known agent identity across transient `ps`/`lsof` timeouts (`TAM-273`).
enum TerminalScanContinuity {
  static let defaultGraceWindow: TimeInterval = 15

  static func isWithinGrace(
    since degradedSince: Date?, now: Date, window: TimeInterval = defaultGraceWindow
  ) -> Bool {
    guard let degradedSince else { return true }
    return now.timeIntervalSince(degradedSince) < window
  }

  static func shouldCarry(
    isComplete: Bool,
    previousHadAgent: Bool,
    degradedSince: Date?,
    now: Date,
    window: TimeInterval = defaultGraceWindow
  ) -> Bool {
    !isComplete && previousHadAgent && isWithinGrace(since: degradedSince, now: now, window: window)
  }
}
