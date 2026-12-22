import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// A write can take longer than the phone waits between heartbeats: a commit with a slow hook, or any git on a busy
/// Mac. The phone counts a connection whose pings go unanswered as gone (`HostConnection.Configuration.staleAfter`),
/// so pings are answered while a write runs, and the writes themselves still run one at a time, in order.
@Suite(.timeLimit(.minutes(1)))
struct PingDuringLongWriteTests {
  @Test func pingsAreAnsweredWhileAWriteRunsAndWritesKeepTheirOrder() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    // Stands in for a write longer than the phone's stale limit: every ping below arrives while it runs.
    await host.fixture.delayNextText(.seconds(4))

    try await client.send(.sendText(requestId: "slow", sessionId: "fixture:docs", text: "first"))
    try await client.send(.sendText(requestId: "next", sessionId: "fixture:auth", text: "second"))
    var frames: [ServerFrame] = []
    for nonce: UInt64 in 1 ... 3 {
      try await Task.sleep(for: .milliseconds(500))
      let sent = ContinuousClock.now
      try await client.send(.ping(nonce: nonce))
      frames += try await client.receive(timeout: .seconds(2)) { $0.contains { $0.pongNonce == nonce } }
      #expect(sent.duration(to: .now) < .seconds(1), "pong \(nonce) waited for the write")
      #expect(await host.fixture.recordedWrites.isEmpty, "the write is still running")
    }

    frames += try await client.receive(timeout: .seconds(10)) { received in
      (frames + received).contains { $0.writeResult("next") != nil }
    }
    let results = frames.compactMap { frame -> String? in
      guard case let .writeResult(id, error) = frame, ["slow", "next"].contains(id) else { return nil }
      #expect(error == nil, "\(id): \(String(describing: error))")
      return id
    }
    #expect(results == ["slow", "next"], "one result each, in the order they were sent")
    #expect(await host.fixture.recordedWrites == [
      .text(sessionID: "docs", text: "first"),
      .text(sessionID: "auth", text: "second"),
    ])
  }
}
