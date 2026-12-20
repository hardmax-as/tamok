import Foundation
import TamokProtocol

/// Sends one NDJSON request line to cmux's socket and returns the reply line.
public protocol CmuxTransport: Sendable {
  func request(_ line: Data, socket: String) async throws -> Data
}

public struct CmuxSocketTransport: CmuxTransport {
  public init() {}

  public func request(_ line: Data, socket: String) async throws -> Data {
    try await UnixSocketClient.roundTrip(
      path: socket, request: line + Data("\n".utf8), terminator: Data("\n".utf8), limit: 16 * 1024 * 1024
    )
  }
}

/// One terminal surface (a tab in a pane) from `system.tree`.
public struct CmuxSurface: Equatable, Sendable {
  public var id: String
  public var title: String?
  public var workspaceTitle: String?
  public var tty: String?
}

public enum CmuxError: Error, Equatable, Sendable {
  /// cmux refused the client: its access mode admits only processes started inside cmux.
  case accessDenied
  /// `"ok": false` with cmux's error code.
  case failed(String)
  case malformedReply
}

/// What `cmux socket-status --json` says (it reads the app's settings and never connects to the socket).
public struct CmuxSocketStatus: Equatable, Sendable {
  /// `off`, `cmuxOnly`, `automation`, `password` or `allowAll`.
  public var mode: String
  public var socketPath: String

  /// Modes in which cmux admits a process of the same user that it did not start (cmux 0.65.2:
  /// `SocketClientAuthorization`): `automation` (same user only, socket 0600) and `allowAll` (any local
  /// user). `password` needs a password Tamok does not have; `cmuxOnly` (the default) and `off` refuse.
  public var admitsTamok: Bool {
    mode == "automation" || mode == "allowAll"
  }
}

/// cmux 0.65.2's v2 socket API as verified against the installed app (docs/versions/2026-11-28-cmux-api.md).
public enum CmuxProtocol {
  /// What onboarding and the host log say when cmux runs in a mode that refuses Tamok.
  public static let needsSetup = "needs Settings > Automation > Socket Control Mode: Automation mode"

  public static func status(fromJSON data: Data) -> CmuxSocketStatus? {
    guard let object = try? JSONSerialization.jsonObject(with: data.prefix(64 * 1024)) as? [String: Any],
          let mode = (object["effective_mode"] ?? object["configured_mode"]) as? String,
          let path = object["socket_path"] as? String, path.hasPrefix("/")
    else { return nil }
    return CmuxSocketStatus(mode: String(mode.prefix(32)), socketPath: String(path.prefix(1024)))
  }

  static func request(_ method: String, _ params: [String: Any]) -> Data {
    let object: [String: Any] = ["id": UUID().uuidString.lowercased(), "method": method, "params": params]
    return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
  }

  /// The reply's `result`; `accessDenied` for cmux's plain-text refusal line ("ERROR: …").
  static func result(fromReply reply: Data) throws -> [String: Any] {
    guard let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any] else {
      throw reply.starts(with: Data("ERROR".utf8)) ? CmuxError.accessDenied : CmuxError.malformedReply
    }
    guard object["ok"] as? Bool == true else {
      let error = object["error"] as? [String: Any]
      throw CmuxError.failed(String((error?["code"] as? String ?? "failed").prefix(64)))
    }
    return object["result"] as? [String: Any] ?? [:]
  }

  /// Terminal surfaces in `system.tree` (`all: true`): windows → workspaces → panes → surfaces.
  static func surfaces(_ result: [String: Any]) -> [CmuxSurface] {
    var found: [CmuxSurface] = []
    for window in DiscoveryCoverage.rows(result, key: "windows", limit: 64) {
      for workspace in DiscoveryCoverage.rows(window, key: "workspaces", limit: 256) {
        let workspaceTitle = (workspace["title"] as? String).map { String($0.prefix(WireLimits.maxPreviewCharacters)) }
        for pane in DiscoveryCoverage.rows(workspace, key: "panes", limit: 256) {
          for surface in DiscoveryCoverage.rows(pane, key: "surfaces", limit: 256) {
            guard surface["type"] as? String == "terminal" else { continue }
            guard let id = surface["id"] as? String, isSurfaceID(id) else {
              DiscoveryCoverage.incomplete()
              continue
            }
            found.append(CmuxSurface(
              id: id,
              title: (surface["title"] as? String).map { String($0.prefix(WireLimits.maxPreviewCharacters)) },
              workspaceTitle: workspaceTitle,
              tty: TerminalRoots.ttyName(surface["tty"] as? String)
            ))
          }
        }
      }
    }
    return found
  }

  /// cmux surface ids are UUIDs; nothing else is passed back to it.
  static func isSurfaceID(_ text: String) -> Bool {
    UUID(uuidString: text) != nil
  }

  // How each key reaches the surface. `surface.send_key` encodes named keys for the program's mode, but
  // cmux's terminal sends Ctrl-I and Ctrl-M as CSI u sequences (`ESC[105;5u`, `ESC[109;5u`) and knows no
  // digit keys, so those go as typed text (`surface.send_text`, which turns LF into CR but passes the
  // other bytes unchanged). Verified byte for byte against cmux 0.65.2.
  // swiftlint:disable:next cyclomatic_complexity
  public static func keyAction(_ key: TerminalKey) -> (method: String, value: String) {
    switch key {
    case .enter: ("surface.send_key", "enter")
    case .escape: ("surface.send_key", "escape")
    case .tab: ("surface.send_key", "tab")
    case .shiftTab: ("surface.send_key", "shift+tab")
    case .up: ("surface.send_key", "up")
    case .down: ("surface.send_key", "down")
    case .left: ("surface.send_key", "left")
    case .right: ("surface.send_key", "right")
    case .backspace: ("surface.send_key", "backspace")
    case .ctrlI: ("surface.send_text", "\t")
    case .ctrlM: ("surface.send_text", "\r")
    case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .yes, .no:
      ("surface.send_text", key.rawValue)
    case .ctrlA, .ctrlB, .ctrlC, .ctrlD, .ctrlE, .ctrlF, .ctrlG, .ctrlH, .ctrlJ, .ctrlK, .ctrlL, .ctrlN, .ctrlO,
         .ctrlP, .ctrlQ, .ctrlR, .ctrlS, .ctrlT, .ctrlU, .ctrlV, .ctrlW, .ctrlX, .ctrlY, .ctrlZ:
      ("surface.send_key", "ctrl+" + String(key.controlLetter ?? "c"))
    }
  }
}

