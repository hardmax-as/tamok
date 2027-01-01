import Foundation
import TamokClient
import TamokProtocol

/// Pure rules for the one-page model and effort sheet. The user picks a model, an effort, or both; one tap applies
/// what changed, model first. Never enables typing into a busy, read-only or permission-blocked session, and never
/// without the host's `.switchModel` (what its write gate accepts). A busy Codex agent can be interrupted on purpose.
struct ModelSheetPolicy: Equatable, Sendable {
  struct Input: Sendable {
    let session: SessionSummary?
    /// nil keeps the current setting.
    let model: String?
    let effort: String?
    /// The model was typed under "Other…", not picked from the list.
    var customModel = false
    let isLive: Bool
    let hasClient: Bool
    let isSending: Bool
  }

  enum Action: Equatable, Sendable {
    /// Nothing to send: nothing selected, a blocked session, or no connection.
    case none
    case switchNow
    /// Codex only: Esc first, then the commands. Its own confirmation.
    case interruptAndSwitch
  }

  /// Only what differs from the current settings, in the order it is typed.
  let plan: ModelSwitchPlan
  let primary: Action
  /// A second choice next to the primary one (Codex while working: interrupt now).
  let secondary: Action
  let readOnlyMessage: String?

  var canSwitch: Bool {
    primary != .none
  }

  static let supportedAgents: Set = ["claude", "codex", "gemini"]

  static func evaluate(_ input: Input) -> Self {
    guard let session = input.session else { return blocked(nil, plan: ModelSwitchPlan()) }
    let label = ComposerModelLabel(agent: session.agent, model: session.model)
    let plan = changedPlan(input, current: label, agent: session.agent)
    let agent = session.agent
    guard supportedAgents.contains(agent) else {
      return blocked("Model switching is not supported for this agent.", plan: plan)
    }
    if session.pendingPermission != nil || session.isPermissionPending {
      return blocked("Resolve the pending request before switching model or effort.", plan: plan)
    }
    guard session.capabilities.contains(.sendText), session.codexConversationScope == nil else {
      return blocked("This session is read-only. Connect to a writable terminal to switch models.", plan: plan)
    }
    if session.model?.pendingChange != nil {
      return blocked(nil, plan: plan)
    }
    let ready = !plan.isEmpty && input.isLive && input.hasClient && !input.isSending
    let idle = session.state == .idle || session.state == .needsYou(reason: .input)
    if idle {
      // A Codex session switches through its own protocol; the others need the host to offer the idle switch.
      guard agent == "codex" || session.capabilities.contains(.switchModel) else {
        return blocked("Live model switching is unavailable on this host for this session.", plan: plan)
      }
      return Self(plan: plan, primary: ready ? .switchNow : .none, secondary: .none, readOnlyMessage: nil)
    }
    let working = session.state == .working
    if agent == "codex", working {
      return Self(plan: plan, primary: .none, secondary: ready ? .interruptAndSwitch : .none, readOnlyMessage: nil)
    }
    return blocked(
      working
        ? "Wait until the agent finishes its current turn before switching model or effort."
        : "Wait for the agent's input prompt before switching model or effort.",
      plan: plan
    )
  }

  /// A row marked Current is not a change: `/model opus` on claude-opus-5-5 changes nothing the host could confirm. A
  /// model typed under "Other…" is compared exactly, so `opus` there moves claude-opus-4-6 to the latest Opus. Codex
  /// resets effort to the new model's default, so an effort picked with a model is kept even if it is current.
  static func changedPlan(_ input: Input, current: ComposerModelLabel, agent: String) -> ModelSwitchPlan {
    let model = input.model.flatMap { value -> String? in
      let valid = agent == "gemini" ? ModelChange.validStrictName(value) : ModelChange.validName(value)
      let unchanged = input.customModel
        ? value == current.identifier : isCurrent(model: value, current: current.identifier)
      guard valid, !unchanged else { return nil }
      return value
    }
    let keepsEffort = agent == "codex" && model != nil
    let effort = input.effort.flatMap { value -> String? in
      guard ModelChange.efforts(for: agent).contains(value), value != current.effort || keepsEffort else { return nil }
      return value
    }
    return ModelSwitchPlan(model: model, effort: effort)
  }

  /// The "Current" badge: the alias of the running model's family counts.
  static func isCurrent(model option: String, current: String?) -> Bool {
    guard let current else { return false }
    return ModelChange(field: .model, value: option).matches(SessionModel(name: current))
  }

  /// Whether the selection is invalid text (a custom model the user is still typing), as opposed to unchanged.
  static func hasInvalidModel(_ value: String?, agent: String) -> Bool {
    guard let value else { return false }
    return !(agent == "gemini" ? ModelChange.validStrictName(value) : ModelChange.validName(value))
  }

  static func footer(agent: String) -> String {
    switch agent {
    case "codex":
      "Applies to this session only. Choosing a model also selects its default effort, so a new effort is sent "
        + "after the model."
    case "claude":
      "Sends /model, then /effort, to the idle session. Claude Code also saves them as its default for new sessions."
    case "gemini":
      "Sends /model, then /effort, to the idle session. Each change must be confirmed before the next."
    default:
      "Each change must be confirmed before the next."
    }
  }

  private static func blocked(_ message: String?, plan: ModelSwitchPlan) -> Self {
    Self(plan: plan, primary: .none, secondary: .none, readOnlyMessage: message)
  }
}

/// What one tap on the sheet sends: a model, an effort, or both, model first. Each is its own `ModelChange`.
struct ModelSwitchPlan: Equatable, Hashable, Sendable {
  var model: String?
  var effort: String?

  /// The separate writes, in the order they are typed.
  var changes: [ModelChange] {
    [model.map { ModelChange(field: .model, value: $0) }, effort.map { ModelChange(field: .effort, value: $0) }]
      .compactMap(\.self)
  }

  var isEmpty: Bool {
    model == nil && effort == nil
  }
}
