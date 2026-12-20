import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Actions owned by the active `WorkspaceView` scene and invoked from menu-bar commands.
struct WorkspaceSceneActions {
  let openCommandPalette: () -> Void
  let focusSidebarSearch: () -> Void
  let toggleBroadcast: () -> Void
  let isBroadcastActive: Bool
}

extension FocusedValues {
  @Entry var workspaceSceneActions: WorkspaceSceneActions?
}

/// Resolves the active terminal view for menu-bar Find, Clear, Reset, and scrollback commands,
/// including detached terminal windows and searches while the Find Bar text field holds focus.
@MainActor
enum ActiveTerminalResolver {
  static func currentKeyboardGrid(
    workspace: Workspace?,
    detachedTerminal: LocalTerminal? = nil,
    keyWindow: NSWindow? = NSApp?.keyWindow
  ) -> MacTerminalSurface.KeyboardGrid? {
    if let grid = keyboardGrid(containing: keyWindow?.firstResponder) {
      return grid
    }
    if let detachedTerminal {
      return detachedTerminal
    }
    if let shell = workspace?.focusedLocalShell,
       let terminal = workspace?.local?.attachment(for: shell.id)
    {
      return terminal
    }
    return nil
  }

  static func currentLocalTerminal(
    workspace: Workspace?,
    detachedTerminal: LocalTerminal? = nil,
    keyWindow: NSWindow? = NSApp?.keyWindow
  ) -> LocalTerminal? {
    currentKeyboardGrid(
      workspace: workspace,
      detachedTerminal: detachedTerminal,
      keyWindow: keyWindow
    ) as? LocalTerminal
  }

  private static func keyboardGrid(containing responder: NSResponder?) -> MacTerminalSurface.KeyboardGrid? {
    var current = responder
    while let node = current {
      if let grid = node as? MacTerminalSurface.KeyboardGrid {
        return grid
      }
      current = node.nextResponder
    }
    return nil
  }
}

/// Pure scrollback navigation key matcher for `Shift+PageUp/Down/Home/End` and `Cmd+Home/End`.
nonisolated enum TerminalScrollAction: Equatable, Sendable {
  case pageUp
  case pageDown
  case scrollToTop
  case scrollToBottom
}

nonisolated enum TerminalScrollShortcut {
  static func action(
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags,
    isAlternateBuffer: Bool
  ) -> TerminalScrollAction? {
    let chord = modifiers.intersection([.shift, .control, .option, .command])
    switch (chord, Int(keyCode)) {
    case (.command, kVK_Home):
      return .scrollToTop
    case (.command, kVK_End):
      return .scrollToBottom
    case (.shift, kVK_PageUp) where !isAlternateBuffer:
      return .pageUp
    case (.shift, kVK_PageDown) where !isAlternateBuffer:
      return .pageDown
    case (.shift, kVK_Home) where !isAlternateBuffer:
      return .scrollToTop
    case (.shift, kVK_End) where !isAlternateBuffer:
      return .scrollToBottom
    default:
      return nil
    }
  }
}

extension LocalTerminal {
  /// Jumps to the previous OSC 133 semantic prompt above the viewport, or scrolls up one line when none exists.
  func jumpToPreviousPromptOrScrollUp() {
    if let row = renderer.previousSemanticPromptRow() {
      renderer.scrollTo(row: row)
    } else if renderer.canScroll {
      renderer.scrollUp(lines: 1)
    }
  }

  /// Jumps to the next OSC 133 semantic prompt below the viewport, or scrolls down one line when none exists.
  func jumpToNextPromptOrScrollDown() {
    if let row = renderer.nextSemanticPromptRow() {
      renderer.scrollTo(row: row)
    } else if renderer.canScroll {
      renderer.scrollDown(lines: 1)
    }
  }

  func scrollToTop() {
    guard renderer.canScroll else { return }
    renderer.scroll(toPosition: 0)
  }

  func scrollToBottom() {
    guard renderer.canScroll else { return }
    renderer.scroll(toPosition: 1)
  }

  func handleScrollShortcut(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, !renderer.hasMarkedText() else { return false }
    let isAlternate = renderer.terminalInputStateSnapshot()?.isAlternateBuffer ?? false
    guard let action = TerminalScrollShortcut.action(
      keyCode: event.keyCode,
      modifiers: event.modifierFlags,
      isAlternateBuffer: isAlternate
    ) else { return false }
    switch action {
    case .pageUp:
      renderer.pageUp()
    case .pageDown:
      renderer.pageDown()
    case .scrollToTop:
      scrollToTop()
    case .scrollToBottom:
      scrollToBottom()
    }
    return true
  }
}

extension WorkspaceMenuItems {
  var commandPalette: some View {
    Button("Command Palette…") { sceneActions?.openCommandPalette() }
      .keyboardShortcut("p", modifiers: .command)
      .disabled(sceneActions == nil || activeSceneWorkspace == nil)
  }

