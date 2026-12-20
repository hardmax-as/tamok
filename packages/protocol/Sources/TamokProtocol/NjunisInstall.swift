import Foundation

// MARK: - Verified Njunis installation and capture setup (TAM-152)

/// Pinned public release constants for Njunis (Hardmax AS).
public enum NjunisInstallConstants {
  public static let bundleIdentifier = "no.hardmax.njunis"
  public static let teamIdentifier = "QS22KUQ4QT"
  public static let allowedReleaseHost = "releases.njunis.app"
  public static let manifestURLString = "https://releases.njunis.app/latest.json"
  public static let setupCaptureURLString = "njunis://setup-capture"
  public static let codeRequirement = #"anchor apple generic and certificate leaf[subject.OU] = "QS22KUQ4QT""#
  public static let maxManifestBytes = 64 * 1024
  public static let maxArchiveBytes = 250 * 1024 * 1024
  public static let maxHealthzBytes = 64 * 1024
}

/// Public schema-1 release manifest served at `https://releases.njunis.app/latest.json`.
public struct NjunisReleaseManifest: Codable, Equatable, Sendable {
  public enum ValidationError: Error, Equatable, Sendable {
    case unsupportedSchema(Int)
    case unsupportedPlatform(String)
    case unsupportedArchitecture(expected: String, actual: String)
    case unsupportedOSVersion(required: String, current: String)
    case untrustedTeam(String)
    case untrustedURL(String)
    case invalidSize(Int)
    case invalidSHA256
    case invalidVersion(String)

    public var userMessage: String {
      switch self {
      case .unsupportedSchema:
        "This Tamok version does not recognize the Njunis release manifest."
      case .unsupportedPlatform:
        "Njunis is available for macOS (Apple silicon)."
      case .unsupportedArchitecture:
        "Njunis requires a Mac with Apple silicon."
      case let .unsupportedOSVersion(required, _):
        "Njunis requires macOS \(required) or later."
      case .untrustedTeam:
        "The Njunis release manifest failed publisher verification."
      case .untrustedURL:
        "The Njunis release manifest points to an untrusted download URL."
      case .invalidSize:
        "The Njunis release manifest reports an invalid download size."
      case .invalidSHA256:
        "The Njunis release manifest has an invalid SHA-256 checksum."
      case .invalidVersion:
        "The Njunis release manifest reports an invalid version."
      }
    }
  }

  public var schema: Int
  public var version: String
  public var channel: String
  public var platform: String
  public var arch: String
  public var url: String
  public var size: Int
  public var sha256: String
  public var minimumSystemVersion: String
  public var teamId: String
  public var publishedAt: String

  public init(
    schema: Int,
    version: String,
    channel: String,
    platform: String,
    arch: String,
    url: String,
    size: Int,
    sha256: String,
    minimumSystemVersion: String,
    teamId: String,
    publishedAt: String
  ) {
    self.schema = schema
    self.version = version
    self.channel = channel
    self.platform = platform
    self.arch = arch
    self.url = url
    self.size = size
    self.sha256 = sha256
    self.minimumSystemVersion = minimumSystemVersion
    self.teamId = teamId
    self.publishedAt = publishedAt
  }

  /// Validates the manifest against pinned origin, Team ID, architecture, and macOS floor.
  public func validate(
    currentOSVersion: String,
    architecture: String
  ) throws(ValidationError) -> URL {
    guard schema == 1 else { throw .unsupportedSchema(schema) }
    guard platform == "macos" else { throw .unsupportedPlatform(platform) }
    guard arch == "arm64", architecture == "arm64" else {
      throw .unsupportedArchitecture(expected: arch, actual: architecture)
    }
    guard teamId == NjunisInstallConstants.teamIdentifier else {
      throw .untrustedTeam(teamId)
    }
    guard Self.isSafeVersion(version) else {
      throw .invalidVersion(version)
    }
    guard (1 ... NjunisInstallConstants.maxArchiveBytes).contains(size) else {
      throw .invalidSize(size)
    }
    guard Self.isValidSHA256Hex(sha256) else {
      throw .invalidSHA256
    }
    guard Self.isOSVersion(currentOSVersion, atLeast: minimumSystemVersion) else {
      throw .unsupportedOSVersion(required: minimumSystemVersion, current: currentOSVersion)
    }
    guard let archiveURL = Self.validatedDownloadURL(url) else {
      throw .untrustedURL(url)
    }
    return archiveURL
  }

  /// Accepts only HTTPS `.dmg` URLs directly on `releases.njunis.app` with no path traversal, query, or fragment.
  public static func validatedDownloadURL(_ raw: String) -> URL? {
    guard let components = URLComponents(string: raw),
          components.scheme?.lowercased() == "https",
          components.host?.lowercased() == NjunisInstallConstants.allowedReleaseHost,
          components.user == nil,
          components.password == nil,
          components.port == nil,
          components.query == nil,
          components.fragment == nil
    else { return nil }
    let path = components.path
    guard path.hasPrefix("/"),
          path.hasSuffix(".dmg"),
          !path.contains(".."),
          !path.contains("\\"),
          !path.contains("//"),
          path.count > 5,
          path.count <= 256
    else { return nil }
    return components.url
  }

