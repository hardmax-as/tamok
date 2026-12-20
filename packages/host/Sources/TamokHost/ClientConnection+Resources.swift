import Foundation
import TamokProtocol

extension ClientConnection {
  /// For a client whose hello asked (TAM-137): the latest sample, if the source already has one, then every sample.
  /// Subscribing starts the sampling; the last connection to leave stops it. Returns the cleanup.
  func forwardResources() async -> () async -> Void {
    let source = server.resources
    let subscription = await source.subscribe()
    if let current = subscription.current {
      outbox.yield(.sessionResources(Self.fittedResources(current)))
    }
    let forwarder = Self.startResourceForwarder(stream: subscription.stream, outbox: outbox)
    return {
      forwarder.cancel()
      await source.unsubscribe(subscription.id)
    }
  }

  private static func startResourceForwarder(
    stream: AsyncStream<SessionResources>,
    outbox: Outbox
  ) -> Task<Void, Never> {
    Task {
      for await value in stream {
        outbox.yield(.sessionResources(fittedResources(value)))
      }
    }
  }

  /// Ensures a `sessionResources` frame fits within `WireLimits.maxFrameBytes`, trimming listening-port detail
  /// gracefully if an unusually large session list ever approaches the wire cap (`TAM-245`).
  static func fittedResources(_ sample: SessionResources, limit: Int = WireLimits.maxFrameBytes) -> SessionResources {
    guard let encoded = encode(.sessionResources(sample)), encoded.utf8.count > limit else {
      return sample
    }
    var trimmed = sample
    for key in trimmed.sessions.keys {
      trimmed.sessions[key]?.listeningPorts = nil
    }
    return trimmed
  }
}
