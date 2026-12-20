import AppKit
import SwiftUI
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SidebarContrastTests {
  /// Sample the selected edge, its neighbouring row fill and the unselected sidebar in one render.
  /// Dark backdrops use dark sidebar glass / frame colour; Light backdrop uses the Daggry light sidebar surface.
  @Test(arguments: [ColorScheme.light, .dark], [true, false])
  func selectedRowHasAMonochromeEdge(scheme: ColorScheme, reduceTransparency: Bool) throws {
    let ground: Color = switch (scheme, reduceTransparency) {
    case (.light, true): WorkspaceChrome.solidSidebarColor(for: .light)
    case (.light, false): Color(white: 0.94)
    case (.dark, true): WorkspaceChrome.frameColor
    case (.dark, false): Color(white: 1 - WorkspaceChrome.sidebarTint)
    default: WorkspaceChrome.frameColor
    }
    let row = SidebarSelection(visible: true)
      .frame(width: 64, height: 32)
      .background(ground)
      .environment(\.colorScheme, scheme)
    let renderer = ImageRenderer(content: row)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let bitmap = NSBitmapImageRep(cgImage: image)
    func pixel(_ x: Int) throws -> NSColor {
      try #require(bitmap.colorAt(x: x * 2, y: 32)?.usingColorSpace(.sRGB))
    }
    let edge = try pixel(9)
    #expect(abs(edge.redComponent - edge.greenComponent) < 0.01)
    #expect(abs(edge.blueComponent - edge.greenComponent) < 0.01)
    let sidebar = try pixel(2)
    let fill = try pixel(20)
    let edgeToSidebar = contrast(edge, sidebar)
    let edgeToFill = contrast(edge, fill)
    #expect(edgeToSidebar >= 3)
    #expect(edgeToFill >= 3)
    if SidebarSnapshotTests.output != nil {
      print("Sidebar contrast (\(scheme), solid \(reduceTransparency)): fill \(contrast(fill, sidebar)), " +
        "edge \(edgeToSidebar), edge to fill \(edgeToFill)")
    }
  }

  @Test func worktreeSelectionBarClearsIconAndDefaultsInsetForListRows() {
    let defaultSelection = SidebarSelection(visible: true)
    #expect(defaultSelection.horizontalInset == 6)
    let inlineSelection = SidebarSelection(visible: true, horizontalInset: 0)
    #expect(inlineSelection.horizontalInset == 0)
    let gap = LocalRepositoryRows.worktreeContentLeading - SidebarSelection.accentBarTrailingEdge
    #expect(gap >= 4)
  }

  @Test(arguments: [ColorScheme.light, .dark], [false, true])
  func sidebarFilterBarLabelIsLegibleInLightAndDarkModes(scheme: ColorScheme, solid: Bool) throws {
    _ = NSApplication.shared
    let background: Color = scheme == .light
      ? WorkspaceChrome.solidSidebarColor(for: .light)
      : WorkspaceChrome.solidSidebarColor(for: .dark)
    let bgColor = try resolveColor(background, scheme: scheme)

    for active in [false, true] {
      let ink = SidebarFilterBar.filterLabelColor(active: active, colorScheme: scheme, solid: solid)
      let ratio = try contrast(resolveColor(ink, scheme: scheme), bgColor)
      #expect(ratio >= 4.5, "Expected >= 4.5 contrast for scheme=\(scheme), solid=\(solid), active=\(active)")
    }

    let counts = SidebarWorktreeFilterCounts(inputs: [
      SidebarWorktreeFilterInput(hasRunningAgent: true, hasLiveTerminal: true, needsYou: false, pullRequest: nil),
    ])
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 34),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
    let hosting = NSHostingView(
      rootView: SidebarFilterBar(selection: .constant(.working), counts: counts)
        .frame(width: 240, height: 34)
        .background(background)
        .environment(\.colorScheme, scheme)
    )
    hosting.appearance = window.appearance
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    defer { window.contentView = nil }

    let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    hosting.cacheDisplay(in: hosting.bounds, to: rep)

    let scale = max(1, rep.pixelsWide / Int(hosting.bounds.width))
    var contrastingPixels = 0
    // Sample across the expanded active label band (past the leading 10pt padding + 10pt funnel icon).
    for x in (32 * scale) ..< (72 * scale) {
      for y in (6 * scale) ..< (28 * scale) {
        guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        if contrast(pixel, bgColor) >= 2.2 {
          contrastingPixels += 1
        }
      }
    }
    #expect(
      contrastingPixels >= 15,
      "Expected visible Filter text pixels in \(scheme) mode, found \(contrastingPixels)"
    )
  }

  private func resolveColor(_ color: Color, scheme: ColorScheme) throws -> NSColor {
    let appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
    var resolved: NSColor?
    appearance?.performAsCurrentDrawingAppearance {
      resolved = NSColor(color).usingColorSpace(.sRGB)
    }
    return try #require(resolved)
  }

  private func contrast(_ foreground: NSColor, _ background: NSColor) -> CGFloat {
    let a = luminance(foreground)
    let b = luminance(background)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  private func luminance(_ color: NSColor) -> CGFloat {
    func channel(_ c: CGFloat) -> CGFloat {
      c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(color.redComponent) + 0.7152 * channel(color.greenComponent)
      + 0.0722 * channel(color.blueComponent)
  }
}
