import ActivityKit
import SwiftUI

struct MachineActivitySection: View {
  let host: HostLink
  @Environment(AppModel.self) private var model
  @State private var failure: String?

  var body: some View {
    Section("Live Activity") {
      if let activity = model.activities.active[host.id] {
        MachineActivityCounts(activity: activity)
        Button("End Live Activity") { Task { await model.activities.stop(host) } }
      } else {
        Button("Start Live Activity") {
          do { try model.activities.start(host); failure = nil } catch { failure = error.localizedDescription }
        }.disabled(reason != nil)
        if let message = reason ?? failure {
          Text(message).font(.footnote)
        }
      }
    }
  }

  private var reason: String? {
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return "Allow Live Activities in iPhone Settings." }
    guard host.store.connection.isLive, host.store.hostSettings?.liveActivityAvailable == true
    else { return "Connect to a Mac with direct push notifications enabled." }
    return nil
  }
}

private struct MachineActivityCounts: View {
  let activity: MachineActivities.MachineActivity
  @State private var content: MachineActivities.MachineActivity.ContentState?

  var body: some View {
    let counts = content ?? activity.content.state
    Text("\(counts.working) working · \(counts.needsYou) needs you")
      .accessibilityIdentifier("machine-activity-counts")
      .task(id: activity.id) {
        for await update in activity.contentUpdates {
          content = update.state
        }
      }
  }
}
