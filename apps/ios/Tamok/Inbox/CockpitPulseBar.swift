import SwiftUI
import TamokClient
import TamokProtocol

/// Unified compact cockpit pulse bar combining plan usage quotas (left) and Today / Njunis summary (right)
/// on a single liquid-glass row, expanding the full Today / Earnings pager directly underneath when tapped.
struct CockpitPulseBar: View {
  let limits: UsageLimits?
  let hosts: [HostLink]
  let active: Bool
  var paused = false
  let openUsageDetails: () -> Void
  @AppStorage(InboxStorageKey.todayCardExpanded) private var expanded = false
  @State private var ticker = TickerState()

  var body: some View {
    let marks = hosts.reduce(into: [AgentIdentity.Mark: CGImage]()) { result, host in
      for (mark, image) in host.store.agentMarks where result[mark] == nil {
        result[mark] = image
      }
    }
    VStack(alignment: .leading, spacing: 8) {
      PeriodicRefresh(interval: 30, active: active) { date in
        pulseRow(at: date, agentMarks: marks)
      }
      if expanded {
        InboxTodayCard(hosts: hosts, paused: paused, showsDisclosureHeader: false) {
          withAnimation(.snappy(duration: 0.2)) { expanded = false }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
  }

  private func pulseRow(at now: Date, agentMarks: [AgentIdentity.Mark: CGImage]) -> some View {
    let windows = LimitsFormat.representatives(limits?.windows ?? [], now: now)
    let summary = TodaySummary.combined(hosts.map { host in
      TodayMachine(
        id: host.id, name: host.name, stats: host.store.todayStats, receivedAt: host.store.todayStatsReceivedAt
      ).summary(at: now)
    })
    let earningHost = hosts.first { $0.store.earningsReceivedAt != nil }
    let reading = earningHost?.store.earnings.flatMap { earnings in
      earningHost?.store.earningsReceivedAt.flatMap { ticker.reading(earnings, receivedAt: $0, at: now) }
    }
    return HStack(spacing: 0) {
      usageSegment(windows: windows, now: now, agentMarks: agentMarks)
      Rectangle()
        .fill(Palette.hairline)
        .frame(width: 1, height: 14)
        .accessibilityHidden(true)
      todaySegment(summary: summary, earnings: reading)
    }
    .frame(maxWidth: .infinity, minHeight: 42)
    .controlGlass(Capsule(), rim: Palette.controlBorder)
  }

  private func usageSegment(
    windows: [UsageWindow],
    now: Date,
    agentMarks: [AgentIdentity.Mark: CGImage]
  ) -> some View {
    Button(action: openUsageDetails) {
      HStack(spacing: 8) {
        if windows.isEmpty {
          Image(systemName: "gauge.with.dots.needle.67percent")
            .font(.caption)
            .foregroundStyle(Palette.inkSecondary)
          Text("Usage")
            .font(.hanken(.caption, weight: .semibold))
            .foregroundStyle(Palette.inkSecondary)
        } else {
          ForEach(windows.prefix(3)) { window in
            let percent = LimitsFormat.percent(window, now: now).replacingOccurrences(of: " %", with: "%")
            let mark = AgentIdentity(program: window.agent).mark
            HStack(spacing: 3) {
              if mark != .other {
                AgentMarkImage(mark: mark, installed: agentMarks[mark], size: 14)
              }
              Text(verbatim: mark == .other ? "\(LimitsFormat.agentName(window.agent)) \(percent)" : percent)
                .font(.hanken(.caption, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
            }
            .foregroundStyle(UsageStrip.color(for: LimitsFormat.level(window, now: now)))
          }
        }
      }
      .padding(.leading, 12)
      .padding(.trailing, 10)
      .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Usage limits")
    .accessibilityValue(usageAccessibilitySummary(windows, now: now))
    .accessibilityHint("Shows all usage windows and reset times.")
    .accessibilityIdentifier("usage-strip")
  }

  private func todaySegment(summary: TodaySummary, earnings: EarningsTicker.Reading?) -> some View {
    let label = Self.compactTodayLabel(summary: summary, earnings: earnings)
    return Button {
      withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
    } label: {
      HStack(spacing: 5) {
        Text(verbatim: label)
          .font(.hanken(.caption, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
        Image(systemName: expanded ? "chevron.up" : "chevron.down")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(expanded ? Palette.ink : Palette.inkSecondary)
      }
      .padding(.leading, 10)
      .padding(.trailing, 12)
      .frame(minHeight: 42, alignment: .trailing)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Today")
    .accessibilityValue(expanded ? "Expanded" : "Collapsed. " + [
      TodayFormat.spokenDuration(summary.agentTime) + " agent time",
      earnings.map { EarningsFormat.spoken($0.today, currency: $0.currency, fractionDigits: 0) } ?? "",
    ].filter { !$0.isEmpty }.joined(separator: ". "))
    .accessibilityIdentifier("today-disclosure")
  }

  private func usageAccessibilitySummary(_ windows: [UsageWindow], now: Date) -> String {
    guard !windows.isEmpty else { return "Unavailable" }
    return windows.map {
      LimitsFormat.title($0) + ", " + LimitsFormat.spoken($0, now: now)
    }.joined(separator: ". ")
  }

  nonisolated static func compactTodayLabel(summary: TodaySummary, earnings: EarningsTicker.Reading?) -> String {
    let time = TodayFormat.duration(summary.agentTime)
      .replacingOccurrences(of: " h ", with: "h ")
      .replacingOccurrences(of: " min", with: "m")
    let amount = earnings.map { EarningsFormat.amount($0.today, currency: $0.currency, fractionDigits: 0) }
    let parts = [time == "—" ? nil : time, amount].compactMap(\.self)
    return parts.isEmpty ? "Today" : parts.joined(separator: " · ")
  }
}
