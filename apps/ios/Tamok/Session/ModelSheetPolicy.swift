import Foundation
import TamokClient
import TamokProtocol

/// Pure rules for the one-page model and effort sheet. The user picks a model, an effort, or both; one tap applies
/// what changed, model first. Never enables typing into a busy, read-only or permission-blocked session: a busy agent
/// gets "Switch when this turn ends" (a host that keeps the plan) or, for Codex, an explicit interrupt.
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
    /// The host keeps the plan and types it when the same agent and conversation are idle with an empty input line.
    case afterTurn
  }

  /// Only what differs from the current settings, in the order it is typed.
  let plan: ModelSwitchPlan
  let primary: Action
  /// A second choice next to the primary one (Codex while working: switch after the turn, or interrupt now).
  let secondary: Action
  let readOnlyMessage: String?
  /// The agent is busy and the host can keep the plan: the sheet offers "Switch when this turn ends".
  var offersAfterTurn = false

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
    if session.model?.pendingChange != nil || session.model?.scheduled?.isOpen == true {
      return blocked(nil, plan: plan)
    }
    let ready = !plan.isEmpty && input.isLive && input.hasClient && !input.isSending
    let idle = session.state == .idle || session.state == .needsYou(reason: .input)
    let canSchedule = session.capabilities.contains(.scheduleModelSwitch)
    if idle {
      return idlePolicy(session, plan: plan, ready: ready, canSchedule: canSchedule)
    }
    let working = session.state == .working
    if agent == "codex", working {
      return Self(
        plan: plan,
        primary: ready && canSchedule ? .afterTurn : .none,
        secondary: ready ? .interruptAndSwitch : .none,
        readOnlyMessage: nil,
        offersAfterTurn: canSchedule
      )
    }
    guard canSchedule else {
      return blocked(
        working
          ? "Wait until the agent finishes its current turn before switching model or effort."
          : "Wait for the agent's input prompt before switching model or effort.",
        plan: plan
      )
    }
    return Self(
      plan: plan, primary: ready ? .afterTurn : .none, secondary: .none, readOnlyMessage: nil, offersAfterTurn: true
    )
  }

  /// The selection minus what already is current. A Claude alias is current when the running model is that family.
  /// A Codex session switches through its own protocol; the others need the host to offer the idle switch. Without it,
  /// the host is holding back because the terminal still reports work, and it can keep the switch until that ends.
  private static func idlePolicy(
    _ session: SessionSummary,
    plan: ModelSwitchPlan,
    ready: Bool,
    canSchedule: Bool
  ) -> Self {
    if session.agent == "codex" || session.capabilities.contains(.switchModel) {
      return Self(plan: plan, primary: ready ? .switchNow : .none, secondary: .none, readOnlyMessage: nil)
    }
    guard canSchedule else {
      return blocked("Live model switching is unavailable on this host for this session.", plan: plan)
    }
    return Self(
      plan: plan, primary: ready ? .afterTurn : .none, secondary: .none, readOnlyMessage: nil, offersAfterTurn: true
    )
  }

  /// A row marked Current is not a change: `/model opus` on claude-opus-5-5 changes nothing the host could confirm. A
  /// model typed under "Other…" is compared exactly, so `opus` there moves claude-opus-4-6 to the latest Opus. Codex
  /// resets effort to the new model's default, so an effort picked with a model is kept even if it is current.
  static func changedPlan(_ input: Input, current: ComposerModelLabel, agent: String) -> ModelSwitchPlan {
    let model = input.model.flatMap { value -> String? in
      let valid = agent == "gemini" ? ModelChange.validStrictName(value) : ModelChange.validName(value)
      let unchanged = input.customModel ? value == current.identifier : isCurrent(
        model: value,
        current: current.identifier
      )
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
