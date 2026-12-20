import SwiftUI
@testable import Tamok
import Testing
import UIKit

/// WCAG 2.2 contrast of the Fjellglass palette, resolved from `Palette.xcassets` in both moods (Daggry = light,
/// Polarnatt = dark). AA asks 4.5:1 for body text, 3:1 for large text (the 34 pt bold title) and for non-text
/// marks (status edges, the selection border, the offline dot).
///
/// Text over the Tamokdalen scene is checked against its worst case: the shaders clamp every channel to the
/// mood's range (`FjellglassMetalTests` checks rendered pixels), so the hardest background is that level of
/// grey under the same washes, fills and scrims the views draw. Liquid Glass's own blur and tint are not
/// modelled; they only average the scene, which never exceeds the clamp.
@Suite(.timeLimit(.minutes(5)))
struct PaletteContrastTests {
  nonisolated struct Pair: CustomTestStringConvertible, Sendable {
    let text: Palette.Token
    let background: Palette.Token
    let minimum: Double

    var testDescription: String {
      "\(text.rawValue) on \(background.rawValue)"
    }
  }

  /// Every text colour on the solid surfaces.
  nonisolated static let textPairs: [Pair] = {
    var pairs = [Pair]()
    for text in surfaceTexts {
      for background in [Palette.Token.page, .card] {
        pairs.append(Pair(text: text, background: background, minimum: 4.5))
      }
    }
    pairs.append(Pair(text: .working, background: .subagentBadgeFill, minimum: 4.5))
    pairs.append(Pair(text: .checksPending, background: .card, minimum: 3))
    for background in [Palette.Token.page, .card, .bubble] {
      pairs.append(Pair(text: .controlBorder, background: background, minimum: 3))
    }
    pairs.append(Pair(text: .ink, background: .bubble, minimum: 4.5))
    pairs.append(Pair(text: .onInk, background: .ink, minimum: 4.5))
    // Marks, not text: the selection border and the status edges (Jakob's exact greens and embers).
    for mark in [Palette.Token.cardSelectedBorder, .done, .edgeWorking, .edgeNeedsYou] {
      pairs.append(Pair(text: mark, background: .card, minimum: 3))
      pairs.append(Pair(text: mark, background: .page, minimum: 3))
    }
    return pairs
  }()

  nonisolated static let surfaceTexts: [Palette.Token] = [
    .ink, .inkSecondary, .inkTertiary, .needsYou, .failed, .working, .done, .idle,
  ]

  @Test(arguments: Fjellglass.Mood.allCases, textPairs)
  func textMeetsAA(mood: Fjellglass.Mood, pair: Pair) {
    let ratio = Self.contrast(Self.rgb(pair.text, mood), Self.rgb(pair.background, mood))
    #expect(ratio >= pair.minimum, "\(pair.testDescription) in \(mood.rawValue): \(Self.format(ratio))")
  }

  /// Rows and the connection pill: text on the card fill under native glass, over the washed scene or the page.
  @Test(arguments: Fjellglass.Mood.allCases, surfaceTexts)
  func textOnGlassSurfacesMeetsAA(mood: Fjellglass.Mood, text: Palette.Token) {
    let page = Self.rgb(.page, mood)
    let washedScene = Self.over(page, Fjellglass.backdropWash, Self.grey(mood.worstSceneLevel))
    for behind in [washedScene, page] {
      let surface = Self.over(Self.rgb(.card, mood), Fjellglass.surfaceFill, behind)
      let ratio = Self.contrast(Self.rgb(text, mood), surface)
      #expect(ratio >= 4.5, "\(text.rawValue) on glass in \(mood.rawValue): \(Self.format(ratio))")
    }
  }

  /// The large title sits straight on the backdrop (the page colour washed over the scene): large text.
  @Test(arguments: Fjellglass.Mood.allCases)
  func largeTitleOverTheBackdropMeetsAALarge(mood: Fjellglass.Mood) {
    let backdrop = Self.over(Self.rgb(.page, mood), Fjellglass.backdropWash, Self.grey(mood.worstSceneLevel))
    let ratio = Self.contrast(Self.rgb(.ink, mood), backdrop)
    #expect(ratio >= 3, "title in \(mood.rawValue): \(Self.format(ratio))")
  }

  /// The Today card (Today and Earnings pages): text on the scrim over the reeded glass at the scene's worst
  /// level.
  @Test(arguments: Fjellglass.Mood.allCases, [
    (Palette.Token.glassInk, 4.5), (.glassInkSecondary, 4.5), (.glassAccent, 4.5), (.glassAlert, 3),
  ])
  func todayCardTextOnTheGlassMeetsAA(mood: Fjellglass.Mood, token: (Palette.Token, Double)) {
    let scrim = Palette.Token.glassScrim.uiColor.resolvedColor(with: mood.traits)
    var alpha: CGFloat = 0
    scrim.getRed(nil, green: nil, blue: nil, alpha: &alpha)
    #expect(alpha > 0.3 && alpha < 0.8, "the scrim must let the glass show")
    let behind = Self.over(Self.rgb(.glassScrim, mood), Double(alpha), Self.grey(mood.worstSceneLevel))
    let ratio = Self.contrast(Self.rgb(token.0, mood), behind)
    #expect(ratio >= token.1, "\(token.0.rawValue) on the Today card in \(mood.rawValue): \(Self.format(ratio))")
  }

