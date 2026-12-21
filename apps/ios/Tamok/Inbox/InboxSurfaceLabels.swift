import Foundation
import TamokClient
import TamokProtocol

/// Labels for system surfaces must come from display metadata, never session titles or endpoint fallbacks.
enum InboxSurfaceLabels {
  static func machine(_ record: HostRecord?) -> String {
    guard let record else { return "Mac" }
    for candidate in [record.displayName, record.hostName] {
      if let name = label(candidate), name.caseInsensitiveCompare(record.endpoint.displayName) != .orderedSame {
        return name
      }
    }
    return "Mac"
  }

  static func session(_ session: SessionSummary) -> String {
    let lowered = session.agent.lowercased()
    let known = StartAgent(rawValue: lowered) != nil || ["gemini", "antigravity", "agy", "kimi"].contains(lowered)
    let agent = known ? AgentStyle.name(for: lowered) : "Agent"
    guard let root = session.repoRoot, root.hasPrefix("/"),
          let repo = label(root.split(separator: "/").last.map(String.init)) else { return agent }
    return "\(agent) · \(repo)"
  }

  /// Excludes URL, DNS, IP and path punctuation, controls, and overlong or exclusively numeric labels.
  private static func label(_ candidate: String?) -> String? {
    guard let name = candidate?.trimmingCharacters(in: .whitespaces), (1 ... 64).contains(name.utf8.count),
          name.rangeOfCharacter(from: .letters) != nil else { return nil }
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_’'()"))
    return name.unicodeScalars.allSatisfy(allowed.contains) ? name : nil
  }
}
