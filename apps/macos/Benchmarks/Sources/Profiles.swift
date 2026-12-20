import ApplicationServices
import Foundation

/// A user action performed through Accessibility on the launched instance: a menu item or a button.
enum UIAction {
  case menu([String])
  case button(String)
  /// A key posted to the measured process only, for apps whose tabs have no menu item.
  case key(Character, command: Bool)

  var label: String {
    switch self {
    case let .menu(path): path.joined(separator: " > ")
    case let .button(title): "button " + title
    case let .key(key, command): (command ? "cmd+" : "") + String(key)
    }
  }
}

/// One Accessibility press: when the search for the control began, when the press was sent and when
/// the app answered it.
struct Press {
  let searched: UInt64
  let pressed: UInt64
  let returned: UInt64
}

/// Accessibility actions on one process this harness launched. Works while the app is in the
/// background and never touches another process.
struct Accessibility {
  let app: AXUIElement
  let pid: pid_t

  init(pid: pid_t) {
    self.pid = pid
    app = AXUIElementCreateApplication(pid)
  }

  /// True once the app answers an Accessibility request. A short messaging timeout keeps a busy
  /// app from holding each poll for the default six seconds.
  func responds() -> Bool {
    AXUIElementSetMessagingTimeout(app, 0.25)
    defer { AXUIElementSetMessagingTimeout(app, 0) }
    var role: CFTypeRef?
    return AXUIElementCopyAttributeValue(app, "AXRole" as CFString, &role) == .success
  }

  func perform(_ action: UIAction) -> Bool {
    press(action) != nil
  }

  /// Finds the control, then presses it. The harness's own search, one Accessibility round trip per
  /// attribute it reads, ends before `pressed`, so a clock started there leaves it out.
  func press(_ action: UIAction) -> Press? {
    let searched = BenchClock.now()
    if case let .key(key, command) = action {
      // A key goes to the measured process only, and never while another app is in front.
      guard Windows.frontmost(pid: pid) else { return nil }
      let pressed = BenchClock.now()
      KeyPoster(pid: pid).press(key, command: command)
      return Press(searched: searched, pressed: pressed, returned: BenchClock.now())
    }
    let control: AXUIElement? = switch action {
    case let .menu(path): menuItem(path)
    case let .button(title): button(title)
    case .key: nil
    }
    guard let control else { return nil }
    let pressed = BenchClock.now()
    guard AXUIElementPerformAction(control, kAXPressAction as CFString) == .success else { return nil }
    return Press(searched: searched, pressed: pressed, returned: BenchClock.now())
  }

  /// SwiftUI fills its menus when they open. If the item is missing or disabled, open and close
  /// its menu once, then try again. Titles between the first and the last name submenus.
  private func menuItem(_ path: [String]) -> AXUIElement? {
    guard let top = path.first, path.count > 1 else { return nil }
    for attempt in 0 ..< 2 {
      guard let bar = element(app, "AXMenuBar"),
            let menu = children(bar).first(where: { text($0, "AXTitle") == top }) else { return nil }
      if let item = item(path.dropFirst(), in: menu), value(item, "AXEnabled") as? Bool == true {
        return item
      }
      guard attempt == 0 else { break }
      AXUIElementPerformAction(menu, kAXPressAction as CFString)
      usleep(200_000)
      for open in children(menu) {
        AXUIElementPerformAction(open, kAXCancelAction as CFString)
      }
    }
    return nil
  }

  /// Follows titled items down through the menu and its submenus.
  private func item(_ titles: ArraySlice<String>, in menu: AXUIElement) -> AXUIElement? {
    guard let title = titles.first,
          let found = children(menu).flatMap({ children($0) }).first(where: { text($0, "AXTitle") == title })
    else { return nil }
    return titles.count == 1 ? found : item(titles.dropFirst(), in: found)
  }

