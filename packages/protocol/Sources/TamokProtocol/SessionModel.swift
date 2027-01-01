import Foundation

/// Last observed agent settings, never inferred from the requested switch. Nil fields mean unknown.
public struct SessionModel: Codable, Equatable, Hashable, Sendable {
  public var name: String?
  public var effort: String?
  public var observedAt: Date?
  /// A switch is awaiting agent confirmation; its input may already have reached the terminal.
  public var pendingChange: ModelChange?
  /// A switch the user chose to apply when the agent's turn ends, kept by the host (`scheduleModelSwitch`), and for a
  /// while after, how it ended. Nil from older hosts.
  public var scheduled: ScheduledModelSwitch?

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
  /// The host keeps a `ModelSwitchPlan` for this session and applies it when the agent's turn ends
  /// (`ClientFrame.scheduleModelSwitch`). Advertised whatever the state; older hosts never set it.
  static let scheduleModelSwitch = SessionCapabilities(rawValue: 1 << 23)
}

/// What one tap on the model sheet asks for: a model, an effort, or both. Applied model first, then effort, each
/// confirmed by the agent before the next.
public struct ModelSwitchPlan: Codable, Equatable, Hashable, Sendable {
  public var model: String?
  public var effort: String?

  public init(model: String? = nil, effort: String? = nil) {
    self.model = model
    self.effort = effort
  }

  /// The separate writes, in the order they are typed.
  public var changes: [ModelChange] {
    [model.map { ModelChange(field: .model, value: $0) }, effort.map { ModelChange(field: .effort, value: $0) }]
      .compactMap(\.self)
  }

  public var isEmpty: Bool {
    model == nil && effort == nil
  }

  /// "opus · xhigh", "opus", "xhigh effort".
  public var summary: String {
    switch (model, effort) {
    case let (model?, effort?): "\(model) · \(effort)"
    case let (model?, nil): model
    case let (nil, effort?): "\(effort) effort"
    case (nil, nil): ""
    }
  }
}

/// A switch the host applies once the same agent and conversation are idle with an empty input line. The user's tap
/// on "Switch when this turn ends" is the explicit action; the host drops it when anything else changed, after
/// `ScheduledModelSwitch.lifetime`, or when the user cancels. Nothing is ever typed into a working agent.
public struct ScheduledModelSwitch: Codable, Equatable, Hashable, Sendable {
  public enum Status: String, Codable, Sendable {
    /// Kept until the turn ends.
    case waiting
    /// The turn ended and the host is typing and confirming the commands.
    case applying
    /// Every change was confirmed by the agent.
    case applied
    /// Nothing more will be typed; `message` says why and what, if anything, was applied.
    case dropped

    /// A status from a newer host reads as `dropped`: nothing this app can cancel or wait for.
    public init(from decoder: any Decoder) throws {
      self = try Status(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .dropped
    }
  }

  public static let lifetime: TimeInterval = 15 * 60
  public static let maxMessageCharacters = 200

  public var plan: ModelSwitchPlan
  public var scheduledAt: Date
  public var expiresAt: Date
  public var status: Status
  public var message: String?

  public init(plan: ModelSwitchPlan, scheduledAt: Date, expiresAt: Date, status: Status, message: String? = nil) {
    self.plan = plan
    self.scheduledAt = scheduledAt
    self.expiresAt = expiresAt
    self.status = status
    self.message = message.map { String($0.prefix(Self.maxMessageCharacters)) }
  }

  public var isOpen: Bool {
    status == .waiting || status == .applying
  }
}

public extension SessionSummary {
  func withModel(_ model: SessionModel?) -> SessionSummary {
    var copy = self
    copy.model = model
    return copy
  }
}
