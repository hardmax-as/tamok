import Foundation
import TamokProtocol

/// One line of `tmux list-panes -a -F TmuxParsers.listFormat`.
public struct TmuxPane: Equatable, Sendable {
  public var paneId: String
  /// The first process in the pane: usually the user's shell (tmux starts it directly).
  public var pid: Int32
  public var session: String
  public var windowIndex: String
  public var paneIndex: String
  public var columns: Int?
  public var rows: Int?
  public var attached: Bool
  public var currentPath: String?
  public var title: String?
}

/// tmux's CLI as documented in the tmux 3.8 manual and source (docs/versions/2026-11-28-tmux-cli.md).
public enum TmuxParsers {
  /// Tab-separated, the title last: a title may contain tabs, so it takes the rest of the line.
  public static let listFormat = [
    "#{pane_id}", "#{pane_pid}", "#{session_name}", "#{window_index}", "#{pane_index}", "#{pane_dead}",
    "#{pane_width}", "#{pane_height}", "#{session_attached}", "#{pane_current_path}", "#{pane_title}",
  ].joined(separator: "\t")

  /// Parses `list-panes` output. Dead panes and lines that do not parse are skipped.
  public static func panes(_ output: String) -> [TmuxPane] {
    DiscoveryCoverage.bounded(output.split(separator: "\n"), to: 2000).compactMap { line in
      let fields = line.split(separator: "\t", maxSplits: 10, omittingEmptySubsequences: false).map(String.init)
      guard fields.count == 11, isPaneID(fields[0]), let pid = Int32(fields[1]) else {
        DiscoveryCoverage.incomplete()
        return nil
      }
      guard fields[5] != "1" else { return nil }
      let title = fields[10].oneLine(limit: WireLimits.maxPreviewCharacters)
      return TmuxPane(
        paneId: fields[0],
        pid: pid,
        session: fields[2],
        windowIndex: fields[3],
        paneIndex: fields[4],
        columns: Int(fields[6]),
        rows: Int(fields[7]),
        attached: (Int(fields[8]) ?? 0) > 0,
        currentPath: fields[9].isEmpty ? nil : fields[9],
        title: title.isEmpty ? nil : String(fields[10].prefix(WireLimits.maxPreviewCharacters))
      )
    }
  }

  /// `%` followed by digits: the only pane targets Tamok passes to `-t`.
  public static func isPaneID(_ text: String) -> Bool {
    text.wholeMatch(of: /%[0-9]{1,9}/) != nil
  }

  /// True for tmux's default pane title: `gethostname()` (for example "MacBook-Pro-5.local"), which
  /// Foundation may report in another case ("macbook-pro-5.local"), with or without the domain.
  public static func isHostName(_ title: String, hostNames: [String] = localHostNames()) -> Bool {
    hostNames.contains { name in
      let short = name.split(separator: ".", maxSplits: 1).first.map(String.init) ?? name
      return title.caseInsensitiveCompare(name) == .orderedSame || title.caseInsensitiveCompare(short) == .orderedSame
    }
  }

  /// The kernel hostname and the Bonjour `.local` name, read without reverse DNS (TAM-207).
  public static func localHostNames() -> [String] {
    LocalHostNames.system.all()
  }

  public static func socketName(_ path: String) -> String {
    (path as NSString).lastPathComponent
  }

