import Foundation
import TamokProtocol

// MARK: - Push frames

extension ClientConnection {
  func handlePush(_ frame: ClientFrame) async {
    switch frame {
    case let .liveActivityToken(token, environment, active):
      await registerActivity(token, environment: environment, active: active)
    case .registerPushToken where server.config.pushRelay:
      // Relay mode keeps no APNs token (TAM-147). Only an app that predates the relay sends one here; it is
      // dropped unread and never stored or logged.
      FileHandle.standardError.write(Data("push: ignored a direct push token (relay mode; update the app)\n".utf8))
    case let .registerPushToken(token, environment):
      if let error = await Self.registerPushToken(token, environment, deviceId: deviceId, devices: server.devices) {
        outbox.yield(.error(error))
      } else {
        await sendPushKey()
      }
    case let .registerPushRelay(registration):
      if let error = await registerPushRelay(registration) {
        outbox.yield(.error(error))
      } else {
        await sendPushKey()
      }
    case let .viewing(sessionID, focusedTerminal):
      await server.presence.report(
        device: deviceId, connection: id, sessionID: sessionID, focusedTerminal: focusedTerminal
      )
    case let .requestTestPush(requestId):
      await requestTestPush(requestId: String(requestId.prefix(128)))
    default:
      break
    }
  }

  private func registerActivity(_ token: String, environment: PushEnvironment, active: Bool) async {
    guard !server.config.pushRelay else { return }
    do {
      try await server.devices.setActivityToken(token, environment: environment, active: active, deviceID: deviceId)
      await server.push?.activityRegistrationChanged()
    } catch {
      outbox.yield(.error(WireError(code: .refused, message: "Could not register the Live Activity.")))
    }
  }

  /// TAM-30: the device's preview key, created now for a device paired before TAM-30. Only this authenticated
  /// device's own socket gets it; it is never logged.
  private func sendPushKey() async {
    do {
      if let key = try await server.devices.pushPreviewKey(deviceId: deviceId) {
        outbox.yield(.pushKey(key))
      }
    } catch {
      outbox.yield(.error(WireError(code: .adapterFailed, message: "Push preview key unavailable")))
    }
  }

  /// The route this host announces after `hello`: only in relay mode (TAM-147), with whether it already holds a
  /// registration from this device for its relay.
  func pushRoute() async -> PushRoute? {
    guard server.config.pushRelay else { return nil }
    let origin = server.config.pushRelayOrigin
    let held = await server.devices.relayTargets(origin: origin, includePreview: false, deviceId: deviceId)
    return PushRoute(mode: .relay, relay: origin, registered: !held.isEmpty)
  }

  /// Stores this device's relay registration. Only in relay mode, only for this host's relay. The registration it
  /// replaces is deleted at the relay when this run has a relay sender.
  private func registerPushRelay(_ registration: PushRelayRegistration) async -> WireError? {
    guard server.config.pushRelay else {
      return WireError(code: .notSupported, message: "This Mac sends notifications directly, not through the relay")
    }
    guard registration.isValid else {
      return WireError(code: .notSupported, message: "The push relay registration is not valid")
    }
    guard registration.relay == server.config.pushRelayOrigin else {
      return WireError(code: .notSupported, message: "This phone registered with a different push relay than this Mac")
    }
    do {
      let replaced = try await server.devices.setPushRelay(registration, deviceId: deviceId)
      if let replaced, let relay = server.pushRelay {
        await relay.unregister(replaced)
      }
      return nil
    } catch {
      return WireError(code: .adapterFailed, message: "Could not store the push relay registration")
    }
  }

  /// One test push to this device only: push must be on, the device still paired; rate-limited by the
  /// notifier, audited here, answered with one `writeResult`.
  private func requestTestPush(requestId: String) async {
    let result: WireError? = if await !(server.devices.contains(id: deviceId)) {
      WireError(code: .unauthorized, message: "This device was unpaired")
    } else if let push = server.push {
      await push.sendTest(toDevice: deviceId)
    } else {
      WireError(
        code: .notSupported,
        message: "Push is off on this host. Turn it on in Settings → Notifications and restart tamok-host."
      )
    }
    let entry = AuditEntry(
      time: Date(),
      deviceId: deviceId,
      sessionId: "",
      kind: .testPush,
      byteCount: 0,
      result: result?.code.rawValue ?? "ok"
    )
    try? await server.audit.append(entry)
    outbox.yield(.writeResult(requestId: requestId, error: result))
  }

  /// Stores a device's APNs token (also while push is off, so turning push on later needs no new
  /// registration). Returns the error frame to send, or nil.
  static func registerPushToken(
    _ token: String,
    _ environment: PushEnvironment,
    deviceId: String,
    devices: DeviceStore
  ) async -> WireError? {
    do {
      try await devices.setPushToken(token, environment: environment, deviceId: deviceId)
      return nil
    } catch DeviceStoreError.invalidPushToken {
      return WireError(code: .notSupported, message: "Push token must be hex, at most 200 characters")
    } catch {
      return WireError(code: .adapterFailed, message: "Could not store the push token")
    }
  }
}
