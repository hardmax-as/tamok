import Foundation
import TamokProtocol

/// An in-memory, scripted `SessionSource` for tests and `tamok-host serve --fixtures` (demo and E2E).
/// It records every write and reacts like an agent would: text becomes a user turn and the session
/// starts working, answering the permission lets the fake agent continue, Ctrl-C stops it.
public actor FixtureSource: BroadcastSource {
  public nonisolated let id: String
  private nonisolated let changeStream: AsyncStream<Void>
  nonisolated let changeContinuation: AsyncStream<Void>.Continuation
  var sessions: [String: SessionSummary] = [:]
  var transcripts: [String: [TranscriptEntry]] = [:]
  /// Subagent transcripts by session id, then subagent id (TAM-47).
  var subagentTranscripts: [String: [String: [TranscriptEntry]]] = [:]
  var writes: [RecordedWrite] = []
  /// Per write (same order as `writes`): the bytes the session's terminal would have received
  /// (`ZmxParsers.textChunks`, key bytes); empty for permission answers, which go through the hook.
  var input: [[String]] = []
  /// Each session's unsubmitted input line (TAM-133); the next message or Enter submits it in front of the text.
  var inputLines: [String: String] = [:]
  private var entryCounter = 0
  private let replyDelay: Duration?
  private var nextWriteDelay: Duration?

  func delayNextText(_ delay: Duration = .seconds(7)) {
    nextWriteDelay = delay
  }

  private var interruptBehaviour = InterruptBehaviour.immediate
  /// What `reset()` restores: the scripted sessions this source started with.
  private var world: [FixtureDemo.Item] = []
  /// Scripted plain screens of sessions whose prompt is a dialog on screen (TAM-19).
  var screens: [String: String] = [:]

  /// - Parameter replyDelay: when set, the fake agent answers each user turn after this delay and goes
  ///   idle. Tests leave it nil for deterministic state.
  public init(id: String = "fixture", sessions: [SessionSummary] = [], replyDelay: Duration? = nil) {
    self.id = id
    self.replyDelay = replyDelay
    (changeStream, changeContinuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    for var session in sessions {
      session.broadcastRevision = Self.offer(for: session)
      self.sessions[session.id] = session
    }
  }

  /// Adds or replaces a session (test helper). With `screen`, a choice dialog on it becomes the session's
  /// prompt through `ScreenDialog.parse`, as `ZmxSource` does.
  public func add(_ session: SessionSummary, transcript: [(TranscriptEntry.Role, String)] = [], screen: String? = nil) {
    var session = session
    screens[session.id] = screen
    if let screen, let dialog = ScreenDialog.parse(screen) {
      session.pendingPermission = dialog.permissionRequest(askedAt: session.updatedAt)
    }
    save(session)
    transcripts[session.id] = []
    for (role, text) in transcript {
      append(role, text, to: session.id, at: session.updatedAt)
    }
    changeContinuation.yield()
  }

  public func setInterruptBehaviour(_ behaviour: InterruptBehaviour) {
    interruptBehaviour = behaviour
  }

  public var recordedWrites: [RecordedWrite] {
    writes
  }

  public func discover() async throws -> [SessionSummary] {
    sessions.values.sorted { $0.id < $1.id }
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    changeStream
  }

  public func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard sessions[sessionID] != nil else { throw SourceError.unknownSession(sessionID) }
    return Array((transcripts[sessionID] ?? []).suffix(max(0, limit)))
  }

  public func subagentTranscript(sessionID: String, subagentID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard sessions[sessionID] != nil else { throw SourceError.unknownSession(sessionID) }
    guard let entries = subagentTranscripts[sessionID]?[subagentID]
    else { throw SourceError.unknownSession(subagentID) }
    return Array(entries.suffix(max(0, limit)))
  }

  public func terminalHistory(sessionID: String) throws -> TerminalHistory? {
    guard let session = sessions[sessionID], session.capabilities.contains(.readTerminalHistory) else {
      throw SourceError.notSupported
    }
    guard sessionID == "docs" else { return nil }
    let retained = (1 ... 91).map { "Fixture output row " + String($0) }
    let active = FixtureDemo.displayLines(session, entries: transcripts[sessionID] ?? [], styled: false)
    return TerminalHistory(text: (retained + active).joined(separator: "\n"), columns: 80)
  }

  public func screen(sessionID: String) async throws -> ScreenSnapshot? {
    guard let session = sessions[sessionID] else { throw SourceError.unknownSession(sessionID) }
    return ScreenSnapshot(
      sessionId: sessionID,
      columns: 80,
      rows: 24,
      vt: render(session),
      capturedAt: session.updatedAt
    )
  }

  public func send(text: String, sessionID: String) async throws {
    if let delay = nextWriteDelay {
      nextWriteDelay = nil
      try await Task.sleep(for: delay)
    }
    try await TerminalInputCheck.verify()
    try deliver(text, to: sessionID)
  }

  public func broadcast(_ text: String, sessionID: String, revision: UUID) throws {
    guard let session = sessions[sessionID], session.broadcastRevision == revision,
          session.broadcastState != nil, (inputLines[sessionID] ?? "").isEmpty,
          screens[sessionID].flatMap(ScreenDialog.parse) == nil else { throw BroadcastOffer.changed }
    try deliver(text, to: sessionID)
  }

  func save(_ session: SessionSummary) {
    var copy = session
    copy.queueReview = nil
    copy.broadcastRevision = Self.offer(for: session)
    sessions[session.id] = copy
  }

  private func deliver(_ text: String, to sessionID: String) throws {
    guard sessions[sessionID] != nil else { throw SourceError.unknownSession(sessionID) }
    writes.append(.text(sessionID: sessionID, text: text))
    input.append(ZmxParsers.textChunks(text))
    submit((inputLines.removeValue(forKey: sessionID) ?? "") + text, sessionID: sessionID)
  }

  /// The agent receives one user message: it becomes a user turn and the session starts working.
  func submit(_ text: String, sessionID: String) {
    guard var session = sessions[sessionID] else { return }
    append(.user, text, to: sessionID)
    if applyModelCommand(text, session: &session) {
      save(session)
      changeContinuation.yield()
      return
    }
    session.state = .working
    session.preview = WireLimits.truncate(text, to: WireLimits.maxPreviewCharacters)
    session.updatedAt = Date()
    save(session)
    changeContinuation.yield()
    scheduleReply(sessionID: sessionID, text: "Understood. Working on it.")
  }

  public func send(key: TerminalKey, sessionID: String) async throws {
    try await TerminalInputCheck.verify()
    guard var session = sessions[sessionID] else { throw SourceError.unknownSession(sessionID) }
    writes.append(.key(sessionID: sessionID, key: key))
    input.append([ZmxParsers.bytes(for: key)])
    switch key {
    case .ctrlC, .escape:
      switch interruptBehaviour {
      case let .showDialog(screen):
        screens[sessionID] = screen
        fallthrough
      case .immediate:
        session.state = .idle
        session.pendingPermission = nil
        append(.system, "Interrupted by user", to: sessionID)
      case let .after(delay):
        Task {
          try? await Task.sleep(for: delay)
          self.stop(sessionID: sessionID)
        }
      case .never:
        break
      }
    case .enter where session.state == .needsYou(reason: .input):
      session.state = .working
    default:
      break
    }
    session.updatedAt = Date()
    save(session)
    changeContinuation.yield()
  }

  public func paste(text: String, sessionID: String) async throws {
    try await TerminalInputCheck.verify()
    guard var session = sessions[sessionID] else { throw SourceError.unknownSession(sessionID) }
    writes.append(.paste(sessionID: sessionID, text: text))
    input.append(Array(ZmxParsers.textChunks(text).prefix(1)))
    session.updatedAt = Date()
    save(session)
    changeContinuation.yield()
  }

  public func closeSession(sessionID: String, force _: Bool) async throws {
    guard let session = sessions[sessionID] else { throw SourceError.unknownSession(sessionID) }
    guard session.capabilities.contains(.closeSession) else { throw SourceError.notSupported }
    sessions.removeValue(forKey: sessionID)
    transcripts.removeValue(forKey: sessionID)
    screens.removeValue(forKey: sessionID)
    changeContinuation.yield()
  }

  public func answer(permissionID: String, decision: PermissionDecision, sessionID: String) async throws {
    try await answer(permissionID: permissionID, decision: decision, sessionID: sessionID, reviewedLiveTerminal: false)
  }

  public func answer(
    permissionID: String,
    decision: PermissionDecision,
    sessionID: String,
    reviewedLiveTerminal: Bool
  ) async throws {
    guard var session = sessions[sessionID] else { throw SourceError.unknownSession(sessionID) }
    guard let pending = session.pendingPermission, pending.id == permissionID else { throw SourceError.stalePrompt }
    if pending.tool == ScreenDialog.toolName {
      try answerScreenDialog(decision, sessionID: sessionID, reviewedLiveTerminal: reviewedLiveTerminal)
      return
    }
    writes.append(.answer(sessionID: sessionID, permissionID: permissionID, decision: decision))
    input.append([])
    session.pendingPermission = nil
    session.updatedAt = Date()
    switch decision {
    case .allow, .answer, .customAnswer:
      session.state = .working
      session.preview = pending.detail
      append(.tool, pending.detail, to: sessionID, toolName: pending.tool)
      save(session)
      scheduleReply(sessionID: sessionID, text: "That worked. Continuing.")
    case let .deny(message):
      session.state = .idle
      session.preview = "Permission denied"
      append(.system, "Permission denied" + (message.map { ": \($0)" } ?? ""), to: sessionID)
      save(session)
    }
    changeContinuation.yield()
  }
}

