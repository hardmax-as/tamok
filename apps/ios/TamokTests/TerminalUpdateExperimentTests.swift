#if DEBUG && canImport(SwiftTerm)
  @testable import Tamok
  import TamokProtocol
  import Testing
  import UIKit

  @Suite(.timeLimit(.minutes(5)))
  @MainActor
  struct TerminalUpdateExperimentTests {
    private final class PowerPolicy {
      var lowPower = false
      var reduced = false
    }

    @Test func switchingPowerPolicyFlushesTheLatestGridAndReleasesFrameRequests() throws {
      let view = TerminalScreenContainer()
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let controller = UIViewController()
      window.rootViewController = controller
      window.isHidden = false
      defer { window.isHidden = true }
      view.frame = controller.view.bounds
      controller.view.addSubview(view)
      let policy = PowerPolicy()
      let driver = TerminalUpdateExperiment(view: view) { (policy.lowPower, policy.reduced) }
      view.experiment = driver
      driver.configure(enabled: false, recording: false)
      let link = try #require(driver.link)
      #expect(!driver.canSchedule && !link.isEnabled)
      driver.configure(enabled: true, recording: false)
      #expect(driver.canSchedule && !link.requiresContinuousUpdates)

      let first = ScreenSnapshot(sessionId: "fixture", columns: 40, rows: 2, vt: "first", capturedAt: Date())
      var latest = first
      latest.vt = "latest"
      view.show(first)
      view.show(latest)
      #expect(driver.pending == latest)
      #expect(link.isEnabled)
      #expect(link.requiresContinuousUpdates)
      #expect(link.preferredFrameRateRange.maximum == Float(scene.screen.maximumFramesPerSecond))
      // UIKit may decline an option on this device. Compare with the same requests made directly.
      let requested = UIUpdateLink(view: view)
      requested.wantsLowLatencyEventDispatch = true
      requested.wantsImmediatePresentation = true
      requested.isEnabled = true
      defer { requested.isEnabled = false }
      #expect(link.wantsImmediatePresentation == requested.wantsImmediatePresentation)
      #expect(link.wantsLowLatencyEventDispatch == requested.wantsLowLatencyEventDispatch)
      policy.lowPower = true
      driver.updateAttachment()
      #expect(!driver.canSchedule && driver.pending == nil && !link.isEnabled)
      #expect(view.terminal.visibleRowsText(0 ..< 1) == ["latest"])
      #expect(!link.requiresContinuousUpdates && !link.wantsImmediatePresentation && !link.wantsLowLatencyEventDispatch)
      policy.lowPower = false
      policy.reduced = true
      view.show(first)
      #expect(!driver.canSchedule && driver.pending == nil)
      #expect(view.terminal.visibleRowsText(0 ..< 1) == ["first"])
      policy.reduced = false
      view.removeFromSuperview()
      #expect(!driver.canSchedule && driver.link == nil)
    }

    @Test func mountedRendererRecordsAMarkedEchoInBothModesAndReturnsToIdle() async throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let controller = UIViewController()
      window.rootViewController = controller
      window.isHidden = false
      defer { window.isHidden = true }
      var baselineEcho: Data?
      let hideCursor = "\u{1B}[?25l"
      for linked in [false, true] {
        let view = TerminalScreenContainer()
        view.frame = controller.view.bounds
        controller.view.addSubview(view)
        defer { view.removeFromSuperview() }
        let driver = TerminalUpdateExperiment(view: view) { (false, false) }
        view.experiment = driver
        driver.configure(enabled: linked, recording: true)
        let trace = try #require(driver.trace)
        var screen = ScreenSnapshot(
          sessionId: "fixture", columns: 40, rows: 4, vt: hideCursor + "TAM188 0", capturedAt: Date()
        )
        view.show(screen)
        try await wait {
          trace.events.contains { $0.kind == .frame } && view.terminal.visibleRowsText(0 ..< 1) == ["TAM188 0"]
        }
        let beforeEcho = pixels(of: view.terminal)
        driver.keyDispatched(.one)
        screen.vt = hideCursor + "TAM188 1"
        view.show(screen)
        try await wait { trace.events.contains { $0.kind == .frame && $0.sample == 1 && $0.linked == linked } }
        try await wait { driver.link?.requiresContinuousUpdates == false }
        #expect(driver.link?.wantsImmediatePresentation == false)
        #expect(driver.link?.preferredFrameRateRange == .default)
        let afterEcho = pixels(of: view.terminal)
        #expect(afterEcho != beforeEcho)
        if linked {
          #expect(afterEcho == baselineEcho)
        } else {
          baselineEcho = afterEcho
        }
      }
    }

    private func pixels(of view: UIView) -> Data {
      UIGraphicsImageRenderer(bounds: view.bounds).pngData { view.layer.render(in: $0.cgContext) }
    }

    private func wait(sourceLocation: SourceLocation = #_sourceLocation, until ready: () -> Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(60)
      while !ready(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      try #require(ready(), sourceLocation: sourceLocation)
    }

    @Test func traceRequiresThePreparedEchoAndASubsequentDraw() {
      let trace = TerminalFrameTrace(renders: 0)
      trace.key(.one, currentRow: "private row", linked: true, now: 1)
      #expect(trace.events.isEmpty)
      trace.key(.one, currentRow: "TAM188 0   ", linked: true, now: 2)
      trace.prepared(row: "another frame", renders: 0)
      trace.afterUpdate(renders: 1, presentation: 2.02, linked: true, now: 2.01)
      trace.prepared(row: "TAM188 1   ", renders: 1)
      trace.afterUpdate(renders: 1, presentation: 2.03, linked: true, now: 2.02)
      trace.afterUpdate(renders: 2, presentation: 2.04, linked: true, now: 2.03)
      trace.afterUpdate(renders: 3, presentation: 2.05, linked: true, now: 2.04)
      #expect(trace.events.map(\.sample) == [1, 0, 1, 0])
      let csv = TerminalFrameTrace.csv(trace.events)
      #expect(!csv.contains("private") && !csv.contains("TAM188"))
    }
  }
#endif
