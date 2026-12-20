@testable import TamokHost
import TamokProtocol
import Testing

extension LiveDraftHostTests {
  @Test func lostStopReplyReportsTheEscapeWhenTheDraftIsRefused() async throws {
    let host = try await liveHost(state: .working)
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    #expect(try await edit(client, seq: 1, "Use") == nil)
    await host.fixture.setInterruptBehaviour(.showDialog(Self.codexApproval))
    try await client.send(.submitLiveDraft(
      requestId: "stop", sessionId: "fixture:live", draft: draft(seq: 2, "Use pnpm"), typed: true, interrupt: true
    ))
    // Ignore the original reply as a suspended phone would.
    try await client.send(.readSendReceipt(requestId: "check", originalId: "stop"))
    let receipt = try #require(try await client.receive { $0.writeResult("check") })
    #expect(receipt.noSessionInput == false && receipt.message.contains("Escape was sent"))
    #expect(await liveWrites(host) == [
      .liveDraft(sessionID: "live", deleteCount: 0, text: "Use", enter: false), .key(sessionID: "live", key: .escape),
    ])
  }

  @Test func refusedPasteReportsTheEditingKeysAlreadySent() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    var session = Self.session()
    session.capabilities.remove(.sendText)
    await host.fixture.add(session)
    try await eventually { await host.runtime.registry.session("fixture:live") != nil }
    let (client, _) = try await connected(host)
    defer { client.close() }
    #expect(try await edit(client, seq: 1, "Use") == nil)
    let receipt = try #require(try await submit(client, seq: 2, "Use\npnpm", typed: true))
    #expect(receipt.noSessionInput == false && receipt.message.contains("Draft editing keys were sent"))
    #expect(await liveWrites(host) == [
      .liveDraft(sessionID: "live", deleteCount: 0, text: "Use", enter: false),
      .liveDraft(sessionID: "live", deleteCount: 3, text: "", enter: false),
    ])
  }
}
