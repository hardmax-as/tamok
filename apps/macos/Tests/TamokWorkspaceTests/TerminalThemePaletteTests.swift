import AppKit
@testable import SwiftTerm
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalThemePaletteTests {
  @Test func allBackdropsProvideCuratedAccessiblePalettesAndColorFGBG() {
    for backdrop in WorkspaceBackdrop.allCases {
      let palette = TerminalThemePalette.palette(for: backdrop)
      #expect(palette.ansiColors.count == 16)
      #expect(palette.ansiRGB.count == 16)
      #expect(palette.colorFGBG == (backdrop == .light ? "0;15" : "15;0"))

      let fgBgContrast = TerminalRGBColor.contrastRatio(palette.foregroundRGB, palette.backgroundReferenceRGB)
      #expect(fgBgContrast >= 12.0, "\(backdrop.rawValue) fg/bg contrast was \(fgBgContrast)")
      if backdrop == .light {
        #expect(palette.foregroundRGB.relativeLuminance < palette.backgroundReferenceRGB.relativeLuminance)
      } else {
        #expect(palette.foregroundRGB.relativeLuminance > palette.backgroundReferenceRGB.relativeLuminance)
      }

      // Every readable ANSI color clears WCAG AA (>= 4.5:1) against its backdrop reference.
      // On dark backdrops ANSI 0 is the dark surface slot; ANSI 1..15 and all 0..15 on light clear >= 4.5:1.
      let checkedRange = backdrop == .light ? 0 ..< 16 : 1 ..< 16
      for index in checkedRange {
        let ratio = TerminalRGBColor.contrastRatio(palette.ansiRGB[index], palette.backgroundReferenceRGB)
        #expect(ratio >= 4.5, "\(backdrop.rawValue) ANSI \(index) contrast was \(ratio)")
      }

      // Preserve TAM-175 neutral selection and caret invariant across every backdrop.
      #expect(WorkspaceChromeTests.isNeutral(palette.selection))
      #expect(WorkspaceChromeTests.isNeutral(palette.caret))
    }
  }

  @Test func applyingThemeUpdatesLiveTerminalAndOSC11ReplyColors() throws {
    struct ThemeStep {
      let backdrop: WorkspaceBackdrop
      let contrast: TerminalContrastLevel
      let reduceTransparency: Bool
    }
    let terminal = LocalTerminal()
    let grid = MacTerminalSurface.KeyboardGrid()
    let targets: [MacTerminalSurface.KeyboardGrid] = [terminal, grid]

    let sequence: [ThemeStep] = [
      ThemeStep(backdrop: .tamokdalen, contrast: .standard, reduceTransparency: false),
      ThemeStep(backdrop: .light, contrast: .standard, reduceTransparency: false),
      ThemeStep(backdrop: .light, contrast: .high, reduceTransparency: true),
      ThemeStep(backdrop: .dark, contrast: .off, reduceTransparency: false),
    ]

    for step in sequence {
      let palette = TerminalThemePalette.palette(for: step.backdrop)
      let expectedBackground = palette.backgroundReference.withAlphaComponent(step.reduceTransparency ? 1 : 0)
      for target in targets {
        target.applyTerminalTheme(
          palette,
          minimumContrastRatio: step.contrast.ratio,
          reduceTransparency: step.reduceTransparency
        )
        #expect(target.renderer.minimumContrastRatio == step.contrast.ratio)
        #expect(target.renderer.metalTextBlending == .linearCorrected)
        #expect(target.renderer.backgroundOpacity == (step.reduceTransparency ? 1 : 0))
        #expect(Self.colorsMatch(target.renderer.nativeForegroundColor, palette.foreground))
        #expect(Self.colorsMatch(target.renderer.nativeBackgroundColor, expectedBackground))
        #expect(Self.colorsMatch(target.renderer.caretColor, palette.caret))
        #expect(Self.colorsMatch(target.renderer.selectedTextBackgroundColor, palette.selection))

        let terminalInstance = try #require(target.renderer.terminal)
        let oscColors = target.renderer.getColors(source: terminalInstance)
        #expect(Self.swiftTermColorMatches(oscColors.foreground, palette.foregroundRGB))
        #expect(Self.swiftTermColorMatches(oscColors.background, palette.backgroundReferenceRGB))
      }
    }
  }

  @Test func appearanceStorePersistsTerminalContrastAndResetsToStandard() throws {
    let suite = "test-terminal-contrast-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = WorkspaceAppearanceStore(defaults: defaults, returningUser: true)
    #expect(store.terminalContrast == .standard)
    #expect(store.terminalContrast.ratio == 4.5)
    #expect(TerminalContrastLevel.off.ratio == 1.0)
    #expect(TerminalContrastLevel.high.ratio == 6.0)

    store.terminalContrast = .high
    let reloadedHigh = WorkspaceAppearanceStore(defaults: defaults, returningUser: true)
    #expect(reloadedHigh.terminalContrast == .high)

    reloadedHigh.terminalContrast = .off
    let reloadedOff = WorkspaceAppearanceStore(defaults: defaults, returningUser: true)
    #expect(reloadedOff.terminalContrast == .off)

    reloadedOff.resetDefaults()
    #expect(reloadedOff.terminalContrast == .standard)
    let reloadedReset = WorkspaceAppearanceStore(defaults: defaults, returningUser: true)
    #expect(reloadedReset.terminalContrast == .standard)
  }

  @Test func localWorkspaceAppliesThemeUpdatesToOpenTerminals() throws {
    let suite = "test-local-theme-sync-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let local = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    let id = UUID()
    let terminal = LocalTerminal()
    local.attachments[id] = terminal

    local.applyTerminalTheme(backdrop: .light, contrast: .high, reduceTransparency: true)
    #expect(local.terminalBackdrop == .light)
    #expect(local.terminalContrast == .high)
    #expect(terminal.renderer.minimumContrastRatio == 6.0)
    #expect(terminal.renderer.backgroundOpacity == 1)
    #expect(Self.colorsMatch(terminal.renderer.nativeBackgroundColor, TerminalThemePalette.light.backgroundReference))

    local.applyTerminalTheme(backdrop: .dark, contrast: .standard, reduceTransparency: false)
    #expect(terminal.renderer.minimumContrastRatio == 4.5)
    #expect(terminal.renderer.backgroundOpacity == 0)
    #expect(Self.colorsMatch(terminal.renderer.nativeForegroundColor, TerminalThemePalette.dark.foreground))
  }

  private static func colorsMatch(_ lhs: NSColor, _ rhs: NSColor) -> Bool {
    guard let a = lhs.usingColorSpace(.sRGB), let b = rhs.usingColorSpace(.sRGB) else { return false }
    return abs(a.redComponent - b.redComponent) < 0.01
      && abs(a.greenComponent - b.greenComponent) < 0.01
      && abs(a.blueComponent - b.blueComponent) < 0.01
      && abs(a.alphaComponent - b.alphaComponent) < 0.01
  }

  private static func swiftTermColorMatches(_ actual: SwiftTerm.Color, _ expected: TerminalRGBColor) -> Bool {
    let expectedST = expected.swiftTermColor
    return abs(Int(actual.red) - Int(expectedST.red)) <= 257
      && abs(Int(actual.green) - Int(expectedST.green)) <= 257
      && abs(Int(actual.blue) - Int(expectedST.blue)) <= 257
  }
}
