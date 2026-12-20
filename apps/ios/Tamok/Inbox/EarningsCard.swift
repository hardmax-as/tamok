import SwiftUI
import TamokClient
import TamokProtocol

/// The Earnings page of the Today card (docs/BRIEF.md): money earned today with øre, ticking every second
/// while agents work, a pulsing "+N kr/t" line in the agent's mono voice, this week and this month below, and a
/// red dot when the host cannot reach Njunis. The Today card shows this page only once the host has sent an
/// earnings frame.
struct EarningsCard: View {
  let earnings: Earnings
  let receivedAt: Date
  let ink: GlassCardInk
  var paused = false
  @State private var ticker = TickerState()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.scenePhase) private var scenePhase

  private var shouldTick: Bool {
    !paused && scenePhase == .active && earnings.daemonReachable && earnings.currentHourlyRate > 0
  }

  var body: some View {
    Group {
      if shouldTick {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          if let reading = ticker.reading(earnings, receivedAt: receivedAt, at: context.date) {
            content(reading)
          }
        }
      } else if let reading = ticker.reading(earnings, receivedAt: receivedAt, at: Date()) {
        content(reading)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("earnings-card")
  }

  private func content(_ reading: EarningsTicker.Reading) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      header(reading)
      Text(EarningsFormat.amount(reading.today, currency: reading.currency, fractionDigits: 2))
        .font(.hanken(size: 40, relativeTo: .largeTitle, weight: .heavy))
        .kerning(-1.2)
        .foregroundStyle(ink.primary)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .accessibilityLabel("Today")
        .accessibilityValue(EarningsFormat.spoken(reading.today, currency: reading.currency, fractionDigits: 2))
        .accessibilityIdentifier("earnings-today")
      let layout = dynamicTypeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        : AnyLayout(HStackLayout(alignment: .top, spacing: 26))
      layout {
        stat(
          "This week",
          earnings.unavailablePeriods?.contains(.week) == true ? nil : reading.week,
          currency: reading.currency,
          id: "earnings-week"
        )
        stat(
          "This month",
          earnings.unavailablePeriods?.contains(.month) == true ? nil : reading.month,
          currency: reading.currency,
          id: "earnings-month"
        )
      }
    }
  }

  private func header(_ reading: EarningsTicker.Reading) -> some View {
    HStack(alignment: .center, spacing: 6) {
      Text("Today")
        .font(.hanken(.subheadline, weight: .semibold))
        .foregroundStyle(ink.secondary)
        .accessibilityHidden(true)
      if !reading.daemonReachable {
        Circle()
          .fill(ink.alert)
          .frame(width: 8, height: 8)
          .accessibilityElement()
          .accessibilityLabel("Njunis is not responding")
          .accessibilityIdentifier("earnings-offline-dot")
      }
      Spacer(minLength: 8)
      if reading.isTicking {
        RateChip(rate: reading.hourlyRate, currency: reading.currency, pulses: !reduceMotion, ink: ink)
      }
    }
  }

  private func stat(_ title: String, _ value: Double?, currency: String, id: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.hanken(.caption, weight: .medium))
        .foregroundStyle(ink.secondary)
      Text(value.map { EarningsFormat.amount($0, currency: currency) } ?? "—")
        .font(.hanken(.headline, weight: .bold))
        .foregroundStyle(ink.primary)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(value.map { EarningsFormat.spoken($0, currency: currency) } ?? "Unavailable")
    .accessibilityIdentifier(id)
  }
}

/// "+2 200 kr/t" in mono with an aurora-green dot that pulses while money comes in (still with Reduce Motion).
private struct RateChip: View {
  let rate: Double
  let currency: String
  let pulses: Bool
  let ink: GlassCardInk

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "circle.fill")
        .font(.system(size: 7))
        .foregroundStyle(Palette.edgeWorking)
        .symbolEffect(.pulse, options: .repeating, isActive: pulses)
      Text(EarningsFormat.rate(rate, currency: currency))
        .font(.mono(.title3, weight: .semibold))
        .foregroundStyle(ink.accent)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Earning now")
    .accessibilityValue(EarningsFormat.spoken(rate, currency: currency) + " per hour")
    .accessibilityIdentifier("earnings-rate")
  }
}

/// Holds the ticker across redraws. Deliberately not observable: the per-second redraw comes from the
/// `TimelineView`, and advancing the monotonic floor while drawing must not invalidate the view again.
@MainActor
final class TickerState {
  private var ticker = EarningsTicker()
  private var applied: (Earnings, Date)?

  func reading(_ earnings: Earnings, receivedAt: Date, at now: Date) -> EarningsTicker.Reading? {
    if applied?.0 != earnings || applied?.1 != receivedAt {
      ticker.update(earnings, receivedAt: receivedAt)
      applied = (earnings, receivedAt)
    }
    return ticker.reading(at: now)
  }
}
