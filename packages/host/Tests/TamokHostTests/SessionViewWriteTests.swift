import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// The session view's writes end to end against a real server and the `FixtureSource` fake agent:
/// interrupt and send (TAM-17), Paste and the new keys (TAM-33). `FixtureSource.RecordedWrite.text` is
/// "paste the text, then press Enter" (the `SessionSource.send(text:)` contract).
@Suite(.timeLimit(.minutes(1)))
struct SessionViewWriteTests {
  // MARK: Interrupt and send

  @Test func interruptAndSendPressesEscWaitsForIdleThenSendsTextAndEnter() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    // The fake agent keeps working for 400 ms after Esc, like Claude finishing its current step.
    await host.fixture.setInterruptBehaviour(.after(.milliseconds(400)))
    let (client, device) = try await connected(host)
    defer { client.close() }

    let started = ContinuousClock.now
    try await client.send(.interruptAndSend(requestId: "stop-1", sessionId: "fixture:auth", text: "Use pnpm"))
    let result = try await client.receive { $0.writeResult("stop-1") }
    #expect(result == .some(nil))
    #expect(ContinuousClock.now - started >= .milliseconds(400), "the text must wait for the agent to stop")

    #expect(await host.fixture.recordedWrites == [
      .key(sessionID: "auth", key: .escape),
      .text(sessionID: "auth", text: "Use pnpm"),
    ])
    // The agent stopped before the text arrived: "Interrupted" comes first in the transcript.
    let tail = try await host.fixture.transcript(sessionID: "auth", limit: 2)
    #expect(tail.map(\.text) == ["Interrupted by user", "Use pnpm"])

    // Each terminal write is audited, without the text.
    let audit = await host.runtime.audit.outcomes()
    #expect(audit.map(\.kind) == [.interrupt, .sendText])
    #expect(audit.map(\.result) == ["ok", "ok"])
    #expect(audit.map(\.byteCount) == [0, 8])
    #expect(audit.allSatisfy { $0.deviceId == device.deviceId && $0.sessionId == "fixture:auth" })
  }

  @Test func revocationDuringInterruptStopsTheFollowUpText() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.fixture.setInterruptBehaviour(.never)
    let (client, device) = try await connected(host)
    defer { client.close() }

    try await client.send(.interruptAndSend(requestId: "stop", sessionId: "fixture:auth", text: "Follow up"))
    try await eventually { await host.fixture.recordedWrites.count == 1 }
    try #require(try await host.runtime.devices.revoke(id: device.deviceId))
    try await host.fixture.setState(.idle, preview: nil, sessionID: "auth")
    await client.expectServerClose()
    try await eventually { await host.runtime.server.liveClients.count < 1 }
    #expect(await host.fixture.recordedWrites == [.key(sessionID: "auth", key: .escape)])
  }

  @Test func interruptAndSendStopsWaitingAfterTheLimitAndSendsAnyway() async throws {
    let host = try await TestHost.start(interruptWait: .milliseconds(300))
    defer { Task { await host.stop() } }
    await host.fixture.setInterruptBehaviour(.never)
    let (client, _) = try await connected(host)
    defer { client.close() }

    let started = ContinuousClock.now
    try await client.send(.interruptAndSend(requestId: "stop-2", sessionId: "fixture:auth", text: "Stop now"))
    #expect(try await client.receive { $0.writeResult("stop-2") } == .some(nil))
    let elapsed = ContinuousClock.now - started
    #expect(elapsed >= .milliseconds(300))
    #expect(elapsed < .seconds(3))
    #expect(await host.fixture.recordedWrites == [
      .key(sessionID: "auth", key: .escape),
      .text(sessionID: "auth", text: "Stop now"),
    ])
  }

  /// An agent that already stopped gets no Esc: a second Esc in Claude Code opens the rewind menu.
  @Test func interruptAndSendOnAnIdleSessionOnlySends() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }

    try await client.send(.interruptAndSend(requestId: "stop-3", sessionId: "fixture:docs", text: "Next step"))
    #expect(try await client.receive { $0.writeResult("stop-3") } == .some(nil))
    #expect(await host.fixture.recordedWrites == [.text(sessionID: "docs", text: "Next step")])
    #expect(await host.runtime.audit.outcomes().map(\.kind) == [.sendText])
  }

  @Test func interruptAndSendIsIdempotentPerRequestId() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }

    for _ in 0 ..< 2 {
      try await client.send(.interruptAndSend(requestId: "stop-4", sessionId: "fixture:auth", text: "Once"))
      #expect(try await client.receive { $0.writeResult("stop-4") } == .some(nil))
    }
    #expect(await host.fixture.recordedWrites.count == 2)
  }

  // MARK: Paste and keys

  @Test func sheetOfferOnTheSameConnectionStopsAuthorizingInputWhenPermissionIsPending() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    let id = "fixture:docs"
    let revision = try #require(await host.runtime.registry.session(id)?.keyboardRevision)
    try await client.send(.sheetInput(requestId: "paste", sessionId: id, revision: revision, input: .paste("draft")))
    #expect(try await client.receive { $0.writeResult("paste") } == .some(nil))
    try await host.fixture.setState(.needsYou(reason: .permission), preview: nil, sessionID: "docs")
    try await client.send(.sheetInput(requestId: "key", sessionId: id, revision: revision, input: .key(.enter)))
    #expect(try await client.receive { $0.writeResult("key") } == .some(SessionRegistry.sheetChanged))
    #expect(await host.fixture.recordedWrites == [.paste(sessionID: "docs", text: "draft")])
  }

  @Test func pasteSendsTheTextWithoutEnterAndIsAudited() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }

    try await client.send(.paste(requestId: "paste-1", sessionId: "fixture:docs", text: "~/notes.md"))
    #expect(try await client.receive { $0.writeResult("paste-1") } == .some(nil))
    try await client.send(.sendKey(requestId: "key-1", sessionId: "fixture:docs", key: .ctrlR))
    #expect(try await client.receive { $0.writeResult("key-1") } == .some(nil))
    #expect(await host.fixture.recordedWrites == [
      .paste(sessionID: "docs", text: "~/notes.md"),
      .key(sessionID: "docs", key: .ctrlR),
    ])
    let audit = await host.runtime.audit.outcomes()
    #expect(audit.map(\.kind) == [.paste, .sendKey])
    #expect(audit.first?.byteCount == 10)
    let raw = try String(contentsOf: host.runtime.audit.url, encoding: .utf8)
    #expect(!raw.contains("notes.md"))
  }

  /// A write from a newer app that this host cannot decode still gets exactly one answer.
  @Test func undecodableWriteFromANewerAppIsAnsweredNotSupported() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }

    try await client.sendRaw(#"{"futureWrite":{"requestId":"new-1","sessionId":"fixture:docs"}}"#)
    let result = try await client.receive { $0.writeResult("new-1") }
    #expect(result?.code == .notSupported)
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  // MARK: Adapters

  @Test func zmxKeyBytesForTheKeysSheet() {
    #expect(ZmxParsers.bytes(for: .backspace) == "\u{7F}")
    #expect(ZmxParsers.bytes(for: .nine) == "9")
    #expect(ZmxParsers.bytes(for: .ctrlA) == "\u{01}")
    #expect(ZmxParsers.bytes(for: .ctrlR) == "\u{12}")
    #expect(ZmxParsers.bytes(for: .ctrlZ) == "\u{1A}")
    for key in TerminalKey.controlKeys {
      #expect(ZmxParsers.bytes(for: key).unicodeScalars.map(\.value) == [
        UInt32(key.controlLetter?.asciiValue ?? 0) & 0x1F,
      ])
    }
  }

  @Test func herdrKeyNamesForTheKeysSheet() {
    #expect(HerdrParsers.keyName(.backspace) == "backspace")
    #expect(HerdrParsers.keyName(.nine) == "9")
    #expect(HerdrParsers.keyName(.ctrlR) == "ctrl+r")
    #expect(HerdrParsers.keyName(.ctrlC) == "ctrl+c")
  }

  @Test func zmxPasteIsBracketedWithoutEnter() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    try await world.source.paste(text: "a path\u{1B}[201~", sessionID: world.selection("supa-claude"))
    let sends = world.transport.writes
    #expect(sends.map(\.bytes) == ["\u{1B}[200~a path\u{1B}[201~"])
  }

  @Test func herdrPasteUsesSendTextWithoutEnter() async throws {
    let transport = try HerdrSourceTests.transport()
    let source = HerdrSource(transport: transport, enterDelay: .milliseconds(1))
    try await source.paste(text: "a path", sessionID: "herdr:w1:p1")
    #expect(transport.params("pane.send_text").first?["text"] as? String == "a path")
    #expect(transport.params("agent.prompt").isEmpty)
    #expect(transport.params("pane.send_keys").isEmpty)
  }

  // MARK: Helpers

  private func connected(_ host: TestHost) async throws -> (WSClient, PairResponse) {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    return (client, device)
  }
}