  @ViewBuilder var find: some View {
    let hasTerminal = resolvedTerminalGrid != nil
    Button("Find in Terminal…") { resolvedTerminalGrid?.performTerminalFind(.showFindBar) }
      .keyboardShortcut("f", modifiers: .command)
      .disabled(!hasTerminal)
    Button("Find Next") { resolvedTerminalGrid?.performTerminalFind(.findNext) }
      .keyboardShortcut("g", modifiers: .command)
      .disabled(!hasTerminal)
    Button("Find Previous") { resolvedTerminalGrid?.performTerminalFind(.findPrevious) }
      .keyboardShortcut("g", modifiers: [.command, .shift])
      .disabled(!hasTerminal)
    Button("Use Selection for Find") { resolvedTerminalGrid?.performTerminalFind(.useSelectionForFind) }
      .keyboardShortcut("e", modifiers: .command)
      .disabled(!hasTerminal)
    Divider()
    Button("Find in Sidebar") { sceneActions?.focusSidebarSearch() }
      .keyboardShortcut("l", modifiers: [.command, .shift])
      .disabled(sceneActions == nil || activeSceneWorkspace == nil)
  }

  @ViewBuilder var terminal: some View {
    let hasLocal = activeLocalTerminal != nil
    Button("Clear Scrollback") { activeLocalTerminal?.clearTerminalScrollback(nil) }
      .keyboardShortcut("k", modifiers: .command)
      .disabled(!hasLocal)
    Button("Reset Terminal") { activeLocalTerminal?.resetTerminalState(nil) }
      .keyboardShortcut("r", modifiers: [.command, .option])
      .disabled(!hasLocal)
    Divider()
    Button("Previous Prompt") { activeLocalTerminal?.jumpToPreviousPromptOrScrollUp() }
      .keyboardShortcut(.upArrow, modifiers: .command)
      .disabled(!hasLocal)
    Button("Next Prompt") { activeLocalTerminal?.jumpToNextPromptOrScrollDown() }
      .keyboardShortcut(.downArrow, modifiers: .command)
      .disabled(!hasLocal)
    Button("Scroll to Top") { activeLocalTerminal?.scrollToTop() }
      .keyboardShortcut(.home, modifiers: .command)
      .disabled(!hasLocal)
    Button("Scroll to Bottom") { activeLocalTerminal?.scrollToBottom() }
      .keyboardShortcut(.end, modifiers: .command)
      .disabled(!hasLocal)
  }

  /// Terminal and reader text size (`⌘+`, `⌘-`, `⌘0`). Unshifted US `⌘=` is handled alongside in scenes/terminals.
  @ViewBuilder var textSize: some View {
    Button("Make Text Bigger") { appearance?.increaseTerminalFontSize() }
      .keyboardShortcut("+", modifiers: .command)
      .disabled(appearance?.canIncreaseTerminalFontSize != true)
    Button("Make Text Smaller") { appearance?.decreaseTerminalFontSize() }
      .keyboardShortcut("-", modifiers: .command)
      .disabled(appearance?.canDecreaseTerminalFontSize != true)
    Button("Actual Size") { appearance?.resetTerminalFontSize() }
      .keyboardShortcut("0", modifiers: .command)
      .disabled(appearance == nil || appearance?.isDefaultTerminalFontSize == true)
  }
}

extension View {
  /// Scene-level keyboard aliases that complement the menu bar without adding duplicate visible menu items:
  /// `⇧⌘P` for Command Palette, and `⇧⌘[` / `⇧⌘]` for Previous/Next Tab alongside `⌃Tab`/`⇧⌃Tab`.
  /// Hosted inside an isolated child view so reading `workspace.layout` never invalidates `WorkspaceView.body`
  /// on tab switches.
  func workspaceKeyboardAliases(
    workspace: Workspace,
    openCommandPalette: @escaping () -> Void
  ) -> some View {
    background {
      WorkspaceKeyboardAliasesView(workspace: workspace, openCommandPalette: openCommandPalette)
    }
  }
}

private struct WorkspaceKeyboardAliasesView: View {
  let workspace: Workspace
  let openCommandPalette: () -> Void

  var body: some View {
    let canCycle = workspace.layout.focusedSplit.tabs.count >= 2
    Group {
      Button("Command Palette") { openCommandPalette() }
        .keyboardShortcut("p", modifiers: [.command, .shift])
      Button("Previous Tab") { workspace.layout.cycle(by: -1) }
        .keyboardShortcut("[", modifiers: [.command, .shift])
        .disabled(!canCycle)
      Button("Next Tab") { workspace.layout.cycle(by: 1) }
        .keyboardShortcut("]", modifiers: [.command, .shift])
        .disabled(!canCycle)
      ForEach(1 ... 9, id: \.self) { index in
        Button("Workspace \(index)") { workspace.selectSidebarPlace(at: index) }
          .keyboardShortcut(KeyEquivalent(Character(String(index))), modifiers: .control)
      }
      Button("Workspace 10") { workspace.selectSidebarPlace(at: 10) }
        .keyboardShortcut("0", modifiers: .control)
    }
    .opacity(0)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
