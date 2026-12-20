import SwiftUI
import UIKit

/// The one scroll edge for every screen (TAM-170): content runs under the navigation bar, floating headers and
/// floating bottom bars, and the native iOS 26 soft scroll edge keeps what sits on top legible. No screen draws an
/// opaque or material bar of its own. With Reduce Transparency the edge is the native hard style, a solid band with
/// a dividing line.
///
/// `TamokApp` applies it once, around `RootView`; `scrollEdgeEffectStyle` reaches every scroll view below it, in
/// sheets too, so a new screen gets the soft edge without asking. A UIKit scroll view hosted in SwiftUI (the SwiftTerm
/// terminal) sets its own edges from `SoftScrollEdges.uiStyle`. The `ios_scroll_edges` lint rule keeps screens from
/// setting a hard edge or a visible bar background themselves.
struct SoftScrollEdges: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  func body(content: Content) -> some View {
    // Only where bars float. A side edge effect lay over trailing controls such as the jump-to-bottom button
    // and took their hit tests.
    content.scrollEdgeEffectStyle(reduceTransparency ? .hard : .soft, for: [.top, .bottom])
  }

  /// The same style for a UIKit scroll view (`UIScrollView.topEdgeEffect` and friends, iOS 26).
  static func uiStyle(reduceTransparency: Bool) -> UIScrollEdgeEffect.Style {
    reduceTransparency ? .hard : .soft
  }
}

extension View {
  /// The app's scroll edge (`SoftScrollEdges`). Applied once at the root; screens inherit it.
  func softScrollEdges() -> some View {
    modifier(SoftScrollEdges())
  }
}

extension UIScrollView {
  /// Gives a UIKit scroll view the app's scroll edge at the top and bottom (`SoftScrollEdges`).
  func applySoftScrollEdges(reduceTransparency: Bool) {
    let style = SoftScrollEdges.uiStyle(reduceTransparency: reduceTransparency)
    topEdgeEffect.style = style
    bottomEdgeEffect.style = style
  }
}
