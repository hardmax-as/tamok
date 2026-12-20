import SwiftUI

/// Under a message that waits in the agent's queue (TAM-184): where it is, and Send now when the agent can take it now.
struct QueuedLabel: View {
  var sendNow: (() -> Void)?

  var body: some View {
    HStack(spacing: 10) {
      Text("Queued · the agent reads it after its current step")
        .font(.hanken(.caption2, weight: .medium))
        .foregroundStyle(Palette.inkSecondary)
        .multilineTextAlignment(.trailing)
      if let sendNow {
        Button("Send now", action: sendNow)
          .font(.hanken(.caption, weight: .semibold))
          .buttonStyle(.bordered)
          .controlSize(.mini)
          .accessibilityHint("Stops what the agent is doing and sends this message.")
          .accessibilityIdentifier("transcript-send-now")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("transcript-queued")
  }
}

/// Above the composer in Terminal, where the queued bubble is out of sight (TAM-184).
struct QueuedSendNowBar: View {
  let count: Int
  let sendNow: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "tray.full")
        .foregroundStyle(Palette.inkSecondary)
        .accessibilityHidden(true)
      Text(count == 1 ? "1 message queued" : "\(count) messages queued")
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Send now", action: sendNow)
        .font(.hanken(.footnote, weight: .semibold))
        .accessibilityHint("Stops what the agent is doing and sends the queued messages.")
        .accessibilityIdentifier("composer-send-now")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .cardBackground(radius: 12)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("composer-queued")
  }
}
