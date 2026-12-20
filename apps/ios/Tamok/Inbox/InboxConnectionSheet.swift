import SwiftUI

/// Presented by the inbox's stable navigation stack, independently of the scrolling connection pills.
struct InboxConnectionSheet: View {
  let hosts: [HostLink]
  let isDemo: Bool
  let refreshAll: () -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 10) {
          ForEach(hosts) { host in
            VStack(alignment: .leading, spacing: 8) {
              ConnectionBanner(
                state: host.store.connection,
                hostName: host.name,
                isDemo: isDemo,
                hostStatus: host.store.hostStatus,
                latency: host.store.latency, quality: host.store.linkQuality,
                identifier: "connection-banner-\(host.id)"
              ) {
                let client = host.client
                Task { await client.refresh() }
              }
              LocalModelsLink(host: host)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .accessibilityLabel("Local models on \(host.name)")
            }
          }
        }
        .padding(16)
      }
      .pageBackground()
      .navigationTitle("Machines")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .fontWeight(.semibold)
            .accessibilityIdentifier("connection-sheet-done")
        }
        ToolbarItem(placement: .topBarLeading) {
          Button("Retry all", action: refreshAll)
            .accessibilityIdentifier("connection-retry-all")
        }
      }
    }
    .font(.hanken(.body))
    .tint(Palette.ink)
    .presentationDetents([.medium, .large])
  }
}
