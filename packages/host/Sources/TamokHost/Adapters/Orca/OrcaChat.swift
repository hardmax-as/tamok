#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol

extension OrcaCLI {
  private struct ChatEntry: Decodable {
    let kind: String
    let role: String?
    let text: String?
    let name: String?
    let shortened: Bool?
  }

  private struct Chat: Decodable {
    let kind: String
    let source: String
    let agent: String?
    let orcaSessionId: String
    let entries: [ChatEntry]
  }

  /// A structured chat can have history in Orca before the provider publishes an identity link.
  func chat(_ conversation: String, provider: String?, limit: Int) async throws -> [TranscriptEntry] {
    guard limit > 0 else { return [] }
    let count = min(100, limit)
    let result = try await read([
      "agent",
      "read",
      "--id",
      "orca_session_id:" + conversation,
      "--limit",
      String(count),
    ], as: Chat.self)
    guard result.kind == "chat", result.source == "chat", result.agent == provider,
          result.orcaSessionId == conversation, result.entries.count <= count else { throw SourceError.stalePrompt }
    var occurrences: [String: Int] = [:]
    return result.entries.compactMap { entry in
      let role: TranscriptEntry.Role
      switch entry.kind {
      case "message": role = entry.role.flatMap(TranscriptEntry.Role.init(rawValue:)) ?? .system
      case "tool": role = .tool
      case "approval", "question", "error": role = .system
      default: return nil
      }
      guard let content = entry.text ?? entry.name else { return nil }
      let text = WireLimits.truncate(content, to: WireLimits.maxTextCharacters)
      let digest = SHA256.hash(data: Data((role.rawValue + "\n" + text).utf8)).map { String(format: "%02x", $0) }
        .joined()
      let occurrence = occurrences[digest, default: 0]
      occurrences[digest] = occurrence + 1
      return TranscriptEntry(
        id: "orca:\(digest):\(occurrence)",
        role: role,
        text: entry.shortened == true ? WireLimits.truncate(
          text + "…",
          to: WireLimits.maxTextCharacters
        ) : text
      )
    }
  }
}
