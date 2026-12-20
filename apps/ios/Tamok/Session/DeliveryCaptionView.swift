import SwiftUI
import TamokProtocol

/// Delivery caption below a user bubble (`Sending…`, `Delivered`, `Check receipt`, `Retry`, and
/// one-tap `Dismiss` for unresolved outbox items).
struct DeliveryCaptionView: View {
  let entryID: String
  let delivery: OutgoingMessage.State
  let outgoing: OutgoingMessage?
  let alignment: TextAlignment
  let retry: (String) -> Void
  let dismiss: ((String) -> Void)?

  var body: some View {
    Group {
      switch delivery {
      case .sending:
        Text("Sending…").accessibilityIdentifier("delivery-sending")
      case .delivered:
        Text("Delivered").accessibilityIdentifier("delivery-delivered")
      case .unconfirmed where outgoing?.canCheckReceipt == true:
        // Looking up the original receipt never resends the message.
        dismissibleRow {
          Button { retry(entryID) } label: { captionText("Unknown, check the session · Check receipt") }
            .accessibilityIdentifier("delivery-check-receipt")
        }
      case .unconfirmed:
        dismissibleRow {
          Text("Unknown, check the session")
            .accessibilityIdentifier("delivery-unconfirmed")
        }
      case .needsAttention where outgoing?.receiptRefusal != nil:
        dismissibleRow {
          Text("Not sent · Review the prompt")
        }
      case .needsAttention:
        dismissibleRow {
          Text("Needs attention · Review the prompt")
        }
      case .failed:
        dismissibleRow {
          Button { retry(entryID) } label: { captionText("Not sent · Retry") }
            .accessibilityIdentifier("delivery-retry")
        }
      }
      if let reason = outgoing?.receiptRefusal {
        Text(verbatim: reason)
      }
    }
    .font(.hanken(.caption, weight: .medium))
    .foregroundStyle(Palette.inkSecondary)
    .multilineTextAlignment(alignment)
  }

  @ViewBuilder
  private func dismissibleRow(@ViewBuilder primary: () -> some View) -> some View {
    if let dismiss {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 6) {
          primary()
          Text("·").accessibilityHidden(true)
          dismissButton(action: dismiss)
        }
        VStack(alignment: alignment == .trailing ? .trailing : .leading, spacing: 4) {
          primary()
          dismissButton(action: dismiss)
        }
      }
    } else {
      primary()
    }
  }

  private func dismissButton(action: @escaping (String) -> Void) -> some View {
    Button { action(entryID) } label: { captionText("Dismiss") }
      .accessibilityLabel("Dismiss message")
      .accessibilityIdentifier("delivery-dismiss")
  }

  /// A button's own style centres a wrapped label, so the label carries the caption's alignment itself.
  private func captionText(_ text: LocalizedStringKey) -> some View {
    Text(text).multilineTextAlignment(alignment)
  }
}
