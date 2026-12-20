// Run against the development bundle in a logged-in Mac session with Accessibility access.
import AppKit
import ApplicationServices

struct SmokeFailure: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) {
    self.description = description
  }
}

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
  var value: CFTypeRef?
  guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
  return value
}

func string(_ element: AXUIElement, _ key: String) -> String {
  attribute(element, key) as? String ?? ""
}

func descendants(_ root: AXUIElement) -> [AXUIElement] {
  var pending = [root]
  var seen = Set<AXUIElement>()
  var elements: [AXUIElement] = []
  while let element = pending.popLast(), elements.count < 2000 {
    guard seen.insert(element).inserted else { continue }
    elements.append(element)
    pending += attribute(element, "AXChildren") as? [AXUIElement] ?? []
  }
  return elements
}

@MainActor
func waitFor<T>(_ description: String, _ read: () -> T?) async throws -> T {
  let deadline = ContinuousClock.now.advanced(by: .seconds(15))
  repeat {
    if let result = read() {
      return result
    }
    try await Task.sleep(for: .milliseconds(150))
  } while ContinuousClock.now < deadline
  throw SmokeFailure("Timed out waiting for \(description)")
}

func onscreenBounds(pid: pid_t) -> CGRect? {
  let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
  for window in windows where window[kCGWindowOwnerPID as String] as? Int32 == pid {
    guard window[kCGWindowLayer as String] as? Int == 0,
          let bounds = window[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
          rect.width > 350, rect.height > 200 else { continue }
    return rect
  }
  return nil
}

func press(_ element: AXUIElement) throws {
  guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
    throw SmokeFailure("Could not press the fixture control")
  }
}

@MainActor
struct WindowSmoke {
  let bundle: URL
  let bundleID = "local.tamok.fixture-workspace"

  func open(previous: NSRunningApplication? = nil) async throws -> NSRunningApplication {
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    guard running.allSatisfy({ $0.processIdentifier == previous?.processIdentifier }) else {
      throw SmokeFailure("A different Tamok instance is running")
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.arguments = ["--fixtures"]
    let app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: config)
    guard app.bundleIdentifier == bundleID, app.bundleURL?.standardizedFileURL.path == bundle.path else {
      throw SmokeFailure("Launch Services returned a different bundle")
    }
    return app
  }

  func readerWindow(_ app: NSRunningApplication, phase: String) async throws -> AXUIElement {
    let pid = app.processIdentifier
    let root = AXUIElementCreateApplication(pid)
    let (window, rect): (AXUIElement, CGRect) = try await waitFor("visible Tamok Workspace window on PID \(pid)") {
      let windows = attribute(root, "AXWindows") as? [AXUIElement] ?? []
      guard let window = windows.first(where: { string($0, "AXTitle") == "Tamok Workspace" }),
            let rect = onscreenBounds(pid: pid) else { return nil }
      return (window, rect)
    }
    print("\(phase) pid=\(pid) AXWindow=Tamok Workspace onscreen=\(rect)")
    return window
  }

  func selectReview(host: String, window: AXUIElement) async throws {
    let row: AXUIElement = try await waitFor("\(host) fixture row") {
      descendants(window).first { element in
        string(element, "AXRole") == "AXRow" && descendants(element).contains {
          string($0, "AXDescription").hasPrefix("Review trail notes, \(host),")
        }
      }
    }
    guard AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success else {
      throw SmokeFailure("Could not select the \(host) fixture row")
    }
  }

  func focusedHeading(pid: pid_t) -> String? {
    let root = AXUIElementCreateApplication(pid)
    guard let element = attribute(root, "AXFocusedUIElement"), CFGetTypeID(element) == AXUIElementGetTypeID() else {
      return nil
    }
    let id = string(unsafeDowncast(element, to: AXUIElement.self), "AXIdentifier")
    return id.hasPrefix("reader.tab.") ? id : nil
  }

