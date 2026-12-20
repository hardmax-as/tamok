import SwiftUI
import TamokProtocol

/// A native Liquid Glass card (iOS 26 `glassEffect`, verified in the iOS 27.2 SDK's SwiftUICore interface):
/// the card colour at `Fjellglass.surfaceFill` under the text, so text keeps AA whatever shows through, and an
/// optional 3 pt status edge on the leading side (green while working, ember when the session needs you).
/// With Reduce Transparency it is a solid card with a hairline rim.
struct GlassSurface: ViewModifier {
  var radius: CGFloat = Palette.cardRadius
  var edge: Color?
  var pulseEdge: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let surface = content
      .background(Palette.card.opacity(reduceTransparency ? 1 : Fjellglass.surfaceFill), in: shape)
      .overlay(alignment: .leading) {
        if let edge {
          let mark = Rectangle().fill(edge).frame(width: Palette.edgeWidth).accessibilityHidden(true)
          if pulseEdge, !reduceMotion {
            mark.phaseAnimator([1.0, 1.5]) { edge, scale in
              edge.scaleEffect(x: scale, y: 1, anchor: .leading)
            } animation: { _ in .easeInOut(duration: 0.75) }
          } else {
            mark
          }
        }
      }
      .clipShape(shape)
    if reduceTransparency {
      surface.overlay(shape.strokeBorder(Palette.hairline, lineWidth: 1))
    } else {
      surface.glassEffect(.regular, in: shape)
    }
  }
}

extension View {
  /// Puts the view on a native glass card (`GlassSurface`), with an optional status edge.
  func glassSurface(radius: CGFloat = Palette.cardRadius, edge: Color? = nil, pulseEdge: Bool = false) -> some View {
    modifier(GlassSurface(radius: radius, edge: edge, pulseEdge: pulseEdge))
  }
}

enum StatusEdge {
  /// The leading edge for a session state: aurora green while working, ember when it needs you, none
  /// otherwise (design decision, 2026-11-28).
  static func color(for state: SessionState) -> Color? {
    switch state {
    case .working: Palette.edgeWorking
    case .needsYou: Palette.edgeNeedsYou
    case .failed, .done, .idle, .unknown: nil
    }
  }
}

/// The session screen's ground: the page with the faint aurora glow of the reference's `sess-bg`, green at the
/// top left and glacier blue at the top right. Text never sits on the glow alone, only on cards and bubbles.
struct SessionBackground: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let strength = colorScheme == .dark ? 1.0 : 0.55
    Palette.page
      .overlay {
        GeometryReader { proxy in
          let size = proxy.size
          ZStack {
            RadialGradient(
              colors: [Palette.edgeWorking.opacity(0.16 * strength), .clear],
              center: UnitPoint(x: 0.3, y: 0),
              startRadius: 0,
              endRadius: size.width * 0.9
            )
            RadialGradient(
              colors: [Palette.glacier.opacity(0.12 * strength), .clear],
              center: UnitPoint(x: 0.9, y: 0.06),
              startRadius: 0,
              endRadius: size.width * 0.7
            )
          }
        }
      }
      .ignoresSafeArea()
      .accessibilityHidden(true)
  }
}
