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
    hosts.count == 1 ? hosts[0].pill(isDemo: model.isDemo).title : "your machines"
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
    case .live:
      AsciiEmptyState(
        message: hosts.count == 1
          ? "\(name) sees no running agents. Start Claude Code or Codex in a terminal on the Mac."
          : "No agents running on your machines. Start Claude Code or Codex in a terminal on one of them."
      ) {
        Task { await model.refreshAll() }
      }
    case .idle, .connecting, .reconnecting, .offline:
      ConnectionClock(ticking: true) { now in
        connection(InboxConnectionStatus.make(
          name: name, state: state,
          attempts: hosts.filter { $0.store.connection != .unauthorized }.map(\.retry.attempt), now: now
        ))
      }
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

  private func connection(_ status: InboxConnectionStatus) -> some View {
    EmptyStateView(title: status.title, symbol: status.symbol, message: status.message ?? "") {
      if status.action != .none {
        VStack(spacing: 10) {
          ConnectionRetryButton(
            isConnecting: status.action == .connecting, tint: Palette.onInk, action: model.retryAll
          )
          .buttonStyle(.pill)
          .accessibilityIdentifier("retry-button")
          if let next = status.next {
            Text(verbatim: next)
              .font(.hanken(.footnote))
              .monospacedDigit()
              .foregroundStyle(Palette.inkSecondary)
              .multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("retry-next")
          }
        }
      }
    }
    .accessibilityIdentifier(status.symbol == nil ? "inbox-connecting" : "inbox-empty")
  }
}

/// The inbox without a session: the same page top as the full list, at the same place, so nothing moves when the
/// connection changes or the first session arrives.
struct InboxEmptyPage<Top: View>: View {
  let hosts: [HostLink]
  let openHistory: () -> Void
  var manageGroups: (() -> Void)?
  @ViewBuilder let top: Top

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      top
      VStack(spacing: 18) {
        // Past sessions live on the machines: without a live one the search has nothing to ask.
        if hosts.contains(where: \.store.connection.isLive) {
          InboxSearchHistoryButton(action: openHistory)
        }
        if let manageGroups {
          Button("Manage groups…", action: manageGroups).buttonStyle(.chip)
        }
        InboxEmptyState(hosts: hosts).padding(.top, 32)
      }
      .frame(maxWidth: .infinity)
      .padding(.top, 12)
    }
    .padding(.horizontal, 16)
    .padding(.top, 2)
    .padding(.bottom, 24)
  }
}
