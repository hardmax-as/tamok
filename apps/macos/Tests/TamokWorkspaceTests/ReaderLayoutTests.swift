import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct ReaderLayoutTests {
  @Test func splitMovesNativeFocusToTheNewSplitsTab() async throws {
    let workspace = Workspace(fixtures: [FixtureMachine(id: "ridge", name: "Ridge")])
    await workspace.start(restoring: "ridge/review")
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let readers = NSHostingView(rootView: WorkspaceReaders(workspace: workspace))
    window.contentView = readers
    window.setContentSize(NSSize(width: 900, height: 500))
    func nativeFocusIsOn(_ pane: WorkspaceLayout.Pane) -> Bool {
      readers.layoutSubtreeIfNeeded()
      let button = window.firstResponder as? TabTitle.TitleButton
      return button?.accessibilityIdentifier() == "reader.tab.\(pane.id)"
    }
    let original = try #require(workspace.layout.focused)
    try await eventually { nativeFocusIsOn(original) }
    workspace.layout.split()
    let copy = try #require(workspace.layout.splits.last?.selected)
    try await eventually { nativeFocusIsOn(copy) }
    #expect(workspace.layout.focused?.id == copy.id && !window.isVisible)
    await workspace.hosts[0].setConnected(false)
  }

  @Test func pairedTabAnnouncesCompletionAndKeepsItsSelection() async throws {
    let workspace = Workspace(fixtures: [FixtureMachine(id: "ridge", name: "Ridge")])
    let store = try #require(workspace.hosts.first?.store)
    var session = SessionSummary(
      id: "task", title: "Review", agent: "codex", source: "fixture", cwd: nil, state: .working,
      statusSource: .hook, updatedAt: .now
    )
    store.apply(.snapshot(seq: 1, sessions: [session]))
    workspace.select(HostSessionKey(hostId: "ridge", sessionId: session.id))
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let readers = NSHostingView(rootView: WorkspaceReaders(workspace: workspace))
    window.contentView = readers
    window.setContentSize(NSSize(width: 900, height: 500))
    func titleButton() -> TabTitle.TitleButton? {
      readers.layoutSubtreeIfNeeded()
      return window.firstResponder as? TabTitle.TitleButton
    }
    try await eventually { titleButton()?.accessibilityTitle() == "Review · Ridge, Working" }
    session.state = .done
    store.apply(.sessionUpdated(seq: 2, session: session))
    try await eventually { titleButton()?.accessibilityTitle() == "Review · Ridge, Done" }
    let button = try #require(titleButton())
    #expect(button.title == "Review · Ridge")
    #expect(button.isAccessibilitySelected() && button.accessibilityValue() as? String == "Selected")
  }

  @Test func newSplitOpensAtHalfTheWidthAndFollowsTheDraggedShare() async throws {
    let workspace = Workspace(fixtures: [FixtureMachine(id: "ridge", name: "Ridge")])
    await workspace.start(restoring: "ridge/review")
    let window = FixtureKeyboardWindow()
    let readers = NSHostingView(rootView: WorkspaceReaders(workspace: workspace))
    window.contentView = readers
    window.setContentSize(NSSize(width: 1001, height: 500))
    func tabLeft(_ pane: WorkspaceLayout.Pane?) -> CGFloat? {
      readers.layoutSubtreeIfNeeded()
      guard let pane else { return nil }
      func find(_ view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == "reader.tab.\(pane.id)" {
          return view
        }
        return view.subviews.lazy.compactMap(find).first
      }
      return find(readers).map { $0.convert($0.bounds, to: nil).minX }
    }
    // Both tab bars lay out their first tab the same way, so the tabs sit one split apart.
    func splitOffset() -> CGFloat? {
      guard let left = tabLeft(workspace.layout.splits.first?.selected),
            let right = tabLeft(workspace.layout.splits.last?.selected) else { return nil }
      return right - left
    }
    workspace.layout.split()
    try await eventually { splitOffset() == 501 }
    workspace.layout.resize(leadingShare: 0.3)
    try await eventually { splitOffset() == 301 }
    workspace.layout.equalizeSplits()
    try await eventually { splitOffset() == 501 }
    #expect(!window.isVisible)
    await workspace.hosts[0].setConnected(false)
  }

  @Test func duplicateReadersShareOneSubscriptionUntilTheLastReaderCloses() async throws {
    let fixture = FixtureMachine(id: "ridge", name: "Ridge")
    let workspace = Workspace(fixtures: [fixture])
    await workspace.start(restoring: "ridge/review")
    try await eventually { workspace.detail?.screen != nil }
    let original = try #require(workspace.layout.focused)

    workspace.layout.split()
    workspace.layout.split()
    let copy = try #require(workspace.layout.splits.last?.selected)
    #expect(original.id != copy.id && original.key == copy.key && workspace.layout.splits.count == 2)
    #expect(workspace.layout.focused == copy)
    workspace.layout.focus(original.id)
    workspace.layout.close()
    #expect(workspace.layout.panes == [copy])
    #expect(workspace.layout.focused == copy)
    #expect(workspace.detail?.screen != nil)

    workspace.layout.close()
    try await eventually { await fixture.unsubscribeCounts["review"] == 1 }
    #expect(await fixture.subscribeCounts == ["review": 1])
    #expect(workspace.selection == nil)
    #expect(await fixture.rejectedFrameCount == 0)
    await workspace.hosts[0].setConnected(false)
  }

  @Test func tabSwitchesSubscribeOnlyToVisibleTabsAndRestoreSplitFocus() async throws {
    let ridge = FixtureMachine(id: "ridge", name: "Ridge")
    let valley = FixtureMachine(id: "valley", name: "Valley")
    let workspace = Workspace(fixtures: [ridge, valley])
    await workspace.start(restoring: "ridge/review")
    let left = try #require(workspace.layout.focused)
    workspace.layout.split()
    workspace.select(HostSessionKey("valley/review"))
    try await eventually { workspace.detail?.screen != nil }
    let right = try #require(workspace.layout.focused)
    // The right split's second tab hides its first; the left split keeps showing ridge/review.
    workspace.layout.newTab()
    workspace.select(HostSessionKey("ridge/check"))
    try await eventually { workspace.detail?.screen != nil }
    try await eventually { await valley.unsubscribeCounts == ["review": 1] }
    #expect(await ridge.unsubscribeCounts == [:])
    #expect(workspace.layout.splits.map(\.tabs.count) == [1, 2])
    let check = try #require(workspace.layout.focused)

    workspace.layout.cycle(by: -1)
    try await eventually { await valley.subscribeCounts == ["review": 2] }
    try await eventually { await ridge.unsubscribeCounts == ["check": 1] }
    #expect(await ridge.subscribeCounts == ["review": 1, "check": 1])
    #expect(workspace.layout.focused == right && workspace.layout.visible == [left, right])
    workspace.layout.focus(check.id)
    workspace.layout.cycle(by: 1)
    #expect(workspace.layout.focused == right)
    let saved = try #require(workspace.layout.saved)
    workspace.hideReaders()
    try await eventually { await valley.unsubscribeCounts == ["review": 2] }
    await workspace.start(restoring: nil)
    try await eventually { await valley.subscribeCounts == ["review": 3] }
    #expect(workspace.layout.focused == right)

    let fresh = Workspace.fixtures
    let restored = Workspace(fixtures: fresh)
    await restored.start(restoring: saved)
    #expect(restored.layout == workspace.layout)
    try await eventually { restored.detail?.screen == "Valley · review screen, pass 1." }
    try await eventually { restored.detail(for: left.key)?.screen == "Ridge · review screen, pass 1." }
    #expect(restored.hosts[0].store.screens["check"] == nil)
    for fixture in fresh {
      #expect(await fixture.rejectedFrameCount == 0)
    }
    for host in workspace.hosts + restored.hosts {
      await host.setConnected(false)
    }
    #expect(await ridge.rejectedFrameCount == 0)
    #expect(await valley.rejectedFrameCount == 0)
  }

  private func eventually(_ ready: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now.advanced(by: Readiness.deadline)
    while await !ready(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(await ready(), sourceLocation: sourceLocation)
  }
}
