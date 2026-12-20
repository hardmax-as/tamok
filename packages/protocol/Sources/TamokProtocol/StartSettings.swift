import Foundation

public struct StartModelOption: Codable, Equatable, Sendable {
  public var name: String
  public var efforts: [String]

  public init(name: String, efforts: [String]) {
    self.name = name
    self.efforts = efforts
  }
}

/// How much a new agent may do without asking. Only modes that keep every approval visible on the phone: no mode that
/// skips approvals or the sandbox is offered. The app shows the picker only for a host that lists the modes in
/// `StartOptions.permissionModes`; an older host would ignore an unknown setting.
public enum StartPermission: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
  /// Claude Code plans and asks before it changes anything (`--permission-mode plan`).
  case plan
  /// Claude Code edits files without asking and still asks before commands (`--permission-mode acceptEdits`).
  case acceptEdits
  /// Codex runs commands in a read-only sandbox and asks when it needs more (`-s read-only -a on-request`).
  case readOnly
  /// Codex may write inside the workspace and asks for anything else (`-s workspace-write -a on-request`).
  case workspaceWrite

  /// The modes each agent offers, verified against claude 2.1.337 and codex-cli 0.173.0
  /// (docs/versions/2026-12-06-start-permission-modes.md).
  public static func choices(for agent: StartAgent) -> [StartPermission] {
    switch agent {
    case .claude: [.plan, .acceptEdits]
    case .codex: [.readOnly, .workspaceWrite]
    case .opencode, .pi: []
    }
  }

  public var arguments: [String] {
    switch self {
    case .plan: ["--permission-mode", "plan"]
    case .acceptEdits: ["--permission-mode", "acceptEdits"]
    case .readOnly: ["--sandbox", "read-only", "--ask-for-approval", "on-request"]
    case .workspaceWrite: ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"]
    }
  }
}

/// The separate configured-start frame lets older hosts refuse these settings before creating a session.
public struct StartSettings: Codable, Equatable, Sendable {
  public var model: String?
  public var effort: String?
  /// Nil keeps the agent's own default.
  public var permission: StartPermission?

  public init(model: String? = nil, effort: String? = nil, permission: StartPermission? = nil) {
    self.model = model
    self.effort = effort
    self.permission = permission
  }

  public func supported(for agent: StartAgent, by options: [StartModelOption]) -> Bool {
    if let permission, !StartPermission.choices(for: agent).contains(permission) {
      return false
    }
    guard let model else { return effort == nil }
    guard ModelChange.models(for: agent.rawValue).contains(model),
          let option = options.first(where: { $0.name == model }) else { return false }
    guard let effort else { return true }
    return ModelChange.efforts(for: agent.rawValue).contains(effort) && option.efforts.contains(effort)
  }

  /// Used by the command preview and by the host after validation.
  public func arguments(for agent: StartAgent) -> [String] {
    var args = model.map { ["--model", $0] } ?? []
    if let effort {
      switch agent {
      case .claude: args += ["--effort", effort]
      case .pi: args += ["--thinking", effort]
      case .codex, .opencode: args += ["-c", "model_reasoning_effort=\"\(effort)\""]
      }
    }
    return args + (permission?.arguments ?? [])
  }
}
