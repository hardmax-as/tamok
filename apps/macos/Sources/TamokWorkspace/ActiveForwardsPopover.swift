import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

/// Per-workspace port-forward manager registry and explicit click helpers (`TAM-245`).
/// Never opens tunnels automatically; every forward starts only from a user click.
@MainActor
enum WorkspacePortForwards {
  private static var managers: [ObjectIdentifier: PortForwardManager] = [:]

  static func manager(for workspace: Workspace) -> PortForwardManager {
    let key = ObjectIdentifier(workspace)
    if let existing = managers[key] {
      return existing
    }
    let created = PortForwardManager()
    managers[key] = created
    return created
  }

  /// Derives a `PortForwardEndpoint` from a paired `WorkspaceHost` without retaining an active socket.
  static func endpoint(for host: WorkspaceHost) -> PortForwardEndpoint? {
    guard let endpoint = host.endpoint, let makeSocket = host.terminalSocket else { return nil }
    let probeTask = makeSocket()
    let header = probeTask.originalRequest?.value(forHTTPHeaderField: "Authorization") ?? ""
    probeTask.cancel()
    guard header.hasPrefix("Bearer ") else { return nil }
    let token = String(header.dropFirst("Bearer ".count))
    guard !token.isEmpty else { return nil }
    return PortForwardEndpoint(
      hostId: host.id,
      hostName: host.identity.name,
      tunnelURL: PortForwardEndpoint.tunnelURL(for: endpoint),
      token: token
    )
  }

  /// Opens `http://127.0.0.1:<port>` on explicit user click for a local session or active forward.
  @discardableResult
  static func openLocalPort(_ port: Int, opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
    guard let url = ResourceText.localURL(port: port) else { return false }
    return opener(url)
  }

  static func copyURL(_ text: String, pasteboard: NSPasteboard = .general) {
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }
}

/// Observable click/popover state for `ListeningPortChips`, keeping concurrent per-port dedup and
/// endpoint error handling testable outside SwiftUI view graphs.
@Observable
final class ListeningPortChipsState {
  var showsPopover = false
  private(set) var openingPorts: Set<Int> = []
  private(set) var endpointError: String?

  func isOpening(_ port: Int) -> Bool {
    openingPorts.contains(port)
  }

  func openActiveForwards() {
    endpointError = nil
    showsPopover = true
  }

  func popoverDismissed() {
    showsPopover = false
    endpointError = nil
  }

  func handleClick(
    _ port: ListeningPort,
    isLocalSession: Bool,
    openURL: (URL) -> Bool,
    resolveEndpoint: () -> PortForwardEndpoint?,
    openForward: @escaping (PortForwardEndpoint) async -> Void
  ) {
    if isLocalSession {
      _ = WorkspacePortForwards.openLocalPort(port.port, opener: openURL)
      return
    }
    guard !openingPorts.contains(port.port) else { return }
    guard let endpoint = resolveEndpoint() else {
      endpointError = ListeningPortChips.missingEndpointMessage
      showsPopover = true
      return
    }
    endpointError = nil
    openingPorts.insert(port.port)
    Task {
      defer { openingPorts.remove(port.port) }
      await openForward(endpoint)
      showsPopover = true
    }
  }
}

/// Compact clickable listening-port chips (e.g. `:3000`, `:5173`) shown only when a session listens on TCP ports
/// (`TAM-245`). Local sessions open `http://127.0.0.1:<port>` on click; remote sessions open an explicit tunnel
/// and show the **Active Forwards** popover.
struct ListeningPortChips: View {
  let workspace: Workspace
  let key: HostSessionKey
  let ports: [ListeningPort]
  let compact: Bool
  let manager: PortForwardManager
  let openURL: (URL) -> Bool
  let copyURL: (String) -> Void
  @State private var state = ListeningPortChipsState()

  init(
    workspace: Workspace,
    key: HostSessionKey,
    ports: [ListeningPort],
    compact: Bool,
    manager: PortForwardManager? = nil,
    openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
    copyURL: @escaping (String) -> Void = { WorkspacePortForwards.copyURL($0) }
  ) {
    self.workspace = workspace
    self.key = key
    self.ports = ports
    self.compact = compact
    self.manager = manager ?? WorkspacePortForwards.manager(for: workspace)
    self.openURL = openURL
    self.copyURL = copyURL
  }

  private var visibleLimit: Int {
    compact ? 2 : 4
  }

  private var isLocalSession: Bool {
    workspace.localShell(key) != nil
  }

