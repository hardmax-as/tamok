import AppKit
import Carbon.HIToolbox
@testable import SwiftTerm
import SwiftUI
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalTextSizeTests {
  @Test func appearanceStorePersistsClampsAndResetsTerminalFontSize() throws {
    let suite = "test-terminal-font-size-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = WorkspaceAppearanceStore(defaults: defaults, returningUser: true)
    #expect(store.terminalFontSize == WorkspaceAppearanceStore.defaultTerminalFontSize)
    #expect(store.isDefaultTerminalFontSize)
    #expect(store.isDefault)
    #expect(store.canIncreaseTerminalFontSize)
    #expect(store.canDecreaseTerminalFontSize)

    store.increaseTerminalFontSize()
    #expect(store.terminalFontSize == 14)
    #expect(!store.isDefaultTerminalFontSize)
    #expect(!store.isDefault)

    let reloaded = WorkspaceAppearanceStore(defaults: defaults, returningUser: true)
    #expect(reloaded.terminalFontSize == 14)

    reloaded.terminalFontSize = 99
    #expect(reloaded.terminalFontSize == WorkspaceAppearanceStore.maxTerminalFontSize)
    #expect(!reloaded.canIncreaseTerminalFontSize)
    reloaded.increaseTerminalFontSize()
    #expect(reloaded.terminalFontSize == WorkspaceAppearanceStore.maxTerminalFontSize)

    reloaded.terminalFontSize = 2
    #expect(reloaded.terminalFontSize == WorkspaceAppearanceStore.minTerminalFontSize)
    #expect(!reloaded.canDecreaseTerminalFontSize)
    reloaded.decreaseTerminalFontSize()
    #expect(reloaded.terminalFontSize == WorkspaceAppearanceStore.minTerminalFontSize)

    reloaded.terminalFontSize = .nan
    #expect(reloaded.terminalFontSize == WorkspaceAppearanceStore.defaultTerminalFontSize)

    reloaded.increaseTerminalFontSize()
    reloaded.resetDefaults()
    #expect(reloaded.terminalFontSize == WorkspaceAppearanceStore.defaultTerminalFontSize)
    #expect(reloaded.isDefault)
    #expect(WorkspaceAppearanceStore(defaults: defaults, returningUser: true).terminalFontSize == 13)
  }

  @Test func shortcutMatcherSupportsNorwegianAndUSLayouts() {
    // Norwegian layout: unshifted +, -, 0.
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "+", keyCode: UInt16(kVK_ANSI_Minus), modifiers: .command
      ) == .increase
    )
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "-", keyCode: UInt16(kVK_ANSI_Slash), modifiers: .command
      ) == .decrease
    )
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "0", keyCode: UInt16(kVK_ANSI_0), modifiers: .command
      ) == .reset
    )
    // Norwegian Shift+0 produces "=" — must not zoom.
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "=", keyCode: UInt16(kVK_ANSI_0), modifiers: [.command, .shift]
      ) == nil
    )

    // US layout: unshifted = and Shift+= ("+").
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "=", keyCode: UInt16(kVK_ANSI_Equal), modifiers: .command
      ) == .increase
    )
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "+", keyCode: UInt16(kVK_ANSI_Equal), modifiers: [.command, .shift]
      ) == .increase
    )
  }

  @Test func shortcutMatcherSupportsKeypadAndRejectsUnrelatedChords() {
    // Numeric keypad variants include `.numericPad` in AppKit modifierFlags.
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "+", keyCode: UInt16(kVK_ANSI_KeypadPlus), modifiers: [.command, .numericPad]
      ) == .increase
    )
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "-", keyCode: UInt16(kVK_ANSI_KeypadMinus), modifiers: [.command, .numericPad]
      ) == .decrease
    )
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "0", keyCode: UInt16(kVK_ANSI_Keypad0), modifiers: [.command, .numericPad]
      ) == .reset
    )
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "+", keyCode: UInt16(kVK_ANSI_Equal), modifiers: [.command, .option]
      ) == nil
    )
    #expect(
      TerminalTextSizeShortcut.action(
        charactersIgnoringModifiers: "+", keyCode: UInt16(kVK_ANSI_Equal), modifiers: []
      ) == nil
    )
  }

  @Test func liveFontResizeUpdatesLocalTerminalDimensionsAndRemoteGridSize() throws {
    _ = NSApplication.shared
    let suite = "test-live-font-sync-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let local = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    let terminal = LocalTerminal()
    terminal.frame = NSRect(x: 0, y: 0, width: 720, height: 400)
    terminal.layoutSubtreeIfNeeded()
    let initialDims = terminal.renderer.terminalDimensions
    local.attachments[UUID()] = terminal

    local.applyTerminalTheme(backdrop: .tamokdalen, contrast: .standard, reduceTransparency: false, fontSize: 20)
    #expect(local.terminalFontSize == 20)
    #expect(terminal.renderer.font.pointSize == 20)
    let zoomedDims = terminal.renderer.terminalDimensions
    #expect(zoomedDims.cols < initialDims.cols)
    #expect(zoomedDims.rows < initialDims.rows)

    local.applyTerminalTheme(backdrop: .tamokdalen, contrast: .standard, reduceTransparency: false, fontSize: 13)
    #expect(terminal.renderer.font.pointSize == 13)
    #expect(terminal.renderer.terminalDimensions == initialDims)

    // Remote paired interactive surface also updates font and frame dimensions in place.
    let remote = MacTerminalSurface.KeyboardGrid()
    remote.show(TerminalGrid(columns: 80, rows: 24, vt: Data("hello".utf8)), reduceTransparency: false)
    let baseFrame = remote.frame.size
    remote.applyTerminalTheme(.tamokdalen, minimumContrastRatio: 4.5, reduceTransparency: false, fontSize: 20)
    #expect(remote.renderer.font.pointSize == 20)
    #expect(remote.renderer.terminalDimensions == TerminalDimensions(cols: 80, rows: 24))
    #expect(remote.frame.size.width > baseFrame.width)
    #expect(remote.frame.size.height > baseFrame.height)

    remote.applyTerminalTheme(.tamokdalen, minimumContrastRatio: 4.5, reduceTransparency: false, fontSize: 13)
    #expect(remote.renderer.terminalDimensions == TerminalDimensions(cols: 80, rows: 24))
    #expect(remote.frame.size == baseFrame)
  }

  @Test func viewMenuAndUnshiftedEqualsAliasAdjustTextSizeAcrossKeyboards() throws {
    _ = NSApplication.shared
    let appearance = WorkspaceAppearanceStore()
    let items = WorkspaceMenuItems(focused: nil, draft: nil, appearance: appearance)
    let menu = NSHostingMenu(rootView: items.textSize)
    menu.update()

    let bigger = try #require(menu.item(withTitle: "Make Text Bigger"))
    let smaller = try #require(menu.item(withTitle: "Make Text Smaller"))
    let actual = try #require(menu.item(withTitle: "Actual Size"))
    #expect(bigger.keyEquivalent == "+" && bigger.keyEquivalentModifierMask == .command)
    #expect(smaller.keyEquivalent == "-" && smaller.keyEquivalentModifierMask == .command)
    #expect(actual.keyEquivalent == "0" && actual.keyEquivalentModifierMask == .command)
    #expect(bigger.isEnabled && smaller.isEnabled && !actual.isEnabled)

    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    #expect(try menu.performKeyEquivalent(with: window.key("+", code: UInt16(kVK_ANSI_Minus), flags: .command)))
    #expect(appearance.terminalFontSize == 14)

    let updatedMenu = NSHostingMenu(rootView: items.textSize)
    updatedMenu.update()
    #expect(try #require(updatedMenu.item(withTitle: "Actual Size")).isEnabled)
    #expect(try updatedMenu.performKeyEquivalent(with: window.key("0", code: UInt16(kVK_ANSI_0), flags: .command)))
    #expect(appearance.terminalFontSize == 13)

    // Focused terminal handles unshifted US ⌘= via onTextSizeStep without sending "=" to the PTY.
    let terminal = LocalTerminal()
    window.contentView = terminal
    try #require(window.makeFirstResponder(terminal))
    var sentBytes = Data()
    terminal.onInput = { sentBytes.append($0) }
    terminal.onTextSizeStep = { appearance.stepTerminalFontSize(by: $0) }

    let usEquals = try window.key("=", code: UInt16(kVK_ANSI_Equal), flags: .command)
    #expect(terminal.performKeyEquivalent(with: usEquals))
    #expect(appearance.terminalFontSize == 14)
    #expect(sentBytes.isEmpty)
  }
}
