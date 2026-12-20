import Foundation

// MARK: - Pairing (HTTP, before the WebSocket)

/// `POST /v1/pair` body. The one-time code is shown by `tamok-host pair` (QR or text).
public struct PairRequest: Codable, Equatable, Sendable {
  public var code: String
  public var deviceName: String

  public init(code: String, deviceName: String) {
    self.code = code
    self.deviceName = deviceName
  }
}

/// `POST /v1/pair` response. The token goes in the iOS Keychain and in `Authorization: Bearer` on
/// every WebSocket connect. The host stores only a hash of it.
public struct PairResponse: Codable, Equatable, Sendable {
  public var deviceId: String
  public var token: String
  public var hostName: String
  /// This device's push preview key (TAM-30). Nil from hosts that predate it; omitted from the JSON then.
  public var pushKey: PushPreviewKey?

  public init(deviceId: String, token: String, hostName: String, pushKey: PushPreviewKey? = nil) {
    self.deviceId = deviceId
    self.token = token
    self.hostName = hostName
    self.pushKey = pushKey
  }
}

/// First frame from a client. `lastSeq` lets the host replay deltas instead of a full snapshot.
public struct Hello: Codable, Equatable, Sendable {
  public var protocolVersion: Int
  public var deviceId: String
  public var agentSearchVersion: Int?
  public var wantsSizeControl: Bool?
  public var terminalWindow: UUID?
  /// Requests local provider icons once for this authenticated connection.
  public var wantsAgentMarks: Bool?
  /// Asks for `ServerFrame.sessionResources` (TAM-137). The host samples only while a connected client asked.
  public var wantsResources: Bool?
  /// Requests a full groups snapshot on connect (including replay) and after each change.
  public var groupsVersion: Int?
  public var lastSeq: UInt64?

  public init(protocolVersion: Int = ProtocolVersion.current, deviceId: String, lastSeq: UInt64?) {
    self.protocolVersion = protocolVersion
    self.deviceId = deviceId
    self.lastSeq = lastSeq
  }
}

// MARK: - Pairing link (QR code)

/// What `tamok-host pair` puts in its QR code: `tamok://pair?host=<https URL>&code=<one-time code>`. The
/// phone parses it and pairs as if both were typed; nothing else in the code is followed.
public struct PairingLink: Equatable, Sendable {
  public static let scheme = "tamok"
  public static let maxLength = 512

  public var host: String
  public var code: String

  public init(host: String, code: String) {
    self.host = host
    self.code = code
  }

  /// Parses a scanned string. Nil for anything that is not exactly a Tamok pairing link.
  public init?(string: String) {
    guard string.count <= Self.maxLength,
          let components = URLComponents(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
          components.scheme?.lowercased() == Self.scheme, components.host == "pair",
          components.path.isEmpty || components.path == "/"
    else { return nil }
    let items = components.queryItems ?? []
    guard let host = items.first(where: { $0.name == "host" })?.value, !host.isEmpty,
          let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty, code.count <= 128
    else { return nil }
    self.host = host
    self.code = code
  }

  public var string: String {
    var components = URLComponents()
    components.scheme = Self.scheme
    components.host = "pair"
    components.queryItems = [URLQueryItem(name: "host", value: host), URLQueryItem(name: "code", value: code)]
    return components.string ?? "\(Self.scheme)://pair"
  }
}
