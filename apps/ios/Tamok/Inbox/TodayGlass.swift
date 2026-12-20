import SwiftUI

/// The text colours of the Today card for the surface it is drawn on: glass, or a solid card with Reduce
/// Transparency.
struct GlassCardInk {
  let primary: Color
  let secondary: Color
  let accent: Color
  let alert: Color

  /// Over the reeded glass and its scrim (`PaletteContrastTests` checks them against the scene's worst case).
  static let glass = GlassCardInk(
    primary: Palette.glassInk,
    secondary: Palette.glassInkSecondary,
    accent: Palette.glassAccent,
    alert: Palette.glassAlert
  )
  /// On a solid card (Reduce Transparency).
  static let solid = GlassCardInk(
    primary: Palette.ink,
    secondary: Palette.inkSecondary,
    accent: Palette.working,
    alert: Palette.failed
  )
}

/// The Today card's surface: live reeded glass over its own view of Tamokdalen, a scrim, and a thin light rim
/// (the reference's `ecard`). Dragging a finger over it moves a lens that clears the frost; scrolling and paging
/// still work. With Reduce Transparency it is a solid card, with Reduce Motion the glass stands still and has
/// no lens.
struct TodayGlassSurface: ViewModifier {
  static let radius: CGFloat = 24
  var paused = false

  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var lens = GlassLens()
  @State private var touching = false
  @State private var dragging = false

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
    if reduceTransparency {
      content
        .background(Palette.card, in: shape)
        .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 1))
    } else {
      content
        .background {
          ZStack {
            ReededGlassView(lens: lens, touching: touching, paused: paused)
            Palette.glassScrim
          }
          .clipShape(shape)
        }
        .overlay {
          shape.strokeBorder(.white.opacity(0.18), lineWidth: 1)
        }
        .contentShape(shape)
        .onGeometryChange(for: CGSize.self) { proxy in
          proxy.size
        } action: { size in
          pinLensForScreenshots(size)
        }
        .simultaneousGesture(lensGesture, including: reduceMotion ? .subviews : .all)
    }
  }

  /// UI tests only: `-TamokPinGlassLens YES` holds a full lens on the glass, because XCUITest cannot take a
  /// screenshot while a finger is down.
  private func pinLensForScreenshots(_ size: CGSize) {
    #if DEBUG
      if UserDefaults.standard.bool(forKey: "TamokPinGlassLens") {
        lens.touch(at: CGPoint(x: size.width * 0.66, y: size.height * 0.45), time: .distantPast)
      }
    #endif
  }

  private var lensGesture: some Gesture {
    // Let an enclosing vertical inbox scroll recognize its pan before the glass lens begins tracking.
    DragGesture(minimumDistance: 20)
      .onChanged { value in
        dragging = true
        touching = true
        lens.touch(at: value.location, time: .now)
      }
      .onEnded { _ in
        dragging = false
        lens.release(time: .now)
        // Full frame rate until the lens has faded out (about 0.9 s), then back to 30 fps.
        Task {
          try? await Task.sleep(for: .milliseconds(900))
          if !dragging {
            touching = false
          }
        }
      }
  }
}

extension View {
  /// Puts the Today card on live reeded glass (`TodayGlassSurface`).
  func todayGlass(paused: Bool = false) -> some View {
    modifier(TodayGlassSurface(paused: paused))
  }
}
