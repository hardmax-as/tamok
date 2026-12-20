import SwiftUI
import TamokClient

/// The chat before it has messages to show (TAM-179): still loading, loaded with nothing yet, or not loadable,
/// with Retry. A session without an agent transcript says so instead.
struct TranscriptEmptyState: View {
  let hasTranscript: Bool
  let state: TranscriptBook.State
  let retry: () -> Void

  var body: some View {
    if !hasTranscript {
      EmptyStateView(
        title: "No transcript",
        symbol: "text.bubble",
        message: "This session has no agent transcript. Switch to Terminal to see its screen."
      )
      .accessibilityIdentifier("transcript-empty")
    } else {
      switch state {
      case .loading:
        EmptyStateView(
          title: "Loading transcript…",
          symbol: "text.bubble",
          message: "Waiting for the host to send the conversation."
        )
        .accessibilityIdentifier("transcript-empty")
      case .loaded:
        EmptyStateView(
          title: "No messages yet",
          symbol: "text.bubble",
          message: "The conversation has no messages to show yet."
        )
        .accessibilityIdentifier("transcript-no-messages")
      case .partial:
        TranscriptProblemBanner(state: state, retry: retry)
      case let .unavailable(message):
        EmptyStateView(title: "Couldn't load the conversation", symbol: "exclamationmark.bubble", message: message) {
          Button("Retry", action: retry)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("transcript-retry")
        }
        .accessibilityIdentifier("transcript-error")
      }
    }
  }
}

/// Above messages already shown, when the host says the conversation cannot be brought up to date (TAM-179).
struct TranscriptProblemBanner: View {
  let state: TranscriptBook.State
  let retry: () -> Void

  private var problem: String? {
    switch state {
    case .partial: "Some messages could not be loaded."
    case let .unavailable(message): message
    case .loading, .loaded: nil
    }
  }

  var body: some View {
    if let message = problem {
      HStack(spacing: 10) {
        Image(systemName: "exclamationmark.triangle")
          .foregroundStyle(Palette.ink)
          .accessibilityHidden(true)
        Text(verbatim: message)
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.ink)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button("Retry", action: retry)
          .font(.hanken(.footnote, weight: .semibold))
          .accessibilityIdentifier("transcript-retry")
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .background(Palette.card, in: .rect(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.hairline, lineWidth: 1))
      .padding(.horizontal, 16)
      .padding(.top, 8)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("transcript-problem")
    }
  }
}

/// "Load earlier messages" at the top of the chat (TAM-179): a page of older entries per tap, a spinner while it
/// loads, and the reason when it could not. Hidden once there is nothing earlier.
struct LoadEarlierRow: View {
  let state: TranscriptBook.Earlier
  let load: () -> Void

  var body: some View {
    VStack(spacing: 6) {
      if state == .loading {
        ProgressView()
          .accessibilityLabel("Loading earlier messages")
          .accessibilityIdentifier("transcript-loading-earlier")
      } else {
        Button("Load earlier messages", action: load)
          .font(.hanken(.footnote, weight: .semibold))
          .buttonStyle(.bordered)
          .accessibilityIdentifier("transcript-load-earlier")
      }
      if case let .failed(message) = state {
        Text(verbatim: message)
          .font(.hanken(.caption))
          .foregroundStyle(Palette.inkSecondary)
          .multilineTextAlignment(.center)
          .accessibilityIdentifier("transcript-earlier-error")
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 4)
  }
}
