import SwiftUI
import TamokClient
import TamokProtocol

struct UsageStrip: View {
  let limits: UsageLimits?
  let now: Date
  var agentMarks: [AgentIdentity.Mark: CGImage] = [:]
  var onOpenDetails: (() -> Void)?
  @State private var showsDetails = false

  nonisolated static func worstLevel(limits: UsageLimits?, now: Date) -> LimitsFormat.Level {
    let windows = LimitsFormat.representatives(limits?.windows ?? [], now: now)
    if windows.contains(where: { LimitsFormat.level($0, now: now) == .critical }) {
      return .critical
    }
    if windows.contains(where: { LimitsFormat.level($0, now: now) == .warning }) {
      return .warning
    }
    return .normal
  }

  static func color(for level: LimitsFormat.Level) -> Color {
    switch level {
    case .normal: Palette.ink
    case .warning: Palette.needsYou
    case .critical: Palette.failed
    }
  }

  var body: some View {
    let windows = LimitsFormat.representatives(limits?.windows ?? [], now: now)
    Button {
      if let onOpenDetails {
        onOpenDetails()
      } else {
        showsDetails = true
      }
    } label: {
      stripRow(windows)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Usage limits")
    .accessibilityValue(accessibilitySummary(windows))
    .accessibilityHint("Shows all usage windows and reset times.")
    .accessibilityIdentifier("usage-strip")
    .sheet(isPresented: $showsDetails) {
      UsageDetailsSheet(limits: limits)
    }
  }

  private func stripRow(_ windows: [UsageWindow]) -> some View {
    HStack(spacing: 8) {
      stripContent(windows)
      Spacer(minLength: 0)
      Image(systemName: "chevron.right")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Palette.inkTertiary)
    }
    .font(.hanken(.caption, weight: .semibold))
    .foregroundStyle(Palette.ink)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
    .contentShape(Capsule())
    .controlGlass(Capsule(), rim: Palette.controlBorder, interactive: true)
  }

  @ViewBuilder
  private func stripContent(_ windows: [UsageWindow]) -> some View {
    if windows.isEmpty {
      Image(systemName: "gauge.with.dots.needle.67percent")
        .foregroundStyle(Self.color(for: Self.worstLevel(limits: limits, now: now)))
      Text("Usage unavailable")
    } else if windows.count > 2 {
      ScrollView(.horizontal) {
        HStack(spacing: 10) { readings(windows, singleLine: true) }
      }
      .scrollIndicators(.hidden)
    } else {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) { readings(windows) }.fixedSize()
        VStack(alignment: .leading, spacing: 4) { readings(windows) }
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func accessibilitySummary(_ windows: [UsageWindow]) -> String {
    guard !windows.isEmpty else { return "Unavailable" }
    return windows.map {
      LimitsFormat.title($0) + ", " + LimitsFormat.spoken($0, now: now)
    }.joined(separator: ". ")
  }

  private func readings(_ windows: [UsageWindow], singleLine: Bool = false) -> some View {
    ForEach(windows) { window in
      let percent = LimitsFormat.percent(window, now: now).replacingOccurrences(of: " %", with: "%")
      let stale = LimitsFormat.observationAge(window, now: now) != nil
      let mark = AgentIdentity(program: window.agent).mark
      let name = LimitsFormat.agentName(window.agent)
      let reset = window.resetsAt.flatMap { date -> String? in
        guard date > now else { return nil }
        if Calendar.current.isDate(date, inSameDayAs: now) {
          return date.formatted(date: .omitted, time: .shortened)
        }
        return Duration.seconds(date.timeIntervalSince(now)).formatted(
          .units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 2)
        )
      }
      let value = "\(stale ? "last " : "")\(percent)" + (reset.map { " ↻ \($0)" } ?? "")
      HStack(spacing: 4) {
        if mark != .other {
          AgentMarkImage(mark: mark, installed: agentMarks[mark], size: 15)
        }
        Text(verbatim: mark == .other ? "\(name) \(value)" : value)
          .lineLimit(singleLine ? 1 : nil)
          .fixedSize(horizontal: singleLine, vertical: !singleLine)
      }
      .foregroundStyle(Self.color(for: LimitsFormat.level(window, now: now)))
    }
  }
}

struct UsageDetailsSheet: View {
  let limits: UsageLimits?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        if let limits, !limits.windows.isEmpty {
          LimitDetails(limits: limits, ink: .solid).padding()
        } else {
          Text("No usage data from your machines yet.").padding()
        }
      }
      .navigationTitle("Usage limits")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
      }
    }
    .presentationDetents([.medium, .large])
  }
}