extension FixtureSource {
  private func scheduleReply(sessionID: String, text: String) {
    guard let replyDelay else { return }
    Task {
      try? await Task.sleep(for: replyDelay)
      self.finishTurn(sessionID: sessionID, text: text)
    }
  }

  private func stop(sessionID: String) {
    guard var session = sessions[sessionID], session.state == .working else { return }
    session.state = .idle
    session.pendingPermission = nil
    session.updatedAt = Date()
    save(session)
    append(.system, "Interrupted by user", to: sessionID)
    changeContinuation.yield()
  }

  private func finishTurn(sessionID: String, text: String) {
    guard var session = sessions[sessionID], session.state == .working else { return }
    append(.assistant, text, to: sessionID)
    session.state = .idle
    session.preview = text
    session.updatedAt = Date()
    save(session)
    changeContinuation.yield()
  }

  func append(
    _ role: TranscriptEntry.Role,
    _ text: String,
    to sessionID: String,
    toolName: String? = nil,
    at time: Date = Date()
  ) {
    entryCounter += 1
    let entry = TranscriptEntry(
      id: "\(id)-\(sessionID)-\(entryCounter)",
      role: role,
      text: text,
      toolName: toolName ?? (role == .tool ? "Bash" : nil),
      timestamp: time
    )
    transcripts[sessionID, default: []].append(entry)
  }

