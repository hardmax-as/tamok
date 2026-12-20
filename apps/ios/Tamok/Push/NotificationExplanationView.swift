import SwiftUI

/// Shown once after pairing, before the system's notification prompt: what a Tamok notification says,
/// and that it says nothing more.
struct NotificationExplanationView: View {
  let hostName: String
  let allow: () -> Void
  let notNow: () -> Void

  var body: some View {
    VStack(spacing: 24) {
      Spacer(minLength: 12)
      Image(systemName: "bell.badge.fill")
        .font(.system(size: 30, weight: .semibold))
        .foregroundStyle(Palette.onInk)
        .frame(width: 72, height: 72)
        .background(Palette.ink, in: .circle)
        .accessibilityHidden(true)
      VStack(spacing: 12) {
        Text("Get notified")
          .font(.display)
          .foregroundStyle(Palette.ink)
        Text("Tamok tells you when an agent needs you. The notification says only which agent and which Mac.")
          .font(.hanken(.body))
          .multilineTextAlignment(.center)
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("push-explanation-text")
      }
      sample
      Spacer(minLength: 12)
      VStack(spacing: 12) {
        Button(action: allow) {
          Text("Allow notifications")
        }
        .buttonStyle(.pill)
        .accessibilityIdentifier("push-explanation-allow")
        Button(action: notNow) {
          Text("Not now")
            .font(.hanken(.body, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("push-explanation-not-now")
      }
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 20)
    .pageBackground()
    // A container, so the children keep their own identifiers.
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("push-explanation")
    .interactiveDismissDisabled()
  }

  /// What a notification looks like: the agent and the Mac, never a repo, prompt or code.
  private var sample: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: "terminal.fill")
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(Palette.onInk)
        .frame(width: 38, height: 38)
        .background(Palette.ink, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text("Claude needs you")
            .font(.hanken(.subheadline, weight: .bold))
            .foregroundStyle(Palette.ink)
          Spacer()
          Text("now")
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
        }
        Text(verbatim: "on \(hostName)")
          .font(.hanken(.subheadline))
          .foregroundStyle(Palette.ink)
      }
    }
    .padding(14)
    .cardBackground(radius: 22, border: Palette.hairline)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Example notification: Claude needs you, on \(hostName)")
  }
}

#Preview {
  NotificationExplanationView(hostName: "example-mac", allow: {}, notNow: {})
}
