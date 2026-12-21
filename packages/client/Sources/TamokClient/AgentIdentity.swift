import Foundation
import TamokProtocol

/// Session identity comes from the host's program and observed model. The transport is a separate detail.
public nonisolated struct AgentIdentity: Equatable, Sendable {
  public enum Mark: String, CaseIterable, Sendable {
    case claude, codex, opencode, gemini, pi, kimi, shell, other

    public var imageName: String {
      "agent-" + rawValue
    }

    public var bundle: Bundle {
      .module
    }

    public var imageURL: URL? {
      bundle.url(forResource: imageName, withExtension: "png")
    }
  }

  public let name: String
  public let mark: Mark
  public let model: String?

  public init(session: SessionSummary) {
    self.init(program: session.agent, model: session.model?.name)
  }

  public init(program: String, model: String? = nil) {
    let program = Self.singleLine(program)
    (name, mark) = switch program.lowercased() {
    case "claude", "claude-code", "claude code": ("Claude", .claude)
    case "codex": ("Codex", .codex)
    case "opencode": ("OpenCode", .opencode)
    case "gemini", "antigravity", "agy": ("Gemini", .gemini)
    case "pi", "pi-coding-agent": ("Pi", .pi)
    case "kimi", "kimi-code", "kimi code": ("Kimi", .kimi)
    case "shell", "sh", "bash", "zsh", "fish": ("Shell", .shell)
    default:
      if let known = AgentCatalog.lookup(program: program) {
        (known.displayName, .other)
      } else {
        (program.isEmpty ? "Agent" : program, .other)
      }
    }
    self.model = model.map(Self.singleLine).flatMap { $0.isEmpty ? nil : $0 }
  }

  public var label: String {
    model.map { "\(name) · \($0)" } ?? name
  }

  private static func singleLine(_ value: String) -> String {
    let bounded = String(value.unicodeScalars.prefix(128))
    let text = VTSanitizer.plainText(bounded)
    return text.components(separatedBy: .controlCharacters.union(.whitespacesAndNewlines))
      .filter { !$0.isEmpty }.joined(separator: " ")
  }
}
