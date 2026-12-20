import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// TAM-45: the reader finds the real files' shapes in their real places (read-only), the source fans
/// changes out, and the opt-in notifier pushes through the existing sender with a generic visible alert.
@Suite(.timeLimit(.minutes(5)))
struct UsageLimitsSourceTests {
  static let calendar = TodayLedgerTests.calendar
  /// Half an hour after the Claude fixture's fetch, before the Codex fixture's reset.
  static let now = UsageLimitParserTests.claudeFetched.addingTimeInterval(30 * 60)

  static func reader(_ directory: TempDirectory) -> UsageLimitsReader {
    UsageLimitsReader(configuration: .init(
      claudeConfigFile: directory.url.appending(path: "home/.claude.json"),
      codexDirectory: directory.url.appending(path: "home/.codex"),
      calendar: calendar
    ))
  }

  @Test func readsBothAgentsFromTheirFilesWithoutChangingThem() throws {
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    let claude = try Fixture.data("real/claude/claude-usage-cache.json")
    let claudeFile = try directory.write("home/.claude.json", claude)
    let rollout = try Fixture.data("real/codex/rollout-rate-limits.jsonl")
    // The newest rollout has no token_count yet; the reader falls back to the next one.
    _ = try directory.write("home/.codex/sessions/2026/11/27/rollout-a.jsonl", rollout, modified: Self.now - 3600)
    _ = try directory.write("home/.codex/sessions/2026/11/27/rollout-b.jsonl", "{}\n", modified: Self.now - 60)
    let old = Self.now - 86400 * 17
    _ = try directory.write("home/.codex/sessions/2026/11/10/rollout-old.jsonl", rollout, modified: old)
    let before = BoundedFile.stat(claudeFile.path)

    let limits = Self.reader(directory).read(now: Self.now)
    #expect(limits.windows.map(\.id) == ["claude:weekly_all", "claude:weekly_scoped:Fable", "codex:codex:primary"])
    #expect(limits.windows.map(\.percentUsed) == [37, 7, 21])
    #expect(try Data(contentsOf: claudeFile) == claude)
    #expect(BoundedFile.stat(claudeFile.path) == before)
  }

  @Test func missingFilesGiveNoRowsAndAStaleCacheGivesUnknown() throws {
    let directory = try TempDirectory()
    defer { directory.cleanup() }
    #expect(Self.reader(directory).read(now: Self.now).windows.isEmpty)
    _ = try directory.write("home/.claude.json", Fixture.data("real/claude/claude-usage-cache.json"))
    let stale = Self.reader(directory).read(now: Self.now.addingTimeInterval(2 * 3600))
    #expect(stale.windows.allSatisfy { $0.agent == "claude" && $0.percentUsed == nil })
  }

  @Test func claudeConfigDirIsHonouredWhenTheUserSetIt() {
    let custom = UsageLimitsReader.Configuration.defaultClaudeConfigFile(environment: ["CLAUDE_CONFIG_DIR": "/tmp/x"])
    #expect(custom.path == "/tmp/x/.claude.json")
    let home = UsageLimitsReader.Configuration.defaultClaudeConfigFile(environment: [:])
    #expect(home.lastPathComponent == ".claude.json")
  }

  @Test func theSourcePublishesOnlyChanges() async {
    let window = UsageLimitAlertTests.window(40)
    let source = UsageLimitsSource(now: { Self.now }, read: { UsageLimits(windows: [window], asOf: $0) })
    let subscription = await source.subscribe()
    #expect(subscription.current == nil)
    await source.poll()
    await source.poll()
    #expect(await source.latest?.windows == [window])
    var iterator = subscription.stream.makeAsyncIterator()
    #expect(await iterator.next()?.windows == [window])
    await source.unsubscribe(subscription.id)
  }

  @Test func historyRetainsOneReadingPerQuarterHourAndStartsFreshTomorrow() async {
    let clock = TestClock(Calendar.current.startOfDay(for: Self.now))
    let source = UsageLimitsSource(now: { clock.now }, read: { time in
      UsageLimits(windows: [UsageLimitAlertTests.window(40)], asOf: time)
    })
    await source.poll()
    clock.advance(60)
    await source.poll()
    #expect(await source.latest?.windows.first?.history == nil)
    clock.advance(900)
    await source.poll()
    #expect(await source.latest?.windows.first?.history?.count == 2)
    clock.advance(86400)
    await source.poll()
    #expect(await source.latest?.windows.first?.history == nil)
  }

