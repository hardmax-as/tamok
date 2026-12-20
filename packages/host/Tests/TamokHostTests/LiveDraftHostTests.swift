import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Live typing (TAM-133) end to end against a real server and the `FixtureSource` fake agent, whose input line
/// holds what a terminal would: edits arrive without Enter, text typed on the Mac before them stays, only Send
/// submits, and nothing is typed twice, out of order, into a prompt or after revocation.
@Suite(.timeLimit(.minutes(1)))
struct LiveDraftHostTests {
  static let terminal = UUID(uuidString: "7E7E7E7E-0000-4000-8000-000000000001") ?? UUID()
  static let draftID = UUID(uuidString: "7E7E7E7E-0000-4000-8000-0000000000D1") ?? UUID()

  // MARK: Edits and Send

  @Test func editsReachTheInputLineWithoutEnterAndOnlySendSubmits() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, device) = try await connected(host)
    defer { client.close() }
    await host.fixture.typeOnMac("Also: ", sessionID: "live")

    #expect(try await edit(client, seq: 1, "Check") == nil)
    #expect(try await edit(client, seq: 2, "Check the lok") == nil)
    // A cursor move and a fix in the middle: back to the change, then the rest again.
    #expect(try await edit(client, seq: 3, "Check the lock") == nil)
    #expect(await host.fixture.inputLine(sessionID: "live") == "Also: Check the lock")
    #expect(await terminalBytes(host).allSatisfy { !$0.contains("\r") && !$0.contains("\n") })
    #expect(try await host.fixture.transcript(sessionID: "live", limit: 10).isEmpty, "nothing was submitted")

    #expect(try await submit(client, seq: 4, "Check the lock", typed: true) == nil)
    let turn = try await host.fixture.transcript(sessionID: "live", limit: 1)
    #expect(turn.map(\.text) == ["Also: Check the lock"], "the Mac's text stays in front of the draft")
    #expect(await terminalBytes(host).joined().filter { $0 == "\r" }.count == 1, "exactly one Enter")
    #expect(await host.fixture.inputLine(sessionID: "live").isEmpty)

    // Every write that reaches the terminal records its intent (synced) before the effect, as other writes do.
    let entries = await host.runtime.audit.entries()
    #expect(entries.map(\.result) == Array(repeating: [AuditEntry.requested, "ok"], count: 4).flatMap(\.self))
    let audit = await host.runtime.audit.outcomes()
    #expect(audit.map(\.kind) == [.liveDraft, .liveDraft, .liveDraft, .sendText])
    #expect(audit.map(\.result) == ["ok", "ok", "ok", "ok"])
    #expect(audit.map(\.byteCount) == [5, 8, 2, 14])
    #expect(audit.allSatisfy { $0.deviceId == device.deviceId && $0.sessionId == "fixture:live" })
    let raw = try String(contentsOf: host.runtime.audit.url, encoding: .utf8)
    #expect(!raw.contains("Check") && !raw.contains("lock"), "the audit log never holds draft text")
  }

  /// A line break on the phone keyboard is a newline in the draft: it is never typed, and Send replaces the typed
  /// part with the whole message as one paste.
  @Test func aLineBreakIsNeverTypedAndSendPastesTheWholeMessage() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    await host.fixture.typeOnMac("Mac ", sessionID: "live")

    #expect(try await edit(client, seq: 1, "First line\nSecond") == nil)
    #expect(await host.fixture.inputLine(sessionID: "live") == "Mac First line")
    #expect(try await submit(client, seq: 2, "First line\nSecond", typed: true) == nil)

    #expect(await liveWrites(host) == [
      .liveDraft(sessionID: "live", deleteCount: 0, text: "First line", enter: false),
      .liveDraft(sessionID: "live", deleteCount: 10, text: "", enter: false),
      .text(sessionID: "live", text: "First line\nSecond"),
    ])
    let turn = try await host.fixture.transcript(sessionID: "live", limit: 1)
    #expect(turn.map(\.text) == ["Mac First line\nSecond"])
  }

  @Test func aLargePasteArrivesInStepsOfAtMostTheInsertLimit() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    let text = String(repeating: "word ", count: 90)

    for seq in 1 ... 3 {
      #expect(try await edit(client, seq: UInt64(seq), text) == nil)
    }
    let inserts = await liveWrites(host).compactMap { write -> Int? in
      guard case let .liveDraft(_, _, text, _) = write else { return nil }
      return text.count
    }
    #expect(inserts == [200, 200, 50])
    #expect(await host.fixture.inputLine(sessionID: "live") == text)
  }

  /// The ordinary write limit (5 per 10 seconds) would stop typing within a word; live edits have their own.
  @Test func liveEditsDoNotUseTheWriteLimit() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    var text = ""
    for seq in 1 ... 12 {
      text += "a"
      #expect(try await edit(client, seq: UInt64(seq), text) == nil)
    }
    #expect(try await submit(client, seq: 13, text, typed: true) == nil)
    #expect(try await host.fixture.transcript(sessionID: "live", limit: 1).map(\.text) == [text])
  }

  // MARK: Ordering and reconnect

  @Test func aResentOrOlderEditTypesNothing() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }

    #expect(try await edit(client, seq: 2, "abc") == LiveDraftRefusal.unknownDraft, "a draft starts at seq 1")
    #expect(try await edit(client, seq: 1, "abc") == nil)
    #expect(try await edit(client, seq: 1, "abc") == LiveDraftRefusal.stale, "the same edit again")
    #expect(try await edit(client, seq: 3, "abcdef") == nil)
    #expect(try await edit(client, seq: 2, "ab") == LiveDraftRefusal.stale, "an older edit arriving late")
    #expect(await host.fixture.inputLine(sessionID: "live") == "abcdef")
    #expect(await liveWrites(host).count == 2)
  }

  /// The host types only the difference from what it typed, so an edit after a reconnect never repeats text,
  /// even when the phone did not hear whether the last edit landed.
  @Test func aDroppedConnectionNeitherReplaysNorDuplicates() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let first = try await connect(host, device)
    #expect(try await edit(first, seq: 1, "Hello") == nil)
    try await first.send(.liveDraft(requestId: "lost", sessionId: "fixture:live", draft: draft(seq: 2, "Hello wor")))
    first.close()
    try await eventually { await host.runtime.server.liveClients.count < 1 }

    let second = try await connect(host, device)
    defer { second.close() }
    #expect(try await edit(second, seq: 3, "Hello world") == nil)
    #expect(await host.fixture.inputLine(sessionID: "live") == "Hello world")
    #expect(try await submit(second, seq: 4, "Hello world", typed: true) == nil)
    #expect(try await host.fixture.transcript(sessionID: "live", limit: 1).map(\.text) == ["Hello world"])
  }

  /// Send for a draft the phone saw typed but the host does not know (a restarted host): pasting it again could
  /// put it in the input line twice, so the host refuses and types nothing.
  @Test func sendForATypedDraftTheHostForgotIsRefused() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }

    let refused = try await submit(client, seq: 9, "Hello", typed: true)
    #expect(refused == LiveDraftRefusal.lostTrack)
    #expect(await host.fixture.recordedWrites.isEmpty)
    // Nothing typed for it: an ordinary Send.
    #expect(try await submit(client, seq: 10, "Hello", typed: false, requestId: "send-2") == nil)
    #expect(await host.fixture.recordedWrites == [.text(sessionID: "live", text: "Hello")])
  }

  @Test func aReplacedTerminalTakesNoEditsAndSendGoesToTheNewOne() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    #expect(try await edit(client, seq: 1, "Old") == nil)
    let replacement = UUID()
    await host.fixture.replaceTerminal(sessionID: "live", instance: replacement)
    try await eventually { await host.runtime.registry.session("fixture:live")?.terminalInstance == replacement }

    #expect(try await edit(client, seq: 2, "Old text") == LiveDraftRefusal.stale)
    #expect(await host.fixture.inputLine(sessionID: "live").isEmpty)
    #expect(try await submit(client, seq: 3, "Old text", typed: true) == nil)
    #expect(await liveWrites(host).last == .text(sessionID: "live", text: "Old text"))
  }

  /// As for every other write, an intent the audit log cannot take stops the edit and Send before any input.
  @Test func anUnrecordableIntentTypesNothing() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    // A directory where the log file should be: nothing can be appended.
    try FileManager.default.createDirectory(at: host.runtime.audit.url, withIntermediateDirectories: true)
    #expect(try await edit(client, seq: 1, "Hi") == AuditLog.unavailable)
    #expect(try await submit(client, seq: 2, "Hi", typed: false) == AuditLog.unavailable)
    #expect(await liveWrites(host).isEmpty)
    #expect(await host.fixture.inputLine(sessionID: "live").isEmpty)
  }

  // MARK: Prompts

  @Test func aHeldPromptStopsEditsAndSend() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    #expect(try await edit(client, seq: 1, "Run") == nil)

    var prompted = Self.session(state: .needsYou(reason: .permission))
    prompted.pendingPermission = PermissionRequest(
      id: "perm-live", kind: .toolUse, tool: "Bash", summary: "Run tests", detail: "npm test", askedAt: Date()
    )
    await host.fixture.add(prompted)
    try await eventually { await host.runtime.registry.session("fixture:live")?.pendingPermission != nil }
    #expect(try await edit(client, seq: 2, "Run yes") == LiveDraftRefusal.waiting)
    #expect(try await submit(client, seq: 3, "Run yes", typed: true) == LiveDraftRefusal.waiting)
    #expect(await liveWrites(host).count == 1, "nothing reaches a prompt")
  }

  /// A dialog that opened since the last discovery is on the screen only. The source reads the screen right
  /// before typing and refuses; after the dialog closes the next edit types only the difference.
  @Test func aDialogOnTheScreenStopsTheEditUntilItCloses() async throws {
    let host = try await liveHost(agent: "codex")
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    #expect(try await edit(client, seq: 1, "yes") == nil)
    await host.fixture.showScreen(Self.codexApproval, sessionID: "live")

    #expect(try await edit(client, seq: 2, "yes please") == LiveDraftRefusal.waiting)
    #expect(try await submit(client, seq: 3, "yes please", typed: true) == LiveDraftRefusal.waiting)
    #expect(await host.fixture.inputLine(sessionID: "live") == "yes")

    await host.fixture.showScreen(nil, sessionID: "live")
    #expect(try await edit(client, seq: 4, "yes please") == nil)
    #expect(await liveWrites(host) == [
      .liveDraft(sessionID: "live", deleteCount: 0, text: "yes", enter: false),
      .liveDraft(sessionID: "live", deleteCount: 0, text: " please", enter: false),
    ])
  }

  @Test func statesThatCouldTakeTypedTextAsAnAnswerWait() async throws {
    for state in [SessionState.needsYou(reason: .question), .unknown] {
      let host = try await liveHost(state: state)
      defer { Task { await host.stop() } }
      let (client, _) = try await connected(host)
      defer { client.close() }
      #expect(try await edit(client, seq: 1, "y") == LiveDraftRefusal.waiting, "\(state)")
      #expect(await host.fixture.recordedWrites.isEmpty)
    }
  }

  @Test func aSessionWithoutTheCapabilityTakesNoLiveEdits() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    let draft = LiveDraft(id: Self.draftID, instance: Self.terminal, seq: 1, text: "hi")
    try await client.send(.liveDraft(requestId: "plain", sessionId: "fixture:docs", draft: draft))
    let error: WireError? = try await client.receive { $0.writeResult("plain") }
    #expect(error == LiveDraftRefusal.unsupported)
    // Live typing presses keys: a session that takes no keys takes no live edits, whatever else it advertises.
    var keyless = Self.session()
    keyless.capabilities.remove(.sendKeys)
    await host.fixture.add(keyless)
    try await eventually { await host.runtime.registry.session("fixture:live") != nil }
    #expect(try await edit(client, seq: 1, "hi", id: UUID()) == LiveDraftRefusal.unsupported)
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  // MARK: Devices

  @Test func aRevokedDeviceTypesNothingAndDoesNotBlockOthers() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (client, device) = try await connected(host)
    #expect(try await edit(client, seq: 1, "From A") == nil)
    try #require(try await host.runtime.devices.revoke(id: device.deviceId))
    try? await client.send(.liveDraft(requestId: "after", sessionId: "fixture:live", draft: draft(seq: 2, "From A!")))
    await client.expectServerClose()
    #expect(await host.fixture.inputLine(sessionID: "live") == "From A")

    let (other, _) = try await connected(host, name: "Second iPhone")
    defer { other.close() }
    let otherDraft = UUID()
    #expect(try await edit(other, seq: 1, "B", id: otherDraft) == nil, "a revoked device's draft holds nothing")
    #expect(await host.fixture.inputLine(sessionID: "live") == "From AB")
  }

  @Test func aSecondDeviceWaitsWhileAnotherTypes() async throws {
    let host = try await liveHost()
    defer { Task { await host.stop() } }
    let (first, _) = try await connected(host)
    defer { first.close() }
    let (second, _) = try await connected(host, name: "iPad")
    defer { second.close() }
    #expect(try await edit(first, seq: 1, "one") == nil)
    #expect(try await edit(second, seq: 1, "two", id: UUID()) == LiveDraftRefusal.otherDevice)
    #expect(await host.fixture.inputLine(sessionID: "live") == "one")
  }

  // MARK: Interrupt

  @Test func stopAndSendPressesEscThenTypesTheRestAndEnter() async throws {
    let host = try await liveHost(state: .working)
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    #expect(try await edit(client, seq: 1, "Use") == nil)
    #expect(try await submit(client, seq: 2, "Use pnpm", typed: true, interrupt: true) == nil)
    #expect(await liveWrites(host) == [
      .liveDraft(sessionID: "live", deleteCount: 0, text: "Use", enter: false),
      .key(sessionID: "live", key: .escape),
      .liveDraft(sessionID: "live", deleteCount: 0, text: " pnpm", enter: true),
    ])
    #expect(try await host.fixture.transcript(sessionID: "live", limit: 1).map(\.text) == ["Use pnpm"])
  }
}

