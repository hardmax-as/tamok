import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

/// Retry and what the app says around it: which attempt runs, why the last one failed and when the next one starts.
@Suite(.timeLimit(.minutes(5)))
struct ConnectionAttemptTests {
  private final nonisolated class Clock: Sendable {
    private let time = Mutex(Date(timeIntervalSince1970: 1_000_000))

    var now: Date {
      time.withLock { $0 }
    }

    func advance(_ seconds: TimeInterval) {
      time.withLock { time in time += seconds }
    }
  }

  private let clock = Clock()
  private let store = HostStore()

  private func connection(_ factory: FakeHostFactory, backoff: Duration = .seconds(60)) -> HostConnection {
    let clock = clock
    return HostConnection(
      store: store, deviceId: "phone",
      configuration: .init(backoffBase: backoff, backoffMax: backoff, jitter: false),
      now: { clock.now }, makeTransport: factory.make
    )
  }

  /// A host that accepts the socket and says nothing until the test delivers a frame.
  private func silent() -> FakeHostFactory {
    FakeHostFactory { _ in (nil, { _ in [] }) }
  }

  @Test func tapsWhileAnAttemptRunsLeaveItRunning() async throws {
    let factory = silent()
    let connection = connection(factory)
    await connection.start()
    try #require(await eventually { await factory.all.first?.sent.isEmpty == false })
    #expect(store.attempt == .running(since: clock.now, lastFailure: nil))
    clock.advance(ConnectionAttempt.slowAfter - 1)
    let client = ConnectionHostClient(connection: connection)
    for _ in 0 ..< 5 {
      await connection.retryNow(forceSnapshot: true)
      await client.reconnect()
    }
    await connection.ensureConnectedAfterForeground(fromBackground: false)
    let first = factory.all[0]
    await first.deliver(.snapshot(seq: 3, sessions: []))
    #expect(await eventually { store.connection == .live && store.lastSeq == 3 })
    #expect(store.attempt == .none)
    #expect(factory.all.count == 1)
    await connection.stop()
  }

  @Test func aTapReplacesAnAttemptThatHasBecomeSlow() async throws {
    let factory = silent()
    let connection = connection(factory)
    await connection.start()
    try #require(await eventually { await factory.all.first?.sent.isEmpty == false })
    clock.advance(ConnectionAttempt.slowAfter)
    #expect(store.attempt.isSlow(at: clock.now))
    await connection.retryNow()
    try #require(await eventually { factory.all.count == 2 })
    #expect(await factory.all[0].closed)
    #expect(await eventually { store.attempt == .running(since: clock.now, lastFailure: nil) })
    // The replacement is young, so the next tap leaves it alone.
    await connection.retryNow()
    try await Task.sleep(for: .milliseconds(100))
    #expect(factory.all.count == 2)
    await connection.stop()
  }

