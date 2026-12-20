import Foundation
import TamokProtocol

/// Safety gate for macOS Workspace opt-in voice auto-send and per-tab hands-free mode.
///
/// Mirrors the iOS safety firewall: never approves permissions, never auto-submits into plain shells,
/// never auto-submits while working/failed/unknown, enforces ≥3 words, and holds destructive or cancelled phrases.
nonisolated enum WorkspaceVoiceSendGuard {
  static let minimumAutoSendWords = 3

  enum Decision: Equatable, Sendable {
    case autoSend
    case holdForReview(String)
  }

  struct TargetContext: Equatable, Sendable {
    var hasActiveTerminal: Bool
    var isPlainShell: Bool
    var pendingPermission: Bool
    var state: SessionState?
  }

  static func evaluate(text: String, target: TargetContext) -> Decision {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .holdForReview("Nothing was dictated.")
    }
    guard target.hasActiveTerminal else {
      return .holdForReview("No focused terminal tab — kept in preview.")
    }
    if target.pendingPermission {
      return .holdForReview("Approval prompt active — voice never approves prompts.")
    }
    if target.isPlainShell {
      return .holdForReview("Plain shell tab — inserted without pressing Return.")
    }
    if let reason = stateBlockReason(target.state) {
      return .holdForReview(reason)
    }
    if endsWithCancelPhrase(trimmed) {
      return .holdForReview("Cancelled by voice — press Return to send or Esc to discard.")
    }
    if wordCount(trimmed) < minimumAutoSendWords {
      return .holdForReview("Short message (< 3 words) — inserted without pressing Return.")
    }
    if containsRiskyToken(trimmed) {
      return .holdForReview("High-risk wording detected — review and press Return manually.")
    }
    return .autoSend
  }

  private static func stateBlockReason(_ state: SessionState?) -> String? {
    guard let state else { return nil }
    switch state {
    case .idle, .done, .needsYou(reason: .input):
      return nil
    case .working:
      return "Agent is still working — press Return manually to queue."
    case .failed:
      return "Session failed — review before pressing Return."
    case .needsYou:
      return "Agent needs attention on screen — press Return manually."
    case .unknown:
      return "Agent state unknown — review before pressing Return."
    }
  }

  static func wordCount(_ text: String) -> Int {
    text.split { $0.isWhitespace || $0.isNewline }.count
  }

  static func endsWithCancelPhrase(_ text: String) -> Bool {
    let cleaned = text.lowercased()
      .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    let words = cleaned.split { $0.isWhitespace || $0.isNewline }.map(String.init)
    guard let last = words.last else { return false }
    if singleWordCancels.contains(last) {
      return true
    }
    if words.count >= 2, twoWordCancels.contains(words.suffix(2).joined(separator: " ")) {
      return true
    }
    return false
  }

  static func containsRiskyToken(_ text: String) -> Bool {
    let lower = text.lowercased()
    for phrase in riskyPhrases where lower.contains(phrase) {
      return true
    }
    let words = lower.split { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }.map(String.init)
    return words.contains { riskyWords.contains($0) }
  }

  /// Strips NUL, ESC, embedded bracketed-paste end markers, and control bytes so speech never escapes paste brackets.
  static func sanitizedTranscript(_ raw: String) -> String {
    let noEscape = raw.replacingOccurrences(of: "\u{1B}[201~", with: "")
      .replacingOccurrences(of: "\u{1B}[200~", with: "")
    let normalized = noEscape
      .replacingOccurrences(of: "\r\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
    let scalars = normalized.unicodeScalars.filter { scalar in
      scalar.value >= 32 && !(127 ... 159).contains(scalar.value)
    }
    return String(scalars).trimmingCharacters(in: .whitespaces)
  }

  private static let singleWordCancels: Set<String> = [
    "cancel", "wait", "stop", "avbryt", "vent", "stopp",
  ]

  private static let twoWordCancels: Set<String> = [
    "never mind", "nevermind", "hold on", "ikke send", "la være",
  ]

  private static let riskyPhrases: [String] = [
    "rm -rf", "rm -fr", "reset --hard", "push --force", "force push", "force-push",
    "drop table", "drop database", "truncate table", "kill -9", "chmod 777",
    "delete branch", "slett branch", "slett alt", "tvangspush", "--dangerously", "--yolo",
  ]

  private static let riskyWords: Set<String> = [
    "rm", "sudo", "slett", "tvangspush", "truncate", "chmod",
    "delete", "drop", "reset", "force", "-f", "--force",
  ]
}

