import AppKit
import SwiftUI

/// Persistent AppKit container that swaps `LocalTerminal` subviews in place so tab switches never tear down
/// and rebuild the SwiftUI `NSViewRepresentable` host.
final class LocalTerminalContainerView: NSView {
  private(set) weak var current: LocalTerminal?

  override var isFlipped: Bool {
    true
  }

  func show(_ terminal: LocalTerminal) {
    if current === terminal, terminal.superview === self {
      if terminal.frame != bounds {
        terminal.frame = bounds
      }
      return
    }
    if let previous = current, previous !== terminal, previous.superview === self {
      previous.removeFromSuperview()
    }
    if terminal.superview !== self {
      terminal.removeFromSuperview()
      terminal.frame = bounds
      terminal.autoresizingMask = [.width, .height]
      addSubview(terminal)
    } else if terminal.frame != bounds {
      terminal.frame = bounds
    }
    current = terminal
  }
}

struct LocalTerminalView: NSViewRepresentable {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var colorScheme
  @Environment(WorkspaceAppearanceStore.self) private var appearance: WorkspaceAppearanceStore?
  @Environment(TerminalPreferencesStore.self) private var terminalPreferences: TerminalPreferencesStore?
  let terminal: LocalTerminal
  var backdrop: WorkspaceBackdrop?
  var terminalContrast: TerminalContrastLevel?
  var terminalFontSize: CGFloat?
  var contextMenuActions = TerminalContextMenuActions()
  var onFocusRequest: (() -> Void)?

  func makeNSView(context _: Context) -> LocalTerminalContainerView {
    let container = LocalTerminalContainerView()
    terminal.onFocusRequest = onFocusRequest
    terminal.contextMenuActions = contextMenuActions
    terminal.onTextSizeStep = { [weak appearance] delta in
      appearance?.stepTerminalFontSize(by: delta)
    }
    applyTheme(to: terminal)
    container.show(terminal)
    return container
  }

  func updateNSView(_ container: LocalTerminalContainerView, context _: Context) {
    terminal.onFocusRequest = onFocusRequest
    terminal.contextMenuActions = contextMenuActions
    terminal.onTextSizeStep = { [weak appearance] delta in
      appearance?.stepTerminalFontSize(by: delta)
    }
    applyTheme(to: terminal)
    container.show(terminal)
  }

  private func applyTheme(to terminal: LocalTerminal) {
    let activeBackdrop = backdrop ?? appearance?.resolvedBackdrop(for: colorScheme) ?? .tamokdalen
    let activeContrast = terminalContrast ?? appearance?.terminalContrast ?? .standard
    let activeFontSize = terminalFontSize ?? appearance?.terminalFontSize
      ?? WorkspaceAppearanceStore.defaultTerminalFontSize
    let prefs = terminalPreferences?.snapshot ?? .default
    terminal.applyTerminalPreferences(prefs)
    terminal.applyTerminalTheme(
      .palette(for: activeBackdrop),
      minimumContrastRatio: activeContrast.ratio,
      reduceTransparency: reduceTransparency,
      fontSize: activeFontSize,
      fontFamily: prefs.fontFamily,
      cursorStyle: prefs.swiftTermCursorStyle
    )
  }
}
