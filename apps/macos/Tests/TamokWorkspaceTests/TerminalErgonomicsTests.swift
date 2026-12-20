import AppKit
import Carbon.HIToolbox
@testable import SwiftTerm
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalErgonomicsTests {
  @Test func findBarOpensSearchesNavigatesAndRestoresFocusToTerminal() throws {
    _ = NSApplication.shared
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let terminal = LocalTerminal()
    window.contentView = terminal
    terminal.frame = NSRect(x: 0, y: 0, width: 720, height: 400)
    terminal.layoutSubtreeIfNeeded()
    try #require(window.makeFirstResponder(terminal))

    terminal.renderer.feed(text: "alpha beta\r\ngamma alpha\r\ndelta\r\n")
    terminal.performTerminalFind(.showFindBar)
    #expect(terminal.renderer.isFindBarVisible)
    terminal.layoutSubtreeIfNeeded()

    let findBar = try #require(terminal.renderer.subviews.compactMap { $0 as? TamokTerminalFindBarView }.first)
    let findBarInWindow = findBar.convert(NSPoint(x: findBar.bounds.midX, y: findBar.bounds.midY), to: nil)
    let pointInSuperview = terminal.superview?.convert(findBarInWindow, from: nil) ?? findBarInWindow
    let hit = try #require(terminal.hitTest(pointInSuperview))
    #expect(hit === findBar || hit.isDescendant(of: findBar))
    findBar.searchText = "alpha"
    terminal.renderer.findBarSearchTextChanged(findBar)
    #expect(terminal.renderer.getSelection() == "alpha")

    terminal.performTerminalFind(.findNext)
    #expect(terminal.renderer.getSelection() == "alpha")
    terminal.performTerminalFind(.findPrevious)
    #expect(terminal.renderer.getSelection() == "alpha")

    findBar.dismiss()
    #expect(!terminal.renderer.isFindBarVisible)
    #expect(window.firstResponder === terminal)
    terminal.terminate()
  }

  @Test func remotePairedTerminalFindAndSelectAllDoNotBlurDetach() throws {
    _ = NSApplication.shared
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let pasteboard = NSPasteboard(name: .init("local.tamok.remote-find.\(UUID().uuidString)"))
    let grid = MacTerminalSurface.KeyboardGrid(pasteboard: pasteboard)
    var blurCount = 0
    grid.onBlur = { blurCount += 1 }
    window.contentView = grid
    grid.show(
      TerminalGrid(columns: 60, rows: 12, vt: Data("hello remote   \r\nworld  \r\n".utf8)),
      reduceTransparency: false
    )
    grid.layoutSubtreeIfNeeded()
    try #require(window.makeFirstResponder(grid))

    grid.selectAll(nil)
    #expect(grid.canCopy)
    grid.copy(nil)
    let copied = try #require(pasteboard.string(forType: .string))
    #expect(copied.contains("hello remote"))
    #expect(!copied.contains("hello remote   "))

    grid.performTerminalFind(.showFindBar)
    #expect(grid.renderer.isFindBarVisible)
    #expect(blurCount == 0)
    grid.performTerminalFind(.hideFindBar)
    #expect(!grid.renderer.isFindBarVisible)
    #expect(window.firstResponder === grid)
  }

  @Test func clearScrollbackAndResetTerminalWorkFromMenuAndContextMenu() throws {
    _ = NSApplication.shared
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let terminal = LocalTerminal()
    window.contentView = terminal
    terminal.frame = NSRect(x: 0, y: 0, width: 720, height: 300)
    terminal.layoutSubtreeIfNeeded()
    try #require(window.makeFirstResponder(terminal))

    let lines = (1 ... 80).map { "line-\($0)\r\n" }.joined()
    terminal.renderer.feed(text: lines)
    #expect(terminal.renderer.canScroll)

    terminal.clearTerminalScrollback(nil)
    #expect(!terminal.renderer.canScroll)

    let menu = terminal.contextMenu(at: NSPoint(x: 20, y: 20))
    let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    #expect(titles.contains("Clear Scrollback"))
    #expect(titles.contains("Reset Terminal"))

    terminal.modifyOtherKeys.feed(Array("\u{1B}[>4;2m".utf8)[...])
    #expect(terminal.modifyOtherKeys.level == 2)
    terminal.resetTerminalState(nil)
    #expect(terminal.modifyOtherKeys.level == 0)
    terminal.terminate()
  }

  @Test func menuShortcutsHaveNoConflictOnCommandOptionFAndExposeNewCommands() throws {
    _ = NSApplication.shared
    let appearance = WorkspaceAppearanceStore()
    let workspace = Workspace(fixtures: [FixtureMachine(id: "m", name: "M")])
    workspace.showingReaders = true
    let terminal = LocalTerminal()
    var actionsTriggered: [String] = []
    let sceneActions = WorkspaceSceneActions(
      openCommandPalette: { actionsTriggered.append("palette") },
      focusSidebarSearch: { actionsTriggered.append("sidebarSearch") },
      toggleBroadcast: { actionsTriggered.append("broadcast") },
      isBroadcastActive: false
    )
    var items = WorkspaceMenuItems(
      focused: workspace,
      draft: nil,
      sceneActions: sceneActions,
      appearance: appearance
    )
    items.resolveTerminal = { terminal }

    let combined = NSHostingMenu(rootView: Group {
      items.commandPalette
      items.find
      items.terminal
      items.worktrees
      items.readers
    })
    combined.update()

    let filesInspector = try #require(combined.item(withTitle: "Files Inspector"))
    let findSidebar = try #require(combined.item(withTitle: "Find in Sidebar"))
    let findTerminal = try #require(combined.item(withTitle: "Find in Terminal…"))
    let clearScrollback = try #require(combined.item(withTitle: "Clear Scrollback"))
    let resetTerminal = try #require(combined.item(withTitle: "Reset Terminal"))
    let palette = try #require(combined.item(withTitle: "Command Palette…"))
    let prevSplit = try #require(combined.item(withTitle: "Focus Previous Split"))
    let renameTab = try #require(combined.item(withTitle: "Rename Tab…"))
    let broadcast = try #require(combined.item(withTitle: "Message Agents…"))

    #expect(filesInspector.keyEquivalent == "f" && filesInspector.keyEquivalentModifierMask == [.command, .option])
    #expect(findSidebar.keyEquivalent == "l" && findSidebar.keyEquivalentModifierMask == [.command, .shift])
    #expect(findTerminal.keyEquivalent == "f" && findTerminal.keyEquivalentModifierMask == .command)
    #expect(clearScrollback.keyEquivalent == "k" && clearScrollback.keyEquivalentModifierMask == .command)
    #expect(resetTerminal.keyEquivalent == "r" && resetTerminal.keyEquivalentModifierMask == [.command, .option])
    #expect(palette.keyEquivalent == "p" && palette.keyEquivalentModifierMask == .command)
    #expect(prevSplit.keyEquivalent == "[" && prevSplit.keyEquivalentModifierMask == [.command, .option])
    #expect(renameTab.keyEquivalent == "i" && renameTab.keyEquivalentModifierMask == [.command, .shift])
    #expect(broadcast.keyEquivalent == "b" && broadcast.keyEquivalentModifierMask == [.command, .shift])

    combined.performActionForItem(at: combined.index(of: palette))
    combined.performActionForItem(at: combined.index(of: findSidebar))
    combined.performActionForItem(at: combined.index(of: broadcast))
    #expect(actionsTriggered == ["palette", "sidebarSearch", "broadcast"])
    terminal.terminate()
  }

  @Test func scrollShortcutsAndOSC133PromptNavigationRespectAlternateBuffer() {
    #expect(
      TerminalScrollShortcut.action(keyCode: UInt16(kVK_Home), modifiers: .command, isAlternateBuffer: true)
        == .scrollToTop
    )
    #expect(
      TerminalScrollShortcut.action(keyCode: UInt16(kVK_End), modifiers: .command, isAlternateBuffer: true)
        == .scrollToBottom
    )
    #expect(
      TerminalScrollShortcut.action(keyCode: UInt16(kVK_PageUp), modifiers: .shift, isAlternateBuffer: false)
        == .pageUp
    )
    #expect(
      TerminalScrollShortcut.action(keyCode: UInt16(kVK_PageUp), modifiers: .shift, isAlternateBuffer: true) == nil
    )

    let terminal = LocalTerminal()
    terminal.frame = NSRect(x: 0, y: 0, width: 720, height: 240)
    terminal.layoutSubtreeIfNeeded()
    let output = (1 ... 60).map { "\u{1B}]133;A\u{07}$ cmd-\($0)\r\n\u{1B}]133;C\u{07}out-\($0)\r\n" }.joined()
    terminal.renderer.feed(text: output)
    #expect(terminal.renderer.canScroll)
    #expect(terminal.renderer.scrollPosition == 1)

    terminal.jumpToPreviousPromptOrScrollUp()
    #expect(terminal.renderer.scrollPosition < 1)
    terminal.scrollToTop()
    #expect(terminal.renderer.scrollPosition == 0)
    terminal.scrollToBottom()
    #expect(terminal.renderer.scrollPosition == 1)
    terminal.terminate()
  }

  @Test func layoutFocusPreviousSplitCyclesBackwards() {
    let a = HostSessionKey("h/a")
    let b = HostSessionKey("h/b")
    var layout = WorkspaceLayout()
    layout.select(a)
    layout.split()
    layout.select(b)
    #expect(layout.focused?.key == b)
    layout.focusPreviousSplit()
    #expect(layout.focused?.key == a)
    layout.focusPreviousSplit()
    #expect(layout.focused?.key == b)
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalPreferencesAndPaletteTests {
  @Test func preferencesPersistAndApplyOptionAsMetaFontCursorScrollbackAndPinch() throws {
    let suite = "test-terminal-prefs-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = TerminalPreferencesStore(defaults: defaults)
    #expect(store.isDefault)
    store.optionAsMeta = .left
    store.cursorShape = .bar
    store.cursorBlink = false
    store.scrollbackLines = 50000
    store.copyOnSelect = true
    store.trimTrailingWhitespaceOnCopy = false
    store.pinchToZoom = true
    store.fontFamily = "Menlo"

    let reloaded = TerminalPreferencesStore(defaults: defaults)
    #expect(reloaded.snapshot == store.snapshot)
    #expect(reloaded.optionAsMeta == .left)
    #expect(reloaded.snapshot.swiftTermCursorStyle == .steadyBar)
    #expect(reloaded.scrollbackLines == 50000)
    #expect(reloaded.copyOnSelect)
    #expect(!reloaded.trimTrailingWhitespaceOnCopy)
    #expect(reloaded.pinchToZoom)
    #expect(reloaded.fontFamily == "Menlo")

    let terminal = LocalTerminal()
    let local = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    local.attachments[UUID()] = terminal
    local.applyTerminalTheme(
      backdrop: .tamokdalen,
      contrast: .standard,
      reduceTransparency: false,
      fontSize: 15,
      preferences: reloaded.snapshot
    )
    #expect(terminal.optionAsMetaKey)
    #expect(terminal.optionAsMetaSide == .left)
    #expect(terminal.appliedScrollbackLines == 50000)
    #expect(terminal.renderer.font.pointSize == 15)
    #expect(terminal.appliedTheme?.cursorStyle == .steadyBar)

    #expect(!TerminalFontCatalog.installedMonospaceFamilies().isEmpty)
    #expect(TerminalFontCatalog.resolveFont(family: "NonexistentFontXYZ", size: 14).pointSize == 14)

    reloaded.resetDefaults()
    #expect(reloaded.isDefault)
    terminal.terminate()
  }

  @Test func copyFormatterTrimsTrailingWhitespaceAndPinchAccumulatorStepsCleanly() {
    let sample = "  let a = 1   \t\n    let b = 2  \r\nplain\t"
    #expect(
      TerminalTextCopyFormatter.format(sample, trimTrailingWhitespace: true)
        == "  let a = 1\n    let b = 2\r\nplain"
    )
    #expect(TerminalTextCopyFormatter.format(sample, trimTrailingWhitespace: false) == sample)

    var pinch = TerminalPinchZoomAccumulator()
    #expect(pinch.consume(magnification: 0.08, ended: false) == 0)
    #expect(pinch.consume(magnification: 0.08, ended: false) == 1)
    #expect(pinch.consume(magnification: -0.30, ended: true) == -2)
    #expect(pinch.accumulated == 0)
  }

  @Test func commandPaletteMatcherRanksMatchesAndCatalogListsTabsFoldersAndActions() {
    var ran: [String] = []
    let items = [
      CommandPaletteItem(
        id: "1", kind: .action, title: "Clear Scrollback", subtitle: "Discard history",
        systemImage: "eraser", shortcut: "⌘K", keywords: ["buffer"], perform: { ran.append("clear") }
      ),
      CommandPaletteItem(
        id: "2", kind: .tab, title: "Claude · tamok", subtitle: "/Users/dev/tamok",
        systemImage: "terminal", shortcut: nil, keywords: ["tab"], perform: { ran.append("tab") }
      ),
      CommandPaletteItem(
        id: "3", kind: .folder, title: "tamok-site", subtitle: "/Users/dev/tamok-site",
        systemImage: "folder", shortcut: nil, keywords: ["repo"], perform: { ran.append("folder") }
      ),
    ]
    let clearHits = CommandPaletteMatcher.filter(items, query: "clr scr")
    #expect(clearHits.first?.id == "1")
    let tamokHits = CommandPaletteMatcher.filter(items, query: "tamok")
    #expect(tamokHits.map(\.id) == ["3", "2"])
    #expect(CommandPaletteMatcher.filter(items, query: "zzzz").isEmpty)

    let appearance = WorkspaceAppearanceStore()
    let preferences = TerminalPreferencesStore()
    let paletteHost = NSHostingView(rootView: CommandPaletteView(items: items, dismiss: {}))
    paletteHost.frame = NSRect(x: 0, y: 0, width: 560, height: 420)
    paletteHost.layoutSubtreeIfNeeded()

    let settingsHost = NSHostingView(rootView: TerminalSettingsView(appearance: appearance, preferences: preferences))
    settingsHost.frame = NSRect(x: 0, y: 0, width: 560, height: 620)
    settingsHost.layoutSubtreeIfNeeded()
    #expect(ran.isEmpty)
  }
}