  /// A small VT screen: clear, a colored header, the last lines of the conversation, a prompt.
  private func render(_ session: SessionSummary) -> String {
    let esc = "\u{1B}["
    if let screen = screens[session.id] {
      // A scripted screen (a dialog) is shown as it is.
      return "\(esc)2J\(esc)H" + screen.replacingOccurrences(of: "\n", with: "\r\n")
    }
    let buffer = session.id == "auth" && session.capabilities.contains(.readTerminalHistory) ? "\(esc)?1049h" : ""
    let typed = inputLines[session.id].flatMap { $0.isEmpty ? nil : ["❯ " + $0] } ?? []
    let active = FixtureDemo.displayLines(session, entries: transcripts[session.id] ?? [], styled: true) + typed
    return buffer + "\(esc)2J\(esc)H" + active.joined(separator: "\r\n")
  }
}

// MARK: - E2E controls and screen-parsed dialogs (TAM-10, TAM-19)

public extension FixtureSource {
  /// Adds scripted sessions and remembers them as the world `reset()` restores.
  func seed(_ items: [FixtureDemo.Item]) {
    world.append(contentsOf: items)
    for item in items {
      add(item.session, transcript: item.transcript, screen: item.screen)
    }
  }

  /// Back to the seeded world: the same sessions and transcripts (entry ids restart), no recorded writes.
  /// Used between E2E tests (`POST /fixtures/reset`).
  func reset() {
    nextWriteDelay = nil
    sessions = [:]
    transcripts = [:]
    writes = []
    input = []
    inputLines = [:]
    screens = [:]
    entryCounter = 0
    for item in world {
      add(item.session, transcript: item.transcript, screen: item.screen)
    }
  }

