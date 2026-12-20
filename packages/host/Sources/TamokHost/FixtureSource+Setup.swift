import Foundation
import TamokProtocol

public extension FixtureSource {
  /// The fixture host itself stands in for the docs session's backend. Other scripted sessions have no process.
  func processRoots() async -> [String: [Int32]] {
    sessions["docs"] == nil ? [:] : ["docs": [ProcessInfo.processInfo.processIdentifier]]
  }

  enum RecordedWrite: Equatable, Sendable {
    case text(sessionID: String, text: String)
    case key(sessionID: String, key: TerminalKey)
    /// Pasted without Enter (keys sheet → Paste).
    case paste(sessionID: String, text: String)
    case answer(sessionID: String, permissionID: String, decision: PermissionDecision)
    /// Live typing (TAM-133): backspaces and typed text in the input line, and Enter only for Send.
    case liveDraft(sessionID: String, deleteCount: Int, text: String, enter: Bool)
  }

  /// How the fake agent reacts to Esc or Ctrl-C while working, so tests can check that interrupt-and-send
  /// waits for the agent to stop.
  enum InterruptBehaviour: Equatable, Sendable {
    /// Stops at once (the default).
    case immediate
    /// Stops and opens a dialog immediately after the interrupt key reaches the terminal.
    case showDialog(String)
    /// Keeps working for this long, then stops.
    case after(Duration)
    /// Never stops (an agent that ignores Esc).
    case never
  }

  static let allCapabilities: SessionCapabilities = [
    .readScreen, .readTranscript, .sendText, .sendKeys, .answerPermission,
  ]

  internal static func offer(for session: SessionSummary) -> UUID? {
    AgentKind(rawValue: session.agent) != nil && session.broadcastState != nil ? UUID() : nil
  }

  /// Sets one subagent's transcript (test helper); the session lists its subagents itself.
  func setSubagentTranscript(_ entries: [TranscriptEntry], sessionID: String, subagentID: String) {
    subagentTranscripts[sessionID, default: [:]][subagentID] = entries
  }

  /// Seeds the main demo source: working, needs-you (permission) and idle sessions.
  func seedDemo(now: Date = Date()) {
    seed([
      FixtureDemo.auth(source: id, now: now),
      FixtureDemo.tests(source: id, now: now),
      FixtureDemo.docs(source: id, now: now),
    ])
    subagentTranscripts["auth"] = FixtureDemo.subagentTranscripts(now: now)
  }

  /// The demo world: two sources, four sessions in different states, one pending permission.
  static func demoSources(replyDelay: Duration? = .milliseconds(1500), now: Date = Date()) async
    -> [FixtureSource]
  {
    let main = FixtureSource(id: "fixture", replyDelay: replyDelay)
    await main.seedDemo(now: now)
    let second = FixtureSource(id: "fixture-herdr", replyDelay: replyDelay)
    await second.seed([FixtureDemo.deploy(source: second.id, now: now), FixtureDemo.pick(source: second.id, now: now)])
    return [main, second]
  }
}

public extension FixtureSource {
  func approvalEvidence(permissionID: String, sessionID: String) async throws -> Data {
    guard sessions[sessionID]?.pendingPermission?.id == permissionID,
          let detail = screens[sessionID].flatMap(ScreenDialog.parse)?.completeDetail
    else { throw SourceError.stalePrompt }
    return Data(detail.utf8)
  }
}

extension FixtureSource {
  func applyModelCommand(_ text: String, session: inout SessionSummary) -> Bool {
    switch session.agent {
    case "codex": applyCodexModelCommand(text, session: &session)
    case "claude": applyClaudeModelCommand(text, session: &session)
    case "gemini": applyGeminiModelCommand(text, session: &session)
    default: false
    }
  }

  private func applyCodexModelCommand(_ text: String, session: inout SessionSummary) -> Bool {
    guard text.hasPrefix("/model ") else { return false }
    let argument = String(text.dropFirst(7))
    var observed = session.model ?? SessionModel()
    if argument.hasPrefix("--reasoning=") {
      observed.effort = String(argument.dropFirst(12))
    } else {
      observed.name = argument
      observed.effort = "medium"
    }
    recordModelUpdate(
      observed,
      session: &session,
      notice:
      "Model changed to \(observed.name ?? "unknown") \(observed.effort ?? "default") for this session only"
    )
    return true
  }

  private func applyClaudeModelCommand(_ text: String, session: inout SessionSummary) -> Bool {
    var observed = session.model ?? SessionModel()
    if text.hasPrefix("/model ") {
      let argument = String(text.dropFirst(7))
      observed.name = argument
      recordModelUpdate(observed, session: &session, notice: "Set model to \(argument)")
      return true
    }
    if text.hasPrefix("/effort ") {
      let argument = String(text.dropFirst(8))
      observed.effort = argument
      recordModelUpdate(observed, session: &session, notice: "Set effort level to \(argument)")
      return true
    }
    return false
  }

  private func applyGeminiModelCommand(_ text: String, session: inout SessionSummary) -> Bool {
    var observed = session.model ?? SessionModel()
    if text.hasPrefix("/model ") {
      let argument = String(text.dropFirst(7))
      let split = GeminiParsers.splitModelSlug(argument)
      observed.name = split.name
      if let effort = split.effort {
        observed.effort = effort
      }
      recordModelUpdate(observed, session: &session, notice: "Model set to \(argument)")
      return true
    }
    if text.hasPrefix("/effort ") {
      let argument = String(text.dropFirst(8))
      observed.effort = argument
      recordModelUpdate(observed, session: &session, notice: "Effort set to \(argument)")
      return true
    }
    return false
  }

  private func recordModelUpdate(_ model: SessionModel, session: inout SessionSummary, notice: String) {
    var observed = model
    observed.observedAt = Date()
    session.model = observed
    session.updatedAt = Date()
    append(.system, notice, to: session.id)
  }
}
