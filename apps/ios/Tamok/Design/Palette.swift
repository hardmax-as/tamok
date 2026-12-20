import SwiftUI
import UIKit

/// Tamok's semantic colours: the Fjellglass system (docs/STACK.md, "Visual design"). Every token is a colour
/// set in `Palette.xcassets` with an Any (Daggry, dawn) and a Dark (Polarnatt, polar night) appearance, so the
/// whole app follows the system theme. `PaletteContrastTests` checks every text pair against WCAG AA in both
/// moods, including text on glass over the Tamokdalen scene.
enum Palette {
  /// One name per colour set in `Palette.xcassets`.
  nonisolated enum Token: String, CaseIterable, Sendable {
    case page = "Page"
    case card = "Card"
    case glacier = "Glacier"
    case bubble = "Bubble"
    case ink = "Ink"
    case onInk = "OnInk"
    case inkSecondary = "InkSecondary"
    case inkTertiary = "InkTertiary"
    case controlBorder = "ControlBorder"
    case subagentBadgeFill = "SubagentBadgeFill"
    case checksPending = "StatusChecksPending"
    case hairline = "Hairline"
    case cardSelectedBorder = "CardSelectedBorder"
    case needsYou = "StatusNeedsYou"
    case failed = "StatusFailed"
    case working = "StatusWorking"
    case done = "StatusDone"
    case idle = "StatusIdle"
    case edgeWorking = "EdgeWorking"
    case edgeNeedsYou = "EdgeNeedsYou"
    case glassInk = "GlassInk"
    case glassInkSecondary = "GlassInkSecondary"
    case glassAccent = "GlassAccent"
    case glassAlert = "GlassAlert"
    case glassScrim = "GlassScrim"

    var color: Color {
      Color(rawValue)
    }

    /// The colour set as a `UIColor`, for UIKit appearance and for tests that resolve both appearances.
    var uiColor: UIColor {
      UIColor(named: rawValue) ?? .magenta
    }
  }

  /// The page ground: snow `#eef2f4` at dawn, polar night `#0b1016`.
  static let page = Token.page.color
  /// Solid cards, the composer field and the fill under glass surfaces: `#f9fbfc` / `#131c25`.
  static let card = Token.card.color
  /// Glacier blue for changed files and the session backdrop.
  static let glacier = Token.glacier.color
  /// Neutral grey for user messages and pressed or selected chips.
  static let bubble = Token.bubble.color
  /// Text, icons, primary buttons and selection borders: granite `#13191e`, snow `#eaf2f6` at night.
  static let ink = Token.ink.color
  /// Text and icons on an ink fill (the primary pill button, a filled check).
  static let onInk = Token.onInk.color
  /// Secondary text in a cold grey.
  static let inkSecondary = Token.inkSecondary.color
  /// An opaque secondary foreground for the input prompt over regular glass.
  static let inputPrompt = ink.mix(with: inkSecondary, by: 0.45)
  /// Tertiary labels, chevrons and disclosure arrows.
  static let inkTertiary = Token.inkTertiary.color
  static let controlBorder = Token.controlBorder.color
  static let subagentBadgeFill = Token.subagentBadgeFill.color
  /// Pending check glyphs on a card.
  static let checksPending = Token.checksPending.color
  /// Decorative separators and container rims.
  static let hairline = Token.hairline.color
  /// The 1.5 pt border of a selected card.
  static let cardSelectedBorder = Token.cardSelectedBorder.color

  /// Status text: ember (needs you), red (failed), aurora green (working and done) and grey (idle).
  /// At dawn they are a step darker than the edges so text meets AA on the snow page.
  static let needsYou = Token.needsYou.color
  static let failed = Token.failed.color
  static let working = Token.working.color
  static let done = Token.done.color
  static let idle = Token.idle.color

  /// The leading edge of a working row and the live card: aurora green `#59e3a7` / `#23946a` (design decision,
  /// 2026-11-28).
  static let edgeWorking = Token.edgeWorking.color
  /// The leading edge of a row that needs you: ember `#f08a5d` / `#c4552d`.
  static let edgeNeedsYou = Token.edgeNeedsYou.color

  /// Text on the reeded glass of the Today card, over `glassScrim`.
  static let glassInk = Token.glassInk.color
  static let glassInkSecondary = Token.glassInkSecondary.color
  /// The earning-rate line on the glass.
  static let glassAccent = Token.glassAccent.color
  /// The "Njunis is not responding" dot on the glass.
  static let glassAlert = Token.glassAlert.color
  /// The translucent wash between the glass scene and its text.
  static let glassScrim = Token.glassScrim.color

  /// Card corner radius.
  static let cardRadius: CGFloat = 20
  /// The border width of a selected card.
  static let selectedBorderWidth: CGFloat = 1.5
  /// The width of a row's status edge (the reference's `inset 3px 0 0`).
  static let edgeWidth: CGFloat = 3
}

extension View {
  /// The page ground behind a whole screen, edge to edge.
  func pageBackground() -> some View {
    background(Palette.page.ignoresSafeArea())
  }
}