  /// Moves and sizes the app's main window, in screen points from the top left.
  func resizeWindow(to size: CGSize, origin: CGPoint) -> Bool {
    let windows = value(app, "AXWindows") as? [AXUIElement] ?? []
    guard let window = element(app, "AXMainWindow") ?? windows.first else { return false }
    var point = origin
    var extent = size
    guard let position = AXValueCreate(.cgPoint, &point), let dimensions = AXValueCreate(.cgSize, &extent) else {
      return false
    }
    // Size first: a large window moved near the bottom of the screen would be pushed back up.
    let sized = AXUIElementSetAttributeValue(window, "AXSize" as CFString, dimensions)
    let moved = AXUIElementSetAttributeValue(window, "AXPosition" as CFString, position)
    return moved == .success && sized == .success
  }

  private func button(_ title: String) -> AXUIElement? {
    guard let window = element(app, "AXFocusedWindow") ?? element(app, "AXMainWindow") else { return nil }
    var pending = [window]
    var visited = 0
    while let node = pending.popLast(), visited < 3000 {
      visited += 1
      if text(node, "AXRole") == "AXButton", text(node, "AXTitle") == title || text(node, "AXDescription") == title {
        return node
      }
      pending += children(node)
    }
    return nil
  }

  private func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success ? result : nil
  }

  private func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
    guard let result = value(node, key), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
    return unsafeDowncast(result, to: AXUIElement.self)
  }

  private func children(_ node: AXUIElement) -> [AXUIElement] {
    value(node, "AXChildren") as? [AXUIElement] ?? []
  }

  private func text(_ node: AXUIElement, _ key: String) -> String? {
    value(node, key) as? String
  }
}

/// How each kind of app opens and selects terminal tabs, as a user would from its menus.
struct AppProfile {
  let name: String
  let arguments: [String]
  /// The app opens a terminal tab by itself on launch, so the launch test must not open one.
  let opensTerminalOnLaunch: Bool
  /// The first terminal after launch. Defaults to `newTab`.
  let firstTab: UIAction?
  let newTab: UIAction
  /// The tab the launch test opens after the first one: a menu item every profiled app has, so
  /// its time to typing compares like with like.
  let nextTab: UIAction
  let selectTab: (Int) -> UIAction
  let extraEnvironment: (UUID) -> [String: String]

  /// Tamok Workspace in its disposable mode: its own preferences suite, Keychain file and no
  /// source of external sessions. Requires a build with DEBUG or TAMOK_KEYBOARD_FIXTURE.
  /// The empty pane and the tab bar both offer a "New Terminal" button. Buttons work while the app
  /// is in the background; its menus can only be opened while it is active.
  static let tamok = AppProfile(
    name: "tamok", arguments: [], opensTerminalOnLaunch: false, firstTab: nil,
    newTab: .button("New Terminal"), nextTab: .menu(["File", "New Terminal Tab"]),
    selectTab: { .menu(["Readers", "Select Tab \($0)"]) },
    extraEnvironment: { ["TAMOK_DISPOSABLE_WORKSPACE": $0.uuidString] }
  )

  /// Any terminal app. Menu titles and whether it opens a terminal on launch come from the command line.
  static func generic(options: Options) -> AppProfile {
    let selectTab = options.selectTabMenu
    return AppProfile(
      name: "generic", arguments: options.appArguments, opensTerminalOnLaunch: options.terminalOnLaunch,
      firstTab: options.firstTabButton.map { .button($0) }, newTab: .menu(options.newTabMenu),
      nextTab: .menu(options.newTabMenu),
      selectTab: { number in
        if let key = options.selectTabKey {
          let spec = key.replacingOccurrences(of: "%d", with: String(number))
          return .key(Character(String(spec.last ?? "1")), command: spec.hasPrefix("cmd+"))
        }
        return .menu(selectTab.map { $0.replacingOccurrences(of: "%d", with: String(number)) })
      },
      extraEnvironment: { _ in [:] }
    )
  }

  static func named(_ options: Options) throws -> AppProfile {
    switch options.profile {
    case "tamok": tamok
    case "generic": generic(options: options)
    default: throw BenchError("unknown profile \(options.profile); use tamok or generic")
    }
  }
}
