import AppKit
@testable import SwiftTerm
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalInputTests {
  private let missing = NSRange(location: NSNotFound, length: 0)

  @Test func traitsStayDisabledOnBothTheClientAndRenderer() {
    let grid = LocalTerminal()
    for client: any NSTextInputTraits in [grid as any NSTextInputTraits, grid.renderer as any NSTextInputTraits] {
      #expect(client.inlinePredictionType == .no)
      #expect(client.writingToolsBehavior == NSWritingToolsBehavior.none)
    }
    grid.renderer.inlinePredictionType = .yes
    grid.writingToolsBehavior = .complete
    #expect(grid.inlinePredictionType == .no && grid.renderer.writingToolsBehavior == .none)
  }

  @Test func markedTextMovesWithTheCursorAndScreenGeometry() throws {
    let window = FixtureKeyboardWindow()
    window.setFrameOrigin(NSPoint(x: 150, y: 200))
    window.fixtureIsKey = true
    let grid = LocalTerminal()
    grid.prefersMetal = false
    window.contentView = grid
    try #require(window.makeFirstResponder(grid))
    let view = grid.renderer
    view.feed(text: "\u{1B}[3;5H")
    view.frameTick()
    let clause = NSRange(location: 0, length: 2)
    grid.setMarkedText("かな", selectedRange: clause, replacementRange: missing)
    let first = grid.firstRect(forCharacterRange: clause, actualRange: nil)
    let caret = window.convertToScreen(view.convert(view.caretFrame, to: nil))
    #expect(abs(first.minX - caret.minX) < 1)
    #expect(abs(first.minY - caret.minY) < 1)
    #expect(grid.selectedRange() == clause)
    #expect(grid.unionRectInVisibleSelectedRange.width >= caret.width * 2)
    view.feed(text: "\u{1B}[5;7H")
    view.frameTick()
    let moved = grid.firstRect(forCharacterRange: clause, actualRange: nil)
    #expect(moved.minX > first.minX && moved.minY < first.minY)
    window.setContentSize(NSSize(width: 510, height: 320))
    window.contentView?.layoutSubtreeIfNeeded()
    view.frameTick()
    let resized = grid.firstRect(forCharacterRange: clause, actualRange: nil)
    #expect(abs(resized.minY - window.convertToScreen(view.convert(view.caretFrame, to: nil)).minY) < 1)
    grid.unmarkText()
    #expect(grid.unionRectInVisibleSelectedRange.width == 0)
    #expect(grid.documentVisibleRect == window.convertToScreen(view.convert(view.visibleRect, to: nil)))
  }

  @Test func wideMarkedCharacterWrapsAtTheRightEdge() throws {
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let grid = LocalTerminal()
    grid.prefersMetal = false
    window.contentView = grid
    try #require(window.makeFirstResponder(grid))
    let view = grid.renderer
    let lastColumn = view.terminalDimensions.cols
    view.feed(text: "\u{1B}[2;\(lastColumn)H")
    view.frameTick()
    let lastCell = window.convertToScreen(view.convert(view.caretFrame, to: nil))
    let firstColumn = window.convertToScreen(view.convert(view.bounds, to: nil)).minX
    let range = NSRange(location: 0, length: 1)
    grid.setMarkedText("日", selectedRange: range, replacementRange: missing)
    let wrapped = grid.firstRect(forCharacterRange: range, actualRange: nil)
    #expect(abs(wrapped.minX - firstColumn) < 1)
    #expect(abs(wrapped.maxY - lastCell.minY) < 1)
  }

  @Test func clippingAndScrollingUseScreenCoordinates() throws {
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let scroll = NSScrollView()
    window.contentView = scroll
    let grid = MacTerminalSurface.KeyboardGrid()
    scroll.documentView = grid
    grid.show(TerminalGrid(columns: 120, rows: 40, vt: Data()), reduceTransparency: false)
    try #require(window.makeFirstResponder(grid))
    let view = grid.renderer
    view.frameTick()
    grid.setMarkedText("拼音", selectedRange: NSRange(location: 0, length: 0), replacementRange: missing)
    let before = grid.firstRect(forCharacterRange: grid.selectedRange(), actualRange: nil)
    let visible = grid.documentVisibleRect
    scroll.contentView.scroll(to: NSPoint(x: 40, y: 35))
    let after = grid.firstRect(forCharacterRange: grid.selectedRange(), actualRange: nil)
    #expect(abs(before.minX - after.minX - 40) < 1)
    #expect(abs(after.minY - before.minY - 35) < 1)
    #expect(grid.unionRectInVisibleSelectedRange == .zero)
    #expect(grid.documentVisibleRect == visible)
    #expect(grid.documentVisibleRect.width < grid.bounds.width)
  }

  @Test func compositionReturnsFromTheScrollbackToTheCursor() throws {
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let grid = LocalTerminal()
    grid.prefersMetal = false
    window.contentView = grid
    try #require(window.makeFirstResponder(grid))
    let view = grid.renderer
    view.feed(text: (1 ... 300).map { "line \($0)" }.joined(separator: "\r\n"))
    view.frameTick()
    view.pageUp()
    view.pageUp()
    view.frameTick()
    #expect(view.scrollPosition < 1)
    let clause = NSRange(location: 0, length: 2)
    grid.setMarkedText("かな", selectedRange: clause, replacementRange: missing)
    view.frameTick()
    #expect(view.scrollPosition == 1)
    let caret = window.convertToScreen(view.convert(view.caretFrame, to: nil))
    let first = grid.firstRect(forCharacterRange: clause, actualRange: nil)
    #expect(abs(first.minX - caret.minX) < 1)
    #expect(abs(first.minY - caret.minY) < 1)
    // Later keys of the same composition leave a deliberate scroll alone.
    view.pageUp()
    grid.setMarkedText("かなに", selectedRange: NSRange(location: 3, length: 0), replacementRange: missing)
    #expect(view.scrollPosition < 1)
  }

  @Test func outputThatMovesTheClauseMovesItsRectAndTellsTheInputMethod() async throws {
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let grid = SpyKeyboardGrid()
    let titles = LocalTerminalTitle(signals: LocalTerminalSignals())
    grid.renderer.terminalDelegate = titles
    grid.renderer.notifyUpdateChanges = true
    window.contentView = grid
    try #require(window.makeFirstResponder(grid))
    let view = grid.renderer
    view.feed(text: "\u{1B}[3;5H")
    view.frameTick()
    let clause = NSRange(location: 0, length: 2)
    grid.setMarkedText("かな", selectedRange: clause, replacementRange: missing)
    try await Task.sleep(for: .milliseconds(20))
    let before = grid.firstRect(forCharacterRange: clause, actualRange: nil)
    let told = (invalidated: grid.spy.invalidated, scrolled: grid.spy.scrolled)
    view.feed(text: String(repeating: "output\r\n", count: 5))
    view.frameTick()
    try await Task.sleep(for: .milliseconds(20))
    let after = grid.firstRect(forCharacterRange: clause, actualRange: nil)
    let caret = window.convertToScreen(view.convert(view.caretFrame, to: nil))
    #expect(after.minY < before.minY)
    #expect(abs(after.minY - caret.minY) < 1)
    #expect(grid.spy.invalidated > told.invalidated)
    #expect(grid.spy.scrolled > told.scrolled)
  }

  @Test func writingToolsIsNotOfferedForTerminalFocus() {
    let grid = LocalTerminal()
    let writingTools = NSMenuItem(
      title: "Writing Tools",
      action: #selector(NSResponder.showWritingTools(_:)),
      keyEquivalent: ""
    )
    let copy = NSMenuItem(title: "Copy", action: #selector(MacTerminalSurface.KeyboardGrid.copy(_:)), keyEquivalent: "")
    let paste = NSMenuItem(
      title: "Paste",
      action: #selector(MacTerminalSurface.KeyboardGrid.paste(_:)),
      keyEquivalent: ""
    )
    #expect(!grid.validateMenuItem(writingTools))
    #expect(!grid.validateMenuItem(copy))
    #expect(grid.validateMenuItem(paste))
    grid.showWritingTools(nil)
    #expect(!grid.hasMarkedText())
  }

  @Test func markedTextIsPrivateUntilTheFocusedResponderCommits() throws {
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    let grid = MacTerminalSurface.KeyboardGrid()
    window.contentView = grid
    try #require(window.makeFirstResponder(grid))
    var bytes = Data()
    grid.onInput = { bytes.append($0) }
    grid.setMarkedText("仮", selectedRange: NSRange(location: 1, length: 0), replacementRange: missing)
    #expect(bytes.isEmpty)
    grid.insertText(NSAttributedString(string: "確定"), replacementRange: missing)
    #expect(!grid.hasMarkedText())
    #expect(bytes == Data("確定".utf8))
    grid.setMarkedText("次", selectedRange: NSRange(location: 1, length: 0), replacementRange: missing)
    try #require(window.makeFirstResponder(nil))
    grid.insertText("late dictation", replacementRange: missing)
    #expect(!grid.hasMarkedText() && bytes == Data("確定".utf8))
  }
}

/// Counts what the terminal tells the input method about its character geometry.
final nonisolated class SpyTextInputContext: NSTextInputContext {
  var invalidated = 0
  var scrolled = 0

  override func invalidateCharacterCoordinates() {
    invalidated += 1
  }

  override func textInputClientDidScroll() {
    scrolled += 1
  }
}

final class SpyKeyboardGrid: MacTerminalSurface.KeyboardGrid {
  lazy var spy = SpyTextInputContext(client: self)

  override var inputContext: NSTextInputContext? {
    spy
  }
}
