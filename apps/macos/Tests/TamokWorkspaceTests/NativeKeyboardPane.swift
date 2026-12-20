import AppKit
import ApplicationServices

extension NativeRestoreTests {
  struct KeyboardPane {
    let reader: AXUIElement
    let grid: AXUIElement
  }

  func openKeyboardSplit(_ app: NSRunningApplication) async throws -> KeyboardPane {
    let ui = AXUIElementCreateApplication(app.processIdentifier)
    try await waitForKeyboard(app)
    try await select("Private", session: "south", in: ui)
    let original = try await keyboardReader("south", in: ui)
    try await splitAndCheckFocus(app, original: original)
    try await select("Private", session: "north", in: ui)
    let sibling = try await keyboardReader("south", in: ui)
    let _: Bool = try await wait("south reader is passive before entering north") {
      ["Read-only preview", "Detached"].contains(keyboardState(sibling)) ? true : nil
    }
    return try await enterNorth(app)
  }

  private func splitAndCheckFocus(_ app: NSRunningApplication, original: AXUIElement) async throws {
    let ui = AXUIElementCreateApplication(app.processIdentifier)
    let originalHeading = try tab(for: original, in: ui)
    let originalID = text(originalHeading, "AXIdentifier")
    let windows = attribute(ui, "AXWindows") as? [AXUIElement] ?? []
    guard let window = windows.first(where: { elements($0).contains(original) }) else {
      throw Failure(step: "private reader window before split")
    }
    let split: AXUIElement = try await wait("enabled Split Reader menu item") {
      elements(ui).first {
        text($0, "AXRole") == "AXMenuItem" && text($0, "AXTitle") == "Split Reader" &&
          attribute($0, "AXEnabled") as? Bool == true
      }
    }
    guard AXUIElementPerformAction(split, kAXPressAction as CFString) == .success else {
      throw Failure(step: "press private Split Reader menu item")
    }
    let copyID: String = try await wait("two distinct south tabs after splitting") {
      let headings = elements(window).filter { text($0, "AXIdentifier").hasPrefix("reader.tab.") }
      guard headings.count == 2, headings.contains(where: { text($0, "AXIdentifier") == originalID }),
            let heading = headings.first(where: { text($0, "AXIdentifier") != originalID }) else { return nil }
      let title = text(heading, "AXTitle") + " " + text(heading, "AXDescription")
      guard title.contains("south"), title.contains("Private (") else { return nil }
      return text(heading, "AXIdentifier")
    }
    do {
      let _: Bool = try await wait("keyboard focus in the new split reader") {
        guard let focused = focusedElement(in: app) else { return nil }
        return text(focused, "AXIdentifier") == copyID ? true : nil
      }
    } catch {
      let focused = focusedElement(in: app)
      let role = focused.map { text($0, "AXRole") } ?? "none"
      throw Failure(step: "split copy visible, active \(app.isActive), focus role \(role), " +
        "original tab \(focused == originalHeading), split item \(focused == split)")
    }
  }

  func keyboardReader(_ name: String, in ui: AXUIElement) async throws -> AXUIElement {
    try await wait("private " + name + " reader") {
      let tree = elements(ui)
      let headings = tree.filter {
        let id = text($0, "AXIdentifier")
        guard id.hasPrefix("reader.tab.") else { return false }
        let label = text($0, "AXTitle") + " " + text($0, "AXDescription")
        return label.contains(name) && label.contains("Private (")
      }
      guard headings.count == 1, let heading = headings.first else { return nil }
      let paneID = text(heading, "AXIdentifier").dropFirst("reader.tab.".count)
      return tree.first { text($0, "AXIdentifier") == "reader.pane." + paneID }
    }
  }

  /// A reader's tab sits in its split's tab bar, outside the reader itself.
  private func tab(for reader: AXUIElement, in ui: AXUIElement) throws -> AXUIElement {
    let pane = text(reader, "AXIdentifier").dropFirst("reader.pane.".count)
    guard !pane.isEmpty, let tab = elements(ui).first(where: { text($0, "AXIdentifier") == "reader.tab." + pane })
    else { throw Failure(step: "fixture reader tab") }
    return tab
  }

  func focusHeading(in reader: AXUIElement, app: NSRunningApplication) async throws {
    let tab = try tab(for: reader, in: AXUIElementCreateApplication(app.processIdentifier))
    guard AXUIElementPerformAction(tab, kAXPressAction as CFString) == .success else {
      throw Failure(step: "focus fixture reader tab")
    }
    let _: Bool = try await wait("chosen reader tab has native focus") {
      focusedElement(in: app) == tab ? true : nil
    }
  }

  func enterNorth(_ app: NSRunningApplication) async throws -> KeyboardPane {
    let ui = AXUIElementCreateApplication(app.processIdentifier)
    let reader = try await keyboardReader("north", in: ui)
    guard !elements(reader).contains(where: { text($0, "AXIdentifier") == "terminal.keyboard" })
    else { throw Failure(step: "unexpected keyboard grant before explicit north entry") }
    try await focusHeading(in: reader, app: app)
    try await click("Enter Interactive Mode", in: reader)
    do {
      return try await wait("north interactive grid has native keyboard focus") {
        let tree = elements(reader)
        guard tree.contains(where: { text($0, "AXIdentifier") == "terminal.status" &&
                  text($0, "AXValue") == "Interactive terminal"
              }),
              let grid = tree.first(where: { text($0, "AXIdentifier") == "terminal.keyboard" }),
              gridHasFocus(grid, in: app) else { return nil }
        return KeyboardPane(reader: reader, grid: grid)
      }
    } catch {
      throw Failure(step: "north entry, active \(app.isActive), state " + keyboardState(reader))
    }
  }

  private static let closedKeyboardStates = [
    "Input unavailable", "Terminal selection expired", "Host timed out between terminal messages",
    "This Mac timed out sending the terminal selection", "This Mac timed out waiting for a terminal update",
    "This Mac timed out returning a terminal turn", "Disconnected",
    "Another pane", "Input limit", "Input queue full", "Paste exceeds",
  ]

  private func focusedElement(in app: NSRunningApplication) -> AXUIElement? {
    let ui = AXUIElementCreateApplication(app.processIdentifier)
    guard app.isActive, let focused = attribute(ui, "AXFocusedUIElement"),
          CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
    return unsafeDowncast(focused, to: AXUIElement.self)
  }

  func gridHasFocus(_ grid: AXUIElement, in app: NSRunningApplication) -> Bool {
    focusedElement(in: app) == grid
  }

  func keyboardState(_ reader: AXUIElement) -> String {
    let states = Self.closedKeyboardStates + ["Interactive terminal", "Read-only preview", "Detached", "Connecting"]
    guard let status = elements(reader).first(where: { text($0, "AXIdentifier") == "terminal.status" })
    else { return "unknown" }
    return states.first { text(status, "AXValue").hasPrefix($0) } ?? "unknown"
  }
}
