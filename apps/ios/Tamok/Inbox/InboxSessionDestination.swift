import SwiftUI
import TamokClient

struct InboxSessionDestination: View {
  let key: String
  var onSessionClosed: ((String) -> Void)?
  @Environment(AppModel.self) private var model

  var body: some View {
    // A push routed into another session replaces the path (back goes to the inbox, TAM-41); the key
    // gives the new session its own detail state instead of the previous session's.
    if let target = model.resolve(key) {
      SessionDetailView(
        sessionId: target.sessionId,
        store: target.host.store,
        client: target.host.client,
        pinKey: key,
        onSessionClosed: onSessionClosed
      )
      .environment(target.host.store)
      .environment(\.hostClient, target.host.client)
      .id(key)
    } else {
      EmptyStateView(
        title: "Session ended", symbol: "xmark.circle", message: "That machine is no longer paired."
      )
      .accessibilityIdentifier("session-gone")
    }
  }
}
