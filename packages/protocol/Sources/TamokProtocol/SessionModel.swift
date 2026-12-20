import Foundation

/// Last observed agent settings, never inferred from the requested switch. Nil fields mean unknown.
public struct SessionModel: Codable, Equatable, Hashable, Sendable {
  public var name: String?
  public var effort: String?
  public var observedAt: Date?
  /// A switch is awaiting agent confirmation; its input may already have reached the terminal.
  public var pendingChange: ModelChange?

  public init(name: String? = nil, effort: String? = nil, observedAt: Date? = nil) {
    self.name = name
    self.effort = effort
    self.observedAt = observedAt
  }
}

/// Exactly one setting per explicit tap. Interrupt is a separate, explicit choice in the sheet.
public struct ModelChange: Codable, Equatable, Hashable, Sendable {
  public enum Field: String, Codable, CaseIterable, Sendable {
    case model
    case effort
  }

  public var field: Field
  public var value: String
  public var interrupt: Bool

  public init(field: Field, value: String, interrupt: Bool = false) {
    self.field = field
    self.value = value
    self.interrupt = interrupt
  }

  public static let maxNameBytes = 128

  public static func validName(_ value: String) -> Bool {
    validIdentifier(value, allowColon: true)
  }

  /// Strict identifier check for agents whose `/model` input accepts only ASCII alphanumerics and
  /// `-`, `.`, `_`, `/` (no colons, whitespace, control characters or path-traversal segments).
  public static func validStrictName(_ value: String) -> Bool {
    validIdentifier(value, allowColon: false)
  }

  private static func validIdentifier(_ value: String, allowColon: Bool) -> Bool {
    guard !value.isEmpty, value.utf8.count <= maxNameBytes,
          let first = value.utf8.first, asciiAlphanumeric(first),
          !value.hasSuffix("/"), !value.contains("//"), !value.contains("..")
    else { return false }
    return value.utf8.allSatisfy { byte in
      asciiAlphanumeric(byte)
        || byte == 45 || byte == 46 || byte == 47 || byte == 95
        || (allowColon && byte == 58)
    }
  }

  private static func asciiAlphanumeric(_ byte: UInt8) -> Bool {
    (48 ... 57).contains(byte) || (65 ... 90).contains(byte) || (97 ... 122).contains(byte)
  }

  public static func models(for agent: String) -> [String] {
    switch agent {
    case "claude": ["opus", "sonnet", "haiku"]
    case "codex": ["gpt-6-astra", "gpt-6-sol", "gpt-6-luna"]
    case "gemini": ["gemini-4-neon", "gemini-4-carbon", "gemini-4-hydrogen", "gemini-pro-orchestrator"]
    default: []
    }
  }

  public static func efforts(for agent: String) -> [String] {
    switch agent {
    case "claude": ["low", "medium", "high", "xhigh", "max"]
    case "codex": ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
    case "gemini": ["none", "low", "medium", "high", "xhigh", "max"]
    default: []
    }
  }

  public func matches(_ observed: SessionModel) -> Bool {
    guard field == .model else {
      return observed.effort == value
    }
    guard let name = observed.name else { return false }
    if name == value {
      return true
    }
    if ["opus", "sonnet", "haiku"].contains(value),
       name.hasPrefix("claude-\(value)-") || name == "claude-\(value)"
    {
      return true
    }
    if let effort = observed.effort, value == "\(name)-\(effort)" {
      return true
    }
    return false
  }
}

public extension SessionCapabilities {
  /// The host can dispatch an explicit live model switch for this session right now (supported
  /// agent, writable transport, no pending permission, and idle/waiting-for-input state).
  static let switchModel = SessionCapabilities(rawValue: 1 << 20)
}

public extension SessionSummary {
  func withModel(_ model: SessionModel?) -> SessionSummary {
    var copy = self
    copy.model = model
    return copy
  }
}
