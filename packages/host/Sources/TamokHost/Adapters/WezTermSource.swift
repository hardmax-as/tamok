import Foundation
import TamokProtocol

/// One pane from `wezterm cli list --format json`.
public struct WezTermPane: Equatable, Sendable {
  public var paneId: Int
  public var title: String?
  public var cwd: String?
  /// `ttys012`: the only link to the pane's processes (WezTerm reports no pid).
  public var tty: String?
  public var columns: Int?
  public var rows: Int?
}

/// WezTerm 20240203-110809-5046fc22's `wezterm cli` as recorded from the real tool
/// (docs/versions/2026-11-28-wezterm-cli.md).
public enum WezTermParsers {
  public static func panes(_ data: Data) -> [WezTermPane] {
    guard let array = try? JSONSerialization.jsonObject(with: data.prefix(4 * 1024 * 1024)) as? [[String: Any]] else {
      DiscoveryCoverage.incomplete()
      return []
    }
    return DiscoveryCoverage.bounded(array, to: 1000).compactMap { pane in
      guard let id = pane["pane_id"] as? Int, id >= 0 else { DiscoveryCoverage.incomplete(); return nil }
      let size = pane["size"] as? [String: Any]
      return WezTermPane(
        paneId: id,
        title: (pane["title"] as? String).map { String($0.prefix(WireLimits.maxPreviewCharacters)) },
        cwd: (pane["cwd"] as? String).flatMap(path(fromFileURL:)),
        tty: TerminalRoots.ttyName(pane["tty_name"] as? String),
        columns: size?["cols"] as? Int,
        rows: size?["rows"] as? Int
      )
    }
  }

  /// `file:///private/tmp/x` → `/private/tmp/x`; nil for anything that is not a file URL.
  static func path(fromFileURL text: String) -> String? {
    guard let url = URL(string: String(text.prefix(4096))), url.scheme == "file", !url.path.isEmpty else { return nil }
    return url.path
  }

  /// Where WezTerm puts its sockets on macOS: the GUI's `gui-sock-<pid>` and a mux server's `sock`.
  public static func runtimeDirectory(home: String = NSHomeDirectory()) -> String {
    (home as NSString).appendingPathComponent(".local/share/wezterm")
  }

  /// `$WEZTERM_UNIX_SOCKET`, then every `gui-sock-*` and `sock` in the runtime directory that accepts a
  /// connection (a quit GUI leaves its socket file behind).
  public static func listeningSockets(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    runtimeDirectory: String = runtimeDirectory()
  ) -> [String] {
    var candidates: [String] = []
    if let path = environment["WEZTERM_UNIX_SOCKET"], !path.isEmpty {
      candidates.append(path)
    }
    let names = DiscoveryCoverage.names(in: runtimeDirectory)
    for name in DiscoveryCoverage.bounded(names.sorted(), to: 256) where name == "sock" || name.hasPrefix("gui-sock-") {
      candidates.append((runtimeDirectory as NSString).appendingPathComponent(name))
    }
    var seen = Set<String>()
    let sockets = candidates.filter { seen.insert($0).inserted && UnixSocket.isListening($0) }
    return Array(DiscoveryCoverage.bounded(sockets, to: 16))
  }
}

