import SwiftUI

/// Bottom sidebar section listing paired and fixture remote Macs.
struct WorkspaceSidebarHostsView: View {
  let workspace: Workspace
  let hasBundledHost: Bool
  let onAddHost: () -> Void
  let onOpenModels: (WorkspaceHost) -> Void
  let onStartManagedShell: (WorkspaceHost) -> Void

  var body: some View {
    let paired = workspace.hosts.filter { $0.endpoint != nil }
    let fixtures = workspace.hosts.filter { $0.endpoint == nil }
    let hasBody = !paired.isEmpty || !fixtures.isEmpty || workspace.storageMessage != nil
      || (workspace.local != nil && !hasBundledHost && workspace.local?.phoneUnavailable == true)
    VStack(alignment: .leading, spacing: 6) {
      if let message = workspace.storageMessage {
        Text(message).font(.caption).foregroundStyle(.red)
      }
      if workspace.local != nil, !hasBundledHost, workspace.local?.phoneUnavailable == true {
        Text(
          "Phone access unavailable. Start tamok-host with scripts/install-host from the checkout, then refresh."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        Text("Remote Macs").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        Button("Add Remote Mac…", systemImage: "plus", action: onAddHost)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .help("Add Remote Mac…")
          .accessibilityIdentifier("workspace.addHost")
      }
      if !paired.isEmpty {
        hostRows("Paired Hosts", hosts: paired)
      }
      if !fixtures.isEmpty {
        hostRows("Fixture Hosts", hosts: fixtures)
      }
    }
    .font(.callout)
    .padding(.horizontal, 12)
    .padding(.vertical, hasBody ? 10 : 7)
  }

  @ViewBuilder
  private func hostRows(_ title: String, hosts: [WorkspaceHost]) -> some View {
    Text(title).font(.headline)
    ForEach(hosts) { host in
      HStack {
        VStack(alignment: .leading) {
          Label(host.identity.name, systemImage: "desktopcomputer")
          if host.endpoint != nil {
            Text(host.remembered ? "Remembered" : "Temporary")
          }
          Text(host.status).foregroundStyle(.secondary)
          if host.store.hostStatus?.localModelsVersion == 1 {
            Button("Local models", systemImage: "cpu") { onOpenModels(host) }
              .accessibilityLabel("Local models on \(host.identity.name)")
          }
          if host.canStartManagedShell {
            Button("New Managed Shell", systemImage: "terminal") { onStartManagedShell(host) }
              .accessibilityIdentifier("workspace.newShell")
          }
        }
        Spacer()
        if host.endpoint != nil {
          Button {
            Task { await workspace.forget(host) }
          } label: {
            Image(systemName: "trash")
          }
          .buttonStyle(.borderless)
          .help("Forget host on this Mac")
          .accessibilityLabel("Forget \(host.identity.name)")
          .disabled(host.transitioning)
        }
        Button {
          Task { await host.setConnected(!host.enabled) }
        } label: {
          Image(systemName: host.enabled ? "pause.circle" : "arrow.clockwise.circle")
        }
        .buttonStyle(.borderless)
        .disabled(host.transitioning || !host.canConnect)
        .help(connectionAction(host))
        .accessibilityLabel(connectionAction(host))
      }
      .task(id: host.shellProbes) { await host.refreshManagedShell() }
    }
  }

  private func connectionAction(_ host: WorkspaceHost) -> String {
    "\(host.enabled ? "Disconnect" : "Reconnect") \(host.identity.name)\(host.endpoint == nil ? " fixture" : "")"
  }
}
