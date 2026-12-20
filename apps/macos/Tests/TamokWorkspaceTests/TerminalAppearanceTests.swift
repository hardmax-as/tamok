import AppKit
@testable import SwiftTerm
import SwiftUI
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalAppearanceTests {
  @Test func openingALargeGridShowsItsTopRowsInASplitReader() {
    let window = FixtureKeyboardWindow()
    let scroll = NSScrollView(frame: window.contentView?.bounds ?? .zero)
    window.contentView = scroll
    let grid = MacTerminalSurface.KeyboardGrid()
    scroll.documentView = grid
    grid.show(TerminalGrid(columns: 120, rows: 40, vt: Data()), reduceTransparency: false)
    window.contentView?.layoutSubtreeIfNeeded()
    let viewport = scroll.documentVisibleRect
    #expect(viewport.width < grid.bounds.width && viewport.height < grid.bounds.height)
    #expect(viewport.minX == 0)
    #expect(grid.isFlipped ? viewport.minY == 0 : viewport.maxY == grid.bounds.height)
  }

  @Test func mountedLocalTerminalFollowsAccessibilityWithoutOutput() async throws {
    _ = NSApplication.shared
    let terminal = LocalTerminal()
    // Reads Core Graphics pixels through `draw(_:)`, which SwiftTerm skips while Metal draws. The Metal
    // terminal's opacity is checked in TerminalRendererTests.
    terminal.prefersMetal = false
    let caret = terminal.renderer.caretColor
    let selection = terminal.renderer.selectedTextBackgroundColor
    let window = NSWindow(contentRect: terminal.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    func content(_ fallback: Bool) -> some View {
      LocalTerminalView(terminal: terminal).background(WorkspaceWindowSurface(reduceTransparency: fallback))
    }
    let host = NSHostingView(rootView: content(reduce))
    window.contentView = host
    window.setContentSize(NSSize(width: 480, height: 200))
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    print("local mounted opacity=\(terminal.renderer.backgroundOpacity) windowOpaque=\(window.isOpaque)")
    #expect(terminal.window === window)
    #expect(terminal.renderer.backgroundOpacity == (reduce ? 1 : 0))
    #expect(!terminal.renderer.translucentCellBackgrounds)
    let cells = terminal.renderer.terminalDimensions
    try #require(cells.cols >= 12 && cells.rows >= 2)
    let red = "\u{1B}[48;2;210;20;30m" + String(repeating: " ", count: cells.cols / 2) + "\u{1B}[0m"
    terminal.renderer.feed(text: (1 ... cells.rows).map { "\u{1B}[\($0);1H" + red }.joined())
    try checkPixels(terminal, reduce: reduce)
    for fallback in [true, false] {
      host.rootView = content(fallback)
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(50))
      #expect(window.isOpaque == fallback)
      #expect(window.backgroundColor.alphaComponent == (fallback ? 1 : 0))
      terminal.applyAppearance(reduceTransparency: fallback)
      try checkPixels(terminal, reduce: fallback)
      #expect(terminal.renderer.nativeForegroundColor.alphaComponent == 1)
      #expect(terminal.renderer.caretColor == caret)
      #expect(terminal.renderer.selectedTextBackgroundColor == selection)
    }
    #expect(!window.isVisible)
  }

  private func checkPixels(_ terminal: LocalTerminal, reduce: Bool) throws {
    let renderer = terminal.renderer
    // Hidden windows have no display-link ticks. Publish the fixture to the Core Graphics renderer.
    renderer.frameTick()
    let bitmap = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(renderer.bounds.width), pixelsHigh: Int(renderer.bounds.height),
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32
    ))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.clear(renderer.bounds)
    renderer.draw(renderer.bounds)
    NSGraphicsContext.restoreGraphicsState()
    let cells = renderer.terminalDimensions
    let backing = renderer.layer?.backgroundColor?.alpha ?? 0
    var ordinary = 0
    var explicit = 0
    for col in 0 ..< cells.cols {
      let x = (2 * col + 1) * bitmap.pixelsWide / (2 * cells.cols)
      let pixel = try #require(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
      if col == 2 || col == cells.cols - 3 {
        print("sample column=\(col) rgba=\(pixel)")
      }
      let alpha = pixel.alphaComponent + backing * (1 - pixel.alphaComponent)
      if col < cells.cols / 2 {
        if pixel.alphaComponent == 1, pixel.redComponent > 0.70, pixel.greenComponent < 0.20 {
          explicit += 1
        }
      } else if alpha == (reduce ? 1 : 0) {
        ordinary += 1
      }
    }
    print(
      "render reduce=\(reduce) columns=\(cells.cols) defaultMatches=\(ordinary)",
      "redOpaque=\(explicit) backing=\(backing)"
    )
    // The native scroller and partial trailing cell can cover the right edge.
    #expect(ordinary >= cells.cols - cells.cols / 2 - 2)
    #expect(explicit >= cells.cols / 2 - 1)
  }

  @Test func reduceTransparencyUpdatesTheExistingGridWithoutNewOutput() {
    let view = MacTerminalSurface.KeyboardGrid()
    let grid = TerminalGrid(columns: 12, rows: 2, vt: Data("Glass".utf8))
    for reduce in [false, true, false] {
      view.show(grid, reduceTransparency: reduce)
      #expect(view.renderer.backgroundOpacity == (reduce ? 1 : 0))
      #expect(view.renderer.nativeForegroundColor.alphaComponent == 1)
      #expect(!view.renderer.translucentCellBackgrounds)
    }
  }
}
