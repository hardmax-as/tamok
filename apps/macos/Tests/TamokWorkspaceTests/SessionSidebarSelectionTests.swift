import AppKit
import SwiftUI
import TamokClient
@testable import TamokWorkspace
import Testing

/// Paired sessions in the sidebar are buttons with a neutral highlight, not native List selection, which AppKit draws
/// in
/// the system accent (TAM-175). Pressing a row selects its session and marks it selected for VoiceOver; up and down
/// move between sessions in the order the sidebar lists them.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SessionSidebarSelectionTests {
  private struct Sidebar: View {
    let workspace: Workspace
    @FocusState var focused: Bool

    var body: some View {
      // The sidebar takes the keyboard through its focus binding, as the window gives it.
      SessionSidebar(workspace: workspace, mode: .status, focused: $focused)
        .task { focused = true }
    }
  }

  @Test func rowsSelectWithoutNativeSelectionAndArrowKeysMoveInListOrder() async throws {
    let workspace = Workspace(fixtures: [FixtureMachine(id: "ridge", name: "Ridge")])
    await workspace.start(restoring: nil)
    // The fixture sends its sessions, then moves one to Needs you. Wait for that update, which changes the order.
    try await wait("the fixture sessions") {
      workspace.inbox.sessions.count == 2 && workspace.hosts.first?.store.lastSeq == 3
    }
    let order = workspace.groups(in: .status, inbox: workspace.inbox).flatMap { $0.sections.flatMap(\.sessions) }
      .compactMap { HostSessionKey($0.id) }
    try #require(order.count == 2)
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    window.isReleasedWhenClosed = false
    window.setContentSize(NSSize(width: 300, height: 400))
    window.contentView = NSHostingView(rootView: Sidebar(workspace: workspace)
      .transformEnvironment(\.accessibilityEnabled) { $0 = true })
    defer { window.close() }

    let second = try #require(element("session." + order[1].text, in: window), "the second session's row")
    #expect(second.accessibilityPerformPress?() == true)
    try await wait("the pressed session") { workspace.selection == order[1] }
    #expect(element("session." + order[1].text, in: window)?.isAccessibilitySelected?() == true)
    #expect(element("session." + order[0].text, in: window)?.isAccessibilitySelected?() != true)
    let table = try #require(views(in: window).compactMap { $0 as? NSTableView }.first)
    #expect(table.selectedRowIndexes.isEmpty, "a native selection, drawn in the accent")

    #expect(window.makeFirstResponder(table), "the sidebar list takes the keyboard")
    try window.sendEvent(arrow(up: true, in: window))
    try await wait("up to the first session") { workspace.selection == order[0] }
    try window.sendEvent(arrow(up: true, in: window))
    try await Task.sleep(for: .milliseconds(100))
    #expect(workspace.selection == order[0], "up from the first session moved")
    #expect(window.firstResponder === table, "selecting by arrow took the keyboard from the list")
    try window.sendEvent(arrow(up: false, in: window))
    try await wait("down to the second session") { workspace.selection == order[1] }
    #expect(table.selectedRowIndexes.isEmpty)
  }

  private func arrow(up: Bool, in window: NSWindow) throws -> NSEvent {
    let key = up ? NSUpArrowFunctionKey : NSDownArrowFunctionKey
    let characters = try String(Character(#require(Unicode.Scalar(key))))
    return try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false, keyCode: up ? 126 : 125
    ))
  }

  /// The first accessibility element with this identifier, from SwiftUI's in-process tree.
  private func element(_ identifier: String, in window: NSWindow) -> AnyObject? {
    window.contentView?.layoutSubtreeIfNeeded()
    var pending: [AnyObject] = window.contentView.map { [$0] } ?? []
    var seen = Set<ObjectIdentifier>()
    while let node = pending.popLast(), seen.count < 4000 {
      guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
      if node.accessibilityIdentifier?() == identifier {
        return node
      }
      pending += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
      if let view = node as? NSView {
        pending += view.subviews
      }
    }
    return nil
  }

  private func views(in window: NSWindow) -> [NSView] {
    var result: [NSView] = []
    var pending = window.contentView.map { [$0] } ?? []
    while let view = pending.popLast(), result.count < 5000 {
      result.append(view)
      pending += view.subviews
    }
    return result
  }

  private func wait(_ step: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + Readiness.deadline
    while !condition() {
      try #require(ContinuousClock.now < deadline, "Timed out: \(step)")
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}
