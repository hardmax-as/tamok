import SwiftUI
import TamokClient

struct TodayDisclosure: View {
  let summary: TodaySummary
  let earnings: EarningsTicker.Reading?
  @Binding var expanded: Bool
  let ink: GlassCardInk

  var body: some View {
    let amount = earnings.map { EarningsFormat.amount($0.today, currency: $0.currency, fractionDigits: 0) }
    let parts = ["\(TodayFormat.duration(summary.agentTime)) agent time"] + [amount].compactMap(\.self)
    Button { expanded.toggle() } label: {
      HStack(spacing: 8) {
        Text(verbatim: expanded ? "Today" : parts.joined(separator: " · "))
          .font(.hanken(.subheadline, weight: .semibold))
          .multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        Image(systemName: expanded ? "chevron.up" : "chevron.down")
          .font(.caption.weight(.semibold))
      }
      .foregroundStyle(ink.primary)
      .padding(.horizontal, 16)
      .frame(minHeight: 44)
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
}

struct NjunisInvitation: View {
  let seconds: TimeInterval?
  let now: Date
  let ink: GlassCardInk
  @AppStorage("njunisInvitationLastShown") private var lastShown = 0.0
  @AppStorage("njunisInvitationHidden") private var hidden = false
  @State private var presented = false

  static func eligible(seconds: TimeInterval?, lastShown: Double, hidden: Bool, now: Date) -> Bool {
    !hidden && (seconds ?? 0) >= 3600 &&
      (lastShown == 0 || now.timeIntervalSince1970 - lastShown >= 7 * 86400)
  }

  var body: some View {
    if Self.eligible(seconds: seconds, lastShown: presented ? 0 : lastShown, hidden: hidden, now: now) {
      VStack(alignment: .leading, spacing: 8) {
        Text("\(TodayFormat.duration(seconds)) of agent work today. Njunis can turn it into invoiceable hours.")
          .font(.hanken(.subheadline))
        HStack {
          Button("Dismiss") {
            presented = false
            lastShown = now.timeIntervalSince1970
          }
          Spacer()
          Button("Don’t show again") { hidden = true }
        }
        .font(.hanken(.caption, weight: .semibold))
      }
      .foregroundStyle(ink.primary)
      .padding(12)
      .background(ink.primary.opacity(0.08), in: .rect(cornerRadius: 12))
      .padding([.horizontal, .bottom], 12)
      .onScrollVisibilityChange(threshold: 0.1) { visible in
        if visible, !presented {
          presented = true
          lastShown = now.timeIntervalSince1970
        } else if !visible {
          presented = false
        }
      }
    }
  }
}
