import Foundation
import TamokProtocol

/// One terminal pane from `zellij --session <s> action list-panes -a -j`.
public struct ZellijPane: Equatable, Sendable {
  public var session: String
  /// The number in `terminal_<id>`; unique within a session only.
  public var paneId: Int
  public var title: String?
  /// The pane's foreground command line as Zellij sees it ("claude --resume", "/bin/zsh").
  public var command: String?
  /// The foreground process's working directory (a real path).
  public var cwd: String?
  public var columns: Int?
  public var rows: Int?

  public var target: String {
    "terminal_\(paneId)"
  }
}

/// Zellij 0.46.1's CLI as recorded from the real tool (docs/versions/2026-11-28-zellij-action.md).
public enum ZellijParsers {
  /// Session names from `list-sessions -n` ("work [Created 3s ago] "). Sessions waiting to be resurrected
  /// ("(EXITED - attach to resurrect)") have no server and are skipped.
  public static func sessions(_ output: String) -> [String] {
    DiscoveryCoverage.bounded(output.split(separator: "\n"), to: 256).compactMap { line in
      guard !line.contains("(EXITED") else { return nil }
      let text = String(line)
      let name = text.range(of: " [Created ", options: .backwards).map { String(text[..<$0.lowerBound]) }
        ?? text.trimmingCharacters(in: .whitespaces)
      guard isSessionName(name) else { DiscoveryCoverage.incomplete(); return nil }
      return name
    }
  }

  /// Printable, no slash, at most 108 characters: anything else is not passed to `--session`.
  public static func isSessionName(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 108 && !name.hasPrefix("-") && !name.contains("/")
      && name.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
  }

  /// Terminal panes that still run (plugins, exited and held panes skipped). JSON fields as recorded.
  public static func panes(_ data: Data, session: String) -> [ZellijPane] {
    guard let array = try? JSONSerialization.jsonObject(with: data.prefix(4 * 1024 * 1024)) as? [[String: Any]] else {
      DiscoveryCoverage.incomplete()
      return []
    }
    return DiscoveryCoverage.bounded(array, to: 1000).compactMap { pane in
      guard let plugin = pane["is_plugin"] as? Bool else { DiscoveryCoverage.incomplete(); return nil }
      guard !plugin, pane["exited"] as? Bool != true, pane["is_held"] as? Bool != true else { return nil }
      guard let id = pane["id"] as? Int, id >= 0 else { DiscoveryCoverage.incomplete(); return nil }
      return ZellijPane(
        session: session,
        paneId: id,
        title: (pane["title"] as? String).map { String($0.prefix(WireLimits.maxPreviewCharacters)) },
        command: (pane["pane_command"] as? String).map { String($0.prefix(4096)) },
        cwd: (pane["pane_cwd"] as? String).map { String($0.prefix(4096)) },
        columns: pane["pane_content_columns"] as? Int,
        rows: pane["pane_content_rows"] as? Int
      )
    }
  }

