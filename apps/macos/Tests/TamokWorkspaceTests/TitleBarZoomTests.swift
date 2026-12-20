import AppKit
import SwiftUI
import TamokClient
@testable import TamokWorkspace
import Testing

/// Double-clicking empty title-bar space zooms the window once, and the zoomed frame stays (TAM-178). The window is
/// the Workspace's own view with its SwiftUI toolbar, shown briefly at the screen's corner because zooming needs a
/// screen. The clicks go through `NSApplication.sendEvent`, so AppKit's own title-bar handling sees them. The tests
/// run one at a time, and the window has no close button, so a stray click can never close it.
///
/// AppKit's title-bar mouse handling stops the run loop it runs in when its window move ends. An app's `NSApp.run`
/// simply runs the loop again, but the test runner's main loop then returns and the process exits as if every test
/// had passed. So events and waits here run in nested run-loop passes (`spin`), which absorb that stop. AppKit also
/// ignores every second synthetic title-bar double-click, because the window move it starts for a synthetic event
/// never really begins; `doubleClickTitleBar` tries a second time when the first changes nothing.
@MainActor
@Suite(.timeLimit(.minutes(5)), .serialized)
struct TitleBarZoomTests {
  final class Zooms: NSObject, NSWindowDelegate {
    var targets: [CGFloat] = []

    func windowShouldZoom(_: NSWindow, toFrame newFrame: NSRect) -> Bool {
      targets.append(newFrame.width)
      return true
    }
  }

  /// The test zooms only when the system setting is Zoom (the default), so it never minimises a window or depends on
  /// a person's choice.
  nonisolated static var systemZooms: Bool {
    let defaults = UserDefaults.standard
    return [nil, "Maximize"].contains(defaults.string(forKey: "AppleActionOnDoubleClick"))
      && !defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick") && NSScreen.main != nil
  }

  @Test(.enabled(if: systemZooms))
  func doubleClickZoomsOnceAndASecondRestores() async throws {
    let suite = "tamok.zoom." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let (window, zooms) = try await show(Workspace(defaults: defaults))
    defer { close(window) }
    let original = window.frame

    try await doubleClickTitleBar(window)
    #expect(zooms.targets.count == 1, "one double-click asked to zoom \(zooms.targets.count) times")
    #expect(window.isZoomed && window.frame.width > original.width, "the zoom did not stick: \(window.frame)")

    try await doubleClickTitleBar(window)
    #expect(zooms.targets.count == 2, "one double-click asked to zoom \(zooms.targets.count - 1) times")
    #expect(!window.isZoomed && window.frame == original, "a second double-click did not restore \(original)")
  }

  /// One double-click on empty title-bar space above the terminals, tried a second time only when AppKit ignored the
  /// first synthetic one. Either way the window must change at most once.
  private func doubleClickTitleBar(_ window: NSWindow) async throws {
    let zoomed = window.isZoomed
    try await doubleClick(at: titleBar(window), in: window)
    if window.isZoomed == zoomed {
      try await doubleClick(at: titleBar(window), in: window)
    }
  }

  /// The tab bar's empty space acts as title bar; a double-click on a tab only selects it.
  @Test(.enabled(if: systemZooms))
  func tabBarEmptySpaceZoomsButATabKeepsItsClicks() async throws {
    let suite = "tamok.zoom." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let workspace = Workspace(defaults: defaults)
    workspace.layout.select(HostSessionKey(hostId: "ridge", sessionId: "review"))
    let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let previous = NSApplication.shared.accessibilityAttributeValue(enhanced) as? Bool ?? false
    NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced)
    defer { NSApplication.shared.accessibilitySetValue(previous, forAttribute: enhanced) }
    let (window, zooms) = try await show(workspace)
    defer { close(window) }
    let split = try #require(workspace.layout.splits.first?.id)
    let bar = try frame(of: "reader.tabBar.\(split)", in: window) ?? #require(frame(of: "reader.tabBar", in: window))
    let plus = try #require(frame(of: "reader.newTab", in: window), "the new tab button")
    let empty = NSPoint(x: plus.minX - 24, y: bar.midY)
    // A tab's title is its own button, so clicks on a tab go to that button and never reach the strip. The button
    // also starts the tab's drag itself (TabTitleDragTests).
    let frameView = try #require(window.contentView?.superview)
    let tab = frameView.hitTest(frameView.convert(NSPoint(x: bar.minX + 30, y: bar.midY), from: nil))
    #expect(tab is TabTitle.TitleButton, "\(tab.map { String(describing: type(of: $0)) } ?? "nothing") under the tab")

