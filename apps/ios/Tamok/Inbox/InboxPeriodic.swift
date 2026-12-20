import SwiftUI
import TamokClient
import TamokProtocol

/// Renders `content` on a periodic `TimelineView` only while `active` is true, avoiding background or off-screen
/// SwiftUI invalidation loops when inactive or covered by a pushed detail screen.
struct PeriodicRefresh<Content: View>: View {
  let interval: TimeInterval
  let active: Bool
  @ViewBuilder let content: (Date) -> Content

  var body: some View {
    if active {
      TimelineView(.periodic(from: .now, by: interval)) { context in
        content(context.date)
      }
    } else {
      content(Date())
    }
  }
}

/// Usage strip refreshed every 30 s only while the inbox is active and visible.
struct PeriodicUsageStrip: View {
  let limits: UsageLimits?
  var hosts: [HostLink] = []
  let active: Bool
  let openDetails: () -> Void

  var body: some View {
    let marks = hosts.reduce(into: [AgentIdentity.Mark: CGImage]()) { result, host in
      for (mark, image) in host.store.agentMarks where result[mark] == nil {
        result[mark] = image
      }
    }
    PeriodicRefresh(interval: 30, active: active) { date in
      UsageStrip(limits: limits, now: date, agentMarks: marks, onOpenDetails: openDetails)
    }
  }
}
