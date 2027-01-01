import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Reading the agent's input line from real screens before a `/model` or `/effort` command.
struct ModelInputLineTests {
  @Test(arguments: [
    "claude-idle", "claude-input-hint", "claude-input-hint-tmux", "claude-input-named",
    "claude-input-background-shell", "codex-input-hint", "codex-input-hint-working",
  ])
  func realEmptyInputLinesAreEmpty(_ name: String) throws {
    #expect(try read(name) == .empty)
  }

  @Test(arguments: [
    "claude-input-named-draft", "claude-input-wrapped", "claude-input-blank-first", "claude-input-newlines",
    "claude-input-pasted", "codex-input-draft", "codex-input-blank-first", "codex-input-newlines",
    "codex-input-pasted",
  ])
  func realDraftsAreText(_ name: String) throws {
    #expect(try read(name) == .text)
  }

  /// Claude Code 2.1.358 accepts `/model` mid-turn, but Tamok switches only between turns: the live status line above
  /// the composer, or `esc to interrupt` in its footer, marks a running turn. Background shells alone do not.
  @Test(arguments: ["claude-working", "claude-working-background-shell"])
  func aRunningClaudeTurnIsWorking(_ name: String) throws {
    #expect(try read(name) == .working)
    let screen = try Fixture.text("real/screens/\(name).txt")
    #expect(throws: WireError.self) { try ModelInputLine.requireEmpty(screen, agent: "claude", sentInput: false) }
  }

