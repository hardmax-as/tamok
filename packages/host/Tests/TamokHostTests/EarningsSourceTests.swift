import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(1)))
struct EarningsSourceTests {
  struct Harness {
    let source: EarningsSource
    let daemon: FakeNjunis
    let clock: TestClock
    let token: LockedValue<String?>
  }

  func harness(token: String? = "test-token") -> Harness {
    let windows = EarningsWindows.starting(at: NjunisFixture.now, calendar: NjunisFixture.utc)
    let daemon = FakeNjunis(windows: windows)
    let clock = TestClock(NjunisFixture.now)
    let tokenBox = LockedValue<String?>(token)
    let client = NjunisClient(
      location: NjunisLocation(
        baseURL: URL(string: "http://127.0.0.1:41920") ?? URL(fileURLWithPath: "/"),
        tokenPath: "/nonexistent/daemon-token"
      ),
      transport: daemon,
      readToken: { [tokenBox] _ in tokenBox.value }
    )
    let source = EarningsSource(
      client: client,
      configuration: .init(calendar: NjunisFixture.utc),
      now: { [clock] in clock.now }
    )
    return Harness(source: source, daemon: daemon, clock: clock, token: tokenBox)
  }

  @Test func unsupportedVersionStopsBeforeReadingReports() async {
    let h = harness()
    h.daemon.mode = .body(Data(#"{"apiVersion":2}"#.utf8))
    await h.source.poll()
    #expect(h.daemon.requests.map(\.path) == ["/healthz"])
    #expect(await h.source.subscribe().current == .earningsUnsupported(apiVersion: 2))
    h.daemon.mode = .fixtures
    await h.source.poll()
    #expect(await h.source.latest?.hoursToday == 2.25)
  }

  @Test func pollingDoesNotPrintCredentialsOrAmounts() async throws {
    let output = try await #require(
      processExitsWith: .success, observing: [\.standardOutputContent, \.standardErrorContent]
    ) {
      let h = EarningsSourceTests().harness(token: "private-fixture-bearer")
      await h.source.poll()
      h.daemon.mode = .body(Data("private-fixture-error-body".utf8))
      await h.source.poll()
    }
    let logs = try #require(String(bytes: output.standardOutputContent + output.standardErrorContent, encoding: .utf8))
    for marker in ["private-fixture-bearer", "private-fixture-error-body", "2350", "1875"] {
      #expect(!logs.contains(marker))
    }
  }

  @Test func noTokenFileMeansOnlyPublicHealthChecksAndNoEarnings() async {
    let h = harness(token: nil)
    let subscription = await h.source.subscribe()
    await h.source.poll()
    await h.source.poll()
    await h.source.poll()
    await h.source.poll()
    #expect(h.daemon.requests.allSatisfy { $0.path == "/healthz" && $0.bearer == nil })
    #expect(await h.source.latest == nil)
    #expect(await h.source.lastError == .notInstalled)
    #expect(subscription.current == nil)
  }

  @Test func aDaemonThatNeverAnsweredSendsNothing() async {
    let h = harness()
    h.daemon.mode = .down
    for _ in 0 ..< 5 {
      await h.source.poll()
    }
    #expect(await h.source.latest == nil)
    #expect(await h.source.lastError == .unreachable)
    #expect(await h.source.consecutiveFailures == 0)
  }

  @Test func subscribersGetTheCurrentValueAndChanges() async throws {
    let h = harness()
    await h.source.poll()
    await h.source.historyTask?.value
    let subscription = await h.source.subscribe()
    guard case let .earnings(value) = subscription.current else { Issue.record("Missing earnings"); return }
    #expect(value.todayAmount == 2350)
    #expect(value.hoursToday == 2.25)
    #expect(value.hoursWeek == 6)
    #expect(value.perRepo?.today.last == .init(name: "notes", hours: 0.25, amounts: [:]))
    #expect(value.perRepo?.week.first == .init(name: "example-app", hours: 4, amounts: ["NOK": 5000]))
    #expect(value.perClient?.first == .init(
      name: "Example Client",
      amount: 1875,
      currency: "NOK",
      hours: 1.5,
      currentHourlyRate: 1250
    ))
    // Agents keep working: the next poll is published even though the fixture numbers did not move.
    h.clock.advance(15)
    await h.source.poll()
    var iterator = subscription.stream.makeAsyncIterator()
    let next = try #require(await iterator.next())
    guard case let .earnings(next) = next else { Issue.record("Missing update"); return }
    #expect(next.asOf == NjunisFixture.now.addingTimeInterval(15))
    #expect(next.currentHourlyRate == 2200)
  }

  @Test func windowTotalsIncludeFreshDayEarningsBetweenHistoryReads() async throws {
    let h = harness()
    await h.source.poll()
    await h.source.historyTask?.value
    let changed = try Fixture.text("synthetic/njunis/roi-today.json")
      .replacingOccurrences(of: "1875", with: "2000")
    let status = try Fixture.data("synthetic/njunis/status.json")
    let summary = try Fixture.data("real/njunis/summary-today.json")
    h.daemon.mode = try .body(mergeJSON(mergeJSON(status, summary), Data(changed.utf8)))
    h.clock.advance(15)
    await h.source.poll()
    let value = await h.source.latest
    #expect(value?.todayAmount == 2475)
    #expect(value?.weekAmount == 6075)
    #expect(value?.monthAmount == 20775)
    #expect(h.daemon.requests.filter { $0.window == .history }.count == 3)
  }

  @Test func idleAndUnchangedIsNotRepublished() async throws {
    let h = harness()
    // One body that satisfies both shapes: no active sessions, and today's rows for every /roi window.
    let idleStatus = Data(#"{"generatedAt":1795795200000,"activeSessions":[],"totalMs":0,"breakdown":[]}"#.utf8)
    let roi = try Fixture.data("synthetic/njunis/roi-today.json")
    h.daemon.mode = try .body(mergeJSON(idleStatus, roi))
    await h.source.poll()
    await h.source.historyTask?.value
    let subscription = await h.source.subscribe()
    #expect(await h.source.latest?.currentHourlyRate == 0)
    h.clock.advance(15)
    await h.source.poll()
    h.clock.advance(15)
    await h.source.poll()
    await h.source.unsubscribe(subscription.id)
    var received: [Earnings] = []
    for await value in subscription.stream {
      if case let .earnings(earnings) = value {
        received.append(earnings)
      }
    }
    #expect(received.isEmpty)
  }

  @Test func threeFailuresMarkTheDaemonUnreachableOnceThenRecovery() async {
    let h = harness()
    await h.source.poll()
    await h.source.historyTask?.value
    let subscription = await h.source.subscribe()
    h.daemon.mode = .statusDown
    await h.source.poll()
    await h.source.poll()
    #expect(await h.source.latest?.daemonReachable == true)
    await h.source.poll()
    await h.source.poll()
    #expect(await h.source.lastError == .unreachable)
    h.daemon.mode = .fixtures
    await h.source.poll()
    await h.source.unsubscribe(subscription.id)
    var received: [Earnings] = []
    for await value in subscription.stream {
      if case let .earnings(earnings) = value {
        received.append(earnings)
      }
    }
    #expect(received.map(\.daemonReachable) == [false, true])
    #expect(received.first?.currentHourlyRate == 0)
    #expect(received.first?.activeRepos?.isEmpty == true)
    #expect(received.first?.perClient?.allSatisfy { $0.currentHourlyRate == nil } == true)
    #expect(received.first?.todayAmount == 2350)
    #expect(received.last?.currentHourlyRate == 2200)
  }

  @Test func anUnexpectedShapeCountsAsAFailure() async {
    let h = harness()
    h.daemon.mode = .body(Data(#"{"rows":[{"repo":"x"}]}"#.utf8))
    await h.source.poll()
    #expect(await h.source.lastError == .unexpectedShape)
  }

  @Test func fixtureDaemonTicksUpWithTime() async throws {
    let clock = TestClock(NjunisFixture.now)
    let client = NjunisClient(
      location: NjunisLocation(baseURL: URL(fileURLWithPath: "/fixture"), tokenPath: "fixture"),
      transport: FixtureNjunisTransport(
        started: NjunisFixture.now,
        calendar: NjunisFixture.utc,
        now: { clock.now }
      ),
      readToken: { _ in "fixture" }
    )
    let source = EarningsSource(
      client: client,
      configuration: .init(calendar: NjunisFixture.utc),
      now: { clock.now }
    )
    await source.poll()
    await source.historyTask?.value
    let first = try #require(await source.latest)
    clock.advance(3600)
    await source.poll()
    let second = try #require(await source.latest)
    #expect(first.currentHourlyRate == 2200)
    #expect(first.todayAmount < first.weekAmount && first.weekAmount < first.monthAmount)
    #expect(abs(second.todayAmount - first.todayAmount - 2200) < 0.01)
  }

  private func mergeJSON(_ lhs: Data, _ rhs: Data) throws -> Data {
    let left = try #require(try JSONSerialization.jsonObject(with: lhs) as? [String: Any])
    let right = try #require(try JSONSerialization.jsonObject(with: rhs) as? [String: Any])
    return try JSONSerialization.data(withJSONObject: left.merging(right) { first, _ in first })
  }
}

/// The earnings frame over a real WebSocket: after the snapshot, and absent without the integration.
@Suite(.timeLimit(.minutes(1)))
struct EarningsFrameTests {
  @Test func earningsFollowTheSnapshot() async throws {
    let source = EarningsSource(client: FixtureNjunisTransport.client())
    await source.poll()
    let host = try await TestHost.start(earnings: source)
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    guard case .snapshot = try await client.receive() else {
      Issue.record("expected the snapshot first")
      return
    }
    guard case let .earnings(earnings) = try await client.receive() else {
      Issue.record("expected earnings right after the snapshot")
      return
    }
    #expect(earnings.currency == "NOK")
    #expect(earnings.currentHourlyRate == 2200)
  }

  @Test func noIntegrationMeansNoEarningsFrame() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    guard case .snapshot = try await client.receive() else {
      Issue.record("expected the snapshot first")
      return
    }
    try await client.send(.ping(nonce: 7))
    // Everything up to the pong (the host status comes first): no earnings frame was queued in between.
    let frames = try await client.receive { $0.last?.pongNonce == 7 }
    #expect(!frames.contains {
      if case .earnings = $0 {
        true
      } else {
        false
      }
    })
  }
}
