import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Terminal text-size zoom shortcuts across Norwegian, US, and numeric-keypad layouts.
nonisolated enum TerminalTextSizeAction: Equatable, Sendable {
  case increase
  case decrease
  case reset
}

nonisolated enum TerminalTextSizeShortcut {
  /// Matches any text-size zoom chord (`⌘+`, `⌘=`, US `⇧⌘+`, `⌘-`, `⌘0`, and keypad variants).
  static func action(
    charactersIgnoringModifiers: String?,
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags
  ) -> TerminalTextSizeAction? {
    let chord = modifiers.intersection([.shift, .control, .option, .command])
    if chord == [.command, .shift] {
      // US Shift+= produces "+"; Norwegian Shift+0 produces "=" and must not zoom.
      return charactersIgnoringModifiers == "+" ? .increase : nil
    }
    guard chord == .command else { return nil }
    return keypadAction(for: Int(keyCode)) ?? characterAction(for: charactersIgnoringModifiers)
  }

  /// True only for unshifted `⌘=` (US keyboard), which AppKit's `⌘+` menu item does not match.
  static func isUnshiftedEqualsAlias(for event: NSEvent) -> Bool {
    guard event.type == .keyDown else { return false }
    let chord = event.modifierFlags.intersection([.shift, .control, .option, .command])
    return chord == .command && event.charactersIgnoringModifiers == "="
  }

  private static func keypadAction(for keyCode: Int) -> TerminalTextSizeAction? {
    switch keyCode {
    case kVK_ANSI_KeypadPlus: .increase
    case kVK_ANSI_KeypadMinus: .decrease
    case kVK_ANSI_Keypad0: .reset
    default: nil
    }
  }

  private static func characterAction(for characters: String?) -> TerminalTextSizeAction? {
    switch characters {
    case "+", "=": .increase
    case "-": .decrease
    case "0": .reset
    default: nil
    }
  }
}

extension View {
  /// Supports unshifted US `⌘=` in Workspace scenes without duplicating the `View` menu's `⌘+` item.
  func terminalTextSizeEqualsAlias(appearance: WorkspaceAppearanceStore) -> some View {
    background {
      Button("Make Text Bigger") { appearance.increaseTerminalFontSize() }
        .keyboardShortcut("=", modifiers: .command)
        .disabled(!appearance.canIncreaseTerminalFontSize)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}
