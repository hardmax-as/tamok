import Foundation
import TamokProtocol

/// A picker can follow the same terminal into Chat when the host publishes a proven live binding.
struct VerifiedCodexChat: Equatable {
  let instance: UUID
  let source: String

  init?(_ row: SessionSummary?) {
    guard let row, row.agent == "codex", row.codexConversationScope != nil,
          let instance = row.terminalInstance else { return nil }
    self.instance = instance
    source = row.source
  }

  func destination(in rows: [String: SessionSummary], selected: UUID?) -> String? {
    let matches = rows.values.filter { row in
      row.source == source && row.terminalInstance == instance && row.agent == "codex"
    }
    guard matches.count == 1, let row = matches.first, row.codexConversationScope == nil,
          row.capabilities.contains([.readTranscript, .sendText]),
          let id = row.agentSessionID.flatMap(UUID.init(uuidString:)), selected == nil || selected == id
    else { return nil }
    return row.id
  }
}
