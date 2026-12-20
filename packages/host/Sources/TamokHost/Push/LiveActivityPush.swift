import Foundation
import TamokProtocol

extension PushNotifier {
  /// Coalesce rapid changes. ActivityKit orders updates by whole-second timestamps.
  func scheduleActivityUpdate() {
    guard enabled, sender.client != nil, activityTask == nil else { return }
    activityTask = Task {
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
      await sendActivityCounts()
    }
  }

  private func sendActivityCounts() async {
    guard enabled, let client = sender.client else { activityTask = nil; return }
    activityDirty = false
    let counts = LiveActivityCounts(states: current.values)
    let targets = await sender.devices.activityTargets()
    deliveredActivity = deliveredActivity.filter { entry in targets.contains { $0.token == entry.key } }
    let timestamp = Int(now().timeIntervalSince1970)
    let payload = ActivityUpdatePayload(timestamp: timestamp, counts: counts)
    if let data = try? JSONEncoder().encode(payload) {
      for target in targets where deliveredActivity[target.token] != counts {
        guard enabled, !Task.isCancelled else { break }
        let delivery = await client.send(
          payload: data,
          deviceToken: target.token,
          environment: target.environment,
          collapseID: nil,
          liveActivity: true
        )
        log("push (Live Activity): \(target.environment.rawValue) \(delivery.summary)")
        switch delivery {
        case .delivered: deliveredActivity[target.token] = counts
        case .tokenRejected:
          try? await sender.devices.setActivityToken(
            target.token,
            environment: target.environment,
            active: false,
            deviceID: target.deviceId
          )
        default: break
        }
      }
    }
    guard !Task.isCancelled else { return }
    activityTask = nil
    if activityDirty || counts != LiveActivityCounts(states: current.values) {
      scheduleActivityUpdate()
    }
  }

  func activityRegistrationChanged() {
    activityDirty = true
    scheduleActivityUpdate()
  }
}

private struct ActivityUpdatePayload: Encodable {
  let aps: ActivityUpdate

  init(timestamp: Int, counts: LiveActivityCounts) {
    aps = ActivityUpdate(timestamp: timestamp, counts: counts, staleDate: timestamp + 3600)
  }
}

private struct ActivityUpdate: Encodable {
  let timestamp: Int
  let event = "update"
  let counts: LiveActivityCounts
  let staleDate: Int

  enum CodingKeys: String, CodingKey {
    case timestamp, event
    case counts = "content-state"
    case staleDate = "stale-date"
  }
}
