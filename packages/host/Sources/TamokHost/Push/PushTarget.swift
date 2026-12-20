import TamokProtocol

/// Where one push goes: a device's APNs token and the environment its build registered in.
public struct PushTarget: Equatable, Sendable {
  public var deviceId: String
  public var token: String
  public var environment: PushEnvironment
  /// Public key identifier committed at pairing, available while the Keychain is locked.
  public var pairingKeyID: String?
  /// Seals this device's optional preview.
  public var previewKey: PushPreviewKey?

  public init(
    deviceId: String,
    token: String,
    environment: PushEnvironment,
    previewKey: PushPreviewKey? = nil,
    pairingKeyID: String? = nil
  ) {
    self.deviceId = deviceId
    self.token = token
    self.environment = environment
    self.previewKey = previewKey
    self.pairingKeyID = pairingKeyID ?? previewKey?.id
  }
}
