import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Last-activity labels (TAM-39), the connection pill (TAM-21) and latency from ping/pong.
@Suite(.timeLimit(.minutes(5)))
struct ActivityTimeFormatTests {
  static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Oslo") ?? .current
    return calendar
  }()

  /// 2026-11-28 10:30 in Oslo.
  static let now = Date(timeIntervalSince1970: 1_795_858_200)

  func label(_ secondsAgo: TimeInterval, _ state: SessionState = .idle) -> String {
    ActivityTimeFormat.label(
      lastActivity: Self.now.addingTimeInterval(-secondsAgo), state: state, now: Self.now, calendar: Self.calendar
    )
  }

  @Test func nowWhileWorkingOrWaiting() {
    #expect(label(7200, .working) == "now")
    #expect(label(7200, .needsYou(reason: .permission)) == "now")
    #expect(label(20) == "now")
  }

  @Test func minutesThenClockThenYesterdayThenDate() {
    #expect(label(12 * 60) == "12 min")
    #expect(label(59 * 60) == "59 min")
    // 10:30 − 3 h 28 min = 07:02 the same day.
    #expect(label(3 * 3600 + 28 * 60) == "07:02")
    // 10:30 − 12 h 16 min = 22:14 yesterday.
    #expect(label(12 * 3600 + 16 * 60) == "yesterday 22:14")
    #expect(label(3 * 86400) == "25 Nov")
    #expect(label(400 * 86400) == "24 Oct 2025")
  }

  @Test func completedShellUsesTheInboxMessageTime() throws {
    let now = try Date("2026-12-02T10:00:03Z", strategy: .iso8601)
    let lastMessage = try Date("2026-11-29T10:00:02Z", strategy: .iso8601)
    var session = Fixtures.session("shell", .idle)
    session.updatedAt = now
    session.inboxRow = InboxRow(lastActivityAt: lastMessage)
    let label = ActivityTimeFormat.label(
      lastActivity: ActivityTimeFormat.lastActivity(of: session),
      state: session.state,
      now: now,
      calendar: Self.calendar
    )
    #expect(label == "29 Nov")
  }

  @Test func futureTimestampsShowNow() {
    #expect(label(-300) == "now")
  }

  @Test func inboxOrderUsesLastActivityWithinAGroup() {
    var older = Fixtures.session("older", .idle, age: 0)
    older.inboxRow = InboxRow(lastActivityAt: Date(timeIntervalSince1970: 1_000_000 - 7200))
    var newer = Fixtures.session("newer", .idle, age: 60)
    newer.inboxRow = InboxRow(lastActivityAt: Date(timeIntervalSince1970: 1_000_000 - 120))
    // updatedAt alone (a metadata write) would put "older" first.
    #expect(InboxOrder.sorted([older, newer]).map(\.id) == ["newer", "older"])
  }
}

@Suite(.timeLimit(.minutes(5)))
struct ConnectionPillTests {
  static let status = HostStatus(
    hostName: "Example's MacBook Pro",
    power: HostPower(onACPower: false, batteryPercent: 64, charging: false),
    asOf: Date()
  )

  @Test func liveShowsHostLatencyAndPower() {
    let pill = ConnectionPill.make(
      state: .live, pairedName: "macbook-pro-5", hostStatus: Self.status, latency: .milliseconds(42), isDemo: false
    )
    #expect(pill.tone == .live)
    #expect(pill.title == "Example's MacBook Pro", "the host's current name wins over the name stored at pairing")
    #expect(pill.status == "Live")
    #expect(pill.latency == "42 ms")
    #expect(pill.power == "Battery 64 %")
    #expect(pill.powerSymbol == "battery.75percent")
    #expect(!pill.showsRetry)
    #expect(pill.accessibilityLabel == "Example's MacBook Pro, Live, 42 ms, Battery 64 %")
  }

