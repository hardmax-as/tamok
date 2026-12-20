import SwiftUI

/// The valley at the top of the inbox: aurora at night, dawn in light mode, behind the large title. The page
/// colour is washed over it (`Fjellglass.backdropWash`) and it fades into the page below the title, so rows
/// sit on the plain ground. Slow (20 fps, drawn at 2×) while it moves; still with Reduce Motion.
struct TamokdalBackdrop: View {
  let width: CGFloat
  var paused = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let size = CGSize(width: max(width, 1), height: Fjellglass.backdropHeight)
    VStack(spacing: 0) {
      FjellglassView(
        parameters: FjellglassParameters(
          kind: .backdrop, mood: Fjellglass.Mood(colorScheme), sceneSize: size,
          reduceMotion: reduceMotion, paused: paused
        ),
        framesPerSecond: 20,
        contentScale: 2
      )
      .frame(width: size.width, height: size.height)
      .mask {
        LinearGradient(
          stops: [.init(color: .black, location: 0.5), .init(color: .clear, location: 1)],
          startPoint: .top,
          endPoint: .bottom
        )
      }
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Palette.page)
    .ignoresSafeArea()
    .accessibilityHidden(true)
    .overlay(alignment: .topLeading) {
      MoodProbe(id: "mood-backdrop", mood: Fjellglass.Mood(colorScheme))
    }
  }
}

/// Live reeded glass over a valley of this view's own size: vertical ribs that sway slowly. A finger on
/// the glass is a round lens that parts the ribs and clears the frost; it eases in and out (`GlassLens`).
/// 30 fps, 60 while a finger is down; still, without a lens, with Reduce Motion.
struct ReededGlassView: View {
  let lens: GlassLens
  let touching: Bool
  var paused = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    FjellglassView(
      parameters: FjellglassParameters(
        kind: .glass,
        mood: Fjellglass.Mood(colorScheme),
        lens: lens,
        reduceMotion: reduceMotion,
        paused: paused
      ),
      framesPerSecond: touching ? 60 : 30
    )
    .accessibilityHidden(true)
    .overlay(alignment: .topLeading) {
      MoodProbe(id: "mood-glass", mood: Fjellglass.Mood(colorScheme))
    }
  }
}