  public static func isValidSHA256Hex(_ value: String) -> Bool {
    guard value.utf8.count == 64 else { return false }
    return value.utf8.allSatisfy { byte in
      (48 ... 57).contains(byte) || (65 ... 70).contains(byte) || (97 ... 102).contains(byte)
    }
  }

  private static func isSafeVersion(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 64 else { return false }
    return value.unicodeScalars.allSatisfy { scalar in
      (48 ... 57).contains(scalar.value)
        || (65 ... 90).contains(scalar.value)
        || (97 ... 122).contains(scalar.value)
        || scalar == "." || scalar == "-" || scalar == "+"
    }
  }

  /// Compares dotted numeric OS versions (`14.8.7` vs `26.0.0`). Returns false if either cannot be parsed.
  public static func isOSVersion(_ current: String, atLeast required: String) -> Bool {
    guard let lhs = parseVersionParts(current), let rhs = parseVersionParts(required) else { return false }
    let count = max(lhs.count, rhs.count)
    for index in 0 ..< count {
      let left = index < lhs.count ? lhs[index] : 0
      let right = index < rhs.count ? rhs[index] : 0
      if left != right {
        return left > right
      }
    }
    return true
  }

  private static func parseVersionParts(_ raw: String) -> [Int]? {
    let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
    guard !parts.isEmpty, parts.count <= 4 else { return nil }
    var values: [Int] = []
    values.reserveCapacity(parts.count)
    for part in parts {
      guard !part.isEmpty, let number = Int(part), number >= 0 else { return nil }
      values.append(number)
    }
    return values
  }
}

/// Capture hook status reported by Njunis's unauthenticated `GET /healthz`.
public struct NjunisCaptureStatus: Codable, Equatable, Hashable, Sendable {
  public enum HookState: String, Codable, Equatable, Hashable, Sendable {
    case installed
    case other
    case missing
    case absent
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = HookState(rawValue: raw) ?? .unknown
    }
  }

  public var claudeHooks: HookState
  public var codex: Bool?
  public var cursorHooks: HookState?
  public var antigravity: Bool?

  public init(
    claudeHooks: HookState,
    codex: Bool? = nil,
    cursorHooks: HookState? = nil,
    antigravity: Bool? = nil
  ) {
    self.claudeHooks = claudeHooks
    self.codex = codex
    self.cursorHooks = cursorHooks
    self.antigravity = antigravity
  }
}

/// Decoded subset of Njunis's unauthenticated `GET http://127.0.0.1:41920/healthz`.
public struct NjunisHealthzResponse: Codable, Equatable, Sendable {
  public var apiVersion: Int?
  public var version: String?
  public var capture: NjunisCaptureStatus?

  public init(apiVersion: Int? = nil, version: String? = nil, capture: NjunisCaptureStatus? = nil) {
    self.apiVersion = apiVersion
    self.version = version
    self.capture = capture
  }

  /// True only when `/healthz` explicitly confirms Njunis's Claude Code hooks are installed.
  public var isClaudeCaptureInstalled: Bool {
    capture?.claudeHooks == .installed
  }
}

/// Progress and state of Njunis installation and capture setup on a host (TAM-152).
public struct NjunisInstallProgress: Codable, Equatable, Hashable, Sendable {
  public enum Phase: String, Codable, Equatable, Hashable, Sendable {
    case idle
    case checking
    case downloading
    case verifying
    case installing
    case awaitingSetup
    case connected
    case failed
    case unsupported
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Phase(rawValue: raw) ?? .unknown
    }
  }

  public var phase: Phase
  public var appInstalled: Bool
  public var daemonReachable: Bool
  public var claudeHooksInstalled: Bool
  public var integrationEnabled: Bool
  public var version: String?
  public var message: String?
  public var updatedAt: Date

  public init(
    phase: Phase,
    appInstalled: Bool,
    daemonReachable: Bool,
    claudeHooksInstalled: Bool,
    integrationEnabled: Bool,
    version: String? = nil,
    message: String? = nil,
    updatedAt: Date
  ) {
    self.phase = phase
    self.appInstalled = appInstalled
    self.daemonReachable = daemonReachable
    self.claudeHooksInstalled = claudeHooksInstalled
    self.integrationEnabled = integrationEnabled
    self.version = version
    self.message = message
    self.updatedAt = updatedAt
  }

  public var isInProgress: Bool {
    switch phase {
    case .checking, .downloading, .verifying, .installing: true
    default: false
    }
  }
}
