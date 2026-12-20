import Foundation
import TamokProtocol

/// Installed command hooks send a bounded event only to a verified host. An absent decision leaves
/// the agent's local permission prompt in control.
enum HookForwarder {
  private static let codexEvents = CodexHookInstaller.events + [
    "SessionEnd", "SubagentStart", "SubagentStop", "Interrupt", "PreCompact", "PostCompact",
  ]

  static func handler(
    agent: AgentKind,
    event: String,
    executable: String,
    socket: String,
    timeout: Int
  ) -> OrderedJSON {
    let quote = CodexHookInstaller.shellQuote
    let command = "\(quote(executable)) hook \(agent.rawValue) \(event) --socket \(quote(socket))"
    return .fields([("type", .string("command")), ("command", .string(command)), ("timeout", .number(timeout))])
  }

  static func isInstalledCommand(_ command: String, agent: AgentKind, executablePath: String? = nil) -> Bool {
    let parts = command.components(separatedBy: " hook " + agent.rawValue + " ")
    guard parts.count == 2, let executable = installedPath(parts[0]) else { return false }
    let standardName = URL(fileURLWithPath: executable).lastPathComponent == "tamok-host"
    guard executable == executablePath || standardName else { return false }
    let args = parts[1].split(separator: " ", maxSplits: 2).map(String.init)
    let events = agent == .claude ? ["PermissionRequest"] + ClaudeHookInstaller.eventHooks : codexEvents
    guard args.count == 3, events.contains(args[0]) else { return false }
    if args[1] == "--port", agent == .codex {
      return UInt16(args[2]) != nil
    }
    return args[1] == "--socket" && installedPath(args[2]) != nil
  }

  private static func installedPath(_ field: String) -> String? {
    guard field.hasPrefix("'/"), field.hasSuffix("'") else { return nil }
    let path = String(field.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
    return CodexHookInstaller.shellQuote(path) == field ? path : nil
  }

  struct Request: Sendable {
    let socket: String
    let path: String
    let body: Data
    let headers: [String: String]
    let timeout: Int
  }

  static func request(agent: String, arguments: [String], stdin: Data, environment: [String: String]) -> Request? {
    let events: [String]
    switch agent {
    case "claude": events = ["PermissionRequest"] + ClaudeHookInstaller.eventHooks
    case "codex": events = codexEvents
    default: return nil
    }
    guard arguments.count == 3, let event = arguments.first, events.contains(event), arguments[1] == "--socket",
          arguments[2].hasPrefix("/"), !arguments[2].utf8.contains(0), stdin.count <= HookLimits.maxBodyBytes
    else { return nil }
    var headers = ["Content-Type": "application/json", "X-Tamok-Hook-Event": event]
    for (header, variable) in ClaudeHookInstaller.headerVariables {
      if let value = environment[variable], !value.isEmpty, value.utf8.count <= 256,
         !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      {
        headers[header] = value
      }
    }
    let permission = event == "PermissionRequest"
    return Request(
      socket: arguments[2],
      path: "/hooks/\(agent)/" + (permission ? "permission-request" : "event"),
      body: stdin,
      headers: headers,
      timeout: permission ? 125 : 4
    )
  }

  static func forward(_ request: Request) async -> Data {
    guard let reply = try? await HookSocket.post(
            socketPath: request.socket,
            path: request.path,
            headers: request.headers,
            body: request.body,
            timeout: request.timeout
          ),
          reply.status == 200,
          ["/hooks/claude/permission-request", "/hooks/codex/permission-request"].contains(request.path),
          JSONLines.object(reply.body) != nil else { return Data() }
    return reply.body
  }

  static func run(agent: String, arguments: [String]) async {
    let environment = ProcessInfo.processInfo.environment
    let terminalOnly = agent == "claude" && arguments.first == "UserPromptSubmit"
    if terminalOnly, environment["TAMOK_HOOK_PROGRAM_STATUS"] != "1" {
      return
    }
    var data = Data()
    do {
      while let chunk = try FileHandle.standardInput.read(upToCount: 64 * 1024), !chunk.isEmpty {
        data.append(chunk)
        guard data.count <= HookLimits.maxBodyBytes else { return }
      }
    } catch { return }
    guard let request = request(agent: agent, arguments: arguments, stdin: data, environment: environment),
          let event = arguments.first else { return }
    // This additional submit hook needs only a state transition. Its prompt never goes to the host.
    if terminalOnly {
      HookProgramOutput.publish(agent, event, data, environment)
      return
    }
    KeeperHookResume.capture(agent: agent, event: event, body: data, env: environment)
    await deliver(request, agent: agent, event: event, environment: environment) { reply in
      FileHandle.standardOutput.write(reply)
      try? FileHandle.standardOutput.close()
    }
  }

  static func deliver(
    _ request: Request, agent: String, event: String, environment: [String: String],
    publish: @Sendable (String, String, Data, [String: String]) -> Void = { HookProgramOutput.publish($0, $1, $2, $3) },
    reply: @Sendable (Data) -> Void
  ) async {
    guard environment["TAMOK_HOOK_PROGRAM_STATUS"] == "1" else {
      await reply(forward(request))
      return
    }
    // Permission replies may be held while the terminal is already waiting for input.
    // Deliver stdout and EOF independently of opening or writing the terminal.
    async let delivered: Void = reply(forward(request))
    publish(agent, event, request.body, environment)
    await delivered
  }
}
