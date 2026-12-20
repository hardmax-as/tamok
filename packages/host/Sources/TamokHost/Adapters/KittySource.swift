import Foundation
import TamokProtocol

/// Sends one kitty remote-control command to a socket and returns the reply (empty for `reply: false`).
public protocol KittyTransport: Sendable {
  func send(_ command: Data, socket: String, reply: Bool) async throws -> Data
}

/// kitty's socket: `ESC P @kitty-cmd <JSON> ESC \` both ways, one command per connection.
public struct KittySocketTransport: KittyTransport {
  public init() {}

  public func send(_ command: Data, socket: String, reply: Bool) async throws -> Data {
    try await UnixSocketClient.roundTrip(
      path: socket, request: command, terminator: reply ? KittyProtocol.end : nil, limit: 16 * 1024 * 1024
    )
  }
}

/// One kitty window (a pane, in Tamok's terms) from `ls`.
public struct KittyWindow: Equatable, Sendable {
  public var id: Int
  public var title: String?
  /// The process kitty started in the window (normally the shell).
  public var pid: Int32
  public var cwd: String?
  public var columns: Int?
  public var lines: Int?
}

public enum KittyError: Error, Equatable, Sendable {
  /// kitty answered `"ok": false` (for example a refused command, or no matching window).
  case refused(String)
  case malformedReply
}

/// kitty 0.51.1's remote-control protocol as verified against the running app
/// (docs/versions/2026-11-28-kitty-remote-control.md). Tamok speaks it directly instead of through `kitten @`:
/// the CLI wraps the end-of-stream chunk of `send-text --stdin` in a second, empty bracketed paste and takes
/// inline text with escape processing.
public enum KittyProtocol {
  /// What onboarding and the host log say when kitty runs without a remote-control socket.
  public static let needsSetup = "needs remote control turned on (allow_remote_control and listen_on in kitty.conf)"
  static let start = Data("\u{1B}P@kitty-cmd".utf8)
  static let end = Data("\u{1B}\\".utf8)
  /// The oldest protocol version with every command used here; kitty refuses clients newer than itself.
  static let version = [0, 14, 2]
  /// One `send-text` message carries at most this many bytes of text: kitty dropped the connection for a
  /// ~64 KB message while 48 KB passed, and larger text goes as several pastes.
  static let maxTextChunk = 32 * 1024

  static func command(_ name: String, payload: [String: Any], reply: Bool = true) -> Data {
    var object: [String: Any] = ["cmd": name, "version": version, "payload": payload]
    if !reply {
      object["no_response"] = true
    }
    let json = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    return start + json + end
  }

