import AppKit
import SwiftUI
import Synchronization
@testable import TamokWorkspace
import Testing

/// Open In never waits for Launch Services on the main actor (TAM-180).
@MainActor
@Suite(.timeLimit(.minutes(5)), .serialized)
struct OpenInCatalogTests {
  /// Zed and Finder are installed; every other catalog app is not.
  private nonisolated static let installed = [
    "dev.zed.Zed": "/Applications/Zed.app", "com.apple.finder": "/System/Library/CoreServices/Finder.app",
  ]

  private nonisolated static func app(_ bundle: String) -> URL? {
    installed[bundle].map { URL(filePath: $0) }
  }

  /// Icon lookups that hang until the test lets them go, like Launch Services on 5 December 2026, when every call
  /// waited out a 5-second timeout. They count themselves from the lookup threads.
  final nonisolated class StuckLookups: Sendable {
    private let state = Mutex(LookupCounts())
    private let gate = DispatchSemaphore(value: 0)

    var counts: LookupCounts {
      state.withLock { $0 }
    }

    func icon(_: URL) -> NSImage? {
      state.withLock {
        $0.started += 1
        $0.onMain += Thread.isMainThread ? 1 : 0
      }
      gate.wait()
      state.withLock { $0.finished += 1 }
      return NSImage(size: NSSize(width: 16, height: 16))
    }

    func release(_ count: Int) {
      for _ in 0 ..< count {
        gate.signal()
      }
    }
  }

  /// While every icon lookup hangs, the window lays out and draws with placeholders and both lookups run at the same
  /// time, never on the main thread. The icons fill in once the lookups answer, and are never looked up again.
  @Test func stuckIconLookupsNeverHoldUpTheWindow() async throws {
    let lookups = StuckLookups()
    let catalog = OpenInCatalog(apps: Self.app, icons: lookups.icon)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 40), styleMask: .borderless, backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = NSHostingView(rootView: OpenInButton(folder: "/tmp", defaults: nil, catalog: catalog) { _ in })
    window.contentView = view
    catalog.load()
    // The lookups share one dispatch queue with every other catalog in the test process, whose real Launch
    // Services lookups can hold its threads on a loaded machine.
    try await wait("the app list", timeout: Readiness.slowStep) {
      catalog.apps.map(\OpenInApp.id) == ["zed", "editor", "finder"]
    }
    try await wait("both lookups running together", timeout: Readiness.slowStep) { lookups.counts.started == 2 }
    view.layoutSubtreeIfNeeded()
    view.display()
    #expect(lookups.counts.finished == 0 && catalog.icons.isEmpty, "the window waited for an icon")

    lookups.release(2)
    try await wait("both icons", timeout: Readiness.slowStep) { catalog.icons.count == 2 }
    #expect(catalog.icon(for: catalog.apps[0]) != nil && catalog.icon(for: catalog.apps[1]) == nil)
    #expect(lookups.counts.onMain == 0, "an icon lookup ran on the main thread")
    // Kept for the app's lifetime: loading again looks nothing up.
    catalog.load()
    await catalog.finishLoading()
    #expect(lookups.counts.started == 2)
  }

  /// When Launch Services answers at once, one load fills the list and every icon, so no placeholder is left. There is
  /// no timing check: the main actor is shared with other tests, and on a loaded machine its waits dwarf the lookups.
  @Test func fastLookupsFillTheListAndIconsInOneLoad() async {
    let catalog = OpenInCatalog(apps: Self.app) { _ in NSImage(size: NSSize(width: 16, height: 16)) }
    catalog.load()
    await catalog.finishLoading()
    let ids = catalog.apps.map(\OpenInApp.id)
    #expect(ids == ["zed", "editor", "finder"] && catalog.icons.count == 2)
  }

  private func wait(_ step: String, timeout: Duration = Readiness.deadline, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      try #require(ContinuousClock.now < deadline, "Timed out: \(step)")
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}

/// What `OpenInCatalogTests.StuckLookups` saw.
struct LookupCounts {
  var started = 0
  var finished = 0
  var onMain = 0
}
