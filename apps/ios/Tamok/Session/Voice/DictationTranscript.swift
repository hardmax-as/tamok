import Foundation

/// The draft text while dictating: the draft that was there before the mic started, every utterance the recognizer
/// already finished, and the utterance in progress.
///
/// On-device `SFSpeechRecognizer` restarts `bestTranscription.formattedString` after a pause of about two seconds:
/// the next partial result holds only the new utterance. Replacing the draft with it lost everything said before the
/// pause. Here a partial that starts a new utterance commits the previous one first, so a pause never wipes words.
nonisolated struct DictationTranscript: Equatable {
  /// The draft before dictation started; never changed by dictation.
  let prefix: String
  /// Utterances the recognizer finished (a final result, or a restart after a pause).
  private(set) var committed: [String] = []
  /// The recognizer's latest hypothesis for the utterance in progress.
  private(set) var current = ""

  // swiftformat:disable:next redundantMemberwiseInit
  init(prefix: String) {
    self.prefix = prefix
  }

  /// The whole draft: prefix, finished utterances and the one in progress, separated by single spaces.
  var text: String {
    let spoken = (committed + [current]).filter { !$0.isEmpty }.joined(separator: " ")
    guard !spoken.isEmpty else { return prefix }
    guard !prefix.isEmpty else { return spoken }
    return prefix.last?.isWhitespace == true ? prefix + spoken : prefix + " " + spoken
  }

  /// Applies one recognizer result. Returns true when `text` changed.
  @discardableResult
  mutating func update(_ formatted: String, final: Bool) -> Bool {
    let before = text
    let incoming = formatted.trimmingCharacters(in: .whitespacesAndNewlines)
    if !incoming.isEmpty {
      if Self.startsNewUtterance(previous: current, next: incoming) {
        commit()
      }
      current = incoming
    }
    if final {
      commit()
    }
    return text != before
  }

  private mutating func commit() {
    guard !current.isEmpty else { return }
    committed.append(current)
    current = ""
  }

  /// A revision of the same utterance keeps most of it (the recognizer swaps a word or two, or grows it). After a
  /// pause the recognizer starts over: the text shrinks sharply, or a finished sentence is followed by a different
  /// one.
  static func startsNewUtterance(previous: String, next: String) -> Bool {
    guard !previous.isEmpty, !next.isEmpty else { return false }
    let old = previous.lowercased()
    let new = next.lowercased()
    if new.hasPrefix(old) {
      return false
    }
    if next.count * 2 < previous.count {
      return true
    }
    let finishedSentence = previous.last.map { ".?!".contains($0) } ?? false
    return finishedSentence && firstWord(old) != firstWord(new)
  }

  private static func firstWord(_ text: String) -> Substring {
    text.split { !$0.isLetter && !$0.isNumber }.first ?? ""
  }
}
