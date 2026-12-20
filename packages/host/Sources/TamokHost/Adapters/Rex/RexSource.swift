import Foundation
import TamokProtocol

/// Superlogical Rex terminal blocks (`rex ls --json`, `rex capture`, `rex send`, `rex send-key`),
/// enriched with local Claude/Codex/Gemini transcripts and OSC 7501 program status.
///
/// Read operations fail fast and return empty when `rex` is not installed or `rex-server` is stopped.
/// Every write re-verifies the live block identity and foreground agent right before delivery so Tamok
/// never types into a vanished or replaced pane.
public actor RexSource: SessionSource {
  public struct Configuration: Sendable {
    public var rexPath: String?
    public var includeShellSessions: Bool
    public var enterDelay: Duration
    var graceWindow: TimeInterval = TerminalScanContinuity.defaultGraceWindow
    var now: @Sendable () -> Date = { Date() }

    public init(
      rexPath: String? = RexCLI.findExecutable(),
      includeShellSessions: Bool = true,
      enterDelay: Duration = .milliseconds(150)
    ) {
      self.rexPath = rexPath
      self.includeShellSessions = includeShellSessions
      self.enterDelay = enterDelay
    }
  }

  struct Record: Sendable {
    var pane: RexPane
    var rootPID: Int32?
    var agent: AgentKind?
    var match: AgentProcessMatch?
    var enrichment: AgentEnrichment?
    var degradedSince: Date?
  }

  private struct StatusTransition: Sendable {
    var state: SessionState
    var changedAt: Date
  }

  public nonisolated let id = "rex"
  private let configuration: Configuration
  private let runner: any CommandRunner
  private let scanner: TerminalAgentScan
  private let claude: ClaudeCodeEnricher
  private let codex: CodexEnricher
  private let gemini: GeminiEnricher
  private let worktrees: WorktreeResolver
  private let changeSignal = ChangeSignal()
  private var records: [String: Record] = [:]
  private var statusTransitions: [String: StatusTransition] = [:]

  public init(
    configuration: Configuration = .init(),
    runner: any CommandRunner = ProcessCommandRunner(),
    claude: ClaudeCodeEnricher = ClaudeCodeEnricher(runner: ProcessCommandRunner()),
    codex: CodexEnricher = CodexEnricher(),
    gemini: GeminiEnricher = GeminiEnricher(),
    worktrees: WorktreeResolver = WorktreeResolver(runner: ProcessCommandRunner())
  ) {
    self.configuration = configuration
    self.runner = runner
    scanner = TerminalAgentScan(
      inspector: ProcessInspector(runner: runner), claude: claude, codex: codex, gemini: gemini
    )
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.worktrees = worktrees
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  public func discover() async throws -> [SessionSummary] {
    guard let executable = configuration.rexPath else {
      records = [:]
      statusTransitions = [:]
      return []
    }
    guard let panes = await listPanes(executable: executable) else {
      records = [:]
      return []
    }
    guard !panes.isEmpty else {
      records = [:]
      statusTransitions = [:]
      return []
    }

    let needsTTYLookup = panes.contains { $0.pid == nil && $0.tty != nil }
    let rootScan = needsTTYLookup
      ? await TerminalRoots.processesWithStatus(runner: runner)
      : (processes: [TerminalProcess](), isComplete: true)
    let ttyRoots = TerminalRoots.byTTY(rootScan.processes)
    let paneRoots = panes.map { pane in pane.pid ?? pane.tty.flatMap { ttyRoots[$0] } }
    if panes.contains(where: { $0.pid == nil && $0.tty.map { ttyRoots[$0] == nil } == true }) {
      DiscoveryCoverage.incomplete()
    }

    let scan = await scanner.scan(roots: paneRoots.compactMap(\.self))
    let context = ScanContext(
      scan: scan, isComplete: rootScan.isComplete && scan.table.isComplete, now: configuration.now()
    )
    var matches = scan.matches.makeIterator()
    var summaries: [SessionSummary] = []
    var fresh: [String: Record] = [:]

    for (pane, rootPID) in zip(panes, paneRoots) {
      let match = rootPID == nil ? nil : matches.next()
      guard let built = await buildSummary(pane: pane, rootPID: rootPID, match: match, context: context) else {
        continue
      }
      fresh[built.summary.id] = built.record
      summaries.append(built.summary)
    }

    records = fresh
    statusTransitions = statusTransitions.filter { fresh[$0.key] != nil }
    return summaries
  }

  private func listPanes(executable: String) async -> [RexPane]? {
    let result = try? await runner.run(RexCLI.listRequest(executable: executable))
    guard let result, result.status == 0 else { return nil }
    if result.truncated {
      DiscoveryCoverage.incomplete()
      return nil
    }
    do {
      return try RexCLI.parseList(result.stdout)
    } catch {
      DiscoveryCoverage.incomplete()
      return nil
    }
  }

  private struct ScanContext {
    let scan: TerminalAgentScan.Result
    let isComplete: Bool
    let now: Date
  }

  private func buildSummary(
    pane: RexPane,
    rootPID: Int32?,
    match: AgentProcessMatch?,
    context: ScanContext
  ) async -> (record: Record, summary: SessionSummary)? {
    let rawID = "\(id):\(pane.blockId)"
    let previous = records[rawID]
    let carried = previous?.pane.pid == pane.pid && TerminalScanContinuity.shouldCarry(
      isComplete: context.isComplete, previousHadAgent: previous?.agent != nil,
      degradedSince: previous?.degradedSince, now: context.now, window: configuration.graceWindow
    )
    let agent = carried ? previous?.agent : match?.agent
    guard agent != nil || configuration.includeShellSessions else { return nil }
    let enrichment = carried ? previous?.enrichment : match.flatMap { context.scan.enrichment($0) }
    let record = Record(
      pane: pane, rootPID: carried ? nil : rootPID, agent: agent, match: carried ? nil : match,
      enrichment: enrichment, degradedSince: carried ? (previous?.degradedSince ?? context.now) : nil
    )
    let placeholder = pane.sessionName.map { "\($0):\(pane.blockId)" } ?? "rex \(pane.blockId)"
    var terminal = TerminalSummary(
      id: rawID, source: id, agent: agent, enrichment: enrichment,
      cwd: match.flatMap { context.scan.cwd($0) } ?? enrichment?.cwd ?? pane.cwd,
      paneTitle: pane.title, placeholder: placeholder
    )
    if carried {
      terminal.capabilities.subtract([.sendText, .sendKeys, .answerPermission])
    }
    let plain = terminal.needsScreen ? await plainScreen(record) : nil
    var summary = await terminal.make(worktrees: worktrees, screen: plain)
    if let rawStatus = pane.programStatus,
       let programSummary = programStatusSummary(for: rawID, status: rawStatus, now: context.now)
    {
      summary.applyProgramStatus(programSummary)
    }
    return (record, summary)
  }

  private func programStatusSummary(
    for rawID: String, status: RexProgramStatus, now: Date
  ) -> ProgramStatusSummary? {
    guard var summary = RexCLI.programStatusSummary(from: status, changedAt: now) else { return nil }
    if let existing = statusTransitions[rawID], existing.state == summary.state {
      summary.changedAt = existing.changedAt
    } else {
      statusTransitions[rawID] = StatusTransition(state: summary.state, changedAt: now)
    }
    return summary
  }

  private func plainScreen(_ record: Record) async -> String? {
    guard let executable = configuration.rexPath,
          let request = try? RexCLI.captureRequest(
            executable: executable,
            blockId: record.pane.blockId,
            escapes: false
          ),
          let result = try? await runner.run(request),
          result.status == 0, !result.truncated
    else { return nil }
    return result.stdoutString
  }

  private func record(for sessionID: String) async throws -> Record {
    if let record = records[sessionID] {
      return record
    }
    guard sessionID.hasPrefix("\(id):") else { throw SourceError.unknownSession(sessionID) }
    _ = try await discover()
    guard let record = records[sessionID] else { throw SourceError.unknownSession(sessionID) }
    return record
  }

  public func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard let enrichment = try await record(for: sessionID).enrichment else { throw SourceError.notSupported }
    return try await enrichment.transcript(limit: limit, claude: claude, codex: codex, gemini: gemini)
  }

  public func subagentTranscript(sessionID: String, subagentID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard let enrichment = try await record(for: sessionID).enrichment else { throw SourceError.notSupported }
    return try await enrichment.subagentTranscript(subagentID, limit: limit, claude: claude, codex: codex)
  }
}

