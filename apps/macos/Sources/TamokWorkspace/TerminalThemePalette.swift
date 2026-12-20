import AppKit
import CoreGraphics
import SwiftTerm
import TamokClient

/// Pure sRGB color triplet with WCAG 2.1 contrast calculation and SwiftTerm / AppKit conversions.
nonisolated struct TerminalRGBColor: Equatable, Sendable {
  let red: UInt8
  let green: UInt8
  let blue: UInt8
  let alpha: CGFloat

  init(hex: UInt32, alpha: CGFloat = 1) {
    red = UInt8((hex >> 16) & 0xFF)
    green = UInt8((hex >> 8) & 0xFF)
    blue = UInt8(hex & 0xFF)
    self.alpha = alpha
  }

  var nsColor: NSColor {
    NSColor(
      srgbRed: CGFloat(red) / 255,
      green: CGFloat(green) / 255,
      blue: CGFloat(blue) / 255,
      alpha: alpha
    )
  }

  var swiftTermColor: SwiftTerm.Color {
    SwiftTerm.Color(
      red: UInt16(red) * 257,
      green: UInt16(green) * 257,
      blue: UInt16(blue) * 257
    )
  }

  var relativeLuminance: Double {
    func linearize(_ channel: UInt8) -> Double {
      let srgb = Double(channel) / 255
      return srgb <= 0.03928 ? srgb / 12.92 : pow((srgb + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
  }

  static func contrastRatio(_ first: TerminalRGBColor, _ second: TerminalRGBColor) -> Double {
    let lighter = max(first.relativeLuminance, second.relativeLuminance)
    let darker = min(first.relativeLuminance, second.relativeLuminance)
    return (lighter + 0.05) / (darker + 0.05)
  }
}

/// Curated theme-aware terminal palette for each `WorkspaceBackdrop`.
/// Sets a backdrop-matched `backgroundReference` so OSC 11 replies, SwiftTerm's dynamic
/// `minimumContrastRatio` adjustment, reverse-video SGR 7, and Reduce Transparency stay consistent.
nonisolated struct TerminalThemePalette: Equatable, Sendable {
  let backdrop: WorkspaceBackdrop
  let foregroundRGB: TerminalRGBColor
  let backgroundReferenceRGB: TerminalRGBColor
  let caretRGB: TerminalRGBColor
  let selectionWhite: CGFloat
  let selectionAlpha: CGFloat
  let colorFGBG: String
  let ansiRGB: [TerminalRGBColor]

  var foreground: NSColor {
    foregroundRGB.nsColor
  }

  var backgroundReference: NSColor {
    backgroundReferenceRGB.nsColor
  }

  var caret: NSColor {
    caretRGB.nsColor
  }

  /// Neutral selection fill, never teal or the system accent (TAM-175).
  var selection: NSColor {
    NSColor(srgbRed: selectionWhite, green: selectionWhite, blue: selectionWhite, alpha: selectionAlpha)
  }

  var ansiColors: [SwiftTerm.Color] {
    ansiRGB.map(\.swiftTermColor)
  }

  static func palette(for backdrop: WorkspaceBackdrop) -> TerminalThemePalette {
    switch backdrop {
    case .tamokdalen: tamokdalen
    case .dark: dark
    case .light: light
    }
  }

  static let tamokdalen = TerminalThemePalette(
    backdrop: .tamokdalen,
    foregroundRGB: TerminalRGBColor(hex: 0xF2F7FA),
    backgroundReferenceRGB: TerminalRGBColor(hex: 0x22313B),
    caretRGB: TerminalRGBColor(hex: 0xEEF4F7),
    selectionWhite: 0.5,
    selectionAlpha: 0.45,
    colorFGBG: "15;0",
    ansiRGB: [
      TerminalRGBColor(hex: 0x26343E), TerminalRGBColor(hex: 0xFF7A7A),
      TerminalRGBColor(hex: 0x57E389), TerminalRGBColor(hex: 0xFFD447),
      TerminalRGBColor(hex: 0x5EB8FF), TerminalRGBColor(hex: 0xCE96FF),
      TerminalRGBColor(hex: 0x4EE5D8), TerminalRGBColor(hex: 0xE2ECF2),
      TerminalRGBColor(hex: 0x9AB0BF), TerminalRGBColor(hex: 0xFF9C9C),
      TerminalRGBColor(hex: 0x7EEDAA), TerminalRGBColor(hex: 0xFFE680),
      TerminalRGBColor(hex: 0x8ED0FF), TerminalRGBColor(hex: 0xDFBAFF),
      TerminalRGBColor(hex: 0x7EF0E6), TerminalRGBColor(hex: 0xFAFDFF),
    ]
  )

  static let dark = TerminalThemePalette(
    backdrop: .dark,
    foregroundRGB: TerminalRGBColor(hex: 0xF3F5F7),
    backgroundReferenceRGB: TerminalRGBColor(hex: 0x1B2027),
    caretRGB: TerminalRGBColor(hex: 0xF1F3F5),
    selectionWhite: 0.5,
    selectionAlpha: 0.45,
    colorFGBG: "15;0",
    ansiRGB: [
      TerminalRGBColor(hex: 0x2A2F37), TerminalRGBColor(hex: 0xFF7A7A),
      TerminalRGBColor(hex: 0x57E389), TerminalRGBColor(hex: 0xFFD447),
      TerminalRGBColor(hex: 0x5EB8FF), TerminalRGBColor(hex: 0xCE96FF),
      TerminalRGBColor(hex: 0x52E0EC), TerminalRGBColor(hex: 0xE1E6EC),
      TerminalRGBColor(hex: 0x98A2B0), TerminalRGBColor(hex: 0xFF9C9C),
      TerminalRGBColor(hex: 0x7EEDAA), TerminalRGBColor(hex: 0xFFE680),
      TerminalRGBColor(hex: 0x8ED0FF), TerminalRGBColor(hex: 0xDFBAFF),
      TerminalRGBColor(hex: 0x82ECF5), TerminalRGBColor(hex: 0xFFFFFF),
    ]
  )

  static let light = TerminalThemePalette(
    backdrop: .light,
    foregroundRGB: TerminalRGBColor(hex: 0x161B22),
    backgroundReferenceRGB: TerminalRGBColor(hex: 0xF1F4F9),
    caretRGB: TerminalRGBColor(hex: 0x191C20),
    selectionWhite: 0.45,
    selectionAlpha: 0.28,
    colorFGBG: "0;15",
    ansiRGB: [
      TerminalRGBColor(hex: 0x1F2937), TerminalRGBColor(hex: 0xC22727),
      TerminalRGBColor(hex: 0x147A3B), TerminalRGBColor(hex: 0x9A5B08),
      TerminalRGBColor(hex: 0x1D4ED8), TerminalRGBColor(hex: 0x7C3AED),
      TerminalRGBColor(hex: 0x0D7480), TerminalRGBColor(hex: 0x4B5563),
      TerminalRGBColor(hex: 0x5B6573), TerminalRGBColor(hex: 0xD12222),
      TerminalRGBColor(hex: 0x15803D), TerminalRGBColor(hex: 0x9B5D06),
      TerminalRGBColor(hex: 0x2563EB), TerminalRGBColor(hex: 0x6D28D9),
      TerminalRGBColor(hex: 0x0E7490), TerminalRGBColor(hex: 0x111827),
    ]
  )
}

struct AppliedTerminalTheme: Equatable {
  let palette: TerminalThemePalette
  let minimumContrastRatio: CGFloat
  let reduceTransparency: Bool
  let fontSize: CGFloat
  let fontFamily: String
  let cursorStyle: CursorStyle
}

extension MacTerminalSurface.KeyboardGrid {
  func applyTerminalTheme(
    _ palette: TerminalThemePalette,
    minimumContrastRatio: CGFloat,
    reduceTransparency: Bool,
    fontSize: CGFloat = WorkspaceAppearanceStore.defaultTerminalFontSize,
    fontFamily: String = TerminalPreferencesSnapshot.default.fontFamily,
    cursorStyle: CursorStyle = TerminalPreferencesSnapshot.default.swiftTermCursorStyle
  ) {
    let clampedFontSize = WorkspaceAppearanceStore.clampedTerminalFontSize(fontSize)
    let next = AppliedTerminalTheme(
      palette: palette,
      minimumContrastRatio: minimumContrastRatio,
      reduceTransparency: reduceTransparency,
      fontSize: clampedFontSize,
      fontFamily: fontFamily,
      cursorStyle: cursorStyle
    )
    guard appliedTheme != next else { return }
    if appliedTheme?.palette != palette {
      renderer.nativeForegroundColor = palette.foreground
      renderer.nativeBackgroundColor = palette.backgroundReference
      renderer.caretColor = palette.caret
      renderer.selectedTextBackgroundColor = palette.selection
      renderer.installColors(palette.ansiColors)
    }
    let fontChanged = appliedTheme?.fontSize != clampedFontSize || appliedTheme?.fontFamily != fontFamily
    if fontChanged,
       appliedTheme != nil || clampedFontSize != WorkspaceAppearanceStore.defaultTerminalFontSize || !fontFamily
         .isEmpty
    {
      applyTerminalFont(family: fontFamily, size: clampedFontSize)
    }
    if appliedTheme?.cursorStyle != cursorStyle {
      renderer.setCursorStyle(cursorStyle)
    }
    if renderer.minimumContrastRatio != minimumContrastRatio {
      renderer.minimumContrastRatio = minimumContrastRatio
    }
    if renderer.metalTextBlending != .linearCorrected {
      renderer.metalTextBlending = .linearCorrected
    }
    let opacity: CGFloat = reduceTransparency ? 1 : 0
    if renderer.backgroundOpacity != opacity {
      renderer.backgroundOpacity = opacity
    }
    appliedTheme = next
  }

  func applyTerminalPreferences(_ preferences: TerminalPreferencesSnapshot) {
    terminalPreferences = preferences
    if let local = self as? LocalTerminal {
      local.optionAsMetaKey = preferences.optionAsMeta.isEnabled
      local.optionAsMetaSide = preferences.optionAsMeta.swiftTermSide
      if local.appliedScrollbackLines != preferences.scrollbackLines {
        local.appliedScrollbackLines = preferences.scrollbackLines
        local.renderer.changeScrollback(preferences.scrollbackLines)
      }
    }
  }

  func applyTerminalFont(family: String, size: CGFloat) {
    let resolvedFont = TerminalFontCatalog.resolveFont(family: family, size: size)
    if let local = self as? LocalTerminal {
      local.localRenderer.clearTrackedSelection()
      local.renderer.font = resolvedFont
      if let window = local.window {
        HiddenDrawables.syncDrawableSize(of: local.renderer, scale: window.backingScaleFactor)
      }
      local.sendWindowSize()
      local.rearmDrawableReleaseIfHidden()
      return
    }
    renderer.font = resolvedFont
    guard let grid = previous else { return }
    renderer.resize(cols: grid.columns, rows: grid.rows)
    let measured = renderer.getOptimalFrameSize().size
    let nextSize = NSSize(width: ceil(measured.width), height: ceil(measured.height))
    setFrameSize(nextSize)
    renderer.setFrameSize(nextSize)
    renderer
      .feed(text: "\u{1B}c\u{1B}[?25h" + VTSanitizer.sanitize(String(bytes: grid.vt, encoding: .utf8) ?? "\u{FFFD}"))
    renderer.geometryChanged(scrolled: true)
  }

  func applyAppearance(reduceTransparency: Bool) {
    let palette = appliedTheme?.palette ?? .palette(for: .tamokdalen)
    let ratio = appliedTheme?.minimumContrastRatio ?? TerminalContrastLevel.standard.ratio
    let fontSize = appliedTheme?.fontSize ?? WorkspaceAppearanceStore.defaultTerminalFontSize
    let fontFamily = appliedTheme?.fontFamily ?? TerminalPreferencesSnapshot.default.fontFamily
    let cursorStyle = appliedTheme?.cursorStyle ?? TerminalPreferencesSnapshot.default.swiftTermCursorStyle
    applyTerminalTheme(
      palette,
      minimumContrastRatio: ratio,
      reduceTransparency: reduceTransparency,
      fontSize: fontSize,
      fontFamily: fontFamily,
      cursorStyle: cursorStyle
    )
  }
}