  @Test func powerVariants() {
    func power(_ value: HostPower?) -> (String?, String?) {
      let status = HostStatus(hostName: "m", power: value, asOf: Date())
      let pill = ConnectionPill.make(state: .live, pairedName: "m", hostStatus: status, latency: nil, isDemo: false)
      return (pill.power, pill.powerSymbol)
    }
    let full = HostPower(onACPower: true, batteryPercent: 100, charging: false)
    #expect(power(full) == ("Power adapter · 100 %", "powerplug.fill"))
    let charging = HostPower(onACPower: true, batteryPercent: 41, charging: true)
    #expect(power(charging) == ("Charging 41 %", "battery.100percent.bolt"))
    #expect(power(HostPower(onACPower: true, batteryPercent: nil, charging: nil)) == (
      "Power adapter",
      "powerplug.fill"
    ))
    #expect(power(HostPower(onACPower: false, batteryPercent: 8, charging: false)) == (
      "Battery 8 %",
      "battery.0percent"
    ))
    #expect(power(nil) == (nil, nil))
  }

  @Test func latencyFormats() {
    #expect(ConnectionPill.latencyText(.microseconds(300)) == "<1 ms")
    #expect(ConnectionPill.latencyText(.milliseconds(87)) == "87 ms")
    #expect(ConnectionPill.latencyText(.milliseconds(1450)) == "1.4 s")
  }

  /// A dropped host must be impossible to miss: its own tone, the time it was last seen, a retry.
  @Test func droppedHostIsObvious() {
    let since = Date(timeIntervalSince1970: 1_795_858_200)
    let pill = ConnectionPill.make(
      state: .offline(since: since, reason: "The connection to the host closed."),
      pairedName: "macbook-pro-5", hostStatus: Self.status, latency: .milliseconds(42), isDemo: false
    )
    #expect(pill.tone == .dropped)
    #expect(pill.status.hasPrefix("Lost since "))
    #expect(pill.latency == nil, "no stale latency while dropped")
    #expect(pill.power == nil, "no stale power while dropped")
    #expect(pill.note == "The connection to the host closed. Showing the last known state.")
    #expect(pill.showsRetry)
    let reconnecting = ConnectionPill.make(
      state: .reconnecting(since: since, attempt: 1), pairedName: "m", hostStatus: nil, latency: nil, isDemo: false
    )
    #expect(reconnecting.tone == .dropped)
    #expect(reconnecting.status == "Reconnecting…")
    #expect(reconnecting.title == "m")
  }

  @Test func demoAndUnpaired() {
    let demo = ConnectionPill.make(state: .live, pairedName: "Demo host", hostStatus: nil, latency: nil, isDemo: true)
    #expect(demo.status == "Live · demo")
    #expect(demo.note == "Simulated host on this phone. Nothing is sent anywhere.")
    let unpaired = ConnectionPill.make(
      state: .unauthorized, pairedName: "m", hostStatus: nil, latency: nil, isDemo: false
    )
    #expect(unpaired.tone == .dropped)
    #expect(unpaired.status == "Not paired")
    #expect(!unpaired.showsRetry)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct HostStatusStoreTests {
  @Test func storeKeepsASanitizedHostStatus() {
    let store = HostStore()
    let long = String(repeating: "n", count: 500)
    store.apply(.hostStatus(HostStatus(
      hostName: long, power: HostPower(onACPower: false, batteryPercent: 150, charging: false), asOf: Date()
    )))
    #expect(store.hostStatus?.hostName.count == 64)
    #expect(store.hostStatus?.power?.batteryPercent == nil)
    store.setLatency(.milliseconds(30))
    #expect(store.latency == .milliseconds(30))
    store.reset()
    #expect(store.hostStatus == nil)
    #expect(store.latency == nil)
  }

  @Test func storeCapsTheActivityLine() {
    let store = HostStore()
    var session = Fixtures.session("a", .working)
    session.inboxRow = InboxRow(activityLine: String(repeating: "x", count: 1000))
    store.apply(.snapshot(seq: 1, sessions: [session]))
    #expect(store.sessions["a"]?.inboxRow?.activityLine?.count == WireLimits.maxActivityCharacters)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct LatencyTests {
  /// The round trip of a ping is measured from send to the matching pong.
  @Test func latencyIsThePingPongRoundTrip() async throws {
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        if case .hello = frame {
          return [.snapshot(seq: 1, sessions: [])]
        }
        return [] // pongs are delivered by hand below
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "device-1", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    #expect(await eventually { store.connection == .live })
    let transport = try #require(factory.all.first)
    let nonce = try #require(await transport.sent.compactMap { frame -> UInt64? in
      if case let .ping(nonce) = frame {
        return nonce
      }
      return nil
    }.last)
    // An unknown nonce is ignored.
    await transport.deliver(.pong(nonce: nonce &+ 100))
    try await Task.sleep(for: .milliseconds(60))
    #expect(store.latency == nil)
    await transport.deliver(.pong(nonce: nonce))
    #expect(await eventually { store.latency != nil })
    let latency = try #require(store.latency)
    #expect(latency >= .milliseconds(60))
    #expect(latency < .seconds(3))
    await connection.stop()
  }
}

