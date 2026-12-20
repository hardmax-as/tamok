import SwiftUI
import TamokClient
import TamokProtocol

struct WorkspaceLocalModels: View {
  let host: WorkspaceHost
  var workspace: Workspace?
  @Environment(\.dismiss) private var dismiss
  @State private var launchError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Local models").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      Text(verbatim: host.identity.name).foregroundStyle(.secondary)
      if let launchError {
        Text(verbatim: launchError)
          .font(.caption)
          .foregroundStyle(.red)
      }
      Divider()
      ScrollView {
        if let connection = host.connection {
          LocalModelsPanel(store: host.store, connection: connection, onLaunch: launchAction)
        }
      }
    }
    .padding()
    .frame(width: 440, height: 360)
  }

  private var launchAction: ((LocalModelServer.Provider, LocalModelServer.Model) -> Void)? {
    guard let workspace, let local = workspace.local, local.canStart,
          let folder = workspace.existingFolder
    else { return nil }
    return { provider, model in
      guard let script = LocalModelLauncher.defaultLaunchScript(
        provider: provider,
        model: model.name,
        directories: local.agentDirectories
      ) else {
        launchError = "Install ollama, claude, aider, or opencode to run \(model.name) in a terminal."
        return
      }
      guard let session = local.start(in: folder, script: script) else {
        launchError = local.backendMessage ?? local.message ?? "Could not start terminal."
        return
      }
      workspace.openLocalTab(session)
      dismiss()
    }
  }
}

/// Workspace ships this helper in its own bundle. Reading this Mac needs no phone pairing or running host job.
struct BundledLocalModels: View {
  let helper: URL
  @Environment(\.scenePhase) private var phase
  @State private var servers: [LocalModelServer]?
  @State private var failed = false

  var body: some View {
    ScrollView {
      if failed {
        Text("Could not refresh local models.")
      } else if let servers {
        LocalModelInventory(servers: servers)
      } else {
        ProgressView("Checking local model servers…")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: 220, alignment: .topLeading)
    .task(id: phase) {
      guard phase == .active else { return }
      while !Task.isCancelled {
        let result = await Self.read(helper)
        guard !Task.isCancelled else { return }
        servers = result
        failed = result == nil
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
      }
    }
  }

  @concurrent private static func read(_ helper: URL) async -> [LocalModelServer]? {
    guard let data = LocalCommand.read(helper.path, ["local-models"], timeout: .seconds(6)) else { return nil }
    return try? WireCoding.decoder().decode([LocalModelServer].self, from: data)
  }
}