  /// Zellij's default pane title ("Pane #1"), which says nothing about the session.
  public static func isDefaultTitle(_ title: String) -> Bool {
    title.wholeMatch(of: /Pane #[0-9]+/) != nil
  }

  /// `$ZELLIJ_SOCKET_DIR`, else `$TMPDIR/zellij-<uid>/contract_version_1` (macOS has no runtime dir).
  public static func socketDirectory(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    uid: uid_t = getuid()
  ) -> String {
    if let dir = environment["ZELLIJ_SOCKET_DIR"], !dir.isEmpty {
      return (dir as NSString).appendingPathComponent("contract_version_1")
    }
    let temp = environment["TMPDIR"].flatMap { $0.isEmpty ? nil : $0 } ?? NSTemporaryDirectory()
    return (temp as NSString).appendingPathComponent("zellij-\(uid)/contract_version_1")
  }

  /// A `zellij --server <socket>` process: one per session; it starts each pane's first process.
  static func isServer(_ command: String) -> Bool {
    AgentProcessFinder.executable(of: command) == "zellij" && command.contains(" --server ")
  }

  // The action and arguments per key: `send-keys` names, printable keys through `write-chars`. An exhaustive
  // switch, so a new `TerminalKey` cannot ship without a mapping.
  // swiftlint:disable:next cyclomatic_complexity
  public static func keyAction(_ key: TerminalKey) -> (verb: String, argument: String) {
    switch key {
    case .enter: ("send-keys", "Enter")
    case .escape: ("send-keys", "Esc")
    case .tab: ("send-keys", "Tab")
    case .shiftTab: ("send-keys", "Shift Tab")
    case .up: ("send-keys", "Up")
    case .down: ("send-keys", "Down")
    case .left: ("send-keys", "Left")
    case .right: ("send-keys", "Right")
    case .backspace: ("send-keys", "Backspace")
    case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .yes, .no: ("write-chars", key.rawValue)
    case .ctrlA, .ctrlB, .ctrlC, .ctrlD, .ctrlE, .ctrlF, .ctrlG, .ctrlH, .ctrlI, .ctrlJ, .ctrlK, .ctrlL, .ctrlM,
         .ctrlN, .ctrlO, .ctrlP, .ctrlQ, .ctrlR, .ctrlS, .ctrlT, .ctrlU, .ctrlV, .ctrlW, .ctrlX, .ctrlY, .ctrlZ:
      ("send-keys", "Ctrl " + String(key.controlLetter ?? "c"))
    }
  }
}

/// Zellij panes in every running session of this user, enriched with the agent running in each. Reads with
/// `list-sessions`, `action list-panes` and `action dump-screen`; writes keys with `send-keys` and `write-chars`.
/// Zellij accepts pasted text only as a command argument, which other processes can read, so this source
/// sends no user text: sessions lack `.sendText`, `send(text:)` and `paste(text:)` refuse, and a start with a
/// brief is refused before anything runs. No command it runs can start a server: `zellij action` answers "There is no
/// active session!"
/// without one, and only `attach --create-background` creates sessions.
///
/// Zellij reports no pid per pane, so the pane is matched to a process under the session servers by its
/// foreground command and working directory. Two panes running the same command in the same directory cannot
/// be told apart; they get no agent status rather than possibly the wrong one.
public actor ZellijSource: SessionSource {
  public struct Configuration: Sendable {
    public var zellijPath: String
    /// Extra environment for every `zellij` call (tests point `ZELLIJ_SOCKET_DIR` at a private directory).
    public var environment: [String: String]
    public var includeShellSessions: Bool
    public var enterDelay: Duration

    public init(
      zellijPath: String,
      environment: [String: String] = [:],
      includeShellSessions: Bool = true,
      enterDelay: Duration = .milliseconds(150)
    ) {
      self.zellijPath = zellijPath
      self.environment = environment
      self.includeShellSessions = includeShellSessions
      self.enterDelay = enterDelay
    }
  }

  struct Record: Sendable {
    var pane: ZellijPane
    var agent: AgentKind?
    var enrichment: AgentEnrichment?
    var degradedSince: Date?
  }

  public nonisolated let id = "zellij"
  private let configuration: Configuration
  private let runner: any CommandRunner
  private let inspector: ProcessInspector
  private let scanner: TerminalAgentScan
  private let claude: ClaudeCodeEnricher
  private let codex: CodexEnricher
  private let gemini: GeminiEnricher
  private let worktrees: WorktreeResolver
  private let changeSignal = ChangeSignal()
  /// By raw session id (`zellij:<session>:terminal_<id>`).
  private var records: [String: Record] = [:]

  public init(
    configuration: Configuration,
    runner: any CommandRunner,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    gemini: GeminiEnricher = GeminiEnricher(),
    worktrees: WorktreeResolver
  ) {
    self.configuration = configuration
    self.runner = runner
    inspector = ProcessInspector(runner: runner)
    scanner = TerminalAgentScan(inspector: inspector, claude: claude, codex: codex, gemini: gemini)
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.worktrees = worktrees
  }

  public func startTargets(path _: String) async throws -> [StartTarget] {
    let list = try await TerminalStart.run(CommandRequest(
      configuration.zellijPath, ["list-sessions", "-n"], maxOutputBytes: 32768, environment: configuration.environment
    ), runner: runner)
    return ZellijParsers.sessions(list).prefix(WireLimits.maxStartTargets).map { TerminalStart.target($0, source: id) }
  }

  public func start(_ launch: AgentLaunch, targetId: String) async throws -> String {
    guard launch.brief.isEmpty else { throw Self.noPrivateText }
    try await TerminalStart.requireTarget(targetId, in: startTargets(path: launch.cwd))
    let pane = try await TerminalStart.run(CommandRequest(
      configuration.zellijPath,
      ["--session", targetId, "action", "new-pane", "--no-focus", "--cwd", launch.cwd, "--"] + launch.argv,
      maxOutputBytes: 4096, environment: configuration.environment
    ), runner: runner)
    guard pane.wholeMatch(of: /terminal_[0-9]+/) != nil
    else { throw SourceError.commandFailed("Zellij returned no pane") }
    return "zellij:\(targetId):\(pane)"
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  private func listedPanes() async -> [ZellijPane] {
    let result = try? await zellij(["list-sessions", "-n"], timeout: .seconds(3))
    guard let list = DiscoveryCoverage.inventory(result) else { return [] }
    var panes: [ZellijPane] = []
    for session in ZellijParsers.sessions(list.stdoutString) {
      let result = try? await zellij(action: session, ["list-panes", "-a", "-j"], output: 4 * 1024 * 1024)
      if let list = DiscoveryCoverage.inventory(result) {
        panes += ZellijParsers.panes(list.stdout, session: session)
      }
    }
    return panes
  }

  public func discover() async throws -> [SessionSummary] {
    let panes = await listedPanes()
    guard !panes.isEmpty else {
      records = [:]
      return []
    }
    let table = await inspector.snapshot()
    let roots = table.entries.values.filter { entry in
      table.entries[entry.ppid].map { ZellijParsers.isServer($0.command) } ?? false
    }.map(\.pid).sorted()
    let scan = await scanner.scan(table: table, roots: roots)
    let candidates = zip(roots, scan.matches).map { _, match in
      let pid = match.foregroundPid ?? match.shellPid
      return (match: match, command: table.entries[pid]?.command ?? "", cwd: scan.cwd(match))
    }

    let now = Date()
    var summaries: [SessionSummary] = []
    var fresh: [String: Record] = [:]
    for pane in panes {
      // Unique match on (command, cwd) only; a tie means no enrichment rather than a guess.
      let same = candidates.filter { candidate in
        pane.command.map { Self.normalized($0) } == Self.normalized(candidate.command) && pane.cwd == candidate.cwd
      }
      let match = same.count == 1 ? same[0].match : nil
      guard let built = await buildSummary(pane: pane, match: match, scan: scan, now: now) else { continue }
      fresh[built.summary.id] = built.record
      summaries.append(built.summary)
    }
    records = fresh
    return summaries
  }

  private func buildSummary(
    pane: ZellijPane, match: AgentProcessMatch?, scan: TerminalAgentScan.Result, now: Date
  ) async -> (record: Record, summary: SessionSummary)? {
    let rawID = "\(id):\(pane.session):\(pane.target)"
    let previous = records[rawID]
    let carried = TerminalScanContinuity.shouldCarry(
      isComplete: scan.table.isComplete, previousHadAgent: previous?.agent != nil,
      degradedSince: previous?.degradedSince, now: now
    )
    var commandAgent = pane.command.flatMap { AgentProcessFinder.agent(of: $0) }
    if match != nil, commandAgent == .kimi {
      // The scan looked at the process itself: a `kimi-code` title alone can also be `kimi web`.
      commandAgent = nil
    }
    let agent = carried ? previous?.agent : (match?.agent ?? commandAgent)
    guard agent != nil || configuration.includeShellSessions else { return nil }
    let enrichment = carried ? previous?.enrichment : match.flatMap { scan.enrichment($0) }
    let record = Record(
      pane: pane, agent: agent, enrichment: enrichment,
      degradedSince: carried ? (previous?.degradedSince ?? now) : nil
    )
    let cwd = match.flatMap { scan.cwd($0) } ?? enrichment?.cwd ?? pane.cwd
    let title = pane.title.flatMap { ZellijParsers.isDefaultTitle($0) ? nil : $0 }
    var summary = TerminalSummary(
      id: rawID, source: id, agent: agent, enrichment: enrichment, cwd: cwd, paneTitle: title,
      placeholder: "\(pane.session):\(pane.target)"
    )
    summary.capabilities.remove(.sendText)
    if carried {
      summary.capabilities.subtract([.sendKeys, .answerPermission])
    }
    let plain = summary.needsScreen ? await plainScreen(record) : nil
    return await (record, summary.make(worktrees: worktrees, screen: plain))
  }

  private static func normalized(_ command: String) -> String {
    String(command.prefix(4096)).trimmingCharacters(in: .whitespaces)
  }

  /// The plain screen for the row's status, or nil on any failure. A capture cut at the byte cap keeps only the
  /// top of the screen, so a dialog at the bottom may be missing from it: it counts as unread, never as no dialog.
  private func plainScreen(_ record: Record) async -> String? {
    let result = try? await zellij(
      action: record.pane.session, ["dump-screen", "--pane-id", record.pane.target], output: WireLimits.maxScreenBytes
    )
    guard let result, result.status == 0, !result.truncated else { return nil }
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

  public func inputScreen(sessionID: String) async throws -> String? {
    try await plainScreen(record(for: sessionID))
  }

  /// `dump-screen --ansi`: the visible pane with styles, capped.
  public func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let record = try await record(for: sessionID)
    let result = try await write(record, ["dump-screen", "--pane-id", record.pane.target, "--ansi"], output: true)
    return ScreenSnapshot(
      sessionId: sessionID,
      columns: record.pane.columns,
      rows: record.pane.rows,
      vt: TerminalText.screen(result.stdout),
      capturedAt: Date()
    )
  }

  /// A start with a brief is refused before anything runs.
  static let noPrivateText = WireError(
    code: .notSupported,
    message: "Zellij can only receive text as a visible command argument. Start without a brief, then type it in "
      + "Zellij on the Mac.",
    noSessionInput: true
  )

  /// Not supported: Zellij takes pasted text only as a command argument (see the type comment).
  public func send(text _: String, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  /// Not supported, for the same reason as `send(text:)`.
  public func paste(text _: String, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  public func send(key: TerminalKey, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    let action = ZellijParsers.keyAction(key)
    try await TerminalInputCheck.verify()
    try await write(record, [action.verb, "--pane-id", record.pane.target, "--", action.argument])
  }

  public func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  @discardableResult
  private func write(_ record: Record, _ arguments: [String], output: Bool = false) async throws -> CommandResult {
    let result = try await zellij(
      action: record.pane.session, arguments, output: output ? WireLimits.maxScreenBytes : 64 * 1024
    )
    guard result.status == 0 else {
      throw SourceError.commandFailed("zellij \(arguments.first ?? "") exited \(result.status)")
    }
    return result
  }

  func zellij(action session: String, _ arguments: [String], output: Int) async throws -> CommandResult {
    try await zellij(["--session", session, "action"] + arguments, output: output)
  }

  private func zellij(
    _ arguments: [String], timeout: Duration = .seconds(5), output: Int = 64 * 1024
  ) async throws -> CommandResult {
    try await runner.run(CommandRequest(
      configuration.zellijPath, arguments, timeout: timeout, maxOutputBytes: output,
      environment: configuration.environment
    ))
  }
}