@Suite(.timeLimit(.minutes(5)))
struct DemoInboxRowTests {
  @Test func demoRowsCarryActivityPRAndHostStatus() async throws {
    let store = HostStore()
    let host = DemoHost(stepDelay: .zero)
    let transport = DemoRowTransport(host: host, store: store)
    let connection = HostConnection(store: store, deviceId: "demo", configuration: Fixtures.fast) { transport }
    await connection.start()
    #expect(await eventually { store.connection == .live && store.hostStatus != nil && store.latency != nil })
    #expect(store.hostStatus?.power?.batteryPercent == 82)
    #expect(store.sessions["demo-parser"]?.inboxRow?.activityLine == "$ `swift test --filter ConfigParserTests`")
    #expect(store.sessions["demo-auth"]?.inboxRow?.activityLine == "awaiting permission · Run the test suite")
    #expect(store.sessions["demo-auth"]?.inboxRow?.pullRequest?.number == 128)
    #expect(store.sessions["demo-notes"]?.inboxRow?.activityLine == nil)
    #expect(store.sessions["demo-notes"]?.inboxRow?.lastActivityAt != nil)
    // Allow → working with the command as the line → done with no line.
    try await connection.answer(permissionId: "perm-auth-1", decision: .allow, sessionId: "demo-auth")
    // Force a late observer: the command has already cleared before we inspect the transition.
    try #require(await eventually { store.sessions["demo-auth"]?.state == .done })
    let working = try #require(transport.rowBeforeCompletion)
    #expect(working.state == .working)
    #expect(working.inboxRow?.activityLine == "$ npm test -- --watch=false")
    let finishedRow = try #require(store.sessions["demo-auth"]?.inboxRow)
    #expect(finishedRow.activityLine == nil)
    await connection.stop()
  }

  /// Observe the connected state before dropping the host, even when the observer is delayed.
  @Test(arguments: [Duration.zero, .milliseconds(500)])
  func demoHostCanDrop(observationDelay: Duration) async {
    let store = HostStore()
    let host = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: host.transportFactory()
    )
    await connection.start()
    try? await Task.sleep(for: observationDelay)
    #expect(await eventually(timeout: .seconds(10)) { store.connection == .live && store.sessions.count == 5 })
    // A fixed drop timer can expire before a slow runner observes `.live`.
    await host.drop()
    #expect(await eventually(timeout: .seconds(10)) {
      if case .offline = store.connection {
        true
      } else {
        false
      }
    })
    #expect(store.sessions.count == 5, "the last known rows stay visible")
    await connection.stop()
  }
}

/// Records the inbox row from the store before the completion frame replaces it.
@MainActor
private final class DemoRowTransport: HostTransport {
  private let demo: DemoTransport
  private let store: HostStore
  private(set) var rowBeforeCompletion: SessionSummary?

  init(host: DemoHost, store: HostStore) {
    demo = DemoTransport(host: host)
    self.store = store
  }

  func connect() async throws(ConnectionError) {
    try await demo.connect()
  }

  func send(_ frame: ClientFrame) async throws(ConnectionError) {
    try await demo.send(frame)
  }

  func receive() async throws(ConnectionError) -> ServerFrame {
    let frame = try await demo.receive()
    if case let .sessionUpdated(_, session) = frame, session.id == "demo-auth", session.state == .done {
      // HostConnection applies each frame before requesting the next one.
      rowBeforeCompletion = store.sessions[session.id]
    }
    return frame
  }

  func close() async {
    await demo.close()
  }
}
