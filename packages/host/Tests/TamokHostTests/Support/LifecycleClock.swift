import Foundation
import Synchronization

/// A monotonic clock advanced by the scenario driver. Its sleepers still run on Swift's real executor.
final class LifecycleClock: Clock {
  typealias Instant = ContinuousClock.Instant

  private struct Sleeper {
    let deadline: Instant
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var now = Instant.now
    var sleepers: [UUID: Sleeper] = [:]
  }

  private let state = Mutex(State())
  let minimumResolution = Duration.nanoseconds(1)
  var now: Instant {
    state.withLock { $0.now }
  }

  func sleepers(dueIn duration: Duration) -> Int {
    state.withLock { state in
      let deadline = state.now + duration
      return state.sleepers.values.count { $0.deadline == deadline }
    }
  }

  func advance(by duration: Duration) {
    precondition(duration >= .zero)
    let due = state.withLock { state in
      state.now += duration
      let ready = state.sleepers.filter { $0.value.deadline <= state.now }
      for id in ready.keys {
        state.sleepers.removeValue(forKey: id)
      }
      return ready.values
    }
    for sleeper in due {
      sleeper.continuation.resume()
    }
  }

  func sleep(until deadline: Instant, tolerance _: Duration?) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        state.withLock { state in
          if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
          } else if deadline <= state.now {
            continuation.resume()
          } else {
            state.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
          }
        }
      }
    } onCancel: {
      let sleeper = self.state.withLock { $0.sleepers.removeValue(forKey: id) }
      sleeper?.continuation.resume(throwing: CancellationError())
    }
  }
}
