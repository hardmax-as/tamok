import Foundation
import TamokProtocol

// MARK: - Side streams (earnings, host status)

extension ClientConnection {
  private static func statusFrame(_ status: HostStatus, inventory: Bool) -> ServerFrame {
    var status = status
    status.localModelsVersion = inventory ? 1 : nil
    return .hostStatus(status)
  }

  private static func spawnHostStatusForwarder(
    stream: AsyncStream<HostStatus>, outbox: Outbox, inventory: Bool
  ) -> Task<Void, Never> {
    Task {
      for await value in stream {
        outbox.yield(Self.statusFrame(value, inventory: inventory))
      }
    }
  }

  /// After the snapshot: the earnings (only when the integration is on and has a value), then the host's
  /// name and power for the connection pill (TAM-21), then every change of either. Returns the cleanup.
  func forwardSideStreams() async -> () async -> Void {
    let server = server
    let inventory = server.localModels != nil
    let requests = inventoryRequests
    let inventoryReader = server.localModels.map { source in
      Task { [outbox] in
        for await requestID in requests.stream {
          let models = await source.sample()
          guard !Task.isCancelled else { return }
          outbox.yield(.localModels(models))
          outbox.yield(.writeResult(requestId: requestID, error: nil))
        }
      }
    }
    let earnings = await server.earnings?.subscribe()
    if let current = earnings?.current {
      outbox.yield(current, coalesce: false)
    }
    let hostStatus = await server.hostStatus.subscribe()
    outbox.yield(Self.statusFrame(hostStatus.current, inventory: inventory), coalesce: false)
    let earningsID = earnings?.id
    let earningsStream = earnings?.stream
    let earningsForwarder = earningsStream.map { stream in
      Task { [outbox] in
        for await value in stream {
          outbox.yield(value)
        }
      }
    }
    let hostStatusID = hostStatus.id
    let hostStatusForwarder = Self.spawnHostStatusForwarder(
      stream: hostStatus.stream, outbox: outbox, inventory: inventory
    )
    return {
      inventoryReader?.cancel()
      requests.continuation.finish()
      earningsForwarder?.cancel()
      hostStatusForwarder.cancel()
      await server.hostStatus.unsubscribe(hostStatusID)
      if let earningsID {
        await server.earnings?.unsubscribe(earningsID)
      }
    }
  }
}
