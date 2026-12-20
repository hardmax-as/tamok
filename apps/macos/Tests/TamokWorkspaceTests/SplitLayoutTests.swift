import Foundation
import SwiftUI
import TamokClient
@testable import TamokWorkspace
import Testing

extension WorkspaceLayout {
  struct LegacyTab {
    let first: Pane
    var second: Pane?
    var focusSecond = false
  }

  /// A layout as releases before per-split tabs saved it: window tabs of one or two panes.
  static func legacy(_ tabs: [LegacyTab], index: Int, localFolder: Bool? = nil) throws -> String {
    func object(_ pane: Pane) throws -> Any {
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(pane))
    }
    let entries = try tabs.map { tab in
      var entry: [String: Any] = try [
        "id": UUID().uuidString, "first": object(tab.first), "focusSecond": tab.focusSecond,
      ]
      if let second = tab.second {
        entry["second"] = try object(second)
      }
      return entry
    }
    var root: [String: Any] = ["tabs": entries, "index": index]
    if let localFolder {
      root["localFolder"] = localFolder
    }
    return try #require(String(bytes: JSONSerialization.data(withJSONObject: root), encoding: .utf8))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct SplitLayoutTests {
  private let review = HostSessionKey(hostId: "ridge", sessionId: "review")
  private let check = HostSessionKey(hostId: "ridge", sessionId: "check")
  private let notes = HostSessionKey(hostId: "valley", sessionId: "notes")
  private let build = HostSessionKey(hostId: "valley", sessionId: "build")

  /// Three tabs in the left split and one in the right, the right split focused.
  private func threeAndOne() throws -> WorkspaceLayout {
    var layout = WorkspaceLayout()
    layout.select(review)
    layout.open(check)
    layout.open(notes)
    layout.split()
    layout.select(build)
    try #require(layout.splits.map { $0.tabs.map(\.key) } == [[review, check, notes], [build]])
    return layout
  }

  @Test func eachSplitOwnsItsTabs() throws {
    var layout = try threeAndOne()
    let left = layout.splits[0]
    let right = try #require(layout.focused)
    #expect(layout.visible.map(\.key) == [notes, build])
    // Tab commands act on the focused split only.
    layout.newTab()
    layout.select(review)
    layout.selectTab(number: 1)
    #expect(layout.focused == right && layout.splits[0] == left)
    layout.cycle(by: -1)
    #expect(layout.focused?.key == review && layout.splits[0] == left)
    layout.selectTab(number: 3)
    #expect(layout.focused?.key == review)
    // Focusing a tab in the other split selects it there and moves the focus.
    let first = left.tabs[0]
    layout.focus(first.id)
    #expect(layout.focused == first && layout.focusIndex == 0 && layout.splits[1].tabs.count == 2)
    layout.focusNextSplit()
    #expect(layout.focused?.key == review && layout.focusIndex == 1)
    // Opening and new tabs go to the split that asked.
    layout.open(check, in: left.id)
    layout.newTab(in: layout.splits[1].id)
    #expect(layout.splits.map(\.tabs.count) == [4, 3] && layout.focused?.key == nil && layout.focusIndex == 1)
    #expect(layout.split(containing: first.id)?.id == left.id && layout.isValid)
  }

  @Test func splitCopiesTheFocusedTabIntoANewSplitOnThatEdge() throws {
    var base = WorkspaceLayout()
    base.select(review)
    base.open(check)
    for edge in [WorkspaceLayout.SplitEdge.right, .left, .down, .up] {
      var layout = base
      let original = try #require(layout.focused)
      layout.split(edge)
      let copy = try #require(layout.focused)
      #expect(copy.id != original.id && copy.key == original.key)
      #expect(layout.splits.count == 2 && layout.focusIndex == (edge == .left || edge == .up ? 0 : 1))
      #expect(layout.isStacked == (edge == .down || edge == .up))
      // The original split keeps every tab and its selection.
      let kept = layout.splits[edge == .left || edge == .up ? 1 : 0]
      #expect(kept.tabs.map(\.key) == [review, check] && kept.selected == original)
      #expect(!layout.canSplit)
    }
    var empty = WorkspaceLayout()
    empty.split()
    #expect(!empty.isSplit)
  }