  /// Changes the fixture PR's checks without writing to the agent.
  func setCI(_ checks: PullRequestBadge.Checks, sessionID: String) throws {
    guard var session = sessions[sessionID] else { throw SourceError.unknownSession(sessionID) }
    var row = session.inboxRow ?? InboxRow()
    let checkState: PullRequestCheck.State = switch checks {
    case .passing: .passing
    case .failing: .failing
    case .pending: .pending
    case .unknown: .unknown
    }
    row.pullRequest = PullRequestBadge(
      number: 30, state: .open, checks: checks, url: "https://github.com/example/shop/pull/30",
      title: "Refactor auth middleware", failingCount: checks == .failing ? 1 : 0,
      checkRuns: [PullRequestCICheck(
        name: "swift",
        state: checkState,
        durationSeconds: checks == .pending || checks == .unknown ? nil : 120,
        url: "https://github.com/example/shop/actions/runs/1"
      )]
    )
    session.inboxRow = row
    save(session)
    changeContinuation.yield()
  }

  /// Moves a session to another state, as if the agent did it (`POST /fixtures/sessions/state`).
  func setState(_ state: SessionState, preview: String?, sessionID: String) throws {
    guard var session = sessions[sessionID] else { throw SourceError.unknownSession(sessionID) }
    session.state = state
    if let preview {
      session.preview = WireLimits.truncate(preview, to: WireLimits.maxPreviewCharacters)
    }
    session.updatedAt = Date()
    save(session)
    changeContinuation.yield()
  }

  /// Every write with the terminal bytes it delivered, in order.
  var recordedInput: [(write: RecordedWrite, terminal: [String])] {
    Array(zip(writes, input))
  }

  /// Types the chosen digit, as `ZmxSource` does for a screen-parsed dialog.
  internal func answerScreenDialog(
    _ decision: PermissionDecision,
    sessionID: String,
    reviewedLiveTerminal: Bool = false
  ) throws {
    guard case .answer = decision else { throw SourceError.notSupported }
    guard var session = sessions[sessionID], let pending = session.pendingPermission,
          let dialog = screens[sessionID].flatMap(ScreenDialog.parse),
          let key = try dialog.key(for: decision, reviewedLiveTerminal: reviewedLiveTerminal)
    else { throw SourceError.stalePrompt }
    writes.append(.answer(sessionID: sessionID, permissionID: pending.id, decision: decision))
    input.append([key])
    screens[sessionID] = nil
    session.pendingPermission = nil
    session.state = .idle
    session.preview = dialog.choices[(Int(key) ?? 1) - 1]
    session.updatedAt = Date()
    save(session)
    changeContinuation.yield()
  }
}
