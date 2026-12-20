import SwiftUI

/// The Today card's default page: agent time today, sessions active today, how often agents needed you and how
/// fast you answered (`TodaySummary`). Unknown figures read "—".
struct TodayView: View {
  let summary: TodaySummary
  let ink: GlassCardInk
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(summary.lowerBound ? "Agent-hours · at least" : "Agent-hours")
        .font(.hanken(.subheadline, weight: .semibold))
        .foregroundStyle(ink.secondary)
        .accessibilityHidden(true)
      Text(verbatim: TodayFormat.duration(summary.agentHours))
        .font(.hanken(size: 40, relativeTo: .largeTitle, weight: .heavy))
        .kerning(-1.2)
        .foregroundStyle(ink.primary)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .accessibilityLabel(summary.lowerBound ? "Agent-hours, at least" : "Agent-hours")
        .accessibilityValue(TodayFormat.spokenDuration(summary.agentHours))
        .accessibilityIdentifier("today-agent-time")
      if let count = summary.agentCount {
        let scope = summary.lowerBound ? "identified " : ""
        Text("across \(count) \(scope)\(count == 1 ? "agent" : "agents")")
          .font(.mono(.footnote, weight: .medium))
          .foregroundStyle(ink.accent)
      }
      Text("Active · \(TodayFormat.duration(summary.agentTime)) with agents working")
        .font(.hanken(.subheadline, weight: .semibold))
        .foregroundStyle(ink.primary)
        .accessibilityLabel("Active")
        .accessibilityValue(TodayFormat.spokenDuration(summary.agentTime))
        .accessibilityIdentifier("today-active")
      let layout = dynamicTypeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        : AnyLayout(HStackLayout(alignment: .top, spacing: 22))
      layout {
        stat("Sessions", TodayFormat.count(summary.sessionsActive), spoken: nil, id: "today-sessions")
        stat(
          "Needed you",
          TodayFormat.times(summary.neededYou),
          spoken: summary.neededYou.flatMap { $0 > 0 ? "\($0) times" : nil },
          id: "today-needed-you"
        )
        stat(
          "Median answer",
          summary.medianAnswerLabel,
          spoken: summary.spokenMedianAnswer,
          id: "today-median-answer"
        )
      }
      .padding(.top, 2)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("today-view")
  }

  private func stat(_ title: String, _ value: String, spoken: String?, id: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.hanken(.caption, weight: .medium))
        .foregroundStyle(ink.secondary)
      Text(verbatim: value)
        .font(.hanken(.headline, weight: .bold))
        .foregroundStyle(ink.primary)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(value == TodayFormat.missing ? "unknown" : spoken ?? value)
    .accessibilityIdentifier(id)
  }
}
