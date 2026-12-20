import SwiftUI
import TamokClient
import TamokProtocol

struct ManagedShellSheet: View {
  let workspace: Workspace
  @Environment(\.dismiss) private var dismiss
  @State private var hostID: ObjectIdentifier
  @State private var path = ""
  @State private var offer: ManagedShellOffer?
  @State private var notice: String?
  @State private var submitted = false
  @State private var waiting = false

  init(workspace: Workspace, host: WorkspaceHost) {
    self.workspace = workspace
    _hostID = State(initialValue: ObjectIdentifier(host))
  }

  private var host: WorkspaceHost? {
    workspace.managedShellHosts.first { ObjectIdentifier($0) == hostID }
  }

  private var places: [StartPlace] {
    host?.shellPlaces ?? []
  }

  private var destination: ManagedShellDestination? {
    guard let place = places.first(where: { $0.path == path }) else { return nil }
    return host?.shellDestination(for: place)
  }

  private var confirmedOffer: ManagedShellOffer? {
    guard let offer, offer.matches(host, destination: destination) else { return nil }
    return offer
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("New Managed Shell").font(.title2)
      Picker("Host", selection: $hostID) {
        if host == nil {
          Text("Select an available host").tag(hostID)
        }
        ForEach(workspace.managedShellHosts) { Text(verbatim: $0.identity.name).tag(ObjectIdentifier($0)) }
      }
      Text("Directory").font(.headline)
      ScrollView {
        LazyVStack(alignment: .leading) {
          ForEach(places, id: \.path) { place in
            Button {
              path = place.path
            } label: {
              Label(
                VTSanitizer.plainText(place.path),
                systemImage: place.path == path ? "checkmark.circle.fill" : "circle"
              )
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("shell.directory." + place.path)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.frame(maxHeight: 180)
      if let offer = confirmedOffer {
        LabeledContent("Shell", value: offer.shell)
        LabeledContent("Backend", value: "rosta")
        Text("The shell opens in the selected directory with a private HOME and a fixed PATH of /bin:/usr/bin.")
          .font(.callout)
          .foregroundStyle(.secondary)
      } else if places.isEmpty {
        Text("No catalogued directories on this host.")
      }
      if let notice {
        Text(notice).foregroundStyle(.secondary)
      }
      HStack {
        Spacer()
        Button(submitted ? "Close" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Start Shell") {
          guard !submitted, let current = confirmedOffer else { return }
          submitted = true
          waiting = true
          Task { await start(current) }
        }
        .disabled(submitted || confirmedOffer == nil)
        .accessibilityIdentifier("shell.confirm")
      }
    }
    .padding(24)
    .frame(width: 520)
    .disabled(waiting)
    .interactiveDismissDisabled(waiting)
    .onChange(of: places.map(\.path), initial: true) {
      if !places.contains(where: { $0.path == path }) {
        path = places.first?.path ?? ""
      }
    }
    .task(id: destination) {
      await readOffer()
    }
  }

  private func readOffer() async {
    offer = nil
    guard !submitted else { return }
    notice = nil
    guard let host, let destination else { return }
    let shell = try? await host.readManagedShell(at: destination)
    guard !Task.isCancelled, workspace.host(host.id) === host, self.destination == destination else { return }
    guard let shell else {
      notice = "Managed shell start is unavailable on this host."
      return
    }
    offer = ManagedShellOffer(host: host, destination: destination, shell: shell)
  }

  private func start(_ offer: ManagedShellOffer) async {
    defer { waiting = false }
    do {
      let result = try await offer.start(in: workspace)
      guard let id = result.sessionId, id.hasPrefix("keeper:"), result.cwd == offer.destination.place.path,
            workspace.host(offer.host.id) === offer.host
      else {
        notice = "Check the session list on the selected host."
        return
      }
      workspace.select(HostSessionKey(hostId: offer.host.id, sessionId: id))
      dismiss()
    } catch {
      if case let .server(refusal) = error {
        notice = VTSanitizer.plainText(String(refusal.message.prefix(512)))
      } else {
        notice = "The host did not confirm creation. Check its session list before starting another shell."
      }
    }
  }
}
