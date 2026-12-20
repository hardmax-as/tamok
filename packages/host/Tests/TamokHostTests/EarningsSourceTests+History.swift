import Foundation
@testable import TamokHost
import Testing

extension EarningsSourceTests {
  @Test func slowMonthDoesNotDelayTheLiveDay() async throws {
    let h = harness()
    h.daemon.mode = .slowMonth
    let poll = Task { await h.source.poll() }
    for _ in 0 ..< 40 {
      if await h.source.latest != nil {
        break
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(await h.source.latest?.todayAmount == 2350)
    #expect(await h.source.latest?.currentHourlyRate == 2200)
    await poll.value
    #expect(await h.source.latest?.unavailablePeriods?.contains(.month) == true)
    h.clock.advance(15)
    await h.source.poll()
    #expect(await h.source.latest?.asOf == h.clock.now)
    #expect(await h.source.latest?.daemonReachable == true)
    await h.source.historyTask?.value
    #expect(await h.source.latest?.monthAmount == 20650)
    #expect(await h.source.latest?.unavailablePeriods == nil)
    await h.source.stop()
  }

  @Test func liveReadsRotateTheTokenWhileHistoricalWindowsStayCached() async {
    let h = harness()
    await h.source.poll()
    await h.source.historyTask?.value
    h.token.value = "rotated-token"
    h.clock.advance(15)
    await h.source.poll()
    let requests = h.daemon.requests
    let live = requests.filter { $0.window == .live }
    let history = requests.filter { $0.window == .history }
    let paths = ["/healthz", "/status", "/roi", "/report/summary"]
    #expect(live.map(\.path) == paths + paths)
    #expect(history.map(\.path) == ["/roi", "/report/summary", "/roi"])
    let windows = h.daemon.windows
    #expect(history.map(\.from) == [windows.week, windows.week, windows.month].map(NjunisClient.milliseconds))
    #expect(live[2].from == NjunisClient.milliseconds(windows.today))
    #expect(history[0].to == NjunisClient.milliseconds(NjunisFixture.now))
    #expect(live[0].bearer == nil)
    #expect(live[1].bearer == "test-token")
    #expect(live[5].bearer == "rotated-token")
  }

  @Test func historyTimeoutKeepsCachedAmountsAndTheStatusRate() async {
    let h = harness()
    await h.source.poll()
    await h.source.historyTask?.value
    let first = await h.source.latest
    h.daemon.mode = .historyTimeout
    for _ in 0 ..< 3 {
      h.clock.advance(300)
      await h.source.poll()
      await h.source.historyTask?.value
    }
    let value = await h.source.latest
    #expect(value?.daemonReachable == true)
    #expect(value?.weekAmount == first?.weekAmount && value?.monthAmount == 20650)
    #expect(value?.hoursWeek == 6)
    #expect(value?.currentHourlyRate == 2200)
    #expect(await h.source.consecutiveFailures == 0)
    #expect(h.daemon.requests.filter { $0.window == .history }.count == 12)
  }
}
