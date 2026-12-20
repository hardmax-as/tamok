import SwiftUI
import TamokProtocol

struct LimitDetails: View {
  let limits: UsageLimits
  let ink: GlassCardInk

  var body: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      rows(now: context.date)
    }
  }

  private func rows(now: Date) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(limits.windows) { window in
        VStack(alignment: .leading, spacing: 3) {
          HStack {
            Text(verbatim: [LimitsFormat.title(window), LimitsFormat.detail(window)].compactMap(\.self)
              .joined(separator: " · "))
            Spacer()
            Text(verbatim: LimitsFormat.percent(window, now: now)).monospacedDigit()
          }
          .font(.hanken(.subheadline, weight: .semibold))
          if let age = LimitsFormat.observationAge(window, now: now) {
            Text(verbatim: age).font(.hanken(.caption)).foregroundStyle(ink.secondary)
          }
          Text(window.resetsAt.map { reset in
            (reset <= now ? "Reset " : "Resets ") + reset.formatted(date: .abbreviated, time: .shortened)
          } ?? "Reset unknown")
            .font(.hanken(.caption))
            .foregroundStyle(ink.secondary)
          if let samples = window.history, let first = samples.first, let last = samples.last, last.at > first.at {
            Canvas { context, size in
              var path = Path()
              for (index, sample) in samples.enumerated() {
                let point = CGPoint(
                  x: size.width * sample.at.timeIntervalSince(first.at) / last.at.timeIntervalSince(first.at),
                  y: size.height * (1 - sample.percent / 100)
                )
                if index == 0 {
                  path.move(to: point)
                } else {
                  path.addLine(to: point)
                }
              }
              context.stroke(path, with: .color(ink.accent), lineWidth: 2)
            }
            .frame(height: 18)
            .accessibilityLabel("Today’s usage from \(Int(first.percent)) to \(Int(last.percent)) percent")
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("limit-\(window.id)")
      }
    }
  }
}