  /// The reply's `data` (a string for `ls` and `get-text`), or `refused` with kitty's error text.
  static func data(fromReply reply: Data) throws -> String? {
    var body = reply
    if body.starts(with: start) {
      body = body.dropFirst(start.count)
    }
    guard let object = try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any],
          let ok = object["ok"] as? Bool else { throw KittyError.malformedReply }
    guard ok else {
      let error = (object["error"] as? String).map { String($0.prefix(200)) } ?? "refused"
      throw KittyError.refused(error)
    }
    return object["data"] as? String
  }

  /// Windows from `ls` data. Only the fields Tamok needs are read: `ls` also carries each window's
  /// environment (which can hold secrets), and that is never kept.
  static func windows(_ text: String) -> [KittyWindow] {
    guard let osWindows = try? JSONSerialization.jsonObject(with: Data(text.utf8).prefix(16 * 1024 * 1024))
      as? [[String: Any]]
    else { DiscoveryCoverage.incomplete(); return [] }
    var result: [KittyWindow] = []
    for osWindow in DiscoveryCoverage.bounded(osWindows, to: 64) {
      for tab in DiscoveryCoverage.rows(osWindow, key: "tabs", limit: 256) {
        for window in DiscoveryCoverage.rows(tab, key: "windows", limit: 256) {
          guard let id = window["id"] as? Int, let pid = window["pid"] as? Int, pid > 0, pid <= Int(Int32.max)
          else { DiscoveryCoverage.incomplete(); continue }
          result.append(KittyWindow(
            id: id,
            title: (window["title"] as? String).map { String($0.prefix(WireLimits.maxPreviewCharacters)) },
            pid: Int32(pid),
            cwd: (window["cwd"] as? String).map { String($0.prefix(4096)) },
            columns: window["columns"] as? Int,
            lines: window["lines"] as? Int
          ))
        }
      }
    }
    return result
  }

  /// UTF-8 chunks of at most `limit` bytes, never splitting a character.
  static func chunks(_ text: String, limit: Int = maxTextChunk) -> [String] {
    var chunks: [String] = []
    var current = ""
    var size = 0
    for character in text {
      let count = character.utf8.count
      if size + count > limit, !current.isEmpty {
        chunks.append(current)
        current = ""
        size = 0
      }
      current.append(character)
      size += count
    }
    if !current.isEmpty {
      chunks.append(current)
    }
    return chunks
  }

  // `send-key` names; kitty encodes them for the program's keyboard mode. An exhaustive switch, so a new
  // `TerminalKey` cannot ship without a mapping.
  // swiftlint:disable:next cyclomatic_complexity
  public static func keyName(_ key: TerminalKey) -> String {
    switch key {
    case .enter: "enter"
    case .escape: "escape"
    case .tab: "tab"
    case .shiftTab: "shift+tab"
    case .up: "up"
    case .down: "down"
    case .left: "left"
    case .right: "right"
    case .backspace: "backspace"
    case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .yes, .no: key.rawValue
    case .ctrlA, .ctrlB, .ctrlC, .ctrlD, .ctrlE, .ctrlF, .ctrlG, .ctrlH, .ctrlI, .ctrlJ, .ctrlK, .ctrlL, .ctrlM,
         .ctrlN, .ctrlO, .ctrlP, .ctrlQ, .ctrlR, .ctrlS, .ctrlT, .ctrlU, .ctrlV, .ctrlW, .ctrlX, .ctrlY, .ctrlZ:
      "ctrl+" + String(key.controlLetter ?? "c")
    }
  }

  /// Remote-control sockets of running kitty instances: kitty processes from `ps`, their listening Unix
  /// sockets from `lsof`. Read-only; empty when remote control is off (no socket) or kitty is not running.
  public static func sockets(runner: any CommandRunner) async -> (kittyRunning: Bool, sockets: [String]) {
    let request = CommandRequest("/bin/ps", ["-axo", "pid=,command="], maxOutputBytes: 4 * 1024 * 1024)
    let ps = try? await runner.run(request)
    if ps?.status != 0 || ps?.truncated == true {
      DiscoveryCoverage.incomplete()
    }
    let pids = (ps?.stdoutString ?? "").split(separator: "\n").compactMap { line -> Int32? in
      let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
      guard parts.count == 2, let pid = Int32(parts[0]) else { return nil }
      return AgentProcessFinder.executable(of: String(parts[1])) == "kitty" ? pid : nil
    }
    guard !pids.isEmpty else { return (false, []) }
    let list = DiscoveryCoverage.bounded(pids, to: 32).map(String.init).joined(separator: ",")
    let lsof = try? await runner.run(CommandRequest(
      "/usr/sbin/lsof", ["-a", "-U", "-p", list, "-Fn"], maxOutputBytes: 1024 * 1024
    ))
    if lsof?.status != 0 || lsof?.truncated == true {
      DiscoveryCoverage.incomplete()
    }
    let paths = (lsof?.stdoutString ?? "").split(separator: "\n").compactMap { line -> String? in
      line.hasPrefix("n/") ? String(line.dropFirst()) : nil
    }
    var seen = Set<String>()
    let sockets = paths.filter { seen.insert($0).inserted && UnixSocket.isListening($0) }
    return (true, Array(DiscoveryCoverage.bounded(sockets, to: 16)))
  }
}