/// Adaptive silence and capture-duration endpoint detector for macOS Workspace voice dictation.
nonisolated struct WorkspaceVoiceEndpointDetector: Equatable, Sendable {
  static let speechLevelThreshold: Float = 0.24
  static let adaptiveFloorMargin: Float = 0.12
  static let noiseWindowSamples = 48
  static let incompletePhraseExtension: TimeInterval = 0.8
  static let maxSilentStartSeconds: TimeInterval = 60
  static let maxCaptureSeconds: TimeInterval = 600

  enum Action: Equatable, Sendable {
    case keepListening
    case endpoint
    case stopNoSpeech
    case stopMaxDuration
  }

  let startedAt: Date
  private(set) var lastSpeechAt: Date
  private(set) var hasHeardSpeech = false
  private(set) var hasHeardWords = false
  private var lastText = ""
  private var recentLevels: [Float] = []

  init(startedAt: Date = Date()) {
    self.startedAt = startedAt
    lastSpeechAt = startedAt
  }

  var effectiveSpeechThreshold: Float {
    guard recentLevels.count >= 8 else { return Self.speechLevelThreshold }
    let sorted = recentLevels.sorted()
    let p10 = sorted[max(0, (sorted.count - 1) / 10)]
    return min(0.85, max(Self.speechLevelThreshold, p10 + Self.adaptiveFloorMargin))
  }

  mutating func recordLevel(_ level: Float, at now: Date = Date()) {
    if recentLevels.count >= Self.noiseWindowSamples {
      recentLevels.removeFirst()
    }
    recentLevels.append(level)
    if level >= effectiveSpeechThreshold {
      hasHeardSpeech = true
      lastSpeechAt = now
    }
  }

  mutating func recordWords(_ text: String, at now: Date = Date()) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != lastText else { return }
    lastText = trimmed
    hasHeardSpeech = true
    hasHeardWords = true
    lastSpeechAt = now
  }

  func evaluate(currentText: String, silenceThreshold: TimeInterval, at now: Date = Date()) -> Action {
    let elapsed = now.timeIntervalSince(startedAt)
    if elapsed >= Self.maxCaptureSeconds {
      return .stopMaxDuration
    }
    if !hasHeardWords {
      return elapsed >= Self.maxSilentStartSeconds ? .stopNoSpeech : .keepListening
    }
    guard hasHeardSpeech else { return .keepListening }
    let effective = silenceThreshold + (Self.endsWithIncompletePhrase(currentText) ? Self.incompletePhraseExtension : 0)
    return now.timeIntervalSince(lastSpeechAt) >= effective ? .endpoint : .keepListening
  }

  static func endsWithIncompletePhrase(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if let last = trimmed.last, ",;:…-".contains(last) {
      return true
    }
    let cleaned = trimmed.lowercased()
      .trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
    guard let lastWord = cleaned.split(whereSeparator: { $0.isWhitespace }).last else { return false }
    return trailingConnectors.contains(String(lastWord))
  }

  private static let trailingConnectors: Set<String> = [
    "and", "or", "but", "the", "a", "an", "to", "for", "with", "of", "in", "on", "at", "that", "if",
    "uh", "um", "umm", "uhh", "like", "so", "because",
    "og", "eller", "men", "til", "for", "med", "av", "i", "på", "at", "hvis", "som",
    "eh", "ehm", "liksom", "altså", "fordi",
  ]
}

/// Preserves earlier utterances across on-device `SFSpeechRecognizer` ~2 s pause resets.
nonisolated struct WorkspaceDictationTranscript: Equatable, Sendable {
  private(set) var committed: [String] = []
  private(set) var current = ""

  var text: String {
    (committed + [current]).filter { !$0.isEmpty }.joined(separator: " ")
  }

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

  private static func startsNewUtterance(previous: String, next: String) -> Bool {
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
    let firstOld = old.split { !$0.isLetter && !$0.isNumber }.first ?? ""
    let firstNew = new.split { !$0.isLetter && !$0.isNumber }.first ?? ""
    return finishedSentence && firstOld != firstNew
  }
}

/// Cleans Markdown replies for macOS Read Aloud (skips fenced code blocks, shortens URLs/paths, detects nb-NO/en-US).
nonisolated enum WorkspaceSpokenReplies {
  static func isSpeakable(_ entry: TranscriptEntry) -> Bool {
    entry.role == .assistant && entry.kind == nil && entry.toolName == nil && entry.toolResult == nil
      && !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  static func preferredLanguage(for text: String, fallback: WorkspaceVoiceLanguage) -> WorkspaceVoiceLanguage {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return fallback }
    if trimmed.contains(where: { "æøåÆØÅ".contains($0) }) {
      return .norwegian
    }
    let words = trimmed.lowercased().split { !$0.isLetter }.prefix(60).map(String.init)
    let nbHits = words.count { norwegianStopwords.contains($0) }
    let enHits = words.count { englishStopwords.contains($0) }
    if nbHits >= 2, nbHits > enHits {
      return .norwegian
    }
    if enHits >= 2, enHits > nbHits {
      return .english
    }
    return fallback
  }

  static func spokenText(for text: String, language: WorkspaceVoiceLanguage) -> String {
    guard let parsed = try? AttributedString(markdown: text, options: .init(
      allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
    )) else { return cleanInlineArtifacts(text) }
    var result = ""
    var previous: PresentationIntent?
    for run in parsed.runs {
      let block = run.presentationIntent
      if previous != block, !result.isEmpty {
        result += "\n"
      }
      let isCode = block?.components.contains {
        if case .codeBlock = $0.kind {
          true
        } else {
          false
        }
      } == true
      if isCode {
        if previous != block {
          result += language == .english ? "Code block skipped." : "Kodeblokk utelatt."
        }
      } else {
        result += cleanInlineArtifacts(String(parsed[run.range].characters))
      }
      previous = block
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func cleanInlineArtifacts(_ raw: String) -> String {
    var out = raw.replacing(/https?:\/\/[^\s)>\]]+/) { match in
      guard let url = URL(string: String(match.0)), let host = url.host() else { return "link" }
      return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    out = out.replacing(/(?:\/[A-Za-z0-9._~+-]+){3,}/) { match in
      let name = URL(fileURLWithPath: String(match.0)).lastPathComponent
      return name.isEmpty ? String(match.0) : name
    }
    return out
  }

  private static let norwegianStopwords: Set<String> = [
    "ikke", "jeg", "det", "som", "har", "skal", "kan", "vil", "med", "for", "fra", "til", "eller", "hvis",
    "bare", "nå", "her", "denne", "dette", "alle", "flere", "etter", "gjør", "klart", "ferdig", "finner",
  ]

  private static let englishStopwords: Set<String> = [
    "the", "and", "that", "this", "with", "from", "have", "will", "should", "would", "could", "there",
    "which", "their", "about", "because", "before", "after", "already", "found", "fixed", "updated", "running",
  ]
}