  @Test func commandWInASingleSplitClosesTheFocusedTab() {
    var layout = WorkspaceLayout()
    layout.select(review)
    layout.open(check)
    layout.open(notes)
    layout.selectTab(number: 2)
    layout.close()
    // The right neighbour takes the closed tab's place.
    #expect(layout.splits.map { $0.tabs.map(\.key) } == [[review, notes]] && layout.focused?.key == notes)
    layout.close()
    #expect(layout.focused?.key == review && layout.canCloseTab)
    layout.close()
    // The paired readers keep one empty tab, which cannot close.
    #expect(layout.panes.count == 1 && layout.focused?.key == nil && !layout.canCloseTab)
    let before = layout
    layout.close()
    #expect(layout == before)
  }

  @Test func commandWInASplitClosesTheSplitWithItsLastTab() throws {
    var layout = try threeAndOne()
    layout.toggleSplitZoom()
    let left = layout.splits[0]
    layout.close()
    // The right split had one tab: the split closes and the left split takes the focus.
    #expect(layout.splits == [left] && layout.focused?.key == notes)
    #expect(!layout.isSplit && !layout.isZoomed && !layout.isStacked)
    // A close button on an unselected tab keeps the selection.
    layout.close(left.tabs[0].id)
    #expect(layout.splits[0].tabs.map(\.key) == [check, notes] && layout.focused?.key == notes)

    var stacked = try threeAndOne()
    stacked.split(.down)
    #expect(!stacked.isStacked && stacked.splits.count == 2)
    var other = try threeAndOne()
    other.focus(other.splits[0].tabs[1].id)
    other.close(other.splits[1].tabs[0].id)
    #expect(other.splits.count == 1 && other.focused?.key == check)
  }

  @Test func commandWOnTheLastTabOfAFolderLeavesTheEmptyState() {
    var layout = WorkspaceLayout.emptyFolder
    #expect(layout.isEmpty && layout.focused == nil && !layout.canCloseTab && layout.isValid)
    layout.select(review)
    layout.split()
    layout.close()
    layout.close()
    #expect(layout.isEmpty && layout.splits.count == 1 && !layout.isSplit && layout.isValid)
    layout.close()
    #expect(layout.isEmpty)
    // A new tab in the empty folder fills the remaining split.
    layout.select(check)
    #expect(layout.panes.map(\.key) == [check] && layout.focused?.key == check)
  }

  @Test func savedLayoutsKeepTabsPerSplit() throws {
    var layout = try threeAndOne()
    layout.split()
    layout.resize(leadingShare: 0.7)
    layout.focus(layout.splits[0].tabs[1].id)
    let restored = WorkspaceLayout.restored(from: layout.saved)
    #expect(restored == layout && restored.focused?.key == check && restored.leadingShare == 0.7)
    var folder = WorkspaceLayout.emptyFolder
    #expect(WorkspaceLayout.restored(from: folder.saved) == folder)
    folder.select(notes)
    folder.close()
    #expect(WorkspaceLayout.restored(from: folder.saved) == folder)
    // A layout whose selection points past its tabs falls back to a fresh layout.
    let saved = try #require(layout.saved)
    var object = try #require(JSONSerialization.jsonObject(with: Data(saved.utf8)) as? [String: Any])
    var splits = try #require(object["splits"] as? [[String: Any]])
    splits[0]["index"] = 7
    object["splits"] = splits
    let broken = try #require(String(bytes: JSONSerialization.data(withJSONObject: object), encoding: .utf8))
    let fresh = WorkspaceLayout.restored(from: broken)
    #expect(fresh.panes.count == 1 && fresh.focused?.key == nil && !fresh.isSplit)
  }

  @Test func legacyLayoutsKeepEveryPaneAndTheSelectedSplit() throws {
    let panes = [review, check, notes, build, review].map { WorkspaceLayout.Pane(key: $0) }
    let old = try WorkspaceLayout.legacy([
      .init(first: panes[0], second: panes[1]),
      .init(first: panes[2], second: panes[3], focusSecond: true),
      .init(first: panes[4]),
    ], index: 1)
    let layout = WorkspaceLayout.restored(from: old)
    // The selected window tab keeps its split; the other tabs' panes join the first split in order.
    #expect(layout.splits.map(\.tabs) == [[panes[0], panes[1], panes[2], panes[4]], [panes[3]]])
    #expect(layout.visible == [panes[2], panes[3]] && layout.focused == panes[3] && layout.isValid)
    let single = try WorkspaceLayout.restored(from: WorkspaceLayout.legacy([.init(first: panes[0])], index: 0))
    #expect(single.splits.map(\.tabs) == [[panes[0]]] && single.focused == panes[0])
    let folder = try WorkspaceLayout.legacy([], index: 0, localFolder: true)
    let decoded = try JSONDecoder().decode(WorkspaceLayout.self, from: Data(folder.utf8))
    #expect(decoded.isEmpty && decoded.splits.count == 1 && decoded.isValid)
  }

