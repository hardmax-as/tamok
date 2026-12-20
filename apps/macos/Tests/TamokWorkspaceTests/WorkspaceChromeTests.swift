import AppKit
import SwiftUI
@testable import TamokWorkspace
import Testing

/// No blue selection in the Workspace (TAM-175): every selection colour the Workspace sets is neutral. Glass and the
/// window's own surfaces cannot be read offscreen (SwiftUI draws them in layers that no offscreen render captures), so
/// the colours are read where they are set: the tab marker as SwiftUI draws it, the sidebar picker, and the terminal.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceChromeTests {
  /// A colour is neutral when red, green and blue are nearly equal: white, grey or black, never the system accent.
  static func isNeutral(_ color: NSColor?) -> Bool {
    guard let color = color?.usingColorSpace(.sRGB) else { return false }
    let channels = [color.redComponent, color.greenComponent, color.blueComponent]
    return (channels.max() ?? 1) - (channels.min() ?? 0) < 0.04
  }

  @Test func selectionColoursAreNeutral() {
    #expect(Self.isNeutral(NSColor(WorkspaceChrome.selection)))
  }

  /// The focused split's tab marker, drawn by SwiftUI. The glass behind it draws nothing offscreen, so every coloured
  /// pixel in the render is the marker.
  @Test(arguments: [true, false])
  func tabMarkerIsWhiteOrGrey(focusedSplit: Bool) throws {
    let renderer = ImageRenderer(content: TabHighlight(
      selected: true,
      focusedSplit: focusedSplit,
      reduceTransparency: false
    )
    .frame(width: 120, height: 24))
    renderer.scale = 2
    let image = try #require(renderer.nsImage?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let bitmap = NSBitmapImageRep(cgImage: image)
    var marker = 0
    for y in 0 ..< bitmap.pixelsHigh {
      for x in 0 ..< bitmap.pixelsWide {
        guard let pixel = bitmap.colorAt(x: x, y: y), pixel.alphaComponent > 0.5 else { continue }
        marker += 1
        #expect(Self.isNeutral(pixel), "marker pixel \(pixel) at \(x), \(y)")
        if !Self.isNeutral(pixel) {
          return
        }
      }
    }
    #expect(marker > 0, "no marker drawn")
  }

  @Test func sidebarPickerSelectsWithoutTheAccent() throws {
    let view = NSHostingView(rootView: WorkspaceBrowsePicker(selection: .constant(.folder)))
    view.frame = NSRect(x: 0, y: 0, width: 280, height: 32)
    view.layoutSubtreeIfNeeded()
    var pending: [NSView] = [view]
    var control: NSSegmentedControl?
    while let next = pending.popLast(), control == nil {
      control = next as? NSSegmentedControl
      pending += next.subviews
    }
    let picker = try #require(control)
    #expect(picker.selectedSegment == 0)
    #expect(Self.isNeutral(picker.selectedSegmentBezelColor), "\(String(describing: picker.selectedSegmentBezelColor))")
  }

  @Test func terminalSelectionAndCaretAreNeutral() {
    let grid = MacTerminalSurface.KeyboardGrid()
    #expect(Self.isNeutral(grid.renderer.selectedTextBackgroundColor))
    #expect(Self.isNeutral(grid.renderer.caretColor))
  }
}
