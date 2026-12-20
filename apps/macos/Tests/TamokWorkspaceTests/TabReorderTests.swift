import Foundation
import TamokClient
@testable import TamokWorkspace
import Testing

/// Drag-and-drop tab reordering, cross-split transfer, payload validation, and persistence (TAM-241).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TabReorderTests {
  private func key(_ name: String) -> HostSessionKey {
    HostSessionKey(hostId: LocalWorkspace.hostID, sessionId: name)
  }

  private func layoutWithFourTabs() -> (WorkspaceLayout, [WorkspaceLayout.Pane]) {
    var layout = WorkspaceLayout.emptyFolder
    layout.open(key("a"))
    layout.open(key("b"))
    layout.open(key("c"))
    layout.open(key("d"))
    return (layout, layout.splits[0].tabs)
  }

  @Test func reordersTabsLeftToRightAndRightToLeftPreservingPaneIdentityAndShortcuts() throws {
    var (layout, initial) = layoutWithFourTabs()
    let (a, b, c, d) = (initial[0], initial[1], initial[2], initial[3])

    // Left-to-right: drag first tab onto third tab -> [b, c, a, d]
    let movedForward = layout.moveTab(a.id, to: c.id)
    #expect(movedForward)
    #expect(layout.isValid)
    #expect(layout.splits[0].tabs.map(\.id) == [b.id, c.id, a.id, d.id])
    #expect(layout.splits[0].tabs.map(\.key) == [b.key, c.key, a.key, d.key])
    #expect(layout.focused == a)

    // ⌘1..⌘4 follow the new order immediately.
    layout.selectTab(number: 1)
    #expect(layout.focused == b)
    layout.selectTab(number: 3)
    #expect(layout.focused == a)

    // Right-to-left: drag last tab onto first tab -> [d, b, c, a]
    let movedBack = layout.moveTab(d.id, to: b.id)
    #expect(movedBack)
    #expect(layout.isValid)
    #expect(layout.splits[0].tabs.map(\.id) == [d.id, b.id, c.id, a.id])
    #expect(layout.focused == d)

    // Adjacent swap (index 0 -> index 1) works intuitively -> [b, d, c, a]
    let swapped = layout.moveTab(d.id, to: b.id)
    #expect(swapped)
    #expect(layout.splits[0].tabs.map(\.id) == [b.id, d.id, c.id, a.id])
    #expect(layout.focused == d)

    // Move to end of same split -> [b, c, a, d]
    let splitID = try #require(layout.splits.first?.id)
    let movedToEnd = layout.moveTab(d.id, toEndOfSplit: splitID)
    #expect(movedToEnd)
    #expect(layout.splits[0].tabs.map(\.id) == [b.id, c.id, a.id, d.id])
    #expect(layout.focused == d)
    // Already last in same split -> no-op.
    let movedAgain = layout.moveTab(d.id, toEndOfSplit: splitID)
    #expect(!movedAgain)
  }

  @Test func droppingOntoSelfOrUnknownIDsIsANoOp() {
    var (layout, tabs) = layoutWithFourTabs()
    let snapshot = layout

    let results = [
      layout.moveTab(tabs[0].id, to: tabs[0].id),
      layout.moveTab(UUID(), to: tabs[0].id),
      layout.moveTab(tabs[0].id, to: UUID()),
      layout.moveTab(UUID(), toEndOfSplit: layout.splits[0].id),
      layout.moveTab(tabs[0].id, toEndOfSplit: UUID()),
      layout.stepTab(tabs[0].id, by: -1),
      layout.stepTab(tabs[3].id, by: 1),
      layout.stepTab(tabs[1].id, by: 0),
      layout.stepTab(UUID(), by: 1),
    ]
    #expect(results.allSatisfy { !$0 })
    #expect(layout == snapshot)
  }

  @Test func stepTabSupportsAccessibleLeftAndRightMoves() {
    var (layout, tabs) = layoutWithFourTabs()
    let steppedLeft = layout.stepTab(tabs[2].id, by: -1)
    #expect(steppedLeft)
    #expect(layout.splits[0].tabs.map(\.id) == [tabs[0].id, tabs[2].id, tabs[1].id, tabs[3].id])
    #expect(layout.focused == tabs[2])

    let steppedRight = layout.stepTab(tabs[2].id, by: 1)
    #expect(steppedRight)
    #expect(layout.splits[0].tabs.map(\.id) == [tabs[0].id, tabs[1].id, tabs[2].id, tabs[3].id])
    #expect(layout.focused == tabs[2])
  }

  @Test func movesTabAcrossSplitsUpdatingSourceSelectionAndCollapsingEmptySource() {
    var layout = WorkspaceLayout.emptyFolder
    layout.open(key("a"))
    layout.open(key("b"))
    layout.split(.right, key: key("c"))
    layout.open(key("d"), in: layout.splits[1].id)

    let leftSplit = layout.splits[0].id
    let rightSplit = layout.splits[1].id
    let a = layout.splits[0].tabs[0]
    let b = layout.splits[0].tabs[1]
    let c = layout.splits[1].tabs[0]
    let d = layout.splits[1].tabs[1]

    // Move selected tab `b` from left split into right split before `d` (left split still has `a`).
    layout.focus(b.id)
    let movedAcross = layout.moveTab(b.id, to: d.id)
    #expect(movedAcross)
    #expect(layout.isValid)
    #expect(layout.isSplit)
    #expect(layout.splits[0].tabs.map(\.id) == [a.id])
    #expect(layout.splits[0].selected == a)
    #expect(layout.splits[1].tabs.map(\.id) == [c.id, b.id, d.id])
    #expect(layout.focused == b)
    #expect(layout.focusedSplit.id == rightSplit)

    // Move the last remaining tab `a` from left split to end of right split -> left split collapses cleanly.
    let collapsedSource = layout.moveTab(a.id, toEndOfSplit: rightSplit)
    #expect(collapsedSource)
    #expect(layout.isValid)
    #expect(!layout.isSplit)
    #expect(layout.splits.count == 1)
    #expect(layout.splits[0].id == rightSplit)
    #expect(layout.splits[0].tabs.map(\.id) == [c.id, b.id, d.id, a.id])
    #expect(layout.focused == a)
    #expect(!layout.isStacked)
    #expect(!layout.isZoomed)
    #expect(layout.leadingShare == 0.5)
    #expect(layout.splits.first?.id != leftSplit)
  }

  @Test func reorderedTabsSurviveCodablePersistenceRoundTrip() throws {
    var (layout, tabs) = layoutWithFourTabs()
    let first = layout.moveTab(tabs[3].id, to: tabs[0].id)
    let second = layout.moveTab(tabs[1].id, to: tabs[2].id)
    #expect(first && second)

    let saved = try #require(layout.saved)
    let restored = WorkspaceLayout.restored(from: saved)
    #expect(restored == layout)
    #expect(restored.isValid)
    #expect(restored.splits[0].tabs.map(\.id) == [tabs[3].id, tabs[0].id, tabs[2].id, tabs[1].id])
    #expect(restored.focused == tabs[1])
  }

  @Test func dragPayloadEncodesDecodesAndRejectsNonTabStrings() {
    let id = UUID()
    let encoded = TabDragPayload.encode(id)
    #expect(encoded.hasPrefix("tamok-tab:"))
    #expect(TabDragPayload.decode(encoded) == id)
    #expect(TabDragPayload.firstID(in: ["/Users/example/dev/app", encoded]) == id)

    // Sidebar folder paths, bare UUIDs, malformed strings, and Finder paths are rejected.
    #expect(TabDragPayload.decode("/Users/example/dev/app") == nil)
    #expect(TabDragPayload.decode(id.uuidString) == nil)
    #expect(TabDragPayload.decode("tamok-tab:not-a-uuid") == nil)
    #expect(TabDragPayload.decode("tamok-tab:\(id.uuidString)extra") == nil)
    #expect(TabDragPayload.decode("") == nil)
    #expect(TabDragPayload.firstID(in: ["/Users/example/dev/app", "hello world"]) == nil)
  }

  @Test func workspaceReorderingPersistsOrderAndKeepsShellKeysIntact() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = FileManager.default.temporaryDirectory.appending(path: domain)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    let shells = (0 ..< 3).map { _ in LocalShell(id: UUID(), folder: root.path) }
    try defaults.set(JSONEncoder().encode(shells), forKey: "local.sessions")
    let workspace = Workspace(
      defaults: defaults,
      local: LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    )
    await workspace.start(restoring: nil)
    workspace.chooseFolder(root.path)
    for shell in shells {
      workspace.select(Workspace.key(for: shell.id))
    }

    let initial = workspace.layout.splits[0].tabs
    try #require(initial.count == 3)
    let moved = workspace.layout.moveTab(initial[2].id, to: initial[0].id)
    #expect(moved)
    #expect(workspace.layout.splits[0].tabs.map(\.id) == [initial[2].id, initial[0].id, initial[1].id])
    #expect(workspace.layout.splits[0].tabs.map(\.key) == [initial[2].key, initial[0].key, initial[1].key])
    #expect(workspace.selection == initial[2].key)

    // Saved contexts persist the new order across launches.
    let restarted = Workspace(
      defaults: defaults,
      local: LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    )
    await restarted.start(restoring: nil)
    restarted.chooseFolder(root.path)
    #expect(restarted.layout.splits[0].tabs.map(\.id) == [initial[2].id, initial[0].id, initial[1].id])
  }
}
