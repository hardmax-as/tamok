import SwiftUI

/// The floating title, switchers and input fields use untinted regular glass.
private struct ControlGlass<Outline: InsettableShape>: ViewModifier {
  let shape: Outline
  let rim: Color
  let interactive: Bool
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    if reduceTransparency || contrast == .increased {
      content.background(Palette.card, in: shape)
        .overlay { shape.strokeBorder(rim).allowsHitTesting(false) }
    } else {
      content.glassEffect(.regular.interactive(interactive), in: shape)
    }
  }
}

extension View {
  /// A surface containing its own menus or text input leaves press feedback to its children.
  func controlGlass(
    _ shape: some InsettableShape = Capsule(),
    rim: Color = Palette.hairline,
    interactive: Bool = false
  ) -> some View {
    modifier(ControlGlass(shape: shape, rim: rim, interactive: interactive))
  }
}

struct SelectedCapsule: View {
  var body: some View {
    Capsule().fill(.white)
      .overlay { Capsule().strokeBorder(Color.black.opacity(0.48), lineWidth: 1) }
  }
}
