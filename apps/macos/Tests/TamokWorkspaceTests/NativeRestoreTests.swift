import AppKit
import ApplicationServices
import Security
@testable import TamokWorkspace
import Testing

extension Trait where Self == ConditionTrait {
  static var reservedDesktop: Self {
    .enabled(
      if: ProcessInfo.processInfo.environment["TAMOK_ALLOW_FOREGROUND_TESTS"] == "1",
      "Requires a dedicated GUI session or a desktop explicitly reserved for this run."
    )
  }
}

/// Opt in with the exact built bundle. All AX operations target only the processes we launch.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct NativeRestoreTests {
  struct Failure: Error { let step: String }

  @Test(.reservedDesktop, .enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_WORKSPACE"] != nil))
  func quitAndRelaunchExactBundleWithDisposableKeychain() async throws {
    guard AXIsProcessTrusted() else { throw Failure(step: "Accessibility unavailable") }
    let env = ProcessInfo.processInfo.environment
    guard let path = env["TAMOK_TEST_WORKSPACE"], let hostPath = env["TAMOK_TEST_HOST"] else {
      throw Failure(step: "missing fixture binary or bundle")
    }
    let binary = URL(filePath: hostPath)
    let bundle = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
    let storage = try DisposableWorkspaceKeychain()
    defer { #expect(throws: Never.self) { try storage.remove() } }
    let id = storage.id
    let north = try DisposableHost(binary: binary, name: "North")
    defer { try? north.remove() }
    let south = try DisposableHost(binary: binary, name: "South")
    defer { try? south.remove() }
    try await north.start()
    try await south.start()
    try await south.setAuthState("idle")

    let first = try await launch(bundle, id)
    defer {
      if !first.isTerminated {
        first.forceTerminate()
      }
    }
    let ui = AXUIElementCreateApplication(first.processIdentifier)
    try await pair(north, in: ui)
    try await pair(south, in: ui)
    try await select("North", in: ui)
    try await click("Split Reader", in: ui)
    try await select("South", in: ui)
    let headings = try await verifySplit(in: ui)
    try await quit(first)
    let second = try await launch(bundle, id)
    defer {
      if !second.isTerminated {
        second.forceTerminate()
      }
    }
    #expect(second.processIdentifier != first.processIdentifier)
    let restored = try await verifySplit(in: AXUIElementCreateApplication(second.processIdentifier))
    #expect(restored == headings)
    try await quit(second)
    try await north.assertNoWrites()
    try await south.assertNoWrites()
    print("Native split restored across PIDs \(first.processIdentifier) and \(second.processIdentifier).")
  }

  func launch(
    _ bundle: URL, _ id: String, home: URL? = nil, environment: [String: String] = [:]
  ) async throws -> NSRunningApplication {
    let bundleID = "local.tamok.fixture-workspace"
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.createsNewApplicationInstance = true
    var environment = environment
    environment["TAMOK_DISPOSABLE_WORKSPACE"] = id
    if let home {
      environment["CFFIXED_USER_HOME"] = home.path
    }
    config.environment = environment
    let previous = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
      .map(\.processIdentifier))
    config.arguments = ["-ApplePersistenceIgnoreState", "YES"]
    let app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: config)
    guard !previous.contains(app.processIdentifier), app.bundleIdentifier == bundleID,
          app.bundleURL?.standardizedFileURL.path == bundle.path
    else {
      throw Failure(step: "unexpected bundle")
    }
    print("Opened disposable workspace PID \(app.processIdentifier).")
    return app
  }

  func quit(_ app: NSRunningApplication) async throws {
    let status = try await observeExit(of: app.processIdentifier) {
      guard app.terminate() else { throw Failure(step: "quit") }
    }
    guard status == 0 else { throw Failure(step: "PID \(app.processIdentifier) quit with wait status \(status)") }
  }

  private func pair(_ fixture: DisposableHost, in root: AXUIElement) async throws {
    try await pair(address: fixture.address, code: fixture.code, mode: .remember, in: root)
  }

  enum PairMode { case legacy, temporary, remember }

  func pair(address: String, code: String, mode: PairMode, in root: AXUIElement) async throws {
    try await click(mode == .legacy ? "Add Host" : "workspace.addHost", in: root)
    if mode != .legacy {
      let toggle: AXUIElement = try await wait("Remember this host toggle") {
        elements(root).first { text($0, "AXIdentifier") == "pair.remember" }
      }
      guard attribute(toggle, "AXEnabled") as? Bool == true else {
        throw Failure(step: "Remember this host disabled. Check the disposable app build and private Keychain.")
      }
      guard attribute(toggle, "AXValue") as? Int == 0 else { throw Failure(step: "remember must default off") }
      if mode == .remember {
        try press(toggle)
      }
    }
    try await fill(mode == .legacy ? "Host address" : "pair.address", value: address, in: root)
    try await fill(mode == .legacy ? "Pairing code" : "pair.code", value: code, in: root)
    let submit: AXUIElement = try await wait("enabled Pair button") {
      elements(root).first {
        (text($0, "AXIdentifier") == "pair.submit" || text($0, "AXTitle") == "Pair" ||
          text($0, "AXDescription") == "Pair") &&
          attribute($0, "AXEnabled") as? Bool == true
      }
    }
    try press(submit)
    let paired: Bool = try await wait("pair sheet dismissal") {
      let ui = elements(root)
      if ui.contains(where: { text($0, "AXValue").hasPrefix("Could not update the saved pairing") }) {
        return false
      }
      return ui.contains {
        text($0, "AXIdentifier") == "pair.code" || text($0, "AXSubrole") == "AXSecureTextField"
      } ? nil : true
    }
    guard paired else { throw Failure(step: "save pairing to disposable Keychain") }
  }

  func select(_ host: String, session: String = "auth", in root: AXUIElement) async throws {
    let row: AXUIElement = try await wait("session row on " + host) {
      elements(root).first { row in
        text(row, "AXRole") == "AXRow" && elements(row).contains {
          let label = text($0, "AXDescription")
          return label.contains(", " + host + " (") && label.localizedCaseInsensitiveContains(session)
        }
      }
    }
    guard AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success else {
      throw Failure(step: "select fixture session")
    }
  }

  private func verifySplit(in root: AXUIElement) async throws -> [String: String] {
    try await wait("both host-scoped headings, transcripts and distinct screens") {
      let ui = elements(root)
      let values = ui.compactMap { attribute($0, "AXValue") as? String }
      guard values.contains(where: { $0.contains("working…") }), values.contains(where: { $0.contains("ready") }),
            values.filter({ $0 == "Move the auth check into a middleware and add tests." }).count == 2
      else { return nil }
      var headings: [String: String] = [:]
      for element in ui where text(element, "AXIdentifier").hasPrefix("reader.tab.") {
        let title = text(element, "AXTitle") + " " + text(element, "AXDescription")
        for origin in ["North", "South"] where title.contains(origin + " (") {
          headings[origin] = text(element, "AXIdentifier")
        }
      }
      return headings.count == 2 ? headings : nil
    }
  }

  func click(_ name: String, in root: AXUIElement) async throws {
    try await press(control(name, in: root))
  }

  func fill(_ name: String, value: String, in root: AXUIElement) async throws {
    let field: AXUIElement = if name == "Pairing code" || name == "Host address" {
      // The older sheet has one ordinary field and one secure field, without identifiers.
      try await wait(name) {
        elements(root).first {
          text($0, "AXRole") == "AXTextField" &&
            (text($0, "AXSubrole") == "AXSecureTextField") == (name == "Pairing code")
        }
      }
    } else {
      try await control(name, in: root)
    }
    var pid: pid_t = 0
    guard CGPreflightPostEventAccess(), AXUIElementGetPid(field, &pid) == .success,
          AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    else { throw Failure(step: "focus " + name) }
    // Setting AXValue can update the native editor without notifying the SwiftUI binding.
    // Type into this app's focused field. The pairing code never passes through the pasteboard.
    let _: Bool = try await wait("focus " + name) {
      attribute(field, "AXFocused") as? Bool == true ? true : nil
    }
    for codeUnit in value.utf16 {
      for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else {
          throw Failure(step: "create fixture key event")
        }
        event.flags = []
        event.keyboardSetUnicodeString(stringLength: 1, unicodeString: [codeUnit])
        event.postToPid(pid)
      }
    }
    // Wait for the target run loop to consume the events before focusing the next field.
    if name == "pair.address" || name == "Host address" {
      let _: Bool = try await wait("fixture address entry") { text(field, "AXValue") == value ? true : nil }
    }
  }

  func control(_ name: String, in root: AXUIElement) async throws -> AXUIElement {
    try await wait(name) {
      elements(root).first {
        (text($0, "AXIdentifier") == name || text($0, "AXDescription") == name || text($0, "AXTitle") == name) &&
          attribute($0, "AXEnabled") as? Bool == true
      }
    }
  }

  private func press(_ element: AXUIElement) throws {
    guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
      throw Failure(step: "press control")
    }
  }

  func elements(_ root: AXUIElement) -> [AXUIElement] {
    var pending = [root]
    var seen = Set<AXUIElement>()
    var result: [AXUIElement] = []
    while let node = pending.popLast(), result.count < 2000 {
      guard seen.insert(node).inserted else { continue }
      result.append(node)
      pending += attribute(node, "AXChildren") as? [AXUIElement] ?? []
    }
    return result
  }

  func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success ? value : nil
  }

  func text(_ node: AXUIElement, _ key: String) -> String {
    attribute(node, key) as? String ?? ""
  }

  func wait<T>(_ step: String, timeout: Duration = Readiness.deadline, _ read: () throws -> T?) async throws -> T {
    let deadline = ContinuousClock.now + timeout
    while true {
      if let value = try read() {
        return value
      }
      // A busy main actor can resume after the deadline with the event already waiting.
      guard ContinuousClock.now < deadline else { throw Failure(step: step) }
      try await Task.sleep(for: .milliseconds(100))
    }
  }
}