public extension RexSource {
  func inputScreen(sessionID: String) async throws -> String? {
    try await plainScreen(record(for: sessionID))
  }

  func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let record = try await record(for: sessionID)
    guard let executable = configuration.rexPath else { throw SourceError.notSupported }
    let request = try RexCLI.captureRequest(executable: executable, blockId: record.pane.blockId, escapes: true)
    let result = try await runChecked(request, verb: "capture")
    return ScreenSnapshot(
      sessionId: sessionID,
      columns: record.pane.columns,
      rows: record.pane.rows,
      vt: TerminalText.screen(result.stdout),
      capturedAt: configuration.now()
    )
  }

  func send(text: String, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty, let bracketed = TerminalText.bracketed(clean) else { return }
    let executable = try await verifyBeforeWrite(record)
    let pasteRequest = try RexCLI.sendTextRequest(
      executable: executable, blockId: record.pane.blockId, payload: Data(bracketed.utf8)
    )
    _ = try await runChecked(pasteRequest, verb: "send")
    try await Task.sleep(for: configuration.enterDelay)
    _ = try await verifyBeforeWrite(record)
    let enterRequest = try RexCLI.sendKeyRequest(executable: executable, blockId: record.pane.blockId, key: .enter)
    _ = try await runChecked(enterRequest, verb: "send-key")
  }

  func paste(text: String, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty, let bracketed = TerminalText.bracketed(clean) else { return }
    let executable = try await verifyBeforeWrite(record)
    let request = try RexCLI.sendTextRequest(
      executable: executable, blockId: record.pane.blockId, payload: Data(bracketed.utf8)
    )
    _ = try await runChecked(request, verb: "send")
  }

  func send(key: TerminalKey, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    let executable = try await verifyBeforeWrite(record)
    let request = try RexCLI.sendKeyRequest(executable: executable, blockId: record.pane.blockId, key: key)
    _ = try await runChecked(request, verb: "send-key")
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}