  /// tmux keeps its sockets in `$TMUX_TMPDIR/tmux-<uid>`, else `/tmp/tmux-<uid>` (tmux.h `TMUX_SOCK`).
  public static func socketDirectory(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    uid: uid_t = getuid()
  ) -> String {
    var base = environment["TMUX_TMPDIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/tmp"
    while base.count > 1, base.hasSuffix("/") {
      base.removeLast()
    }
    return "\(base)/tmux-\(uid)"
  }

  // `send-keys` arguments per key: tmux key names (key-string.c), printable keys literally with `-l`.
  // An exhaustive switch, so a new `TerminalKey` cannot ship without a mapping.
  // swiftlint:disable:next cyclomatic_complexity
  public static func keyArguments(_ key: TerminalKey) -> [String] {
    switch key {
    case .enter: ["Enter"]
    case .escape: ["Escape"]
    case .tab: ["Tab"]
    case .shiftTab: ["BTab"]
    case .up: ["Up"]
    case .down: ["Down"]
    case .left: ["Left"]
    case .right: ["Right"]
    case .backspace: ["BSpace"]
    case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .yes, .no: ["-l", key.rawValue]
    case .ctrlA, .ctrlB, .ctrlC, .ctrlD, .ctrlE, .ctrlF, .ctrlG, .ctrlH, .ctrlI, .ctrlJ, .ctrlK, .ctrlL, .ctrlM,
         .ctrlN, .ctrlO, .ctrlP, .ctrlQ, .ctrlR, .ctrlS, .ctrlT, .ctrlU, .ctrlV, .ctrlW, .ctrlX, .ctrlY, .ctrlZ:
      ["C-" + String(key.controlLetter ?? "c")]
    }
  }
}

/// tmux panes on every running tmux server of this user, enriched with the agent running in each. Reads with
/// `list-panes` and `capture-pane`; writes with `load-buffer` (text through stdin), `paste-buffer -p` and
/// `send-keys`. Always addresses a server by its socket (`-S`), and runs no command that can start a
/// server, resize or kill. The one attach is `configuration.programStatus`: a control-mode client with
/// `ignore-size` that only reads (TmuxControlFollower.swift), so OSC 7501 reaches the host.
public actor TmuxSource: SessionSource {
  public struct Configuration: Sendable {
    var broadcastProcess: @Sendable (Int32, Int32) -> BroadcastProcess? = BroadcastProcess.foreground
    public var tmuxPath: String
    /// The sockets of running servers; by default those that accept connections in the socket directory.
    public var sockets: @Sendable () -> [String]
    public var includeShellSessions: Bool
    /// Pause between the paste and the Enter key, as for zmx.
    public var enterDelay: Duration
    /// OSC 7501 program status of the panes (TAM-37), from control-mode clients; nil reads none.
    public var programStatus: (any ProgramStatusFeed)?
    var graceWindow: TimeInterval = TerminalScanContinuity.defaultGraceWindow
    var now: @Sendable () -> Date = { Date() }

    public init(
      tmuxPath: String,
      sockets: @escaping @Sendable () -> [String] = { UnixSocket.listening(in: TmuxParsers.socketDirectory()) },
      includeShellSessions: Bool = true,
      enterDelay: Duration = .milliseconds(150),
      programStatus: (any ProgramStatusFeed)? = nil
    ) {
      self.tmuxPath = tmuxPath
      self.sockets = sockets
      self.includeShellSessions = includeShellSessions
      self.enterDelay = enterDelay
      self.programStatus = programStatus
    }
  }

  struct Record: Sendable {
    var socket: String
    var pane: TmuxPane
    var match: AgentProcessMatch
    var enrichment: AgentEnrichment?
    var degradedSince: Date?
  }

  public nonisolated let id = "tmux"
  let configuration: Configuration
  let runner: any CommandRunner
  private let scanner: TerminalAgentScan
  private let claude: ClaudeCodeEnricher
  private let codex: CodexEnricher
  private let gemini: GeminiEnricher
  private let worktrees: WorktreeResolver
  private let changeSignal = ChangeSignal()
  /// By raw session id (`tmux:<socket name>:<pane id>`).
  private(set) var records: [String: Record] = [:]
  var configuredPanes: [String: ConfiguredPane] = [:]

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

  public nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  /// A server that is gone (stale socket, "no server running") contributes no panes and no error.
  public func discover() async throws -> [SessionSummary] {
    var tracking = configuredPanes
    var found: [(socket: String, pane: TmuxPane)] = []
    var incompleteSockets: Set<String> = []
    for socket in configuration.sockets() {
      let request = CommandRequest(
        configuration.tmuxPath, ["-S", socket, "list-panes", "-a", "-F", TmuxParsers.listFormat],
        maxOutputBytes: 1024 * 1024
      )
      let raw = try? await runner.run(request)
      if raw?.status != 0 || raw?.truncated == true {
        incompleteSockets.insert(socket)
      }
      guard let result = DiscoveryCoverage.inventory(raw) else { continue }
      found += TmuxParsers.panes(result.stdoutString).map { (socket, $0) }
    }
    let scan = await scanner.scan(roots: found.map(\.pane.pid))
    let now = configuration.now()
    await followProgramStatus(Array(zip(found, scan.matches)))
    var summaries: [SessionSummary] = []
    var fresh: [String: Record] = [:]
    for ((socket, pane), rawMatch) in zip(found, scan.matches) {
      let rawID = "\(id):\(TmuxParsers.socketName(socket)):\(pane.paneId)"
      if tracking[rawID]?.awaitsIdentification(socket: socket, pane: pane, match: rawMatch, table: scan.table) == true {
        tracking.removeValue(forKey: rawID)
      }
      guard fresh[rawID] == nil,
            let resolved = resolvedRecord(entry: (socket, pane), rawID: rawID, rawMatch: rawMatch, scan: scan, now: now)
      else { continue }
      fresh[rawID] = resolved.record
      let cwd = scan.cwd(resolved.record.match) ?? resolved.record.enrichment?.cwd ?? pane.currentPath
      var session = await summary(resolved.record, id: rawID, cwd: cwd)
      if resolved.carried {
        session.capabilities.subtract([.sendText, .sendKeys, .answerPermission])
      }
      if resolved.record.match.agent != nil,
         let status = await configuration.programStatus?.summary(socket: socket, pane: pane.paneId)
      {
        session.applyProgramStatus(status)
      }
      summaries.append(session)
    }
    records = fresh
    // An incomplete listing cannot confirm that a pane disappeared.
    tracking = tracking.filter { id, launch in
      !incompleteSockets.contains(launch.socket) || fresh[id]?.socket == launch.socket
    }
    applyConfiguredModels(to: &summaries, records: fresh, tracking: tracking)
    return summaries
  }

  /// One control client per tmux session that runs an agent, so OSC 7501 reaches the host (TAM-37).
  private func followProgramStatus(_ panes: [((socket: String, pane: TmuxPane), AgentProcessMatch)]) async {
    guard let feed = configuration.programStatus else { return }
    var targets: [TmuxFollowTarget] = []
    for ((socket, pane), match) in panes where match.agent != nil {
      let target = TmuxFollowTarget(socket: socket, session: pane.session)
      if !targets.contains(target) {
        targets.append(target)
      }
    }
    await feed.follow(targets)
  }

  private func summary(_ record: Record, id rawID: String, cwd: String?) async -> SessionSummary {
    let pane = record.pane
    let enrichment = record.enrichment
    let paneTitle = pane.title.flatMap { TmuxParsers.isHostName($0) ? nil : $0 }
    let terminal = TerminalSummary(
      id: rawID, source: id, agent: record.match.agent, detectedAgent: record.match.catalogAgent,
      enrichment: enrichment, cwd: cwd, paneTitle: paneTitle,
      placeholder: "\(pane.session):\(pane.windowIndex).\(pane.paneIndex)"
    )
    let screen = terminal.needsScreen ? await plainScreen(record) : nil
    return await terminal.make(worktrees: worktrees, screen: screen)
  }

  /// The plain screen for the row's status and the broadcast check, or nil on any failure. A capture cut at the byte
  /// cap keeps only the top of the screen, so a dialog at the bottom may be missing from it: it counts as unread.
  func plainScreen(_ record: Record) async -> String? {
    let request = CommandRequest(
      configuration.tmuxPath, ["-S", record.socket, "capture-pane", "-p", "-t", record.pane.paneId],
      timeout: .seconds(2), maxOutputBytes: WireLimits.maxScreenBytes
    )
    guard let result = try? await runner.run(request), result.status == 0, !result.truncated else { return nil }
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

  public func subagentTranscript(sessionID: String, subagentID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard let enrichment = try await record(for: sessionID).enrichment else { throw SourceError.notSupported }
    return try await enrichment.subagentTranscript(subagentID, limit: limit, claude: claude, codex: codex)
  }

  public func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    let record = try await record(for: sessionID)
    guard let enrichment = record.enrichment else {
      throw SourceError.notSupported
    }
    return try await enrichment.transcript(limit: limit, claude: claude, codex: codex, gemini: gemini)
  }

  public func inputScreen(sessionID: String) async throws -> String? {
    try await plainScreen(record(for: sessionID))
  }

  /// `capture-pane -p -e`: the visible screen with colour and style escapes, capped.
  public func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let record = try await record(for: sessionID)
    let result = try await tmux(record, ["capture-pane", "-p", "-e", "-t", record.pane.paneId], output: true)
    return ScreenSnapshot(
      sessionId: sessionID,
      columns: record.pane.columns,
      rows: record.pane.rows,
      vt: TerminalText.screen(result.stdout),
      capturedAt: Date()
    )
  }