  @Test func onlyTheInterruptHintInTheFooterMarksATurn() {
    let rule = String(repeating: "─", count: 60)
    #expect(ModelInputLine
      .read("\(rule)\n❯ \n\(rule)\n  auto mode on · esc to interrupt\n", agent: "claude") == .working)
    #expect(ModelInputLine
      .read("\(rule)\n❯ \n\(rule)\n  auto mode on · 2 shells · ↓ to manage\n", agent: "claude") == .empty)
    #expect(ModelInputLine.read(
      "✻ Churned for 2m 36s · done 3:11 PM · 2 shells still running\n\(rule)\n❯ \n\(rule)\n", agent: "claude"
    ) == .empty)
    #expect(ModelInputLine.read("✶ Tinkering… (1s · thinking)\n\n\(rule)\n❯ \n\(rule)\n", agent: "claude") == .working)
  }

  /// Every spinner glyph and status form counts; a finished reply that ends in "…" does not.
  @Test(arguments: [
    ("* Thinking… (esc to interrupt)", ModelInputLine.working), ("✺ Pondering…", .working),
    ("✹ Crafting… (3s · ↓ 12 tokens)", .working), ("⏺ Tests keep running in the background…", .empty),
    ("• Still compiling…", .empty),
  ])
  func statusLinesAboveTheComposer(_ line: String, _ expected: ModelInputLine) {
    let rule = String(repeating: "─", count: 60)
    #expect(ModelInputLine.read("\(line)\n\n\(rule)\n❯ \n\(rule)\n", agent: "claude") == expected)
  }

  /// A layout Tamok cannot read does not change by waiting; only a drawn turn is "not yet".
  @Test func onlyARunningTurnIsTransient() throws {
    #expect(try ModelInputLine.isTransient(Fixture.text("real/screens/claude-working.txt"), agent: "claude"))
    #expect(!ModelInputLine.isTransient("no composer here", agent: "claude"))
    #expect(try !ModelInputLine.isTransient(Fixture.text("real/screens/claude-input-named-draft.txt"), agent: "claude"))
  }

  @Test func oneStrayCharacterIsText() throws {
    let idle = try Fixture.text("real/screens/claude-idle.txt")
    #expect(ModelInputLine.read(idle.replacing("\n❯\n", with: "\n❯ 2\n"), agent: "claude") == .text)
    #expect(ModelInputLine.read(idle.replacing("\n❯\n", with: "\n❯ first\n  second\n"), agent: "claude") == .text)
  }

  /// `claude -n <name>` draws the name inside the top rule. The bottom rule stays plain.
  @Test func aSessionNameInTheTopRuleIsAccepted() {
    let rule = String(repeating: "─", count: 60)
    let named = rule + " My session name ─"
    #expect(ModelInputLine.read("\(named)\n❯ \n\(rule)\n", agent: "claude") == .empty)
    #expect(ModelInputLine.read("\(named)\n❯ 2\n\(rule)\n", agent: "claude") == .text)
    #expect(ModelInputLine.read("\(rule)\n❯ \n\(named)\n", agent: "claude") == .unknown)
  }

  @Test func ruleLinesInsideADraftDoNotHideIt() {
    let rule = String(repeating: "─", count: 60)
    #expect(ModelInputLine.read("\(rule)\n❯ x\n  \(rule)\n  ❯\n\(rule)\n", agent: "claude") == .text)
    #expect(ModelInputLine.read("\(rule)\n❯ x\n  \(rule)\n\n\(rule)\n", agent: "claude") == .text)
  }

  /// Only faint text is a hint. A colour argument of 2 is not SGR 2, and faint ends at 0 or 22.
  @Test(arguments: [
    ("\u{1B}[2mhint", ModelInputLine.empty), ("\u{1B}[0;2mhint", .empty), ("\u{1B}[38;5;244;2mhint", .empty),
    ("\u{1B}[38;5;2mdraft", .text), ("\u{1B}[38;2;2;2;2mdraft", .text),
    ("\u{1B}[48;5;2mdraft", .text), ("\u{1B}[2m\u{1B}[mdraft", .text), ("\u{1B}[2m\u{1B}[22mdraft", .text),
    ("\u{1B}[2mhint\u{1B}[0m draft", .text), ("draft \u{1B}[2mhint", .text), ("\u{1B}[3C2", .text),
    ("\u{1B}]8;;https://example.com\u{1B}\\2", .text), ("\u{1B}(B2", .text),
  ])
  func onlyFaintTextIsAHint(_ content: String, _ expected: ModelInputLine) {
    let rule = String(repeating: "─", count: 60)
    #expect(ModelInputLine.read("\(rule)\r\n❯ \(content)\r\n\u{1B}[0m\(rule)\r\n", agent: "claude") == expected)
  }

  @Test func unfamiliarLayoutsAreUnknown() throws {
    let rule = String(repeating: "─", count: 60)
    #expect(try read("claude-input-shell-mode") == .unknown)
    let hidden = "\(rule)\n❯ old\noutput\n\(rule)"
    for screen in ["", "❯ ", "❯ \n\(rule)", "\(rule)\n❯ ", "\(rule)\n> \n\(rule)", "\u{1B}[", hidden] {
      #expect(ModelInputLine.read(screen, agent: "claude") == .unknown, "\(screen)")
    }
    for screen in ["", "  footer", "\u{1B}[1m› \u{1B}[0mearlier message\n• Reply"] {
      #expect(ModelInputLine.read(screen, agent: "codex") == .unknown, "\(screen)")
    }
    let full = String(repeating: "\n", count: WireLimits.maxScreenBytes)
    #expect(try ModelInputLine.read(full + Fixture.text("real/screens/claude-idle.txt"), agent: "claude") == .unknown)
  }

  /// cmux returns plain text, where Codex's hint looks the same as a draft.
  @Test func codexWithoutStylesIsUnknown() throws {
    let plain = try TerminalInputCheck.stripCSI(Fixture.text("real/screens/codex-input-hint.txt"))
    #expect(plain.contains("› Ask Codex to do anything"))
    #expect(ModelInputLine.read(plain, agent: "codex") == .unknown)
  }

  @Test func onlyAnEmptyInputLineIsAccepted() throws {
    let hint = try Fixture.text("real/screens/codex-input-hint.txt")
    try ModelInputLine.requireEmpty(hint, agent: "codex", sentInput: false)
    for screen in [nil, ""] {
      let error = #expect(throws: WireError.self) {
        try ModelInputLine.requireEmpty(screen, agent: "claude", sentInput: false)
      }
      #expect(error?.message.hasPrefix("Tamok could not confirm") == true)
      #expect(error?.noSessionInput == true)
    }
    // Their layouts are not verified, so their switches work as before.
    try ModelInputLine.requireEmpty(nil, agent: "gemini", sentInput: false)
    try ModelInputLine.requireEmpty(nil, agent: "opencode", sentInput: false)
  }

  private func read(_ name: String) throws -> ModelInputLine {
    let agent = name.hasPrefix("codex") ? "codex" : "claude"
    return try ModelInputLine.read(Fixture.text("real/screens/\(name).txt"), agent: agent)
  }
}