  @Test func newSplitsOpenAtHalfAndKeepADraggedShare() throws {
    var layout = WorkspaceLayout()
    layout.select(review)
    layout.resize(leadingShare: 0.3)
    #expect(layout.leadingShare == 0.5, "A single split has no divider")
    layout.split()
    #expect(layout.leadingShare == 0.5)
    layout.resize(leadingShare: 0.3)
    #expect(layout.leadingShare == 0.3)
    layout.resize(leadingShare: 0.99)
    #expect(layout.leadingShare == WorkspaceLayout.shareRange.upperBound)
    layout.resize(leadingShare: .nan)
    #expect(layout.leadingShare == WorkspaceLayout.shareRange.upperBound)
    layout.equalizeSplits()
    #expect(layout.leadingShare == 0.5 && !(layout.saved ?? "").contains("ratio"))
    layout.resize(leadingShare: 0.25)
    layout.close()
    // Closing a split forgets its share, so the next split opens at half again.
    layout.split(.down)
    #expect(layout.leadingShare == 0.5 && layout.isStacked)
    // A saved share outside the allowed range is not restored.
    let broken = try #require(layout.saved).replacingOccurrences(of: "\"focus\"", with: "\"ratio\":1.5,\"focus\"")
    #expect(WorkspaceLayout.restored(from: broken).panes.count == 1)
  }

  @Test func dividerKeepsBothSplitsAtTheirMinimum() {
    let minimum = SplitContainer<EmptyView>.minimumExtent(stacked: false)
    let divider = SplitContainer<EmptyView>.dividerThickness
    // Half of the room beside the one-point divider.
    #expect(SplitContainer<EmptyView>.leadingExtent(total: 1001, share: 0.5, minimum: minimum) == 500)
    #expect(SplitContainer<EmptyView>.leadingExtent(total: 1001, share: 0.3, minimum: minimum) == 300)
    #expect(SplitContainer<EmptyView>.leadingExtent(total: 1001, share: 0.1, minimum: minimum) == minimum)
    #expect(SplitContainer<EmptyView>.leadingExtent(total: 1001, share: 0.9, minimum: minimum) == 1000 - minimum)
    // A window too narrow for two minimums splits evenly.
    #expect(SplitContainer<EmptyView>.leadingExtent(total: 301, share: 0.8, minimum: minimum) == 150)
    #expect(divider == 1)
  }

  @Test func tabsShrinkWidestFirstBeforeTheStripScrolls() {
    let gaps = TabStripLayout.spacing * 2
    let minimum = TabStripLayout.minimumWidth
    // Enough width for readable titles beside status, agent mark, and trailing close/shortcut chrome (~81 pt).
    #expect(minimum >= 160)
    // Tabs that fit keep their width.
    #expect(TabStripLayout.widths(natural: [120, 180], available: 340) == [120, 180])
    // The narrow tab keeps its width; the two wider tabs share the rest.
    #expect(TabStripLayout.widths(natural: [120, 260, 340], available: 520 + gaps) == [120, 200, 200])
    // No tab shrinks below the minimum width. The strip scrolls instead.
    #expect(TabStripLayout.widths(natural: [300, 300, 300], available: 200) == [minimum, minimum, minimum])
    #expect(TabStripLayout.widths(natural: [], available: 200) == [])
  }

  @Test func closeButtonsShowOnlyWhileHovering() {
    let tab = UUID()
    let other = UUID()
    #expect(!TabCloseVisibility.isVisible(tab: tab, selected: false, hoveredTab: nil, hoveringBar: false))
    #expect(!TabCloseVisibility.isVisible(tab: tab, selected: true, hoveredTab: nil, hoveringBar: false))
    #expect(TabCloseVisibility.isVisible(tab: tab, selected: false, hoveredTab: tab, hoveringBar: true))
    #expect(!TabCloseVisibility.isVisible(tab: tab, selected: false, hoveredTab: other, hoveringBar: true))
    // The selected tab shows its close button whenever the pointer is over its bar.
    #expect(TabCloseVisibility.isVisible(tab: tab, selected: true, hoveredTab: other, hoveringBar: true))
    #expect(TabCloseVisibility.isVisible(tab: tab, selected: true, hoveredTab: nil, hoveringBar: true))
  }
}
