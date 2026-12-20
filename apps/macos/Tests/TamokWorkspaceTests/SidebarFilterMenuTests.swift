import AppKit
import SwiftUI
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SidebarFilterMenuTests {
  @Test func filterMenuAnchorsDirectlyBelowLeadingPillInSidebar() async throws {
    _ = NSApplication.shared
    let counts = SidebarWorktreeFilterCounts(inputs: [
      SidebarWorktreeFilterInput(hasRunningAgent: true, hasLiveTerminal: true, needsYou: false, pullRequest: nil),
    ])
    let host = NSHostingView(rootView: SidebarFilterBar(selection: .constant(.working), counts: counts))
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 290, height: 48),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))

    let anchor = try #require(findAnchor(in: host))
    let frameInHost = anchor.convert(anchor.bounds, to: host)
    #expect(anchor.isFlipped)
    #expect(anchor.hitTest(.zero) == nil)
    #expect(frameInHost.minX >= 0 && frameInHost.minX <= 30)
    #expect(frameInHost.width >= 40 && frameInHost.width <= 140)
    #expect(frameInHost.height >= 16 && frameInHost.height <= 36)
    #expect(anchor.popUpOrigin == NSPoint(x: 0, y: anchor.bounds.height + 4))

    // Unfiltered pill stays compact (icon-only until hovered) so horizontal quick chips get more room.
    let compactHost = NSHostingView(rootView: SidebarFilterBar(selection: .constant(.all), counts: counts))
    window.contentView = compactHost
    compactHost.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    let compactAnchor = try #require(findAnchor(in: compactHost))
    let compactFrame = compactAnchor.convert(compactAnchor.bounds, to: compactHost)
    #expect(compactFrame.width > 16 && compactFrame.width < 40)
    #expect(compactFrame.width < frameInHost.width)
  }

  @Test func lazyFilterMenuButtonDefersCountEvaluationUntilClick() async throws {
    _ = NSApplication.shared
    var evaluations = 0
    let button = SidebarFilterMenuButton(
      selection: .constant(.all),
      lazyCounts: {
        evaluations += 1
        return SidebarWorktreeFilterCounts(inputs: [])
      },
      label: {
        Image(systemName: "line.3.horizontal.decrease")
          .frame(width: 24, height: 22)
      }
    )
    let host = NSHostingView(rootView: button)
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 120, height: 40),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(40))
    #expect(evaluations == 0)
  }

  @Test func filterMenuBuilderPopulatesCountsClearFilterAndDispatchesSelection() throws {
    let counts = SidebarWorktreeFilterCounts(inputs: [
      SidebarWorktreeFilterInput(
        hasRunningAgent: true, hasWorkingAgent: true, hasLiveTerminal: true, needsYou: false, pullRequest: nil
      ),
      SidebarWorktreeFilterInput(hasRunningAgent: false, hasLiveTerminal: true, needsYou: false, pullRequest: nil),
    ])

    var selected: SidebarWorktreeFilter?
    let allBuilt = SidebarFilterMenuBuilder.makeMenu(selection: .all, counts: counts) { selected = $0 }
    #expect(allBuilt.menu.items.count == SidebarWorktreeFilter.allCases.count)
    #expect(allBuilt.menu.items.first?.title == "All (2)")
    #expect(!allBuilt.menu.items.contains { $0.title == "Clear Filter" })

    let workingBuilt = SidebarFilterMenuBuilder.makeMenu(selection: .working, counts: counts) { selected = $0 }
    #expect(workingBuilt.menu.items.count == SidebarWorktreeFilter.allCases.count + 2)
    let clearItem = try #require(workingBuilt.menu.items.last)
    #expect(clearItem.title == "Clear Filter")
    let action = try #require(clearItem.action)
    _ = workingBuilt.target.perform(action, with: clearItem)
    #expect(selected == .all)

    let idleItem = try #require(workingBuilt.menu.items.first { $0.title == "Idle (1)" })
    let idleAction = try #require(idleItem.action)
    _ = workingBuilt.target.perform(idleAction, with: idleItem)
    #expect(selected == .idle)
  }

  @Test func anchoredMenuBuilderSupportsSubmenusDisabledStatesAndCheckmarks() throws {
    var picked: [String] = []
    let built = AnchoredMenuBuilder.makeMenu(title: "Place", entries: [
      .action(title: "Enabled Action", systemImage: "pin", enabled: true, checked: true) { picked.append("enabled") },
      .action(title: "Disabled Action", enabled: false) { picked.append("disabled") },
      .separator,
      .submenu(title: "Move to Group", items: [
        .action(title: "Backend", checked: true) { picked.append("backend") },
        .action(title: "New Group…") { picked.append("new") },
      ]),
    ])

    #expect(built.menu.items.count == 4)
    let first = try #require(built.menu.items.first)
    #expect(first.isEnabled && first.state == .on)
    let firstAction = try #require(first.action)
    _ = built.target.perform(firstAction, with: first)

    let second = built.menu.items[1]
    #expect(!second.isEnabled && second.action == nil)

    #expect(built.menu.items[2].isSeparatorItem)
    let submenu = try #require(built.menu.items[3].submenu)
    #expect(submenu.items.count == 2)
    #expect(submenu.items[0].state == .on)
    let subAction = try #require(submenu.items[1].action)
    _ = built.target.perform(subAction, with: submenu.items[1])
    #expect(picked == ["enabled", "new"])
  }

  @Test func splitTabBarAnchoredMenuReflectsWorkspaceSplitAndDetachState() throws {
    let workspace = Workspace()
    let splitID = workspace.layout.focusedSplit.id
    let built = AnchoredMenuBuilder.makeMenu(
      title: "Split and Window Actions",
      entries: SplitMenuItems.anchoredEntries(workspace: workspace, split: splitID)
    )
    let titles = built.menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    #expect(titles == [
      "Split Right", "Split Left", "Split Down", "Split Up",
      "Equalize Splits", "Toggle Split Zoom", "Move to New Window",
    ])
    let equalize = try #require(built.menu.items.first { $0.title == "Equalize Splits" })
    #expect(!equalize.isEnabled)
    let detach = try #require(built.menu.items.first { $0.title == "Move to New Window" })
    #expect(!detach.isEnabled)
  }

  private func findAnchor(in view: NSView) -> SidebarFilterMenuAnchorView? {
    if let match = view as? SidebarFilterMenuAnchorView {
      return match
    }
    return view.subviews.lazy.compactMap { findAnchor(in: $0) }.first
  }
}
