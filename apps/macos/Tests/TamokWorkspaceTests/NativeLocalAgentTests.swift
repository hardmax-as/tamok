import AppKit
import ApplicationServices
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  @Test(.reservedDesktop, .enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_AGENT_BUNDLE"] != nil))
  func installedWorkspaceStartsAndReopensFixtureAgent() async throws {
    guard AXIsProcessTrusted() else { throw Failure(step: "Accessibility unavailable") }
    let path = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_AGENT_BUNDLE"])
    let bundle = URL(filePath: path).standardizedFileURL
    try #require(Bundle(url: bundle)?.bundleIdentifier == "local.tamok.fixture-workspace")
    let storage = try DisposableWorkspaceKeychain()
    defer { try? storage.remove() }
    let home = URL(filePath: LocalRepositories.resolvedPath(storage.directory.path))
    let sockets = URL(filePath: "/private/tmp/t109-" + String(storage.id.prefix(8)))
    let fixture = try AgentFixture(home: home, sockets: sockets)
    defer { try? FileManager.default.removeItem(at: sockets) }
    try fixture.install(.codex)
    // Start expanded on this disposable worktree so the native row can be explicitly selected.
    let defaults = try #require(UserDefaults(suiteName: "local.tamok.test." + storage.id))
    defaults.set(fixture.git.sibling.path, forKey: "local.selection")
    try #require(defaults.synchronize())

    let first = try await launch(bundle, storage.id, home: home, environment: fixture.environment)
    defer {
      if !first.isTerminated {
        first.terminate()
      }
    }
    let pid = try await startFixtureAgent(first, fixture: fixture)
    try await quit(first)
    let second = try await launch(bundle, storage.id, home: home, environment: fixture.environment)
    defer {
      if !second.isTerminated {
        second.terminate()
      }
    }
    let restored = AXUIElementCreateApplication(second.processIdentifier)
    // The restored tab reattaches to the same agent without Resume Terminal.
    let _: Bool = try await wait("same interactive tab after relaunch") {
      elements(restored).contains { text($0, "AXIdentifier") == "local.terminal" } ? true : nil
    }
    #expect(try fixture.inventory().contains("pid=" + pid))
    try await verifyTerminalLayout(in: restored)
    #expect(try fixture.pid(for: .codex, at: fixture.git.sibling) == pid && fixture.records.count == 1)
    try await quit(second)
    try fixture.git.write("", at: home.appending(path: "finish"))
    let _: Bool = try await wait("fixture exited") { try fixture.inventory().contains("pid=") ? nil : true }
    try fixture.git.checkOriginals()
  }

  private func verifyTerminalLayout(in root: AXUIElement) async throws {
    let terminal = try #require(elements(root).first { text($0, "AXIdentifier") == "local.terminal" })
    let newTab = try await control("reader.newTab", in: root)
    func top(_ element: AXUIElement) throws -> CGFloat {
      let value = try #require(attribute(element, "AXPosition"))
      try #require(CFGetTypeID(value) == AXValueGetTypeID())
      var point = CGPoint.zero
      try #require(AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgPoint, &point))
      return point.y
    }
    let distance = try top(terminal) - top(newTab)
    #expect(distance >= 0 && distance <= 60, "Terminal starts \(distance) points below the tab controls")
    // One tab in the split's own bar, and no separate pane header above the terminal.
    #expect(elements(root).filter { text($0, "AXIdentifier").hasPrefix("reader.tab.") }.count == 1)
    #expect(elements(root).contains { text($0, "AXIdentifier").hasPrefix("reader.close.") })
  }

  private func startFixtureAgent(_ app: NSRunningApplication, fixture: AgentFixture) async throws -> String {
    let ui = AXUIElementCreateApplication(app.processIdentifier)
    let inventory = try fixture.git.inventory()
    do {
      try await pressAgentControl("local.folder." + fixture.git.sibling.path, in: ui)
      let _: Bool = try await wait("selected working folder in private workspace") {
        showsPath(fixture.git.sibling.path, field: "local.workingDirectory", in: elements(ui)) ? true : nil
      }
      print("Private workspace PID \(app.processIdentifier) selected \(fixture.git.sibling.path)")
      try await actOnAgentPreview("agent.cancel", in: ui, fixture: fixture)
      let _: Bool = try await wait("cancelled agent sheet dismissed") { previewRoot(in: ui) == nil ? true : nil }
      try #require(fixture.records.isEmpty)
      try #require(try !fixture.inventory().contains("pid="))
      try #require(try fixture.git.inventory() == inventory)
      try await actOnAgentPreview("agent.start", in: ui, fixture: fixture)
    } catch {
      reportAgentPreview(ui, pid: app.processIdentifier, fixture: fixture)
      throw error
    }
    let pid: String = try await wait("one interactive agent") {
      guard fixture.records.count == 1 else { return nil }
      return try fixture.pid(for: .codex, at: fixture.git.sibling)
    }
    let _: Bool = try await wait("live agent tab") {
      elements(ui).contains { text($0, "AXIdentifier") == "local.terminal" } ? true : nil
    }
    return pid
  }

  private func pressAgentControl(_ name: String, in root: AXUIElement) async throws {
    let element = try await control(name, in: root)
    try pressAgentElement(element, in: root)
  }

  private func pressAgentElement(_ element: AXUIElement, in root: AXUIElement) throws {
    var appPID: pid_t = 0
    var controlPID: pid_t = 0
    try #require(AXUIElementGetPid(root, &appPID) == .success && appPID > 0)
    try #require(AXUIElementGetPid(element, &controlPID) == .success && controlPID == appPID)
    try #require(AXUIElementPerformAction(element, kAXPressAction as CFString) == .success)
  }

  private func previewRoot(in ui: AXUIElement) -> AXUIElement? {
    let nodes = elements(ui)
    let sheets = nodes.filter { text($0, "AXRole") == "AXSheet" }
    if !sheets.isEmpty {
      return sheets.count == 1 ? sheets[0] : nil
    }
    // SwiftUI may expose the sheet as a contained group in the window.
    let groups = nodes.filter { text($0, "AXIdentifier") == "agent.preview" }
    return groups.count == 1 ? groups[0] : nil
  }

  private func showsPath(_ expected: String, field: String, in nodes: [AXUIElement]) -> Bool {
    let fields = nodes.filter { text($0, "AXIdentifier") == field }
    guard fields.count == 1 else { return false }
    return value(of: fields[0]) == expected
  }

  private func value(of node: AXUIElement) -> String {
    let raw = attribute(node, "AXValue")
    return raw as? String ?? (raw as? NSAttributedString)?.string ?? ""
  }

  private func actOnAgentPreview(_ action: String, in ui: AXUIElement, fixture: AgentFixture) async throws {
    try await pressAgentControl("local.newAgent", in: ui)
    let button: AXUIElement = try await wait("matching worktree and executable in one private New Agent sheet") {
      guard let sheet = previewRoot(in: ui) else { return nil }
      let nodes = elements(sheet)
      guard showsPath(fixture.git.sibling.path, field: "agent.worktree", in: nodes),
            showsPath(fixture.bin.appending(path: "codex").path, field: "agent.executable", in: nodes)
      else { return nil }
      let buttons = nodes.filter { text($0, "AXRole") == "AXButton" && text($0, "AXIdentifier") == action }
      guard buttons.count == 1, attribute(buttons[0], "AXEnabled") as? Bool == true else { return nil }
      print(
        "Verified \(action) in \(text(sheet, "AXRole")) with worktree \(fixture.git.sibling.path)",
        "and executable \(fixture.bin.appending(path: "codex").path)"
      )
      return buttons[0]
    }
    try #require(fixture.records.isEmpty)
    try #require(try !fixture.inventory().contains("pid="))
    try pressAgentElement(button, in: ui)
  }

  private func reportAgentPreview(_ ui: AXUIElement, pid: pid_t, fixture: AgentFixture) {
    print(
      "Agent preview PID \(pid), expected worktree \(fixture.git.sibling.path), executable \(fixture.bin.path)/codex"
    )
    let sheet = previewRoot(in: ui)
    let sheetNodes = Set(sheet.map(elements) ?? [])
    for node in elements(ui) {
      var owner: pid_t = 0
      guard AXUIElementGetPid(node, &owner) == .success, owner == pid else { continue }
      let id = text(node, "AXIdentifier")
      let role = text(node, "AXRole")
      guard sheetNodes.contains(node) || role == "AXSheet" || id.hasPrefix("agent.") ||
        id.hasPrefix("local.folder.") || id == "local.workingDirectory" else { continue }
      let selected = attribute(node, "AXSelected") as? Bool
      print(
        "Agent AX sheet=\(sheetNodes.contains(node)) role=\(role) id=\(id.debugDescription)",
        "title=\(text(node, "AXTitle").debugDescription) label=\(text(node, "AXDescription").debugDescription)",
        "value=\(value(of: node).debugDescription) selected=\(String(describing: selected))"
      )
    }
  }
}
