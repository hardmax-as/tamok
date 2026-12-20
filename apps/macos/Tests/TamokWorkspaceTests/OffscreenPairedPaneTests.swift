import AppKit
import SwiftUI
import TamokClient
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  @Test(.enabled(if: NativeRestoreTests.keyboardTestHost != nil &&
      ProcessInfo.processInfo.environment["TAMOK_EXPECT_OPTIMIZED_FIXTURE"] == "1"))
  func offscreenPairedSplitRequiresExplicitKeyboardEntry() async throws {
    try await withPrivateTerminals(siblingWitness: true) { server, root, sockets in
      let storage = try DisposableWorkspaceKeychain()
      defer { try? storage.remove() }
      let workspace = TamokWorkspaceApp.pairedWorkspace(disposableID: storage.id)
      await workspace.start(restoring: nil)
      try await workspace.pair(address: server.address, code: server.pairingCode(), remember: true)
      let remembered = try storage.store.load().count == 1
      try #require(remembered)
      let controller = try #require(server.pairedIDs().first)
      let host = try #require(workspace.hosts.first)
      await host.setConnected(false)
      server.stop()
      try await KeyboardFixture.start(server, sockets: sockets, device: controller)
      await host.setConnected(true)
      let store = HostStore()
      let phone = try await server.pairedReader(store)
      do {
        let (north, south): (String, String) = try await wait("both private shells listed") {
          let ids = host.store.sessions.keys
          guard let north = KeyboardFixture.session("north", in: ids),
                let south = KeyboardFixture.session("south", in: ids) else { return nil }
          return (north, south)
        }
        let target = HostSessionKey(hostId: host.id, sessionId: north)
        let sibling = HostSessionKey(hostId: host.id, sessionId: south)
        await phone.subscribe(sessionId: target.sessionId, transcript: false, screen: true)
        let _: Bool = try await wait("two private shells and read-only observer") {
          host.store.sessions.count == 2 && store.screens[target.sessionId] != nil &&
            sample(root, "north") != nil && sample(root, "south") != nil ? true : nil
        }
        try await exerciseSplit(workspace, target: target, sibling: sibling, root: root)
        let columns = store.screens[target.sessionId]?.columns
        let rows = store.screens[target.sessionId]?.rows
        #expect(columns == KeyboardFixture.columns && rows == KeyboardFixture.rows)
        try verifyKeyboardAudit(server, device: controller, session: target.sessionId)
      } catch {
        await phone.stop()
        await host.setConnected(false)
        throw error
      }
      await phone.stop()
      await host.setConnected(false)
    }
  }

  private func verifyKeyboardAudit(_ server: DisposableHost, device: String, session: String) throws {
    struct Entry: Decodable { let kind, sessionId, deviceId, result: String; let byteCount: Int }
    let data = try Data(contentsOf: server.directory.appending(path: "audit.jsonl"))
    let inputs = try data.split(separator: 10).map { try JSONDecoder().decode(Entry.self, from: $0) }
      .filter { $0.kind == "terminalInput" }
    let onlyController = inputs.allSatisfy { $0.deviceId == device && $0.sessionId == session }
    #expect(onlyController)
    // Each input's intent ("requested") comes before its outcome.
    #expect(inputs.map(\.result) == ["requested", "ok", "requested", "ok"])
    #expect(inputs.map(\.byteCount) == [2, 2, 3, 3])
  }

  private func exerciseSplit(
    _ workspace: Workspace, target: HostSessionKey, sibling: HostSessionKey, root: URL
  ) async throws {
    let other = try #require(sample(root, "south"))
    let targetBefore = try #require(sample(root, "north"))
    try #require(other[4] == 0 && targetBefore[4] == 0)
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    defer { window.contentView = nil }
    // A hidden scroll view needs the app's in-process accessibility tree for its tab buttons.
    let app = NSApplication.shared
    let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let previous = app.accessibilityAttributeValue(enhanced) as? Bool ?? false
    app.accessibilitySetValue(true, forAttribute: enhanced)
    defer { app.accessibilitySetValue(previous, forAttribute: enhanced) }
    let readers = NSHostingView(rootView: WorkspaceReaders(workspace: workspace)
      .environment(\.accessibilityEnabled, true))
    window.contentView = readers
    window.setContentSize(NSSize(width: 1080, height: 620))
    workspace.select(sibling)
    let original = try #require(workspace.layout.focused?.id)
    let _: Bool = try await wait("original reader before split") {
      workspace.detail(for: sibling)?.screen != nil && fixtureElement("reader.tab.\(original)", in: readers) != nil
        ? true : nil
    }
    let copy = try await splitFocused(workspace, in: window)
    workspace.select(target)
    let entry = "terminal.entry.\(copy)"
    try await requirePreview(entry, in: readers)
    try #require(sample(root, "south") == other && sample(root, "north") == targetBefore)
    let first = try await enterHiddenGrid(entry, in: readers, window: window)
    try first.keyDown(with: window.key("ø"))
    try await requireNorthBytes(2, root: root)

    try pressTab(original, in: readers)
    _ = try await focusedTab(original, in: window)
    try #require(workspace.layout.focused?.id == original)
    try first.keyDown(with: window.key("x"))
    try await requirePreview("terminal.entry.\(original)", in: readers)
    try pressTab(copy, in: readers)
    _ = try await focusedTab(copy, in: window)
    try await requirePreview(entry, in: readers)
    try #require(sample(root, "north")?[4] == 2 && sample(root, "south") == other)

    let next = try await enterHiddenGrid(entry, in: readers, window: window)
    try #require(next !== first)
    let restored = try await switchTabAndFolder(workspace, target: target, root: root, in: window)
    try #require(restored !== next)
    try restored.keyDown(with: window.key("", code: 126))
    try await requireNorthBytes(5, root: root)
    try #require(sample(root, "south") == other && !window.isVisible)
    let final = try #require(sample(root, "north"))
    #expect(final.prefix(4) == targetBefore.prefix(4))
  }

  private func switchTabAndFolder(
    _ workspace: Workspace, target: HostSessionKey, root: URL, in window: FixtureKeyboardWindow
  ) async throws -> MacTerminalSurface.KeyboardGrid {
    let readers = try #require(window.contentView)
    let firstTab = try #require(workspace.layout.focused)
    let oldGrid = try #require(window.firstResponder as? MacTerminalSurface.KeyboardGrid)
    try await pressFixtureButton("reader.newTab", in: readers)
    let _: Bool = try await wait("second tab selected") { workspace.layout.focused?.id != firstTab.id ? true : nil }
    workspace.select(target)
    try oldGrid.keyDown(with: window.key("x"))
    let secondPane = try #require(workspace.layout.focused?.id)
    let secondEntry = "terminal.entry.\(secondPane)"
    try await requirePreview(secondEntry, in: readers)
    let secondGrid = try await enterHiddenGrid(secondEntry, in: readers, window: window)

    workspace.chooseFolder(root.path)
    try secondGrid.keyDown(with: window.key("x"))
    let _: Bool = try await wait("local folder has no paired keyboard") {
      readers.layoutSubtreeIfNeeded()
      return workspace.folderContext == root.path && secondGrid.window == nil ? true : nil
    }
    workspace.showPairedReaders()
    try #require(workspace.layout.focused?.id == secondPane && workspace.selection == target)
    try await requirePreview(secondEntry, in: readers)
    try #require(workspace.layout.focusedSplit.tabs.contains { $0.id == firstTab.id })
    let tabID = "reader.tab." + firstTab.id.uuidString
    let tab: AnyObject = try await wait("original tab in the private accessibility tree") {
      fixtureElement(tabID, in: readers)
    }
    let pressed = tab.accessibilityPerformPress?() == true
    try #require(pressed)
    try #require(workspace.layout.focused?.id == firstTab.id)
    let originalEntry = "terminal.entry.\(firstTab.id)"
    try await requirePreview(originalEntry, in: readers)
    try #require(sample(root, "north")?[4] == 2)
    return try await enterHiddenGrid(originalEntry, in: readers, window: window)
  }

  /// Split, then wait for native focus on the copy's tab in the new split.
  private func splitFocused(_ workspace: Workspace, in window: NSWindow) async throws -> UUID {
    workspace.layout.split()
    let copy: UUID = try await wait("split added the copy") {
      workspace.layout.isSplit ? workspace.layout.focused?.id : nil
    }
    _ = try await focusedTab(copy, in: window)
    try #require(workspace.layout.focused?.id == copy)
    return copy
  }

  private func requireNorthBytes(_ count: Int, root: URL) async throws {
    let _: Bool = try await wait("selected child received the expected bytes") {
      guard let result = sample(root, "north") else { return nil }
      return result[4] == count && result[5] == 1 ? true : nil
    }
  }

  private func focusedTab(_ pane: UUID, in window: NSWindow) async throws -> TabTitle.TitleButton {
    try await wait("native focus on the selected tab") {
      window.contentView?.layoutSubtreeIfNeeded()
      guard !window.isVisible, let tab = window.firstResponder as? TabTitle.TitleButton,
            tab.accessibilityIdentifier() == "reader.tab.\(pane)" else { return nil }
      return tab
    }
  }

  private func requirePreview(_ entry: String, in readers: NSView) async throws {
    let _: Bool = try await wait("selected pane offers explicit entry without a keyboard grid") {
      guard fixtureElement("terminal.keyboard", in: readers) == nil,
            let button = fixtureElement(entry, in: readers), button.isAccessibilityEnabled?() == true,
            [button.accessibilityLabel?(), button.accessibilityTitle?()].contains("Enter Interactive Mode")
      else { return nil }
      return true
    }
  }

  private func enterHiddenGrid(_ entry: String, in readers: NSView, window: NSWindow) async throws
    -> MacTerminalSurface.KeyboardGrid
  {
    try await pressFixtureButton(entry, in: readers)
    return try await wait("private keyboard grid has native focus") {
      readers.layoutSubtreeIfNeeded()
      guard let grid = window.firstResponder as? MacTerminalSurface.KeyboardGrid, grid.hasKeyboardFocus,
            !window.isVisible else { return nil }
      return grid
    }
  }

  private func pressTab(_ pane: UUID, in readers: NSView) throws {
    let control = fixtureElement("reader.tab.\(pane)", in: readers)
    let tab = try #require(control as? TabTitle.TitleButton)
    try #require(tab.isEnabled)
    tab.performClick(nil)
  }

  private func pressFixtureButton(_ id: String, in readers: NSView) async throws {
    let button: AnyObject = try await wait("enabled fixture button " + id) {
      guard let button = fixtureElement(id, in: readers), button.accessibilityRole?() == .button,
            button.isAccessibilityEnabled?() == true else { return nil }
      return button
    }
    let pressed = button.accessibilityPerformPress?() == true
    try #require(pressed)
  }

  private func fixtureElement(_ id: String, in readers: NSView) -> AnyObject? {
    readers.layoutSubtreeIfNeeded()
    var pending: [AnyObject] = [readers]
    var seen = Set<ObjectIdentifier>()
    while let node = pending.popLast(), seen.count < 2000 {
      guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
      if node.accessibilityIdentifier?() == id {
        return node
      }
      // SwiftUI uses informal AX objects and AppKit embeds native tab title buttons.
      pending += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
      if let view = node as? NSView {
        pending += view.subviews
      }
    }
    return nil
  }
}
