import Foundation
import TamokProtocol

/// Concurrent subscriptions share the adapter read. Cancellation removes that observer immediately.
actor TranscriptReads {
  enum Result: Sendable {
    case entries([TranscriptEntry])
    case cancelled
    case gone
    case notSupported
    case failed(String)
  }

  private struct Pending {
    let worker: Task<Void, Never>
    var observers: [UUID: AsyncStream<Result>.Continuation]
  }

  private var pending: [String: Pending] = [:]

  func read(_ session: String, registry: SessionRegistry) -> AsyncStream<Result> {
    let id = UUID()
    let (stream, observer) = AsyncStream<Result>.makeStream(bufferingPolicy: .bufferingNewest(1))
    observer.onTermination = { @Sendable _ in Task { await self.remove(id, session: session) } }
    if pending[session] != nil {
      pending[session]?.observers[id] = observer
    } else {
      let worker = Task {
        let result: Result
        do {
          let entries = try await registry.transcript(sessionID: session, limit: ClientConnection.transcriptLimit)
          result = .entries(entries.map(SubscriptionStreams.capped))
        } catch SourceError.unknownSession {
          result = .gone
        } catch SourceError.notSupported {
          result = .notSupported
        } catch {
          result = .failed(String(describing: type(of: error)))
        }
        finish(session, with: Task.isCancelled ? .cancelled : result)
      }
      pending[session] = Pending(worker: worker, observers: [id: observer])
    }
    return stream
  }

  private func remove(_ id: UUID, session: String) {
    guard pending[session]?.observers.removeValue(forKey: id) != nil else { return }
    if pending[session]?.observers.isEmpty == true {
      // Keep the slot until the adapter returns, even when it ignores cancellation.
      pending[session]?.worker.cancel()
    }
  }

  private func finish(_ session: String, with result: Result) {
    guard let read = pending.removeValue(forKey: session) else { return }
    for observer in read.observers.values {
      observer.yield(result)
      observer.finish()
    }
  }
}
