import SwiftUI

/// A mono underscore that blinks like a terminal cursor (1.1 s, on half the time, in steps). With Reduce Motion
/// it stays on.
struct BlinkingCursor: View {
  var font: Font
  var color: Color = Palette.edgeWorking
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase

  /// The reference's `blink 1.1s steps(1)`: visible for the first half of every period.
  nonisolated static let period: TimeInterval = 1.1

  nonisolated static func isVisible(at date: Date, reduceMotion: Bool) -> Bool {
    guard !reduceMotion else {
      return true
    }
    let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
    return phase < period / 2
  }

  var body: some View {
    Group {
      if !reduceMotion, scenePhase == .active {
        TimelineView(.periodic(from: .now, by: Self.period / 2)) { context in
          Text(verbatim: "_")
            .font(font)
            .foregroundStyle(color)
            .opacity(Self.isVisible(at: context.date, reduceMotion: reduceMotion) ? 1 : 0)
        }
      } else {
        Text(verbatim: "_")
          .font(font)
          .foregroundStyle(color)
      }
    }
    .accessibilityHidden(true)
  }
}

/// The wordmark: lowercase "tamok" in heavy Hanken Grotesk with a blinking mono underscore in aurora green
/// (design decision, 2026-11-28). Shown where the app says its name: the pairing screen and the inbox's title.
struct Wordmark: View {
  var size: CGFloat = 44

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 1) {
      Text(verbatim: "tamok")
        .font(.hanken(size: size, relativeTo: .largeTitle, weight: .heavy))
        .kerning(-0.045 * size)
        .foregroundStyle(Palette.ink)
      BlinkingCursor(font: .mono(size: size * 0.55, relativeTo: .largeTitle))
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Tamok")
    .accessibilityAddTraits(.isHeader)
    .accessibilityIdentifier("wordmark")
  }
}