  /// The empty state's terminal panel is dark in both moods.
  @Test func asciiPanelTextMeetsAA() {
    let ratio = Self.contrast(Self.rgb(UIColor(AsciiRangeView.panelInk)), Self.rgb(UIColor(AsciiRangeView.panel)))
    #expect(ratio >= 4.5, Comment(rawValue: Self.format(ratio)))
  }

  @Test(arguments: Palette.Token.allCases)
  func everyTokenExistsInTheCatalog(token: Palette.Token) {
    #expect(UIColor(named: token.rawValue) != nil, "missing colour set \(token.rawValue)")
  }

  /// The Fjellglass reference's `.t-dawn` / `.t-night` values and Jakob's status edges (2026-11-28).
  @Test func tokensMatchTheFjellglassReference() {
    let expected: [Palette.Token: [Fjellglass.Mood: String]] = [
      .page: [.daggry: "EEF2F4", .polarnatt: "0B1016"],
      .ink: [.daggry: "13191E", .polarnatt: "EAF2F6"],
      .inkSecondary: [.daggry: "57636D", .polarnatt: "93A3AF"],
      .hairline: [.daggry: "D3DBE0", .polarnatt: "26313B"],
      .bubble: [.daggry: "E4E4E4", .polarnatt: "343434"],
      .done: [.daggry: "1B7752", .polarnatt: "59E3A7"],
      .edgeWorking: [.daggry: "23946A", .polarnatt: "59E3A7"],
      .edgeNeedsYou: [.daggry: "C4552D", .polarnatt: "F08A5D"],
    ]
    for (token, moods) in expected {
      for (mood, hex) in moods {
        #expect(Self.hex(token, mood) == hex, "\(token.rawValue) in \(mood.rawValue)")
      }
    }
  }

  @Test func contrastFormulaMatchesKnownValues() {
    #expect(abs(Self.contrast(Self.grey(0), Self.grey(1)) - 21) < 0.01)
    #expect(abs(Self.contrast(Self.grey(1), Self.grey(1)) - 1) < 0.01)
    #expect(Self.over(Self.grey(1), 0.5, Self.grey(0)) == Self.grey(0.5))
  }

  @Test func bothFontsAreRegistered() {
    #expect(UIFont.fontNames(forFamilyName: Typography.family).isEmpty == false)
    let bold = Typography.uiFont(.headline, size: 17, weight: .bold)
    #expect(bold.familyName == Typography.family)
    #expect(UIFont.fontNames(forFamilyName: Typography.monoFamily).isEmpty == false)
  }

  // MARK: - WCAG

  nonisolated struct RGB: Equatable {
    let red: Double
    let green: Double
    let blue: Double
  }

  static func rgb(_ token: Palette.Token, _ mood: Fjellglass.Mood) -> RGB {
    rgb(token.uiColor.resolvedColor(with: mood.traits))
  }

  static func rgb(_ color: UIColor) -> RGB {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    return RGB(red: Double(red), green: Double(green), blue: Double(blue))
  }

  static func grey(_ level: Double) -> RGB {
    RGB(red: level, green: level, blue: level)
  }

  /// `top` at `alpha` over `bottom`, blended in sRGB like the compositor.
  static func over(_ top: RGB, _ alpha: Double, _ bottom: RGB) -> RGB {
    RGB(
      red: top.red * alpha + bottom.red * (1 - alpha),
      green: top.green * alpha + bottom.green * (1 - alpha),
      blue: top.blue * alpha + bottom.blue * (1 - alpha)
    )
  }

  static func contrast(_ a: RGB, _ b: RGB) -> Double {
    let la = luminance(a)
    let lb = luminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
  }

  static func luminance(_ color: RGB) -> Double {
    func channel(_ c: Double) -> Double {
      c <= 0.040_45 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(color.red) + 0.7152 * channel(color.green) + 0.0722 * channel(color.blue)
  }

  static func hex(_ token: Palette.Token, _ mood: Fjellglass.Mood) -> String {
    let color = rgb(token, mood)
    return String(
      format: "%02X%02X%02X",
      Int((color.red * 255).rounded()),
      Int((color.green * 255).rounded()),
      Int((color.blue * 255).rounded())
    )
  }

  static func format(_ ratio: Double) -> String {
    String(format: "%.2f:1", ratio)
  }
}
