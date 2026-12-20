import ActivityKit
import Foundation
import Observation
import TamokClient
import TamokProtocol

@Observable
final class MachineActivities {
  typealias MachineActivity = Activity<InboxActivityAttributes>
  let pushType: PushType? = PushRegistration.enabled ? .token : nil
  private(set) var active: [String: MachineActivity] = [:]
  @ObservationIgnored private var observers: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private var links: [String: ObjectIdentifier] = [:]
  @ObservationIgnored private var tokens: [String: String] = [:]

  func restore(hosts: [HostLink], paired: Set<String>) {
    for activity in MachineActivity.activities {
      let id = activity.attributes.hostID
      if !paired.contains(id) || activity.attributes.displayName == nil {
        let activityID = activity.id
        Task { await Self.dismiss(id: activityID) }
      } else if let host = hosts.first(where: { $0.id == id }) {
        observe(activity, host: host)
      }
    }
  }

  func start(_ host: HostLink) throws {
    guard active[host.id] == nil else { return }
    let counts = LiveActivityCounts(states: host.store.sessions.values.map(\.state))
    let activity = try MachineActivity.request(
      attributes: InboxActivityAttributes(hostID: host.id, displayName: InboxSurfaceLabels.machine(host.record)),
      content: ActivityContent(state: counts, staleDate: .now.addingTimeInterval(3600)), pushType: pushType
    )
    observe(activity, host: host)
  }

  func stop(_ host: HostLink) async {
    guard let activity = active[host.id] else { return }
    await Self.dismiss(id: activity.id)
    await forget(activity, host: host)
  }

  private nonisolated static func dismiss(id: String) async {
    await MachineActivity.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
  }

  private func observe(_ activity: MachineActivity, host: HostLink) {
    let link = ObjectIdentifier(host)
    guard active[host.id]?.id != activity.id || links[host.id] != link else { return }
    links[host.id] = link
    active[host.id] = activity
    observers[host.id]?.cancel()
    observers[host.id] = Task {
      let updates = Task {
        guard pushType != nil else { return }
        if let token = activity.pushToken {
          await register(token, activity: activity, host: host)
        }
        for await token in activity.pushTokenUpdates {
          await register(token, activity: activity, host: host)
        }
      }
      defer { updates.cancel() }
      for await state in activity.activityStateUpdates where state == .dismissed || state == .ended {
        await forget(activity, host: host)
        break
      }
    }
  }

  private func register(_ data: Data, activity: MachineActivity, host: HostLink) async {
    guard active[host.id]?.id == activity.id, links[host.id] == ObjectIdentifier(host) else { return }
    let token = data.map { String(format: "%02x", $0) }.joined()
    tokens[host.id] = token
    await host.connection.setActivityToken(token, environment: PushCoordinator.buildEnvironment, active: true)
  }

  private func forget(_ activity: MachineActivity, host: HostLink) async {
    guard active[host.id]?.id == activity.id, links[host.id] == ObjectIdentifier(host) else { return }
    links[host.id] = nil
    active[host.id] = nil
    observers.removeValue(forKey: host.id)?.cancel()
    if let token = tokens.removeValue(forKey: host.id) {
      await host.connection.setActivityToken(token, environment: PushCoordinator.buildEnvironment, active: false)
    }
  }
}
