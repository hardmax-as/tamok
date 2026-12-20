import AppKit
import SwiftTerm
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalSelectionPreservationTests {
  private func fixture() throws -> (LocalTerminal, FixtureKeyboardWindow) {
    _ = NSApplication.shared
    let view = LocalTerminal()
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    window.setContentSize(NSSize(width: 640, height: 320))
    window.contentView = view
    view.frame = NSRect(origin: .zero, size: NSSize(width: 640, height: 320))
    view.layoutSubtreeIfNeeded()
    try #require(window.makeFirstResponder(view))
    return (view, window)
  }

  private func windowPoint(in view: LocalTerminal, col: Int, screenRow: Int) -> NSPoint {
    let renderer = view.renderer
    let dims = renderer.terminalDimensions
    let optimal = renderer.getOptimalFrameSize().size
    let cellW = optimal.width / CGFloat(max(1, dims.cols))
    let cellH = optimal.height / CGFloat(max(1, dims.rows))
    let rendererPoint = NSPoint(
      x: (CGFloat(col) + 0.5) * cellW,
      y: renderer.frame.height - (CGFloat(screenRow) + 0.5) * cellH
    )
    return renderer.convert(rendererPoint, to: nil)
  }

  private func mouse(
    _ type: NSEvent.EventType,
    at point: NSPoint,
    window: NSWindow,
    clickCount: Int = 1,
    modifiers: NSEvent.ModifierFlags = []
  ) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(
      with: type,
      location: point,
      modifierFlags: modifiers,
      timestamp: 1,
      windowNumber: window.windowNumber,
      context: nil,
      eventNumber: 1,
      clickCount: clickCount,
      pressure: 1
    ))
  }

  @Test func dragSelectionSurvivesDynamicSpinnerUpdatesDuringAndAfterDrag() throws {
    let (view, window) = try fixture()
    defer {
      window.contentView = nil
      view.terminate()
    }

    let initial = "Question: analyze my exam score\r\nError: network issue\r\n⠋ loading..."
    view.dataReceived(slice: Array(initial.utf8)[...])

    let start = windowPoint(in: view, col: 0, screenRow: 0)
    let mid = windowPoint(in: view, col: 10, screenRow: 1)
    let end = windowPoint(in: view, col: 14, screenRow: 2)

    try view.mouseDown(with: mouse(.leftMouseDown, at: start, window: window))
    try view.mouseDragged(with: mouse(.leftMouseDragged, at: mid, window: window))
    try #require(view.renderer.selectionActive)

    // Spinner ticks mid-drag over row 2 while user drags through the dynamic status line.
    try view.mouseDragged(with: mouse(.leftMouseDragged, at: end, window: window))
    view.dataReceived(slice: Array("\r\u{1B}[2K⠙ loading...".utf8)[...])
    #expect(view.renderer.selectionActive)

    try view.mouseUp(with: mouse(.leftMouseUp, at: end, window: window))
    #expect(view.renderer.selectionActive)

    // Repeated spinner frames after mouse release must keep the selection intact for Cmd+C.
    for frame in ["⠹ loading...", "⠸ loading...", "⠼ loading..."] {
      view.dataReceived(slice: Array("\r\u{1B}[2K\(frame)".utf8)[...])
      #expect(view.renderer.selectionActive)
      #expect(view.canCopy)
    }

    let selected = try #require(view.renderer.getSelection())
    #expect(selected.contains("Question: analyze my exam score"))
    #expect(selected.contains("Error: network issue"))
    #expect(selected.contains("loading..."))

    // Plain click without Shift clears the selection and subsequent spinner updates do not resurrect it.
    let clearPoint = windowPoint(in: view, col: 0, screenRow: 0)
    try view.mouseDown(with: mouse(.leftMouseDown, at: clearPoint, window: window))
    try view.mouseUp(with: mouse(.leftMouseUp, at: clearPoint, window: window))
    #expect(!view.renderer.selectionActive)
    view.dataReceived(slice: Array("\r\u{1B}[2K⠴ loading...".utf8)[...])
    #expect(!view.renderer.selectionActive)
  }

  @Test func alternateScreenAndResetClearTrackedSelection() throws {
    let (view, window) = try fixture()
    defer {
      window.contentView = nil
      view.terminate()
    }

    view.dataReceived(slice: Array("Alpha line\r\n⠋ loading...".utf8)[...])
    view.selectAllTerminal(nil)
    try #require(view.renderer.selectionActive)

    // Spinner update keeps Select All active.
    view.dataReceived(slice: Array("\r\u{1B}[2K⠙ loading...".utf8)[...])
    #expect(view.renderer.selectionActive)

    // Entering alternate screen intentionally drops the normal-buffer selection.
    view.dataReceived(slice: Array("\u{1B}[?1049hfullscreen".utf8)[...])
    #expect(!view.renderer.selectionActive)

    // Returning to normal buffer and resetting with RIS also clears selection.
    view.dataReceived(slice: Array("\u{1B}[?1049l".utf8)[...])
    view.selectAllTerminal(nil)
    try #require(view.renderer.selectionActive)
    view.dataReceived(slice: Array("\u{1B}cFresh screen".utf8)[...])
    #expect(!view.renderer.selectionActive)
  }

  @Test func reverseDragAndTripleClickSurviveSpinnerTicks() throws {
    let (view, window) = try fixture()
    defer {
      window.contentView = nil
      view.terminate()
    }

    view.dataReceived(slice: Array("Line zero\r\nLine one\r\n⠋ loading...".utf8)[...])

    // Reverse drag from bottom spinner line up to row 0.
    let bottom = windowPoint(in: view, col: 14, screenRow: 2)
    let top = windowPoint(in: view, col: 0, screenRow: 0)
    try view.mouseDown(with: mouse(.leftMouseDown, at: bottom, window: window))
    try view.mouseDragged(with: mouse(.leftMouseDragged, at: top, window: window))
    try view.mouseUp(with: mouse(.leftMouseUp, at: top, window: window))
    try #require(view.renderer.selectionActive)

    view.dataReceived(slice: Array("\r\u{1B}[2K⠙ loading...".utf8)[...])
    #expect(view.renderer.selectionActive)
    let reversed = try #require(view.renderer.getSelection())
    #expect(reversed.contains("Line zero"))
    #expect(reversed.contains("Line one"))

    // Triple-click row 2 (the spinner row itself) survives subsequent ticks.
    let rowTwo = windowPoint(in: view, col: 4, screenRow: 2)
    try view.mouseDown(with: mouse(.leftMouseDown, at: rowTwo, window: window, clickCount: 3))
    try view.mouseUp(with: mouse(.leftMouseUp, at: rowTwo, window: window, clickCount: 3))
    try #require(view.renderer.selectionActive)

    view.dataReceived(slice: Array("\r\u{1B}[2K⠹ loading...".utf8)[...])
    #expect(view.renderer.selectionActive)
    let rowText = try #require(view.renderer.getSelection())
    #expect(rowText.contains("loading..."))
  }
}