  /// Bracketed paste of the text (through a buffer loaded from stdin, so the text never appears in `ps`),
  /// then Enter after `enterDelay`.
  public func send(text: String, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    guard try await pasteText(text, record) else { return }
    try await Task.sleep(for: configuration.enterDelay)
    try await TerminalInputCheck.verify()
    try await tmux(record, ["send-keys", "-t", record.pane.paneId, "Enter"])
  }

  /// Keys sheet → Paste: the same bracketed paste, without Enter.
  public func paste(text: String, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    _ = try await pasteText(text, record)
  }

  public func send(key: TerminalKey, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    try await TerminalInputCheck.verify()
    try await tmux(record, ["send-keys", "-t", record.pane.paneId] + TmuxParsers.keyArguments(key))
  }

  public func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    // Claude permission prompts are answered through the host's PermissionRequest hook broker.
    throw SourceError.notSupported
  }

  /// `load-buffer -b <unique> -` then `paste-buffer -p -r -d`: tmux adds the paste brackets only when the
  /// program asked for bracketed paste, keeps line feeds (`-r`) and deletes the buffer (`-d`). False when
  /// there was nothing to paste.
  private func pasteText(_ text: String, _ record: Record) async throws -> Bool {
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty else { return false }
    let buffer = "tamok-\(UUID().uuidString.lowercased())"
    try await tmux(record, ["load-buffer", "-b", buffer, "-"], stdin: Data(clean.utf8))
    do {
      try await TerminalInputCheck.verify()
      try await tmux(record, ["paste-buffer", "-p", "-r", "-d", "-b", buffer, "-t", record.pane.paneId])
    } catch {
      _ = try? await tmux(record, ["delete-buffer", "-b", buffer])
      throw error
    }
    return true
  }

  @discardableResult
  func tmux(_ record: Record, _ arguments: [String], stdin: Data? = nil, output: Bool = false)
    async throws -> CommandResult
  {
    let request = CommandRequest(
      configuration.tmuxPath, ["-S", record.socket] + arguments,
      stdin: stdin,
      maxOutputBytes: output ? WireLimits.maxScreenBytes : 64 * 1024
    )
    let result = try await runner.run(request)
    guard result.status == 0 else {
      throw SourceError.commandFailed("tmux \(arguments.first ?? "") exited \(result.status)")
    }
    return result
  }
}

public extension TmuxSource {
  /// Each pane's own process (`pane_pid`) and everything under it (TAM-137). The tmux server serves every pane,
  /// so no pane counts it.
  func processRoots() async -> [String: [Int32]] {
    records.mapValues { [$0.pane.pid] }
  }
}
