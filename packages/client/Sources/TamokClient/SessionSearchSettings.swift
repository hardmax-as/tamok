import SwiftUI
import TamokProtocol

public struct SessionSearchSettings: View {
  let host: SessionSearchHost
  @State private var page: AgentSearchPage?
  @State private var notice: String?
  @State private var noticeIsError = false
  @State private var busy = false
  @State private var deleting = false

  public init(host: SessionSearchHost) {
    self.host = host
  }

  public var body: some View {
    Form {
      if let notice {
        Section {
          Label {
            Text(verbatim: notice)
              .font(.callout)
              .foregroundStyle(noticeIsError ? Color.red : Color.secondary)
          } icon: {
            Image(systemName: noticeIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
              .foregroundStyle(noticeIsError ? Color.red : Color.green)
              .accessibilityHidden(true)
          }
        }
      }

      Section {
        if let enabled = host.store.hostSettings?.agentSessionSearch {
          Toggle("Index past sessions on this Mac", isOn: Binding(get: { enabled }, set: { value in
            perform { () async throws(ConnectionError) in
              try await host.connection.updateSettings([SettingChange(
                key: HostSettingKey.agentSessionSearch,
                value: .bool(value)
              )])
            }
          }))
        }
        if let page {
          LabeledContent("Status") {
            HStack(spacing: 6) {
              Circle()
                .fill(page.enabled ? Color.green : Color.secondary)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
              Text(page.enabled ? "On" : "Off")
                .foregroundStyle(.secondary)
            }
          }
        }
      } header: {
        Text("Indexing")
      } footer: {
        Text("Search indexes stay local on this Mac and are never sent to third parties.")
      }

      if let settings = host.store.hostSettings,
         settings.restartPending.contains(HostSettingKey.agentSessionSearch)
      {
        Section("Restart Pending") {
          Text("Restart the host to apply this setting.")
            .font(.callout)
            .foregroundStyle(.secondary)
          if settings.canRestart {
            Button("Restart Host", systemImage: "arrow.clockwise") {
              perform { () async throws(ConnectionError) in
                try await host.connection.restartHost()
              }
            }
            .buttonStyle(.borderedProminent)
          }
        }
      }

      if let page {
        Section("Storage") {
          DisclosureGroup("Index File") {
            Text(verbatim: VTSanitizer.plainText(page.indexLocation))
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
              .textSelection(.enabled)
          }
          Button("Delete Index", systemImage: "trash", role: .destructive) {
            deleting = true
          }
        }
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Session Search")
    .disabled(busy || !host.store.connection.isLive)
    .task(id: host.store.liveID) {
      page = nil
      notice = nil
      noticeIsError = false
      guard host.store.connection.isLive else { return }
      do throws(ConnectionError) {
        page = try await host.connection.searchSessions("", scope: .all)
        try await host.connection.readSettings()
      } catch {
        noticeIsError = true
        notice = error.message
      }
    }
    .confirmationDialog("Delete the session search index?", isPresented: $deleting) {
      Button("Delete Index", role: .destructive) {
        perform { () async throws(ConnectionError) in
          page = try await host.connection.deleteSearchIndex()
          noticeIsError = false
          notice = "Index deleted."
        }
      }
    } message: {
      Text("This keeps the original conversations. Searching again rebuilds the index while indexing is on.")
    }
  }

  private func perform(_ action: @escaping () async throws(ConnectionError) -> Void) {
    guard !busy else { return }
    busy = true
    notice = nil
    noticeIsError = false
    Task {
      defer { busy = false }
      do throws(ConnectionError) {
        try await action()
      } catch {
        noticeIsError = true
        notice = error.message
      }
    }
  }
}
