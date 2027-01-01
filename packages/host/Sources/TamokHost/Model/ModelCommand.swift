import Foundation
import TamokProtocol

/// Live model and effort commands verified against installed CLIs. Never a shell command.
enum ModelCommand {
  static let supportedAgents: Set<String> = ["claude", "codex", "gemini", "opencode"]

  static func supportsLiveSwitch(agent: String) -> Bool {
    supportedAgents.contains(agent)
  }

  /// Advertises `.switchModel` only when the session has a writable transport, a supported agent,
  /// no pending permission prompt, and is idle or waiting for input. `sourceState` is the state the source itself
  /// reports, before hook signals. `requireReady` checks a fresh read of it too, so both must be ready, or the app
  /// would offer a switch the host then refuses (a newer `idle_prompt` hook over a terminal still reporting `working`).
  static func canSwitchLive(_ session: SessionSummary, sourceState: SessionState? = nil) -> Bool {
    supportsLiveSwitch(agent: session.agent)
      && session.capabilities.contains(.sendText)
      && session.codexConversationScope == nil
      && session.pendingPermission == nil
      && !session.isPermissionPending
      && isReady(session.state)
      && sourceState.map(isReady) != false
  }

  /// Whether the host can keep a switch for the end of the turn: an agent whose empty input line the host can verify
  /// (`ModelInputLine`), in a writable terminal. Gemini's is not verified, so it is switched only by a tap. The state
  /// does not matter; the switch itself still waits for `canSwitchLive`.
  static func canSchedule(_ session: SessionSummary) -> Bool {
    ["claude", "codex"].contains(session.agent)
      && session.capabilities.contains(.sendText)
      && session.codexConversationScope == nil
  }

  /// Idle, or waiting for the next message: the only states in which a slash command reaches the agent's prompt.
  static func isReady(_ state: SessionState) -> Bool {
    state == .idle || state == .needsYou(reason: .input)
  }

  static func text(agent: String, change: ModelChange) throws -> String {
    guard ModelChange.validName(change.value) else {
      throw WireError(
        code: .refused,
        message: "Use 1–128 ASCII letters, digits, dots, underscores, slashes, colons or hyphens; "
          + "start with a letter or digit."
      )
    }
    guard supportsLiveSwitch(agent: agent) else {
      throw WireError(code: .notSupported, message: "Model switching is not supported for this agent.")
    }
    if agent == "gemini", !ModelChange.validStrictName(change.value) {
      throw WireError(
        code: .refused,
        message: "Use 1–128 ASCII letters, digits, dots, underscores, slashes or hyphens; "
          + "start with a letter or digit."
      )
    }
    if agent == "opencode", change.field == .effort {
      throw WireError(code: .notSupported, message: "Reasoning effort is not supported for OpenCode.")
    }
    if change.field == .effort, !ModelChange.efforts(for: agent).contains(change.value) {
      throw WireError(code: .refused, message: "That effort level is not supported.")
    }
    switch agent {
    case "codex":
      return change.field == .model ? "/model \(change.value)" : "/model --reasoning=\(change.value)"
    case "claude", "gemini":
      return change.field == .model ? "/model \(change.value)" : "/effort \(change.value)"
    case "opencode":
      guard change.field == .model else {
        throw WireError(code: .notSupported, message: "Reasoning effort is not supported for OpenCode.")
      }
      return change.value
    default:
      throw WireError(code: .notSupported, message: "Model switching is not supported for this agent.")
    }
  }

  static func requireReady(_ session: SessionSummary, expectedAgent: String) throws {
    guard supportsLiveSwitch(agent: session.agent), session.agent == expectedAgent else {
      throw WireError(
        code: .refused,
        message: "The agent in this terminal changed. Reopen the session before switching."
      )
    }
    guard session.capabilities.contains(.sendText), session.codexConversationScope == nil else {
      throw WireError(
        code: .refused,
        message: "This session is read-only. Connect to a writable terminal to switch models."
      )
    }
    guard session.pendingPermission == nil, !session.isPermissionPending else {
      throw WireError(
        code: .refused,
        message: "Resolve the pending request before switching model or effort."
      )
    }
    guard isReady(session.state) else {
      let message = if session.state == .working, session.agent == "codex" {
        "Wait for the agent's input prompt, or choose Interrupt and switch while it is working."
      } else if session.state == .working {
        "Wait for the agent to finish its current turn before switching model or effort."
      } else {
        "Wait for the agent's input prompt before switching model or effort."
      }
      throw WireError(code: .refused, message: message)
    }
  }
}
