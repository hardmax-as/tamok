import Foundation
import TamokProtocol

/// The outcome of one push to one device.
public struct PushResult: Equatable, Sendable {
  public var deviceId: String
  public var environment: PushEnvironment
  public var delivery: APNsDelivery
  /// Sent through the push relay (TAM-147) rather than to APNs directly.
  public var viaRelay = false

  /// For logs: the environment, the route and the status, nothing else.
  public var summary: String {
    (viaRelay ? "relay " : "") + environment.rawValue + " " + delivery.summary
  }
}

/// Sends one alert to every registered device, each by its own route: APNs directly with this host's key
/// (`client`), or the Hardmax push relay with the device's relay registration (`relay`, TAM-147). Forgets the
/// tokens APNs rejects and the registrations the relay no longer accepts.
public struct PushSender: Sendable {
  public let devices: DeviceStore
  public let client: APNsClient?
  public let relay: PushRelaySender?

  public init(devices: DeviceStore, client: APNsClient) {
    self.init(devices: devices, client: client, relay: nil)
  }

  public init(devices: DeviceStore, client: APNsClient?, relay: PushRelaySender?) {
    self.devices = devices
    self.client = client
    self.relay = relay
  }

  /// Sends the same APNs payload to every device with a direct token (or only those in `environments`).
  public func broadcast(
    payload: Data,
    collapseID: String?,
    environments: Set<PushEnvironment>? = nil
  ) async -> [PushResult] {
    var results: [PushResult] = []
    for target in await apnsTargets(includePreview: false) where environments?.contains(target.environment) ?? true {
      await results.append(send(payload: payload, to: target, collapseID: collapseID))
    }
    return results
  }

  /// Sends `message` to every device (or only those in `environments`), with the preview sealed for each
  /// device's own key (TAM-30).
  public func broadcast(
    _ message: PushMessage,
    collapseID: String?,
    environments: Set<PushEnvironment>? = nil
  ) async -> [PushResult] {
    let includePreview = message.preview != nil
    var results: [PushResult] = []
    for target in await apnsTargets(includePreview: includePreview)
      where environments?.contains(target.environment) ?? true
    {
      guard let payload = message.payload(for: target.previewKey, pairingKeyID: target.pairingKeyID) else { continue }
      await results.append(send(
        payload: payload,
        to: target,
        collapseID: collapseID,
        priority: message.apnsPriority,
        pushType: message.apnsPushType
      ))
    }
    for target in await relayTargets(includePreview: includePreview)
      where environments?.contains(target.registration.environment) ?? true
    {
      if let result = await sendRelay(message, to: target) {
        results.append(result)
      }
    }
    return results
  }

  /// Sends one message to one device only. Nil when that device has no registered token or relay registration.
  public func send(_ message: PushMessage, toDevice deviceID: String) async -> PushResult? {
    let includePreview = message.preview != nil
    if let target = await apnsTargets(includePreview: includePreview, deviceId: deviceID).first,
       let payload = message.payload(for: target.previewKey, pairingKeyID: target.pairingKeyID)
    {
      return await send(
        payload: payload, to: target, collapseID: nil, priority: message.apnsPriority, pushType: message.apnsPushType
      )
    }
    if let target = await relayTargets(includePreview: includePreview, deviceId: deviceID).first {
      return await sendRelay(message, to: target)
    }
    return nil
  }

  private func apnsTargets(includePreview: Bool, deviceId: String? = nil) async -> [PushTarget] {
    guard client != nil else { return [] }
    return await devices.pushTargets(includePreview: includePreview, deviceId: deviceId)
  }

  private func relayTargets(includePreview: Bool, deviceId: String? = nil) async -> [RelayTarget] {
    guard let relay else { return [] }
    return await devices.relayTargets(origin: relay.origin, includePreview: includePreview, deviceId: deviceId)
  }

  private func send(
    payload: Data,
    to target: PushTarget,
    collapseID: String?,
    priority: String = "10",
    pushType: String = "alert"
  ) async -> PushResult {
    guard let client else {
      return PushResult(deviceId: target.deviceId, environment: target.environment, delivery: .noCredentials)
    }
    let delivery = await client.send(
      payload: payload,
      deviceToken: target.token,
      environment: target.environment,
      collapseID: collapseID,
      priority: priority,
      pushType: pushType
    )
    if case .tokenRejected = delivery {
      _ = try? await devices.removePushToken(target.token)
    }
    return PushResult(deviceId: target.deviceId, environment: target.environment, delivery: delivery)
  }

  /// The relay sets the collapse id from the session reference itself, so none is passed.
  private func sendRelay(_ message: PushMessage, to target: RelayTarget) async -> PushResult? {
    guard let relay,
          let body = message.relayBody(for: target.previewKey, pairingKeyID: target.pairingKeyID) else { return nil }
    let delivery = await relay.push(body, with: target.registration)
    if case .tokenRejected = delivery {
      _ = try? await devices.removePushRelay(handle: target.registration.handle)
    }
    return PushResult(
      deviceId: target.deviceId, environment: target.registration.environment, delivery: delivery, viaRelay: true
    )
  }
}
