import SwiftUI
import TamokClient
import TamokProtocol

/// All subagents remain reachable from the session menu, including hidden finished history.
struct SubagentsBrowser: View {
  let sessionId: String
  let store: HostStore
  let client: (any HostClient)?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(spacing: 6) {
          ForEach(SubagentList(store.sessions[sessionId]?.subagents ?? [], now: .now).all) { subagent in
            NavigationLink {
              SubagentTranscriptView(
                route: SubagentRoute(sessionId: sessionId, subagentId: subagent.id), store: store, client: client
              )
            } label: {
              SubagentRow(subagent: subagent)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("subagent-\(subagent.id)")
          }
        }
        .padding(16)
      }
      .background { SessionBackground() }
      .accessibilityIdentifier("subagents-browser")
      .navigationTitle("Subagents")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .tint(Palette.ink)
  }
}