  var body: some View {
    let shown = Array(ports.prefix(visibleLimit))
    let overflow = max(0, ports.count - shown.count)
    HStack(spacing: 4) {
      ForEach(shown, id: \.self) { port in
        portChip(port)
      }
      if overflow > 0 {
        Text(verbatim: "+\(overflow)")
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      if !isLocalSession, !manager.activeForwards.isEmpty {
        Button {
          state.openActiveForwards()
        } label: {
          Image(systemName: "arrow.left.arrow.right.circle.fill")
            .font(.caption2)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .help("Active Forwards (\(manager.activeForwards.count))")
        .accessibilityLabel("Active Forwards")
        .accessibilityIdentifier("ports.activeForwardsButton")
      }
    }
    .popover(
      isPresented: Binding(
        get: { state.showsPopover },
        set: { presented in
          if presented {
            state.showsPopover = true
          } else {
            state.popoverDismissed()
          }
        }
      ),
      arrowEdge: .bottom
    ) {
      ActiveForwardsPopover(
        manager: manager,
        errorMessage: state.endpointError,
        openURL: openURL,
        copyURL: copyURL
      )
    }
  }

  private func portChip(_ port: ListeningPort) -> some View {
    let forwarded = manager.activeForwards.first {
      $0.hostId == key.hostId && $0.remotePort == port.port
    }
    let tooltip = if isLocalSession {
      "Open http://127.0.0.1:\(port.port)" + (port.processName.map { " (\($0))" } ?? "")
    } else if let forwarded {
      "Forwarded to \(forwarded.localURLString) · Click to manage"
    } else {
      "Forward \(ResourceText.portDetail(port)) to 127.0.0.1"
    }
    return Button {
      handleClick(port)
    } label: {
      HStack(spacing: 2) {
        if state.isOpening(port.port) {
          ProgressView().controlSize(.mini)
        } else if forwarded != nil {
          Circle().fill(.green).frame(width: 5, height: 5)
        }
        Text(verbatim: ResourceText.portLabel(port))
          .font(.caption2.monospacedDigit().weight(.medium))
      }
      .padding(.horizontal, 5)
      .padding(.vertical, 1)
      .background(.quaternary.opacity(forwarded != nil ? 0.8 : 0.5), in: Capsule())
    }
    .buttonStyle(.plain)
    .disabled(state.isOpening(port.port))
    .help(tooltip)
    .accessibilityLabel(Text(verbatim: tooltip))
    .accessibilityIdentifier("ports.chip.\(port.port)")
  }

  func handleClick(_ port: ListeningPort) {
    state.handleClick(
      port,
      isLocalSession: isLocalSession,
      openURL: openURL,
      resolveEndpoint: {
        workspace.host(key.hostId).flatMap(WorkspacePortForwards.endpoint(for:))
      },
      openForward: { endpoint in
        _ = await manager.openForward(endpoint: endpoint, sessionId: key.sessionId, port: port)
      }
    )
  }

  static let missingEndpointMessage = "Tunnel endpoint unavailable for this host. Reconnect the host and try again."
}

/// Popover listing user-initiated remote port forwards with Open, Copy URL, and one-click Close (`TAM-245`).
struct ActiveForwardsPopover: View {
  let manager: PortForwardManager
  let errorMessage: String?
  let openURL: (URL) -> Bool
  let copyURL: (String) -> Void
  @State private var copiedID: UUID?
  @State private var copyResetTask: Task<Void, Never>?

  init(
    manager: PortForwardManager,
    errorMessage: String? = nil,
    openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
    copyURL: @escaping (String) -> Void = { WorkspacePortForwards.copyURL($0) }
  ) {
    self.manager = manager
    self.errorMessage = errorMessage
    self.openURL = openURL
    self.copyURL = copyURL
  }

  static func statusColor(for status: ActivePortForward.Status) -> Color {
    switch status {
    case .active: .green
    case .connecting: .orange
    case .failed: .red
    case .closed: .secondary
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Active Forwards").font(.headline)
        Spacer()
        if manager.activeForwards.count > 1 {
          Button("Close All") { manager.closeAll() }
            .buttonStyle(.borderless)
            .font(.caption)
            .accessibilityIdentifier("ports.closeAll")
        }
      }
      if let errorMessage {
        HStack(alignment: .top, spacing: 6) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.red)
            .accessibilityHidden(true)
          Text(verbatim: errorMessage)
            .font(.callout)
            .foregroundStyle(.red)
        }
        .accessibilityIdentifier("ports.endpointError")
      }
      if manager.forwards.isEmpty {
        if errorMessage == nil {
          Text("Click a remote port chip to open an explicit loopback tunnel.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      } else {
        ViewThatFits(in: .vertical) {
          forwardsList
          ScrollView {
            forwardsList
          }
          .frame(maxHeight: 320)
        }
      }
    }
    .padding(14)
    .frame(minWidth: 320, maxWidth: 420)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ports.activeForwardsPopover")
    .onDisappear {
      copyResetTask?.cancel()
      copyResetTask = nil
    }
  }

  private var forwardsList: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(manager.forwards) { forward in
        forwardRow(forward)
      }
    }
  }

  private func forwardRow(_ forward: ActivePortForward) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Circle()
          .fill(Self.statusColor(for: forward.status))
          .frame(width: 7, height: 7)
          .accessibilityHidden(true)
        Text(verbatim: "\(forward.hostName) :\(forward.remotePort)")
          .font(.callout.weight(.medium).monospacedDigit())
          .lineLimit(1)
        if let process = forward.processName {
          Text(verbatim: process).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Close") { manager.close(id: forward.id) }
          .buttonStyle(.borderless)
          .font(.caption)
          .accessibilityIdentifier("ports.close.\(forward.remotePort)")
      }
      statusContent(for: forward)
    }
    .padding(8)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder
  private func statusContent(for forward: ActivePortForward) -> some View {
    switch forward.status {
    case .active:
      HStack(spacing: 8) {
        Button("Open \(forward.localURLString)") {
          if let url = forward.localURL {
            _ = openURL(url)
          }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .accessibilityIdentifier("ports.open.\(forward.remotePort)")

        Button(copiedID == forward.id ? "Copied" : "Copy URL") {
          copyURL(forward.localURLString)
          copiedID = forward.id
          copyResetTask?.cancel()
          copyResetTask = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled, copiedID == forward.id {
              copiedID = nil
            }
          }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("ports.copy.\(forward.remotePort)")
      }
    case .connecting:
      Text("Opening tunnel…").font(.caption).foregroundStyle(.secondary)
    case let .failed(reason):
      Text(verbatim: reason).font(.caption).foregroundStyle(.red)
    case .closed:
      Text("Closed").font(.caption).foregroundStyle(.secondary)
    }
  }
}
