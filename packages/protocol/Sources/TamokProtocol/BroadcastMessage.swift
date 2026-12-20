import Foundation

public enum BroadcastMessage {
  /// The reviewed text must survive terminal sanitization byte-for-byte.
  public static func isValid(_ text: String) -> Bool {
    text.utf8.count <= WireLimits.maxComposerCharacters && contentWarning(text) == nil
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && text.unicodeScalars.allSatisfy { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }
  }

  public static let dialogAnswerReason =
    "A single character, number or confirmation could answer a dialog. Write a message instead."

  public static func contentWarning(_ text: String) -> String? {
    guard text.utf8.count <= WireLimits.maxComposerCharacters else { return nil }
    if looksLikeDialogAnswer(text) {
      return dialogAnswerReason
    }
    let first = text.first { !$0.isWhitespace }
    if first == "!" || first == "/" {
      return "Use an ordinary message. This prefix can run a command."
    }
    return nil
  }

  public static func looksLikeDialogAnswer(_ text: String) -> Bool {
    guard text.utf8.count <= WireLimits.maxComposerCharacters else { return false }
    let value = text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    guard !value.isEmpty else { return false }
    let word = value.trimmingCharacters(in: .punctuationCharacters)
    return value.count == 1 || value.wholeMatch(of: /[+-]?\p{N}+([.,]\p{N}+)?/) != nil ||
      word.allSatisfy(\.isNumber) || [
        "yes",
        "no",
        "y",
        "n",
        "ok",
        "okay",
        "allow",
        "deny",
        "approve",
        "reject",
        "confirm",
        "cancel",
        "always",
        "never",
        "accept",
        "decline",
        "allow once",
        "allow always",
        "always allow",
        "yes, allow",
      ].contains(word)
  }
}

public extension SessionSummary {
  /// Both raw adapter state and the host's merged state must independently allow the write.
  var broadcastState: SessionState? {
    guard statusSource != .heuristic, pendingPermission == nil, capabilities.contains(.sendText) else { return nil }
    switch state {
    case .idle, .done, .failed, .needsYou(reason: .input): return state
    default: return nil
    }
  }
}