/// The same check through a paired device's `setModel`.
@Suite(.timeLimit(.minutes(1)))
struct ModelInputLineWriteTests {
  private static let draftMessage = "The terminal's input line has text in it. Clear it, then switch again."

  @Test(arguments: [("auth", "claude"), ("docs", "codex")], [ModelChange.Field.model, .effort])
  func aDraftRefusesTheSwitchAndIsKept(_ session: (id: String, agent: String), field: ModelChange.Field) async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    try await host.fixture.setState(.idle, preview: nil, sessionID: session.id)
    #expect(try await host.fixture.discover().first { $0.id == session.id }?.agent == session.agent)
    let client = try await connected(host)
    defer { client.close() }
    let change = ModelChange(field: field, value: field == .effort ? "low" : "opus")

    await host.fixture.typeOnMac("2", sessionID: session.id)
    let error = try await send(change, to: session.id, as: "draft", client)
    #expect(error == WireError(code: .refused, message: Self.draftMessage, noSessionInput: true))
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await host.fixture.inputLine(sessionID: session.id) == "2")
    #expect(await host.runtime.registry.session("fixture:\(session.id)")?.model?.pendingChange == nil)
    #expect(await host.runtime.audit.outcomes().map(\.result) == ["refused"])

    // Nothing stays pending, so the switch works once the line is clear.
    await host.fixture.clearInputLine(sessionID: session.id)
    #expect(try await send(change, to: session.id, as: "clear", client) == nil)
    #expect(await host.fixture.recordedWrites.count == 1)
  }

  @Test func anUnfamiliarScreenRefusesTheSwitch() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    try await host.fixture.setState(.idle, preview: nil, sessionID: "auth")
    await host.fixture.showScreen("some other layout", sessionID: "auth")
    let client = try await connected(host)
    defer { client.close() }
    let error = try await send(ModelChange(field: .model, value: "opus"), to: "auth", as: "unknown", client)
    #expect(error?.code == .refused)
    #expect(error?.message.hasPrefix("Tamok could not confirm that the input line is empty.") == true)
    #expect(error?.noSessionInput == true)
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  /// A terminal without a readable screen cannot show that its input line is empty.
  @Test func aSessionWithoutAReadableScreenRefusesTheSwitch() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    var session = try #require(try await host.fixture.discover().first { $0.id == "auth" })
    session.state = .idle
    session.capabilities.remove(.readScreen)
    await host.fixture.add(session)
    await host.runtime.registry.refreshSource(of: "fixture:auth")
    let client = try await connected(host)
    defer { client.close() }
    let error = try await send(ModelChange(field: .model, value: "opus"), to: "auth", as: "blind", client)
    #expect(error?.noSessionInput == true)
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  @Test func aDraftStopsInterruptAndSwitchBeforeEscape() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    try await host.fixture.setState(.working, preview: nil, sessionID: "docs")
    await host.fixture.typeOnMac("2", sessionID: "docs")
    let client = try await connected(host)
    defer { client.close() }
    let change = ModelChange(field: .model, value: "gpt-6-sol", interrupt: true)
    let error = try await send(change, to: "docs", as: "interrupt", client)
    #expect(error == WireError(code: .refused, message: Self.draftMessage, noSessionInput: true))
    #expect(await host.fixture.recordedWrites.isEmpty, "the turn keeps running")
  }

  /// The Esc was sent, so the refusal must not claim that the session got no input.
  @Test func aDraftThatAppearsAfterEscapeStillRefusesTheCommand() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    try await host.fixture.setState(.working, preview: nil, sessionID: "docs")
    try await host.fixture.setInterruptBehaviour(.showDialog(Fixture.text("real/screens/codex-input-draft.txt")))
    let client = try await connected(host)
    defer { client.close() }
    let change = ModelChange(field: .model, value: "gpt-6-sol", interrupt: true)
    let error = try await send(change, to: "docs", as: "late", client)
    #expect(error == WireError(code: .refused, message: Self.draftMessage, noSessionInput: false))
    #expect(await host.fixture.recordedWrites == [.key(sessionID: "docs", key: .escape)])
  }

  private func send(
    _ change: ModelChange, to id: String, as requestId: String, _ client: WSClient
  ) async throws -> WireError? {
    try await client.send(.setModel(requestId: requestId, sessionId: "fixture:\(id)", change: change))
    return try await client.receive { $0.writeResult(requestId) }
  }

  private func connected(_ host: TestHost) async throws -> WSClient {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    return client
  }
}