/// Windows of every kitty instance whose remote control the user turned on (`allow_remote_control` and a
/// `listen_on` socket; Tamok never turns it on), enriched with the agent running in each. Reads with `ls` and
/// `get-text`; writes with `send-text` (bracketed when the program asked for it) and `send-key`. Tamok sends no
/// password, so kitty in password mode refuses it instead of asking the user.
public actor KittySource: SessionSource {
  public struct Configuration: Sendable {
    public var sockets: @Sendable () async -> [String]
    public var includeShellSessions: Bool
    public var enterDelay: Duration

    public init(
      sockets: @escaping @Sendable () async -> [String],
      includeShellSessions: Bool = true,
      enterDelay: Duration = .milliseconds(150)
    ) {
      self.sockets = sockets
      self.includeShellSessions = includeShellSessions
      self.enterDelay = enterDelay
    }
  }

  struct Record: Sendable {
    var socket: String
    var window: KittyWindow
    var agent: AgentKind?
    var match: AgentProcessMatch?
    var enrichment: AgentEnrichment?
    var degradedSince: Date?
  }

  public nonisolated let id = "kitty"
  private let configuration: Configuration
  let transport: any KittyTransport
  private let scanner: TerminalAgentScan
  private let claude: ClaudeCodeEnricher
  private let codex: CodexEnricher
  private let gemini: GeminiEnricher
  private let worktrees: WorktreeResolver
  private let changeSignal = ChangeSignal()
  /// By raw session id (`kitty:<socket name>:<window id>`).
  var records: [String: Record] = [:]

  public init(
    configuration: Configuration,
    transport: any KittyTransport = KittySocketTransport(),
    runner: any CommandRunner,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    gemini: GeminiEnricher = GeminiEnricher(),
    worktrees: WorktreeResolver
  ) {
    self.configuration = configuration
    self.transport = transport
    scanner = TerminalAgentScan(
      inspector: ProcessInspector(runner: runner), claude: claude, codex: codex, gemini: gemini
    )
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.worktrees = worktrees
  }

  public func startTargets(path _: String) async throws -> [StartTarget] {
    await configuration.sockets().prefix(WireLimits.maxStartTargets).map { TerminalStart.target($0, source: id) }
  }

  public func start(_ launch: AgentLaunch, targetId: String) async throws -> String {
    try await TerminalStart.requireTarget(targetId, in: startTargets(path: launch.cwd))
    let reply = try await transport.send(KittyProtocol.command("launch", payload: [
      "args": launch.argv, "cwd": launch.cwd, "type": "tab", "keep_focus": true,
    ]), socket: targetId, reply: true)
    guard let pane = try KittyProtocol.data(fromReply: reply), let number = Int(pane), number >= 0 else {
      throw SourceError.commandFailed("kitty returned no window")
    }
    return "kitty:\((targetId as NSString).lastPathComponent):\(number)"
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  public func discover() async throws -> [SessionSummary] {
    var found: [(socket: String, window: KittyWindow)] = []
    for socket in await configuration.sockets() {
      let reply = try? await transport.send(KittyProtocol.command("ls", payload: [:]), socket: socket, reply: true)
      guard let reply,
            let text = try? KittyProtocol.data(fromReply: reply) else { DiscoveryCoverage.incomplete(); continue }
      found += KittyProtocol.windows(text).map { (socket, $0) }
    }
    let scan = await scanner.scan(roots: found.map(\.window.pid))
    let now = Date()
    var summaries: [SessionSummary] = []
    var fresh: [String: Record] = [:]
    for ((socket, window), match) in zip(found, scan.matches) {
      let rawID = "\(id):\((socket as NSString).lastPathComponent):\(window.id)"
      let previous = records[rawID]
      let carried = previous?.window.pid == window.pid && TerminalScanContinuity.shouldCarry(
        isComplete: scan.table.isComplete, previousHadAgent: previous?.agent != nil,
        degradedSince: previous?.degradedSince, now: now
      )
      let agent = carried ? previous?.agent : match.agent
      if agent == nil, !configuration.includeShellSessions {
        continue
      }
      let enrichment = carried ? previous?.enrichment : scan.enrichment(match)
      let record = Record(
        socket: socket, window: window, agent: agent, match: carried ? nil : match, enrichment: enrichment,
        degradedSince: carried ? (previous?.degradedSince ?? now) : nil
      )
      fresh[rawID] = record
      var summary = TerminalSummary(
        id: rawID, source: id, agent: agent, enrichment: record.enrichment,
        cwd: scan.cwd(match) ?? record.enrichment?.cwd ?? window.cwd, paneTitle: window.title,
        placeholder: "window \(window.id)"
      )
      if carried {
        summary.capabilities.subtract([.sendText, .sendKeys, .answerPermission])
      }
      let plain = summary.needsScreen ? try? await screenText(record, ansi: false) : nil
      await summaries.append(summary.make(worktrees: worktrees, screen: plain))
    }
    records = fresh
    return summaries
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

  /// `get-text` with `extent: screen` and ANSI styles, capped.
  public func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let record = try await record(for: sessionID)
    let text = try await screenText(record, ansi: true)
    return ScreenSnapshot(
      sessionId: sessionID,
      columns: record.window.columns,
      rows: record.window.lines,
      vt: TerminalText.screen(Data(text.utf8)),
      capturedAt: Date()
    )
  }

  func screenText(_ record: Record, ansi: Bool) async throws -> String {
    let payload: [String: Any] = ["match": "id:\(record.window.id)", "extent": "screen", "ansi": ansi]
    let reply = try await transport.send(
      KittyProtocol.command("get-text", payload: payload), socket: record.socket, reply: true
    )
    guard let text = try KittyProtocol.data(fromReply: reply) else { throw KittyError.malformedReply }
    return text
  }

  public func send(text: String, sessionID: String) async throws {
    let record = try await record(for: sessionID)
    guard try await pasteText(text, record) else { return }
    try await Task.sleep(for: configuration.enterDelay)
    try await sendKey("enter", record)
  }

  public func paste(text: String, sessionID: String) async throws {
    _ = try await pasteText(text, record(for: sessionID))
  }

  public func send(key: TerminalKey, sessionID: String) async throws {
    try await sendKey(KittyProtocol.keyName(key), record(for: sessionID))
  }

  public func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  /// `send-text` with base64 data and `bracketed_paste: auto`. kitty never answers `send-text`.
  private func pasteText(_ text: String, _ record: Record) async throws -> Bool {
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty else { return false }
    for chunk in KittyProtocol.chunks(clean) {
      let payload: [String: Any] = [
        "match": "id:\(record.window.id)", "data": "base64:" + Data(chunk.utf8).base64EncodedString(),
        "bracketed_paste": "auto",
      ]
      try await TerminalInputCheck.verify()
      _ = try await transport.send(
        KittyProtocol.command("send-text", payload: payload, reply: false), socket: record.socket, reply: false
      )
    }
    return true
  }

  private func sendKey(_ name: String, _ record: Record) async throws {
    let payload: [String: Any] = ["match": "id:\(record.window.id)", "keys": [name]]
    try await TerminalInputCheck.verify()
    let reply = try await transport.send(
      KittyProtocol.command("send-key", payload: payload), socket: record.socket, reply: true
    )
    _ = try KittyProtocol.data(fromReply: reply)
  }
}

public extension KittySource {
  /// Each window's shell and everything under it (TAM-137). The kitty app serves every window, so none counts it.
  func processRoots() async -> [String: [Int32]] {
    records.mapValues { [$0.window.pid] }
  }
}
