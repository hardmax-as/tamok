import SwiftUI
import TamokClient

/// Combine daily activity across machines and take earnings from the first machine reporting them.
struct InboxTodayCard: View {
  let hosts: [HostLink]
  var paused = false
  var showsDisclosureHeader = true
  var onCollapse: (() -> Void)?

  var body: some View {
    let earning = hosts.first { $0.store.earningsReceivedAt != nil }
    TodayCard(
      machines: hosts.map { host in
        TodayMachine(
          id: host.id, name: host.name, stats: host.store.todayStats, receivedAt: host.store.todayStatsReceivedAt
        )
      },
      earnings: earning?.store.earnings,
      earningsReceivedAt: earning?.store.earningsReceivedAt,
      unsupportedEarningsVersion: earning?.store.unsupportedEarningsVersion,
      allowsNjunisInvitation: !hosts.isEmpty && hosts.allSatisfy { host in
        host.store.connection.isLive && host.store.hostSettings?.tools.first { $0.id == "njunis" }?
          .state == .notInstalled
      },
      paused: paused,
      showsDisclosureHeader: showsDisclosureHeader,
      onCollapse: onCollapse
    )
  }
}
