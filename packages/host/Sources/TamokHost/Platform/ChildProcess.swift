import Foundation
import Synchronization

/// A launched child whose exit can be awaited without `waitUntilExit()` and without holding a thread while it runs.
///
/// `waitUntilExit()` runs the calling thread's run loop until Foundation wakes it, and that wakeup can go missing: a
/// test thread sat in `mach_msg` for minutes after its child had been reaped, with `isRunning` already false. On a
/// cooperative thread that also takes a worker from the concurrency pool for as long as the child runs. Here the
/// child's `terminationHandler`, set before launch so that no exit can come first, resumes the waiting task, and an
/// optional deadline ends the wait. Commands whose output is needed run through `ProcessCommandRunner`, which waits
/// the same way.
struct ChildProcess: Sendable {
  /// How long SIGTERM, and then SIGKILL, get before a timed-out wait gives up on the child.
  static let signalGrace = Duration.seconds(1)

  let process: Process
  private let exited = Latch()

  private init(_ process: Process) {
    self.process = process
  }

  /// Launches `process`, replacing its `terminationHandler`. Its exit is recorded even if it comes before anyone waits.
  static func launch(_ process: Process) throws -> ChildProcess {
    let child = ChildProcess(process)
    process.terminationHandler = { [exited = child.exited] _ in exited.set() }
    try process.run()
    return child
  }

  /// The termination status once the child has exited. Task cancellation does not end the wait.
  ///
  /// With a `timeout`, a child still running at the deadline gets SIGTERM, then SIGKILL after `signalGrace`, and the
  /// wait throws `CommandRunnerError.timedOut` as soon as the child is gone, or `signalGrace` after SIGKILL at the
  /// latest. Without one, it waits for as long as the child runs.
  func exitStatus(timeout: Duration?) async throws -> Int32 {
    if await exited.wait(for: timeout) {
      return process.terminationStatus
    }
    // Signal only while Foundation still reports the child running: once it has reaped it, the pid can be reused.
    if process.isRunning {
      process.terminate()
    }
    if await !exited.wait(for: Self.signalGrace), process.isRunning {
      kill(process.processIdentifier, SIGKILL)
      _ = await exited.wait(for: Self.signalGrace)
    }
    throw CommandRunnerError.timedOut(process.executableURL?.lastPathComponent ?? "process")
  }
}

/// A one-shot event: set from any thread, awaited by one task at a time, optionally for a limited time.
private final class Latch: Sendable {
  private struct State {
    var isSet = false
    var waiter: CheckedContinuation<Bool, Never>?
  }

  private let state = Mutex(State())

  func set() {
    take(setting: true)?.resume(returning: true)
  }

  /// True once the latch is set; false when `timeout` passes first.
  func wait(for timeout: Duration?) async -> Bool {
    await withCheckedContinuation { continuation in
      let waiting = state.withLock { state in
        guard !state.isSet else { return false }
        state.waiter = continuation
        return true
      }
      guard waiting else {
        continuation.resume(returning: true)
        return
      }
      if let timeout {
        // A wait that ended early leaves this timer to find no waiter.
        Task { [weak self] in
          try? await Task.sleep(for: timeout)
          self?.take(setting: false)?.resume(returning: false)
        }
      }
    }
  }

  private func take(setting: Bool) -> CheckedContinuation<Bool, Never>? {
    state.withLock { state in
      state.isSet = state.isSet || setting
      defer { state.waiter = nil }
      return state.waiter
    }
  }
}