  func checkControls(in window: AXUIElement, pid: pid_t) async throws {
    let newTab: AXUIElement = try await waitFor("enabled New Tab") {
      descendants(window).first { string($0, "AXIdentifier") == "reader.newTab" && enabled($0) }
    }
    try press(newTab)
    try await selectReview(host: "Ridge", window: window)
    let leftID: String = try await waitFor("enabled tab controls and Ridge content") {
      let ui = descendants(window)
      guard hasContent("Ridge", in: ui),
            ui.contains(where: { string($0, "AXIdentifier") == "reader.newTab" && enabled($0) }),
            ui.contains(where: { isButton($0, "Close Tab") }),
            let tab = ui.first(where: {
              string($0, "AXIdentifier").hasPrefix("reader.tab.") && string($0, "AXValue") == "Selected"
            })
      else { return nil }
      return string(tab, "AXIdentifier")
    }
    print("New Tab and Close Tab enabled. Ridge transcript and screen visible.")
    try pressMenu("Readers", "Split Reader", pid: pid)
    let rightID: String = try await waitFor("native focus in the new right split") {
      guard let id = focusedHeading(pid: pid), id != leftID else { return nil }
      return id
    }
    try await selectReview(host: "Valley", window: window)
    let _: Bool = try await waitFor("side-by-side Ridge and Valley content") {
      let ui = descendants(window)
      return hasContent("Ridge", in: ui) && hasContent("Valley", in: ui) ? true : nil
    }
    try pressMenu("Readers", "Focus Other Split", pid: pid)
    let _: Bool = try await waitFor("native focus in the left split") {
      focusedHeading(pid: pid) == leftID ? true : nil
    }
    try pressMenu("File", "Close Tab", pid: pid)
    let close: AXUIElement = try await waitFor("native focus and content in the surviving Valley split") {
      let ui = descendants(window)
      guard focusedHeading(pid: pid) == rightID, hasContent("Valley", in: ui),
            !ui.contains(where: { string($0, "AXIdentifier") == leftID }) else { return nil }
      return ui.first { string($0, "AXIdentifier") == rightID.replacingOccurrences(of: ".tab.", with: ".close.") }
    }
    print("AX focus moved right → left → surviving right split. Valley kept its tab, transcript and screen.")
    try press(close) // Discard this check’s tab.
  }

  private func hasContent(_ host: String, in ui: [AXUIElement]) -> Bool {
    let values = ui.map { string($0, "AXValue") }
    let screen = "\(host) · review screen"
    return values.contains("\(host) · review transcript.") && values.contains { $0.contains(screen) }
  }

  private func pressMenu(_ menu: String, _ title: String, pid: pid_t) throws {
    let root = AXUIElementCreateApplication(pid)
    guard let bar = attribute(root, "AXMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID(),
          let item = descendants(unsafeDowncast(bar, to: AXUIElement.self)).first(where: {
            string($0, "AXRole") == "AXMenuBarItem" && string($0, "AXTitle") == menu
          }) else { throw SmokeFailure("Missing \(menu) menu") }
    try press(item)
    guard let entry = descendants(item).first(where: {
      string($0, "AXTitle") == title && enabled($0)
    }) else { throw SmokeFailure("Missing enabled \(menu) menu item \(title)") }
    try press(entry)
  }

  func run() async throws {
    guard ProcessInfo.processInfo.environment["TAMOK_ALLOW_FOREGROUND_TESTS"] == "1" else {
      throw SmokeFailure("Window smoke requires a reserved desktop and TAMOK_ALLOW_FOREGROUND_TESTS=1")
    }
    guard AXIsProcessTrusted() else { throw SmokeFailure("Native smoke requires Accessibility access") }
    let app = try await open()
    defer {
      if !app.isTerminated {
        app.terminate()
      }
    }
    let first = try await readerWindow(app, phase: "first open")
    try await checkControls(in: first, pid: app.processIdentifier)
    guard let close = descendants(first).first(where: { string($0, "AXSubrole") == "AXCloseButton" }) else {
      throw SmokeFailure("Missing workspace window close button")
    }
    try press(close)
    let _: Bool = try await waitFor("fixture window to close") {
      let ax = AXUIElementCreateApplication(app.processIdentifier)
      let windows = attribute(ax, "AXWindows") as? [AXUIElement] ?? []
      return windows.isEmpty && onscreenBounds(pid: app.processIdentifier) == nil ? true : nil
    }
    let reopened = try await open(previous: app)
    defer {
      if !reopened.isTerminated {
        reopened.terminate()
      }
    }
    let second = try await readerWindow(reopened, phase: "reopen")
    try await checkControls(in: second, pid: reopened.processIdentifier)
    reopened.terminate()
    let _: Bool = try await waitFor("fixture to quit") { reopened.isTerminated ? true : nil }
  }

  private func enabled(_ element: AXUIElement) -> Bool {
    attribute(element, "AXEnabled") as? Bool == true
  }

  private func isButton(_ element: AXUIElement, _ label: String) -> Bool {
    string(element, "AXRole") == "AXButton" && string(element, "AXDescription") == label && enabled(element)
  }
}

do {
  let path = CommandLine.arguments.dropFirst().first ?? "apps/macos/.build/Tamok Workspace.app"
  let bundle = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
  try await WindowSmoke(bundle: bundle).run()
} catch {
  print("FAIL \(error)")
  exit(1)
}
