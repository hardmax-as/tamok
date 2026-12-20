import Foundation
@testable import TamokHost
import Testing

/// A WebSocket client stops counting as live whenever its connection ends.
@Suite(.timeLimit(.minutes(1)))
struct ClientLifetimeTests {
  @Test func clientThatLeavesBeforeHelloIsNoLongerLive() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await eventually { await host.runtime.server.liveClients.count == 1 }
    // A connection that ends before `hello` must still end its outbox, or it stays counted as live (so hooks
    // wait for a phone that is gone) and the server never finishes a graceful shutdown.
    client.close()
    try await eventually { await host.runtime.server.liveClients.count < 1 }
  }
}
