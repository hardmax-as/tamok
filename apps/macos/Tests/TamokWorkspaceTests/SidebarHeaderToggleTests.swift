import AppKit
import SwiftUI
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct SidebarHeaderToggleTests {
  private struct WindowFixture {
    let window: NSWindow
    let host: NSView
    let previousEnhanced: Bool

    init(@ViewBuilder content: () -> some View) throws {
      _ = NSApplication.shared
      let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
      previousEnhanced = NSApp.accessibilityAttributeValue(enhanced) as? Bool ?? false
      NSApp.accessibilitySetValue(true, forAttribute: enhanced)
      window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 520),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false
      )
      window.contentViewController = NSHostingController(rootView: content())
      window.setContentSize(NSSize(width: 320, height: 520))
      host = try #require(window.contentViewController?.view)
      host.layoutSubtreeIfNeeded()
    }

    func tearDown() {
      window.contentViewController = nil
      let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
      NSApp.accessibilitySetValue(previousEnhanced, forAttribute: enhanced)
    }

    func button(identifier: String, labelPrefix: String? = nil) -> NSObject? {
      host.layoutSubtreeIfNeeded()
      return accessibilityButton(identifier: identifier, labelPrefix: labelPrefix, in: host)
    }

    func waitForButton(identifier: String, labelPrefix: String? = nil, present: Bool) async -> NSObject? {
      let deadline = ContinuousClock.now + .seconds(3)
      while ContinuousClock.now < deadline {
        let found = button(identifier: identifier, labelPrefix: labelPrefix)
        if (found != nil) == present {
          return found
        }
        try? await Task.sleep(for: .milliseconds(25))
      }
      return button(identifier: identifier, labelPrefix: labelPrefix)
    }

    func press(identifier: String, labelPrefix: String? = nil) async throws {
      let target = try #require(await waitForButton(identifier: identifier, labelPrefix: labelPrefix, present: true))
      try #require((target as AnyObject).accessibilityPerformPress?() == true)
    }
  }

  @Test func repositoryHeaderTitleTogglesExpandAndCollapseEvenWhenSelected() async throws {
    let domain = "tamok.test.header-toggle." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/tamok-toggle-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let fixture = try WorktreeFixture(root: root)
    let local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path],
      zmxCandidates: [],
      agentDirectories: []
    )
    await local.refreshRepositories()
    let workspace = Workspace(defaults: defaults, local: local)
    let window = try WindowFixture { List { LocalRepositoryRows(workspace: workspace, local: local) } }
    defer { window.tearDown() }

    let collapsedID = "local.folder." + fixture.main.path
    let expandedID = "local.repository." + fixture.main.path
    let siblingID = "local.folder." + fixture.sibling.path
    let headerButton = try #require(
      await window.waitForButton(identifier: collapsedID, labelPrefix: "Repository,", present: true)
    )
    #expect(await window.waitForButton(identifier: siblingID, present: false) == nil)

    let headerFrame = try #require(frame(of: headerButton))
    #expect(headerFrame.width > 120)
    if let menuButton = window.button(identifier: "local.placeMenu." + fixture.main.path),
       let menuFrame = frame(of: menuButton)
    {
      #expect(menuFrame.minX - headerFrame.maxX <= 12)
    }

    try await window.press(identifier: collapsedID, labelPrefix: "Repository,")
    #expect(await window.waitForButton(identifier: siblingID, present: true) != nil)
    #expect(local.folder == fixture.main.path)

    // Clicking the already-selected expanded repository header collapses it immediately.
    try await window.press(identifier: expandedID, labelPrefix: "Repository,")
    #expect(await window.waitForButton(identifier: siblingID, present: false) == nil)

    try await window.press(identifier: collapsedID, labelPrefix: "Repository,")
    #expect(await window.waitForButton(identifier: siblingID, present: true) != nil)
  }

  @Test func branchPrefixTitleTogglesDisclosureGroup() async throws {
    let domain = "tamok.test.prefix-toggle." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/tamok-prefix-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let fixture = try WorktreeFixture(root: root)
    let alpha = root.appending(path: "trees/feat-alpha")
    let beta = root.appending(path: "trees/feat-beta")
    try fixture.git(["worktree", "add", "-b", "feat/alpha", "--", alpha.path])
    try fixture.git(["worktree", "add", "-b", "feat/beta", "--", beta.path])

    let local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path],
      zmxCandidates: [],
      agentDirectories: []
    )
    await local.refreshRepositories()
    let workspace = Workspace(defaults: defaults, local: local)
    let window = try WindowFixture { List { LocalRepositoryRows(workspace: workspace, local: local) } }
    defer { window.tearDown() }

    try await window.press(identifier: "local.folder." + fixture.main.path, labelPrefix: "Repository,")
    let prefixID = "local.branchGroup." + fixture.main.path + ".feat"
    let alphaID = "local.folder." + alpha.path
    #expect(await window.waitForButton(identifier: alphaID, present: true) != nil)

    try await window.press(identifier: prefixID)
    #expect(await window.waitForButton(identifier: alphaID, present: false) == nil)

    try await window.press(identifier: prefixID)
    #expect(await window.waitForButton(identifier: alphaID, present: true) != nil)
  }

  @Test func placeGroupHeaderTitleTogglesCollapse() async throws {
    let domain = "tamok.test.group-toggle." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let workspace = Workspace(defaults: defaults)
    let editor = PlaceGroupEditor(defaults: defaults)
    let definition = InboxGroupDefinition(id: UUID(), name: "Active", tint: .slate)
    let group = PlaceGrouping.Group(definition: definition, places: ["/tmp/demo"])

    let window = try WindowFixture {
      List {
        Section {
          if !editor.collapsed.contains(group.id) {
            Text("Member row")
          }
        } header: {
          PlaceGroupHeader(workspace: workspace, group: group, editor: editor)
        }
      }
    }
    defer { window.tearDown() }

    let groupID = "local.placeGroup." + group.id.uuidString
    let headerButton = try #require(await window.waitForButton(identifier: groupID, present: true))
    #expect(try #require(frame(of: headerButton)).width > 120)
    #expect(!editor.collapsed.contains(group.id))

    try await window.press(identifier: groupID)
    let collapseDeadline = ContinuousClock.now + .seconds(2)
    while !editor.collapsed.contains(group.id), ContinuousClock.now < collapseDeadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(editor.collapsed.contains(group.id))

    try await window.press(identifier: groupID)
    let expandDeadline = ContinuousClock.now + .seconds(2)
    while editor.collapsed.contains(group.id), ContinuousClock.now < expandDeadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(!editor.collapsed.contains(group.id))
  }
}