/// What can change while the host reads the screen.
@Suite(.timeLimit(.minutes(1)))
struct ModelInputLineRaceTests {
  /// `screen` can join a read that started before the user typed; the check must not use that frame.
  @Test func anEarlierFrameDoesNotHideADraft() async throws {
    let source = RacingScreenSource(state: .idle)
    let error = try await switchModel(on: source, interrupt: false)
    #expect(error?.message == "The terminal's input line has text in it. Clear it, then switch again.")
    #expect(await source.writes.isEmpty)
  }

  @Test func aPromptThatOpensDuringTheReadGetsNoEscape() async throws {
    let source = RacingScreenSource(state: .working, afterRead: .needsYou(reason: .permission))
    let error = try await switchModel(on: source, interrupt: true)
    #expect(error?.code == .refused)
    #expect(await source.writes.isEmpty)
  }

  private func switchModel(on source: RacingScreenSource, interrupt: Bool) async throws -> WireError? {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.runtime.registry.add(source)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    let change = ModelChange(field: .model, value: "gpt-6-sol", interrupt: interrupt)
    try await client.send(.setModel(requestId: "race", sessionId: "race:docs", change: change))
    return try await client.receive { $0.writeResult("race") }
  }
}

/// A Codex session whose shared `screen` still shows the empty line. With `afterRead`, a fresh read shows it too, and
/// the session moves to that state while it runs; otherwise a fresh read shows a draft.
private actor RacingScreenSource: SessionSource {
  nonisolated let id = "race"
  private var session = FixtureDemo.docs(source: "race", now: Date()).session
  private let afterRead: SessionState?
  var writes: [String] = []

  init(state: SessionState, afterRead: SessionState? = nil) {
    session.state = state
    self.afterRead = afterRead
  }

  func discover() async throws -> [SessionSummary] {
    [session]
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }

  func transcript(sessionID _: String, limit _: Int) async throws -> [TranscriptEntry] {
    []
  }

  func screen(sessionID: String) async throws -> ScreenSnapshot? {
    try snapshot("codex-input-hint", sessionID)
  }

  func freshScreen(sessionID: String) async throws -> ScreenSnapshot? {
    guard let afterRead else { return try snapshot("codex-input-draft", sessionID) }
    session.state = afterRead
    return try snapshot("codex-input-hint", sessionID)
  }

  private func snapshot(_ name: String, _ sessionID: String) throws -> ScreenSnapshot {
    try ScreenSnapshot(
      sessionId: sessionID, columns: 120, rows: 40,
      vt: Fixture.text("real/screens/\(name).txt"), capturedAt: Date()
    )
  }

  func send(text: String, sessionID _: String) async throws {
    writes.append(text)
  }

  func send(key: TerminalKey, sessionID _: String) async throws {
    writes.append(key.rawValue)
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}