  @Test func aFailureSaysWhyAndWhenTheNextAttemptStartsAndATapStartsItAtOnce() async throws {
    let factory = FakeHostFactory { index in
      (index == 0 ? .transport("timed out") : nil, { _ in [] })
    }
    let connection = connection(factory)
    await connection.start()
    let reason = "Connection problem: timed out"
    let waiting = ConnectionAttempt.waiting(until: clock.now + 60, reason: reason)
    try #require(await eventually { store.attempt == waiting })
    await connection.retryNow(forceSnapshot: true)
    try #require(await eventually { factory.all.count == 2 })
    // The state still says the data is old; the attempt says that something happens.
    #expect(await eventually { store.attempt == .running(since: clock.now, lastFailure: reason) })
    #expect(store.connection.staleSince == clock.now)
    await factory.all[1].fail(.transport("connection reset"))
    #expect(await eventually {
      store.attempt == .waiting(until: clock.now + 60, reason: "Connection problem: connection reset")
    })
    await connection.stop()
    #expect(store.attempt == .none)
  }

  @Test func withoutANetworkNoAttemptIsPromised() async {
    let paths = AsyncStream<HostNetworkPath>.makeStream()
    let factory = silent()
    let connection = HostConnection(
      store: store, deviceId: "phone", pathUpdates: { paths.stream }, makeTransport: factory.make
    )
    await connection.start()
    paths.continuation.yield(HostNetworkPath(route: .unavailable, quality: .unknown))
    #expect(await eventually { store.attempt == .noNetwork })
    await connection.stop()
  }

  /// Back on a network after a second route change, the old backoff still runs. The app says when the next attempt
  /// starts, and a tap does not wait for it.
  @Test func aNetworkThatReturnsDuringBackoffOffersRetryAgain() async throws {
    let paths = AsyncStream<HostNetworkPath>.makeStream()
    func move(to interface: String?) {
      let route = interface.map { HostNetworkPath.Route.available(interfaces: [$0], gateways: []) }
      paths.continuation.yield(HostNetworkPath(route: route ?? .unavailable, quality: .unknown))
    }
    let factory = FakeHostFactory { _ in (.transport("timed out"), { _ in [] }) }
    let connection = HostConnection(
      store: store, deviceId: "phone", configuration: .init(backoffBase: .seconds(30), jitter: false),
      pathUpdates: { paths.stream }, makeTransport: factory.make
    )
    move(to: "en0")
    await connection.start()
    try #require(await eventually { store.attempt.isWaiting })
    move(to: "pdp_ip0")
    try #require(await eventually { factory.all.count == 2 && store.attempt.isWaiting })
    move(to: nil)
    try #require(await eventually { store.attempt == .noNetwork })
    move(to: "en0")
    #expect(await eventually { store.attempt.isWaiting })
    #expect(store.attempt.failure == "Connection problem: timed out.")
    #expect(factory.all.count == 2, "the backoff still holds for attempts that start by themselves")
    await connection.retryNow()
    #expect(await eventually { factory.all.count == 3 })
    await connection.stop()
  }

  @Test func sentences() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let waiting = ConnectionAttempt.waiting(until: now + 7.2, reason: "Connection problem: timed out")
    #expect(waiting.failure == "Connection problem: timed out.")
    #expect(waiting.nextStep(at: now) == "Trying again in 8 s.")
    #expect(waiting.nextStep(at: now + 60) == "Trying again in 1 s.", "never zero or less")
    let running = ConnectionAttempt.running(since: now, lastFailure: "The connection to the host closed.")
    #expect(running.failure == "The connection to the host closed.")
    #expect(running.nextStep(at: now) == "Connecting now.")
    #expect(running.nextStep(at: now + 10) == "This is taking longer than usual.")
    #expect(ConnectionAttempt.none.nextStep(at: now) == nil)
  }

  /// "Reconnecting…" is only said while an attempt runs, and Retry is only offered when a tap would do something.
  @Test func thePillFollowsTheAttempt() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    func pill(_ state: ConnectionState, _ attempt: ConnectionAttempt, at time: Date) -> ConnectionPill {
      ConnectionPill.make(
        state: state, pairedName: "m", hostStatus: nil, latency: nil, isDemo: false, attempt: attempt, now: time
      )
    }
    let state = ConnectionState.reconnecting(since: now, attempt: 1)
    let waiting = pill(state, .waiting(until: now + 8, reason: "Connection problem: timed out"), at: now)
    #expect(waiting.status == "Can't reach")
    #expect(waiting.note == "Connection problem: timed out. Trying again in 8 s.")
    #expect(waiting.showsRetry && !waiting.isConnecting)

    let attempt = ConnectionAttempt.running(since: now, lastFailure: "Connection problem: timed out")
    let running = pill(state, attempt, at: now)
    #expect(running.status == "Reconnecting…")
    #expect(running.note == "Connection problem: timed out. Connecting now.")
    #expect(running.showsRetry && running.isConnecting)
    #expect(!pill(state, attempt, at: now + 10).isConnecting, "a slow attempt can be replaced")

    let first = ConnectionAttempt.running(since: now, lastFailure: nil)
    #expect(!pill(.connecting, first, at: now).showsRetry)
    #expect(pill(.connecting, first, at: now + 10).showsRetry)

    let offline = pill(.offline(since: now, reason: "Network unavailable"), .noNetwork, at: now)
    #expect(offline.status.hasPrefix("Lost since "))
    #expect(offline.note == "This device has no network. Tamok reconnects when it is back.")
    #expect(!offline.showsRetry)
  }
}
