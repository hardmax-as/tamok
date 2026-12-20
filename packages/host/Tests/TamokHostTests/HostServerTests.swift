import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// End-to-end tests: a real server on a random port, driven over HTTP and URLSessionWebSocketTask.
@Suite(.timeLimit(.minutes(1)))
struct HostServerTests {
  // MARK: Protocol

  @Test func helloGetsASnapshot() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    #expect(device.hostName == "test-mac")
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    guard case let .snapshot(_, sessions) = try await client.receive() else {
      Issue.record("expected a snapshot")
      return
    }
    #expect(Set(sessions.map(\.id)) == ["fixture:auth", "fixture:tests", "fixture:docs"])
    #expect(sessions.first { $0.id == "fixture:tests" }?.pendingPermission?.id == "perm-1")

    try await client.send(.ping(nonce: 42))
    let pong = try await client.receive { $0.pongNonce }
    #expect(pong == 42)
  }

  @Test func resumeWithLastSeqReplaysOnlyMissedDeltas() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let first = host.connect(token: device.token)
    try await first.hello(deviceId: device.deviceId)
    let seq = try #require(try await first.receive().seq)
    first.close()

    // Something changes while the phone is away.
    try await host.fixture.send(key: .ctrlC, sessionID: "auth")
    try await eventually { await host.runtime.registry.currentSeq > seq }

    let second = host.connect(token: device.token)
    defer { second.close() }
    try await second.hello(deviceId: device.deviceId, lastSeq: seq)
    let frame = try await second.receive()
    guard case let .sessionUpdated(newSeq, session) = frame else {
      Issue.record("expected a replayed delta, got \(frame)")
      return
    }
    #expect(newSeq == seq + 1)
    #expect(session.id == "fixture:auth")
    #expect(session.state == .idle)
  }

  @Test func subscribeStreamsTranscriptAndScreen() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    try await client.send(.subscribe(sessionId: "fixture:auth", transcript: true, screen: true))
    var transcript: (entries: [TranscriptEntry], replace: Bool)?
    var screen: ScreenSnapshot?
    while transcript == nil || screen == nil {
      switch try await client.receive() {
      case let .transcript(sessionId, entries, replace):
        #expect(sessionId == "fixture:auth")
        transcript = (entries, replace)
      case let .screen(snapshot):
        screen = snapshot
      default:
        break
      }
    }
    #expect(transcript?.replace == true)
    #expect(transcript?.entries.count == 6)
    #expect(transcript?.entries.first?.role == .user)
    #expect(screen?.sessionId == "fixture:auth")
    #expect(screen?.columns == 80)
    #expect(screen?.vt.contains("Refactor auth middleware") == true)

    // A new turn arrives as an append, and the screen changes.
    try await client.send(.sendText(requestId: "r1", sessionId: "fixture:auth", text: "Also add a test"))
    let frames = try await client.receive { frames in
      frames.contains { $0.appendedEntries != nil }
        && frames.contains { $0.screenSnapshot?.vt.contains("Also add a test") == true }
    }
    #expect(frames.compactMap(\.appendedEntries).first?.map(\.text) == ["Also add a test"])
    #expect(frames.contains(.writeResult(requestId: "r1", error: nil)))
  }

  @Test func sendTextIsWrittenOnceAuditedAndAnswered() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    try await client.send(.sendText(requestId: "req-1", sessionId: "fixture:docs", text: "secret plan"))
    let frames = try await client.receive { frames in
      frames.contains(.writeResult(requestId: "req-1", error: nil))
        && frames.contains { $0.updatedSession?.id == "fixture:docs" }
    }
    // The session moved to working.
    #expect(frames.compactMap(\.updatedSession).last?.state == .working)
    #expect(await host.fixture.recordedWrites == [.text(sessionID: "docs", text: "secret plan")])

    // The same requestId again is answered from the cache, not written twice.
    try await client.send(.sendText(requestId: "req-1", sessionId: "fixture:docs", text: "secret plan"))
    let again = try await client.receive { $0.writeResult("req-1") }
    #expect(again == .some(nil))
    #expect(await host.fixture.recordedWrites.count == 1)

    let audit = await host.runtime.audit.outcomes()
    #expect(audit.count == 1)
    let log = await host.runtime.audit.entries()
    #expect(log.map(\.result) == [AuditEntry.requested, "ok"], "the intent is recorded before the outcome")
    #expect(log.first?.kind == .sendText && log.first?.byteCount == 11)
    #expect(audit.first?.deviceId == device.deviceId)
    #expect(audit.first?.sessionId == "fixture:docs")
    #expect(audit.first?.kind == .sendText)
    #expect(audit.first?.byteCount == 11)
    #expect(audit.first?.result == "ok")
    let raw = try String(contentsOf: host.runtime.audit.url, encoding: .utf8)
    #expect(!raw.contains("secret plan"))
  }

  @Test func writesAreRateLimitedAndErrorsMapToWireCodes() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    func result(_ id: String) async throws -> WireErrorCode? {
      try await client.receive { $0.writeResult(id) }?.code
    }
    for i in 0 ..< 5 {
      try await client.send(.sendKey(requestId: "k\(i)", sessionId: "fixture:docs", key: .enter))
      #expect(try await result("k\(i)") == nil)
    }
    try await client.send(.sendKey(requestId: "k5", sessionId: "fixture:docs", key: .enter))
    #expect(try await result("k5") == .rateLimited)

    try await client.send(.sendText(requestId: "u", sessionId: "fixture:missing", text: "x"))
    #expect(try await result("u") == .unknownSession)
    try await client.send(.readSendReceipt(requestId: "check-missing", originalId: "u"))
    let missing = try await client.receive { $0.writeResult("check-missing") }
    #expect(missing == WireError(code: .unknownSession, message: "No such session", noSessionInput: true))
    #expect(await host.fixture.recordedWrites.count == 5)
    let tooLong = String(repeating: "a", count: WireLimits.maxComposerCharacters + 1)
    try await client.send(.sendText(requestId: "big", sessionId: "fixture:auth", text: tooLong))
    #expect(try await result("big") == .tooLarge)
    try await client.send(.readSendReceipt(requestId: "check-big", originalId: "big"))
    let oversized = try await client.receive { $0.writeResult("check-big") }
    #expect(oversized?.code == .tooLarge && oversized?.noSessionInput == true)
    try await client.send(.answerPermission(
      requestId: "stale",
      sessionId: "fixture:tests",
      permissionId: "perm-old",
      decision: .allow
    ))
    #expect(try await result("stale") == .stalePrompt)

    let audit = await host.runtime.audit.outcomes()
    #expect(audit.count == 9)
    #expect(audit.map(\.result).filter { $0 == "rateLimited" }.count == 1)
  }

  @Test func answeringTheFixturePermissionLetsTheAgentContinue() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()

    try await client.send(.answerPermission(
      requestId: "a1",
      sessionId: "fixture:tests",
      permissionId: "perm-1",
      decision: .allow
    ))
    let frames = try await client.receive { frames in
      frames.contains(.writeResult(requestId: "a1", error: nil))
        && frames.contains { $0.updatedSession?.id == "fixture:tests" }
    }
    let session = try #require(frames.compactMap(\.updatedSession).last)
    #expect(session.state == .working)
    #expect(session.pendingPermission == nil)
    #expect(await host.fixture.recordedWrites == [.answer(
      sessionID: "tests",
      permissionID: "perm-1",
      decision: .allow
    )])
  }
}
