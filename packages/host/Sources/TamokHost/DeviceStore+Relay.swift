import Foundation
import TamokProtocol

/// Where one relay push goes: a device's relay registration (TAM-147).
public struct RelayTarget: Equatable, Sendable {
  public var deviceId: String
  public var registration: PushRelayRegistration
  public var pairingKeyID: String?
  public var previewKey: PushPreviewKey?

  public init(
    deviceId: String,
    registration: PushRelayRegistration,
    previewKey: PushPreviewKey? = nil,
    pairingKeyID: String? = nil
  ) {
    self.deviceId = deviceId
    self.registration = registration
    self.previewKey = previewKey
    self.pairingKeyID = pairingKeyID ?? previewKey?.id
  }
}

// MARK: - Relay registrations (TAM-147)

public extension DeviceStore {
  /// Stores a device's relay registration (TAM-147) and forgets its APNs token, so in relay mode this host keeps no
  /// token at all. A handle belongs to one device. Returns the registration it replaced, so the caller can delete
  /// that one at the relay.
  @discardableResult
  func setPushRelay(_ registration: PushRelayRegistration, deviceId: String) throws -> PushRelayRegistration? {
    try withStoreLock {
      guard registration.isValid else { throw DeviceStoreError.invalidPushToken }
      var devices = try loadDevices()
      guard let index = devices.devices.firstIndex(where: { $0.id == deviceId }) else { return nil }
      let before = devices
      let replaced = devices.devices[index].pushRelay
      for other in devices.devices.indices
        where other != index && devices.devices[other].pushRelay?.handle == registration.handle
      {
        devices.devices[other].pushRelay = nil
      }
      devices.devices[index].pushRelay = registration
      devices.devices[index].pushToken = nil
      devices.devices[index].pushEnvironment = nil
      guard devices.devices != before.devices else { return nil }
      try save(devices)
      return replaced?.handle == registration.handle ? nil : replaced
    }
  }

  /// Every device with a relay registration on `origin`.
  func relayTargets(origin: String, includePreview: Bool = true, deviceId: String? = nil) -> [RelayTarget] {
    (try? withStoreLock {
      var file = try loadDevices()
      return file.devices.indices.compactMap { index in
        let device = file.devices[index]
        guard deviceId == nil || deviceId == device.id, let registration = device.pushRelay,
              registration.relay == origin else { return nil }
        let key = includePreview ? try? resolveKey(in: &file, at: index, create: false) : nil
        return RelayTarget(
          deviceId: device.id,
          registration: registration,
          previewKey: key,
          pairingKeyID: file.devices[index].pairingKeyID
        )
      }
    }) ?? []
  }

  /// Forgets a relay registration the relay no longer accepts. The device stays paired and registers again.
  @discardableResult
  func removePushRelay(handle: String) throws -> Bool {
    try withStoreLock {
      var devices = try loadDevices()
      var changed = false
      for index in devices.devices.indices where devices.devices[index].pushRelay?.handle == handle {
        devices.devices[index].pushRelay = nil
        changed = true
      }
      if changed {
        try save(devices)
      }
      return changed
    }
  }
}
