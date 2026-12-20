import SwiftUI
import TamokClient
import TamokProtocol

/// One subagent's conversation, read-only (TAM-47): status and type at the top, the transcript in the same
/// chat rows as a session, no composer. Session text is shown verbatim.
struct SubagentTranscriptView: View {
  @State private var model: SubagentTranscriptModel

  init(route: SubagentRoute, store: HostStore, client: (any HostClient)?) {
    _model = State(initialValue: SubagentTranscriptModel(
      sessionId: route.sessionId, subagentId: route.subagentId, store: store, client: client
    ))
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Palette.hairline.frame(height: 1)
      content
        .frame(maxHeight: .infinity)
    }
    .background { SessionBackground() }
    .navigationTitle(model.subagent?.title ?? "Subagent")
    .navigationBarTitleDisplayMode(.inline)
    .task { await model.keepFresh() }
  }

  private var header: some View {
    HStack(spacing: 6) {
      if let subagent = model.subagent {
        Image(systemName: SubagentStyle.symbol(subagent.status))
        Text(SubagentStyle.label(subagent.status))
          .accessibilityIdentifier("subagent-status")
        if let type = subagent.agentType {
          Text(verbatim: "· \(type)")
            .foregroundStyle(Palette.inkSecondary)
        }
      } else {
        Text("No longer listed")
          .foregroundStyle(Palette.inkSecondary)
      }
      Spacer(minLength: 8)
      Label("Read-only", systemImage: "eye")
        .font(.hanken(.caption, weight: .semibold))
        .foregroundStyle(Palette.inkSecondary)
        .accessibilityIdentifier("subagent-read-only")
    }
    .font(.hanken(.footnote, weight: .semibold))
    .foregroundStyle(SubagentStyle.color(model.subagent?.status ?? .unknown))
    .padding(.horizontal, 16)
    .padding(.top, 4)
    .padding(.bottom, 10)
  }

  @ViewBuilder private var content: some View {
    if let error = model.errorMessage, model.entries.isEmpty {
      EmptyStateView(title: "Can't show this subagent", symbol: "exclamationmark.triangle", message: error)
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("subagent-error")
    } else if model.isLoading {
      ProgressView {
        Text("Loading the subagent's transcript…")
          .font(.hanken(.callout))
          .foregroundStyle(Palette.inkSecondary)
      }
      .frame(maxHeight: .infinity)
      .accessibilityIdentifier("subagent-loading")
    } else {
      ChatView(entries: model.entries, hasTranscript: true, live: nil, reply: nil, follow: $model.follow)
        .accessibilityIdentifier("subagent-transcript")
    }
  }
}
