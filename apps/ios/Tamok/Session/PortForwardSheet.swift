import SwiftUI
import TamokClient
import TamokProtocol
import UIKit

/// Explicit tap-to-open sheet for a listening dev-server port on iOS (`TAM-245`).
/// Never opens a tunnel automatically; every copy, open, or tunnel start requires an explicit tap.
struct PortForwardSheet: View {
  let port: ListeningPort
  let hostName: String
  let hostEndpoint: HostEndpoint?
  let tunnelEndpoint: PortForwardEndpoint?
  let sessionId: String
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @State private var manager: PortForwardManager
  @State private var copiedLabel: String?
  @State private var copyResetTask: Task<Void, Never>?
  @State private var isStarting = false

  init(
    port: ListeningPort, hostName: String, hostEndpoint: HostEndpoint?, tunnelEndpoint: PortForwardEndpoint?,
    sessionId: String, writeGate: WriteGate?
  ) {
    self.port = port
    self.hostName = hostName
    self.hostEndpoint = hostEndpoint
    self.tunnelEndpoint = tunnelEndpoint
    self.sessionId = sessionId
    _manager = State(initialValue: PortForwardManager(writeGate: writeGate))
  }

  private var directURL: URL? {
    hostEndpoint.flatMap { ResourceText.directTailscaleURL(endpoint: $0, port: port.port) }
  }

  private var activeForward: ActivePortForward? {
    manager.forwards.last { $0.remotePort == port.port }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          LabeledContent("Host") {
            Text(verbatim: hostName)
              .font(.hanken(.body))
              .foregroundStyle(Palette.ink)
          }
          LabeledContent("Port") {
            Text(verbatim: ResourceText.portLabel(port))
              .font(.mono(.body, weight: .semibold))
              .foregroundStyle(Palette.ink)
          }
          LabeledContent("Bind") {
            Text(verbatim: port.host)
              .font(.mono(.footnote))
              .foregroundStyle(Palette.inkSecondary)
          }
          if let process = port.processName {
            LabeledContent("Process") {
              Text(verbatim: process)
                .font(.mono(.footnote))
                .foregroundStyle(Palette.inkSecondary)
            }
          }
        } header: {
          Text("Listening Server")
        }
        .listRowBackground(Palette.card)

        if let directURL {
          Section {
            Text(verbatim: directURL.absoluteString)
              .font(.mono(.footnote))
              .foregroundStyle(Palette.inkSecondary)
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
            Button {
              openURL(directURL)
            } label: {
              Label("Open over Tailscale", systemImage: "safari")
            }
            .accessibilityIdentifier("port-forward-open-tailscale")
            Button {
              copyToPasteboard(directURL.absoluteString)
            } label: {
              Label(
                copiedLabel == directURL.absoluteString ? "Copied URL" : "Copy Tailscale URL",
                systemImage: "doc.on.doc"
              )
            }
            .accessibilityIdentifier("port-forward-copy-tailscale")
          } header: {
            Text("Direct over Tailscale")
          } footer: {
            Text("Works when the server binds to all interfaces or Tailscale serves this port.")
          }
          .listRowBackground(Palette.card)
        }

        if let tunnelEndpoint {
          tunnelSection(endpoint: tunnelEndpoint)
        }

        if directURL == nil, tunnelEndpoint == nil {
          Section("Connection Unavailable") {
            Text(
              "No reachable Tailscale or tunnel endpoint is available for \(hostName) right now. "
                + "Pair or reconnect the Mac to open this port."
            )
            .font(.hanken(.footnote))
            .foregroundStyle(Palette.inkSecondary)
            .accessibilityIdentifier("port-forward-unavailable")
          }
          .listRowBackground(Palette.card)
        }
      }
      .settingsStyle()
      .navigationTitle(Text(verbatim: "Port \(port.port)"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("port-forward-done")
        }
      }
      .onDisappear {
        copyResetTask?.cancel()
        manager.closeAll()
      }
    }
    .accessibilityIdentifier("port-forward-sheet")
  }

  private func tunnelSection(endpoint: PortForwardEndpoint) -> some View {
    Section {
      if let forward = activeForward {
        forwardStatusContent(forward: forward, endpoint: endpoint)
      } else {
        startTunnelButton(endpoint: endpoint, title: "Start Loopback Tunnel")
      }
    } header: {
      Text("Loopback Tunnel")
    } footer: {
      Text("Forwards 127.0.0.1:\(port.port) on \(hostName) while this sheet stays open.")
    }
    .listRowBackground(Palette.card)
  }

  @ViewBuilder
  private func forwardStatusContent(forward: ActivePortForward, endpoint: PortForwardEndpoint) -> some View {
    switch forward.status {
    case .active:
      LabeledContent("Local Tunnel") {
        Text(verbatim: forward.localURLString)
          .font(.mono(.footnote, weight: .semibold))
          .foregroundStyle(Palette.edgeWorking)
      }
      if let localURL = forward.localURL {
        Button {
          openURL(localURL)
        } label: {
          Label("Open \(forward.localURLString)", systemImage: "arrow.up.right.square")
        }
        .accessibilityIdentifier("port-forward-open-tunnel")
      }
      Button {
        copyToPasteboard(forward.localURLString)
      } label: {
        Label(
          copiedLabel == forward.localURLString ? "Copied Tunnel URL" : "Copy Tunnel URL",
          systemImage: "doc.on.doc"
        )
      }
      Button("Close Tunnel", role: .destructive) {
        manager.close(id: forward.id)
      }
      .accessibilityIdentifier("port-forward-close-tunnel")
    case .connecting:
      HStack(spacing: 8) {
        ProgressView()
        Text("Opening loopback tunnel…").font(.hanken(.footnote)).foregroundStyle(Palette.inkSecondary)
      }
    case let .failed(reason):
      Text(verbatim: reason).font(.hanken(.footnote)).foregroundStyle(Palette.failed)
      startTunnelButton(endpoint: endpoint, title: "Retry Tunnel")
    case .closed:
      startTunnelButton(endpoint: endpoint, title: "Start Loopback Tunnel")
    }
  }

  private func copyToPasteboard(_ value: String) {
    UIPasteboard.general.string = value
    copiedLabel = value
    copyResetTask?.cancel()
    copyResetTask = Task {
      try? await Task.sleep(for: .milliseconds(1500))
      guard !Task.isCancelled else { return }
      if copiedLabel == value {
        copiedLabel = nil
      }
    }
  }

  private func startTunnelButton(endpoint: PortForwardEndpoint, title: String) -> some View {
    Button {
      guard !isStarting else { return }
      isStarting = true
      Task {
        _ = await manager.openForward(endpoint: endpoint, sessionId: sessionId, port: port)
        isStarting = false
      }
    } label: {
      HStack(spacing: 6) {
        Label(title, systemImage: "arrow.left.arrow.right")
        if isStarting {
          ProgressView().controlSize(.mini)
        }
      }
    }
    .disabled(isStarting)
    .accessibilityIdentifier("port-forward-start-tunnel")
  }
}
