import AppKit
import SwiftUI

/// Blink policy for the workspace wordmark cursor (`TAM-263`): 1.1s steps(1) when active,
/// and completely steady with zero timer wakeups when Reduce Motion is enabled or the window is inactive/occluded.
enum WorkspaceCursorBlink {
  /// Matches the iOS wordmark's `blink 1.1s steps(1)` cadence: on for the first half of each period.
  nonisolated static let period: TimeInterval = 1.1

  static func shouldBlink(
    reduceMotion: Bool,
    controlActiveState: ControlActiveState,
    scenePhase: ScenePhase
  ) -> Bool {
    !reduceMotion && controlActiveState != .inactive && scenePhase == .active
  }

  nonisolated static func isVisible(at date: Date, shouldBlink: Bool) -> Bool {
    guard shouldBlink else { return true }
    let raw = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
    let phase = raw < 0 ? raw + period : raw
    return phase < period / 2
  }
}

/// Lowercase `tamok_` wordmark with an aurora-green mono underscore (`TAM-263`).
struct WorkspaceWordmark: View {
  var size: CGFloat = 19

  static let auroraColor = Color(nsColor: NSColor(name: nil) { appearance in
    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return isDark
      ? NSColor(srgbRed: 89 / 255, green: 227 / 255, blue: 167 / 255, alpha: 1)
      : NSColor(srgbRed: 27 / 255, green: 119 / 255, blue: 82 / 255, alpha: 1)
  })

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 1) {
      Text(verbatim: "tamok")
        .font(.system(size: size, weight: .heavy))
        .kerning(-0.045 * size)
        .foregroundStyle(.primary)
      WorkspaceBlinkingCursor(
        font: .system(size: size * 0.55, weight: .bold, design: .monospaced),
        color: Self.auroraColor
      )
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Tamok")
    .accessibilityAddTraits(.isHeader)
    .accessibilityIdentifier("workspace.wordmark")
  }
}

private struct WorkspaceBlinkingCursor: View {
  let font: Font
  let color: Color
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.controlActiveState) private var controlActiveState
  @Environment(\.scenePhase) private var scenePhase

  private var shouldBlink: Bool {
    WorkspaceCursorBlink.shouldBlink(
      reduceMotion: reduceMotion,
      controlActiveState: controlActiveState,
      scenePhase: scenePhase
    )
  }

  var body: some View {
    Group {
      if shouldBlink {
        TimelineView(.periodic(from: .now, by: WorkspaceCursorBlink.period / 2)) { context in
          underscore(visible: WorkspaceCursorBlink.isVisible(at: context.date, shouldBlink: true))
        }
      } else {
        // No TimelineView is mounted while occluded, inactive, or under Reduce Motion (zero wakeups).
        underscore(visible: true)
      }
    }
    .accessibilityHidden(true)
  }

  private func underscore(visible: Bool) -> some View {
    Text(verbatim: "_")
      .font(font)
      .foregroundStyle(color)
      .opacity(visible ? 1 : 0)
  }
}
