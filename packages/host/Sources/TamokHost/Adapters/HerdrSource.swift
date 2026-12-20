import Foundation
import TamokProtocol

/// A herdr pane as `pane.list`/`agent.list` report it.
public struct HerdrPane: Equatable, Sendable {
  public var paneId: String
  public var agent: String?
  /// `idle`, `working`, `blocked`, `done` or `unknown`.
  public var agentStatus: String
  public var cwd: String?
  public var foregroundCwd: String?
  public var title: String?
  public var label: String?
  public var terminalTitle: String?
  public var sessionAgent: String?
  public var sessionKind: String?
  public var sessionValue: String?
  /// From `agent.list`: true when an official integration reports state (no screen detection).
  public var screenDetectionSkipped: Bool

  public var state: SessionState {
    HerdrParsers.state(agentStatus)
  }
}

public enum HerdrParsers {
  /// `blocked` means herdr recognised an approval or question UI.
  public static func state(_ status: String) -> SessionState {
    switch status {
    case "idle": .idle
    case "working": .working
    case "blocked": .needsYou(reason: .permission)
    case "done": .done
    default: .unknown
    }
  }

  /// The `result` object of a response, or the server's error code.
  static func result(_ data: Data) throws -> [String: Any] {
    guard let object = JSONLines.object(data) else { throw HerdrError.malformedResponse }
    if let error = object["error"] as? [String: Any] {
      throw HerdrError.server(code: (error["code"] as? String ?? "error").oneLine(limit: 64))
    }
    guard let result = object["result"] as? [String: Any] else { throw HerdrError.malformedResponse }
    return result
  }

  /// `pane.list` (`result.panes`) or `agent.list` (`result.agents`).
  public static func panes(_ data: Data) throws -> [HerdrPane] {
    let result = try result(data)
    guard let items = (result["panes"] ?? result["agents"]) as? [[String: Any]] else {
      throw HerdrError.malformedResponse
    }
    return DiscoveryCoverage.parsed(items, using: pane)
  }

  static func pane(_ item: [String: Any]) -> HerdrPane? {
    guard let paneId = item["pane_id"] as? String, let status = item["agent_status"] as? String else { return nil }
    let session = item["agent_session"] as? [String: Any]
    let agent = item["agent"] as? String
    let identityAgent = session?["agent"] as? String
    let matches = agent?.lowercased() != "pi" || identityAgent?.lowercased() == "pi"
    func text(_ key: String) -> String? {
      (item[key] as? String).map { $0.oneLine(limit: WireLimits.maxPreviewCharacters) }
    }
    return HerdrPane(
      paneId: paneId,
      agent: agent,
      agentStatus: status,
      cwd: item["cwd"] as? String,
      foregroundCwd: item["foreground_cwd"] as? String,
      title: text("title"),
      label: text("label"),
      terminalTitle: text("terminal_title_stripped") ?? text("terminal_title"),
      sessionAgent: identityAgent,
      sessionKind: session?["kind"] as? String,
      sessionValue: matches ? session?["value"] as? String : nil,
      screenDetectionSkipped: item["screen_detection_skipped"] as? Bool ?? false
    )
  }

  /// `pane.read` → `result.read.text`.
  public static func readText(_ data: Data) throws -> String {
    guard let read = try result(data)["read"] as? [String: Any], let text = read["text"] as? String else {
      throw HerdrError.malformedResponse
    }
    return text
  }

  // herdr key-combo names for whitelisted keys. An exhaustive switch, so a new `TerminalKey` cannot ship
  // without a name.
  // swiftlint:disable:next cyclomatic_complexity
  public static func keyName(_ key: TerminalKey) -> String {
    switch key {
    case .enter: "enter"
    case .escape: "esc"
    case .tab: "tab"
    case .shiftTab: "shift+tab"
    case .up: "up"
    case .down: "down"
    case .left: "left"
    case .right: "right"
    case .ctrlC: "ctrl+c"
    case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .yes, .no: key.rawValue
    // Verified in herdr 0.9.5 `parse_key_combo` (docs/versions/2026-11-28-herdr-keys-and-paste.md).
    case .backspace: "backspace"
    case .ctrlA, .ctrlB, .ctrlD, .ctrlE, .ctrlF, .ctrlG, .ctrlH, .ctrlI, .ctrlJ, .ctrlK, .ctrlL, .ctrlM, .ctrlN,
         .ctrlO, .ctrlP, .ctrlQ, .ctrlR, .ctrlS, .ctrlT, .ctrlU, .ctrlV, .ctrlW, .ctrlX, .ctrlY, .ctrlZ:
      "ctrl+" + String(key.controlLetter ?? "c")
    }
  }
}

