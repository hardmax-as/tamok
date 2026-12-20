import AppKit
import SwiftUI

/// Declarative entry for an AppKit-anchored `NSMenu` popped directly below a SwiftUI button.
enum AnchoredMenuEntry {
  case action(
    title: String,
    systemImage: String? = nil,
    enabled: Bool = true,
    checked: Bool = false,
    perform: () -> Void
  )
  case separator
  case submenu(title: String, systemImage: String? = nil, items: [Self])
}

/// Non-interactive flipped AppKit anchor sitting directly behind a menu trigger button.
/// Popping `NSMenu` directly against this view avoids macOS 26 SwiftUI `Menu` coordinate bugs inside
/// `NavigationSplitView` sidebar `List` rows, `.safeAreaBar` headers, split bars, and popovers.
final class AnchoredMenuAnchorView: NSView {
  override var isFlipped: Bool {
    true
  }

  override func hitTest(_: NSPoint) -> NSView? {
    nil
  }

  /// Directly below the leading edge of the trigger control in flipped view coordinates.
  var popUpOrigin: NSPoint {
    NSPoint(x: 0, y: bounds.height + 4)
  }

  private var activeTarget: AnchoredMenuTarget?

  func present(
    title: String = "",
    entries: [AnchoredMenuEntry],
    onOpenChange: ((Bool) -> Void)? = nil
  ) {
    guard !entries.isEmpty else { return }
    let built = AnchoredMenuBuilder.makeMenu(title: title, entries: entries)
    activeTarget = built.target
    onOpenChange?(true)
    defer {
      activeTarget = nil
      onOpenChange?(false)
    }
    built.menu.popUp(positioning: nil, at: popUpOrigin, in: self)
  }
}

/// Strong callback holder retained during a synchronous `NSMenu.popUp` tracking session.
final class AnchoredMenuTarget: NSObject {
  private var handlers: [Int: () -> Void] = [:]
  private var nextTag = 1

  func register(_ perform: @escaping () -> Void) -> Int {
    let tag = nextTag
    nextTag += 1
    handlers[tag] = perform
    return tag
  }

  @objc func invoke(_ sender: NSMenuItem) {
    handlers[sender.tag]?()
  }
}

/// Builds a native AppKit `NSMenu` from declarative `AnchoredMenuEntry` items (including nested submenus).
enum AnchoredMenuBuilder {
  static func makeMenu(
    title: String = "",
    entries: [AnchoredMenuEntry]
  ) -> (menu: NSMenu, target: AnchoredMenuTarget) {
    let target = AnchoredMenuTarget()
    let menu = build(title: title, entries: entries, target: target)
    return (menu, target)
  }

  private static func build(
    title: String,
    entries: [AnchoredMenuEntry],
    target: AnchoredMenuTarget
  ) -> NSMenu {
    let menu = NSMenu(title: title)
    menu.autoenablesItems = false
    for entry in entries {
      switch entry {
      case .separator:
        menu.addItem(.separator())
      case let .action(itemTitle, symbol, enabled, checked, perform):
        let item = NSMenuItem(
          title: itemTitle,
          action: enabled ? #selector(AnchoredMenuTarget.invoke(_:)) : nil,
          keyEquivalent: ""
        )
        item.isEnabled = enabled
        item.state = checked ? .on : .off
        if enabled {
          item.target = target
          item.tag = target.register(perform)
        }
        if let symbol {
          item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: itemTitle)
        }
        menu.addItem(item)
      case let .submenu(subTitle, symbol, items):
        let item = NSMenuItem(title: subTitle, action: nil, keyEquivalent: "")
        if let symbol {
          item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: subTitle)
        }
        item.submenu = build(title: subTitle, entries: items, target: target)
        menu.addItem(item)
      }
    }
    return menu
  }
}

private final class AnchoredMenuAnchorBox {
  weak var view: AnchoredMenuAnchorView?
}

private struct AnchoredMenuAnchorBridge: NSViewRepresentable {
  let box: AnchoredMenuAnchorBox

  func makeNSView(context _: Context) -> AnchoredMenuAnchorView {
    let view = AnchoredMenuAnchorView()
    box.view = view
    return view
  }

  func updateNSView(_ view: AnchoredMenuAnchorView, context _: Context) {
    if box.view !== view {
      box.view = view
    }
  }
}

/// Reusable button that presents a native `NSMenu` anchored directly below its own AppKit bounds.
struct AnchoredMenuButton<Label: View>: View {
  var title = ""
  let entries: () -> [AnchoredMenuEntry]
  var onOpenChange: ((Bool) -> Void)?
  @ViewBuilder let label: () -> Label
  @State private var anchorBox = AnchoredMenuAnchorBox()

  var body: some View {
    Button {
      anchorBox.view?.present(title: title, entries: entries(), onOpenChange: onOpenChange)
    } label: {
      label()
    }
    .buttonStyle(.plain)
    .background {
      AnchoredMenuAnchorBridge(box: anchorBox)
    }
  }
}