@MainActor
private func accessibilityButton(identifier: String, labelPrefix: String? = nil, in node: NSView) -> NSObject? {
  var pending: [NSObject] = viewDescendants(node)
  var visited = Set<ObjectIdentifier>()
  while let candidate = pending.popLast() {
    guard visited.insert(ObjectIdentifier(candidate)).inserted else { continue }
    let role = candidate.responds(to: NSSelectorFromString("accessibilityRole"))
      ? candidate.value(forKey: "accessibilityRole") as? String : nil
    let foundID = candidate.responds(to: NSSelectorFromString("accessibilityIdentifier"))
      ? candidate.value(forKey: "accessibilityIdentifier") as? String : nil
    let label = candidate.responds(to: NSSelectorFromString("accessibilityLabel"))
      ? candidate.value(forKey: "accessibilityLabel") as? String : nil
    let matchesLabel = labelPrefix.map { label?.hasPrefix($0) == true } ?? true
    if role == NSAccessibility.Role.button.rawValue, foundID == identifier, matchesLabel {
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

@MainActor
private func frame(of element: NSObject) -> CGRect? {
  guard element.responds(to: NSSelectorFromString("accessibilityFrame")) else { return nil }
  return element.value(forKey: "accessibilityFrame") as? CGRect
}

@MainActor
private func viewDescendants(_ view: NSView) -> [NSView] {
  [view] + view.subviews.flatMap { viewDescendants($0) }
}
