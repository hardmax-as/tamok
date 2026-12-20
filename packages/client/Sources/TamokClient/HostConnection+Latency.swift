import Foundation
import TamokProtocol

/// The ping/pong round trip for the connection pill (TAM-21). Every ping (handshake and heartbeat) is
/// timed; the matching pong sets `HostStore.latency`. Unknown nonces are ignored.
extension HostConnection {
  /// Sends a ping and remembers when, so the pong gives the round trip.
  func sendPing(_ transport: any HostTransport) async throws(ConnectionError) {
    nonce &+= 1
    if pingsInFlight.count >= 8 {
      pingsInFlight.removeAll()
    }
    pingsInFlight[nonce] = ContinuousClock.now
    try await transport.send(.ping(nonce: nonce))
  }

  func receivedPong(_ nonce: UInt64) async {
    guard let sent = pingsInFlight.removeValue(forKey: nonce) else {
      return
    }
    await store.setLatency(ContinuousClock.now - sent)
  }
}

// MARK: - Heartbeat

extension HostConnection {
  func startHeartbeat(generation current: Int) {
    heartbeatTask?.cancel()
    let sleeper = sleeper
    let interval = configuration.heartbeatInterval
    heartbeatTask = Task {
      while !Task.isCancelled {
        do {
          try await sleeper(interval)
        } catch {
          return
        }
        await self.heartbeat(generation: current)
      }
    }
  }

  private func heartbeat(generation current: Int) async {
    guard current == generation, let transport else {
      return
    }
    let silence = now().timeIntervalSince(lastFrameAt)
    if silence > Double(configuration.staleAfter.components.seconds) {
      // The receive loop sees the closed socket and reconnects.
      await transport.close()
      return
    }
    try? await sendPing(transport)
    guard current == generation else { return }
    await askAgainForStaleTranscripts()
  }
}
