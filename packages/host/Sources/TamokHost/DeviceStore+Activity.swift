import TamokProtocol

struct StoredActivityToken: Codable, Equatable, Sendable {
  let token: String
  let environment: PushEnvironment
}

extension DeviceStore {
  func setActivityToken(_ raw: String, environment: PushEnvironment, active: Bool, deviceID: String) throws {
    guard let token = PushTokens.normalized(raw) else { throw DeviceStoreError.invalidPushToken }
    try withStoreLock {
      var file = try loadDevices()
      guard let index = file.devices.firstIndex(where: { $0.id == deviceID }) else { return }
      let previous = file.devices
      if active {
        for other in file.devices.indices where file.devices[other].activity?.token == token {
          file.devices[other].activity = nil
        }
        file.devices[index].activity = StoredActivityToken(token: token, environment: environment)
      } else if file.devices[index].activity?.token == token {
        file.devices[index].activity = nil
      }
      if previous != file.devices {
        try save(file)
      }
    }
  }

  func activityTargets() -> [PushTarget] {
    list().compactMap { record in
      guard let activity = record.activity else { return nil }
      return PushTarget(deviceId: record.id, token: activity.token, environment: activity.environment)
    }
  }
}
