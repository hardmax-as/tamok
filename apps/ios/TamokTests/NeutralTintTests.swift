import SwiftUI
@testable import Tamok
import Testing
import UIKit

/// No blue or cyan tint in the iPhone app (TAM-175). The terminal bar's tint and caption and the app accent are
/// white, grey or black, and the bar stays legible on the terminal's black.
@Suite(.timeLimit(.minutes(5)))
struct NeutralTintTests {
  typealias RGB = PaletteContrastTests.RGB

  @Test func terminalBarColoursAreNeutralAndLegibleOnBlack() {
    let black = PaletteContrastTests.rgb(.black)
    for color in [TerminalHistoryPane.controlTint, TerminalHistoryPane.captionInk] {
      let rgb = PaletteContrastTests.rgb(UIColor(color))
      #expect(Self.isNeutral(rgb), "\(rgb)")
      #expect(PaletteContrastTests.contrast(rgb, black) >= 4.5, "\(rgb) on black")
    }
  }

  @Test(arguments: Fjellglass.Mood.allCases)
  func accentColourIsNeutral(mood: Fjellglass.Mood) throws {
    let accent = try #require(UIColor(named: "AccentColor")).resolvedColor(with: mood.traits)
    let color = PaletteContrastTests.rgb(accent)
    #expect(Self.isNeutral(color), "AccentColor in \(mood.rawValue): \(color)")
  }

  /// Neutral when red, green and blue are nearly equal: white, grey or black, never a hue.
  static func isNeutral(_ color: RGB) -> Bool {
    let channels = [color.red, color.green, color.blue]
    return (channels.max() ?? 0) - (channels.min() ?? 0) < 0.03
  }
}
