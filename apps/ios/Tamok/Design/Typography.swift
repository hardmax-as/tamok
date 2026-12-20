import CoreText
import SwiftUI
import UIKit

/// Two voices (Fjellglass, docs/STACK.md): Hanken Grotesk for the human voice (SIL OFL 1.1,
/// `Design/Fonts/OFL.txt`) and JetBrains Mono for the agent voice: activity lines, commands and other
/// terminal-like text (SIL OFL 1.1, `Design/Fonts/JetBrainsMono-OFL.txt`). Both are bundled as variable fonts
/// and registered through `UIAppFonts` (`Config/Tamok-Info.plist`). Every size is relative to a text style,
/// so all text follows Dynamic Type. The terminal screen keeps the system monospaced font, whose cell
/// metrics its column fitting is measured against.
enum Typography {
  static let family = "Hanken Grotesk"
  static let monoFamily = "JetBrains Mono"

  /// The point size of each text style at the default Dynamic Type size (Apple's "Large").
  static func baseSize(_ style: Font.TextStyle) -> CGFloat {
    baseSizes[style] ?? 17
  }

  private static let baseSizes: [Font.TextStyle: CGFloat] = [
    .largeTitle: 34, .title: 28, .title2: 22, .title3: 20,
    .headline: 17, .body: 17, .callout: 16, .subheadline: 15, .footnote: 13, .caption: 12, .caption2: 11,
  ]

  /// Hanken Grotesk at a weight, for UIKit (navigation bar titles, segmented controls, selectable text), scaled with
  /// Dynamic Type for `style`. The weight is set on the font's `wght` axis. `traits` picks the content size category
  /// to scale for (a SwiftUI environment's, for example); `nil` scales for the app's current one.
  static func uiFont(
    _ style: UIFont.TextStyle,
    size: CGFloat,
    weight: UIFont.Weight,
    italic: Bool = false,
    compatibleWith traits: UITraitCollection? = nil
  ) -> UIFont {
    var descriptor = UIFontDescriptor(fontAttributes: [
      .family: family,
      UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wghtAxis: wght(weight)],
    ])
    if italic, let slanted = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic)) {
      descriptor = slanted
    }
    let font = UIFont(descriptor: descriptor, size: size)
    // A missing font falls back to the system font rather than to nothing.
    var base = font.familyName == family ? font : UIFont.systemFont(ofSize: size, weight: weight)
    if italic, font.familyName != family,
       let slanted = base.fontDescriptor.withSymbolicTraits(.traitItalic)
    {
      base = UIFont(descriptor: slanted, size: size)
    }
    return UIFontMetrics(forTextStyle: style).scaledFont(for: base, compatibleWith: traits)
  }

  /// JetBrains Mono at a weight, for UIKit selectable code spans and blocks, scaled with Dynamic Type like `uiFont`.
  static func monoUIFont(
    _ style: UIFont.TextStyle,
    size: CGFloat,
    weight: UIFont.Weight = .regular,
    compatibleWith traits: UITraitCollection? = nil
  ) -> UIFont {
    let descriptor = UIFontDescriptor(fontAttributes: [
      .family: monoFamily,
      UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wghtAxis: wght(weight)],
    ])
    let font = UIFont(descriptor: descriptor, size: size)
    let base = font.familyName == monoFamily ? font : UIFont.monospacedSystemFont(ofSize: size, weight: weight)
    return UIFontMetrics(forTextStyle: style).scaledFont(for: base, compatibleWith: traits)
  }

  /// Navigation titles and segmented controls in Hanken Grotesk, in ink. Called once at launch.
  static func configureAppearance() {
    let ink = Palette.Token.ink.uiColor
    let navigationBar = UINavigationBar.appearance()
    navigationBar.largeTitleTextAttributes = [
      .font: uiFont(.largeTitle, size: 34, weight: .bold),
      .foregroundColor: ink,
    ]
    navigationBar.titleTextAttributes = [
      .font: uiFont(.headline, size: 17, weight: .semibold),
      .foregroundColor: ink,
    ]
    let segmented = UISegmentedControl.appearance()
    segmented.setTitleTextAttributes([.font: uiFont(.footnote, size: 14, weight: .medium)], for: .normal)
    segmented.setTitleTextAttributes([.font: uiFont(.footnote, size: 14, weight: .semibold)], for: .selected)
  }

  /// The OpenType tag 'wght' as the integer Core Text expects.
  private static let wghtAxis = 0x7767_6874

  private static func wght(_ weight: UIFont.Weight) -> CGFloat {
    switch weight {
    case .ultraLight: 200
    case .thin: 100
    case .light: 300
    case .medium: 500
    case .semibold: 600
    case .bold: 700
    case .heavy: 800
    case .black: 900
    default: 400
    }
  }
}

extension Font {
  /// Hanken Grotesk for a text style, at a weight, scaled with Dynamic Type relative to `style`.
  static func hanken(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
    .custom(Typography.family, size: Typography.baseSize(style), relativeTo: style).weight(weight)
  }

  /// Hanken Grotesk at a fixed base size that still scales with Dynamic Type relative to `style`.
  static func hanken(size: CGFloat, relativeTo style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
    .custom(Typography.family, size: size, relativeTo: style).weight(weight)
  }

  /// A big bold heading.
  static let display = hanken(.largeTitle, weight: .bold)

  /// JetBrains Mono, the agent's voice, for a text style at a weight, scaled with Dynamic Type.
  static func mono(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
    .custom(Typography.monoFamily, size: Typography.baseSize(style), relativeTo: style).weight(weight)
  }

  /// JetBrains Mono at a fixed base size that still scales with Dynamic Type relative to `style`.
  static func mono(size: CGFloat, relativeTo style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
    .custom(Typography.monoFamily, size: size, relativeTo: style).weight(weight)
  }
}