// MARK: - Helpers

extension LiveDraftHostTests {
  static let codexApproval = """
    Would you like to run the following command?

    $ cargo test -p core

  › 1. Yes, proceed (y)
    2. Yes, and don't ask again for this command (a)
    3. No, and tell Codex what to do differently (esc)
  """

  static func session(state: SessionState = .idle, agent: String = "claude") -> SessionSummary {
    var session = SessionSummary(
      id: "live", title: "Live typing", agent: agent, source: "fixture", cwd: "/Users/demo/dev/live",
      state: state, statusSource: .hook, updatedAt: Date(),
      capabilities: FixtureSource.allCapabilities.union(.liveDraft)
    )
    session.terminalInstance = terminal
    return session
  }

  func liveHost(state: SessionState = .idle, agent: String = "claude") async throws -> TestHost {
    let host = try await TestHost.start()
    await host.fixture.add(Self.session(state: state, agent: agent))
    try await eventually { await host.runtime.registry.session("fixture:live")?.state == state }
    return host
  }

  func connected(_ host: TestHost, name: String = "Test iPhone") async throws -> (WSClient, PairResponse) {
    let device = try await host.pairDevice(name: name)
    return try await (connect(host, device), device)
  }

  func connect(_ host: TestHost, _ device: PairResponse) async throws -> WSClient {
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    return client
  }

