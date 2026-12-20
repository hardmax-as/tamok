import Foundation
import TamokProtocol

/// The sheet keeps the exact identifier. The composer abbreviates only recognized model names.
public nonisolated struct ComposerModelLabel: Equatable, Sendable {
  public let identifier: String?
  public let effort: String?
  public let title: String

  public init(agent: String, model: SessionModel?) {
    identifier = model?.name.flatMap {
      ModelChange.validName($0) && !["default", "unknown"].contains($0.lowercased()) ? $0 : nil
    }
    effort = model?.effort.flatMap { ModelChange.efforts(for: agent).contains($0) ? $0 : nil }
    title = identifier.map { Self.shortName($0, agent: agent) } ?? "CLI default"
  }

  private static func shortName(_ name: String, agent: String) -> String {
    if agent == "claude" {
      if ["opus", "sonnet", "haiku"].contains(name) {
        return name.capitalized
      }
      if let match = name.wholeMatch(of: /claude-(opus|sonnet|haiku)-([0-9]+)(?:-([0-9]{1,2}))?/) {
        return match.1.capitalized + " " + match.2 + (match.3.map { "." + $0 } ?? "")
      }
    }
    if agent == "codex", let match = name.wholeMatch(of: /gpt-([0-9.]+)-(astra|sol|luna)/) {
      return "GPT-" + match.1 + " " + match.2.capitalized
    }
    if agent == "gemini", let match = name.wholeMatch(of: /gemini-([0-9.]+)-(neon|carbon|hydrogen|argon)/) {
      return "Gemini " + match.1 + " " + match.2.capitalized
    }
    return name
  }
}