    var chain: [String] = []
    var hit = frameView.hitTest(frameView.convert(empty, from: nil))
    while let current = hit, chain.count < 5 {
      chain.append(String(describing: type(of: current)).prefix(60).description)
      hit = current.superview
    }
    try await doubleClick(at: empty, in: window)
    #expect(
      zooms.targets.count == 1 && window.isZoomed,
      "the tab bar's empty space did not zoom: \(empty) in \(bar), plus \(plus), on \(chain.joined(separator: " < "))"
    )
  }

  /// Empty title-bar space between the toolbar items, for the window's current frame.
  private func titleBar(_ window: NSWindow) -> NSPoint {
    let point = NSPoint(x: window.frame.width * 0.62, y: window.frame.height - 12)
    #expect(point.y > window.contentLayoutRect.maxY, "not in the title bar")
    return point
  }

  private func show(_ workspace: Workspace) async throws -> (NSWindow, Zooms) {
    let controller = NSHostingController(rootView: WorkspaceView(workspace: workspace))
    controller.sceneBridgingOptions = [.toolbars, .title]
    let screen = try #require(NSScreen.main).visibleFrame
    let frame = NSRect(x: screen.minX + 20, y: screen.minY + 20, width: 900, height: 560)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentViewController = controller
    window.setFrame(frame, display: true)
    let zooms = Zooms()
    window.delegate = zooms
    window.orderFrontRegardless()
    try await settle(window)
    return (window, zooms)
  }

  private func close(_ window: NSWindow) {
    window.delegate = nil
    window.orderOut(nil)
    window.contentViewController = nil
  }

  /// A SwiftUI element's frame in window coordinates, from the in-process accessibility tree.
  private func frame(of identifier: String, in window: NSWindow) -> NSRect? {
    window.contentView?.layoutSubtreeIfNeeded()
    var pending: [AnyObject] = window.contentView.map { [$0] } ?? []
    var seen = Set<ObjectIdentifier>()
    while let node = pending.popLast(), seen.count < 4000 {
      guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
      if node.accessibilityIdentifier?() == identifier, let screen = node.accessibilityFrame?() {
        return window.convertFromScreen(screen)
      }
      pending += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
      if let view = node as? NSView {
        pending += view.subviews
      }
    }
    return nil
  }

  /// Four events about as far apart as a person's double-click, then a wait until the frame stops changing.
  private func doubleClick(at point: NSPoint, in window: NSWindow) async throws {
    let frameView = try #require(window.contentView?.superview)
    let hit = frameView.hitTest(frameView.convert(point, from: nil))
    try #require(!(hit is NSControl), "\(point) is on a control: \(hit.map { String(describing: type(of: $0)) } ?? "")")
    for (type, clicks) in [
      (NSEvent.EventType.leftMouseDown, 1), (.leftMouseUp, 1), (.leftMouseDown, 2), (.leftMouseUp, 2),
    ] {
      let event = try #require(NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
      ))
      // Delivered from inside a nested pass, so a stop it causes ends that pass only.
      var sent = false
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        MainActor.assumeIsolated { NSApplication.shared.sendEvent(event) }
        sent = true
      }
      try spin("event sent") { sent }
      let next = ContinuousClock.now + .milliseconds(50)
      try spin("click interval") { ContinuousClock.now >= next }
    }
    try await settle(window)
  }

  /// Waits until the frame has stopped changing: the zoom animation and anything that would move it back. A late
  /// stop from AppKit's window move lands in these passes too.
  private func settle(_ window: NSWindow) async throws {
    var last = window.frame
    var stillSince = ContinuousClock.now
    try spin("the window kept resizing") {
      if window.frame != last {
        last = window.frame
        stillSince = ContinuousClock.now
      }
      return ContinuousClock.now - stillSince > .milliseconds(1500)
    }
  }

  /// Runs the main run loop in short nested passes until `condition` holds.
  private func spin(_ step: String, until condition: () -> Bool) throws {
    let deadline = ContinuousClock.now + Readiness.deadline
    while !condition() {
      try #require(ContinuousClock.now < deadline, "Timed out: \(step)")
      RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
    }
  }
}
