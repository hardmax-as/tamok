import Foundation
import Synchronization
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Retry on the connection screens: a tap shows at once, ends in a result, and never restarts a running attempt.
@Suite(.timeLimit(.minutes(5)))
struct ConnectionRetryTests {
  /// A host that refuses the socket (`error`), or accepts it and stays silent until the test answers.
  private actor Transport: HostTransport {
    private let error: ConnectionError?
    private let frames = FrameQueue<Result<ServerFrame, ConnectionError>>()

    init(error: ConnectionError?) {
      self.error = error
    }

    func connect() async throws(ConnectionError) {
      if let error {
        throw error
      }
    }

    func send(_: ClientFrame) async throws(ConnectionError) {}

    func receive() async throws(ConnectionError) -> ServerFrame {
      guard let next = await frames.next() else { throw .closed }
      return try next.get()
    }

    func close() async {
      await frames.close()
    }

    func push(_ result: Result<ServerFrame, ConnectionError>) async {
      await frames.push(result)
    }
  }

  private final nonisolated class Made: Sendable {
    let all = Mutex<[Transport]>([])
  }

  /// One machine whose first attempt is refused; every later one waits for the test.
  private final class Machine {
    let store = HostStore()
    let connection: HostConnection
    let retry: ConnectionRetry
    private let made: Made

    init(shownFor: Duration = .milliseconds(50)) {
      let made = Made()
      self.made = made
      let connection = HostConnection(
        store: store, deviceId: "phone",
        configuration: .init(backoffBase: .seconds(60), backoffMax: .seconds(60), jitter: false)
      ) {
        made.all.withLock { all in
          let transport = Transport(error: all.isEmpty ? .transport("timed out") : nil)
          all.append(transport)
          return transport
        }
      }
      self.connection = connection
      retry = ConnectionRetry(store: store, shownFor: shownFor) { await connection.retryNow(forceSnapshot: true) }
    }

    var attempts: Int {
      made.all.withLock { $0.count }
    }

    func answer(_ result: Result<ServerFrame, ConnectionError>) async {
      await made.all.withLock { $0.last }?.push(result)
    }

    /// Out of reach, with the next attempt a minute away.
    func start() async throws {
      await connection.start()
      try #require(await ConnectionRetryTests.eventually { self.retry.attempt.isWaiting })
    }
  }

  private static func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  @Test func aTapShowsConnectingAtOnceAndThenTheMachineIsLive() async throws {
    let machine = Machine()
    try await machine.start()
    machine.retry.tap()
    #expect(machine.retry.attempt.isRunning, "before the connection has done anything")
    #expect(machine.retry.attempt.failure == "Connection problem: timed out.")
    try #require(await Self.eventually { machine.attempts == 2 })
    await machine.answer(.success(.snapshot(seq: 1, sessions: [])))
    #expect(await Self.eventually { machine.store.connection == .live && machine.retry.attempt == .none })
    await machine.connection.stop()
  }

  @Test func aTapThatFailsSaysWhyAndWhatHappensNext() async throws {
    let machine = Machine()
    try await machine.start()
    machine.retry.tap()
    try #require(await Self.eventually { machine.attempts == 2 })
    await machine.answer(.failure(.transport("connection reset")))
    #expect(await Self.eventually { machine.retry.attempt.isWaiting })
    #expect(machine.retry.attempt.failure == "Connection problem: connection reset.")
    #expect(machine.retry.attempt.nextStep(at: Date())?.hasPrefix("Trying again in ") == true)
    await machine.connection.stop()
  }

  @Test func repeatedTapsStartOneAttempt() async throws {
    let machine = Machine()
    try await machine.start()
    for _ in 0 ..< 5 {
      machine.retry.tap()
      try await Task.sleep(for: .milliseconds(30))
    }
    #expect(machine.attempts == 2, "the first refusal and one attempt for five taps")
    await machine.answer(.success(.snapshot(seq: 1, sessions: [])))
    #expect(await Self.eventually { machine.store.connection == .live })
    #expect(machine.attempts == 2)
    await machine.connection.stop()
  }