  func draft(seq: UInt64, _ text: String, id: UUID = draftID) -> LiveDraft {
    LiveDraft(id: id, instance: Self.terminal, seq: seq, text: text)
  }

  func edit(_ client: WSClient, seq: UInt64, _ text: String, id: UUID = draftID) async throws -> WireError? {
    let requestId = "edit-\(id.uuidString.prefix(4))-\(seq)-\(UUID().uuidString.prefix(4))"
    let frame = ClientFrame.liveDraft(
      requestId: requestId,
      sessionId: "fixture:live",
      draft: draft(seq: seq, text, id: id)
    )
    try await client.send(frame)
    return try await client.receive { $0.writeResult(requestId) }
  }

  func submit(
    _ client: WSClient, seq: UInt64, _ text: String, typed: Bool, interrupt: Bool = false, requestId: String = "send"
  ) async throws -> WireError? {
    try await client.send(.submitLiveDraft(
      requestId: requestId, sessionId: "fixture:live", draft: draft(seq: seq, text), typed: typed, interrupt: interrupt
    ))
    return try await client.receive { $0.writeResult(requestId) }
  }

  func liveWrites(_ host: TestHost) async -> [FixtureSource.RecordedWrite] {
    await host.fixture.recordedWrites
  }

  func terminalBytes(_ host: TestHost) async -> [String] {
    await host.fixture.recordedInput.flatMap(\.terminal)
  }
}
