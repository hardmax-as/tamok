import SwiftUI
import TamokClient
import TamokProtocol

/// What the inbox shows while no machine lists a session: connecting, no agents running, unreachable, or a machine
/// that no longer accepts this phone. With several machines (TAM-55) the best state wins: one live machine is enough
/// to say "no agents".
struct InboxEmptyState: View {
  let hosts: [HostLink]
  @Environment(AppModel.self) private var model

  private var name: String {
    hosts.count == 1 ? hosts[0].name : "your machines"
  }

  /// The state to describe: live beats connecting beats unreachable beats unauthorized.
  private var state: ConnectionState {
    let states = hosts.map(\.store.connection)
    if let live = states.first(where: \.isLive) {
      return live
    }
    if let connecting = states.first(where: { $0 == .idle || $0 == .connecting }) {
      return connecting
    }
    if let unreachable = states.first(where: { $0 != .unauthorized }) {
      return unreachable
    }
    return states.first ?? .idle
  }

  var body: some View {
    switch state {
    case .idle, .connecting:
      ProgressView {
        Text("Connecting to \(name)…")
          .font(.hanken(.callout))
          .foregroundStyle(Palette.inkSecondary)
      }
      .accessibilityIdentifier("inbox-connecting")
    case .live:
      AsciiEmptyState(
        message: hosts.count == 1
          ? "\(name) sees no running agents. Start Claude Code or Codex in a terminal on the Mac."
          : "No agents running on your machines. Start Claude Code or Codex in a terminal on one of them."
      ) {
        Task { await model.refreshAll() }
      }
    case let .reconnecting(_, attempt):
      unavailable(
        "Can't reach \(name)",
        symbol: "wifi.exclamationmark",
        cause: "Connection attempt \(attempt) failed. Check that the machine is awake and on Tailscale."
      )
    case let .offline(_, reason):
      unavailable("Can't reach \(name)", symbol: "wifi.slash", cause: reason)
    case .unauthorized:
      EmptyStateView(
        title: "Not paired",
        symbol: "lock.slash",
        message: "\(name) no longer accepts this device. Run tamok-host pair on the machine and pair again."
      ) {
        Button("Pair again") {
          if let host = hosts.first {
            model.pairAgain(hostId: host.id)
          }
        }
        .buttonStyle(.pill)
        .accessibilityIdentifier("pair-again-button")
      }
    }
  }

  private func unavailable(_ title: String, symbol: String, cause: String) -> some View {
    EmptyStateView(title: title, symbol: symbol, message: cause) {
      Button("Retry") {
        Task { await model.refreshAll() }
      }
      .buttonStyle(.pill)
      .accessibilityIdentifier("retry-button")
    }
    .accessibilityIdentifier("inbox-empty")
  }
}
