import Foundation
import TamokProtocol

/// Only the current main-thread assistant turn can supply evidence for the numbered dialog.
struct ClaudeTranscriptQuestion: Equatable, Sendable {
  let callID: String
  let card: PermissionRequest

  static func read(_ enrichment: AgentEnrichment?, dialog: ScreenDialog) -> Self? {
    guard dialog.choices.contains(where: ScreenDialog.isCustomOption), enrichment?.agent == .claude,
          let path = enrichment?.transcriptPath, let session = enrichment?.agentSessionID,
          let tail = BoundedFile.tail(path, maxBytes: 256 * 1024) else { return nil }
    for line in tail.split(separator: 10).reversed() {
      guard let row = JSONLines.object(Data(line)) else { return nil }
      if row["isSidechain"] as? Bool == true || row["isMeta"] as? Bool == true {
        continue
      }
      switch row["type"] as? String {
      case "progress", "file-history-snapshot", "last-prompt", "queue-operation": continue
      case "assistant":
        return match(row, session: session, dialog: dialog)
      default: return nil
      }
    }
    return nil
  }

  private static func match(_ row: [String: Any], session: String, dialog: ScreenDialog) -> Self? {
    guard row["sessionId"] as? String == session, let message = row["message"] as? [String: Any],
          let blocks = message["content"] as? [[String: Any]] else { return nil }
    let tools = blocks.filter { $0["type"] as? String == "tool_use" }
    guard tools.count == 1, let call = tools.first, call["name"] as? String == "AskUserQuestion",
          let id = call["id"] as? String, !id.isEmpty, let raw = call["input"] as? [String: Any],
          let data = try? JSONSerialization.data(withJSONObject: raw),
          let input = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
    let hook = ClaudePermissionHook(sessionID: session, cwd: nil, toolName: "AskUserQuestion", toolInput: input)
    var card = hook.permissionRequest(id: id, askedAt: Date(timeIntervalSince1970: 0))
    guard let question = card.question, !card.requiresMacReview,
          let visibleQuestion = dialog.questionLines, !visibleQuestion.isEmpty,
          normalized(visibleQuestion) == normalized(question.text),
          dialog.questionHeader.map({ $0 == question.header }) ?? true,
          card.choices.indices.allSatisfy({ index in
            guard dialog.optionDetails.indices.contains(index) else { return false }
            let visible = normalized(dialog.optionDetails[index])
            return visible.isEmpty || visible == normalized(question.descriptions[index])
          }),
          !card.choices.contains(where: ScreenDialog.isCustomOption), !card.choices.contains("Chat about this")
    else { return nil }
    let chat = dialog.choices.last == "Chat about this"
    guard let customChoice = dialog.choices.first(where: ScreenDialog.isCustomOption),
          dialog.choices == card.choices + [customChoice] + (chat ? ["Chat about this"] : [])
    else { return nil }
    // Verified 1:1 against the active unanswered AskUserQuestion tool_use block in Claude's transcript.
    card.evidenceComplete = true
    card.question?.offersChat = chat
    return Self(callID: id, card: card)
  }

  private static func normalized(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
