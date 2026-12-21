import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// A message that goes out after the user left the app (a slow upload) names the conversation they saw. It is typed as
/// long as that conversation still takes ordinary input, whatever else changed, and never into another one or a prompt.
@Suite(.timeLimit(.minutes(2)))
struct RecipientSendTests {
  struct Harness {
    let source = FixtureSource()
    let registry = SessionRegistry()
    let id = "fixture:docs"
    var row: SessionSummary
    var recipient: TextRecipient

    init() async throws {
      row = FixtureDemo.docs(source: source.id, now: Date()).session
      row.agent = "claude"
      row.agentSessionID = "11111111-1111-4111-8111-111111111111"
      await source.add(row)
      await registry.register(source)
      await registry.refreshAll()
      recipient = try TextRecipient(#require(await registry.session(id)))
    }

    func send() async throws {
      let check = TerminalInputCheck(registry: registry, session: id)
      try await TerminalInputCheck.$current.withValue(check) {
        try await registry.whileOpen(recipient, in: id) {
          try await registry.send(text: "Look at these", sessionID: id, forReceipt: true)
        }
      }
    }

    var delivered: Bool {
      get async { await source.recordedWrites == [.text(sessionID: "docs", text: "Look at these")] }
    }
  }

  /// The revision of an idle session changes with every turn, and on a real terminal there never was one.
  @Test(arguments: [SessionState.idle, .working, .done, .failed])
  func aSessionThatMovedOnStillTakesTheMessage(state: SessionState) async throws {
    let harness = try await Harness()
    let before = await harness.registry.session(harness.id)?.broadcastRevision
    try await harness.source.setState(.working, preview: "Busy", sessionID: "docs")
    try await harness.source.setState(state, preview: "Later", sessionID: "docs")
    await harness.registry.refreshAll()
    #expect(await harness.registry.session(harness.id)?.broadcastRevision != before)
    try await harness.send()
    #expect(await harness.delivered)
  }

  @Test func anotherConversationInTheTerminalGetsNothing() async throws {
    var harness = try await Harness()
    harness.row.agentSessionID = "22222222-2222-4222-8222-222222222222"
    await harness.source.add(harness.row)
    await #expect(throws: TextRecipient.replaced) { try await harness.send() }
    harness.row.agent = "shell"
    harness.row.agentSessionID = nil
    await harness.source.add(harness.row)
    await #expect(throws: TextRecipient.replaced) { try await harness.send() }
    #expect(await harness.source.recordedWrites.isEmpty)
  }

  @Test func aConversationReplacedWhileTheHostWaitsToTypeGetsNothing() async throws {
    let harness = try await Harness()
    await harness.source.delayNextText(.milliseconds(400))
    let sending = Task { try await harness.send() }
    try await Task.sleep(for: .milliseconds(100))
    var other = harness.row
    other.agentSessionID = "22222222-2222-4222-8222-222222222222"
    // The registry has not polled the source again: the check reads it itself.
    await harness.source.add(other)
    await #expect(throws: TextRecipient.replaced) { try await sending.value }
    #expect(await harness.source.recordedWrites.isEmpty)
  }

  @Test func anOpenPromptIsNeverAnsweredByTheMessage() async throws {
    let harness = try await Harness()
    var asking = harness.row
    asking.state = .needsYou(reason: .permission)
    asking.pendingPermission = PermissionRequest(
      id: "p1", kind: .toolUse, tool: "Bash", summary: "Run npm test", detail: "npm test", askedAt: Date()
    )
    await harness.source.add(asking)
    let refusal = await #expect(throws: WireError.self) { try await harness.send() }
    #expect(refusal?.code == .refused && refusal?.noSessionInput == true)

    // A dialog only the screen shows, on a row that still says idle.
    await harness.source.add(harness.row, screen: """
    Do you want to proceed?
    ❯ 1. Yes
      2. No
    """)
    let dialog = await #expect(throws: WireError.self) { try await harness.send() }
    #expect(dialog?.code == .refused && dialog?.noSessionInput == true)
    #expect(await harness.source.recordedWrites.isEmpty)
  }

  /// Live typing and Stop go through other paths on the host, with the same rule.
  @Test func aLiveDraftAndStopNameTheirConversationToo() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    let id = "fixture:docs"
    let row = try #require(await host.runtime.registry.session(id))
    let here = TextRecipient(row)
    let elsewhere = TextRecipient(agent: "another-agent")
    let draft = LiveDraft(id: UUID(), instance: row.terminalInstance ?? UUID(), seq: 1, text: "Look at these")
    let refused: [(String, ClientFrame)] = [
      ("text", .sendText(requestId: "text", sessionId: id, text: "Look", recipient: elsewhere)),
      ("live", .submitLiveDraft(
        requestId: "live", sessionId: id, draft: draft, typed: false, interrupt: false, recipient: elsewhere
      )),
      ("stop", .interruptAndSend(requestId: "stop", sessionId: id, text: "Look", recipient: elsewhere)),
    ]
    for (request, frame) in refused {
      try await client.send(frame)
      #expect(try await client.receive { $0.writeResult(request) } == TextRecipient.replaced, "\(request)")
    }
    #expect(await host.fixture.recordedWrites.isEmpty)
    try await client.send(.submitLiveDraft(
      requestId: "ok", sessionId: id, draft: draft, typed: false, interrupt: false, recipient: here
    ))
    #expect(try await client.receive { $0.writeResult("ok") } == .some(nil))
    #expect(await host.fixture.recordedWrites.count == 1)
  }
}
