import SwiftUI
import TamokClient

struct LocalModelsLink: View {
  let host: HostLink

  var body: some View {
    if host.store.hostStatus?.localModelsVersion == 1 {
      NavigationLink {
        ScrollView {
          LocalModelsPanel(store: host.store, connection: host.connection)
            .padding()
        }
        .navigationTitle("Local models")
        .pageBackground()
      } label: {
        Label("Local models", systemImage: "cpu")
      }
      .accessibilityIdentifier("local-models-\(host.id)")
    }
  }
}
