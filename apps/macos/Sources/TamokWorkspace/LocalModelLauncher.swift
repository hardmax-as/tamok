import Foundation
import TamokProtocol

/// Builds strictly scoped, single-terminal launch scripts for local LLM servers (Ollama, LM Studio, MLX, llama.cpp).
/// Never mutates global shell profiles or agent config files.
nonisolated enum LocalModelLauncher {
  enum Target: Equatable, Sendable {
    /// Interactive `ollama run <model>` session in a new terminal.
    case ollamaChat
    /// Launches an OpenAI/Anthropic-compatible coding agent CLI pointed strictly at the local loopback server.
    case codingAgent(executablePath: String, kind: AgentFlavor)
  }

  enum AgentFlavor: String, Equatable, Sendable {
    case claude
    case opencode
    case aider
  }

  /// Validates that a local model identifier contains no control characters, NUL bytes, or shell newlines.
  static func isSafeModelName(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 192
      && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
  }

  static func shellQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  /// Returns an `exec` shell command scoped to one terminal for running or attaching a coding agent to a local model.
  static func launchScript(
    provider: LocalModelServer.Provider,
    model: String,
    target: Target,
    ollamaExecutable: String = "ollama"
  ) -> String? {
    guard isSafeModelName(model) else { return nil }
    let baseURL = provider.defaultBaseURL
    switch target {
    case .ollamaChat:
      guard provider == .ollama else { return nil }
      return "exec \(shellQuoted(ollamaExecutable)) run \(shellQuoted(model))"
    case let .codingAgent(executablePath, kind):
      guard executablePath.hasPrefix("/"), !executablePath.contains("\u{0}") else { return nil }
      switch kind {
      case .claude:
        return "exec env ANTHROPIC_BASE_URL=\(shellQuoted(baseURL)) "
          + "ANTHROPIC_AUTH_TOKEN=local ANTHROPIC_API_KEY=local "
          + "\(shellQuoted(executablePath)) --model \(shellQuoted(model))"
      case .opencode:
        return "exec env OPENAI_BASE_URL=\(shellQuoted(baseURL + "/v1")) OPENAI_API_KEY=local "
          + "\(shellQuoted(executablePath))"
      case .aider:
        if provider == .ollama {
          return "exec env OLLAMA_API_BASE=\(shellQuoted(baseURL)) "
            + "\(shellQuoted(executablePath)) --model \(shellQuoted("ollama_chat/" + model))"
        }
        return "exec env OPENAI_API_BASE=\(shellQuoted(baseURL + "/v1")) OPENAI_API_KEY=local "
          + "\(shellQuoted(executablePath)) --model \(shellQuoted("openai/" + model))"
      }
    }
  }

  /// Picks the cleanest default launch script for one local model based on installed local executables.
  static func defaultLaunchScript(
    provider: LocalModelServer.Provider,
    model: String,
    directories: [String]
  ) -> String? {
    if provider == .ollama, let ollama = resolveBinary("ollama", in: directories) {
      return launchScript(provider: provider, model: model, target: .ollamaChat, ollamaExecutable: ollama)
    }
    if let claude = resolveBinary("claude", in: directories) {
      return launchScript(provider: provider, model: model, target: .codingAgent(executablePath: claude, kind: .claude))
    }
    if let aider = resolveBinary("aider", in: directories) {
      return launchScript(provider: provider, model: model, target: .codingAgent(executablePath: aider, kind: .aider))
    }
    if let opencode = resolveBinary("opencode", in: directories) {
      return launchScript(
        provider: provider,
        model: model,
        target: .codingAgent(executablePath: opencode, kind: .opencode)
      )
    }
    return nil
  }

  private static func resolveBinary(_ name: String, in directories: [String]) -> String? {
    for dir in directories where dir.hasPrefix("/") {
      let path = URL(filePath: dir).appending(component: name).path
      if QuickAgentProgram.isRegularExecutable(path) {
        return path
      }
    }
    return nil
  }
}
