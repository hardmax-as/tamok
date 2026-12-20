import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(1)))
struct SendQueuedNowWriteTests {
  private func entry(_ text: String) -> TranscriptEntry {
    TranscriptEntry(id: "same-id", role: .user, text: text, timestamp: nil, kind: .queued)
  }

  @Test func sameCountOrSameIDCannotSubstituteAnotherMessage() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.fixture.setQueue([entry("reviewed")], sessionID: "auth")
    await host.runtime.registry.refreshAll()
    let initial = try #require(await host.runtime.registry.session("fixture:auth")?.queueReview)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    await host.fixture.setQueue([entry("replacement")], sessionID: "auth")
    // The source itself must refuse even before its next discovery reaches the registry.
    try await client.send(.deliverReviewedQueue(
      requestId: "stale",
      sessionId: "fixture:auth",
      terminalInstance: nil,
      review: initial
    ))
    #expect(try await client.receive { $0.writeResult("stale") }?.noSessionInput == true)
    let waiting = try await host.fixture.transcript(sessionID: "auth", limit: 100).filter { $0.kind == .queued }
    #expect(waiting.map(\.text) == ["replacement"])
    #expect(await host.fixture.recordedWrites.isEmpty)
    await host.runtime.registry.refreshAll()
    let fresh = try #require(await host.runtime.registry.session("fixture:auth")?.queueReview)
    let wrong = try #require(QueueReview(turn: fresh.turn, entries: [entry("reviewed")]))
    try await client.send(.deliverReviewedQueue(
      requestId: "content",
      sessionId: "fixture:auth",
      terminalInstance: nil,
      review: wrong
    ))
    #expect(try await client.receive { $0.writeResult("content") }?.noSessionInput == true)
    for _ in 0 ..< 2 {
      try await client.send(.deliverReviewedQueue(
        requestId: "valid",
        sessionId: "fixture:auth",
        terminalInstance: nil,
        review: fresh
      ))
      #expect(try await client.receive { $0.writeResult("valid") } == .some(nil))
    }
    let delivered = try await host.fixture.transcript(sessionID: "auth", limit: 100).filter { $0.text == "replacement" }
    #expect(delivered.count == 1 && delivered.first?.kind == nil)
  }

  @Test func replacedProgramAndLegacyChordReceiveNoKeys() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.fixture.setQueue([entry("reviewed")], sessionID: "auth")
    await host.runtime.registry.refreshAll()
    var recipient = try #require(await host.fixture.discover().first { $0.id == "auth" })
    let review = try #require(recipient.queueReview)
    recipient.agent = "shell"
    recipient.terminalInstance = UUID()
    await host.fixture.add(recipient)
    await #expect(throws: WireError.self) {
      try await host.runtime.registry.deliver(review, sessionID: "fixture:auth", instance: nil)
    }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    try await client.send(.sendQueuedNow(requestId: "legacy", sessionId: "fixture:auth"))
    #expect(try await client.receive { $0.writeResult("legacy") }?.noSessionInput == true)
    #expect(await host.fixture.recordedWrites.isEmpty)
  }
}