private extension RexSource {
  /// Re-verifies explicit-tap input eligibility and live block/process identity right before writing.
  /// Refuses cleanly (`stalePrompt`) if the block vanished, changed PID/TTY, or changed foreground agent.
  func verifyBeforeWrite(_ expected: Record) async throws -> String {
    guard let executable = configuration.rexPath else { throw SourceError.notSupported }
    guard RexCLI.isValidIdentifier(expected.pane.blockId) else { throw SourceError.stalePrompt }
    try await TerminalInputCheck.verify()
    guard let livePanes = await listPanes(executable: executable),
          let live = livePanes.first(where: { $0.blockId == expected.pane.blockId })
    else {
      throw SourceError.stalePrompt
    }
    if let expectedPID = expected.pane.pid, live.pid != expectedPID {
      throw SourceError.stalePrompt
    }
    if let expectedTTY = expected.pane.tty, live.tty != expectedTTY {
      throw SourceError.stalePrompt
    }
    if let expectedAgent = expected.agent {
      let liveRoot: Int32? = if let pid = live.pid {
        pid
      } else if let tty = live.tty {
        await TerminalRoots.byTTY(TerminalRoots.processesWithStatus(runner: runner).processes)[tty]
      } else {
        expected.rootPID
      }
      guard let liveRoot else { throw SourceError.stalePrompt }
      let liveScan = await scanner.scan(roots: [liveRoot])
      guard liveScan.table.isComplete, liveScan.matches.first?.agent == expectedAgent else {
        throw SourceError.stalePrompt
      }
    }
    return executable
  }

  func runChecked(_ request: CommandRequest, verb: String) async throws -> CommandResult {
    let result = try await runner.run(request)
    guard result.status == 0 else {
      throw SourceError.commandFailed("rex \(verb) exited \(result.status)")
    }
    return result
  }
}

extension RexSource: TerminalSheetSource {
  func sheetRecipient(_ id: String) -> SheetRecipient? {
    guard let record = records[id] else { return nil }
    return .foreground(match: record.match, terminal: record.rootPID, nativeID: record.enrichment?.agentSessionID)
  }

  func sheetScreen(_ id: String) async throws -> String? {
    guard let record = records[id] else { return nil }
    return await plainScreen(record)
  }
}
