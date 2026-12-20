import SwiftUI

/// The composer's live typing line (TAM-133): whether the draft appears in the Mac terminal as it is typed, and why
/// not when it waits or stopped. Shown only where live typing applies, as a small glass pill above the composer
/// capsule (TAM-161). Longer instructions wrap within the available width.
struct LiveTypingIndicator: View {
  let status: SessionDetailModel.LiveTypingStatus
  @ScaledMetric(relativeTo: .caption2) private var cornerRadius = 14.0

  var body: some View {
    HStack(spacing: 6) {
      Circle()
        .fill(color)
        .frame(width: 7, height: 7)
        .accessibilityHidden(true)
      Text(verbatim: title)
        .font(.hanken(.caption2, weight: .semibold))
        .foregroundStyle(Palette.inkSecondary)
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .controlGlass(ComposerShape(maxRadius: cornerRadius))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: Self.accessibilityLabel(status)))
    .accessibilityShowsLargeContentViewer { Text(verbatim: Self.accessibilityLabel(status)) }
    .accessibilityIdentifier("composer-live")
  }

  private var title: String {
    switch status {
    case .off, .live: "Live in the Mac terminal"
    case .partial: "Live · Send adds line breaks and emoji"
    case let .waiting(reason), let .stopped(reason): reason
    }
  }

  private var color: Color {
    switch status {
    case .off, .live, .partial: Palette.working
    case .waiting: Palette.needsYou
    case .stopped: Palette.inkTertiary
    }
  }

  static func accessibilityLabel(_ status: SessionDetailModel.LiveTypingStatus) -> String {
    switch status {
    case .off:
      "Live typing off."
    case .live:
      "Live typing on. Your draft appears in the Mac terminal as you type. Only Send submits it."
    case .partial:
      "Live typing on. The first part of your draft is in the Mac terminal. Send adds line breaks and emoji, "
        + "then submits it."
    case let .waiting(reason):
      "Live typing paused. " + reason
    case let .stopped(reason):
      reason
    }
  }
}
