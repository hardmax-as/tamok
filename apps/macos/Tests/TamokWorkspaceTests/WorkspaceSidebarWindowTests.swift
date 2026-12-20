import AppKit
import SwiftUI
@testable import TamokWorkspace
import Testing

@MainActor
extension SidebarAppearanceTests {
  @Test func firstFolderSelectionKeepsListNearTopOfWorkspace() async throws {
    _ = NSApplication.shared
    let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let previous = NSApp.accessibilityAttributeValue(enhanced) as? Bool ?? false
    NSApp.accessibilitySetValue(true, forAttribute: enhanced)
    defer { NSApp.accessibilitySetValue(previous, forAttribute: enhanced) }
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp").appending(path: domain)
    let folder = root.appending(path: "Fixture")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    try Data(#"{"port":0}"#.utf8).write(to: root.appending(path: "config.json"))
    let local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: ["TAMOK_DATA_DIR": root.path],
      zmxCandidates: [],
      agentDirectories: []
    )
    local.rememberFolder(folder.path)
    await local.refresh()
    let workspace = Workspace(defaults: defaults, local: local)
    let window = makeWindow(workspace)
    let host = try #require(window.contentViewController?.view)
    var initialList: CGRect?
    for step in 0 ..< 3 {
      if step == 1 {
        try await pressFolder(folder, in: host, local: local)
      } else if step == 2 {
        window.setContentSize(NSSize(width: 870, height: 800))
      }
      try await Task.sleep(for: .milliseconds(350))
      host.layoutSubtreeIfNeeded()
      let list = try checkLayout(in: host, window: window, step: step)
      if step == 0 {
        initialList = list
      }
      if step == 1 {
        #expect(list == initialList)
      }
    }
  }

  private func makeWindow(_ workspace: Workspace) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false
    )
    let controller = NSHostingController(rootView: WorkspaceView(workspace: workspace))
    window.contentViewController = controller
    window.setContentSize(NSSize(width: 1000, height: 640))
    return window
  }

  private func pressFolder(_ folder: URL, in host: NSView, local: LocalWorkspace) async throws {
    #expect(local.repos.contains { $0.id == folder.path })
    let button = try #require(accessibilityElement("local.folder." + folder.path, label: "Folder, Fixture", in: host))
    try #require((button as AnyObject).accessibilityPerformPress?() == true)
    let deadline = ContinuousClock.now + .seconds(2)
    while local.folder != folder.path, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(local.folder == folder.path)
  }

  private func checkLayout(in host: NSView, window: NSWindow, step: Int) throws -> CGRect {
    let views = descendants(host)
    let table = try #require(views.compactMap { $0 as? NSTableView }.first)
    let list = try #require(table.enclosingScrollView)
    let split = try #require(views.compactMap { $0 as? NSSplitView }.first)
    let column = try #require(split.arrangedSubviews.first { list.isDescendant(of: $0) })
    let repoButton = try #require(
      accessibilityElement("sidebar.compactHeader.compact.repos", label: "Repositories", in: column)
    )
    let screenFrame = (repoButton as? NSAccessibilityElementProtocol)?.accessibilityFrame()
      ?? (repoButton.value(forKey: "accessibilityFrame") as? NSRect)
      ?? .zero
    let windowRect = window.convertFromScreen(screenFrame)
    let header = column.convert(windowRect, from: nil)
    let rows = list.convert(list.bounds, to: column)
    let firstRow = table.convert(table.rect(ofRow: 0), to: column)
    let top = column.isFlipped ? header.minY : column.bounds.maxY - header.maxY
    let listTop = column.isFlipped ? rows.minY : column.bounds.maxY - rows.maxY
    let rowTop = column.isFlipped ? firstRow.minY : column.bounds.maxY - firstRow.maxY
    print("workspace step=\(step) column=\(column.bounds) switch=\(header) list=\(rows) top=\(top) listTop=\(listTop) "
      + "rowTop=\(rowTop)")
    let fallback = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    #expect(window.isOpaque == fallback)
    #expect(window.backgroundColor.alphaComponent == (fallback ? 1 : 0))
    #expect(!window.isVisible)
    // The compact icon header sits cleanly inside the top scroll-edge header (TAM-263).
    #expect((0 ... 90).contains(top))
    // The list runs under the title bar and the compact header (soft scroll edge, TAM-157); its first row starts
    // just below the header.
    #expect(listTop <= top)
    #expect(rowTop >= top + header.height - 2)
    #expect(rowTop - top - header.height <= 30)
    return rows
  }

  private func accessibilityElement(_ identifier: String, label: String, in node: NSView) -> NSObject? {
    var pending: [NSObject] = descendants(node)
    var visited = Set<ObjectIdentifier>()
    while let candidate = pending.popLast() {
      guard visited.insert(ObjectIdentifier(candidate)).inserted else { continue }
      func attribute(_ name: String) -> String? {
        guard candidate.responds(to: NSSelectorFromString(name)) else { return nil }
        return candidate.value(forKey: name) as? String
      }
      if attribute("accessibilityRole") == NSAccessibility.Role.button.rawValue,
         attribute("accessibilityIdentifier") == identifier || attribute("accessibilityLabel") == label
      {
        return candidate
      }
      if candidate.responds(to: NSSelectorFromString("accessibilityChildren")),
         let children = candidate.value(forKey: "accessibilityChildren") as? [NSObject]
      {
        pending.append(contentsOf: children)
      }
    }
    return nil
  }

  private func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants($0) }
  }
}
