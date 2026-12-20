#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Emits only root-record transitions, from an installed agent in the foreground of its own PTY.
enum HookProgramOutput {
  static func publish(
    _ name: String, _ event: String, _ body: Data, _ env: [String: String],
    findOwner: (StartAgent) -> KeeperHookResume.Owner? = KeeperHookResume.Owner.find
  ) {
    guard let agent = StartAgent(rawValue: name), agent != .opencode, agent != .pi,
          body.count <= HookLimits.maxBodyBytes, let payload = JSONLines.object(body),
          payload["hook_event_name"] as? String == event, payload["agent_id"] == nil,
          payload["parent_session_id"] == nil, payload["parent_thread_id"] == nil,
          let status = status(agent: agent, event: event, payload: payload),
          let owner = findOwner(agent),
          let terminal = HookProgramTerminal(owner: owner.pid, agent: agent) else { return }
    var bytes = status
    if terminal.persistent, let resume = resume(
      owner: owner, event: event, payload: payload, environment: env
    ) {
      bytes.append(resume)
    }
    terminal.write(bytes)
  }

  static func status(agent: StartAgent, event: String, payload: [String: Any]) -> Data? {
    guard agent != .opencode, agent != .pi else { return nil }
    let question = ["AskUserQuestion", "request_user_input"].contains(payload["tool_name"] as? String ?? "")
    let fields: String
    switch event {
    case "SessionStart", "Interrupt": fields = "state=idle"
    case "PreToolUse" where question: fields = "state=blocked:kind=question"
    case "PermissionRequest": fields = question ? "state=blocked:kind=question" : "state=blocked:kind=permission"
    case "Notification":
      let states = [
        "permission_prompt": "state=blocked:kind=permission", "idle_prompt": "state=idle",
        "elicitation_dialog": "state=blocked:kind=question", "elicitation_url_dialog": "state=blocked:kind=question",
      ]
      guard let value = states[payload["notification_type"] as? String ?? ""] else { return nil }
      fields = value
    case "PreToolUse", "PostToolUse", "UserPromptSubmit", "MessageDisplay", "PermissionDenied": fields = "state=working"
    case "Stop", "SessionEnd": fields = "state=done"
    case "StopFailure": fields = "state=error"
    default: return nil
    }
    let app = agent == .claude ? "claude-code" : "codex"
    return Data("\u{1B}]7501;\(fields):app=\(app)\u{1B}\\".utf8)
  }

  static func resume(
    owner: KeeperHookResume.Owner, event: String, payload: [String: Any], environment: [String: String]
  ) -> Data? {
    guard ["SessionStart", "UserPromptSubmit", "Stop"].contains(event),
          let token = environment["OSC7577_TOKEN"], token.utf8.count <= 64,
          token.wholeMatch(of: /[A-Za-z0-9_-]{22,64}/) != nil,
          let home = environment["HOME"],
          home == (environment["TAMOK_KEEPER_INITIAL_HOME"] ?? NSHomeDirectoryForUser(NSUserName())),
          environment[owner.agent == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME"] == nil,
          let body = KeeperHookResume.sessionReport(
            owner: owner, event: event, payload: payload, home: home, token: token
          ) else { return nil }
    return Data("\u{1B}]7577;".utf8) + body + Data("\u{1B}\\".utf8)
  }
}
