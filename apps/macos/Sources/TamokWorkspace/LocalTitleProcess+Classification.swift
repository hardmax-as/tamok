import Foundation
import TamokClient
import TamokProtocol

nonisolated extension LocalTitleProcess {
  /// Interactive agents and ordinary foreground programs may set sanitized OSC 0/2 tab titles; non-interactive
  /// agent service or helper subcommands stay suppressed so they never hijack the tab title.
  var allowsTerminalTitle: Bool {
    if agent != nil {
      return true
    }
    let suppressed: Set = [
      "codex-service", "opencode-command", "pi-command", "agy-command", "gemini-command", "kimi-command",
    ]
    return !suppressed.contains(executable)
  }

  /// Classifies a foreground executable + argv into a canonical executable name and interactive agent mark.
  /// Passing `arguments: nil` means argv could not be read, so argument-gated CLIs fall back to non-interactive.
  static func classify(executablePath: String, arguments: [String]?) -> Classification {
    let url = URL(filePath: executablePath)
    let base = url.lastPathComponent
    switch base {
    case "codex":
      return classifyCodex(arguments: arguments)
    case "claude":
      return Classification(executable: "claude", agent: .claude, resumedGeminiID: nil)
    case "opencode":
      return classifyOpenCode(arguments: arguments)
    case "pi":
      return classifyPi(arguments: arguments)
    case "agy", "antigravity":
      return classifyAgy(arguments: arguments)
    case "gemini":
      return classifyGemini(arguments: arguments)
    case "kimi":
      return classifyKimi(arguments: arguments)
    case "node", "bun", "python", "python3", "uv":
      return classifyScriptRunner(base: base, arguments: arguments)
    default:
      return classifyOther(url, arguments: arguments)
    }
  }

  private static func classifyOther(_ url: URL, arguments: [String]?) -> Classification {
    let base = url.lastPathComponent
    let parent = url.deletingLastPathComponent()
    let versionedClaude = (parent.lastPathComponent == "versions" &&
      parent.deletingLastPathComponent().lastPathComponent == "claude") || isSemver(base)
    if versionedClaude {
      return Classification(executable: "claude", agent: .claude, resumedGeminiID: nil)
    }
    if let command = arguments?.joined(separator: " "),
       let extended = AgentCatalog.matchExtended(command: command)
    {
      return Classification(executable: extended.id, agent: .other, resumedGeminiID: nil)
    }
    return Classification(executable: base, agent: nil, resumedGeminiID: nil)
  }

  private static func classifyCodex(arguments: [String]?) -> Classification {
    guard let arguments, isInteractiveCodex(arguments) else {
      return Classification(executable: "codex-service", agent: nil, resumedGeminiID: nil)
    }
    return Classification(executable: "codex", agent: .codex, resumedGeminiID: nil)
  }

  private static func classifyOpenCode(arguments: [String]?) -> Classification {
    guard let arguments, isInteractiveOpenCode(arguments) else {
      return Classification(executable: "opencode-command", agent: nil, resumedGeminiID: nil)
    }
    return Classification(executable: "opencode", agent: .opencode, resumedGeminiID: nil)
  }

  private static func classifyPi(arguments: [String]?) -> Classification {
    guard let arguments, isInteractivePi(arguments) else {
      return Classification(executable: "pi-command", agent: nil, resumedGeminiID: nil)
    }
    return Classification(executable: "pi", agent: .pi, resumedGeminiID: nil)
  }

  private static func classifyAgy(arguments: [String]?) -> Classification {
    guard let arguments else {
      return Classification(executable: "agy-command", agent: nil, resumedGeminiID: nil)
    }
    let parsed = parseAgyFlags(arguments)
    guard parsed.isInteractive else {
      return Classification(executable: "agy-command", agent: nil, resumedGeminiID: nil)
    }
    return Classification(executable: "agy", agent: .gemini, resumedGeminiID: parsed.resumedID)
  }

  private static func classifyGemini(arguments: [String]?) -> Classification {
    guard let arguments, isInteractiveGemini(arguments) else {
      return Classification(executable: "gemini-command", agent: nil, resumedGeminiID: nil)
    }
    return Classification(executable: "gemini", agent: .gemini, resumedGeminiID: nil)
  }

  /// Kimi Code overwrites its argv with the title `kimi-code`, so arguments are only seen while it starts.
  private static func classifyKimi(arguments: [String]?) -> Classification {
    guard let arguments, isInteractiveKimi(arguments) else {
      return Classification(executable: "kimi-command", agent: nil, resumedGeminiID: nil)
    }
    return Classification(executable: "kimi", agent: .kimi, resumedGeminiID: nil)
  }

  private static func isInteractiveKimi(_ arguments: [String]) -> Bool {
    let flags = Set(["-h", "--help", "-V", "--version", "-p", "--prompt", "--print"])
    let subcommands = Set([
      "export", "fork", "provider", "session", "acp", "web", "server", "login", "doctor", "vis", "install-desktop",
      "app", "migrate", "import-sessions", "upgrade", "update", "help",
    ])
    let valueFlags = Set([
      "-m", "--model", "--output-format", "--skills-dir", "--agent", "--agent-file", "--add-dir", "--file",
      "--environment", "--environment-cwd", "--worktree-base",
    ])
    var index = 1
    while index < arguments.count {
      let token = arguments[index]
      if flags.contains(token) || token.hasPrefix("--prompt=") || token.hasPrefix("__") || subcommands.contains(token) {
        return false
      }
      index += valueFlags.contains(token) ? 2 : 1
    }
    return true
  }

  private static func scriptIndex(in arguments: [String]) -> Int? {
    let nonScriptFlags = Set(["-e", "--eval", "-p", "--print", "-v", "--version", "-h", "--help"])
    var index = 1
    while index < arguments.count {
      let token = arguments[index]
      if token == "--" {
        return index + 1 < arguments.count ? index + 1 : nil
      }
      if nonScriptFlags.contains(token) {
        return nil
      }
      if !token.hasPrefix("-") {
        return index
      }
      index += 1
    }
    return nil
  }

  private static func classifyScriptRunner(base: String, arguments: [String]?) -> Classification {
    if base == "node", arguments?.first == "kimi-code" {
      return Classification(executable: "kimi", agent: .kimi, resumedGeminiID: nil)
    }
    guard let arguments, let index = scriptIndex(in: arguments) else {
      return Classification(executable: base, agent: nil, resumedGeminiID: nil)
    }
    let script = arguments[index]
    let name = URL(filePath: script).lastPathComponent
    let forwarded = Array(arguments[index...])
    if name == "claude" || script.contains("@anthropic-ai/claude-code") {
      return Classification(executable: "claude", agent: .claude, resumedGeminiID: nil)
    }
    if name == "codex" || script.contains("@openai/codex") {
      return classifyCodex(arguments: forwarded)
    }
    if name == "opencode" || script.contains("/opencode/") || script.hasSuffix("/opencode.js") {
      return classifyOpenCode(arguments: forwarded)
    }
    if isPiScript(name: name, script: script) {
      return classifyPi(arguments: forwarded)
    }
    if name == "agy" || name == "antigravity" {
      return classifyAgy(arguments: forwarded)
    }
    if name == "gemini" || script.contains("@google/gemini-cli") {
      return classifyGemini(arguments: forwarded)
    }
    if name == "kimi" || script.contains("@moonshot-ai/kimi-code/") {
      return classifyKimi(arguments: forwarded)
    }
    if let extended = AgentCatalog.matchExtended(command: arguments.joined(separator: " ")) {
      return Classification(executable: extended.id, agent: .other, resumedGeminiID: nil)
    }
    return Classification(executable: base, agent: nil, resumedGeminiID: nil)
  }

  private static func isPiScript(name: String, script: String) -> Bool {
    name == "pi"
      || script.contains("@earendil-works/pi-coding-agent")
      || script.contains("@mariozechner/pi-coding-agent")
      || script.contains("/pi-coding-agent/")
  }

  private static func isSemver(_ name: String) -> Bool {
    let parts = name.split(separator: ".", omittingEmptySubsequences: false)
    return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
  }

  private static func isInteractiveCodex(_ arguments: [String]) -> Bool {
    let services = Set(["app-server", "app-server-daemon", "mcp-server", "exec", "exec-server"])
    return !arguments.dropFirst().contains(where: { services.contains($0) })
  }

  private static func isInteractiveOpenCode(_ arguments: [String]) -> Bool {
    let nonInteractive = Set(["-h", "--help", "-v", "--version", "run", "serve", "acp", "auth", "models"])
    return !arguments.dropFirst().contains(where: { nonInteractive.contains($0) })
  }

  private static func isInteractivePi(_ arguments: [String]) -> Bool {
    let subcommands = Set(["install", "remove", "uninstall", "update", "list", "config", "auth", "mcp"])
    let valueFlags = Set([
      "--provider", "--model", "--api-key", "--system-prompt", "--append-system-prompt",
      "--mode", "--name", "-n", "--session", "--session-id", "--fork", "--session-dir",
      "--agent-dir", "--models", "--tools", "-t", "--exclude-tools", "-xt", "--thinking",
      "--extension", "-e", "--skill", "--prompt-template", "--theme", "--use-theme",
      "--export", "--tui-mode",
    ])
    var index = 1
    var sawPositional = false
    while index < arguments.count {
      let token = arguments[index]
      if token == "--" {
        return true
      }
      if isNonInteractivePiFlag(token, next: index + 1 < arguments.count ? arguments[index + 1] : nil) {
        return false
      }
      if valueFlags.contains(token) {
        index += 2
        continue
      }
      if !token.hasPrefix("-") {
        if !sawPositional, subcommands.contains(token) {
          return false
        }
        sawPositional = true
      }
      index += 1
    }
    return true
  }

  private static func isNonInteractivePiFlag(_ token: String, next: String?) -> Bool {
    let flags = Set(["-h", "--help", "-v", "--version", "-p", "--print", "--export", "--list-models"])
    if flags.contains(token) || token.hasPrefix("--export=") || token.hasPrefix("--list-models=") {
      return true
    }
    if token == "--mode", let next {
      return next == "json" || next == "rpc"
    }
    if token.hasPrefix("--mode=") {
      let mode = String(token.dropFirst("--mode=".count))
      return mode == "json" || mode == "rpc"
    }
    return false
  }

  private static func isInteractiveGemini(_ arguments: [String]) -> Bool {
    for token in arguments.dropFirst() {
      if ["-p", "--prompt", "-h", "--help", "-v", "--version"].contains(token) || token.hasPrefix("--prompt=")
        || token.hasPrefix("-p=")
      {
        return false
      }
    }
    return true
  }

  private static func parseAgyFlags(_ arguments: [String]) -> (isInteractive: Bool, resumedID: String?) {
    let subcommands = Set([
      "acp", "agent", "agents", "changelog", "conversations", "help", "install",
      "mcp", "mic-serve", "models", "plugin", "plugins", "remote-control", "update", "usage",
    ])
    let nonInteractiveFlags = Set(["-p", "--print", "--prompt", "-h", "--help", "-v", "--version"])
    let valueFlags = Set([
      "--add-dir", "--agent", "--conversation", "-r", "--resume", "--effort",
      "--input-format", "--json-schema", "--log-file", "--mode", "--model",
      "--output-format", "--print-timeout", "--project", "--settings",
    ])
    var resumedID: String?
    var index = 1
    while index < arguments.count {
      let token = arguments[index]
      if token == "-i" || token == "--prompt-interactive"
        || token.hasPrefix("--prompt-interactive=") || token.hasPrefix("-i=")
      {
        return (true, resumedID)
      }
      if nonInteractiveFlags.contains(token) || token.hasPrefix("--print=")
        || token.hasPrefix("--prompt=") || token.hasPrefix("-p=")
      {
        return (false, nil)
      }
      if token.hasPrefix("-"), let equals = token.firstIndex(of: "=") {
        let flag = String(token[..<equals])
        let value = String(token[token.index(after: equals)...])
        if ["-r", "--resume", "--conversation"].contains(flag), let uuid = UUID(uuidString: value) {
          resumedID = uuid.uuidString.lowercased()
        }
        index += 1
        continue
      }
      if valueFlags.contains(token) {
        if index + 1 < arguments.count, ["-r", "--resume", "--conversation"].contains(token),
           let uuid = UUID(uuidString: arguments[index + 1])
        {
          resumedID = uuid.uuidString.lowercased()
        }
        index += 2
        continue
      }
      if !token.hasPrefix("-"), subcommands.contains(token) {
        return (false, nil)
      }
      index += 1
    }
    return (true, resumedID)
  }
}
