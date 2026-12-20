import Foundation

// MARK: - Explicit Click-to-Tunnel Loopback TCP Forwarding (TAM-245)

/// Hard bounds and loopback-only allow-list for `/v1/tunnels/tcp` port forwarding (`TAM-245`).
/// Tunnels open ONLY on explicit user click/tap and ONLY to loopback targets (`127.0.0.1` or `::1`).
public enum PortForwardLimits {
  /// Maximum simultaneous active TCP tunnel WebSockets per paired device.
  public static let maxConcurrentTunnelsPerDevice = 8
  /// Maximum payload size of a single WebSocket binary data chunk on `/v1/tunnels/tcp`.
  public static let maxFrameBytes = 64 * 1024
  /// Maximum JSON handshake request size in bytes.
  public static let maxHandshakeBytes = 4 * 1024
  /// Maximum length of the optional `sessionId` audit/display tag.
  public static let maxSessionIDCharacters = 256
  /// Valid TCP port range.
  public static let validPortRange = 1 ... 65535
  /// Strictly numeric loopback IP targets permitted on the host (never hostnames, wildcards, or LAN/public IPs).
  public static let allowedTargetHosts: Set<String> = ["127.0.0.1", "::1"]
  /// Default idle disconnect window when neither side sends TCP bytes.
  public static let defaultIdleTimeoutSeconds = 300
}

/// First frame sent by an authenticated client after upgrading `/v1/tunnels/tcp` (`TAM-245`).
public struct PortForwardRequest: Codable, Equatable, Hashable, Sendable {
  /// Numeric loopback host on the remote Mac (`"127.0.0.1"` or `"::1"` ONLY).
  public var host: String
  /// Remote TCP port (`1...65535`).
  public var port: Int
  /// Optional session ID associated with the port chip the user clicked.
  public var sessionId: String?

  public init(host: String = "127.0.0.1", port: Int, sessionId: String? = nil) {
    self.host = host
    self.port = port
    self.sessionId = sessionId
  }

  /// Returns a strictly validated loopback request, or `nil` if `host` is not `"127.0.0.1"` / `"::1"`,
  /// `port` is outside `1...65535`, or `sessionId` contains control characters or exceeds the cap.
  public func validated() -> PortForwardRequest? {
    let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
    guard PortForwardLimits.allowedTargetHosts.contains(trimmedHost),
          PortForwardLimits.validPortRange.contains(port)
    else { return nil }
    var cleanSession: String?
    if let sessionId {
      let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty,
            trimmed.count <= PortForwardLimits.maxSessionIDCharacters,
            !trimmed.unicodeScalars.contains(where: {
              $0.value < 0x20 || $0.value == 0x7F || (0x80 ... 0x9F).contains($0.value)
            })
      else { return nil }
      cleanSession = trimmed
    }
    return PortForwardRequest(host: trimmedHost, port: port, sessionId: cleanSession)
  }
}

/// Handshake reply sent by the host on `/v1/tunnels/tcp` right before switching to raw binary TCP frames (`TAM-245`).
public struct PortForwardReply: Codable, Equatable, Hashable, Sendable {
  public var ok: Bool
  public var error: String?
  public var targetHost: String?
  public var targetPort: Int?

  public init(ok: Bool, error: String? = nil, targetHost: String? = nil, targetPort: Int? = nil) {
    self.ok = ok
    self.error = error
    self.targetHost = targetHost
    self.targetPort = targetPort
  }
}

/// Fixed WebSocket close reasons for `/v1/tunnels/tcp` — never carry internal errors, host data, or secrets.
public enum PortForwardCloseReason: String, Codable, Equatable, Sendable {
  case invalidTarget = "invalid-target"
  case tunnelLimitReached = "tunnel-limit"
  case connectFailed = "connect-failed"
  case idleTimeout = "idle-timeout"
  case unauthorized
  case peerClosed = "peer-closed"
}
