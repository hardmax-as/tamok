import AppKit
@testable import SwiftTerm
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalTerminalPointerTests {
  private func fixture() throws -> (LocalTerminal, FixtureKeyboardWindow) {
    _ = NSApplication.shared
    let view = LocalTerminal()
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    window.contentView = view
    try #require(window.makeFirstResponder(view))
    return (view, window)
  }

  private func wheel() throws -> NSEvent {
    let cg = try #require(CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0
    ))
    return try #require(NSEvent(cgEvent: cg))
  }

  @Test func trackingApplicationReceivesClickReleaseAndWheelOnlyInFocusedSplit() throws {
    let (view, window) = try fixture()
    defer { view.terminate() }
    let point = NSPoint(x: 12, y: 12)
    let target = try #require(view.hitTest(point))
    var writes = [String]()
    view.onInput = { writes.append(String(data: $0, encoding: .utf8) ?? "invalid UTF-8") }
    func click(_ type: NSEvent.EventType) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1
      ))
    }
    view.renderer.feed(text: "\u{1B}[?1000h\u{1B}[?1006h")
    try target.mouseDown(with: click(.leftMouseDown))
    try target.mouseUp(with: click(.leftMouseUp))
    try target.scrollWheel(with: wheel())
    #expect(writes.count == 3)
    #expect(writes.first?.wholeMatch(of: /\x1b\[<0;\d+;\d+M/) != nil)
    #expect(writes.dropFirst().first?.wholeMatch(of: /\x1b\[<0;\d+;\d+m/) != nil)
    #expect(writes.last?.wholeMatch(of: /\x1b\[<64;\d+;\d+M/) != nil)
    for type in [CGEventType.rightMouseDown, .rightMouseUp] {
      let cg = try #require(CGEvent(
        mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .right
      ))
      cg.setIntegerValueField(.mouseEventButtonNumber, value: 1)
      let event = try #require(NSEvent(cgEvent: cg))
      if type == .rightMouseDown {
        target.rightMouseDown(with: event)
      } else {
        target.rightMouseUp(with: event)
      }
    }
    #expect(writes.suffix(2).first?.wholeMatch(of: /\x1b\[<2;\d+;\d+M/) != nil)
    #expect(writes.last?.wholeMatch(of: /\x1b\[<2;\d+;\d+m/) != nil)
    view.acceptsInput = { false }
    try target.scrollWheel(with: wheel())
    try target.mouseDown(with: click(.leftMouseDown))
    view.acceptsInput = { true }
    window.fixtureIsKey = false
    try target.scrollWheel(with: wheel())
    #expect(writes.count == 5)
    #expect(MacTerminalSurface.KeyboardGrid().renderer.allowMouseReporting == false)
  }

  @Test func wheelScrollsHistoryAndUsesCursorKeysOnlyInAlternateScrollMode() throws {
    let (view, window) = try fixture()
    defer { window.contentView = nil; view.terminate() }
    let target = try #require(view.hitTest(NSPoint(x: 20, y: 20)))
    var writes = Data()
    view.onInput = { writes.append($0) }
    view.renderer.feed(text: String(repeating: "history\r\n", count: 125))
    let before = view.renderer.scrollPosition
    try target.scrollWheel(with: wheel())
    #expect(view.renderer.scrollPosition < before)
    #expect(writes.isEmpty)
    view.renderer.feed(text: "\u{1B}[?1049h\u{1B}[?1007h")
    try target.scrollWheel(with: wheel())
    #expect(writes == Data("\u{1B}[A".utf8))
    view.renderer.feed(text: "\u{1B}[?1007l")
    try target.scrollWheel(with: wheel())
    #expect(writes == Data("\u{1B}[A".utf8))
  }

  @Test func typingInScrolledBackTerminalReturnsToBottomCursor() throws {
    let (view, window) = try fixture()
    defer { window.contentView = nil; view.terminate() }
    let target = try #require(view.hitTest(NSPoint(x: 20, y: 20)))
    view.renderer.feed(text: String(repeating: "history\r\n", count: 125))
    try target.scrollWheel(with: wheel())
    #expect(view.renderer.scrollPosition < 1)
    view.keyboardRouter(sendText: "a")
    #expect(view.renderer.scrollPosition == 1)
  }

  @Test func visibleScrollThumbOwnsItsDragWhileTerminalContentUsesTheGrid() throws {
    let (view, window) = try fixture()
    defer { window.contentView = nil; view.terminate() }
    let renderer = view.renderer
    let scroller = try #require(renderer.subviews.compactMap { $0 as? NSScroller }.first)
    renderer.applyScrollerState(.init(isEnabled: true, doubleValue: 0.5, knobProportion: 0.2))
    renderer.showOverlayScroller()
    view.layoutSubtreeIfNeeded()
    let knob = scroller.rect(for: .knob)
    try #require(!knob.isEmpty)
    let thumb = scroller.convert(NSPoint(x: knob.midX, y: knob.midY), to: view.superview)
    #expect(view.hitTest(thumb) === scroller)
    let content = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: view.superview)
    #expect(view.hitTest(content) === view)
  }

  @Test func queriesReceivedDuringPointerDispatchProduceNoPointerInput() throws {
    let (view, window) = try fixture()
    defer {
      window.contentView = nil
      view.terminate()
    }
    let queries = "\u{1B}[c\u{1B}[5n\u{1B}[6n\u{1B}]10;?\u{07}\u{1B}]11;?\u{07}\u{1B}[?u"
    let bytes = view.localRenderer.handlingPointer {
      view.dataReceived(slice: Array(queries.utf8)[...])
    }
    #expect(bytes == Data())
  }

  @Test func unmountKeepsRendererLiveAndPermanentCloseStopsIt() throws {
    for _ in 0 ..< 12 {
      let (view, window) = try fixture()
      window.contentView = nil
      #expect(view.renderer.uiShutdownState == .active)
      view.terminate()
      view.terminate()
      #expect(view.renderer.uiShutdownState == .stopped)
    }
  }
}

extension LocalTerminalTests {
  func checkMouseReport(_ terminal: LocalTerminal, window: FixtureKeyboardWindow, folder: URL) async throws {
    let result = folder.appending(path: "mouse-report")
    terminal.insertText(
      #"stty -icanon -echo; printf '\033[?1000h\033[?1006h'; IFS= read -r -t 20 -d M report; "# +
        #"printf '\033[?1000l\033[?1006l'; stty sane; printf %s "$report" > m.tmp; mv m.tmp mouse-report"# + "\r"
    )
    try await waitFor("child enabled mouse tracking") {
      guard let state = terminal.renderer.terminalInputStateSnapshot() else { return false }
      return state.mouseMode != .off
    }
    let point = NSPoint(x: 12, y: 12)
    let view = try #require(terminal.hitTest(point))
    let press = try #require(NSEvent.mouseEvent(
      with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1
    ))
    view.mouseDown(with: press)
    try await waitFor("mouse bytes received in the session PTY") { FileManager.default.fileExists(atPath: result.path) }
    let report = try String(contentsOf: result, encoding: .utf8)
    #expect(report.wholeMatch(of: /\x1b\[<0;\d+;\d+/) != nil)
  }
}