/// Terminal surfaces of a running cmux whose socket admits Tamok (Settings > Automation > Socket control
/// mode: Automation; cmux's default admits only processes it started, and Tamok never changes the setting),
/// enriched with the agent running in each. Reads with `system.tree` and `surface.read_text` (plain text:
/// cmux has no styled capture); writes with `terminal.paste` (bracketed when the program asked for it, no
/// submit key), `surface.send_key` and `surface.send_text`.
public actor CmuxSource: SessionSource {
  public struct Configuration: Sendable {
    public var socket: String
    public var includeShellSessions: Bool
    public var enterDelay: Duration

    public init(socket: String, includeShellSessions: Bool = true, enterDelay: Duration = .milliseconds(150)) {
      self.socket = socket
      self.includeShellSessions = includeShellSessions
      self.enterDelay = enterDelay
    }
  }

  struct Record: Sendable {
    var surface: CmuxSurface
    var agent: AgentKind?
    var match: AgentProcessMatch?
    var root: Int32?
    var enrichment: AgentEnrichment?
    var degradedSince: Date?
  }

  public nonisolated let id = "cmux"
  private let configuration: Configuration
  private let transport: any CmuxTransport
  private let runner: any CommandRunner
  private let scanner: TerminalAgentScan
  private let claude: ClaudeCodeEnricher
  private let codex: CodexEnricher
  private let gemini: GeminiEnricher
  private let worktrees: WorktreeResolver
  private let changeSignal = ChangeSignal()
  /// By raw session id (`cmux:<surface id>`).
  private var records: [String: Record] = [:]

  public init(
    configuration: Configuration,
    transport: any CmuxTransport = CmuxSocketTransport(),
    runner: any CommandRunner,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    gemini: GeminiEnricher = GeminiEnricher(),
    worktrees: WorktreeResolver
  ) {
    self.configuration = configuration
    self.transport = transport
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
    [TerminalStart.target(configuration.socket, source: id)]
  }

  public func start(_ launch: AgentLaunch, targetId: String) async throws -> String {
    try await TerminalStart.requireTarget(targetId, in: startTargets(path: launch.cwd))
    let prepared = try ShellStartLauncher(launch: launch)
    do {
      let result = try await call("workspace.create", [
        "cwd": launch.cwd, "command": prepared.command, "focus": false,
      ])
      guard let surface = result["surface_id"] as? String, CmuxProtocol.isSurfaceID(surface) else {
        throw SourceError.commandFailed("cmux returned no surface")
      }
      return "cmux:\(surface)"
    } catch {
      prepared.cleanup()
      throw error
    }
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  public func discover() async throws -> [SessionSummary] {
    guard let tree = try? await call("system.tree", ["all": true]) else {
      DiscoveryCoverage.incomplete()
      records = [:]
      return []
    }
    let surfaces = CmuxProtocol.surfaces(tree)
    guard !surfaces.isEmpty else {
      records = [:]
      return []
    }
    let rootScan = await TerminalRoots.processesWithStatus(runner: runner)
    let roots = TerminalRoots.byTTY(rootScan.processes)
    let surfaceRoots = surfaces.map { surface in surface.tty.flatMap { roots[$0] } }
    if surfaceRoots.contains(nil) {
      DiscoveryCoverage.incomplete()
    }
    let scan = await scanner.scan(roots: surfaceRoots.compactMap(\.self))
    let scanComplete = rootScan.isComplete && scan.table.isComplete
    let now = Date()
    var matches = scan.matches.makeIterator()
    var summaries: [SessionSummary] = []
    var fresh: [String: Record] = [:]
    for (surface, root) in zip(surfaces, surfaceRoots) {
      let match = root == nil ? nil : matches.next()
      guard let built = await buildSummary(
        entry: (surface, root), match: match, scan: scan, scanComplete: scanComplete, now: now
      ) else { continue }
      fresh[built.summary.id] = built.record
      summaries.append(built.summary)
    }
    records = fresh
    return summaries
  }

  private func buildSummary(
    entry: (surface: CmuxSurface, root: Int32?), match: AgentProcessMatch?,
    scan: TerminalAgentScan.Result, scanComplete: Bool, now: Date
  ) async -> (record: Record, summary: SessionSummary)? {
    let surface = entry.surface
    let rawID = "\(id):\(surface.id)"
    let previous = records[rawID]
    let carried = TerminalScanContinuity.shouldCarry(
      isComplete: scanComplete, previousHadAgent: previous?.agent != nil,
      degradedSince: previous?.degradedSince, now: now
    )
    let agent = carried ? previous?.agent : match?.agent
    guard agent != nil || configuration.includeShellSessions else { return nil }
    let enrichment = carried ? previous?.enrichment : match.flatMap { scan.enrichment($0) }
    let record = Record(
      surface: surface, agent: agent, match: carried ? nil : match, root: carried ? nil : entry.root,
      enrichment: enrichment, degradedSince: carried ? (previous?.degradedSince ?? now) : nil
    )
    var summary = TerminalSummary(
      id: rawID, source: id, agent: agent, enrichment: enrichment,
      cwd: match.flatMap { scan.cwd($0) } ?? enrichment?.cwd, paneTitle: surface.title ?? surface.workspaceTitle,
      placeholder: surface.workspaceTitle ?? "cmux"
    )
    if carried {
      summary.capabilities.subtract([.sendText, .sendKeys, .answerPermission])
    }
    let plain = summary.needsScreen ? try? await screenText(record) : nil
    return await (record, summary.make(worktrees: worktrees, screen: plain))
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

  /// `surface.read_text`: the plain visible text (cmux offers no styled capture), capped.
  public func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let record = try await record(for: sessionID)
    let text = try await screenText(record)
    return ScreenSnapshot(
      sessionId: sessionID, columns: nil, rows: nil, vt: TerminalText.screen(Data(text.utf8)), capturedAt: Date()
    )
  }

  private func screenText(_ record: Record) async throws -> String {
    guard let text = try await call("surface.read_text", ["surface_id": record.surface.id])["text"] as? String
    else { throw CmuxError.malformedReply }
    return text
  }

  public func send(text: String, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    guard try await pasteText(text, record) else { return }
    try await Task.sleep(for: configuration.enterDelay)
    try await TerminalInputCheck.verify()
    try await call("surface.send_key", ["surface_id": record.surface.id, "key": "enter"])
  }

  public func paste(text: String, sessionID: String) async throws {
    _ = try await pasteText(text, record(for: sessionID))
  }

  public func send(key: TerminalKey, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    let action = CmuxProtocol.keyAction(key)
    let field = action.method == "surface.send_key" ? "key" : "text"
    try await TerminalInputCheck.verify()
    try await call(action.method, ["surface_id": record.surface.id, field: action.value])
  }

  public func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  /// `terminal.paste` with `submit_key: none`: without it cmux presses Return after the paste.
  private func pasteText(_ text: String, _ record: Record) async throws -> Bool {
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty else { return false }
    try await TerminalInputCheck.verify()
    try await call("terminal.paste", ["surface_id": record.surface.id, "text": clean, "submit_key": "none"])
    return true
  }

  @discardableResult
  func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
    let reply = try await transport.request(CmuxProtocol.request(method, params), socket: configuration.socket)
    return try CmuxProtocol.result(fromReply: reply)
  }
}

extension CmuxSource: TerminalSheetSource {
  func sheetRecipient(_ id: String) -> SheetRecipient? {
    guard let record = records[id] else { return nil }
    return .foreground(match: record.match, terminal: record.root, nativeID: record.enrichment?.agentSessionID)
  }

  func sheetScreen(_ id: String) async throws -> String? {
    guard let record = records[id] else { return nil }
    return try await call("surface.read_text", ["surface_id": record.surface.id])["text"] as? String
  }
}
