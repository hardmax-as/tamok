import AppKit
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// AppKit builds and dispatches the same SwiftUI buttons used by the scene's three Commands groups.
/// Keep the last focused workspace even after close to exercise a stale menu action.
@MainActor
final class MenuFixture {
  @Observable final class Sheet {
    var draft: LocalWorktreeDraft?
  }

  private struct Buttons: View {
    let items: WorkspaceMenuItems
    var body: some View {
      items.file
      items.close
      items.worktrees
      items.readers
    }
  }

  let window = FixtureKeyboardWindow()
  private let workspace: Workspace
  private let folder: URL?
  let sheet = Sheet()
  var picked: Int {
    requests.picked
  }

  var revealed: [URL] {
    requests.revealed
  }

  var closedWindows: Int {
    requests.closedWindows
  }

  /// `accessible` builds SwiftUI's in-process accessibility tree, so `element` finds SwiftUI controls, and sizes
  /// the window for two splits. The test also sets `AXEnhancedUserInterface`, as `OffscreenPairedPaneTests` does.
  init(workspace: Workspace, folder: URL? = nil, accessible: Bool = false) {
    self.workspace = workspace
    self.folder = folder
    window.isReleasedWhenClosed = false
    window.fixtureIsKey = true
    window.contentView = NSHostingView(rootView: WorkspaceReaders(workspace: workspace)
      .background(ReaderWindowPrivacy(workspace: workspace))
      .transformEnvironment(\.accessibilityEnabled) { enabled in enabled = enabled || accessible })
    if accessible {
      window.setContentSize(NSSize(width: 1080, height: 620))
    }
    window.contentView?.layoutSubtreeIfNeeded()
  }

  /// Supply current scene values each time AppKit opens the private menu.
  func openMenu() -> NSMenu {
    let draft = Binding(get: { [sheet] in sheet.draft }, set: { [sheet] in sheet.draft = $0 })
    var items = WorkspaceMenuItems(focused: workspace, draft: draft)
    items.choose = { [folder, requests] target in
      guard let folder else { Issue.record("Unexpected picker"); return }
      requests.picked += 1
      target.chooseFolder(folder.path)
    }
    items.reveal = { [requests] target in target.reveal { requests.revealed.append($0) } }
    items.closeWindow = { [requests] in requests.closedWindows += 1 }
    items.openIn = { [requests] _, app, folder in requests.openedIn.append(app.id + " " + folder) }
    items.openURL = { [requests] in requests.openedURLs.append($0) }
    return NSHostingMenu(rootView: Buttons(items: items))
  }

  final class Requests {
    var picked = 0
    var revealed: [URL] = []
    var closedWindows = 0
    var openedIn: [String] = []
    var openedURLs: [URL] = []
  }

  let requests = Requests()

  func click(_ title: String) throws {
    let menu = openMenu()
    menu.update()
    let item = try #require(menu.item(withTitle: title))
    try #require(item.isEnabled)
    menu.performActionForItem(at: menu.index(of: item))
  }

  func key(_ text: String, code: UInt16, modifiers: NSEvent.ModifierFlags = .command) throws -> Bool {
    let menu = openMenu()
    menu.update()
    return try menu.performKeyEquivalent(with: window.key(text, code: code, flags: modifiers))
  }

  /// Local terminals currently mounted in the window.
  func terminals() -> [LocalTerminal] {
    window.contentView?.layoutSubtreeIfNeeded()
    func collect(_ view: NSView) -> [LocalTerminal] {
      if let terminal = view as? LocalTerminal {
        return [terminal]
      }
      return view.subviews.flatMap(collect)
    }
    return window.contentView.map(collect) ?? []
  }

  /// The first accessibility element in the window that matches, such as a SwiftUI button or text.
  func element(_ matches: (AnyObject) -> Bool) -> AnyObject? {
    window.contentView?.layoutSubtreeIfNeeded()
    var pending: [AnyObject] = window.contentView.map { [$0] } ?? []
    var seen = Set<ObjectIdentifier>()
    while let node = pending.popLast(), seen.count < 4000 {
      guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
      if matches(node) {
        return node
      }
      // SwiftUI uses informal AX objects and AppKit embeds native views.
      pending += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
      if let view = node as? NSView {
        pending += view.subviews
      }
    }
    return nil
  }

