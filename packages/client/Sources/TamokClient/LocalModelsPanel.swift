import SwiftUI
import TamokProtocol

/// Both clients attach this view only while the selected machine's panel is open.
public struct LocalModelsPanel: View {
  let store: HostStore
  let connection: HostConnection
  let onLaunch: ((LocalModelServer.Provider, LocalModelServer.Model) -> Void)?
  @Environment(\.scenePhase) private var phase
  @State private var failed = false

  public init(
    store: HostStore,
    connection: HostConnection,
    onLaunch: ((LocalModelServer.Provider, LocalModelServer.Model) -> Void)? = nil
  ) {
    self.store = store
    self.connection = connection
    self.onLaunch = onLaunch
  }

  public var body: some View {
    let supported = store.hostStatus?.localModelsVersion == 1
    let visible = store.connection.isLive && supported && phase == .active
    VStack(alignment: .leading, spacing: 12) {
      if !store.connection.isLive {
        Text("Connect to this Mac to see its local models.")
      } else if !supported {
        Text("This host does not report local models.")
      } else if failed {
        Text("Could not refresh local models.")
      } else if let servers = store.localModels {
        LocalModelInventory(servers: servers, onLaunch: onLaunch)
      } else {
        ProgressView("Checking local model servers…")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task(id: visible) {
      guard visible else { return }
      while !Task.isCancelled {
        do {
          try await connection.readLocalModels()
          if !Task.isCancelled {
            failed = false
          }
        } catch {
          if !Task.isCancelled {
            failed = true
          }
        }
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
      }
    }
  }
}

public struct LocalModelInventory: View {
  @Environment(\.locale) private var locale
  let servers: [LocalModelServer]
  let onLaunch: ((LocalModelServer.Provider, LocalModelServer.Model) -> Void)?

  public init(
    servers: [LocalModelServer],
    onLaunch: ((LocalModelServer.Provider, LocalModelServer.Model) -> Void)? = nil
  ) {
    self.servers = servers
    self.onLaunch = onLaunch
  }

  public var body: some View {
    if servers.isEmpty {
      Text("No local model inventory available.").foregroundStyle(.secondary)
    } else {
      VStack(alignment: .leading, spacing: 16) {
        ForEach(servers, id: \.provider) { server in
          VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: Self.title(server.provider)).font(.headline).accessibilityAddTraits(.isHeader)
            if server.models.isEmpty {
              Text("No models listed.").foregroundStyle(.secondary)
            }
            ForEach(server.models, id: \.name) { model in
              HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(verbatim: model.name).fontWeight(.medium)
                  Text(verbatim: detail(model)).font(.callout).foregroundStyle(.secondary)
                  if let expiry = model.expiresAt {
                    Text("Expires \(expiry, format: .dateTime.month().day().hour().minute())")
                      .font(.callout).foregroundStyle(.secondary)
                  }
                }
                .accessibilityElement(children: .combine)
                if let onLaunch {
                  Spacer(minLength: 4)
                  Button("Run") { onLaunch(server.provider, model) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
              }
            }
            if server.truncated {
              Text("More models omitted.").font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private static func title(_ provider: LocalModelServer.Provider) -> String {
    provider.displayName
  }

  private func detail(_ model: LocalModelServer.Model) -> String {
    var parts = [model.state.rawValue.capitalized]
    if let bytes = model.sizeBytes {
      parts.append("Size " + size(bytes))
    }
    if let bytes = model.vramBytes {
      parts.append("GPU memory " + size(bytes))
    }
    return parts.joined(separator: " · ")
  }

  private func size(_ bytes: UInt64) -> String {
    Int64(clamping: bytes).formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
  }
}
