import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import XCTest

/// Replays the same offsets and live frames through the actual inbox in a local test window.
final nonisolated class InboxScrollPerformanceTests: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    executionTimeAllowance = 5 * 60
  }

  @MainActor func testScrollWithEightySessionsAndLiveUpdates() throws {
    let suite = "inbox-scroll-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: InMemoryHostRecordStore(), defaults: defaults,
      pushKeys: nil
    )
    let store = HostStore()
    let date = Date(timeIntervalSince1970: 1_795_858_200)
    let sessions = (0 ..< 80).map { index in
      SessionSummary(
        id: "agent-\(index)", title: "Task \(index)", agent: "codex", source: "fixture",
        cwd: "/repos/project-\(index % 8)", state: .working, statusSource: .hook,
        updatedAt: date.addingTimeInterval(-Double(index))
      )
    }
    store.apply(.snapshot(seq: 1, sessions: sessions))
    store.setConnection(.live)
    let connection = HostConnection(store: store, deviceId: "fixture", makeTransport: DemoHost().transportFactory())
    model.setHosts([HostLink(id: "fixture", record: nil, demoProfile: nil, store: store, connection: connection)])

    let inbox = InboxView()
      .environment(model)
      .environment(PushCoordinator(defaults: defaults))
      .defaultAppStorage(defaults)
    let (window, scroll) = try mount(inbox) { $0.contentSize.height > $0.bounds.height * 2 }
    defer { window.isHidden = true }
    let options = XCTMeasureOptions()
    options.iterationCount = 3
    var sequence: UInt64 = 1
    measure(metrics: [XCTClockMetric(), XCTCPUMetric()], options: options) {
      sequence += 1
      store.apply(.snapshot(seq: sequence, sessions: sessions))
      for step in 0 ..< 80 {
        let distance = CGFloat(min(step, 79 - step) * 52)
        scroll.setContentOffset(CGPoint(x: 0, y: distance - scroll.adjustedContentInset.top), animated: false)
        if step.isMultiple(of: 4) {
          var updated = sessions[step / 4]
          updated.inboxRow = InboxRow(lastActivityAt: date, activityLine: "Running check \(step)")
          sequence += 1
          store.apply(.sessionUpdated(seq: sequence, session: updated))
        }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0 / 120))
      }
    }
    XCTAssertEqual(store.sessions["agent-19"]?.inboxRow?.activityLine, "Running check 76")
  }

  /// Hold the native viewport between pages and move it back. This exercises the card's geometry
  /// callback before any idle transition, separately from the UI test's real swipe and relaunch.
  @MainActor func testTodayDotsFollowTheViewportBeforeSettlement() async throws {
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      try await checkMidpoint(direction: direction)
    }
  }

  @MainActor private func checkMidpoint(direction: LayoutDirection) async throws {
    let suite = "today-scroll-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(TodayPage.today.rawValue, forKey: "todayCardPage")
    let progress = TodayPagerProgress()
    defaults.set(true, forKey: InboxStorageKey.todayCardExpanded)
    let card = TodayCard(
      stats: nil, statsReceivedAt: nil, earnings: Earnings(
        currency: "NOK", todayAmount: 20, weekAmount: 40, monthAmount: 80, currentHourlyRate: 0,
        activeRepoCount: 0, asOf: .now, daemonReachable: true
      ), earningsReceivedAt: .now, progress: progress
    )
    let (window, scroll) = try mount(card.defaultAppStorage(defaults).environment(\.layoutDirection, direction)) {
      $0.bounds.width > 0 && abs($0.contentSize.width - 2 * $0.bounds.width) <= 1
    }
    defer { window.isHidden = true }
    for fraction: CGFloat in [0.5, 0.25, 0] {
      try await holdViewport(scroll, at: fraction, direction: direction, progress: progress)
      XCTAssertEqual(defaults.string(forKey: "todayCardPage"), "today")
    }
  }

  @MainActor private func holdViewport(
    _ scroll: UIScrollView, at fraction: CGFloat, direction: LayoutDirection, progress: TodayPagerProgress
  ) async throws {
    let physical = direction == .rightToLeft ? 1 - fraction : fraction
    let deadline = ContinuousClock.now + .seconds(60)
    var target: CGFloat
    repeat {
      let first = -scroll.adjustedContentInset.left
      let last = scroll.contentSize.width - scroll.bounds.width + scroll.adjustedContentInset.right
      target = first + physical * (last - first)
      if abs(scroll.contentOffset.x - target) > 0.5 {
        // A cold layout can restore the saved page after our first move. Hold the native input
        // at the requested offset. Only inspect the dots on a later poll with the viewport there.
        scroll.setContentOffset(CGPoint(x: target, y: 0), animated: false)
      } else if let reported = progress.fraction, abs(reported - fraction) <= 0.01 {
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    } while ContinuousClock.now < deadline
    XCTAssertEqual(scroll.contentOffset.x, target, accuracy: 0.5)
    XCTAssertEqual(try XCTUnwrap(progress.fraction), fraction, accuracy: 0.01)
  }

  @MainActor private func mount(
    _ content: some View,
    matching: (UIScrollView) -> Bool
  ) throws -> (UIWindow, UIScrollView) {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let controller = UIHostingController(rootView: content)
    window.rootViewController = controller
    window.isHidden = false
    let deadline = Date(timeIntervalSinceNow: 5)
    var found: UIScrollView?
    repeat {
      window.layoutIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      found = scrollView(in: controller.view, matching: matching)
    } while found == nil && Date() < deadline
    return try (window, XCTUnwrap(found, "Expected a scrollable fixture"))
  }

  @MainActor private func scrollView(in view: UIView, matching: (UIScrollView) -> Bool) -> UIScrollView? {
    if let scroll = view as? UIScrollView, matching(scroll) {
      return scroll
    }
    for child in view.subviews {
      if let scroll = scrollView(in: child, matching: matching) {
        return scroll
      }
    }
    return nil
  }
}