  func element(_ identifier: String) -> AnyObject? {
    element { $0.accessibilityIdentifier?() == identifier }
  }

  func focusedHeading(_ workspace: Workspace) -> Bool {
    let heading = window.firstResponder as? TabTitle.TitleButton
    return heading?.accessibilityIdentifier() == "reader.tab.\(workspace.layout.focused?.id.uuidString ?? "")"
  }

  func enabled(_ title: String) throws -> Bool {
    let menu = openMenu()
    menu.update()
    return try #require(menu.item(withTitle: title)).isEnabled
  }

  /// Waits for state that arrives through the fixture hosts or SwiftUI's next update: a screen, a focused tab
  /// title, the unsubscribes after the window closes. Returns as soon as the condition holds.
  func eventually(
    _ condition: () async throws -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let deadline = ContinuousClock.now + Readiness.deadline
    while try await !condition() {
      try #require(
        ContinuousClock.now < deadline, "Timed out after \(Readiness.deadline)", sourceLocation: sourceLocation
      )
      try await Task.sleep(for: .milliseconds(20))
      window.contentView?.layoutSubtreeIfNeeded()
    }
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct NativeWorkspaceMenuTests {
  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func terminalShortcutOpensOneInteractiveShellInEachSelectedDirectory() async throws {
    let setup = try LocalWorktreeTests.Setup()
    defer { setup.remove() }
    let workspace = setup.workspace()
    let local = try #require(workspace.local)
    defer { local.detach() }
    let script = setup.root.appending(path: "capture-cwd")
    try setup.fixture.write("""
    #!/bin/bash
    /bin/pwd -P >> "$HOME/starts"
    if IFS= read -r -t 10 reply; then printf '%s\\n' "$reply" >> "$HOME/replies"; fi
    """, at: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    try FileManager.default.createDirectory(at: setup.sockets, withIntermediateDirectories: false)
    await workspace.start(restoring: nil)
    await local.refresh()
    try #require(local.backend != nil, "Requires the compatible zmx used by the local PTY fixture")
    let ui = MenuFixture(workspace: workspace, folder: setup.root)
    defer { ui.window.close() }
    try ui.click("Add Repository or Folder…")
    #expect(ui.picked == 1 && local.folder == setup.root.path)
    #expect(try !ui.enabled("New Worktree…"))
    let paths = [setup.root.path, setup.fixture.sibling.path]
    for (index, path) in paths.enumerated() {
      workspace.chooseFolder(path)
      try ui.click("Reveal in Finder")
      try #require(try ui.key("t", code: 17))
      try await ui.eventually { records("starts", in: setup) == Array(paths.prefix(index + 1)) }
      let terminal = try #require(local.terminal)
      try await ui.eventually { ui.window.firstResponder === terminal }
      terminal.insertText("fixture-\(index)\r")
      try await ui.eventually { records("replies", in: setup).last == "fixture-\(index)" }
      #expect(workspace.localShell(workspace.selection)?.folder == path && local.sessions.count == index + 1)
    }
    #expect(ui.revealed.map(\.path) == paths && !ui.window.isVisible)
    await local.finishStartingTerminals()
  }

  private func records(_ name: String, in setup: LocalWorktreeTests.Setup) -> [String] {
    let text = try? String(contentsOf: setup.root.appending(path: name), encoding: .utf8)
    return (text ?? "").split(separator: "\n").map(String.init)
  }

  @Test func emptyPairedTabsKeepTheirShortcutAfterVisitingACheckout() async throws {
    let setup = try LocalWorktreeTests.Setup()
    defer { setup.remove() }
    let workspace = setup.workspace()
    await workspace.start(restoring: nil)
    workspace.chooseFolder(setup.fixture.sibling.path)
    let ui = MenuFixture(workspace: workspace)
    defer { ui.window.close() }
    try ui.click("Reveal in Finder")
    workspace.showPairedReaders()
    let pairedTabs = workspace.layout.panes.count
    for _ in 0 ..< 2 {
      try #require(try !ui.enabled("Reveal in Finder"))
      try #require(try ui.key("t", code: 17))
    }
    #expect(workspace.layout.panes.count == pairedTabs + 2 && workspace.selection == nil)
    let retained = ui.openMenu()
    retained.update()
    let reader = try #require(retained.item(withTitle: "New Tab"))
    try #require(reader.isEnabled)
    workspace.chooseFolder(setup.fixture.sibling.path)
    try #require(try !ui.enabled("New Tab"))
    retained.performActionForItem(at: retained.index(of: reader))
    #expect(workspace.layout.isEmpty && workspace.local?.sessions.isEmpty == true)
    try ui.click("Reveal in Finder")
    #expect(ui.revealed.map(\.path) == [setup.fixture.sibling.path, setup.fixture.sibling.path])
    #expect(!ui.window.isVisible)
  }

  @Test func worktreeSheetAndClosedWindowDisableTheRetainedMenu() async throws {
    let setup = try LocalWorktreeTests.Setup()
    defer { setup.remove() }
    let workspace = setup.workspace()
    await workspace.start(restoring: nil)
    await workspace.local?.refreshRepositories()
    workspace.chooseFolder(setup.fixture.sibling.path)
    let ui = MenuFixture(workspace: workspace)
    let baseline = try setup.fixture.inventory()
    let retained = ui.openMenu()
    retained.update()
    try #require(retained.item(withTitle: "New Worktree…")?.isEnabled == true)
    try #require(try ui.key("n", code: 45))
    let draft = try #require(ui.sheet.draft)
    #expect(draft.repo.id == setup.fixture.main.path)
    try await ui.eventually { try !ui.enabled("New Worktree…") }
    try assertUnavailable(ui, workspace: workspace, retained: retained)
    ui.sheet.draft = nil
    try await ui.eventually { try ui.enabled("New Worktree…") }
    #expect(try setup.fixture.inventory() == baseline)
    try #require(try ui.enabled("Refresh Worktrees"))
    let added = setup.root.appending(path: "later")
    try setup.fixture.git(["worktree", "add", "-b", "later", "--", added.path])
    try ui.click("Refresh Worktrees")
    try await ui.eventually { workspace.local?.repository(forCheckout: added.path) != nil }
    ui.window.close()
    try await ui.eventually { try !ui.enabled("New Worktree…") && !workspace.showingReaders }
    try assertUnavailable(ui, workspace: workspace, retained: retained)
    #expect(ui.sheet.draft == nil && workspace.local?.sessions.isEmpty == true && !ui.window.isVisible)
  }

  private func assertUnavailable(_ ui: MenuFixture, workspace: Workspace, retained: NSMenu) throws {
    for name in [
      "Add Repository or Folder…",
      "New Terminal Tab",
      "New Worktree…",
      "Reveal in Finder",
      "Refresh Worktrees",
      "Previous Worktree",
      "Next Worktree",
      "Go to Worktree",
      "Back",
      "Forward",
      "Pin to Top",
      "Move Up in Sidebar",
      "Move Down in Sidebar",
      "New Tab",
      "Split Reader",
      "Focus Other Split",
      "Next Tab",
      "Previous Tab",
      "Close Tab",
    ] {
      #expect(try !ui.enabled(name), "\(name) should be disabled")
    }
    let draft = ui.sheet.draft
    let layout = workspace.layout
    let index = retained.indexOfItem(withTitle: "New Worktree…")
    try #require(index >= 0)
    retained.performActionForItem(at: index)
    _ = try ui.key("n", code: 45)
    _ = try ui.key("t", code: 17)
    #expect(ui.sheet.draft === draft && workspace.layout == layout && workspace.local?.sessions.isEmpty == true)
  }

  @Test func readerShortcutsNavigateTwoHostsWithoutWriterFrames() async throws {
    let ridge = FixtureMachine(id: "ridge", name: "Ridge")
    let valley = FixtureMachine(id: "valley", name: "Valley")
    let workspace = Workspace(fixtures: [ridge, valley])
    await workspace.start(restoring: "ridge/review")
    let ui = MenuFixture(workspace: workspace)
    try await ui.eventually { workspace.detail?.screen != nil }
    try #require(try ui.key("d", code: 2))
    workspace.select(HostSessionKey("valley/review"))
    try await ui.eventually { workspace.detail?.screen?.contains("Valley") == true }
    try ui.click("Focus Other Split")
    #expect(workspace.selection?.hostId == "ridge")
    try await ui.eventually { ui.focusedHeading(workspace) }
    // ⌘T opens a tab in the focused (left) split only.
    try #require(try ui.key("t", code: 17))
    #expect(workspace.layout.splits.map(\.tabs.count) == [2, 1] && workspace.selection == nil)
    try ui.click("Previous Tab")
    #expect(workspace.selection?.hostId == "ridge")
    // ⌘W closes the focused tab, then the split that lost its last tab.
    try #require(try ui.key("w", code: 13))
    #expect(workspace.selection == nil && workspace.layout.splits.count == 2)
    try #require(try ui.key("w", code: 13))
    #expect(workspace.selection?.hostId == "valley" && !workspace.layout.isSplit)
    try await ui.eventually { ui.focusedHeading(workspace) }
    #expect(ui.closedWindows == 0)
    ui.window.close()
    try await ui.eventually {
      let unsubscribed = await valley.unsubscribeCounts
      let subscribed = await valley.subscribeCounts
      return (subscribed["review"] ?? 0) > 0 && unsubscribed == subscribed && !workspace.showingReaders
    }
    for host in workspace.hosts {
      await host.setConnected(false)
    }
    #expect(await ridge.rejectedFrameCount == 0)
    #expect(await valley.rejectedFrameCount == 0)
    #expect(!ui.window.isVisible)
  }

  @Test func commandWClosesTabsAndEmptySplitsAndShiftCommandWClosesTheWindow() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = FileManager.default.temporaryDirectory.appending(path: domain)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let shells = (0 ..< 4).map { _ in LocalShell(id: UUID(), folder: root.path) }
    try defaults.set(JSONEncoder().encode(shells), forKey: "local.sessions")
    let local = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    let workspace = Workspace(local: local)
    await workspace.start(restoring: nil)
    workspace.chooseFolder(root.path)
    let keys = shells.map { Workspace.key(for: $0.id) }
    for key in keys.prefix(3) {
      workspace.select(key)
    }
    // Three tabs in the left split and one in the right, the right split focused.
    workspace.layout.split()
    workspace.layout.select(keys[3])
    try #require(workspace.layout.splits.map { $0.tabs.map(\.key) } == [Array(keys.prefix(3)), [keys[3]]])
    let ui = MenuFixture(workspace: workspace)
    defer { ui.window.close() }

    try #require(try ui.key("w", code: 13))
    #expect(!workspace.layout.isSplit && workspace.selection == keys[2])
    try #require(try ui.key("w", code: 13))
    #expect(workspace.layout.panes.map(\.key) == Array(keys.prefix(2)) && workspace.selection == keys[1])
    try ui.click("Close Tab")
    try #require(try ui.key("w", code: 13))
    // The last tab leaves the folder's empty state, and the window stays open.
    #expect(workspace.layout.isEmpty && workspace.layout.splits.count == 1 && workspace.selection == nil)
    #expect(try !ui.enabled("Close Tab") && ui.closedWindows == 0)
    // Closing tabs detaches viewers only: every shell stays listed for Resume Terminal.
    #expect(local.sessions == shells)
    // ⌘W belongs to Close Tab and ⇧⌘W to Close Window, which leaves the tabs alone.
    let menu = ui.openMenu()
    menu.update()
    let closeTab = try #require(menu.item(withTitle: "Close Tab"))
    let closeWindow = try #require(menu.item(withTitle: "Close Window"))
    #expect(closeTab.keyEquivalent == "w" && closeTab.keyEquivalentModifierMask == .command)
    #expect(closeWindow.keyEquivalent == "w" && closeWindow.keyEquivalentModifierMask == [.command, .shift])
    let layout = workspace.layout
    try ui.click("Close Window")
    #expect(ui.closedWindows == 1 && workspace.layout == layout)
  }
}