  /// A refusal can come back within a millisecond; the tap still has to be seen.
  @Test func aRefusalStaysOnScreenAsConnectingForAMoment() async throws {
    let store = HostStore()
    let waiting = ConnectionAttempt.waiting(until: Date() + 60, reason: "Connection problem: connection refused")
    store.setConnection(.reconnecting(since: Date(), attempt: 1), attempt: waiting)
    let retry = ConnectionRetry(store: store, shownFor: .milliseconds(400)) {}
    retry.tap()
    try await Task.sleep(for: .milliseconds(50))
    #expect(retry.attempt.isRunning)
    #expect(await Self.eventually { retry.attempt == waiting })
  }

  @Test func aSlowAttemptCanBeReplaced() async {
    let store = HostStore()
    store.setConnection(
      .connecting, attempt: .running(since: Date() - ConnectionAttempt.slowAfter, lastFailure: nil)
    )
    var taps = 0
    let retry = ConnectionRetry(store: store, shownFor: .zero) { taps += 1 }
    retry.tap()
    #expect(await Self.eventually { taps == 1 })
    store.setConnection(.idle)
  }
}

/// The words of the connecting and can't-reach screens.
@Suite(.timeLimit(.minutes(5)))
struct InboxConnectionStatusTests {
  private let now = Date(timeIntervalSince1970: 1_796_558_400)

  private func status(
    _ state: ConnectionState, _ attempts: [ConnectionAttempt], name: String = "studio"
  ) -> InboxConnectionStatus {
    InboxConnectionStatus.make(name: name, state: state, attempts: attempts, now: now)
  }

  @Test func connectingOffersRetryOnlyWhenItTakesLong() {
    let young = status(.connecting, [.running(since: now - 3, lastFailure: nil)])
    #expect(young == InboxConnectionStatus(title: "Connecting to studio…", symbol: nil, action: .none))
    let slow = status(.connecting, [.running(since: now - 12, lastFailure: nil)])
    #expect(slow.title == young.title)
    #expect(slow.message ==
      "This is taking longer than usual. Check that the machine is awake and on Tailscale.")
    #expect(slow.action == .retry)
  }

  @Test func outOfReachSaysWhyAndWhatHappensNext() {
    let state = ConnectionState.reconnecting(since: now, attempt: 1)
    let waiting = status(state, [.waiting(until: now + 8, reason: "Connection problem: timed out")])
    #expect(waiting.title == "Can't reach studio")
    #expect(waiting.message ==
      "Connection problem: timed out. Check that the machine is awake and on Tailscale.")
    #expect(waiting.next == "Trying again in 8 s.")
    #expect(waiting.action == .retry)

    let running = status(state, [.running(since: now, lastFailure: "Connection problem: timed out")])
    #expect(running.title == waiting.title && running.message == waiting.message, "only the button and its line change")
    #expect(running.action == .connecting)
    #expect(running.next == "Connecting now.")
  }

  /// The state keeps the reason "Network unavailable" until the host answers, but the network is back.
  @Test func theFirstAttemptAfterANetworkLossDoesNotBlameTheNetwork() {
    let status = status(
      .offline(since: now, reason: "Network unavailable"), [.running(since: now, lastFailure: nil)]
    )
    #expect(status.message == "Check that the machine is awake and on Tailscale.")
    #expect(status.action == .connecting)
  }

  @Test func withoutANetworkThereIsNothingToRetry() {
    let status = status(.offline(since: now, reason: "Network unavailable"), [.noNetwork])
    #expect(status.title == "No network")
    #expect(status.action == .none && status.next == nil)
  }

  @Test func severalMachinesShareOneScreen() {
    let state = ConnectionState.offline(since: now, reason: "x")
    let late = ConnectionAttempt.waiting(until: now + 20, reason: "x")
    let soon = ConnectionAttempt.waiting(until: now + 4, reason: "y")
    let waiting = status(state, [late, soon], name: "your machines")
    #expect(waiting.title == "Can't reach your machines")
    #expect(waiting.message == "None of your machines answered. Check that they are awake and on Tailscale.")
    #expect(waiting.next == "Trying again in 4 s.", "the one that starts first")
    let running = status(state, [late, .running(since: now, lastFailure: nil)], name: "your machines")
    #expect(running.action == .connecting)
  }
}
