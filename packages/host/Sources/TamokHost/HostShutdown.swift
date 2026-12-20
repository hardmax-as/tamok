import Dispatch
import Foundation
import Hummingbird
import HummingbirdWebSocket
import Synchronization

/// How `serve` ends on SIGTERM or SIGINT (TAM-169): within `bound`, whatever the server is still waiting on.
///
/// launchd (`launchctl kickstart -k`, logout) and `scripts/e2e` send SIGTERM and then wait. Hummingbird's
/// WebSocket-upgrade server waits without a deadline for the first request head on every accepted connection
/// (hummingbird-websocket 2.8.1, `HTTP1WebSocketUpgradeChannel.handle`), and neither task cancellation nor a
/// graceful shutdown ends that wait. One client that connected and sent nothing kept a fixture host running
/// until it was killed. So the exit no longer waits for the server: `stop` says goodbye to clients, releases
/// held hooks and lets requests in flight finish for a bounded time, the audit log settles, and the process exits.
/// If any of that hangs, the watchdog settles the audit log and exits at `bound`.
///
/// Signals are handled on this object's own queue and the watchdog runs there too, so neither needs the main
/// queue or a free thread in Swift's cooperative pool. Nothing here signals another process: agents and keepers
/// keep running (a managed keeper is in its own session, `setsid` in `prototypes/keeper-m0/io.c`).
final class ServeShutdown: Sendable {
  static let bound: Duration = .seconds(5)

  let bound: Duration
  private let queue = DispatchQueue(label: "tamok.shutdown", qos: .userInitiated)
  private let begun = Mutex(false)
  private let exited = Mutex(false)
  private let log: @Sendable (String) -> Void
  private let exit: @Sendable (Int32) -> Void

  init(
    bound: Duration = ServeShutdown.bound,
    log: @escaping @Sendable (String) -> Void,
    exit: @escaping @Sendable (Int32) -> Void = { PlatformC.exit($0) }
  ) {
    self.bound = bound
    self.log = log
    self.exit = exit
  }

  /// Handles `signals` from now on. Keep the returned sources for as long as they should stay handled.
  func trap(
    _ signals: [Int32],
    settle: @escaping @Sendable () -> Void,
    stop: @escaping @Sendable () async -> Void
  ) -> [any DispatchSourceSignal] {
    signals.map { number in
      signal(number, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
      let name = number == SIGINT ? "SIGINT" : number == SIGTERM ? "SIGTERM" : "signal \(number)"
      source.setEventHandler { [self] in
        begin(name, settle: settle, stop: stop)
      }
      source.resume()
      return source
    }
  }

  /// Runs `stop`, then `settle`, and exits 0. Exits 1 after `settle` if `stop` has not returned within `bound`.
  /// Only the first call does anything.
  func begin(_ reason: String, settle: @escaping @Sendable () -> Void, stop: @escaping @Sendable () async -> Void) {
    guard begun.withLock({ begun in
      defer { begun = true }
      return !begun
    }) else { return }
    let started = ContinuousClock.now
    log("tamok-host: \(reason) received; stopping")
    queue.asyncAfter(deadline: .now() + .milliseconds(Self.milliseconds(bound))) { [self] in
      finish(1, "tamok-host: did not stop within \(Self.milliseconds(bound)) ms; exiting", settle)
    }
    Task { [self] in
      await stop()
      queue.async { [self] in
        finish(0, "tamok-host: stopped after \(Self.milliseconds(.now - started)) ms", settle)
      }
    }
  }

  /// Never returns once `begin` has run: the process then ends in `finish`. Returns at once otherwise.
  func awaitExitIfStopping() async {
    while begun.withLock({ $0 }) {
      try? await Task.sleep(for: .seconds(60))
    }
  }

  private static func milliseconds(_ duration: Duration) -> Int {
    Int(duration / .milliseconds(1))
  }

  private func finish(_ code: Int32, _ message: String, _ settle: () -> Void) {
    guard exited.withLock({ exited in
      defer { exited = true }
      return !exited
    }) else { return }
    settle()
    log(message)
    exit(code)
  }
}

/// Runs `work` and answers whether it finished within `limit`. Unlike a task group, it never waits for work that
/// ignores cancellation: such work is left to finish, or never finish, on its own.
func finishes(within limit: Duration, _ work: @escaping @Sendable () async -> Void) async -> Bool {
  let answer = FirstAnswer()
  return await withCheckedContinuation { continuation in
    answer.set(continuation)
    Task {
      await work()
      answer.resume(true)
    }
    Task {
      try? await Task.sleep(for: limit)
      answer.resume(false)
    }
  }
}

private final class FirstAnswer: Sendable {
  private let slot = Mutex<CheckedContinuation<Bool, Never>?>(nil)

  func set(_ continuation: CheckedContinuation<Bool, Never>) {
    slot.withLock { $0 = continuation }
  }

  func resume(_ value: Bool) {
    slot.withLock { $0.take() }?.resume(returning: value)
  }
}

/// The listening sockets of one server run. `stop()` closes them, so the host accepts nothing new while the
/// requests it is answering finish.
final class ServerListeners: Sendable {
  private struct State {
    var closes: [@Sendable () -> Void] = []
    var stopped = false
    var onStop: [@Sendable () -> Void] = []
  }

  private let state = Mutex(State())

  var isStopped: Bool {
    state.withLock(\.stopped)
  }

  /// Called once each server listens, with how to close its listening socket. One that starts listening after
  /// `stop()` is closed at once.
  func listening(close: @escaping @Sendable () -> Void) {
    let stopped = state.withLock { state in
      if !state.stopped {
        state.closes.append(close)
      }
      return state.stopped
    }
    if stopped {
      close()
    }
  }

  /// Runs `action` when the listeners close (at once when they already have).
  func whenStopped(_ action: @escaping @Sendable () -> Void) {
    let stopped = state.withLock { state in
      if !state.stopped {
        state.onStop.append(action)
      }
      return state.stopped
    }
    if stopped {
      action()
    }
  }

  func stop() {
    let (closes, actions) = state.withLock { state in
      defer {
        state.stopped = true
        state.closes = []
        state.onStop = []
      }
      return (state.closes, state.onStop)
    }
    closes.forEach { $0() }
    actions.forEach { $0() }
  }
}

/// The open client WebSockets (`/v1/ws` and `/v1/terminal`), so a stopping host can close each with going away.
actor OpenSockets {
  static let reason = "host stopping"
  private var closers: [UUID: @Sendable () async -> Void] = [:]
  private var closing = false

  /// Registers `outbound` until `closed(_:)`. A socket that opens while the host stops is closed at once.
  func opened(_ outbound: WebSocketOutboundWriter) -> UUID {
    let id = UUID()
    let close: @Sendable () async -> Void = { try? await outbound.close(.goingAway, reason: Self.reason) }
    if closing {
      Task { await close() }
    } else {
      closers[id] = close
    }
    return id
  }

  func closed(_ id: UUID) {
    closers[id] = nil
  }

  /// Sends every open socket a going-away close frame and waits, at most `limit`, until each was written.
  func closeAll(within limit: Duration) async {
    closing = true
    let pending = Array(closers.values)
    closers.removeAll()
    _ = await finishes(within: limit) {
      await withTaskGroup(of: Void.self) { group in
        for close in pending {
          group.addTask { await close() }
        }
      }
    }
  }
}