/// WezTerm panes from every reachable WezTerm GUI and mux server of this user, enriched with the agent running
/// in each. Every call is `wezterm cli --no-auto-start …` with `WEZTERM_UNIX_SOCKET` set to one socket:
/// without `--no-auto-start`, `wezterm cli` would start a mux server. Reads with `list` and `get-text`; writes
/// with `send-text` (text through stdin, a paste that WezTerm brackets when the program asked for it) and
/// `send-text --no-paste` for keys, since WezTerm has no key command.
public actor WezTermSource: SessionSource {
  public struct Configuration: Sendable {
    public var weztermPath: String
    public var sockets: @Sendable () -> [String]
    public var includeShellSessions: Bool
    public var enterDelay: Duration

    public init(
      weztermPath: String,
      sockets: @escaping @Sendable () -> [String] = { WezTermParsers.listeningSockets() },
      includeShellSessions: Bool = true,
      enterDelay: Duration = .milliseconds(150)
    ) {
      self.weztermPath = weztermPath
      self.sockets = sockets
      self.includeShellSessions = includeShellSessions
      self.enterDelay = enterDelay
    }
  }

  struct Record: Sendable {
    var socket: String
    var pane: WezTermPane
    var agent: AgentKind?
    var match: AgentProcessMatch?
    var root: Int32?
    var enrichment: AgentEnrichment?
    var degradedSince: Date?
  }

  public nonisolated let id = "wezterm"
  private let configuration: Configuration
  private let runner: any CommandRunner
  private let scanner: TerminalAgentScan
  private let claude: ClaudeCodeEnricher
  private let codex: CodexEnricher
  private let gemini: GeminiEnricher
  private let worktrees: WorktreeResolver
  private let changeSignal = ChangeSignal()
  /// By raw session id (`wezterm:<socket name>:<pane id>`).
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
    scanner = TerminalAgentScan(
      inspector: ProcessInspector(runner: runner), claude: claude, codex: codex, gemini: gemini
    )
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.worktrees = worktrees
  }

  public func startTargets(path _: String) async throws -> [StartTarget] {
    configuration.sockets().prefix(WireLimits.maxStartTargets).map { TerminalStart.target($0, source: id) }
  }

  public func start(_ launch: AgentLaunch, targetId: String) async throws -> String {
    try await TerminalStart.requireTarget(targetId, in: startTargets(path: launch.cwd))
    let pane = try await TerminalStart.run(CommandRequest(
      configuration.weztermPath,
      ["cli", "--no-auto-start", "spawn", "--new-window", "--domain-name", "local", "--cwd", launch.cwd, "--"] + launch
        .argv,
      maxOutputBytes: 4096, environment: ["WEZTERM_UNIX_SOCKET": targetId]
    ), runner: runner)
    guard let number = Int(pane), number >= 0 else { throw SourceError.commandFailed("WezTerm returned no pane") }
    return "wezterm:\((targetId as NSString).lastPathComponent):\(number)"
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  public func discover() async throws -> [SessionSummary] {
    var found: [(socket: String, pane: WezTermPane)] = []
    var ttys = Set<String>()
    for socket in configuration.sockets() {
      let result = try? await wezterm(socket, ["list", "--format", "json"], output: 4 * 1024 * 1024)
      guard let result = DiscoveryCoverage.inventory(result) else { continue }
      // A GUI attached to a mux server lists the same panes again; the tty tells them apart.
      for pane in WezTermParsers.panes(result.stdout) where pane.tty.map({ ttys.insert($0).inserted }) ?? true {
        found.append((socket, pane))
      }
    }
    guard !found.isEmpty else {
      records = [:]
      return []
    }
    let rootScan = await TerminalRoots.processesWithStatus(runner: runner)
    let roots = TerminalRoots.byTTY(rootScan.processes)
    // A pane without a local tty (a remote domain) is still listed and writable, just without an agent.
    let paneRoots = found.map { item in item.pane.tty.flatMap { roots[$0] } }
    if found.contains(where: { $0.pane.tty.map { roots[$0] == nil } == true }) {
      DiscoveryCoverage.incomplete()
    }
    let scan = await scanner.scan(roots: paneRoots.compactMap(\.self))
    let context = ScanContext(scan: scan, isComplete: rootScan.isComplete && scan.table.isComplete, now: Date())
    var matches = scan.matches.makeIterator()
    var summaries: [SessionSummary] = []
    var fresh: [String: Record] = [:]
    for (entry, root) in zip(found, paneRoots) {
      let match = root == nil ? nil : matches.next()
      guard let built = await buildSummary(entry: entry, root: root, match: match, context: context) else { continue }
      fresh[built.summary.id] = built.record
      summaries.append(built.summary)
    }
    records = fresh
    return summaries
  }

  private struct ScanContext {
    let scan: TerminalAgentScan.Result
    let isComplete: Bool
    let now: Date
  }

  private func buildSummary(
    entry: (socket: String, pane: WezTermPane), root: Int32?, match: AgentProcessMatch?, context: ScanContext
  ) async -> (record: Record, summary: SessionSummary)? {
    let rawID = "\(id):\((entry.socket as NSString).lastPathComponent):\(entry.pane.paneId)"
    let previous = records[rawID]
    let carried = TerminalScanContinuity.shouldCarry(
      isComplete: context.isComplete, previousHadAgent: previous?.agent != nil,
      degradedSince: previous?.degradedSince, now: context.now
    )
    let agent = carried ? previous?.agent : match?.agent
    guard agent != nil || configuration.includeShellSessions else { return nil }
    let enrichment = carried ? previous?.enrichment : match.flatMap { context.scan.enrichment($0) }
    let record = Record(
      socket: entry.socket, pane: entry.pane, agent: agent, match: carried ? nil : match,
      root: carried ? nil : root, enrichment: enrichment,
      degradedSince: carried ? (previous?.degradedSince ?? context.now) : nil
    )
    var summary = TerminalSummary(
      id: rawID, source: id, agent: agent, enrichment: enrichment,
      cwd: match.flatMap { context.scan.cwd($0) } ?? enrichment?.cwd ?? entry.pane.cwd, paneTitle: entry.pane.title,
      placeholder: "pane \(entry.pane.paneId)"
    )
    if carried {
      summary.capabilities.subtract([.sendText, .sendKeys, .answerPermission])
    }
    let plain = summary.needsScreen ? await plainScreen(record) : nil
    return await (record, summary.make(worktrees: worktrees, screen: plain))
  }

  /// The plain screen for the row's status, or nil on any failure. A capture cut at the byte cap keeps only the
  /// top of the screen, so a dialog at the bottom may be missing from it: it counts as unread, never as no dialog.
  private func plainScreen(_ record: Record) async -> String? {
    let result = try? await wezterm(
      record.socket, ["get-text", "--pane-id", String(record.pane.paneId)], output: WireLimits.maxScreenBytes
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

  /// `get-text --escapes`: the visible screen with colour and style (CRLF line ends), capped.
  public func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let record = try await record(for: sessionID)
    let arguments = ["get-text", "--pane-id", String(record.pane.paneId), "--escapes"]
    let result = try await write(record, arguments, output: true)
    return ScreenSnapshot(
      sessionId: sessionID,
      columns: record.pane.columns,
      rows: record.pane.rows,
      vt: TerminalText.screen(result.stdout),
      capturedAt: Date()
    )
  }

  public func send(text: String, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty else { return }
    try await TerminalInputCheck.verify()
    try await write(record, ["send-text", "--pane-id", String(record.pane.paneId)], stdin: Data(clean.utf8))
    try await Task.sleep(for: configuration.enterDelay)
    try await sendBytes("\r", record)
  }

  public func paste(text: String, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty else { return }
    try await TerminalInputCheck.verify()
    try await write(record, ["send-text", "--pane-id", String(record.pane.paneId)], stdin: Data(clean.utf8))
  }

  /// The key's legacy bytes, unpasted (verified byte for byte in `WezTermIntegrationTests`).
  public func send(key: TerminalKey, sessionID: String) async throws {
    try await sendBytes(TerminalText.bytes(for: key), record(for: sessionID))
  }

  public func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  private func sendBytes(_ bytes: String, _ record: Record) async throws {
    try await TerminalInputCheck.verify()
    try await write(
      record, ["send-text", "--pane-id", String(record.pane.paneId), "--no-paste"], stdin: Data(bytes.utf8)
    )
  }

  @discardableResult
  private func write(_ record: Record, _ arguments: [String], stdin: Data? = nil, output: Bool = false)
    async throws -> CommandResult
  {
    let result = try await wezterm(
      record.socket, arguments, stdin: stdin, output: output ? WireLimits.maxScreenBytes : 64 * 1024
    )
    guard result.status == 0 else {
      throw SourceError.commandFailed("wezterm \(arguments.first ?? "") exited \(result.status)")
    }
    return result
  }

  func wezterm(_ socket: String, _ arguments: [String], stdin: Data? = nil, output: Int) async throws
    -> CommandResult
  {
    try await runner.run(CommandRequest(
      configuration.weztermPath, ["cli", "--no-auto-start"] + arguments, stdin: stdin, timeout: .seconds(5),
      maxOutputBytes: output, environment: ["WEZTERM_UNIX_SOCKET": socket]
    ))
  }
}

extension WezTermSource: TerminalSheetSource {
  func sheetRecipient(_ id: String) -> SheetRecipient? {
    guard let record = records[id] else { return nil }
    return .foreground(match: record.match, terminal: record.root, nativeID: record.enrichment?.agentSessionID)
  }

  func sheetScreen(_ id: String) async throws -> String? {
    guard let record = records[id] else { return nil }
    return await plainScreen(record)
  }
}
