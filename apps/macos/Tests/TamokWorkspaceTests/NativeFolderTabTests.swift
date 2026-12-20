import AppKit
import SwiftUI
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// A normal workspace, hosted offscreen. Press SwiftUI's in-process accessibility elements.
@MainActor
private final class FolderWindow {
  let window: NSWindow
  private let controller: NSHostingController<WorkspaceView>
  private let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
  private let previous: Bool

  init(_ workspace: Workspace) {
    let app = NSApplication.shared
    previous = app.accessibilityAttributeValue(enhanced) as? Bool ?? false
    app.accessibilitySetValue(true, forAttribute: enhanced)
    controller = NSHostingController(rootView: WorkspaceView(workspace: workspace))
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1150, height: 720),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    window.contentViewController = controller
    window.setContentSize(NSSize(width: 1150, height: 720))
    window.isReleasedWhenClosed = false
  }

  func close() {
    window.contentViewController = nil
    window.close()
    NSApplication.shared.accessibilitySetValue(previous, forAttribute: enhanced)
  }

  private var tables: [NSTableView] {
    func collect(_ view: NSView) -> [NSTableView] {
      if let table = view as? NSTableView {
        return [table]
      }
      return view.subviews.flatMap(collect)
    }
    return collect(controller.view)
  }

  func expandRepository() {
    // The fixture catalog has a single repository. Use the outline's normal disclosure action.
    for case let outline as NSOutlineView in tables {
      for row in 0 ..< outline.numberOfRows {
        let item = outline.item(atRow: row)
        if outline.isExpandable(item), !outline.isItemExpanded(item) {
          outline.expandItem(item)
        }
      }
    }
  }

  func nodes() -> [NSObject] {
    window.contentView?.layoutSubtreeIfNeeded()
    var visited = Set<ObjectIdentifier>()
    var result: [NSObject] = []
    func visit(_ node: NSObject) {
      guard visited.insert(ObjectIdentifier(node)).inserted else { return }
      result.append(node)
      for child in attribute("accessibilityChildren", node) as? [NSObject] ?? [] {
        visit(child)
      }
      // SwiftUI's informal AX objects do not list the native tab title buttons embedded in them.
      for child in (node as? NSView)?.subviews ?? [] {
        visit(child)
      }
    }
    visit(controller.view)
    // A hidden outline has no visible rows. Materialize the same row views AppKit uses onscreen.
    for table in tables {
      for row in 0 ..< table.numberOfRows {
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) {
          cell.layoutSubtreeIfNeeded()
          visit(cell)
        }
      }
    }
    return result
  }

  func attribute(_ name: String, _ node: NSObject) -> Any? {
    node.responds(to: NSSelectorFromString(name)) ? node.value(forKey: name) : nil
  }

  func id(_ node: NSObject) -> String {
    attribute("accessibilityIdentifier", node) as? String ?? ""
  }

  func press(_ identifier: String) async throws {
    func available() -> String {
      nodes().map(id).filter { !$0.isEmpty }.joined(separator: ", ")
    }
    try await eventually(identifier, observed: available()) {
      guard let node = self.nodes().first(where: { self.id($0) == identifier }) else { return false }
      // A native tab title in a window that is not on screen ignores the accessibility press.
      if let button = node as? NSButton {
        button.performClick(nil)
        return true
      }
      return (node as AnyObject).accessibilityPerformPress?() == true
    }
  }

  /// `selectedTabs` lists each split's selected tab, the last tab by default. `selected` is the
  /// focused split's terminal; `alsoLive` lists the other splits' live terminals.
  func check(
    title: String,
    tabs: [UUID],
    selected: LocalTerminal?,
    alsoLive: [LocalTerminal] = [],
    selectedTabs: [UUID]? = nil,
    tabTitle: String? = nil
  ) async throws {
    var observed = ""
    try await eventually("window title, tab strip and displayed terminal: " + title, observed: observed) {
      let elements = self.nodes()
      // Left to right: the left split's tabs, then the right split's.
      let buttons = elements.filter { self.id($0).hasPrefix("reader.tab.") }.sorted {
        self.left($0) < self.left($1)
      }
      let ids = buttons.map(self.id)
      let labelsMatch = buttons.allSatisfy { node in
        ["accessibilityLabel", "accessibilityTitle"]
          .contains { self.attribute($0, node) as? String == (tabTitle ?? title) }
      }
      let marked = buttons.filter {
        self.attribute("accessibilityValue", $0) as? String == "Selected" ||
          self.attribute("isAccessibilitySelected", $0) as? Bool == true
      }.map(self.id)
      let selectionMatches = marked == (selectedTabs ?? tabs.suffix(1)).map { "reader.tab." + $0.uuidString }
      let expected = tabs.map { "reader.tab." + $0.uuidString }
      let mounted = self.terminals(self.controller.view)
      observed = "title=\(self.window.title), tabs=\(ids), labelsMatch=\(labelsMatch), " +
        "marked=\(marked), mounted=\(mounted.count)"
      let live = Set(([selected].compactMap(\.self) + alsoLive).map(ObjectIdentifier.init))
      return self.window.title == title && ids == expected && labelsMatch && selectionMatches &&
        mounted.count == live.count && Set(mounted.map(ObjectIdentifier.init)) == live &&
        selected.map { $0.acceptsInput() } != false && alsoLive.allSatisfy { !$0.acceptsInput() }
    }
    #expect(!window.isKeyWindow && !window.isVisible)
  }

  private func left(_ node: NSObject) -> CGFloat {
    guard let view = node as? NSView else { return .infinity }
    return view.convert(view.bounds, to: nil).minX
  }

  private func terminals(_ view: NSView) -> [LocalTerminal] {
    if let view = view as? LocalTerminal {
      return [view]
    }
    return view.subviews.flatMap(terminals)
  }

  func eventually(_ step: String, observed: @autoclosure () -> String = "", _ matches: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !matches() {
      try #require(ContinuousClock.now < deadline, "Timed out waiting for \(step) \(observed())")
      try await Task.sleep(for: .milliseconds(40))
    }
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct NativeFolderTabTests {
  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func sidebarRestoresTheSelectedLivePaneInEachDirectory() async throws {
    let domain = UUID().uuidString
    let root = URL(filePath: "/private/tmp/t123-" + domain.prefix(8))
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let git = try WorktreeFixture(root: root)
    let folders = ["A", "B"].map { root.appending(component: $0) }
    for folder in folders {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    let sockets = root.appending(path: "sockets")
    let env = ["HOME": root.path, "ZMX_DIR": sockets.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path]
    let local = try shellWorkspace(git, sockets: sockets, environment: env, defaults: defaults)
    for folder in folders {
      local.rememberFolder(folder.path)
    }
    let workspace = Workspace(defaults: defaults, local: local)
    await workspace.start(restoring: nil)
    workspace.chooseFolder(git.sibling.path)
    await local.refresh()
    let ui = FolderWindow(workspace)
    defer { ui.close(); local.detach() }
    try await ui.eventually("disposable catalog") { !local.repos.isEmpty && local.backend != nil }
    let backend = try #require(local.backend)
    try #require(backend.directory.path == sockets.path)
    defer {
      for shell in local.sessions {
        _ = LocalCommand.read(
          backend.executable,
          ["kill", "--force", shell.name],
          environment: env
        )
      }
      ZmxTestCleanup.terminateAll(sockets: sockets, environment: env, root: root, zmxExecutable: backend.executable)
    }
    try await exercise(ui, workspace: workspace, folders: folders, git: git)
    await local.finishStartingTerminals()
    try await verifyShells(ui, root: root, expectedFolders: folders + [folders[0], folders[0], git.main, git.sibling])
    let names = try WorktreeSessionInventory(backend, sockets: sockets, environment: env).names()
    #expect(Set(names.map(String.init)) == Set(local.sessions.map(\.name)))
  }

  private func shellWorkspace(
    _ git: WorktreeFixture, sockets: URL, environment: [String: String], defaults: UserDefaults
  ) throws -> LocalWorkspace {
    let script = git.root.appending(path: "shell")
    try git.write("""
    #!/bin/sh
    /bin/stty -icanon -echo
    printf '%s\\t%s\\n' "$$" "$PWD" >> "$HOME/starts"
    /bin/dd bs=1 count=1 of="$HOME/byte-$$" 2>/dev/null
    """, at: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: false)
    let local = LocalWorkspace(
      defaults: defaults, home: git.root, environment: environment, loginShell: script.path,
      zmxCandidates: ZmxInstallation.candidates()
    )
    local.preferredBackend = .zmx
    return local
  }

  private func verifyShells(_ ui: FolderWindow, root: URL, expectedFolders: [URL]) async throws {
    let starts = root.appending(path: "starts")
    var receipts: [[Substring]] = []
    try await ui.eventually("all disposable shells listening for input") {
      let lines = (try? String(contentsOf: starts, encoding: .utf8)) ?? ""
      receipts = lines.split(separator: "\n").map { $0.split(separator: "\t") }
      return receipts.count == expectedFolders.count && receipts.allSatisfy {
        $0.count == 2 && FileManager.default.fileExists(atPath: root.appending(path: "byte-" + $0[0]).path)
      }
    }
    #expect(receipts.map { String($0[1]) }.sorted() == expectedFolders.map(\.path).sorted())
    #expect(Set(receipts.map { $0[0] }).count == expectedFolders.count)
    for receipt in receipts {
      let pid = try #require(Int32(receipt[0]))
      #expect(pid > 1 && kill(pid, 0) == 0)
      #expect(try Data(contentsOf: root.appending(path: "byte-" + receipt[0])).isEmpty)
    }
  }

  /// ⌘W's path. Closing the right split's only tab closes the split; closing a2's last tab detaches
  /// its viewer. verifyShells shows both shells still running.
  private func closeTabs(
    _ ui: FolderWindow, workspace: Workspace, closing: (copy: UUID, a2: UUID), keeping: (UUID, LocalTerminal)
  ) async throws {
    let (a1, first) = keeping
    workspace.layout.focus(closing.copy)
    workspace.layout.close()
    try await ui.check(title: "A", tabs: [a1, closing.a2], selected: first, selectedTabs: [a1])
    workspace.layout.focus(closing.a2)
    workspace.layout.close()
    try await ui.check(title: "A", tabs: [a1], selected: first)
  }

  private func exercise(_ ui: FolderWindow, workspace: Workspace, folders: [URL], git: WorktreeFixture) async throws {
    func choose(_ folder: URL) async throws {
      try await ui.press("local.folder." + folder.path)
      try await ui.eventually("sidebar selection") { workspace.folderContext == folder.path }
    }
    func start() async throws -> (UUID, LocalTerminal) {
      let previous = workspace.selection
      try await ui.press("reader.newTab")
      try await ui.eventually("plus selected the new terminal") {
        workspace.selection != previous && workspace.local?.terminal != nil
      }
      return try (#require(workspace.layout.focused?.id), #require(workspace.local?.terminal))
    }
    try await choose(folders[0])
    try await ui.check(title: "A", tabs: [], selected: nil)
    let (a1, first) = try await start()
    let (a2, second) = try await start()
    // Splitting a terminal starts a new shell in the same folder, in a right split with its own tab bar.
    // Both splits stay live; only the focused one takes input.
    workspace.split()
    try await ui
      .eventually("split started a shell") { workspace.layout.isSplit && workspace.local?.terminal !== second }
    let split = workspace.layout
    let copy = try #require(split.focused?.id)
    let third = try #require(workspace.local?.terminal)
    try await ui.check(title: "A", tabs: [a1, a2, copy], selected: third, alsoLive: [second], selectedTabs: [a2, copy])
    try await choose(folders[1])
    try await ui.check(title: "B", tabs: [], selected: nil)
    let (b, other) = try await start()
    try await choose(folders[0])
    try await ui.check(title: "A", tabs: [a1, a2, copy], selected: third, alsoLive: [second], selectedTabs: [a2, copy])
    #expect(workspace.layout == split)
    workspace.hideReaders(detachLocal: false)
    #expect(workspace.local?.terminal == nil)
    await workspace.start(restoring: nil)
    try await ui.check(title: "A", tabs: [a1, a2, copy], selected: third, alsoLive: [second], selectedTabs: [a2, copy])
    try await ui.press("reader.tab." + a1.uuidString)
    try await ui.check(title: "A", tabs: [a1, a2, copy], selected: first, alsoLive: [third], selectedTabs: [a1, copy])
    try await closeTabs(ui, workspace: workspace, closing: (copy, a2), keeping: (a1, first))
    try await choose(git.main)
    let (main, mainView) = try await start()
    ui.expandRepository()
    try await choose(git.sibling)
    let (linked, linkedView) = try await start()
    try await ui.check(title: "other", tabs: [linked], selected: linkedView, tabTitle: git.sibling.lastPathComponent)
    try await choose(git.main)
    try await ui.check(title: git.main.lastPathComponent, tabs: [main], selected: mainView)
    try await choose(folders[1])
    try await ui.check(title: "B", tabs: [b], selected: other)
    try await choose(folders[0])
    try await ui.check(title: "A", tabs: [a1], selected: first)
  }
}