  @Test func theNotifierPushesAGenericVisibleAlertWithTheDetailSealed() async throws {
    let clock = TestClock(UsageLimitAlertTests.start)
    let transport = FakePushTransport()
    let (store, _) = try await PushFixtures.store()
    let sender = PushSender(devices: store, client: PushFixtures.client(transport, clock: clock))
    let notifier = UsageLimitNotifier(hostName: "test-mac", sender: sender, now: { clock.now }, log: { _ in })
    var window = UsageLimitAlertTests.window(70)
    window.model = "Secret-Model"
    #expect(await notifier.handle(UsageLimits(windows: [window], asOf: clock.now)) == 0)
    window.percentUsed = 83
    clock.advance(60)
    #expect(await notifier.handle(UsageLimits(windows: [window], asOf: clock.now)) == 1)
    let request = try #require(transport.requests.first)
    let json = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    let alert = (json["aps"] as? [String: Any])?["alert"] as? [String: Any]
    #expect(alert?["title"] as? String == "Codex weekly limit at 80 %")
    #expect(alert?["body"] as? String == "on test-mac")
    let body = try #require(String(bytes: request.body, encoding: .utf8))
    #expect(!body.contains("Secret-Model"), "the model name travels only sealed")
  }

  @Test func windowNamesAndResetTexts() {
    #expect(PushPayload.windowName(minutes: 300) == "5-hour")
    #expect(PushPayload.windowName(minutes: 10080) == "weekly")
    #expect(PushPayload.windowName(minutes: 2880) == "2-day")
    #expect(PushPayload.windowName(minutes: nil) == "usage")
    let now = UsageLimitAlertTests.start
    #expect(PushPayload.resetText(from: now, to: now + (4 * 86400 + 20 * 3600)) == "4 d 20 h")
    #expect(PushPayload.resetText(from: now, to: now + 3 * 3600 + 300) == "3 h 5 min")
  }

  @Test func backsOffWhenIdleAndWakesImmediatelyForSubscribersOrActiveConsumers() async throws {
    let polls = Mutex(0)
    let activeConsumer = Mutex(false)
    let source = UsageLimitsSource(
      pollInterval: .milliseconds(30),
      idlePollInterval: .seconds(10),
      now: { Self.now },
      read: { time in
        polls.withLock { $0 += 1 }
        return UsageLimits(windows: [UsageLimitAlertTests.window(40)], asOf: time)
      }
    )
    await source.setNeedsActivePolling { activeConsumer.withLock { $0 } }
    await source.start()
    defer { Task { await source.stop() } }

    // Wait for initial poll, then verify idle backoff prevents frequent polling.
    let initialDeadline = ContinuousClock.now + .seconds(2)
    while polls.withLock({ $0 }) < 1, ContinuousClock.now < initialDeadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(polls.withLock { $0 } == 1)
    try await Task.sleep(for: .milliseconds(140))
    #expect(polls.withLock { $0 } == 1)

    // Subscribing wakes the idle sleep promptly and switches to the active pollInterval.
    let sub = await source.subscribe()
    let subDeadline = ContinuousClock.now + .seconds(2)
    while polls.withLock({ $0 }) < 3, ContinuousClock.now < subDeadline {
      try await Task.sleep(for: .milliseconds(15))
    }
    #expect(polls.withLock { $0 } >= 3)
    await source.unsubscribe(sub.id)

    // Background consumer (limit alerts or quota-guarded automations) keeps active cadence without subscribers.
    let beforeBackground = polls.withLock { $0 }
    activeConsumer.withLock { $0 = true }
    await source.wakePolling()
    let bgDeadline = ContinuousClock.now + .seconds(2)
    while polls.withLock({ $0 }) < beforeBackground + 2, ContinuousClock.now < bgDeadline {
      try await Task.sleep(for: .milliseconds(15))
    }
    #expect(polls.withLock { $0 } >= beforeBackground + 2)
  }
}