/// herdr panes and the agents in them (herdr detects claude, codex and others itself). Writes use
/// `agent.prompt` for agent panes (herdr adds bracketed paste and Enter, and refuses while a dialog is
/// open) and `pane.send_text` + `pane.send_keys` for plain panes.
public actor HerdrSource: SessionSource {
  public nonisolated let id = "herdr"
  private let transport: any HerdrTransport
  let claude: ClaudeCodeEnricher?
  let codex: CodexEnricher?
  let gemini: GeminiEnricher?
  private let worktrees: WorktreeResolver?
  private let enterDelay: Duration
  private let changeSignal = ChangeSignal()
  private var panes: [String: HerdrPane] = [:]
  private var reportTimes: [String: Date] = [:]
  private var counter = 0

  public init(
    transport: any HerdrTransport = HerdrSocketTransport(),
    claude: ClaudeCodeEnricher? = nil,
    codex: CodexEnricher? = nil,
    gemini: GeminiEnricher? = nil,
    worktrees: WorktreeResolver? = nil,
    enterDelay: Duration = .milliseconds(150)
  ) {
    self.transport = transport
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.worktrees = worktrees
    self.enterDelay = enterDelay
  }

  public func startTargets(path _: String) async throws -> [StartTarget] {
    transport.isAvailable() ? [StartTarget(id: "herdr", sourceId: id, title: "herdr")] : []
  }

  public func start(_ launch: AgentLaunch, targetId: String) async throws -> String {
    try await TerminalStart.requireTarget(targetId, in: startTargets(path: launch.cwd))
    let prepared = try ShellStartLauncher(launch: launch)
    do {
      let result = try await HerdrParsers.result(call("workspace.create", ["cwd": launch.cwd, "focus": false]))
      guard let pane = (result["root_pane"] as? [String: Any])?["pane_id"] as? String,
            !pane.isEmpty, pane.count < 128 else { throw HerdrError.malformedResponse }
      // This pane was created by this tap. No existing session is ever an input target.
      try await check(call("pane.send_text", ["pane_id": pane, "text": prepared.command]))
      try await Task.sleep(for: enterDelay)
      try await check(call("pane.send_keys", ["pane_id": pane, "keys": ["enter"]]))
      return "herdr:\(pane)"
    } catch {
      prepared.cleanup()
      throw error
    }
  }

  public func createStartWorktree(repo: RepoEntry, branch: String) async throws -> String {
    try await StartWorktrees(runner: ProcessCommandRunner()).validate(repo: repo, branch: branch)
    let result = try await HerdrParsers.result(call("worktree.create", [
      "cwd": repo.id, "branch": branch, "focus": false, "trust_repository": false,
    ]))
    guard let path = (result["worktree"] as? [String: Any])?["path"] as? String, path.hasPrefix("/") else {
      throw SourceError.commandFailed("herdr returned no worktree path")
    }
    return path
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  func call(_ method: String, _ params: [String: Any] = [:]) async throws -> Data {
    counter += 1
    let body: [String: Any] = ["id": "tamok-\(counter)", "method": method, "params": params]
    let line = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    return try await transport.request(line)
  }

  public func discover() async throws -> [SessionSummary] {
    guard transport.isAvailable() else {
      DiscoveryCoverage.incomplete()
      panes = [:]
      reportTimes = [:]
      return []
    }
    var list: [HerdrPane]
    do {
      list = try await HerdrParsers.panes(call("pane.list"))
    } catch HerdrError.unavailable {
      DiscoveryCoverage.incomplete()
      // A stale socket file with no server behind it: no herdr sessions.
      panes = [:]
      reportTimes = [:]
      return []
    }
    if let agents = try? await HerdrParsers.panes(try call("agent.list")) {
      let skipped = Set(agents.filter(\.screenDetectionSkipped).map(\.paneId))
      for index in list.indices where skipped.contains(list[index].paneId) {
        list[index].screenDetectionSkipped = true
      }
    }
    let observed = Date()
    reportTimes = Dictionary(list.map { pane in
      let old = panes[pane.paneId]
      let same = old?.agentStatus == pane.agentStatus && old?.sessionValue == pane.sessionValue
        && old?.screenDetectionSkipped == pane.screenDetectionSkipped
      return (pane.paneId, same ? reportTimes[pane.paneId] ?? observed : observed)
    }) { first, _ in first }
    panes = Dictionary(list.map { ($0.paneId, $0) }) { first, _ in first }
    let claudeStates = await claudeStates(for: list)
    var result: [SessionSummary] = []
    for pane in list {
      await result.append(summary(pane, claude: pane.sessionValue.flatMap { claudeStates[$0] }))
    }
    return result
  }

  /// Claude's own status (state file / `claude agents --json`) by session id, for Claude panes whose
  /// status herdr only guesses from the screen. Official signals win over scraping (docs/CLAUDE.md).
  private func claudeStates(for list: [HerdrPane]) async -> [String: ClaudeLiveSession] {
    guard let claude, list.contains(where: { !$0.screenDetectionSkipped && transcriptAgent($0) == .claude })
    else { return [:] }
    let live = await claude.liveSessions().values
    return Dictionary(live.map { ($0.sessionId, $0) }) { first, _ in first }
  }

  private func summary(_ pane: HerdrPane, claude live: ClaudeLiveSession?) async -> SessionSummary {
    let cwd = pane.foregroundCwd ?? pane.cwd
    let resolution = if let cwd, let worktrees {
      await worktrees.resolve(cwd: cwd)
    } else {
      WorktreeResolver.Resolution()
    }
    var capabilities: SessionCapabilities = [.readScreen, .sendText, .sendKeys]
    if transcriptAgent(pane) != nil {
      capabilities.insert(.readTranscript)
    }
    let title = pane.label ?? pane.title ?? pane.terminalTitle ?? cwd.map { ($0 as NSString).lastPathComponent }
    let agent = transcriptAgent(pane)
    var tail: CodexEnricher.RolloutTail?
    if agent == .codex, let value = pane.sessionValue {
      tail = await codex?.tailSummary(threadID: value)
    }
    let activity = await paneActivity(pane, agent: agent, cwd: cwd, codexTail: tail)
    var updatedAt = reportTimes[pane.paneId] ?? Date()
    var state: SessionState = pane.agent == nil ? .idle : pane.state
    var statusSource: StatusSource = pane.screenDetectionSkipped ? .programStatus : .heuristic
    if !pane.screenDetectionSkipped, let status = tail?.status, status.inTurn != nil, pane.agentStatus != "blocked" {
      state = status.state
      updatedAt = tail?.status.lastEventAt ?? updatedAt
      statusSource = .stateFile
    }
    if let live, !pane.screenDetectionSkipped, pane.agentStatus != "blocked", agent == .claude {
      state = live.state
      updatedAt = live.updatedAt ?? updatedAt
      statusSource = .stateFile
    }
    let subagents = await subagents(pane, cwd: cwd)
    return await SessionSummary(
      id: "\(id):\(pane.paneId)",
      title: title ?? pane.paneId,
      agent: pane.agent ?? "shell",
      agentSessionID: pane.sessionKind == "id" ? pane.sessionValue : nil,
      source: id,
      cwd: cwd,
      state: state,
      statusSource: statusSource,
      updatedAt: updatedAt,
      repoRoot: resolution.repoRoot,
      branch: resolution.branch,
      capabilities: capabilities
    ).withInboxRow(InboxRow(lastActivityAt: activity?.lastActivityAt, activityLine: activity?.activityLine))
      .withSubagents(subagents).withModel(modelInfo(pane, cwd: cwd))
  }

  func pane(for sessionID: String) async throws -> HerdrPane {
    let prefix = "\(id):"
    guard sessionID.hasPrefix(prefix) else { throw SourceError.unknownSession(sessionID) }
    let paneId = String(sessionID.dropFirst(prefix.count))
    if let pane = panes[paneId] {
      return pane
    }
    _ = try await discover()
    guard let pane = panes[paneId] else { throw SourceError.unknownSession(sessionID) }
    return pane
  }

  public func inputScreen(sessionID: String) async throws -> String? {
    let pane = try await pane(for: sessionID)
    guard pane.agentStatus != "blocked" else { throw TerminalInputCheck.unavailable }
    return try await screen(sessionID: sessionID)?.vt
  }

  public func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let pane = try await pane(for: sessionID)
    let data = try await call("pane.read", ["pane_id": pane.paneId, "source": "visible", "format": "ansi"])
    let vt = try TerminalText.screen(Data(HerdrParsers.readText(data).utf8))
    return ScreenSnapshot(sessionId: sessionID, columns: nil, rows: nil, vt: vt, capturedAt: Date())
  }

  public func send(text: String, sessionID: String) async throws {
    let pane = try await pane(for: sessionID)
    // herdr wraps the text in bracketed paste itself; the end marker inside it must go.
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty else { return }
    try await TerminalInputCheck.verify()
    if pane.agent != nil {
      try await check(call("agent.prompt", ["target": pane.paneId, "text": clean]))
    } else {
      try await check(call("pane.send_text", ["pane_id": pane.paneId, "text": clean]))
      try await Task.sleep(for: enterDelay)
      try await TerminalInputCheck.verify()
      try await check(call("pane.send_keys", ["pane_id": pane.paneId, "keys": ["enter"]]))
    }
  }

  /// Keys sheet → Paste: `pane.send_text` is literal and presses no Enter, also in agent panes.
  public func paste(text: String, sessionID: String) async throws {
    let pane = try await pane(for: sessionID)
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty else { return }
    try await TerminalInputCheck.verify()
    try await check(call("pane.send_text", ["pane_id": pane.paneId, "text": clean]))
  }

  public func send(key: TerminalKey, sessionID: String) async throws {
    let pane = try await pane(for: sessionID)
    try await TerminalInputCheck.verify()
    try await check(call("pane.send_keys", ["pane_id": pane.paneId, "keys": [HerdrParsers.keyName(key)]]))
  }

  public func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  private func check(_ data: Data) throws {
    do {
      _ = try HerdrParsers.result(data)
    } catch let HerdrError.server(code) {
      throw SourceError.commandFailed("herdr: \(code)")
    }
  }
}
