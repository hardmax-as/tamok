import Foundation
import TamokProtocol

/// Turns read ahead of a pushed terminal loop. Waiting for one never consumes it, so a park can race
/// the next turn without losing it. A client may have at most one turn and one wake outstanding.
actor TerminalInbox {
  static let limit = 2
  private var turns: [TerminalTurn] = []
  private var failure: (any Error)?
  private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

  func deliver(_ turn: TerminalTurn) {
    guard failure == nil else { return }
    if turns.count < Self.limit {
      turns.append(turn)
    } else {
      failure = SourceError.stalePrompt
    }
    resumeWaiters()
  }

  func fail(_ error: any Error) {
    if failure == nil {
      failure = error
    }
    resumeWaiters()
  }

  /// Returns once a turn or a failure is waiting, or when the caller is cancelled.
  func arrival() async {
    guard turns.isEmpty, failure == nil else { return }
    let id = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume()
        } else {
          waiters[id] = continuation
        }
      }
    } onCancel: {
      Task { await self.cancelWaiter(id) }
    }
  }

  func take() async throws -> TerminalTurn {
    while true {
      if !turns.isEmpty {
        return turns.removeFirst()
      }
      if let failure {
        throw failure
      }
      try Task.checkCancellation()
      await arrival()
    }
  }

  private func cancelWaiter(_ id: UUID) {
    waiters.removeValue(forKey: id)?.resume()
  }

  private func resumeWaiters() {
    let pending = waiters.values
    waiters.removeAll()
    for waiter in pending {
      waiter.resume()
    }
  }
}

/// The pushed exchange on one terminal socket (TAM-163). Every turn, including an empty park and a
/// wake, passes `check` (device, instance, grant, rate and audit) before the terminal is touched.
/// The host sends an update only in answer to a turn, so a slow client holds at most one, plus a
/// park answer that crossed its wake. Changes made meanwhile coalesce into the next snapshot.
struct TerminalPush {
  struct Timing {
    /// How long an input turn waits for its echo before answering unchanged.
    var echo: Duration = .milliseconds(16)
    /// The least time between two snapshots of a parked turn: one display refresh.
    var spacing: Duration = .milliseconds(16)
    /// A parked turn is answered unchanged after this long, which keeps both watchdogs fed.
    var park: Duration = .seconds(1)
  }

  let terminal: any InteractiveTerminal
  let inbox: TerminalInbox
  let check: @Sendable (TerminalTurn) async throws -> Void
  let send: @Sendable (TerminalUpdate) async throws -> Void
  var timing = Timing()

  private enum Event { case changed, idle, wake }
  private enum Park { case answer(TerminalGrid?), woken }

  func run() async throws {
    try await check(TerminalTurn(ticket: UUID(), input: Data()))
    var previous = try await snapshot()
    var taken = ContinuousClock.now
    var expected = UUID()
    // A parked ticket whose wake may still arrive after the park was answered.
    var crossed: UUID?
    try await send(TerminalUpdate(ticket: expected, grid: previous, push: true))
    while !Task.isCancelled {
      let turn = try await inbox.take()
      var grid: TerminalGrid?
      var woke = false
      if turn.ticket == expected, turn.wake != true {
        crossed = nil
        try await check(turn)
        if turn.input.isEmpty {
          switch try await park(after: previous, taken: &taken) {
          case let .answer(changed):
            grid = changed
            crossed = turn.ticket
          case .woken:
            // The client woke the park. Its wake is the turn for this update.
            let wake = try await inbox.take()
            guard wake.ticket == turn.ticket else { throw SourceError.stalePrompt }
            grid = try await answer(wake, after: previous, taken: &taken)
            woke = true
          }
        } else {
          grid = try await echo(after: previous, taken: &taken)
        }
      } else {
        // Only one wake for the last parked ticket may cross the answer to its park.
        guard turn.ticket == crossed else { throw SourceError.stalePrompt }
        crossed = nil
        grid = try await answer(turn, after: previous, taken: &taken)
        woke = true
      }
      if let grid {
        previous = grid
      }
      expected = UUID()
      try await send(TerminalUpdate(ticket: expected, grid: grid, push: true, wake: woke ? true : nil))
    }
  }

  private func answer(_ wake: TerminalTurn, after previous: TerminalGrid, taken: inout ContinuousClock.Instant)
    async throws -> TerminalGrid?
  {
    guard wake.wake == true, !wake.input.isEmpty else { throw SourceError.stalePrompt }
    try await check(wake)
    return try await echo(after: previous, taken: &taken)
  }

  private func snapshot() async throws -> TerminalGrid {
    let grid = try await terminal.screen()
    guard grid.isSupported else { throw SourceError.notSupported }
    return grid
  }

  /// The changed grid once the echo lands, or nil when the window passes unchanged.
  private func echo(after previous: TerminalGrid, taken: inout ContinuousClock.Instant) async throws
    -> TerminalGrid?
  {
    let deadline = ContinuousClock.now + timing.echo
    while try await terminal.change(until: deadline) {
      let grid = try await snapshot()
      taken = .now
      if grid != previous {
        return grid
      }
    }
    if let checked = terminal.consumeCheckedGrid(), checked.isSupported, checked != previous {
      taken = .now
      return checked
    }
    return nil
  }

  /// Answers with the next changed grid, or unchanged (nil) at the park limit, unless a wake comes first.
  private func park(after previous: TerminalGrid, taken: inout ContinuousClock.Instant) async throws -> Park {
    let deadline = ContinuousClock.now + timing.park
    while true {
      switch try await raceWake({ try await terminal.change(until: deadline) ? .changed : .idle }) {
      case .wake: return .woken
      case .idle: return .answer(nil)
      case .changed: break
      }
      // Coalesce: a flood of changes costs one snapshot per display refresh.
      let next = min(taken + timing.spacing, deadline)
      if next > .now {
        let paced = try await raceWake {
          try await Task.sleep(until: next, clock: .continuous)
          return .changed
        }
        if paced == .wake {
          return .woken
        }
      }
      // A snapshot is never cancelled, so its reply cannot be left behind on the terminal socket.
      let grid = try await snapshot()
      taken = .now
      if grid != previous {
        return .answer(grid)
      }
      if ContinuousClock.now >= deadline {
        return .answer(nil)
      }
    }
  }

  private func raceWake(_ wait: @escaping @Sendable () async throws -> Event) async throws -> Event {
    try await withThrowingTaskGroup(of: Event.self) { group in
      group.addTask { try await wait() }
      group.addTask {
        await inbox.arrival()
        return .wake
      }
      defer { group.cancelAll() }
      guard let first = try await group.next() else { throw CancellationError() }
      return first
    }
  }
}
